use std::path::PathBuf;

use mlua::{Lua, Table};

use crate::native_fn;

/// Name of this module under `dev`.
pub const NAME: &str = "dirs";

/// The folders dev keeps its files in.
#[derive(Debug, PartialEq, Eq)]
struct Dirs {
    /// The home folder.
    home: PathBuf,
    /// The folder for settings.
    config: PathBuf,
    /// The folder for files a program keeps.
    data: PathBuf,
    /// The folder for files a program can rebuild.
    cache: PathBuf,
    /// The folder for state that outlives a run.
    state: PathBuf,
    /// The folder for files that last one login, when the host has one.
    runtime: Option<PathBuf>,
}

/// Creates the `dev.dirs` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    home::register(lua, NAME, &table)?;
    config::register(lua, NAME, &table)?;
    data::register(lua, NAME, &table)?;
    cache::register(lua, NAME, &table)?;
    state::register(lua, NAME, &table)?;
    runtime::register(lua, NAME, &table)?;
    Ok(table)
}

/// Finds the folders by the XDG rules, reading each variable through `var`.
///
/// A variable counts only when it holds an absolute path, as the XDG rules say.
#[cfg(unix)]
fn resolve(var: &dyn Fn(&str) -> Option<String>, home: PathBuf) -> Dirs {
    let absolute = |name: &str| {
        var(name)
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
    };
    let folder =
        |name: &str, under_home: &str| absolute(name).unwrap_or_else(|| home.join(under_home));
    Dirs {
        config: folder("XDG_CONFIG_HOME", ".config"),
        data: folder("XDG_DATA_HOME", ".local/share"),
        cache: folder("XDG_CACHE_HOME", ".cache"),
        state: folder("XDG_STATE_HOME", ".local/state"),
        runtime: absolute("XDG_RUNTIME_DIR"),
        home,
    }
}

/// Finds the folders for this host.
///
/// dev never writes its own process environment, so the XDG variables are read through the overlay
/// that `dev.os.setenv` writes, which etcetera cannot see. etcetera finds the home folder when
/// `HOME` holds none.
#[cfg(unix)]
fn locate() -> Result<Dirs, String> {
    use crate::overlay;

    let home = match overlay::get("HOME").filter(|text| !text.is_empty()) {
        Some(text) => PathBuf::from(text),
        None => etcetera::home_dir().map_err(|error| error.to_string())?,
    };
    Ok(resolve(&overlay::get, home))
}

/// Finds the Known Folders of this account.
///
/// Windows has no state or runtime folder, so state goes to the local application data folder and
/// there is no runtime folder.
#[cfg(windows)]
fn locate() -> Result<Dirs, String> {
    use etcetera::base_strategy::{BaseStrategy, choose_base_strategy};

    let base = choose_base_strategy().map_err(|error| error.to_string())?;
    Ok(Dirs {
        home: base.home_dir().to_path_buf(),
        config: base.config_dir(),
        data: base.data_dir(),
        cache: base.cache_dir(),
        state: base.state_dir().unwrap_or_else(|| base.cache_dir()),
        runtime: base.runtime_dir(),
    })
}

/// Turns a folder into the text Luau gets, raising when it is not UTF-8.
fn text_of(path: PathBuf) -> mlua::Result<String> {
    path.into_os_string()
        .into_string()
        .map_err(|_| mlua::Error::runtime("a folder path is not valid UTF-8"))
}

/// Finds the folders, raising in Luau when the home folder cannot be found.
fn found() -> mlua::Result<Dirs> {
    locate().map_err(|reason| mlua::Error::runtime(format!("cannot find the folders: {reason}")))
}

/// Finds the data folder for Rust callers, by the same rule `dev.dirs.data` answers with.
pub(crate) fn data_dir() -> Result<PathBuf, String> {
    locate().map(|dirs| dirs.data)
}

/// Finds the home folder for Rust callers, by the same rule `dev.dirs.home` answers with.
pub(crate) fn home_dir() -> Result<PathBuf, String> {
    locate().map(|dirs| dirs.home)
}

