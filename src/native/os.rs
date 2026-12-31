use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::io::{self, BufRead, IsTerminal, Read};
use std::path::{Path, PathBuf};
use std::result::Result as StdResult;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use std::{env, thread};

use ::which::WhichConfig;
use ::which::sys::{RealSys, Sys};
use mlua::{
    AnyUserData, Function, IntoLuaMulti, Lua, LuaString, MultiValue, Nil, Table, Value, Variadic,
};

use crate::native::process::{self, Group, Sink, Spec};
use crate::native::{progress, signals};
use crate::{Error, Result, luau, native_fn, overlay, runtime};

/// Name of this module under `dev`.
pub const NAME: &str = "os";

/// Type name the methods of standard output and standard error are registered under.
const WRITER: &str = "Writer";

/// Type name the methods of standard input are registered under.
const READER: &str = "Reader";

/// Type name the process methods are registered under.
const PROC: &str = "Process";

/// Type name the options of `run`, `capture` and `exec` are registered under.
const RUN_OPTS: &str = "RunOpts";

/// Type name the options of `spawn` are registered under.
const SPAWN_OPTS: &str = "SpawnOpts";

/// The fields of the options `run`, `capture`, `exec` and `spawn` share, with the doc of each.
const RUN_FIELDS: [(&str, &str, &str); 6] = [
    (
        "env",
        "{ [string]: string | number }?",
        "Variables to set over dev's own.",
    ),
    ("unset", "{ string }?", "Variable names to remove."),
    ("cwd", "string?", "The folder to run in."),
    (
        "stdin",
        "(\"null\" | { file: string })?",
        "`\"null\"` for /dev/null, or `{ file = path }` to read that file.",
    ),
    (
        "stdout",
        "string?",
        "`\"null\"`, `\"inherit\"` or a file path.",
    ),
    (
        "stderr",
        "string?",
        "`\"null\"`, `\"inherit\"`, `\"stdout\"` or a file path.",
    ),
];

/// The stream fields of `SpawnOpts`, which add `"pipe"` to what `RUN_FIELDS` allows.
const SPAWN_STREAMS: [(&str, &str, &str); 2] = [
    (
        "stdin",
        "(\"null\" | \"pipe\" | { file: string })?",
        "`\"null\"` for /dev/null, `\"pipe\"` for a `stdin` handle, or `{ file = path }`.",
    ),
    (
        "stdout",
        "string?",
        "`\"null\"`, `\"inherit\"`, `\"pipe\"` to read `lines`, or a file path.",
    ),
];

/// Module name the exit hook is registered under, which type files skip.
const EXIT_HOOK: &str = "_exit";

/// Registry slot of the `dev.os.defaults` table, which every spawn reads.
const DEFAULTS_KEY: &str = "dev.os.defaults";

/// Registry slot of the methods of a spawned process.
const PROC_METHODS_KEY: &str = "dev.os.proc";

/// Registry slot of the methods of the pipe to a spawned process's standard input.
const PROC_STDIN_METHODS_KEY: &str = "dev.os.proc_stdin";

/// Registry slot of the function that stops spawned processes when dev exits.
const STOP_KEY: &str = "dev.os.stop";

/// Whether the exit cleanup that stops spawned processes is registered.
static STOP_HOOKED: AtomicBool = AtomicBool::new(false);

/// Longest sleep `nap` takes, in seconds.
const MAX_NAP_SECS: f64 = 1e9;

/// The file kinds a mode names, by their file type bits, with the name of each.
const KINDS: [(i64, &str, &str); 3] = [
    (0x8000, "FILE", "file"),
    (0x4000, "DIR", "dir"),
    (0xA000, "LINK", "link"),
];

/// Name of every other kind of file.
const OTHER_KIND: (&str, &str) = ("OTHER", "other");

/// Stream value that discards the output or gives the child an empty input.
const NULL: &str = "null";

/// Stream value that leaves a stream as dev's own.
const INHERIT: &str = "inherit";

/// Stream value that sends standard error into standard output.
const STDOUT: &str = "stdout";

/// Stream value that is never valid, since standard output cannot merge into standard error.
const STDERR: &str = "stderr";

/// Stream value that opens a pipe between dev and a spawned child.
const PIPE: &str = "pipe";

/// Name of `spawn`, the one function that opens pipes.
const SPAWN: &str = "spawn";

/// Type name the pipe to a spawned child's standard input is registered under.
const PROC_STDIN: &str = "ProcessStdin";

/// Separator between the folders of PATH.
#[cfg(unix)]
const PATH_SEPARATOR: &str = ":";

/// Separator between the folders of PATH.
#[cfg(not(unix))]
const PATH_SEPARATOR: &str = ";";

/// Extensions a program may carry when `PATHEXT` is unset.
const DEFAULT_PATHEXT: &str = ".COM;.EXE;.BAT;.CMD";

/// The file type bits of a mode.
const S_IFMT: i64 = 0xF000;

/// The random device `random_bytes` reads.
#[cfg(unix)]
const RANDOM_DEVICE: &str = "/dev/urandom";

/// How long `nap` sleeps between looks for an interrupt.
const NAP_SLICE: Duration = Duration::from_millis(50);

/// Verbosity at which every spawn is written to standard error.
const SHOW_LEVEL: u8 = 2;

/// Start of the program, from which `monotonic` counts.
static START: OnceLock<Instant> = OnceLock::new();

/// Installs the handlers that turn SIGINT, SIGTERM and SIGHUP into a Luau interrupt.
pub fn install_signals() {
    signals::install();
}

native_fn! {
    /// Enters folder `path`, so dev and every program it starts afterwards run there.
    ///
    /// Returns true, or `nil` and the reason when the folder cannot be entered.
    ///
    /// # Errors
    ///
    /// Raises no Lua error of its own.
    pub fn chdir(_lua: &Lua, path: String) -> mlua::Result<StdResult<bool, String>> {
        Ok(enter(&path).map(|()| true).map_err(|error| error.to_string()))
    }
}

/// Makes `path` dev's working folder and sets `PWD` to it for the programs dev starts.
fn enter(path: &str) -> Result<()> {
    env::set_current_dir(path).map_err(|source| Error::io(format!("enter {path}"), source))?;
    let pwd = env::current_dir().map_err(|source| Error::io("read the working folder", source))?;
    overlay::set("PWD", Some(&pwd.display().to_string()));
    Ok(())
}

native_fn! {
    /// Returns the value of environment variable `name`, or `nil` when it is not set.
    ///
    /// # Errors
    ///
    /// Returns the Lua error when the string cannot be created.
    pub fn getenv(lua: &Lua, name: String) -> mlua::Result<Option<LuaString>> {
        if name.is_empty() || name.contains(['=', '\0']) {
            return Ok(None);
        }
        overlay::get(&name)
            .map(|value| lua.create_string(value.as_bytes()))
            .transpose()
    }
}

native_fn! {
    /// Sets environment variable `name` to `value`, or removes it when `value` is `nil`.
    ///
    /// # Errors
    ///
    /// Raises when `name` is empty or holds `=` or a NUL byte, or `value` holds a NUL byte.
    pub fn setenv(_lua: &Lua, name: String, value: Option<String>) -> mlua::Result<()> {
        if !settable_name(name.as_bytes()) {
            return Err(mlua::Error::runtime(format!(
                "bad argument #1 to 'setenv' (invalid variable name {name:?})"
            )));
        }
        if value.as_deref().is_some_and(|text| text.contains('\0')) {
            return Err(mlua::Error::runtime(
                "bad argument #2 to 'setenv' (value has a NUL byte)",
            ));
        }
        overlay::set(&name, value.as_deref());
        Ok(())
    }
}

native_fn! {
    /// Returns a copy of the environment, by variable name.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn vars(_lua: &Lua) -> mlua::Result<BTreeMap<String, String>> {
        Ok(overlay::vars())
    }
}

