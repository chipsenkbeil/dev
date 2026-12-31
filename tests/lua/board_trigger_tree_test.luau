--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local trigger = require("@dev/board/trigger")
local support = require("./support")

local STUB = table.concat({
    "#!/bin/sh",
    'case "$*" in',
    '"--json --version") echo \'{"protocol":147}\' ;;',
    '*"run --list"*)',
    '    echo \'{"name":"jobs","pipeline":"/p/.ci/jobs.lua","on":{"change":true}}\'',
    '    echo \'{"name":"local","pipeline":"/p/.ci/local.lua","on":{"trunk":true}}\'',
    "    ;;",
    "esac",
    "",
}, "\n")

test("a pipeline named local is not matched by the value of the tree flag", function()
    -- Put a fake ci that lists a trigger-only pipeline named local on the path
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    local original = os.getenv("PATH")
    os.setenv("PATH", bin .. ":" .. original)
    local root = assert(fs.realpath(support.tempdir()))

    -- Judge a row that runs a change pipeline on the local tree, and one that runs the pipeline
    local passed, err = pcall(function()
        eq(trigger.row_problem(root, { checks = { "ci run jobs --tree local" } }), nil)
        local why = trigger.row_problem(root, { checks = { "ci run local --tree local" } })
        ok(why and why:find("runs the local pipeline", 1, true), why)
    end)
    os.setenv("PATH", original)
    assert(passed, err)
end)
