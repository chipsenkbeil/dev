use std::collections::VecDeque;
use std::io::{self, IsTerminal, Write};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Condvar, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use mlua::{AnyUserData, Lua, MetaMethod, Table, UserData, UserDataMethods, Value};

use crate::log::{self, LogLevel};
use crate::{luau, luau_handle, native_enum, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "progress";

/// Shortest time between two redraws of the live line on a terminal.
const DRAW_INTERVAL: Duration = Duration::from_millis(100);

/// Time between two wakes of the timer that keeps a live step drawn.
const TIMER_INTERVAL: Duration = Duration::from_millis(100);

/// Time one frame of the spinner stays.
const FRAME_MILLIS: u128 = 100;

/// Frames of the spinner a step with no count draws.
const SPINNER: [char; 10] = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];

/// Details a step keeps for its failed ending, the newest ones.
const MAX_DETAILS: usize = 10;

/// Cells the bar spans.
const BAR_CELLS: u128 = 20;

/// Columns assumed when the terminal reports none.
const FALLBACK_COLS: usize = 80;

/// Escape text that returns to the start of the line and erases it.
const ERASE: &str = "\r\x1b[2K";

/// Escape text that moves up one line and erases it.
const UP_ERASE: &str = "\x1b[1A\r\x1b[2K";

/// Bytes in a KiB.
const KIB: u128 = 1024;

/// Bytes in a GiB, the largest unit shown.
const GIB: u128 = KIB * KIB * KIB;

/// Value of `TERM` that names a terminal that cannot redraw a line.
const DUMB_TERM: &str = "dumb";

/// Source of the ids that tell one handle's step from another's.
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

/// The one step that is live, if any.
static ACTIVE: Mutex<Option<Active>> = Mutex::new(None);

/// Signal that wakes the timer when the live step ends.
static WAKE: Condvar = Condvar::new();

native_enum! {
    /// What a step counts.
    pub enum Unit {
        /// Whole things, shown as plain numbers.
        Items = "items",
        /// Bytes, shown in B, KiB, MiB or GiB.
        Bytes = "bytes",
    }
}

native_struct! {
    /// Options of `start`.
    pub struct StartOptions {
        /// The count at which the step is done.
        pub total: Option<u64>,
        /// What the step counts, items when missing.
        pub unit: Option<Unit>,
    }
}

/// Returns `number` as a `u64`, saturating.
fn clamp(number: u128) -> u64 {
    u64::try_from(number).unwrap_or(u64::MAX)
}

/// Returns `value` over `unit` as text with one decimal, cut off rather than rounded.
fn tenths(value: u128, unit: u128, suffix: &str) -> String {
    let scaled = value * 10 / unit;
    format!("{}.{} {suffix}", scaled / 10, scaled % 10)
}

/// Returns a byte count in B, KiB, MiB or GiB.
#[must_use]
fn format_bytes(bytes: u64) -> String {
    let bytes = u128::from(bytes);
    if bytes < KIB {
        format!("{bytes} B")
    } else if bytes < KIB * KIB {
        tenths(bytes, KIB, "KiB")
    } else if bytes < GIB {
        tenths(bytes, KIB * KIB, "MiB")
    } else {
        tenths(bytes, GIB, "GiB")
    }
}

/// Returns a span as seconds, minutes and seconds, or hours, minutes and seconds.
#[must_use]
fn format_span(span: Duration) -> String {
    let secs = span.as_secs();
    let (hours, minutes, seconds) = (secs / 3600, secs % 3600 / 60, secs % 60);
    if hours > 0 {
        format!("{hours}h{minutes:02}m{seconds:02}s")
    } else if minutes > 0 {
        format!("{minutes}m{seconds:02}s")
    } else {
        format!("{seconds}s")
    }
}

/// What a step has counted so far, and how it words that.
#[derive(Debug)]
struct Step {
    /// What the line starts with.
    label: String,
    /// What is counted.
    unit: Unit,
    /// The count at which the step is done, when known.
    total: Option<u64>,
    /// The count so far.
    done: u64,
}

impl Step {
    /// Returns a count as the unit shows it.
    fn count(&self, number: u64) -> String {
        match self.unit {
            Unit::Items => number.to_string(),
            Unit::Bytes => format_bytes(number),
        }
    }

    /// Returns the mean rate over `elapsed` as text, counting at least one millisecond.
    fn rate(&self, elapsed: Duration) -> String {
        let millis = elapsed.as_millis().max(1);
        match self.unit {
            Unit::Items => {
                let scaled = u128::from(self.done) * 10_000 / millis;
                format!("{}.{}/s", scaled / 10, scaled % 10)
            }
            Unit::Bytes => {
                format!(
                    "{}/s",
                    format_bytes(clamp(u128::from(self.done) * 1000 / millis))
                )
            }
        }
    }

