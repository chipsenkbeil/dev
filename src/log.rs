use std::collections::VecDeque;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use crate::native_enum;
use crate::runtime::write_err;

/// Highest verbosity, `-vvvv`.
pub const MAX_VERBOSITY: u8 = 4;

/// Verbosity from which every spawn is logged, `-vv`.
pub const SPAWN_VERBOSITY: u8 = 2;

/// Verbosity from which every native call is traced and `.sh` commands run under `bash -x`, `-vvv`.
pub const NATIVE_CALL_VERBOSITY: u8 = 3;

/// Verbosity from which calls between Luau modules are traced, `-vvvv`.
pub const MODULE_CALL_VERBOSITY: u8 = 4;

/// How many `-q` levels ask for silence, as `-qq`, a second `-q` or `--silent` do.
const SILENT_QUIETS: usize = 2;

/// How many lines `-q` holds back for a failure, the newest ones.
pub const HELD_LINES: usize = 40;

/// Values of `VERBOSE` that turn verbosity off.
const QUIET_VALUES: [&str; 3] = ["", "no", "false"];

/// Verbosity of the running dev, from 0 to [`MAX_VERBOSITY`].
static VERBOSITY: AtomicU8 = AtomicU8::new(0);

/// Whether `-q` asked for errors only.
static QUIET: AtomicBool = AtomicBool::new(false);

/// Whether `-qq` or `--silent` asked for no byte on either stream.
static SILENT: AtomicBool = AtomicBool::new(false);

/// The lines `-q` hid, kept for a failure that wrote no error line.
static HELD: Mutex<Held> = Mutex::new(Held::EMPTY);

/// The verbosity words dev was started with, kept so a command can take some back.
static WORDS: Mutex<LogWords> = Mutex::new(LogWords::EMPTY);

native_enum! {
    /// Severity of a log line, from the most to the least severe.
    pub enum LogLevel {
        /// A failure, shown even under `-q`.
        Error = "error",
        /// Something likely wrong that did not stop dev.
        Warn = "warn",
        /// Progress shown by default.
        Info = "info",
        /// Detail shown from `-v`.
        Debug = "debug",
        /// Fine detail shown from `-vv`.
        Trace = "trace",
    }
}

impl LogLevel {
    /// Returns the level's rank, 0 for the most severe.
    #[must_use]
    pub fn rank(self) -> u8 {
        match self {
            Self::Error => 0,
            Self::Warn => 1,
            Self::Info => 2,
            Self::Debug => 3,
            Self::Trace => 4,
        }
    }

    /// Returns the text a line of this level starts with.
    #[must_use]
    pub fn prefix(self) -> &'static str {
        match self {
            Self::Error => "error: ",
            Self::Warn => "warning: ",
            Self::Info => "",
            Self::Debug => "debug: ",
            Self::Trace => "+ ",
        }
    }
}

/// The verbosity of a run, whether only errors are shown and whether nothing is.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct Verbosity {
    /// From 0 to [`MAX_VERBOSITY`], and 0 when silent.
    pub level: u8,
    /// Whether `-q` asked for errors only, which silence implies.
    pub quiet: bool,
    /// Whether `-qq` or `--silent` asked for no byte on either stream.
    pub silent: bool,
}

impl Verbosity {
    /// Returns the verbosity of `level` and `quiet`, which is never silent.
    #[must_use]
    pub const fn new(level: u8, quiet: bool) -> Self {
        Self {
            level,
            quiet,
            silent: false,
        }
    }

    /// Returns the verbosity that writes nothing.
    #[must_use]
    pub const fn silent() -> Self {
        Self {
            level: 0,
            quiet: true,
            silent: true,
        }
    }
}

/// What one verbosity word asks for.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct WordEffect {
    /// How many levels of `-v` it adds.
    pub verbose: usize,
    /// How many levels of `-q` it adds, where two or more ask for silence.
    pub quiet: usize,
}

impl WordEffect {
    /// A word that adds `verbose` levels of `-v`.
    #[must_use]
    const fn verbose(verbose: usize) -> Self {
        Self { verbose, quiet: 0 }
    }

    /// A word that adds `quiet` levels of `-q`.
    #[must_use]
    const fn quiet(quiet: usize) -> Self {
        Self { verbose: 0, quiet }
    }
}

