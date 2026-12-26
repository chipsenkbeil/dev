use std::collections::BTreeMap;
use std::ffi::OsString;
use std::path::{Component, Path, PathBuf};
use std::{fs, io};

use mlua::{Lua, Table};

use crate::native::fs::{canonical, make_symlink};
use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "link";

/// The kind of a step that makes a folder.
const KIND_MKDIR: &str = "mkdir";

/// The kind of a step that makes a link.
const KIND_LINK: &str = "link";

/// The kind of a step that removes a link.
const KIND_UNLINK: &str = "unlink";

native_struct! {
    /// One change of a plan.
    pub struct Step {
        /// What the step does: `mkdir`, `link` or `unlink`.
        pub kind: String,
        /// The path the step changes.
        pub path: String,
        /// The text a `link` step stores in the link.
        pub to: Option<String>,
    }
}

native_struct! {
    /// The changes that link a package, in the order they apply.
    pub struct Plan {
        /// The steps, first to last.
        pub steps: Vec<Step>,
    }
}

/// Creates the `dev.link` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    plan::register(lua, NAME, &table)?;
    link::register(lua, NAME, &table)?;
    unlink::register(lua, NAME, &table)?;
    Ok(table)
}

/// What a path holds, without following a link.
enum Node {
    /// Nothing.
    Missing,
    /// A real folder.
    Dir,
    /// A link, with the path its text names, worked out from the link's own folder.
    Link(PathBuf),
    /// A file or anything else.
    Other,
}

/// Words a failed file operation, naming the path.
#[must_use]
fn io_reason(action: &str, path: &Path, error: &io::Error) -> String {
    format!("cannot {action} {}: {error}", path.display())
}

/// Words the refusal for an entry that is not a link of the package.
#[must_use]
fn in_the_way(path: &Path) -> String {
    format!("{} is in the way", path.display())
}

/// Resolves `.` and `..` in `path` by its text alone.
#[must_use]
fn normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

/// Reads what `path` holds.
fn node(path: &Path) -> Result<Node, String> {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.file_type().is_symlink() => {
            let text = fs::read_link(path).map_err(|error| io_reason("read", path, &error))?;
            let base = path.parent().unwrap_or_else(|| Path::new(""));
            Ok(Node::Link(normalize(&base.join(text))))
        }
        Ok(meta) if meta.is_dir() => Ok(Node::Dir),
        Ok(_) => Ok(Node::Other),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Node::Missing),
        Err(error) => Err(io_reason("read", path, &error)),
    }
}

/// Tells whether `path` is a real folder, which a link to one is not.
fn is_real_dir(path: &Path) -> Result<bool, String> {
    Ok(matches!(node(path)?, Node::Dir))
}

/// Lists the entries of `dir` by name.
fn entries(dir: &Path) -> Result<Vec<(OsString, PathBuf)>, String> {
    let mut found = Vec::new();
    for item in fs::read_dir(dir).map_err(|error| io_reason("list", dir, &error))? {
        let item = item.map_err(|error| io_reason("list", dir, &error))?;
        found.push((item.file_name(), item.path()));
    }
    found.sort();
    Ok(found)
}

/// Builds the path from the folder `from` to `to`, out of path parts.
#[must_use]
fn relative(from: &Path, to: &Path) -> PathBuf {
    let from: Vec<Component<'_>> = from.components().collect();
    let to: Vec<Component<'_>> = to.components().collect();
    let common = from.iter().zip(&to).take_while(|(a, b)| a == b).count();
    let mut out = PathBuf::new();
    for _ in common..from.len() {
        out.push("..");
    }
    for part in &to[common..] {
        out.push(part.as_os_str());
    }
    out
}

/// Resolves `path`, which must exist.
fn resolve(path: &Path) -> Result<PathBuf, String> {
    canonical(path).map_err(|error| io_reason("resolve", path, &error))
}

/// Finds the folder that holds the packages, the one that holds `package`.
fn stow_dir(package: &Path) -> Result<PathBuf, String> {
    package.parent().map(Path::to_path_buf).ok_or_else(|| {
        format!(
            "{} has no folder beside it for other packages",
            package.display()
        )
    })
}

