use std::path::Path;

use globset::{GlobBuilder, GlobSet, GlobSetBuilder};
use ignore::WalkBuilder;
use mlua::{Lua, MetaMethod, Table, UserData, UserDataMethods};

use crate::{luau, luau_handle, native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "glob";

/// A set of compiled globs.
#[derive(Debug)]
pub struct Handle {
    /// The compiled globs.
    set: GlobSet,
}

luau_handle!(Handle, "Matcher");

impl UserData for Handle {
    fn add_methods<M: UserDataMethods<Self>>(methods: &mut M) {
        methods.add_method("is_match", |_, handle, path: String| {
            Ok(handle.set.is_match(&path))
        });
        methods.add_meta_method(MetaMethod::ToString, |_, _, ()| Ok("dev.glob handle"));
    }
}

native_struct! {
    /// Options of `walk`.
    pub struct WalkOptions {
        /// Whether to list hidden files and folders, false when missing.
        pub hidden: Option<bool>,
        /// Whether to skip what the `.gitignore` files under the root exclude, true when missing.
        pub gitignore: Option<bool>,
        /// Deepest level to list, 1 being the root's own entries, with no limit when missing.
        pub max_depth: Option<usize>,
        /// Globs of which a file must match one, with every file listed when missing or empty.
        pub include: Option<Vec<String>>,
        /// Globs that skip a file, and a folder with all it holds, when it matches one.
        pub exclude: Option<Vec<String>>,
    }
}

/// Creates the `dev.glob` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    compile::register(lua, NAME, &table)?;
    walk::register(lua, NAME, &table)?;
    luau::value(
        "Matcher",
        "is_match",
        "(self: Matcher, path: string) -> boolean".to_owned(),
        "Tells whether a `/` separated path matches any of the globs.",
    );
    Ok(table)
}

/// Returns the glob text a pattern means: a pattern with no `/` matches a name at any depth.
fn anchored(glob: &str) -> String {
    if glob.contains('/') {
        glob.to_owned()
    } else {
        format!("**/{glob}")
    }
}

/// Compiles `globs` into one set, or words which glob is invalid.
fn set_of(globs: &[String]) -> Result<GlobSet, String> {
    let mut builder = GlobSetBuilder::new();
    for glob in globs {
        let compiled = GlobBuilder::new(&anchored(glob))
            .literal_separator(true)
            .build()
            .map_err(|error| format!("invalid glob \"{glob}\": {}", error.kind()))?;
        builder.add(compiled);
    }
    builder
        .build()
        .map_err(|error| format!("invalid glob: {}", error.kind()))
}

/// Returns `path` below `root` written with `/`, or nothing when it is not valid UTF-8.
fn relative(root: &Path, path: &Path) -> Option<String> {
    let rest = path.strip_prefix(root).ok()?;
    let parts: Option<Vec<&str>> = rest
        .components()
        .map(|part| part.as_os_str().to_str())
        .collect();
    Some(parts?.join("/"))
}

/// Lists the files under `root` that `opts` lets through, sorted, or words why it cannot.
///
/// A file whose path is not valid UTF-8 is left out, as is an entry that cannot be read.
fn walked(root: &str, opts: &WalkOptions) -> Result<Vec<String>, String> {
    // Compile the globs and check the root
    let include = opts
        .include
        .as_deref()
        .filter(|globs| !globs.is_empty())
        .map(set_of)
        .transpose()?;
    let exclude = set_of(opts.exclude.as_deref().unwrap_or_default())?;
    let base = Path::new(root);
    if !base.is_dir() {
        return Err(format!("cannot walk \"{root}\": not a folder"));
    }

    // Set up a walker that reads only the ignore files under the root
    let gitignore = opts.gitignore.unwrap_or(true);
    let mut builder = WalkBuilder::new(base);
    builder
        .standard_filters(false)
        .hidden(!opts.hidden.unwrap_or(false))
        .git_ignore(gitignore)
        .require_git(false)
        .max_depth(opts.max_depth);
    let owned = base.to_path_buf();
    builder.filter_entry(move |entry| {
        entry.depth() == 0
            || relative(&owned, entry.path()).is_none_or(|path| !exclude.is_match(&path))
    });

    // Collect the files that pass the include globs
    let mut found = Vec::new();
    for entry in builder.build().filter_map(Result::ok) {
        if !entry.file_type().is_some_and(|kind| kind.is_file()) {
            continue;
        }
        let Some(path) = relative(base, entry.path()) else {
            continue;
        };
        if include.as_ref().is_none_or(|set| set.is_match(&path)) {
            found.push(path);
        }
    }
    found.sort();
    Ok(found)
}

