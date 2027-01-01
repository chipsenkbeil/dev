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

---Wait for the tag and word the reason to stop when it never comes.
---@param tag the tag to look for
---@param dir the artifacts folder the rerun line names
---@param probe looks once, as for `wait`
---@param opts the same options as `wait`
---@return the sentence to die with, nil once the tag is found
function M.await(tag, dir, probe, opts)
    local seconds = opts and opts.seconds or M.SECONDS
    local found, problem = M.wait(probe, {
        seconds = seconds,
        nap = opts and opts.nap,
        clock = opts and opts.clock,
    })
    if problem then
        return `The gh client could not look for the tag {tag}: {problem}`
    end
    if not found then
        return `The tag {tag} did not reach GitHub in {seconds} seconds, so rerun `
            .. `\`dev release publish {tag} --dir {dir}\` once it has.`
    end
    return nil
end

return M