/// Tells whether `dest` lies inside a package of `stow` other than `package`.
#[must_use]
fn in_other_package(stow: &Path, package: &Path, dest: &Path) -> bool {
    let Ok(rest) = dest.strip_prefix(stow) else {
        return false;
    };
    let mut parts = rest.components();
    let first = parts.next();
    first.is_some_and(|name| Some(name.as_os_str()) != package.file_name())
        && parts.next().is_some()
}

/// Works out the steps that link a package, with its folders as stow would fold them.
struct Planner<'a> {
    /// The folder that holds the packages.
    stow: &'a Path,
    /// The package being linked.
    package: &'a Path,
    /// The steps found so far.
    steps: Vec<Step>,
}

impl Planner<'_> {
    /// Plans every entry of the package folder `package_dir` into `target_dir`.
    fn walk(&mut self, package_dir: &Path, target_dir: &Path) -> Result<(), String> {
        for (name, item) in entries(package_dir)? {
            self.place(&item, &target_dir.join(name))?;
        }
        Ok(())
    }

    /// Plans the package entry `item` at `path`.
    fn place(&mut self, item: &Path, path: &Path) -> Result<(), String> {
        match node(path)? {
            Node::Missing => {
                self.link(item, path);
                Ok(())
            }
            Node::Dir if is_real_dir(item)? => self.walk(item, path),
            Node::Link(dest) => self.over_link(item, path, &dest),
            _ => Err(in_the_way(path)),
        }
    }

    /// Plans the entry `item` at `path`, which holds a link to `dest`.
    fn over_link(&mut self, item: &Path, path: &Path, dest: &Path) -> Result<(), String> {
        if dest == item {
            return Ok(());
        }
        if in_other_package(self.stow, self.package, dest)
            && is_real_dir(item)?
            && is_real_dir(dest)?
        {
            self.steps.push(Step {
                kind: KIND_UNLINK.to_owned(),
                path: path.to_string_lossy().into_owned(),
                to: None,
            });
            return self.merge(path, &[dest.to_path_buf(), item.to_path_buf()]);
        }
        Err(in_the_way(path))
    }

    /// Plans a real folder at `path` that links every entry of the folders in `sources`.
    fn merge(&mut self, path: &Path, sources: &[PathBuf]) -> Result<(), String> {
        self.steps.push(Step {
            kind: KIND_MKDIR.to_owned(),
            path: path.to_string_lossy().into_owned(),
            to: None,
        });
        let mut names: BTreeMap<OsString, Vec<PathBuf>> = BTreeMap::new();
        for source in sources {
            for (name, item) in entries(source)? {
                names.entry(name).or_default().push(item);
            }
        }
        for (name, items) in names {
            let child = path.join(name);
            if let [only] = items.as_slice() {
                self.link(only, &child);
                continue;
            }
            for item in &items {
                if !is_real_dir(item)? {
                    return Err(in_the_way(&child));
                }
            }
            self.merge(&child, &items)?;
        }
        Ok(())
    }

    /// Plans a link at `path` to `item`.
    fn link(&mut self, item: &Path, path: &Path) {
        let base = path.parent().unwrap_or_else(|| Path::new(""));
        self.steps.push(Step {
            kind: KIND_LINK.to_owned(),
            path: path.to_string_lossy().into_owned(),
            to: Some(relative(base, item).to_string_lossy().into_owned()),
        });
    }
}

/// Plans linking the package folder `package_dir` into `target_dir`, changing nothing.
fn plan_steps(package_dir: &Path, target_dir: &Path) -> Result<Vec<Step>, String> {
    let package = resolve(package_dir)?;
    let target = resolve(target_dir)?;
    let stow = stow_dir(&package)?;
    let mut planner = Planner {
        stow: &stow,
        package: &package,
        steps: Vec::new(),
    };
    planner.walk(&package, &target)?;
    Ok(planner.steps)
}

/// Removes the link at `path`, and refuses anything that is not a link.
fn remove_link(path: &Path) -> Result<(), String> {
    let meta = fs::symlink_metadata(path).map_err(|error| error.to_string())?;
    if !meta.file_type().is_symlink() {
        return Err("it is not a link".to_owned());
    }
    fs::remove_file(path)
        .or_else(|_| fs::remove_dir(path))
        .map_err(|error| error.to_string())
}

