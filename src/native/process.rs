use std::collections::BTreeMap;
use std::ffi::OsString;
use std::fs::OpenOptions;
use std::io::{self, PipeReader, PipeWriter, Read, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use crate::native::signals::{self, Foreground, Start};
use crate::runtime::{self, SIGNAL_EXIT_BASE};
use crate::{Error, Result, log, overlay};

/// Exit status of a command that could not be found, the status a shell gives.
pub const NOT_FOUND_EXIT: i32 = 127;

/// Exit status of a command that was found but could not be started.
pub const NOT_EXECUTABLE_EXIT: i32 = 126;

/// Exit status of a timed command that hit its limit or was killed.
pub const TIMEOUT_EXIT: i32 = 124;

/// Exit statuses of a command that a TERM or KILL ended, which a timed run reports as a timeout.
const KILLED_EXITS: [i32; 2] = [
    SIGNAL_EXIT_BASE + signals::KILL,
    SIGNAL_EXIT_BASE + signals::TERM,
];

/// How long a timed command may take to end after TERM before KILL follows.
const KILL_GRACE: Duration = Duration::from_secs(1);

/// How long a spawned command may take to end after TERM at exit before KILL follows.
const STOP_GRACE: Duration = Duration::from_millis(250);

/// How often a timed run looks at its command and its output.
const POLL: Duration = Duration::from_millis(50);

/// How often a wait for an exit looks at the command.
const WAIT_POLL: Duration = Duration::from_millis(10);

/// How long a command's output may stay quiet after it ends before the wait for it gives up.
const DRAIN_GRACE: Duration = Duration::from_secs(1);

/// Bytes a pipe between two commands moves at a time.
const PIPE_CHUNK_BYTES: usize = 64 * 1024;

/// Pieces a pipe between two commands holds ahead of the command that reads.
const PIPE_QUEUE_CHUNKS: usize = 4;

/// Shortest time between two reports of the running count of a pipe between two commands.
const REPORT_INTERVAL: Duration = Duration::from_millis(100);

/// The device that discards what is written to it.
#[cfg(unix)]
const DEV_NULL: &str = "/dev/null";

/// The device that discards what is written to it.
#[cfg(windows)]
const DEV_NULL: &str = "NUL";

/// An open stream a child takes as its standard output or error.
#[cfg(unix)]
type Owned = std::os::fd::OwnedFd;

/// An open stream a child takes as its standard output or error.
#[cfg(windows)]
type Owned = std::os::windows::io::OwnedHandle;

/// Where one of a command's output streams goes.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum Sink {
    /// Dev's own stream.
    #[default]
    Inherit,
    /// /dev/null.
    Null,
    /// The end of a file, created when missing.
    Append(PathBuf),
    /// The command's standard output, for its standard error.
    Merge,
}

/// How a command is placed among process groups.
#[derive(Copy, Clone, Debug, Default, PartialEq, Eq)]
pub enum Group {
    /// Dev's own group.
    #[default]
    Shared,
    /// A new group of its own.
    Own,
}

/// Where a command's standard input comes from.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Input {
    /// Dev's own standard input.
    Inherit,
    /// /dev/null.
    Null,
    /// A pipe dev writes to.
    Pipe,
}

/// A command to start: its words, environment, folder, streams and process group.
#[derive(Clone, Debug, Default)]
pub struct Spec {
    /// The program and its arguments, with at least one word.
    pub argv: Vec<OsString>,
    /// Variables set for the command, over dev's own environment.
    pub env_set: Vec<(OsString, OsString)>,
    /// Variables removed from the command's environment.
    pub env_unset: Vec<OsString>,
    /// Folder to run in.
    pub cwd: Option<PathBuf>,
    /// Where standard output goes.
    pub stdout: Sink,
    /// Where standard error goes.
    pub stderr: Sink,
    /// Process group placement.
    pub group: Group,
    /// Whether standard input is /dev/null.
    pub null_stdin: bool,
    /// A file standard input reads from, when dev's own is not inherited.
    pub stdin_file: Option<PathBuf>,
    /// Whether dev writes to standard input through a pipe, which only `spawn` opens.
    pub pipe_stdin: bool,
    /// Whether dev reads standard output through a pipe, which only `spawn` opens.
    pub pipe_stdout: bool,
}

impl Spec {
    /// Returns the input mode a plain run uses.
    #[must_use]
    pub fn input(&self) -> Input {
        if self.null_stdin {
            Input::Null
        } else {
            Input::Inherit
        }
    }

    /// Builds the command, with `out` as its standard output when the spec leaves it alone.
    ///
    /// When dev is silent, a stream the spec leaves to the child's inheritance is the null device.
    ///
    /// # Errors
    ///
    /// Returns the error of opening a file or /dev/null for a stream.
    pub fn command(&self, input: Input, out: Option<PipeWriter>) -> Result<Command> {
        let mut command = Command::new(&self.argv[0]);
        command.args(&self.argv[1..]);
        overlay::apply(&mut command);
        for name in &self.env_unset {
            command.env_remove(name);
        }
        for (name, value) in &self.env_set {
            command.env(name, value);
        }
        if let Some(cwd) = &self.cwd {
            command.current_dir(cwd);
        }
        command.stdin(match input {
            Input::Inherit => match &self.stdin_file {
                Some(path) => Stdio::from(open_read(path)?),
                None => Stdio::inherit(),
            },
            Input::Null => Stdio::null(),
            Input::Pipe => Stdio::piped(),
        });
        let silent = log::silent();
        let stdout = match &self.stdout {
            Sink::Inherit if silent && out.is_none() => Some(open_null()?),
            Sink::Inherit => out.map(Owned::from),
            Sink::Null => Some(open_null()?),
            Sink::Append(path) => Some(open_append(path)?),
            Sink::Merge => None,
        };
        let stderr = match &self.stderr {
            Sink::Inherit if silent => Some(open_null()?),
            Sink::Inherit => None,
            Sink::Null => Some(open_null()?),
            Sink::Append(path) => Some(open_append(path)?),
            Sink::Merge => Some(match &stdout {
                Some(fd) => fd
                    .try_clone()
                    .map_err(|error| Error::io("duplicate standard output", error))?,
                None => {
                    dup_stdout().map_err(|error| Error::io("duplicate standard output", error))?
                }
            }),
        };
        if let Some(fd) = stdout {
            command.stdout(Stdio::from(fd));
        }
        if let Some(fd) = stderr {
            command.stderr(Stdio::from(fd));
        }
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;

            if self.group == Group::Own {
                command.process_group(0);
            }
        }
        Ok(command)
    }
}

