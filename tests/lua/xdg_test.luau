--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local claims = require("@dev/board/claims")
local store = require("@dev/board/store")
local support = require("./support")
local xdg = require("@dev/xdg")

local function with_state(value, body)
    local previous = os.getenv("XDG_STATE_HOME")
    if value then
        os.setenv("XDG_STATE_HOME", value)
    else
        os.setenv("XDG_STATE_HOME", nil)
    end
    local ok, err = pcall(body)
    if previous then
        os.setenv("XDG_STATE_HOME", previous)
    else
        os.setenv("XDG_STATE_HOME", nil)
    end
    assert(ok, err)
end

test("config_home takes an absolute XDG_CONFIG_HOME, else HOME/.config", function()
    support.with_env("XDG_CONFIG_HOME", "/srv/config", function()
        eq(xdg.config_home(), "/srv/config")
    end)
    local home = os.getenv("HOME") or ""
    for _, value in ipairs({ "config", "" }) do
        support.with_env("XDG_CONFIG_HOME", value, function()
            eq(xdg.config_home(), home .. "/.config", value)
        end)
    end
end)

test("data_home takes an absolute XDG_DATA_HOME, else HOME/.local/share", function()
    support.with_env("XDG_DATA_HOME", "/srv/data", function()
        eq(xdg.data_home(), "/srv/data")
    end)
    local home = os.getenv("HOME") or ""
    for _, value in ipairs({ "data", "" }) do
        support.with_env("XDG_DATA_HOME", value, function()
            eq(xdg.data_home(), home .. "/.local/share", value)
        end)
    end
end)

test("state-dir-absolute uses an absolute XDG_STATE_HOME as given", function()
    with_state("/srv/state", function()
        eq(xdg.state_home(), "/srv/state")
    end)
end)

test("state-dir-relative falls back to the home default for a relative or empty value", function()
    local home = os.getenv("HOME") or ""
    for _, value in ipairs({ "state", "" }) do
        with_state(value, function()
            eq(xdg.state_home(), home .. "/.local/state", value)
            eq(claims.dir(), home .. "/.local/state/dev/board", value)
            eq(store.dir(), home .. "/.local/state/dev/boards", value)
        end)
    end
    with_state(nil, function()
        eq(xdg.state_home(), home .. "/.local/state")
    end)
end)

test("state-dir-paths-kept leaves the claim and board files where they were", function()
    with_state("/srv/state", function()
        eq(claims.dir(), "/srv/state/dev/board")
        eq(store.dir(), "/srv/state/dev/boards")
    end)
end)
