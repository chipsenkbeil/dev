--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local fs = require("@dev/fs")
local support = require("./support")

testing.test("deploy is an unknown command without a script", function()
    local root = support.sandbox({}, {})
    local out, code = support.dev(root, { "deploy" })
    testing.eq(code, 2)
    testing.ok(out:find("dev: unknown command deploy\n", 1, true), out)
    fs.remove(root, { recursive = true })
end)
