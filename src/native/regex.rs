use std::collections::HashMap;
use std::fmt::Display;
use std::sync::{LazyLock, Mutex, PoisonError};

use mlua::{Function, Lua, MetaMethod, Table, UserData, UserDataMethods, Value};
use regex::{Captures, Regex};
use regex_syntax::ast::Span;

use crate::{luau, luau_handle, native_fn};

/// Name of this module under `dev`.
pub const NAME: &str = "regex";

/// Compiled patterns kept by pattern text before the cache starts over.
const CACHE_LIMIT: usize = 256;

/// Luau type of the table `captures` and `gmatch` give for one match.
const MATCH_TABLE: &str = "{ [number | string]: string }";

/// Compiled patterns by pattern text, which every `compile` shares.
static CACHE: LazyLock<Mutex<HashMap<String, Regex>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// A compiled pattern.
#[derive(Debug)]
pub struct Handle {
    /// The compiled pattern, shared with the cache.
    regex: Regex,
}

luau_handle!(Handle, "Regex");

impl UserData for Handle {
    fn add_methods<M: UserDataMethods<Self>>(methods: &mut M) {
        methods.add_method("is_match", |_, handle, text: String| {
            Ok(handle.regex.is_match(&text))
        });
        methods.add_method("find", |_, handle, text: String| {
            let found = handle.regex.find(&text);
            Ok((
                found.map(|found| found.start() + 1),
                found.map(|found| found.end()),
            ))
        });
        methods.add_method("captures", |lua, handle, text: String| {
            handle
                .regex
                .captures(&text)
                .map(|captures| match_table(lua, &handle.regex, &captures))
                .transpose()
        });
        methods.add_method("gmatch", |lua, handle, text: String| {
            let tables = handle
                .regex
                .captures_iter(&text)
                .map(|captures| match_table(lua, &handle.regex, &captures))
                .collect::<mlua::Result<Vec<Table>>>()?;
            iterate(lua, tables)
        });
        methods.add_method(
            "replace",
            |lua, handle, args: (String, Value, Option<usize>)| {
                let (text, with, limit) = args;
                replace(lua, &handle.regex, &text, &with, limit.unwrap_or(0))
            },
        );
        methods.add_meta_method(MetaMethod::ToString, |_, _, ()| Ok("dev.regex handle"));
    }
}

/// Creates the `dev.regex` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    compile::register(lua, NAME, &table)?;
    luau::value(
        "Regex",
        "is_match",
        "(self: Regex, text: string) -> boolean".to_owned(),
        "Tells whether the pattern matches anywhere in `text`.",
    );
    luau::value(
        "Regex",
        "find",
        "(self: Regex, text: string) -> (number?, number?)".to_owned(),
        "Returns the 1-based first and last byte of the first match, or nil.",
    );
    luau::value(
        "Regex",
        "captures",
        format!("(self: Regex, text: string) -> {MATCH_TABLE}?"),
        "Returns the first match as a table of its groups, or nil.",
    );
    luau::value(
        "Regex",
        "gmatch",
        format!("(self: Regex, text: string) -> () -> {MATCH_TABLE}?"),
        "Returns an iterator over every match, each as a table like `captures` gives.",
    );
    luau::value(
        "Regex",
        "replace",
        format!(
            "(self: Regex, text: string, with: string | (({MATCH_TABLE}) -> string), \
             limit: number?) -> string"
        ),
        "Replaces matches with a template or with the string a function returns.",
    );
    Ok(table)
}

/// Words a syntax error at `span` as `invalid pattern at byte N: REASON`.
fn located(span: &Span, kind: &impl Display) -> String {
    format!("invalid pattern at byte {}: {kind}", span.start.offset)
}

/// Words why `pattern` does not compile, with the byte the syntax error sits at when it has one.
fn reason(pattern: &str, error: &regex::Error) -> String {
    match regex_syntax::Parser::new().parse(pattern) {
        Err(regex_syntax::Error::Parse(error)) => located(error.span(), error.kind()),
        Err(regex_syntax::Error::Translate(error)) => located(error.span(), error.kind()),
        _ => error.to_string(),
    }
}

/// Compiles `pattern`, or takes it from `cache`, which starts over when it holds the limit.
fn compiled_in(cache: &Mutex<HashMap<String, Regex>>, pattern: &str) -> Result<Regex, String> {
    if let Some(regex) = cache
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .get(pattern)
    {
        return Ok(regex.clone());
    }
    let regex = Regex::new(pattern).map_err(|error| reason(pattern, &error))?;
    let mut cache = cache.lock().unwrap_or_else(PoisonError::into_inner);
    if cache.len() >= CACHE_LIMIT {
        cache.clear();
    }
    cache.insert(pattern.to_owned(), regex.clone());
    Ok(regex)
}

