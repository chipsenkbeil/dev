--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local registry = require("@dev/registry")
local support = require("./support")

local SCRIPT = table.concat({
    'local command = require("@dev/command")',
    "return command({",
    '    summary = "Land the project\'s own way.",',
    '    run = function() print("project land ran") end,',
    "})",
    "",
}, "\n")

local FILES = { [".dev/commands/vcs/land.luau"] = SCRIPT }

test("a project vcs land replaces the builtin row and keeps its group", function()
    local root = support.sandbox(FILES, {})
    local row = registry.load(root):find({ "vcs", "land" })
    eq(row.kind, "override")
    eq(row.replaces, "builtin")
    eq(row.desc, "Land the project's own way.")
end)

test("a project vcs land replaces the builtin and runs instead of it", function()
    local root = support.sandbox(FILES, {})
    local out, code = support.dev(root, { "vcs", "land" })
    eq(code, 0, out)
    ok(out:find("project land ran", 1, true), out)
end)

test("vcs land is a builtin row when no command file exists", function()
    local root = support.sandbox({}, {})
    eq(registry.load(root):find({ "vcs", "land" }).kind, "builtin")
end)

test("the old land word names no command and exits 2", function()
    local root = support.sandbox({}, {})
    eq(registry.load(root):find({ "land" }), nil)
    local out, code = support.dev(root, { "land" })
    eq(code, 2, out)
end)
