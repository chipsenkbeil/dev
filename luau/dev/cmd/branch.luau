--!strict
local command = require("@dev/command")
local dev_os = require("@dev/os")
local forge = require("@dev/forge")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

---Branch names that count as the trunk, in the order dev prefers them
local TRUNK_NAMES: { string } = { "master", "main" }
local ARCHIVE = "refs/archive/"
local ANONYMOUS_HEADS = "heads(mutable() ~ empty()) ~ bookmarks() ~ remote_bookmarks()"
local HEAD_TEMPLATE =
    'commit_id ++ "\\t" ++ change_id.short(12) ++ "\\t" ++ description.first_line() ++ "\\n"'
local ID_TEMPLATE = 'commit_id ++ "\\t" ++ change_id.short(12) ++ "\\n"'
local SHORT_SHA = 12

type Repo = {
    ---absolute path of the project root
    root: string,
    ---the project's backend
    backend: vcs.Backend,
    ---the git command prefix that runs on the project's store
    git: { string },
    ---the git store under `.jj`, nil on a git project
    dir: string?,
    ---every remote the project has
    remotes: { string },
    ---the remote of record
    record: string?,
    ---whether a tip is landed, by commit
    verdicts: { [string]: boolean },
    ---the patch-ids of the trunk, by merge base, false when they could not be read
    trunk_ids: { [string]: { [string]: boolean } | false },
}

type Ref = {
    ---the name of the ref
    name: string,
    ---the commit the ref points at
    sha: string,
}

type Tip = {
    ---how the branch tip reads in a message
    label: string,
    ---the commit the tip points at
    sha: string,
    ---the remote the tip lives on, nil for the local branch
    remote: string?,
}

type Trunk = {
    ---the full ref of the trunk branch
    ref: string,
    ---the commit the trunk points at
    sha: string,
    ---`master` or `main`
    name: string,
}

local M = {}

local function lines_of(out: string): { string }
    local lines: { string } = {}
    for line in out:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

local function git(repo: Repo, ...: string): (string, number)
    return dev_os.capture(vcs.with(repo.git, ...), { stderr = "null" })
end

local function open(ctx: command.Ctx): Repo
    local backend, err = vcs.require(ctx.root)
    if not backend then
        return command.die(command.vcs_sentence(err or "", ctx.root))
    end
    local repo: Repo = {
        root = ctx.root,
        backend = backend,
        git = { "git", "-C", ctx.root },
        remotes = {},
        verdicts = {},
        trunk_ids = {},
    }
    if backend == vcs.JJ then
        local base = vcs.base(ctx.root, backend, { quiet = true })
        local dir = text.trim(
            dev_os.capture(
                vcs.with(base, "--ignore-working-copy", "git", "root"),
                { stderr = "null" }
            )
        )
        if dir == "" then
            command.die("The jj repo in " .. ctx.root .. " has no git store.")
        end
        repo.dir = dir
        repo.git = { "git", "--git-dir=" .. dir }
    end
    local found, _, remotes = forge.resolve(ctx.root)
    repo.remotes = found and found.remotes or remotes or {}
    repo.record = found and found.remote
    return repo
end

local function commit_of(repo: Repo, ref: string): string?
    local out, code = git(repo, "rev-parse", "-q", "--verify", ref .. "^{commit}")
    if code ~= 0 then
        return nil
    end
    return text.trim(out)
end