/// Duplicates dev's standard output.
#[cfg(unix)]
fn dup_stdout() -> io::Result<Owned> {
    use std::os::fd::AsFd;

    io::stdout().as_fd().try_clone_to_owned()
}

/// Duplicates dev's standard output.
#[cfg(windows)]
fn dup_stdout() -> io::Result<Owned> {
    use std::os::windows::io::AsHandle;

    io::stdout().as_handle().try_clone_to_owned()
}

/// Opens the null device for writing.
fn open_null() -> Result<Owned> {
    OpenOptions::new()
        .write(true)
        .open(DEV_NULL)
        .map(Owned::from)
        .map_err(|error| Error::io("open the null device", error))
}

/// Opens `path` for reading.
fn open_read(path: &PathBuf) -> Result<Owned> {
    OpenOptions::new()
        .read(true)
        .open(path)
        .map(Owned::from)
        .map_err(|error| Error::io(format!("open {}", path.display()), error))
}

/// Opens `path` for appending, creating it when missing.
fn open_append(path: &PathBuf) -> Result<Owned> {
    OpenOptions::new()
        .append(true)
        .create(true)
        .open(path)
        .map(Owned::from)
        .map_err(|error| Error::io(format!("open {}", path.display()), error))
}

/// Starts `command`, with the program's name in the error.
fn start(command: &mut Command, spec: &Spec) -> Result<Child> {
    command
        .spawn()
        .map_err(|error| Error::io(format!("start {}", spec.argv[0].to_string_lossy()), error))
}

/// Returns the exit status a finished command reports: its code, or 128 plus its signal.
///
/// Windows has no signal, and its commands always have a code.
#[must_use]
pub fn decode(status: ExitStatus) -> i32 {
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;

        status
            .code()
            .unwrap_or_else(|| SIGNAL_EXIT_BASE + status.signal().unwrap_or(0))
    }
    #[cfg(windows)]
    {
        status.code().unwrap_or(SIGNAL_EXIT_BASE)
    }
}

/// Returns the exit status a shell gives for a command that failed to start with `error`.
#[must_use]
pub fn failed_code(error: &Error) -> i32 {
    match error {
        Error::Io { source, .. } if source.kind() == io::ErrorKind::NotFound => NOT_FOUND_EXIT,
        _ => NOT_EXECUTABLE_EXIT,
    }
}

/// Returns the system's text for `error`, without the `(os error N)` tail.
#[must_use]
pub fn reason(error: &Error) -> String {
    let text = match error {
        Error::Io { source, .. } => source.to_string(),
        other => other.to_string(),
    };
    match text.rfind(" (os error ") {
        Some(at) => text[..at].to_owned(),
        None => text,
    }
}

/// Runs the command with dev's streams and waits for it.
///
/// # Errors
///
/// Returns the error of starting the command.
pub fn run(spec: &Spec) -> Result<i32> {
    let mut command = spec.command(spec.input(), None)?;
    let pending = runtime::interrupted();
    let started = Instant::now();
    let mut child = start(&mut command, spec)?;
    let foreground = enter_foreground(pid_of(&child), spec.group, pending);
    let status = child
        .wait()
        .map_err(|error| Error::io("wait for the command", error))?;
    drop(foreground);
    raise_interrupt()?;
    let code = decode(status);
    log_spawn(spec, started, code);
    Ok(code)
}

/// Logs a finished command when spawns are logged.
fn log_spawn(spec: &Spec, started: Instant, code: i32) {
    if !log::spawns() {
        return;
    }
    let argv: Vec<String> = spec
        .argv
        .iter()
        .map(|word| word.to_string_lossy().into_owned())
        .collect();
    let dir = spec
        .cwd
        .clone()
        .or_else(|| std::env::current_dir().ok())
        .unwrap_or_default();
    log::spawn(&argv, &dir, Some(code), started.elapsed());
}

/// Raises the interrupt that arrived, if any, as a dev error that `is_interrupt` recognizes.
fn raise_interrupt() -> Result<()> {
    runtime::check_interrupt().map_err(|error| Error::Message(runtime::message(&error)))
}

/// Makes child `pid`, or the group it leads, the foreground, and forwards a signal that arrived
/// while it started.
fn enter_foreground(pid: i32, group: Group, pending_before: bool) -> Foreground {
    Foreground::enter(pid, group == Group::Own, Start::from(pending_before))
}

/// Runs the command, writing `input` to its standard input, and collects its standard output.
///
/// # Errors
///
/// Returns the error of starting the command.
pub fn capture(spec: &Spec, input: Option<&[u8]>) -> Result<(Vec<u8>, i32)> {
    let (mut reader, writer) = io::pipe().map_err(|error| Error::io("open a pipe", error))?;
    let mode = match input {
        Some(_) => Input::Pipe,
        None => spec.input(),
    };
    let mut command = spec.command(mode, Some(writer))?;
    let pending = runtime::interrupted();
    let started = Instant::now();
    let mut child = start(&mut command, spec)?;
    drop(command);
    let feeder = feed(&mut child, input);
    let foreground = enter_foreground(pid_of(&child), spec.group, pending);
    let mut out = Vec::new();
    let read = reader.read_to_end(&mut out);
    let status = child.wait();
    if let Some(feeder) = feeder {
        drop(feeder.join());
    }
    drop(foreground);
    read.map_err(|error| Error::io("read the command's output", error))?;
    let status = status.map_err(|error| Error::io("wait for the command", error))?;
    raise_interrupt()?;
    let code = decode(status);
    log_spawn(spec, started, code);
    Ok((out, code))
}

