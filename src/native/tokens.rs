use full_moon::LuaVersion;
use full_moon::node::Node;
use full_moon::tokenizer::{Token, TokenReference, TokenType};
use mlua::{IntoLuaMulti, Lua, MultiValue, Table};
use proc_macro2::{Delimiter, Spacing, TokenStream, TokenTree};

use crate::native_fn;

/// Name of this module under `dev`.
pub const NAME: &str = "tokens";

/// Marker of a token stream that has run out, in the reason of a difference.
const END: &str = "(end)";

/// The language a source is read as.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Language {
    /// Rust source, read by `proc-macro2`.
    Rust,
    /// Luau source, read by `full_moon`.
    Luau,
}

impl Language {
    /// Returns the language that `name` spells, `rust` or `luau`.
    #[must_use]
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "rust" => Some(Self::Rust),
            "luau" => Some(Self::Luau),
            _ => None,
        }
    }

    /// Returns the name a script spells the language by.
    #[must_use]
    fn name(self) -> &'static str {
        match self {
            Self::Rust => "rust",
            Self::Luau => "luau",
        }
    }

    /// Returns the significant tokens of `source`, or the reason it does not parse.
    fn tokens(self, source: &str) -> Result<Vec<String>, String> {
        match self {
            Self::Rust => rust_tokens(source),
            Self::Luau => luau_tokens(source),
        }
    }
}

/// Creates the `dev.tokens` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    equal::register(lua, NAME, &table)?;
    Ok(table)
}

/// Joins the lines of `text` into one, so a reason stays a single line.
#[must_use]
fn one_line(text: &str) -> String {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Returns the spelling of an opening or closing delimiter, which `None` has none of.
#[must_use]
fn delimiter(kind: Delimiter, open: bool) -> &'static str {
    match (kind, open) {
        (Delimiter::Parenthesis, true) => "(",
        (Delimiter::Parenthesis, false) => ")",
        (Delimiter::Brace, true) => "{",
        (Delimiter::Brace, false) => "}",
        (Delimiter::Bracket, true) => "[",
        (Delimiter::Bracket, false) => "]",
        (Delimiter::None, true) => "<none>",
        (Delimiter::None, false) => "</none>",
    }
}

/// Appends the tokens of `stream` to `out`, a group as its open, its tokens and its close.
fn flatten(stream: TokenStream, out: &mut Vec<String>) {
    for tree in stream {
        match tree {
            TokenTree::Group(group) => {
                out.push(delimiter(group.delimiter(), true).to_owned());
                flatten(group.stream(), out);
                out.push(delimiter(group.delimiter(), false).to_owned());
            }
            TokenTree::Ident(ident) => out.push(format!("ident {ident}")),
            TokenTree::Punct(punct) => {
                let spacing = match punct.spacing() {
                    Spacing::Joint => " joint",
                    Spacing::Alone => "",
                };
                out.push(format!("punct {}{spacing}", punct.as_char()));
            }
            TokenTree::Literal(literal) => out.push(format!("literal {literal}")),
        }
    }
}

/// Returns the tokens of Rust `source`. A doc comment is the `doc` attribute it stands for, and
/// an ordinary comment is gone.
fn rust_tokens(source: &str) -> Result<Vec<String>, String> {
    let stream = source
        .parse::<TokenStream>()
        .map_err(|error| one_line(&error.to_string()))?;
    let mut out = Vec::new();
    flatten(stream, &mut out);
    Ok(out)
}

/// Tells whether one line of a Luau comment is a `selene:` or `stylua:` directive, as selene reads
/// it: with its whitespace removed and an optional leading `#`.
#[must_use]
fn is_directive(line: &str) -> bool {
    let squeezed: String = line.chars().filter(|char| !char.is_whitespace()).collect();
    let directive = squeezed.trim_start_matches('#');
    directive.starts_with("selene:") || directive.starts_with("stylua:")
}

