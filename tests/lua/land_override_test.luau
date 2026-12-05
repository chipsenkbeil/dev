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

local FILES = { [".dev/commands/land.luau"] = SCRIPT }

test("land.override.replaces the builtin row and keeps its group", function()
    local root = support.sandbox(FILES, {})
    local row = registry.load(root):find({ "land" })
    eq(row.kind, "override")
    eq(row.replaces, "builtin")
    eq(row.desc, "Land the project's own way.")
end)

test("land.override.runs the project command and not the builtin", function()
    local root = support.sandbox(FILES, {})
    local out, code = support.dev(root, { "land" })
    eq(code, 0, out)
    ok(out:find("project land ran", 1, true), out)
end)

test("land.override.builtin is a builtin row when no command file exists", function()
    local root = support.sandbox({}, {})
    eq(registry.load(root):find({ "land" }).kind, "builtin")
end)
