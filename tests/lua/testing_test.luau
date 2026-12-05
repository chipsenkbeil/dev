--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, raises = testing.test, testing.eq, testing.raises

test("eq compares nested tables deeply", function()
    eq({ a = { 1, 2 } }, { a = { 1, 2 } })
end)

test("eq compares cyclic tables without overflowing the stack", function()
    local function cyclic(leaf)
        local node = { leaf = leaf }
        node.self = node
        return node
    end
    eq(cyclic(1), cyclic(1))
    raises(function()
        eq(cyclic(1), cyclic(2))
    end, "want")
end)

test("eq failure message shows both values", function()
    raises(function()
        eq(1, 2)
    end, "want 2")
end)

test("eq failure names its message argument", function()
    raises(function()
        eq(1, 2, "ctx")
    end, "want 2\nctx$")
end)

test("raises matches the error message", function()
    raises(function()
        error("boom")
    end, "boom")
end)

test("skip raises an error that names its reason", function()
    local ok, err = pcall(testing.skip, "no flock here")
    eq(ok, false)
    eq(getmetatable(err), testing.Skip)
    eq(err.reason, "no flock here")
end)