native_fn! {
    /// Names the operating system: `Darwin`, `Linux` or `Windows`.
    ///
    /// # Errors
    ///
    /// Never fails.
    #[luau = "() -> string"]
    pub fn name(_lua: &Lua) -> mlua::Result<String> {
        let name = match env::consts::OS {
            "macos" => "Darwin",
            "linux" => "Linux",
            "windows" => "Windows",
            other => other,
        };
        Ok(name.to_owned())
    }
}

native_fn! {
    /// Names the processor architecture, as Rust's target names it.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn arch(_lua: &Lua) -> mlua::Result<String> {
        Ok(env::consts::ARCH.to_owned())
    }
}

native_fn! {
    /// Returns the real user id of the process.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn getuid(_lua: &Lua) -> mlua::Result<u32> {
        Ok(real_user_id())
    }
}

/// Returns the real user id of the process.
#[must_use]
#[cfg(unix)]
fn real_user_id() -> u32 {
    rustix::process::getuid().as_raw()
}

/// Returns the id that stands for a user who is never root, where the platform has no user ids.
#[must_use]
#[cfg(not(unix))]
fn real_user_id() -> u32 {
    u32::MAX
}

/// Turns bytes into an `OsString`, replacing what is not UTF-8 where the platform needs it.
#[must_use]
#[cfg(unix)]
fn os_string(bytes: Vec<u8>) -> OsString {
    use std::os::unix::ffi::OsStringExt;

    OsString::from_vec(bytes)
}

/// Turns bytes into an `OsString`, replacing what is not UTF-8 where the platform needs it.
#[must_use]
#[cfg(not(unix))]
fn os_string(bytes: Vec<u8>) -> OsString {
    OsString::from(String::from_utf8_lossy(&bytes).into_owned())
}

native_fn! {
    /// Returns the process id of dev.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn getpid(_lua: &Lua) -> mlua::Result<u32> {
        Ok(std::process::id())
    }
}

native_fn! {
    /// Returns whether descriptor `fd`, 0, 1 or 2, is a terminal.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn isatty(_lua: &Lua, fd: i32) -> mlua::Result<bool> {
        Ok(match fd {
            0 => io::stdin().is_terminal(),
            1 => io::stdout().is_terminal(),
            2 => io::stderr().is_terminal(),
            _ => false,
        })
    }
}

native_fn! {
    /// Sleeps for `secs` seconds, which may be a fraction, and wakes early on an interrupt.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn nap(_lua: &Lua, secs: f64) -> mlua::Result<()> {
        let deadline = Instant::now() + Duration::from_secs_f64(secs.clamp(0.0, MAX_NAP_SECS));
        while !runtime::interrupted() {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                break;
            }
            thread::sleep(left.min(NAP_SLICE));
        }
        Ok(())
    }
}

native_fn! {
    /// Returns seconds from a clock that never goes back.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn monotonic(_lua: &Lua) -> mlua::Result<f64> {
        Ok(START.get_or_init(Instant::now).elapsed().as_secs_f64())
    }
}

/// Fills `bytes` from the random device, or returns the reason it could not.
#[cfg(unix)]
fn fill_random(bytes: &mut [u8]) -> StdResult<(), String> {
    use std::fs::File;

    let read = File::open(RANDOM_DEVICE).and_then(|mut device| device.read_exact(bytes));
    match read {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => Err(format!(
            "The random device {RANDOM_DEVICE} returned too few bytes."
        )),
        Err(error) => Err(process::reason(&Error::io("read the random device", error))),
    }
}

/// Fills `bytes` from the system random source, or returns the reason it could not.
#[cfg(not(unix))]
fn fill_random(bytes: &mut [u8]) -> StdResult<(), String> {
    getrandom::fill(bytes).map_err(|error| format!("Cannot read random bytes: {error}."))
}

native_fn! {
    /// Reads exactly `count` random bytes, or returns `nil` and the reason.
    ///
    /// # Errors
    ///
    /// Returns the Lua error when the string cannot be created.
    pub fn random_bytes(lua: &Lua, count: usize) -> mlua::Result<StdResult<LuaString, String>> {
        let mut bytes = vec![0u8; count];
        match fill_random(&mut bytes) {
            Ok(()) => Ok(Ok(lua.create_string(&bytes)?)),
            Err(reason) => Ok(Err(reason)),
        }
    }
}

native_fn! {
    /// Adds `dirs` to the end of PATH, so a tool already on PATH still wins.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn append_path(_lua: &Lua, dirs: Vec<String>) -> mlua::Result<()> {
        if dirs.is_empty() {
            return Ok(());
        }
        let added = dirs.join(PATH_SEPARATOR);
        let path = match overlay::get("PATH") {
            Some(old) if !old.is_empty() => format!("{old}{PATH_SEPARATOR}{added}"),
            _ => added,
        };
        overlay::set("PATH", Some(&path));
        Ok(())
    }
}

native_fn! {
    /// Finds `name` on PATH and returns its absolute path, or `nil` when there is none.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn which(_lua: &Lua, name: String) -> mlua::Result<Option<String>> {
        Ok(find_program(&name).map(|path| path.to_string_lossy().into_owned()))
    }
}

/// Returns the absolute path of the executable file `name` names, searching PATH when it has no
/// slash.
fn find_program(name: &str) -> Option<PathBuf> {
    let cwd = env::current_dir().ok()?;
    find_in(name, overlay::get("PATH").as_deref(), &pathext(), cwd)
}

/// Returns the executable file `name` names, searching the folders of `path` and reading a name
/// with a slash from `cwd`, with the extensions of `pathext` tried on Windows.
///
/// A missing `path` leaves only a name with a slash to find.
fn find_in(name: &str, path: Option<&str>, pathext: &str, cwd: PathBuf) -> Option<PathBuf> {
    if name.is_empty() {
        return None;
    }
    WhichConfig::new_with_sys(LookupSys { path, pathext })
        .binary_name(OsString::from(name))
        .custom_cwd(cwd)
        .first_result()
        .ok()
}

/// The system a program lookup sees: the `PATH` and `PATHEXT` it was given, and the real system
/// for everything else.
struct LookupSys<'a> {
    /// The `PATH` to search, or none when it is unset.
    path: Option<&'a str>,
    /// The `PATHEXT` that lists the extensions to try on Windows.
    pathext: &'a str,
}

impl Sys for LookupSys<'_> {
    type Metadata = <RealSys as Sys>::Metadata;
    type ReadDirEntry = <RealSys as Sys>::ReadDirEntry;

    fn is_windows(&self) -> bool {
        RealSys.is_windows()
    }

    fn current_dir(&self) -> io::Result<PathBuf> {
        RealSys.current_dir()
    }

    fn home_dir(&self) -> Option<PathBuf> {
        RealSys.home_dir()
    }

    fn env_split_paths(&self, paths: &OsStr) -> Vec<PathBuf> {
        RealSys.env_split_paths(paths)
    }

    fn env_path(&self) -> Option<OsString> {
        self.path.map(OsString::from)
    }

    fn env_path_ext(&self) -> Option<OsString> {
        Some(OsString::from(self.pathext))
    }

    fn metadata(&self, path: &Path) -> io::Result<Self::Metadata> {
        RealSys.metadata(path)
    }

    fn symlink_metadata(&self, path: &Path) -> io::Result<Self::Metadata> {
        RealSys.symlink_metadata(path)
    }

    fn read_dir(
        &self,
        path: &Path,
    ) -> io::Result<Box<dyn Iterator<Item = io::Result<Self::ReadDirEntry>>>> {
        RealSys.read_dir(path)
    }

    fn is_valid_executable(&self, path: &Path) -> io::Result<bool> {
        RealSys.is_valid_executable(path)
    }
}

/// Returns whether `name` ends in one of the `;`-separated extensions of `pathext`, ignoring case.
#[must_use]
pub fn has_pathext(name: &str, pathext: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    pathext
        .split(';')
        .filter(|extension| !extension.is_empty())
        .any(|extension| lower.ends_with(&extension.to_ascii_lowercase()))
}

