--!strict
local core = require("@dev/board/core")
local secret = require("@dev/secret")

local OTHER_PREFIXES = { "keychain", "age", "env", "file", "sops" }
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"

---The board token read from a `keychain:`, `age:`, `env:`, `file:` or `sops:` reference through
---`dev.secret`, once per reference in a process.
local M = {}

export type Failure = {
    ---why the token could not be read
    reason: core.TransportReason,
    ---what the reason names
    detail: core.TransportDetail,
}

local cache: { [string]: string } = {}

---Tell whether a reference is one this module reads.
---@param ref the `[board.pomb] token` setting
---@return the reference, nil for a `pass:` reference or a bad one
function M.of(ref: string?): string?
    local prefix = if type(ref) == "string" then ref:match("^(%a+):.") else nil
    if prefix and table.find(OTHER_PREFIXES, prefix) then
        return ref
    end
    return nil
end

---Read the token a reference names, without a prompt.
---@param ref a reference that `of` returned
---@return the token
---@return why it could not be read
---@return the reason and detail
function M.read(ref: string): (string?, string?, Failure?)
    if cache[ref] then
        return cache[ref], nil, nil
    end
    local Reason = core.TransportReason
    local found, why = secret.get(ref, { prompt = false })
    if not found then
        local detail: core.TransportDetail = { reference = ref, message = why }
        return nil,
            core.transport_refusal(Reason.SECRET, detail),
            { reason = Reason.SECRET, detail = detail }
    end
    if not found:find(TOKEN_PATTERN) then
        return nil,
            core.transport_refusal(Reason.PASS_EMPTY),
            { reason = Reason.PASS_EMPTY, detail = {} }
    end
    cache[ref] = found
    return found, nil, nil
end

return M
