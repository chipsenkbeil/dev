--!strict
local core = require("@dev/board/core")
local json = require("@dev/json")
local pombauth = require("@dev/board/pombauth")
local pombroles = require("@dev/board/pombroles")
local shape = require("@dev/shape")
local tokenfile = require("@dev/board/tokenfile")

local present = json.present

---The calls that issue a child token of the token in use and revoke it.
local M = {}

---The most hours Pomb lets a role token live.
M.MAX_TOKEN_HOURS = 8

local CHILDREN_PATH = "/api/v1/auth/tokens/children"
local CONFLICT = 409
local NOT_FOUND = 404
local UNKNOWN_ROLE = pombroles.CODES.UNKNOWN_ROLE
local TOO_MANY_REQUESTS = 429
local FORBIDDEN = 403
local EXCEEDS_GRANT = pombroles.CODES.EXCEEDS_GRANT
local HTTP_ERROR = 400

---The retries and seconds of waiting a 429 may cost a request.
export type Budget = {
    ---the retries a 429 may cost
    retries: number,
    ---the seconds of waiting a 429 may cost
    total_seconds: number,
}

---The retries and seconds of waiting a 429 may cost a mint.
M.MINT_BUDGET = { retries = 30, total_seconds = 60 }

---What the calls need from a Pomb backend.
export type Calls = {
    ---the backend's requests, rows and role lookup
    transport: pombroles.Transport,
    ---set the waiting a 429 may cost the requests that follow, nil for the usual budget
    pace: (budget: Budget?) -> (),
}

---Delete the child token of the token in use that was issued as `name` on
---Pomb, and leave its file alone.
---@param calls the backend's calls
---@param name the agent name the token was issued as
---@return whether a token was deleted, false when none was left
---@return why it failed
function M.drop_child(calls: Calls, name: string): (boolean?, string?)
    local children, message = calls.transport.rows(CHILDREN_PATH)
    if not children then
        return nil, message
    end
    local id: string?
    for _, row in ipairs(children) do
        if row.name == name then
            id = shape.text(present(row.id))
            break
        end
    end
    local revoked = false
    if id then
        local answer = calls.transport.request("DELETE", CHILDREN_PATH .. "/" .. id)
        local reply, status = answer.reply, answer.status
        message = answer.message
        if reply then
            revoked = true
        elseif status ~= NOT_FOUND then
            return nil, message
        end
    end
    return revoked, nil
end

---Revoke the child token of the token in use that was issued as `name`, and
---delete the file of `name`.
---
---A name that no live child holds, or a token Pomb no longer knows, leaves
---nothing to revoke, and the file goes all the same. Pomb refusing the revoke
---keeps the file.
---@param calls the backend's calls
---@param name the agent name the token was issued as
---@return whether a token was revoked, false when none was left
---@return why it failed
---@return whether Pomb holds no token of `name` any more and only the file delete failed
function M.revoke(calls: Calls, name: string): ({ revoked: boolean }?, string?, boolean?)
    local revoked, message = M.drop_child(calls, name)
    if revoked == nil then
        return nil, message, nil
    end
    local ok
    local reason, detail
    ok, message, reason, detail = tokenfile.remove(name)
    if not ok then
        local lead = if revoked then "Revoked the token. " else "Pomb listed no token to revoke. "
        return nil, lead .. core.file_refusal(reason, message, detail), true
    end
    return { revoked = revoked }, nil, nil
end

---Revoke the token that `mint` issued as `name` after its file could not be written.
---@param calls the backend's calls
---@param name the agent name the token was issued as
---@param kept the refusal that says why the file was not written
---@return the refusal and what became of the issued token
local function undo_mint(calls: Calls, name: string, kept: string): (nil, string)
    local undone, why, gone = M.revoke(calls, name)
    if gone then
        return nil, kept .. " " .. (why or "")
    end
    if not undone then
        return nil, kept .. " The token stays issued. " .. (why or "")
    end
    if not undone.revoked then
        return nil, kept .. " Pomb listed no token to revoke."
    end
    return nil, kept .. " The token was revoked."
