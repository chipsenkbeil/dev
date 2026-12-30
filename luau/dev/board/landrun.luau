--!strict
local command = require("@dev/command")
local forge = require("@dev/forge")
local land = require("@dev/board/land")
local landvcs = require("@dev/board/landvcs")
local os = require("@dev/os")
local vcs = require("@dev/vcs")

---Push a landing change to trunk and drop the local copy that trunk now holds.
local M = {}

local COMMIT_TEMPLATE = landvcs.COMMIT_TEMPLATE
local COMMIT_CHARS = landvcs.COMMIT_CHARS
local jj = landvcs.jj
local jj_out = landvcs.jj_out
local git_out = landvcs.git_out
local fetch = landvcs.fetch

local function git_run(root: string): (boolean, string)
    local found, why = forge.resolve(root)
    if not found then
        return false, "Trunk cannot be pushed. " .. command.vcs_sentence(why or "", root)
    end
    local ref, read_why = vcs.remote_trunk(root, found.remote)
    if not ref then
        return false, "The remote " .. (read_why or "") .. "."
    end
    local head = git_out(root, "rev-parse", "HEAD")
    if not head then
        return false, "Git could not read the HEAD commit of " .. root .. "."
    end
    local branch = ref:sub(#found.remote + 2)
    local sha = head:match("^%x+")
    local argv = vcs.git_push(found.remote, { `{sha}:refs/heads/{branch}` })
    local out, code = os.capture(argv, { stderr = "stdout", cwd = root })
    return code == 0, out
end

export type Candidate = {
    ---the local commit id
    commit: string,
    ---the jj change id
    change: string,
    ---the Gerrit Change-Id trailer of the description
    trailer: string?,
}

local function jj_candidates(root: string): { Candidate }?
    local out = jj_out(
        root,
        "log",
        "-r",
        "::@ ~ ::trunk()",
        "--no-graph",
        "-T",
        '"@@ " ++ commit_id ++ " " ++ change_id ++ "\\n" ++ description ++ "\\n"'
    )
    if out == nil then
        return nil
    end
    local found: { Candidate } = {}
    for line in out:gmatch("[^\n]*") do
        local commit, change = line:match("^@@ (%x+) (%S+)$")
        if commit and change then
            table.insert(found, 1, { commit = commit, change = change })
        elseif found[1] then
            local trailer = line:match("^Change%-Id: (I%x+)%s*$")
            if trailer then
                found[1].trailer = found[1].trailer or trailer
            end
        end
    end
    return found
end

local function candidate_name(candidate: Candidate): string
    return "change "
        .. candidate.change:sub(1, COMMIT_CHARS)
        .. " (commit "
        .. land.short(candidate.commit)
        .. ")"
end

local function trunk_copy(root: string, candidate: Candidate): string?
    local matcher = `change_id({candidate.change})`
    if candidate.trailer then
        matcher = `description(substring:"Change-Id: {candidate.trailer}")`
    end
    local out =
        jj_out(root, "log", "-r", matcher .. " & ::trunk()", "--no-graph", "-T", COMMIT_TEMPLATE)
    return out and out:match("^(%x+)")
end

local function jj_ids(root: string, revset: string): { string }
    local out = jj_out(root, "log", "-r", revset, "--no-graph", "-T", COMMIT_TEMPLATE)
    local ids: { string } = {}
    for id in (out or ""):gmatch("%x+") do
        ids[#ids + 1] = id
    end
    return ids
end

export type Drop = {
    ---the landed change to abandon
    candidate: Candidate,
    ---the trunk commit that holds the change
    copy: string,
    ---the revset suffix that leaves the other landed changes out of its children
    excluded: string,
    ---the lines to print, which the drop appends to
    lines: { string },
}

local function rebase_children(root: string, drop: Drop, children: string): boolean
    local name, copy, lines = candidate_name(drop.candidate), drop.copy, drop.lines
    local out, code =
        os.capture(jj(root, "rebase", "-s", children, "-d", copy), { stderr = "stdout" })
    if code ~= 0 then
        lines[#lines + 1] = `Kept {name}. The rebase of its unlanded children failed. `
            .. out:gsub("\n$", "")
        return false
    end
    local conflicts = out:match("New conflicts appeared[^\n]*\n(.*)")
    local line = "Rebased the unlanded children of "
        .. name
        .. " onto trunk commit "
        .. land.short(copy)
        .. "."
    if conflicts then
        line = line .. " Their conflicts stay recorded in:\n" .. conflicts:gsub("\n$", "")
    end
    lines[#lines + 1] = line
    return true
end

local function abandon_landed(root: string, drop: Drop)
    local change, copy, lines = drop.candidate.change, drop.copy, drop.lines
    local name = candidate_name(drop.candidate)
    if #jj_ids(root, change .. " & (working_copies() ~ @)") > 0 then
        lines[#lines + 1] = `Kept {name}, which another workspace holds.`
        return
    end
    local children = "children(" .. change .. ")" .. drop.excluded
    if #jj_ids(root, children) > 0 and not rebase_children(root, drop, children) then
        return
    end
    if #jj_ids(root, change .. " & @") > 0 then
        local _, code = os.capture(jj(root, "new", copy), { stderr = "null" })
        if code ~= 0 then
            lines[#lines + 1] = `Kept {name}. A fresh working copy on trunk failed.`
            return
        end
    end
    local out, code = os.capture(jj(root, "abandon", change), { stderr = "stdout" })
    if code ~= 0 then
        lines[#lines + 1] = `Kept {name}. The abandon failed. ` .. out:gsub("\n$", "")
        return
    end
    lines[#lines + 1] = `Abandoned {name}, landed on trunk as {land.short(copy)}.`
end

local function drop_jj(root: string, candidates: { Candidate }, lines: { string })
    local landed: { { candidate: Candidate, copy: string } }, changes: { string } = {}, {}
    for _, candidate in ipairs(candidates) do
        local copy = trunk_copy(root, candidate)
        if copy == nil then
            lines[#lines + 1] = `Kept {candidate_name(candidate)}, which trunk does not hold.`
        elseif #jj_ids(root, candidate.change .. " ~ ::trunk()") > 0 then
            landed[#landed + 1] = { candidate = candidate, copy = copy }
            changes[#changes + 1] = candidate.change
        end
    end
    local excluded = if #changes > 0 then ` ~ ({table.concat(changes, " | ")})` else ""
    for _, held in ipairs(landed) do
        local drop: Drop =
            { candidate = held.candidate, copy = held.copy, excluded = excluded, lines = lines }
        abandon_landed(root, drop)
    end
end

local function git_branch(root: string): string?
    local out = git_out(root, "symbolic-ref", "--short", "-q", "HEAD")
    return out and out:match("^(%S+)")
end

type DropRemoteBranchOpts = {
    --- The remote to delete the branch from.
    remote: string,
    --- The branch to delete.
    branch: string,
    --- The report lines, appended to.
    lines: { string },
}

local function drop_remote_branch(root: string, opts: DropRemoteBranchOpts)
    local out, code = os.capture(
        vcs.git_push(opts.remote, { ":" .. opts.branch }),
        { stderr = "stdout", cwd = root }
    )
    if code == 0 then
        opts.lines[#opts.lines + 1] = `Deleted remote branch {opts.branch}.`
    else
        local detail = out:gsub("\n$", "")
        opts.lines[#opts.lines + 1] = `Kept remote branch {opts.branch}. {detail}`
    end
end

local function drop_git(root: string, branch: string, lines: { string })
    local found = forge.resolve(root)
    local ref = if found then vcs.remote_trunk(root, found.remote) else nil
    if not found or not ref or not land.trunk_commit(root, "-") then
        return
    end
    if ref:sub(#found.remote + 2) == branch then
        return
    end
    local remote_ref = "refs/remotes/" .. found.remote .. "/" .. branch
    if
        git_out(root, "rev-parse", "--verify", "-q", remote_ref)
        and git_out(root, "merge-base", "--is-ancestor", remote_ref, ref)
    then
        drop_remote_branch(root, { remote = found.remote, branch = branch, lines = lines })
    end
    if not git_out(root, "show-ref", "--verify", "-q", "refs/heads/" .. branch) then
        return
    end
    if not git_out(root, "merge-base", "--is-ancestor", "refs/heads/" .. branch, ref) then
        lines[#lines + 1] = "Kept branch " .. branch .. ", which trunk does not hold."
        return
    end
    if git_branch(root) == branch then
        git_out(root, "switch", "--detach", "-q")
    end
    local deleted, why = vcs.delete_branch(root, vcs.GIT, branch)
    if deleted then
        lines[#lines + 1] = `Deleted branch {branch}.`
    elseif deleted == nil then
        lines[#lines + 1] = "Kept branch " .. branch .. ". " .. (why or "")
    end
end

local function lines_of(text: string): { string }
    local lines: { string } = {}
    for line in text:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

---Point a conflicted or missing local trunk bookmark at the remote of record's trunk.
---
---A land that stops after its push leaves the local trunk bookmark on the commit it moved there,
---while the remote holds another copy of the change. The next fetch reads both moves as a
---conflict, and abandoning the commit that the bookmark names deletes the bookmark. The remote of
---record is the one that landed, so the remote is fetched first and a bookmark ahead of it stays.
---@param root the project root, a jj project
---@return nil when the trunk bookmark is fine, else what happened
local function repair_trunk(root: string): string?
    local found = forge.resolve(root)
    local names = jj_out(root, "bookmark", "list", "--all-remotes", "-T", 'name ++ "\\n"')
    local trunk = vcs.trunk(lines_of(names or ""))
    if not found or not trunk then
        return nil
    end
    local target = `{trunk}@{found.remote}`
    local repair = `jj bookmark set {trunk} -r {target}`
    local fetched, code = fetch(root, found.remote)
    if code ~= 0 then
        return `Could not fetch {found.remote}. Run \`jj git fetch\` and then \`{repair}\` if {trunk} is conflicted or missing. `
            .. fetched:gsub("\n$", "")
    end
    local listed = jj_out(root, "bookmark", "list", "--conflicted", "-T", 'name ++ "\\n"')
    local broken = not vcs.trunk(vcs.branches(root, vcs.JJ))
    for _, line in ipairs(lines_of(listed or "")) do
        broken = broken or line == trunk
    end
    if not broken then
        return nil
    end
    local out, set_code =
        os.capture(jj(root, "bookmark", "set", trunk, "-r", target), { stderr = "stdout" })
    if set_code ~= 0 then
        return `Kept {trunk} broken. Repair it with \`{repair}\`. ` .. out:gsub("\n$", "")
    end
    return `Pointed {trunk} at {target}, where the stopped land left it.`
end

---Abandon the working copy's commit once trunk holds a copy of it, as a land does after its push.
---
---The unlanded children of the commit move onto the trunk copy first, and the working copy moves to
---a fresh commit on trunk. Commits are named by id because the change is divergent while both
---copies are visible. A trunk bookmark that the stopped land left conflicted is pointed at the
---remote's trunk.
---@param root the project root
---@param commit the working-copy commit to abandon
---@param copy the trunk commit that holds its change
---@return line what happened, a kept line when a step failed
function M.drop_pushed(root: string, commit: string, copy: string): string
    local name = land.short(commit)
    local children = `children({commit})`
    if #jj_ids(root, children) > 0 then
        local out, code =
            os.capture(jj(root, "rebase", "-s", children, "-d", copy), { stderr = "stdout" })
        if code ~= 0 then
            return `Kept commit {name}. The rebase of its unlanded children failed. `
                .. out:gsub("\n$", "")
        end
    end
    local _, new_code = os.capture(jj(root, "new", copy), { stderr = "null" })
    if new_code ~= 0 then
        return `Kept commit {name}. A fresh working copy on trunk failed.`
    end
    local out, code = os.capture(jj(root, "abandon", commit), { stderr = "stdout" })
    if code ~= 0 then
        return `Kept commit {name}. The abandon failed. ` .. out:gsub("\n$", "")
    end
    local line = `Abandoned commit {name}, landed on trunk as {land.short(copy)}.`
    local repaired = repair_trunk(root)
    return if repaired then line .. "\n" .. repaired else line
end

---Land the working-copy change with `jj land`, or push the HEAD commit to trunk in git.
---
---Once trunk is fetched and holds a candidate's Change-Id, the local original goes: in jj the
---change is abandoned after its unlanded children move onto the trunk copy, and in git the landed
---branch is deleted here and on the remote. A candidate that trunk does not hold stays.
---@param root the project root
---@return ok true when the land exited 0
---@return output what the land printed
---@return dropped one line for each change abandoned, branch deleted or candidate kept
function M.run(root: string): (boolean, string, { string })
    local in_git = vcs.backend(root) == vcs.GIT
    local candidates: { Candidate }? = if in_git then nil else jj_candidates(root)
    local branch: string? = if in_git then git_branch(root) else nil
    local ok: boolean, out: string
    if in_git then
        ok, out = git_run(root)
    else
        local printed, code = os.capture(
            vcs.with(vcs.base(root, vcs.JJ), "land", "--yes", "-r", "@"),
            { stderr = "stdout", cwd = root, env = { DEV_BOARD_LAND = "1" } }
        )
        ok, out = code == 0, printed
    end
    local lines: { string } = {}
    if not ok then
        return false, out, lines
    end
    if in_git and branch then
        drop_git(root, branch, lines)
    elseif candidates and #candidates > 0 then
        local found = forge.resolve(root)
        local fetched: number?
        if found then
            local _, fetch_code = fetch(root, found.remote)
            fetched = fetch_code
        end
        if fetched == 0 then
            drop_jj(root, candidates, lines)
        else
            lines[#lines + 1] = "Kept the local changes. Trunk could not be fetched to confirm."
        end
    end
    return true, out, lines
end

return M
