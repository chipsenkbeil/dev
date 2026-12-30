--!nonstrict
-- Strict typing is adopted folder by folder
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local fetch = require("@dev/fetch")

local TARGET = "linux-x86-base"

---Build one line of `ci run --list --all --json` with the given leading fields.
local function document(head: string): string
    return `\{{head}"jobs":[\{"name":"lint","targets":["{TARGET}"]}]}`
end

-- A declared name that differs from the file stem is the pipeline dev asks ci for
test("pick returns the declared name when it differs from the file stem", function()
    local listing = document('"name":"checks","pipeline":"/repo/.ci/jobs.lua",')
    local pipeline, target = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "checks")
    eq(target, TARGET)
end)

-- An older ci client prints no name, so the stem of the pipeline path stands in
test("pick falls back to the file stem when the name is missing", function()
    local listing = document('"pipeline":"/repo/.ci/jobs.lua",')
    local pipeline = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "jobs")
end)

-- A pipeline file ending in .luau loses that suffix too
test("a luau pipeline path is named without its suffix", function()
    local listing = document('"pipeline":"/repo/.ci/jobs.luau",')
    local pipeline = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "jobs")
end)

-- A null name is what ci prints for a pipeline it did not find by a declared name
test("pick falls back to the file stem when the name is null", function()
    local listing = document('"name":null,"pipeline":"/repo/.ci/jobs.lua",')
    local pipeline = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "jobs")
end)

-- An empty name names no pipeline, so the stem stands in
test("pick falls back to the file stem when the name is empty", function()
    local listing = document('"name":"","pipeline":"/repo/.ci/jobs.lua",')
    local pipeline = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "jobs")
end)

-- A name that is not a string is ignored, so the stem stands in
test("pick falls back to the file stem when the name is a number", function()
    local listing = document('"name":7,"pipeline":"/repo/.ci/jobs.lua",')
    local pipeline = fetch.pick(listing, "lint", "Linux")
    eq(pipeline, "jobs")
end)

-- The any-kernel lookup reads the declared name the same way
test("first returns the declared name when it differs from the file stem", function()
    local listing = document('"name":"checks","pipeline":"/repo/.ci/jobs.lua",')
    local pipeline, target = fetch.first(listing, "lint")
    eq(pipeline, "checks")
    eq(target, TARGET)
end)

-- The any-kernel lookup falls back to the stem on a null name
test("first falls back to the file stem when the name is null", function()
    local listing = document('"name":null,"pipeline":"/repo/.ci/jobs.lua",')
    local pipeline = fetch.first(listing, "lint")
    eq(pipeline, "jobs")
end)
