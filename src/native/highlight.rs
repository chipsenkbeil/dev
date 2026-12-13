use std::sync::LazyLock;

use mlua::{Lua, Table};
use syntect::parsing::{
    ParseState, Scope, ScopeStack, SyntaxDefinition, SyntaxSet, SyntaxSetBuilder,
};

use crate::{native_enum, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "highlight";

/// The built-in syntaxes, one Sublime syntax file each for Lua, Luau, Rust, shell, TOML and JSON.
const SYNTAXES: [&str; 6] = [
    include_str!("highlight/lua.sublime-syntax"),
    include_str!("highlight/luau.sublime-syntax"),
    include_str!("highlight/rust.sublime-syntax"),
    include_str!("highlight/shell.sublime-syntax"),
    include_str!("highlight/toml.sublime-syntax"),
    include_str!("highlight/json.sublime-syntax"),
];

/// Each word a fence may name its language by, beside the file extension of the syntax it means.
const LANGUAGES: [(&str, &str); 10] = [
    ("lua", "lua"),
    ("luau", "luau"),
    ("rust", "rs"),
    ("rs", "rs"),
    ("sh", "sh"),
    ("bash", "sh"),
    ("shell", "sh"),
    ("zsh", "sh"),
    ("toml", "toml"),
    ("json", "json"),
];

native_enum! {
    /// What a run of source text is, as the one theme colours it.
    pub enum Class {
        /// A reserved word.
        Keyword = "keyword",
        /// A string or character literal.
        String = "string",
        /// A comment.
        Comment = "comment",
        /// A number literal.
        Number = "number",
        /// A named constant such as `true` or `nil`.
        Constant = "constant",
        /// A type name, a JSON key or a TOML table header.
        Type = "type",
    }
}

/// The theme: a scope prefix and the class it gives, the first rule that matches a scope winning.
const THEME: [(&str, Class); 7] = [
    ("comment", Class::Comment),
    ("string", Class::String),
    ("constant.numeric", Class::Number),
    ("constant", Class::Constant),
    ("keyword", Class::Keyword),
    ("storage", Class::Keyword),
    ("entity.name.type", Class::Type),
];

native_struct! {
    /// A run of text on one line.
    pub struct Span {
        /// The text of the run.
        pub text: String,
        /// What the run is, absent for text the theme leaves plain.
        pub class: Option<Class>,
    }
}

/// The built-in syntaxes, or the reason one of them failed to load.
static SET: LazyLock<Result<SyntaxSet, String>> = LazyLock::new(build_set);

/// The theme with its scope prefixes parsed.
static RULES: LazyLock<Vec<(Scope, Class)>> = LazyLock::new(|| {
    THEME
        .iter()
        .filter_map(|(prefix, class)| Scope::new(prefix).ok().map(|scope| (scope, *class)))
        .collect()
});

/// Creates the `dev.highlight` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    lines::register(lua, NAME, &table)?;
    Ok(table)
}

/// Loads the built-in syntaxes into one set.
fn build_set() -> Result<SyntaxSet, String> {
    let mut builder = SyntaxSetBuilder::new();
    for source in SYNTAXES {
        let syntax = SyntaxDefinition::load_from_str(source, true, None)
            .map_err(|error| error.to_string())?;
        builder.add(syntax);
    }
    Ok(builder.build())
}

/// Returns the class of the innermost scope of `stack` that the theme names.
fn class_of(stack: &[Scope]) -> Option<Class> {
    stack.iter().rev().find_map(|scope| {
        RULES
            .iter()
            .find(|(prefix, _)| prefix.is_prefix_of(*scope))
            .map(|(_, class)| *class)
    })
}

/// Adds `text` to `spans`, joined to the last span when it has the same class.
fn push_span(spans: &mut Vec<Span>, text: &str, class: Option<Class>) {
    if text.is_empty() {
        return;
    }
    match spans.last_mut() {
        Some(last) if last.class == class => last.text.push_str(text),
        _ => spans.push(Span {
            text: text.to_owned(),
            class,
        }),
    }
}

/// Parses one line, with no line ending, and returns its spans.
///
/// `state` and `stack` carry what an earlier line left open into this one.
fn spans_of(
    set: &SyntaxSet,
    state: &mut ParseState,
    stack: &mut ScopeStack,
    text: &str,
) -> Result<Vec<Span>, String> {
    let parsed = format!("{text}\n");
    let ops = state
        .parse_line(&parsed, set)
        .map_err(|error| error.to_string())?;
    let mut spans = Vec::new();
    let mut at = 0;
    for (index, op) in ops {
        let end = index.clamp(at, text.len());
        push_span(
            &mut spans,
            text.get(at..end).unwrap_or_default(),
            class_of(stack.as_slice()),
        );
        at = end;
        stack.apply(&op).map_err(|error| error.to_string())?;
    }
    push_span(
        &mut spans,
        text.get(at..).unwrap_or_default(),
        class_of(stack.as_slice()),
    );
    Ok(spans)
}

/// Returns the lines of `source` as spans, or [`None`] when `lang` is not a built-in language.
fn lines_of(lang: &str, source: &str) -> Result<Option<Vec<Vec<Span>>>, String> {
    let Some((_, extension)) = LANGUAGES
        .iter()
        .find(|(word, _)| word.eq_ignore_ascii_case(lang))
    else {
        return Ok(None);
    };
    let set = SET.as_ref().map_err(String::clone)?;
    let Some(syntax) = set.find_syntax_by_extension(extension) else {
        return Ok(None);
    };
    let mut state = ParseState::new(syntax);
    let mut stack = ScopeStack::new();
    source
        .split('\n')
        .map(|line| {
            let text = line.strip_suffix('\r').unwrap_or(line);
            spans_of(set, &mut state, &mut stack, text)
        })
        .collect::<Result<Vec<_>, _>>()
        .map(Some)
}

