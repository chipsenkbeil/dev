use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use lzma_rust2::XzReader;
use mlua::{Lua, Table};
use tar::EntryType;
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

use crate::native::mode;
use crate::{native_enum, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "archive";

/// Permission bits of a file whose entry gives none.
const DEFAULT_FILE_MODE: u32 = 0o644;

/// Permission bits of a folder that no entry made.
const DEFAULT_DIR_MODE: u32 = 0o755;

/// Permission bits an extracted file keeps, which leaves out setuid, setgid and sticky.
const KEPT_BITS: u32 = 0o777;

/// Permission bits an extracted folder always keeps for its owner, so its entries can be written.
const OWNER_BITS: u32 = 0o700;

/// Longest link target a zip entry may hold.
const MAX_TARGET_BYTES: u64 = 4096;

native_enum! {
    /// What an archive entry is.
    pub enum Kind {
        /// A regular file.
        File = "file",
        /// A folder.
        Dir = "dir",
        /// A symbolic link.
        Link = "link",
        /// A hard link to another entry of the archive.
        Hardlink = "hardlink",
        /// A device, a pipe or another kind that extract refuses.
        Other = "other",
    }
}

native_struct! {
    /// One entry of an archive.
    pub struct Entry {
        /// The path the archive records, as written.
        pub path: String,
        /// What the entry is.
        pub kind: Kind,
        /// Bytes of content, 0 for a folder and a link.
        pub size: u64,
        /// Permission bits, nil when the archive records none.
        pub mode: Option<u32>,
        /// What a link points to, nil for any other kind.
        pub target: Option<String>,
    }
}

native_enum! {
    /// A container format.
    pub enum Format {
        /// A plain tar file.
        Tar = "tar",
        /// A tar file compressed with gzip.
        TarGz = "tar.gz",
        /// A tar file compressed with xz.
        TarXz = "tar.xz",
        /// A zip file.
        Zip = "zip",
    }
}

native_struct! {
    /// Options of `list`.
    pub struct ListOptions {
        /// The format to read, taken from the archive's ending when missing.
        pub format: Option<Format>,
    }
}

native_struct! {
    /// Options of `extract`.
    pub struct ExtractOptions {
        /// Leading folders to drop from every path, 0 when missing.
        pub strip_components: Option<usize>,
        /// The format to read, taken from the archive's ending when missing.
        pub format: Option<Format>,
    }
}

/// A file, folder or link found under the folder `create` packs.
#[derive(Debug)]
struct Packed {
    /// The path below the packed folder, written with `/`.
    rel: String,
    /// Where the item is on disk.
    abs: PathBuf,
    /// What the item is.
    kind: Kind,
    /// Permission bits.
    mode: u32,
    /// Bytes of content.
    size: u64,
    /// What a link points to.
    target: Option<String>,
}

/// Where `extract` writes, and how many leading folders it drops.
#[derive(Debug)]
struct Sink {
    /// The canonical destination folder, which nothing may leave.
    root: PathBuf,
    /// Leading folders dropped from every path.
    strip: usize,
}

/// Creates the `dev.archive` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    list::register(lua, NAME, &table)?;
    extract::register(lua, NAME, &table)?;
    create::register(lua, NAME, &table)?;
    Ok(table)
}

/// Returns the format a name ends in, or words which endings it accepts.
fn format_of(path: &str) -> Result<Format, String> {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".tar.gz") || lower.ends_with(".tgz") {
        Ok(Format::TarGz)
    } else if lower.ends_with(".tar.xz") || lower.ends_with(".txz") {
        Ok(Format::TarXz)
    } else if lower.ends_with(".tar") {
        Ok(Format::Tar)
    } else if lower.ends_with(".zip") {
        Ok(Format::Zip)
    } else {
        Err(format!(
            "cannot tell the format of \"{path}\": it must end in .tar, .tar.gz, .tgz, .tar.xz, .txz or .zip"
        ))
    }
}

/// Returns a mapper that puts `path` before an I/O error.
fn at(path: &Path) -> impl Fn(io::Error) -> String + '_ {
    move |error| format!("{}: {error}", path.display())
}

/// Returns the name as text, or words that it is not valid UTF-8.
fn utf8(bytes: &[u8]) -> Result<String, String> {
    String::from_utf8(bytes.to_vec()).map_err(|_| {
        format!(
            "an entry name is not valid UTF-8: {}",
            String::from_utf8_lossy(bytes)
        )
    })
}

/// Tells whether `raw` starts at a root, as a Unix or a Windows path would.
fn is_absolute(raw: &str) -> bool {
    let drive = matches!(raw.as_bytes(), [letter, b':', ..] if letter.is_ascii_alphabetic());
    raw.starts_with(['/', '\\']) || drive
}

/// Splits an entry's path into its folder names, or words why the entry must be refused.
///
/// Both `/` and `\` separate names, and `.` and empty names are dropped. A name with a colon is
/// refused, since a drive or a stream name in it would take the path elsewhere on Windows.
fn parts_of(raw: &str) -> Result<Vec<&str>, String> {
    if raw.contains('\0') {
        return Err(format!("entry {raw:?} has a NUL byte in its name"));
    }
    if is_absolute(raw) {
        return Err(format!("entry \"{raw}\" is an absolute path"));
    }
    let mut parts = Vec::new();
    for part in raw.split(['/', '\\']) {
        match part {
            "" | "." => {}
            ".." => return Err(format!("entry \"{raw}\" climbs out of the folder with ..")),
            name if name.contains(':') => {
                return Err(format!("entry \"{raw}\" has a colon in a name"));
            }
            name => parts.push(name),
        }
    }
    Ok(parts)
}

