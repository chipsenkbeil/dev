--!strict
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local M = {}

local TRUNK_REF_TEMPLATE =
    'remote_bookmarks.filter(|x| x.remote() == "origin").map(|x| x.name() ++ "@" ++ x.remote()).join("\\n")'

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

local function workspace_root(root: string): string
    local given = os.getenv("JJ_WORKSPACE_ROOT")
    if given ~= nil and given ~= "" and vcs.backend(given) == vcs.JJ then
        return given
    end
    return root
end

local function trunk_ref(root: string): (string?, number)
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code =
        os.capture(vcs.with(base, "log", "--no-graph", "-r", "trunk()", "-T", TRUNK_REF_TEMPLATE))
    if code ~= 0 then
        return nil, code or 1
    end
    return out:match("^[^\n]+"), 0
end

local function bookmark_name(ref: string): string
    return (ref:gsub("@[^@]*$", ""))
end

local function git_steps(root: string): ({ { string } }?, string?)
    local base = vcs.base(root, vcs.GIT)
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

local function jj_lines(root: string): { string }
    local base = vcs.base(root, vcs.JJ)
    local lines = { table.concat(vcs.with(base, "git", "fetch", "--all-remotes"), " ") }
    local ref = trunk_ref(root)
    if ref then
        local argv = vcs.with(base, "bookmark", "set", bookmark_name(ref), "-r", ref)
        lines[#lines + 1] = table.concat(argv, " ")
    end
    local rebase = vcs.with(base, "rebase", "-b", "@", "-o", "trunk()", "--skip-emptied")
    lines[#lines + 1] = table.concat(rebase, " ")
    return lines
end

local function jj_pull(ctx: command.Ctx, root: string): number
    -- Build the command prefix every step shares
    local base = vcs.base(root, vcs.JJ)

    -- Fetch every remote, falling back to the default remote with a warning
    local fetch = vcs.with(base, "git", "fetch", "--all-remotes")
    command.show(ctx, fetch)
    if (os.run(fetch) or 1) ~= 0 then
        command.note("Fetching every remote failed, so pull fetches only the default remote.")
        local default = vcs.with(base, "git", "fetch")
        command.show(ctx, default)
        local fetched = os.run(default) or 1
        if fetched ~= 0 then
            return fetched
        end
    end

    -- Move the trunk bookmark to its origin bookmark, warning when jj refuses
    local ref, ref_code = trunk_ref(root)
    if ref_code ~= 0 then
        return ref_code
    end
    if ref then
        local name = bookmark_name(ref)
        local set = vcs.with(base, "bookmark", "set", name, "-r", ref)
        command.show(ctx, set)
        if (os.run(set) or 1) ~= 0 then
            command.note(`Could not move {name} to {ref}.`)
        end
    end

    -- Refuse while another workspace holds a change the rebase would move
    local name, status = moved_workspace(root)
    if status ~= 0 then
        command.note(
            "Pull could not read the working copies its rebase would move, so it moved nothing."
        )
        return status
    end
    if name then
        return command.die(
            `Pull would move the working copy of workspace {name}. `
                .. "Move that workspace off this branch, or rebase the branch by hand, first."
        )
    end

    -- Rebase the branch onto trunk
    local rebase = vcs.with(base, "rebase", "-b", "@", "-o", "trunk()", "--skip-emptied")
    command.show(ctx, rebase)
    return os.run(rebase) or 1
end

---The command lines `dev help pull` shows.
---@param root absolute path of the project root
---@return one command per line, or a single message line
function M.commands(root: string): { string }
    local where = workspace_root(root)
    local backend, err = vcs.require(where)
    if not backend then
        return { command.vcs_sentence(err or "", where) }
    end
    if backend == vcs.JJ then
        return jj_lines(where)
    end
    local steps, reason = git_steps(where)
    if not steps then
        return { command.vcs_sentence(reason or "", where) }
    end
    local lines: { string } = {}
    for _, argv in ipairs(steps) do
        lines[#lines + 1] = table.concat(argv, " ")
    end
    return lines
end

---Fetch the remote and rebase local work onto it.
---
---In a jj repo it fetches every remote, moves the trunk bookmark to its origin bookmark and
---rebases the branch of the working copy onto trunk, in the repo `JJ_WORKSPACE_ROOT` names when
---that is set. The first git command that fails ends the run with its exit code. An argument is
---refused before this runs.
---@param ctx the command's context
---@return the exit code
function M.run(ctx: command.Ctx): number
    local where = workspace_root(ctx.root)
    local backend, err = vcs.require(where)
    if not backend then
        return command.die(command.vcs_sentence(err or "", where))
    end
    if backend == vcs.JJ then
        return jj_pull(ctx, where)
    end
    local steps, reason = git_steps(where)
    if not steps then
        return command.die(command.vcs_sentence(reason or "", where))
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
