use dev::native::tokens::{Language, compare};

/// Asserts that `old` and `new` compare equal as `language`.
fn assert_equal(language: Language, old: &str, new: &str) {
    if let Err(reason) = compare(language, old, new) {
        panic!("{language:?} sources should be equal but {reason}\nold: {old:?}\nnew: {new:?}");
    }
}

/// Returns the reason `old` and `new` compare unequal as `language`, and fails when they are equal.
#[must_use]
fn reason(language: Language, old: &str, new: &str) -> String {
    match compare(language, old, new) {
        Ok(()) => panic!("{language:?} sources should differ\nold: {old:?}\nnew: {new:?}"),
        Err(reason) => reason,
    }
}

/// Asserts that `old` and `new` differ in a token, and that both parse.
fn assert_differs(language: Language, old: &str, new: &str) {
    let text = reason(language, old, new);
    assert!(
        text.contains("differs"),
        "{text}\nold: {old:?}\nnew: {new:?}"
    );
}

#[test]
fn rust_token_equality_ignores_only_plain_comments_and_space_should_hold() {
    let old = "fn main() {\n    let x = 1;\n    println!(\"{x}\");\n}\n";
    let edited = [
        "fn main() {\n    // note\n    let x = 1;\n    println!(\"{x}\");\n}\n",
        "fn main() {\n    let x = 1; /* note */\n    println!(\"{x}\");\n}\n",
        "fn main() {\n\n\n    let x = 1;\n\n    println!(\"{x}\");\n}\n",
        "fn main(){let x=1;println!(\"{x}\");}",
        "// first\nfn main() {\n    let x = 1;\n    println!(\"{x}\");\n}\n// last\n",
    ];
    for new in edited {
        assert_equal(Language::Rust, old, new);
    }
}

#[test]
fn rust_doc_comment_edits_should_compare_unequal() {
    let old = "/// Adds one.\nfn add() {}\n";
    let edited = [
        "/// Adds two.\nfn add() {}\n",
        "fn add() {}\n",
        "/** Adds one. */\nfn add() {}\n",
        "//! Adds one.\nfn add() {}\n",
    ];
    for new in edited {
        assert_differs(Language::Rust, old, new);
    }
}

#[test]
fn rust_doctest_edit_should_compare_unequal() {
    let old = "/// ```\n/// assert_eq!(add(1), 2);\n/// ```\nfn add() {}\n";
    let new = "/// ```\n/// assert_eq!(add(1), 3);\n/// ```\nfn add() {}\n";
    let text = reason(Language::Rust, old, new);
    assert!(text.contains("assert_eq"), "{text}");
}

#[test]
fn rust_string_and_code_edits_should_compare_unequal() {
    let old = "fn f() -> u8 { g(\"a\") + 1 }\n";
    let edited = [
        "fn f() -> u8 { g(\"b\") + 1 }\n",
        "fn f() -> u8 { g(\"a\") + 2 }\n",
        "fn f() -> u8 { g(\"a\") - 1 }\n",
        "fn h() -> u8 { g(\"a\") + 1 }\n",
        "fn f() -> u8 { g(\"a\") + 1; }\n",
    ];
    for new in edited {
        assert_differs(Language::Rust, old, new);
    }
}

#[test]
fn rust_joint_and_alone_punctuation_should_compare_unequal() {
    assert_differs(Language::Rust, "a >> b", "a > > b");
}

#[test]
fn luau_token_equality_ignores_only_plain_comments_and_space_should_hold() {
    let old = "local x = 1\nprint(x)\n";
    let edited = [
        "-- note\nlocal x = 1\nprint(x)\n",
        "local x = 1 -- note\nprint(x)\n",
        "local x = 1\n--[[ note ]]\nprint(x)\n",
        "local x = 1\n\n\nprint( x )\n",
        "local   x=1 print(x)",
        "local x = 1\nprint(x)\n-- last\n",
    ];
    for new in edited {
        assert_equal(Language::Luau, old, new);
    }
}

