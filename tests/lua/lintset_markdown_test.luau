--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local os = require("@dev/os")
local markdown = require("@dev/lintset/markdown")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")

local function lines(list: { string }): string
    return table.concat(list, "\n")
end

local function idempotent(source: string, limit: number)
    -- Expect a second run to change nothing and a narrower refill to start from either text
    local once = markdown.reflow(source, limit)
    ok(once ~= source, "the source must need a reflow")
    eq(markdown.reflow(once, limit), once)
    eq(markdown.reflow(once, limit - 6), markdown.reflow(source, limit - 6))
end

test("long_lines counts code points and skips fenced code, tables and URL lines", function()
    -- Count a line of ten two-byte letters as ten columns
    local accented = ("é"):rep(10)
    eq(markdown.long_lines(accented, 10), {})
    eq(markdown.long_lines(accented, 9), { 1 })

    -- Skip the lines a fence, a table row or a URL hold, in a quote and a list item too
    local source = lines({
        "```",
        "a long line inside a backtick fence",
        "```",
        "~~~",
        "a long line inside a tilde fence",
        "~~~",
        "> ```",
        "> a long line inside a quoted fence",
        "> ```",
        "- ```",
        "  a long line inside a fence of a list item",
        "  ```",
        "| a long table row | with two cells |",
        "a long line with a URL https://example.com/a",
        "a long line of prose that is flagged",
    })
    eq(markdown.long_lines(source, 20), { 15 })
end)

test("skipped covers a synced doc and the docs/commands folder", function()
    -- Mark one doc as written from a template
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/sync-base/docs", { parents = true }), "mkdir failed")
    assert(fs.write(root .. "/.dev/sync-base/docs/STYLE.md.base", "x\n"), "write failed")

    -- Expect the synced doc and the commands folder skipped, and no other doc
    eq(markdown.skipped(root, "docs/STYLE.md"), true)
    eq(markdown.skipped(root, "docs/commands/run.md"), true)
    eq(markdown.skipped(root, "docs/boards.md"), false)
end)

test("fmt reflows a paragraph the width check fails", function()
    -- Refill a three-line paragraph whose first two lines are past the limit
    local source = lines({
        "alpha beta gamma delta",
        "epsilon zeta eta theta",
        "iota kappa",
        "",
    })
    eq(markdown.long_lines(source, 20), { 1, 2 })
    local fixed = markdown.reflow(source, 20)
    eq(fixed, lines({ "alpha beta gamma", "delta epsilon zeta", "eta theta iota kappa", "" }))
    eq(markdown.long_lines(fixed, 20), {})

    -- Leave a line long when it holds one link that cannot be broken
    local link = "see [a long link text here](docs/a-very-long-path.md) now ok"
    local kept = markdown.reflow(link, 20)
    eq(kept, lines({ "see", "[a long link text here](docs/a-very-long-path.md)", "now ok" }))
    eq(markdown.long_lines(kept, 20), { 2 })

    -- Leave a line long when it holds one code span that cannot be broken
    local code = markdown.reflow("use `a very long code span here` now ok", 20)
    eq(code, lines({ "use", "`a very long code span here`", "now ok" }))
end)

test("fmt leaves a file that fits untouched", function()
    -- Keep ragged short lines, long fenced code, tables and URL lines as they are
    local source = lines({
        "# Short title",
        "",
        "ragged",
        "lines that fit",
        "",
        "```lua",
        "local a_long_line_of_code_inside_a_fence_that_is_far_past_the_limit = 1",
        "```",
        "",
        "| a long table row past the limit | with two cells in it |",
        "",
        "see https://example.com/a/long/path/that/is/past/the/limit for more",
        "",
    })
    eq(markdown.reflow(source, 30), source)
    eq(markdown.reflow("no newline at the end", 30), "no newline at the end")

    -- Leave the file on disk as it is
    local root = support.tempdir()
    assert(fs.write(root .. "/fits.md", source), "write failed")
    eq(markdown.fix_reflow(root, "fits.md", 30), true)
    eq(fs.read(root .. "/fits.md"), source)

    -- Rewrite a file with a long paragraph and report a missing one
    assert(fs.write(root .. "/long.md", "alpha beta gamma delta\n"), "write failed")
    eq(markdown.fix_reflow(root, "long.md", 12), true)
    eq(fs.read(root .. "/long.md"), "alpha beta\ngamma delta\n")
    local fixed, err = markdown.fix_reflow(root, "missing.md", 12)
    eq(fixed, nil)
    ok(err ~= nil, "a missing file must report a reason")
end)

