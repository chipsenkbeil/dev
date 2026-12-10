--!strict
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local M = {}

local function resolve(root: string): ({ { string } }?, string?)
    local backend, err = vcs.require(root)
    if not backend then
        return nil, err
    end
    local base = vcs.base(root, backend)
    if backend == vcs.JJ then
        local has_sync = os.run(
            vcs.with(base, "config", "get", "aliases.sync"),
            { stdout = "null", stderr = "null" }
        ) == 0
        if has_sync then
            return { vcs.with(base, "sync") }, nil
        end
        local steps = {
            vcs.with(base, "git", "fetch", "--all-remotes"),
            vcs.with(base, "rebase", "-o", "trunk()", "--skip-emptied"),
        }
        return steps, nil
    end
    local branch, code = os.capture(vcs.with(base, "symbolic-ref", "--short", "-q", "HEAD"))
    if code ~= 0 then
        return nil, "HEAD is detached in " .. root .. ", and a pull needs a branch"
    end
    local dirty = os.capture(vcs.with(base, "status", "--porcelain", "--untracked-files=no"))
    if dirty ~= "" then
        return nil, root .. " has uncommitted changes, commit or stash them before pulling"
    end
    return { vcs.with(base, "pull", "--rebase", "origin", text.trim(branch)) }, nil
end

---The command lines `dev help pull` shows.
---@param root absolute path of the project root
---@return one command per line, or a single message line
function M.commands(root: string): { string }
    local steps, err = resolve(root)
    if not steps then
        return { command.vcs_sentence(err or "", root) }
    end
    local lines: { string } = {}
    for _, argv in ipairs(steps) do
        lines[#lines + 1] = table.concat(argv, " ")
    end
    return lines
end

---Fetch the remote and rebase local work onto it.
---
---The first command that fails ends the run with its exit code. An argument
---is refused before this runs.
---@param ctx the command's context
---@return the exit code
function M.run(ctx: command.Ctx): number
    local steps, err = resolve(ctx.root)
    if not steps then
        return command.die(command.vcs_sentence(err or "", ctx.root))
    end
    for _, argv in ipairs(steps) do
        command.show(ctx, argv)
        local code = os.run(argv) or 1
        if code ~= 0 then
            return code
        end
    end
    return 0
end

return M
