--!strict
local command = require("@dev/command")
local config = require("@dev/config")
local dirs = require("@dev/dirs")
local fs = require("@dev/fs")
local json = require("@dev/json")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

local M = {}

type Remote = {
    ---the remote's name
    name: string,
    ---the url the remote holds
    url: string,
}

type Workspace = {
    ---the jj workspace's name
    name: string,
    ---the working-copy commit jj last recorded for it
    commit: string,
}

type Worktree = {
    ---the worktree's folder
    path: string,
    ---the commit HEAD names
    head: string,
    ---the branch HEAD sits on, nil when detached
    branch: string?,
    ---whether the worktree held changes
    dirty: boolean,
}

type Entry = {
    ---the repository's folder name
    name: string,
    ---the source control of the store
    kind: vcs.Backend,
    ---the folder the copy was made from
    source: string,
    ---the mirror's folder under the copy
    mirror: string,
    ---how many refs the store held before the clone
    refs_source: number,
    ---how many refs the mirror holds
    refs_mirror: number,
    ---the jj operation the copy records, nil for git
    operation: string?,
    ---each jj workspace with its working-copy commit, nil for git
    workspaces: { Workspace }?,
    ---each git worktree with its HEAD, nil for jj
    worktrees: { Worktree }?,
    ---the remotes of the store
    remotes: { Remote },
}

type Manifest = {
    ---one entry per repository
    repos: { Entry },
}

type Source = {
    ---the folder's name
    name: string,
    ---the folder
    path: string,
    ---the source control of the store
    kind: vcs.Backend,
}

local MANIFEST = "manifest.json"
local MIRROR_REMOTE = "dev-mirror"

