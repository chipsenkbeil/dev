--!strict
local core = require("@dev/board/core")
local dev_os = require("@dev/os")
local keychain = require("@dev/board/keychain")
local passlock = require("@dev/board/passlock")
local secretref = require("@dev/board/secretref")
local tokenfile = require("@dev/board/tokenfile")

---The read of the token a Pomb backend sends, from a `pass:` entry or the role token file.
local M = {}

---The name of the variable that holds the agent name.
M.AGENT_VARIABLE = "DEV_AGENT"

---The characters a token may hold.
M.TOKEN_PATTERN = "^[%w%._~%+/=-]+$"

---The refusal text for a token reference that starts with no known prefix, with `%s` for the
---setting.
M.BAD_REF = "Set [board.pomb] %s in ~/.config/dev/config.toml to a reference that starts with"
    .. " pass:, keychain:, age:, env:, file: or sops:."

local FILE_BAD = "The token file for DEV_AGENT holds a token that is not plain text."
local FILE_EXPIRED =
    "The role token file for DEV_AGENT expired. Mint it again with `dev board token mint`."
local TIMED_OUT = 124
local ENTRY_PATTERN = "^[%w_./][%w_. /-]*$"

---Why a token could not be read.
export type TokenFailure = {
    ---why the token could not be read
    reason: core.TransportReason,
    ---what the reason names
    detail: core.TransportDetail,
}

---Tokens already read in this process, by `pass` entry.
local tokens: { [string]: string } = {}
---Entry -> true when the token came from the macOS Keychain.
local from_keychain: { [string]: boolean } = {}

---The `pass` entry a `pass:<entry>` reference names.
---@param ref the reference
---@return the entry, nil when the reference is no `pass:` reference or the entry is not plain
function M.entry_of(ref: string?): string?
    local entry = if type(ref) == "string" then ref:match("^pass:(.+)$") else nil
    if entry and entry:find(ENTRY_PATTERN) and not entry:find("..", 1, true) then
        return entry
    end
    return nil
end

---The role token the file for the current `DEV_AGENT` holds.
---@return the token, nil when there is no agent name or no file
---@return why the file is not usable
function M.filed(): (string?, string?)
    local name = dev_os.getenv(M.AGENT_VARIABLE)
    if not name or name == "" then
        return nil, nil
    end
    local found, _, reason, detail = tokenfile.read(name)
    if not found then
        return nil, reason and core.file_refusal(reason, nil, detail)
    end
    if found.expires > 0 and found.expires <= os.time() then
        return nil, FILE_EXPIRED
    end
    if not found.token:find(M.TOKEN_PATTERN) then
        return nil, FILE_BAD
    end
    return found.token, nil
end

---Read the worker token from a `pass:`, `keychain:`, `age:`, `env:`, `file:` or `sops:` reference,
---without a prompt.
---
---A locked password store fails at once instead of waiting for a pinentry. For a `pass:`
---reference on a machine with `security`, the Keychain answers first and the store is read only
---on a miss. Those reads queue on one lock shared by every process, and a process reads each
---reference once.
---@param ref the reference, such as `pass:<entry>`
---@param setting the `[board.pomb]` setting the reference came from, `token` when nil
---@return the token
---@return why it could not be read
---@return the reason and detail, nil when the reference is bad
function M.token(ref: string?, setting: string?): (string?, string?, TokenFailure?)
    local other = secretref.of(ref)
    if other then
        return secretref.read(other)
    end
    local entry = M.entry_of(ref)
    if not entry then
        return nil, M.BAD_REF:format(setting or "token"), nil
    end
    if tokens[entry] then
        return tokens[entry], nil, nil
    end
    local token, code, source = passlock.read(entry)
    local Reason = core.TransportReason
    if code == TIMED_OUT then
        return nil,
            core.transport_refusal(Reason.PASS_TIMEOUT),
            { reason = Reason.PASS_TIMEOUT, detail = {} }
    elseif code ~= 0 then
        local detail: core.TransportDetail = { entry = entry }
        return nil,
            core.transport_refusal(Reason.PASS_ENTRY, detail),
            { reason = Reason.PASS_ENTRY, detail = detail }
    end
    if not token or not token:find(M.TOKEN_PATTERN) then
        return nil,
            core.transport_refusal(Reason.PASS_EMPTY),
            { reason = Reason.PASS_EMPTY, detail = {} }
    end
    tokens[entry] = token
    from_keychain[entry] = source == passlock.Source.KEYCHAIN
    return token, nil, nil
end

---Forget a token that came from the Keychain, to send the next read to the password store.
---@param ref the `pass:<entry>` reference, the only one the Keychain holds
---@return whether the cached item was deleted and the token forgotten
function M.forget(ref: string?): boolean
    local entry = M.entry_of(ref)
    if not entry or not from_keychain[entry] then
        return false
    end
    if keychain.drop(entry) ~= 0 then
        return false
    end
    tokens[entry] = nil
    from_keychain[entry] = nil
    return true
end

return M