/// Checks that a link at `depth` folders below the root cannot point out of it.
///
/// A target may start with `..` names and then hold only names, so a link that is made later
/// cannot turn a `..` in the middle of a target into a step out of the root.
fn check_target(name: &str, target: &str, depth: usize) -> Result<(), String> {
    let outside = || format!("link \"{name}\" points to \"{target}\", outside the folder");
    if target.is_empty() || target.contains('\0') || is_absolute(target) {
        return Err(outside());
    }
    let (mut ups, mut named) = (0, false);
    for part in target.split(['/', '\\']) {
        match part {
            "" | "." => {}
            ".." if named => return Err(outside()),
            ".." => ups += 1,
            _ => named = true,
        }
    }
    if ups > depth {
        return Err(outside());
    }
    Ok(())
}

/// Makes a symbolic link at `link` that holds `target`.
#[cfg(unix)]
fn make_link(target: &str, link: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(target, link)
}

/// Refuses a symbolic link, which a system without Unix links cannot make faithfully.
#[cfg(not(unix))]
fn make_link(_target: &str, _link: &Path) -> io::Result<()> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "links in an archive are not supported on this system",
    ))
}

/// Walks the entries of a tar stream, handing each with its content to `visit`.
fn each_tar<R: Read>(
    reader: R,
    visit: &mut dyn FnMut(Entry, &mut dyn Read) -> Result<(), String>,
) -> Result<(), String> {
    let mut archive = tar::Archive::new(reader);
    let entries = archive.entries().map_err(|error| error.to_string())?;
    for found in entries {
        // Read what the entry is, skipping the global header
        let mut entry = found.map_err(|error| error.to_string())?;
        let kind = match entry.header().entry_type() {
            EntryType::Regular | EntryType::Continuous => Kind::File,
            EntryType::Directory => Kind::Dir,
            EntryType::Symlink => Kind::Link,
            EntryType::Link => Kind::Hardlink,
            EntryType::XGlobalHeader => continue,
            _ => Kind::Other,
        };

        // Read the name and where a link points
        let path = utf8(&entry.path_bytes())?;
        let target = match kind {
            Kind::Link | Kind::Hardlink => entry
                .link_name_bytes()
                .map(|bytes| utf8(&bytes))
                .transpose()?,
            _ => None,
        };

        // Hand the entry on
        let item = Entry {
            path,
            kind,
            size: entry.size(),
            mode: entry.header().mode().ok().map(|bits| bits & 0o7777),
            target,
        };
        visit(item, &mut entry)?;
    }
    Ok(())
}

/// Walks the entries of a zip file, handing each with its content to `visit`.
fn each_zip(
    file: File,
    visit: &mut dyn FnMut(Entry, &mut dyn Read) -> Result<(), String>,
) -> Result<(), String> {
    let mut archive = ZipArchive::new(file).map_err(|error| error.to_string())?;
    for index in 0..archive.len() {
        // Read what the entry is
        let mut member = archive.by_index(index).map_err(|error| error.to_string())?;
        let kind = if member.is_dir() {
            Kind::Dir
        } else if member.is_symlink() {
            Kind::Link
        } else {
            Kind::File
        };

        // Read where a link points, which a zip holds as content
        let mut target = None;
        if kind == Kind::Link {
            let mut text = String::new();
            Read::take(&mut member, MAX_TARGET_BYTES)
                .read_to_string(&mut text)
                .map_err(|error| error.to_string())?;
            target = Some(text);
        }

        // Hand the entry on
        let item = Entry {
            path: member
                .name()
                .map_err(|error| error.to_string())?
                .into_owned(),
            kind,
            size: member.size(),
            mode: member.unix_mode().map(|bits| bits & 0o7777),
            target,
        };
        visit(item, &mut member)?;
    }
    Ok(())
}

/// Walks the entries of the archive at `path` in order, handing each with its content to `visit`.
///
/// The format is `format`, or the one the name ends in when that is missing.
fn each(
    path: &str,
    format: Option<Format>,
    visit: &mut dyn FnMut(Entry, &mut dyn Read) -> Result<(), String>,
) -> Result<(), String> {
    let format = format.map_or_else(|| format_of(path), Ok)?;
    let file = File::open(path).map_err(at(Path::new(path)))?;
    match format {
        Format::Tar => each_tar(file, visit),
        Format::TarGz => each_tar(GzDecoder::new(file), visit),
        Format::TarXz => each_tar(XzReader::new(file, true), visit),
        Format::Zip => each_zip(file, visit),
    }
}

impl Sink {
    /// Makes `dest` if it is missing and returns a sink that writes below it.
    fn new(dest: &str, strip: usize) -> Result<Self, String> {
        let folder = Path::new(dest);
        fs::create_dir_all(folder).map_err(at(folder))?;
        let root = fs::canonicalize(folder).map_err(at(folder))?;
        Ok(Self { root, strip })
    }

