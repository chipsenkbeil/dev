use std::fs;
use std::path::{Component, Path, PathBuf};

use serde_json::Value;

use crate::{Error, Result};

/// Prefix of a require name served from the embedded tree.
pub const DEV_ALIAS: &str = "@dev/";

/// Name of the file that holds a folder's aliases.
const CONFIG_NAME: &str = ".luaurc";

/// Alias that names the requiring module itself, whatever a `.luaurc` says.
const SELF_ALIAS: &str = "self";

/// Where a require name points before any file is probed.
#[derive(Debug, PartialEq, Eq)]
pub enum Target {
    /// A module of the embedded tree, named by the part after `@dev/`.
    Dev(String),
    /// A path on disk without its `.luau` suffix, for a file or a folder with an `init.luau`.
    Disk(PathBuf),
}

/// What kind of file a require runs in.
#[derive(Debug)]
enum Kind {
    /// A chunk with no file, whose folder is the working folder.
    Chunk,
    /// An `init.luau`, which stands for its own folder.
    Init,
    /// Any other file, named by its stem.
    Module(String),
}

/// The Luau file a require runs in, which decides what `./`, `../` and `@self` name.
#[derive(Debug)]
pub struct Requirer {
    /// Folder the requiring file sits in.
    folder: PathBuf,
    /// What kind of file the require runs in.
    kind: Kind,
}

impl Requirer {
    /// Returns the requirer for a chunk with no file, which stands in `folder`.
    #[must_use]
    pub fn chunk(folder: PathBuf) -> Self {
        Self {
            folder,
            kind: Kind::Chunk,
        }
    }

    /// Returns the requirer for the Luau file at `path`.
    #[must_use]
    pub fn file(path: &Path) -> Self {
        let folder = match path.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => parent,
            _ => Path::new("."),
        };
        let kind = match path.file_stem().and_then(|stem| stem.to_str()) {
            Some("init") => Kind::Init,
            Some(stem) => Kind::Module(stem.to_owned()),
            None => Kind::Chunk,
        };
        Self {
            folder: std::path::absolute(folder).unwrap_or_else(|_| folder.to_path_buf()),
            kind,
        }
    }

    /// Returns the folder `./x` is joined to, which for an `init.luau` is the parent of its own
    /// folder.
    fn relative_base(&self) -> &Path {
        match self.kind {
            Kind::Init => self.folder.parent().unwrap_or(&self.folder),
            Kind::Chunk | Kind::Module(_) => &self.folder,
        }
    }

    /// Returns the folder `@self/x` is joined to, which is the module's own path.
    fn self_base(&self) -> PathBuf {
        match &self.kind {
            Kind::Module(stem) => self.folder.join(stem),
            Kind::Chunk | Kind::Init => self.folder.clone(),
        }
    }
}

/// Resolves require `name` the way Luau's require-by-string does, from the file `requirer`.
///
/// `@dev/NAME` is built in. `./x` and `../x` are relative to the requirer's folder, or to the
/// parent of that folder for an `init.luau`. `@self/x` is inside the requiring module. Any other
/// `@alias/x` goes through the nearest `.luaurc` that defines the alias, searching from the
/// requirer's folder upward, or from the parent of that folder for an `init.luau`, which never
/// reads the `.luaurc` in its own folder. Every path folds its `..` lexically.
///
/// # Errors
///
/// Returns one sentence naming the Luau form to use for a dotted or bare name, and a sentence
/// naming the alias or the `.luaurc` when an alias does not resolve.
pub fn resolve(name: &str, requirer: &Requirer) -> Result<Target> {
    if let Some(rest) = name.strip_prefix(DEV_ALIAS) {
        return Ok(Target::Dev(rest.to_owned()));
    }
    if name.starts_with("./") || name.starts_with("../") {
        return Ok(Target::Disk(normalize(
            &requirer.relative_base().join(name),
        )));
    }
    if let Some(alias) = name.strip_prefix('@') {
        let (alias, rest) = alias.split_once('/').unwrap_or((alias, ""));
        if alias == "dev" {
            return Err(Error::Message(format!(
                "The require name \"{name}\" names no module, so write \"@dev/NAME\"."
            )));
        }
        let base = if alias.eq_ignore_ascii_case(SELF_ALIAS) {
            requirer.self_base()
        } else {
            alias_folder(alias, requirer.relative_base(), &mut Vec::new())?
        };
        return Ok(Target::Disk(normalize(&base.join(rest))));
    }
    let path = name.replace('.', "/");
    Err(Error::Message(match name.strip_prefix("dev.") {
        Some(rest) => format!(
            "The require name \"{name}\" is the dotted form, so write \"@dev/{}\".",
            rest.replace('.', "/")
        ),
        None => format!(
            "The require name \"{name}\" is not a Luau path, so write \"./{path}\" for a file \
             beside this one, or \"@lib/{path}\" through a .luaurc alias."
        ),
    }))
}

