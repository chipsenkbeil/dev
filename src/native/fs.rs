use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use mlua::{IntoLuaMulti, Lua, LuaString, MultiValue, Nil, Table, Variadic};

use crate::native::mode;
use crate::{Error, luau, native_fn, native_struct, overlay};

/// Name of this module under `dev`.
pub const NAME: &str = "fs";

/// Bytes read from a descriptor per system call.
const READ_CHUNK_BYTES: usize = 65536;

/// File type bits of `st_mode`.
const S_IFMT: u32 = 0o170_000;

/// Regular file bits of `st_mode`.
const S_IFREG: u32 = 0o100_000;

/// Directory bits of `st_mode`.
const S_IFDIR: u32 = 0o040_000;

/// Symbolic link bits of `st_mode`.
const S_IFLNK: u32 = 0o120_000;

/// Characters a temporary name may use.
const NAME_CHARS: &[u8] = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";

/// Length of the random part of a temporary name.
const NAME_SUFFIX_LEN: usize = 6;

/// Most names tried for one temporary path.
const NAME_ATTEMPTS: usize = 100;

/// Permission bits of a temporary file.
const TEMP_FILE_MODE: u32 = 0o600;

/// Permission bits of a temporary folder.
const TEMP_DIR_MODE: u32 = 0o700;

/// Permission bits of a file made without a given mode, before the umask.
const DEFAULT_FILE_MODE: u32 = 0o666;

/// Reason of a move onto a path that is taken.
const REASON_EXISTS: &str = "exists";

/// Reason of a directory that cannot be listed.
const REASON_LIST: &str = "list";

/// Reason of a path that cannot be resolved.
const REASON_RESOLVE: &str = "resolve";

/// Reason of a path that is not a symbolic link.
const REASON_NOT_LINK: &str = "not_link";

/// Reason of a temporary path that cannot be made.
const REASON_TEMP: &str = "temp";

/// The kind names of `dev.fs.Kind`, as `(constant, name)` pairs.
const KINDS: [(&str, &str); 4] = [
    ("FILE", "file"),
    ("DIR", "dir"),
    ("LINK", "link"),
    ("OTHER", "other"),
];

/// The reasons of `dev.fs.Reason`, as `(constant, reason)` pairs.
const REASONS: [(&str, &str); 5] = [
    ("EXISTS", REASON_EXISTS),
    ("LIST", REASON_LIST),
    ("RESOLVE", REASON_RESOLVE),
    ("NOT_LINK", REASON_NOT_LINK),
    ("TEMP", REASON_TEMP),
];

/// Counter that keeps temporary names of one process apart.
static COUNTER: AtomicU64 = AtomicU64::new(0);

/// Next number `open_nofollow` hands out where a file has no descriptor of its own.
#[cfg(not(unix))]
static NEXT_DESCRIPTOR: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(3);

/// Descriptors opened by `open_nofollow`, by number, until `close`.
static DESCRIPTORS: Mutex<Option<HashMap<i32, File>>> = Mutex::new(None);

native_struct! {
    /// Owner, mode, size and kind of a path or descriptor.
    pub struct FsStat {
        /// Owner user id.
        pub uid: u32,
        /// Raw st_mode, file type bits included.
        pub mode: u32,
        /// Size in bytes.
        pub size: u64,
        /// What it is: file, dir, link or other.
        pub kind: String,
    }
}

native_struct! {
    /// Options of `write`.
    pub struct WriteOptions {
        /// Permission bits given to the file when it is created.
        pub mode: Option<u32>,
        /// Write a temporary file and rename it over the target.
        pub atomic: Option<bool>,
    }
}

native_struct! {
    /// Options of `mkdir`.
    pub struct MkdirOptions {
        /// Make missing parents and accept an existing folder.
        pub parents: Option<bool>,
    }
}

native_struct! {
    /// Options of `remove`.
    pub struct RemoveOptions {
        /// Remove a folder with its contents and accept a missing path.
        pub recursive: Option<bool>,
    }
}

native_struct! {
    /// Options of `mktemp`.
    pub struct MktempOptions {
        /// Name prefix, `dev` by default.
        pub prefix: Option<String>,
        /// Make a folder instead of a file.
        pub dir: Option<bool>,
    }
}

/// Creates the `dev.fs` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    let kinds = lua.create_table()?;
    for (name, text) in KINDS {
        kinds.set(name, text)?;
    }
    table.set("Kind", kinds)?;
    luau::value(
        NAME,
        "Kind",
        luau::constants(KINDS),
        "The kind names of a file, as `stat` reports them.",
    );
    let reasons = lua.create_table()?;
    for (name, text) in REASONS {
        reasons.set(name, text)?;
    }
    table.set("Reason", reasons)?;
    luau::value(
        NAME,
        "Reason",
        luau::constants(REASONS),
        "The reasons a failed call returns after its text.",
    );
    exists::register(lua, NAME, &table)?;
    is_dir::register(lua, NAME, &table)?;
    is_file::register(lua, NAME, &table)?;
    is_link::register(lua, NAME, &table)?;
    is_exec::register(lua, NAME, &table)?;
    read::register(lua, NAME, &table)?;
    write::register(lua, NAME, &table)?;
    append::register(lua, NAME, &table)?;
    mkdir::register(lua, NAME, &table)?;
    remove::register(lua, NAME, &table)?;
    move_path::register(lua, NAME, &table)?;
    list::register(lua, NAME, &table)?;
    stat::register(lua, NAME, &table)?;
    realpath::register(lua, NAME, &table)?;
    readlink::register(lua, NAME, &table)?;
    mktemp::register(lua, NAME, &table)?;
    symlink::register(lua, NAME, &table)?;
    hardlink::register(lua, NAME, &table)?;
    chmod::register(lua, NAME, &table)?;
    join::register(lua, NAME, &table)?;
    dirname::register(lua, NAME, &table)?;
    basename::register(lua, NAME, &table)?;
    open_nofollow::register(lua, NAME, &table)?;
    fstat::register(lua, NAME, &table)?;
    read_fd::register(lua, NAME, &table)?;
    close::register(lua, NAME, &table)?;
    Ok(table)
}