/// Writes `input` to the child's standard input from a thread and then closes it.
///
/// A child that stops reading early is not an error.
fn feed(child: &mut Child, input: Option<&[u8]>) -> Option<thread::JoinHandle<()>> {
    let data = input?.to_vec();
    let mut stdin = child.stdin.take()?;
    Some(thread::spawn(move || {
        drop(stdin.write_all(&data));
    }))
}

/// What the two commands of a [`pipe`] came to, each as an exit status or the error of its start.
#[derive(Debug)]
pub struct Piped {
    /// The command that wrote into the pipe.
    pub from: Result<i32>,
    /// The command that read from the pipe.
    pub to: Result<i32>,
}

/// Starts `spec` with `out` as its standard output.
fn start_writer(spec: &Spec, out: PipeWriter) -> Result<Child> {
    let mut command = spec.command(spec.input(), Some(out))?;
    start(&mut command, spec)
}

/// Starts `spec` with a pipe for its standard input.
fn start_reader(spec: &Spec) -> Result<Child> {
    let mut command = spec.command(Input::Pipe, None)?;
    start(&mut command, spec)
}

/// Waits for `child` and returns its exit status, passing on the error of its start.
fn finish(child: Result<Child>, spec: &Spec, started: Instant) -> Result<i32> {
    let mut child = child?;
    let status = child
        .wait()
        .map_err(|error| Error::io("wait for the command", error))?;
    let code = decode(status);
    log_spawn(spec, started, code);
    Ok(code)
}

/// What ended the copy of a [`pipe`].
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum Copied {
    /// The writer closed its end, so every byte it wrote went across.
    Drained,
    /// The reader ended, could not start or closed its input, and bytes may be left over.
    SinkEnded,
}

/// Reads `reader` in a thread and sends each piece to the returned channel until it ends.
///
/// A read error is sent last.
fn read_chunks(mut reader: PipeReader) -> mpsc::Receiver<io::Result<Vec<u8>>> {
    let (sender, receiver) = mpsc::sync_channel(PIPE_QUEUE_CHUNKS);
    thread::spawn(move || {
        let mut buffer = vec![0; PIPE_CHUNK_BYTES];
        loop {
            let piece = match reader.read(&mut buffer) {
                Ok(0) => break,
                Ok(count) => Ok(buffer[..count].to_vec()),
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(error) => Err(error),
            };
            let failed = piece.is_err();
            if sender.send(piece).is_err() || failed {
                break;
            }
        }
    });
    receiver
}

/// Copies what `chunks` yields into `sink` until either side ends, calling `on_bytes` with the
/// running total at most every [`REPORT_INTERVAL`] and once at the end.
///
/// With no `sink`, or once `to` has exited or the `sink` closes, the copy ends without an error and
/// leaves the bytes it did not write out of the total. It never waits on `chunks` for longer than
/// [`WAIT_POLL`] before it looks at `to` again. `now` reads the clock once at the start and once per
/// piece.
fn copy<W: Write>(
    chunks: &mpsc::Receiver<io::Result<Vec<u8>>>,
    mut sink: Option<W>,
    mut to: Option<&mut Child>,
    on_bytes: &mut dyn FnMut(u64) -> Result<()>,
    now: &mut dyn FnMut() -> Instant,
) -> Result<Copied> {
    let mut total = 0_u64;
    let mut reported = now();
    let ended = loop {
        let Some(stdin) = sink.as_mut() else {
            break Copied::SinkEnded;
        };
        match chunks.recv_timeout(WAIT_POLL) {
            Ok(Ok(piece)) => {
                match stdin.write_all(&piece) {
                    Ok(()) => {}
                    Err(error) if error.kind() == io::ErrorKind::BrokenPipe => {
                        break Copied::SinkEnded;
                    }
                    Err(error) => return Err(Error::io("write the command's input", error)),
                }
                total = total.saturating_add(u64::try_from(piece.len()).unwrap_or(u64::MAX));
                let at = now();
                if at.saturating_duration_since(reported) >= REPORT_INTERVAL {
                    reported = at;
                    on_bytes(total)?;
                }
            }
            Ok(Err(error)) => return Err(Error::io("read the command's output", error)),
            Err(RecvTimeoutError::Disconnected) => break Copied::Drained,
            Err(RecvTimeoutError::Timeout) => {}
        }
        if let Some(child) = to.as_deref_mut() {
            let status = child
                .try_wait()
                .map_err(|error| Error::io("wait for the command", error))?;
            if status.is_some() {
                break Copied::SinkEnded;
            }
        }
    };
    on_bytes(total)?;
    Ok(ended)
}

/// Waits up to `grace` for `child` to end, returning whether it did.
fn ends_within(child: &mut Child, grace: Duration) -> Result<bool> {
    let deadline = Instant::now() + grace;
    loop {
        let status = child
            .try_wait()
            .map_err(|error| Error::io("wait for the command", error))?;
        if status.is_some() {
            return Ok(true);
        }
        if Instant::now() >= deadline {
            return Ok(false);
        }
        thread::sleep(WAIT_POLL);
    }
}

/// Stops the writer of a [`pipe`] whose reader is gone.
///
/// The writer gets [`KILL_GRACE`] to end on its own, which a writer that is still writing does at
/// the closed pipe. Then it gets TERM to its pid alone, since it shares the group of dev with the
/// reader, and KILL after another grace. Without a writer, it does nothing.
fn stop_writer(writer: &mut Result<Child>) -> Result<()> {
    let Ok(child) = writer else {
        return Ok(());
    };
    if ends_within(child, KILL_GRACE)? {
        return Ok(());
    }
    let _ = signal_process(child, signals::TERM);
    if ends_within(child, KILL_GRACE)? {
        return Ok(());
    }
    let _ = signal_process(child, signals::KILL);
    ends_within(child, KILL_GRACE).map(drop)
}