native_fn! {
    /// Returns the home folder.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or is not UTF-8.
    pub fn home(_lua: &Lua) -> mlua::Result<String> {
        text_of(found()?.home)
    }
}

native_fn! {
    /// Returns the config folder: `XDG_CONFIG_HOME`, else `~/.config`.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or the path is not UTF-8.
    pub fn config(_lua: &Lua) -> mlua::Result<String> {
        text_of(found()?.config)
    }
}

native_fn! {
    /// Returns the data folder: `XDG_DATA_HOME`, else `~/.local/share`.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or the path is not UTF-8.
    pub fn data(_lua: &Lua) -> mlua::Result<String> {
        text_of(found()?.data)
    }
}

native_fn! {
    /// Returns the cache folder: `XDG_CACHE_HOME`, else `~/.cache`.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or the path is not UTF-8.
    pub fn cache(_lua: &Lua) -> mlua::Result<String> {
        text_of(found()?.cache)
    }
}

native_fn! {
    /// Returns the state folder: `XDG_STATE_HOME`, else `~/.local/state`.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or the path is not UTF-8.
    pub fn state(_lua: &Lua) -> mlua::Result<String> {
        text_of(found()?.state)
    }
}

native_fn! {
    /// Returns the runtime folder, or `nil` when the host sets none.
    ///
    /// # Errors
    ///
    /// Raises when the home folder cannot be found or the path is not UTF-8.
    pub fn runtime(_lua: &Lua) -> mlua::Result<Option<String>> {
        found()?.runtime.map(text_of).transpose()
    }
}

#[cfg(all(test, unix))]
mod tests {
    use std::collections::HashMap;

    use super::*;

    /// Resolves the folders of `/home/u` with only `vars` set.
    fn with(vars: &[(&str, &str)]) -> Dirs {
        let map: HashMap<String, String> = vars
            .iter()
            .map(|(name, value)| ((*name).to_owned(), (*value).to_owned()))
            .collect();
        resolve(&|name| map.get(name).cloned(), PathBuf::from("/home/u"))
    }

    #[test]
    fn resolve_should_default_each_folder_under_home() {
        let dirs = with(&[]);
        assert_eq!(dirs.config, PathBuf::from("/home/u/.config"));
        assert_eq!(dirs.data, PathBuf::from("/home/u/.local/share"));
        assert_eq!(dirs.cache, PathBuf::from("/home/u/.cache"));
        assert_eq!(dirs.state, PathBuf::from("/home/u/.local/state"));
        assert_eq!(dirs.runtime, None);
        assert_eq!(dirs.home, PathBuf::from("/home/u"));
    }

    #[test]
    fn resolve_should_take_an_absolute_variable_as_given() {
        let dirs = with(&[
            ("XDG_CONFIG_HOME", "/c"),
            ("XDG_DATA_HOME", "/d"),
            ("XDG_CACHE_HOME", "/k"),
            ("XDG_STATE_HOME", "/s"),
            ("XDG_RUNTIME_DIR", "/r"),
        ]);
        assert_eq!(dirs.config, PathBuf::from("/c"));
        assert_eq!(dirs.data, PathBuf::from("/d"));
        assert_eq!(dirs.cache, PathBuf::from("/k"));
        assert_eq!(dirs.state, PathBuf::from("/s"));
        assert_eq!(dirs.runtime, Some(PathBuf::from("/r")));
    }

    #[test]
    fn resolve_should_ignore_a_relative_or_empty_variable() {
        let dirs = with(&[
            ("XDG_CONFIG_HOME", "config"),
            ("XDG_STATE_HOME", ""),
            ("XDG_RUNTIME_DIR", "run"),
        ]);
        assert_eq!(dirs.config, PathBuf::from("/home/u/.config"));
        assert_eq!(dirs.state, PathBuf::from("/home/u/.local/state"));
        assert_eq!(dirs.runtime, None);
    }
}
