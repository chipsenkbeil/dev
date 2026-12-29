/// `dev.archive`: lists, unpacks and packs tar, gzip and zip archives.
pub mod archive;
/// `dev.base64`: base64 text of bytes, in the standard and URL-safe alphabets.
pub mod base64;
/// `dev.diff`: unified diffs of two texts.
pub mod diff;
/// `dev.dirs`: the home, config, data, cache, state and runtime folders.
pub mod dirs;
/// `dev.fs`: files, folders and file descriptors.
pub mod fs;
/// `dev.fuzzy`: fuzzy matching of a query against candidates.
pub mod fuzzy;
/// `dev.glob`: glob matching and gitignore-aware folder walks.
pub mod glob;
/// `dev.globals`: the parsed global flags.
pub mod globals;
/// `dev.hash`: SHA-256 digests.
pub mod hash;
/// `dev.highlight`: source text split into spans of a syntax class.
#[cfg(feature = "highlight")]
pub mod highlight;
/// `dev.http`: HTTP requests and downloads.
pub mod http;
/// `dev.json`: JSON decoding and encoding.
pub mod json;
/// `dev.link`: plans, makes and removes a package's links into a target folder, as GNU stow does.
pub mod link;
/// `dev.lock`: advisory file locks.
pub mod lock;
/// `dev.log`: leveled log lines on stderr.
pub mod log;
/// `dev.manifest`: the tools manifest parser.
pub mod manifest;
/// `dev.markdown`: Markdown parsed into events.
pub mod markdown;
/// Permission bits across platforms, for `dev.fs` and `dev.lock`.
pub mod mode;
/// `dev.os`: the environment, processes, streams and exit.
pub mod os;
/// The built-in pager behind `dev.term.page`.
pub mod pager;
/// Spawning, waiting on and signalling processes for `dev.os`.
pub mod process;
/// `dev.progress`: a live progress line for a long step.
pub mod progress;
/// `dev.regex`: regular expressions.
pub mod regex;
/// `dev.runtime`: chunk loading, the module path and the embedded files.
pub mod runtime;
/// `dev.secret`: prefixed secret references.
pub mod secret;
/// `dev.selene`: lints Lua files with the selene lints built into dev.
pub mod selene;
/// `dev.semver`: version parsing, ordering and ranges.
pub mod semver;
/// Signal handlers that turn a signal into a Luau interrupt.
pub mod signals;
/// `dev.spec`: command spec validation and argument parsing.
pub mod spec;
/// `dev.stylua`: formats Lua and Luau source with the StyLua formatter built into dev.
pub mod stylua;
/// `dev.sys`: OS, CPU, memory and host facts.
pub mod sys;
/// `dev.term`: the terminal.
pub mod term;
/// `dev.time`: times, zones and spans.
pub mod time;
/// `dev.tokens`: whether two Rust or Luau sources have the same significant tokens.
pub mod tokens;
/// `dev.toml`: TOML parsing and editing.
pub mod toml;
/// `dev.uuid`: version 4 and version 7 ids.
pub mod uuid;

/// Converts a Luau number that holds an integer into the double Luau means by it.
///
/// Luau numbers are doubles, so a whole number beyond 2^53 rounds as it does in Luau.
#[must_use]
#[expect(clippy::cast_precision_loss, reason = "Luau numbers are doubles")]
fn as_double(integer: mlua::Integer) -> f64 {
    integer as f64
}

/// Tells whether `char` is whitespace to Lua's `%s`.
#[must_use]
fn is_space(char: char) -> bool {
    matches!(char, ' ' | '\t' | '\n' | '\u{b}' | '\u{c}' | '\r')
}

/// Turns a Luau error met below the boundary into dev's error.
trait OnLua<T> {
    fn lua(self) -> crate::Result<T>;
}

impl<T> OnLua<T> for mlua::Result<T> {
    fn lua(self) -> crate::Result<T> {
        self.map_err(|error| crate::Error::Message(error.to_string()))
    }
}
