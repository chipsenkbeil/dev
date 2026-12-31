--!strict
local ciclient = require("@dev/ciclient")
local command = require("@dev/command")
local os = require("@dev/os")

local CI_SECONDS = 3

local M = {}

local function kinds_of(ctx)
    if ctx.flag == "run" then
        return { "runs" }
    end
    local boxes = if ciclient.reachable() and ciclient.machine_words() then "machines" else "boxes"
    if ctx.words[1] == "connect" or ctx.words[2] == "connect" then
        return { boxes, "connectables" }
    end
    return { boxes }
end

---List the ids the ci tool offers, or nothing when it is missing, slow or fails.
---@param ctx the completion context
---@return the items, each a value and its label
function M.candidates(ctx: command.CompleteCtx): { command.CompleteItem }
    local items: { command.CompleteItem } = {}
    if not os.which("ci") then
        return items
    end
    for _, kind in ipairs(kinds_of(ctx)) do
        local out, code = os.capture_timed({ "ci", "__complete", kind }, CI_SECONDS)
        if code == 0 then
            for line in out:gmatch("[^\n]+") do
                local value, desc = line:match("^([^\t]*)\t?(.*)$")
                if value and desc then
                    items[#items + 1] = { value = value, desc = desc ~= "" and desc or nil }
                end
            end
        end
    end
    return items
end

return M
