--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local markdown = require("@dev/ui/markdown")
local text = require("@dev/text")

local DOC = table.concat({
    "# demo: a topic",
    "",
    "Prose with **bold** and `code` that is long enough to wrap at forty columns.",
    "",
    "## Steps",
    "",
    "- first with `x`",
    "  continued here",
    "  - nested item",
    "1. one",
    "2. two",
    "",
    "| Name | Does |",
    "|---|---|",
    "| `a` | short |",
    "| `bb` | A longer description that has to wrap inside its cell |",
    "",
    "```",
    'dev board add "a fenced line that is never wrapped, however long it is"',
    "```",
    "",
}, "\n")

test("plain rendering drops the markers and wraps prose and cells", function()
    local want = table.concat({
        "demo: a topic",
        "",
        "Prose with bold and code that is long",
        "enough to wrap at forty columns.",
        "",
        "Steps",
        "",
        "  • first with x continued here",
        "    • nested item",
        "  1. one",
        "  2. two",
        "",
        "  Name  Does",
        "  a     short",
        "  bb    A longer description that has to",
        "        wrap inside its cell",
        "",
        '  dev board add "a fenced line that is never wrapped, however long it is"',
        "",
    }, "\n")
    eq(markdown(DOC, { width = 40, color = false }), want)
end)

test("colour rendering paints headings, bold, code and the table header", function()
    local want = table.concat({
        "\27[1mdemo:\27[0m \27[1ma\27[0m \27[1mtopic\27[0m",
        "",
        "Prose with \27[1mbold\27[0m and \27[36mcode\27[0m that is long",
        "enough to wrap at forty columns.",
        "",
        "\27[1mSteps\27[0m",
        "",
        "  • first with \27[36mx\27[0m continued here",
        "    • nested item",
        "  1. one",
        "  2. two",
        "",
        "  \27[1mName\27[0m  \27[1mDoes\27[0m",
        "  \27[36ma\27[0m     short",
        "  \27[36mbb\27[0m    A longer description that has to",
        "        wrap inside its cell",
        "",
        '  \27[36mdev board add "a fenced line that is never wrapped, however long it is"\27[0m',
        "",
    }, "\n")
    eq(markdown(DOC, { width = 40, color = true }), want)
end)

test("a fenced line is never wrapped and prose never passes the width", function()
    local out = markdown(DOC, { width = 40, color = false })
    for line in out:gmatch("[^\n]+") do
        if not line:find("dev board add", 1, true) then
            ok(text.width(line) <= 40, line)
        end
    end
end)

test("a table narrower than the width keeps one line per row", function()
    local out =
        markdown(table.concat({ "| a | b |", "|---|---|", "| 1 | 2 |", "" }, "\n"), { width = 80 })
    eq(out, table.concat({ "  a  b", "  1  2", "" }, "\n"))
end)

test("empty text renders to nothing", function()
    eq(markdown("", {}), "")
end)

test("a link shows its target after its text unless the text is the target", function()
    eq(
        markdown("See [the docs](https://x.test/y) now.\n", { width = 80 }),
        "See the docs (https://x.test/y) now.\n"
    )
    eq(markdown("<https://x.test>\n", { width = 80 }), "https://x.test\n")
end)

test("a block quote prefixes each of its lines", function()
    eq(
        markdown("> quoted words\n> more\n\nafter\n", { width = 80 }),
        "> quoted words more\n\nafter\n"
    )
end)

test("a second paragraph of a list item hangs under the item", function()
    eq(markdown("- one\n\n  more\n", { width = 80 }), "  • one\n\n    more\n")
end)

test("emphasis loses its markers and keeps its words", function()
    eq(markdown("an *emphasised* word\n", { width = 80 }), "an emphasised word\n")
end)

test("code inside bold, an escaped pipe and an empty fence render cleanly", function()
    local source = table.concat({
        "**use `dev help` now**",
        "",
        "```",
        "```",
        "",
        "| a | b |",
        "|---|---|",
        "| x\\|y | `p\\|q` |",
        "",
    }, "\n")
    local want = table.concat({
        "\27[1muse\27[0m \27[36m\27[1mdev\27[0m \27[36m\27[1mhelp\27[0m \27[1mnow\27[0m",
        "",
        "  \27[1ma\27[0m    \27[1mb\27[0m",
        "  x|y  \27[36mp|q\27[0m",
        "",
    }, "\n")
    local out = markdown(source, {
        width = 80,
        color = true,
    })
    eq(out, want)
end)