native_fn! {
    /// Returns the lines of a source text, each as spans tagged with their class, or `nil` when
    /// the language is not built in.
    ///
    /// The lines are the text split at each newline, so the spans of all lines joined with newlines
    /// give the text back. The built-in languages are Lua, Luau, Rust, shell, TOML and JSON.
    ///
    /// # Errors
    ///
    /// Raises when a built-in syntax fails to load or the parse fails.
    pub fn lines(_lua: &Lua, lang: String, source: String) -> mlua::Result<Option<Vec<Vec<Span>>>> {
        lines_of(&lang, &source).map_err(mlua::Error::runtime)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns the class of the span that holds `needle` in `source`, written as its Luau string.
    fn class_at(lang: &str, source: &str, needle: &str) -> Option<&'static str> {
        let lines = lines_of(lang, source).unwrap().unwrap();
        lines
            .iter()
            .flatten()
            .find(|span| span.text.contains(needle))
            .and_then(|span| span.class)
            .map(Class::as_str)
    }

    #[test]
    fn build_set_should_load_every_built_in_syntax() {
        let set = build_set().unwrap();
        for (word, extension) in LANGUAGES {
            assert!(
                set.find_syntax_by_extension(extension).is_some(),
                "no syntax for {word}"
            );
        }
    }

    #[test]
    fn lines_of_should_be_none_for_a_language_that_is_not_built_in() {
        assert!(lines_of("python", "x = 1\n").unwrap().is_none());
        assert!(lines_of("", "x").unwrap().is_none());
    }

    #[test]
    fn lines_of_should_match_the_language_word_in_any_case() {
        assert!(lines_of("LUA", "local x\n").unwrap().is_some());
        assert!(lines_of("Bash", "echo\n").unwrap().is_some());
    }

    #[test]
    fn lines_of_should_give_the_text_back_when_its_spans_are_joined() {
        let source = "local x = \"a\" -- note\r\nreturn x\n\n";
        let lines = lines_of("lua", source).unwrap().unwrap();
        let joined: Vec<String> = lines
            .iter()
            .map(|spans| spans.iter().map(|span| span.text.as_str()).collect())
            .collect();
        assert_eq!(joined, ["local x = \"a\" -- note", "return x", "", ""]);
    }

    #[test]
    fn lines_of_should_class_a_lua_keyword_string_comment_number_and_constant() {
        let source = "local x = \"a\" -- note\nreturn 42, nil\n";
        assert_eq!(class_at("lua", source, "local"), Some("keyword"));
        assert_eq!(class_at("lua", source, "\"a\""), Some("string"));
        assert_eq!(class_at("lua", source, "-- note"), Some("comment"));
        assert_eq!(class_at("lua", source, "42"), Some("number"));
        assert_eq!(class_at("lua", source, "nil"), Some("constant"));
        assert_eq!(class_at("lua", source, " x = "), None);
    }

    #[test]
    fn lines_of_should_keep_a_long_comment_open_across_lines() {
        let source = "--[[ one\ntwo ]] x\n";
        assert_eq!(class_at("lua", source, "two"), Some("comment"));
        assert_eq!(class_at("lua", source, " x"), None);
    }

    #[test]
    fn lines_of_should_class_a_luau_continue_and_an_interpolated_string() {
        let source = "continue\nlocal s = `a {b}`\n";
        assert_eq!(class_at("luau", source, "continue"), Some("keyword"));
        assert_eq!(class_at("luau", source, "`a {b}`"), Some("string"));
    }

    #[test]
    fn lines_of_should_class_rust_text() {
        let source = "fn main() { let n: u8 = 0x1f; // hi\n}\n";
        assert_eq!(class_at("rust", source, "fn"), Some("keyword"));
        assert_eq!(class_at("rs", source, "u8"), Some("type"));
        assert_eq!(class_at("rust", source, "0x1f"), Some("number"));
        assert_eq!(class_at("rust", source, "// hi"), Some("comment"));
    }

    #[test]
    fn lines_of_should_class_shell_text() {
        let source = "if [ \"$a\" ]; then echo 'x' # c\nfi\n";
        assert_eq!(class_at("sh", source, "if"), Some("keyword"));
        assert_eq!(class_at("bash", source, "'x'"), Some("string"));
        assert_eq!(class_at("bash", source, "# c"), Some("comment"));
    }

    #[test]
    fn lines_of_should_class_toml_text() {
        let source = "[pkg]\nname = \"dev\" # c\nn = 3\nok = true\n";
        assert_eq!(class_at("toml", source, "[pkg]"), Some("type"));
        assert_eq!(class_at("toml", source, "\"dev\""), Some("string"));
        assert_eq!(class_at("toml", source, "3"), Some("number"));
        assert_eq!(class_at("toml", source, "true"), Some("constant"));
    }

    #[test]
    fn lines_of_should_class_json_keys_apart_from_string_values() {
        let source = "{\"k\": \"v\", \"n\": -1.5, \"b\": null}\n";
        assert_eq!(class_at("json", source, "\"k\""), Some("type"));
        assert_eq!(class_at("json", source, "\"v\""), Some("string"));
        assert_eq!(class_at("json", source, "-1.5"), Some("number"));
        assert_eq!(class_at("json", source, "null"), Some("constant"));
    }
}
