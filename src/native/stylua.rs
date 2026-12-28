use std::result::Result as StdResult;

use mlua::{IntoLuaMulti, Lua, MultiValue, Nil, Table};
use stylua_lib::{Config, OutputVerification};

use crate::{luau, native_fn};

/// Name of this module under `dev`.
pub const NAME: &str = "stylua";

/// Reason of a config text that StyLua refuses.
const REASON_CONFIG: &str = "config";

/// Reason of a source text that does not parse.
const REASON_SYNTAX: &str = "syntax";

/// The reasons of `dev.stylua.Reason`, as `(constant, reason)` pairs.
const REASONS: [(&str, &str); 2] = [("CONFIG", REASON_CONFIG), ("SYNTAX", REASON_SYNTAX)];

/// Creates the `dev.stylua` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    let reasons = lua.create_table()?;
    for (name, text) in REASONS {
        reasons.set(name, text)?;
    }
    table.set("Reason", reasons)?;
    luau::value(
        NAME,
        "Reason",
        luau::constants(REASONS),
        "The reasons a failed `format` returns after its text.",
    );
    format::register(lua, NAME, &table)?;
    Ok(table)
}

/// Joins the lines of `text` into one, so an error stays a single line.
#[must_use]
fn one_line(text: &str) -> String {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Reads the text of a `stylua.toml` as the StyLua tool does, or gives the defaults for no text.
fn parse_config(text: Option<&str>) -> StdResult<Config, String> {
    match text {
        None => Ok(Config::default()),
        Some(text) => toml::from_str::<Config>(text).map_err(|error| one_line(error.message())),
    }
}

/// Formats `source` under the config text, or fails with the text of the failure and its reason.
fn run(source: &str, config: Option<&str>) -> StdResult<String, (String, &'static str)> {
    let config = parse_config(config).map_err(|error| (error, REASON_CONFIG))?;
    stylua_lib::format_code(source, config, None, OutputVerification::None)
        .map_err(|error| (one_line(&error.to_string()), REASON_SYNTAX))
}

native_fn! {
    /// Formats Lua or Luau source with the StyLua formatter built into dev.
    ///
    /// `config` is the text of a `stylua.toml`, and the StyLua defaults apply when it is `nil`.
    /// Returns the formatted text, or `nil`, a line that says what failed and a `Reason`: `CONFIG`
    /// for a config StyLua refuses and `SYNTAX` for source that does not parse.
    ///
    /// # Errors
    ///
    /// Returns the Lua error when the results cannot be built.
    #[luau = "(source: string, config: string?) -> (string?, string?, string?)"]
    pub fn format(lua: &Lua, source: String, config: Option<String>) -> mlua::Result<MultiValue> {
        match run(&source, config.as_deref()) {
            Ok(text) => text.into_lua_multi(lua),
            Err((text, reason)) => (Nil, text, reason).into_lua_multi(lua),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run_should_format_under_the_defaults_when_no_config_is_given() {
        let text = run("local   x   =    1", None).unwrap();
        assert_eq!(text, "local x = 1\n");
    }

    #[test]
    fn run_should_apply_the_settings_of_the_config_text() {
        let config = "indent_type = \"Spaces\"\nindent_width = 2\n";
        let text = run("if x then\nfoo()\nend\n", Some(config)).unwrap();
        assert_eq!(text, "if x then\n  foo()\nend\n");
    }

    #[test]
    fn run_should_name_the_key_of_a_config_it_refuses() {
        let (text, reason) = run("x = 1\n", Some("colour = 1\n")).unwrap_err();
        assert!(text.contains("colour"), "{text}");
        assert_eq!(reason, REASON_CONFIG);
    }

    #[test]
    fn run_should_refuse_a_config_that_is_not_toml() {
        let (_, reason) = run("x = 1\n", Some("column_width = \n")).unwrap_err();
        assert_eq!(reason, REASON_CONFIG);
    }

    #[test]
    fn run_should_fail_on_one_line_for_source_that_does_not_parse() {
        let (text, reason) = run("local = 1\nlocal = 2\n", None).unwrap_err();
        assert_eq!(reason, REASON_SYNTAX);
        assert!(!text.contains('\n'), "{text}");
        assert!(text.contains("1:"), "{text}");
    }

    #[test]
    fn run_should_read_the_syntax_named_by_the_config() {
        let source = "local x = y :: number\n";
        assert!(run(source, Some("syntax = \"Lua51\"\n")).is_err());
        assert!(run(source, Some("syntax = \"Luau\"\n")).is_ok());
    }
}
