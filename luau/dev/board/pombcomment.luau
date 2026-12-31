--!strict
local core = require("@dev/board/core")
local json = require("@dev/json")
local shape = require("@dev/shape")

---Read one comment of a Pomb card from its JSON object.
local M = {}

local DEFAULT_AUTHOR = "api-token"
local ACTORS: { [string]: string } = { user = core.ACTOR.HUMAN, api_token = core.ACTOR.AGENT }

---Read a field that may hold a JSON null as text.
---@param value the raw field
---@return the text, nil when it is no string
local function text(value: unknown): string?
    return shape.text(json.present(value))
end

---Read a comment from its JSON object.
---@param comment the comment object Pomb sent
---@param question the structured question already read from it, nil for none
---@return the comment, nil when it holds no id
function M.read(comment: { read [string]: unknown }, question: core.Question?): core.Comment?
    local id = shape.text(comment.id)
    if id == nil then
        return nil
    end
    local author = text(comment.author)
    local kind = shape.text(comment.actor_kind)
    local actor = if kind then ACTORS[kind] or kind else nil
    local stored = text(comment.body) or ""
    local body, agent = core.split_agent(stored)
    agent = agent or core.claim_name(body)
    return {
        id = id,
        who = text(comment.token_name) or actor or "unknown",
        token_id = shape.text(comment.token_id),
        actor = actor,
        at = text(comment.created_at) or "",
        body = body,
        stored = stored,
        agent = agent,
        kind = text(comment.kind),
        author = if author ~= DEFAULT_AUTHOR then author else nil,
        question = question,
    }
end

return M
