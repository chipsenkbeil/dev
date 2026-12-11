use std::ops::Range;

use mlua::{Lua, Table};
use similar::{ChangeTag, DiffOp, TextDiff};

use crate::{native_enum, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "diff";

/// Lines of context around a change when the caller gives none.
const DEFAULT_CONTEXT_LINES: usize = 3;

/// File label of the old text when the caller gives none.
const DEFAULT_OLD_LABEL: &str = "a";

/// File label of the new text when the caller gives none.
const DEFAULT_NEW_LABEL: &str = "b";

native_struct! {
    /// Options of `unified`.
    pub struct UnifiedOptions {
        /// Lines of context around each change, 3 when missing.
        pub context: Option<usize>,
        /// Name on the `---` line, `a` when missing.
        pub old_label: Option<String>,
        /// Name on the `+++` line, `b` when missing.
        pub new_label: Option<String>,
    }
}

native_enum! {
    /// How a line of a hunk relates to the two texts.
    pub enum Kind {
        /// A line in both texts.
        Context = "context",
        /// A line only in the old text.
        Delete = "delete",
        /// A line only in the new text.
        Insert = "insert",
    }
}

native_struct! {
    /// One line of a hunk.
    pub struct Line {
        /// How the line relates to the two texts.
        pub kind: Kind,
        /// The line with its line ending, if it has one.
        pub text: String,
    }
}

native_struct! {
    /// One hunk: a run of changes with its context lines.
    pub struct Hunk {
        /// First old line of the hunk, 1-based, or the line before it when `old_len` is 0.
        pub old_start: usize,
        /// Number of old lines the hunk covers.
        pub old_len: usize,
        /// First new line of the hunk, 1-based, or the line before it when `new_len` is 0.
        pub new_start: usize,
        /// Number of new lines the hunk covers.
        pub new_len: usize,
        /// The lines of the hunk in order.
        pub lines: Vec<Line>,
    }
}

/// Creates the `dev.diff` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    unified::register(lua, NAME, &table)?;
    hunks::register(lua, NAME, &table)?;
    Ok(table)
}

/// Returns the line number a unified header writes for `range`.
fn start_of(range: &Range<usize>) -> usize {
    if range.is_empty() {
        range.start
    } else {
        range.start + 1
    }
}

/// Returns the span of lines a group of ops covers, as `(old range, new range)`.
fn span_of(group: &[DiffOp]) -> (Range<usize>, Range<usize>) {
    let (Some(first), Some(last)) = (group.first(), group.last()) else {
        return (0..0, 0..0);
    };
    (
        first.old_range().start..last.old_range().end,
        first.new_range().start..last.new_range().end,
    )
}

/// Writes the unified diff of `old` against `new`, or nothing when they are equal.
fn unified_text(old: &str, new: &str, opts: &UnifiedOptions) -> String {
    let diff = TextDiff::from_lines(old, new);
    let context = opts.context.unwrap_or(DEFAULT_CONTEXT_LINES);
    if diff.grouped_ops(context).is_empty() {
        return String::new();
    }
    diff.unified_diff()
        .context_radius(context)
        .header(
            opts.old_label.as_deref().unwrap_or(DEFAULT_OLD_LABEL),
            opts.new_label.as_deref().unwrap_or(DEFAULT_NEW_LABEL),
        )
        .to_string()
}

/// Splits the diff of `old` against `new` into hunks with `context` lines around each change.
fn hunks_of(old: &str, new: &str, context: usize) -> Vec<Hunk> {
    let diff = TextDiff::from_lines(old, new);
    diff.grouped_ops(context)
        .iter()
        .map(|group| {
            let (old_range, new_range) = span_of(group);
            let lines = group
                .iter()
                .flat_map(|op| diff.iter_changes(op))
                .map(|change| Line {
                    kind: match change.tag() {
                        ChangeTag::Equal => Kind::Context,
                        ChangeTag::Delete => Kind::Delete,
                        ChangeTag::Insert => Kind::Insert,
                    },
                    text: change.value().to_owned(),
                })
                .collect();
            Hunk {
                old_start: start_of(&old_range),
                old_len: old_range.len(),
                new_start: start_of(&new_range),
                new_len: new_range.len(),
                lines,
            }
        })
        .collect()
}

native_fn! {
    /// Returns the unified diff of two texts, the same lines `diff -u` writes, or `""` when equal.
    ///
    /// # Errors
    ///
    /// Raises when a text is not valid UTF-8.
    pub fn unified(
        _lua: &Lua,
        old: String,
        new: String,
        opts: Option<UnifiedOptions>,
    ) -> mlua::Result<String> {
        let opts = opts.unwrap_or(UnifiedOptions {
            context: None,
            old_label: None,
            new_label: None,
        });
        Ok(unified_text(&old, &new, &opts))
    }
}

native_fn! {
    /// Returns the hunks of the diff of two texts, with 3 lines of context, or `{}` when equal.
    ///
    /// # Errors
    ///
    /// Raises when a text is not valid UTF-8.
    pub fn hunks(_lua: &Lua, old: String, new: String) -> mlua::Result<Vec<Hunk>> {
        Ok(hunks_of(&old, &new, DEFAULT_CONTEXT_LINES))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns options that set nothing.
    fn plain() -> UnifiedOptions {
        UnifiedOptions {
            context: None,
            old_label: None,
            new_label: None,
        }
    }

    #[test]
    fn unified_text_should_be_empty_for_equal_texts() {
        assert_eq!(unified_text("a\nb\n", "a\nb\n", &plain()), "");
    }

    #[test]
    fn unified_text_should_write_headers_and_a_hunk_like_diff_u() {
        let out = unified_text("a\nb\nc\n", "a\nx\nc\n", &plain());
        assert_eq!(out, "--- a\n+++ b\n@@ -1,3 +1,3 @@\n a\n-b\n+x\n c\n");
    }

    #[test]
    fn unified_text_should_drop_the_length_of_a_one_line_range() {
        let out = unified_text("a\n", "b\n", &plain());
        assert!(out.contains("@@ -1 +1 @@\n"), "{out}");
    }

    #[test]
    fn unified_text_should_mark_a_missing_final_newline() {
        let out = unified_text("a\n", "a", &plain());
        assert!(out.contains("\\ No newline at end of file"), "{out}");
    }

    #[test]
    fn unified_text_should_number_a_deletion_down_to_an_empty_text_by_the_line_before() {
        let out = unified_text("a\nb\n", "", &plain());
        assert_eq!(out, "--- a\n+++ b\n@@ -1,2 +0,0 @@\n-a\n-b\n");
    }

    #[test]
    fn hunks_of_should_number_an_insertion_at_the_start_by_the_line_before() {
        let hunks = hunks_of("a\n", "x\na\n", 0);
        assert_eq!(hunks.len(), 1);
        assert_eq!((hunks[0].old_start, hunks[0].old_len), (0, 0));
        assert_eq!((hunks[0].new_start, hunks[0].new_len), (1, 1));
    }
}
