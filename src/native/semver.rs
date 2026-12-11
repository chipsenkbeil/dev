use std::cmp::Ordering;

use mlua::{Lua, Table};
use semver::{Version, VersionReq};

use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "semver";

native_struct! {
    /// A parsed version.
    pub struct Parsed {
        /// The major number.
        pub major: u64,
        /// The minor number.
        pub minor: u64,
        /// The patch number.
        pub patch: u64,
        /// The pre-release text after the `-`, or nil.
        pub pre: Option<String>,
        /// The build metadata after the `+`, or nil.
        pub build: Option<String>,
    }
}

/// Creates the `dev.semver` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    parse::register(lua, NAME, &table)?;
    compare::register(lua, NAME, &table)?;
    satisfies::register(lua, NAME, &table)?;
    Ok(table)
}

/// Reads `text` as a version, or words why it is none.
fn version_of(text: &str) -> Result<Version, String> {
    Version::parse(text).map_err(|error| format!("invalid version \"{text}\": {error}"))
}

/// Returns the non-empty `text` as `Some`, and nothing for the empty text of an absent part.
fn present(text: &str) -> Option<String> {
    (!text.is_empty()).then(|| text.to_owned())
}

/// Orders two versions by the semver rules, which leave the build metadata out.
fn order_of(left: &Version, right: &Version) -> i32 {
    match left.cmp_precedence(right) {
        Ordering::Less => -1,
        Ordering::Equal => 0,
        Ordering::Greater => 1,
    }
}

/// Tells whether `version` meets `range`, or words why either is invalid.
fn satisfied(version: &str, range: &str) -> Result<bool, String> {
    let version = version_of(version)?;
    let range =
        VersionReq::parse(range).map_err(|error| format!("invalid range \"{range}\": {error}"))?;
    Ok(range.matches(&version))
}

native_fn! {
    /// Reads a version into its parts, or returns nil and the reason.
    pub fn parse(_lua: &Lua, text: String) -> mlua::Result<Result<Parsed, String>> {
        Ok(version_of(&text).map(|version| Parsed {
            major: version.major,
            minor: version.minor,
            patch: version.patch,
            pre: present(version.pre.as_str()),
            build: present(version.build.as_str()),
        }))
    }
}

native_fn! {
    /// Orders two versions as -1, 0 or 1, or returns nil and the reason.
    pub fn compare(_lua: &Lua, left: String, right: String) -> mlua::Result<Result<i32, String>> {
        Ok(version_of(&left)
            .and_then(|left| version_of(&right).map(|right| order_of(&left, &right))))
    }
}

native_fn! {
    /// Tells whether a version meets a range such as `^1.2`, or returns nil and the reason.
    pub fn satisfies(
        _lua: &Lua,
        version: String,
        range: String,
    ) -> mlua::Result<Result<bool, String>> {
        Ok(satisfied(&version, &range))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Orders two version texts that must both parse.
    fn order(left: &str, right: &str) -> i32 {
        order_of(&version_of(left).unwrap(), &version_of(right).unwrap())
    }

    #[test]
    fn order_of_should_compare_numbers_as_numbers() {
        assert_eq!(order("0.9.0", "0.10.0"), -1);
        assert_eq!(order("0.10.0", "0.9.9"), 1);
        assert_eq!(order("1.2.3", "1.2.3"), 0);
    }

    #[test]
    fn order_of_should_put_a_pre_release_before_its_release() {
        assert_eq!(order("1.0.0-rc.1", "1.0.0"), -1);
        assert_eq!(order("0.10.0", "1.0.0-rc.1"), -1);
        assert_eq!(order("1.0.0-rc.1", "1.0.0-rc.2"), -1);
        assert_eq!(order("1.0.0-alpha", "1.0.0-alpha.1"), -1);
    }

    #[test]
    fn order_of_should_ignore_build_metadata() {
        assert_eq!(order("1.0.0+a", "1.0.0+b"), 0);
    }

    #[test]
    fn version_of_should_name_the_text_it_refuses() {
        let reason = version_of("1.2").unwrap_err();
        assert!(reason.starts_with("invalid version \"1.2\": "), "{reason}");
    }

    #[test]
    fn satisfied_should_apply_caret_and_tilde_ranges() {
        assert_eq!(satisfied("1.4.0", "^1.2"), Ok(true));
        assert_eq!(satisfied("2.0.0", "^1.2"), Ok(false));
        assert_eq!(satisfied("1.2.9", "~1.2.3"), Ok(true));
        assert_eq!(satisfied("1.3.0", "~1.2.3"), Ok(false));
        assert_eq!(satisfied("1.5.0", ">=1.2, <1.5"), Ok(false));
    }

    #[test]
    fn satisfied_should_keep_a_pre_release_out_of_a_plain_range() {
        assert_eq!(satisfied("1.3.0-rc.1", "^1.2"), Ok(false));
        assert_eq!(satisfied("1.3.0-rc.1", ">=1.3.0-rc.0"), Ok(true));
    }

    #[test]
    fn satisfied_should_name_the_range_it_refuses() {
        let reason = satisfied("1.0.0", "not a range").unwrap_err();
        assert!(
            reason.starts_with("invalid range \"not a range\": "),
            "{reason}"
        );
    }
}
