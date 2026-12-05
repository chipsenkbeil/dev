--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local support = require("./support")

test("deploy is an unknown command without a script", function()
    local root = support.sandbox({}, {})
    local out, code = support.dev(root, { "deploy" })
    eq(code, 2)
    ok(out:find("dev: unknown command deploy\n", 1, true), out)
    fs.remove(root, { recursive = true })
end)
