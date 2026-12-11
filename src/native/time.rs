use jiff::fmt::temporal::Pieces;
use jiff::tz::{Offset, TimeZone};
use jiff::{SignedDuration, Timestamp};
use mlua::{Lua, Table};

use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "time";

/// Name that stands for the UTC zone, which needs no zone database.
const UTC_NAME: &str = "UTC";

native_struct! {
    /// An instant and the offset it is shown at.
    pub struct Time {
        /// Whole seconds since the Unix epoch.
        pub seconds: i64,
        /// Nanoseconds past `seconds`, 0 to 999999999.
        pub nanos: i32,
        /// Seconds east of UTC the instant is shown at.
        pub offset: i32,
    }
}

/// Creates the `dev.time` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    now::register(lua, NAME, &table)?;
    parse::register(lua, NAME, &table)?;
    format::register(lua, NAME, &table)?;
    convert::register(lua, NAME, &table)?;
    add::register(lua, NAME, &table)?;
    sub::register(lua, NAME, &table)?;
    duration::register(lua, NAME, &table)?;
    Ok(table)
}

/// Words a [`jiff::Error`] as the reason a function gives.
fn reason(error: &jiff::Error) -> String {
    error.to_string()
}

/// Returns the instant `time` names.
fn timestamp_of(time: &Time) -> Result<Timestamp, String> {
    Timestamp::new(time.seconds, time.nanos).map_err(|error| reason(&error))
}

/// Returns `timestamp` shown at `offset`.
fn time_at(timestamp: Timestamp, offset: Offset) -> Time {
    Time {
        seconds: timestamp.as_second(),
        nanos: timestamp.subsec_nanosecond(),
        offset: offset.seconds(),
    }
}

/// Returns the zone a name gives: `UTC` or an IANA name.
fn zone_named(name: &str) -> Result<TimeZone, String> {
    if name == UTC_NAME {
        return Ok(TimeZone::UTC);
    }
    TimeZone::get(name).map_err(|error| reason(&error))
}

/// Writes `timestamp` as RFC 3339 at `offset`, with `Z` for UTC.
fn show(timestamp: Timestamp, offset: Offset) -> String {
    if offset == Offset::UTC {
        timestamp.to_string()
    } else {
        timestamp.display_with_offset(offset).to_string()
    }
}

/// Reads an RFC 3339 stamp, keeping the offset it was written with.
fn parse_text(text: &str) -> Result<Time, String> {
    let timestamp: Timestamp = text.parse().map_err(|error| reason(&error))?;
    let pieces = Pieces::parse(text).map_err(|error| reason(&error))?;
    let offset = pieces.to_numeric_offset().unwrap_or(Offset::UTC);
    Ok(time_at(timestamp, offset))
}

/// Writes `time` as RFC 3339 at its own offset, or at the offset `zone` has then.
fn format_text(time: &Time, zone: Option<&str>) -> Result<String, String> {
    let timestamp = timestamp_of(time)?;
    let offset = match zone {
        Some(name) => zone_named(name)?.to_offset(timestamp),
        None => Offset::from_seconds(time.offset).map_err(|error| reason(&error))?,
    };
    Ok(show(timestamp, offset))
}

/// Returns `time` shown at the offset `zone` has at that instant.
fn convert_text(time: &Time, zone: &str) -> Result<Time, String> {
    let timestamp = timestamp_of(time)?;
    Ok(time_at(timestamp, zone_named(zone)?.to_offset(timestamp)))
}

/// Returns `time` moved by `seconds`, later when they are positive, keeping its offset.
fn shift(time: &Time, seconds: f64, later: bool) -> Result<Time, String> {
    let timestamp = timestamp_of(time)?;
    let span = SignedDuration::try_from_secs_f64(seconds).map_err(|error| reason(&error))?;
    let moved = if later {
        timestamp.checked_add(span)
    } else {
        timestamp.checked_sub(span)
    };
    let moved = moved.map_err(|error| reason(&error))?;
    let offset = Offset::from_seconds(time.offset).map_err(|error| reason(&error))?;
    Ok(time_at(moved, offset))
}

