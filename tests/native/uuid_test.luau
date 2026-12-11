--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local uuid = require("@dev/uuid")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local SHAPE = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-(%x)%x%x%x%-(%x)%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

local function version_and_variant(id)
    local version, variant = string.match(id, SHAPE)
    assert(version, id)
    return version, variant
end

local TICK_DEADLINE_SECS = 5

-- The first 13 characters of a version 7 id hold its millisecond
local function next_millisecond(previous)
    local deadline = os.monotonic() + TICK_DEADLINE_SECS
    while os.monotonic() < deadline do
        local id = uuid.v7()
        if string.sub(id, 1, 13) ~= string.sub(previous, 1, 13) then
            return id
        end
    end
    error("the clock did not reach a new millisecond")
end

check("v4 returns a lowercase hyphenated id of version 4 with the RFC variant", function()
    local id = uuid.v4()
    local version, variant = version_and_variant(id)
    assert(version == "4")
    assert(string.find(variant, "[89ab]"), variant)
    assert(id == string.lower(id))
end)

check("v4 ids differ from call to call", function()
    local seen = {}
    for _ = 1, 100 do
        local id = uuid.v4()
        assert(not seen[id], id)
        seen[id] = true
    end
end)

check("v7 returns a lowercase hyphenated id of version 7 with the RFC variant", function()
    local id = uuid.v7()
    local version, variant = version_and_variant(id)
    assert(version == "7")
    assert(string.find(variant, "[89ab]"), variant)
    assert(id == string.lower(id))
end)

check("v7 ids sort by creation time", function()
    local ids = { uuid.v7() }
    for _ = 2, 5 do
        table.insert(ids, next_millisecond(ids[#ids]))
    end
    local sorted = table.clone(ids)
    table.sort(sorted)
    for index, id in ids do
        assert(sorted[index] == id, `{index}: {id} sorts to {sorted[index]}`)
    end
end)

check("v7 ids made in one burst stay distinct", function()
    local seen = {}
    for _ = 1, 100 do
        local id = uuid.v7()
        assert(not seen[id], id)
        seen[id] = true
    end
end)

if failed then
    os.exit(1)
end