/// Returns the system's text for `error`, without Rust's `(os error N)` tail.
fn message(error: &io::Error) -> String {
    let text = error.to_string();
    match text.rfind(" (os error ") {
        Some(end) => text[..end].to_owned(),
        None => text,
    }
}

/// Words a failure on `path` the way `io.open` did, as `PATH: MESSAGE`.
fn reason(path: &str, error: &io::Error) -> String {
    format!("{path}: {}", message(error))
}

/// The Windows error for a link made without the privilege to make one.
const ERROR_PRIVILEGE_NOT_HELD: i32 = 1314;

/// Words a failure to make a link at `path`, naming Developer Mode when Windows refused the
/// privilege.
fn link_reason(path: &str, error: &io::Error) -> String {
    if error.raw_os_error() == Some(ERROR_PRIVILEGE_NOT_HELD) {
        return format!(
            "{path}: making a symbolic link needs Developer Mode or an administrator shell"
        );
    }
    reason(path, error)
}

/// Returns a mapper that words a failure to make a link at `path` as `PATH: MESSAGE`.
fn at_link(path: &Path) -> impl Fn(io::Error) -> Error + '_ {
    move |error| Error::Message(link_reason(&path.to_string_lossy(), &error))
}

/// Makes a symbolic link with `make`, and words a failure on `link`.
fn symlink_outcome(
    target: &str,
    link: &str,
    make: impl FnOnce(&Path, &Path) -> io::Result<()>,
) -> Result<bool, String> {
    make(Path::new(target), Path::new(link))
        .map(|()| true)
        .map_err(|error| link_reason(link, &error))
}

/// Copies the link `from`, which `meta` describes, to `to` with `make`.
fn copy_link(
    meta: &fs::Metadata,
    from: &Path,
    to: &Path,
    make: impl FnOnce(&fs::Metadata, &Path, &Path) -> io::Result<()>,
) -> crate::Result<()> {
    let target = fs::read_link(from).map_err(at(from))?;
    make(meta, &target, to).map_err(at_link(to))
}

/// Turns a failure into the Luau triple `nil, text, reason`.
fn refused(lua: &Lua, text: String, reason: &str) -> mlua::Result<MultiValue> {
    (Nil, text, reason).into_lua_multi(lua)
}

/// Returns the kind name of a raw `st_mode`.
fn kind_of(mode: u32) -> &'static str {
    match mode & S_IFMT {
        S_IFREG => "file",
        S_IFDIR => "dir",
        S_IFLNK => "link",
        _ => "other",
    }
}

/// Builds the table shape of `stat` from file metadata.
fn stat_of(meta: &fs::Metadata) -> FsStat {
    FsStat {
        uid: mode::owner_of(meta),
        mode: mode::mode_of(meta),
        size: meta.len(),
        kind: kind_of(mode::mode_of(meta)).to_owned(),
    }
}

/// Runs `use_table` on the descriptor table, which is created on first use.
fn with_descriptors<T>(use_table: impl FnOnce(&mut HashMap<i32, File>) -> T) -> T {
    let mut guard = DESCRIPTORS.lock().unwrap_or_else(PoisonError::into_inner);
    use_table(guard.get_or_insert_with(HashMap::new))
}

native_fn! {
    /// Checks that `path` exists, following links.
    pub fn exists(_lua: &Lua, path: String) -> mlua::Result<bool> {
        Ok(fs::metadata(path).is_ok())
    }
}

native_fn! {
    /// Checks that `path` is a directory or a link to one.
    pub fn is_dir(_lua: &Lua, path: String) -> mlua::Result<bool> {
        Ok(fs::metadata(path).is_ok_and(|meta| meta.is_dir()))
    }
}

native_fn! {
    /// Checks that `path` is a regular file or a link to one.
    pub fn is_file(_lua: &Lua, path: String) -> mlua::Result<bool> {
        Ok(fs::metadata(path).is_ok_and(|meta| meta.is_file()))
    }
}

native_fn! {
    /// Checks that `path` is a symbolic link, a broken one included.
    pub fn is_link(_lua: &Lua, path: String) -> mlua::Result<bool> {
        Ok(fs::symlink_metadata(path).is_ok_and(|meta| meta.file_type().is_symlink()))
    }
}

native_fn! {
    /// Checks that the process may execute `path`.
    pub fn is_exec(_lua: &Lua, path: String) -> mlua::Result<bool> {
        Ok(is_runnable(&path))
    }
}

/// Returns whether the process may execute `path`.
#[cfg(unix)]
fn is_runnable(path: &str) -> bool {
    rustix::fs::access(path, rustix::fs::Access::EXEC_OK).is_ok()
}

/// Returns whether `path` is a file whose name ends in one of the `PATHEXT` extensions.
#[cfg(windows)]
fn is_runnable(path: &str) -> bool {
    use crate::native::os;

    fs::metadata(path).is_ok_and(|meta| meta.is_file()) && os::has_pathext(path, &os::pathext())
}

native_fn! {
    /// Reads a whole file, or returns nil and the reason.
    pub fn read(lua: &Lua, path: String) -> mlua::Result<Result<LuaString, String>> {
        match fs::read(&path) {
            Ok(bytes) => Ok(Ok(lua.create_string(bytes)?)),
            Err(error) => Ok(Err(reason(&path, &error))),
        }
    }
}

/// Returns a mapper that words an I/O failure on `path` as `PATH: MESSAGE`.
fn at(path: &Path) -> impl Fn(io::Error) -> Error + '_ {
    move |error| Error::Message(reason(&path.to_string_lossy(), &error))
}

/// Opens `path` for writing and truncates it, applying `mode` when the call creates it.
fn open_for_write(path: &Path, mode: Option<u32>) -> crate::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    let created = mode::create_with(&mut options, mode.unwrap_or(DEFAULT_FILE_MODE)).open(path);
    match created {
        Ok(file) => {
            if let Some(mode) = mode {
                mode::set_file_mode(&file, mode).map_err(at(path))?;
            }
            Ok(file)
        }
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => OpenOptions::new()
            .write(true)
            .truncate(true)
            .open(path)
            .map_err(at(path)),
        Err(error) => Err(at(path)(error)),
    }
}