/// Folds `.` and `..` out of `path` without touching the disk, as Luau does.
fn normalize(path: &Path) -> PathBuf {
    let mut parts: Vec<Component<'_>> = Vec::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => match parts.last() {
                Some(Component::Normal(_)) => {
                    parts.pop();
                }
                Some(Component::RootDir | Component::Prefix(_)) => {}
                _ => parts.push(part),
            },
            _ => parts.push(part),
        }
    }
    parts.iter().collect()
}

/// Returns the folder `alias` stands for in the nearest `.luaurc` at or above `start` that defines
/// it, with `seen` holding the aliases of the chain so far.
fn alias_folder(alias: &str, start: &Path, seen: &mut Vec<String>) -> Result<PathBuf> {
    let wanted = alias.to_ascii_lowercase();
    if seen.contains(&wanted) {
        return Err(Error::Message(format!(
            "The alias \"@{alias}\" leads back to itself through other aliases."
        )));
    }
    seen.push(wanted);
    for dir in start.ancestors() {
        let config = dir.join(CONFIG_NAME);
        let Ok(text) = fs::read_to_string(&config) else {
            continue;
        };
        let parsed: Value = serde_json::from_str(&drop_trailing_commas(&strip_comments(&text)))
            .map_err(|error| {
                Error::Message(format!(
                    "The file {} is not valid JSON: {error}.",
                    config.display()
                ))
            })?;
        let target = parsed
            .get("aliases")
            .and_then(Value::as_object)
            .and_then(|aliases| {
                aliases
                    .iter()
                    .find(|(key, _)| key.eq_ignore_ascii_case(alias))
            })
            .and_then(|(_, value)| value.as_str());
        if let Some(target) = target {
            return alias_target(target, dir, seen);
        }
    }
    Err(Error::Message(format!(
        "No .luaurc at or above {} defines the alias \"@{alias}\".",
        start.display()
    )))
}

/// Returns the folder an alias value names, which is relative to the `.luaurc` folder `dir` or
/// starts with another alias that `dir` or a folder above it defines.
fn alias_target(target: &str, dir: &Path, seen: &mut Vec<String>) -> Result<PathBuf> {
    match target.strip_prefix('@') {
        Some(chained) => {
            let (next, rest) = chained.split_once('/').unwrap_or((chained, ""));
            Ok(normalize(&alias_folder(next, dir, seen)?.join(rest)))
        }
        None => Ok(normalize(&dir.join(target))),
    }
}

/// Removes the `//` and `/* */` comments of a `.luaurc`, which Luau allows beside its JSON.
fn strip_comments(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    let mut in_string = false;
    let mut escaped = false;
    while let Some(c) = chars.next() {
        if in_string {
            out.push(c);
            in_string = escaped || c != '"';
            escaped = !escaped && c == '\\';
            continue;
        }
        match (c, chars.peek()) {
            ('/', Some('/')) => while chars.next_if(|&next| next != '\n').is_some() {},
            ('/', Some('*')) => {
                chars.next();
                let mut last = ' ';
                for next in chars.by_ref() {
                    if last == '*' && next == '/' {
                        break;
                    }
                    last = next;
                }
                out.push(' ');
            }
            _ => {
                in_string = c == '"';
                out.push(c);
            }
        }
    }
    out
}

