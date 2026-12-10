--!strict
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local index_of = require("@dev/text").index_of

---The audit command, which lists the cards an agent decided.
local M = {}

export type Report = {
    ---the table of cards, nil on a failure
    output: string?,
    ---what went wrong
    message: string?,
    ---the exit code, nil on success
    code: number?,
}

local NONE = "No agent-decided cards."

---List every card that carries the decided-by-agent label.
---@param backend board backend to read
---@return the table of cards, or the failure
function M.audit(backend: core.Backend): Report
    local cards, message = backend:cards()
    if not cards then
        local failed = guards.failure(message or "")
        return { message = failed.message, code = failed.code }
    end
    local rows: { { string } } = {}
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