end

---Issue a role token as a child of the token in use and keep it in the file of
---`name`, deleting the expired token files on the way.
---
---The token goes to the file and nowhere else.
---@param calls the backend's calls
---@param role the agent role's name
---@param name the agent name to issue as, the `DEV_AGENT` of the runner
---@param opts the lifetime and whether to renew a live token
---@return what was issued, without the token
---@return why nothing was issued
function M.mint(
    calls: Calls,
    role: string,
    name: string,
    opts: core.MintOpts?
): ({ role: string, label: string, expires: number }?, string?)
    local chosen: core.MintOpts = opts or {}
    local hours = chosen.hours
    local id, message = calls.transport.role_id(role)
    if not id then
        return nil, message
    end
    local deleted = false
    if chosen.renew then
        local dropped, why = M.drop_child(calls, name)
        if dropped == nil then
            return nil, why
        end
        deleted = dropped
    end
    local reply, status, doc
    calls.pace(M.MINT_BUDGET)
    local answer = calls.transport.request(
        "POST",
        CHILDREN_PATH,
        { name = name, role_id = id, expires_in_hours = hours or M.MAX_TOKEN_HOURS }
    )
    reply, message, status, doc = answer.reply, answer.message, answer.status, answer.refused
    calls.pace(nil)
    local code = shape.field(doc, "code")
    local refusal = shape.text(present(shape.field(doc, "message"))) or ""
    local limit = refusal:match("(%d+) hours at most")
    local failed
    if status == HTTP_ERROR and limit and chosen.file then
        failed = "Pomb refused the agent key. It asked for "
            .. (hours or M.MAX_TOKEN_HOURS)
            .. " hours, and the issuer allows "
            .. limit
            .. " hours at most. The owner raises child_lifetime_hours of the lead token in the browser."
    elseif status == HTTP_ERROR and limit then
        failed = "Pomb refused the lifetime. The owner allows "
            .. limit
            .. " hours at most. Pass a lower --hours."
    elseif status == CONFLICT and chosen.file then
        failed = "Another agent key already has the name " .. name .. "."
    elseif status == CONFLICT then
        failed = "Another token already has the name "
            .. name
            .. ". Pick another --as or wait for that token to expire."
    elseif status == TOO_MANY_REQUESTS then
        failed = "Pomb's mint limit held through every wait dev allowed. Pomb lets an issuer"
            .. " mint 20 tokens and then one every 2 seconds. Try again in a minute."
    elseif status == HTTP_ERROR and code == UNKNOWN_ROLE then
        failed = "Pomb has no agent role named " .. role .. "."
    elseif status == FORBIDDEN and code == EXCEEDS_GRANT then
        failed = "The token in use cannot issue the "
            .. role
            .. " role: it asks for more than this token holds or the role is granted on a board this token lacks ("
            .. (shape.text(present(shape.field(doc, "message"))) or "no message")
            .. ")."
    elseif not reply then
        failed = message
    end
    if failed then
        local said = failed :: string
        if deleted then
            said = said .. " The old token was already deleted, so mint again without --renew."
        end
        return nil, said
    end
    local raw = shape.text(present(shape.field(reply, "raw_token")))
    if not raw or not raw:find(pombauth.TOKEN_PATTERN) then
        return nil, core.transport_refusal(core.TransportReason.NO_TOKEN)
    end
    local expires = tonumber(shape.field(reply, "expires_at")) or 0
    tokenfile.sweep(os.time())
    local ok
    local reason, detail
    ok, message, reason, detail =
        tokenfile.write(chosen.file or name, raw, expires, if chosen.file then nil else role)
    if not ok then
        return undo_mint(calls, name, core.file_refusal(reason, message, detail))
    end
    return {
        role = shape.text(present(shape.field(reply, "role_name"))) or role,
        label = shape.text(present(shape.field(reply, "label"))) or "none",
        expires = expires,
    },
        nil
end

return M
