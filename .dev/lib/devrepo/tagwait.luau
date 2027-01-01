--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local M = {}

---How long `dev release publish` waits for GitHub to hold the tag.
M.SECONDS = 300

---The longest pause between two looks.
M.PAUSE_SECONDS = 5

---What one look at the tag found.
M.Look = { FOUND = "found", MISSING = "missing" }

---Look again and again until the tag is there, or until the seconds run out.
---
---A look that fails in any other way ends the wait at once. The last pause is cut short so the
---wait never runs past its bound.
---@param probe looks once and returns `Look.FOUND`, `Look.MISSING`, or nil and gh's text
---@param opts `seconds` to wait, `nap` to sleep with and `clock` for the seconds so far
---@return whether the tag was found
---@return gh's text when a look failed, nil when the tag was found or the time ran out
function M.wait(probe, opts)
    local seconds = opts and opts.seconds or M.SECONDS
    local nap = opts and opts.nap or os.nap
    local clock = opts and opts.clock or os.monotonic
    local started = clock()
    while true do
        local look, problem = probe()
        if look == M.Look.FOUND then
            return true, nil
        end
        if look ~= M.Look.MISSING then
            return false, problem
        end
        local left = seconds - (clock() - started)
        if left <= 0 then
            return false, nil
        end
        nap(math.min(M.PAUSE_SECONDS, left))
    end
end

return M
