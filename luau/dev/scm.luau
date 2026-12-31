--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local landrun = require("@dev/board/landrun")
local vcs = require("@dev/vcs")

type Fields = {
    ---the checkout's absolute path
    root: string,
}

---The source control API of dev: a workspace and what a command does to it.
local M = {}

local Workspace = {}
Workspace.__index = Workspace

---One checkout of a project, a jj workspace or a git worktree.
export type Workspace = typeof(setmetatable({} :: Fields, Workspace))

---Open the checkout a command works in.
---@param root the checkout's absolute path
---@return the checkout
function M.workspace(root: string): Workspace
    return setmetatable({ root = root }, Workspace)
end

---Name the checkout, which `dev vcs ws new` makes equal to its directory.
---@return name the directory's name
function Workspace.name(self: Workspace): string
    return fs.basename(self.root)
end

---Tell whether the checkout holds work that is not committed.
---
---In git that is any change `git status` lists. In jj the working copy is a commit, so it is any
---change in that commit.
---@return dirty true when the checkout holds changes, false when it is clean or unreadable
function Workspace.is_dirty(self: Workspace): boolean
    local backend = vcs.backend(self.root)
    if backend == nil then
        return false
    end
    local base = vcs.base(self.root, backend, { quiet = true })
    local argv = vcs.with(base, "status", "--porcelain")
    if backend == vcs.JJ then
        argv = vcs.with(base, "diff", "--name-only", "-r", "@")
    end
    local out, code = os.capture(argv, { stderr = "null", cwd = self.root })
    return code == 0 and out ~= ""
end

---List the files a commit touches.
---@param rev the revset of one jj commit or the id of one git commit
---@return paths the sorted paths, nil when they could not be read
function Workspace.touched(self: Workspace, rev: string): { string }?
    return land.touched(self.root, rev)
end

---Say whether a commit is an ancestor of a revision, or the revision itself.
---@param commit the commit id
---@param rev the revision
---@return held true when the revision holds the commit
function Workspace.holds(self: Workspace, commit: string, rev: string): boolean
    return land.holds(self.root, commit, rev)
end

---Read the commit and change the working copy holds.
---@return state the commit and change
---@return problem a `vcs.Reason`, or why the working copy has no change to land
function Workspace.state(self: Workspace): (check.State?, string?)
    return land.state(self.root)
end

---Fetch the remote of record and rebase the change onto trunk when it sits elsewhere.
---@return rebased true when the change moved, false when it sat on trunk already
---@return problem why trunk could not be read or the rebase failed
---@return notes one sentence for each workspace the rebase moved or left alone
function Workspace.rebase(self: Workspace): (boolean?, string?, { string }?)
    return land.rebase(self.root)
end

---Land the working-copy change on trunk, with `jj land` or a push of the HEAD commit in git.
---@return ok true when the land exited 0
---@return output what the land printed
---@return dropped one line for each change abandoned, branch deleted or candidate kept
function Workspace.merge_into_trunk(self: Workspace): (boolean, string, { string })
    return landrun.run(self.root)
end

return M