/// Runs one step.
fn run_step(step: &Step) -> Result<(), String> {
    let path = Path::new(&step.path);
    match (step.kind.as_str(), &step.to) {
        (KIND_MKDIR, _) => fs::create_dir(path).map_err(|error| error.to_string()),
        (KIND_LINK, Some(to)) => {
            make_symlink(Path::new(to), path).map_err(|error| error.to_string())
        }
        (KIND_LINK, None) => Err("a link step has no to".to_owned()),
        (KIND_UNLINK, _) => remove_link(path),
        (other, _) => Err(format!("unknown step kind {other}")),
    }
}

/// Runs the steps in order and stops at the first that fails, naming its path.
fn apply(steps: &[Step]) -> Result<(), String> {
    for step in steps {
        run_step(step).map_err(|error| format!("{}: {error}", step.path))?;
    }
    Ok(())
}

/// Removes the link at `path` and words a failure with its path.
fn drop_link(path: &Path) -> Result<(), String> {
    remove_link(path).map_err(|error| format!("cannot remove {}: {error}", path.display()))
}

/// Removes the links of a package and folds the folders it leaves.
struct Unlinker<'a> {
    /// The folder that holds the packages.
    stow: &'a Path,
    /// The package being unlinked.
    package: &'a Path,
}

impl Unlinker<'_> {
    /// Unlinks every entry of the package folder `package_dir` from `target_dir`.
    fn walk(&self, package_dir: &Path, target_dir: &Path) -> Result<(), String> {
        for (name, item) in entries(package_dir)? {
            self.remove(&item, &target_dir.join(name))?;
        }
        Ok(())
    }

    /// Unlinks the package entry `item` from `path`.
    fn remove(&self, item: &Path, path: &Path) -> Result<(), String> {
        match node(path)? {
            Node::Link(dest) if dest.starts_with(self.package) => drop_link(path),
            Node::Dir if is_real_dir(item)? => {
                self.walk(item, path)?;
                self.refold(path)
            }
            _ => Ok(()),
        }
    }

    /// Folds the folder `path` into one link when every entry links into one folder of another
    /// package.
    fn refold(&self, path: &Path) -> Result<(), String> {
        let found = entries(path)?;
        let mut folder: Option<PathBuf> = None;
        for (name, entry) in &found {
            let Node::Link(dest) = node(entry)? else {
                return Ok(());
            };
            let Some(parent) = dest.parent() else {
                return Ok(());
            };
            if !in_other_package(self.stow, self.package, &dest)
                || dest.file_name() != Some(name.as_os_str())
                || folder.as_deref().is_some_and(|known| known != parent)
            {
                return Ok(());
            }
            folder = Some(parent.to_path_buf());
        }
        let Some(folder) = folder else {
            return Ok(());
        };
        if !is_real_dir(&folder)? {
            return Ok(());
        }
        for (_, entry) in &found {
            drop_link(entry)?;
        }
        fs::remove_dir(path).map_err(|error| io_reason("remove", path, &error))?;
        let base = path.parent().unwrap_or_else(|| Path::new(""));
        make_symlink(&relative(base, &folder), path)
            .map_err(|error| io_reason("link", path, &error))
    }
}

/// Removes the links of the package folder `package_dir` from `target_dir`.
fn unlink_package(package_dir: &Path, target_dir: &Path) -> Result<(), String> {
    let package = resolve(package_dir)?;
    let target = resolve(target_dir)?;
    let stow = stow_dir(&package)?;
    Unlinker {
        stow: &stow,
        package: &package,
    }
    .walk(&package, &target)
}

native_fn! {
    /// Plans linking the package folder into the target folder and changes nothing. A failure
    /// returns nil and a reason, which names the entry in the way.
    pub fn plan(_lua: &Lua, package_dir: String, target_dir: String) -> mlua::Result<Result<Plan, String>> {
        Ok(plan_steps(Path::new(&package_dir), Path::new(&target_dir)).map(|steps| Plan { steps }))
    }
}

native_fn! {
    /// Runs the steps of a plan in order and stops at the first that fails, naming its path in the
    /// reason.
    pub fn link(_lua: &Lua, plan: Plan) -> mlua::Result<Result<bool, String>> {
        Ok(apply(&plan.steps).map(|()| true))
    }
}