/// The lines `-q` hid, the newest [`HELD_LINES`] of them, and whether an error line was written.
struct Held {
    /// The newest hidden lines, oldest first, each with its newline.
    lines: VecDeque<String>,
    /// How many older hidden lines fell off the front.
    dropped: usize,
    /// Whether an error line was written, which a failure then needs no replay for.
    errored: bool,
}

impl Held {
    /// Nothing held.
    const EMPTY: Self = Self {
        lines: VecDeque::new(),
        dropped: 0,
        errored: false,
    };

    /// Keeps `line`, dropping the oldest held line when [`HELD_LINES`] are held already.
    fn hold(&mut self, line: String) {
        if self.lines.len() == HELD_LINES {
            self.lines.pop_front();
            self.dropped += 1;
        }
        self.lines.push_back(line);
    }

    /// Empties the hold and returns what a failure that wrote no error line prints: one line
    /// counting the dropped ones when any fell off, then the held lines.
    fn replay(&mut self) -> Option<String> {
        let lines = std::mem::take(&mut self.lines);
        let dropped = std::mem::take(&mut self.dropped);
        if self.errored || lines.is_empty() {
            return None;
        }
        let mut text = String::new();
        if dropped > 0 {
            let noun = if dropped == 1 { "line" } else { "lines" };
            text.push_str(&format!(
                "Dev dropped {dropped} older {noun} that -q held back.\n"
            ));
        }
        text.extend(lines);
        Some(text)
    }
}

/// The verbosity words of a command line and the `VERBOSE` value they fall back to.
#[derive(Debug)]
struct LogWords {
    /// Words before the first command word.
    leading: Vec<String>,
    /// Words stripped after the first command word, in order.
    stripped: Vec<String>,
    /// Value of `VERBOSE`.
    env: Option<String>,
}

impl LogWords {
    /// No words and no `VERBOSE`.
    const EMPTY: Self = Self {
        leading: Vec::new(),
        stripped: Vec::new(),
        env: None,
    };
}

/// Returns what a word asks for, or `None` for any other word.
///
/// `-v`, `-vv` and longer runs add one level of verbosity per `v`, and `--verbose` adds one. `-q`
/// and `--quiet` add one level of quiet, `-qq` and longer runs add one per `q`, and `--silent`
/// adds two. Two levels of quiet are silence.
#[must_use]
pub fn word_effect(word: &str) -> Option<WordEffect> {
    match word {
        "--verbose" => return Some(WordEffect::verbose(1)),
        "--quiet" => return Some(WordEffect::quiet(1)),
        "--silent" => return Some(WordEffect::quiet(SILENT_QUIETS)),
        _ => {}
    }
    let letters = word.strip_prefix('-')?;
    let run_of = |letter: u8| !letters.is_empty() && letters.bytes().all(|byte| byte == letter);
    if run_of(b'v') {
        Some(WordEffect::verbose(letters.len()))
    } else if run_of(b'q') {
        Some(WordEffect::quiet(letters.len()))
    } else {
        None
    }
}

/// Returns the verbosity, quiet and silence that `words` ask for.
///
/// With no `-v` or `-q` word the verbosity is the `VERBOSE` value: a number, 1 for any other text,
/// 0 for empty, `no` or `false`. Both are capped at [`MAX_VERBOSITY`]. Silence wins over both.
#[must_use]
pub fn verbosity_of<'a>(words: impl IntoIterator<Item = &'a str>, env: Option<&str>) -> Verbosity {
    let (mut count, mut quiets) = (0_usize, 0_usize);
    for effect in words.into_iter().filter_map(word_effect) {
        count = count.saturating_add(effect.verbose);
        quiets = quiets.saturating_add(effect.quiet);
    }
    if quiets >= SILENT_QUIETS {
        return Verbosity::silent();
    }
    let quiet = quiets > 0;
    let level = match (count, env) {
        (0, _) if quiet => 0,
        (0, None) => 0,
        (0, Some(value)) if QUIET_VALUES.contains(&value) => 0,
        (0, Some(value)) if !value.bytes().all(|byte| byte.is_ascii_digit()) => 1,
        (0, Some(value)) => value.parse::<usize>().unwrap_or(usize::MAX),
        (count, _) => count,
    };
    let capped = u8::try_from(level.min(usize::from(MAX_VERBOSITY))).unwrap_or(MAX_VERBOSITY);
    Verbosity::new(capped, quiet)
}