/// Picks a name next to `target` for its temporary copy.
fn sibling_temp(target: &Path) -> PathBuf {
    let name = target.file_name().map_or_else(
        || "dev".to_owned(),
        |name| name.to_string_lossy().into_owned(),
    );
    let count = COUNTER.fetch_add(1, Ordering::Relaxed);
    let stamp = random_suffix(count);
    target.with_file_name(format!(".{name}.{stamp}.tmp"))
}

/// Writes `text` to the new file `temp` and renames it over `path`.
fn fill_and_rename(temp: &Path, path: &Path, text: &[u8], mode: Option<u32>) -> crate::Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    let mut file = mode::create_with(&mut options, mode.unwrap_or(DEFAULT_FILE_MODE))
        .open(temp)
        .map_err(at(path))?;
    if let Some(mode) = mode {
        mode::set_file_mode(&file, mode).map_err(at(path))?;
    }
    file.write_all(text).map_err(at(path))?;
    file.sync_all().map_err(at(path))?;
    fs::rename(temp, path).map_err(at(path))
}

/// Returns the permission bits of the file at `path`, which an atomic write keeps.
#[must_use]
#[cfg(unix)]
fn existing_mode(path: &Path) -> Option<u32> {
    fs::metadata(path)
        .ok()
        .map(|meta| mode::mode_of(&meta) & 0o7777)
}

/// Returns no mode, since a read-only flag kept on the copy would stop it replacing the file.
#[must_use]
#[cfg(not(unix))]
fn existing_mode(_path: &Path) -> Option<u32> {
    None
}

/// Writes `text` to a temporary file next to `path` and renames it over `path`.
fn write_atomic(path: &Path, text: &[u8], mode: Option<u32>) -> crate::Result<()> {
    let mode = mode.or_else(|| existing_mode(path));
    let temp = sibling_temp(path);
    let outcome = fill_and_rename(&temp, path, text, mode);
    if outcome.is_err() {
        drop(fs::remove_file(&temp));
    }
    outcome
}

native_fn! {
    /// Writes a whole file, replacing it. `mode` applies when the file is created, and `atomic`
    /// keeps the old file whole when the write fails.
    pub fn write(
        _lua: &Lua,
        path: String,
        text: LuaString,
        opts: Option<WriteOptions>,
    ) -> mlua::Result<Result<bool, String>> {
        let (mode, atomic) = opts.map_or((None, false), |opts| {
            (opts.mode, opts.atomic.unwrap_or(false))
        });
        let bytes = text.as_bytes();
        let target = Path::new(&path);
        let outcome = if atomic {
            write_atomic(target, &bytes, mode)
        } else {
            open_for_write(target, mode)
                .and_then(|mut file| file.write_all(&bytes).map_err(at(target)))
        };
        Ok(outcome.map(|()| true).map_err(|error| error.to_string()))
    }
}

native_fn! {
    /// Appends text to a file, creating it when it is missing.
    pub fn append(_lua: &Lua, path: String, text: LuaString) -> mlua::Result<Result<bool, String>> {
        let bytes = text.as_bytes();
        let outcome = OpenOptions::new()
            .append(true)
            .create(true)
            .open(&path)
            .and_then(|mut file| file.write_all(&bytes));
        Ok(outcome.map(|()| true).map_err(|error| reason(&path, &error)))
    }
}

native_fn! {
    /// Makes a directory. With `parents` it makes missing parents and accepts an existing one.
    pub fn mkdir(
        _lua: &Lua,
        path: String,
        opts: Option<MkdirOptions>,
    ) -> mlua::Result<Result<bool, String>> {
        let parents = opts.and_then(|opts| opts.parents).unwrap_or(false);
        let outcome = if parents {
            fs::create_dir_all(&path)
        } else {
            fs::create_dir(&path)
        };
        Ok(outcome.map(|()| true).map_err(|error| reason(&path, &error)))
    }
}

native_fn! {
    /// Removes a file, link or directory. With `recursive` it removes a folder with its contents
    /// and accepts a missing path.
    pub fn remove(
        _lua: &Lua,
        path: String,
        opts: Option<RemoveOptions>,
    ) -> mlua::Result<Result<bool, String>> {
        let recursive = opts.and_then(|opts| opts.recursive).unwrap_or(false);
        let outcome = match fs::symlink_metadata(&path) {
            Ok(meta) if meta.is_dir() && recursive => fs::remove_dir_all(&path),
            Ok(meta) if meta.is_dir() => {
                return Ok(Err(format!("{path}: Is a directory")));
            }
            Ok(_) => fs::remove_file(&path),
            Err(error) if error.kind() == io::ErrorKind::NotFound && recursive => Ok(()),
            Err(error) => Err(error),
        };
        Ok(outcome.map(|()| true).map_err(|error| reason(&path, &error)))
    }
}

/// Copies a file, link or folder tree from `from` to `to`.
fn copy_tree(from: &Path, to: &Path) -> crate::Result<()> {
    let meta = fs::symlink_metadata(from).map_err(at(from))?;
    if meta.file_type().is_symlink() {
        copy_link(&meta, from, to, copy_symlink)
    } else if meta.is_dir() {
        fs::create_dir(to).map_err(at(to))?;
        for entry in fs::read_dir(from).map_err(at(from))? {
            let entry = entry.map_err(at(from))?;
            copy_tree(&entry.path(), &to.join(entry.file_name()))?;
        }
        fs::set_permissions(to, meta.permissions()).map_err(at(to))
    } else if meta.is_file() {
        fs::copy(from, to).map(drop).map_err(at(from))
    } else {
        Err(crate::Error::Message(format!(
            "{}: cannot copy a special file",
            from.display()
        )))
    }
}