native_fn! {
    /// Removes the links of the package folder from the target folder, and folds the folders that
    /// then hold links into one folder of another package.
    pub fn unlink(_lua: &Lua, package_dir: String, target_dir: String) -> mlua::Result<Result<bool, String>> {
        Ok(unlink_package(Path::new(&package_dir), Path::new(&target_dir)).map(|()| true))
    }
}

#[cfg(test)]
mod tests {
    use assert_fs::TempDir;

    use super::*;

    /// A stow folder with packages `a` and `b` and an empty `home` folder, by real path.
    struct Place {
        _dir: TempDir,
        root: PathBuf,
    }

    impl Place {
        fn new() -> Self {
            let dir = TempDir::new().unwrap();
            let root = canonical(dir.path()).unwrap();
            fs::create_dir_all(root.join("stow/a")).unwrap();
            fs::create_dir_all(root.join("stow/b")).unwrap();
            fs::create_dir_all(root.join("home")).unwrap();
            Self { _dir: dir, root }
        }

        #[must_use]
        fn pkg(&self, name: &str) -> PathBuf {
            self.root.join("stow").join(name)
        }

        #[must_use]
        fn home(&self) -> PathBuf {
            self.root.join("home")
        }

        fn put(&self, rel: &str) {
            let path = self.root.join(rel);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, rel).unwrap();
        }

        fn plan(&self, package: &str) -> Result<Vec<Step>, String> {
            plan_steps(&self.pkg(package), &self.home())
        }

        fn link(&self, package: &str) {
            apply(&self.plan(package).unwrap()).unwrap();
        }

        fn unlink(&self, package: &str) {
            unlink_package(&self.pkg(package), &self.home()).unwrap();
        }

        #[must_use]
        fn at(&self, step: &Step) -> String {
            let path = Path::new(&step.path).strip_prefix(self.home()).unwrap();
            format!("{} {}", step.kind, path.display())
        }

