--!strict
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local M = {}

local function moved_workspace(root: string): (string?, number)
    local MOVED_REVSET =
        "(((roots(trunk()..@) ~ (children(trunk()) ~ merges()))::) & working_copies()) ~ @"
    local MOVED_TEMPLATE = 'working_copies.map(|w| w.name() ++ "\\n").join("")'
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code =
        os.capture(vcs.with(base, "log", "-r", MOVED_REVSET, "--no-graph", "-T", MOVED_TEMPLATE))
    if code ~= 0 then
        return nil, code or 1
    end
    return out:match("[^\n]+"), 0
end

local function resolve(root: string): ({ { string } }?, string?, number?)
    local backend, err = vcs.require(root)
    if not backend then
        return nil, err, nil
    end
    local base = vcs.base(root, backend)
    if backend == vcs.JJ then
        local steps = {
            vcs.with(base, "git", "fetch", "--all-remotes"),
            vcs.with(base, "rebase", "-o", "trunk()", "--skip-emptied"),
        }
        return steps, nil, 2
    end
    local branch, code = os.capture(vcs.with(base, "symbolic-ref", "--short", "-q", "HEAD"))
    if code ~= 0 then
        return nil, "HEAD is detached in " .. root .. ", and a pull needs a branch", nil
    end
    local dirty = os.capture(vcs.with(base, "status", "--porcelain", "--untracked-files=no"))
    if dirty ~= "" then
        return nil, root .. " has uncommitted changes, commit or stash them before pulling", nil
    end
    return { vcs.with(base, "pull", "--rebase", "origin", text.trim(branch)) }, nil, nil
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
    local steps, err, guard = resolve(ctx.root)
    if not steps then
        return command.die(command.vcs_sentence(err or "", ctx.root))
    end
    for index, argv in ipairs(steps) do
        if index == guard then
            local name, status = moved_workspace(ctx.root)
            if status ~= 0 then
                command.note(
                    "Pull could not read the working copies its rebase would move, "
                        .. "so it moved nothing."
                )
                return status
            end
            if name then
                return command.die(
                    `Pull would move the working copy of workspace {name}. `
                        .. "Move that workspace off this branch, "
                        .. "or rebase the branch by hand, first."
                )
            end
        end
        command.show(ctx, argv)
        local code = os.run(argv) or 1
        if code ~= 0 then
            return code
        end
    end
    return 0
end

return M
