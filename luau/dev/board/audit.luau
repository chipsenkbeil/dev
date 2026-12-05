--!nonstrict
-- Strict typing is adopted folder by folder.
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local index_of = require("@dev/text").index_of

---The audit command, which lists the cards an agent decided.
local M = {}

local NONE = "No agent-decided cards."

---List every card that carries the decided-by-agent label.
---@param backend core.Backend the board
---@return dev.cmd.board.Result result the report
function M.audit(backend)
    local cards, message = backend:cards()
    if not cards then
        return guards.failure(message)
    end
    local rows = {}
    for _, card in ipairs(cards) do
        if index_of(card.labels, core.DECIDED_BY_AGENT) then
            rows[#rows + 1] = {
                card.id:sub(1, core.MIN_PREFIX),
                card.column,
                card.size,
                card.name,
            }
        end
    end
    if #rows == 0 then
        return { output = NONE }
    end
    return { output = table.concat(core.table_lines(rows), "\n") }
end

return M
