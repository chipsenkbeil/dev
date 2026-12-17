use include_dir::{Dir, include_dir};

use crate::roots::ROOTS;

/// dev's Luau modules, as `luau/dev/**` reads them.
static LUAU: Dir<'static> = include_dir!("$CARGO_MANIFEST_DIR/luau");

/// The topic docs, as `docs/**` reads them.
static DOCS: Dir<'static> = include_dir!("$CARGO_MANIFEST_DIR/docs");

/// The files `dev init` writes, as `init/**` reads them.
static INIT: Dir<'static> = include_dir!("$CARGO_MANIFEST_DIR/init");

/// The LuaLS `---@meta` file of each Luau module, which the build writes from `luau/dev`.
static LUALS: Dir<'static> = include_dir!("$OUT_DIR/luals");

/// Pages in `docs` that the lint sync manages for the repo, which are not help topics.
///
/// The set is read from the sync's own copies at build time, the same list the lint skips.
const SYNCED_DOCS: &str = env!("DEV_SYNCED_DOCS");

/// The folder of `docs` that holds the generated command reference pages, which are not help
/// topics.
const COMMAND_PAGES: &str = "commands";

/// Returns whether `docs/<name>` is a page the lint sync manages, or the command reference folder
/// or a file inside it.
#[must_use]
fn is_hidden_doc(top: &str, name: &str) -> bool {
    top == "docs"
        && (SYNCED_DOCS.split(',').any(|page| page == name)
            || name.split('/').next() == Some(COMMAND_PAGES))
}

/// Returns the embedded folder a top-level name such as `luau` stands for.
#[must_use]
fn root(name: &str) -> Option<&'static Dir<'static>> {
    let dirs = [&LUAU, &DOCS, &INIT, &LUALS];
    let index = ROOTS.iter().position(|root| *root == name)?;
    dirs.get(index).copied()
}

/// Returns the bytes of the embedded file at `path`, such as `docs/flags.md`.
#[must_use]
pub fn file(path: &str) -> Option<&'static [u8]> {
    let (top, rest) = path.split_once('/')?;
    if is_hidden_doc(top, rest) {
        return None;
    }
    root(top)?.get_file(rest).map(|file| file.contents())
}

/// Returns the names of the files and folders directly inside the embedded folder at `path`,
/// sorted.
#[must_use]
pub fn entries(path: &str) -> Option<Vec<String>> {
    let path = path.trim_end_matches('/');
    let dir = match path.split_once('/') {
        Some((top, rest)) => {
            if is_hidden_doc(top, rest) {
                return None;
            }
            root(top)?.get_dir(rest)?
        }
        None => root(path)?,
    };
    let top = path.split_once('/').map_or(path, |(top, _)| top);
    let mut names: Vec<String> = dir
        .entries()
        .iter()
        .filter_map(|entry| entry.path().file_name())
        .map(|name| name.to_string_lossy().into_owned())
        .filter(|name| !is_hidden_doc(top, name))
        .collect();
    names.sort();
    Some(names)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_should_read_an_embedded_doc() {
        let text = file("docs/flags.md").unwrap();
        assert!(!text.is_empty());
    }

    #[test]
    fn root_should_find_each_name_the_build_lists() {
        let named = [
            ("luau", &LUAU),
            ("docs", &DOCS),
            ("init", &INIT),
            ("luals", &LUALS),
        ];
        assert_eq!(named.len(), ROOTS.len());
        for (name, dir) in named {
            assert!(ROOTS.contains(&name), "{name}");
            assert!(std::ptr::eq(root(name).unwrap(), dir), "{name}");
        }
        assert!(root("src").is_none());
    }

    #[test]
    fn file_should_return_none_outside_the_four_roots() {
        assert!(file("src/main.rs").is_none());
        assert!(file("docs/missing.md").is_none());
        assert!(file("luau").is_none());
    }

    #[test]
    fn docs_should_hide_the_pages_the_lint_sync_manages() {
        assert!(!SYNCED_DOCS.is_empty());
        assert!(file("docs/STYLE.md").is_none());
        let names = entries("docs").unwrap();
        assert!(names.contains(&"flags.md".to_owned()), "{names:?}");
        for page in SYNCED_DOCS.split(',') {
            assert!(!names.contains(&page.to_owned()), "{names:?}");
        }
    }

    #[test]
    fn docs_should_hide_the_command_reference_pages() {
        assert!(DOCS.get_file("commands/lint.md").is_some());
        assert!(file("docs/commands/lint.md").is_none());
        assert!(entries("docs/commands").is_none());
        let names = entries("docs").unwrap();
        assert!(!names.contains(&"commands".to_owned()), "{names:?}");
        assert!(names.contains(&"commands.md".to_owned()), "{names:?}");
        assert!(file("docs/commands.md").is_some());
    }

    #[test]
    fn entries_should_list_a_folder_sorted() {
        let names = entries("luau/dev").unwrap();
        assert!(names.contains(&"cli.luau".to_owned()), "{names:?}");
        let mut sorted = names.clone();
        sorted.sort();
        assert_eq!(names, sorted);
        assert_eq!(entries("init"), entries("init/"));
    }
}
