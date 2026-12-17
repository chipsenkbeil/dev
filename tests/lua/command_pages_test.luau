--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local help = require("@dev/help")
local os = require("@dev/os")
local registry = require("@dev/registry")
local runtime = require("@dev/runtime")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local PAGES = "docs/commands"

local GREET = [[
return require("@dev/command")({
    summary = "Say hello.",
    runs_local = true,
    flags = {
        { name = "loud", short = "l", help = "Shout it." },
        { name = "times", kind = "number", default = 1, help = "How often." },
        { name = "tag", kind = "string", repeatable = true, help = "A tag." },
        { name = "mood", kind = "string", choices = { "glad", "sad" }, required = true },
    },
    args = {
        { name = "who", required = true, help = "Who to greet." },
        { name = "more", list = true },
    },
    long = "Greets *someone*.\n\n- a `raw` list\n",
    see_also = { "flags", "remote" },
    run = function()
        return 0
    end,
})
]]

local function command_source(summary, extra)
    local head = 'return require("@dev/command")({ summary = "%s", %s '
    return string.format(head, summary, extra or "") .. "run = function() return 0 end })\n"
end

local function fixture()
    local root = support.tempdir()
    local files = {
        ["greet.luau"] = GREET,
        ["secret.luau"] = command_source("Hidden.", "hidden = true,"),
        ["grp/one.luau"] = command_source(
            "The first.",
            'flags = { { name = "x", help = "An x." } },'
        ),
        ["grp/two.luau"] = command_source("The second.", "hidden = true,"),
        ["grp/deep/three.luau"] = command_source("The third."),
    }
    for name, source in pairs(files) do
        local path = `{root}/.dev/commands/{name}`
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, source))
    end
    return registry.load(root, { warn = function() end })
end

test("a page holds every part of a spec and keeps the long text raw", function()
    local page = help.markdown(fixture(), { "greet" })
    eq(
        page,
        table.concat({
            "# dev greet",
            "",
            "Say hello.",
            "",
            "Runs here under the remote default, see `dev help remote`.",
            "",
            "**Usage**",
            "",
            "```",
            "dev greet [flags] <who> [more...]",
            "```",
            "",
            "**Flags**",
            "",
            "- `-l, --loud`: Shout it.",
            "- `--times <number>`: How often. (default 1)",
            "- `--tag <string>`: A tag. (repeatable)",
            "- `--mood <string>` (required; one of glad, sad)",
            "",
            "**Arguments**",
            "",
            "- `<who>`: Who to greet. (required)",
            "- `[more...]` (list)",
            "",
            "Greets *someone*.",
            "",
            "- a `raw` list",
            "",
            "See `dev help flags`, `dev help remote`.",
            "",
        }, "\n")
    )
end)

test("a parent page has a section per visible subcommand and none for a hidden one", function()
    local reg = fixture()
    local page = help.markdown(reg, { "grp" })
    ok(page:find("^# dev grp\n"), page)
    ok(page:find("\n## dev grp one\n\nThe first%.\n"), page)
    ok(page:find("\n- `%-%-x`: An x%.\n"), page)
    ok(page:find("\n## dev grp deep\n"), page)
    ok(page:find("\n### dev grp deep three\n\nThe third%.\n"), page)
    ok(not page:find("two", 1, true), page)
end)

test("a hidden or unknown command has no page", function()
    local reg = fixture()
    eq(help.markdown(reg, { "secret" }), nil)
    eq(help.markdown(reg, { "grp", "two" }), nil)
    eq(help.markdown(reg, { "nosuch" }), nil)
end)

test("the pages cover the visible built-in commands and leave out the project layer", function()
    local pages = help.markdown_pages(fixture())
    local by_name = {}
    local names = {}
    for _, page in ipairs(pages) do
        by_name[page.name] = page.text
        names[#names + 1] = page.name
    end
    ok(by_name.lint, "lint has a page")
    ok(by_name.ws:find("\n## dev ws new\n", 1, true), by_name.ws)
    eq(by_name.greet, nil)
    eq(by_name.grp, nil)
    eq(by_name.help, nil)
    local sorted = { table.unpack(names) }
    table.sort(sorted)
    eq(names, sorted)
end)

local PAGE_SET = {
    { name = "a", text = "# dev a\n" },
    { name = "b", text = "# dev b\n" },
    { name = "c", text = "# dev c\n" },
}

local function stale_root()
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/{PAGES}`, { parents = true }))
    assert(fs.write(`{root}/{PAGES}/a.md`, "# dev a\n"))
    assert(fs.write(`{root}/{PAGES}/b.md`, "# dev b, edited\n"))
    assert(fs.write(`{root}/{PAGES}/gone.md`, "# dev gone\n"))
    return root
end

test("a changed, missing or leftover page is named as stale and left alone", function()
    local root = stale_root()
    local stale = help.sync_pages(root, PAGE_SET, false)
    eq(stale, { `{PAGES}/b.md`, `{PAGES}/c.md`, `{PAGES}/gone.md` })
    eq(fs.read(`{root}/{PAGES}/b.md`), "# dev b, edited\n")
    eq(fs.read(`{root}/{PAGES}/c.md`), nil)
    ok(fs.is_file(`{root}/{PAGES}/gone.md`), "gone.md was deleted")
end)

test("applying the pages writes the changed ones and deletes the leftover ones", function()
    local root = stale_root()
    local stale = help.sync_pages(root, PAGE_SET, true)
    eq(stale, { `{PAGES}/b.md`, `{PAGES}/c.md`, `{PAGES}/gone.md` })
    eq(fs.read(`{root}/{PAGES}/a.md`), "# dev a\n")
    eq(fs.read(`{root}/{PAGES}/b.md`), "# dev b\n")
    eq(fs.read(`{root}/{PAGES}/c.md`), "# dev c\n")
    ok(not fs.is_file(`{root}/{PAGES}/gone.md`), "gone.md was kept")
    eq(help.sync_pages(root, PAGE_SET, true), {})
end)

test("the committed pages match what the specs render", function()
    local reg = registry.load(REPO, { warn = function() end })
    local stale = help.sync_pages(REPO, help.markdown_pages(reg), false)
    eq(stale, {}, `run dev docs, these pages are stale: {table.concat(stale, ", ")}`)
end)

test("the command pages are neither help topics nor embedded docs", function()
    eq(runtime.asset(`{PAGES}/lint.md`), nil)
    eq(runtime.assets(PAGES) or {}, {})
    for _, name in ipairs(runtime.assets("docs")) do
        ok(name ~= "commands", name)
    end
    local out, code = os.capture({ runtime.exe, "help", "--check-topics" }, { cwd = REPO })
    eq(code, 0, out)
end)