test("the reflow leaves code tables and links whole", function()
    -- Refill only the two paragraphs, between blocks that stay as written
    local keep = {
        "# A heading that is longer than thirty columns",
        "",
        "```lua",
        "local a_very_long_line_of_code_inside_a_fence = 1",
        "```",
        "",
        "~~~",
        "a very long line of code inside a tilde fence",
        "~~~",
        "",
        "| a column that is long | another long column here |",
        "|---|---|",
        "",
        "[ref]: https://example.com/a/very/long/path/that/goes/on",
        "",
        "    indented code that is longer than thirty columns",
        "",
        '<div class="x"> a long html block line here </div>',
        "",
    }
    local source = lines({
        keep[1],
        keep[2],
        "alpha beta gamma delta epsilon zeta eta theta iota",
        "kappa",
        "",
        keep[3],
        keep[4],
        keep[5],
        keep[6],
        keep[7],
        keep[8],
        keep[9],
        keep[10],
        keep[11],
        keep[12],
        keep[13],
        keep[14],
        keep[15],
        keep[16],
        keep[17],
        keep[18],
        keep[19],
        "first part, then a break  ",
        "second part of the same paragraph that is long enough",
        "",
    })
    local want = lines({
        keep[1],
        keep[2],
        "alpha beta gamma delta epsilon",
        "zeta eta theta iota kappa",
        "",
        keep[3],
        keep[4],
        keep[5],
        keep[6],
        keep[7],
        keep[8],
        keep[9],
        keep[10],
        keep[11],
        keep[12],
        keep[13],
        keep[14],
        keep[15],
        keep[16],
        keep[17],
        keep[18],
        keep[19],
        "first part, then a break  ",
        "second part of the same",
        "paragraph that is long enough",
        "",
    })
    eq(markdown.reflow(source, 30), want)

    -- Keep a code span and a link whole and wrap around them
    local inline =
        "Run `dev lint --only docs` then read [the lint guide](docs/conventions.md) and `a b` later"
    eq(
        markdown.reflow(inline, 30),
        lines({
            "Run `dev lint --only docs`",
            "then read",
            "[the lint guide](docs/conventions.md)",
            "and `a b` later",
        })
    )

    -- Keep an image, a reference link and an autolink whole
    local others =
        "x ![an image alt](path/to/image.png) y [a ref link][some-ref] z <mailto:ab@cd.ef> w"
    eq(
        markdown.reflow(others, 20),
        lines({
            "x",
            "![an image alt](path/to/image.png)",
            "y",
            "[a ref link][some-ref]",
            "z <mailto:ab@cd.ef>",
            "w",
        })
    )
end)

test("the reflow keeps a hard break and refills the lines around it", function()
    -- Leave the line that ends in two spaces or a backslash as it is
    local source = lines({
        "aaa bbb ccc ddd",
        "eee fff ggg hhh iii\\",
        "jjj kkk lll mmm nnn ooo",
        "",
    })
    eq(
        markdown.reflow(source, 12),
        lines({
            "aaa bbb ccc",
            "ddd",
            "eee fff ggg hhh iii\\",
            "jjj kkk lll",
            "mmm nnn ooo",
            "",
        })
    )
end)

test("the reflow leaves a setext heading and a table without pipes whole", function()
    local heading = lines({ "alpha beta gamma delta", "======", "" })
    eq(markdown.reflow(heading, 10), heading)
    local table_text = lines({ "alpha | beta | gamma delta", "--- | --- | ---", "" })
    eq(markdown.reflow(table_text, 10), table_text)
end)

test("the reflow leaves a paragraph that fits as written beside one that does not", function()
    -- Keep a ragged paragraph and a ragged run before a hard break as they are
    local ragged = lines({ "ragged", "short lines", "", "alpha beta gamma delta epsilon", "" })
    eq(
        markdown.reflow(ragged, 20),
        lines({ "ragged", "short lines", "", "alpha beta gamma", "delta epsilon", "" })
    )
    local broken = lines({ "aaa", "bbb", "ccc  ", "ddd eee fff ggg hhh iii jjj kkk", "" })
    eq(
        markdown.reflow(broken, 20),
        lines({ "aaa", "bbb", "ccc  ", "ddd eee fff ggg hhh", "iii jjj kkk", "" })
    )

    -- Leave a paragraph with a tab, and a file with a carriage return, alone
    local tabbed = "alpha\tbeta gamma delta epsilon\n"
    eq(markdown.reflow(tabbed, 20), tabbed)
    local crlf = "alpha beta gamma delta epsilon\r\n"
    eq(markdown.reflow(crlf, 20), crlf)
end)

test("fix_reflow reports a file it cannot write", function()
    -- Skip as root, which writes to every file
    if os.capture({ "id", "-u" }):find("^0") then
        print("skip - root writes every file")
        return
    end

    -- Make a read-only file with a long paragraph
    local root = support.tempdir()
    assert(fs.write(root .. "/ro.md", "alpha beta gamma delta\n"), "write failed")
    assert(os.run({ "chmod", "444", root .. "/ro.md" }) == 0, "chmod failed")

    -- Expect the write to fail with a reason and the file to stay as it was
    local fixed, err = markdown.fix_reflow(root, "ro.md", 12)
    eq(fixed, nil)
    ok(err ~= nil, "a write that fails must report a reason")
    eq(fs.read(root .. "/ro.md"), "alpha beta gamma delta\n")
end)