/// Runs `from` and `to` with the standard output of `from` feeding the standard input of `to`,
/// and waits for both.
///
/// Dev carries the bytes across on the calling thread and gives `on_bytes` the running count. A
/// thread reads the pipe into a bounded queue, so a slow `to` holds `from` back. Once `to` has
/// ended or could not start, dev stops reading, drops the bytes `to` cannot take and leaves them
/// out of the count. `from` then gets [`KILL_GRACE`] to end, which one that keeps writing does at
/// the closed pipe, then TERM to its pid alone and KILL after another grace, so its status is 141,
/// 143 or 137 on Unix. The processes `from` started keep running. A command that cannot start gives
/// its error in [`Piped`], and the other one still runs against a pipe with nothing in it.
///
/// # Errors
///
/// Returns the error of the pipe, of a wait, or of `on_bytes`.
pub fn pipe(from: &Spec, to: &Spec, on_bytes: &mut dyn FnMut(u64) -> Result<()>) -> Result<Piped> {
    // Start both commands with the pipe between them
    let (reader, writer) = io::pipe().map_err(|error| Error::io("open a pipe", error))?;
    let pending = runtime::interrupted();
    let from_started = Instant::now();
    let mut upstream = start_writer(from, writer);
    let to_started = Instant::now();
    let mut downstream = start_reader(to);
    let sink = downstream
        .as_mut()
        .ok()
        .and_then(|child| child.stdin.take());
    let leader = downstream.as_ref().or(upstream.as_ref()).ok().map(pid_of);
    let foreground = leader.map(|pid| enter_foreground(pid, Group::Shared, pending));

    // Carry the bytes across, then close the pipe and stop a writer whose reader is gone
    let chunks = read_chunks(reader);
    let copied = copy(
        &chunks,
        sink,
        downstream.as_mut().ok(),
        on_bytes,
        &mut Instant::now,
    );
    drop(chunks);
    let stopped = if matches!(copied, Ok(Copied::Drained)) {
        Ok(())
    } else {
        stop_writer(&mut upstream)
    };

    // Wait for both commands
    let from_code = finish(upstream, from, from_started);
    let to_code = finish(downstream, to, to_started);
    drop(foreground);
    copied?;
    stopped?;
    raise_interrupt()?;
    Ok(Piped {
        from: from_code,
        to: to_code,
    })
}

/// Returns the process id of `child` as the signed number kill takes.
fn pid_of(child: &Child) -> i32 {
    i32::try_from(child.id()).unwrap_or(i32::MAX)
}

/// Sends `signal` to the group `pgid` that `child` leads, returning whether it was delivered.
#[cfg(unix)]
fn signal_group(_child: &mut Child, pgid: i32, signal: i32) -> bool {
    signals::send(-pgid, signal)
}

/// Ends `child` for TERM or KILL, returning whether it was ended.
///
/// Windows has no process group and no other signal, so the processes `child` started stay.
#[cfg(windows)]
fn signal_group(child: &mut Child, _pgid: i32, signal: i32) -> bool {
    matches!(signal, signals::TERM | signals::KILL) && child.kill().is_ok()
}

/// Sends `signal` to `child` alone, returning whether it was delivered.
#[cfg(unix)]
fn signal_process(child: &mut Child, signal: i32) -> bool {
    signals::send(pid_of(child), signal)
}

/// Ends `child` for TERM or KILL, returning whether it was ended.
#[cfg(windows)]
fn signal_process(child: &mut Child, signal: i32) -> bool {
    let pid = pid_of(child);
    signal_group(child, pid, signal)
}

/// Sends TERM to the group, gives the leader a second to end, then sends KILL.
fn stop_group(child: &mut Child, pgid: i32) -> Result<()> {
    let _ = signal_group(child, pgid, signals::TERM);
    ends_within(child, KILL_GRACE)?;
    let _ = signal_group(child, pgid, signals::KILL);
    child
        .wait()
        .map(drop)
        .map_err(|error| Error::io("wait for the command", error))
}

/// The shell that runs the watcher, by absolute path so no folder on `PATH` can stand in for it.
#[cfg(unix)]
const WATCHER_SHELL: &str = "/bin/sh";

/// Script of the watcher: says `r` once it ignores `INT`, `TERM` and `HUP`, then kills its own
/// group when its input ends.
#[cfg(unix)]
const WATCHER_SCRIPT: &str = "trap '' INT TERM HUP; echo r; read -r _; kill -KILL 0 2>/dev/null";

/// Stands in for the watcher on Windows, which has no process group to kill.
#[cfg(windows)]
#[derive(Debug)]
struct Watcher;

#[cfg(windows)]
impl Watcher {
    /// Starts nothing.
    fn start() -> Result<Self> {
        Ok(Self)
    }

    /// Releases nothing.
    fn release(self) {}
}

/// A process that kills a timed command's group when dev dies before it released the watcher.
///
/// The watcher leads the group and the command joins it, so the group has its killer before
/// the command starts.
#[cfg(unix)]
#[derive(Debug)]
struct Watcher {
    /// The watcher itself.
    child: Child,
    /// The pipe it blocks on, held open by dev.
    stdin: std::process::ChildStdin,
}

#[cfg(unix)]
impl Watcher {
    /// Starts a watcher that leads a new process group.
    fn start() -> Result<Self> {
        use std::os::unix::process::CommandExt;

        let mut command = Command::new(WATCHER_SHELL);
        command
            .args(["-c", WATCHER_SCRIPT])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .process_group(0);
        overlay::apply(&mut command);
        let mut child = command
            .spawn()
            .map_err(|error| Error::io("start the watcher", error))?;
        if let Some(mut ready) = child.stdout.take() {
            drop(ready.read(&mut [0u8; 1]));
        }
        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| Error::Message("the watcher has no input".to_owned()))?;
        Ok(Self { child, stdin })
    }

    /// Returns the process group the watcher leads.
    #[must_use]
    fn group(&self) -> i32 {
        pid_of(&self.child)
    }

    /// Kills the watcher before its input closes, so it leaves the group alone, and waits for it.
    ///
    /// A write would kill dev with SIGPIPE when the group's KILL already ended the watcher after a
    /// failed `exec` left SIGPIPE at its default.
    fn release(self) {
        let Self { mut child, stdin } = self;
        drop(child.kill());
        drop(stdin);
        drop(child.wait());
    }
}

