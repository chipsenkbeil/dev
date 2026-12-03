--!nonstrict
-- Strict typing is adopted folder by folder.
local board = require("@dev/board/core")

local M = {}

---List the default column names of a board.
---@return { complete.Item } items one per column
function M.candidates()
    local items = {}
    for _, name in ipairs(board.stages().list) do
        items[#items + 1] = { value = name }
    end
    return items
end

return M
