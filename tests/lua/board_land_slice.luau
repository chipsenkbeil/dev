--!nonstrict
-- Strict typing is adopted folder by folder.
local M = {}

local first = 1
local last = math.huge
local seen = 0

---Choose the cases that this process registers.
---@param from the number of the first case
---@param to the number of the last case
function M.use(from: number, to: number)
    first, last = from, to
end

---Wrap `register` to take only the cases in the chosen range, counted in file order.
---@param register the function that registers a case
function M.gate(register)
    return function(name: string, body: () -> ())
        seen += 1
        if seen >= first and seen <= last then
            register(name, body)
        end
    end
end

return M
