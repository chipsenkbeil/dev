--!strict
local core = require("@dev/board/core")
local dev_os = require("@dev/os")

---The log of lead-only actions that have no card to note on, one note for each action.
local M = {}

---The label of the card that holds the log.
M.LABEL = "lead-log"

---The name of the card that holds the log.
M.NAME = "Lead log"

local DESCRIPTION = table.concat({
    "## Problem",
    "Token mint, token revoke, limits and column actions have no card to note on.",
    "",
    "## Change",
    "Each of those commands adds one note here after it succeeds.",
    "",
    "## Out of scope",
    "Card-scoped lead actions, which note on their own card.",
}, "\n")

---Find the card that holds the log.
---@param backend the board
---@return card the log card, nil when there is none
---@return why the cards could not be read
local function find(backend: core.Backend): (core.Card?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    for _, card in ipairs(cards) do
        if core.labelled(card, M.LABEL) then
            return card, nil
        end
    end
    return nil, nil
end

---Find the log card, making it in Done when the board has none.
---@param backend the board
---@return card the log card, nil when it could not be found or made
---@return why what went wrong, nil with a card
local function ensure(backend: core.Backend): (core.Card?, string?)
    local card, why = find(backend)
    if card or why then
        return card, why
    end
    local done = backend:done_columns()
    local column = if done then done[1] else nil
    if not column then
        return nil, "The board has no Done column to keep the lead log in."
    end
    local made, reason = backend:add(M.NAME, column, {
        description = DESCRIPTION,
        labels = { M.LABEL },
    })
    if not made then
        return nil, reason or "The lead log card was not made."
    end
    return made, nil
end

---Add one note about a lead-only action to the log card, making the card in Done on first use.
---@param backend the board
---@param action the command and its arguments, as the lead ran them
---@return why nil once the line is written, else why it was not
function M.record(backend: core.Backend, action: string): string?
    local card, why = ensure(backend)
    if not card then
        return why or "The lead log card was not found."
    end
    local agent = dev_os.getenv("DEV_AGENT") or ""
    local line = `{os.date("!%Y-%m-%dT%H:%M:%SZ")} {agent} {action}`
    local noted, message = backend:note(card.id, line, nil, { kind = core.NoteKind.STATUS })
    if not noted then
        return message or "The lead log note was not written."
    end
    return nil
end

return M
