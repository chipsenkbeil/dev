--!strict
local os = require("@dev/os")
local core = require("@dev/board/core")
local pomb = require("@dev/board/pomb")

local BACKOFF_SECONDS = 2

---The rule that decides when a claim call is sent again after a gateway answer or none.
local M = {}

M.ATTEMPTS = 3

---Tell whether a claim call that got this HTTP status, or none, is worth sending again.
---@param status the HTTP status, nil when no answer came
---@return true for no answer and for a gateway status
function M.retryable(status: number?): boolean
    if not status then
        return true
    end
    local failure: core.TransportFailure = {
        reason = core.TransportReason.REFUSED,
        detail = { status = status },
    }
    return pomb.unreachable(failure, true)
end

---Tell how long to pause after a failed attempt.
---@param attempt the attempt that failed, from 1
---@param cap the longest pause
---@return the seconds to pause
function M.pause(attempt: number, cap: number): number
    return math.min(BACKOFF_SECONDS * attempt, cap)
end

---Call a board claim until it answers or fails for good, pausing between gateway failures.
---@param call the claim, which returns its result or nil and a message
---@param failure says why a message failed, as `Backend:failure` does
---@param cap the longest pause between two calls
---@return what the last call returned
---@return the refusal of the last call, nil when it answered
function M.claim_retrying<T>(
    call: () -> (T?, string?),
    failure: (message: string?) -> core.TransportFailure?,
    cap: number
): (T?, string?)
    local result: T?, message: string?
    for attempt = 1, M.ATTEMPTS do
        result, message = call()
        if result then
            return result, nil
        end
        if not pomb.unreachable(failure(message), true) then
            return nil, message
        end
        if attempt < M.ATTEMPTS then
            os.nap(M.pause(attempt, cap))
        end
    end
    return nil, message
end

return M