/// Reads `reader` in a thread and sends each piece to the returned channel until it ends.
///
/// Output nobody has read yet stays in memory, so a child never blocks on a slow reader.
fn pump(mut reader: impl Read + Send + 'static) -> mpsc::Receiver<Vec<u8>> {
    let (sender, receiver) = mpsc::channel();
    thread::spawn(move || {
        let mut buffer = [0u8; 8192];
        loop {
            match reader.read(&mut buffer) {
                Ok(0) => break,
                Ok(count) => {
                    if sender.send(buffer[..count].to_vec()).is_err() {
                        break;
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(_) => break,
            }
        }
    });
    receiver
}

/// Runs the command in its own process group and collects its output, limited to `secs`.
///
/// `on_text` gets each piece of output as it arrives. A `secs` of 0 or less sets no limit. With
/// `reap`, a command that ends on its own has its group killed. A SIGINT, SIGTERM or SIGHUP to
/// dev stops the group.
///
/// # Errors
///
/// Returns the start error, or the error `on_text` returned, after the group was killed.
pub fn capture_timed(
    spec: &Spec,
    secs: f64,
    input: Option<&[u8]>,
    reap: bool,
    on_text: &mut dyn FnMut(&[u8]) -> Result<()>,
) -> Result<(Vec<u8>, i32)> {
    let (reader, writer) = io::pipe().map_err(|error| Error::io("open a pipe", error))?;
    let mode = if input.is_some() {
        Input::Pipe
    } else {
        Input::Null
    };
    let mut command = spec.command(mode, Some(writer))?;
    let watcher = Watcher::start()?;
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;

        command.process_group(watcher.group());
    }
    let pending = runtime::interrupted();
    let started = Instant::now();
    let mut child = match start(&mut command, spec) {
        Ok(child) => child,
        Err(error) => {
            watcher.release();
            return Err(error);
        }
    };
    drop(command);
    #[cfg(unix)]
    let pgid = watcher.group();
    #[cfg(windows)]
    let pgid = pid_of(&child);
    let foreground = enter_foreground(pgid, Group::Own, pending);
    let feeder = feed(&mut child, input);
    let result = watch_output(&mut child, pgid, secs, reap, &pump(reader), on_text);
    if result.is_err() {
        let _ = signal_group(&mut child, pgid, signals::KILL);
        drop(child.wait());
    }
    watcher.release();
    drop(foreground);
    if let Some(feeder) = feeder {
        drop(feeder.join());
    }
    let (out, code, interrupted) = result?;
    if interrupted {
        raise_interrupt()?;
    }
    let code = if KILLED_EXITS.contains(&code) {
        TIMEOUT_EXIT
    } else {
        code
    };
    log_spawn(spec, started, code);
    Ok((out, code))
}

/// Collects output and the exit status of a timed command.
fn watch_output(
    child: &mut Child,
    pgid: i32,
    secs: f64,
    reap: bool,
    output: &mpsc::Receiver<Vec<u8>>,
    on_text: &mut dyn FnMut(&[u8]) -> Result<()>,
) -> Result<(Vec<u8>, i32, bool)> {
    let started = Instant::now();
    let mut out = Vec::new();
    let mut code: Option<i32> = None;
    let mut open = true;
    let mut quiet_since = Instant::now();
    let mut interrupted = false;
    let mut stopped = false;
    loop {
        if open {
            match output.recv_timeout(POLL) {
                Ok(chunk) => {
                    quiet_since = Instant::now();
                    out.extend_from_slice(&chunk);
                    on_text(&chunk)?;
                }
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => open = false,
            }
        } else if code.is_none() {
            thread::sleep(POLL);
        }
        if code.is_none() {
            let ended = child
                .try_wait()
                .map_err(|error| Error::io("wait for the command", error))?;
            if let Some(status) = ended {
                code = Some(decode(status));
                if reap {
                    let _ = signal_group(child, pgid, signals::KILL);
                }
            } else if runtime::interrupted() {
                stop_group(child, pgid)?;
                code = Some(runtime::interrupt_code());
                interrupted = true;
                stopped = true;
            } else if secs > 0.0 && started.elapsed().as_secs_f64() > secs {
                stop_group(child, pgid)?;
                code = Some(TIMEOUT_EXIT);
                stopped = true;
            }
            if code.is_some() {
                quiet_since = Instant::now();
            }
        }

        // A Windows grandchild outlives its killed parent and keeps the pipe open and busy
        if code.is_some()
            && (!open || quiet_since.elapsed() >= DRAIN_GRACE || (cfg!(windows) && stopped))
        {
            break;
        }
    }
    Ok((out, code.unwrap_or(TIMEOUT_EXIT), interrupted))
}

/// A command started by `spawn` that dev has not finished with.
#[derive(Debug)]
struct Live {
    /// The running command.
    child: Child,
    /// Whether it outlives dev.
    detached: bool,
    /// Its exit status once it ended.
    code: Option<i32>,
}

/// Commands started by `spawn`, by process id.
static LIVE: Mutex<BTreeMap<u32, Live>> = Mutex::new(BTreeMap::new());

/// Runs `f` on the table of spawned commands.
fn with_live<R>(f: impl FnOnce(&mut BTreeMap<u32, Live>) -> R) -> R {
    f(&mut LIVE.lock().unwrap_or_else(PoisonError::into_inner))
}

/// The output of a spawned command, read a line at a time.
#[derive(Debug)]
struct Lines {
    /// The pieces of output a reader thread sends.
    chunks: mpsc::Receiver<Vec<u8>>,
    /// Output received that does not end a line yet.
    pending: Vec<u8>,
    /// Whether the command closed its output.
    ended: bool,
}

impl Lines {
    /// Returns the next line without its newline, or `None` once the output ended.
    ///
    /// # Errors
    ///
    /// Returns the interrupt error when an interrupt arrives while it waits.
    fn line(&mut self) -> Result<Option<Vec<u8>>> {
        loop {
            if runtime::interrupted() {
                raise_interrupt()?;
            }
            if let Some(end) = self.pending.iter().position(|byte| *byte == b'\n') {
                let mut line: Vec<u8> = self.pending.drain(..=end).collect();
                line.pop();
                return Ok(Some(line));
            }
            if self.ended {
                return Ok((!self.pending.is_empty()).then(|| std::mem::take(&mut self.pending)));
            }
            match self.chunks.recv_timeout(POLL) {
                Ok(chunk) => self.pending.extend_from_slice(&chunk),
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => self.ended = true,
            }
        }
    }
}

/// The pipes dev holds to a spawned command.
#[derive(Debug)]
struct Ends {
    /// Where dev writes the command's input, until it closes.
    stdin: Option<ChildStdin>,
    /// The command's output, when dev reads it.
    lines: Option<Lines>,
}

/// Pipes of spawned commands, by process id.
static PIPES: Mutex<BTreeMap<u32, Ends>> = Mutex::new(BTreeMap::new());

/// Runs `f` on the table of pipes to spawned commands.
fn with_pipes<R>(f: impl FnOnce(&mut BTreeMap<u32, Ends>) -> R) -> R {
    f(&mut PIPES.lock().unwrap_or_else(PoisonError::into_inner))
}

/// Makes writes to `stdin` return `WouldBlock` in place of waiting, so dev can look for an
/// interrupt between tries.
#[cfg(unix)]
fn make_nonblocking(stdin: &ChildStdin) {
    use rustix::fs::{OFlags, fcntl_getfl, fcntl_setfl};

    if let Ok(flags) = fcntl_getfl(stdin) {
        let _ = fcntl_setfl(stdin, flags | OFlags::NONBLOCK);
    }
}

/// Leaves writes to `stdin` waiting, since Windows has no way to poll one.
#[cfg(not(unix))]
fn make_nonblocking(_stdin: &ChildStdin) {}

/// Starts the command without waiting and returns its process id.
///
/// A detached command is left running when dev exits. With `pipe_stdin` or `pipe_stdout` on the
/// spec, dev keeps the matching end of a pipe for [`write_stdin`], [`close_stdin`] and
/// [`read_line`].
///
/// # Errors
///
/// Returns the error of starting the command.
pub fn spawn(spec: &Spec, detached: bool) -> Result<u32> {
    let input = if spec.pipe_stdin {
        Input::Pipe
    } else {
        spec.input()
    };
    let (reader, writer) = if spec.pipe_stdout {
        let (reader, writer) = io::pipe().map_err(|error| Error::io("open a pipe", error))?;
        (Some(reader), Some(writer))
    } else {
        (None, None)
    };
    let mut command = spec.command(input, writer)?;
    let mut child = start(&mut command, spec)?;
    drop(command);
    let pid = child.id();
    let stdin = child.stdin.take();
    if let Some(stdin) = &stdin {
        make_nonblocking(stdin);
    }
    if stdin.is_some() || reader.is_some() {
        let lines = reader.map(|reader| Lines {
            chunks: pump(reader),
            pending: Vec::new(),
            ended: false,
        });
        with_pipes(|pipes| pipes.insert(pid, Ends { stdin, lines }));
    }
    with_live(|live| {
        live.insert(
            pid,
            Live {
                child,
                detached,
                code: None,
            },
        );
    });
    Ok(pid)
}

/// Returns whether dev reads the output of spawned command `pid`.
#[must_use]
pub fn has_lines(pid: u32) -> bool {
    with_pipes(|pipes| pipes.get(&pid).is_some_and(|ends| ends.lines.is_some()))
}

/// Reads the next line of the output of spawned command `pid`, or `None` at its end.
///
/// # Errors
///
/// Returns the interrupt error when an interrupt arrives while it waits.
pub fn read_line(pid: u32) -> Result<Option<Vec<u8>>> {
    with_pipes(
        |pipes| match pipes.get_mut(&pid).and_then(|ends| ends.lines.as_mut()) {
            Some(lines) => lines.line(),
            None => Ok(None),
        },
    )
}

/// Writes `bytes` to the standard input of spawned command `pid`, waiting while its pipe is full.
///
/// The outer result is the interrupt error, and the inner one is why the write failed, such as a
/// command that exited or a pipe already closed.
///
/// # Errors
///
/// Returns the interrupt error when an interrupt arrives while it waits.
pub fn write_stdin(pid: u32, mut bytes: &[u8]) -> Result<io::Result<()>> {
    with_pipes(|pipes| {
        let Some(stdin) = pipes.get_mut(&pid).and_then(|ends| ends.stdin.as_mut()) else {
            return Ok(Err(io::Error::new(
                io::ErrorKind::BrokenPipe,
                "the input is closed",
            )));
        };
        while !bytes.is_empty() {
            match stdin.write(bytes) {
                Ok(0) => return Ok(Err(io::ErrorKind::WriteZero.into())),
                Ok(count) => bytes = &bytes[count..],
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                    if runtime::interrupted() {
                        raise_interrupt()?;
                    }
                    thread::sleep(WAIT_POLL);
                }
                Err(error) => return Ok(Err(error)),
            }
        }
        Ok(Ok(()))
    })
}