/// Returns the extensions a program may carry: `PATHEXT` on Windows, none elsewhere.
#[must_use]
pub fn pathext() -> String {
    if cfg!(windows) {
        overlay::get("PATHEXT").unwrap_or_else(|| DEFAULT_PATHEXT.to_owned())
    } else {
        String::new()
    }
}

/// Quotes `arg` as one shell word.
fn quote_bytes(arg: &[u8]) -> Vec<u8> {
    let mut word = vec![b'\''];
    for byte in arg {
        if *byte == b'\'' {
            word.extend_from_slice(b"'\\''");
        } else {
            word.push(*byte);
        }
    }
    word.push(b'\'');
    word
}

native_fn! {
    /// Quotes `arg` as one shell word in single quotes.
    ///
    /// # Errors
    ///
    /// Raises when `arg` is not a string or holds a NUL byte.
    #[luau = "(arg: string) -> string"]
    pub fn quote(lua: &Lua, arg: Value) -> mlua::Result<LuaString> {
        let Value::String(text) = arg else {
            return Err(mlua::Error::runtime(format!(
                "quote expects a string, got {}",
                arg.type_name()
            )));
        };
        let bytes = text.as_bytes();
        if bytes.contains(&0) {
            return Err(mlua::Error::runtime(
                "quote cannot take an argument with a NUL byte",
            ));
        }
        lua.create_string(quote_bytes(&bytes))
    }
}

native_fn! {
    /// Joins `argv` into one shell command with every word quoted.
    ///
    /// # Errors
    ///
    /// Raises when `argv` is empty or a word holds a NUL byte.
    #[luau = "(argv: { string }) -> string"]
    pub fn command(lua: &Lua, argv: Value) -> mlua::Result<LuaString> {
        let Value::Table(table) = argv else {
            return Err(mlua::Error::runtime("command expects a non-empty argv list"));
        };
        let words: Vec<LuaString> = table.sequence_values().collect::<mlua::Result<_>>()?;
        if words.is_empty() {
            return Err(mlua::Error::runtime("command expects a non-empty argv list"));
        }
        let mut line = Vec::new();
        for (index, word) in words.iter().enumerate() {
            let bytes = word.as_bytes();
            if bytes.contains(&0) {
                return Err(mlua::Error::runtime(
                    "quote cannot take an argument with a NUL byte",
                ));
            }
            if index > 0 {
                line.push(b' ');
            }
            line.extend(quote_bytes(&bytes));
        }
        lua.create_string(line)
    }
}

native_fn! {
    /// Names the kind of file a raw `st_mode` describes: `file`, `dir`, `link` or `other`.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn kind_of(_lua: &Lua, mode: i64) -> mlua::Result<String> {
        let kind = KINDS
            .iter()
            .find(|(bits, _, _)| *bits == mode & S_IFMT)
            .map_or(OTHER_KIND.1, |(_, _, name)| name);
        Ok((*kind).to_owned())
    }
}

/// Describes a Luau value as a variable name in an error.
fn describe(value: &Value) -> String {
    match value {
        Value::String(text) => text.to_string_lossy(),
        Value::Integer(number) => number.to_string(),
        Value::Number(number) => number.to_string(),
        other => other.type_name().to_owned(),
    }
}

/// Returns whether `name` is a valid variable name.
fn valid_name(name: &[u8]) -> bool {
    let mut bytes = name.iter();
    matches!(bytes.next(), Some(b'A'..=b'Z' | b'a'..=b'z' | b'_'))
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || *byte == b'_')
}

/// Returns whether `name` is one that `os.setenv` takes, which `unset` also takes.
fn settable_name(name: &[u8]) -> bool {
    !name.is_empty() && !name.iter().any(|byte| matches!(byte, b'=' | 0))
}

/// Raises the error for an invalid variable name, quoting the name.
fn bad_name(name: &str) -> mlua::Error {
    mlua::Error::runtime(format!("env name {name:?} is not a valid variable name"))
}

/// Reads an environment table into name and value bytes.
fn read_env(table: Option<Table>) -> mlua::Result<Vec<(Vec<u8>, Vec<u8>)>> {
    let mut pairs = Vec::new();
    let Some(table) = table else {
        return Ok(pairs);
    };
    for pair in table.pairs::<Value, Value>() {
        let (name, value) = pair?;
        let Value::String(name_text) = &name else {
            return Err(bad_name(&describe(&name)));
        };
        let text = match &value {
            Value::String(text) => text.as_bytes().to_vec(),
            Value::Integer(number) => number.to_string().into_bytes(),
            Value::Number(number) => number.to_string().into_bytes(),
            other => {
                return Err(mlua::Error::runtime(format!(
                    "env value of {} must be a string, got {}",
                    name_text.to_string_lossy(),
                    other.type_name()
                )));
            }
        };
        pairs.push((name_text.as_bytes().to_vec(), text));
    }
    Ok(pairs)
}

/// Reads a list of variable names.
fn read_names(table: Option<Table>) -> mlua::Result<Vec<Vec<u8>>> {
    let Some(table) = table else {
        return Ok(Vec::new());
    };
    table
        .sequence_values::<LuaString>()
        .map(|name| name.map(|text| text.as_bytes().to_vec()))
        .collect()
}

/// Turns a stream option into a sink.
fn sink_of(text: Option<String>, merge: Option<&str>) -> Sink {
    match text.as_deref() {
        None | Some(INHERIT) => Sink::Inherit,
        Some(NULL) => Sink::Null,
        Some(word) if Some(word) == merge => Sink::Merge,
        Some(path) => Sink::Append(PathBuf::from(path)),
    }
}

/// Builds the command to start from `argv` and the options table `opts`.
///
/// `who` names the function in errors, and `streams` says whether the stream options count.
fn spec_of(
    lua: &Lua,
    who: &str,
    argv: &[LuaString],
    opts: Option<&Table>,
    streams: bool,
) -> mlua::Result<Spec> {
    if argv.is_empty() {
        return Err(mlua::Error::runtime(format!(
            "{who} expects a non-empty argv list"
        )));
    }
    let mut words = Vec::new();
    for word in argv {
        let bytes = word.as_bytes();
        if bytes.contains(&0) {
            return Err(mlua::Error::runtime(format!(
                "{who} cannot take an argument with a NUL byte"
            )));
        }
        words.push(os_string(bytes.to_vec()));
    }
    let defaults: Table = lua.named_registry_value(DEFAULTS_KEY)?;
    let mut merged: BTreeMap<Vec<u8>, Vec<u8>> =
        read_env(defaults.get("env")?)?.into_iter().collect();
    let mut unset = read_names(defaults.get("unset")?)?;
    for name in &unset {
        merged.remove(name);
    }
    let own_unset = match opts {
        Some(opts) => read_names(opts.get("unset")?)?,
        None => Vec::new(),
    };
    if let Some(opts) = opts {
        merged.extend(read_env(opts.get("env")?)?);
    }
    for name in &own_unset {
        merged.remove(name);
    }
    unset.extend(own_unset);
    for name in merged.keys() {
        if !valid_name(name) {
            return Err(bad_name(&String::from_utf8_lossy(name)));
        }
    }
    for name in &unset {
        if !settable_name(name) {
            return Err(bad_name(&String::from_utf8_lossy(name)));
        }
    }
    let mut spec = Spec {
        argv: words,
        env_set: merged
            .into_iter()
            .map(|(name, value)| (os_string(name), os_string(value)))
            .collect(),
        env_unset: unset.into_iter().map(os_string).collect(),
        ..Spec::default()
    };
    let Some(opts) = opts else {
        return Ok(spec);
    };
    spec.cwd = opts.get::<Option<String>>("cwd")?.map(PathBuf::from);
    if !streams {
        return Ok(spec);
    }
    let mut stdout: Option<String> = opts.get("stdout")?;
    let stderr: Option<String> = opts.get("stderr")?;
    match opts.get::<Value>("stdin")? {
        Value::Nil => {}
        Value::String(word) if word.as_bytes() == NULL.as_bytes() => spec.null_stdin = true,
        Value::String(word) if word.as_bytes() == PIPE.as_bytes() => spec.pipe_stdin = true,
        Value::Table(table) => match table.get::<Value>("file")? {
            Value::String(path) => {
                spec.stdin_file = Some(PathBuf::from(os_string(path.as_bytes().to_vec())));
            }
            _ => return Err(bad_stdin()),
        },
        _ => return Err(bad_stdin()),
    }
    if matches!(stdout.as_deref(), Some(STDOUT | STDERR)) || stderr.as_deref() == Some(STDERR) {
        return Err(mlua::Error::runtime(
            "only stderr can merge, and only into stdout",
        ));
    }
    if stdout.as_deref() == Some(PIPE) {
        stdout = None;
        spec.pipe_stdout = true;
    }
    if (spec.pipe_stdin || spec.pipe_stdout) && who != SPAWN {
        return Err(mlua::Error::runtime(format!(
            "{who} cannot pipe stdin or stdout, only spawn can"
        )));
    }
    spec.stdout = sink_of(stdout, None);
    spec.stderr = sink_of(stderr, Some(STDOUT));
    Ok(spec)
}

