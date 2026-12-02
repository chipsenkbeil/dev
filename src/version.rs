/// Suffix that marks a build with no release tag behind it.
pub const UNTAGGED: &str = "untagged";

/// Returns the version a `git describe --long` line names, as `CORE+COUNT.gSHA`.
///
/// `v0.1.29-3-gabc1234` gives `0.1.29+3.gabc1234`. A line that is not a `v` tag of a
/// `MAJOR.MINOR.PATCH` version with a commit count and an abbreviated id gives `None`.
pub fn from_describe(line: &str) -> Option<String> {
    let mut parts = line.trim().rsplitn(3, '-');
    let sha = parts.next().filter(|sha| sha.starts_with('g'))?;
    let count = parts.next().filter(|count| count.parse::<u32>().is_ok())?;
    let tag = parts.next()?.strip_prefix('v')?;
    let core = tag.split(['-', '+']).next().unwrap_or_default();
    let numbers: Vec<&str> = core.split('.').collect();
    if numbers.len() != 3 || !numbers.iter().all(|number| number.parse::<u32>().is_ok()) {
        return None;
    }
    Some(format!("{core}+{count}.{sha}"))
}

/// Returns the version a build reports.
///
/// A release tag wins, then the nearest `v*` tag the commit descends from, then the crate
/// version marked untagged.
pub fn resolve(release_tag: &str, describe: Option<&str>, crate_version: &str) -> String {
    let release_tag = release_tag.trim();
    if !release_tag.is_empty() {
        return release_tag.to_owned();
    }
    describe
        .and_then(from_describe)
        .unwrap_or_else(|| format!("{crate_version}+{UNTAGGED}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn from_describe_should_name_the_tag_core_and_the_commit() {
        assert_eq!(
            from_describe("v0.1.29-3-gabc1234\n").as_deref(),
            Some("0.1.29+3.gabc1234")
        );
        assert_eq!(
            from_describe("v0.1.29-0-gabc1234").as_deref(),
            Some("0.1.29+0.gabc1234")
        );
    }

    #[test]
    fn from_describe_should_keep_only_the_core_of_a_pre_release_tag() {
        assert_eq!(
            from_describe("v0.2.0-pre.1-4-gdeadbee").as_deref(),
            Some("0.2.0+4.gdeadbee")
        );
    }

    #[test]
    fn from_describe_should_refuse_a_line_that_is_not_a_long_describe() {
        for line in [
            "",
            "v0.1.29",
            "0.1.29-3-gabc1234",
            "v-3-gabc1234",
            "v0.1.29-x-gabc",
            "v2-3-gabc1234",
            "vendor-1-3-gabc1234",
            "v1.2-3-gabc1234",
        ] {
            assert_eq!(from_describe(line), None, "{line:?}");
        }
    }

    #[test]
    fn resolve_should_prefer_the_release_tag() {
        assert_eq!(
            resolve("v0.1.30", Some("v0.1.29-3-gabc1234"), "0.1.0"),
            "v0.1.30"
        );
    }

    #[test]
    fn resolve_should_use_the_nearest_tag_without_a_release_tag() {
        assert_eq!(
            resolve(" ", Some("v0.1.29-3-gabc1234"), "0.1.0"),
            "0.1.29+3.gabc1234"
        );
    }

    #[test]
    fn resolve_should_mark_the_crate_version_untagged_without_a_tag() {
        assert_eq!(resolve("", None, "0.1.0"), "0.1.0+untagged");
        assert_eq!(resolve("", Some("garbage"), "0.1.0"), "0.1.0+untagged");
    }
}