native_fn! {
    /// Compiles globs into a matcher, or returns nil and a reason.
    pub fn compile(_lua: &Lua, globs: Vec<String>) -> mlua::Result<Result<Handle, String>> {
        Ok(set_of(&globs).map(|set| Handle { set }))
    }
}

native_fn! {
    /// Lists the files under a folder as sorted paths relative to it, or returns nil and a reason.
    pub fn walk(
        _lua: &Lua,
        root: String,
        opts: Option<WalkOptions>,
    ) -> mlua::Result<Result<Vec<String>, String>> {
        let opts = opts.unwrap_or(WalkOptions {
            hidden: None,
            gitignore: None,
            max_depth: None,
            include: None,
            exclude: None,
        });
        Ok(walked(&root, &opts))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Returns a set of the given globs that must compile.
    fn compiled(globs: &[&str]) -> GlobSet {
        let globs: Vec<String> = globs.iter().map(|glob| (*glob).to_owned()).collect();
        set_of(&globs).unwrap()
    }

    /// Returns options that set nothing.
    fn plain() -> WalkOptions {
        WalkOptions {
            hidden: None,
            gitignore: None,
            max_depth: None,
            include: None,
            exclude: None,
        }
    }

    #[test]
    fn set_of_should_match_a_name_with_no_slash_at_any_depth() {
        let set = compiled(&["*.lua"]);
        assert!(set.is_match("a.lua"));
        assert!(set.is_match("x/y/a.lua"));
        assert!(!set.is_match("a.luau"));
    }

    #[test]
    fn set_of_should_keep_a_star_inside_one_folder_when_the_glob_has_a_slash() {
        let set = compiled(&["src/*.rs"]);
        assert!(set.is_match("src/a.rs"));
        assert!(!set.is_match("src/native/a.rs"));
        assert!(!set.is_match("lib/src/a.rs"));
    }

    #[test]
    fn set_of_should_cross_folders_with_a_double_star() {
        let set = compiled(&["src/**/*.rs"]);
        assert!(set.is_match("src/a.rs"));
        assert!(set.is_match("src/native/deep/a.rs"));
    }

    #[test]
    fn set_of_should_match_nothing_for_no_globs() {
        assert!(!compiled(&[]).is_match("a.lua"));
    }

    #[test]
    fn set_of_should_name_the_glob_it_refuses() {
        let reason = set_of(&["[a".to_owned()]).unwrap_err();
        assert!(reason.starts_with("invalid glob \"[a\": "), "{reason}");
    }

    #[test]
    fn relative_should_write_the_path_below_the_root_with_slashes() {
        let path = Path::new("/r/a/b.txt");
        assert_eq!(relative(Path::new("/r"), path), Some("a/b.txt".to_owned()));
    }

    #[test]
    fn walked_should_refuse_a_root_that_is_no_folder() {
        let reason = walked("/no/such/folder", &plain()).unwrap_err();
        assert_eq!(reason, "cannot walk \"/no/such/folder\": not a folder");
    }

    // macOS file systems refuse a name that is not valid UTF-8, so only Linux and FreeBSD run it
    #[cfg(any(target_os = "linux", target_os = "freebsd"))]
    #[test]
    fn walked_should_leave_out_a_file_whose_name_is_not_valid_utf8() {
        use std::ffi::OsStr;
        use std::os::unix::ffi::OsStrExt;

        let dir = assert_fs::TempDir::new().unwrap();
        std::fs::write(dir.path().join("kept.txt"), "").unwrap();
        std::fs::write(dir.path().join(OsStr::from_bytes(b"bad\xff.txt")), "").unwrap();
        let found = walked(dir.path().to_str().unwrap(), &plain()).unwrap();
        assert_eq!(found, vec!["kept.txt".to_owned()]);
    }
}