    /// Returns the bar and percent of a known total.
    fn bar(&self, total: u64) -> (String, u128) {
        let done = u128::from(self.done.min(total));
        let total = u128::from(total);
        let filled = (done * BAR_CELLS).checked_div(total).unwrap_or(BAR_CELLS);
        let percent = (done * 100).checked_div(total).unwrap_or(100);
        let filled = usize::try_from(filled).unwrap_or(0);
        let empty = usize::try_from(BAR_CELLS).unwrap_or(0) - filled;
        (
            format!("[{}{}]", "#".repeat(filled), ".".repeat(empty)),
            percent,
        )
    }

    /// Returns the time left at the mean rate, `None` before it can be told.
    fn eta(&self, total: u64, elapsed: Duration) -> Option<Duration> {
        if self.done >= total {
            return Some(Duration::ZERO);
        }
        if self.done == 0 {
            return None;
        }
        let left = u128::from(total - self.done);
        let millis = left * elapsed.as_millis() / u128::from(self.done);
        Some(Duration::from_millis(clamp(millis)))
    }

    /// Tells whether the step has a count to show, a total or anything counted.
    #[must_use]
    fn counts(&self) -> bool {
        self.total.is_some() || self.done > 0
    }

    /// Returns the spinner frame for `elapsed`.
    #[must_use]
    fn frame(elapsed: Duration) -> char {
        let frames = u128::try_from(SPINNER.len()).unwrap_or(1);
        let index = usize::try_from(elapsed.as_millis() / FRAME_MILLIS % frames).unwrap_or(0);
        SPINNER.get(index).copied().unwrap_or('-')
    }

    /// Returns the live line. A step with no count shows a spinner, the label and the elapsed
    /// time. A step with a count shows the label, the bar, percent and count when a total is
    /// known, the rate, the elapsed time and the ETA when a total is known.
    fn line(&self, elapsed: Duration) -> String {
        if !self.counts() {
            return format!(
                "{} {}  {}",
                Self::frame(elapsed),
                self.label,
                format_span(elapsed)
            );
        }
        let mut parts = vec![self.label.clone()];
        if let Some(total) = self.total {
            let (bar, percent) = self.bar(total);
            parts.push(bar);
            parts.push(format!("{percent}%"));
            parts.push(format!("{}/{}", self.count(self.done), self.count(total)));
        } else {
            parts.push(self.count(self.done));
        }
        parts.push(self.rate(elapsed));
        parts.push(format_span(elapsed));
        if let Some(total) = self.total {
            let eta = self
                .eta(total, elapsed)
                .map_or_else(|| "--".to_owned(), format_span);
            parts.push(format!("ETA {eta}"));
        }
        parts.join("  ")
    }

    /// Returns the line that stays when the step ends: the count, the elapsed time, the mean
    /// rate and the note, or only `done in` the elapsed time and the note for a step with no
    /// count.
    fn last_line(&self, elapsed: Duration, note: Option<&str>) -> String {
        let line = if self.counts() {
            format!(
                "{}: {} in {}, mean {}",
                self.label,
                self.count(self.done),
                format_span(elapsed),
                self.rate(elapsed),
            )
        } else {
            format!("{}: done in {}", self.label, format_span(elapsed))
        };
        with_note(line, note)
    }

    /// Returns the line that stays when the step fails: the elapsed time and the note.
    #[must_use]
    fn failed_line(&self, elapsed: Duration, note: Option<&str>) -> String {
        with_note(
            format!("{}: failed in {}", self.label, format_span(elapsed)),
            note,
        )
    }
}

/// Returns `line` with `note` after a dash, when there is one.
#[must_use]
fn with_note(mut line: String, note: Option<&str>) -> String {
    if let Some(note) = note {
        line.push_str(" - ");
        line.push_str(note);
    }
    line
}

/// Returns `text` with each control character as a space, so it stays on one line.
#[must_use]
fn one_line(text: &str) -> String {
    text.chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect()
}

/// Returns the start of `text` that fits `cells` terminal cells, counting a character that is
/// not ASCII as two so that wide text never wraps onto a second row.
#[must_use]
fn cut_cells(text: &str, cells: usize) -> String {
    let mut used = 0;
    text.chars()
        .take_while(|c| {
            used += if c.is_ascii() { 1 } else { 2 };
            used <= cells
        })
        .collect()
}

/// How a step shows itself before its last line.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum Mode {
    /// A spinner or bar line on a terminal, with the newest detail under it, redrawn in place.
    Redraw,
    /// A plain line at the start and one at the end, off a terminal.
    Plain,
    /// A plain line at the start, for each detail and at the end, from `-v`.
    Verbose,
    /// Nothing but a failed ending, as `-q` asks.
    Hidden,
}

/// Where a step's live line is.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum Line {
    /// Not on screen.
    Absent,
    /// Drawn on screen now.
    Drawn,
    /// Taken off the screen for other output and due back.
    Taken,
}

