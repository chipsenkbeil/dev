--!strict
local fs = require("@dev/fs")
local prose = require("@dev/prose")
local testenv = require("@dev/testenv")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok

local EM_DASH = "\u{2014}"
local EN_DASH = "\u{2013}"
local Rule = prose.Rule

local function at(line: number, rule: string): string
    return `{line}:{rule}`
end

local function found(text: string, kind: prose.Kind): { string }
    local out: { string } = {}
    for _, hit in prose.check(text, kind) do
        out[#out + 1] = at(hit.line, hit.rule)
    end
    return out
end

local function markdown(...: string): string
    local lines = { ... }
    table.insert(lines, "")
    return table.concat(lines, "\n")
end

test("an em dash and an en dash are each a hit", function()
    local text = markdown(`Fix the path {EM_DASH} and the name.`, `Years 1 {EN_DASH} 3.`)
    eq(found(text, "markdown"), { at(1, Rule.EM_DASH), at(2, Rule.EM_DASH) })
end)

test("a semicolon in prose is a hit and one in an entity or a URL is not", function()
    local text = markdown("Run it; then stop.", "Use &amp; here.", "See https://a.b/c;d for more.")
    eq(found(text, "markdown"), { at(1, Rule.SEMICOLON) })
end)

test("a semicolon inside an inline code span that wraps a line is not a hit", function()
    local text = markdown("Stop; fails with `bad input;", "try again` and then it stops; done.")
    eq(found(text, "markdown"), { at(1, Rule.SEMICOLON), at(2, Rule.SEMICOLON) })
end)

test("an unclosed backtick does not carry past a quote or a fence", function()
    local quoted = markdown("Run `a", "> quote", "Next; line.")
    eq(found(quoted, "markdown"), { at(3, Rule.SEMICOLON) })
    local fenced = markdown("Run `a", "```", "x", "```", "## Notes", "Next; line.")
    eq(found(fenced, "markdown"), { at(6, Rule.SEMICOLON) })
end)

test("an unclosed backtick ends at a blank line", function()
    local text = markdown("Run `a; b", "", "Next; paragraph.")
    eq(found(text, "markdown"), { at(3, Rule.SEMICOLON) })
end)

test("a hit names the lowercased text that matched", function()
    eq(prose.check(markdown("Run it; then stop.", "Additionally, it works."), "markdown"), {
        { line = 1, rule = Rule.SEMICOLON, text = ";" },
        { line = 2, rule = Rule.BANNED_PHRASE, text = "additionally" },
    })
    local contrast = prose.check(markdown("It is not just fast but small."), "markdown")
    eq(contrast[1].text, "not just ... but")
end)

test("each banned phrase is a hit in any case and with a curly apostrophe", function()
    local text = markdown(
        "Additionally, the tool boasts speed.",
        "It\u{2019}s worth noting the cache.",
        "Overall the change stands as a fix."
    )
    eq(found(text, "markdown"), {
        at(1, Rule.BANNED_PHRASE),
        at(2, Rule.BANNED_PHRASE),
        at(3, Rule.BANNED_PHRASE),
    })
end)

test("a banned phrase inside a longer word is not a hit", function()
    eq(found(markdown("The overalls hang by the delved door."), "markdown"), {})
end)

test("gate words, reason words and vague recency are named by their own rule", function()
    local text = markdown(
        "This is gated behind a flag.",
        "It fails because the cache is cold.",
        "Use it so that the run ends.",
        "Newer builds are significantly faster.",
        "The gateway stays and the logo remains."
    )
    eq(found(text, "markdown"), {
        at(1, Rule.GATE_WORD),
        at(2, Rule.REASON_WORD),
        at(3, Rule.REASON_WORD),
        at(4, Rule.VAGUE_RECENCY),
    })
end)

test("a comma followed by as and a clause is a hit and look-alikes are not", function()
    local text = markdown(
        "Keep it short, as readers skim.",
        "Print it, as JSON.",
        "Use a verb, such as add or fix.",
        "Print it as JSON, as in the sample.",
        "Name it as the owner does.",
        "Name it, as a rule, last.",
        "Name it, as a rule, last, as readers skim.",
        "Print it, as well as the id.",
        "Print it, as shown in the sample.",
        "Print it, as noted above.",
        "Print it, as an example of the form.",
        "Print it, as per the sample.",
        "Print it, as with the other commands.",
        "Print it, as described in the sample.",
        "Print it, as below in the sample."
    )
    eq(found(text, "markdown"), { at(1, Rule.AS_REASON), at(7, Rule.AS_REASON) })
    eq(found("Add it\n\n* Keep it short, as readers skim\n", "commit"), { at(3, Rule.AS_REASON) })
end)

test("an as that introduces an example or a reference is not a hit", function()
    local text = markdown(
        "- scope: X (cross-language), K (knowledge with no language, as coding knowledge in `coding` and testing knowledge in `testing`).",
        "Pair a borrowed type with an owned buffer, as std does, and return `Cow`.",
        "Fix it by extracting a function, as the section above describes.",
        "A connector trait sits at a plugin boundary, as acme's board does.",
        "Give a duration, as seconds or a number with a suffix.",
        "A second word needs a real ambiguity, as `main_menu.lua` has beside `sandbox_menu.lua`.",
        "Name the trait, as acme's board.",
        "Run it, as the guide says.",
        "Run it, as the guide states.",
        "Run it, as the skill allows.",
        "Run it, as the ci client prints.",
        "Run it, as the others are written.",
        "Run it, as the owner ruled.",
        "Check it, as is a run that fails.",
        "Refuse it, as for any wrong plan.",
        "Write it, as one plain command.",
        "Use a type, as parallel types.",
        "Report it, as suggestions for the owner.",
        "Add the entries, as knowledge entries.",
        "Do it, as the template pairs with."
    )
    eq(found(text, "markdown"), {})
end)

test(
    "a negated reference word and a contraction stay hits and an open parenthesis is an accepted miss",
    function()
        local text = markdown(
            "Stop, as the parser does not accept it.",
            "Stop, as dev prints nothing on success.",
            "Keep it, as it's required.",
            "Keep it (the old form, as readers skim)."
        )
        eq(
            found(text, "markdown"),
            { at(1, Rule.AS_REASON), at(2, Rule.AS_REASON), at(3, Rule.AS_REASON) }
        )
    end
)

test("an as that gives a reason is a hit even with a subject of its own", function()
    local text = markdown(
        "Only the lead creates a lane, as Pomb's permission sits on the lead token.",
        "It stays lowercase, as it names a form and not a sentence.",
        "Keep it, as Pomb grants the right to the lead."
    )
    eq(
        found(text, "markdown"),
        { at(1, Rule.AS_REASON), at(2, Rule.AS_REASON), at(3, Rule.AS_REASON) }
    )
end)

test("the contrast frames are a hit and look-alikes are not", function()
    local text = markdown(
        "It is not just fast but also small.",
        "It is not only fast but also small.",
        "Use a path, not a name.",
        "The cost is not justified, but the fix is cheap."
    )
    eq(found(text, "markdown"), { at(1, Rule.CONTRAST_FRAME), at(2, Rule.CONTRAST_FRAME) })
end)

test(
    "a bolded bullet lead-in is a hit in both colon forms and bold in a sentence is not",
    function()
        local text = markdown(
            "- **Name:** a sentence.",
            "1. **Step:** do it.",
            "- **Name**: a sentence.",
            "Use **care** here.",
            "",
            "**Name:** a sentence.",
            "**Name**: a sentence.",
            "**Name** (a form): a sentence.",
            "- **Name** (a form): a sentence.",
            "1. **Name** (a form): a sentence.",
            "**Name** (a form) is a sentence.",
            "**Name** (a form) and more: a sentence.",
            "**Name**",
            "**Name** is a sentence."
        )
        eq(found(text, "markdown"), {
            at(1, Rule.BOLD_HEADER),
            at(2, Rule.BOLD_HEADER),
            at(3, Rule.BOLD_HEADER),
            at(6, Rule.BOLD_HEADER),
            at(7, Rule.BOLD_HEADER),
            at(8, Rule.BOLD_HEADER),
            at(9, Rule.BOLD_HEADER),
            at(10, Rule.BOLD_HEADER),
        })
    end
)

test("a fence, an inline code span, a quoted span and a block quote are never checked", function()
    local text = markdown(
        "```text",
        `a {EM_DASH} b; because gate`,
        "```",
        "",
        "## Notes",
        "",
        "Run `a; b` and `gate` now.",
        `Cite "because" and "not just X but Y" here.`,
        "",
        "> quoted owner text; because it is his."
    )
    eq(found(text, "markdown"), {})
end)

test("a tilde fence and a longer fence close only on a matching marker", function()
    local text = markdown(
        "~~~",
        "a; b",
        "~~~",
        "",
        "````",
        "```",
        "c; d",
        "````",
        "",
        "# Next",
        "",
        "after; it"
    )
    eq(found(text, "markdown"), { at(12, Rule.SEMICOLON) })
end)

test("an unclosed fence hides the rest of the text and an empty text has no hit", function()
    eq(found("```\na; b\n", "markdown"), {})
    eq(found("", "markdown"), {})
end)

test("a prose line right after a closing fence is a fence gloss", function()
    local text =
        markdown("Intro:", "", "```text", "x", "```", "", "Shows: the shape.", "", "# Next")
    eq(found(text, "markdown"), { at(7, Rule.FENCE_GLOSS) })
end)

test("a heading, a list, a fence and a label for the next fence follow a fence cleanly", function()
    local text = markdown(
        "```text",
        "x",
        "```",
        "",
        "Proposed:",
        "",
        "```text",
        "y",
        "```",
        "- item",
        "",
        "```text",
        "z",
        "```",
        "## Next"
    )
    eq(found(text, "markdown"), {})
end)

test("a clean Markdown text has no hit", function()
    local text = markdown(
        "# Title",
        "",
        "Run `dev lint` to check the files (about 40 of them) before landing.",
        "",
        "```sh",
        "dev lint",
        "```"
    )
    eq(found(text, "markdown"), {})
end)

test("the commit only rules never apply to Markdown", function()
    local text = markdown("Added a rule.", "", "Co-Authored-By: X <a@b.c>", "Generated with a tool")
    eq(found(text, "markdown"), {})
end)

test("a commit subject with a trailing period or a past tense verb is a hit", function()
    eq(
        found("docs(style): Added a rule.\n", "commit"),
        { at(1, Rule.SUBJECT_CASE), at(1, Rule.SUBJECT_PERIOD), at(1, Rule.SUBJECT_TENSE) }
    )
    eq(found("Fixes the path\n", "commit"), { at(1, Rule.SUBJECT_TENSE) })
    eq(found("fix!: removed the flag\n", "commit"), { at(1, Rule.SUBJECT_TENSE) })
end)

test("a capital letter after the type prefix is a hit and lowercase is not", function()
    eq(found("docs(style): Add a rule\n", "commit"), { at(1, Rule.SUBJECT_CASE) })
    eq(found("fix!: Add a rule\n", "commit"), { at(1, Rule.SUBJECT_CASE) })
    eq(found("feat(x)!: Add a rule\n", "commit"), { at(1, Rule.SUBJECT_CASE) })
    eq(found("fix(x): API calls retry\n", "commit"), { at(1, Rule.SUBJECT_CASE) })
    eq(found("docs(style): add a rule\n", "commit"), {})
    eq(found("feat: 3 files move\n", "commit"), {})
end)

test("a type prefix in Markdown is not a subject", function()
    eq(found("docs(x): Add a rule\n", "markdown"), {})
end)

test("a capital letter in a subject with no type prefix is not a hit", function()
    eq(found("Add a rule\n", "commit"), {})
end)

test("a clean commit subject and body have no hit", function()
    local text =
        "docs(prose): add the checker\n\n* Add `dev prose check` for the mechanical rules\n"
    eq(found(text, "commit"), {})
end)

test("only the first line of a commit is a subject", function()
    eq(found("Add the checker\n\nAdded a note.\n", "commit"), {})
end)

test("a semicolon in a commit subject or a body line is a hit", function()
    local text = "feat(tools): pin a, b; build c\n\n* Fix; it\n"
    eq(found(text, "commit"), { at(1, Rule.SEMICOLON), at(3, Rule.SEMICOLON) })
end)

test("the subject is the first filled line after a comment line", function()
    eq(found("# hint\n\nAdded it\n", "commit"), { at(3, Rule.SUBJECT_TENSE) })
end)

test("an attribution trailer is a hit and a Change-Id trailer is not", function()
    local text =
        "Add it\n\nChange-Id: I0123\nCo-Authored-By: Someone <a@b.c>\nGenerated with a tool\n"
    eq(
        found(text, "commit"),
        { at(4, Rule.ATTRIBUTION), at(4, Rule.FOREIGN_TRAILER), at(5, Rule.ATTRIBUTION) }
    )
end)

test("a hyphenated trailer other than Change-Id in the last paragraph is a hit", function()
    local text = "Add it\n\nBody.\n\nSigned-off-by: X <a@b.c>\nChange-Id: I0123\n"
    eq(found(text, "commit"), { at(5, Rule.FOREIGN_TRAILER) })
    eq(found("Add it\n\nBody.\n\nChange-Id: I0123\n", "commit"), {})
    eq(found("Add it\n\nSigned-off-by: X\n\nBody.\n", "commit"), {})
    eq(found("build-info: add it\n", "commit"), {})
    eq(found("Add it\n\nBody.\n\n```\nSigned-off-by: X\n```\n", "commit"), {})
    eq(found(text, "markdown"), {})
end)

test("the wrapped body rule skips lists indents and the trailer block", function()
    -- Build a line past 80 columns
    local long = ("word "):rep(17)

    -- Hit a paragraph of two plain lines, at the first of them
    eq(found("Add it\n\nOne line of text\nsecond line of text\n", "commit"), {
        at(3, Rule.WRAPPED_BODY),
    })
    eq(found("Add it\n\nOne\ntwo\n\nThree\nfour\n", "commit"), {
        at(3, Rule.WRAPPED_BODY),
        at(6, Rule.WRAPPED_BODY),
    })

    -- Skip a paragraph with a line past 80 columns
    eq(found(`Add it\n\n{long}\nshort\n`, "commit"), {})

    -- Count the line width past 80 columns, not at it
    eq(found(`Add it\n\n{("a"):rep(80)}\nshort\n`, "commit"), { at(3, Rule.WRAPPED_BODY) })
    eq(found(`Add it\n\n{("a"):rep(81)}\nshort\n`, "commit"), {})

    -- Skip every list marker
    eq(found("Add it\n\n1. one\n2. two\n", "commit"), {})
    eq(found("Add it\n\n1) one\n2) two\n", "commit"), {})
    eq(found("Add it\n\n* one\n* two\n", "commit"), {})
    eq(found("Add it\n\n+ one\n+ two\n", "commit"), {})

    -- Read a comment line inside a paragraph as absent, and stop at the scissors line
    eq(found("Add it\n\nOne\n# note\ntwo\n", "commit"), { at(3, Rule.WRAPPED_BODY) })
    eq(
        found(
            "Add it\n\nBody.\n# ------------------------ >8 ------------------------\none\ntwo\n",
            "commit"
        ),
        {}
    )

    -- Skip a list under a label line and a list item with its continuation
    eq(found("Add it\n\nChanges:\n- one\n- two\n", "commit"), {})
    eq(found("Add it\n\n- one\n  more of one\n- two\n", "commit"), {})

    -- Skip an indented block and a fenced block
    eq(found("Add it\n\n    code a\n    code b\n", "commit"), {})
    eq(found("Add it\n\n```\na\nb\n```\n", "commit"), {})

    -- Skip the subject paragraph and the trailer block
    eq(found("Add it\ncontinued\n", "commit"), {})
    eq(found("Add it\n\nBody.\n\nSigned-off-by: X\nCloses: #1\n", "commit"), {
        at(5, Rule.FOREIGN_TRAILER),
    })
    eq(found("Add it\n\nBody.\n\nChange-Id: I0123\nCloses: #1\n", "commit"), {})

    -- Leave Markdown alone
    eq(found("One\ntwo\n", "markdown"), {})
end)

test("attribution words in inline code are not a hit", function()
    eq(found("Add it\n\n* Refuse a `Generated with` line\n", "commit"), {})
end)

test("a commit text skips comment lines and everything under the scissors line", function()
    local text =
        "Add it\n# note; with a semicolon\n# ------------------------ >8 ------------------------\ndiff; a\n"
    eq(found(text, "commit"), {})
end)

test("a commit text skips a fence and a block quote", function()
    eq(found("Add it\n\n```\na; b\n```\n\n> q; r\n", "commit"), {})
end)

test("a commit body line gets the shared prose rules", function()
    eq(found("Add it\n\n* Fix it because it broke\n", "commit"), { at(3, Rule.REASON_WORD) })
end)

test("a commit file name picks the commit kind and any other name is Markdown", function()
    eq(prose.kind_of("/r/.git/COMMIT_EDITMSG"), "commit")
    eq(prose.kind_of("/tmp/editor-1.jjdescription"), "commit")
    eq(prose.kind_of("msg.commit"), "commit")
    eq(prose.kind_of("README.md"), "markdown")
end)

local function run(root: string, files: { string }): (string, number?, string)
    local words = { "prose", "check" }
    for _, file in files do
        words[#words + 1] = file
    end
    return testenv.command(root, words, { clean_env = true, env = { CI = "true" } })
end

test("dev prose check prints file:line:rule per hit across files and exits 1", function()
    local root = testenv.tempdir()
    assert(fs.write(`{root}/a.md`, "Fine line.\nRun it; stop.\n"))
    assert(fs.write(`{root}/COMMIT_EDITMSG`, "Added it\n"))
    local out, code, err = run(root, { `{root}/a.md`, `{root}/COMMIT_EDITMSG` })
    eq(code, 1, err)
    eq(
        out,
        table.concat({
            `{root}/a.md:2: semicolon ";": End the sentence, or chain the clauses with and, or or otherwise.`,
            `{root}/COMMIT_EDITMSG:1: subject tense "added": Start with the bare imperative, as in add or fix.`,
            "",
        }, "\n")
    )
end)

test("dev prose check passes a clean file with no output", function()
    local root = testenv.tempdir()
    assert(fs.write(`{root}/clean.md`, "# Title\n\nRun `dev lint` first.\n"))
    local out, code, err = run(root, { `{root}/clean.md` })
    eq(code, 0, err)
    eq(out, "")
end)

test("dev prose check exits 2 at a file it cannot read and keeps the earlier hits", function()
    local root = testenv.tempdir()
    assert(fs.write(`{root}/a.md`, "Run it; stop.\n"))
    local out, code, err = run(root, { `{root}/a.md`, `{root}/missing.md` })
    eq(code, 2, err)
    ok(out:find(`{root}/a.md:1: semicolon`, 1, true), out)
    ok(err:find(`Cannot read {root}/missing.md`, 1, true), err)
end)

test("prose check reports a reason word, a banned phrase and an attribution line", function()
    local root = testenv.tempdir()
    assert(
        fs.write(`{root}/doc.md`, "Fix it because the cache is cold.\nAdditionally, it works.\n")
    )
    assert(fs.write(`{root}/COMMIT_EDITMSG`, "Add it\n\nCo-Authored-By: Someone <a@b.c>\n"))
    local out, code, err = run(root, { `{root}/doc.md`, `{root}/COMMIT_EDITMSG` })
    eq(code, 1, err)
    eq(
        out,
        table.concat({
            `{root}/doc.md:1: reason word "because": Attach the reason as a purpose infinitive in the same sentence.`,
            `{root}/doc.md:2: banned phrase "additionally": Cut it and state the fact.`,
            `{root}/COMMIT_EDITMSG:3: attribution "co-authored-by:": Remove it. A commit carries no attribution.`,
            `{root}/COMMIT_EDITMSG:3: foreign trailer "Co-Authored-By": Remove the trailer. Only a Change-Id trailer belongs in a commit.`,
            "",
        }, "\n")
    )
end)

test("the prose check masks code quotes and the scissors tail", function()
    -- Write a Markdown text and a commit text whose rule words are all masked
    local root = testenv.tempdir()
    local masked = markdown(
        "```text",
        "a; because gate",
        "```",
        "",
        "## Notes",
        "",
        'Run `a; because` and "not just X but Y; because" here.',
        "",
        "> quoted; because it is his."
    )
    assert(fs.write(`{root}/masked.md`, masked))
    assert(fs.write(`{root}/masked.md.control`, masked .. "\nRun it; stop.\n"))
    local scissors =
        "Add it\n# note; because\n# ------------------------ >8 ------------------------\ndiff; because\n"
    assert(fs.write(`{root}/a.commit`, scissors))

    -- Report nothing for the masked text
    local out, code, err = run(root, { `{root}/masked.md`, `{root}/a.commit` })
    eq(code, 0, err)
    eq(out, "")

    -- Report only the one unmasked line in the control copy
    local control, control_code = run(root, { `{root}/masked.md.control` })
    eq(control_code, 1)
    eq(
        control,
        `{root}/masked.md.control:11: semicolon ";": End the sentence, or chain the clauses with and, or or otherwise.\n`
    )
end)
