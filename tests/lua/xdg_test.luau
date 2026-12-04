--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local testing = require("@dev/testing")
local claims = require("@dev/board/claims")
local store = require("@dev/board/store")
local support = require("./support")
local xdg = require("@dev/xdg")

local function with_state(value, body)
    local previous = dev_os.getenv("XDG_STATE_HOME")
    if value then
        dev_os.setenv("XDG_STATE_HOME", value)
    else
        dev_os.setenv("XDG_STATE_HOME", nil)
    end
    local ok, err = pcall(body)
    if previous then
        dev_os.setenv("XDG_STATE_HOME", previous)
    else
        dev_os.setenv("XDG_STATE_HOME", nil)
    end
    assert(ok, err)
end

testing.test("config_home takes an absolute XDG_CONFIG_HOME, else HOME/.config", function()
    support.with_env("XDG_CONFIG_HOME", "/srv/config", function()
        testing.eq(xdg.config_home(), "/srv/config")
    end)
    local home = dev_os.getenv("HOME") or ""
    for _, value in ipairs({ "config", "" }) do
        support.with_env("XDG_CONFIG_HOME", value, function()
            testing.eq(xdg.config_home(), home .. "/.config", value)
        end)
    end
end)

testing.test("data_home takes an absolute XDG_DATA_HOME, else HOME/.local/share", function()
    support.with_env("XDG_DATA_HOME", "/srv/data", function()
        testing.eq(xdg.data_home(), "/srv/data")
    end)
    local home = dev_os.getenv("HOME") or ""
    for _, value in ipairs({ "data", "" }) do
        support.with_env("XDG_DATA_HOME", value, function()
            testing.eq(xdg.data_home(), home .. "/.local/share", value)
        end)
    end
end)

testing.test("state-dir-absolute uses an absolute XDG_STATE_HOME as given", function()
    with_state("/srv/state", function()
        testing.eq(xdg.state_home(), "/srv/state")
    end)
end)

testing.test(
    "state-dir-relative falls back to the home default for a relative or empty value",
    function()
        local home = dev_os.getenv("HOME") or ""
        for _, value in ipairs({ "state", "" }) do
            with_state(value, function()
                testing.eq(xdg.state_home(), home .. "/.local/state", value)
                testing.eq(claims.dir(), home .. "/.local/state/dev/board", value)
                testing.eq(store.dir(), home .. "/.local/state/dev/boards", value)
            end)
        end
        with_state(nil, function()
            testing.eq(xdg.state_home(), home .. "/.local/state")
        end)
    end
)

testing.test("state-dir-paths-kept leaves the claim and board files where they were", function()
    with_state("/srv/state", function()
        testing.eq(claims.dir(), "/srv/state/dev/board")
        testing.eq(store.dir(), "/srv/state/dev/boards")
    end)
end)