/// Sets the verbosity from the command line's verbosity words and returns it with quiet.
pub fn start(leading: Vec<String>, stripped: Vec<String>, env: Option<String>) -> Verbosity {
    let mut words = WORDS.lock().unwrap_or_else(PoisonError::into_inner);
    *words = LogWords {
        leading,
        stripped,
        env,
    };
    take_effect(&words, &[])
}

/// Gives the stripped words at the 1-based `indexes` back to the command, and returns the
/// verbosity and quiet the remaining words ask for, which take effect at once.
pub fn retake(indexes: &[usize]) -> Verbosity {
    let words = WORDS.lock().unwrap_or_else(PoisonError::into_inner);
    take_effect(&words, indexes)
}

/// Sets and returns the verbosity and quiet that `words` ask for without the stripped words at
/// the 1-based `retaken` indexes.
fn take_effect(words: &LogWords, retaken: &[usize]) -> Verbosity {
    let kept = words
        .stripped
        .iter()
        .enumerate()
        .filter(|(index, _)| !retaken.contains(&(index + 1)))
        .map(|(_, word)| word);
    let all = words.leading.iter().chain(kept).map(String::as_str);
    let verbosity = verbosity_of(all, words.env.as_deref());
    set_verbosity(verbosity);
    verbosity
}

/// Sets the verbosity, capped at [`MAX_VERBOSITY`], whether only errors are shown and whether
/// nothing is.
pub fn set_verbosity(verbosity: Verbosity) {
    VERBOSITY.store(verbosity.level.min(MAX_VERBOSITY), Ordering::Relaxed);
    QUIET.store(verbosity.quiet, Ordering::Relaxed);
    SILENT.store(verbosity.silent, Ordering::Relaxed);
}

/// Returns whether `-qq` or `--silent` asked for no byte on either stream.
#[must_use]
pub fn silent() -> bool {
    SILENT.load(Ordering::Relaxed)
}

/// Returns the verbosity, from 0 to [`MAX_VERBOSITY`].
#[must_use]
pub fn verbosity() -> u8 {
    VERBOSITY.load(Ordering::Relaxed)
}

/// Returns the least severe level shown: error under `-q`, info by default, debug at `-v` and
/// trace from `-vv`. A `-v` given with `-q` wins.
#[must_use]
pub fn threshold() -> LogLevel {
    match verbosity() {
        0 if QUIET.load(Ordering::Relaxed) => LogLevel::Error,
        0 => LogLevel::Info,
        1 => LogLevel::Debug,
        _ => LogLevel::Trace,
    }
}

/// Returns whether a line of `level` is shown, which nothing is when silent.
#[must_use]
pub fn enabled(level: LogLevel) -> bool {
    !silent() && level.rank() <= threshold().rank()
}

/// Writes `message` to stderr with the level's prefix when `level` is shown.
pub fn write(level: LogLevel, message: &str) {
    emit(level, format!("{}{message}\n", level.prefix()));
}

/// Writes `message` to stderr as it is when `level` is shown, with no prefix.
///
/// Under `-q` an info or warning line is held for [`replay_held`] instead of lost.
pub fn line(level: LogLevel, message: &str) {
    emit(level, format!("{message}\n"));
}

/// Shows `text` when `level` is shown, notes an error, and holds a line `-q` hid.
fn emit(level: LogLevel, text: String) {
    if silent() {
        return;
    }
    let mut held = HELD.lock().unwrap_or_else(PoisonError::into_inner);
    if level == LogLevel::Error {
        held.errored = true;
    }
    if enabled(level) {
        drop(held);
        write_err(text.as_bytes());
    } else if QUIET.load(Ordering::Relaxed) && matches!(level, LogLevel::Info | LogLevel::Warn) {
        held.hold(text);
    }
}

/// Notes that an error line was written another way, so a failure needs no replay.
pub fn mark_error() {
    HELD.lock().unwrap_or_else(PoisonError::into_inner).errored = true;
}

