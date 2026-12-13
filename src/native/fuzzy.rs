use mlua::{Lua, Table};
use nucleo_matcher::pattern::{AtomKind, CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Matcher, Utf32Str};

use crate::{native_fn, native_struct};

/// Name of this module under `dev`.
pub const NAME: &str = "fuzzy";

/// The longest candidate in bytes that the matcher takes, which it would panic on beyond.
const MAX_CANDIDATE_BYTES: usize = u32::MAX as usize;

native_struct! {
    /// One candidate that matches the query.
    pub struct Ranked {
        /// Place of the candidate in the given list, 1-based.
        pub index: usize,
        /// How well the candidate matches, higher is better.
        pub score: u32,
        /// The matched characters of the candidate, 1-based and ascending.
        pub positions: Vec<usize>,
    }
}

/// Creates the `dev.fuzzy` module table.
///
/// # Errors
///
/// Returns the Lua error when the table cannot be created.
pub fn register(lua: &Lua) -> mlua::Result<Table> {
    let table = lua.create_table()?;
    rank::register(lua, NAME, &table)?;
    Ok(table)
}

/// Returns the 1-based, ascending and unique characters a match covers.
fn positions_of(found: &mut Vec<u32>) -> Vec<usize> {
    found.sort_unstable();
    found.dedup();
    found
        .iter()
        .filter_map(|&at| usize::try_from(at).ok())
        .map(|at| at + 1)
        .collect()
}

/// Returns the candidates that match `query`, best first and in list order among equals.
#[must_use]
fn ranked_of(query: &str, candidates: &[String]) -> Vec<Ranked> {
    let pattern = Pattern::new(
        query,
        CaseMatching::Smart,
        Normalization::Smart,
        AtomKind::Fuzzy,
    );
    let mut matcher = Matcher::default();
    let mut buffer = Vec::new();
    let mut found = Vec::new();
    let mut ranked = Vec::new();
    for (at, candidate) in candidates.iter().enumerate() {
        if candidate.len() > MAX_CANDIDATE_BYTES {
            continue;
        }
        found.clear();
        let haystack = Utf32Str::new(candidate, &mut buffer);
        let Some(score) = pattern.indices(haystack, &mut matcher, &mut found) else {
            continue;
        };
        ranked.push(Ranked {
            index: at + 1,
            score,
            positions: positions_of(&mut found),
        });
    }
    ranked.sort_by(|left, right| {
        right
            .score
            .cmp(&left.score)
            .then(left.index.cmp(&right.index))
    });
    ranked
}

native_fn! {
    /// Returns the candidates that match a query, best match first.
    ///
    /// Each word of the query must match as a fuzzy subsequence of the candidate, and a query with
    /// no word matches every candidate in list order. A lowercase word ignores case. Each match
    /// holds the candidate's 1-based `index`, its `score` and the 1-based `positions` of the
    /// matched characters, counted in Unicode code points.
    ///
    /// # Errors
    ///
    /// Raises when the query or a candidate is not valid UTF-8.
    pub fn rank(_lua: &Lua, query: String, candidates: Vec<String>) -> mlua::Result<Vec<Ranked>> {
        Ok(ranked_of(&query, &candidates))
    }
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;

    /// Returns `words` as owned candidates.
    #[must_use]
    fn list(words: &[&str]) -> Vec<String> {
        words.iter().map(|word| (*word).to_owned()).collect()
    }

    /// Returns the 1-based indices of the matches in rank order.
    #[must_use]
    fn indices(ranked: &[Ranked]) -> Vec<usize> {
        ranked.iter().map(|one| one.index).collect()
    }

    #[test]
    fn ranked_of_should_rank_an_exact_prefix_above_a_scattered_match() {
        let ranked = ranked_of("fo", &list(&["a-f-x-o", "foo"]));
        assert_eq!(indices(&ranked), [2, 1]);
        assert!(ranked[0].score > ranked[1].score);
    }

    #[test]
    fn ranked_of_should_number_positions_by_one_from_the_first_character() {
        let ranked = ranked_of("fo", &list(&["foo"]));
        assert_eq!(ranked[0].positions, [1, 2]);
    }

    #[test]
    fn ranked_of_should_find_the_positions_of_a_scattered_match() {
        let ranked = ranked_of("fx", &list(&["a-f-x"]));
        assert_eq!(ranked[0].positions, [3, 5]);
    }

    #[test]
    fn ranked_of_should_count_positions_in_code_points() {
        let ranked = ranked_of("b", &list(&["\u{e9}\u{e9}b"]));
        assert_eq!(ranked[0].positions, [3]);
    }

    #[test]
    fn ranked_of_should_drop_candidates_that_do_not_match() {
        let ranked = ranked_of("zq", &list(&["foo", "bar"]));
        assert!(ranked.is_empty());
    }

    #[test]
    fn ranked_of_should_return_every_candidate_in_order_for_an_empty_query() {
        let ranked = ranked_of("", &list(&["c", "a", "b"]));
        assert_eq!(indices(&ranked), [1, 2, 3]);
        assert!(ranked.iter().all(|one| one.positions.is_empty()));
    }

    #[test]
    fn ranked_of_should_treat_a_query_of_spaces_as_empty() {
        let ranked = ranked_of("  ", &list(&["a", "b"]));
        assert_eq!(indices(&ranked), [1, 2]);
    }

    #[test]
    fn ranked_of_should_keep_list_order_among_equal_scores() {
        let ranked = ranked_of("a", &list(&["a", "a", "a"]));
        assert_eq!(indices(&ranked), [1, 2, 3]);
    }

    #[test]
    fn ranked_of_should_match_a_lowercase_query_in_any_case_and_an_uppercase_one_exactly() {
        let candidates = list(&["Foo", "foo"]);
        assert_eq!(indices(&ranked_of("foo", &candidates)).len(), 2);
        assert_eq!(indices(&ranked_of("Foo", &candidates)), [1]);
    }

    #[test]
    fn ranked_of_should_match_each_word_of_the_query_apart() {
        let ranked = ranked_of("ba fo", &list(&["foo bar", "foo"]));
        assert_eq!(indices(&ranked), [1]);
        assert_eq!(ranked[0].positions, [1, 2, 5, 6]);
    }

    #[test]
    fn ranked_of_should_take_a_special_character_literally() {
        let ranked = ranked_of("^a", &list(&["ab", "^a"]));
        assert_eq!(indices(&ranked), [2]);
    }

    #[test]
    fn ranked_of_should_keep_a_space_after_a_backslash_inside_its_word() {
        let ranked = ranked_of("a\\ b", &list(&["ab", "a b"]));
        assert_eq!(indices(&ranked), [2]);
        assert_eq!(ranked[0].positions, [1, 2, 3]);
    }

    #[test]
    fn ranked_of_should_rank_ten_thousand_candidates_within_a_second() {
        let candidates: Vec<String> = (0..10_000)
            .map(|at| format!("src/native/module_{at}/handler_{}.rs", at * 7))
            .collect();
        let started = Instant::now();
        let ranked = ranked_of("nmh1", &candidates);
        let took = started.elapsed();
        assert!(!ranked.is_empty());
        assert!(took < Duration::from_secs(1), "ranking took {took:?}");
    }
}
