#![expect(
    deprecated,
    reason = "age marks x25519 deprecated for post-quantum keys, but the store keeps plain x25519 identities so the age tool and passage read it"
)]

use std::fmt::Display;
use std::fs::{self, DirBuilder, Metadata, OpenOptions};
use std::io::{self, Read, Write as _};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, ExitStatus, Output, Stdio};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use age::x25519;
use mlua::{Lua, Table};

use crate::native::dirs;
use crate::{Error, native_fn, native_struct, overlay};

/// Name of this module under `dev`.
pub const NAME: &str = "secret";

/// The file in a store folder that lists the recipients of the entries below it.
const RECIPIENTS_FILE: &str = ".age-recipients";

/// The suffix of an entry file.
const ENTRY_SUFFIX: &str = ".age";

/// The file in a password store folder that lists the gpg recipients of the entries below it.
const PASS_RECIPIENTS_FILE: &str = ".gpg-id";

/// The suffix of a password store entry file.
const PASS_SUFFIX: &str = ".gpg";

/// The folder of the password store under the home folder, when `PASSWORD_STORE_DIR` is unset.
const PASS_DEFAULT_FOLDER: &str = ".password-store";

/// The prefixes a reference may start with, one per store.
const PREFIXES: [&str; 6] = ["pass", "keychain", "age", "env", "file", "sops"];

/// Creates the `dev.secret` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    get::register(lua, NAME, &table)?;
    set::register(lua, NAME, &table)?;
    Ok(table)
}

/// The store a reference names, and the rest of the reference after its prefix.
enum Backend<'a> {
    /// An environment variable named by the rest of the reference.
    Env(&'a str),
    /// A file at the absolute path in the rest of the reference.
    File(&'a str),
    /// A key of a sops file, named by an absolute path or one under `~/` and a key after `#`.
    Sops { path: &'a str, key: &'a str },
    /// An entry in the age store, named by the rest of the reference.
    Age(&'a str),
    /// An entry in the password store, named by the rest of the reference.
    Pass(&'a str),
    /// An entry in the platform's native store, named by a service and an account.
    Keychain { service: &'a str, account: &'a str },
}

/// Words the failure for a reference with no usable prefix, without echoing the reference.
fn unknown_prefix() -> String {
    let names: Vec<String> = PREFIXES.iter().map(|prefix| format!("{prefix}:")).collect();
    format!(
        "the secret reference has an unknown prefix, use one of {}",
        names.join(", ")
    )
}

/// Splits `reference` on its prefix and picks the backend that serves it.
fn backend(reference: &str) -> Result<Backend<'_>, String> {
    let (prefix, rest) = reference.split_once(':').ok_or_else(unknown_prefix)?;
    match prefix {
        "env" => Ok(Backend::Env(rest)),
        "file" => Ok(Backend::File(rest)),
        "sops" => sops_parts(rest),
        "age" => Ok(Backend::Age(rest)),
        "keychain" => keychain_parts(rest),
        "pass" => Ok(Backend::Pass(rest)),
        _ => Err(unknown_prefix()),
    }
}

/// Splits the rest of a `keychain:` reference on its first `/` into a service and an account.
fn keychain_parts(rest: &str) -> Result<Backend<'_>, String> {
    match rest.split_once('/') {
        Some((service, account)) if !service.is_empty() && !account.is_empty() => {
            Ok(Backend::Keychain { service, account })
        }
        _ => Err(
            "the keychain: reference must be keychain:SERVICE/ACCOUNT with neither part empty"
                .to_owned(),
        ),
    }
}

/// Splits the rest of a `sops:` reference on its last `#` into a file path and a key.
///
/// The path must be absolute or start with `~/`, and the key must hold no quote or backslash, which
/// would end the extract path that `sops` reads.
fn sops_parts(rest: &str) -> Result<Backend<'_>, String> {
    const FORM: &str = "the sops: reference must be sops:PATH#KEY";
    let Some((path, key)) = rest.rsplit_once('#') else {
        return Err(format!("{FORM} with neither part empty"));
    };
    if path.is_empty() || key.is_empty() {
        return Err(format!("{FORM} with neither part empty"));
    }
    if !Path::new(path).is_absolute() && !path.starts_with("~/") {
        return Err(format!("{FORM} with an absolute PATH or one under ~/"));
    }
    if key.contains(['"', '\\']) {
        return Err(format!("{FORM} with no quote or backslash in KEY"));
    }
    Ok(Backend::Sops { path, key })
}

/// The name of the store this platform keeps `keychain:` entries in.
#[cfg(target_os = "macos")]
const STORE_NAME: &str = "macOS Keychain";

/// The name of the store this platform keeps `keychain:` entries in.
#[cfg(windows)]
const STORE_NAME: &str = "Windows Credential Manager";

/// The name of the store this platform keeps `keychain:` entries in.
#[cfg(target_os = "linux")]
const STORE_NAME: &str = "Secret Service";

/// The name of the store this platform keeps `keychain:` entries in.
#[cfg(not(any(target_os = "macos", windows, target_os = "linux")))]
const STORE_NAME: &str = "native store";

/// A credential store, or the reason it could not be opened.
type StoreResult = keyring_core::Result<std::sync::Arc<keyring_core::CredentialStore>>;

/// Opens the platform's native credential store.
#[cfg(target_os = "macos")]
fn native_store() -> StoreResult {
    let store: std::sync::Arc<keyring_core::CredentialStore> =
        apple_native_keyring_store::keychain::Store::new()?;
    Ok(store)
}

/// Opens the platform's native credential store.
#[cfg(windows)]
fn native_store() -> StoreResult {
    let store: std::sync::Arc<keyring_core::CredentialStore> =
        windows_native_keyring_store::Store::new()?;
    Ok(store)
}

/// Opens the platform's native credential store.
#[cfg(target_os = "linux")]
fn native_store() -> StoreResult {
    let store: std::sync::Arc<keyring_core::CredentialStore> =
        dbus_secret_service_keyring_store::Store::new()?;
    Ok(store)
}

/// Opens the platform's native credential store.
#[cfg(not(any(target_os = "macos", windows, target_os = "linux")))]
fn native_store() -> StoreResult {
    Err(keyring_core::Error::NotSupportedByStore(
        "no native store on this platform".to_owned(),
    ))
}

/// Words a failure of the native store as one sentence, never holding the secret or the store's
/// own error text.
fn keychain_reason(error: &keyring_core::Error, reference: &str) -> String {
    use keyring_core::Error;
    match error {
        Error::NoEntry => format!("the {reference} entry does not exist in the {STORE_NAME}"),
        Error::NoStorageAccess(_) => format!(
            "the {STORE_NAME} is locked or refused access, so the keychain: backend cannot reach {reference}"
        ),
        Error::PlatformFailure(_) => {
            format!(
                "the keychain: backend cannot reach the {STORE_NAME}, so it cannot serve {reference}"
            )
        }
        Error::NotSupportedByStore(_) => {
            "the keychain: backend is not available on this platform".to_owned()
        }
        Error::BadEncoding(_) => format!("the secret in {reference} is not UTF-8"),
        Error::TooLong(attribute, limit) => {
            format!(
                "the {attribute} of {reference} is longer than the {STORE_NAME} allows, {limit}"
            )
        }
        Error::Ambiguous(_) => format!("more than one {STORE_NAME} entry matches {reference}"),
        _ => format!("the {STORE_NAME} cannot serve {reference}"),
    }
}

/// Opens the entry of `service` and `account` in `store`, which is the native store or its failure.
fn keychain_entry(
    store: StoreResult,
    service: &str,
    account: &str,
    reference: &str,
) -> Result<keyring_core::Entry, String> {
    let store = store.map_err(|error| keychain_reason(&error, reference))?;
    keyring_core::Entry::new_in_store(&store, service, account)
        .map_err(|error| keychain_reason(&error, reference))
}

/// Reads the entry of `service` and `account` from `store`.
fn keychain_get(store: StoreResult, service: &str, account: &str) -> Result<String, String> {
    let reference = format!("keychain:{service}/{account}");
    keychain_entry(store, service, account, &reference)?
        .get_password()
        .map_err(|error| keychain_reason(&error, &reference))
}

/// Writes `value` to the entry of `service` and `account` in `store`.
fn keychain_set(
    store: StoreResult,
    service: &str,
    account: &str,
    value: &str,
) -> Result<bool, String> {
    let reference = format!("keychain:{service}/{account}");
    keychain_entry(store, service, account, &reference)?
        .set_password(value)
        .map_err(|error| keychain_reason(&error, &reference))?;
    Ok(true)
}

/// Reads the environment variable `name`.
fn env_get(name: &str) -> Result<String, String> {
    if name.is_empty() || name.contains(['=', '\0']) {
        return Err("the env: reference names no valid variable".to_owned());
    }
    match overlay::try_get(name) {
        Ok(Some(value)) => Ok(value),
        Ok(None) => Err(format!("environment variable {name} is not set")),
        Err(overlay::OverlayNotUnicode) => Err(format!(
            "environment variable {name} is set to a value that is not UTF-8"
        )),
    }
}

/// Reads the secret in the file at `path`, without its one trailing newline.
///
/// The path must be absolute, and a file that group or others can access is refused.
fn file_get(path: &str) -> Result<String, String> {
    // Refuse a path that is not absolute
    let path = Path::new(path);
    if !path.is_absolute() {
        return Err("the file: reference must be file:/ABSOLUTE/PATH".to_owned());
    }

    // Open the file and refuse a mode that group or others can access
    let mut file = fs::File::open(path).map_err(|error| io_reason("read", path, &error))?;
    let meta = file
        .metadata()
        .map_err(|error| io_reason("read", path, &error))?;
    if let Some(mode) = open_mode(&meta) {
        return Err(format!(
            "the secret file {} has mode {mode:04o}, so group or others can read it, run chmod 600 on it",
            path.display()
        ));
    }

    // Read the text, drop one trailing newline and refuse what is left empty
    let mut text = String::new();
    file.read_to_string(&mut text)
        .map_err(|error| io_reason("read", path, &error))?;
    if let Some(stripped) = text.strip_suffix('\n') {
        text.truncate(stripped.len());
    }
    if text.is_empty() {
        return Err(format!("the secret file {} is empty", path.display()));
    }
    Ok(text)
}