/// Prints the lines `-q` held back when dev ends with a non-zero `code` and wrote no error line.
///
/// It prints one line first that counts the older lines dropped, when any were.
pub fn replay_held(code: i32) {
    let text = HELD.lock().unwrap_or_else(PoisonError::into_inner).replay();
    if code != 0
        && let Some(text) = text
    {
        write_err(text.as_bytes());
    }
}

/// Returns whether each spawn is logged, from `-vv`.
#[must_use]
pub fn spawns() -> bool {
    verbosity() >= SPAWN_VERBOSITY
}

/// Logs one finished spawn: its words, folder, exit code (`None` when a signal ended it) and time.
pub fn spawn(argv: &[String], dir: &Path, code: Option<i32>, elapsed: Duration) {
    if !spawns() {
        return;
    }
    let words: Vec<String> = argv.iter().map(|word| quote(word)).collect();
    let end = code.map_or_else(|| "no exit code".to_owned(), |code| format!("exit {code}"));
    let line = format!(
        "({}) {}: {end} in {:.3}s",
        dir.display(),
        words.join(" "),
        elapsed.as_secs_f64(),
    );
    write(LogLevel::Trace, &line);
}

/// Returns whether `.sh` commands run under `bash -x`, from `-vvv`.
#[must_use]
pub fn xtrace() -> bool {
    verbosity() >= NATIVE_CALL_VERBOSITY
}

/// Traces a call of native function `dev.MODULE.NAME`, from `-vvv`.
///
/// A handle type's record module (`Process`, `Writer` or `Reader`) traces under the module that
/// owns the handle, as `os.proc` or `os.stream`.
pub fn native_call(module: &str, name: &str) {
    if verbosity() >= NATIVE_CALL_VERBOSITY {
        let module = match module {
            "Process" | "_exit" => "os.proc",
            "Writer" | "Reader" => "os.stream",
            other => other,
        };
        write_err(format!("+ dev.{module}.{name}\n").as_bytes());
    }
}

/// Returns whether calls between Luau modules are traced, from `-vvvv`.
#[must_use]
pub fn module_calls() -> bool {
    verbosity() >= MODULE_CALL_VERBOSITY
}

/// Traces a call of the Luau module function `name`, such as `dev.board.pomb.fetch`, from `-vvvv`.
pub fn module_call(name: &str) {
    if module_calls() {
        write_err(format!("+ {name}\n").as_bytes());
    }
}

