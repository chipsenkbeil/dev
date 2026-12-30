--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local floor = require("@lib/devrepo/floor")

test("a command that sets remote = false on its own line is told apart", function()
    eq(floor.sets_remote_false("return command({\n    remote = false,\n})\n"), true)
    eq(floor.sets_remote_false("return command({\n    remote = false\n})\n"), true)
    eq(floor.sets_remote_false("return command({\n    remote = true,\n})\n"), false)
    eq(floor.sets_remote_false("return command({\n    -- remote = false,\n})\n"), false)
    eq(floor.sets_remote_false("return command({})\n"), false)
end)

test("requires lists each module of one alias with its line", function()
    local text = table.concat({
        'local a = require("@dev/os")',
        "local b = require('@lib/devrepo/checks')",
        'local c = require( "@dev/lintset/rust" )',
        'local d = require("./sibling")',
    }, "\n")
    eq(floor.requires(text, "@dev/"), {
        { name = "os", line = 1 },
        { name = "lintset/rust", line = 3 },
    })
    eq(floor.requires(text, "@lib/"), { { name = "devrepo/checks", line = 2 } })
end)

test("reached libs follows a require through the modules it reaches", function()
    local files = {
        [".dev/lib/a.luau"] = 'local b = require("@lib/b")\nlocal x = require("@lib/missing")',
        [".dev/lib/b.luau"] = 'local a = require("@lib/a")',
        [".dev/lib/idle.luau"] = "return {}",
    }
    local seeds = { 'local a = require("@lib/a")' }
    local reached = floor.reached_libs(seeds, function(path: string): string?
        return files[path]
    end)
    eq(reached, { ".dev/lib/a.luau", ".dev/lib/b.luau" })
end)

test("missing modules names each require the floor lacks, by file and line", function()
    local texts = {
        [".dev/commands/b.luau"] = 'local x = require("@dev/os")\nlocal y = require("@dev/gone")',
        [".dev/commands/a.luau"] = 'local z = require("@dev/also_gone")',
    }
    local held = { os = true }
    local missing = floor.missing_modules(texts, function(name: string): boolean
        return held[name] == true
    end)
    eq(missing, {
        { file = ".dev/commands/a.luau", line = 1, name = "also_gone" },
        { file = ".dev/commands/b.luau", line = 2, name = "gone" },
    })
end)

test("nonstrict turns a strict first line and no other line", function()
    eq(floor.nonstrict("--!strict\nlocal x = 1\n"), "--!nonstrict\nlocal x = 1\n")
    eq(floor.nonstrict("--!nonstrict\nlocal x = 1\n"), "--!nonstrict\nlocal x = 1\n")
    eq(floor.nonstrict("-- note\n--!strict\n"), "-- note\n--!strict\n")
    eq(floor.nonstrict("--!strictly\n"), "--!strictly\n")
end)

test("findings keep the first line of each message and drop the declarations folder", function()
    local out = table.concat({
        "/work/.dev/commands/a.luau(5,3): TypeError: Key 'x' not found",
        "    in a long continuation line",
        "./.dev/helpers/b.luau(2,1): TypeError: " .. string.rep("w", 300),
        "/work/.dev/types/vcs.luau(118,1): TypeError: inside the declarations",
        ".dev/types/os.luau(1,1): TypeError: inside the declarations",
    }, "\n")
    local found = floor.findings(out, "/work")
    eq(#found, 2)
    eq(
        found[1],
        { file = ".dev/commands/a.luau", line = 5, message = "TypeError: Key 'x' not found" }
    )
    eq(found[2].file, ".dev/helpers/b.luau")
    eq(found[2].line, 2)
    eq(#found[2].message, 203)
end)

test("plan reads remote = false commands and helpers, and the libs they reach", function()
    local files = {
        [".dev/commands/local.luau"] = '--!strict\nremote = false,\nlocal l = require("@lib/used")',
        [".dev/commands/default.luau"] = 'local l = require("@lib/other")',
        [".dev/helpers/h.luau"] = "local x = 1",
        [".dev/lib/used.luau"] = "--!strict\nreturn 1",
        [".dev/lib/other.luau"] = "return 2",
    }
    local plan = floor.plan(
        { ".dev/commands/default.luau", ".dev/commands/local.luau" },
        { ".dev/helpers/h.luau" },
        { ".dev/lib/other.luau", ".dev/lib/used.luau" },
        function(path: string): string?
            return files[path]
        end
    )
    eq(plan.analyzed, { ".dev/commands/local.luau", ".dev/helpers/h.luau", ".dev/lib/used.luau" })
    local required = {}
    for path in pairs(plan.required) do
        required[#required + 1] = path
    end
    table.sort(required)
    eq(required, {
        ".dev/commands/default.luau",
        ".dev/commands/local.luau",
        ".dev/helpers/h.luau",
        ".dev/lib/used.luau",
    })
    eq(
        plan.copies[".dev/commands/local.luau"],
        '--!nonstrict\nremote = false,\nlocal l = require("@lib/used")'
    )
    eq(plan.copies[".dev/lib/used.luau"], "--!nonstrict\nreturn 1")
    eq(plan.copies[".dev/lib/other.luau"], "return 2")
    eq(plan.copies[".dev/commands/default.luau"], nil)
end)
