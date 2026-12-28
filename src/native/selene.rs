use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::result::Result as StdResult;
use std::{fs, io};

use full_moon::LuaVersion;
use mlua::{Lua, Table};
use selene_lib::lints::Severity;
use selene_lib::standard_library::{FieldKind, LuaVersionError, StandardLibrary};
use selene_lib::{Checker, CheckerConfig};

use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "selene";

/// The config file at the project root that a call with no config path reads.
const CONFIG_FILE: &str = "selene.toml";

/// The extensions a std file may have beside the config, in the order they are tried.
const STD_EXTENSIONS: [&str; 2] = ["yml", "yaml"];

/// The rule a file that does not parse is reported under.
const PARSE_RULE: &str = "parse_error";

/// The config of a run, whose lint tables hold TOML values.
type Config = CheckerConfig<toml::Value>;

native_struct! {
    /// One thing selene found in a file.
    pub struct Finding {
        /// The path of the file, as the caller gave it.
        pub file: String,
        /// The 1-based line of the finding.
        pub line: usize,
        /// The 1-based column of the finding.
        pub column: usize,
        /// The name of the lint that found it, or `parse_error` for a file that does not parse.
        pub rule: String,
        /// What the lint says is wrong.
        pub message: String,
    }
}

native_struct! {
    /// Options of `check`.
    pub struct CheckOptions {
        /// The config file under the root, `selene.toml` there when missing.
        pub config: Option<String>,
    }
}

/// Creates the `dev.selene` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    check::register(lua, NAME, &table)?;
    Ok(table)
}

/// The config of a run and the folder its std files lie in.
struct Loaded {
    /// The settings the config file holds, or the defaults when there is none.
    config: Config,
    /// The folder of the config file.
    dir: PathBuf,
}