/// Reads the value of `key` in the whole sops file at `path`, decrypted by `program`, which is
/// `sops` outside a test, without its one trailing newline.
///
/// Every failure names the reference and holds sops's own words at most, never the value.
fn sops_get(program: &str, path: &str, key: &str) -> Result<String, String> {
    let reference = format!("sops:{path}#{key}");

    // Find the file, expanding a leading `~/`
    let file = match path.strip_prefix("~/") {
        Some(rest) => dirs::home_dir()
            .map_err(|reason| format!("cannot find the home folder to read {reference}: {reason}"))?
            .join(rest),
        None => PathBuf::from(path),
    };
    match fs::metadata(&file) {
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            return Err(format!(
                "cannot read {reference}: the sops file {} does not exist",
                file.display()
            ));
        }
        Err(error) => return Err(io_reason("read", &file, &error)),
    }

    // Decrypt the key from the whole file with sops
    let mut command = gpg_program(program);
    command
        .arg("decrypt")
        .arg("--extract")
        .arg(format!("[\"{key}\"]"))
        .arg(&file)
        .stdin(Stdio::null());
    let output = command.output().map_err(|error| {
        if error.kind() == io::ErrorKind::NotFound {
            format!("cannot read {reference}: sops is not installed or not on the PATH")
        } else {
            format!("cannot read {reference}: cannot run sops: {error}")
        }
    })?;
    if !output.status.success() {
        return Err(sops_failure(&reference, &file, key, &output));
    }

    // Keep the value, without one trailing newline
    let mut text = String::from_utf8(output.stdout)
        .map_err(|_| format!("cannot read {reference}: the value is not UTF-8"))?;
    if let Some(stripped) = text.strip_suffix('\n') {
        text.truncate(stripped.len());
    }
    if text.is_empty() {
        return Err(format!("cannot read {reference}: the value is empty"));
    }
    Ok(text)
}

/// Words a sops that exited non-zero, as a missing key when its stderr holds sops's own
/// `Key not found: KEY` and as its own stderr, trimmed, otherwise.
fn sops_failure(reference: &str, file: &Path, key: &str, output: &Output) -> String {
    let stderr = String::from_utf8_lossy(&output.stderr);
    let stderr = stderr.trim();
    let lower = stderr.to_lowercase();
    if lower.contains("key not found:") && !lower.contains("secret key") {
        return format!(
            "cannot read {reference}: the key {key} is not in {}, the checkout may predate the paste of the key",
            file.display()
        );
    }
    if stderr.is_empty() {
        format!(
            "cannot read {reference}: sops failed with {}",
            output.status
        )
    } else {
        format!("cannot read {reference}: sops failed: {stderr}")
    }
}

/// Finds the folder that holds the age store and its identity file, under the data folder.
fn age_root() -> Result<PathBuf, String> {
    dirs::data_dir()
        .map(|data| data.join("secret"))
        .map_err(|reason| format!("cannot find the data folder: {reason}"))
}

/// Words a failed file operation, naming the path and the operating system's reason.
fn io_reason(action: &str, path: &Path, error: &io::Error) -> String {
    format!("cannot {action} {}: {error}", path.display())
}

/// Words a failure to encrypt, which holds the library's reason and never the value.
fn encrypt_reason(error: impl Display) -> String {
    format!("cannot encrypt the secret: {error}")
}

/// Finds the file of the entry `name` in the store under `root`, refusing a name that leaves it.
fn entry_path(root: &Path, name: &str) -> Result<PathBuf, String> {
    plain_name("age", name)?;
    Ok(root.join("store").join(format!("{name}{ENTRY_SUFFIX}")))
}

/// Refuses an entry `name` that is empty, absolute or has an empty or `..` segment.
fn plain_name(prefix: &str, name: &str) -> Result<(), String> {
    let plain = !name.is_empty()
        && name.split('/').all(|part| !part.is_empty())
        && Path::new(name)
            .components()
            .all(|part| matches!(part, Component::Normal(_)));
    if plain {
        Ok(())
    } else {
        Err(format!(
            "the {prefix}: name must be a relative path with no empty or .. segment"
        ))
    }
}

/// Gives the mode of `meta` when group or others can access the file.
#[cfg(unix)]
fn open_mode(meta: &Metadata) -> Option<u32> {
    use std::os::unix::fs::PermissionsExt as _;

    let mode = meta.permissions().mode() & 0o777;
    (mode & 0o077 != 0).then_some(mode)
}

/// Gives no mode, as this host has no group or other bits to check.
#[cfg(not(unix))]
fn open_mode(_meta: &Metadata) -> Option<u32> {
    None
}

/// Creates `path` and its missing parents, each readable by its owner alone.
fn make_dirs(path: &Path) -> Result<(), String> {
    let mut builder = DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt as _;

        builder.mode(0o700);
    }
    builder
        .create(path)
        .map_err(|error| io_reason("create", path, &error))
}

/// Starts the options of a file that is created readable by its owner alone.
fn private_file() -> OpenOptions {
    let mut options = OpenOptions::new();
    options.write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;

        options.mode(0o600);
    }
    options
}

/// Reads the identity file at `path`, or `None` when there is none.
///
/// A file that group or others can access is refused, with its mode in the reason.
fn read_identity(path: &Path) -> Result<Option<x25519::Identity>, String> {
    let meta = match fs::metadata(path) {
        Ok(meta) => meta,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(io_reason("read", path, &error)),
    };
    if let Some(mode) = open_mode(&meta) {
        return Err(format!(
            "the age identity file {} has mode {mode:04o}, so group or others can read it, run chmod 600 on it",
            path.display()
        ));
    }
    let text = fs::read_to_string(path).map_err(|error| io_reason("read", path, &error))?;
    let line = text
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty() && !line.starts_with('#'))
        .ok_or_else(|| format!("the age identity file {} holds no identity", path.display()))?;
    line.parse::<x25519::Identity>()
        .map(Some)
        .map_err(|reason| {
            format!(
                "the age identity file {} is not an x25519 identity: {reason}",
                path.display()
            )
        })
}

/// Writes a new identity file at `path` and returns the identity.
fn create_identity(path: &Path) -> Result<x25519::Identity, String> {
    use age::secrecy::ExposeSecret as _;

    let identity = x25519::Identity::generate();
    let text = format!(
        "# public key: {}\n{}\n",
        identity.to_public(),
        identity.to_string().expose_secret()
    );
    private_file()
        .create_new(true)
        .open(path)
        .and_then(|mut file| file.write_all(text.as_bytes()))
        .map_err(|error| io_reason("write", path, &error))?;
    Ok(identity)
}

/// Parses the recipients that `.age-recipients` file `file` holds, one per line.
fn parse_recipients(file: &Path, text: &str) -> Result<Vec<x25519::Recipient>, String> {
    let mut recipients = Vec::new();
    for (index, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let recipient = line.parse::<x25519::Recipient>().map_err(|_| {
            format!(
                "{} line {} is not an x25519 recipient",
                file.display(),
                index + 1
            )
        })?;
        recipients.push(recipient);
    }
    if recipients.is_empty() {
        return Err(format!("{} lists no recipient", file.display()));
    }
    Ok(recipients)
}

/// Finds the recipients of `entry`: the nearest `.age-recipients` file from its folder up to
/// `store`, else `own`.
fn recipients_for(
    store: &Path,
    entry: &Path,
    own: x25519::Recipient,
) -> Result<Vec<x25519::Recipient>, String> {
    for folder in entry.ancestors().skip(1) {
        let file = folder.join(RECIPIENTS_FILE);
        match fs::read_to_string(&file) {
            Ok(text) => return parse_recipients(&file, &text),
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(io_reason("read", &file, &error)),
        }
        if folder == store {
            break;
        }
    }
    Ok(vec![own])
}

/// Encrypts `value` to every recipient.
fn encrypt(recipients: &[x25519::Recipient], value: &str) -> Result<Vec<u8>, String> {
    let encryptor =
        age::Encryptor::with_recipients(recipients.iter().map(|recipient| recipient as _))
            .map_err(encrypt_reason)?;
    let mut sealed = Vec::new();
    let mut writer = encryptor.wrap_output(&mut sealed).map_err(encrypt_reason)?;
    writer.write_all(value.as_bytes()).map_err(encrypt_reason)?;
    writer.finish().map_err(encrypt_reason)?;
    Ok(sealed)
}

/// Reads the entry `name` from the age store under `root`.
fn age_get(root: &Path, name: &str) -> Result<String, String> {
    let entry = entry_path(root, name)?;
    let sealed = match fs::read(&entry) {
        Ok(sealed) => sealed,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            return Err(format!("the age: entry {name} does not exist"));
        }
        Err(error) => return Err(io_reason("read", &entry, &error)),
    };
    let identity_path = root.join("identities");
    let identity = read_identity(&identity_path)?.ok_or_else(|| {
        format!(
            "the age identity file {} does not exist",
            identity_path.display()
        )
    })?;
    let plain = age::decrypt(&identity, &sealed)
        .map_err(|error| format!("cannot decrypt the age: entry {name}: {error}"))?;
    String::from_utf8(plain)
        .map_err(|_| format!("the age: entry {name} holds a value that is not UTF-8"))
}