        #[must_use]
        fn snapshot(&self) -> BTreeMap<PathBuf, String> {
            let mut found = BTreeMap::new();
            walk_tree(&self.home(), &mut found);
            found
        }
    }

    fn walk_tree(dir: &Path, found: &mut BTreeMap<PathBuf, String>) {
        for (_, path) in entries(dir).unwrap() {
            let meta = fs::symlink_metadata(&path).unwrap();
            if meta.file_type().is_symlink() {
                let text = fs::read_link(&path).unwrap();
                found.insert(path, format!("-> {}", text.display()));
            } else if meta.is_dir() {
                found.insert(path.clone(), "dir".to_owned());
                walk_tree(&path, found);
            } else {
                found.insert(path, "file".to_owned());
            }
        }
    }

    #[must_use]
    fn read_text(path: &Path) -> String {
        fs::read_link(path).unwrap().to_string_lossy().into_owned()
    }

    #[test]
    fn plan_should_link_each_top_level_entry_whole_and_plan_nothing_the_second_time() {
        let place = Place::new();
        place.put("stow/a/dir/deep/file");
        place.put("stow/a/top");
        let steps = place.plan("a").unwrap();
        let listed: Vec<String> = steps.iter().map(|step| place.at(step)).collect();
        assert_eq!(listed, ["link dir", "link top"]);
        assert_eq!(steps[0].to.as_deref().unwrap(), "../stow/a/dir");
        place.link("a");
        assert!(place.home().join("dir/deep/file").is_file());
        assert!(place.plan("a").unwrap().is_empty());
    }

    #[test]
    fn plan_should_unfold_a_folder_another_package_holds_and_merge_the_folders_both_hold() {
        let place = Place::new();
        place.put("stow/a/d/x");
        place.put("stow/a/e/sub/p");
        place.put("stow/b/d/y");
        place.put("stow/b/e/sub/q");
        place.put("stow/b/z");
        place.link("a");
        let steps = place.plan("b").unwrap();
        let listed: Vec<String> = steps.iter().map(|step| place.at(step)).collect();
        assert_eq!(
            listed,
            [
                "unlink d",
                "mkdir d",
                "link d/x",
                "link d/y",
                "unlink e",
                "mkdir e",
                "mkdir e/sub",
                "link e/sub/p",
                "link e/sub/q",
                "link z",
            ]
        );
    }

    #[test]
    fn link_should_change_exactly_the_paths_the_plan_listed_for_an_unfolding_plan() {
        let place = Place::new();
        place.put("stow/a/d/x");
        place.put("stow/a/e/sub/p");
        place.put("stow/b/d/y");
        place.put("stow/b/e/sub/q");
        place.put("stow/b/z");
        place.link("a");
        let before = place.snapshot();
        let steps = place.plan("b").unwrap();
        assert_eq!(place.snapshot(), before);
        apply(&steps).unwrap();
        let after = place.snapshot();
        let mut changed: Vec<String> = after
            .keys()
            .chain(before.keys())
            .filter(|path| before.get(*path) != after.get(*path))
            .map(|path| path.to_string_lossy().into_owned())
            .collect();
        changed.sort();
        changed.dedup();
        let mut listed: Vec<String> = steps.iter().map(|step| step.path.clone()).collect();
        listed.sort();
        listed.dedup();
        assert_eq!(changed, listed);
        assert!(place.home().join("e/sub/p").is_file());
        assert!(place.home().join("e/sub/q").is_file());
        assert!(place.plan("b").unwrap().is_empty());
        assert!(place.plan("a").unwrap().is_empty());
    }

    #[test]
    fn plan_should_return_a_reason_naming_a_real_file_in_the_way() {
        let place = Place::new();
        place.put("stow/a/f");
        place.put("stow/a/d/x");
        place.put("home/f");
        let reason = place.plan("a").unwrap_err();
        assert!(
            reason.contains(&place.home().join("f").display().to_string()),
            "{reason}"
        );
        fs::remove_file(place.home().join("f")).unwrap();
        place.put("home/d");
        let reason = place.plan("a").unwrap_err();
        assert!(
            reason.contains(&place.home().join("d").display().to_string()),
            "{reason}"
        );
        assert_eq!(place.snapshot().len(), 1);
    }

    #[test]
    fn plan_should_refuse_a_link_that_is_not_into_another_package() {
        let place = Place::new();
        place.put("stow/a/f");
        make_symlink(Path::new("/nowhere"), &place.home().join("f")).unwrap();
        let reason = place.plan("a").unwrap_err();
        assert!(reason.contains("is in the way"), "{reason}");
    }

    #[test]
    fn link_should_stop_at_the_first_failed_step_and_name_its_path() {
        let place = Place::new();
        let make = |name: &str| Step {
            kind: KIND_LINK.to_owned(),
            path: place.home().join(name).to_string_lossy().into_owned(),
            to: Some("../stow/a".to_owned()),
        };
        let steps = [make("first"), make("absent/second"), make("third")];
        let reason = apply(&steps).unwrap_err();
        assert!(reason.starts_with(&steps[1].path), "{reason}");
        assert!(fs::symlink_metadata(place.home().join("first")).is_ok());
        assert!(fs::symlink_metadata(place.home().join("third")).is_err());
    }

    #[test]
    fn link_should_refuse_a_step_of_an_unknown_kind_naming_its_path() {
        let step = Step {
            kind: "copy".to_owned(),
            path: "/somewhere".to_owned(),
            to: None,
        };
        let reason = apply(&[step]).unwrap_err();
        assert!(reason.starts_with("/somewhere"), "{reason}");
        assert!(reason.contains("copy"), "{reason}");
    }

    #[test]
    fn plan_should_write_relative_links_that_resolve_when_the_target_is_reached_through_a_link() {
        let place = Place::new();
        place.put("stow/a/f");
        make_symlink(Path::new("."), &place.root.join("via")).unwrap();
        let steps = plan_steps(&place.pkg("a"), &place.root.join("via/home")).unwrap();
        assert_eq!(steps[0].to.as_deref(), Some("../stow/a/f"));
        apply(&steps).unwrap();
        assert_eq!(
            canonical(&place.home().join("f")).unwrap(),
            canonical(&place.pkg("a").join("f")).unwrap()
        );
    }

    #[test]
    fn plan_should_link_a_link_stored_in_a_package_as_one_entry_that_belongs_to_that_package() {
        let place = Place::new();
        place.put("stow/b/t/u");
        make_symlink(Path::new("../b/t"), &place.pkg("a").join("s")).unwrap();
        let steps = place.plan("a").unwrap();
        assert_eq!(steps.len(), 1);
        place.link("a");
        assert!(read_text(&place.home().join("s")).ends_with("a/s"));
        assert!(place.plan("a").unwrap().is_empty());
        place.link("b");
        place.unlink("b");
        assert!(fs::symlink_metadata(place.home().join("s")).is_ok());
        assert!(fs::symlink_metadata(place.home().join("t")).is_err());
        place.unlink("a");
        assert!(fs::symlink_metadata(place.home().join("s")).is_err());
    }

    #[test]
    fn unlink_should_remove_only_its_links_and_fold_a_folder_left_in_one_package() {
        let place = Place::new();
        place.put("stow/a/d/x");
        place.put("stow/b/d/y");
        place.put("home/keep");
        make_symlink(Path::new("/nowhere"), &place.home().join("foreign")).unwrap();
        place.link("a");
        place.link("b");
        assert!(
            fs::symlink_metadata(place.home().join("d"))
                .unwrap()
                .is_dir()
        );
        place.unlink("b");
        assert!(read_text(&place.home().join("d")).ends_with("a/d"));
        assert!(place.home().join("d/x").is_file());
        assert!(place.home().join("keep").is_file());
        assert!(fs::symlink_metadata(place.home().join("foreign")).is_ok());
        place.unlink("a");
        assert!(fs::symlink_metadata(place.home().join("d")).is_err());
        assert!(place.home().join("keep").is_file());
    }

    #[test]
    fn plan_should_refuse_a_name_two_packages_hold_below_an_unfolded_folder_as_files() {
        let place = Place::new();
        place.put("stow/a/d/n");
        place.put("stow/b/d/n");
        place.link("a");
        let reason = place.plan("b").unwrap_err();
        assert!(
            reason.contains(&place.home().join("d/n").display().to_string()),
            "{reason}"
        );
    }

    #[test]
    fn plan_should_refuse_a_link_into_another_package_that_is_not_a_folder_to_unfold() {
        let place = Place::new();
        place.put("stow/a/f");
        place.put("stow/b/f/x");
        place.link("a");
        let reason = place.plan("b").unwrap_err();
        assert!(
            reason.contains(&place.home().join("f").display().to_string()),
            "{reason}"
        );
    }

    #[test]
    fn plan_should_not_unfold_a_link_stored_in_another_package() {
        let place = Place::new();
        place.put("stow/b/t/u");
        place.put("stow/c/s/v");
        make_symlink(Path::new("../b/t"), &place.pkg("a").join("s")).unwrap();
        place.link("a");
        let reason = place.plan("c").unwrap_err();
        assert!(
            reason.contains(&place.home().join("s").display().to_string()),
            "{reason}"
        );
    }

    #[test]
    fn unlink_should_leave_a_folder_alone_when_the_package_it_would_fold_into_is_gone() {
        let place = Place::new();
        place.put("stow/a/d/x");
        place.put("stow/b/d/y");
        place.link("a");
        place.link("b");
        fs::remove_dir_all(place.pkg("b")).unwrap();
        place.unlink("a");
        assert!(
            fs::symlink_metadata(place.home().join("d"))
                .unwrap()
                .is_dir()
        );
        assert!(fs::symlink_metadata(place.home().join("d/x")).is_err());
    }

    #[test]
    fn unlink_should_fold_the_deepest_folder_first() {
        let place = Place::new();
        place.put("stow/a/e/sub/p");
        place.put("stow/b/e/sub/q");
        place.link("a");
        place.link("b");
        place.unlink("b");
        assert!(read_text(&place.home().join("e")).ends_with("a/e"));
        assert!(place.home().join("e/sub/p").is_file());
    }

    #[test]
    fn unlink_should_leave_a_real_file_and_a_folder_with_a_real_file_unfolded() {
        let place = Place::new();
        place.put("stow/a/d/x");
        place.put("stow/b/d/y");
        place.link("a");
        place.link("b");
        place.put("home/d/own");
        place.unlink("b");
        assert!(
            fs::symlink_metadata(place.home().join("d"))
                .unwrap()
                .is_dir()
        );
        assert!(place.home().join("d/own").is_file());
        assert!(place.home().join("d/x").is_file());
    }
}