/// Returns `word` as a shell would need it typed: bare when safe, else single-quoted.
#[must_use]
fn quote(word: &str) -> String {
    let safe = |byte: u8| byte.is_ascii_alphanumeric() || b"_./:=@%+,-".contains(&byte);
    if !word.is_empty() && word.bytes().all(safe) {
        return word.to_owned();
    }
    format!("'{}'", word.replace('\'', r"'\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn word_effect_should_read_each_verbosity_word() {
        assert_eq!(word_effect("-v"), Some(WordEffect::verbose(1)));
        assert_eq!(word_effect("-vvv"), Some(WordEffect::verbose(3)));
        assert_eq!(word_effect("--verbose"), Some(WordEffect::verbose(1)));
        assert_eq!(word_effect("-q"), Some(WordEffect::quiet(1)));
        assert_eq!(word_effect("--quiet"), Some(WordEffect::quiet(1)));
        assert_eq!(word_effect("-qq"), Some(WordEffect::quiet(2)));
        assert_eq!(word_effect("--silent"), Some(WordEffect::quiet(2)));
        assert_eq!(word_effect("-vq"), None);
        assert_eq!(word_effect("-qv"), None);
        assert_eq!(word_effect("-"), None);
        assert_eq!(word_effect("v"), None);
    }

    #[test]
    fn verbosity_of_should_count_words_and_fall_back_to_verbose() {
        assert_eq!(verbosity_of(["-v", "-vv"], None), Verbosity::new(3, false));
        assert_eq!(
            verbosity_of(["-vvvvvv"], None),
            Verbosity::new(MAX_VERBOSITY, false)
        );
        assert_eq!(verbosity_of(["-q"], Some("2")), Verbosity::new(0, true));
        assert_eq!(verbosity_of(["-v"], Some("4")), Verbosity::new(1, false));
        for words in [
            vec!["-qq"],
            vec!["-q", "-q"],
            vec!["--silent"],
            vec!["-q", "--quiet"],
        ] {
            assert_eq!(
                verbosity_of(words.iter().copied(), None),
                Verbosity::silent(),
                "{words:?}"
            );
        }
        assert_eq!(
            verbosity_of(["-vvv", "--silent"], Some("4")),
            Verbosity::silent()
        );
        assert_eq!(verbosity_of(["-q"], None), Verbosity::new(0, true));
        assert_eq!(verbosity_of([], Some("3")), Verbosity::new(3, false));
        assert_eq!(
            verbosity_of([], Some("99999999999999999999999")),
            Verbosity::new(MAX_VERBOSITY, false)
        );
        assert_eq!(verbosity_of([], Some("yes")), Verbosity::new(1, false));
        assert_eq!(verbosity_of([], Some("1.5")), Verbosity::new(1, false));
        for quiet in ["", "no", "false", "0"] {
            assert_eq!(
                verbosity_of([], Some(quiet)),
                Verbosity::new(0, false),
                "{quiet}"
            );
        }
    }

    #[test]
    fn retake_should_count_only_the_stripped_words_the_command_left() {
        let words = |text: &str| text.split_whitespace().map(str::to_owned).collect();
        assert_eq!(
            start(words("-v"), words("-q -vv"), None),
            Verbosity::new(3, true)
        );
        assert_eq!(retake(&[2]), Verbosity::new(1, true));
        assert_eq!(threshold(), LogLevel::Debug);
        assert_eq!(retake(&[1, 2]), Verbosity::new(1, false));
        assert_eq!(retake(&[]), Verbosity::new(3, true));
        assert_eq!(
            start(Vec::new(), words("-q"), Some("2".to_owned())),
            Verbosity::new(0, true)
        );
        assert_eq!(threshold(), LogLevel::Error);
        assert_eq!(retake(&[1]), Verbosity::new(2, false));
        assert_eq!(threshold(), LogLevel::Trace);
        set_verbosity(Verbosity::new(0, false));
    }

    #[test]
    fn quote_should_leave_safe_words_bare_and_quote_the_rest() {
        assert_eq!(quote("cargo"), "cargo");
        assert_eq!(quote("--x=a/b.c"), "--x=a/b.c");
        assert_eq!(quote("a b"), "'a b'");
        assert_eq!(quote("it's"), r"'it'\''s'");
        assert_eq!(quote(""), "''");
    }

    #[test]
    fn level_rank_should_order_from_error_to_trace() {
        let levels = [
            LogLevel::Error,
            LogLevel::Warn,
            LogLevel::Info,
            LogLevel::Debug,
        ];
        for pair in levels.windows(2) {
            assert!(pair[0].rank() < pair[1].rank());
        }
        assert!(LogLevel::Debug.rank() < LogLevel::Trace.rank());
    }

    #[test]
    fn held_should_keep_the_newest_lines_and_count_the_older_ones_dropped() {
        let mut held = Held::EMPTY;
        for number in 1..=HELD_LINES + 5 {
            held.hold(format!("line {number}\n"));
        }
        let text = held.replay().expect("a replay");
        let mut lines = text.lines();
        assert_eq!(
            lines.next(),
            Some("Dev dropped 5 older lines that -q held back.")
        );
        assert_eq!(lines.next(), Some("line 6"));
        assert_eq!(lines.last(), Some("line 45"));
        assert_eq!(text.lines().count(), HELD_LINES + 1);
        assert!(held.replay().is_none());
    }

    #[test]
    fn held_should_say_nothing_of_drops_when_none_fell_off_and_name_one_in_the_singular() {
        let mut held = Held::EMPTY;
        held.hold("a\n".to_owned());
        assert_eq!(held.replay().as_deref(), Some("a\n"));
        for number in 0..=HELD_LINES {
            held.hold(format!("{number}\n"));
        }
        let text = held.replay().expect("a replay");
        assert!(
            text.starts_with("Dev dropped 1 older line that -q held back.\n1\n"),
            "{text}"
        );
    }

    #[test]
    fn held_should_replay_nothing_once_an_error_line_was_written() {
        let mut held = Held::EMPTY;
        held.hold("a\n".to_owned());
        held.errored = true;
        assert!(held.replay().is_none());
    }
}