    /// Returns the folder that holds `names` below the root, making any that is missing.
    ///
    /// A link on the way is followed, and refused when it leads out of the root.
    fn folder_for(&self, entry: &str, names: &[&str]) -> Result<PathBuf, String> {
        let mut at_path = self.root.clone();
        for name in names {
            at_path.push(name);
            match fs::symlink_metadata(&at_path) {
                Ok(meta) if meta.is_dir() => {}
                Ok(meta) if meta.file_type().is_symlink() => {
                    at_path = fs::canonicalize(&at_path).map_err(at(&at_path))?;
                    if !at_path.starts_with(&self.root) || !at_path.is_dir() {
                        return Err(format!(
                            "entry \"{entry}\" goes out of the folder by a link"
                        ));
                    }
                }
                Ok(_) => return Err(format!("entry \"{entry}\" needs a folder where a file is")),
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    mode::create_dir_with(&at_path, DEFAULT_DIR_MODE).map_err(at(&at_path))?;
                }
                Err(error) => return Err(at(&at_path)(error)),
            }
        }
        Ok(at_path)
    }

    /// Removes what is at `dest` so a new entry can take its place, and refuses a folder.
    fn clear(dest: &Path) -> Result<(), String> {
        match fs::symlink_metadata(dest) {
            Ok(meta) if meta.is_dir() => Err(format!("\"{}\" is already a folder", dest.display())),
            Ok(_) => fs::remove_file(dest).map_err(at(dest)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(at(dest)(error)),
        }
    }

    /// Writes the content of a file entry to `dest` with the entry's permission bits.
    fn write_file(dest: &Path, entry: &Entry, body: &mut dyn Read) -> Result<(), String> {
        let bits = entry
            .mode
            .map_or(DEFAULT_FILE_MODE, |bits| bits & KEPT_BITS);
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        let mut file = mode::create_with(&mut options, bits)
            .open(dest)
            .map_err(at(dest))?;
        io::copy(body, &mut file).map_err(at(dest))?;
        mode::set_file_mode(&file, bits).map_err(at(dest))
    }

    /// Writes one entry below the root, or skips it when stripping leaves it no name.
    fn place(&self, entry: &Entry, body: &mut dyn Read) -> Result<(), String> {
        // Split the path and drop the stripped folders
        let parts = parts_of(&entry.path)?;
        let kept = parts.get(self.strip..).unwrap_or_default();
        let Some((name, folders)) = kept.split_last() else {
            return Ok(());
        };

        // A folder entry makes the folder and sets its mode
        if entry.kind == Kind::Dir {
            let folder = self.folder_for(&entry.path, kept)?;
            if let Some(bits) = entry.mode.filter(|_| cfg!(unix)) {
                mode::set_path_mode(&folder, (bits & KEPT_BITS) | OWNER_BITS)
                    .map_err(at(&folder))?;
            }
            return Ok(());
        }

        // Refuse a special file
        if entry.kind == Kind::Other {
            return Err(format!(
                "entry \"{}\" is a device or another special file",
                entry.path
            ));
        }

        // Make the parent folder and clear what the entry replaces
        let parent = self.folder_for(&entry.path, folders)?;
        let dest = parent.join(name);
        Self::clear(&dest)?;

        // Write the link or the file
        match entry.kind {
            Kind::Link => {
                let target = entry.target.as_deref().unwrap_or_default();
                let depth = parent
                    .strip_prefix(&self.root)
                    .map_or(0, |rest| rest.components().count());
                check_target(&entry.path, target, depth)?;
                make_link(target, &dest).map_err(at(&dest))
            }
            Kind::Hardlink => {
                let raw = entry.target.as_deref().unwrap_or_default();
                let target = parts_of(raw)?;
                let kept_target = target.get(self.strip..).unwrap_or_default();
                let Some((source_name, source_folders)) = kept_target.split_last() else {
                    return Err(format!(
                        "link \"{}\" points to \"{raw}\", which holds no file",
                        entry.path
                    ));
                };
                let source = self
                    .folder_for(&entry.path, source_folders)?
                    .join(source_name);
                let meta = fs::symlink_metadata(&source).map_err(at(&source))?;
                if !meta.is_file() {
                    return Err(format!(
                        "link \"{}\" points to \"{raw}\", which is not a plain file",
                        entry.path
                    ));
                }
                fs::hard_link(&source, &dest).map_err(at(&dest))
            }
            _ => Self::write_file(&dest, entry, body),
        }
    }
}

/// Unpacks the archive at `path` into `dest`, dropping `strip` leading folders.
fn extracted(path: &str, dest: &str, strip: usize, format: Option<Format>) -> Result<(), String> {
    let sink = Sink::new(dest, strip)?;
    each(path, format, &mut |entry, body| sink.place(&entry, body))
}

/// Lists the entries of the archive at `path`.
fn listed(path: &str, format: Option<Format>) -> Result<Vec<Entry>, String> {
    let mut found = Vec::new();
    each(path, format, &mut |entry, _| {
        found.push(entry);
        Ok(())
    })?;
    Ok(found)
}

/// Returns `path` below `base` written with `/`, or words that it is not valid UTF-8.
fn relative_text(base: &Path, path: &Path) -> Result<String, String> {
    let rest = path.strip_prefix(base).map_err(|error| error.to_string())?;
    let parts: Option<Vec<&str>> = rest
        .components()
        .map(|part| part.as_os_str().to_str())
        .collect();
    parts
        .map(|names| names.join("/"))
        .ok_or_else(|| format!("{}: the name is not valid UTF-8", path.display()))
}

/// Collects every file, folder and link below `dir` into `out`, each folder before its content.
fn collect(base: &Path, dir: &Path, out: &mut Vec<Packed>) -> Result<(), String> {
    let mut paths = fs::read_dir(dir)
        .map_err(at(dir))?
        .map(|found| found.map(|entry| entry.path()))
        .collect::<io::Result<Vec<PathBuf>>>()
        .map_err(at(dir))?;
    paths.sort();
    for abs in paths {
        // Read what the path is
        let meta = fs::symlink_metadata(&abs).map_err(at(&abs))?;
        let rel = relative_text(base, &abs)?;
        let bits = mode::mode_of(&meta) & KEPT_BITS;
        let (kind, target) = if meta.file_type().is_symlink() {
            let link = fs::read_link(&abs).map_err(at(&abs))?;
            let text = link
                .to_str()
                .ok_or_else(|| format!("{}: the link target is not valid UTF-8", abs.display()))?;
            (Kind::Link, Some(text.to_owned()))
        } else if meta.is_dir() {
            (Kind::Dir, None)
        } else if meta.is_file() {
            (Kind::File, None)
        } else {
            return Err(format!("\"{rel}\" is not a file, a folder or a link"));
        };

        // Record it, and walk into a folder
        let size = if kind == Kind::File { meta.len() } else { 0 };
        out.push(Packed {
            rel,
            abs: abs.clone(),
            kind,
            mode: bits,
            size,
            target,
        });
        if kind == Kind::Dir {
            collect(base, &abs, out)?;
        }
    }
    Ok(())
}