/// Removes a file, link or folder tree.
fn remove_tree(path: &Path) -> crate::Result<()> {
    let is_dir = fs::symlink_metadata(path).map_err(at(path))?.is_dir();
    if is_dir {
        fs::remove_dir_all(path).map_err(at(path))
    } else {
        fs::remove_file(path).map_err(at(path))
    }
}

native_fn! {
    /// Moves a path to one that does not exist yet, copying across filesystems. A failure
    /// returns nil and its text, and the reason `exists` as a third value when `to` is taken.
    #[luau = "(from: string, to: string) -> (boolean?, string?, ...any)"]
    #[name = "move"]
    pub fn move_path(lua: &Lua, from: String, to: String) -> mlua::Result<MultiValue> {
        if fs::symlink_metadata(&to).is_ok() {
            return refused(lua, format!("{to} already exists"), REASON_EXISTS);
        }
        let (source, target) = (Path::new(&from), Path::new(&to));
        let outcome = match fs::rename(source, target) {
            Err(error) if error.kind() == io::ErrorKind::CrossesDevices => {
                copy_tree(source, target).and_then(|()| remove_tree(source))
            }
            other => other.map_err(at(source)),
        };
        match outcome {
            Ok(()) => true.into_lua_multi(lua),
            Err(error) => (Nil, error.to_string()).into_lua_multi(lua),
        }
    }
}

native_fn! {
    /// Lists the names in a directory, sorted, hidden names included. A failure returns nil,
    /// its text and the reason `list`.
    #[luau = "(dir: string) -> ({ string }?, string?, ...any)"]
    pub fn list(lua: &Lua, dir: String) -> mlua::Result<MultiValue> {
        let Ok(entries) = fs::read_dir(&dir) else {
            return refused(lua, format!("cannot list {dir}"), REASON_LIST);
        };
        let mut names = Vec::new();
        for entry in entries {
            match entry {
                Ok(entry) => names.push(entry.file_name().to_string_lossy().into_owned()),
                Err(_) => return refused(lua, format!("cannot list {dir}"), REASON_LIST),
            }
        }
        names.sort();
        names.into_lua_multi(lua)
    }
}

native_fn! {
    /// Reads a path's owner, mode, size and kind without following a link, or nil when missing.
    pub fn stat(_lua: &Lua, path: String) -> mlua::Result<Option<FsStat>> {
        Ok(fs::symlink_metadata(path).ok().map(|meta| stat_of(&meta)))
    }
}

native_fn! {
    /// Resolves `path` to an absolute path with no links. A failure returns nil, its text and
    /// the reason `resolve`.
    #[luau = "(path: string) -> (string?, string?, ...any)"]
    pub fn realpath(lua: &Lua, path: String) -> mlua::Result<MultiValue> {
        match canonical(Path::new(&path)) {
            Ok(real) => real.to_string_lossy().into_owned().into_lua_multi(lua),
            Err(_) => refused(lua, format!("cannot resolve {path}"), REASON_RESOLVE),
        }
    }
}

native_fn! {
    /// Reads where a symbolic link points. A failure returns nil, its text and the reason
    /// `not_link`.
    #[luau = "(path: string) -> (string?, string?, ...any)"]
    pub fn readlink(lua: &Lua, path: String) -> mlua::Result<MultiValue> {
        match fs::read_link(&path) {
            Ok(target) => target.to_string_lossy().into_owned().into_lua_multi(lua),
            Err(_) => refused(lua, format!("{path} is not a link"), REASON_NOT_LINK),
        }
    }
}

/// Returns `NAME_SUFFIX_LEN` hard-to-guess characters, seeded by `salt`.
fn random_suffix(salt: u64) -> String {
    use std::hash::{BuildHasher, Hasher, RandomState};

    let mut hasher = RandomState::new().build_hasher();
    hasher.write_u64(salt);
    hasher.write_u32(std::process::id());
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_nanos());
    hasher.write_u128(nanos);
    let mut state = hasher.finish();
    let radix = NAME_CHARS.len() as u64;
    let mut text = String::with_capacity(NAME_SUFFIX_LEN);
    for _ in 0..NAME_SUFFIX_LEN {
        let index = usize::try_from(state % radix).unwrap_or(0);
        text.push(char::from(NAME_CHARS[index]));
        state /= radix;
    }
    text
}

native_fn! {
    /// Makes a temporary file or directory named PREFIX.XXXXXX under TMPDIR, else /tmp. A
    /// failure returns nil, its text and the reason `temp`.
    #[luau = "(opts: { prefix: string?, dir: boolean? }?) -> (string?, string?, ...any)"]
    pub fn mktemp(lua: &Lua, opts: Option<MktempOptions>) -> mlua::Result<MultiValue> {
        let (prefix, dir) = opts.map_or((None, false), |opts| {
            (opts.prefix, opts.dir.unwrap_or(false))
        });
        let prefix = prefix.unwrap_or_else(|| "dev".to_owned());
        let tmpdir = overlay::get("TMPDIR").unwrap_or_else(default_tmpdir);
        let base = tmpdir.trim_end_matches('/').to_owned();
        for _ in 0..NAME_ATTEMPTS {
            let count = COUNTER.fetch_add(1, Ordering::Relaxed);
            let path = format!("{base}/{prefix}.{}", random_suffix(count));
            let made = if dir {
                mode::create_dir_with(Path::new(&path), TEMP_DIR_MODE)
            } else {
                let mut options = OpenOptions::new();
                options.write(true).create_new(true);
                mode::create_with(&mut options, TEMP_FILE_MODE)
                    .open(&path)
                    .map(drop)
            };
            match made {
                Ok(()) => return path.into_lua_multi(lua),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(_) => break,
            }
        }
        refused(
            lua,
            format!("cannot make a temporary path under {base}"),
            REASON_TEMP,
        )
    }
}

native_fn! {
    /// Makes a symbolic link at `link` holding `target`.
    pub fn symlink(_lua: &Lua, target: String, link: String) -> mlua::Result<Result<bool, String>> {
        Ok(symlink_outcome(&target, &link, make_symlink))
    }
}