/// Builds the table of one match: group 0, each matched group by number, each named group by name.
fn match_table(lua: &Lua, regex: &Regex, captures: &Captures<'_>) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    for (index, group) in captures.iter().enumerate() {
        if let Some(group) = group {
            table.set(index, group.as_str())?;
        }
    }
    for name in regex.capture_names().flatten() {
        if let Some(group) = captures.name(name) {
            table.set(name, group.as_str())?;
        }
    }
    Ok(table)
}

/// Replaces up to `limit` matches in `text`, all of them when `limit` is 0.
fn replace(
    lua: &Lua,
    regex: &Regex,
    text: &str,
    with: &Value,
    limit: usize,
) -> mlua::Result<String> {
    match with {
        Value::String(template) => {
            let template = template.to_str()?;
            Ok(regex.replacen(text, limit, &*template).into_owned())
        }
        Value::Function(function) => {
            let take = if limit == 0 { usize::MAX } else { limit };
            let mut out = String::new();
            let mut last = 0;
            for captures in regex.captures_iter(text).take(take) {
                let Some(whole) = captures.get(0) else {
                    continue;
                };
                out.push_str(&text[last..whole.start()]);
                let table = match_table(lua, regex, &captures)?;
                out.push_str(&function.call::<String>(table)?);
                last = whole.end();
            }
            out.push_str(&text[last..]);
            Ok(out)
        }
        other => Err(mlua::Error::runtime(format!(
            "bad argument #2 to 'replace' (string or function expected, got {})",
            other.type_name()
        ))),
    }
}

/// Returns an iterator function that gives each of `tables` in turn, then nil.
fn iterate(lua: &Lua, tables: Vec<Table>) -> mlua::Result<Function> {
    let mut rest = tables.into_iter();
    lua.create_function_mut(move |_, ()| Ok(rest.next()))
}

native_fn! {
    /// Compiles a pattern into a handle, or returns nil and a reason.
    pub fn compile(_lua: &Lua, pattern: String) -> mlua::Result<Result<Handle, String>> {
        Ok(compiled_in(&CACHE, &pattern).map(|regex| Handle { regex }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns an empty cache of its own, so a test never meets another test's patterns.
    fn fresh() -> Mutex<HashMap<String, Regex>> {
        Mutex::new(HashMap::new())
    }

    #[test]
    fn compiled_in_should_name_the_byte_of_a_parse_error() {
        let reason = compiled_in(&fresh(), "ab(c").unwrap_err();
        assert!(reason.starts_with("invalid pattern at byte 2:"), "{reason}");
    }

    #[test]
    fn compiled_in_should_name_the_byte_of_a_translate_error() {
        let reason = compiled_in(&fresh(), "a\\p{Nope}").unwrap_err();
        assert!(reason.starts_with("invalid pattern at byte 1:"), "{reason}");
    }

    #[test]
    fn compiled_in_should_word_a_pattern_over_the_size_limit_without_a_byte() {
        let reason = compiled_in(&fresh(), "(((a{100}){100}){100}){100}").unwrap_err();
        assert!(!reason.is_empty());
        assert!(!reason.starts_with("invalid pattern at byte"), "{reason}");
    }

    #[test]
    fn compiled_in_should_keep_a_compiled_pattern_by_its_text() {
        let cache = fresh();
        compiled_in(&cache, "x{2}y").unwrap();
        compiled_in(&cache, "x{2}y").unwrap();
        assert_eq!(cache.lock().unwrap().len(), 1);
        assert!(cache.lock().unwrap().contains_key("x{2}y"));
    }

    #[test]
    fn compiled_in_should_keep_no_pattern_that_fails_to_compile() {
        let cache = fresh();
        compiled_in(&cache, "(").unwrap_err();
        assert!(cache.lock().unwrap().is_empty());
    }

    #[test]
    fn compiled_in_should_start_the_cache_over_at_its_limit() {
        let cache = fresh();
        for index in 0..CACHE_LIMIT {
            compiled_in(&cache, &format!("limit{index}")).unwrap();
        }
        assert_eq!(cache.lock().unwrap().len(), CACHE_LIMIT);
        compiled_in(&cache, "past-the-limit").unwrap();
        assert_eq!(cache.lock().unwrap().len(), 1);
    }
}
