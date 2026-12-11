use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD_INDIFFERENT};
use mlua::{Lua, LuaString, Table};

use crate::native_fn;

/// Name of this module under `dev`.
pub const NAME: &str = "base64";

/// Creates the `dev.base64` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    encode::register(lua, NAME, &table)?;
    decode::register(lua, NAME, &table)?;
    encode_url::register(lua, NAME, &table)?;
    decode_url::register(lua, NAME, &table)?;
    Ok(table)
}

/// Words why `error` refused the text as `invalid base64: REASON`.
fn reason(error: &base64::DecodeError) -> String {
    format!("invalid base64: {error}")
}

native_fn! {
    /// Writes bytes in the standard alphabet, padded with `=`.
    pub fn encode(_lua: &Lua, data: LuaString) -> mlua::Result<String> {
        Ok(STANDARD.encode(&*data.as_bytes()))
    }
}

native_fn! {
    /// Reads standard-alphabet text into bytes, or returns nil and the reason.
    pub fn decode(lua: &Lua, text: String) -> mlua::Result<Result<LuaString, String>> {
        match STANDARD.decode(&text) {
            Ok(bytes) => Ok(Ok(lua.create_string(bytes)?)),
            Err(error) => Ok(Err(reason(&error))),
        }
    }
}

native_fn! {
    /// Writes bytes in the URL-safe alphabet, with no padding.
    pub fn encode_url(_lua: &Lua, data: LuaString) -> mlua::Result<String> {
        Ok(URL_SAFE_NO_PAD_INDIFFERENT.encode(&*data.as_bytes()))
    }
}

native_fn! {
    /// Reads URL-safe text, padded or not, into bytes, or returns nil and the reason.
    pub fn decode_url(lua: &Lua, text: String) -> mlua::Result<Result<LuaString, String>> {
        match URL_SAFE_NO_PAD_INDIFFERENT.decode(&text) {
            Ok(bytes) => Ok(Ok(lua.create_string(bytes)?)),
            Err(error) => Ok(Err(reason(&error))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reason_should_name_the_refusal() {
        let error = STANDARD.decode("!!!!").unwrap_err();
        assert!(reason(&error).starts_with("invalid base64: "));
    }
}