/// Writes the entry `name` to the age store under `root`, creating the identity on the first call.
fn age_set(root: &Path, name: &str, value: &str) -> Result<bool, String> {
    let entry = entry_path(root, name)?;
    let identity_path = root.join("identities");
    let existing = read_identity(&identity_path)?;
    let folder = entry
        .parent()
        .ok_or_else(|| "the age: name has no folder".to_owned())?;
    make_dirs(folder)?;
    let identity = match existing {
        Some(identity) => identity,
        None => create_identity(&identity_path)?,
    };
    let recipients = recipients_for(&root.join("store"), &entry, identity.to_public())?;
    let sealed = encrypt(&recipients, value)?;
    let staged = entry.with_extension("age.tmp");
    private_file()
        .create(true)
        .truncate(true)
        .open(&staged)
        .and_then(|mut file| file.write_all(&sealed))
        .and_then(|()| fs::rename(&staged, &entry))
        .map_err(|error| io_reason("write", &entry, &error))?;
    Ok(true)
}

/// Picks the password store folder: `dir` when it is set and not empty, else the default folder
/// under the home folder.
fn store_root(
    dir: Result<Option<String>, overlay::OverlayNotUnicode>,
    home: impl FnOnce() -> Result<PathBuf, String>,
) -> Result<PathBuf, String> {
    match dir {
        Ok(Some(dir)) if !dir.is_empty() => Ok(PathBuf::from(dir)),
        Ok(_) => home()
            .map(|home| home.join(PASS_DEFAULT_FOLDER))
            .map_err(|reason| format!("cannot find the home folder: {reason}")),
        Err(overlay::OverlayNotUnicode) => {
            Err("PASSWORD_STORE_DIR is set to a value that is not UTF-8".to_owned())
        }
    }
}

/// Finds the folder of the password store: `PASSWORD_STORE_DIR`, else `~/.password-store`.
fn pass_root() -> Result<PathBuf, String> {
    store_root(overlay::try_get("PASSWORD_STORE_DIR"), dirs::home_dir)
}

/// Starts a `gpg` on the `PATH` that sees the overlay, so the program it starts never reads the
/// `pass` script.
fn gpg() -> Command {
    gpg_program("gpg")
}

/// Starts `program` as gpg or sops, with the environment of the overlay.
fn gpg_program(program: &str) -> Command {
    let mut command = Command::new(program);
    overlay::apply(&mut command);
    command
}

/// How a `pass:` read treats a passphrase prompt and a gpg that does not finish.
#[derive(Copy, Clone, Debug)]
struct PassRead {
    /// Whether gpg may ask for a passphrase.
    prompt: bool,
    /// How long gpg may run, forever when missing.
    timeout: Option<Duration>,
}

impl Default for PassRead {
    fn default() -> Self {
        Self {
            prompt: true,
            timeout: None,
        }
    }
}

/// Reads everything a pipe holds on a thread, so a full pipe cannot stall the child.
fn drain(mut pipe: impl Read + Send + 'static) -> JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut bytes = Vec::new();
        pipe.read_to_end(&mut bytes).ok();
        bytes
    })
}

/// Milliseconds between exit checks of a bounded gpg.
const POLL_INTERVAL_MILLIS: u64 = 10;

/// Runs `command` to the end and collects its output, killing it after `limit` when one is given.
fn run_bounded(mut command: Command, limit: Option<Duration>) -> Result<Output, String> {
    // Run to the end when no limit is given
    let Some(limit) = limit else {
        return command.output().map_err(|error| gpg_start_reason(&error));
    };

    // Start the child and drain both pipes on threads
    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|error| gpg_start_reason(&error))?;
    let stdout = child.stdout.take().map(drain);
    let stderr = child.stderr.take().map(drain);

    // Poll for the exit, and kill the child at the deadline
    let deadline = Instant::now().checked_add(limit);
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if deadline.is_some_and(|deadline| Instant::now() >= deadline) => {
                child.kill().ok();
                child.wait().ok();
                return Err(format!(
                    "gpg did not finish within {} seconds",
                    limit.as_secs_f64()
                ));
            }
            Ok(None) => thread::sleep(Duration::from_millis(POLL_INTERVAL_MILLIS)),
            Err(error) => return Err(gpg_start_reason(&error)),
        }
    };

    // Join the readers and build the output
    let collect = |handle: Option<JoinHandle<Vec<u8>>>| {
        handle
            .and_then(|handle| handle.join().ok())
            .unwrap_or_default()
    };
    Ok(Output {
        status,
        stdout: collect(stdout),
        stderr: collect(stderr),
    })
}

/// Words a failure to start gpg.
fn gpg_start_reason(error: &io::Error) -> String {
    format!("cannot run gpg: {error}")
}

/// Words a gpg that exited non-zero as its own stderr, trimmed, or its exit status when it said
/// nothing.
fn gpg_failure(status: ExitStatus, stderr: &[u8]) -> String {
    let text = String::from_utf8_lossy(stderr);
    let text = text.trim();
    if text.is_empty() {
        format!("gpg failed with {status}")
    } else {
        text.to_owned()
    }
}

/// Finds the file of the entry `name` in the password store under `root`, refusing a name that
/// leaves it.
fn pass_entry(root: &Path, name: &str) -> Result<PathBuf, String> {
    plain_name("pass", name)?;
    Ok(root.join(format!("{name}{PASS_SUFFIX}")))
}

/// Reads the first line of the entry `name` from the password store under `root`, decrypted by
/// `program`, which is gpg outside a test.
fn pass_get(program: &str, root: &Path, name: &str, read: PassRead) -> Result<String, String> {
    // Find the entry file
    let entry = pass_entry(root, name)?;
    match fs::metadata(&entry) {
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            return Err(format!("the pass: entry {name} does not exist"));
        }
        Err(error) => return Err(io_reason("read", &entry, &error)),
    }

    // Decrypt it with gpg
    let mut command = gpg_program(program);
    command.args(["--batch", "--quiet"]);
    if !read.prompt {
        command.args(["--pinentry-mode", "error"]);
    }
    command.arg("--decrypt").arg(&entry).stdin(Stdio::null());
    let output = run_bounded(command, read.timeout)?;
    if !output.status.success() {
        return Err(gpg_failure(output.status, &output.stderr));
    }

    // Keep the first line
    let plain = String::from_utf8(output.stdout)
        .map_err(|_| format!("the pass: entry {name} holds a value that is not UTF-8"))?;
    Ok(plain.lines().next().unwrap_or_default().to_owned())
}

/// Finds the recipients of `entry`: the lines of the nearest `.gpg-id` file from its folder up to
/// `root`.
fn pass_recipients(root: &Path, entry: &Path) -> Result<Vec<String>, String> {
    for folder in entry.ancestors().skip(1) {
        let file = folder.join(PASS_RECIPIENTS_FILE);
        match fs::read_to_string(&file) {
            Ok(text) => {
                let recipients: Vec<String> = text
                    .lines()
                    .map(str::trim)
                    .filter(|line| !line.is_empty())
                    .map(str::to_owned)
                    .collect();
                if recipients.is_empty() {
                    return Err(format!("{} lists no recipient", file.display()));
                }
                return Ok(recipients);
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(io_reason("read", &file, &error)),
        }
        if folder == root {
            break;
        }
    }
    Err(format!(
        "the pass: store {} has no {PASS_RECIPIENTS_FILE} file above the entry",
        root.display()
    ))
}

/// Encrypts `value` with gpg to every recipient.
fn gpg_encrypt(recipients: &[String], value: &str) -> Result<Vec<u8>, String> {
    // Start gpg with the recipients and pipes on all three streams
    let mut command = gpg();
    command.args(["--batch", "--yes", "--quiet", "--encrypt"]);
    for recipient in recipients {
        command.arg("--recipient").arg(recipient);
    }
    let mut child = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|error| gpg_start_reason(&error))?;
    let mut stdin = child
        .stdin
        .take()
        .ok_or_else(|| "cannot open the input of gpg".to_owned())?;

    // Feed the value from a thread, so a large one cannot fill the output pipe and stall gpg
    let output = thread::scope(|scope| {
        scope.spawn(move || stdin.write_all(value.as_bytes()));
        child.wait_with_output()
    })
    .map_err(|error| gpg_start_reason(&error))?;

    // Return the sealed bytes, or gpg's own words
    if output.status.success() {
        Ok(output.stdout)
    } else {
        Err(gpg_failure(output.status, &output.stderr))
    }
}

/// Writes the entry `name` to the password store under `root`, encrypted to its folder's
/// recipients.
fn pass_set(root: &Path, name: &str, value: &str) -> Result<bool, String> {
    // Find the recipients of the entry's folder before touching the disk
    let entry = pass_entry(root, name)?;
    let recipients = pass_recipients(root, &entry)?;
    let folder = entry
        .parent()
        .ok_or_else(|| "the pass: name has no folder".to_owned())?;
    make_dirs(folder)?;

    // Encrypt the value
    let sealed = gpg_encrypt(&recipients, value)?;

    // Write the result by an atomic rename
    let staged = entry.with_extension("gpg.tmp");
    private_file()
        .create(true)
        .truncate(true)
        .open(&staged)
        .and_then(|mut file| file.write_all(&sealed))
        .and_then(|()| fs::rename(&staged, &entry))
        .map_err(|error| io_reason("write", &entry, &error))?;
    Ok(true)
}

/// Resolves `reference` to its secret, with `read` applied to a `pass:` reference only.
fn resolve_with(reference: &str, read: PassRead) -> Result<String, String> {
    match backend(reference)? {
        Backend::Env(name) => env_get(name),
        Backend::File(path) => file_get(path),
        Backend::Sops { path, key } => sops_get("sops", path, key),
        Backend::Age(name) => age_get(&age_root()?, name),
        Backend::Pass(name) => pass_get("gpg", &pass_root()?, name, read),
        Backend::Keychain { service, account } => keychain_get(native_store(), service, account),
    }
}

