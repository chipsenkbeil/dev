use mlua::{Lua, Table};
use uuid::Uuid;

use crate::native_fn;

/// Name of this module under `dev`.
pub const NAME: &str = "uuid";

/// Creates the `dev.uuid` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    v4::register(lua, NAME, &table)?;
    v7::register(lua, NAME, &table)?;
    Ok(table)
}

/// Writes `id` as 32 lowercase hex digits in five hyphen-separated groups.
fn text_of(id: Uuid) -> String {
    id.hyphenated().to_string()
}

native_fn! {
    /// Returns a random version 4 id.
    pub fn v4(_lua: &Lua) -> mlua::Result<String> {
        Ok(text_of(Uuid::new_v4()))
    }
}

native_fn! {
    /// Returns a version 7 id, which sorts by the time it was made.
    pub fn v7(_lua: &Lua) -> mlua::Result<String> {
        Ok(text_of(Uuid::now_v7()))
    }
}

#[cfg(test)]
mod tests {
    use std::time::{SystemTime, UNIX_EPOCH};

    use super::*;

    #[test]
    fn text_of_should_write_lowercase_hyphenated_groups() {
        let text = text_of(Uuid::from_u128(0x0123_4567_89ab_cdef_0123_4567_89ab_cdef));
        assert_eq!(text, "01234567-89ab-cdef-0123-456789abcdef");
    }

    #[test]
    fn new_v4_should_carry_version_4_and_the_rfc_variant() {
        let id = Uuid::new_v4();
        assert_eq!(id.get_version_num(), 4);
        assert_eq!(id.get_variant(), uuid::Variant::RFC4122);
    }

    #[test]
    fn now_v7_should_carry_version_7_and_the_time_of_its_making() {
        let before = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        let id = Uuid::now_v7();
        let after = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        assert_eq!(id.get_version_num(), 7);
        assert_eq!(id.get_variant(), uuid::Variant::RFC4122);
        let (secs, nanos) = id.get_timestamp().unwrap().to_unix();
        let made = std::time::Duration::new(secs, nanos);
        assert!(
            before.as_millis() <= made.as_millis(),
            "{before:?} {made:?}"
        );
        assert!(made.as_millis() <= after.as_millis(), "{made:?} {after:?}");
    }
}
