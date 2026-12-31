use std::sync::{Mutex, MutexGuard, PoisonError};

/// Signal number of SIGHUP.
pub const HUP: i32 = 1;

/// Signal number of SIGINT.
pub const INT: i32 = 2;

/// Signal number of SIGQUIT.
pub const QUIT: i32 = 3;

/// Signal number of SIGKILL.
pub const KILL: i32 = 9;

/// Signal number of SIGPIPE.
pub const PIPE: i32 = 13;

/// Signal number of SIGTERM.
pub const TERM: i32 = 15;

/// The foreground child a signal is forwarded to, and the signal that came before there was one.
static FOREGROUND: Mutex<State> = Mutex::new(State::new());

/// A signal that came while no child was in the foreground.
#[cfg(unix)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
struct Parked {
    /// Number of the signal.
    signal: i32,
    /// Who delivered it.
    sender: Sender,
    /// How many interrupts Luau had raised when it was kept.
    raises: usize,
}

/// A signal to pass on to a child.
#[cfg(unix)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
struct Forward {
    /// Child that gets the signal.
    pid: i32,
    /// Whether that child leads its own process group.
    own_group: bool,
    /// Number of the signal.
    signal: i32,
    /// Who delivered it.
    sender: Sender,
}

/// What the signal thread and the thread that starts a child agree on, under one lock.
#[derive(Debug)]
struct State {
    /// The foreground child, 0 for none.
    pid: i32,
    /// Whether the foreground child leads its own process group.
    own_group: bool,
    /// The last signal that found no foreground child while the interrupt was pending.
    #[cfg(unix)]
    parked: Option<Parked>,
}

impl State {
    /// Returns the state with no foreground child.
    #[must_use]
    const fn new() -> Self {
        Self {
            pid: 0,
            own_group: false,
            #[cfg(unix)]
            parked: None,
        }
    }

    /// Decides where a signal goes: to the foreground child while the interrupt is still
    /// pending, and otherwise nowhere, with the signal kept for the next child to enter, stamped
    /// with the number of interrupts Luau has raised so far.
    #[cfg(unix)]
    fn deliver(
        &mut self,
        signal: i32,
        sender: Sender,
        pending: bool,
        raises: usize,
    ) -> Option<Forward> {
        if !pending {
            return None;
        }
        match forward_target((self.pid, self.own_group), pending) {
            Some((pid, own_group)) => Some(Forward {
                pid,
                own_group,
                signal,
                sender,
            }),
            None => {
                self.parked = Some(Parked {
                    signal,
                    sender,
                    raises,
                });
                None
            }
        }
    }

    /// Takes the signal kept for the child that is now in the foreground, when it is still due and
    /// no interrupt was raised since it was kept.
    #[cfg(unix)]
    fn claim(&mut self, due: bool, raises: usize) -> Option<Forward> {
        let parked = self
            .parked
            .take()
            .filter(|parked| due && parked.raises == raises)?;
        Some(Forward {
            pid: self.pid,
            own_group: self.own_group,
            signal: parked.signal,
            sender: parked.sender,
        })
    }
}

/// Locks the foreground child, even after a thread panicked while holding it.
fn foreground() -> MutexGuard<'static, State> {
    FOREGROUND.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Sends `signal` to process `pid`, or to the process group `-pid` when `pid` is negative.
///
/// Returns whether the signal was delivered.
#[cfg(unix)]
#[must_use]
pub fn send(pid: i32, signal: i32) -> bool {
    use rustix::process::{self, Pid, Signal};

    let (Some(target), Some(signal)) = (
        Pid::from_raw(pid.saturating_abs()),
        Signal::from_named_raw(signal),
    ) else {
        return false;
    };
    let sent = if pid < 0 {
        process::kill_process_group(target, signal)
    } else {
        process::kill_process(target, signal)
    };
    sent.is_ok()
}

