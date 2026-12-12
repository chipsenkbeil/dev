--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local os = require("@dev/os")
local markdown = require("@dev/ui/markdown")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")

local function topic(): string
    return assert(fs.read(REPO .. "/tests/lua/fixtures/markdown/topic.md"))
end

local function lines(list: { string }): string
    return table.concat(list, "\n")
end

test(
    "every topic under docs renders to plain text with no heading, fence or table rule left",
    function()
        local files = assert(glob.walk(REPO .. "/docs", { include = { "*.md" } }))
        ok(#files > 0, "no topic found under docs")
        for _, name in files do
            local source = assert(fs.read(REPO .. "/docs/" .. name))
            local out = markdown(source, { width = 80, color = false })
            ok(out ~= "", `{name} rendered to nothing`)
            ok(not out:find("\27", 1, true), `{name} painted with color off`)
            ok(not ("\n" .. out):find("\n#+ "), `{name} kept a heading marker`)
            ok(not out:find("```", 1, true), `{name} kept a fence`)
            ok(not out:find("|---", 1, true), `{name} kept a table rule`)
        end
    end
)

test(
    "a topic with every construct the docs use renders to this text at 80 columns, a blank fence line keeping its indent",
    function()
        local want = lines({
            "demo: a topic whose heading never wraps, however long it is",
            "",
            "Prose with bold, code, a <placeholder> and ROOT/<repo>/<name> that is long",
            "enough to wrap at forty columns and keep going. A second source line of the same",
            "paragraph, with bold code inside it.",
            "",
            "Lists",
            "",
            "  • first with x continued here on a second source line that is long enough to",
            "    wrap under the hang",
            "    • nested item",
            "      • deeper item with bold code inside and enough words to wrap under its",
            "        hang",
            "  • second item",
            "  1. one",
            "  2. two with y",
            "  3. ten",
            "",
            "A paragraph after the lists.",
            "",
            "Tables",
            "",
            "  Name  Does",
            "  a     short",
            "  bb    A longer description that has to wrap inside its cell",
            "  x|y   p|q and bold",
            "",
            "  Flag      Kind    Default  What it does",
            "  --remote  switch  off      Runs the command on a remote runner instead of this",
            "                             machine, whatever the default is.",
            "  -C DIR    value   none     Runs as if dev started in DIR.",
            "",
            "Code",
            "",
            '  dev board add "a fenced line that is never wrapped, however long it is"',
            "",
            "  local x = 1",
            "  ",
            "  return x",
            "",
            "The last paragraph.",
            "",
        })
        eq(markdown(topic(), { width = 80, color = false }), want)
    end
)

test("the same topic wraps prose, items and cells at 40 columns", function()
    local want = lines({
        "demo: a topic whose heading never wraps, however long it is",
        "",
        "Prose with bold, code, a <placeholder>",
        "and ROOT/<repo>/<name> that is long",
        "enough to wrap at forty columns and keep",
        "going. A second source line of the same",
        "paragraph, with bold code inside it.",
        "",
        "Lists",
        "",
        "  • first with x continued here on a",
        "    second source line that is long",
        "    enough to wrap under the hang",
        "    • nested item",
        "      • deeper item with bold code",
        "        inside and enough words to wrap",
        "        under its hang",
        "  • second item",
        "  1. one",
        "  2. two with y",
        "  3. ten",
        "",
        "A paragraph after the lists.",
        "",
        "Tables",
        "",
        "  Name  Does",
        "  a     short",
        "  bb    A longer description that has to",
        "        wrap inside its cell",
        "  x|y   p|q and bold",
        "",
        "  Flag      Kind    Default  What it",
        "                             does",
        "  --remote  switch  off      Runs the",
        "                             command on",
        "                             a remote",
        "                             runner",
        "                             instead of",
        "                             this",
        "                             machine,",
        "                             whatever",
        "                             the default",
        "                             is.",
        "  -C DIR    value   none     Runs as if",
        "                             dev started",
        "                             in DIR.",
        "",
        "Code",
        "",
        '  dev board add "a fenced line that is never wrapped, however long it is"',
        "",
        "  local x = 1",
        "  ",
        "  return x",
        "",
        "The last paragraph.",
        "",
    })
    eq(markdown(topic(), { width = 40, color = false }), want)
end)

test("the same topic paints headings, strong text, code spans and fences", function()
    local want = lines({
        "\27[1mdemo:\27[0m \27[1ma\27[0m \27[1mtopic\27[0m \27[1mwhose\27[0m \27[1mheading\27[0m"
            .. " \27[1mnever\27[0m \27[1mwraps,\27[0m \27[1mhowever\27[0m \27[1mlong\27[0m"
            .. " \27[1mit\27[0m \27[1mis\27[0m",
        "",
        "Prose with \27[1mbold\27[0m, \27[36mcode\27[0m, a <placeholder>",
        "and ROOT/<repo>/<name> that is long",
        "enough to wrap at forty columns and keep",
        "going. A second source line of the same",
        "paragraph, with \27[1mbold\27[0m \27[36m\27[1mcode\27[0m \27[1minside\27[0m it.",
        "",
        "\27[1mLists\27[0m",
        "",
        "  • first with \27[36mx\27[0m continued here on a",
        "    second source line that is long",
        "    enough to wrap under the hang",
        "    • nested item",
        "      • deeper item with \27[1mbold\27[0m \27[36m\27[1mcode\27[0m",
        "        \27[1minside\27[0m and enough words to wrap",
        "        under its hang",
        "  • second item",
        "  1. one",
        "  2. two with \27[36my\27[0m",
        "  3. ten",
        "",
        "A paragraph after the lists.",
        "",
        "\27[1mTables\27[0m",
        "",
        "  \27[1mName\27[0m  \27[1mDoes\27[0m",
        "  \27[36ma\27[0m     short",
        "  \27[36mbb\27[0m    A longer description that has to",
        "        wrap inside its cell",
        "  x|y   \27[36mp|q\27[0m and \27[1mbold\27[0m",
        "",
        "  \27[1mFlag\27[0m      \27[1mKind\27[0m    \27[1mDefault\27[0m  \27[1mWhat\27[0m \27[1mit\27[0m",
        "                             \27[1mdoes\27[0m",
        "  \27[36m--remote\27[0m  switch  off      Runs the",
        "                             command on",
        "                             a remote",
        "                             runner",
        "                             instead of",
        "                             this",
        "                             machine,",
        "                             whatever",
        "                             the default",
        "                             is.",
        "  \27[36m-C\27[0m \27[36mDIR\27[0m    value   none     Runs as if",
        "                             dev started",
        "                             in DIR.",
        "",
        "\27[1mCode\27[0m",
        "",
        '  \27[36mdev board add "a fenced line that is never wrapped, however long it is"\27[0m',
        "",
        "  \27[36mlocal x = 1\27[0m",
        "  \27[36m\27[0m",
        "  \27[36mreturn x\27[0m",
        "",
        "The last paragraph.",
        "",
    })
    eq(markdown(topic(), { width = 40, color = true }), want)
end)
