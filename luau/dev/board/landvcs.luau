--!strict
local os = require("@dev/os")
local vcs = require("@dev/vcs")

---The jj and git reads and the fetch that the land modules share.
local M = {}

---The jj template that prints a commit id and a newline.
M.COMMIT_TEMPLATE = 'commit_id ++ "\\n"'
---How many characters of a commit id a message shows.
M.COMMIT_CHARS = 12
local FETCH_SECONDS = 120
local FETCH_ATTEMPTS = 2
local FETCH_TIMEOUT_CODE = 124
local KEY_REFUSAL = "agent refused operation"

---Build the argv of a quiet jj command.
---@param root the project root
---@param ... the jj arguments
---@return argv the command to run
function M.jj(root: string, ...: string): { string }
    return vcs.with(vcs.base(root, vcs.JJ, { quiet = true }), ...)
end

---Run a jj command and read what it printed.
---@param root the project root
---@param ... the jj arguments
---@return output what it printed, nil when it exited non-zero
function M.jj_out(root: string, ...: string): string?
    local out, code = os.capture(M.jj(root, ...), { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    return out
end

---Run a git command and read what it printed.
---@param root the project root
---@param ... the git arguments
---@return output what it printed, nil when it exited non-zero
function M.git_out(root: string, ...: string): string?
    local argv = vcs.with(vcs.base(root, vcs.GIT), ...)
    local out, code = os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    return out
end

---Fetch a remote, retrying once when the ssh agent refuses the signature.
---
---A fetch that runs past the limit returns code 124. After a timeout or a second refusal the
---output is led by what the owner must do.
---@param root the project root, a jj project
---@param remote_name the remote to fetch
---@return output what the fetch wrote
---@return code the exit status of the last attempt
function M.fetch(root: string, remote_name: string): (string, number)
    local argv: { string }
    if vcs.backend(root) == vcs.GIT then
        argv = vcs.with(vcs.base(root, vcs.GIT), "fetch", remote_name)
    else
        argv = M.jj(root, "git", "fetch", "--remote", remote_name)
    end
    local seconds = tonumber(os.getenv("DEV_LAND_FETCH_SECONDS")) or FETCH_SECONDS
    local out: string, code: number, refused: boolean
    for _ = 1, FETCH_ATTEMPTS do
        out, code = os.capture_timed(argv, seconds, { merge = true })
        refused = out:find(KEY_REFUSAL, 1, true) ~= nil
        if code == 0 or not refused then
            break
        end
    end
    if code == FETCH_TIMEOUT_CODE then
        local hint = "The fetch ran past %d seconds. The hardware key may be waiting for a touch. "
            .. "Touch it and run `dev board land` again.\n%s"
        return string.format(hint, seconds, out), code
    end
    if code ~= 0 and refused then
        local hint = "The ssh agent refused the signature twice. "
            .. "Touch the hardware key and run `dev board land` again.\n"
        return hint .. out, code
    end
    return out, code
end

return M