/// Writes the items into a tar stream and returns the writer, which the caller finishes.
fn write_tar<W: Write>(writer: W, items: &[Packed]) -> Result<W, String> {
    let mut builder = tar::Builder::new(writer);
    for item in items {
        let mut header = tar::Header::new_gnu();
        header.set_mtime(0);
        header.set_mode(item.mode);
        header.set_size(item.size);
        let done = match item.kind {
            Kind::Dir => {
                header.set_entry_type(EntryType::Directory);
                header.set_size(0);
                builder.append_data(&mut header, format!("{}/", item.rel), io::empty())
            }
            Kind::Link => {
                header.set_entry_type(EntryType::Symlink);
                header.set_size(0);
                let target = item.target.as_deref().unwrap_or_default();
                builder.append_link(&mut header, &item.rel, target)
            }
            _ => {
                header.set_entry_type(EntryType::Regular);
                File::open(&item.abs)
                    .and_then(|file| builder.append_data(&mut header, &item.rel, file))
            }
        };
        done.map_err(|error| format!("{}: {error}", item.rel))?;
    }
    builder.into_inner().map_err(|error| error.to_string())
}

/// Writes the items into a zip file.
fn write_zip(file: File, items: &[Packed]) -> Result<(), String> {
    let mut writer = ZipWriter::new(file);
    for item in items {
        let options = SimpleFileOptions::default().unix_permissions(item.mode);
        let done: Result<(), String> = match item.kind {
            Kind::Dir => writer
                .add_directory(item.rel.clone(), options)
                .map_err(|error| error.to_string()),
            Kind::Link => {
                let target = item.target.clone().unwrap_or_default();
                writer
                    .add_symlink(item.rel.clone(), target, options)
                    .map_err(|error| error.to_string())
            }
            _ => writer
                .start_file(item.rel.clone(), options)
                .map_err(|error| error.to_string())
                .and_then(|()| {
                    let mut source = File::open(&item.abs).map_err(at(&item.abs))?;
                    io::copy(&mut source, &mut writer)
                        .map(|_| ())
                        .map_err(|error| error.to_string())
                }),
        };
        done.map_err(|error| format!("{}: {error}", item.rel))?;
    }
    writer
        .finish()
        .map(|_| ())
        .map_err(|error| error.to_string())
}

/// Returns the reason that `create` cannot write a tar.xz archive.
fn not_packable(path: &str) -> String {
    format!("cannot pack \"{path}\": it must end in .tar, .tar.gz, .tgz or .zip")
}

/// Packs everything below `root` into a new archive at `path`.
fn packed(path: &str, root: &str) -> Result<(), String> {
    // Check the names and keep the archive out of the folder it packs
    let format = format_of(path)?;
    if format == Format::TarXz {
        return Err(not_packable(path));
    }
    let base = fs::canonicalize(root).map_err(at(Path::new(root)))?;
    if !base.is_dir() {
        return Err(format!("cannot pack \"{root}\": not a folder"));
    }
    let out = Path::new(path);
    let home = out
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if fs::canonicalize(home).is_ok_and(|home| home.starts_with(&base)) {
        return Err(format!("\"{path}\" would sit inside the folder it packs"));
    }

    // List the items, then write them in order
    let mut items = Vec::new();
    collect(&base, &base, &mut items)?;
    let file = File::create(out).map_err(at(out))?;
    let written = match format {
        Format::Tar => write_tar(file, &items).map(|_| ()),
        Format::TarGz => {
            write_tar(GzEncoder::new(file, Compression::default()), &items).and_then(|encoder| {
                encoder
                    .finish()
                    .map(|_| ())
                    .map_err(|error| error.to_string())
            })
        }
        Format::TarXz => Err(not_packable(path)),
        Format::Zip => write_zip(file, &items),
    };
    if written.is_err() {
        drop(fs::remove_file(out));
    }
    written
}

native_fn! {
    /// Lists the entries of a .tar, .tar.gz, .tar.xz or .zip archive in order, or returns nil and
    /// a reason.
    pub fn list(
        _lua: &Lua,
        path: String,
        opts: Option<ListOptions>,
    ) -> mlua::Result<Result<Vec<Entry>, String>> {
        let format = opts.and_then(|opts| opts.format);
        Ok(listed(&path, format).map_err(|why| format!("cannot list \"{path}\": {why}")))
    }
}

native_fn! {
    /// Unpacks an archive into a folder, made if missing, or returns nil and a reason.
    ///
    /// An entry that is absolute, holds `..` or links out of the folder is refused with its name,
    /// and the entries before it stay written. `strip_components` drops that many leading folders
    /// from each path, and an entry left with no name is skipped.
    pub fn extract(
        _lua: &Lua,
        path: String,
        dest: String,
        opts: Option<ExtractOptions>,
    ) -> mlua::Result<Result<bool, String>> {
        let strip = opts.as_ref().and_then(|opts| opts.strip_components).unwrap_or(0);
        let format = opts.and_then(|opts| opts.format);
        Ok(extracted(&path, &dest, strip, format)
            .map(|()| true)
            .map_err(|why| format!("cannot extract \"{path}\": {why}")))
    }
}

