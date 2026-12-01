/// Folders the binary embeds, so a change inside one rebuilds it.
const EMBEDDED: [&str; 3] = ["luau", "docs", "init"];

/// Variable a release build sets to the tag it was made from.
const TAG_VAR: &str = "DEV_RELEASE_TAG";

/// Folder holding the sync's own copy of each docs page the lint sync manages.
const SYNCED_DOCS_DIR: &str = ".dev/sync-base/docs";

/// Returns the docs pages the lint sync manages, comma separated, read from the sync's own copies.
fn synced_docs() -> String {
    let mut names: Vec<String> = std::fs::read_dir(SYNCED_DOCS_DIR)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter_map(|name| name.strip_suffix(".base").map(str::to_owned))
        .collect();
    names.sort();
    names.join(",")
}

fn main() {
    for dir in EMBEDDED {
        println!("cargo:rerun-if-changed={dir}");
    }
    println!("cargo:rerun-if-changed={SYNCED_DOCS_DIR}");
    println!("cargo:rustc-env=DEV_SYNCED_DOCS={}", synced_docs());
    println!("cargo:rerun-if-env-changed={TAG_VAR}");
    let tag = std::env::var(TAG_VAR).unwrap_or_default();
    let version = match tag.trim() {
        "" => std::env::var("CARGO_PKG_VERSION").unwrap_or_default(),
        tag => tag.to_owned(),
    };
    println!("cargo:rustc-env=DEV_VERSION={version}");
}