/// Tells whether a single-line Luau comment steers a tool: a `--!` hot comment, a directive, or a
/// `---` doc comment, which carries type annotations a tool reads.
#[must_use]
fn steers(comment: &str) -> bool {
    comment.starts_with(['!', '-']) || is_directive(comment)
}

/// Appends a trivia token to `out` when a change of it must not compare equal.
fn push_trivia(token: &Token, out: &mut Vec<String>) {
    match token.token_type() {
        TokenType::SingleLineComment { comment } if steers(comment) => {
            out.push(format!("--{}", comment.trim_end()));
        }
        TokenType::MultiLineComment { blocks, comment } if comment.lines().any(is_directive) => {
            let equals = "=".repeat(*blocks);
            out.push(format!("--[{equals}[{comment}]{equals}]"));
        }
        TokenType::Shebang { .. } => out.push(token.to_string()),
        _ => {}
    }
}

/// Appends the token of `reference` between its significant trivia to `out`.
fn push_reference(reference: &TokenReference, out: &mut Vec<String>) {
    for token in reference.leading_trivia() {
        push_trivia(token, out);
    }
    if !matches!(reference.token_type(), TokenType::Eof) {
        out.push(reference.token().to_string());
    }
    for token in reference.trailing_trivia() {
        push_trivia(token, out);
    }
}

/// Returns the tokens of Luau `source`, or the first parse error.
fn luau_tokens(source: &str) -> Result<Vec<String>, String> {
    let ast = full_moon::parse_fallible(source, LuaVersion::luau())
        .into_result()
        .map_err(|errors| {
            errors
                .first()
                .map_or_else(String::new, |error| one_line(&error.error_message()))
        })?;
    let mut out = Vec::new();
    for reference in ast.tokens() {
        push_reference(reference, &mut out);
    }
    push_reference(ast.eof(), &mut out);
    Ok(out)
}

/// Compares the significant token streams of `old` and `new`, and gives the reason they differ or
/// that one does not parse.
///
/// # Errors
///
/// Returns the reason when a source does not parse or the streams differ.
pub fn compare(language: Language, old: &str, new: &str) -> Result<(), String> {
    let side = |which: &str, source: &str| {
        language.tokens(source).map_err(|error| {
            let name = language.name();
            format!("the {which} source does not parse as {name}: {error}")
        })
    };
    let before = side("old", old)?;
    let after = side("new", new)?;
    for index in 0..before.len().max(after.len()) {
        let (left, right) = (before.get(index), after.get(index));
        if left != right {
            return Err(format!(
                "token {} differs: `{}` in the old source, `{}` in the new",
                index + 1,
                left.map_or(END, String::as_str),
                right.map_or(END, String::as_str),
            ));
        }
    }
    Ok(())
}

native_fn! {
    /// Tells whether two sources have the same significant tokens.
    ///
    /// `kind` is `rust` or `luau`. Returns `true`, or `false` and the reason: the first token that
    /// differs, or the source that does not parse. A plain comment, a blank line and spacing are
    /// not significant. In Luau a `--!` hot comment, a `selene:` or `stylua:` directive and a `---`
    /// doc comment are, and in Rust a doc comment is.
    ///
    /// # Errors
    ///
    /// Raises when `kind` is neither `rust` nor `luau`, or the results cannot be built.
    #[luau = "(kind: string, old: string, new: string) -> (boolean, string?)"]
    pub fn equal(lua: &Lua, kind: String, old: String, new: String) -> mlua::Result<MultiValue> {
        let Some(language) = Language::parse(&kind) else {
            return Err(mlua::Error::runtime(format!(
                "unknown kind `{kind}`, expected `rust` or `luau`"
            )));
        };
        match compare(language, &old, &new) {
            Ok(()) => true.into_lua_multi(lua),
            Err(reason) => (false, reason).into_lua_multi(lua),
        }
    }
}