native_fn! {
    /// Makes a hard link at `link` to the existing file `target`.
    pub fn hardlink(
        _lua: &Lua,
        target: String,
        link: String,
    ) -> mlua::Result<Result<bool, String>> {
        let outcome = fs::hard_link(&target, &link);
        Ok(outcome.map(|()| true).map_err(|error| reason(&link, &error)))
    }
}

/// Returns the folder `mktemp` uses when `TMPDIR` is unset.
#[must_use]
#[cfg(unix)]
fn default_tmpdir() -> String {
    "/tmp".to_owned()
}

/// Returns the folder `mktemp` uses when `TMPDIR` is unset.
#[must_use]
#[cfg(not(unix))]
fn default_tmpdir() -> String {
    std::env::temp_dir().to_string_lossy().into_owned()
}

/// Makes a symbolic link at `link` holding `target`.
#[cfg(unix)]
pub(crate) fn make_symlink(target: &Path, link: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(target, link)
}

/// Makes a symbolic link at `link` holding `target`, of the kind its target is.
#[cfg(windows)]
pub(crate) fn make_symlink(target: &Path, link: &Path) -> io::Result<()> {
    let resolved = link
        .parent()
        .map_or_else(|| target.to_path_buf(), |parent| parent.join(target));
    if resolved.is_dir() {
        std::os::windows::fs::symlink_dir(target, link)
    } else {
        std::os::windows::fs::symlink_file(target, link)
    }
}

/// Copies the symbolic link `source` describes to `link`, holding `target`.
#[cfg(unix)]
fn copy_symlink(_source: &fs::Metadata, target: &Path, link: &Path) -> io::Result<()> {
    make_symlink(target, link)
}

/// Copies the symbolic link `source` describes to `link`, of the kind the original is.
#[cfg(windows)]
fn copy_symlink(source: &fs::Metadata, target: &Path, link: &Path) -> io::Result<()> {
    use std::os::windows::fs::FileTypeExt;

    if source.file_type().is_symlink_dir() {
        std::os::windows::fs::symlink_dir(target, link)
    } else {
        std::os::windows::fs::symlink_file(target, link)
    }
}

/// Resolves `path` to an absolute path with no links and no verbatim prefix.
///
/// # Errors
///
/// Returns the error of the system call that resolves it.
pub fn canonical(path: &Path) -> io::Result<PathBuf> {
    let real = fs::canonicalize(path)?;
    Ok(match real.to_str().and_then(strip_verbatim) {
        Some(plain) => PathBuf::from(plain),
        None => real,
    })
}

/// Returns `path` without its `\\?\` prefix, or `None` when it has none.
#[must_use]
fn strip_verbatim(path: &str) -> Option<String> {
    let rest = path.strip_prefix(r"\\?\")?;
    if let Some(share) = rest.strip_prefix(r"UNC\") {
        return Some(format!(r"\\{share}"));
    }
    let mut chars = rest.chars();
    let on_drive = chars
        .next()
        .is_some_and(|letter| letter.is_ascii_alphabetic())
        && chars.next() == Some(':');
    on_drive.then(|| rest.to_owned())
}

native_fn! {
    /// Sets the permission bits of `path`.
    pub fn chmod(_lua: &Lua, path: String, mode: u32) -> mlua::Result<Result<bool, String>> {
        let outcome = mode::set_path_mode(Path::new(&path), mode);
        Ok(outcome.map(|()| true).map_err(|error| reason(&path, &error)))
    }
}

/// The separator and root rules a path follows.
#[derive(Copy, Clone, PartialEq, Eq)]
enum PathStyle {
    Unix,
    Windows,
}

impl PathStyle {
    /// The style of the system dev runs on.
    const NATIVE: Self = if cfg!(windows) {
        Self::Windows
    } else {
        Self::Unix
    };

    /// Returns whether `ch` separates the parts of a path.
    fn separates(self, ch: char) -> bool {
        ch == '/' || (self == Self::Windows && ch == '\\')
    }

    /// Returns the length of the drive or the share that starts `path`, or 0.
    fn prefix_len(self, path: &str) -> usize {
        if self == Self::Unix {
            return 0;
        }
        let bytes = path.as_bytes();
        if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
            return 2;
        }
        self.share_len(path).unwrap_or(0)
    }

    /// Returns the length of the `\\server\share` that starts `path`, when it has one.
    fn share_len(self, path: &str) -> Option<usize> {
        // Skip the leading pair
        let after_lead = path
            .strip_prefix(|ch| self.separates(ch))?
            .strip_prefix(|ch| self.separates(ch))?;

        // Measure the server name
        let server = after_lead
            .find(|ch| self.separates(ch))
            .filter(|&len| len > 0)?;
        let after_server = &after_lead[server..];

        // Measure the separators and the share name after it
        let gap = after_server.len()
            - after_server
                .trim_start_matches(|ch| self.separates(ch))
                .len();
        let named = &after_server[gap..];
        let share = named.find(|ch| self.separates(ch)).unwrap_or(named.len());
        (share > 0).then_some(2 + server + gap + share)
    }
}

/// Splits `path` into its root, which is the drive or share and one separator, and the byte
/// where the named parts start.
fn split_root(path: &str, style: PathStyle) -> (&str, usize) {
    let prefix = style.prefix_len(path);
    let after = &path[prefix..];
    let run = after.len() - after.trim_start_matches(|ch| style.separates(ch)).len();
    (&path[..prefix + run.min(1)], prefix + run)
}

/// Joins parts with single separators.
fn join_parts(parts: &[String], style: PathStyle) -> String {
    // Join the parts and find the pair the first part leads with
    let joined = parts.join("/");
    let lead = parts.first().map_or(0, |first| {
        first.len() - first.trim_start_matches(|ch| style.separates(ch)).len()
    });
    let mut text = String::with_capacity(joined.len());
    let mut chars = joined.chars().peekable();
    let mut at_start = true;
    while let Some(ch) = chars.next() {
        // Keep a name character as it is
        if !style.separates(ch) {
            text.push(ch);
            at_start = false;
            continue;
        }

        // Turn a run of separators into one, except the pair that marks a share
        let mut run = String::from(ch);
        while let Some(next) = chars.next_if(|&next| style.separates(next)) {
            run.push(next);
        }
        if at_start && style == PathStyle::Windows && lead == 2 && run.len() == 2 {
            text.push_str(&run);
        } else {
            text.push(ch);
        }
        at_start = false;
    }
    text
}