#[test]
fn luau_string_and_code_edits_should_compare_unequal() {
    let old = "local x: number = \"a\" and 1\n";
    let edited = [
        "local x: number = \"b\" and 1\n",
        "local y: number = \"a\" and 1\n",
        "local x: string = \"a\" and 1\n",
        "local x: number = \"a\" and 2\n",
        "local x: number = \"a\" or 1\n",
    ];
    for new in edited {
        assert_differs(Language::Luau, old, new);
    }
}

#[test]
fn luau_token_equality_keeps_directives_and_doc_comments_significant_should_hold() {
    let pairs = [
        ("--!strict\nlocal x = 1\n", "--!nonstrict\nlocal x = 1\n"),
        ("--!strict\nlocal x = 1\n", "local x = 1\n"),
        ("local x = 1\n", "--!strict\nlocal x = 1\n"),
        (
            "-- selene: allow(unused_variable)\nlocal x = 1\n",
            "-- selene: allow(shadowing)\nlocal x = 1\n",
        ),
        (
            "-- selene: allow(unused_variable)\nlocal x = 1\n",
            "local x = 1\n",
        ),
        ("-- stylua: ignore\nlocal x = 1\n", "local x = 1\n"),
        (
            "---@param n number\nlocal function f(n) end\n",
            "---@param n string\nlocal function f(n) end\n",
        ),
        (
            "--- Adds one.\nlocal function f() end\n",
            "local function f() end\n",
        ),
        ("local x = 1\n---tail\n", "local x = 1\n"),
        (
            "-- #selene: allow(shadowing)\nlocal x = 1\n",
            "local x = 1\n",
        ),
        (
            "--# selene: allow(shadowing)\nlocal x = 1\n",
            "local x = 1\n",
        ),
        (
            "--[[ selene: allow(shadowing) ]]\nlocal x = 1\n",
            "local x = 1\n",
        ),
        ("--[=[\nstylua: ignore\n]=]\nlocal x = 1\n", "local x = 1\n"),
        ("local x = 1 -- stylua: ignore\n", "local x = 1\n"),
    ];
    for (old, new) in pairs {
        assert_differs(Language::Luau, old, new);
    }
}

#[test]
fn luau_trailing_whitespace_in_a_directive_should_compare_equal() {
    assert_equal(
        Language::Luau,
        "-- stylua: ignore\nlocal x = 1\n",
        "-- stylua: ignore  \nlocal x = 1\n",
    );
}

#[test]
fn a_file_that_fails_to_parse_compares_unequal_should_carry_a_reason() {
    let broken = [
        (Language::Rust, "fn main() {", "fn main() {}"),
        (Language::Luau, "local = 1", "local x = 1"),
    ];
    for (language, bad, good) in broken {
        assert!(reason(language, bad, good).contains("old source does not parse"));
        assert!(reason(language, good, bad).contains("new source does not parse"));
    }
}

#[test]
fn a_source_that_fails_to_parse_should_not_equal_itself() {
    assert!(compare(Language::Rust, "fn main() {", "fn main() {").is_err());
    assert!(compare(Language::Luau, "local = 1", "local = 1").is_err());
}

#[test]
fn the_reason_of_a_difference_should_name_the_first_token_that_differs() {
    let text = reason(Language::Luau, "local x = 1\n", "local x = 2\n");
    assert!(text.contains("token 4"), "{text}");
    assert!(text.contains('1') && text.contains('2'), "{text}");
}

#[test]
fn the_reason_of_a_longer_source_should_name_the_end_of_the_shorter() {
    let text = reason(Language::Rust, "fn f() {}", "fn f() {} fn g() {}");
    assert!(text.contains("(end)"), "{text}");
}

#[test]
fn parse_should_know_only_rust_and_luau() {
    assert_eq!(Language::parse("rust"), Some(Language::Rust));
    assert_eq!(Language::parse("luau"), Some(Language::Luau));
    assert_eq!(Language::parse("lua"), None);
}
