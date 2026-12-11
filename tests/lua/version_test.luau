--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local version = require("@dev/version")

test("compare orders versions by major, then minor, then patch", function()
    eq(version.compare("0.1.0", "0.1.0"), 0)
    eq(version.compare("0.1.0", "0.2.0"), -1)
    eq(version.compare("0.10.0", "0.9.9"), 1)
    eq(version.compare("1.0.0", "0.99.99"), 1)
    eq(version.compare("0.1.2", "0.1.10"), -1)
end)

test("compare puts a pre-release before its release", function()
    eq(version.compare("1.0.0-rc.1", "1.0.0"), -1)
    eq(version.compare("0.10.0", "1.0.0-rc.1"), -1)
end)

test("compare names the malformed argument", function()
    local order, reason, bad = version.compare("1.2", "0.1.0")
    eq(order, nil)
    eq(reason, version.Reason.MALFORMED)
    eq(bad, "1.2")
    order, reason, bad = version.compare("0.1.0", "x.y.z")
    eq(order, nil)
    eq(reason, version.Reason.MALFORMED)
    eq(bad, "x.y.z")
end)

test("current returns a well-formed version", function()
    local current = assert(version.current())
    eq(version.compare(current, current), 0)
end)
