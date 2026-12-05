--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local FIXTURE = "tests/lua/fixtures/runner_cases.luau"

local function run(name)
    return os.capture(
        { runtime.exe, "-l", "tests/lua/run.luau", FIXTURE, name },
        { stderr = "stdout" }
    )
end

test("the runner keeps only the cases whose name contains the filter", function()
    local out, code = run("alpha")
    eq(code, 0, out)
    ok(out:find("ok - alpha case", 1, true), out)
    ok(not out:find("beta case", 1, true), out)
end)

test("the runner runs no case for a name that matches nothing", function()
    local out, code = run("no such case")
    eq(code, 0, out)
    ok(not out:find("ok - ", 1, true), out)
end)
