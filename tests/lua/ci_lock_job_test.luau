--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local runtime = require("@dev/runtime")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

-- Run the lock job against a recording ci and return what it ran
local function run_lock(words)
    local steps = {}
    local artifacts = {}
    local fake = {
        args = words,
        sh = function(command: string)
            steps[#steps + 1] = command
        end,
        capture = function()
            return "/work"
        end,
        artifact = function(path: string)
            artifacts[#artifacts + 1] = path
        end,
    }
    local previous = _G.ci
    _G.ci = fake
    local ok, err = pcall(function()
        local pipeline = runtime.dofile(REPO .. "/.ci/jobs.lua")
        pipeline.jobs.lock.run()
    end)
    _G.ci = previous
    assert(ok, err)
    return steps, artifacts
end

test("the lock job runs cargo fetch when no words are given", function()
    local steps, artifacts = run_lock({})
    local resolve = steps[#steps]
    assert(resolve:find("cargo fetch && git diff > lock.patch", 1, true), resolve)
    assert(not resolve:find("cargo update", 1, true), resolve)
    eq(artifacts, { "/work/lock.patch" })
end)

test("the lock job runs cargo update with each word quoted", function()
    local steps = run_lock({ "-p", "serde", "a b", "it's" })
    local resolve = steps[#steps]
    local update = "cargo update '-p' 'serde' 'a b' 'it'\\''s' && git diff > lock.patch"
    assert(resolve:find(update, 1, true), resolve)
    assert(not resolve:find("cargo fetch", 1, true), resolve)
end)
