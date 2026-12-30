--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test = testing.test
local runtime = require("@dev/runtime")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

-- Run the lint job against a recording ci and return what it ran
local function run_lint(words)
    local steps = {}
    local fake = {
        args = words,
        sh = function(command: string)
            steps[#steps + 1] = command
        end,
    }
    local previous = _G.ci
    _G.ci = fake
    local ok, err = pcall(function()
        local pipeline = runtime.dofile(`{REPO}/.ci/jobs.lua`)
        pipeline.jobs.lint.run()
    end)
    _G.ci = previous
    assert(ok, err)
    return steps
end

test("the lint job runs a bare dev lint when no words are given", function()
    local steps = run_lint({})
    local lint = steps[#steps]
    assert(lint:find("./target/debug/dev lint </dev/null", 1, true), lint)
end)

test("the lint job passes the quoted words of ci.args to dev lint", function()
    local steps = run_lint({ "--skip", "deny", "--only", "a b", "it's" })
    local lint = steps[#steps]
    local words = "./target/debug/dev lint '--skip' 'deny' '--only' 'a b' 'it'\\''s' </dev/null"
    assert(lint:find(words, 1, true), lint)
end)