/// Returns the error for a `stdin` option that is not "null", "pipe" or `{ file = path }`.
fn bad_stdin() -> mlua::Error {
    mlua::Error::runtime(r#"stdin must be "null", "pipe", { file = path } or unset"#)
}

/// Returns argv from a Luau list.
fn argv_of(argv: &Table) -> mlua::Result<Vec<LuaString>> {
    argv.sequence_values().collect()
}

/// Returns the verbosity level of this run.
fn level(lua: &Lua) -> u8 {
    runtime::require(lua, "@dev/globals")
        .ok()
        .and_then(|value| value.as_table().cloned())
        .and_then(|table| table.get::<Option<u8>>("level").ok().flatten())
        .unwrap_or(0)
}

/// Writes the command to standard error when `defaults.show` or the verbosity asks for it.
fn announce(lua: &Lua, spec: &Spec) -> mlua::Result<()> {
    let defaults: Table = lua.named_registry_value(DEFAULTS_KEY)?;
    let show = defaults.get::<Option<bool>>("show")?.unwrap_or(false);
    if show || level(lua) >= SHOW_LEVEL {
        let mut line = b"+ ".to_vec();
        for (index, word) in spec.argv.iter().enumerate() {
            if index > 0 {
                line.push(b' ');
            }
            line.extend(quote_bytes(word.as_encoded_bytes()));
        }
        line.push(b'\n');
        runtime::write_err(&line);
    }
    Ok(())
}

/// Announces the command and flushes dev's streams, ahead of a spawn.
fn prepare(lua: &Lua, spec: &Spec) -> mlua::Result<()> {
    announce(lua, spec)?;
    runtime::flush_out(lua)
}

/// Reports a command that could not run and returns the status a shell gives.
fn could_not_run(spec: &Spec, error: &Error) -> i32 {
    let program = spec.argv[0].to_string_lossy();
    crate::log::mark_error();
    runtime::write_err(
        format!(
            "The command `{program}` could not run: {}.\n",
            process::reason(error)
        )
        .as_bytes(),
    );
    process::failed_code(error)
}

/// Returns the reason a spawn failed, naming the program.
fn named_reason(spec: &Spec, error: &Error) -> String {
    format!(
        "{}: {}",
        spec.argv[0].to_string_lossy(),
        process::reason(error)
    )
}

native_fn! {
    /// Runs `argv` with the terminal's streams and returns its exit status.
    ///
    /// A command killed by a signal gives 128 plus the signal. A command that cannot start gives
    /// 127 or 126 after a message on standard error.
    ///
    /// # Errors
    ///
    /// Raises on a bad option or a NUL byte in a word.
    #[luau = "(argv: { string }, opts: RunOpts?) -> number"]
    pub fn run(lua: &Lua, argv: Table, opts: Option<Table>) -> mlua::Result<i32> {
        let spec = spec_of(lua, "run", &argv_of(&argv)?, opts.as_ref(), true)?;
        prepare(lua, &spec)?;
        match process::run(&spec) {
            Ok(code) => Ok(code),
            Err(error @ Error::Io { .. }) => Ok(could_not_run(&spec, &error)),
            Err(error) => Err(error.into()),
        }
    }
}

/// Starts `spec` and collects its output, turning a failure to start into a status.
fn collect(lua: &Lua, spec: &Spec, input: Option<&[u8]>) -> mlua::Result<(LuaString, i32)> {
    prepare(lua, spec)?;
    match process::capture(spec, input) {
        Ok((out, code)) => Ok((lua.create_string(out)?, code)),
        Err(error @ Error::Io { .. }) => Ok((lua.create_string("")?, could_not_run(spec, &error))),
        Err(error) => Err(error.into()),
    }
}

native_fn! {
    /// Runs `argv` and returns its standard output and exit status.
    ///
    /// # Errors
    ///
    /// Raises on a bad option or a NUL byte in a word.
    #[luau = "(argv: { string }, opts: RunOpts?) -> (string, number)"]
    pub fn capture(lua: &Lua, argv: Table, opts: Option<Table>) -> mlua::Result<(LuaString, i32)> {
        let spec = spec_of(lua, "capture", &argv_of(&argv)?, opts.as_ref(), true)?;
        collect(lua, &spec, None)
    }
}

native_fn! {
    /// Runs `argv` with `input` on its standard input and returns its standard output and status.
    ///
    /// The input travels through a pipe, never an argument list, an environment or a file.
    ///
    /// # Errors
    ///
    /// Raises on a bad option, a NUL byte in a word, or when `opts` sets `stdin` or `stdout`.
    #[luau = "(argv: { string }, input: string, opts: { env: { [string]: string | number }?, unset: { string }?, cwd: string?, stderr: string? }?) -> (string, number)"]
    pub fn capture_input(
        lua: &Lua,
        argv: Table,
        input: LuaString,
        opts: Option<Table>,
    ) -> mlua::Result<(LuaString, i32)> {
        if let Some(opts) = &opts
            && (!opts.get::<Value>("stdin")?.is_nil() || !opts.get::<Value>("stdout")?.is_nil())
        {
            return Err(mlua::Error::runtime(
                "capture_input takes the input as an argument and keeps standard output",
            ));
        }
        let spec = spec_of(lua, "capture_input", &argv_of(&argv)?, opts.as_ref(), true)?;
        collect(lua, &spec, Some(&input.as_bytes()))
    }
}

native_fn! {
    /// Runs `argv` in its own process group and collects its output, stopping it after `secs`.
    ///
    /// A command that outlives the limit is sent TERM and then KILL together with everything it
    /// started, and the status is 124. A `secs` of 0 or less sets no limit. The options are `env`,
    /// `unset`, `cwd`, `input`, `merge`, `stderr` ("null", "inherit" or a path), `reap` and
    /// `on_text`.
    ///
    /// # Errors
    ///
    /// Raises on a bad option, a NUL byte in a word, when the command cannot start, or with the
    /// error `on_text` raised.
    #[luau = "(argv: { string }, secs: number, opts: { env: { [string]: string | number }?, unset: { string }?, cwd: string?, input: string?, merge: boolean?, stderr: string?, reap: boolean?, on_text: ((string) -> ())? }?) -> (string, number)"]
    pub fn capture_timed(
        lua: &Lua,
        argv: Table,
        secs: f64,
        opts: Option<Table>,
    ) -> mlua::Result<(LuaString, i32)> {
        let mut spec = spec_of(lua, "capture_timed", &argv_of(&argv)?, opts.as_ref(), false)?;
        spec.group = Group::Own;
        let mut input = None;
        let mut reap = false;
        let mut on_text: Option<Function> = None;
        if let Some(opts) = &opts {
            input = opts.get::<Option<LuaString>>("input")?.map(|text| text.as_bytes().to_vec());
            reap = opts.get::<Option<bool>>("reap")?.unwrap_or(false);
            on_text = opts.get("on_text")?;
            spec.stderr = sink_of(opts.get::<Option<String>>("stderr")?, None);
            if opts.get::<Option<bool>>("merge")?.unwrap_or(false) {
                spec.stderr = Sink::Merge;
            }
        }
        spec.null_stdin = input.is_none();
        prepare(lua, &spec)?;
        let mut deliver = |chunk: &[u8]| match &on_text {
            Some(callback) => lua
                .create_string(chunk)
                .and_then(|text| callback.call::<()>(text))
                .map_err(|error| Error::Message(runtime::message(&error))),
            None => Ok(()),
        };
        match process::capture_timed(&spec, secs, input.as_deref(), reap, &mut deliver) {
            Ok((out, code)) => Ok((lua.create_string(out)?, code)),
            Err(error @ Error::Io { .. }) => {
                Ok((lua.create_string("")?, could_not_run(&spec, &error)))
            }
            Err(error) => Err(error.into()),
        }
    }
}

/// Returns the exit status of one side of a pipe, turning a failure to start into a status.
fn side_code(spec: &Spec, outcome: Result<i32>) -> mlua::Result<i32> {
    match outcome {
        Ok(code) => Ok(code),
        Err(error @ Error::Io { .. }) => Ok(could_not_run(spec, &error)),
        Err(error) => Err(error.into()),
    }
}

/// Reads the `progress` option of `pipe`, which must be a progress handle.
fn progress_of(opts: &Table) -> mlua::Result<Option<AnyUserData>> {
    let value = opts.get::<Value>("progress")?;
    if value.is_nil() {
        return Ok(None);
    }
    match value {
        Value::UserData(ref handle) if progress::is_handle(&value) => Ok(Some(handle.clone())),
        _ => Err(mlua::Error::runtime(
            "bad argument #3 to 'pipe' (progress must be a progress handle)",
        )),
    }
}

native_fn! {
    /// Runs `from` and `to` with the standard output of `from` feeding the standard input of `to`,
    /// and returns the exit status of each.
    ///
    /// Dev carries the bytes across, and `opts.progress`, a `@dev/progress` handle, gets the
    /// running count of them. The `env`, `unset`, `cwd` and `stderr` options apply to both
    /// commands. A slow `to` holds `from` back. When `to` ends first or cannot start, dev closes
    /// the pipe and gives `from` one second to end, which one that keeps writing does at its next
    /// write (141 on Unix). Then dev sends TERM to `from` alone (143), and KILL a second later
    /// (137), and waits for both. The processes `from` started keep running, and the bytes `to`
    /// cannot take are dropped and left out of the count. A command that cannot start gives 127
    /// or 126 after a message on standard error.
    ///
    /// # Errors
    ///
    /// Raises on a bad option, a NUL byte in a word, a `progress` that is not a handle or is
    /// finished, or a failed pipe.
    #[luau = "(from: { string }, to: { string }, opts: { env: { [string]: string | number }?, unset: { string }?, cwd: string?, stderr: string?, progress: Progress? }?) -> (number, number)"]
    pub fn pipe(lua: &Lua, from: Table, to: Table, opts: Option<Table>) -> mlua::Result<(i32, i32)> {
        // Read the options and build both commands
        let mut first = spec_of(lua, "pipe", &argv_of(&from)?, opts.as_ref(), false)?;
        let mut second = spec_of(lua, "pipe", &argv_of(&to)?, opts.as_ref(), false)?;
        let mut handle = None;
        if let Some(opts) = &opts {
            if !opts.get::<Value>("stdin")?.is_nil() || !opts.get::<Value>("stdout")?.is_nil() {
                return Err(mlua::Error::runtime(
                    "pipe connects the standard streams of its commands and takes neither stdin nor stdout",
                ));
            }
            let stderr: Option<String> = opts.get("stderr")?;
            if stderr.as_deref() == Some(STDERR) {
                return Err(mlua::Error::runtime(
                    "only stderr can merge, and only into stdout",
                ));
            }
            first.stderr = sink_of(stderr.clone(), Some(STDOUT));
            second.stderr = sink_of(stderr, Some(STDOUT));
            handle = progress_of(opts)?;
        }

        // Run them and feed the handle as the bytes pass
        prepare(lua, &first)?;
        prepare(lua, &second)?;
        let mut report = |count: u64| match &handle {
            Some(handle) => progress::feed(handle, count, None)
                .map_err(|error| Error::Message(runtime::message(&error))),
            None => Ok(()),
        };
        let piped = process::pipe(&first, &second, &mut report)?;
        Ok((side_code(&first, piped.from)?, side_code(&second, piped.to)?))
    }
}

native_fn! {
    /// Replaces dev with `argv`, and returns `nil` and a reason only when that fails.
    ///
    /// Once a call has failed, later calls run the command to the end and exit with its status.
    ///
    /// # Errors
    ///
    /// Raises on a bad option or a NUL byte in a word.
    #[luau = "(argv: { string }, opts: RunOpts?) -> (nil, string)"]
    pub fn exec(lua: &Lua, argv: Table, opts: Option<Table>) -> mlua::Result<(Option<bool>, String)> {
        let spec = spec_of(lua, "exec", &argv_of(&argv)?, opts.as_ref(), true)?;
        prepare(lua, &spec)?;
        let error = if EXEC_FAILED.load(Ordering::SeqCst) {
            match process::run(&spec) {
                Ok(code) => std::process::exit(code),
                Err(error @ Error::Io { .. }) => error,
                Err(error) => return Err(error.into()),
            }
        } else {
            match spec.command(spec.input(), None) {
                Ok(mut command) => Error::io("start the command", replace_with(&mut command)),
                Err(error) => error,
            }
        };
        Ok((None, process::reason(&error)))
    }
}

/// Whether an earlier `exec` failed.
static EXEC_FAILED: AtomicBool = AtomicBool::new(false);

/// Replaces dev with `command`, returning the error when it cannot start.
#[cfg(unix)]
fn replace_with(command: &mut std::process::Command) -> io::Error {
    use std::os::unix::process::CommandExt;
    use std::sync::Arc;

    let error = command.exec();
    EXEC_FAILED.store(true, Ordering::SeqCst);
    let _ = signal_hook::flag::register(signals::PIPE, Arc::new(AtomicBool::new(false)));
    error
}

/// Runs `command` to the end and exits with its status, since Windows cannot replace a process.
#[cfg(not(unix))]
fn replace_with(command: &mut std::process::Command) -> io::Error {
    match command.status() {
        Ok(status) => std::process::exit(status.code().unwrap_or(1)),
        Err(error) => error,
    }
}

native_fn! {
    /// Starts `argv` without waiting and returns a process with `pid`, `wait`, `kill` and `lines`.
    ///
    /// The command leads its own process group, so a terminal's Ctrl-C reaches dev alone. With
    /// `detach` it survives dev, and any other spawned command is stopped with TERM, then KILL,
    /// when dev exits. With `stdin = "pipe"` the process holds a `stdin` handle to write to, and
    /// with `stdout = "pipe"` its `lines` method reads the output. On failure it returns `nil` and
    /// a reason naming the program.
    ///
    /// # Errors
    ///
    /// Raises on a bad option or a NUL byte in a word.
    #[luau = "(argv: { string }, opts: SpawnOpts?) -> (Process?, string?)"]
    pub fn spawn(
        lua: &Lua,
        argv: Table,
        opts: Option<Table>,
    ) -> mlua::Result<StdResult<Table, String>> {
        let mut spec = spec_of(lua, SPAWN, &argv_of(&argv)?, opts.as_ref(), true)?;
        let detach = match &opts {
            Some(opts) => opts.get::<Option<bool>>("detach")?.unwrap_or(false),
            None => false,
        };
        spec.group = Group::Own;
        if detach {
            spec.null_stdin = spec.stdin_file.is_none() && !spec.pipe_stdin;
            if spec.stdout == Sink::Inherit && !spec.pipe_stdout {
                spec.stdout = Sink::Null;
            }
            if spec.stderr == Sink::Inherit {
                spec.stderr = Sink::Null;
            }
        }
        prepare(lua, &spec)?;
        let pid = match process::spawn(&spec, detach) {
            Ok(pid) => pid,
            Err(error) => return Ok(Err(named_reason(&spec, &error))),
        };
        if !STOP_HOOKED.swap(true, Ordering::SeqCst) {
            runtime::on_exit(lua, lua.named_registry_value(STOP_KEY)?)?;
        }
        let methods: Table = lua.named_registry_value(PROC_METHODS_KEY)?;
        let process = object(lua, &methods, "pid", pid)?;
        if spec.pipe_stdin {
            let input_methods: Table = lua.named_registry_value(PROC_STDIN_METHODS_KEY)?;
            process.set("stdin", object(lua, &input_methods, "pid", pid)?)?;
        }
        Ok(Ok(process))
    }
}

native_fn! {
    /// Returns an iterator over the lines of a spawned process's standard output.
    ///
    /// A line has no newline. The iterator waits for the next line and returns `nil` once the
    /// process closed its output. An interrupt while it waits raises the interrupt error.
    ///
    /// # Errors
    ///
    /// Raises when `this` is not a process, or was spawned without `stdout = "pipe"`.
    #[luau = "(self: Process) -> (() -> string?)"]
    pub fn lines(lua: &Lua, this: Table) -> mlua::Result<Function> {
        let pid: u32 = this.get("pid")?;
        if !process::has_lines(pid) {
            return Err(mlua::Error::runtime(
                r#"lines needs a process spawned with stdout = "pipe""#,
            ));
        }
        lua.create_function(move |lua, ()| match process::read_line(pid)? {
            Some(line) => lua.create_string(line).map(Some),
            None => Ok(None),
        })
    }
}

native_fn! {
    /// Writes each value to the standard input of the process and returns the handle.
    ///
    /// It waits while the pipe is full, and an interrupt then raises the interrupt error. When the
    /// process exited or the handle is closed it returns `nil` and the reason, and dev goes on.
    ///
    /// # Errors
    ///
    /// Raises for a value that is not a string or number.
    #[luau = "(self: ProcessStdin, ...(string | number)) -> (ProcessStdin?, string?)"]
    #[name = "write"]
    pub fn write_input(
        lua: &Lua,
        this: Table,
        parts: Variadic<Value>,
    ) -> mlua::Result<MultiValue> {
        let pid: u32 = this.get("pid")?;
        let mut bytes = Vec::new();
        for (index, part) in parts.iter().enumerate() {
            bytes.extend(text_of(part, index + 1)?);
        }
        match process::write_stdin(pid, &bytes)? {
            Ok(()) => this.into_lua_multi(lua),
            Err(error) => {
                let reason = process::reason(&Error::io("write to the command", error));
                (Nil, reason).into_lua_multi(lua)
            }
        }
    }
}

native_fn! {
    /// Closes the standard input of the process, which then reads the end of its input.
    ///
    /// Closing a closed handle does nothing.
    ///
    /// # Errors
    ///
    /// Raises when `this` is not a process input.
    #[luau = "(self: ProcessStdin) -> ()"]
    #[name = "close"]
    pub fn close_input(_lua: &Lua, this: Table) -> mlua::Result<()> {
        let pid: u32 = this.get("pid")?;
        process::close_stdin(pid);
        Ok(())
    }
}

/// Makes a table holding `field` that reads its methods from `methods`.
fn object(lua: &Lua, methods: &Table, field: &str, value: u32) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    table.set(field, value)?;
    let meta = lua.create_table()?;
    meta.set("__index", methods.clone())?;
    table.set_metatable(Some(meta))?;
    Ok(table)
}