---List the refs under a prefix with the commit each points at.
local function refs_under(repo: Repo, prefix: string): { Ref }
    local out, code = git(repo, "for-each-ref", "--format=%(refname)\t%(objectname)", prefix)
    local found: { Ref } = {}
    for _, line in ipairs(code == 0 and lines_of(out) or {}) do
        local name, sha = line:match("^" .. prefix:gsub("%p", "%%%0") .. "/(%S+)\t(%x+)$")
        if name and sha and name ~= "HEAD" then
            found[#found + 1] = { name = name, sha = sha }
        end
    end
    return found
end

local function find_ref(list: { Ref }, name: string): Ref?
    for _, ref in ipairs(list) do
        if ref.name == name then
            return ref
        end
    end
    return nil
end

---Find the trunk the branches are compared with, the remote of record's before the local one.
---@param repo the project
---@return exits the command when the project has none
local function trunk_of(repo: Repo): Trunk
    local remote = repo.record
    if remote then
        for _, want in ipairs(TRUNK_NAMES) do
            local ref = "refs/remotes/" .. remote .. "/" .. want
            local sha = commit_of(repo, ref)
            if sha then
                return { ref = ref, sha = sha, name = want }
            end
        end
    end
    for _, want in ipairs(TRUNK_NAMES) do
        local sha = commit_of(repo, "refs/heads/" .. want)
        if sha then
            return { ref = "refs/heads/" .. want, sha = sha, name = want }
        end
    end
    return command.die("The project has no master or main branch to compare with.")
end

local function patch_ids(repo: Repo, range: string): { string }?
    local log, log_code =
        git(repo, "log", "--no-merges", "--no-ext-diff", "--no-color", "-p", range, "--")
    if log_code ~= 0 then
        return nil
    end
    local out, code =
        dev_os.capture_input(vcs.with(repo.git, "patch-id", "--stable"), log, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    local ids: { string } = {}
    for _, line in ipairs(lines_of(out)) do
        local id = line:match("^(%x+)")
        if id then
            ids[#ids + 1] = id
        end
    end
    return ids
end

---Tell whether every commit of `trunk..tip` has its patch-id among the trunk's own.
---
---A squash or a rebase gives a landed commit a new hash and the same patch-id, so the
---comparison needs no shared history beyond the merge base.
---@param repo the project
---@param trunk the trunk from `trunk_of`
---@param tip the commit a branch points at
---@return landed whether nothing on the branch is missing from the trunk
local function landed(repo: Repo, trunk: Trunk, tip: string): boolean
    if repo.verdicts[tip] ~= nil then
        return repo.verdicts[tip]
    end
    local range = trunk.sha .. ".." .. tip
    local mine = patch_ids(repo, range)
    local merges = tonumber(text.trim(git(repo, "rev-list", "--merges", "--count", range))) or 1
    local verdict = mine ~= nil and #mine == 0 and merges == 0
    local base, code = git(repo, "merge-base", trunk.sha, tip)
    if mine and not verdict and merges == 0 and code == 0 then
        base = text.trim(base)
        if not repo.trunk_ids[base] then
            local ids = patch_ids(repo, base .. ".." .. trunk.sha)
            local set: { [string]: boolean }? = nil
            if ids then
                set = {}
                for _, id in ipairs(ids) do
                    set[id] = true
                end
            end
            repo.trunk_ids[base] = set or false
        end
        local set = repo.trunk_ids[base]
        verdict = set ~= false
        for _, id in ipairs(mine) do
            verdict = verdict and set ~= nil and set ~= false and set[id] == true
        end
    end
    repo.verdicts[tip] = verdict
    return verdict
end

local function state_of(repo: Repo, trunk: Trunk, sha: string): string
    return landed(repo, trunk, sha) and "landed" or "unlanded"
end

local function indent(out: string)
    out = out:gsub("\n+$", "")
    if out ~= "" then
        command.say("    " .. (out:gsub("\n", "\n    ")))
    end
end

local function remote_refs(repo: Repo, remote: string, pattern: string): ({ Ref }, boolean)
    local out, code = git(repo, "ls-remote", remote, pattern)
    local found: { Ref } = {}
    for _, line in ipairs(code == 0 and lines_of(out) or {}) do
        local sha, ref = line:match("^(%x+)%s+(%S+)$")
        if sha and ref then
            found[#found + 1] = { name = ref, sha = sha }
        end
    end
    return found, code == 0
end

local function archives_of(repo: Repo, remote: string, name: string): { Ref }
    local found: { Ref } = {}
    local listed = remote_refs(repo, remote, ARCHIVE .. "*/" .. name)
    for _, ref in ipairs(listed) do
        if ref.name:match("^refs/archive/[^/]+/(.+)$") == name then
            found[#found + 1] = ref
        end
    end
    return found
end

local function archived(repo: Repo, name: string, sha: string): boolean
    if #repo.remotes == 0 then
        return false
    end
    for _, remote in ipairs(repo.remotes) do
        local held = false
        for _, ref in ipairs(archives_of(repo, remote, name)) do
            local _, code = git(repo, "merge-base", "--is-ancestor", sha, ref.sha)
            held = held or ref.sha == sha or code == 0
        end
        if not held then
            return false
        end
    end
    return true
end

---List local branches, remote branches and anonymous jj heads, each marked landed or unlanded.
---@param ctx the command's context, with no arguments
---@return code, always 0
function M.ls(ctx: command.Ctx): number
    local repo = open(ctx)
    local trunk = trunk_of(repo)
    command.say("trunk " .. trunk.ref:gsub("^refs/%a+/", ""))
    local function section(title: string, rows: { string })
        if #rows > 0 then
            command.say(title .. "\n" .. table.concat(rows, "\n"))
        end
    end
    local rows: { string } = {}
    for _, ref in ipairs(refs_under(repo, "refs/heads")) do
        rows[#rows + 1] = string.format("  %-30s %s", ref.name, state_of(repo, trunk, ref.sha))
    end
    section("local", rows)
    for _, remote in ipairs(repo.remotes) do
        rows = {}
        for _, ref in ipairs(refs_under(repo, "refs/remotes/" .. remote)) do
            rows[#rows + 1] = string.format("  %-30s %s", ref.name, state_of(repo, trunk, ref.sha))
        end
        section("remote " .. remote, rows)
    end
    rows = {}
    if repo.backend == vcs.JJ then
        local base = vcs.base(repo.root, vcs.JJ, { quiet = true })
        local out, code = dev_os.capture(
            vcs.with(base, "log", "--no-graph", "-r", ANONYMOUS_HEADS, "-T", HEAD_TEMPLATE),
            { stderr = "null" }
        )
        for _, line in ipairs(code == 0 and lines_of(out) or {}) do
            local sha, change, subject = line:match("^(%x+)\t(%w+)\t(.*)$")
            if sha and change and subject then
                rows[#rows + 1] =
                    string.format("  %-30s %-9s %s", change, state_of(repo, trunk, sha), subject)
            end
        end
    end
    section("anonymous", rows)
    return 0
end

local function resolve(repo: Repo, rev: string): (string, string)
    local named = text.contains(vcs.branches(repo.root, repo.backend), rev)
    if repo.backend == vcs.GIT then
        local sha = commit_of(repo, rev)
        if not sha then
            return command.die("There is no revision " .. rev .. "."), ""
        end
        return sha, named and rev or sha:sub(1, SHORT_SHA)
    end
    local base = vcs.base(repo.root, vcs.JJ, { quiet = true })
    local out, code, err =
        vcs.read(vcs.with(base, "log", "--no-graph", "-r", rev, "-T", ID_TEMPLATE))
    if code ~= 0 then
        command.die(text.sentence(text.trim(err ~= "" and err or out)))
    end
    local rows = lines_of(out)
    if #rows ~= 1 then
        command.die(rev .. " names " .. #rows .. " commits, and archive takes one.")
    end
    local sha, change = rows[1]:match("^(%x+)\t(%w+)$")
    if not sha or not change then
        return command.die("The revision " .. rev .. " could not be read."), ""
    end
    return sha, named and rev or change
end

---Push a revision to `refs/archive/DATE/NAME` on every remote, or on the one `--to` names,
---and confirm each remote it pushed to holds it.
---@param rev the revision to archive
---@param only the one remote `--to` names, nil for every remote
---@param ctx the command's context
---@return code 0, or 1 when a push failed or a remote lacks the ref afterwards
function M.archive(rev: string, only: string?, ctx: command.Ctx): number
    local repo = open(ctx)
    if #repo.remotes == 0 then
        command.die("The project has no remote to archive to.")
    end
    local remotes = repo.remotes
    if only then
        if not text.contains(repo.remotes, only) then
            command.die("There is no remote " .. only .. " to archive to.")
        end
        remotes = { only }
    end
    local sha, name = resolve(repo, rev)
    local ref = ARCHIVE .. os.date("%Y-%m-%d") .. "/" .. name
    local status = 0
    for _, remote in ipairs(remotes) do
        local argv = vcs.git_push(remote, { `{sha}:{ref}` }, { git_dir = repo.dir })
        command.show(ctx, argv)
        local out, code = dev_os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
        if code ~= 0 then
            command.say("The push of " .. ref .. " to " .. remote .. " failed.")
            indent(out)
        end
    end
    for _, remote in ipairs(remotes) do
        local held = remote_refs(repo, remote, ref)[1]
        if held and held.sha == sha then
            command.say(
                "Archived " .. sha:sub(1, SHORT_SHA) .. " as " .. ref .. " on " .. remote .. "."
            )
        else
            command.say("The remote " .. remote .. " lacks " .. ref .. ".")
            status = 1
        end
    end
    return status
end

---Delete a branch locally and on every remote when it is landed by content or archived.
---@param name the branch to delete
---@param ctx the command's context
---@return code 0, or 1 when a delete failed
function M.prune(name: string, ctx: command.Ctx): number
    local repo = open(ctx)
    local trunk = trunk_of(repo)
    if name == trunk.name then
        command.die("Dev refuses to prune the trunk " .. name .. ".")
    end
    local tips: { Tip } = {}
    local mine = find_ref(refs_under(repo, "refs/heads"), name)
    if mine then
        tips[#tips + 1] = { label = "local " .. name, sha = mine.sha }
    end
    for _, remote in ipairs(repo.remotes) do
        local theirs = find_ref(refs_under(repo, "refs/remotes/" .. remote), name)
        if theirs then
            tips[#tips + 1] = { label = remote .. "/" .. name, sha = theirs.sha, remote = remote }
        end
    end
    if #tips == 0 then
        command.die("There is no branch " .. name .. ", locally or on a remote.")
    end
    local unsafe: { string } = {}
    for _, tip in ipairs(tips) do
        local rows: { Ref }, read: boolean = {}, true
        if tip.remote then
            rows, read = remote_refs(repo, tip.remote, "refs/heads/" .. name)
        end
        if not read then
            unsafe[#unsafe + 1] = tip.label .. " cannot be read on its remote"
        elseif rows[1] and rows[1].sha ~= tip.sha then
            unsafe[#unsafe + 1] = tip.label .. " moved since the last fetch"
        elseif not landed(repo, trunk, tip.sha) and not archived(repo, name, tip.sha) then
            unsafe[#unsafe + 1] = tip.label
        end
    end
    if #unsafe > 0 then
        command.die(
            "Branch "
                .. name
                .. " is neither landed by content nor archived, or it moved since the last fetch ("
                .. table.concat(unsafe, ", ")
                .. "). Run dev vcs branch archive "
                .. name
                .. " first. Nothing was deleted."
        )
    end
    local status = 0
    for _, tip in ipairs(tips) do
        if tip.remote then
            local argv = vcs.git_push(
                tip.remote,
                { ":refs/heads/" .. name },
                { git_dir = repo.dir }
            )
            command.show(ctx, argv)
            local out, code = dev_os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
            if code == 0 then
                command.say("Deleted " .. tip.label .. ".")
            else
                command.say("The delete of " .. tip.label .. " failed.")
                indent(out)
                status = 1
            end
        end
    end
    if repo.backend == vcs.JJ then
        local base = vcs.base(repo.root, vcs.JJ, { quiet = true })
        dev_os.capture(vcs.with(base, "git", "import"), { stderr = "null" })
    end
    if mine and status == 0 then
        local _, why = vcs.delete_branch(repo.root, repo.backend, name)
        if why ~= nil then
            command.say("The delete of local " .. name .. " failed.")
            indent(why)
            status = 1
        else
            command.say("Deleted local " .. name .. ".")
        end
    end
    return status
end

return M