/// Whether an interrupt was already pending when a child started.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Start {
    /// No interrupt was pending.
    Clear,
    /// An interrupt was pending, so the child started after it.
    Interrupted,
}

impl From<bool> for Start {
    fn from(pending: bool) -> Self {
        if pending {
            Self::Interrupted
        } else {
            Self::Clear
        }
    }
}

/// Keeps a child as the target of forwarded signals until it is dropped.
#[derive(Debug)]
pub struct Foreground {
    /// Child that was the target before this one.
    previous_pid: i32,
    /// Whether that child led its own group.
    previous_own_group: bool,
}

impl Foreground {
    /// Makes `pid` the child that SIGINT, SIGTERM and SIGHUP are forwarded to.
    ///
    /// A child that leads its own group gets the signal for the whole group. A child in dev's own
    /// group already receives a terminal's interrupt, so it gets SIGTERM, and a SIGINT or SIGHUP
    /// that another process sent to dev alone. A signal that came after the child started and
    /// before this call is passed on here, once, unless `start` says the interrupt was already
    /// pending when the child started.
    #[must_use]
    pub fn enter(pid: i32, own_group: bool, start: Start) -> Self {
        let mut state = foreground();
        let previous_pid = std::mem::replace(&mut state.pid, pid);
        let previous_own_group = std::mem::replace(&mut state.own_group, own_group);
        #[cfg(unix)]
        {
            use crate::runtime;

            let due = start == Start::Clear && runtime::interrupted();
            if let Some(due) = state.claim(due, runtime::raises()) {
                forward(due.pid, due.own_group, due.signal, due.sender);
            }
        }
        #[cfg(windows)]
        let _ = start;
        Self {
            previous_pid,
            previous_own_group,
        }
    }
}

impl Drop for Foreground {
    fn drop(&mut self) {
        let mut state = foreground();
        state.pid = self.previous_pid;
        state.own_group = self.previous_own_group;
    }
}

/// The signals that interrupt dev.
#[cfg(unix)]
const WATCHED: [i32; 3] = [INT, TERM, HUP];

/// Passes `signal` on to the foreground child.
///
/// The handler registered with `flag::register_usize` already recorded the signal for Luau, so
/// recording it again here would interrupt a cleanup that runs after the first interrupt.
#[cfg(unix)]
fn on_signal(origin: &signal_hook::low_level::siginfo::Origin) {
    use crate::runtime;

    let pid = origin.process.map_or(0, |sender| sender.pid);
    deliver_signal(
        &FOREGROUND,
        origin.signal,
        pid,
        terminal_holder,
        || read_interrupt(runtime::raises, runtime::interrupted),
        |due| forward(due.pid, due.own_group, due.signal, due.sender),
    );
}

/// Classifies the sender with `holder`, then decides and forwards under the lock of `foreground`.
///
/// The lookup runs before the lock is taken, so a child that is starting never waits in
/// [`Foreground::enter`] for it. The forward stays under the lock, so the child it names cannot
/// be reaped and its pid recycled before the signal is sent.
#[cfg(unix)]
fn deliver_signal(
    foreground: &Mutex<State>,
    signal: i32,
    pid: i32,
    holder: impl FnOnce() -> Option<i32>,
    interrupt: impl FnOnce() -> (bool, usize),
    forward: impl FnOnce(Forward),
) {
    let sender = sender_of(pid, holder);
    let mut state = foreground.lock().unwrap_or_else(PoisonError::into_inner);
    let (pending, raises) = interrupt();
    if let Some(due) = state.deliver(signal, sender, pending, raises) {
        forward(due);
    }
}

/// Returns whether the interrupt is pending and how many interrupts Luau has raised, reading the
/// count first.
///
/// The count is read first so that an interrupt Luau raises between the two reads leaves the count
/// older than the signal being stamped, and [`State::claim`] then drops it. Read the other way
/// round, that signal would carry the new count and a later child would be passed it as live.
#[cfg(unix)]
#[must_use]
fn read_interrupt(raises: impl FnOnce() -> usize, pending: impl FnOnce() -> bool) -> (bool, usize) {
    let raises = raises();
    (pending(), raises)
}

