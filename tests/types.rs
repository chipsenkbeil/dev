use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;
use std::sync::OnceLock;

use assert_cmd::cargo::cargo_bin_cmd;
use assert_fs::TempDir;
use assert_fs::fixture::{FileWriteStr, PathChild, PathCreateDir};

/// The module that stands for the native handle types, which the LuaLS text keeps in one file.
const HANDLES: &str = "handles";

/// The folder of the types folder that holds the LuaLS files.
const META_FOLDER: &str = "luals/";

/// The line that opens the table of a native module's declaration file.
const NATIVE_TABLE: &str = "return (nil :: any) :: {";

/// The text of every generated file, by path under the types folder.
type Files = BTreeMap<String, String>;

/// The text of every module of one kind, by module path.
type Texts<'a> = BTreeMap<String, &'a str>;

/// The names each kind of file holds, as `(declared, meta)`.
type NameSets = (BTreeSet<String>, BTreeSet<String>);

/// Reads every file below `dir` into `files`, keyed by its path below `root`.
fn read_tree(root: &Path, dir: &Path, files: &mut Files) {
    for entry in fs::read_dir(dir).expect("the types folder should be readable") {
        let path = entry.expect("a directory entry should be readable").path();
        if path.is_dir() {
            read_tree(root, &path, files);
        } else {
            let relative = path
                .strip_prefix(root)
                .expect("a file should sit below the types folder");
            let text = fs::read_to_string(&path).expect("a generated file should be UTF-8");
            files.insert(relative.to_string_lossy().replace('\\', "/"), text);
        }
    }
}

/// The `.luaurc` of the throwaway project, whose `dev` alias makes every run refresh the folder.
const LUAURC: &str = "{ \"aliases\": { \"dev\": \"./.dev/types\" } }\n";

/// A project command that does nothing, so the run only shows what the refresh writes.
const NOOP: &str = "return require(\"@dev/command\")({\n    summary = \"Do nothing\",\n    \
                    remote = false,\n    run = function()\n        return 0\n    end,\n})\n";

/// Writes the types folder of a throwaway project with the built dev, and reads it back.
fn generate() -> Files {
    // Make a throwaway project and data home, which go when they drop, a panic included
    let project = TempDir::new().expect("the project folder should be made");
    let data = TempDir::new().expect("the data home should be made");
    project
        .child(".dev")
        .child("commands")
        .create_dir_all()
        .expect("the project folder should be made");
    project
        .child(".dev")
        .child("commands")
        .child("noop.luau")
        .write_str(NOOP)
        .expect("the command should be written");
    project
        .child(".luaurc")
        .write_str(LUAURC)
        .expect("the .luaurc should be written");

    // Run the command, so the refresh of the run writes the folder
    let output = cargo_bin_cmd!("dev")
        .env_remove("DEV_REMOTE")
        .env_remove("VERBOSE")
        .env("XDG_DATA_HOME", data.path())
        .arg("-C")
        .arg(project.path())
        .arg("noop")
        .current_dir(project.path())
        .output()
        .expect("the built dev should start");
    assert!(
        output.status.success(),
        "the project command failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );

    // Read back what dev wrote
    let types = project.path().join(".dev").join("types");
    let mut files = Files::new();
    read_tree(&types, &types, &mut files);
    files
}

/// Returns the files the refresh of a run writes, made once for every test.
fn generated() -> &'static Files {
    static FILES: OnceLock<Files> = OnceLock::new();
    FILES.get_or_init(generate)
}

#[must_use]
fn is_name_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

/// Returns the identifier that starts `text`, empty when it starts with anything else.
#[must_use]
fn leading_name(text: &str) -> &str {
    text.split(|c: char| !is_name_char(c))
        .next()
        .unwrap_or_default()
}

/// Returns the dotted path that starts `text`, such as `dev.board.core.Card`.
#[must_use]
fn leading_path(text: &str) -> &str {
    text.split(|c: char| !is_name_char(c) && c != '.')
        .next()
        .unwrap_or_default()
}

/// Returns the name a `type` or `export type` line declares.
#[must_use]
fn type_name(line: &str) -> Option<&str> {
    let rest = line
        .strip_prefix("export ")
        .unwrap_or(line)
        .strip_prefix("type ")?;
    Some(leading_name(rest)).filter(|name| !name.is_empty())
}

/// Returns the name of a `function TABLE.name(` line, where `table` is the table the file returns.
#[must_use]
fn function_name<'a>(line: &'a str, table: Option<&str>) -> Option<&'a str> {
    let rest = line
        .strip_prefix("function ")?
        .strip_prefix(table?)?
        .strip_prefix('.')?;
    let name = leading_name(rest);
    rest.strip_prefix(name)?
        .starts_with(['(', '<'])
        .then_some(name)
}