native_fn! {
    /// Waits for a spawned process and returns its exit status, or `nil` while it still runs.
    ///
    /// With `secs` it waits at most that long, and without it until the process ends or dev is
    /// interrupted.
    ///
    /// # Errors
    ///
    /// Raises when `this` is not a process.
    #[luau = "(self: Process, secs: number?) -> number?"]
    pub fn wait(_lua: &Lua, this: Table, secs: Option<f64>) -> mlua::Result<Option<i32>> {
        let pid: u32 = this.get("pid")?;
        Ok(process::wait(pid, secs).flatten())
    }
}

native_fn! {
    /// Stops every spawned process that is not detached. Runs when dev exits.
    ///
    /// # Errors
    ///
    /// Never fails.
    pub fn stop_spawned(_lua: &Lua) -> mlua::Result<()> {
        process::stop_spawned();
        Ok(())
    }
}

/// Reads a signal number from a number or a name such as `TERM` or `SIGTERM`.
fn signal_of(value: Option<Value>) -> mlua::Result<i32> {
    match value {
        None | Some(Value::Nil) => Ok(signals::TERM),
        Some(Value::Integer(number)) => i32::try_from(number)
            .map_err(|_| mlua::Error::runtime("bad argument #1 to 'kill' (signal out of range)")),
        Some(Value::Number(number)) if number.fract() == 0.0 => Ok(number as i32),
        Some(Value::String(name)) => {
            let text = name.to_string_lossy();
            signals::by_name(&text).ok_or_else(|| {
                mlua::Error::runtime(format!("bad argument #1 to 'kill' (unknown signal {text})"))
            })
        }
        Some(other) => Err(mlua::Error::runtime(format!(
            "bad argument #1 to 'kill' (number or string expected, got {})",
            other.type_name()
        ))),
    }
}