/// Picks the child a signal is passed on to: the foreground child while the interrupt is still
/// pending.
///
/// Once Luau has raised the interrupt, the child that was in the foreground when the signal came
/// has ended, and the one there now is a cleanup that started after the signal, so it gets none.
#[cfg(unix)]
#[must_use]
const fn forward_target(current: (i32, bool), pending: bool) -> Option<(i32, bool)> {
    if pending && current.0 > 0 {
        Some(current)
    } else {
        None
    }
}

/// Who delivered a signal to dev.
#[cfg(unix)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum Sender {
    /// The terminal, the kernel or an unknown sender, none of which is another process.
    Terminal,
    /// Another process.
    Process,
}

/// Tells whether another process sent the signal, as opposed to the terminal or the kernel, from
/// its pid and the pid that holds dev's terminal, when there is one. `holder` is asked only for a
/// sender with a pid.
///
/// A terminal delivers its Ctrl-C and its hangup to the whole foreground group, with no sender
/// process behind them (`SI_KERNEL` or a zero pid), so a child in dev's group already has them.
/// On macOS a pty reports the process that holds its master as the sender, with `si_code` 0 like
/// a `kill` from outside, and no group or session id tells the two apart.
#[cfg(unix)]
#[must_use]
fn sender_of(pid: i32, holder: impl FnOnce() -> Option<i32>) -> Sender {
    classify(pid, if pid > 0 { holder() } else { None })
}

/// Decides the sender from its pid and the pid that holds dev's terminal, when there is one.
#[cfg(unix)]
#[must_use]
const fn classify(pid: i32, terminal_holder: Option<i32>) -> Sender {
    match terminal_holder {
        _ if pid <= 0 => Sender::Terminal,
        Some(holder) if holder == pid => Sender::Terminal,
        _ => Sender::Process,
    }
}

/// Returns the parent of dev's session leader, which holds the master of the pty that dev's
/// group is in the foreground of.
///
/// Only macOS reports a pty's writer as the sender of a terminal signal. Nothing is returned when
/// dev has no terminal, its group is not in the foreground of it, or the parent is not known yet.
#[cfg(all(unix, target_os = "macos"))]
fn terminal_holder() -> Option<i32> {
    use std::fs::File;

    use rustix::process::getpgrp;
    use rustix::termios::tcgetpgrp;

    let tty = File::open("/dev/tty").ok()?;
    if tcgetpgrp(&tty).ok()? != getpgrp() {
        return None;
    }
    let known = LEADER_PARENT.get();
    if known.is_none() {
        warm_terminal_holder();
    }
    known
}

/// The parent of dev's session leader, once a search that [`warm_terminal_holder`] starts has
/// found it.
#[cfg(all(unix, target_os = "macos"))]
static LEADER_PARENT: Lookup = Lookup::new();

/// Starts a search for the parent of dev's session leader on a thread of its own, unless one is
/// running or has found it.
///
/// A signal that comes before the answer is classified without it, so no signal waits for `ps`,
/// which a loaded machine can take seconds to run. A search that fails leaves the lookup open, and
/// the next signal starts another.
#[cfg(all(unix, target_os = "macos"))]
fn warm_terminal_holder() {
    use std::process::Command;

    use rustix::process::getsid;

    if std::fs::File::open("/dev/tty").is_err() || !LEADER_PARENT.start() {
        return;
    }
    std::thread::spawn(|| {
        let found = (|| {
            let leader = getsid(None).ok()?.as_raw_pid();
            let output = Command::new("ps")
                .args(["-o", "ppid=", "-p", &leader.to_string()])
                .output()
                .ok()?;
            String::from_utf8(output.stdout).ok()?.trim().parse().ok()
        })();
        LEADER_PARENT.finish(found);
    });
}