/// A live step and what it has put on the screen.
#[derive(Debug)]
struct Active {
    /// Id of the handle that owns this step.
    id: u64,
    /// The count and its wording.
    step: Step,
    /// When the step started.
    started: Instant,
    /// How the step shows itself.
    mode: Mode,
    /// Where the live line is.
    line: Line,
    /// When the line was last drawn.
    drawn_at: Option<Duration>,
    /// Rows the live line takes on screen, the cursor being on the last.
    rows: usize,
    /// The newest details, the oldest first.
    details: VecDeque<String>,
}

impl Active {
    /// Returns a step that has just started, with nothing on screen.
    fn new(id: u64, step: Step, mode: Mode) -> Self {
        Self {
            id,
            step,
            started: Instant::now(),
            mode,
            line: Line::Absent,
            drawn_at: None,
            rows: 0,
            details: VecDeque::new(),
        }
    }

    /// Returns the text that erases the rows on screen and leaves the cursor at the first one.
    #[must_use]
    fn rewind(&self) -> String {
        format!("{ERASE}{}", UP_ERASE.repeat(self.rows.saturating_sub(1)))
    }

    /// Returns the text that draws the live line, and the newest detail under it, over what is
    /// on screen, each cut to the width.
    fn draw(&mut self, elapsed: Duration, cols: usize) -> String {
        let width = cols.saturating_sub(1).max(1);
        let mut text = format!(
            "{}{}",
            self.rewind(),
            cut_cells(&self.step.line(elapsed), width)
        );
        self.rows = 1;
        if let Some(detail) = self.details.back() {
            text.push('\n');
            text.push_str(&cut_cells(detail, width));
            self.rows = 2;
        }
        self.line = Line::Drawn;
        self.drawn_at = Some(elapsed);
        text
    }

    /// Returns the text that shows the step has started, empty under `-q`.
    fn begin(&mut self, cols: usize) -> String {
        match self.mode {
            Mode::Hidden => String::new(),
            Mode::Redraw => self.draw(Duration::ZERO, cols),
            Mode::Plain | Mode::Verbose => format!("{}: started\n", self.step.label),
        }
    }

    /// Keeps `line` as the newest detail, and returns the text to write for it: a plain line
    /// from `-v`, nothing otherwise. The first detail adds a row, so it is due to be drawn at
    /// once.
    fn add_detail(&mut self, line: &str) -> String {
        let line = one_line(line);
        if self.details.is_empty() {
            self.drawn_at = None;
        }
        if self.details.len() == MAX_DETAILS {
            self.details.pop_front();
        }
        self.details.push_back(line.clone());
        if self.mode == Mode::Verbose {
            format!("{}: {line}\n", self.step.label)
        } else {
            String::new()
        }
    }

    /// Returns the text to write after the count or a detail changed, empty when nothing is due
    /// yet and always off a terminal.
    fn tick(&mut self, elapsed: Duration, cols: usize) -> String {
        let due = self
            .drawn_at
            .is_none_or(|at| elapsed.saturating_sub(at) >= DRAW_INTERVAL);
        if self.mode == Mode::Redraw && due {
            self.draw(elapsed, cols)
        } else {
            String::new()
        }
    }

    /// Returns the text to write when the timer wakes, empty when nothing is due or the line is
    /// off the screen for other output.
    fn pulse(&mut self, elapsed: Duration, cols: usize) -> String {
        if self.line == Line::Taken {
            return String::new();
        }
        self.tick(elapsed, cols)
    }

    /// Returns the text that takes the live line off the screen for other output.
    fn clear(&mut self) -> String {
        if self.line != Line::Drawn {
            return String::new();
        }
        self.line = Line::Taken;
        let text = self.rewind();
        self.rows = 0;
        text
    }

    /// Returns the text that puts back a line that [`Self::clear`] took off.
    fn redraw(&mut self, elapsed: Duration, cols: usize) -> String {
        if self.line == Line::Taken {
            self.draw(elapsed, cols)
        } else {
            String::new()
        }
    }

    /// Returns the text that takes a drawn line off the screen for the step's last line.
    fn leave(&mut self) -> String {
        let erase = if self.line == Line::Drawn {
            self.rewind()
        } else {
            String::new()
        };
        self.line = Line::Absent;
        self.rows = 0;
        erase
    }

    /// Returns the text that ends the step with its last line, empty under `-q`.
    fn end(&mut self, elapsed: Duration, note: Option<&str>) -> String {
        let erase = self.leave();
        if self.mode == Mode::Hidden {
            return erase;
        }
        format!("{erase}{}\n", self.step.last_line(elapsed, note))
    }

    /// Returns the text that ends the step as failed, shown even under `-q`: the failed line and
    /// the newest details, which `-v` printed already.
    fn fail(&mut self, elapsed: Duration, note: Option<&str>) -> String {
        let mut text = self.leave();
        text.push_str(&self.step.failed_line(elapsed, note));
        text.push('\n');
        if self.mode != Mode::Verbose {
            for detail in &self.details {
                text.push_str("  ");
                text.push_str(detail);
                text.push('\n');
            }
        }
        text
    }
}