native_fn! {
    /// Sends `signal`, `TERM` by default, to the process group of a spawned process.
    ///
    /// # Errors
    ///
    /// Raises when `this` is not a process or the signal is not known.
    #[luau = "(self: Process, signal: (number | string)?) -> boolean"]
    pub fn kill(_lua: &Lua, this: Table, signal: Option<Value>) -> mlua::Result<bool> {
        let pid: u32 = this.get("pid")?;
        Ok(process::kill(pid, signal_of(signal)?))
    }
}

/// Returns the text of a Luau value written to a stream.
fn text_of(value: &Value, position: usize) -> mlua::Result<Vec<u8>> {
    match value {
        Value::String(text) => Ok(text.as_bytes().to_vec()),
        Value::Integer(number) => Ok(number.to_string().into_bytes()),
        Value::Number(number) => Ok(number.to_string().into_bytes()),
        other => Err(mlua::Error::runtime(format!(
            "bad argument #{position} to 'write' (string expected, got {})",
            other.type_name()
        ))),
    }
}

native_fn! {
    /// Writes each value to the stream and returns the stream.
    ///
    /// # Errors
    ///
    /// Raises for a value that is not a string or number, and when the write fails.
    #[luau = "(self: Writer, ...(string | number)) -> Writer"]
    pub fn write(lua: &Lua, this: Table, parts: Variadic<Value>) -> mlua::Result<Table> {
        let mut bytes = Vec::new();
        for (index, part) in parts.iter().enumerate() {
            bytes.extend(text_of(part, index + 1)?);
        }
        if this.get::<i32>("fd")? == 2 {
            runtime::write_err(&bytes);
        } else {
            runtime::write_out(lua, &bytes)?;
        }
        Ok(this)
    }
}

native_fn! {
    /// Writes out what the stream holds back and returns the stream.
    ///
    /// # Errors
    ///
    /// Raises when the write fails.
    #[luau = "(self: Writer) -> Writer"]
    pub fn flush(lua: &Lua, this: Table) -> mlua::Result<Table> {
        if this.get::<i32>("fd")? != 2 {
            runtime::flush_out(lua)?;
        }
        Ok(this)
    }
}

