--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local shape = require("@dev/shape")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local SHORT_CHARS = 12
local MAIN_WORKSPACE = "default"
local ROOT_MARK = "root"
local REV_ENV = "DEV_FOLLOW_REV"
local REF_RACE = "Failed to update refs"
local RETRY_PAUSE_SECS = 1

---The reasons the main checkout lookup finds none.
export type Reason = "no_workspace" | "no_main"

type ReasonSet = {
    ---the jj repository has no workspace named `default`
    NO_WORKSPACE: Reason,
    ---the git repository has no main checkout
    NO_MAIN: Reason,
}
local Reason: ReasonSet = { NO_WORKSPACE = "no_workspace", NO_MAIN = "no_main" }

type Runner = (...string) -> (string, number)

export type FollowOpts = {
    ---sleeps before the retry, `dev.os.nap` when nil
    nap: ((seconds: number) -> ())?,
}

local M = { Reason = Reason }

local function chomp(out: string): string
    return (out:gsub("\n$", ""))
end

local function failed(main: string, tool_name: string, out: string?): (string, number)
    local why = out and out ~= "" and ": " .. out or ""
    return text.sentence("the " .. tool_name .. " command failed in " .. main .. why), 1
end

local function main_of_jj(root: string): (string?, string?)
    local argv = vcs.with(
        vcs.base(root, vcs.JJ, { quiet = true }),
        "workspace",
        "root",
        "--name",
        MAIN_WORKSPACE
    )
    local out, code = os.capture(argv, { stderr = "null" })
    if code ~= 0 or out == "" then
        return nil, Reason.NO_WORKSPACE
    end
    return chomp(out), nil
end

local function main_of_git(root: string): (string?, string?)
    local argv =
        vcs.with(vcs.base(root, vcs.GIT), "rev-parse", "--path-format=absolute", "--git-common-dir")
    local out, code = os.capture(argv, { stderr = "null" })
    local main = if code == 0 then chomp(out):match("^(.*)/%.git$") else nil
    if not main then
        return nil, Reason.NO_MAIN
    end
    return main, nil
end

---Find the main checkout of the repository a folder belongs to.
---
---A folder with `.jj` answers to jj, whose main checkout is the workspace named `default`.
---Any other folder with `.git` answers to git, whose main checkout holds the common git folder.
---@param root absolute path of a checkout, a jj workspace or a git worktree
---@return main the main checkout's absolute path
---@return err a `Reason`, or the error `vcs.backend` gave
function M.main(root: string): (string?, string?)
    local backend, err = vcs.backend(root)
    if backend == vcs.JJ then
        return main_of_jj(root)
    end
    if backend == vcs.GIT then
        return main_of_git(root)
    end
    return nil, err
end

local function main_refusal(root: string, err: string?): string
    if err == Reason.NO_WORKSPACE then
        return "The jj repository at "
            .. root
            .. " has no workspace named "
            .. MAIN_WORKSPACE
            .. "."
    elseif err == Reason.NO_MAIN then
        return "The git repository at " .. root .. " has no main checkout."
    end
    return command.vcs_sentence(err or "", root)
end

local function short(commit: string): string
    return commit:sub(1, SHORT_CHARS)
end

local function runner(base: { string }): (Runner, Runner)
    local function run(stderr: string, ...: string): (string, number)
        local out, code = os.capture(vcs.with(base, ...), { stderr = stderr })
        return chomp(out), code
    end
    return function(...: string): (string, number)
        return run("stdout", ...)
    end, function(...: string): (string, number)
        return run("null", ...)
    end
end