/// Reads a span as whole seconds, or as units such as `90s`, `15m`, `2h` and `1h30m`.
fn duration_text(text: &str) -> Result<f64, String> {
    let trimmed = text.trim();
    if !trimmed.is_empty() && trimmed.bytes().all(|byte| byte.is_ascii_digit()) {
        let seconds: i64 = trimmed
            .parse()
            .map_err(|_| format!("duration `{text}` is too long"))?;
        return Ok(SignedDuration::from_secs(seconds).as_secs_f64());
    }
    trimmed
        .parse::<SignedDuration>()
        .map(|span| span.as_secs_f64())
        .map_err(|error| format!("invalid duration `{text}`: {error}"))
}

native_fn! {
    /// Returns the current time, shown in UTC.
    pub fn now(_lua: &Lua) -> mlua::Result<Time> {
        Ok(time_at(Timestamp::now(), Offset::UTC))
    }
}

native_fn! {
    /// Reads an RFC 3339 stamp into a time, or returns nil and a reason.
    pub fn parse(_lua: &Lua, text: String) -> mlua::Result<Result<Time, String>> {
        Ok(parse_text(&text))
    }
}

native_fn! {
    /// Writes a time as RFC 3339, in its own offset or in a zone, or returns nil and a reason.
    pub fn format(
        _lua: &Lua,
        time: Time,
        zone: Option<String>,
    ) -> mlua::Result<Result<String, String>> {
        Ok(format_text(&time, zone.as_deref()))
    }
}

native_fn! {
    /// Shows a time in a zone, `UTC` or an IANA name, or returns nil and a reason.
    pub fn convert(_lua: &Lua, time: Time, zone: String) -> mlua::Result<Result<Time, String>> {
        Ok(convert_text(&time, &zone))
    }
}

native_fn! {
    /// Moves a time later by seconds, or returns nil and a reason.
    pub fn add(_lua: &Lua, time: Time, seconds: f64) -> mlua::Result<Result<Time, String>> {
        Ok(shift(&time, seconds, true))
    }
}

native_fn! {
    /// Moves a time earlier by seconds, or returns nil and a reason.
    pub fn sub(_lua: &Lua, time: Time, seconds: f64) -> mlua::Result<Result<Time, String>> {
        Ok(shift(&time, seconds, false))
    }
}

native_fn! {
    /// Reads a span such as `90`, `90s`, `15m` or `2h` into seconds, or returns nil and a reason.
    pub fn duration(_lua: &Lua, text: String) -> mlua::Result<Result<f64, String>> {
        Ok(duration_text(&text))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_text_should_keep_the_offset_the_stamp_was_written_with() {
        let east = parse_text("2026-11-02T09:00:00+05:30").expect("a stamp should parse");
        let utc = parse_text("2026-11-02T03:30:00Z").expect("a stamp should parse");
        assert_eq!(east.seconds, utc.seconds);
        assert_eq!(east.offset, 19_800);
        assert_eq!(utc.offset, 0);
    }

    #[test]
    fn parse_text_should_refuse_a_stamp_with_no_offset() {
        assert!(parse_text("2026-11-02T09:00:00").is_err());
    }

    #[test]
    fn format_text_should_write_z_for_utc_and_a_numeric_offset_otherwise() {
        let utc = parse_text("2026-11-02T09:00:00Z").expect("a stamp should parse");
        assert_eq!(
            format_text(&utc, None).as_deref(),
            Ok("2026-11-02T09:00:00Z")
        );
        let east = parse_text("2026-11-02T09:00:00+05:30").expect("a stamp should parse");
        assert_eq!(
            format_text(&east, None).as_deref(),
            Ok("2026-11-02T09:00:00+05:30")
        );
    }

    #[test]
    fn duration_text_should_read_each_form_ci_takes_for_a_timeout() {
        for (text, seconds) in [
            ("90", 90.0_f64),
            ("90s", 90.0),
            ("15m", 900.0),
            ("2h", 7200.0),
        ] {
            assert_eq!(
                duration_text(text).map(f64::to_bits),
                Ok(seconds.to_bits()),
                "{text}"
            );
        }
    }

    #[test]
    fn duration_text_should_refuse_garbage() {
        assert!(duration_text("soon").is_err());
        assert!(duration_text("").is_err());
    }
}
