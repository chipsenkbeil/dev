#![expect(
    deprecated,
    reason = "age marks x25519 deprecated for post-quantum keys, but the store keeps plain x25519 identities so the age tool and passage read it"
)]

use std::fmt::Display;
use std::fs::{self, DirBuilder, Metadata, OpenOptions};
use std::io::{self, Write as _};
use std::path::{Component, Path, PathBuf};

use age::x25519;
use mlua::{Lua, Table};

use crate::native::dirs;
use crate::{native_fn, overlay};

/// Name of this module under `dev`.
pub const NAME: &str = "secret";

/// The file in a store folder that lists the recipients of the entries below it.
const RECIPIENTS_FILE: &str = ".age-recipients";

/// The suffix of an entry file.
const ENTRY_SUFFIX: &str = ".age";

/// The prefixes a reference may start with, one per store.
const PREFIXES: [&str; 4] = ["pass", "keychain", "age", "env"];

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
    /// An entry in the age store, named by the rest of the reference.
    Age(&'a str),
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
        "age" => Ok(Backend::Age(rest)),
        "keychain" => keychain_parts(rest),
        "pass" => Err("the pass: backend is not available yet".to_owned()),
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
    let plain = !name.is_empty()
        && name.split('/').all(|part| !part.is_empty())
        && Path::new(name)
            .components()
            .all(|part| matches!(part, Component::Normal(_)));
    if !plain {
        return Err("the age: name must be a relative path with no empty or .. segment".to_owned());
    }
    Ok(root.join("store").join(format!("{name}{ENTRY_SUFFIX}")))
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

/// Resolves `reference` to its secret.
fn resolve(reference: &str) -> Result<String, String> {
    match backend(reference)? {
        Backend::Env(name) => env_get(name),
        Backend::Age(name) => age_get(&age_root()?, name),
        Backend::Keychain { service, account } => keychain_get(native_store(), service, account),
    }
}

/// Stores `value` under `reference`, which the age: and keychain: backends allow.
fn store(reference: &str, value: &str) -> Result<bool, String> {
    match backend(reference)? {
        Backend::Env(_) => Err("the env: backend cannot store a secret".to_owned()),
        Backend::Age(name) => age_set(&age_root()?, name, value),
        Backend::Keychain { service, account } => {
            keychain_set(native_store(), service, account, value)
        }
    }
}

native_fn! {
    /// Returns the secret a prefixed reference names, or `nil` and the reason.
    pub fn get(_lua: &Lua, reference: String) -> mlua::Result<Result<String, String>> {
        Ok(resolve(&reference))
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
    fn resolve_should_name_the_four_prefixes_for_an_unknown_one() {
        for reference in ["vault:x", "plain"] {
            let reason = resolve(reference).unwrap_err();
            for prefix in PREFIXES {
                assert!(reason.contains(&format!("{prefix}:")), "{reason}");
            }
        }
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
    fn resolve_should_report_the_pass_store_as_unavailable() {
        let reason = resolve("pass:x").unwrap_err();
        assert!(
            reason.contains("the pass: backend is not available yet"),
            "{reason}"
        );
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