/// Writes `text` to standard error at once, and nothing when dev is silent.
fn emit(text: &str) {
    if text.is_empty() || log::silent() {
        return;
    }
    let mut err = io::stderr().lock();
    let _ = err.write_all(text.as_bytes());
    let _ = err.flush();
}

/// Returns the width of the terminal, or a fallback.
fn columns() -> usize {
    crossterm::terminal::size()
        .ok()
        .map(|(cols, _)| usize::from(cols))
        .filter(|cols| *cols > 0)
        .unwrap_or(FALLBACK_COLS)
}

/// Locks the live step.
fn active() -> MutexGuard<'static, Option<Active>> {
    ACTIVE.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Redraws the step `id` every `interval` while it is live, so a step that stops counting still
/// shows time passing, and returns once that step ends. Writes go through `out` with the lock
/// held, so nothing lands after the step's last line.
fn run_timer(
    slot: &Mutex<Option<Active>>,
    wake: &Condvar,
    id: u64,
    interval: Duration,
    out: &(dyn Fn(&str) + Sync),
) {
    let mut guard = slot.lock().unwrap_or_else(PoisonError::into_inner);
    loop {
        if !guard.as_ref().is_some_and(|live| live.id == id) {
            return;
        }
        guard = wake
            .wait_timeout(guard, interval)
            .unwrap_or_else(PoisonError::into_inner)
            .0;
        let Some(live) = guard.as_mut().filter(|live| live.id == id) else {
            return;
        };
        let elapsed = live.started.elapsed();
        out(&live.pulse(elapsed, columns()));
    }
}

/// Takes the live line off the screen before other output, when a step is live.
pub fn suspend() {
    let text = active().as_mut().map(Active::clear);
    emit(&text.unwrap_or_default());
}

/// Puts the live line back after other output, when a step is live.
pub fn resume() {
    let mut guard = active();
    let text = guard.as_mut().map(|live| {
        let elapsed = live.started.elapsed();
        live.redraw(elapsed, columns())
    });
    drop(guard);
    emit(&text.unwrap_or_default());
}

/// Ends the live step without a last line and takes its line off the screen, as dev exits.
pub fn abandon() {
    let text = active().take().map(|mut live| live.clear());
    WAKE.notify_all();
    emit(&text.unwrap_or_default());
}

/// A step's handle.
#[derive(Debug)]
pub struct Handle {
    /// Id that tells this handle's step from another's.
    id: u64,
    /// Whether `finish` or `fail` ran.
    finished: bool,
}

luau_handle!(Handle, "Progress");

impl Handle {
    /// Raises when `finish` or `fail` already ran.
    fn check_open(&self) -> mlua::Result<()> {
        if self.finished {
            return Err(mlua::Error::runtime(
                "the progress handle is used after finish",
            ));
        }
        Ok(())
    }

    /// Changes the live step with `change`, which returns text to write first, then writes what
    /// is due.
    fn with_live(&self, change: impl FnOnce(&mut Active) -> String) -> mlua::Result<()> {
        // Find this handle's step and change it
        self.check_open()?;
        let mut guard = active();
        let live = guard
            .as_mut()
            .filter(|live| live.id == self.id)
            .ok_or_else(|| mlua::Error::runtime("the progress step is no longer live"))?;
        let mut text = change(live);

        // Work out what is due and write it with the lock released
        let elapsed = live.started.elapsed();
        let cols = if live.mode == Mode::Redraw {
            columns()
        } else {
            0
        };
        text.push_str(&live.tick(elapsed, cols));
        drop(guard);
        emit(&text);
        Ok(())
    }

    /// Changes the count of the live step with `change`, then writes what is due.
    fn with_step(&self, change: impl FnOnce(&mut Step)) -> mlua::Result<()> {
        self.with_live(|live| {
            change(&mut live.step);
            String::new()
        })
    }

    /// Ends the live step with the text `close` returns for its elapsed time.
    fn close(&mut self, close: impl FnOnce(&mut Active, Duration) -> String) -> mlua::Result<()> {
        self.check_open()?;
        self.finished = true;
        let mut guard = active();
        if guard.as_ref().is_none_or(|live| live.id != self.id) {
            return Err(mlua::Error::runtime("the progress step is no longer live"));
        }
        let Some(mut live) = guard.take() else {
            return Ok(());
        };
        drop(guard);
        WAKE.notify_all();
        let elapsed = live.started.elapsed();
        emit(&close(&mut live, elapsed));
        Ok(())
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        if self.finished {
            return;
        }
        let mut guard = active();
        if guard.as_ref().is_some_and(|live| live.id == self.id) {
            let text = guard.take().map(|mut live| live.clear());
            drop(guard);
            WAKE.notify_all();
            emit(&text.unwrap_or_default());
        }
    }
}

