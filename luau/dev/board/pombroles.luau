--!strict
local core = require("@dev/board/core")
local json = require("@dev/json")
local shape = require("@dev/shape")

---The calls that make an agent role, grant it on boards and approve a device pairing as it.
local M = {}

---The agent roles of the account.
M.ROLES_PATH = "/api/v1/agent-roles"

---The boards of the account.
M.BOARDS_PATH = "/api/boards"

---The path a device pairing is approved on.
M.DEVICE_APPROVE_PATH = "/device/approve"

---The codes Pomb refuses with, by name.
M.CODES = {
    PERMISSION_DENIED = "permission_denied",
    SESSION_REQUIRED = "session_required",
    EXCEEDS_GRANT = "exceeds_grant",
    QUOTA_EXCEEDED = "quota_exceeded",
    UNKNOWN_ROLE = "unknown_role",
}

local BAD_REQUEST = 400
local DEVICE_PAGE_REFUSED =
    "Pomb refused to approve the pairing with 400, and its answer is a page that dev does not print. The code may be unknown, expired or already decided, or the role may hold more than this token. Look the code up in the browser to see which."

---What each code Pomb refuses with means for the token.
local CAUSES: { [string]: string } = {
    [M.CODES.SESSION_REQUIRED] = "this token cannot do that, which needs the browser or a root token with the all grant",
    [M.CODES.EXCEEDS_GRANT] = "the request asks for more than this token holds",
    [M.CODES.QUOTA_EXCEEDED] = "the account holds the most roles Pomb allows",
    [M.CODES.UNKNOWN_ROLE] = "Pomb has no such role",
}

type Doc = { read [string]: unknown }

---What Pomb answered a request with.
export type Answer = {
    ---the decoded answer, nil when the request failed
    reply: unknown?,
    ---why the request failed when no HTTP status came back
    message: string?,
    ---the HTTP status of a refusal
    status: number?,
    ---the decoded body of a refusal
    refused: unknown?,
}

---What the calls need from a Pomb backend.
export type Transport = {
    ---send a request, with `form` true for a form body
    request: (method: string, path: string, body: (Doc | string)?, form: boolean?) -> Answer,
    ---the objects of the JSON list a GET answers
    rows: (path: string) -> ({ Doc }?, string?),
    ---the id of the agent role of a name, or why there is none
    role_id: (role: string) -> (string?, string?),
}

---Say why Pomb refused a call that makes, grants or approves a role.
---@param what the action, such as `create the role planner`
---@param status the HTTP status Pomb answered
---@param doc the decoded body of the refusal
---@return one sentence that names Pomb's code, or its status and message
local function refusal(what: string, status: number, doc: unknown): string
    local code = shape.text(json.present(shape.field(doc, "code")))
    local said = shape.text(json.present(shape.field(doc, "message")))
    local message = if said then (said:gsub("[%.%s]+$", "")) else nil
    if code == M.CODES.PERMISSION_DENIED then
        local needed = shape.text(json.present(shape.field(doc, "permission"))) or "needed"
        return `Pomb refused to {what} with {code}: this token lacks the {needed} permission.`
    end
    local cause = if code then CAUSES[code] else nil
    if code and cause then
        local detail = if message and message ~= "" then ` ({message})` else ""
        return `Pomb refused to {what} with {code}: {cause}{detail}.`
    end
    return `Pomb refused to {what}: it answered {status}, {message or "no message"}.`
end

---Make an agent role.
---@param pomb the backend's calls
---@param name the role's name
---@param permissions the permission names of its template
---@return the role's id and name
---@return why nothing was made
function M.add(
    pomb: Transport,
    name: string,
    permissions: { string }
): ({ id: string, name: string }?, string?)
    local answer = pomb.request("POST", M.ROLES_PATH, { name = name, permissions = permissions })
    if not answer.reply then
        if answer.status then
            return nil, refusal(`create the role {name}`, answer.status, answer.refused)
        end
        return nil, answer.message
    end
    local made = shape.text(json.present(shape.field(answer.reply, "id")))
    if not made then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local named = shape.text(json.present(shape.field(answer.reply, "name")))
    return { id = made, name = named or name }, nil
end

---Grant an agent role on boards, finding the role and every board by name before the first write.
---@param pomb the backend's calls
---@param role the role's name
---@param boards the boards' names
---@param granted called with a board's name once its grant is made
---@return true once every board is granted
---@return why a grant was not made
function M.grant(
    pomb: Transport,
    role: string,
    boards: { string },
    granted: (board: string) -> ()
): (boolean?, string?)
    local id, message = pomb.role_id(role)
    if not id then
        return nil, message
    end
    local known, why = pomb.rows(M.BOARDS_PATH)
    if not known then
        return nil, why
    end
    local ids: { string } = {}
    for index, name in ipairs(boards) do
        local found: string?
        for _, entry in ipairs(known) do
            if entry.name == name then
                found = shape.text(entry.id)
                break
            end
        end
        if not found then
            return nil, core.transport_refusal(core.TransportReason.NO_BOARD, { name = name })
        end
        ids[index] = found
    end
    for index, name in ipairs(boards) do
        local answer = pomb.request("PUT", `{M.ROLES_PATH}/{id}/boards/{ids[index]}`, nil, nil)
        if not answer.reply then
            if answer.status then
                return nil, refusal(`grant {role} on {name}`, answer.status, answer.refused)
            end
            return nil, answer.message
        end
        granted(name)
    end
    return true, nil
end

---Approve a device pairing as an agent role.
---@param pomb the backend's calls
---@param code the user code the device shows
---@param role the role's name
---@return true once Pomb approved the pairing
---@return why it did not
function M.approve(pomb: Transport, code: string, role: string): (boolean?, string?)
    local id, message = pomb.role_id(role)
    if not id then
        return nil, message
    end
    local answer =
        pomb.request("POST", M.DEVICE_APPROVE_PATH, `user_code={code}&role_id={id}`, true)
    if not answer.reply then
        local refused = answer.refused
        local says = shape.field(refused, "code") ~= nil or shape.field(refused, "message") ~= nil
        if answer.status == BAD_REQUEST and not says then
            return nil, DEVICE_PAGE_REFUSED
        elseif answer.status then
            return nil, refusal("approve the pairing", answer.status, refused)
        end
        return nil, answer.message
    end
    return true, nil
end

return M
