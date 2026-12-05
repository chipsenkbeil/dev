--!strict
local dev_command = require("@dev/command")
local fs = require("@dev/fs")

local M = {}

---List the files and folders the word being typed can name, a folder ending in a slash.
---@param ctx the completion context
---@return items the paths, spelled as the word spells its folder
function M.candidates(ctx: dev_command.CompleteCtx): { dev_command.CompleteItem }
    local cur = ctx.cur
    local folder = cur:match("^(.*/)") or ""
    local real = folder
    local home = ctx.home
    if folder:sub(1, 2) == "~/" and home and home ~= "" then
        real = home .. folder:sub(2)
    end
    local dir = if real == "" then "." else real
    local listing = fs.list(dir) or {}
    local items: { dev_command.CompleteItem } = {}
    local last = cur:match("[^/]*$") or ""
    for _, name in ipairs(listing) do
        if name:sub(1, 1) ~= "." or last:sub(1, 1) == "." then
            local is_dir = fs.is_dir(dir .. "/" .. name)
            items[#items + 1] = { value = folder .. name .. (if is_dir then "/" else "") }
        end
    end
    return items
end

return M