impl UserData for Handle {
    fn add_methods<M: UserDataMethods<Self>>(methods: &mut M) {
        methods.add_method_mut("update", |_, handle, done: u64| {
            handle.with_step(|step| step.done = done)
        });
        methods.add_method_mut("add", |_, handle, more: u64| {
            handle.with_step(|step| step.done = step.done.saturating_add(more))
        });
        methods.add_method_mut("detail", |_, handle, line: String| {
            handle.with_live(|live| live.add_detail(&line))
        });
        methods.add_method_mut("finish", |_, handle, note: Option<String>| {
            handle.close(|live, elapsed| live.end(elapsed, note.as_deref()))
        });
        methods.add_method_mut("fail", |_, handle, note: Option<String>| {
            handle.close(|live, elapsed| live.fail(elapsed, note.as_deref()))
        });
        methods.add_meta_method(MetaMethod::ToString, |_, _, ()| Ok("dev.progress handle"));
    }
}

/// Feeds a download's `done` and `total` to the step behind a handle, learning the total when
/// the step has none.
///
/// # Errors
///
/// Raises when `value` is not a progress handle, or the handle is finished.
pub fn feed(value: &AnyUserData, done: u64, total: Option<u64>) -> mlua::Result<()> {
    let handle = value.borrow::<Handle>()?;
    handle.with_step(|step| {
        step.done = done;
        if step.total.is_none() {
            step.total = total;
        }
    })
}

/// Tells whether `value` is a progress handle.
#[must_use]
pub fn is_handle(value: &Value) -> bool {
    value.as_userdata().is_some_and(|data| data.is::<Handle>())
}

native_fn! {
    /// Starts a step that shows its progress on standard error, and returns its handle. One
    /// step is live at a time.
    ///
    /// # Errors
    ///
    /// Raises when another step is live.
    pub fn start(_lua: &Lua, label: String, opts: Option<StartOptions>) -> mlua::Result<Handle> {
        // Resolve the options
        let (total, unit) = opts.map_or((None, Unit::Items), |opts| {
            (opts.total, opts.unit.unwrap_or(Unit::Items))
        });

        // Pick how the step shows itself
        let terminal = io::stderr().is_terminal()
            && std::env::var_os("TERM").is_none_or(|term| term != DUMB_TERM);
        let mode = match (log::enabled(LogLevel::Info), log::enabled(LogLevel::Debug), terminal) {
            (false, _, _) => Mode::Hidden,
            (true, true, _) => Mode::Verbose,
            (true, false, true) => Mode::Redraw,
            (true, false, false) => Mode::Plain,
        };

        // Claim the one live slot
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let step = Step { label, unit, total, done: 0 };
        let mut guard = active();
        if guard.is_some() {
            return Err(mlua::Error::runtime("another progress step is live"));
        }

        // Draw the first line with the lock released
        let mut live = Active::new(id, step, mode);
        let cols = if mode == Mode::Redraw { columns() } else { 0 };
        let text = live.begin(cols);
        *guard = Some(live);
        drop(guard);
        emit(&text);

        // Keep the line alive while no count arrives
        if mode == Mode::Redraw {
            let _ = thread::Builder::new()
                .name("progress".to_owned())
                .spawn(move || run_timer(&ACTIVE, &WAKE, id, TIMER_INTERVAL, &emit));
        }
        Ok(Handle { id, finished: false })
    }
}

