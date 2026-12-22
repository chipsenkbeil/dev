--!strict
local core = require("@dev/board/core")
local command = require("@dev/command")

local M = {}

---List the default column names of a board.
---@return the items, one per column
function M.candidates(): { command.CompleteItem }
    local items: { command.CompleteItem } = {}
    for _, name in ipairs(core.stages().list) do
        items[#items + 1] = { value = name }
    end
    return items
end

return M
