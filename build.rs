use std::path::{Path, PathBuf};
use std::process::Command;
use std::{env, fs};

#[path = "src/version.rs"]
mod version;

/// Folders the binary embeds, so a change inside one rebuilds it.
const EMBEDDED: [&str; 3] = ["luau", "docs", "init"];

/// Variable a release build sets to the tag it was made from.
const TAG_VAR: &str = "DEV_RELEASE_TAG";

/// Folder holding the sync's own copy of each docs page the lint sync manages.
const SYNCED_DOCS_DIR: &str = ".dev/sync-base/docs";

/// Returns the docs pages the lint sync manages, comma separated, read from the sync's own copies.
fn synced_docs() -> String {
    let mut names: Vec<String> = fs::read_dir(SYNCED_DOCS_DIR)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter_map(|name| name.strip_suffix(".base").map(str::to_owned))
        .collect();
    names.sort();
    names.join(",")
}

/// Runs a program in the manifest folder and returns its trimmed stdout when it exits 0.
fn run(program: &str, args: &[&str]) -> Option<String> {
    let output = Command::new(program).args(args).output().ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8(output.stdout).ok()?;
    Some(text.trim().to_owned())
}

/// Returns the git store of a jj repo that is not colocated, found from `.jj/repo`.
fn jj_git_dir() -> Option<PathBuf> {
    let pointer = Path::new(".jj/repo");
    let repo = if pointer.is_file() {
        Path::new(".jj").join(fs::read_to_string(pointer).ok()?.trim())
    } else {
        pointer.to_path_buf()
    };
    let store = repo.join("store");
    let target = fs::read_to_string(store.join("git_target")).ok()?;
    Some(store.join(target.trim()))
}

/// Names the files that move when a tag or the checked out commit changes.
///
/// `head_dir` holds `HEAD`, and `refs_dir` holds the refs, which is another folder in a worktree.
fn watch(head_dir: &Path, refs_dir: &Path) {
    let mut paths = vec![
        head_dir.join("HEAD"),
        refs_dir.join("packed-refs"),
        refs_dir.join("refs/tags"),
    ];
    let head = fs::read_to_string(head_dir.join("HEAD")).unwrap_or_default();
    if let Some(branch) = head.trim().strip_prefix("ref: ") {
        paths.push(refs_dir.join(branch));
    }
    for path in paths.iter().filter(|path| path.exists()) {
        println!("cargo:rerun-if-changed={}", path.display());
    }
}

/// Returns `git describe --long` for the built commit, or `None` with no repo or no `v*` tag.
fn describe() -> Option<String> {
    let args = ["describe", "--tags", "--match", "v*", "--long"];

    // Read the tags from the checkout itself, a worktree included
    if Path::new(".git").exists() {
        let git_dir = run("git", &["rev-parse", "--git-dir"]).unwrap_or_else(|| ".git".to_owned());
        let common =
            run("git", &["rev-parse", "--git-common-dir"]).unwrap_or_else(|| git_dir.clone());
        watch(Path::new(&git_dir), Path::new(&common));
        return run("git", &args);
    }

    // Read the tags from the git store of a jj repo that is not colocated
    let git_dir = jj_git_dir()?;
    watch(&git_dir, &git_dir);
    let git_dir_arg = format!("--git-dir={}", git_dir.display());
    let log = [
        "log",
        "--ignore-working-copy",
        "--no-graph",
        "-r",
        "@",
        "-T",
        "commit_id",
    ];
    let commit = run("jj", &log).unwrap_or_else(|| "HEAD".to_owned());
    let mut full = vec![git_dir_arg.as_str()];
    full.extend(args);
    full.push(&commit);
    run("git", &full)
}

fn main() {
    for dir in EMBEDDED {
        println!("cargo:rerun-if-changed={dir}");
    }
    println!("cargo:rerun-if-changed={SYNCED_DOCS_DIR}");
    println!("cargo:rustc-env=DEV_SYNCED_DOCS={}", synced_docs());
    println!("cargo:rerun-if-env-changed={TAG_VAR}");
    let tag = env::var(TAG_VAR).unwrap_or_default();
    let describe = if tag.trim().is_empty() {
        describe()
    } else {
        None
    };
    let crate_version = env::var("CARGO_PKG_VERSION").unwrap_or_default();
    let version = version::resolve(&tag, describe.as_deref(), &crate_version);
    println!("cargo:rustc-env=DEV_VERSION={version}");
}