/// Creates the `dev.progress` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    start::register(lua, NAME, &table)?;
    luau::value(
        "Progress",
        "update",
        "(self: Progress, done: number) -> ()".to_owned(),
        "Sets the count, and raises after `finish`.",
    );
    luau::value(
        "Progress",
        "add",
        "(self: Progress, more: number) -> ()".to_owned(),
        "Adds to the count, and raises after `finish`.",
    );
    luau::value(
        "Progress",
        "detail",
        "(self: Progress, line: string) -> ()".to_owned(),
        "Sets the newest detail, drawn under the step, and raises after `finish` or `fail`.",
    );
    luau::value(
        "Progress",
        "finish",
        "(self: Progress, note: string?) -> ()".to_owned(),
        "Ends the step with a last line that holds the note, and raises when called again.",
    );
    luau::value(
        "Progress",
        "fail",
        "(self: Progress, note: string?) -> ()".to_owned(),
        "Ends the step as failed with the note and the newest details, and raises when called again.",
    );
    Ok(table)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn step(unit: Unit, total: Option<u64>, done: u64) -> Step {
        Step {
            label: "copy".to_owned(),
            unit,
            total,
            done,
        }
    }

    fn secs(seconds: u64) -> Duration {
        Duration::from_secs(seconds)
    }

    fn live(mode: Mode) -> Active {
        Active::new(1, step(Unit::Bytes, Some(1000), 0), mode)
    }

    #[test]
    fn format_bytes_should_pick_b_kib_mib_or_gib() {
        assert_eq!(format_bytes(0), "0 B");
        assert_eq!(format_bytes(1023), "1023 B");
        assert_eq!(format_bytes(1024), "1.0 KiB");
        assert_eq!(format_bytes(1536), "1.5 KiB");
        assert_eq!(format_bytes(5 * 1024 * 1024), "5.0 MiB");
        assert_eq!(format_bytes(3 * 1024 * 1024 * 1024), "3.0 GiB");
        assert_eq!(format_bytes(2048 * 1024 * 1024 * 1024), "2048.0 GiB");
    }

    #[test]
    fn format_span_should_use_seconds_minutes_or_hours() {
        assert_eq!(format_span(secs(5)), "5s");
        assert_eq!(format_span(secs(65)), "1m05s");
        assert_eq!(format_span(secs(3723)), "1h02m03s");
    }

    #[test]
    fn line_should_hold_bar_percent_count_rate_elapsed_and_eta_for_a_known_total() {
        let state = step(Unit::Bytes, Some(4 * 1024 * 1024), 1024 * 1024);
        assert_eq!(
            state.line(secs(2)),
            "copy  [#####...............]  25%  1.0 MiB/4.0 MiB  512.0 KiB/s  2s  ETA 6s"
        );
    }

    #[test]
    fn line_should_leave_out_bar_percent_and_eta_without_a_total() {
        let state = step(Unit::Items, None, 30);
        assert_eq!(state.line(secs(10)), "copy  30  3.0/s  10s");
    }

    #[test]
    fn line_should_show_a_dash_eta_before_anything_is_done() {
        let state = step(Unit::Items, Some(10), 0);
        assert_eq!(
            state.line(secs(3)),
            "copy  [....................]  0%  0/10  0.0/s  3s  ETA --"
        );
    }

    #[test]
    fn line_should_show_a_spinner_the_label_and_the_elapsed_time_for_a_step_with_no_count() {
        let state = step(Unit::Items, None, 0);
        assert_eq!(state.line(secs(3)), "⠋ copy  3s");
        assert_eq!(state.line(Duration::from_millis(3100)), "⠙ copy  3s");
        assert_eq!(state.line(Duration::from_millis(4000)), "⠋ copy  4s");
    }

    #[test]
    fn line_should_stop_at_a_full_bar_when_the_count_passes_the_total() {
        let state = step(Unit::Items, Some(10), 12);
        assert!(state.line(secs(3)).contains("[####################]  100%"));
    }

    #[test]
    fn line_should_name_a_zero_total_done() {
        let state = step(Unit::Items, Some(0), 0);
        assert!(state.line(secs(1)).contains("100%"));
    }

    #[test]
    fn last_line_should_hold_count_elapsed_mean_rate_and_note() {
        let state = step(Unit::Bytes, Some(2048), 2048);
        assert_eq!(
            state.last_line(secs(2), Some("copied")),
            "copy: 2.0 KiB in 2s, mean 1.0 KiB/s - copied"
        );
        assert_eq!(
            state.last_line(secs(2), None),
            "copy: 2.0 KiB in 2s, mean 1.0 KiB/s"
        );
    }

    #[test]
    fn last_line_should_leave_out_count_and_rate_for_a_step_with_no_count() {
        let state = step(Unit::Items, None, 0);
        assert_eq!(state.last_line(secs(2), None), "copy: done in 2s");
        assert_eq!(
            state.last_line(secs(2), Some("copied")),
            "copy: done in 2s - copied"
        );
    }

    #[test]
    fn failed_line_should_hold_the_elapsed_time_and_the_note() {
        let state = step(Unit::Items, None, 7);
        assert_eq!(
            state.failed_line(secs(65), Some("boom")),
            "copy: failed in 1m05s - boom"
        );
        assert_eq!(state.failed_line(secs(1), None), "copy: failed in 1s");
    }

    #[test]
    fn one_line_should_turn_control_characters_into_spaces() {
        assert_eq!(one_line("a\nb\r\x1b[2Kc"), "a b  [2Kc");
    }

    #[test]
    fn tick_should_draw_at_once_and_at_most_ten_times_a_second_on_a_terminal() {
        let mut state = live(Mode::Redraw);
        assert!(state.tick(Duration::ZERO, 80).starts_with(ERASE));
        assert_eq!(state.tick(Duration::from_millis(99), 80), "");
        assert!(
            state
                .tick(Duration::from_millis(100), 80)
                .starts_with(ERASE)
        );
    }

    #[test]
    fn tick_should_cut_the_line_to_the_terminal_width() {
        let mut state = live(Mode::Redraw);
        let drawn = state.tick(Duration::ZERO, 12);
        assert_eq!(drawn.strip_prefix(ERASE).unwrap().chars().count(), 11);
    }

    #[test]
    fn begin_should_print_one_plain_line_with_no_control_codes_off_a_terminal() {
        for mode in [Mode::Plain, Mode::Verbose] {
            let mut state = live(mode);
            assert_eq!(state.begin(0), "copy: started\n");
        }
    }

    #[test]
    fn begin_should_draw_on_a_terminal_and_show_nothing_under_quiet() {
        assert!(live(Mode::Redraw).begin(80).starts_with(ERASE));
        assert_eq!(live(Mode::Hidden).begin(80), "");
    }

    #[test]
    fn tick_should_write_nothing_off_a_terminal_however_long_the_step_runs() {
        for mode in [Mode::Plain, Mode::Verbose] {
            let mut state = live(mode);
            state.begin(0);
            assert_eq!(state.tick(secs(30), 0), "");
            assert_eq!(state.tick(secs(3600), 0), "");
            assert_eq!(state.pulse(secs(7200), 0), "");
        }
    }

    #[test]
    fn draw_should_put_the_newest_detail_on_a_line_under_the_label() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        assert_eq!(state.begin(80), format!("{ERASE}⠋ copy  0s"));
        state.add_detail("first");
        state.add_detail("second");
        let drawn = state.draw(secs(1), 80);
        assert_eq!(drawn, format!("{ERASE}⠋ copy  1s\nsecond"));
        assert_eq!(state.rows, 2);
    }

    #[test]
    fn tick_should_draw_the_first_detail_at_once_and_later_ones_at_the_draw_interval() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.begin(80);
        state.add_detail("first");
        assert!(
            state
                .tick(Duration::from_millis(1), 80)
                .ends_with("\nfirst")
        );
        state.add_detail("second");
        assert_eq!(state.tick(Duration::from_millis(2), 80), "");
        assert!(state.tick(secs(1), 80).ends_with("\nsecond"));
    }

    #[test]
    fn draw_should_cut_the_detail_to_the_terminal_width() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("abcdefghijklmnop");
        let drawn = state.draw(Duration::ZERO, 8);
        assert!(drawn.ends_with("\nabcdefg"), "{drawn:?}");
    }

    #[test]
    fn draw_should_cut_wide_text_by_cells_so_it_never_wraps() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("世界世界世界");
        let drawn = state.draw(Duration::ZERO, 8);
        assert!(drawn.ends_with("\n世界世"), "{drawn:?}");
    }

    #[test]
    fn clear_should_erase_both_rows_and_leave_the_cursor_on_the_first() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("detail");
        state.draw(Duration::ZERO, 80);
        assert_eq!(state.clear(), format!("{ERASE}{UP_ERASE}"));
        assert_eq!(state.rows, 0);
        assert!(state.redraw(secs(1), 80).starts_with(ERASE));
    }

    #[test]
    fn draw_should_rewind_both_rows_before_it_draws_again() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("detail");
        state.draw(Duration::ZERO, 80);
        let again = state.draw(secs(1), 80);
        assert!(
            again.starts_with(&format!("{ERASE}{UP_ERASE}")),
            "{again:?}"
        );
    }

    #[test]
    fn end_should_erase_both_rows_before_the_last_line() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("detail");
        state.draw(Duration::ZERO, 80);
        assert_eq!(
            state.end(secs(2), None),
            format!("{ERASE}{UP_ERASE}copy: done in 2s\n")
        );
    }

    #[test]
    fn add_detail_should_keep_the_newest_ten_and_print_nothing_below_v() {
        let mut state = live(Mode::Plain);
        for number in 1..=12 {
            assert_eq!(state.add_detail(&format!("d{number}")), "");
        }
        let kept: Vec<&str> = state.details.iter().map(String::as_str).collect();
        assert_eq!(
            kept,
            [
                "d3", "d4", "d5", "d6", "d7", "d8", "d9", "d10", "d11", "d12"
            ]
        );
    }

    #[test]
    fn add_detail_should_print_each_detail_once_under_v() {
        let mut state = live(Mode::Verbose);
        assert_eq!(state.add_detail("one"), "copy: one\n");
        assert_eq!(state.add_detail("two\nlines"), "copy: two lines\n");
    }

    #[test]
    fn fail_should_print_the_failed_line_and_the_newest_details_in_every_mode_but_v() {
        for mode in [Mode::Plain, Mode::Hidden] {
            let mut state = live(mode);
            state.add_detail("one");
            state.add_detail("two");
            assert_eq!(
                state.fail(secs(2), Some("boom")),
                "copy: failed in 2s - boom\n  one\n  two\n"
            );
        }
    }

    #[test]
    fn fail_should_erase_the_drawn_rows_first_on_a_terminal() {
        let mut state = Active::new(1, step(Unit::Items, None, 0), Mode::Redraw);
        state.add_detail("one");
        state.draw(Duration::ZERO, 80);
        assert_eq!(
            state.fail(secs(2), None),
            format!("{ERASE}{UP_ERASE}copy: failed in 2s\n  one\n")
        );
    }

    #[test]
    fn fail_should_not_repeat_the_details_that_v_printed() {
        let mut state = live(Mode::Verbose);
        state.add_detail("one");
        assert_eq!(
            state.fail(secs(2), Some("boom")),
            "copy: failed in 2s - boom\n"
        );
    }

    #[test]
    fn pulse_should_leave_a_line_that_was_taken_off_the_screen_alone() {
        let mut state = live(Mode::Redraw);
        state.tick(Duration::ZERO, 80);
        state.clear();
        assert_eq!(state.pulse(secs(5), 80), "");
        state.redraw(secs(5), 80);
        assert!(state.pulse(secs(6), 80).starts_with(ERASE));
    }

    fn aged(id: u64) -> Active {
        let mut state = Active::new(id, step(Unit::Items, None, 0), Mode::Redraw);
        state.started = Instant::now()
            .checked_sub(secs(31))
            .expect("the monotonic clock is older than 31 seconds");
        state
    }

    #[test]
    fn run_timer_should_redraw_a_step_on_a_terminal_that_never_updates() {
        // A step that started 31 seconds ago and never counted
        let slot = Mutex::new(Some(aged(1)));
        let wake = Condvar::new();
        let seen = Mutex::new(Vec::new());
        let out = |text: &str| seen.lock().unwrap().push(text.to_owned());

        // Run the timer until it prints, then end the step
        thread::scope(|scope| {
            scope.spawn(|| run_timer(&slot, &wake, 1, Duration::from_millis(5), &out));
            let deadline = Instant::now() + secs(10);
            while seen.lock().unwrap().iter().all(|text| text.is_empty())
                && Instant::now() < deadline
            {
                thread::sleep(Duration::from_millis(5));
            }
            slot.lock().unwrap().take();
            wake.notify_all();
        });

        // Expect every write to draw the spinner line over the one on screen
        let lines: Vec<String> = seen
            .into_inner()
            .unwrap()
            .into_iter()
            .filter(|text| !text.is_empty())
            .collect();
        assert!(!lines.is_empty(), "{lines:?}");
        assert!(
            lines
                .iter()
                .all(|text| text.starts_with(ERASE) && text.ends_with(" copy  31s")),
            "{lines:?}"
        );
    }

    #[test]
    fn run_timer_should_write_nothing_for_a_step_replaced_while_it_waits() {
        // A young step, so the timer has nothing to print for it
        let slot = Mutex::new(Some(live(Mode::Redraw)));
        let wake = Condvar::new();
        let seen = Mutex::new(Vec::new());
        let out = |text: &str| seen.lock().unwrap().push(text.to_owned());

        // Swap in an overdue step with another id as the timer starts or waits, with no wake
        thread::scope(|scope| {
            scope.spawn(|| run_timer(&slot, &wake, 1, Duration::from_millis(100), &out));
            *slot.lock().unwrap() = Some(aged(2));
        });

        // Expect the timer to have returned without writing for the new step, however it ran
        assert!(seen.into_inner().unwrap().is_empty());
    }

    #[test]
    fn tick_should_show_nothing_under_quiet() {
        let mut state = live(Mode::Hidden);
        assert_eq!(state.tick(Duration::ZERO, 80), "");
        assert_eq!(state.tick(secs(60), 80), "");
    }

    #[test]
    fn clear_and_redraw_should_keep_other_output_off_the_live_line() {
        let mut state = live(Mode::Redraw);
        state.tick(Duration::ZERO, 80);
        assert_eq!(state.clear(), ERASE);
        assert_eq!(state.clear(), "");
        assert!(state.redraw(secs(1), 80).starts_with(ERASE));
        assert_eq!(state.redraw(secs(1), 80), "");
    }

    #[test]
    fn clear_should_do_nothing_when_no_line_is_drawn() {
        let mut state = live(Mode::Plain);
        assert_eq!(state.clear(), "");
        assert_eq!(state.redraw(secs(1), 80), "");
        let mut quiet = live(Mode::Hidden);
        assert_eq!(quiet.clear(), "");
    }

    #[test]
    fn end_should_not_erase_a_line_that_was_taken_off_the_screen() {
        let mut state = live(Mode::Redraw);
        state.tick(Duration::ZERO, 80);
        state.clear();
        let last = state.end(secs(1), None);
        assert!(last.starts_with("copy: "), "{last:?}");
    }

    #[test]
    fn end_should_leave_one_plain_line_off_a_terminal() {
        let mut state = live(Mode::Plain);
        let last = state.end(secs(1), Some("ok"));
        assert!(
            !last.contains('\x1b') && last.ends_with("- ok\n"),
            "{last:?}"
        );
    }

    #[test]
    fn rate_should_not_divide_by_zero_before_any_time_has_passed() {
        let state = step(Unit::Items, None, 3);
        assert_eq!(state.rate(Duration::ZERO), "3000.0/s");
    }

    #[test]
    fn end_should_erase_a_drawn_line_and_leave_one_last_line_but_none_under_quiet() {
        let mut state = live(Mode::Redraw);
        state.tick(Duration::ZERO, 80);
        let last = state.end(secs(3), Some("ok"));
        assert!(
            last.starts_with(ERASE) && last.ends_with("- ok\n"),
            "{last:?}"
        );
        assert_eq!(live(Mode::Hidden).end(secs(3), None), "");
    }
}