local function jj_follow(main: string, rev: string?, nap: (number) -> ()): (string, number)
    local base = vcs.base(main, vcs.JJ, { quiet = true })
    local jj, read = runner(base)
    local out, code = jj("workspace", "update-stale")
    if code ~= 0 then
        return failed(main, "jj workspace update-stale", out)
    end
    local empty: string
    empty, code = read("log", "-r", "@", "--no-graph", "-T", "empty")
    if code ~= 0 then
        return failed(main, "jj log")
    end
    if empty ~= "true" then
        return main .. " was left alone: it has uncommitted changes.", 0
    end
    if #vcs.remotes(main, vcs.JJ) > 0 then
        out, code = jj("git", "fetch", "--all-remotes")
        if code ~= 0 and out:find(REF_RACE, 1, true) then
            nap(RETRY_PAUSE_SECS)
            out, code = jj("git", "fetch", "--all-remotes")
        end
        if code ~= 0 then
            return failed(main, "jj git fetch", out)
        end
    end
    local trunk: string
    trunk, code = read("log", "-r", "trunk()", "--no-graph", "-T", 'if(root, "root", commit_id)')
    if code ~= 0 or trunk == ROOT_MARK or trunk == "" then
        return "There is no trunk in " .. main .. ".", 1
    end
    local landed: string
    landed, code = read("log", "-r", "@- & ::trunk()", "--no-graph", "-T", "commit_id")
    if code == 0 and landed == "" then
        return main .. " was left alone: it sits on changes that are not on trunk.", 0
    end
    local target = rev or trunk
    local parent: string
    parent, code = read("log", "-r", "@-", "--no-graph", "-T", "commit_id")
    if rev and code == 0 then
        local older, found =
            read("log", "-r", rev .. " & ::@- ~ @-", "--no-graph", "-T", "commit_id")
        if found == 0 and older ~= "" then
            return main .. " stays on the newer commit " .. short(parent) .. ".", 0
        end
    end
    if code == 0 and parent ~= target then
        out, code = jj("new", rev or "trunk()")
        if code ~= 0 then
            return failed(main, "jj new", out)
        end
    end
    if rev and rev ~= trunk then
        return main .. " is on " .. short(rev) .. ".", 0
    end
    return main .. " is on trunk " .. short(trunk) .. ".", 0
end

local function holds(list: { string }, word: string): boolean
    for _, item in ipairs(list) do
        if item == word then
            return true
        end
    end
    return false
end

local function git_follow(main: string, rev: string?): (string, number)
    local base = vcs.base(main, vcs.GIT)
    local git, read = runner(base)
    local dirty, code = read("status", "--porcelain", "--untracked-files=no")
    if code ~= 0 then
        return failed(main, "git status")
    end
    if dirty ~= "" then
        return main .. " was left alone: it has uncommitted changes.", 0
    end
    local trunk = vcs.trunk(vcs.branches(main, vcs.GIT))
    if not trunk then
        return main .. " has no master or main branch.", 1
    end
    local _, attached = read("symbolic-ref", "--quiet", "HEAD")
    local held = read("for-each-ref", "--contains", "HEAD", "--format=%(refname)", "refs/heads")
    if attached ~= 0 and held == "" then
        return main .. " was left alone: its detached HEAD holds commits no branch has.", 0
    end
    local out: string
    local remotes = vcs.remotes(main, vcs.GIT)
    if #remotes > 0 then
        out, code = git("fetch", "--all", "--quiet")
        if code ~= 0 then
            return failed(main, "git fetch", out)
        end
    end
    if rev then
        local head: string
        head, code = read("rev-parse", "HEAD")
        if code ~= 0 then
            return failed(main, "git rev-parse")
        end
        local _, older = read("merge-base", "--is-ancestor", rev, "HEAD")
        if head ~= rev and older == 0 then
            return main .. " stays on the newer commit " .. short(head) .. ".", 0
        end
        out, code = git("checkout", "--quiet", "--detach", rev)
        if code ~= 0 then
            return failed(main, "git checkout", out)
        end
        return main .. " is on " .. short(rev) .. ".", 0
    end
    out, code = git("checkout", "--quiet", trunk)
    if code ~= 0 then
        return failed(main, "git checkout", out)
    end
    local remote = "origin"
    if #remotes > 0 and not holds(remotes, remote) then
        remote = remotes[1]
    end
    local upstream = remote .. "/" .. trunk
    local _, known = read("rev-parse", "--verify", "--quiet", "refs/remotes/" .. upstream)
    if known == 0 then
        out, code = git("merge", "--ff-only", "--quiet", upstream)
        if code ~= 0 then
            return failed(main, "git merge", out)
        end
    end
    local head: string
    head, code = read("rev-parse", "HEAD")
    if code ~= 0 then
        return failed(main, "git rev-parse")
    end
    return main .. " is on trunk " .. short(head) .. ".", 0