/// Removes each comma that only precedes a closing `}` or `]`, which Luau allows in a `.luaurc`.
fn drop_trailing_commas(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_string = false;
    let mut escaped = false;
    for (at, c) in text.char_indices() {
        if in_string {
            out.push(c);
            in_string = escaped || c != '"';
            escaped = !escaped && c == '\\';
            continue;
        }
        let ahead = text.get(at + 1..).unwrap_or("").trim_start().chars().next();
        if c == ',' && matches!(ahead, Some('}' | ']')) {
            continue;
        }
        in_string = c == '"';
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tree(label: &str, files: &[(&str, &str)]) -> PathBuf {
        let root = std::env::temp_dir().join(format!("dev-resolve-{}-{label}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        for (path, text) in files {
            let file = root.join(path);
            fs::create_dir_all(file.parent().unwrap()).unwrap();
            fs::write(file, text).unwrap();
        }
        root
    }

    fn disk(path: &str) -> Target {
        Target::Disk(PathBuf::from(path))
    }

    #[test]
    fn resolve_should_serve_a_dev_name_built_in() {
        let target = resolve("@dev/board/store", &Requirer::chunk("/nowhere".into())).unwrap();
        assert_eq!(target, Target::Dev("board/store".to_owned()));
    }

    #[test]
    fn resolve_should_join_a_relative_name_to_the_requirer_folder() {
        let target = resolve("./x", &Requirer::file(Path::new("/a/b/f.luau"))).unwrap();
        assert_eq!(target, disk("/a/b/x"));
    }

    #[test]
    fn resolve_should_fold_dotdot_lexically() {
        let requirer = Requirer::file(Path::new("/a/b/f.luau"));
        assert_eq!(resolve("../x", &requirer).unwrap(), disk("/a/x"));
        assert_eq!(
            resolve("./c/../../y/./z", &requirer).unwrap(),
            disk("/a/y/z")
        );
        assert_eq!(resolve("../../../x", &requirer).unwrap(), disk("/x"));
    }

    #[test]
    fn resolve_should_join_a_relative_name_of_an_init_to_its_folders_parent() {
        let requirer = Requirer::file(Path::new("/a/b/init.luau"));
        assert_eq!(resolve("./y", &requirer).unwrap(), disk("/a/y"));
        assert_eq!(resolve("../y", &requirer).unwrap(), disk("/y"));
    }

    #[test]
    fn resolve_should_name_the_folder_of_an_init_with_self() {
        let requirer = Requirer::file(Path::new("/a/b/init.luau"));
        assert_eq!(resolve("@self/x", &requirer).unwrap(), disk("/a/b/x"));
        assert_eq!(resolve("@Self/x/y", &requirer).unwrap(), disk("/a/b/x/y"));
        assert_eq!(resolve("@self", &requirer).unwrap(), disk("/a/b"));
    }

    #[test]
    fn resolve_should_name_the_module_itself_with_self_in_a_plain_file() {
        let requirer = Requirer::file(Path::new("/a/b/f.luau"));
        assert_eq!(resolve("@self/x", &requirer).unwrap(), disk("/a/b/f/x"));
    }

    #[test]
    fn resolve_should_not_let_a_luaurc_override_self() {
        let root = tree(
            "self",
            &[(".luaurc", r#"{"aliases":{"self":"far"}}"#), ("f.luau", "")],
        );
        let target = resolve("@self/x", &Requirer::file(&root.join("f.luau"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("f/x")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_refuse_a_dotted_dev_name_with_the_at_form() {
        let message = resolve("dev.board.store", &Requirer::chunk("/a".into()))
            .unwrap_err()
            .to_string();
        assert!(message.contains("\"@dev/board/store\""), "{message}");
    }

    #[test]
    fn resolve_should_refuse_a_bare_name_with_the_relative_form() {
        let message = resolve("myproj.checks", &Requirer::chunk("/a".into()))
            .unwrap_err()
            .to_string();
        assert!(message.contains("\"./myproj/checks\""), "{message}");
        assert!(message.contains("\"@lib/myproj/checks\""), "{message}");
    }

    #[test]
    fn resolve_should_use_the_nearest_luaurc_that_defines_the_alias() {
        let root = tree(
            "nearest",
            &[
                (".luaurc", r#"{"aliases":{"lib":"far"}}"#),
                ("a/.luaurc", r#"{"aliases":{"Lib":"near"}}"#),
                ("a/b/f.luau", ""),
            ],
        );
        let target = resolve("@lib/x", &Requirer::chunk(root.join("a/b"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("a/near/x")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_start_the_alias_search_of_an_init_at_its_folders_parent() {
        let root = tree(
            "init-alias",
            &[
                ("a/.luaurc", r#"{"aliases":{"lib":"far"}}"#),
                ("a/b/.luaurc", r#"{"aliases":{"lib":"near","only":"own"}}"#),
                ("a/b/init.luau", ""),
                ("a/b/f.luau", ""),
            ],
        );
        let init = Requirer::file(&root.join("a/b/init.luau"));
        let plain = Requirer::file(&root.join("a/b/f.luau"));
        assert_eq!(
            resolve("@lib/x", &init).unwrap(),
            Target::Disk(root.join("a/far/x"))
        );
        assert_eq!(
            resolve("@lib/x", &plain).unwrap(),
            Target::Disk(root.join("a/b/near/x"))
        );
        let message = resolve("@only/x", &init).unwrap_err().to_string();
        assert!(message.contains("\"@only\""), "{message}");
        assert_eq!(
            resolve("@only/x", &plain).unwrap(),
            Target::Disk(root.join("a/b/own/x"))
        );
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_inherit_an_alias_from_a_parent_luaurc() {
        let root = tree(
            "inherit",
            &[
                (".luaurc", r#"{"aliases":{"lib":"far"}}"#),
                ("a/.luaurc", r#"{"lint":{}}"#),
                ("a/f.luau", ""),
                ("x", ""),
            ],
        );
        let target = resolve("@lib/x", &Requirer::chunk(root.join("a"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("far/x")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_name_an_alias_no_luaurc_defines() {
        let root = tree("missing", &[("a/f.luau", ""), ("b", "")]);
        let message = resolve("@nope/x", &Requirer::chunk(root.join("a")))
            .unwrap_err()
            .to_string();
        assert!(message.contains("\"@nope\""), "{message}");
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_read_a_luaurc_with_comments_and_trailing_commas() {
        let text = "{\n  // the library\n  \"aliases\": {\n    /* a path with // inside */\n    \
                    \"lib\": \"mods//x\", // note\n    \"b\": \"b\\\",}\",\n  },\n}\n";
        let root = tree("jsonc", &[(".luaurc", text), ("a/f.luau", "")]);
        let target = resolve("@lib/y", &Requirer::chunk(root.join("a"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("mods/x/y")));
        let target = resolve("@b/y", &Requirer::chunk(root.join("a"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("b\",}/y")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_name_the_alias_folder_for_a_bare_alias() {
        let root = tree(
            "bare",
            &[
                (".luaurc", r#"{"aliases":{"lib":"./mods"}}"#),
                ("a/f.luau", ""),
            ],
        );
        let target = resolve("@lib", &Requirer::chunk(root.join("a"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("mods")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_follow_an_alias_that_names_another_alias() {
        let root = tree(
            "chain",
            &[
                (".luaurc", r#"{"aliases":{"base":"./mods"}}"#),
                ("a/.luaurc", r#"{"aliases":{"lib":"@base/inner"}}"#),
                ("a/f.luau", ""),
            ],
        );
        let target = resolve("@lib/x", &Requirer::chunk(root.join("a"))).unwrap();
        assert_eq!(target, Target::Disk(root.join("mods/inner/x")));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn resolve_should_refuse_aliases_that_lead_back_to_themselves() {
        let root = tree(
            "cycle",
            &[
                (".luaurc", r#"{"aliases":{"a":"@b","b":"@a"}}"#),
                ("f.luau", ""),
            ],
        );
        let message = resolve("@a/x", &Requirer::chunk(root.clone()))
            .unwrap_err()
            .to_string();
        assert!(message.contains("leads back to itself"), "{message}");
        let _ = fs::remove_dir_all(root);
    }
}