native_fn! {
    /// Reads standard input: all of it with `*a`, or one line with `*l`, the default.
    ///
    /// A line has no newline, and `nil` marks the end of input. `*a` gives an empty string at the
    /// end.
    ///
    /// # Errors
    ///
    /// Raises for an unknown format or a failed read.
    #[luau = "(self: Reader, format: string?) -> string?"]
    pub fn read(lua: &Lua, _this: Table, format: Option<String>) -> mlua::Result<Option<LuaString>> {
        let format = format.unwrap_or_else(|| "*l".to_owned());
        let mut stdin = io::stdin().lock();
        let mut bytes = Vec::new();
        match format.trim_start_matches('*') {
            "a" => {
                stdin.read_to_end(&mut bytes).map_err(mlua::Error::external)?;
            }
            "l" => {
                let count = stdin.read_until(b'\n', &mut bytes).map_err(mlua::Error::external)?;
                if count == 0 {
                    return Ok(None);
                }
                if bytes.last() == Some(&b'\n') {
                    bytes.pop();
                }
            }
            _ => {
                return Err(mlua::Error::runtime(format!(
                    "bad argument #1 to 'read' (invalid format {format})"
                )));
            }
        }
        lua.create_string(bytes).map(Some)
    }
}

/// Checks the arguments of `seek` and returns the whence word and the offset, which default to
/// `cur` and 0 as Lua's `file:seek` does.
fn seek_args(whence: Option<String>, offset: Option<i64>) -> mlua::Result<(String, i64)> {
    let whence = whence.unwrap_or_else(|| "cur".to_owned());
    if matches!(whence.as_str(), "set" | "cur" | "end") {
        Ok((whence, offset.unwrap_or(0)))
    } else {
        Err(mlua::Error::runtime(format!(
            "bad argument #1 to 'seek' (invalid option '{whence}')"
        )))
    }
}

/// Returns the system's message for `errno`, as Lua's `file:seek` gives it.
#[cfg(unix)]
fn errno_message(errno: rustix::io::Errno) -> String {
    let text = io::Error::from(errno).to_string();
    match text.split_once(" (os error") {
        Some((message, _)) => message.to_owned(),
        None => text,
    }
}

/// Moves the offset of standard stream `fd` and returns the new one. `behind` counts the bytes dev
/// read ahead of the descriptor's offset, which `cur` does not count.
#[cfg(unix)]
fn seek_fd(fd: i32, whence: &str, offset: i64, behind: i64) -> StdResult<u64, String> {
    use rustix::fs::{SeekFrom, seek};

    let stream = match fd {
        0 => rustix::stdio::stdin(),
        1 => rustix::stdio::stdout(),
        _ => rustix::stdio::stderr(),
    };
    let from = match whence {
        "set" => {
            let start =
                u64::try_from(offset).map_err(|_| errno_message(rustix::io::Errno::INVAL))?;
            SeekFrom::Start(start)
        }
        "cur" => SeekFrom::Current(offset.saturating_sub(behind)),
        _ => SeekFrom::End(offset),
    };
    seek(stream, from).map_err(errno_message)
}

/// Reports that `fd` cannot seek on a platform with no `lseek`.
#[cfg(not(unix))]
fn seek_fd(_fd: i32, _whence: &str, _offset: i64, _behind: i64) -> StdResult<u64, String> {
    Err("seek is not supported on this platform".to_owned())
}

/// Returns what `seek` returns: the new offset, or `nil` and the message.
fn seek_result(lua: &Lua, result: StdResult<u64, String>) -> mlua::Result<MultiValue> {
    match result {
        Ok(offset) => offset.into_lua_multi(lua),
        Err(message) => (Nil, message).into_lua_multi(lua),
    }
}

native_fn! {
    /// Moves the offset of the stream, as Lua's `file:seek` does, and returns the new offset.
    ///
    /// `whence` is `"set"`, `"cur"` (the default) or `"end"`. A pipe or a terminal cannot seek, so
    /// the call returns `nil` and the message. The stream is flushed first.
    ///
    /// # Errors
    ///
    /// Raises for an unknown `whence` and when the flush fails.
    #[luau = "(self: Writer, whence: string?, offset: number?) -> (number?, string?)"]
    #[name = "seek"]
    pub fn seek_out(
        lua: &Lua,
        this: Table,
        whence: Option<String>,
        offset: Option<i64>,
    ) -> mlua::Result<MultiValue> {
        let (whence, offset) = seek_args(whence, offset)?;
        let fd = this.get::<i32>("fd")?;
        if fd != 2 {
            runtime::flush_out(lua)?;
        }
        seek_result(lua, seek_fd(fd, &whence, offset, 0))
    }
}

native_fn! {
    /// Moves the offset of standard input, as Lua's `file:seek` does, and returns the new offset.
    ///
    /// `whence` is `"set"`, `"cur"` (the default) or `"end"`. Input dev read ahead is dropped, so
    /// the next read starts at the new offset. A pipe or a terminal cannot seek, so the call
    /// returns `nil` and the message and drops nothing.
    ///
    /// # Errors
    ///
    /// Raises for an unknown `whence` and when a read ahead fails.
    #[luau = "(self: Reader, whence: string?, offset: number?) -> (number?, string?)"]
    #[name = "seek"]
    pub fn seek_in(
        lua: &Lua,
        _this: Table,
        whence: Option<String>,
        offset: Option<i64>,
    ) -> mlua::Result<MultiValue> {
        let (whence, offset) = seek_args(whence, offset)?;
        if let Err(message) = seek_fd(0, "cur", 0, 0) {
            return seek_result(lua, Err(message));
        }
        let mut stdin = io::stdin().lock();
        let ahead = stdin.fill_buf().map_err(mlua::Error::external)?.len();
        let behind = i64::try_from(ahead).unwrap_or(i64::MAX);
        let result = seek_fd(0, &whence, offset, behind);
        if result.is_ok() {
            stdin.consume(ahead);
        }
        seek_result(lua, result)
    }
}

/// Makes a stream table for descriptor `fd` that reads its methods from `methods`.
fn stream(lua: &Lua, methods: &Table, fd: i32) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    table.set("fd", fd)?;
    let meta = lua.create_table()?;
    meta.set("__index", methods.clone())?;
    table.set_metatable(Some(meta))?;
    Ok(table)
}

