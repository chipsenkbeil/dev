--!strict
local os = require("@dev/os")

local TIMEOUT_SECONDS = 3
local NOT_FOUND = 44
local FAILED = 1
local UNKNOWN_SUBCOMMAND = 2
local SERVICE_PREFIX = "dev-pomb-token:"
local ENTRY_PATTERN = "^[%w_./ %-]+$"
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"
local CHILD_UNSET = { "BASH_ENV", "ENV", "PS4", "VERBOSE" }

---The macOS Keychain cache of Pomb tokens read from the password store, one generic
---password per password store entry, each call limited to 3 seconds.
---A token reaches the Keychain on standard input, never in an argument list.
local M = {}

local function account(): string
    local user = os.getenv("USER")
    if user and user ~= "" then
        return user
    end
    local out = os.capture({ "id", "-un" }, { stderr = "null" })
    return (out:gsub("\n$", ""))
end

local function security(args: { string }, input: string?): (string, number)
    local argv = { "security" }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return os.capture_timed(
        argv,
        TIMEOUT_SECONDS,
        { input = input, unset = CHILD_UNSET, stderr = "null" }
    )
end

local function usable(entry: unknown): boolean
    return os.which("security") ~= nil
        and type(entry) == "string"
        and entry:find(ENTRY_PATTERN) ~= nil
end

---Read the cached token of an entry.
---@param entry the `pass` entry
---@return what `security` wrote, the token and a newline when found
---@return code 0 when found, 1 when `security` is missing or the entry is not usable, else the code of `security`
function M.get(entry: string): (string, number)
    if not usable(entry) then
        return "", FAILED
    end
    return security({
        "find-generic-password",
        "-a",
        account(),
        "-s",
        SERVICE_PREFIX .. entry,
        "-w",
    })
end

---Cache the token of an entry, replacing any cached one.
---@param entry the `pass` entry
---@param token the token
---@return code 0 when stored, 1 when `security` is missing or the entry or token is not usable, else the code of `security`
function M.put(entry: string, token: string): number
    if not usable(entry) or not token:find(TOKEN_PATTERN) then
        return FAILED
    end
    local line = string.format(
        'add-generic-password -U -a "%s" -s "%s" -T /usr/bin/security -w "%s"\n',
        account(),
        SERVICE_PREFIX .. entry,
        token
    )
    local _, code = security({ "-i" }, line)
    return code
end

---Delete the cached token of an entry.
---@param entry the `pass` entry
---@return code 0 when it is gone or was never there, else 1
function M.drop(entry: string): number
    if not usable(entry) then
        return FAILED
    end
    local _, code = security({
        "delete-generic-password",
        "-a",
        account(),
        "-s",
        SERVICE_PREFIX .. entry,
    })
    if code == 0 or code == NOT_FOUND then
        return 0
    end
    return FAILED
end

---Run `dev __board keychain SUBCOMMAND ENTRY`: get prints the token, put reads
---it from standard input, drop deletes it.
---@param subcommand `get`, `put` or `drop`
---@param entry the `pass` entry
---@return the exit code, 2 for an unknown subcommand
function M.main(subcommand: string?, entry: string?): number
    if entry == nil or not usable(entry) then
        return FAILED
    end
    if subcommand == "get" then
        local out, code = M.get(entry)
        os.stdout:write(out)
        return code
    elseif subcommand == "put" then
        return M.put(entry, os.stdin:read("*l") or "")
    elseif subcommand == "drop" then
        return M.drop(entry)
    end
    return UNKNOWN_SUBCOMMAND
end

return M
