--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local secret = require("@dev/secret")
local testenv = require("@dev/testenv")

local here = arg[0]:match("^(.*)/[^/]*$") or "."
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

-- Run a probe in a child dev, since a non-UTF-8 value cannot be set in this process
check("get names a variable whose value is not UTF-8 and never shows the value", function()
    local probe = here .. "/fixtures/secret_env.luau"
    local bytes = "bad" .. string.char(255, 254) .. "tail"
    local out, code, err = testenv.command(
        testenv.tempdir(),
        { "-l", probe, "DEV_SECRET_LUAU_BAD" },
        { env = { DEV_SECRET_LUAU_BAD = bytes } }
    )
    assert(code == 0, err)
    assert(string.find(out, "true", 1, true), out)
    assert(string.find(out, "DEV_SECRET_LUAU_BAD", 1, true), out)
    assert(string.find(out, "not UTF-8", 1, true), out)
    assert(not string.find(out, "bad", 1, true), out)
    assert(not string.find(out, "tail", 1, true), out)
end)

-- Run a probe in a child dev with a session bus address that holds no bus
if os.name() == "Linux" then
    check("keychain names the missing Secret Service and never shows a D-Bus error or the value", function()
        local dir = testenv.tempdir()
        local probe = here .. "/fixtures/secret_keychain.luau"
        local out, code, err = testenv.command(
            dir,
            { "-l", probe, "keychain:dev-test/none", VALUE },
            { clean_env = true, env = { DBUS_SESSION_BUS_ADDRESS = `unix:path={dir}/no-bus` } }
        )
        assert(code == 0, err)
        local lines = string.split(out, "\n")
        for index = 1, 2 do
            assert(string.find(lines[index], "true", 1, true), out)
            assert(string.find(lines[index], "Secret Service", 1, true), out)
            assert(string.find(lines[index], "keychain:dev-test/none", 1, true), out)
        end
        assert(not string.find(out, "no-bus", 1, true), out)
        assert(not string.find(out, "org.freedesktop", 1, true), out)
        assert(not string.find(out, VALUE, 1, true), out)
    end)
end

check("get names the six prefixes for an unknown one", function()
    local value, reason = secret.get("vault:thing")
    assert(value == nil)
    for _, prefix in { "pass:", "keychain:", "age:", "env:", "file:", "sops:" } do
        assert(string.find(reason, prefix, 1, true), reason)
    end
end)

check("get ignores prompt and timeout for an env reference", function()
    os.setenv("DEV_SECRET_LUAU_TEST", VALUE)
    local ok, value = pcall(secret.get, "env:DEV_SECRET_LUAU_TEST", { prompt = false, timeout = 0 })
    os.setenv("DEV_SECRET_LUAU_TEST", nil)
    assert(ok, value)
    assert(value == VALUE)
end)

check("get raises an argument error for a bad timeout on any reference", function()
    local expected = "timeout must be a number of seconds, 0 or more"
    for _, timeout in { -1, 0 / 0, math.huge } do
        local ok, err = pcall(secret.get, "env:DEV_SECRET_LUAU_UNSET", { timeout = timeout })
        assert(not ok)
        assert(string.find(tostring(err), expected, 1, true), err)
    end
end)

check("get refuses a timeout that is not a number", function()
    local ok = pcall(secret.get, "env:DEV_SECRET_LUAU_UNSET", { timeout = "x" })
    assert(not ok)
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
