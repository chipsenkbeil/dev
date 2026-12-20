--!strict
local command = require("@dev/command")
local lock = require("@dev/lock")
local os = require("@dev/os")
local secret = require("@dev/secret")
local keychain = require("@dev/board/keychain")

local PASS_SECONDS = 10
local WAIT_SECONDS = 120
local TIMED_OUT = 124
local FAILED = 1
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"

---Read a Pomb token from the password store without a prompt, one process at a time.
---
---The Keychain answers first. A miss waits on one lock every process shares,
---reads the Keychain again in case the holder filled it, then reads the store
---with a locked store failing at once, and caches what it read.
local M = {}

export type Source = "keychain" | "pass"

---Where the token came from.
M.Source = { KEYCHAIN = "keychain", PASS = "pass" }

local function setting(name: string): string?
    local value = os.getenv(name)
    if value and value ~= "" then
        return value
    end
    return nil
end

local function cached(entry: string): string?
    local out = keychain.get(entry)
    local first = out:match("^[^\n]*") or ""
    if first:find(TOKEN_PATTERN) then
        return first
    end
    return nil
end

local function read_locked(entry: string): (string?, number, string?)
    local token = cached(entry)
    if token then
        return token, 0, M.Source.KEYCHAIN
    end
    local value, reason = secret.get("pass:" .. entry, { prompt = false, timeout = PASS_SECONDS })
    if not value then
        return nil, FAILED, reason
    end
    token = value
    keychain.put(entry, token)
    return token, 0, M.Source.PASS
end

local function lock_path(): string
    return setting("DEV_PASS_LOCK") or ("/tmp/dev-pass-" .. os.getuid() .. ".lock")
end

---Read the token of a `pass` entry.
---
---The lock is `DEV_PASS_LOCK`, else `/tmp/dev-pass-UID.lock`, and the wait for it is
---`DEV_PASS_LOCK_SECS` seconds, else 120.
---@param entry the `pass` entry
---@return the first line of the entry or the cached token, nil on failure
---@return code 0 on success, 124 when the lock wait ran out of time, 1 when the lock could not be taken or the store could not be read
---@return where the token came from, or why the read failed, nil when the lock timed out
function M.read(entry: string): (string?, number, string?)
    local token = cached(entry)
    if token then
        return token, 0, M.Source.KEYCHAIN
    end
    local wait = tonumber((setting("DEV_PASS_LOCK_SECS"))) or WAIT_SECONDS
    local started = os.monotonic()
    local handle, message = lock.lock(lock_path(), { timeout = wait })
    if not handle then
        if os.monotonic() - started >= wait then
            return nil, TIMED_OUT, nil
        end
        local why = tostring(message):gsub("%.$", "")
        return nil, FAILED, `Cannot lock {lock_path()}: {why}.`
    end
    local ran, found, code, source = pcall(read_locked, entry)
    handle:release()
    if not ran then
        error(found, 0)
    end
    return found, code, source
end

---Run `dev __board passlock ENTRY`: print the token, then `keychain` on a second
---line when the Keychain held it.
---@param entry the `pass` entry
---@return the exit code of `read`
function M.main(entry: string): number
    local token, code, source = M.read(entry)
    if not token then
        if source then
            command.note(source)
        end
        return code
    end
    os.stdout:write(token, "\n")
    if source == M.Source.KEYCHAIN then
        os.stdout:write(M.Source.KEYCHAIN, "\n")
    end
    return code
end

return M