/// Closes the standard input of spawned command `pid`, which then reads the end of its input.
pub fn close_stdin(pid: u32) {
    with_pipes(|pipes| {
        if let Some(ends) = pipes.get_mut(&pid) {
            ends.stdin = None;
        }
    });
}

/// Waits up to `secs` seconds, or for as long as it takes with `None`, for a spawned command.
///
/// Returns `None` for an unknown id, and `Some(None)` while the command still runs.
#[must_use]
pub fn wait(pid: u32, secs: Option<f64>) -> Option<Option<i32>> {
    let deadline = secs.map(|secs| Instant::now() + Duration::from_secs_f64(secs.max(0.0)));
    loop {
        let state = with_live(|live| {
            let entry = live.get_mut(&pid)?;
            if entry.code.is_none() {
                entry.code = entry.child.try_wait().ok().flatten().map(decode);
            }
            Some(entry.code)
        })?;
        let expired = deadline.is_some_and(|deadline| Instant::now() >= deadline);
        if state.is_some() || expired || runtime::interrupted() {
            return Some(state);
        }
        thread::sleep(WAIT_POLL);
    }
}

/// Sends `signal` to the group of a spawned command and returns whether it was delivered.
#[must_use]
pub fn kill(pid: u32, signal: i32) -> bool {
    with_live(|live| {
        live.get_mut(&pid).is_some_and(|entry| {
            let pgid = i32::try_from(pid).unwrap_or(i32::MAX);
            signal_group(&mut entry.child, pgid, signal)
        })
    })
}