/// Stores `value` under `reference`, which the age:, pass: and keychain: backends allow.
fn store(reference: &str, value: &str) -> Result<bool, String> {
    match backend(reference)? {
        Backend::Env(_) => Err("the env: backend cannot store a secret".to_owned()),
        Backend::File(_) => Err("the file: reference is read-only, dev never writes it".to_owned()),
        Backend::Sops { .. } => {
            Err("the sops: reference is read-only, dev never writes it".to_owned())
        }
        Backend::Age(name) => age_set(&age_root()?, name, value),
        Backend::Pass(name) => pass_set(&pass_root()?, name, value),
        Backend::Keychain { service, account } => {
            keychain_set(native_store(), service, account, value)
        }
    }
}

/// Resolves `reference` to its secret with the defaults of `get`.
#[cfg(test)]
fn resolve(reference: &str) -> Result<String, String> {
    resolve_with(reference, PassRead::default())
}

/// Turns a timeout in seconds into a duration, refusing a negative or invalid one.
fn limit_for(timeout: Option<f64>) -> Result<Option<Duration>, Error> {
    match timeout {
        None => Ok(None),
        Some(seconds) => Duration::try_from_secs_f64(seconds).map(Some).map_err(|_| {
            Error::Message(
                "bad argument #2 to 'get' (timeout must be a number of seconds, 0 or more)"
                    .to_owned(),
            )
        }),
    }
}

native_struct! {
    /// Options of `get`, which only a `pass:` reference reads.
    pub struct GetOptions {
        /// Whether gpg may ask for a passphrase, true when missing.
        pub prompt: Option<bool>,
        /// Seconds gpg may run before it is killed, forever when missing.
        pub timeout: Option<f64>,
    }
}

/// Reads the options of `get` into how a `pass:` read behaves.
fn read_for(opts: Option<GetOptions>) -> Result<PassRead, Error> {
    let (prompt, timeout) = opts.map_or((None, None), |opts| (opts.prompt, opts.timeout));
    Ok(PassRead {
        prompt: prompt.unwrap_or(true),
        timeout: limit_for(timeout)?,
    })
}

native_fn! {
    /// Returns the secret a prefixed reference names, or `nil` and the reason. A `pass:` reference
    /// reads the options `prompt` and `timeout`.
    pub fn get(
        _lua: &Lua,
        reference: String,
        opts: Option<GetOptions>,
    ) -> mlua::Result<Result<String, String>> {
        let read = read_for(opts)?;
        Ok(resolve_with(&reference, read))
    }
}

native_fn! {
    /// Stores `value` under a prefixed reference, or returns `nil` and the reason.
    pub fn set(_lua: &Lua, reference: String, value: String) -> mlua::Result<Result<bool, String>> {
        Ok(store(&reference, &value))
    }
}

#[cfg(test)]
mod tests {
    use assert_fs::TempDir;

    use super::*;

    const SECRET: &str = "s3cr3t-value-7f3a";

    #[test]
    fn resolve_should_read_the_named_variable() {
        overlay::set("DEV_SECRET_TEST_SET", Some(SECRET));
        assert_eq!(resolve("env:DEV_SECRET_TEST_SET").unwrap(), SECRET);
    }

    #[test]
    fn resolve_should_name_an_unset_variable() {
        overlay::set("DEV_SECRET_TEST_UNSET", None);
        let reason = resolve("env:DEV_SECRET_TEST_UNSET").unwrap_err();
        assert!(reason.contains("DEV_SECRET_TEST_UNSET"), "{reason}");
    }

    #[test]
    fn resolve_should_name_the_six_prefixes() {
        for reference in ["vault:x", "plain"] {
            let reason = resolve(reference).unwrap_err();
            assert_eq!(PREFIXES.len(), 6);
            for prefix in PREFIXES {
                assert!(reason.contains(&format!("{prefix}:")), "{reason}");
            }
            assert!(reason.contains("sops:"), "{reason}");
        }
    }