/// Returns the field a line of a table type declares at its top level.
#[must_use]
fn field_name(line: &str) -> Option<&str> {
    let rest = line.strip_prefix("    ")?;
    let rest = rest.strip_prefix("read ").unwrap_or(rest);
    if let Some(quoted) = rest.strip_prefix("[\"") {
        let (name, after) = quoted.split_once("\"]")?;
        return after.starts_with(':').then_some(name);
    }
    let name = leading_name(rest);
    let after = rest.strip_prefix(name)?;
    let after = after.strip_prefix('?').unwrap_or(after);
    (!name.is_empty() && after.starts_with(':')).then_some(name)
}

/// Adds the names a Luau declaration file holds: the module, its functions and its types.
///
/// A native module's members are the fields of its returned table, and its handle types count
/// under `handles`, the module the LuaLS text keeps them in.
fn declared_names(module: &str, source: &str, names: &mut BTreeSet<String>) {
    let native = source.lines().any(|line| line == NATIVE_TABLE);
    let table = source.lines().rev().find_map(|line| {
        line.strip_prefix("return ")
            .filter(|rest| !rest.is_empty() && leading_name(rest) == *rest)
    });
    let types_in = if native { HANDLES } else { module };

    // Walk the lines, tracking the table whose fields they are
    names.insert(module.to_owned());
    let mut open: Option<String> = None;
    for line in source.lines() {
        if line.starts_with('}') {
            open = None;
        } else if line == NATIVE_TABLE {
            open = Some(format!("{module}."));
        } else if let Some(name) = type_name(line) {
            names.insert(format!("{types_in}::{name}"));
            let table_body = line.split_once(" = ").is_some_and(|(_, body)| body == "{");
            open = table_body.then(|| format!("{types_in}::{name}."));
        } else if let Some(name) = function_name(line, table) {
            names.insert(format!("{module}.{name}"));
        } else if let (Some(prefix), Some(field)) = (&open, field_name(line)) {
            names.insert(format!("{prefix}{field}"));
        }
    }
}

/// Returns the scope name of the type a `---@class` or `---@alias` path names.
#[must_use]
fn type_scope(module: &str, path: &str) -> String {
    if module == HANDLES {
        return format!("{HANDLES}::{path}");
    }
    let name = path
        .strip_prefix(module)
        .and_then(|rest| rest.strip_prefix('.'))
        .unwrap_or(path);
    format!("{module}::{name}")
}

/// Adds the names a LuaLS file holds: the module, its functions and its types.
fn meta_names(module: &str, text: &str, names: &mut BTreeSet<String>) {
    if module != HANDLES {
        names.insert(module.to_owned());
    }

    // Walk the annotation lines, tracking the class whose fields they are
    let mut open: Option<String> = None;
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("---@class ") {
            let path = leading_path(rest).strip_prefix("dev.").unwrap_or_default();
            if module != HANDLES && path == module {
                open = Some(format!("{module}."));
            } else {
                let scope = type_scope(module, path);
                open = Some(format!("{scope}."));
                names.insert(scope);
            }
        } else if let Some(rest) = line.strip_prefix("---@alias ") {
            let path = leading_path(rest).strip_prefix("dev.").unwrap_or_default();
            names.insert(type_scope(module, path));
            open = None;
        } else if let Some(rest) = line.strip_prefix("---@field ") {
            let name = rest
                .strip_prefix("[\"")
                .and_then(|quoted| quoted.split_once("\"]"))
                .map_or_else(|| leading_name(rest), |(name, _)| name);
            if let (Some(prefix), false) = (&open, name.is_empty()) {
                names.insert(format!("{prefix}{name}"));
            }
        }
    }
}

/// Collects the names of the Luau declaration files and of the LuaLS files.
///
/// A folder's `init.luau` is the module file of the folder in the declarations, and the LuaLS
/// file of the module that sits beside a folder takes the place of the folder's own `init.lua`.
#[must_use]
fn names_of(files: &Files) -> NameSets {
    let meta: Texts<'_> = files
        .iter()
        .filter_map(|(path, text)| {
            let key = path.strip_prefix(META_FOLDER)?.strip_suffix(".lua")?;
            Some((key.to_owned(), text.as_str()))
        })
        .collect();
    let declared: Texts<'_> = files
        .iter()
        .filter(|(path, _)| !path.starts_with(META_FOLDER))
        .filter_map(|(path, text)| Some((path.strip_suffix(".luau")?.to_owned(), text.as_str())))
        .collect();
    let folder_of = |key: &str| {
        key.strip_suffix("/init")
            .filter(|folder| meta.contains_key(*folder))
            .map(str::to_owned)
    };

    // Read each file under the dotted name of its module
    let mut declared_set = BTreeSet::new();
    for (key, source) in &declared {
        let module = folder_of(key).unwrap_or_else(|| key.clone());
        declared_names(&module.replace('/', "."), source, &mut declared_set);
    }
    let mut meta_set = BTreeSet::new();
    for (key, text) in &meta {
        if folder_of(key).is_none() {
            meta_names(&key.replace('/', "."), text, &mut meta_set);
        }
    }
    (declared_set, meta_set)
}