/// Stops every spawned command that is not detached, TERM first and KILL after a short wait.
pub fn stop_spawned() {
    let pids: Vec<u32> = with_live(|live| {
        live.iter()
            .filter(|(_, entry)| !entry.detached && entry.code.is_none())
            .map(|(pid, _)| *pid)
            .collect()
    });
    for pid in &pids {
        let _ = kill(*pid, signals::TERM);
    }
    let deadline = Instant::now() + STOP_GRACE;
    while Instant::now() < deadline
        && pids
            .iter()
            .any(|pid| matches!(wait(*pid, Some(0.0)), Some(None)))
    {
        thread::sleep(WAIT_POLL);
    }
    for pid in &pids {
        let _ = kill(*pid, signals::KILL);
    }
}

#[cfg(all(test, unix))]
mod tests {
    use std::cell::Cell;
    use std::ffi::OsString;
    use std::io::{self, Read};
    use std::os::unix::process::CommandExt;
    use std::process::{Child, Command, Stdio};
    use std::sync::mpsc;
    use std::thread;
    use std::time::{Duration, Instant};

    use super::{
        Copied, DRAIN_GRACE, Error, Group, NOT_EXECUTABLE_EXIT, NOT_FOUND_EXIT, REPORT_INTERVAL,
        SIGNAL_EXIT_BASE, Sink, Spec, TIMEOUT_EXIT, WATCHER_SCRIPT, capture, capture_timed, copy,
        decode, failed_code, reason, signals, watch_output,
    };

    fn spec(words: &[&str]) -> Spec {
        Spec {
            argv: words.iter().map(OsString::from).collect(),
            ..Spec::default()
        }
    }

    fn io_error(code: i32) -> Error {
        Error::io("start x", io::Error::from_raw_os_error(code))
    }

    #[test]
    fn reason_should_drop_the_os_error_tail() {
        let error = io_error(2);
        assert!(!reason(&error).contains("os error"));
        assert_eq!(failed_code(&error), NOT_FOUND_EXIT);
    }

    #[test]
    fn failed_code_should_say_126_for_a_file_that_cannot_run() {
        assert_eq!(failed_code(&io_error(13)), NOT_EXECUTABLE_EXIT);
    }

    /// Kills and reaps its child when the test ends, whether it passed or failed.
    struct Reaped(Child);

    impl Drop for Reaped {
        fn drop(&mut self) {
            drop(self.0.kill());
            drop(self.0.wait());
        }
    }

    #[test]
    fn watcher_script_should_kill_the_group_under_dash_when_its_input_ends() {
        if Command::new("dash").args(["-c", "exit"]).status().is_err() {
            return;
        }
        let mut dash = Reaped(
            Command::new("dash")
                .args(["-c", WATCHER_SCRIPT])
                .stdin(Stdio::piped())
                .stdout(Stdio::null())
                .process_group(0)
                .spawn()
                .unwrap(),
        );
        let pgid = i32::try_from(dash.0.id()).unwrap();
        let mut sleeper = Reaped(
            Command::new("sleep")
                .arg("30")
                .process_group(pgid)
                .spawn()
                .unwrap(),
        );
        drop(dash.0.stdin.take());
        assert_eq!(
            decode(dash.0.wait().unwrap()),
            SIGNAL_EXIT_BASE + signals::KILL
        );
        let status = sleeper.0.wait().unwrap();
        assert_eq!(decode(status), SIGNAL_EXIT_BASE + signals::KILL);
    }

    #[test]
    fn watcher_script_should_outlast_an_int_a_term_and_a_hup_to_its_group_under_dash() {
        if Command::new("dash").args(["-c", "exit"]).status().is_err() {
            return;
        }
        let mut dash = Reaped(
            Command::new("dash")
                .args(["-c", WATCHER_SCRIPT])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .process_group(0)
                .spawn()
                .unwrap(),
        );
        let pgid = i32::try_from(dash.0.id()).unwrap();
        let mut ready = [0u8; 1];
        dash.0
            .stdout
            .take()
            .unwrap()
            .read_exact(&mut ready)
            .unwrap();
        for signal in [signals::INT, signals::TERM, signals::HUP] {
            assert!(signals::send(-pgid, signal));
        }
        thread::sleep(Duration::from_millis(300));
        assert!(dash.0.try_wait().unwrap().is_none());
        drop(dash.0.stdin.take());
        assert_eq!(
            decode(dash.0.wait().unwrap()),
            SIGNAL_EXIT_BASE + signals::KILL
        );
    }

    #[test]
    fn decode_should_add_the_signal_to_128() {
        let status = Command::new("sh")
            .args(["-c", "kill -TERM $$"])
            .status()
            .unwrap();
        assert_eq!(decode(status), SIGNAL_EXIT_BASE + signals::TERM);
    }

    #[test]
    fn capture_should_keep_words_with_quotes_and_spaces_unchanged() {
        let (out, code) = capture(&spec(&["printf", "%s", "a b;$(id)'\"`"]), None).unwrap();
        assert_eq!(out, b"a b;$(id)'\"`");
        assert_eq!(code, 0);
    }

    #[test]
    fn capture_should_feed_the_input_to_the_command() {
        let (out, code) = capture(&spec(&["cat"]), Some(b"fed\n")).unwrap();
        assert_eq!(out, b"fed\n");
        assert_eq!(code, 0);
    }