    fn secret_file(dir: &TempDir, mode: u32, text: &str) -> String {
        let path = dir.path().join("token");
        fs::remove_file(&path).ok();
        fs::write(&path, text).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;

            fs::set_permissions(&path, fs::Permissions::from_mode(mode)).unwrap();
        }
        #[cfg(not(unix))]
        let _ = mode;
        path.to_str().unwrap().to_owned()
    }

    #[test]
    fn resolve_should_read_a_file_reference() {
        let dir = TempDir::new().unwrap();

        // Read a file only its owner can access, with and without a newline
        for mode in [0o400, 0o600] {
            let path = secret_file(&dir, mode, &format!("{SECRET}\n"));
            assert_eq!(
                resolve(&format!("file:{path}")).unwrap(),
                SECRET,
                "{mode:o}"
            );
        }
        let path = secret_file(&dir, 0o400, SECRET);
        assert_eq!(resolve(&format!("file:{path}")).unwrap(), SECRET);

        // Trim one trailing newline and no more
        let path = secret_file(&dir, 0o400, &format!("{SECRET}\n\n"));
        assert_eq!(
            resolve(&format!("file:{path}")).unwrap(),
            format!("{SECRET}\n")
        );
    }

    #[test]
    fn resolve_should_refuse_a_file_reference() {
        let dir = TempDir::new().unwrap();

        // Refuse a missing file and a path that is not absolute
        let missing = dir.path().join("absent");
        let missing = format!("file:{}", missing.display());
        assert!(resolve(&missing).unwrap_err().contains("absent"));
        for reference in ["file:", "file:token", "file:./token"] {
            let reason = resolve(reference).unwrap_err();
            assert!(reason.contains("ABSOLUTE"), "{reference}: {reason}");
        }

        // Refuse an empty file
        for text in ["", "\n"] {
            let path = secret_file(&dir, 0o400, text);
            let reason = resolve(&format!("file:{path}")).unwrap_err();
            assert!(reason.contains("is empty"), "{reason}");
        }

        // Refuse a file that group or others can access, without the value
        #[cfg(unix)]
        {
            for mode in [0o440, 0o404, 0o644, 0o660, 0o666] {
                let path = secret_file(&dir, mode, &format!("{SECRET}\n"));
                let reason = resolve(&format!("file:{path}")).unwrap_err();
                assert!(reason.contains("group or others"), "{mode:o}: {reason}");
                assert!(!reason.contains(SECRET), "{reason}");
            }
        }
    }

    #[test]
    fn store_should_refuse_a_file_reference() {
        let reason = store("file:/run/devbox/token", SECRET).unwrap_err();
        assert!(reason.contains("read-only"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
    }

    /// A stand-in `sops` first and alone on the PATH of every program dev starts, which holds the
    /// lock of the stand-ins and puts the PATH back on drop.
    struct Sops {
        _lock: std::sync::MutexGuard<'static, ()>,
        dir: TempDir,
        original: Option<String>,
    }

    impl Sops {
        /// Writes the stand-in that runs the shell script `body`, or none when `body` is `None`.
        fn new(body: Option<&str>) -> Self {
            let lock = stand_in_lock();
            let dir = TempDir::new().unwrap();
            if let Some(body) = body {
                stand_in_as(&dir, "sops", body);
            }
            let original = overlay::get("PATH");
            overlay::set("PATH", dir.path().to_str());
            Self {
                _lock: lock,
                dir,
                original,
            }
        }

        /// Gives the path of the file the stand-in's script writes its arguments to.
        fn args(&self) -> PathBuf {
            self.dir.path().join("args")
        }

        /// Writes a stand-in that records its arguments and prints the secret.
        fn printing() -> Self {
            let sops = Self::new(None);
            let body = format!(
                "echo \"$@\" > {}\necho {SECRET}",
                sops.dir.path().join("args").display()
            );
            stand_in_as(&sops.dir, "sops", &body);
            sops
        }
    }

    impl Drop for Sops {
        fn drop(&mut self) {
            overlay::set("PATH", self.original.as_deref());
        }
    }

    #[test]
    fn resolve_should_read_a_sops_reference() {
        let sops = Sops::printing();
        let file = sops.dir.path().join("secrets.yaml");
        fs::write(&file, "encrypted").unwrap();

        // Read the key from the whole file, in the one call sops needs
        let reference = format!("sops:{}#pomb_lead_token", file.display());
        assert_eq!(resolve(&reference).unwrap(), SECRET);
        let recorded = fs::read_to_string(sops.args()).unwrap();
        assert_eq!(
            recorded.trim(),
            format!("decrypt --extract [\"pomb_lead_token\"] {}", file.display())
        );
    }

    #[test]
    fn resolve_should_refuse_a_sops_reference() {
        // Refuse a reference with an empty part or no key
        for reference in [
            "sops:",
            "sops:#key",
            "sops:/abs/file.yaml#",
            "sops:/abs/file.yaml",
        ] {
            let reason = resolve(reference).unwrap_err();
            assert!(reason.contains("sops:PATH#KEY"), "{reference}: {reason}");
            assert!(
                reason.contains("neither part empty"),
                "{reference}: {reason}"
            );
        }

        // Refuse a path that is neither absolute nor under ~/
        for reference in [
            "sops:file.yaml#key",
            "sops:./file.yaml#key",
            "sops:~other/file.yaml#key",
        ] {
            let reason = resolve(reference).unwrap_err();
            assert!(reason.contains("absolute PATH"), "{reference}: {reason}");
        }

        // Refuse a key that would end the extract path
        for reference in ["sops:/abs/file.yaml#a\"b", "sops:/abs/file.yaml#a\\b"] {
            let reason = resolve(reference).unwrap_err();
            assert!(
                reason.contains("no quote or backslash"),
                "{reference}: {reason}"
            );
        }

        // Accept a path under ~/ and split on the last #
        assert!(matches!(
            sops_parts("~/a/b.yaml#k"),
            Ok(Backend::Sops {
                path: "~/a/b.yaml",
                key: "k"
            })
        ));
        assert!(matches!(
            sops_parts("/a#b/c.yaml#k"),
            Ok(Backend::Sops {
                path: "/a#b/c.yaml",
                key: "k"
            })
        ));
    }

    #[test]
    fn resolve_should_name_a_sops_failure() {
        // Name a missing sops binary
        let sops = Sops::new(None);
        let file = sops.dir.path().join("secrets.yaml");
        fs::write(&file, "encrypted").unwrap();
        let reference = format!("sops:{}#pomb_lead_token", file.display());
        let reason = resolve(&reference).unwrap_err();
        assert!(reason.contains(&reference), "{reason}");
        assert!(reason.contains("sops is not installed"), "{reason}");
        drop(sops);

        // Name a missing file
        let sops = Sops::printing();
        let absent = sops.dir.path().join("absent.yaml");
        let reference = format!("sops:{}#pomb_lead_token", absent.display());
        let reason = resolve(&reference).unwrap_err();
        assert!(reason.contains(&reference), "{reason}");
        assert!(reason.contains("does not exist"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
        drop(sops);

        // Name a missing key, and say the checkout may predate the paste
        let (reference, reason) = failing_sops("echo 'Key not found: pomb_lead_token' >&2\nexit 1");
        assert!(reason.contains(&reference), "{reason}");
        assert!(
            reason.contains("checkout may predate the paste"),
            "{reason}"
        );
        assert!(reason.contains("secrets.yaml"), "{reason}");

        // Name a failed decrypt with sops's own words, even when gpg lacks a secret key
        for words in ["failed to get the data key", "gpg: secret key not found"] {
            let (reference, reason) = failing_sops(&format!("echo '{words}' >&2\nexit 128"));
            assert!(reason.contains(&reference), "{reason}");
            assert!(reason.contains(words), "{reason}");
            assert!(!reason.contains("predate"), "{reason}");
        }

        // Name a failure that said nothing, and an empty or non-UTF-8 value, without the value
        let (reference, reason) = failing_sops("exit 3");
        assert!(reason.contains(&reference), "{reason}");
        assert!(reason.contains("sops failed with"), "{reason}");
        for (body, sentence) in [("echo", "is empty"), ("printf '\\377\\376'", "not UTF-8")] {
            let (reference, reason) = failing_sops(body);
            assert!(reason.contains(&reference), "{body}: {reason}");
            assert!(reason.contains(sentence), "{body}: {reason}");
            assert!(!reason.contains(SECRET), "{body}: {reason}");
        }
    }

    /// Reads a key of a file with a stand-in sops that runs `body`, and gives the reference and why
    /// the read failed.
    fn failing_sops(body: &str) -> (String, String) {
        let sops = Sops::new(Some(body));
        let file = sops.dir.path().join("secrets.yaml");
        fs::write(&file, "encrypted").unwrap();
        let reference = format!("sops:{}#pomb_lead_token", file.display());
        let reason = resolve(&reference).unwrap_err();
        (reference, reason)
    }

    #[test]
    fn store_should_refuse_a_sops_reference() {
        let reason = store("sops:/home/dev/secrets.yaml#token", SECRET).unwrap_err();
        assert!(reason.contains("read-only"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
    }

    #[test]
    fn resolve_should_refuse_an_empty_variable_name() {
        let reason = resolve("env:").unwrap_err();
        assert!(reason.contains("no valid variable"), "{reason}");
    }

    #[test]
    fn resolve_should_refuse_a_variable_name_holding_an_equals_sign() {
        let reason = resolve("env:A=B").unwrap_err();
        assert!(reason.contains("no valid variable"), "{reason}");
    }

    #[test]
    fn backend_should_route_a_pass_reference_to_the_pass_store() {
        assert!(matches!(
            backend("pass:team/token"),
            Ok(Backend::Pass("team/token"))
        ));
    }

    #[test]
    fn store_root_should_prefer_the_variable_over_the_home_folder() {
        let root = store_root(Ok(Some("/srv/store".to_owned())), || {
            Err("unused".to_owned())
        });
        assert_eq!(root.unwrap(), Path::new("/srv/store"));
    }

    #[test]
    fn store_root_should_default_under_the_home_folder() {
        for dir in [None, Some(String::new())] {
            let root = store_root(Ok(dir), || Ok(PathBuf::from("/home/me")));
            assert_eq!(root.unwrap(), Path::new("/home/me/.password-store"));
        }
    }

    #[test]
    fn store_root_should_refuse_a_variable_that_is_not_utf8() {
        let reason = store_root(Err(overlay::OverlayNotUnicode), || {
            Ok(PathBuf::from("/home/me"))
        })
        .unwrap_err();
        assert!(reason.contains("PASSWORD_STORE_DIR"), "{reason}");
    }

    #[test]
    fn store_root_should_name_a_home_folder_it_cannot_find() {
        let reason = store_root(Ok(None), || Err("no home".to_owned())).unwrap_err();
        assert!(reason.contains("no home"), "{reason}");
    }

    #[test]
    fn pass_get_should_name_a_missing_entry() {
        let dir = TempDir::new().unwrap();
        let reason = pass_get("gpg", dir.path(), "team/absent", PassRead::default()).unwrap_err();
        assert_eq!(reason, "the pass: entry team/absent does not exist");
    }

    #[test]
    fn pass_get_and_set_should_refuse_a_name_that_leaves_the_store() {
        let dir = TempDir::new().unwrap();
        fs::write(dir.path().join(PASS_RECIPIENTS_FILE), "someone\n").unwrap();
        for name in ["", "/etc/passwd", "../outside", "a/../../b", "a//b", "a/"] {
            let reason = pass_set(dir.path(), name, SECRET).unwrap_err();
            assert!(reason.contains("relative path"), "{name}: {reason}");
            let reason = pass_get("gpg", dir.path(), name, PassRead::default()).unwrap_err();
            assert!(reason.contains("relative path"), "{name}: {reason}");
        }
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    #[test]
    fn pass_set_should_refuse_a_store_with_no_gpg_id_and_name_its_root() {
        let dir = TempDir::new().unwrap();
        let reason = pass_set(dir.path(), "team/token", SECRET).unwrap_err();
        assert!(
            reason.contains(&dir.path().display().to_string()),
            "{reason}"
        );
        assert!(reason.contains(PASS_RECIPIENTS_FILE), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    #[test]
    fn pass_set_should_refuse_a_gpg_id_with_no_recipient() {
        let dir = TempDir::new().unwrap();
        fs::write(dir.path().join(PASS_RECIPIENTS_FILE), "\n  \n").unwrap();
        let reason = pass_set(dir.path(), "token", SECRET).unwrap_err();
        assert!(reason.contains("lists no recipient"), "{reason}");
        assert!(!dir.path().join("token.gpg").exists());
    }

    /// The email of the key every gpg test starts with.
    const KEY: &str = "dev-test-a@example.invalid";

    /// The email of a second key, for tests that tell two recipients apart.
    const OTHER_KEY: &str = "dev-test-b@example.invalid";

    /// Holds the lock of the tests that run gpg, as they share the overlay they set.
    static GPG_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    /// Gives `/tmp`, whose short path keeps the socket of gpg-agent under its length limit.
    #[cfg(unix)]
    fn short_temp_dir() -> PathBuf {
        PathBuf::from("/tmp")
    }

    /// Gives the temporary folder of this host.
    #[cfg(not(unix))]
    fn short_temp_dir() -> PathBuf {
        std::env::temp_dir()
    }

    /// A throwaway gpg home with one key beside an empty password store, set as the environment of
    /// every gpg that dev starts, and removed with its agent on drop.
    struct Gpg {
        _lock: std::sync::MutexGuard<'static, ()>,
        home: PathBuf,
        store: TempDir,
    }

    impl Gpg {
        /// Makes the home under a short `/tmp` path, as the socket of gpg-agent has a length limit.
        fn new() -> Self {
            let lock = GPG_LOCK
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let home = short_temp_dir().join(format!("dev-gpg-{}", std::process::id()));
            fs::remove_dir_all(&home).ok();
            make_dirs(&home).unwrap();
            let store = TempDir::new().unwrap();
            overlay::set("GNUPGHOME", home.to_str());
            overlay::set("PASSWORD_STORE_DIR", store.path().to_str());
            let gpg = Self {
                _lock: lock,
                home,
                store,
            };
            gpg.new_key(KEY);
            gpg
        }

        /// Runs gpg with `args` and returns its output, failing the test when it exits non-zero.
        fn run(&self, args: &[&str]) -> String {
            let output = gpg().args(args).output().expect("gpg should run");
            let text = format!(
                "{}{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr)
            );
            assert!(output.status.success(), "gpg {args:?}: {text}");
            text
        }

        /// Makes a key for `email` with no passphrase, which this home trusts ultimately.
        fn new_key(&self, email: &str) {
            self.run(&[
                "--batch",
                "--pinentry-mode",
                "loopback",
                "--passphrase",
                "",
                "--quick-gen-key",
                email,
                "default",
                "default",
                "never",
            ]);
        }

        /// Gives the id of the encryption subkey of `email`.
        fn key_id(&self, email: &str) -> String {
            let listing = self.run(&["--batch", "--list-keys", "--with-colons", email]);
            listing
                .lines()
                .find_map(|line| line.strip_prefix("sub:"))
                .and_then(|rest| rest.split(':').nth(3))
                .expect("the key should have a subkey")
                .to_owned()
        }

        /// Gives the ids of the keys that the entry `name` is encrypted to, sorted.
        fn recipients_of(&self, name: &str) -> Vec<String> {
            let entry = self.store.path().join(format!("{name}.gpg"));
            let packets = self.run(&["--batch", "--list-packets", entry.to_str().unwrap()]);
            let mut ids: Vec<String> = packets
                .split_whitespace()
                .collect::<Vec<_>>()
                .windows(2)
                .filter(|pair| pair[0] == "keyid")
                .map(|pair| pair[1].to_owned())
                .collect();
            ids.sort();
            ids
        }

        /// Lists `emails` as the recipients of the folder `folder` of the store.
        fn trust(&self, folder: &str, emails: &[&str]) {
            let folder = self.store.path().join(folder);
            fs::create_dir_all(&folder).unwrap();
            fs::write(folder.join(PASS_RECIPIENTS_FILE), emails.join("\n")).unwrap();
        }

        /// Writes the entry `name` straight with gpg, as pass would.
        fn seal(&self, name: &str, text: impl AsRef<[u8]>) {
            let plain = self.store.path().join("plain.txt");
            fs::write(&plain, text).unwrap();
            let entry = self.store.path().join(format!("{name}.gpg"));
            fs::create_dir_all(entry.parent().unwrap()).unwrap();
            self.run(&[
                "--batch",
                "--yes",
                "--recipient",
                KEY,
                "--output",
                entry.to_str().unwrap(),
                "--encrypt",
                plain.to_str().unwrap(),
            ]);
            fs::remove_file(plain).unwrap();
        }
    }

    impl Gpg {
        /// Stops the agent of this home, which drops every passphrase it cached.
        fn stop_agent(&self) {
            let mut kill = Command::new("gpgconf");
            kill.args(["--kill", "gpg-agent"]);
            overlay::apply(&mut kill);
            kill.status().ok();
        }

        /// Makes a key for `email` that a passphrase locks, and seals the entry `name` to it with
        /// the agent stopped afterwards, so the passphrase is in no cache.
        fn seal_locked(&self, name: &str, email: &str) {
            self.run(&[
                "--batch",
                "--pinentry-mode",
                "loopback",
                "--passphrase",
                "locked-passphrase",
                "--quick-gen-key",
                email,
                "default",
                "default",
                "never",
            ]);
            let plain = self.store.path().join("plain.txt");
            fs::write(&plain, SECRET).unwrap();
            let entry = self.store.path().join(format!("{name}.gpg"));
            self.run(&[
                "--batch",
                "--yes",
                "--recipient",
                email,
                "--output",
                entry.to_str().unwrap(),
                "--encrypt",
                plain.to_str().unwrap(),
            ]);
            fs::remove_file(plain).unwrap();
            self.stop_agent();
        }
    }

    impl Drop for Gpg {
        fn drop(&mut self) {
            self.stop_agent();
            fs::remove_dir_all(&self.home).ok();
            overlay::set("GNUPGHOME", None);
            overlay::set("PASSWORD_STORE_DIR", None);
        }
    }

    /// Makes a store holding the empty entry `token`, for a stand-in program that never reads it.
    fn store_with_token() -> TempDir {
        let store = TempDir::new().unwrap();
        fs::write(store.path().join("token.gpg"), "").unwrap();
        store
    }

    /// Writes an executable stand-in for gpg that runs the shell script `body`.
    fn stand_in(dir: &TempDir, body: &str) -> String {
        stand_in_as(dir, "fake-gpg", body)
    }

    /// Writes an executable stand-in named `name` that runs the shell script `body`.
    fn stand_in_as(dir: &TempDir, name: &str, body: &str) -> String {
        let script = dir.path().join(name);
        fs::write(&script, format!("#!/bin/sh\n{body}\n")).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;

            fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
        }
        script.to_str().unwrap().to_owned()
    }

    /// Holds the lock that keeps a process from forking while a stand-in script is open for write.
    fn stand_in_lock() -> std::sync::MutexGuard<'static, ()> {
        GPG_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Seconds a bounded read that stops at once may take, far above what it needs.
    const AT_ONCE_LIMIT_SECS: u64 = 30;

    #[test]
    fn pass_get_should_pass_the_pinentry_error_mode_when_prompting_is_off() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let args = scripts.path().join("args");
        let program = stand_in(
            &scripts,
            &format!("echo \"$@\" > {}\necho {SECRET}", args.display()),
        );
        let read = PassRead {
            prompt: false,
            timeout: None,
        };
        assert_eq!(
            pass_get(&program, store.path(), "token", read).unwrap(),
            SECRET
        );
        let recorded = fs::read_to_string(args).unwrap();
        assert!(recorded.contains("--pinentry-mode error"), "{recorded}");
        assert!(recorded.contains("--batch"), "{recorded}");
    }

    #[test]
    fn pass_get_should_leave_the_pinentry_mode_alone_by_default() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let args = scripts.path().join("args");
        let program = stand_in(
            &scripts,
            &format!("echo \"$@\" > {}\necho {SECRET}", args.display()),
        );
        pass_get(&program, store.path(), "token", PassRead::default()).unwrap();
        let recorded = fs::read_to_string(args).unwrap();
        assert!(!recorded.contains("--pinentry-mode"), "{recorded}");
    }

    #[test]
    fn pass_get_should_kill_a_gpg_that_outlives_the_timeout_and_name_it() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let program = stand_in(&scripts, "exec sleep 60");
        let read = PassRead {
            prompt: true,
            timeout: Some(Duration::from_secs(1)),
        };
        let started = Instant::now();
        let reason = pass_get(&program, store.path(), "token", read).unwrap_err();
        assert_eq!(reason, "gpg did not finish within 1 seconds");
        assert!(started.elapsed() < Duration::from_secs(AT_ONCE_LIMIT_SECS));
    }

    #[test]
    fn pass_get_should_read_the_output_of_a_gpg_that_finishes_within_the_timeout() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let program = stand_in(
            &scripts,
            concat!(
                "head -c 500000 /dev/zero | tr '\\0' 'a'\n",
                "echo\n",
                "head -c 500000 /dev/zero | tr '\\0' 'b' >&2",
            ),
        );
        let read = PassRead {
            prompt: true,
            timeout: Some(Duration::from_secs(60)),
        };
        let first = pass_get(&program, store.path(), "token", read).unwrap();
        assert_eq!(first.len(), 500_000);
    }

    #[test]
    fn pass_get_should_not_panic_for_a_timeout_past_the_clock() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let program = stand_in(&scripts, &format!("echo {SECRET}"));
        let read = PassRead {
            prompt: true,
            timeout: limit_for(Some(1e19)).unwrap(),
        };
        assert_eq!(
            pass_get(&program, store.path(), "token", read).unwrap(),
            SECRET
        );
    }

    #[test]
    fn pass_get_should_return_the_stderr_of_a_gpg_that_fails_within_the_timeout() {
        let _lock = stand_in_lock();
        let (store, scripts) = (store_with_token(), TempDir::new().unwrap());
        let program = stand_in(&scripts, "echo 'gpg: no passphrase' >&2\nexit 2");
        let read = PassRead {
            prompt: false,
            timeout: Some(Duration::from_secs(60)),
        };
        let reason = pass_get(&program, store.path(), "token", read).unwrap_err();
        assert_eq!(reason, "gpg: no passphrase");
    }

    #[test]
    fn limit_for_should_accept_no_timeout_and_zero_or_more_seconds() {
        assert_eq!(limit_for(None).unwrap(), None);
        assert_eq!(limit_for(Some(0.0)).unwrap(), Some(Duration::ZERO));
        assert_eq!(
            limit_for(Some(2.5)).unwrap(),
            Some(Duration::from_millis(2500))
        );
    }

    #[test]
    fn limit_for_should_refuse_a_negative_or_invalid_timeout() {
        for seconds in [-1.0, f64::NAN, f64::INFINITY, f64::NEG_INFINITY, 1e300] {
            let error = limit_for(Some(seconds)).unwrap_err().to_string();
            assert!(error.contains("bad argument #2 to 'get'"), "{error}");
            assert!(error.contains("0 or more"), "{error}");
        }
    }

    #[test]
    fn read_for_should_default_to_prompting_with_no_bound() {
        for opts in [
            None,
            Some(GetOptions {
                prompt: None,
                timeout: None,
            }),
        ] {
            let read = read_for(opts).unwrap();
            assert!(read.prompt);
            assert_eq!(read.timeout, None);
        }
    }

    #[test]
    fn read_for_should_carry_both_options() {
        let read = read_for(Some(GetOptions {
            prompt: Some(false),
            timeout: Some(2.5),
        }))
        .unwrap();
        assert!(!read.prompt);
        assert_eq!(read.timeout, Some(Duration::from_millis(2500)));
    }

    #[test]
    fn read_for_should_refuse_a_bad_timeout() {
        let opts = GetOptions {
            prompt: None,
            timeout: Some(-1.0),
        };
        let error = read_for(Some(opts)).unwrap_err().to_string();
        assert!(
            error.contains("timeout must be a number of seconds"),
            "{error}"
        );
    }

    #[test]
    fn resolve_with_should_ignore_the_options_for_every_backend_but_pass() {
        overlay::set("DEV_SECRET_TEST_OPTIONS", Some(SECRET));
        let read = PassRead {
            prompt: false,
            timeout: Some(Duration::ZERO),
        };
        let from_env = resolve_with("env:DEV_SECRET_TEST_OPTIONS", read);
        overlay::set("DEV_SECRET_TEST_OPTIONS", None);
        assert_eq!(from_env.unwrap(), SECRET);
        let reason = resolve_with("age:../outside", read).unwrap_err();
        assert!(reason.contains("relative path"), "{reason}");
        let reason = resolve_with("vault:x", read).unwrap_err();
        assert!(reason.contains("pass:"), "{reason}");
    }

    #[test]
    fn resolve_should_return_gpgs_stderr_at_once_for_a_locked_key_when_prompting_is_off() {
        let gpg = Gpg::new();
        gpg.seal_locked("locked", "dev-test-locked@example.invalid");
        let read = PassRead {
            prompt: false,
            timeout: Some(Duration::from_secs(60)),
        };
        let started = Instant::now();
        let reason = resolve_with("pass:locked", read).unwrap_err();
        assert!(reason.starts_with("gpg:"), "{reason}");
        assert!(reason.contains("decryption failed"), "{reason}");
        assert!(started.elapsed() < Duration::from_secs(AT_ONCE_LIMIT_SECS));
    }

    #[test]
    fn resolve_should_return_the_first_line_of_a_pass_entry() {
        let gpg = Gpg::new();
        gpg.seal("team/token", format!("{SECRET}\nusername: me\n"));
        assert_eq!(resolve("pass:team/token").unwrap(), SECRET);
    }

    #[test]
    fn resolve_should_read_the_store_the_variable_names() {
        let gpg = Gpg::new();
        gpg.seal("token", SECRET);
        let elsewhere = TempDir::new().unwrap();
        overlay::set("PASSWORD_STORE_DIR", elsewhere.path().to_str());
        let reason = resolve("pass:token").unwrap_err();
        assert!(reason.contains("does not exist"), "{reason}");
    }

    #[test]
    fn store_should_round_trip_a_value_through_resolve_with_one_file_left() {
        let gpg = Gpg::new();
        gpg.trust("", &[KEY]);
        assert!(store("pass:team/db/password", SECRET).unwrap());
        assert_eq!(resolve("pass:team/db/password").unwrap(), SECRET);
        let sealed = fs::read(gpg.store.path().join("team/db/password.gpg")).unwrap();
        assert!(!String::from_utf8_lossy(&sealed).contains(SECRET));
        let names: Vec<_> = fs::read_dir(gpg.store.path().join("team/db"))
            .unwrap()
            .map(|item| item.unwrap().file_name())
            .collect();
        assert_eq!(names, ["password.gpg"]);
    }

    #[test]
    fn store_should_replace_an_existing_value() {
        let gpg = Gpg::new();
        gpg.trust("", &[KEY]);
        store("pass:token", "first").unwrap();
        store("pass:token", SECRET).unwrap();
        assert_eq!(resolve("pass:token").unwrap(), SECRET);
    }

    #[test]
    fn store_should_encrypt_to_every_recipient_of_the_nearest_gpg_id() {
        let gpg = Gpg::new();
        gpg.new_key(OTHER_KEY);
        gpg.trust("", &[KEY]);
        gpg.trust("team", &[OTHER_KEY, KEY]);
        gpg.trust("team/solo", &[OTHER_KEY]);
        store("pass:team/solo/deep/token", SECRET).unwrap();
        store("pass:team/token", SECRET).unwrap();
        store("pass:top", SECRET).unwrap();
        let (first, other) = (gpg.key_id(KEY), gpg.key_id(OTHER_KEY));
        let mut both = vec![first.clone(), other.clone()];
        both.sort();
        assert_eq!(gpg.recipients_of("team/solo/deep/token"), [other]);
        assert_eq!(gpg.recipients_of("team/token"), both);
        assert_eq!(gpg.recipients_of("top"), [first]);
    }

    #[test]
    fn store_should_return_gpgs_stderr_for_a_recipient_it_has_no_key_for() {
        let gpg = Gpg::new();
        gpg.trust("", &["nobody@example.invalid"]);
        let reason = store("pass:team/token", SECRET).unwrap_err();
        assert!(reason.contains("nobody@example.invalid"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
        let left: Vec<_> = fs::read_dir(gpg.store.path().join("team"))
            .unwrap()
            .collect();
        assert!(left.is_empty(), "{left:?}");
    }

    #[test]
    fn resolve_should_refuse_an_entry_that_is_not_utf8() {
        let gpg = Gpg::new();
        gpg.seal("binary", [0xff, 0xfe, 0xfd]);
        let reason = resolve("pass:binary").unwrap_err();
        assert_eq!(
            reason,
            "the pass: entry binary holds a value that is not UTF-8"
        );
    }

    #[test]
    fn gpg_failure_should_name_the_exit_status_when_gpg_said_nothing() {
        let fixture = Gpg::new();
        let output = gpg()
            .args(["--batch", "--decrypt", "/nonexistent/entry.gpg"])
            .output()
            .unwrap();
        assert!(!output.status.success());
        let reason = gpg_failure(output.status, b"  \n");
        assert!(reason.starts_with("gpg failed with"), "{reason}");
        drop(fixture);
    }

    #[test]
    fn gpg_start_reason_should_say_gpg_could_not_run() {
        let error = io::Error::from(io::ErrorKind::NotFound);
        let reason = gpg_start_reason(&error);
        assert!(reason.starts_with("cannot run gpg: "), "{reason}");
    }

    #[test]
    fn pass_set_should_ignore_a_gpg_id_above_the_store_root() {
        let dir = TempDir::new().unwrap();
        fs::write(dir.path().join(PASS_RECIPIENTS_FILE), "someone\n").unwrap();
        let root = dir.path().join("store");
        fs::create_dir(&root).unwrap();
        let reason = pass_set(&root, "token", SECRET).unwrap_err();
        assert!(reason.contains(&root.display().to_string()), "{reason}");
        assert!(!root.join("token.gpg").exists());
    }

    #[test]
    fn resolve_should_return_gpgs_stderr_for_an_entry_it_cannot_decrypt() {
        let gpg = Gpg::new();
        fs::write(gpg.store.path().join("broken.gpg"), "not an openpgp file").unwrap();
        let reason = resolve("pass:broken").unwrap_err();
        assert!(reason.starts_with("gpg:"), "{reason}");
        assert_eq!(reason, reason.trim());
    }

    #[test]
    fn backend_should_split_a_keychain_reference_on_its_first_slash() {
        assert!(matches!(
            backend("keychain:dev/token/pomb"),
            Ok(Backend::Keychain {
                service: "dev",
                account: "token/pomb"
            })
        ));
    }

    #[test]
    fn resolve_should_refuse_a_keychain_reference_with_an_empty_part() {
        for reference in [
            "keychain:",
            "keychain:svc",
            "keychain:/acct",
            "keychain:svc/",
        ] {
            let reason = resolve(reference).unwrap_err();
            assert!(reason.contains("keychain:SERVICE/ACCOUNT"), "{reason}");
            let reason = store(reference, SECRET).unwrap_err();
            assert!(reason.contains("keychain:SERVICE/ACCOUNT"), "{reason}");
        }
    }

    fn mock_store() -> std::sync::Arc<keyring_core::CredentialStore> {
        keyring_core::mock::Store::new().unwrap()
    }

    #[test]
    fn keychain_set_should_round_trip_a_value_through_keychain_get() {
        let store = mock_store();
        assert!(keychain_set(Ok(store.clone()), "dev", "token", SECRET).unwrap());
        assert_eq!(keychain_get(Ok(store), "dev", "token").unwrap(), SECRET);
    }

    #[test]
    fn keychain_get_should_keep_the_service_and_account_apart() {
        let store = mock_store();
        keychain_set(Ok(store.clone()), "svc", "acct", SECRET).unwrap();
        let reason = keychain_get(Ok(store), "acct", "svc").unwrap_err();
        assert!(reason.contains("keychain:acct/svc"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
    }

    #[test]
    fn keychain_get_should_name_the_reference_of_an_entry_the_store_lacks() {
        let reason = keychain_get(Ok(mock_store()), "svc", "acct").unwrap_err();
        assert!(reason.contains("keychain:svc/acct"), "{reason}");
        assert!(reason.contains("does not exist"), "{reason}");
    }

    #[test]
    fn keychain_get_should_name_the_store_when_it_cannot_be_opened() {
        let failure = keyring_core::Error::PlatformFailure("org.freedesktop.DBus.Error".into());
        let reason = keychain_get(Err(failure), "svc", "acct").unwrap_err();
        assert!(reason.contains(STORE_NAME), "{reason}");
        assert!(reason.contains("keychain:svc/acct"), "{reason}");
        assert!(!reason.contains("org.freedesktop"), "{reason}");
    }

    #[test]
    fn keychain_set_should_not_hold_the_value_in_its_reason() {
        let failure = keyring_core::Error::NoStorageAccess(SECRET.into());
        let reason = keychain_set(Err(failure), "svc", "acct", SECRET).unwrap_err();
        assert!(!reason.contains(SECRET), "{reason}");
    }

    #[test]
    fn keychain_reason_should_name_the_reference_of_a_missing_entry() {
        let reason = keychain_reason(&keyring_core::Error::NoEntry, "keychain:svc/acct");
        assert!(reason.contains("keychain:svc/acct"), "{reason}");
        assert!(reason.contains("does not exist"), "{reason}");
    }

    #[test]
    fn keychain_reason_should_name_the_store_when_it_is_unreachable() {
        let failure = keyring_core::Error::PlatformFailure("org.freedesktop.DBus.Error".into());
        let reason = keychain_reason(&failure, "keychain:svc/acct");
        assert!(reason.contains(STORE_NAME), "{reason}");
        assert!(!reason.contains("org.freedesktop"), "{reason}");
    }

    #[test]
    fn keychain_reason_should_never_hold_the_secret_value() {
        let errors = [
            keyring_core::Error::BadEncoding(SECRET.as_bytes().to_vec()),
            keyring_core::Error::PlatformFailure(SECRET.into()),
            keyring_core::Error::NoStorageAccess(SECRET.into()),
            keyring_core::Error::Invalid("password".to_owned(), SECRET.to_owned()),
            keyring_core::Error::TooLong("service".to_owned(), 8),
            keyring_core::Error::Ambiguous(Vec::new()),
            keyring_core::Error::NotSupportedByStore(SECRET.to_owned()),
        ];
        for error in errors {
            let reason = keychain_reason(&error, "keychain:svc/acct");
            assert!(!reason.contains(SECRET), "{reason}");
        }
    }

    #[test]
    fn store_should_refuse_on_env() {
        let reason = store("env:DEV_SECRET_TEST_SET", SECRET).unwrap_err();
        assert!(reason.contains("cannot store"), "{reason}");
    }

    #[test]
    fn set_should_round_trip_a_value_through_get() {
        let dir = TempDir::new().unwrap();
        assert!(age_set(dir.path(), "team/db/password", SECRET).unwrap());
        assert_eq!(age_get(dir.path(), "team/db/password").unwrap(), SECRET);
        assert!(dir.path().join("store/team/db/password.age").is_file());
    }

    #[test]
    fn set_should_replace_an_existing_value() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", "first").unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        assert_eq!(age_get(dir.path(), "token").unwrap(), SECRET);
    }

    #[test]
    fn set_should_leave_only_the_entry_file_in_its_folder() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "team/v1.2", "first").unwrap();
        age_set(dir.path(), "team/v1.2", SECRET).unwrap();
        let names: Vec<_> = fs::read_dir(dir.path().join("store/team"))
            .unwrap()
            .map(|item| item.unwrap().file_name())
            .collect();
        assert_eq!(names, ["v1.2.age"]);
        assert_eq!(age_get(dir.path(), "team/v1.2").unwrap(), SECRET);
    }

    #[cfg(unix)]
    #[test]
    fn set_should_create_the_identity_and_folders_private() {
        use std::os::unix::fs::PermissionsExt as _;

        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "team/token", SECRET).unwrap();
        let mode = |path: &str| {
            fs::metadata(dir.path().join(path))
                .unwrap()
                .permissions()
                .mode()
                & 0o777
        };
        assert_eq!(mode("identities"), 0o600);
        assert_eq!(mode("store"), 0o700);
        assert_eq!(mode("store/team"), 0o700);
    }

    #[test]
    fn set_should_keep_the_identity_of_the_first_call() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "one", "1").unwrap();
        let first = fs::read_to_string(dir.path().join("identities")).unwrap();
        age_set(dir.path(), "two", "2").unwrap();
        assert_eq!(
            fs::read_to_string(dir.path().join("identities")).unwrap(),
            first
        );
        assert_eq!(age_get(dir.path(), "one").unwrap(), "1");
    }

    #[test]
    fn get_should_name_a_missing_entry() {
        let dir = TempDir::new().unwrap();
        let reason = age_get(dir.path(), "team/absent").unwrap_err();
        assert!(reason.contains("team/absent"), "{reason}");
    }

    #[test]
    fn get_and_set_should_refuse_a_name_that_leaves_the_store() {
        let dir = TempDir::new().unwrap();
        for name in ["", "/etc/passwd", "../outside", "a/../../b", "a//b", "a/"] {
            let reason = age_set(dir.path(), name, SECRET).unwrap_err();
            assert!(reason.contains("relative path"), "{name}: {reason}");
            let reason = age_get(dir.path(), name).unwrap_err();
            assert!(reason.contains("relative path"), "{name}: {reason}");
        }
        assert!(!dir.path().join("identities").exists());
    }

    #[cfg(unix)]
    #[test]
    fn get_and_set_should_refuse_an_identity_that_others_can_read() {
        use std::os::unix::fs::PermissionsExt as _;

        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        let identities = dir.path().join("identities");
        for mode in [0o640, 0o604] {
            fs::set_permissions(&identities, fs::Permissions::from_mode(mode)).unwrap();
            for reason in [
                age_get(dir.path(), "token").unwrap_err(),
                age_set(dir.path(), "token", SECRET).unwrap_err(),
            ] {
                assert!(reason.contains(&format!("mode {mode:04o}")), "{reason}");
            }
        }
    }

    #[test]
    fn get_should_refuse_an_entry_the_identity_cannot_open() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        let identities = dir.path().join("identities");
        fs::remove_file(&identities).unwrap();
        age_set(dir.path(), "other", "x").unwrap();
        let reason = age_get(dir.path(), "token").unwrap_err();
        assert!(reason.contains("cannot decrypt"), "{reason}");
    }

    #[test]
    fn get_should_name_a_missing_identity_file() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        fs::remove_file(dir.path().join("identities")).unwrap();
        let reason = age_get(dir.path(), "token").unwrap_err();
        assert!(reason.contains("identities"), "{reason}");
    }

    /// Writes a `.age-recipients` file in `folder` of the store and returns its identity.
    fn recipient_in(dir: &TempDir, folder: &str) -> x25519::Identity {
        let identity = x25519::Identity::generate();
        let folder = dir.path().join("store").join(folder);
        fs::create_dir_all(&folder).unwrap();
        fs::write(
            folder.join(RECIPIENTS_FILE),
            format!("# a comment\n\n{}\n", identity.to_public()),
        )
        .unwrap();
        identity
    }

    /// Opens the entry `name` of the store with `identity`.
    fn open_with(dir: &TempDir, identity: &x25519::Identity, name: &str) -> Option<String> {
        let sealed = fs::read(dir.path().join(format!("store/{name}.age"))).unwrap();
        let plain = age::decrypt(identity, &sealed).ok()?;
        Some(String::from_utf8(plain).unwrap())
    }

    #[test]
    fn set_should_encrypt_to_the_nearest_recipients_file() {
        let dir = TempDir::new().unwrap();
        let outer = recipient_in(&dir, "");
        let inner = recipient_in(&dir, "team");
        age_set(dir.path(), "team/deep/token", SECRET).unwrap();
        age_set(dir.path(), "top", SECRET).unwrap();
        assert_eq!(
            open_with(&dir, &inner, "team/deep/token").as_deref(),
            Some(SECRET)
        );
        assert_eq!(open_with(&dir, &outer, "team/deep/token"), None);
        assert_eq!(open_with(&dir, &outer, "top").as_deref(), Some(SECRET));
        assert_eq!(open_with(&dir, &inner, "top"), None);
    }

    #[test]
    fn set_should_encrypt_to_the_identity_when_no_recipients_file_exists() {
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        let identity = read_identity(&dir.path().join("identities"))
            .unwrap()
            .unwrap();
        assert_eq!(open_with(&dir, &identity, "token").as_deref(), Some(SECRET));
    }

    #[test]
    fn set_should_refuse_a_recipients_file_with_a_bad_line() {
        let dir = TempDir::new().unwrap();
        let store = dir.path().join("store");
        fs::create_dir_all(&store).unwrap();
        fs::write(store.join(RECIPIENTS_FILE), format!("{SECRET}\n")).unwrap();
        let reason = age_set(dir.path(), "token", SECRET).unwrap_err();
        assert!(reason.contains("line 1"), "{reason}");
        assert!(!reason.contains(SECRET), "{reason}");
        assert!(!store.join("token.age").exists());
    }

    #[test]
    fn set_should_refuse_a_recipients_file_with_no_recipient() {
        let dir = TempDir::new().unwrap();
        let store = dir.path().join("store");
        fs::create_dir_all(&store).unwrap();
        fs::write(store.join(RECIPIENTS_FILE), "# nobody\n").unwrap();
        let reason = age_set(dir.path(), "token", SECRET).unwrap_err();
        assert!(reason.contains("no recipient"), "{reason}");
    }

    #[test]
    fn reasons_should_not_hold_the_secret_value() {
        // Set a variable holding the secret, so a leaky reason could echo it
        overlay::set("DEV_SECRET_TEST_LEAK", Some(SECRET));

        // Build an age store whose failures can carry the secret as a value
        let dir = TempDir::new().unwrap();
        age_set(dir.path(), "token", SECRET).unwrap();
        fs::write(dir.path().join("store/.age-recipients"), SECRET).unwrap();
        let mut age_reasons = vec![
            age_set(dir.path(), "other", SECRET).unwrap_err(),
            age_set(dir.path(), "../x", SECRET).unwrap_err(),
            age_get(dir.path(), "../x").unwrap_err(),
            age_get(dir.path(), "absent").unwrap_err(),
        ];
        fs::write(dir.path().join("identities"), format!("{SECRET}\n")).unwrap();
        age_reasons.push(age_get(dir.path(), "token").unwrap_err());
        age_reasons.push(age_set(dir.path(), "token", SECRET).unwrap_err());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;

            let identities = dir.path().join("identities");
            fs::set_permissions(&identities, fs::Permissions::from_mode(0o644)).unwrap();
            age_reasons.push(age_get(dir.path(), "token").unwrap_err());
            age_reasons.push(age_set(dir.path(), "token", SECRET).unwrap_err());
        }

        // Collect the reason of every refusal, with the secret as reference or value
        let reasons = [
            resolve("env:DEV_SECRET_TEST_LEAK=x").unwrap_err(),
            resolve("env:").unwrap_err(),
            resolve(&format!("{SECRET}:x")).unwrap_err(),
            resolve(SECRET).unwrap_err(),
            store("env:DEV_SECRET_TEST_LEAK", SECRET).unwrap_err(),
            store(&format!("{SECRET}:x"), SECRET).unwrap_err(),
        ];

        // Check that no reason holds the secret
        for reason in reasons.into_iter().chain(age_reasons) {
            assert!(!reason.contains(SECRET), "{reason}");
        }
    }
}