/// Names each name that only one of the two kinds of file holds.
#[must_use]
fn differences((declared, meta): &NameSets) -> Vec<String> {
    declared
        .difference(meta)
        .map(|name| format!("{name} is only in the .luau declarations"))
        .chain(
            meta.difference(declared)
                .map(|name| format!("{name} is only in the LuaLS files")),
        )
        .collect()
}

#[must_use]
fn files_of(entries: &[(&str, &str)]) -> Files {
    entries
        .iter()
        .map(|(path, text)| ((*path).to_owned(), (*text).to_owned()))
        .collect()
}

#[test]
fn generated_files_should_export_the_same_names() {
    let names = names_of(generated());

    // Expect names of every kind to have been read, so an empty scan cannot pass
    for name in [
        "text.fit",
        "hash.sha256",
        "command::Spec",
        "handles::Process",
    ] {
        assert!(names.0.contains(name), "the declarations lack {name}");
        assert!(names.1.contains(name), "the LuaLS files lack {name}");
    }

    assert_eq!(differences(&names), Vec::<String>::new());
}

#[test]
fn a_function_missing_from_the_luals_text_should_be_named() {
    // Drop the fit field from the LuaLS text of dev.text
    let mut files = generated().clone();
    let text = files
        .get_mut("luals/text.lua")
        .expect("dev should write the LuaLS file of dev.text");
    let kept: Vec<&str> = text
        .lines()
        .filter(|line| !line.starts_with("---@field fit "))
        .collect();

    // Expect the field to have existed, so the drop is real
    assert!(
        kept.len() < text.lines().count(),
        "the fit field should exist"
    );
    *text = kept.join("\n");

    // Expect the one lost function to be named
    assert_eq!(
        differences(&names_of(&files)),
        ["text.fit is only in the .luau declarations"]
    );
}

#[test]
fn differences_should_name_each_name_only_one_file_holds() {
    let declared = "local M = {}\n\
        type Opts = {\n    name: string,\n    size: number,\n}\n\
        function M.keep()\nend\n\
        function M.extra()\nend\n\
        type Both = Other & {\n    hidden: string,\n}\n\
        return M\n";
    let meta = "---@meta\n\
        ---@alias dev.tool.Both any\n\
        ---@class dev.tool.Opts\n---@field name string\n---@field mode string\n\
        ---@class dev.tool\n---@field keep fun()\n---@field lost fun()\n";
    let files = files_of(&[("tool.luau", declared), ("luals/tool.lua", meta)]);

    assert_eq!(
        differences(&names_of(&files)),
        [
            "tool.extra is only in the .luau declarations",
            "tool::Opts.size is only in the .luau declarations",
            "tool.lost is only in the LuaLS files",
            "tool::Opts.mode is only in the LuaLS files",
        ]
    );
}

#[test]
fn names_should_match_native_handles_and_a_folder_init_across_the_two_kinds() {
    let native = "--!strict\nexport type Info = {\n    size: number,\n}\n\
        return (nil :: any) :: {\n    [\"and\"]: (text: string) -> string,\n    \
        stat: (path: string) -> Info,\n}\n";
    let native_meta = "---@meta\n---@class dev.disk\n---@field [\"and\"] fun(text: string): string\n\
        ---@field stat fun(path: string): dev.Info\nlocal M = {}\n\nreturn M\n";
    let handles = "---@meta\n---@class dev.Info\n---@field size number\n";
    let folder = "local M = {}\nfunction M.run()\nend\nreturn M\n";
    let folder_meta = "---@meta\n---@class dev.pkg\n---@field run fun()\nlocal M = {}\n";
    let dropped = "---@meta\n---@class dev.pkg.init\n---@field gone fun()\n";
    let files = files_of(&[
        ("disk.luau", native),
        ("luals/disk.lua", native_meta),
        ("luals/handles.lua", handles),
        ("pkg/init.luau", folder),
        ("luals/pkg.lua", folder_meta),
        ("luals/pkg/init.lua", dropped),
    ]);

    assert_eq!(differences(&names_of(&files)), Vec::<String>::new());
}