native_fn! {
    /// Packs a folder's files, folders and links into a new archive, or returns nil and a reason.
    ///
    /// The archive's ending picks the format. Paths are relative to the folder and sorted, and
    /// times are left out, so the same tree packs to the same archive.
    pub fn create(
        _lua: &Lua,
        path: String,
        root: String,
    ) -> mlua::Result<Result<bool, String>> {
        Ok(packed(&path, &root)
            .map(|()| true)
            .map_err(|why| format!("cannot create \"{path}\": {why}")))
    }
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, SystemTime};

    use assert_fs::TempDir;

    use super::*;

    /// A tar file with one 3-byte file, `hello.txt`, packed by `xz` with its default CRC64 check.
    const HELLO_TAR_XZ: &[u8] = &[
        0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00, 0x00, 0x04, 0xe6, 0xd6, 0xb4, 0x46, 0x04, 0xc0, 0x64,
        0x80, 0x50, 0x21, 0x01, 0x16, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xef, 0xf3,
        0x9c, 0xc2, 0xe0, 0x27, 0xff, 0x00, 0x5c, 0x5d, 0x00, 0x34, 0x19, 0x49, 0xee, 0x8d, 0xf0,
        0xba, 0xc8, 0xff, 0x9b, 0xff, 0xf2, 0x0c, 0x69, 0xaf, 0x11, 0xeb, 0x63, 0x54, 0x89, 0x1d,
        0xf8, 0xa0, 0x9e, 0xbc, 0x65, 0x80, 0x72, 0xc7, 0xa2, 0x0e, 0xa7, 0x5c, 0xe9, 0xfd, 0xae,
        0xee, 0x4f, 0x05, 0x50, 0x51, 0x2f, 0xbf, 0x12, 0xe3, 0x61, 0xe6, 0xff, 0xcc, 0x0d, 0xbc,
        0x0c, 0xb6, 0x13, 0x9c, 0x56, 0xe8, 0x4e, 0x8d, 0x14, 0x32, 0xe5, 0x5c, 0x99, 0xd8, 0xa7,
        0xc0, 0x87, 0x19, 0xae, 0x14, 0x91, 0x4c, 0x3d, 0xb7, 0x7e, 0xd3, 0x2e, 0x22, 0xbb, 0xd3,
        0xb0, 0x24, 0xc6, 0x99, 0x42, 0xd8, 0xe4, 0x0b, 0x44, 0xdd, 0x00, 0x00, 0x4b, 0x39, 0xc6,
        0x02, 0xb8, 0x39, 0x16, 0xb0, 0x00, 0x01, 0x80, 0x01, 0x80, 0x50, 0x00, 0x00, 0x3e, 0x71,
        0x60, 0x61, 0xb1, 0xc4, 0x67, 0xfb, 0x02, 0x00, 0x00, 0x00, 0x00, 0x04, 0x59, 0x5a,
    ];

    /// Returns a folder that holds the files and folders of one test.
    fn scratch() -> TempDir {
        TempDir::new().unwrap()
    }

    /// Returns `dir` joined to `name` as text.
    fn text(dir: &TempDir, name: &str) -> String {
        dir.path().join(name).to_str().unwrap().to_owned()
    }

    /// Writes a file with `body` and permission bits `bits` below `dir`.
    fn put(dir: &Path, name: &str, body: &str, bits: u32) {
        let path = dir.join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, body).unwrap();
        mode::set_path_mode(&path, bits).unwrap();
    }

    /// Returns a tar file with one entry named `name`, written past the check `tar` makes.
    fn raw_tar(name: &str, kind: EntryType, target: &str) -> Vec<u8> {
        let mut header = tar::Header::new_gnu();
        header.set_entry_type(kind);
        header.set_size(0);
        header.set_mode(0o644);
        header.as_old_mut().name[..name.len()].copy_from_slice(name.as_bytes());
        if !target.is_empty() {
            header.as_old_mut().linkname[..target.len()].copy_from_slice(target.as_bytes());
        }
        header.set_cksum();
        let mut builder = tar::Builder::new(Vec::new());
        builder.append(&header, io::empty()).unwrap();
        builder.into_inner().unwrap()
    }

    /// Returns a zip file with one empty file entry named `name`.
    fn raw_zip(name: &str) -> Vec<u8> {
        let mut writer = ZipWriter::new(io::Cursor::new(Vec::new()));
        writer
            .start_file(name.to_owned(), SimpleFileOptions::default())
            .unwrap();
        writer.finish().unwrap().into_inner()
    }

    /// Extracts the bytes as an archive named `file` into a folder below `dir`.
    fn extract_bytes(dir: &TempDir, file: &str, bytes: &[u8], strip: usize) -> Result<(), String> {
        fs::write(dir.path().join(file), bytes).unwrap();
        extracted(&text(dir, file), &text(dir, "out"), strip, None)
    }

    #[test]
    fn format_of_should_pick_the_format_by_the_ending_and_name_the_endings_it_refuses() {
        assert_eq!(format_of("a.tar").unwrap(), Format::Tar);
        assert_eq!(format_of("a.tar.gz").unwrap(), Format::TarGz);
        assert_eq!(format_of("A.TGZ").unwrap(), Format::TarGz);
        assert_eq!(format_of("a.zip").unwrap(), Format::Zip);
        assert_eq!(format_of("a.tar.xz").unwrap(), Format::TarXz);
        assert_eq!(format_of("A.TXZ").unwrap(), Format::TarXz);
        let reason = format_of("a.tar.bz2").unwrap_err();
        assert!(reason.contains("\"a.tar.bz2\""), "{reason}");
        assert!(reason.contains(".tar.xz, .txz"), "{reason}");
    }

    #[test]
    fn extracted_should_read_a_tar_xz_by_its_ending_and_by_an_explicit_format() {
        let dir = scratch();
        extract_bytes(&dir, "a.tar.xz", HELLO_TAR_XZ, 0).unwrap();
        assert_eq!(
            fs::read_to_string(dir.path().join("out/hello.txt")).unwrap(),
            "hi\n"
        );

        fs::write(dir.path().join("download"), HELLO_TAR_XZ).unwrap();
        let again = text(&dir, "again");
        extracted(&text(&dir, "download"), &again, 0, Some(Format::TarXz)).unwrap();
        assert_eq!(
            fs::read_to_string(Path::new(&again).join("hello.txt")).unwrap(),
            "hi\n"
        );
    }

    #[test]
    fn listed_should_read_the_entries_of_a_tar_xz() {
        let dir = scratch();
        fs::write(dir.path().join("a.txz"), HELLO_TAR_XZ).unwrap();
        let entries = listed(&text(&dir, "a.txz"), None).unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].path, "hello.txt");
        assert_eq!(entries[0].size, 3);
    }

    #[test]
    fn extracted_should_refuse_a_truncated_tar_xz() {
        let dir = scratch();
        let cut = &HELLO_TAR_XZ[..HELLO_TAR_XZ.len() / 2];
        let reason = extract_bytes(&dir, "a.tar.xz", cut, 0).unwrap_err();
        assert!(!reason.is_empty());
    }

    #[test]
    fn packed_should_refuse_a_tar_xz_and_leave_no_file() {
        let dir = scratch();
        let src = dir.path().join("src");
        put(&src, "a.txt", "a", 0o644);
        let archive = text(&dir, "a.tar.xz");
        let reason = packed(&archive, src.to_str().unwrap()).unwrap_err();
        assert!(reason.contains(&format!("\"{archive}\"")), "{reason}");
        assert!(!Path::new(&archive).exists());
    }

    #[test]
    fn parts_of_should_drop_dots_and_empty_names_and_split_on_both_slashes() {
        assert_eq!(parts_of("./a//b\\c/.").unwrap(), ["a", "b", "c"]);
        assert!(parts_of("./").unwrap().is_empty());
    }

    #[test]
    fn parts_of_should_refuse_dot_dot_anywhere_in_the_path() {
        for raw in ["../a", "a/../b", "a/..", "a\\..\\b"] {
            let reason = parts_of(raw).unwrap_err();
            assert!(reason.contains(&format!("\"{raw}\"")), "{reason}");
        }
    }

    #[test]
    fn parts_of_should_refuse_an_absolute_path_in_either_style() {
        for raw in ["/etc/x", "\\x", "C:/x", "c:\\x"] {
            let reason = parts_of(raw).unwrap_err();
            assert!(reason.contains(&format!("\"{raw}\"")), "{reason}");
        }
    }

    #[test]
    fn parts_of_should_refuse_a_name_with_a_colon_since_windows_reads_it_as_a_drive_or_stream() {
        for raw in ["a/D:/x", "file:stream", "a/c:"] {
            let reason = parts_of(raw).unwrap_err();
            assert!(reason.contains(&format!("\"{raw}\"")), "{reason}");
        }
    }

    #[test]
    fn parts_of_should_refuse_a_nul_byte() {
        assert!(parts_of("a\0b").is_err());
    }

    #[test]
    fn check_target_should_allow_names_and_as_many_leading_ups_as_the_link_has_folders() {
        assert!(check_target("l", "x/y", 0).is_ok());
        assert!(check_target("a/l", "../x", 1).is_ok());
        assert!(check_target("a/b/l", "../../x", 2).is_ok());
        assert!(check_target("l", "./x", 0).is_ok());
    }

    #[test]
    fn check_target_should_refuse_a_target_that_leaves_the_root() {
        for (target, depth) in [
            ("..", 0),
            ("../x", 0),
            ("../../x", 1),
            ("/etc", 3),
            ("C:\\x", 3),
            ("", 3),
            ("a/../..", 3),
            ("a/..", 3),
        ] {
            let reason = check_target("l", target, depth).unwrap_err();
            assert!(reason.contains("\"l\""), "{reason}");
        }
    }

    #[test]
    fn extracted_should_refuse_a_tar_entry_with_dot_dot_and_write_nothing_outside() {
        let dir = scratch();
        let bytes = raw_tar("../evil", EntryType::Regular, "");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"../evil\""), "{reason}");
        assert!(!dir.path().join("evil").exists());
    }

    #[test]
    fn extracted_should_refuse_a_tar_entry_with_an_absolute_path() {
        let dir = scratch();
        let target = text(&dir, "abs-target");
        let bytes = raw_tar(&target, EntryType::Regular, "");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains(&format!("\"{target}\"")), "{reason}");
        assert!(!dir.path().join("abs-target").exists());
    }

    #[test]
    fn extracted_should_refuse_dot_dot_even_when_strip_components_would_drop_it() {
        let dir = scratch();
        let bytes = raw_tar("../evil", EntryType::Regular, "");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 1).unwrap_err();
        assert!(reason.contains("\"../evil\""), "{reason}");
        assert!(!dir.path().join("evil").exists());
    }

    #[test]
    fn extracted_should_refuse_a_zip_entry_with_dot_dot_or_an_absolute_path() {
        let dir = scratch();
        let reason = extract_bytes(&dir, "a.zip", &raw_zip("../evil"), 0).unwrap_err();
        assert!(reason.contains("\"../evil\""), "{reason}");
        let reason = extract_bytes(&dir, "b.zip", &raw_zip("/evil"), 0).unwrap_err();
        assert!(reason.contains("\"/evil\""), "{reason}");
        assert!(!dir.path().join("evil").exists());
    }

    #[test]
    fn extracted_should_refuse_a_link_whose_target_leaves_the_folder() {
        for target in ["../outside", "/etc/passwd", "a/../../outside"] {
            let dir = scratch();
            let bytes = raw_tar("l", EntryType::Symlink, target);
            let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
            assert!(reason.contains(&format!("\"{target}\"")), "{reason}");
            assert!(fs::symlink_metadata(dir.path().join("out/l")).is_err());
        }
    }

    #[test]
    fn extracted_should_refuse_a_hard_link_to_a_path_outside_the_folder() {
        let dir = scratch();
        fs::write(dir.path().join("secret"), "x").unwrap();
        let bytes = raw_tar("h", EntryType::Link, "../secret");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"../secret\""), "{reason}");
        assert!(!dir.path().join("out/h").exists());
    }

    #[test]
    fn extracted_should_refuse_a_device_entry() {
        let dir = scratch();
        let bytes = raw_tar("dev0", EntryType::Char, "");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"dev0\""), "{reason}");
    }

    #[cfg(unix)]
    #[test]
    fn extracted_should_not_write_through_a_link_that_a_folder_on_the_way_makes() {
        let dir = scratch();
        fs::create_dir(dir.path().join("elsewhere")).unwrap();
        let out = dir.path().join("out");
        fs::create_dir(&out).unwrap();
        std::os::unix::fs::symlink(dir.path().join("elsewhere"), out.join("trap")).unwrap();
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_size(1);
        header.set_mode(0o644);
        builder
            .append_data(&mut header, "trap/x", &b"x"[..])
            .unwrap();
        let bytes = builder.into_inner().unwrap();
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"trap/x\""), "{reason}");
        assert!(!dir.path().join("elsewhere/x").exists());
    }

    #[cfg(unix)]
    #[test]
    fn extracted_should_stop_a_link_made_early_from_steering_a_later_dot_dot_out() {
        let dir = scratch();
        let bytes = raw_tar("a", EntryType::Symlink, "b/..");
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"b/..\""), "{reason}");
    }

    #[test]
    fn packed_should_round_trip_permissions_and_links_through_every_format() {
        for name in ["a.tar", "a.tar.gz", "a.zip"] {
            let dir = scratch();
            let src = dir.path().join("src");
            put(&src, "bin/run", "#!/bin/sh\n", 0o755);
            put(&src, "secret.txt", "s", 0o600);
            put(&src, "docs/readme.md", "hi", 0o644);
            make_link("../docs/readme.md", &src.join("bin/doc")).unwrap();
            let archive = text(&dir, name);
            packed(&archive, src.to_str().unwrap()).unwrap();
            extracted(&archive, &text(&dir, "out"), 0, None).unwrap();
            let out = dir.path().join("out");
            if cfg!(unix) {
                let bits =
                    |path: &str| mode::mode_of(&fs::metadata(out.join(path)).unwrap()) & 0o777;
                assert_eq!(bits("bin/run"), 0o755, "{name}");
                assert_eq!(bits("secret.txt"), 0o600, "{name}");
            }
            assert_eq!(
                fs::read_to_string(out.join("bin/run")).unwrap(),
                "#!/bin/sh\n"
            );
            assert_eq!(
                fs::read_link(out.join("bin/doc")).unwrap(),
                Path::new("../docs/readme.md"),
                "{name}"
            );
            assert_eq!(fs::read_to_string(out.join("bin/doc")).unwrap(), "hi");
        }
    }

    #[test]
    fn extracted_should_hard_link_to_an_earlier_file_and_follow_strip_components() {
        for strip in [0, 1] {
            let dir = scratch();
            let mut builder = tar::Builder::new(Vec::new());
            let mut header = tar::Header::new_gnu();
            header.set_size(2);
            header.set_mode(0o644);
            builder
                .append_data(&mut header, "top/a", &b"hi"[..])
                .unwrap();
            let mut link = tar::Header::new_gnu();
            link.set_entry_type(EntryType::Link);
            link.set_size(0);
            link.set_mode(0o644);
            builder.append_link(&mut link, "top/b", "top/a").unwrap();
            let bytes = builder.into_inner().unwrap();
            extract_bytes(&dir, "a.tar", &bytes, strip).unwrap();
            let out = dir.path().join("out");
            let base = if strip == 0 { out.join("top") } else { out };
            assert_eq!(fs::read_to_string(base.join("b")).unwrap(), "hi", "{strip}");
        }
    }

    #[test]
    fn extracted_should_refuse_a_hard_link_whose_source_is_a_link() {
        let dir = scratch();
        let mut builder = tar::Builder::new(Vec::new());
        let mut link = tar::Header::new_gnu();
        link.set_entry_type(EntryType::Symlink);
        link.set_size(0);
        link.set_mode(0o777);
        builder.append_link(&mut link, "d/s", "../x").unwrap();
        let mut hard = tar::Header::new_gnu();
        hard.set_entry_type(EntryType::Link);
        hard.set_size(0);
        hard.set_mode(0o777);
        builder.append_link(&mut hard, "h", "d/s").unwrap();
        let bytes = builder.into_inner().unwrap();
        let reason = extract_bytes(&dir, "a.tar", &bytes, 0).unwrap_err();
        assert!(reason.contains("\"d/s\""), "{reason}");
        assert!(fs::symlink_metadata(dir.path().join("out/h")).is_err());
    }

    #[test]
    fn extracted_should_drop_setuid_and_setgid_bits() {
        let dir = scratch();
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_size(1);
        header.set_mode(0o6755);
        builder.append_data(&mut header, "tool", &b"x"[..]).unwrap();
        let bytes = builder.into_inner().unwrap();
        extract_bytes(&dir, "a.tar", &bytes, 0).unwrap();
        let meta = fs::metadata(dir.path().join("out/tool")).unwrap();
        assert_eq!(mode::mode_of(&meta) & 0o7000, 0);
        if cfg!(unix) {
            assert_eq!(mode::mode_of(&meta) & 0o777, 0o755);
        }
    }

    #[test]
    fn extracted_should_follow_a_link_inside_the_folder_for_a_later_entry() {
        let dir = scratch();
        let mut builder = tar::Builder::new(Vec::new());
        let mut folder = tar::Header::new_gnu();
        folder.set_entry_type(EntryType::Directory);
        folder.set_size(0);
        folder.set_mode(0o755);
        builder
            .append_data(&mut folder, "real/", io::empty())
            .unwrap();
        let mut link = tar::Header::new_gnu();
        link.set_entry_type(EntryType::Symlink);
        link.set_size(0);
        link.set_mode(0o777);
        builder.append_link(&mut link, "alias", "real").unwrap();
        let mut file = tar::Header::new_gnu();
        file.set_size(1);
        file.set_mode(0o644);
        builder
            .append_data(&mut file, "alias/x", &b"x"[..])
            .unwrap();
        let bytes = builder.into_inner().unwrap();
        extract_bytes(&dir, "a.tar", &bytes, 0).unwrap();
        assert_eq!(
            fs::read_to_string(dir.path().join("out/real/x")).unwrap(),
            "x"
        );
    }

    #[test]
    fn extracted_should_drop_the_leading_folders_that_strip_components_counts() {
        let dir = scratch();
        let src = dir.path().join("src");
        put(&src, "pkg-1/bin/tool", "t", 0o755);
        put(&src, "pkg-1/README", "r", 0o644);
        let archive = text(&dir, "a.tar.gz");
        packed(&archive, src.to_str().unwrap()).unwrap();
        extracted(&archive, &text(&dir, "out"), 1, None).unwrap();
        let out = dir.path().join("out");
        assert_eq!(fs::read_to_string(out.join("bin/tool")).unwrap(), "t");
        assert!(out.join("README").is_file());
        assert!(!out.join("pkg-1").exists());
    }

    #[test]
    fn packed_should_give_the_same_bytes_whatever_the_mtimes_and_the_creation_order() {
        let dir = scratch();
        let src = dir.path().join("src");
        fs::create_dir_all(src.join("d")).unwrap();
        fs::write(src.join("d/a"), "a").unwrap();
        fs::write(src.join("b"), "b").unwrap();
        let root = src.to_str().unwrap();
        for name in ["one.tar", "one.tar.gz", "one.zip"] {
            packed(&text(&dir, name), root).unwrap();
        }
        let later = SystemTime::now() + Duration::from_secs(86_400);
        let file = File::options().write(true).open(src.join("b")).unwrap();
        file.set_modified(later).unwrap();
        fs::write(src.join("c"), "c").unwrap();
        fs::remove_file(src.join("c")).unwrap();
        for name in ["two.tar", "two.tar.gz", "two.zip"] {
            packed(&text(&dir, name), root).unwrap();
        }
        let read = |name: &str| fs::read(dir.path().join(name)).unwrap();
        assert_eq!(read("one.tar"), read("two.tar"));
        assert_eq!(read("one.tar.gz"), read("two.tar.gz"));
        assert_eq!(read("one.zip"), read("two.zip"));
    }

    #[test]
    fn packed_should_list_entries_in_sorted_order() {
        let dir = scratch();
        let src = dir.path().join("src");
        for name in ["z", "m", "a"] {
            fs::create_dir_all(&src).unwrap();
            fs::write(src.join(name), name).unwrap();
        }
        let archive = text(&dir, "a.tar");
        packed(&archive, src.to_str().unwrap()).unwrap();
        let names: Vec<String> = listed(&archive, None)
            .unwrap()
            .into_iter()
            .map(|entry| entry.path)
            .collect();
        assert_eq!(names, ["a", "m", "z"]);
    }

    #[test]
    fn packed_should_refuse_an_archive_inside_the_folder_it_packs() {
        let dir = scratch();
        let src = dir.path().join("src");
        fs::create_dir(&src).unwrap();
        let reason = packed(src.join("a.tar").to_str().unwrap(), src.to_str().unwrap());
        assert!(reason.unwrap_err().contains("inside the folder"));
    }

    #[test]
    fn packed_should_leave_no_archive_behind_and_name_a_root_that_is_no_folder() {
        let dir = scratch();
        let reason = packed(&text(&dir, "a.tar"), &text(&dir, "missing")).unwrap_err();
        assert!(reason.contains("missing"), "{reason}");
        assert!(!dir.path().join("a.tar").exists());
    }

    #[test]
    fn listed_should_name_each_entry_with_its_kind_size_and_mode() {
        let dir = scratch();
        let src = dir.path().join("src");
        fs::create_dir_all(src.join("d")).unwrap();
        fs::write(src.join("d/a"), "abc").unwrap();
        let archive = text(&dir, "a.zip");
        packed(&archive, src.to_str().unwrap()).unwrap();
        let found = listed(&archive, None).unwrap();
        let shown: Vec<(&str, Kind, u64)> = found
            .iter()
            .map(|entry| (entry.path.as_str(), entry.kind, entry.size))
            .collect();
        assert_eq!(shown, [("d/", Kind::Dir, 0), ("d/a", Kind::File, 3)]);
    }

    #[test]
    fn listed_should_name_the_archive_it_cannot_read() {
        let reason = listed("/no/such/file.tar", None).unwrap_err();
        assert!(reason.contains("/no/such/file.tar"), "{reason}");
    }
}