/// Creates the `dev.os` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    chdir::register(lua, NAME, &table)?;
    getenv::register(lua, NAME, &table)?;
    setenv::register(lua, NAME, &table)?;
    vars::register(lua, NAME, &table)?;
    name::register(lua, NAME, &table)?;
    arch::register(lua, NAME, &table)?;
    getuid::register(lua, NAME, &table)?;
    getpid::register(lua, NAME, &table)?;
    isatty::register(lua, NAME, &table)?;
    nap::register(lua, NAME, &table)?;
    monotonic::register(lua, NAME, &table)?;
    random_bytes::register(lua, NAME, &table)?;
    append_path::register(lua, NAME, &table)?;
    which::register(lua, NAME, &table)?;
    quote::register(lua, NAME, &table)?;
    command::register(lua, NAME, &table)?;
    kind_of::register(lua, NAME, &table)?;
    run::register(lua, NAME, &table)?;
    capture::register(lua, NAME, &table)?;
    capture_input::register(lua, NAME, &table)?;
    capture_timed::register(lua, NAME, &table)?;
    pipe::register(lua, NAME, &table)?;
    exec::register(lua, NAME, &table)?;
    spawn::register(lua, NAME, &table)?;

    let kinds = lua.create_table()?;
    for (_, key, value) in KINDS {
        kinds.set(key, value)?;
    }
    kinds.set(OTHER_KIND.0, OTHER_KIND.1)?;
    table.set("Kind", kinds)?;
    let kind_names = KINDS.iter().map(|(_, key, value)| (*key, *value));
    luau::value(
        NAME,
        "Kind",
        luau::constants(kind_names.chain([OTHER_KIND])),
        "The kind names of a file, as `kind_of` returns them.",
    );

    let defaults = lua.create_table()?;
    defaults.set("env", lua.create_table()?)?;
    defaults.set("unset", lua.create_table()?)?;
    defaults.set("show", false)?;
    lua.set_named_registry_value(DEFAULTS_KEY, defaults.clone())?;
    table.set("defaults", defaults)?;
    luau::value(
        NAME,
        "defaults",
        "{ env: { [string]: string | number }, unset: { string }, show: boolean }".to_owned(),
        "Environment and echo settings every spawn starts from.",
    );

    for (name, luau_type, doc) in RUN_FIELDS {
        luau::value(RUN_OPTS, name, luau_type.to_owned(), doc);
        let (luau_type, doc) = SPAWN_STREAMS
            .iter()
            .find(|(own, ..)| *own == name)
            .map_or((luau_type, doc), |(_, own_type, own_doc)| {
                (*own_type, *own_doc)
            });
        luau::value(SPAWN_OPTS, name, luau_type.to_owned(), doc);
    }
    luau::value(
        SPAWN_OPTS,
        "detach",
        "boolean?".to_owned(),
        "Start a new session that outlives dev.",
    );

    let proc_methods = lua.create_table()?;
    wait::register(lua, PROC, &proc_methods)?;
    kill::register(lua, PROC, &proc_methods)?;
    lines::register(lua, PROC, &proc_methods)?;
    luau::value(
        PROC,
        "pid",
        "number".to_owned(),
        "The process id of the spawned command.",
    );
    luau::value(
        PROC,
        "stdin",
        format!("{PROC_STDIN}?"),
        "The pipe to its standard input, set with `stdin = \"pipe\"`.",
    );
    lua.set_named_registry_value(PROC_METHODS_KEY, proc_methods)?;
    let input_methods = lua.create_table()?;
    write_input::register(lua, PROC_STDIN, &input_methods)?;
    close_input::register(lua, PROC_STDIN, &input_methods)?;
    luau::value(
        PROC_STDIN,
        "pid",
        "number".to_owned(),
        "The process id of the spawned command.",
    );
    lua.set_named_registry_value(PROC_STDIN_METHODS_KEY, input_methods)?;
    let exit_hook = lua.create_table()?;
    stop_spawned::register(lua, EXIT_HOOK, &exit_hook)?;
    lua.set_named_registry_value(STOP_KEY, exit_hook.get::<Function>("stop_spawned")?)?;

    let writer = lua.create_table()?;
    write::register(lua, WRITER, &writer)?;
    flush::register(lua, WRITER, &writer)?;
    seek_out::register(lua, WRITER, &writer)?;
    luau::value(
        WRITER,
        "fd",
        "number".to_owned(),
        "The descriptor the stream writes to.",
    );
    table.set("stdout", stream(lua, &writer, 1)?)?;
    luau::value(NAME, "stdout", WRITER.to_owned(), "Dev's standard output.");
    table.set("stderr", stream(lua, &writer, 2)?)?;
    luau::value(NAME, "stderr", WRITER.to_owned(), "Dev's standard error.");
    let reader = lua.create_table()?;
    read::register(lua, READER, &reader)?;
    seek_in::register(lua, READER, &reader)?;
    luau::value(
        READER,
        "fd",
        "number".to_owned(),
        "The descriptor the stream reads from.",
    );
    table.set("stdin", stream(lua, &reader, 0)?)?;
    luau::value(NAME, "stdin", READER.to_owned(), "Dev's standard input.");
    Ok(table)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quote_bytes_should_escape_single_quotes() {
        assert_eq!(quote_bytes(b"it's"), b"'it'\\''s'");
    }

    #[test]
    fn valid_name_should_refuse_a_name_with_a_dash_or_a_digit_first() {
        assert!(valid_name(b"_A1"));
        assert!(!valid_name(b"1A"));
        assert!(!valid_name(b"A-B"));
        assert!(!valid_name(b""));
    }

    #[test]
    fn settable_name_should_take_any_name_but_an_empty_one_or_one_with_equals_or_nul() {
        assert!(settable_name(b"BASH_FUNC_x%%"));
        assert!(settable_name(b"A B"));
        assert!(!settable_name(b""));
        assert!(!settable_name(b"A=B"));
        assert!(!settable_name(b"A\0B"));
    }

    #[test]
    fn find_program_should_find_sh_and_miss_a_made_up_name() {
        assert!(find_program("sh").is_some_and(|path| path.is_absolute()));
        assert!(find_program("no-such-program-anywhere").is_none());
    }

    #[test]
    fn has_pathext_should_ignore_case() {
        assert!(has_pathext("Tool.EXE", ".com;.exe"));
        assert!(!has_pathext("tool.txt", ".COM;.EXE"));
        assert!(!has_pathext("tool", ""));
    }

    /// Makes an empty program file at `file` under a new folder named for `tag`.
    ///
    /// The file has its execute bit where the platform has one when `runnable` is set.
    fn program_in_new_dir(tag: &str, file: &str, runnable: bool) -> (PathBuf, PathBuf) {
        let dir = env::temp_dir().join(format!("dev-os-{tag}-{}", std::process::id()));
        let program = dir.join(file);
        std::fs::create_dir_all(program.parent().unwrap()).unwrap();
        std::fs::write(&program, "").unwrap();
        if runnable {
            make_runnable(&program);
        }
        (dir, program)
    }

    #[cfg(unix)]
    fn make_runnable(path: &std::path::Path) {
        use std::os::unix::fs::PermissionsExt;

        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[cfg(not(unix))]
    fn make_runnable(_path: &std::path::Path) {}

    #[test]
    fn find_in_should_add_pathext_extensions_to_a_bare_name_only_on_windows() {
        let (dir, program) = program_in_new_dir("pathext", "tool.exe", true);
        let found = find_in("tool", dir.to_str(), ".EXE", env::current_dir().unwrap());
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, cfg!(windows).then_some(program));
    }

    #[test]
    fn find_in_should_try_the_extensions_it_was_given_and_no_others_only_on_windows() {
        let (dir, program) = program_in_new_dir("given", "tool.foo", true);
        let cwd = env::current_dir().unwrap();
        let given = find_in("tool", dir.to_str(), ".FOO", cwd.clone());
        let other = find_in("tool", dir.to_str(), ".EXE", cwd);
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(given, cfg!(windows).then_some(program));
        assert_eq!(other, None);
    }

    #[test]
    fn find_in_should_find_the_exact_file_name_on_path() {
        let (dir, program) = program_in_new_dir("exact", "tool.exe", true);
        let found = find_in("tool.exe", dir.to_str(), "", env::current_dir().unwrap());
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, Some(program));
    }

    #[cfg(unix)]
    #[test]
    fn find_in_should_skip_a_file_without_an_execute_bit() {
        let (dir, _program) = program_in_new_dir("mode", "tool", false);
        let found = find_in("tool", dir.to_str(), "", env::current_dir().unwrap());
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, None);
    }

    #[test]
    fn find_in_should_read_a_name_with_a_slash_from_the_cwd() {
        let (dir, program) = program_in_new_dir("slash", "sub/tool.exe", true);
        let found = find_in("sub/tool.exe", None, "", dir.clone());
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, Some(program));
    }

    #[test]
    fn find_in_should_find_no_bare_name_when_path_is_unset() {
        let (dir, _program) = program_in_new_dir("unset", "tool.exe", true);
        let found = find_in("tool.exe", None, "", dir.clone());
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, None);
    }

    #[test]
    fn find_in_should_refuse_an_empty_name() {
        assert_eq!(
            find_in("", Some("/"), "", env::current_dir().unwrap()),
            None
        );
    }

    #[test]
    fn named_reason_should_name_the_program() {
        let spec = Spec {
            argv: vec![OsString::from("nope")],
            ..Spec::default()
        };
        let error = Error::io("start nope", io::Error::from_raw_os_error(2));
        assert!(named_reason(&spec, &error).starts_with("nope: "));
    }
}