/// Reads the config at `given` under `root`, or `selene.toml` there, which may be missing.
fn load_config(root: &Path, given: Option<&str>) -> StdResult<Loaded, String> {
    let path = root.join(given.unwrap_or(CONFIG_FILE));
    let dir = path.parent().unwrap_or(root).to_path_buf();
    match fs::read_to_string(&path) {
        Ok(text) => {
            let config = toml::from_str::<Config>(&text)
                .map_err(|error| format!("{}: {}", path.display(), error.message()))?;
            Ok(Loaded { config, dir })
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound && given.is_none() => Ok(Loaded {
            config: CheckerConfig::default(),
            dir,
        }),
        Err(error) => Err(format!("cannot read {}: {error}", path.display())),
    }
}

/// Reads the std file of `name` beside the config, or nothing when there is none.
fn std_file(name: &str, dir: &Path) -> StdResult<Option<(PathBuf, String)>, String> {
    if name.contains(['/', '\\']) {
        return Ok(None);
    }
    for extension in STD_EXTENSIONS {
        let path = dir.join(format!("{name}.{extension}"));
        match fs::read_to_string(&path) {
            Ok(text) => return Ok(Some((path, text))),
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(format!("cannot read {}: {error}", path.display())),
        }
    }
    Ok(None)
}

/// Loads one part of a std, a file before a built-in, and extends a file with its `base`.
///
/// `chain` holds the names loaded so far on the way down the bases, so a name met twice is a loop.
fn load_part(
    name: &str,
    dir: &Path,
    chain: &mut Vec<String>,
) -> StdResult<StandardLibrary, String> {
    if chain.iter().any(|seen| seen == name) {
        return Err(format!(
            "std {name} loops through its bases: {} -> {name}",
            chain.join(" -> ")
        ));
    }
    chain.push(name.to_owned());
    let Some((path, text)) = std_file(name, dir)? else {
        return StandardLibrary::from_name(name).ok_or_else(|| {
            let mut built_in: Vec<&str> = StandardLibrary::all_default_standard_libraries()
                .keys()
                .copied()
                .collect();
            built_in.sort_unstable();
            format!(
                "std {name} is no file in {} and not built in, and only {} are",
                dir.display(),
                built_in.join(", ")
            )
        });
    };
    let mut library = serde_yaml::from_str::<StandardLibrary>(&text)
        .map_err(|error| format!("{}: {error}", path.display()))?;
    if let Some(base) = library.base.clone() {
        library.extend(load_part(&base, dir, chain)?);
    }
    Ok(library)
}

/// Loads the std named by `name`, whose parts split on `+` extend the first part in turn.
fn load_std(name: &str, dir: &Path) -> StdResult<StandardLibrary, String> {
    let mut parts = name.split('+');
    let first = parts.next().unwrap_or_default();
    let mut library = load_part(first, dir, &mut Vec::new())?;
    for part in parts {
        library.extend(load_part(part, dir, &mut Vec::new())?);
    }
    Ok(library)
}

/// Fails when a global of `library` names a struct the library does not define.
///
/// selene-lib panics on such a name while it checks a file, so it is refused before.
fn check_structs(library: &StandardLibrary, name: &str) -> StdResult<(), String> {
    let fields = library
        .globals
        .values()
        .chain(library.structs.values().flat_map(BTreeMap::values));
    let missing = fields
        .into_iter()
        .find_map(|field| match &field.field_kind {
            FieldKind::Struct(strukt) if !library.structs.contains_key(strukt) => Some(strukt),
            _ => None,
        });
    match missing {
        Some(strukt) => Err(format!(
            "std {name} names struct {strukt}, which it does not define"
        )),
        None => Ok(()),
    }
}

/// Returns the Lua version of `library`, or an error naming the first version dev cannot parse.
fn version_of(library: &StandardLibrary) -> StdResult<LuaVersion, String> {
    let (version, errors) = library.lua_version();
    match errors.first() {
        None => Ok(version),
        Some(LuaVersionError::FeatureNotEnabled(name)) => {
            Err(format!("Lua version {name} is not built into dev"))
        }
        Some(LuaVersionError::Unknown(name)) => Err(format!("Lua version {name} is unknown")),
    }
}

/// Finds the 1-based line and column of byte `offset` in `text`, counting columns in characters.
#[must_use]
fn locate(text: &str, offset: usize) -> (usize, usize) {
    let head = text.get(..offset).unwrap_or_default();
    let line = head.matches('\n').count() + 1;
    let tail = head.rsplit('\n').next().unwrap_or(head);
    (line, tail.chars().count() + 1)
}

/// Joins the lines of `text` into one, so a message stays a single line.
#[must_use]
fn one_line(text: &str) -> String {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Runs the lints on one file, with a parse error as the only finding when it does not parse.
fn check_file(
    checker: &Checker<toml::Value>,
    version: LuaVersion,
    root: &Path,
    file: &str,
) -> StdResult<Vec<Finding>, String> {
    // Read the file
    let path = root.join(file);
    let text = fs::read_to_string(&path)
        .map_err(|error| format!("cannot read {}: {error}", path.display()))?;

    // Parse it, with the parse error as the one finding when it fails
    let ast = match full_moon::parse_fallible(&text, version).into_result() {
        Ok(ast) => ast,
        Err(errors) => {
            let (line, column) = errors
                .first()
                .map_or((1, 1), |error| locate(&text, error.range().0.bytes()));
            let message = errors
                .first()
                .map_or_else(String::new, |error| one_line(&error.error_message()));
            return Ok(vec![Finding {
                file: file.to_owned(),
                line,
                column,
                rule: PARSE_RULE.to_owned(),
                message,
            }]);
        }
    };

    // Run the lints and turn each diagnostic into a finding
    let mut found = checker.test_on(&ast);
    found.sort_by_key(|item| item.diagnostic.start_position());
    Ok(found
        .into_iter()
        .filter(|item| item.severity != Severity::Allow)
        .map(|item| {
            let start = usize::try_from(item.diagnostic.primary_label.range.0).unwrap_or_default();
            let (line, column) = locate(&text, start);
            Finding {
                file: file.to_owned(),
                line,
                column,
                rule: item.diagnostic.code.to_owned(),
                message: one_line(&item.diagnostic.message),
            }
        })
        .collect())
}

/// Checks `files` under `root` with the config at `given`, or fails with a line naming what broke.
fn run(root: &Path, files: &[String], given: Option<&str>) -> StdResult<Vec<Finding>, String> {
    let Loaded { config, dir } = load_config(root, given)?;
    let library = load_std(config.std(), &dir)?;
    check_structs(&library, config.std())?;
    let version = version_of(&library)?;
    let checker = Checker::new(config, library).map_err(|error| error.to_string())?;
    let mut findings = Vec::new();
    for file in files {
        findings.extend(check_file(&checker, version, root, file)?);
    }
    Ok(findings)
}

native_fn! {
    /// Checks Lua files with the selene lints built into dev, as the selene tool does.
    ///
    /// Each file in `files` is read from `root` and may be a path relative to it. `opts.config` is
    /// the path of the config file under `root`, which fails when it is missing. With no
    /// `opts.config` the config is `selene.toml` there, and an absent file means the defaults. A
    /// std named in the config is read as `NAME.yml` or `NAME.yaml` beside the config before the
    /// built-in names `lua51`, `lua52`, `lua53` and `luau`, and the config's `exclude` does not
    /// apply. Returns every finding, warnings included, or `nil` and a line naming the config, std
    /// or file that did not load.
    ///
    /// # Errors
    ///
    /// Returns the Lua error when the findings cannot be built.
    pub fn check(
        _lua: &Lua,
        root: String,
        files: Vec<String>,
        opts: Option<CheckOptions>,
    ) -> mlua::Result<StdResult<Vec<Finding>, String>> {
        let config = opts.and_then(|opts| opts.config);
        Ok(run(Path::new(&root), &files, config.as_deref()).map_err(|error| one_line(&error)))
    }
}

#[cfg(test)]
mod tests {
    use assert_fs::TempDir;
    use assert_fs::prelude::*;

    use super::*;

    /// Returns a project folder holding the files given as `(name, text)`.
    fn project(files: &[(&str, &str)]) -> TempDir {
        let dir = TempDir::new().unwrap();
        for (name, text) in files {
            dir.child(name).write_str(text).unwrap();
        }
        dir
    }

    /// Returns the rules `findings` name, in order.
    #[must_use]
    fn rules(findings: &[Finding]) -> Vec<&str> {
        findings
            .iter()
            .map(|finding| finding.rule.as_str())
            .collect()
    }

    #[test]
    fn load_config_should_default_to_lua51_when_selene_toml_is_missing() {
        let dir = project(&[]);
        let loaded = load_config(dir.path(), None).unwrap();
        assert_eq!(loaded.config.std(), "lua51");
        assert_eq!(loaded.dir, dir.path());
    }

    #[test]
    fn load_config_should_fail_for_a_config_path_that_is_missing() {
        let dir = project(&[]);
        let error = load_config(dir.path(), Some("other.toml")).err().unwrap();
        assert!(error.contains("other.toml"), "{error}");
    }

    #[test]
    fn load_config_should_name_a_file_that_does_not_parse() {
        let dir = project(&[("selene.toml", "std = [")]);
        let error = load_config(dir.path(), None).err().unwrap();
        assert!(error.contains("selene.toml"), "{error}");
    }

    #[test]
    fn load_config_should_refuse_an_unknown_key() {
        let dir = project(&[("selene.toml", "colour = 1\n")]);
        let error = load_config(dir.path(), None).err().unwrap();
        assert!(error.contains("colour"), "{error}");
    }

    #[test]
    fn load_std_should_read_a_file_before_a_built_in_and_extend_it_with_its_base() {
        let dir = project(&[
            (
                "love.yml",
                "base: luajit\nglobals:\n  love:\n    any: true\n",
            ),
            (
                "luajit.yml",
                "base: lua51\nglobals:\n  jit:\n    any: true\n",
            ),
        ]);
        let library = load_std("love", dir.path()).unwrap();
        for name in ["love", "jit", "print"] {
            assert!(library.find_global(&[name]).is_some(), "{name}");
        }
    }

    #[test]
    fn load_std_should_read_a_file_named_like_a_built_in_in_place_of_it() {
        let dir = project(&[("lua51.yml", "globals:\n  shadow:\n    any: true\n")]);
        let library = load_std("lua51", dir.path()).unwrap();
        assert!(library.find_global(&["shadow"]).is_some());
        assert!(library.find_global(&["print"]).is_none());
    }

    #[test]
    fn run_should_read_std_files_from_the_folder_of_the_config() {
        let dir = project(&[
            ("conf/lint.toml", "std = \"x\"\n"),
            (
                "conf/x.yml",
                "base: lua51\nglobals:\n  gadget:\n    any: true\n",
            ),
            ("a.lua", "print(gadget)\n"),
        ]);
        let found = run(dir.path(), &["a.lua".to_owned()], Some("conf/lint.toml")).unwrap();
        assert!(found.is_empty(), "{:?}", rules(&found));
        dir.child("conf/lint.toml")
            .write_str("std = \"y\"\n")
            .unwrap();
        dir.child("y.yml").write_str("base: lua51\n").unwrap();
        let error = run(dir.path(), &["a.lua".to_owned()], Some("conf/lint.toml"))
            .err()
            .unwrap();
        assert!(error.contains("std y"), "{error}");
    }

    #[test]
    fn run_should_fail_for_a_std_that_names_a_struct_it_does_not_define() {
        let dir = project(&[
            ("selene.toml", "std = \"s\"\n"),
            ("s.yml", "base: lua51\nglobals:\n  foo:\n    struct: Foo\n"),
            ("a.lua", "print(foo.x)\n"),
        ]);
        let error = run(dir.path(), &["a.lua".to_owned()], None).err().unwrap();
        assert!(error.contains("struct Foo"), "{error}");
    }

    #[test]
    fn run_should_order_findings_by_position_rather_than_by_rule() {
        let dir = project(&[("a.lua", "local x = 1\nprint(nope)\n")]);
        let found = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert_eq!(rules(&found), ["unused_variable", "undefined_variable"]);
    }

    #[test]
    fn load_std_should_read_a_yaml_extension_too() {
        let dir = project(&[("extra.yaml", "globals:\n  extra:\n    any: true\n")]);
        let library = load_std("extra", dir.path()).unwrap();
        assert!(library.find_global(&["extra"]).is_some());
    }

    #[test]
    fn load_std_should_let_a_removed_global_beat_the_base_that_declares_it() {
        let dir = project(&[(
            "strict.yml",
            "base: lua51\nglobals:\n  print:\n    removed: true\n",
        )]);
        let library = load_std("strict", dir.path()).unwrap();
        assert!(library.find_global(&["print"]).is_none());
        assert!(library.find_global(&["pairs"]).is_some());
    }

    #[test]
    fn load_std_should_extend_the_first_part_with_each_later_one() {
        let dir = project(&[("extra.yml", "globals:\n  extra:\n    any: true\n")]);
        let library = load_std("lua51+extra", dir.path()).unwrap();
        assert!(library.find_global(&["extra"]).is_some());
        assert!(library.find_global(&["print"]).is_some());
    }

    #[test]
    fn load_std_should_fail_for_a_part_with_no_file_and_no_built_in() {
        let dir = project(&[]);
        let error = load_std("lua51+nothing", dir.path()).err().unwrap();
        assert!(error.contains("nothing"), "{error}");
    }

    #[test]
    fn load_std_should_not_look_for_a_file_outside_the_config_folder() {
        let dir = project(&[("x.yml", "globals: {}\n")]);
        let error = load_std("../x", dir.path()).err().unwrap();
        assert!(error.contains("../x"), "{error}");
    }

    #[test]
    fn load_std_should_fail_for_a_base_chain_that_loops() {
        let dir = project(&[("a.yml", "base: b\n"), ("b.yml", "base: a\n")]);
        let error = load_std("a", dir.path()).err().unwrap();
        assert!(error.contains("loops"), "{error}");
        assert!(error.contains("a -> b -> a"), "{error}");
    }

    #[test]
    fn load_std_should_name_a_std_file_that_does_not_parse() {
        let dir = project(&[("bad.yml", "globals: [")]);
        let error = load_std("bad", dir.path()).err().unwrap();
        assert!(error.contains("bad.yml"), "{error}");
    }

    #[test]
    fn run_should_report_an_unused_local_with_its_line_and_column() {
        let dir = project(&[("a.lua", "local used = 1\nlocal unused = used\n")]);
        let findings = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert_eq!(rules(&findings), ["unused_variable"]);
        assert_eq!((findings[0].line, findings[0].column), (2, 7));
        assert_eq!(findings[0].file, "a.lua");
    }

    #[test]
    fn run_should_report_nothing_for_a_lint_the_config_allows() {
        let dir = project(&[
            ("selene.toml", "[lints]\nunused_variable = \"allow\"\n"),
            ("a.lua", "local unused = 1\n"),
        ]);
        let findings = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert!(findings.is_empty(), "{:?}", rules(&findings));
    }

    #[test]
    fn run_should_check_a_listed_file_the_exclude_globs_match() {
        let dir = project(&[
            ("selene.toml", "exclude = [\"*.lua\"]\n"),
            ("a.lua", "local unused = 1\n"),
        ]);
        let findings = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert_eq!(rules(&findings), ["unused_variable"]);
    }

    #[test]
    fn run_should_report_a_global_outside_lua51_as_undefined_by_default() {
        let dir = project(&[("a.lua", "print(bit32)\n")]);
        let findings = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert_eq!(rules(&findings), ["undefined_variable"]);
    }

    #[test]
    fn run_should_report_a_file_that_does_not_parse_as_one_finding() {
        let dir = project(&[("a.lua", "local = 1\n")]);
        let findings = run(dir.path(), &["a.lua".to_owned()], None).unwrap();
        assert_eq!(rules(&findings), [PARSE_RULE]);
        assert_eq!(findings[0].line, 1);
    }

    #[test]
    fn run_should_fail_for_a_file_that_cannot_be_read() {
        let dir = project(&[]);
        let error = run(dir.path(), &["gone.lua".to_owned()], None)
            .err()
            .unwrap();
        assert!(error.contains("gone.lua"), "{error}");
    }

    #[test]
    fn locate_should_count_columns_in_characters() {
        assert_eq!(locate("é = 1\nlocal é\n", 15), (2, 8));
    }
}