end

---Move a main checkout onto trunk.
---
---A checkout with uncommitted edits is left as it is. jj is used when the checkout has `.jj` and
---git otherwise.
---With a commit the checkout moves onto it in place of trunk.
---@param main absolute path of the main checkout
---@param rev full commit id to move onto
---@param opts how to sleep
---@return line the one line saying what happened
---@return code 0 when the checkout moved, was current or was left alone, 1 on a failure
function M.follow(main: string, rev: string?, opts: FollowOpts?): (string, number)
    local backend, err = vcs.require(main)
    if not backend then
        return "Cannot follow " .. main .. ". " .. command.vcs_sentence(err or "", main), 1
    end
    if backend == vcs.JJ then
        return jj_follow(main, rev, opts and opts.nap or os.nap)
    end
    return git_follow(main, rev)
end

---List the command lines `dev help follow` shows.
---@param root absolute path of the project root
---@return lines one command per line, or a single message line
function M.commands(root: string): { string }
    local main, err = M.main(root)
    if not main then
        return { main_refusal(root, err) }
    end
    if vcs.backend(main) == vcs.JJ then
        return { "jj -R " .. main .. " new trunk()" }
    end
    return {
        "git -C " .. main .. " checkout trunk",
        "git -C " .. main .. " merge --ff-only origin/trunk",
    }
end

---Move the repository's main checkout onto trunk.
---
---The folder the command runs in may be the main checkout, a jj workspace or a git worktree.
---@param ctx the command's context
---@return code the exit code
function M.run(ctx: command.Ctx): number
    local main, err = M.main(ctx.root)
    if not main then
        command.note(main_refusal(ctx.root, err))
        return 1
    end
    local rev = os.getenv(REV_ENV)
    if rev == "" then
        rev = nil
    end
    if rev and not rev:match("^%x+$") then
        command.note(text.sentence(REV_ENV .. " must be a commit id"))
        return 2
    end
    local line, code = M.follow(main, rev)
    command.say(line)
    return code
end

---Say that a main checkout was left for the lead to follow.
---@param main absolute path of the main checkout
---@param commit full commit id the lead follows onto, or nil for trunk
---@return line the sentence
function M.left_line(main: string, commit: string?): string
    local onto = commit and short(commit) or "trunk"
    return `The primary checkout {main} was left for the lead to follow onto {onto}.`
end

---Run `dev vcs follow` for a main checkout through the launcher to let a project
---`.dev/commands/vcs/follow` script replace the built-in.
---With a commit the launcher gets it in `DEV_FOLLOW_REV`, which a project script reads too.
---A workspace role never runs it in the primary checkout, so it gets a line naming the commit.
---@param main absolute path of the main checkout
---@param rev full commit id the checkout moves onto in place of trunk
---@param landed commit the line names when the role leaves the checkout alone
---@return line what it printed, or why it did not run
function M.launch(main: string, rev: string?, landed: string?): string
    local role = command.agent_role()
    if role and shape.field(command.WORKSPACE_ROLES, role) == true then
        return M.left_line(main, rev or landed)
    end
    local launcher = os.getenv("DEV_SELF") or ""
    if launcher:sub(1, 1) ~= "/" or not fs.is_exec(launcher) then
        return "DEV_SELF is not the dev launcher. " .. main .. " was not moved."
    end
    local out = os.capture(
        { launcher, "vcs", "follow" },
        { cwd = main, stderr = "stdout", env = { [REV_ENV] = rev or "" } }
    )
    return text.trim(out)
end

return M