/// Takes the directory part of `path`.
fn dir_part(path: &str, style: PathStyle) -> String {
    let (root, start) = split_root(path, style);
    let named = path[start..].trim_end_matches(|ch| style.separates(ch));
    let whole = || String::from(if root.is_empty() { "." } else { root });
    let Some(end) = named.rfind(|ch| style.separates(ch)) else {
        return whole();
    };
    let dir = named[..end].trim_end_matches(|ch| style.separates(ch));
    format!("{}{dir}", &path[..start])
}

/// Takes the last part of `path`.
fn base_part(path: &str, style: PathStyle) -> String {
    let (root, start) = split_root(path, style);
    let named = path[start..].trim_end_matches(|ch| style.separates(ch));
    if named.is_empty() {
        return root.to_owned();
    }
    named
        .rsplit(|ch| style.separates(ch))
        .next()
        .unwrap_or(named)
        .to_owned()
}

native_fn! {
    /// Joins path parts with single slashes.
    pub fn join(_lua: &Lua, parts: Variadic<String>) -> mlua::Result<String> {
        Ok(join_parts(&parts, PathStyle::NATIVE))
    }
}

native_fn! {
    /// Takes the directory part of a path, `.` when it has none.
    pub fn dirname(_lua: &Lua, path: String) -> mlua::Result<String> {
        Ok(dir_part(&path, PathStyle::NATIVE))
    }
}

native_fn! {
    /// Takes the last part of a path, `/` for the root.
    pub fn basename(_lua: &Lua, path: String) -> mlua::Result<String> {
        Ok(base_part(&path, PathStyle::NATIVE))
    }
}

native_fn! {
    /// Opens `path` for reading, refusing a symbolic link in its last part, without blocking.
    pub fn open_nofollow(_lua: &Lua, path: String) -> mlua::Result<Result<i32, String>> {
        if path.contains('\0') {
            return Ok(Err("path has a NUL byte".to_owned()));
        }
        match open_without_following(&path) {
            Ok(file) => {
                let fd = descriptor_of(&file);
                with_descriptors(|table| table.insert(fd, file));
                Ok(Ok(fd))
            }
            Err(error) => Ok(Err(message(&error))),
        }
    }
}

/// Opens `path` for reading, refusing a symbolic link in its last part, without blocking.
#[cfg(unix)]
fn open_without_following(path: &str) -> io::Result<File> {
    use std::os::unix::fs::OpenOptionsExt;

    use rustix::fs::OFlags;

    OpenOptions::new()
        .read(true)
        .custom_flags(
            (OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK)
                .bits()
                .cast_signed(),
        )
        .open(path)
}

/// Opens `path` for reading, refusing a symbolic link in its last part.
#[cfg(not(unix))]
fn open_without_following(path: &str) -> io::Result<File> {
    if fs::symlink_metadata(path)?.file_type().is_symlink() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Too many levels of symbolic links",
        ));
    }
    File::open(path)
}

/// Returns the number that names `file` in the descriptor table.
#[must_use]
#[cfg(unix)]
fn descriptor_of(file: &File) -> i32 {
    use std::os::fd::AsRawFd;

    file.as_raw_fd()
}

/// Returns the number that names `file` in the descriptor table, a fresh one off unix.
#[cfg(not(unix))]
fn descriptor_of(_file: &File) -> i32 {
    NEXT_DESCRIPTOR.fetch_add(1, Ordering::Relaxed)
}

native_fn! {
    /// Reads the owner, mode, size and kind of an open descriptor.
    pub fn fstat(_lua: &Lua, fd: i32) -> mlua::Result<Result<FsStat, String>> {
        let meta = with_descriptors(|table| table.get(&fd).map(File::metadata));
        Ok(match meta {
            Some(Ok(meta)) => Ok(stat_of(&meta)),
            Some(Err(error)) => Err(message(&error)),
            None => Err("Bad file descriptor".to_owned()),
        })
    }
}

/// Reads up to `limit` bytes from `file`, retrying when a signal interrupts the read.
fn read_up_to(mut file: &File, limit: usize) -> crate::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    let mut chunk = vec![0_u8; READ_CHUNK_BYTES.min(limit.max(1))];
    while bytes.len() < limit {
        let want = chunk.len().min(limit - bytes.len());
        match file.read(&mut chunk[..want]) {
            Ok(0) => break,
            Ok(count) => bytes.extend_from_slice(&chunk[..count]),
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(crate::Error::Message(message(&error))),
        }
    }
    Ok(bytes)
}

native_fn! {
    /// Reads up to `limit` bytes from an open descriptor.
    pub fn read_fd(lua: &Lua, fd: i32, limit: usize) -> mlua::Result<Result<LuaString, String>> {
        let outcome = with_descriptors(|table| match table.get(&fd) {
            Some(file) => read_up_to(file, limit).map_err(|error| error.to_string()),
            None => Err("Bad file descriptor".to_owned()),
        });
        match outcome {
            Ok(bytes) => Ok(Ok(lua.create_string(bytes)?)),
            Err(text) => Ok(Err(text)),
        }
    }
}

