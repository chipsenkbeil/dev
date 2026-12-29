use mlua::{Lua, Table};

use crate::flags::Flags;
use crate::native::{
    archive, base64, diff, dirs, fs, fuzzy, glob, globals, hash, http, json, link, lock, log,
    manifest, markdown, os, progress, regex, runtime, secret, selene, semver, spec, stylua, sys,
    term, time, tokens, toml, uuid,
};
use crate::resolve::DEV_ALIAS;
use crate::runtime::add_native;

/// Registers every native module under `dev.*`, in the order later modules may rely on.
///
/// `flags` fills `dev.globals`.
///
/// # Errors
///
/// Returns the Lua error of the first module that fails to register.
pub fn register(lua: &Lua, flags: &Flags) -> mlua::Result<()> {
    add(lua, runtime::NAME, runtime::register(lua)?)?;
    add(lua, globals::NAME, globals::register(lua, flags)?)?;
    add(lua, log::NAME, log::register(lua)?)?;
    let os_table = os::register(lua)?;
    runtime::register_exit(lua, &os_table)?;
    add(lua, os::NAME, os_table)?;
    add(lua, fs::NAME, fs::register(lua)?)?;
    add(lua, link::NAME, link::register(lua)?)?;
    add(lua, lock::NAME, lock::register(lua)?)?;
    add(lua, hash::NAME, hash::register(lua)?)?;
    add(lua, secret::NAME, secret::register(lua)?)?;
    add(lua, http::NAME, http::register(lua)?)?;
    add(lua, json::NAME, json::register(lua)?)?;
    add(lua, toml::NAME, toml::register(lua)?)?;
    add(lua, regex::NAME, regex::register(lua)?)?;
    add(lua, diff::NAME, diff::register(lua)?)?;
    add(lua, selene::NAME, selene::register(lua)?)?;
    add(lua, stylua::NAME, stylua::register(lua)?)?;
    add(lua, tokens::NAME, tokens::register(lua)?)?;
    add(lua, fuzzy::NAME, fuzzy::register(lua)?)?;
    add(lua, dirs::NAME, dirs::register(lua)?)?;
    add(lua, glob::NAME, glob::register(lua)?)?;
    add(lua, sys::NAME, sys::register(lua)?)?;
    add(lua, archive::NAME, archive::register(lua)?)?;
    add(lua, time::NAME, time::register(lua)?)?;
    add(lua, semver::NAME, semver::register(lua)?)?;
    add(lua, base64::NAME, base64::register(lua)?)?;
    add(lua, uuid::NAME, uuid::register(lua)?)?;
    add(lua, manifest::NAME, manifest::register(lua)?)?;
    add(lua, markdown::NAME, markdown::register(lua)?)?;
    #[cfg(feature = "highlight")]
    {
        use crate::native::highlight;

        add(lua, highlight::NAME, highlight::register(lua)?)?;
    }
    add(lua, term::NAME, term::register(lua)?)?;
    add(lua, progress::NAME, progress::register(lua)?)?;
    add(lua, spec::NAME, spec::register(lua)?)
}

/// Makes `table` the module `require("@dev/NAME")` returns.
fn add(lua: &Lua, name: &str, table: Table) -> mlua::Result<()> {
    add_native(lua, &format!("{DEV_ALIAS}{name}"), table)
}

#[cfg(test)]
mod tests {
    use mlua::Value;

    use super::*;
    use crate::{luau, runtime};

    #[test]
    fn register_should_give_every_member_of_every_module_a_luau_signature() {
        let lua = runtime::new().unwrap();
        register(&lua, &Flags::default()).unwrap();
        let records = luau::records();
        let mut missing = Vec::new();
        for pair in lua
            .named_registry_value::<Table>(runtime::NATIVES_KEY)
            .unwrap()
            .pairs::<String, Table>()
        {
            let (key, table) = pair.unwrap();
            let module = key.strip_prefix(DEV_ALIAS).unwrap();
            for member in table.pairs::<String, Value>() {
                let (name, value) = member.unwrap();
                let is_function = matches!(value, Value::Function(_));
                let found = records.iter().any(|record| {
                    record.module == module && record.name == name && record.value != is_function
                });
                if !found {
                    missing.push(format!("{module}.{name}"));
                }
            }
        }
        assert!(missing.is_empty(), "no Luau signature for {missing:?}");
    }
}