local function lines_of(output: string): { string }
    local out = {}
    for line in output:gmatch("[^\n]+") do
        out[#out + 1] = line
    end
    return out
end

local function expand(path: string): string
    if path:sub(1, 2) == "~/" then
        return fs.join(dirs.home(), path:sub(3))
    end
    return path
end

local function run(argv: { string }, what: string): (string?, string?)
    local out, code, err = vcs.read(argv)
    if code ~= 0 then
        return nil, `{what}: {vcs.first_line(err, out) or "the command failed"}`
    end
    return out, nil
end

local function git(...: string): (string?, string?)
    return run({ "git", "--no-optional-locks", ... }, `git {table.concat({ ... }, " ")}`)
end

local function jj_plain(...: string): (string?, string?)
    return run({ "jj", "--no-pager", "--color", "never", ... }, `jj {table.concat({ ... }, " ")}`)
end

local function jj(root: string, ...: string): (string?, string?)
    return jj_plain("--ignore-working-copy", "-R", root, ...)
end

local function backup_dir(): string
    local dir = config.user("backup.dir")
    if dir == nil then
        return fs.join(dirs.data(), "dev", "backups")
    end
    if type(dir) ~= "string" or dir == "" then
        return command.die("The [backup] dir setting must be a folder path.")
    end
    return expand(dir)
end

local function backup_keep(): number
    local keep = config.user("backup.keep")
    if keep == nil then
        return 7
    end
    if type(keep) ~= "number" or keep < 1 or keep % 1 ~= 0 then
        return command.die("The [backup] keep setting must be a whole number of 1 or more.")
    end
    return keep
end

local function backup_roots(): { string }
    local listed = config.user("backup.roots")
    local roots: { string } = {}
    if listed ~= nil and type(listed) ~= "table" then
        return command.die("The [backup] roots setting must be a list of folders.")
    end
    if type(listed) == "table" then
        -- config.user returns an unknown value, so each item is checked before it is used
        for _, root in ipairs(listed :: { unknown }) do
            if type(root) ~= "string" or root == "" then
                return command.die("The [backup] roots setting must list folder paths.")
            end
            roots[#roots + 1] = expand(root)
        end
    end
    if #roots == 0 then
        return command.die(
            "The [backup] roots setting is not set. "
                .. "List the folders that hold your repositories under [backup] in "
                .. "~/.config/dev/config.toml."
        )
    end
    return roots
end

local function stamp_now(): string
    local format = "!%Y%m%dT%H%M%SZ"
    local stamp = os.date(format)
    if type(stamp) ~= "string" then
        error(`os.date did not return a string for {format}`)
    end
    return stamp
end

local function sources_of(roots: { string }): { Source }
    local found: { Source } = {}
    local seen: { [string]: string } = {}
    for _, root in ipairs(roots) do
        if not fs.is_dir(root) then
            return command.die(`The backup root {root} is not a folder.`)
        end
        local names, list_err = fs.list(root)
        if not names then
            return command.die(
                `The backup root {root} cannot be read, so nothing was copied: {list_err}.`
            )
        end
        table.sort(names)
        for _, name in ipairs(names) do
            local path = fs.join(root, name)
            local kind: vcs.Backend? = nil
            if fs.is_dir(fs.join(path, ".jj", "repo")) then
                kind = vcs.JJ
            elseif not fs.exists(fs.join(path, ".jj")) and fs.is_dir(fs.join(path, ".git")) then
                kind = vcs.GIT
            end
            if kind then
                if seen[name] then
                    return command.die(
                        `Two repositories are named {name}: {seen[name]} and {path}.`
                    )
                end
                seen[name] = path
                found[#found + 1] = { name = name, path = path, kind = kind }
            end
        end
    end
    if #found == 0 then
        return command.die("No repository sits directly under the [backup] roots.")
    end
    return found
end

local function count_refs(gitdir: string): (number?, string?)
    local out, err = git("--git-dir", gitdir, "for-each-ref", "--format=%(refname)")
    if not out then
        return nil, err
    end
    return #lines_of(out), nil
end

local function remotes_of_jj(root: string): ({ Remote }?, string?)
    local out, err = jj(root, "git", "remote", "list")
    if not out then
        return nil, err
    end
    local remotes: { Remote } = {}
    for _, line in ipairs(lines_of(out)) do
        local name, url = line:match("^(%S+)%s+(.+)$")
        if name and url then
            remotes[#remotes + 1] = { name = name, url = url }
        end
    end
    return remotes, nil
end

local function remotes_of_git(root: string): { Remote }
    local out, code =
        vcs.read({ "git", "-C", root, "config", "--get-regexp", "^remote\\..*\\.url$" })
    local remotes: { Remote } = {}
    if code ~= 0 then
        return remotes
    end
    for _, line in ipairs(lines_of(out)) do
        local name, url = line:match("^remote%.(.+)%.url (.+)$")
        if name and url then
            remotes[#remotes + 1] = { name = name, url = url }
        end
    end
    return remotes
end

local function worktrees_of(root: string): ({ Worktree }?, string?)
    local out, err = git("-C", root, "worktree", "list", "--porcelain")
    if not out then
        return nil, err
    end
    local trees: { Worktree } = {}
    local current: Worktree? = nil
    for _, line in ipairs(lines_of(out)) do
        local path = line:match("^worktree (.+)$")
        if path then
            local dirty = false
            if fs.is_dir(path) then
                local status, status_err = git("-C", path, "status", "--porcelain")
                if not status then
                    return nil, status_err
                end
                dirty = text.trim(status) ~= ""
            end
            local tree: Worktree = { path = path, head = "", dirty = dirty }
            trees[#trees + 1] = tree
            current = tree
        elseif current then
            local head = line:match("^HEAD (%x+)$")
            local branch = line:match("^branch (.+)$")
            if head then
                current.head = head
            elseif branch then
                current.branch = branch
            end
        end
    end
    return trees, nil
end

local function workspaces_of(root: string, operation: string): ({ Workspace }?, string?)
    local template = 'name ++ "\\t" ++ target.commit_id() ++ "\\n"'
    local out, err = jj(root, "--at-op", operation, "workspace", "list", "-T", template)
    if not out then
        return nil, err
    end
    local spaces: { Workspace } = {}
    for _, line in ipairs(lines_of(out)) do
        local name, commit = line:match("^(.-)\t(%x+)$")
        if name and commit then
            spaces[#spaces + 1] = { name = name, commit = commit }
        end
    end
    table.sort(spaces, function(left: Workspace, right: Workspace)
        return left.name < right.name
    end)
    return spaces, nil
end

local function capture_jj(path: string, entry: Entry): (string?, string?)
    local root, root_err = jj(path, "git", "root")
    if not root then
        return nil, root_err
    end
    local gitdir = text.trim(root)
    if gitdir:sub(1, 1) ~= "/" then
        gitdir = fs.join(path, gitdir)
    end
    local template = 'id ++ "\\n"'
    local log, log_err = jj(path, "op", "log", "--no-graph", "--limit", "1", "-T", template)
    if not log then
        return nil, log_err
    end
    local operation = lines_of(log)[1]
    if not operation then
        return nil, "The jj op log printed no operation."
    end
    local spaces, spaces_err = workspaces_of(path, operation)
    if not spaces then
        return nil, spaces_err
    end
    local remotes, remotes_err = remotes_of_jj(path)
    if not remotes then
        return nil, remotes_err
    end
    entry.operation = operation
    entry.workspaces = spaces
    entry.remotes = remotes
    return gitdir, nil
end

local function capture_git(path: string, entry: Entry): (string?, string?)
    local root, root_err = git("-C", path, "rev-parse", "--absolute-git-dir")
    if not root then
        return nil, root_err
    end
    local trees, trees_err = worktrees_of(path)
    if not trees then
        return nil, trees_err
    end
    entry.worktrees = trees
    entry.remotes = remotes_of_git(path)
    return text.trim(root), nil
end

local function copy_repo(source: Source, partial: string): (Entry?, string?)
    -- Record what the store holds before the clone reads it
    local entry: Entry = {
        name = source.name,
        kind = source.kind,
        source = source.path,
        mirror = `{source.name}.git`,
        refs_source = 0,
        refs_mirror = 0,
        remotes = {},
    }
    local gitdir, capture_err
    if source.kind == vcs.JJ then
        gitdir, capture_err = capture_jj(source.path, entry)
    else
        gitdir, capture_err = capture_git(source.path, entry)
    end
    if not gitdir then
        return nil, capture_err
    end
    local before, before_err = count_refs(gitdir)
    if not before then
        return nil, before_err
    end
    entry.refs_source = before

    -- Mirror the store and check that the mirror holds what the store held
    local mirror = fs.join(partial, entry.mirror)
    local cloned, clone_err = git("clone", "--mirror", "--no-hardlinks", "--quiet", gitdir, mirror)
    if not cloned then
        return nil, clone_err
    end
    local after, after_err = count_refs(mirror)
    if not after then
        return nil, after_err
    end
    entry.refs_mirror = after
    if after < before then
        return nil, `The mirror holds {after} refs and the repository held {before}.`
    end
    local checked, check_err = git("--git-dir", mirror, "fsck", "--connectivity-only")
    if not checked then
        return nil, check_err
    end
    return entry, nil
end

local function finished(dir: string): { string }
    local stamps: { string } = {}
    for _, name in ipairs(fs.list(dir) or {}) do
        if
            name:match("^%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ$")
            and fs.is_file(fs.join(dir, name, MANIFEST))
        then
            stamps[#stamps + 1] = name
        end
    end
    table.sort(stamps, function(left: string, right: string)
        return left > right
    end)
    return stamps
end

local function prune(dir: string, keep: number): ({ string }, { string })
    local stamps = finished(dir)
    local removed: { string } = {}
    local failed: { string } = {}
    for index = keep + 1, #stamps do
        local ok, err = fs.remove(fs.join(dir, stamps[index]), { recursive = true })
        if ok then
            removed[#removed + 1] = stamps[index]
        else
            failed[#failed + 1] = `{stamps[index]}: {err}`
        end
    end
    return removed, failed
end

local function read_manifest(dir: string, stamp: string): (Manifest?, string?)
    local body, err = fs.read(fs.join(dir, stamp, MANIFEST))
    if not body then
        return nil, `The manifest of {stamp} cannot be read: {err}.`
    end
    local manifest = json.decode(body)
    if type(manifest) ~= "table" or type(manifest.repos) ~= "table" then
        return nil, `The manifest of {stamp} holds no repos list.`
    end

    -- the table and its repos list are checked before this point, and each entry is read as written
    return manifest :: Manifest, nil
end

local function entry_in(manifest: Manifest, repo: string): Entry?
    for _, entry in ipairs(manifest.repos) do
        if entry.name == repo then
            return entry
        end
    end
    return nil
end

local function discard(path: string): string
    local ok, err = fs.remove(path, { recursive = true })
    if ok then
        return ""
    end
    return ` The folder {path} stayed: {err}.`
end

local function write_copy(sources: { Source }, partial: string): string?
    local manifest: Manifest = { repos = {} }
    for _, source in ipairs(sources) do
        local entry, err = copy_repo(source, partial)
        if not entry then
            return `Copying {source.name} failed. {err}`
        end
        command.note(`Copied {source.name}: {entry.refs_mirror} refs`)
        manifest.repos[#manifest.repos + 1] = entry
    end
    local encoded = json.encode(manifest)
    if not encoded then
        return "The manifest could not be encoded."
    end
    local written, err = fs.write(fs.join(partial, MANIFEST), encoded)
    if not written then
        return `Cannot write the manifest: {err}.`
    end
    return nil
end

---Copy every repository under the `[backup] roots` into one new finished copy.
---
---Each copy is a git mirror of the store with a manifest entry. A failure removes the partial
---folder, prunes nothing and exits 1 naming the repository.
---@param _opts the parsed flags
---@param _args the parsed arguments
---@param _ctx the command's context
---@return the exit code
function M.new(_opts: command.Opts, _args: command.Args, _ctx: command.Ctx): number
    -- Read the settings and find the repositories before anything is written
    local roots = backup_roots()
    local dir = backup_dir()
    local keep = backup_keep()
    local sources = sources_of(roots)
    local final = fs.join(dir, stamp_now())
    local partial = `{final}.partial`
    if fs.exists(final) or fs.exists(partial) then
        return command.die(`The copy {final} already exists. Run again in a second.`)
    end
    local made, mkdir_err = fs.mkdir(partial, { parents = true })
    if not made then
        return command.die(`Cannot make {partial}: {mkdir_err}.`)
    end

    -- Copy each repository, then write the manifest
    local failure = write_copy(sources, partial)
    if failure then
        return command.die(`{failure}{discard(partial)}`)
    end

    -- Finish the copy and drop the oldest beyond keep
    local moved, move_err = fs.move(partial, final)
    if not moved then
        return command.die(`Cannot finish {final}: {move_err}.{discard(partial)}`)
    end
    local removed, failed = prune(dir, keep)
    for _, name in ipairs(removed) do
        command.note(`Removed the old copy {name}`)
    end
    command.say(final)
    if #failed > 0 then
        return command.die(
            `The copy is finished, but an old copy stayed: {table.concat(failed, ", ")}.`
        )
    end
    return 0
end

---Print the finished copies, newest first, as a stamp, a tab and the repositories they hold.
---@param _opts the parsed flags
---@param _args the parsed arguments
---@param _ctx the command's context
---@return the exit code
function M.ls(_opts: command.Opts, _args: command.Args, _ctx: command.Ctx): number
    local dir = backup_dir()
    for _, stamp in ipairs(finished(dir)) do
        local manifest, err = read_manifest(dir, stamp)
        if manifest then
            local names: { string } = {}
            for _, entry in ipairs(manifest.repos) do
                names[#names + 1] = entry.name
            end
            command.say(`{stamp}\t{table.concat(names, ",")}`)
        else
            command.note(err or stamp)
        end
    end
    return 0
end

local function find_copy(dir: string, repo: string, from: string?): (string?, Entry?, string?)
    if from then
        if not fs.is_file(fs.join(dir, from, MANIFEST)) then
            return nil, nil, `No finished copy {from} sits in {dir}.`
        end
        local manifest, err = read_manifest(dir, from)
        if not manifest then
            return nil, nil, err
        end
        local entry = entry_in(manifest, repo)
        if not entry then
            return nil, nil, `The copy {from} holds no {repo}.`
        end
        return from, entry, nil
    end
    for _, stamp in ipairs(finished(dir)) do
        local manifest = read_manifest(dir, stamp)
        local entry = manifest and entry_in(manifest, repo)
        if entry then
            return stamp, entry, nil
        end
    end
    return nil, nil, `No finished copy in {dir} holds {repo}.`
end

local function use_recorded_remotes(dest: string, remotes: { Remote }): string?
    local removed, err = git("-C", dest, "config", "--remove-section", `remote.{MIRROR_REMOTE}`)
    if not removed then
        return err
    end
    for _, remote in ipairs(remotes) do
        local fetch = `+refs/heads/*:refs/remotes/{remote.name}/*`
        local url_set, url_err = git("-C", dest, "config", `remote.{remote.name}.url`, remote.url)
        if not url_set then
            return url_err
        end
        local fetch_set, fetch_err = git("-C", dest, "config", `remote.{remote.name}.fetch`, fetch)
        if not fetch_set then
            return fetch_err
        end
    end
    return nil
end

local function checkout_jj(dest: string, entry: Entry): string?
    local spaces: { Workspace } = entry.workspaces or {}
    local chosen: Workspace? = spaces[1]
    for _, space in ipairs(spaces) do
        if space.name == vcs.DEFAULT_WORKSPACE then
            chosen = space
        end
    end
    if not chosen then
        return `The copy records no workspace of {entry.name}.`
    end
    local head, head_err = git("-C", dest, "update-ref", "--no-deref", "HEAD", chosen.commit)
    if not head then
        return head_err
    end
    local started, start_err = jj_plain("git", "init", "--colocate", dest)
    if not started then
        return start_err
    end
    local edited, edit_err = jj_plain("-R", dest, "edit", "--ignore-immutable", chosen.commit)
    if not edited then
        return edit_err
    end
    return nil
end

local function checkout_git(dest: string, entry: Entry): string?
    local trees: { Worktree } = entry.worktrees or {}
    local tree = trees[1]
    if not tree then
        return `The copy records no worktree of {entry.name}.`
    end
    local head, head_err
    if tree.branch then
        head, head_err = git("-C", dest, "symbolic-ref", "HEAD", tree.branch)
    else
        head, head_err = git("-C", dest, "update-ref", "--no-deref", "HEAD", tree.head)
    end
    if not head then
        return head_err
    end
    local reset, reset_err = git("-C", dest, "reset", "--hard", "--quiet")
    if not reset then
        return reset_err
    end
    return nil
end

local function rebuild(mirror: string, entry: Entry, dest: string): string?
    -- Clone the mirror into the folder's git store and make it a normal checkout store
    local cloned, clone_err = git(
        "clone",
        "--mirror",
        "--no-hardlinks",
        "--quiet",
        "--origin",
        MIRROR_REMOTE,
        mirror,
        `{dest}/.git`
    )
    if not cloned then
        return clone_err
    end
    local normal, normal_err = git("-C", dest, "config", "core.bare", "false")
    if not normal then
        return normal_err
    end

    -- Replace the mirror's remote with the recorded remotes
    local remote_err = use_recorded_remotes(dest, entry.remotes)
    if remote_err then
        return remote_err
    end

    -- Put the working copy on the recorded commit
    if entry.kind == vcs.JJ then
        return checkout_jj(dest, entry)
    end
    return checkout_git(dest, entry)
end

---Rebuild one repository of a finished copy into a new folder and print the folder.
---@param opts the parsed flags, `from` names the copy
---@param args the parsed arguments, `repo` and `dest`
---@param _ctx the command's context
---@return the exit code
function M.restore(
    opts: { from: string? },
    args: { repo: string, dest: string },
    _ctx: command.Ctx
): number
    -- Refuse a folder that exists
    local dir = backup_dir()
    if fs.exists(args.dest) then
        return command.die(`The folder {args.dest} already exists. Restore into a new folder.`)
    end

    -- Pick the copy that holds the repository
    local stamp, entry, find_err = find_copy(dir, args.repo, opts.from)
    if not stamp or not entry then
        return command.die(find_err or `No finished copy holds {args.repo}.`)
    end

    -- Rebuild into the new folder and remove it again when a step fails
    local made, mkdir_err = fs.mkdir(args.dest, { parents = true })
    if not made then
        return command.die(`Cannot make {args.dest}: {mkdir_err}.`)
    end
    local failure = rebuild(fs.join(dir, stamp, entry.mirror), entry, args.dest)
    if failure then
        return command.die(`Restoring {args.repo} failed. {failure}{discard(args.dest)}`)
    end
    command.say(args.dest)
    return 0
end

return M