/// A pid looked up on another thread and read without waiting for it.
#[cfg(all(unix, any(target_os = "macos", test)))]
struct Lookup {
    /// The pid found, 0 until one is.
    pid: std::sync::atomic::AtomicI32,
    /// Whether a search is running.
    searching: std::sync::atomic::AtomicBool,
}

#[cfg(all(unix, any(target_os = "macos", test)))]
impl Lookup {
    /// Returns a lookup that has found nothing yet.
    const fn new() -> Self {
        Self {
            pid: std::sync::atomic::AtomicI32::new(0),
            searching: std::sync::atomic::AtomicBool::new(false),
        }
    }

    /// Returns the pid when a search has found one.
    fn get(&self) -> Option<i32> {
        let pid = self.pid.load(std::sync::atomic::Ordering::Acquire);
        (pid > 0).then_some(pid)
    }

    /// Returns whether the caller should run a search: none has found a pid and none is running.
    fn start(&self) -> bool {
        use std::sync::atomic::Ordering;

        self.get().is_none() && !self.searching.swap(true, Ordering::AcqRel)
    }

    /// Ends the search that [`Lookup::start`] allowed, keeping the pid it found, if any.
    fn finish(&self, found: Option<i32>) {
        use std::sync::atomic::Ordering;

        if let Some(pid) = found.filter(|&pid| pid > 0) {
            self.pid.store(pid, Ordering::Release);
        }
        self.searching.store(false, Ordering::Release);
    }
}

/// Returns nothing off macOS.
#[cfg(all(unix, not(target_os = "macos")))]
const fn terminal_holder() -> Option<i32> {
    None
}

/// Looks up nothing off macOS.
#[cfg(all(unix, not(target_os = "macos")))]
const fn warm_terminal_holder() {}

/// Returns whether a signal is passed on to a child in dev's own group.
///
/// TERM always is. INT and HUP are only when another process sent them, since the child
/// already got the terminal's.
#[cfg(unix)]
#[must_use]
const fn reaches_group_child(signal: i32, sender: Sender) -> bool {
    signal == TERM || matches!(sender, Sender::Process)
}

/// Passes `signal` on to child `pid`, to its whole group when it leads one.
#[cfg(unix)]
fn forward(pid: i32, own_group: bool, signal: i32, sender: Sender) {
    if own_group {
        let _ = send(-pid, signal);
    } else if reaches_group_child(signal, sender) {
        let _ = send(pid, signal);
    }
}

/// Returns the number of the signal called `name`, with or without the `SIG` prefix.
#[must_use]
pub fn by_name(name: &str) -> Option<i32> {
    let short = name.strip_prefix("SIG").unwrap_or(name);
    Some(match short {
        "HUP" => HUP,
        "INT" => INT,
        "QUIT" => QUIT,
        "KILL" => KILL,
        "TERM" => TERM,
        #[cfg(unix)]
        "USR1" => rustix::process::Signal::USR1.as_raw(),
        #[cfg(unix)]
        "USR2" => rustix::process::Signal::USR2.as_raw(),
        #[cfg(unix)]
        "CONT" => rustix::process::Signal::CONT.as_raw(),
        #[cfg(unix)]
        "STOP" => rustix::process::Signal::STOP.as_raw(),
        _ => return None,
    })
}

/// Returns whether the process was started with `signal` ignored.
///
/// Only Linux says so, through /proc. Elsewhere no signal counts as ignored.
#[cfg(unix)]
fn is_ignored(signal: i32) -> bool {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|text| {
            text.lines()
                .find_map(|line| line.strip_prefix("SigIgn:"))
                .and_then(|mask| u64::from_str_radix(mask.trim(), 16).ok())
        })
        .is_some_and(|mask| (mask >> (signal - 1)) & 1 == 1)
}

/// Installs nothing on Windows: a Ctrl-C ends dev, and every child on the console, with the
/// console's own default.
#[cfg(windows)]
pub fn install() {}

