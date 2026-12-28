--!strict

---When a Pomb read tries again after a gateway answer, and the one budget of naps that bounds it.
local M = {}

---Statuses a gateway answers with while Pomb is down.
M.GATEWAY_STATUSES = { [502] = true, [503] = true, [504] = true } :: { [number]: boolean }

---Seconds to nap before each new try.
local NAP_SECONDS: { number } = { 2, 4 }
local BUDGET_SECONDS = 6

local spent = 0

---Tell how long a request waits before it is sent again after an answer.
---
---A GET with a gateway status gets a nap while the process budget holds it. Any answer with another
---status restores the budget, and a write with a gateway status leaves it alone.
---@param method the HTTP method of the request
---@param status the HTTP status Pomb answered with
---@param tried how many times the request was sent again already
---@return the seconds to nap before the next try, nil to give the answer back
function M.nap(method: string, status: number, tried: number): number?
    if not M.GATEWAY_STATUSES[status] then
        spent = 0
        return nil
    end
    local seconds = NAP_SECONDS[tried + 1]
    if method ~= "GET" or seconds == nil or spent + seconds > BUDGET_SECONDS then
        return nil
    end
    spent += seconds
    return seconds
end

---Tell whether a GET answered with this status is refused as a gateway failure, whatever its body.
---@param method the HTTP method of the request
---@param status the HTTP status Pomb answered with
---@return true for a GET with a gateway status
function M.refused(method: string, status: number): boolean
    return method == "GET" and M.GATEWAY_STATUSES[status] == true
end

return M
