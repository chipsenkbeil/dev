use mlua::{Lua, Table};

use crate::{native_fn, overlay};

/// Name of this module under `dev`.
pub const NAME: &str = "secret";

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
        "pass" | "keychain" | "age" => Err(format!("the {prefix}: backend is not available yet")),
        _ => Err(unknown_prefix()),
    }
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

/// Resolves `reference` to its secret.
fn resolve(reference: &str) -> Result<String, String> {
    match backend(reference)? {
        Backend::Env(name) => env_get(name),
    }
}

/// Checks that `reference` can be written to, which no backend allows yet.
fn store(reference: &str, _value: &str) -> Result<bool, String> {
    match backend(reference)? {
        Backend::Env(_) => Err("the env: backend cannot store a secret".to_owned()),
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
    fn resolve_should_report_the_other_stores_as_unavailable() {
        for prefix in ["pass", "keychain", "age"] {
            let reason = resolve(&format!("{prefix}:x")).unwrap_err();
            assert!(
                reason.contains(&format!("the {prefix}: backend is not available yet")),
                "{reason}"
            );
        }
    }

    #[test]
    fn store_should_refuse_on_env() {
        let reason = store("env:DEV_SECRET_TEST_SET", SECRET).unwrap_err();
        assert!(reason.contains("cannot store"), "{reason}");
    }

    #[test]
    fn reasons_should_not_hold_the_secret_value() {
        // Set a variable holding the secret, so a leaky reason could echo it
        overlay::set("DEV_SECRET_TEST_LEAK", Some(SECRET));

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
        for reason in reasons {
            assert!(!reason.contains(SECRET), "{reason}");
        }
    }
}