/// Installs the handlers that turn SIGINT, SIGTERM and SIGHUP into a Luau interrupt.
///
/// A SIGINT or SIGHUP that was ignored at start, as `nohup` leaves it, stays ignored where
/// the process can read that (Linux). SIGTERM is always handled.
#[cfg(unix)]
pub fn install() {
    use std::thread;

    use signal_hook::flag;
    use signal_hook::iterator::SignalsInfo;
    use signal_hook::iterator::exfiltrator::WithOrigin;

    use crate::runtime;

    let handled: Vec<i32> = WATCHED
        .into_iter()
        .filter(|&signal| signal == TERM || !is_ignored(signal))
        .collect();
    for &signal in &handled {
        let slot = runtime::interrupt_slot();
        let _ = flag::register_usize(signal, slot, usize::try_from(signal).unwrap_or(1));
    }
    let Ok(mut signals) = SignalsInfo::<WithOrigin>::new(handled) else {
        return;
    };
    warm_terminal_holder();
    thread::spawn(move || {
        for origin in signals.forever() {
            on_signal(&origin);
        }
    });
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn reaches_group_child_should_pass_term_always_and_int_and_hup_only_when_alone() {
        assert!(reaches_group_child(TERM, Sender::Terminal));
        assert!(reaches_group_child(INT, Sender::Process));
        assert!(reaches_group_child(HUP, Sender::Process));
        assert!(!reaches_group_child(INT, Sender::Terminal));
        assert!(!reaches_group_child(HUP, Sender::Terminal));
    }

    #[test]
    fn classify_should_call_a_zero_pid_the_terminal_and_a_pid_with_no_holder_a_process() {
        assert_eq!(classify(0, None), Sender::Terminal);
        assert_eq!(classify(0, Some(7)), Sender::Terminal);
        assert_eq!(classify(780, None), Sender::Process);
    }

    #[test]
    fn classify_should_call_the_pid_that_holds_the_terminal_the_terminal_and_another_a_process() {
        assert_eq!(classify(780, Some(780)), Sender::Terminal);
        assert_eq!(classify(630, Some(780)), Sender::Process);
    }

    #[test]
    fn claim_should_pass_a_process_sent_int_that_came_before_the_child_to_a_group_child() {
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, true, 0), None);
        state.pid = 42;
        let due = state.claim(true, 0).expect("the parked signal is due");
        assert_eq!((due.pid, due.signal), (42, INT));
        assert!(reaches_group_child(due.signal, due.sender));
        assert_eq!(state.claim(true, 0), None);
    }

    #[test]
    fn claim_should_pass_nothing_when_the_interrupt_was_pending_before_the_child() {
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, true, 0), None);
        state.pid = 42;
        assert_eq!(state.claim(false, 0), None);
    }

    #[test]
    fn claim_should_drop_a_signal_parked_before_luau_raised_an_interrupt() {
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, true, 3), None);
        state.pid = 42;
        assert_eq!(state.claim(true, 4), None);
        assert_eq!(state.claim(true, 4), None);
    }

    #[test]
    fn claim_should_pass_a_signal_parked_after_luau_raised_an_interrupt() {
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, true, 4), None);
        state.pid = 42;
        let due = state.claim(true, 4).expect("the parked signal is live");
        assert_eq!((due.pid, due.signal), (42, INT));
    }

    #[test]
    fn read_interrupt_should_stamp_with_the_count_from_before_a_raise_between_the_reads() {
        let count = std::cell::Cell::new(3);
        let (pending, raises) = read_interrupt(
            || count.get(),
            || {
                count.set(4);
                true
            },
        );
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, pending, raises), None);
        state.pid = 42;
        assert_eq!(state.claim(true, count.get()), None);
    }

    #[test]
    fn read_interrupt_should_stamp_with_the_current_count_when_no_raise_came_between() {
        let (pending, raises) = read_interrupt(|| 4, || true);
        let mut state = State::new();
        assert_eq!(state.deliver(INT, Sender::Process, pending, raises), None);
        state.pid = 42;
        let due = state.claim(true, 4).expect("the parked signal is live");
        assert_eq!((due.pid, due.signal), (42, INT));
    }

    #[test]
    fn deliver_signal_should_leave_the_lock_free_while_it_looks_the_terminal_up() {
        use std::sync::mpsc;
        use std::thread;

        // The lookup stops at a channel, so the test holds it open while it tries the lock
        let foreground = Mutex::new(State::new());
        let (started_tx, started) = mpsc::channel();
        let (release, released) = mpsc::channel::<()>();
        let free = thread::scope(|scope| {
            let locked = &foreground;
            let signal = scope.spawn(move || {
                deliver_signal(
                    locked,
                    INT,
                    780,
                    || {
                        started_tx.send(()).expect("the test waits for the lookup");
                        released.recv().expect("the test releases the lookup");
                        None
                    },
                    || (false, 0),
                    |_| (),
                );
            });
            started.recv().expect("the lookup starts");
            let free = foreground.try_lock().is_ok();
            release.send(()).expect("the lookup waits for its release");
            signal.join().expect("the delivery finishes");
            free
        });
        assert!(
            free,
            "a child that starts during the lookup would wait for it"
        );
    }

    #[test]
    fn deliver_signal_should_forward_to_the_foreground_child_while_it_holds_the_lock() {
        let foreground = Mutex::new(State::new());
        foreground.lock().expect("the lock is free").pid = 42;
        let mut forwarded = None;
        deliver_signal(
            &foreground,
            INT,
            780,
            || None,
            || (true, 0),
            |due| forwarded = Some((due.pid, due.signal, foreground.try_lock().is_err())),
        );
        assert_eq!(forwarded, Some((42, INT, true)));
    }

    #[test]
    fn sender_of_should_ask_the_holder_only_for_a_sender_with_a_pid() {
        assert_eq!(sender_of(780, || Some(780)), Sender::Terminal);
        assert_eq!(sender_of(630, || Some(780)), Sender::Process);
        assert_eq!(sender_of(630, || None), Sender::Process);
        assert_eq!(
            sender_of(0, || panic!("a signal with no sender pid asks no one")),
            Sender::Terminal
        );
    }

    #[test]
    fn lookup_should_answer_none_while_a_search_runs_and_the_pid_after() {
        let lookup = Lookup::new();
        assert!(lookup.start());
        assert_eq!(lookup.get(), None);
        lookup.finish(Some(780));
        assert_eq!(lookup.get(), Some(780));
        assert!(!lookup.start());
    }

    #[test]
    fn lookup_should_allow_one_search_at_a_time() {
        let lookup = Lookup::new();
        assert!(lookup.start());
        assert!(!lookup.start());
    }

    #[test]
    fn lookup_should_allow_another_search_after_one_finds_none() {
        let lookup = Lookup::new();
        assert!(lookup.start());
        lookup.finish(None);
        assert_eq!(lookup.get(), None);
        assert!(lookup.start());
        lookup.finish(Some(0));
        assert_eq!(lookup.get(), None);
        assert!(lookup.start());
    }

    #[test]
    fn deliver_should_forward_to_a_foreground_child_and_park_nothing() {
        let mut state = State::new();
        state.pid = 42;
        let due = state
            .deliver(INT, Sender::Process, true, 0)
            .expect("a forward");
        assert_eq!(due.pid, 42);
        assert_eq!(state.claim(true, 0), None);
        assert_eq!(state.deliver(INT, Sender::Process, false, 0), None);
    }

    #[test]
    fn forward_target_should_skip_a_child_that_started_after_luau_took_the_interrupt() {
        assert_eq!(forward_target((42, true), true), Some((42, true)));
        assert_eq!(forward_target((42, false), false), None);
        assert_eq!(forward_target((0, false), true), None);
    }
}
