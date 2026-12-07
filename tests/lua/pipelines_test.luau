--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local pipelines = require("@dev/pipelines")

test("the base pipeline runs on the target it is given", function()
    local text = pipelines.jobs(false, "linux-x86-dev")
    ok(text:find('target = "linux-x86-dev"', 1, true), text)
    eq(text:find("@TARGET@", 1, true), nil)
end)

test("the rust pipeline runs on the target it is given", function()
    local text = pipelines.jobs(true, "linux-x86-rust")
    ok(text:find('target = "linux-x86-rust"', 1, true), text)
    eq(text:find("@TARGET@", 1, true), nil)
end)

test("each starter pipeline declares the name of the .ci/jobs.lua file it is written to", function()
    for _, rust in ipairs({ false, true }) do
        local text = pipelines.jobs(rust)
        ok(text:find('\n    name = "jobs",\n', 1, true), text)
    end
end)

test("a pipeline with no target gets the TARGET placeholder", function()
    for _, rust in ipairs({ false, true }) do
        local text = pipelines.jobs(rust)
        ok(text:find('target = "TARGET"', 1, true), text)
    end
end)