test("the reflow keeps a backslash from becoming a hard break", function()
    eq(markdown.reflow("aaaa bbb\\ ccc", 9), lines({ "aaaa", "bbb\\ ccc" }))
end)

test("the reflow leaves indented code and fenced code in a container whole", function()
    -- Leave a code line that follows a list closed by a heading
    local after_heading = lines({ "- item", "", "## Next", "", "    aaaa bbbb cccc dddd eeee", "" })
    eq(markdown.reflow(after_heading, 20), after_heading)

    -- Leave a code line that holds a list marker, and an item whose text is code
    local marker = lines({ "Example:", "", "    - aaaa bbbb cccc dddd", "" })
    eq(markdown.reflow(marker, 20), marker)
    local deep = lines({ "-      aaaa bbbb cccc dddd eeee", "" })
    eq(markdown.reflow(deep, 20), deep)

    -- Leave the fence of a quote inside a list item, and the head of a table without a pipe
    local nested = lines({ "- > ```", "  > aaaa bbbb cccc dddd eeee", "  > ```", "" })
    eq(markdown.reflow(nested, 20), nested)
    local head = lines({ "alpha beta gamma delta epsilon zeta eta", "a | b", "| --- | --- |", "" })
    eq(markdown.reflow(head, 30), head)
end)

test("the reflow never starts a line with a marker that would change the block", function()
    -- Keep each marker on the line of the word before it
    eq(markdown.reflow("alpha beta gamma 1. delta", 18), lines({ "alpha beta", "gamma 1. delta" }))
    eq(markdown.reflow("alpha beta gamma - delta", 17), lines({ "alpha beta", "gamma - delta" }))
    eq(markdown.reflow("alpha beta gamma # delta", 17), lines({ "alpha beta", "gamma # delta" }))
    eq(markdown.reflow("alpha beta gamma > delta", 17), lines({ "alpha beta", "gamma > delta" }))
end)

test("the reflow keeps list and quote prefixes", function()
    -- Hang a dash item two columns under its text
    eq(
        markdown.reflow("- alpha beta gamma delta epsilon\n  zeta\n", 20),
        "- alpha beta gamma\n  delta epsilon zeta\n"
    )

    -- Hang a numbered item under the width of its marker
    eq(
        markdown.reflow("10. alpha beta gamma delta epsilon zeta", 20),
        lines({ "10. alpha beta gamma", "    delta epsilon", "    zeta" })
    )

    -- Hang a nested item at its own indent
    eq(
        markdown.reflow("- top\n  - alpha beta gamma delta epsilon zeta\n", 20),
        lines({ "- top", "  - alpha beta gamma", "    delta epsilon", "    zeta", "" })
    )

    -- Repeat the prefix of a block quote on every line
    eq(
        markdown.reflow("> alpha beta gamma delta epsilon zeta", 20),
        lines({ "> alpha beta gamma", "> delta epsilon zeta" })
    )
    eq(
        markdown.reflow("> > alpha beta gamma delta epsilon", 20),
        lines({ "> > alpha beta gamma", "> > delta epsilon" })
    )

    -- Give a lazy continuation line the prefix of its quote
    eq(
        markdown.reflow("> alpha beta gamma\ndelta epsilon zeta eta", 20),
        lines({ "> alpha beta gamma", "> delta epsilon zeta", "> eta" })
    )

    -- Refill a refilled item the same as the item it came from
    local original = "1. alpha beta gamma delta epsilon zeta eta theta"
    local item = markdown.reflow(original, 20)
    eq(item, lines({ "1. alpha beta gamma", "   delta epsilon", "   zeta eta theta" }))
    eq(markdown.reflow(item, 14), markdown.reflow(original, 14))
end)

test("the reflow is idempotent", function()
    idempotent("alpha beta gamma delta epsilon zeta eta theta iota kappa\n", 20)
    idempotent("see [a long link text here](docs/a-very-long-path.md) now ok\n", 20)
    idempotent("- alpha beta gamma delta epsilon\n  - nested alpha beta gamma delta\n", 20)
    idempotent("> alpha beta gamma delta epsilon zeta\n> eta theta\n", 20)
    idempotent("aaa bbb ccc ddd\neee fff ggg hhh iii\\\njjj kkk lll mmm nnn ooo\n", 12)
    idempotent("alpha beta gamma 1. delta\n\n3. alpha beta gamma delta epsilon\n", 18)
end)

test("the reflow changes nothing in dev's own docs", function()
    -- Run the reflow over every doc the width check covers
    local files = assert(glob.walk(REPO .. "/docs", { include = { "*.md" } }))
    ok(#files > 0, "no doc found under docs")
    for _, name in files do
        local file = "docs/" .. name
        if not markdown.skipped(REPO, file) then
            local source = assert(fs.read(`{REPO}/{file}`))
            ok(markdown.reflow(source, 80) == source, `{file} changed under the reflow`)
        end
    end
end)
