--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local secret = require("@dev/secret")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local VALUE = "s3cr3t-value-7f3a"

check("get reads the named variable", function()
    os.setenv("DEV_SECRET_LUAU_TEST", nil)
    os.setenv("DEV_SECRET_LUAU_TEST", VALUE)
    local value = secret.get("env:DEV_SECRET_LUAU_TEST")
    os.setenv("DEV_SECRET_LUAU_TEST", nil)
    assert(value == VALUE)
end)

check("get names an unset variable", function()
    local value, reason = secret.get("env:DEV_SECRET_LUAU_UNSET")
    assert(value == nil)
    assert(string.find(reason, "DEV_SECRET_LUAU_UNSET", 1, true))
end)

check("get names the four prefixes for an unknown one", function()
    local value, reason = secret.get("vault:thing")
    assert(value == nil)
    for _, prefix in { "pass:", "keychain:", "age:", "env:" } do
        assert(string.find(reason, prefix, 1, true), reason)
    end
end)

check("set refuses on env", function()
    local ok, reason = secret.set("env:DEV_SECRET_LUAU_TEST", VALUE)
    assert(ok == nil)
    assert(string.find(reason, "cannot store", 1, true), reason)
end)

check("no reason holds the secret value", function()
    os.setenv("DEV_SECRET_LUAU_TEST", VALUE)
    local _, unknown = secret.get(VALUE)
    local _, refused = secret.set("env:DEV_SECRET_LUAU_TEST", VALUE)
    local _, bad = secret.set(VALUE .. ":x", VALUE)
    os.setenv("DEV_SECRET_LUAU_TEST", nil)
    for _, reason in { unknown, refused, bad } do
        assert(not string.find(reason, VALUE, 1, true), reason)
    end
end)

if failed then
    os.exit(1)
end