    #[test]
    fn capture_timed_should_report_124_when_the_limit_hits() {
        let mut seen = Vec::new();
        let mut own = spec(&["sh", "-c", "echo before; sleep 30"]);
        own.group = Group::Own;
        let (out, code) = capture_timed(&own, 0.3, None, false, &mut |text| {
            seen.extend_from_slice(text);
            Ok(())
        })
        .unwrap();
        assert_eq!(code, TIMEOUT_EXIT);
        assert_eq!(out, b"before\n");
        assert_eq!(seen, out);
    }

    #[test]
    fn watch_output_should_keep_a_chunk_that_arrives_after_the_command_exited() {
        let mut child = Command::new("true").spawn().unwrap();
        let pgid = i32::try_from(child.id()).unwrap();
        let (sender, receiver) = mpsc::channel();
        let sending = thread::spawn(move || {
            thread::sleep(DRAIN_GRACE / 2);
            sender.send(b"late\n".to_vec()).unwrap();
        });
        let (out, code, interrupted) =
            watch_output(&mut child, pgid, 0.0, false, &receiver, &mut |_| Ok(())).unwrap();
        sending.join().unwrap();
        assert_eq!(out, b"late\n");
        assert_eq!(code, 0);
        assert!(!interrupted);
    }

    #[test]
    fn watch_output_should_keep_every_chunk_of_a_stream_that_outlasts_the_grace() {
        let mut child = Command::new("true").spawn().unwrap();
        let pgid = i32::try_from(child.id()).unwrap();
        let (sender, receiver) = mpsc::channel();
        let sending = thread::spawn(move || {
            for _ in 0..4 {
                thread::sleep(DRAIN_GRACE / 2);
                sender.send(b"x".to_vec()).unwrap();
            }
        });
        let (out, _, _) =
            watch_output(&mut child, pgid, 0.0, false, &receiver, &mut |_| Ok(())).unwrap();
        sending.join().unwrap();
        assert_eq!(out, b"xxxx");
    }

    #[test]
    fn capture_timed_should_return_when_a_grandchild_holds_the_pipe() {
        let mut own = spec(&["sh", "-c", "sleep 30 & echo $!"]);
        own.group = Group::Own;
        let started = Instant::now();
        let (out, code) = capture_timed(&own, 60.0, None, false, &mut |_| Ok(())).unwrap();
        let waited = started.elapsed();
        let grandchild = String::from_utf8(out).unwrap();
        drop(Command::new("kill").arg(grandchild.trim()).status());
        assert_eq!(code, 0);
        assert!(waited < DRAIN_GRACE * 5, "{waited:?}");
    }

    #[test]
    fn capture_timed_should_start_the_command_in_the_group_its_watcher_leads() {
        let mut own = spec(&["sh", "-c", "ps -o pgid= -p $$; ps -ax -ww -o pgid=,args="]);
        own.group = Group::Own;
        let (out, code) = capture_timed(&own, 10.0, None, false, &mut |_| Ok(())).unwrap();
        assert_eq!(code, 0);
        let text = String::from_utf8(out).unwrap();
        let mut lines = text.lines();
        let group = lines.next().unwrap().trim();
        let watchers = lines
            .filter(|line| {
                line.trim_start()
                    .split_once(' ')
                    .is_some_and(|(pgid, args)| pgid == group && args.contains(WATCHER_SCRIPT))
            })
            .count();
        assert_eq!(watchers, 1, "{text}");
    }

    #[test]
    fn capture_should_keep_a_megabyte_on_each_stream_when_they_merge() {
        let mut both = spec(&[
            "sh",
            "-c",
            "head -c 1000000 /dev/zero; head -c 1000000 /dev/zero >&2",
        ]);
        both.stderr = Sink::Merge;
        let (out, code) = capture(&both, None).unwrap();
        assert_eq!(out.len(), 2_000_000);
        assert_eq!(code, 0);
    }

    #[test]
    fn copy_should_report_once_per_interval_and_once_at_the_end() {
        const PER_INTERVAL: u8 = 10;
        const READS: u8 = 5 * PER_INTERVAL + PER_INTERVAL / 2;

        // Feed one byte per read and move the fake clock a tenth of an interval per read
        let step = REPORT_INTERVAL / u32::from(PER_INTERVAL);
        let (sender, chunks) = mpsc::channel();
        for byte in 0..READS {
            sender.send(Ok(vec![byte])).unwrap();
        }
        drop(sender);
        let base = Instant::now();
        let ticks = Cell::new(0_u32);
        let mut calls = Vec::new();
        let mut sink = Vec::new();

        // Run the copy loop against the fake clock
        let ended = copy(
            &chunks,
            Some(&mut sink),
            None,
            &mut |count| {
                calls.push((count, step * (ticks.get() - 1)));
                Ok(())
            },
            &mut || {
                let at = base + step * ticks.get();
                ticks.set(ticks.get() + 1);
                at
            },
        )
        .unwrap();

        // The loop reports less often than it reads
        assert_eq!(ended, Copied::Drained);
        assert!(usize::from(READS) > calls.len());
        let (last, earlier) = calls.split_last().unwrap();
        assert!(
            earlier
                .windows(2)
                .all(|pair| pair[1].1 - pair[0].1 >= REPORT_INTERVAL)
        );

        // It reports a running count before the end, and the full count at the end
        assert!(earlier.iter().any(|call| call.0 < u64::from(READS)));
        let counts: Vec<u64> = earlier.iter().map(|call| call.0).collect();
        let per_interval = u64::from(PER_INTERVAL);
        assert_eq!(
            counts,
            (1..=5).map(|n| n * per_interval).collect::<Vec<_>>()
        );
        assert_eq!(last.0, u64::from(READS));
        assert_eq!(sink, (0..READS).collect::<Vec<u8>>());
    }

    #[test]
    fn capture_should_pass_a_large_input_through_to_a_large_output() {
        let input = vec![b'x'; 1_000_000];
        let (out, code) = capture(&spec(&["cat"]), Some(&input)).unwrap();
        assert_eq!(out, input);
        assert_eq!(code, 0);
    }
}