native_fn! {
    /// Closes a descriptor opened by `open_nofollow`.
    pub fn close(_lua: &Lua, fd: i32) -> mlua::Result<()> {
        with_descriptors(|table| table.remove(&fd));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Makes a fresh folder under the system temp folder.
    fn scratch(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "dev-fs-test-{tag}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    const UNIX: PathStyle = PathStyle::Unix;
    const WINDOWS: PathStyle = PathStyle::Windows;

    /// Joins `parts` the way `join` does for `style`.
    fn joined(parts: &[&str], style: PathStyle) -> String {
        let owned: Vec<String> = parts.iter().map(|part| (*part).to_owned()).collect();
        join_parts(&owned, style)
    }

    #[test]
    fn dirname_should_keep_the_edge_cases() {
        assert_eq!(dir_part("a", UNIX), ".");
        assert_eq!(dir_part("/", UNIX), "/");
        assert_eq!(dir_part("", UNIX), ".");
        assert_eq!(dir_part("/a", UNIX), "/");
        assert_eq!(dir_part("a/b/", UNIX), "a");
        assert_eq!(dir_part("a//b", UNIX), "a");
        assert_eq!(dir_part("//a/b", UNIX), "//a");
        assert_eq!(dir_part(r"C:\a\b", UNIX), ".");
    }

    #[test]
    fn basename_should_keep_the_edge_cases() {
        assert_eq!(base_part("/", UNIX), "/");
        assert_eq!(base_part("//", UNIX), "/");
        assert_eq!(base_part("", UNIX), "");
        assert_eq!(base_part("a/b/", UNIX), "b");
        assert_eq!(base_part("a", UNIX), "a");
        assert_eq!(base_part(r"C:\a\b", UNIX), r"C:\a\b");
    }

    #[test]
    fn join_should_collapse_repeated_slashes() {
        assert_eq!(joined(&["/a/", "/b", "c"], UNIX), "/a/b/c");
        assert_eq!(joined(&["//a", "b"], UNIX), "/a/b");
        assert_eq!(joined(&[r"C:\a\", "b"], UNIX), r"C:\a\/b");
    }

    #[test]
    fn dirname_should_split_a_windows_path_at_either_separator_and_keep_its_root() {
        assert_eq!(dir_part(r"C:\a\b", WINDOWS), r"C:\a");
        assert_eq!(dir_part(r"C:\a", WINDOWS), r"C:\");
        assert_eq!(dir_part("C:/a", WINDOWS), "C:/");
        assert_eq!(dir_part(r"\\srv\share\a", WINDOWS), r"\\srv\share\");
        assert_eq!(dir_part("C:a", WINDOWS), "C:");
        assert_eq!(dir_part("C:/a/b/", WINDOWS), "C:/a");
        assert_eq!(dir_part("a/b", WINDOWS), "a");
        assert_eq!(dir_part("a", WINDOWS), ".");
        assert_eq!(dir_part("", WINDOWS), ".");
    }

    #[test]
    fn dirname_and_basename_should_return_a_windows_root_whole() {
        for root in [
            r"C:\",
            "C:/",
            "C:",
            r"\\srv\share",
            r"\\srv\share\",
            r"\",
            "/",
        ] {
            assert_eq!(dir_part(root, WINDOWS), root, "dirname of {root}");
            assert_eq!(base_part(root, WINDOWS), root, "basename of {root}");
        }
    }

    #[test]
    fn basename_should_take_the_last_windows_part() {
        assert_eq!(base_part(r"C:\a\b\", WINDOWS), "b");
        assert_eq!(base_part("C:a", WINDOWS), "a");
        assert_eq!(base_part(r"\\srv\share\a", WINDOWS), "a");
        assert_eq!(base_part("a/b", WINDOWS), "b");
        assert_eq!(base_part("", WINDOWS), "");
    }

    #[test]
    fn join_should_keep_the_slash_and_a_leading_unc_pair_on_windows() {
        assert_eq!(joined(&["//srv/share", "x"], WINDOWS), "//srv/share/x");
        assert_eq!(joined(&[r"\\srv\share", "x"], WINDOWS), r"\\srv\share/x");
        assert_eq!(joined(&[r"C:\a\", "b"], WINDOWS), r"C:\a\b");
        assert_eq!(joined(&["C:/a/", "/b"], WINDOWS), "C:/a/b");
        assert_eq!(joined(&["///a", "b"], WINDOWS), "/a/b");
    }

    #[test]
    fn join_should_not_make_a_share_pair_out_of_a_root_and_a_name_on_windows() {
        assert_eq!(joined(&["/", "x"], WINDOWS), "/x");
        assert_eq!(joined(&[r"\", "x"], WINDOWS), r"\x");
        assert_eq!(joined(&["", "", "x"], WINDOWS), "/x");
    }

    #[test]
    fn dirname_and_basename_should_not_read_an_incomplete_share_as_a_share() {
        assert_eq!(dir_part(r"\\srv", WINDOWS), r"\");
        assert_eq!(base_part(r"\\srv", WINDOWS), "srv");
        assert_eq!(dir_part(r"\\srv\", WINDOWS), r"\");
        assert_eq!(base_part(r"\\srv\", WINDOWS), "srv");
        assert_eq!(dir_part(r"\\\a", WINDOWS), r"\");
        assert_eq!(base_part(r"\\\a", WINDOWS), "a");
    }

    #[test]
    fn link_reason_should_name_developer_mode_for_error_1314_only() {
        let refused = io::Error::from_raw_os_error(ERROR_PRIVILEGE_NOT_HELD);
        assert_eq!(
            link_reason("out/link", &refused),
            "out/link: making a symbolic link needs Developer Mode or an administrator shell"
        );
        let other = io::Error::from(io::ErrorKind::NotFound);
        assert_eq!(link_reason("out/link", &other), reason("out/link", &other));
    }

    #[test]
    fn symlink_outcome_should_name_developer_mode_when_windows_refuses_the_privilege() {
        let refused = symlink_outcome("t", "out/link", |_, _| {
            Err(io::Error::from_raw_os_error(ERROR_PRIVILEGE_NOT_HELD))
        });
        assert_eq!(
            refused,
            Err(
                "out/link: making a symbolic link needs Developer Mode or an administrator shell"
                    .to_owned()
            )
        );
        let missing = symlink_outcome("t", "out/link", |_, _| {
            Err(io::Error::from(io::ErrorKind::NotFound))
        });
        assert_eq!(
            missing,
            Err(reason(
                "out/link",
                &io::Error::from(io::ErrorKind::NotFound)
            ))
        );
    }

    #[test]
    fn copy_link_should_name_developer_mode_when_windows_refuses_the_privilege() {
        let dir = scratch("copy-link");
        let from = dir.join("from");
        make_symlink(Path::new("target"), &from).unwrap();
        let meta = fs::symlink_metadata(&from).unwrap();
        let to = dir.join("to");
        let error = copy_link(&meta, &from, &to, |_, _, _| {
            Err(io::Error::from_raw_os_error(ERROR_PRIVILEGE_NOT_HELD))
        })
        .unwrap_err();
        assert_eq!(
            error.to_string(),
            format!(
                "{}: making a symbolic link needs Developer Mode or an administrator shell",
                to.display()
            )
        );
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn kind_of_should_read_the_type_bits() {
        assert_eq!(kind_of(0o100_644), "file");
        assert_eq!(kind_of(0o040_755), "dir");
        assert_eq!(kind_of(0o120_777), "link");
        assert_eq!(kind_of(0o010_644), "other");
    }

    #[test]
    fn strip_verbatim_should_drop_the_prefix_of_a_drive_path() {
        assert_eq!(
            strip_verbatim(r"\\?\C:\Users\dev").as_deref(),
            Some(r"C:\Users\dev")
        );
    }

    #[test]
    fn strip_verbatim_should_turn_a_verbatim_share_into_a_unc_path() {
        assert_eq!(
            strip_verbatim(r"\\?\UNC\server\share\dir").as_deref(),
            Some(r"\\server\share\dir")
        );
    }

    #[test]
    fn strip_verbatim_should_leave_other_paths_alone() {
        assert_eq!(strip_verbatim(r"C:\Users\dev"), None);
        assert_eq!(strip_verbatim("/usr/bin"), None);
        assert_eq!(strip_verbatim(r"\\?\Volume{1234}\dir"), None);
        assert_eq!(strip_verbatim(r"\\?\"), None);
    }

    #[test]
    fn canonical_should_resolve_an_existing_path_without_a_verbatim_prefix() {
        let dir = scratch("canonical");
        let real = canonical(&dir).unwrap();
        assert!(!real.to_string_lossy().starts_with(r"\\?\"));
        assert!(real.is_absolute());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn message_should_drop_the_os_error_tail() {
        let error = fs::read("/nonexistent/dev-fs-test").unwrap_err();
        assert!(error.to_string().contains("(os error "));
        assert!(!message(&error).contains("os error"));
    }

    #[test]
    fn write_atomic_should_replace_the_file_and_leave_no_temp() {
        let dir = scratch("atomic");
        let target = dir.join("out.txt");
        fs::write(&target, "old").unwrap();
        write_atomic(&target, b"new", None).unwrap();
        assert_eq!(fs::read_to_string(&target).unwrap(), "new");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn write_atomic_should_fail_without_a_parent_folder() {
        let dir = scratch("atomic-fail");
        let target = dir.join("missing").join("out.txt");
        assert!(write_atomic(&target, b"new", None).is_err());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn open_for_write_should_apply_the_mode_to_a_new_file() {
        let dir = scratch("mode");
        let target = dir.join("secret");
        drop(open_for_write(&target, Some(0o600)).unwrap());
        if cfg!(unix) {
            assert_eq!(
                mode::mode_of(&fs::metadata(&target).unwrap()) & 0o777,
                0o600
            );
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn copy_tree_should_copy_files_links_and_folders() {
        let dir = scratch("copy");
        let from = dir.join("from");
        fs::create_dir_all(from.join("sub")).unwrap();
        fs::write(from.join("sub/file"), "x").unwrap();
        make_symlink(Path::new("sub/file"), &from.join("link")).unwrap();
        let to = dir.join("to");
        copy_tree(&from, &to).unwrap();
        assert_eq!(fs::read_to_string(to.join("sub/file")).unwrap(), "x");
        assert_eq!(
            fs::read_link(to.join("link")).unwrap(),
            Path::new("sub/file")
        );
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn hardlink_should_share_the_file_with_its_target() {
        let dir = scratch("hardlink-share");
        let target = dir.join("target");
        fs::write(&target, "x").unwrap();
        let link = dir.join("link");
        let made = hardlink(&Lua::new(), path_text(&target), path_text(&link)).unwrap();
        assert_eq!(made, Ok(true));
        fs::write(&target, "y").unwrap();
        assert_eq!(fs::read_to_string(&link).unwrap(), "y");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn hardlink_should_name_the_link_when_it_cannot_make_one() {
        // Make a link to fail against
        let dir = scratch("hardlink-fail");
        let target = dir.join("target");
        fs::write(&target, "x").unwrap();
        let link = dir.join("link");
        let lua = Lua::new();
        hardlink(&lua, path_text(&target), path_text(&link))
            .unwrap()
            .unwrap();

        // A link that exists already
        let again = hardlink(&lua, path_text(&target), path_text(&link))
            .unwrap()
            .unwrap_err();
        assert!(again.starts_with(&path_text(&link)), "{again}");

        // A target that does not exist
        let other = dir.join("other");
        let missing = hardlink(&lua, path_text(&dir.join("missing")), path_text(&other))
            .unwrap()
            .unwrap_err();
        assert!(missing.starts_with(&path_text(&other)), "{missing}");
        fs::remove_dir_all(&dir).unwrap();
    }

    /// Returns `path` as the text a native function takes.
    fn path_text(path: &Path) -> String {
        path.to_string_lossy().into_owned()
    }

    #[test]
    fn random_suffix_should_have_the_template_length() {
        assert_eq!(random_suffix(1).len(), NAME_SUFFIX_LEN);
    }

    #[test]
    fn read_up_to_should_stop_at_the_limit() {
        let dir = scratch("read");
        let path = dir.join("f");
        fs::write(&path, "abcdef").unwrap();
        let file = File::open(&path).unwrap();
        assert_eq!(read_up_to(&file, 4).unwrap(), b"abcd");
        fs::remove_dir_all(&dir).unwrap();
    }
}
