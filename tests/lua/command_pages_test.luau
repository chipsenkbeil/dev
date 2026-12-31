--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local command = require("@dev/command")
local fs = require("@dev/fs")
local help = require("@dev/help")
local os = require("@dev/os")
local registry = require("@dev/registry")
local runtime = require("@dev/runtime")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local PAGES = "generated/commands"

local GREET = table.concat({
    [[return require("@dev/command")({]],
    [[    summary = "Say hello.",]],
    [[    runs_local = true,]],
    [[    flags = {]],
    [[        { name = "loud", short = "l", help = "Shout it." },]],
    [[        { name = "times", kind = "number", default = 1, help = "How often." },]],
    [[        { name = "tag", kind = "string", repeatable = true, help = "A tag." },]],
    [[        { name = "mood", kind = "string", choices = { "glad", "sad" }, required = true },]],
    [[    },]],
    [[    args = {]],
    [[        { name = "who", required = true, help = "Who to greet." },]],
    [[        { name = "more", list = true },]],
    [[    },]],
    [[    long = "Greets *someone*.\n\n- a `raw` list\n",]],
    [[    see_also = { "flags", "remote" },]],
    [[    run = function()]],
    [[        return 0]],
    [[    end,]],
    [[})]],
    "",
}, "\n")

local function command_source(summary, extra)
    local head = 'return require("@dev/command")({ summary = "%s", %s '
    return string.format(head, summary, extra or "") .. "run = function() return 0 end })\n"
end

local function fixture(extra)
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
    for name, source in pairs(extra or {}) do
        files[name] = source
    end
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

test("a short form has no command page of its own", function()
    -- Stand a short form beside the command it names
    local reg = fixture({
        ["go.luau"] = 'return require("@dev/command")({ short_for = { "greet" } })\n',
    })

    -- Expect no page and no reason for the short form, and the leaf's page as before
    local page, why = help.markdown(reg, { "go" })
    eq(page, nil)
    eq(why, nil)
    ok(help.markdown(reg, { "greet" }) ~= nil)
end)

test("a page is nil with the reason when a spec fails to load", function()
    local reg = fixture({
        ["broken.luau"] = 'error("spec exploded")\n',
        ["grp/bad.luau"] = 'error("sub exploded")\n',
    })
    local page, why = help.markdown(reg, { "broken" })
    eq(page, nil)
    ok(why:find("The spec of broken does not load.", 1, true), why)
    ok(why:find("xploded", 1, true), why)
    local parent, parent_why = help.markdown(reg, { "grp" })
    eq(parent, nil)
    ok(parent_why:find("The spec of grp bad does not load.", 1, true), parent_why)
    ok(parent_why:find("xploded", 1, true), parent_why)
end)

local function dying(body)
    local original = command.die
    command.die = function(msg: string)
        error(msg, 0)
    end
    local passed, err = pcall(body)
    command.die = original
    return passed, err
end

local function failing_spec(words)
    local reg = fixture()
    local row = assert(reg:view(registry.Source.BUILTIN):find(words))
    reg.specs[row.script] = false
    reg.reasons[row.script] = "boom"
    return reg
end

test("the pages stop and name the command when a built-in spec fails to load", function()
    local cases = {
        { words = { "lint" }, message = "Cannot render the page of dev lint. The spec of lint" },
        {
            words = { "vcs", "ws", "new" },
            message = "Cannot render the page of dev vcs. The spec of vcs ws new",
        },
    }
    for _, case in ipairs(cases) do
        local passed, err = dying(function()
            return help.markdown_pages(failing_spec(case.words))
        end)
        eq(passed, false, case.message)
        ok(tostring(err):find(case.message .. " does not load. Boom.", 1, true), tostring(err))
    end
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
    ok(by_name.vcs:find("\n### dev vcs ws new\n", 1, true), by_name.vcs)
    eq(by_name.ws, nil)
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

test("applying stops and names the page when a leftover page cannot be deleted", function()
    local root = stale_root()
    assert(fs.remove(`{root}/{PAGES}/gone.md`))
    assert(fs.mkdir(`{root}/{PAGES}/gone.md`))
    assert(fs.write(`{root}/{PAGES}/gone.md/inner`, "x"))
    local passed, err = dying(function()
        return help.sync_pages(root, PAGE_SET, true)
    end)
    eq(passed, false)
    ok(tostring(err):find(`Cannot delete {PAGES}/gone.md.`, 1, true), tostring(err))
    ok(fs.is_dir(`{root}/{PAGES}/gone.md`), "the leftover was removed")
end)

test("dev docs writes the command pages under generated/commands", function()
    local root = support.tempdir()
    local stale = help.sync_pages(root, PAGE_SET, true)
    eq(stale, { "generated/commands/a.md", "generated/commands/b.md", "generated/commands/c.md" })
    eq(fs.read(`{root}/generated/commands/a.md`), "# dev a\n")
    eq(fs.list(`{root}/docs`), nil)
end)

test("the committed pages match what the specs render", function()
    local reg = registry.load(REPO, { warn = function() end })
    local stale = help.sync_pages(REPO, help.markdown_pages(reg), false)
    eq(stale, {}, `run dev docs, these pages are stale: {table.concat(stale, ", ")}`)
end)

test("the board label page names --remove as the way to take a label off", function()
    local reg = registry.load(REPO, { warn = function() end })
    local page = assert(help.markdown(reg, { "board", "label" }))
    ok(page:find("`--remove <string>`: A label to take off the card", 1, true), page)
    ok(page:find("Labels to add, with an optional + in front", 1, true), page)
    ok(not page:find("or - in front", 1, true), page)
end)

test("the command pages are neither help topics nor embedded docs", function()
    eq(runtime.asset(`{PAGES}/lint.md`), nil)
    eq(runtime.assets(PAGES) or {}, {})
    local out, code = os.capture({ runtime.exe, "help", "--check-topics" }, { cwd = REPO })
    eq(code, 0, out)
end)
