--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local function holds(text, part)
    ok(text:find(part, 1, true), string.format("expected %q inside %q", part, text))
end

local function plant(files)
    local root = support.tempdir()
    for path, text in pairs(files) do
        assert(fs.mkdir(root .. "/" .. path:match("^(.*)/[^/]*$"), { parents = true }))
        assert(fs.write(root .. "/" .. path, text))
    end
    return root
end

local function analyze(root, file)
    return os.capture({ "luau-analyze", file }, { cwd = root, stderr = "stdout" })
end

local function run_dev(root, main)
    assert(fs.write(root .. "/main.luau", main))
    return os.capture({ runtime.exe, "-l", root .. "/main.luau" }, { stderr = "stdout" })
end

local function strict_file(require_line)
    return table.concat({ "--!strict", require_line, "return v", "" }, "\n")
end

test("require picks the module luau-analyze picks for an init file and @self", function()
    -- Fail when luau-analyze is missing, since the parity check needs it
    ok(os.which("luau-analyze"), "luau-analyze is not on PATH")

    -- Plant the trees and run both tools on each
    local lib = strict_file('local v: boolean = require("@lib/x")')
    local both = plant({
        ["a/.luaurc"] = '{ "aliases": { "lib": "./far" } }\n',
        ["a/b/.luaurc"] = '{ "aliases": { "lib": "./near" } }\n',
        ["a/far/x.luau"] = 'return "far"\n',
        ["a/b/near/x.luau"] = "return 5\n",
        ["a/b/init.luau"] = lib,
        ["a/b/f.luau"] = lib,
    })
    local own = plant({
        ["a/b/.luaurc"] = '{ "aliases": { "only": "./own" } }\n',
        ["a/b/own/x.luau"] = "return 5\n",
        ["a/b/init.luau"] = strict_file('local v = require("@only/x")'),
    })
    local itself = plant({ ["a/g.luau"] = strict_file('local v = require("@self")') })

    -- Expect both tools to read init.luau through the parent .luaurc and f.luau its own
    holds(analyze(both, "a/b/init.luau"), "but got 'string'")
    holds(analyze(both, "a/b/f.luau"), "but got 'number'")
    eq(run_dev(both, 'print(require("./a/b"), require("./a/b/f"))\n'), "far\t5\n")

    -- Expect both tools to refuse the require from the init file
    holds(analyze(own, "a/b/init.luau"), "Unknown require")
    holds(run_dev(own, 'require("./a/b")\n'), 'defines the alias "@only"')

    -- Expect both tools to report the file requiring itself
    holds(analyze(itself, "a/g.luau"), "Cyclic dependencies")
    holds(run_dev(itself, 'require("./a/g")\n'), "loop or previous error loading module")
end)
