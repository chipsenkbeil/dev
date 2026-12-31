--!strict
local open = require("@dev/board/open")
local dev_os = require("@dev/os")
local dirs = require("@dev/dirs")
local forge = require("@dev/forge")
local fs = require("@dev/fs")
local stack = require("@dev/stack")
local sys = require("@dev/sys")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local M = {}

type Show = (argv: { string }) -> ()

type RmOpts = {
    ---whether a folder jj no longer lists may go to the trash
    forgotten: boolean?,
}

type PruneOpts = {
    ---whether to print the plan and remove nothing
    dry_run: boolean?,
    ---whether to also remove an idle workspace that no done card names
    idle: boolean?,
}

local EMPTY_HEADS = "heads(mutable()) & empty()"
local IGNORE_WORKING_COPY = "--ignore-working-copy"
local LOCAL_TRUNK_TEMPLATE =
    'if(root, "root", commit_id.short() ++ " " ++ committer.timestamp().format("%Y-%m-%d"))'
local STRAY_HEADS = "heads(mutable()) ~ empty()"
local HELD_BY_REF = " ~ bookmarks() ~ remote_bookmarks() ~ tags()"
local STALE_BOOKMARKS = "bookmarks() ~ ::trunk()"
local HEAD_TEMPLATE = 'commit_id ++ "\\t" ++ description.first_line() ++ "\\n"'
local BOOKMARK_TEMPLATE = 'if(remote, "", name ++ "\\n")'
local SHORT_ID = 12
local MAX_TITLE_MATCHES = 5
local MAX_LANDED_ROUNDS = 20
local STAMP_FORMAT = "!%Y%m%dT%H%M%SZ"
local TRASH_DIR = ".trash"
local ADOPT_PARENTS = "coalesce(@ & ::trunk(), @-)"
local IDLE_REVSET = "@ | (@- ~ ::trunk())"
local IDLE_TEMPLATE =
    'if(current_working_copy, if(empty && description == "", "", "changes"), "changes")'

type StepKind = "gone" | "done" | "idle" | "keep"
type StepKindSet = {
    ---the workspace's folder is gone
    GONE: StepKind,
    ---a done card names the workspace
    DONE: StepKind,
    ---no card names the workspace and it holds no change
    IDLE: StepKind,
    ---the workspace is the one dev runs in
    KEEP: StepKind,
}
local StepKind: StepKindSet = { GONE = "gone", DONE = "done", IDLE = "idle", KEEP = "keep" }

type Leave = "elsewhere"
local Leave: { ELSEWHERE: Leave } = { ELSEWHERE = "elsewhere" }

local function sentence(phrase: string): string
    phrase = phrase:gsub("^%l", string.upper)
    if not phrase:find("%.$") then
        phrase = phrase .. "."
    end
    return phrase
end

local function stamp_of(time: number?): string
    local stamp = os.date(STAMP_FORMAT, time)
    if type(stamp) ~= "string" then
        error("os.date did not return a string for " .. STAMP_FORMAT)
    end
    return stamp
end

type Refusal =
    "no_vcs"
    | "still_there"
    | "not_forgettable"
    | "command_failed"
    | "outside"
    | "not_workspace"
    | "link"
    | "running_here"
    | "untracked"
    | "not_forgotten"
    | "dirty"
    | "unreadable"
    | "locked"
    | "prune_drops"
    | "list_failed"
    | "filesystem"
    | "kept"
    | "adopted"
    | "exists"

type RefusalSet = {
    ---the folder is in no jj or git project
    NO_VCS: Refusal,
    ---the workspace folder still exists
    STILL_THERE: Refusal,
    ---the workspace is not one jj can forget
    NOT_FORGETTABLE: Refusal,
    ---a jj or git command failed
    COMMAND_FAILED: Refusal,
    ---the folder is outside the workspaces root
    OUTSIDE: Refusal,
    ---the folder is no workspace
    NOT_WORKSPACE: Refusal,
    ---the folder is a link
    LINK: Refusal,
    ---the workspace is the one dev runs in
    RUNNING_HERE: Refusal,
    ---jj no longer lists the workspace
    UNTRACKED: Refusal,
    ---jj still lists the workspace
    NOT_FORGOTTEN: Refusal,
    ---the workspace holds changes not in a commit
    DIRTY: Refusal,
    ---the state of the workspace could not be read
    UNREADABLE: Refusal,
    ---the git worktree is locked
    LOCKED: Refusal,
    ---a prune would drop work
    PRUNE_DROPS: Refusal,
    ---the worktree list command failed
    LIST_FAILED: Refusal,
    ---a filesystem operation failed
    FILESYSTEM: Refusal,
    ---the workspace was kept
    KEPT: Refusal,
    ---the workspace is already under the workspaces root
    ADOPTED: Refusal,
    ---the target folder already exists
    EXISTS: Refusal,
}

local Refusal: RefusalSet = {
    NO_VCS = "no_vcs",
    STILL_THERE = "still_there",
    NOT_FORGETTABLE = "not_forgettable",
    COMMAND_FAILED = "command_failed",
    OUTSIDE = "outside",
    NOT_WORKSPACE = "not_workspace",
    LINK = "link",
    RUNNING_HERE = "running_here",
    UNTRACKED = "untracked",
    NOT_FORGOTTEN = "not_forgotten",
    DIRTY = "dirty",
    UNREADABLE = "unreadable",
    LOCKED = "locked",
    PRUNE_DROPS = "prune_drops",
    LIST_FAILED = "list_failed",
    FILESYSTEM = "filesystem",
    KEPT = "kept",
    ADOPTED = "adopted",
    EXISTS = "exists",
}
M.Refusal = Refusal

type Reason = {
    ---why the workspace stayed
    reason: Refusal,
    ---the folder the reason is about
    path: string?,
    ---the workspace's name
    name: string?,
    ---the central workspaces root, for an outside folder
    base: string?,
    ---the vcs command that failed
    command: string?,
    ---the first line the failed command printed
    output: string?,
    ---the exit code of a failed jj or git, which dev passes on as its own
    code: number?,
    ---the line, error or exit status the reason carries
    detail: string?,
    ---the folder a failed command left behind, with `detail` what to know of it
    stayed: string?,
}

type Removed = {
    ---the workspace is gone
    ok: true,
    ---the move
    message: string,
    ---one sentence for each trash entry purged
    purged: { string },
}

type Refused = Reason & {
    ---the workspace stayed
    ok: false,
    ---one sentence for each trash entry purged, always empty
    purged: { string },
}

type RemoveResult = Removed | Refused

---The sentence writer of each refusal.
local DESCRIPTIONS: { [Refusal]: (why: Reason) -> string } = {
    [Refusal.NO_VCS] = function(why: Reason): string
        return assert(why.path) .. " is neither a jj nor a git project"
    end,
    [Refusal.STILL_THERE] = function(why: Reason): string
        return assert(why.path) .. " still exists"
    end,
    [Refusal.NOT_FORGETTABLE] = function(why: Reason): string
        return assert(why.name) .. " is not a jj workspace that can be forgotten"
    end,
    [Refusal.COMMAND_FAILED] = function(why: Reason): string
        local exit_line = "the "
            .. assert(why.command)
            .. " command exited "
            .. tostring(assert(why.code))
        if why.output then
            exit_line = exit_line .. ": " .. why.output
        end
        if why.stayed then
            exit_line = exit_line
                .. ". The folder stayed at "
                .. why.stayed
                .. ": "
                .. assert(why.detail)
        end
        return exit_line
    end,
    [Refusal.OUTSIDE] = function(why: Reason): string
        return assert(why.path) .. " is outside " .. assert(why.base)
    end,
    [Refusal.NOT_WORKSPACE] = function(why: Reason): string
        return assert(why.path) .. " is not a workspace folder"
    end,
    [Refusal.LINK] = function(why: Reason): string
        return assert(why.path) .. " is a link, not removed"
    end,
    [Refusal.RUNNING_HERE] = function(why: Reason): string
        return assert(why.path) .. " is the workspace dev runs in"
    end,
    [Refusal.UNTRACKED] = function(why: Reason): string
        return assert(why.path)
            .. " is a jj folder that jj no longer tracks. Run `dev vcs ws rm "
            .. assert(why.name)
            .. " --forgotten` to discard it."
    end,
    [Refusal.NOT_FORGOTTEN] = function(why: Reason): string
        return assert(why.path)
            .. " is not a jj folder jj no longer lists. --forgotten does not apply."
    end,
    [Refusal.DIRTY] = function(why: Reason): string
        return assert(why.path) .. " holds changes not in a commit"
    end,
    [Refusal.UNREADABLE] = function(why: Reason): string
        local unreadable_line = "cannot read the state of " .. assert(why.path)
        if why.detail then
            unreadable_line = unreadable_line .. ": " .. why.detail
        end
        return unreadable_line
    end,
    [Refusal.LOCKED] = function(why: Reason): string
        return assert(why.path) .. " is a locked git worktree. Run git worktree unlock first."
    end,
    [Refusal.PRUNE_DROPS] = function(why: Reason): string
        return "git worktree prune would also drop the record of "
            .. assert(why.path)
            .. ", which git marks prunable. Run git worktree prune first."
    end,
    [Refusal.LIST_FAILED] = function(why: Reason): string
        return "the git worktree list command exited " .. assert(why.detail)
    end,
    [Refusal.FILESYSTEM] = function(why: Reason): string
        return assert(why.detail)
    end,
    [Refusal.KEPT] = function(why: Reason): string
        return assert(why.detail)
    end,
    [Refusal.ADOPTED] = function(why: Reason): string
        return assert(why.path) .. " is already under " .. assert(why.base)
    end,
    [Refusal.EXISTS] = function(why: Reason): string
        return assert(why.path) .. " already exists"
    end,
}

---Write what stopped a workspace removal as sentences.
---@param why the refusal, a `RemoveResult` included
---@return the full sentences a person reads
function M.describe(why: Reason): string
    return sentence(DESCRIPTIONS[why.reason](why))
end

local function refused_snapshot(err: string): boolean
    return err:find("Refused to snapshot", 1, true) ~= nil
end

local function workspace_root(): string
    local env = dev_os.getenv("DEV_WS_ROOT")
    if env and env ~= "" then
        return env
    end
    return dirs.home() .. "/.local/share/workspaces"
end

local function repo_name(base: string, root: string): string
    local inside = root:match("^" .. base:gsub("%p", "%%%0") .. "/([^/]+)")
    if inside then
        return inside
    end
    local backend = vcs.backend(root)
    return fs.basename(backend and vcs.main_root(root, backend) or root)
end

local function folder_name(ctx: command.Ctx, name: unknown): string
    if
        type(name) == "string"
        and name ~= ""
        and not name:find("/", 1, true)
        and name ~= "."
        and name ~= ".."
    then
        return name
    end
    return command.usage_error(ctx, "NAME is one folder name, got " .. tostring(name))
end

---Drop one trailing period from a reason so a sentence can quote it.
---@param reason the reason a step failed
---@return reason the reason with no trailing period
local function quoted_reason(reason: string): string
    return (reason:gsub("%.$", ""))
end

local function remote_trunk(root: string, remote: string): (string?, string?)
    local ref, err = vcs.remote_trunk(root, remote)
    if ref == nil then
        return nil,
            string.format('Could not name the trunk of the remote: "%s".', quoted_reason(err or ""))
    end
    return ref, nil
end

type FailedFetch = {
    ---the remote of record
    remote: string,
    ---what the fetch printed
    output: string,
}

local function fetch_trunk(root: string, show: Show): (string?, string?, FailedFetch?)
    local backend = vcs.backend(root)
    if backend ~= vcs.JJ and backend ~= vcs.GIT then
        return nil, nil, nil
    end
    local found, why = forge.resolve(root)
    if not found then
        return string.format(
            'The trunk cannot be compared: "%s".',
            quoted_reason(command.vcs_sentence(why or "", root))
        ),
            nil,
            nil
    end
    local argv = vcs.base(root, backend, { quiet = true })
    if backend == vcs.JJ then
        argv = vcs.with(argv, IGNORE_WORKING_COPY, "git", "fetch", "--remote", found.remote)
    else
        argv = vcs.with(argv, "fetch", found.remote)
    end
    show(argv)
    local out, code = dev_os.capture(argv, { stderr = "stdout" })
    if code ~= 0 then
        return nil, nil, { remote = found.remote, output = (out:gsub("\n$", "")) }
    end
    if backend == vcs.GIT then
        local start, err = remote_trunk(root, found.remote)
        if start == nil then
            return err, nil, nil
        end
        return nil, start, nil
    end
    return nil, nil, nil
end

---Read the trunk the project last fetched, with no fetch, for a workspace that starts on it.
---@param root absolute path of the project root
---@param failed the fetch that failed
---@return start the git start point, nil for jj and when there is no local trunk
---@return notice the notice for the workspace made on it, nil when there is no local trunk
---@return failure the sentence that says there is no local trunk, nil when there is one
local function local_trunk(root: string, failed: FailedFetch): (string?, string?, string?)
    local backend = vcs.backend(root)
    local argv: { string }
    local start: string?
    if backend == vcs.JJ then
        argv = vcs.with(
            vcs.base(root, vcs.JJ, { quiet = true }),
            IGNORE_WORKING_COPY,
            "log",
            "-r",
            "trunk()",
            "--no-graph",
            "-T",
            LOCAL_TRUNK_TEMPLATE
        )
    else
        start = remote_trunk(root, failed.remote)
        if start == nil then
            argv = {}
        else
            argv = vcs.with(
                vcs.base(root, vcs.GIT, { quiet = true }),
                "log",
                "-1",
                "--format=%h %cs",
                start
            )
        end
    end
    local out, code = "", 1
    if #argv > 0 then
        out, code = dev_os.capture(argv, { stderr = "null" })
    end
    local reason = quoted_reason(failed.output)
    local stamp = out:gsub("%s+$", "")
    if code ~= 0 or stamp == "" or stamp == "root" then
        return nil,
            nil,
            `The fetch from {failed.remote} failed: {reason}. There is no local trunk to start on.`
    end
    local id, date = stamp:match("^(%S+) (%S+)$")
    local lead = `The fetch from {failed.remote} failed: {reason}. `
    return start,
        lead
            .. `The workspace starts on the local trunk {id or stamp}, `
            .. `committed {date or "on an unknown date"}, which may be behind {failed.remote}.`,
        nil
end

type Record = {
    ---the worktree folder
    path: string,
    ---whether git marks the worktree locked
    locked: boolean,
    ---whether git marks the worktree prunable
    prunable: boolean,
}

---Read the records of `git worktree list --porcelain` output.
---@param out the porcelain output
---@return one per worktree block that names a folder
local function worktree_records(out: string): { Record }
    local records: { Record } = {}
    for block in (out .. "\n"):gmatch("(.-)\n\n") do
        local path = block:match("^worktree ([^\n]+)")
        if path then
            records[#records + 1] = {
                path = path,
                locked = block:find("\nlocked") ~= nil,
                prunable = block:find("\nprunable") ~= nil,
            }
        end
    end
    return records
end

---Find the git folder a jj project is colocated with.
---@param root the folder jj runs in
---@return dir nil when the project is not colocated with git
local function colocated_git_dir(root: string): string?
    local ask = vcs.with(vcs.base(root, vcs.JJ), "git", "root")
    local dir, code = dev_os.capture(ask, { stderr = "null" })
    dir = dir:gsub("%s+$", "")
    if code ~= 0 or not dir:find("/%.git$") then
        return nil
    end
    return dir
end

---Prune the stale git worktree record of a workspace path about to be made again.
---
---The prune drops every prunable record, so another gone record refuses it.
---@param root the folder jj runs in
---@param path the workspace folder about to be made
---@param show the callback called with the command before it runs, nil when unset
---@return failure nil when nothing stopped it, else a sentence
local function drop_own_record(root: string, path: string, show: Show?): string?
    local dir = colocated_git_dir(root)
    if dir == nil then
        return nil
    end
    local list = { "git", "--git-dir", dir, "worktree", "list", "--porcelain" }
    local out, code = dev_os.capture(list, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    local mine: boolean, other: string? = false, nil
    for _, record in ipairs(worktree_records(out)) do
        if record.prunable and not record.locked then
            if record.path == path then
                mine = true
            else
                other = other or record.path
            end
        end
    end
    if not mine then
        return nil
    end
    if other then
        return M.describe({ reason = Refusal.PRUNE_DROPS, path = other })
    end
    local argv = { "git", "--git-dir", dir, "worktree", "prune" }
    if show then
        show(argv)
    end
    if (dev_os.run(argv) or 1) ~= 0 then
        return sentence("git worktree prune failed")
    end
    return nil
end

type PlanOpts = {
    ---the revision a jj workspace starts on, trunk when unset
    rev: string?,
    ---the commit or branch a git worktree starts on
    start: string?,
    ---whether a git worktree is detached
    detach: boolean?,
}

local function plan(root: string, name: string, path: string, opts: PlanOpts): { string }?
    local backend = vcs.backend(root)
    if backend == vcs.JJ then
        return vcs.with(
            vcs.base(root, backend),
            "workspace",
            "add",
            "--name",
            name,
            "-r",
            opts.rev or "trunk()",
            path
        )
    end
    if backend == vcs.GIT then
        local start = opts.start
        if start == nil then
            error("a git worktree needs a start point")
        end
        local argv = vcs.with(vcs.base(root, backend), "worktree", "add")
        if opts.detach then
            table.insert(argv, "--detach")
        else
            table.insert(argv, "--no-track")
            table.insert(argv, "-b")
            table.insert(argv, name)
        end
        table.insert(argv, path)
        table.insert(argv, start)
        return argv
    end
    return nil
end

---Build the sentence that says a folder could not be made.
---@param folder the folder that failed
---@param reason what mkdir said
---@return sentence the message
local function mkdir_failure(folder: string, reason: string): string
    return string.format(
        'Could not make the folder %s. The mkdir command said: "%s".',
        folder,
        quoted_reason(reason)
    )
end

---Make a workspace for the current project under the central root.
---
---The path is `DEV_WS_ROOT`, else `~/.local/share/workspaces`, then the
---project's folder name, then NAME. A jj project gets a jj workspace on the
---trunk revision, a git project a worktree on a new branch NAME at the fetched
---trunk of the remote of record, and any other folder a plain directory. The
---path is printed on standard output. When the fetch fails, the workspace starts on the local
---trunk and a notice on standard error says so. With no local trunk the command exits 1.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return code the exit code
function M.new(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
    local name = folder_name(ctx, args.name)
    local path, message, code = M.make(ctx.root, name, function(argv: { string })
        command.show(ctx, argv)
    end, { warn = command.note })
    if message then
        command.die(message)
    end
    if code then
        return code
    end
    print(path)
    return 0
end

local function first_line(chunk: string): string?
    for line in chunk:gmatch("[^\n]+") do
        if line:find("%S") then
            return line
        end
    end
    return nil
end

type MakeOpts = {
    ---nil when unset, the name of the workspace whose change the new one starts on
    on: string?,
    ---nil when unset, the commit the workspace is pinned at, which a git worktree holds detached
    at: string?,
    ---nil when unset, called with the notice of a workspace made on the local trunk
    warn: ((line: string) -> ())?,
}

---Make the workspace NAME of the project at `root`, as `dev vcs ws new` does, and print nothing.
---
---With `opts.on` the workspace starts on the change of that workspace instead of trunk: a jj
---workspace on a new change above its working copy, a git worktree on a new branch off its
---branch. The workspace records what it sits on, so `stack.refresh` can keep it current.
---
---When the fetch of the remote of record fails, a workspace that starts on trunk starts on the
---local trunk instead, read with no fetch, and `opts.warn` gets one notice that names the remote,
---what the fetch printed, and the short id and commit date of that commit. With no local trunk the
---workspace is refused and no folder is made. A workspace made with `opts.on` or `opts.at` does
---not start on trunk, so a failed fetch neither stops it nor prints a notice.
---@param root absolute path of the project root
---@param name the workspace folder's name
---@param show called with each command before it runs
---@param opts where the workspace starts
---@return path the workspace folder, nil when it was not made
---@return message the sentence that says why it was not made
---@return code the exit code of the jj or git command that failed, with no message
function M.make(
    root: string,
    name: string,
    show: Show,
    opts: MakeOpts?
): (string?, string?, number?)
    local on = opts and opts.on
    local under_tip: string?
    if on then
        local under_path = M.path(root, on)
        if not under_path then
            return nil,
                "Workspace " .. on .. " does not exist, so there is no change to start on.",
                nil
        end
        if vcs.backend(root) == vcs.JJ then
            dev_os.capture(
                vcs.with(
                    vcs.base(under_path, vcs.JJ, { quiet = true }),
                    "workspace",
                    "update-stale"
                ),
                { stderr = "null" }
            )
            dev_os.capture(
                vcs.with(
                    vcs.base(under_path, vcs.JJ, { quiet = true }),
                    "log",
                    "-r",
                    "@",
                    "--no-graph",
                    "-T",
                    "''"
                ),
                { stderr = "null" }
            )
        end
        if vcs.backend(root) == vcs.GIT then
            under_tip = stack.tip(root, on)
            if not under_tip then
                return nil,
                    "The branch " .. on .. " does not exist, so there is nothing to start on.",
                    nil
            end
        end
    end
    local marked = false
    for _, marker in ipairs({ ".jj", ".git", ".dev" }) do
        marked = marked or fs.exists(root .. "/" .. marker)
    end
    if not marked then
        return nil, root .. " is not inside a project.", nil
    end
    local base = workspace_root()
    local path = fs.join(base, repo_name(base, root), name)
    if fs.exists(path) then
        return nil, path .. " already exists.", nil
    end
    local failure, start, failed = fetch_trunk(root, show)
    if failure then
        return nil, failure, nil
    end
    local notice: string?
    if failed and not on and not (opts and opts.at) then
        local local_start, local_notice, no_trunk = local_trunk(root, failed)
        if no_trunk then
            return nil, no_trunk, nil
        end
        start, notice = local_start, local_notice
    end
    local made, why = fs.mkdir(fs.dirname(path), { parents = true })
    if not made then
        return nil, mkdir_failure(fs.dirname(path), why or ""), nil
    end
    if vcs.backend(root) == vcs.JJ then
        local refresh = vcs.with(vcs.base(root, vcs.JJ), "workspace", "update-stale")
        show(refresh)
        local refreshed = dev_os.run(refresh) or 1
        if refreshed ~= 0 then
            return nil, nil, refreshed
        end
        local stuck = drop_own_record(root, path, show)
        if stuck then
            return nil, stuck, nil
        end
    end
    local rev: string?
    if on then
        rev = string.format('"%s"@', (on:gsub('[\\"]', "\\%0")))
        start = on
    end
    local detach = false
    if opts and opts.at then
        rev = opts.at
        start = opts.at
        detach = true
    end
    local argv = plan(root, name, path, { start = start, rev = rev, detach = detach })
    if argv == nil then
        made, why = fs.mkdir(path)
        if not made then
            return nil, mkdir_failure(path, why or ""), nil
        end
    else
        show(argv)
        local code = dev_os.run(argv) or 1
        if code ~= 0 then
            return nil, nil, code
        end
    end
    if on then
        stack.write(path, { on = on, tip = under_tip })
    end
    if notice and opts and opts.warn then
        opts.warn(notice)
    end
    return path, nil, nil
end

type CleanOpts = {
    ---false when unset, true to update a stale jj workspace before the check
    refresh: boolean?,
    ---false when unset, true to read a stale jj workspace without updating it
    stale_ok: boolean?,
    ---false when unset, true to count a described working-copy commit as committed
    described_ok: boolean?,
}

---Check that a workspace folder holds nothing outside a commit.
---
---A jj workspace whose working-copy commit is already on trunk holds nothing outside a commit.
---With `described_ok`, a working-copy commit that carries a description counts as committed too.
---@private
---@param backend the backend of the workspace folder
---@param path the workspace folder
---@param opts whether to refresh a stale workspace first or read it as it is
---@return whether the folder holds nothing outside a commit
---@return what was found or why it could not be read, nil when the folder is clean
function M.__clean(backend: vcs.Backend?, path: string, opts: CleanOpts?): (boolean, Reason?)
    if backend == nil then
        return true, nil
    end
    local argv: { string }
    local retry: { string }?
    if backend == vcs.JJ then
        local base = vcs.base(path, backend, { quiet = true })
        if opts and opts.refresh then
            local read_out, status, err = vcs.read(vcs.with(base, "workspace", "update-stale"))
            if status ~= 0 then
                return false,
                    {
                        reason = Refusal.UNREADABLE,
                        path = path,
                        detail = vcs.first_line(err, read_out),
                    }
            end
        end
        local template = 'if(empty, "", "changes")'
        if opts and opts.described_ok then
            template = 'if(empty || description != "", "", "changes")'
        end
        local log = { "log", "-r", "@ ~ ::trunk()", "--no-graph", "-T", template }
        argv = vcs.with(base, table.unpack(log))
        if opts and opts.stale_ok then
            retry = vcs.with(base, "--ignore-working-copy", table.unpack(log))
        end
    else
        argv = vcs.with(vcs.base(path, backend), "status", "--porcelain")
    end
    local out, code, err = vcs.read(argv)
    if code ~= 0 and retry and (err:find("stale", 1, true) or out:find("stale", 1, true)) then
        out, code, err = vcs.read(retry)
    end
    if code ~= 0 then
        return false,
            { reason = Refusal.UNREADABLE, path = path, detail = vcs.first_line(err, out) }
    end
    if out ~= "" or refused_snapshot(err) then
        return false, { reason = Refusal.DIRTY, path = path }
    end
    return true, nil
end

---List the current project's workspaces under the central root.
---
---Each line is the folder's name, a tab and its path. A project with no
---workspaces prints nothing.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return code the exit code
function M.ls(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
    local base = workspace_root()
    local dir = fs.join(base, repo_name(base, ctx.root))
    for _, name in ipairs(fs.list(dir) or {}) do
        local path = fs.join(dir, name)
        if fs.is_dir(path) then
            print(name .. "\t" .. path)
        end
    end
    return 0
end

local function under(path: string, base: string): boolean
    return path:sub(1, #base + 1) == base .. "/"
end

local function forgotten(root: string, name: string): boolean
    local argv = vcs.with(
        vcs.base(root, vcs.JJ, { quiet = true }),
        "workspace",
        "list",
        "-T",
        'name ++ "\\n"'
    )
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return false
    end
    for line in out:gmatch("[^\n]+") do
        if line == name then
            return false
        end
    end
    return true
end

---Check whether jj or git still lists the workspace `name`, whatever became of its folder.
---@param root the folder the vcs runs in
---@param name the workspace's name
---@return whether the vcs lists it
function M.listed(root: string, name: string): boolean
    local backend = vcs.backend(root)
    if backend == vcs.JJ then
        local argv = vcs.with(
            vcs.base(root, vcs.JJ, { quiet = true }),
            "workspace",
            "list",
            "-T",
            'name ++ "\\n"'
        )
        local out, code = dev_os.capture(argv, { stderr = "null" })
        return code == 0 and ("\n" .. out):find("\n" .. name .. "\n", 1, true) ~= nil
    elseif backend == vcs.GIT then
        local base = workspace_root()
        local repo = repo_name(base, root)
        local real_base = fs.realpath(base)
        local out, code = dev_os.capture(
            vcs.with(vcs.base(root, vcs.GIT), "worktree", "list", "--porcelain"),
            { stderr = "null" }
        )
        if code ~= 0 then
            return false
        end
        for _, record in ipairs(worktree_records(out)) do
            if
                record.path == fs.join(base, repo, name)
                or (real_base ~= nil and record.path == fs.join(real_base, repo, name))
            then
                return true
            end
        end
    end
    return false
end

type Process = {
    ---the process id
    pid: number,
    ---the process's command name
    command: string,
}

local function processes_inside(dir: string): { Process }
    local kept: { Process } = {}
    for _, entry in sys.processes_in(dir) do
        if entry.command ~= "ssh" then
            kept[#kept + 1] = entry
        end
    end
    return kept
end

type RemoveOpts = {
    ---false when unset, skips only the refusal of the workspace dev runs in and moves a jj
    ---workspace's `@` off a change already on trunk
    inside: boolean?,
    ---false when unset, removes a jj folder that jj does not list and refuses any other
    forgotten: boolean?,
    ---nil when unset, called with the command before it runs
    show: ((argv: { string }) -> ())?,
    ---nil when unset, called with a line for each process inside the folder before it moves
    warn: ((line: string) -> ())?,
    ---nil when unset, the recorded folder that is already gone
    missing: string?,
    ---false when unset, refuses a plain file as not a workspace and otherwise moves it to the trash
    stray: boolean?,
}

type DetachOpts = {
    ---the backend that forgets or removes, nil to do nothing
    backend: vcs.Backend?,
    ---the folder the workspace had
    path: string,
    ---nil when unset, called with the command before it runs
    show: ((argv: { string }) -> ())?,
    ---false when unset, true when the folder is already in the trash
    moved: boolean?,
}

---Prune the git worktree record a jj workspace leaves in a colocated repo.
---
---The record stays once the folder has moved, and `jj workspace add` with the same
---name then fails. The prune is best effort, as the workspace is already forgotten. It
---also drops any other record whose folder is gone.
---@param root the folder jj runs in
---@param show the callback called with the command before it runs, nil when unset
local function drop_git_record(root: string, show: Show?): ()
    local dir = colocated_git_dir(root)
    if dir == nil then
        return
    end
    local argv = { "git", "--git-dir", dir, "worktree", "prune" }
    if show then
        show(argv)
    end
    dev_os.run(argv)
end

---Forget the workspace or prune the worktree record.
---@param root the folder the vcs runs in
---@param name the workspace's name
---@param opts what to detach and show
---@return whether the record is gone
---@return what stopped it, nil when it is gone
local function detach(root: string, name: string, opts: DetachOpts): (boolean, Reason?)
    local argv: { string }?
    if opts.backend == vcs.JJ then
        argv =
            vcs.with(vcs.base(root, vcs.JJ), "--ignore-working-copy", "workspace", "forget", name)
    elseif opts.backend == vcs.GIT and opts.moved then
        argv = vcs.with(vcs.base(root, vcs.GIT), "worktree", "prune")
    elseif opts.backend == vcs.GIT then
        argv = vcs.with(vcs.base(root, vcs.GIT), "worktree", "remove", opts.path)
    end
    if argv ~= nil then
        if opts.show then
            opts.show(argv)
        end
        local out, code = dev_os.capture(argv, { stderr = "stdout" })
        if code ~= 0 then
            return false,
                {
                    reason = Refusal.COMMAND_FAILED,
                    command = argv[1],
                    code = code or 1,
                    path = opts.path,
                    output = (out or ""):match("Error: [^\n]+") or first_line(out or ""),
                }
        end
    end
    if opts.backend == vcs.JJ then
        drop_git_record(root, opts.show)
    end
    return true, nil
end

---Build the result of a removal that stopped.
---@param why the refusal
---@return the removal result
local function refused(why: Reason): Refused
    -- A Reason is a Refused once ok and purged are set
    local result = table.clone(why) :: Refused
    result.ok = false
    result.purged = {}
    return result
end

local function listed_folder(root: string, name: string, real_base: string?): string?
    if vcs.backend(root) ~= vcs.JJ or real_base == nil then
        return nil
    end
    local argv = vcs.with(
        vcs.base(root, vcs.JJ, { quiet = true }),
        "--ignore-working-copy",
        "workspace",
        "root",
        "--name",
        name
    )
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    local listed = out:gsub("\n$", "")
    local real = fs.realpath(listed)
    if real and fs.is_dir(real) and fs.dirname(fs.dirname(real)) == real_base then
        return listed
    end
    return nil
end

---Find the folder of the workspace NAME of the project at `root`.
---@param root absolute path of the project root
---@param name the workspace folder's name
---@return path the folder, nil when the project has no such workspace
function M.path(root: string, name: string): string?
    local base = workspace_root()
    local path = fs.join(base, repo_name(base, root), name)
    if fs.is_dir(path) then
        return path
    end
    return listed_folder(root, name, fs.realpath(base))
end

export type WorkReason = "jj_refresh" | "jj_list" | "git_status" | "git_list"

type WorkReasonSet = {
    ---jj could not refresh the workspace
    JJ_REFRESH: WorkReason,
    ---jj could not list the commits
    JJ_LIST: WorkReason,
    ---git could not read the status
    GIT_STATUS: WorkReason,
    ---git could not list the commits
    GIT_LIST: WorkReason,
}

local WorkReason: WorkReasonSet = {
    JJ_REFRESH = "jj_refresh",
    JJ_LIST = "jj_list",
    GIT_STATUS = "git_status",
    GIT_LIST = "git_list",
}
M.WorkReason = WorkReason

export type WorkFailure = {
    ---which read stopped
    reason: WorkReason,
    ---the first line the failed command printed, nil when it printed none
    detail: string?,
}

export type CardWork = {
    ---the workspace folder
    path: string,
    ---one line per unlanded commit or change, nil when it could not be read
    work: { string }?,
    ---what stopped the read, nil when it was read
    why: WorkFailure?,
}

---Name what a workspace holds that has not landed.
---
---A jj workspace holds its non-empty commits above trunk, its working copy included. A git
---worktree holds the commits of its branch that no other branch or remote branch reaches, and a
---line for the files its status lists. An empty list means the workspace holds no work.
---@param path the workspace folder
---@return work one line per commit or change, nil when the workspace cannot be read
---@return why what stopped the read
function M.work(path: string): ({ string }?, WorkFailure?)
    local backend = vcs.backend(path)
    local work: { string } = {}
    if backend == vcs.JJ then
        local base = vcs.base(path, backend, { quiet = true })
        local read_out, status, err = vcs.read(vcs.with(base, "workspace", "update-stale"))
        if status ~= 0 then
            return nil, { reason = WorkReason.JJ_REFRESH, detail = vcs.first_line(err, read_out) }
        end
        local argv = vcs.with(
            base,
            "log",
            "-r",
            "::@ ~ ::trunk() ~ empty()",
            "--no-graph",
            "-T",
            'commit_id.short(12) ++ " " ++ description.first_line() ++ "\\n"'
        )
        local out, code, err = vcs.read(argv)
        if code ~= 0 then
            return nil, { reason = WorkReason.JJ_LIST, detail = vcs.first_line(err, out) }
        end
        for line in out:gmatch("[^\n]+") do
            work[#work + 1] = line
        end
        return work, nil
    end
    if backend ~= vcs.GIT then
        return work, nil
    end
    local base = vcs.base(path, backend)
    local status_out, status_code, status_err = vcs.read(vcs.with(base, "status", "--porcelain"))
    if status_code ~= 0 then
        return nil,
            { reason = WorkReason.GIT_STATUS, detail = vcs.first_line(status_err, status_out) }
    end
    local log = vcs.with(base, "log", "--format=%h %s", "HEAD", "--not")
    local found = forge.resolve(path)
    local remote_ref = vcs.remote_trunk(path, found and found.remote or "origin")
    local refs = { "refs/heads/master", "refs/heads/main" }
    if remote_ref then
        refs[#refs + 1] = remote_ref
    end
    for _, ref in ipairs(refs) do
        local _, known = dev_os.capture(
            vcs.with(base, "rev-parse", "--verify", "--quiet", ref .. "^{commit}"),
            { stderr = "null" }
        )
        if known == 0 then
            log = vcs.with(log, ref)
        end
    end
    local out, code, err = vcs.read(log)
    if code ~= 0 then
        return nil, { reason = WorkReason.GIT_LIST, detail = vcs.first_line(err, out) }
    end
    for line in out:gmatch("[^\n]+") do
        work[#work + 1] = line
    end
    if status_out ~= "" then
        work[#work + 1] = "uncommitted changes"
    end
    return work, nil
end

local function leave_landed(path: string): ()
    local base = vcs.base(path, vcs.JJ, { quiet = true })
    local landed =
        vcs.with(base, "log", "-r", "(@ & ::trunk()) ~ empty()", "--no-graph", "-T", '"landed"')
    local out, code = dev_os.capture(landed, { stderr = "null" })
    if code == 0 and out ~= "" then
        dev_os.capture(vcs.with(base, "new", "trunk()"), { stderr = "null" })
    end
end

---Read the working copy of a jj workspace whose folder is gone.
---@param root the folder jj runs in
---@param name the workspace's name
---@param path the missing folder
---@return whether the working copy holds changes, or could not be read
---@return the refusal, set when held
local function unsaved_missing(root: string, name: string, path: string): (boolean, Reason?)
    local escaped = name:gsub('[\\"]', "\\%0")
    local argv = vcs.with(
        vcs.base(root, vcs.JJ, { quiet = true }),
        "--ignore-working-copy",
        "log",
        "-r",
        `"{escaped}"@ ~ ::trunk()`,
        "--no-graph",
        "-T",
        'if(empty || description != "", "", "changes")'
    )
    local out, code, err = vcs.read(argv)
    if code ~= 0 then
        return true, { reason = Refusal.UNREADABLE, path = path, detail = vcs.first_line(err, out) }
    end
    if out ~= "" then
        return true, { reason = Refusal.DIRTY, path = path }
    end
    return false, nil
end

local function remove_missing(
    root: string,
    name: string,
    opts: RemoveOpts,
    missing: string
): RemoveResult
    local backend = vcs.backend(root)
    if backend ~= vcs.JJ and backend ~= vcs.GIT then
        return refused({ reason = Refusal.NO_VCS, path = root })
    end
    if fs.exists(missing) then
        return refused({ reason = Refusal.STILL_THERE, path = missing })
    end
    if backend == vcs.JJ and (name == "default" or forgotten(root, name)) then
        return refused({ reason = Refusal.NOT_FORGETTABLE, name = name })
    end
    if backend == vcs.JJ then
        local held, why = unsaved_missing(root, name, missing)
        if held then
            return refused(assert(why))
        end
    end
    local ok, why = detach(root, name, { backend = backend, path = missing, show = opts.show })
    if not ok then
        return refused(assert(why))
    end
    return { ok = true, message = "forgot " .. name, purged = {} }
end

type DryOpts = {
    ---whether to print the plan and remove nothing
    dry: boolean?,
}

local function purge(dir: string, opts: DryOpts?): { string }
    local dry = opts and opts.dry
    local TRASH_SECS = 24 * 60 * 60
    local cutoff = stamp_of(os.time() - TRASH_SECS)
    local purged: { string } = {}
    for _, entry in ipairs(fs.list(dir) or {}) do
        local stamp = entry:match("^.+%-(%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ)$")
        if stamp and stamp < cutoff then
            local path = fs.join(dir, entry)
            local removed: boolean?, err: string? = true, nil
            if not dry then
                removed, err = fs.remove(path, { recursive = true })
            end
            if removed and dry then
                purged[#purged + 1] = `Would purge {path} from the trash.`
            elseif removed then
                purged[#purged + 1] = "Purged " .. path .. " from the trash."
            else
                purged[#purged + 1] = string.format(
                    'Could not purge %s. The rm command said: "%s".',
                    path,
                    quoted_reason(err or "")
                )
            end
        end
    end
    return purged
end

type PruneBlockerOpts = {
    ---paths of other worktrees whose prunable records may drop
    gone: { [string]: boolean }?,
}

---Name what would stop `git worktree prune` from dropping only the given worktrees.
---@param anchor the project's main folder, where git runs
---@param paths the worktree paths the prune is meant to drop
---@param opts the records that may drop with them
---@return the reason, nil when nothing blocks
local function prune_blocker(anchor: string, paths: { string? }, opts: PruneBlockerOpts): Reason?
    local argv = vcs.with(vcs.base(anchor, vcs.GIT), "worktree", "list", "--porcelain")
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return { reason = Refusal.LIST_FAILED, detail = tostring(code) }
    end
    for _, record in ipairs(worktree_records(out)) do
        local path = record.path
        if path == paths[1] or path == paths[2] then
            if record.locked then
                return { reason = Refusal.LOCKED, path = path }
            end
        elseif not (opts.gone and opts.gone[path]) and record.prunable and not record.locked then
            return { reason = Refusal.PRUNE_DROPS, path = path }
        end
    end
    return nil
end

type MoveToTrashOpts = {
    ---the trash folder of the project
    trash: string,
    ---the backend that forgets or prunes, nil to do nothing
    backend: vcs.Backend?,
    ---the folder the workspace has
    path: string,
    ---nil when unset, called with the command before it runs
    show: ((argv: { string }) -> ())?,
}

---Move a workspace folder to the trash and detach its record.
---@param anchor the folder the vcs runs in
---@param name the workspace's name
---@param opts the trash options
---@return the removal result
local function move_to_trash(anchor: string, name: string, opts: MoveToTrashOpts): RemoveResult
    local target = fs.join(opts.trash, name .. "-" .. stamp_of(nil))
    local made, why = fs.mkdir(opts.trash, { parents = true })
    if not made then
        return refused({ reason = Refusal.FILESYSTEM, detail = why })
    end
    local moved, err, why_moved = fs.move(opts.path, target)
    if not moved then
        if why_moved == fs.Reason.EXISTS then
            err = "The trash path " .. target .. " already exists."
        end
        return refused({ reason = Refusal.FILESYSTEM, detail = err })
    end
    local ok, stopped = detach(anchor, name, {
        backend = opts.backend,
        path = opts.path,
        show = opts.show,
        moved = true,
    })
    if not ok then
        local failure = assert(stopped)
        local back, back_err, why_back = fs.move(target, opts.path)
        if not back then
            if why_back == fs.Reason.EXISTS then
                back_err = opts.path .. " already exists again."
            end
            failure.stayed = target
            failure.detail = back_err
        end
        return refused(failure)
    end
    return {
        ok = true,
        message = "Moved " .. opts.path .. " to " .. target .. ".",
        purged = purge(opts.trash),
    }
end

---Remove a workspace of the project at `root` and move its folder to the trash.
---
---The folder moves to `.trash/<repo>/<name>-<UTC stamp>` under the central
---workspaces root, ignored files included, before a jj workspace is forgotten
---or the git worktree record is pruned. If the forget or prune fails the folder moves back.
---A locked git worktree, or one whose project has another worktree with a gone
---folder, is refused before the move. The prune would skip the locked one or
---drop the other record.
---Trash entries whose stamp is over one day old are then purged. A `reason`
---names what stopped the removal, and `code` is set when jj or git itself failed.
---With `opts.missing` the folder is already gone, so the jj workspace is
---forgotten or the git worktree record is removed and nothing is moved.
---@param root absolute path of the project root dev runs in
---@param name the workspace folder's name
---@param opts what to skip and show
---@return the removal result
function M.remove(root: string, name: string, opts: RemoveOpts?): RemoveResult
    local options: RemoveOpts = opts or {}
    if options.missing then
        return remove_missing(root, name, options, options.missing)
    end
    local base = workspace_root()
    local real_base = fs.realpath(base)
    local path = fs.join(base, repo_name(base, root), name)
    if not fs.is_dir(path) and not fs.is_file(path) then
        path = listed_folder(root, name, real_base) or path
    end
    local real = fs.realpath(path)
    local real_root = fs.realpath(root)
    local stray = options.stray and fs.is_file(path)
    if not fs.is_dir(path) and not stray then
        if options.inside and real_base and real_root and not under(real_root, real_base) then
            return refused({ reason = Refusal.OUTSIDE, path = root, base = base })
        end
        return refused({ reason = Refusal.NOT_WORKSPACE, path = path })
    end
    if fs.is_link(path) or real == nil or real_base == nil then
        return refused({ reason = Refusal.LINK, path = path })
    end
    if not under(real, real_base) then
        return refused({ reason = Refusal.OUTSIDE, path = path, base = base })
    end
    if real == real_root and not options.inside then
        return refused({ reason = Refusal.RUNNING_HERE, path = path })
    end
    local backend = not stray and vcs.backend(path) or nil
    local gone = backend == vcs.JJ and forgotten(root, name)
    if gone and not options.forgotten then
        return refused({ reason = Refusal.UNTRACKED, path = path, name = name })
    end
    if options.forgotten and not gone then
        return refused({ reason = Refusal.NOT_FORGOTTEN, path = path })
    end
    if options.inside and backend == vcs.JJ and not gone and real == real_root then
        leave_landed(path)
    end
    if not gone then
        local clean, why = M.__clean(backend, path, { refresh = true, described_ok = true })
        if not clean then
            return refused(assert(why))
        end
    end
    local anchor = real == real_root and backend and vcs.main_root(root, backend) or root
    if backend == vcs.GIT then
        local blocked = prune_blocker(anchor, { path, real }, {})
        if blocked then
            return refused(blocked)
        end
    end
    if options.warn then
        for _, found in ipairs(processes_inside(real)) do
            local line = "Process %s (%s) is still inside %s."
            options.warn(line:format(found.pid, found.command, path))
        end
    end
    return move_to_trash(anchor, name, {
        trash = fs.join(base, TRASH_DIR, fs.basename(fs.dirname(path))),
        backend = not gone and backend or nil,
        path = path,
        show = options.show,
    })
end

---Remove a workspace of the current project and its folder.
---
---Only a folder directly under ROOT/<repo>, or a jj workspace that jj lists
---directly under another folder of ROOT, is removed, never a link and never
---the workspace the command runs in. The folder moves to the trash, a jj
---workspace is forgotten, a git worktree record is pruned, and a folder with
---changes not in a commit is refused and left in place. A jj folder whose
---workspace jj no longer lists is refused unless `--forgotten` is given (it
---then moves to the trash). A plain file directly under ROOT/<repo> is moved.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return code the exit code
function M.rm(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
    local name = folder_name(ctx, args.name)
    local result = M.remove(ctx.root, name, {
        forgotten = opts.forgotten == true,
        stray = true,
        show = function(argv: { string })
            command.show(ctx, argv)
        end,
        warn = command.note,
    })
    if not result.ok then
        if result.code then
            command.note(M.describe(result))
            return result.code
        end
        return command.die(M.describe(result))
    end
    print(result.message)
    for _, line in ipairs(result.purged) do
        command.say(line)
    end
    return 0
end

local function jj_lines(root: string, ...: string): { string }
    local argv = vcs.with(vcs.base(root, vcs.JJ, { quiet = true }), ...)
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        command.die(sentence("The jj command failed in " .. root))
    end
    local lines: { string } = {}
    for line in out:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

type Workspace = {
    ---the workspace's name
    name: string,
    ---the workspace's folder
    path: string,
}

local function jj_workspaces(root: string): { Workspace }
    local found: { Workspace } = {}
    for _, name in ipairs(jj_lines(root, "workspace", "list", "-T", 'name ++ "\\n"')) do
        if name ~= "default" then
            local argv = vcs.with(
                vcs.base(root, vcs.JJ, { quiet = true }),
                "workspace",
                "root",
                "--name",
                name
            )
            local out, code = dev_os.capture(argv, { stderr = "null" })
            if code == 0 and out ~= "" then
                found[#found + 1] = { name = name, path = (out:gsub("\n$", "")) }
            end
        end
    end
    return found
end

local function git_worktrees(root: string): { Workspace }
    local argv = vcs.with(vcs.base(root, vcs.GIT), "worktree", "list", "--porcelain")
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        command.die(sentence("git worktree list failed in " .. root))
    end
    local found: { Workspace } = {}
    local seen = 0
    for line in out:gmatch("[^\n]+") do
        local path = line:match("^worktree (.+)$")
        if path then
            seen = seen + 1
            if seen > 1 then
                found[#found + 1] = { name = fs.basename(path), path = path }
            end
        end
    end
    return found
end

local function git_trunk_refs(root: string, trunk: string): { string }
    local base = vcs.base(root, vcs.GIT, { quiet = true })
    local refs = { `refs/heads/{trunk}` }
    local out = dev_os.capture(
        vcs.with(base, "for-each-ref", "--format=%(refname)", "refs/remotes"),
        { stderr = "null" }
    )
    for ref in (out or ""):gmatch("[^\n]+") do
        if ref:match(`^refs/remotes/[^/]+/{trunk}$`) then
            refs[#refs + 1] = ref
        end
    end
    return refs
end

local function on_trunk(base: { string }, rev: string, refs: { string }): boolean
    for _, ref in ipairs(refs) do
        local argv = vcs.with(base, "merge-base", "--is-ancestor", rev, ref)
        if dev_os.run(argv, { stdout = "null", stderr = "null" }) == 0 then
            return true
        end
    end
    return false
end

type IdleOpts = {
    ---whether to read the working copy without snapshotting it
    snapshot_free: boolean?,
}

local function workspace_idle(root: string, path: string, opts: IdleOpts): boolean
    local backend = vcs.backend(path)
    if backend == vcs.JJ then
        local base = vcs.base(path, backend, { quiet = true })
        local log = { "log", "-r", IDLE_REVSET, "--no-graph", "-T", IDLE_TEMPLATE }
        if opts.snapshot_free then
            table.insert(log, 1, IGNORE_WORKING_COPY)
        end
        local out, code, err = vcs.read(vcs.with(base, table.unpack(log)))
        if code ~= 0 and (err:find("stale", 1, true) or out:find("stale", 1, true)) then
            out, code = vcs.read(vcs.with(base, IGNORE_WORKING_COPY, table.unpack(log)))
        end
        return code == 0 and out == "" and not refused_snapshot(err)
    end
    if backend == vcs.GIT then
        local base = vcs.base(path, backend, { quiet = true })
        local out, code =
            dev_os.capture(vcs.with(base, "status", "--porcelain"), { stderr = "null" })
        if code ~= 0 or out ~= "" then
            return false
        end
        local trunk = vcs.trunk(vcs.branches(root, vcs.GIT))
        return trunk ~= nil and on_trunk(base, "HEAD", git_trunk_refs(root, trunk))
    end
    return false
end

type PlanStep = {
    ---the workspace's name
    name: string,
    ---the workspace's folder
    path: string,
    ---what the prune does with the workspace, nil when it leaves it alone
    kind: StepKind?,
    ---why the prune leaves the workspace alone
    why: Leave?,
    ---what a kept workspace is kept for
    note: string?,
    ---whether `--idle` would remove the workspace
    would: boolean?,
}

local function plan_workspaces(
    root: string,
    found: { Workspace },
    finished: { [string]: boolean }?,
    idle: boolean
): ({ PlanStep }, { PlanStep })
    local steps: { PlanStep } = {}
    local ordered: { PlanStep } = {}
    local leftover: { PlanStep } = {}
    local here = fs.realpath(root)
    for _, space in ipairs(found) do
        local step: PlanStep = { name = space.name, path = space.path }
        local card = finished and finished[space.name]
        if not fs.exists(space.path) then
            step.kind = StepKind.GONE
            ordered[#ordered + 1] = step
        elseif card or finished or idle then
            local base = workspace_root()
            local own = fs.realpath(fs.join(base, repo_name(base, root), space.name))
            local there = fs.realpath(space.path)
            local owned = own ~= nil and own == there
            if card and not owned then
                step.why = Leave.ELSEWHERE
                leftover[#leftover + 1] = step
            elseif card or (owned and idle and workspace_idle(root, space.path, {})) then
                step.kind = there == here and StepKind.KEEP
                    or (card and StepKind.DONE or StepKind.IDLE)
                step.note = "it is the workspace dev runs in"
                steps[#steps + 1] = step
            elseif finished then
                step.would = owned
                    and there ~= here
                    and not idle
                    and workspace_idle(root, space.path, { snapshot_free = true })
                leftover[#leftover + 1] = step
            end
        end
    end
    for _, step in ipairs(steps) do
        ordered[#ordered + 1] = step
    end
    return ordered, leftover
end

local function leave_workspaces(label: string, leftover: { PlanStep }): number
    for _, step in ipairs(leftover) do
        command.say(
            sentence(
                "Left "
                    .. label
                    .. " "
                    .. step.name
                    .. " alone. "
                    .. (if step.why == Leave.ELSEWHERE
                        then "Its folder is not where `dev vcs ws new` puts it"
                        else "Its name is not the id of a done card")
                    .. (if step.would then ", but --idle would remove it" else "")
            )
        )
    end
    return #leftover
end

local function workspace_line(label: string, step: PlanStep, opts: { verb: string }): string
    if step.kind == StepKind.GONE then
        return string.format(
            "%s %s %s. Its folder %s is gone.",
            opts.verb,
            label,
            step.name,
            step.path
        )
    end
    if step.kind == StepKind.IDLE then
        return string.format("%s %s %s. It is idle.", opts.verb, label, step.name)
    end
    return string.format("%s %s %s. Its card is done.", opts.verb, label, step.name)
end

type PruneRun = {
    ---the backend of the project
    backend: vcs.Backend,
    ---whether to print the plan and remove nothing
    dry: boolean,
}

local function prune_workspaces(
    ctx: command.Ctx,
    steps: { PlanStep },
    opts: PruneRun
): (number, number, number?, { string })
    local label = opts.backend == vcs.JJ and "workspace" or "worktree"
    local past = opts.backend == vcs.JJ and "Forgot" or "Removed"
    local future = opts.backend == vcs.JJ and "Would forget" or "Would remove"
    local pruned: number, kept: number, failure: number? = 0, 0, nil
    local freed: { string } = {}
    local gone: { [string]: boolean } = {}
    for _, step in ipairs(steps) do
        if step.kind == StepKind.GONE then
            gone[step.path] = true
        end
    end
    for _, step in ipairs(steps) do
        local ok: boolean
        local message: string?
        local purged: { string }?
        local why: Reason?
        local removes = step.kind == StepKind.DONE or step.kind == StepKind.IDLE
        if step.kind == StepKind.KEEP then
            local kept_why: Reason = { reason = Refusal.KEPT, detail = step.note }
            ok, why = false, kept_why
        elseif opts.dry then
            ok = true
            if removes and fs.is_link(step.path) then
                local link_why: Reason = { reason = Refusal.LINK, path = step.path }
                ok, why = false, link_why
            elseif step.kind == StepKind.GONE and opts.backend == vcs.JJ then
                local held: boolean
                held, why = unsaved_missing(ctx.root, step.name, step.path)
                ok = not held
            elseif removes then
                ok, why =
                    M.__clean(opts.backend, step.path, { stale_ok = true, described_ok = true })
                if ok and opts.backend == vcs.GIT then
                    why = prune_blocker(
                        ctx.root,
                        { step.path, (fs.realpath(step.path)) },
                        { gone = gone }
                    )
                    ok = why == nil
                end
            end
        else
            local result = M.remove(ctx.root, step.name, {
                missing = step.kind == StepKind.GONE and step.path or nil,
                show = function(argv: { string })
                    command.show(ctx, argv)
                end,
            })
            purged = result.purged
            if result.ok then
                ok, message = true, result.message
            else
                ok, why = false, result
                failure = failure or result.code
            end
        end
        if ok then
            pruned = pruned + 1
            if opts.dry then
                freed[#freed + 1] = step.name
            end
            local line = workspace_line(label, step, { verb = opts.dry and future or past })
            if removes and not opts.dry then
                line = line .. " " .. assert(message)
            end
            command.say(line)
            for _, purge_line in ipairs(purged or {}) do
                command.say(purge_line)
            end
        else
            kept = kept + 1
            command.say(string.format("Kept %s %s. %s", label, step.name, M.describe(assert(why))))
        end
    end
    return pruned, kept, failure, freed
end

local function unheld_heads(heads: string, freed: { string }): string
    local held = "working_copies()"
    for _, name in ipairs(freed) do
        held = held .. ' ~ "' .. name:gsub('[\\"]', "\\%0") .. '"@'
    end
    return heads .. " ~ (" .. held .. ")" .. HELD_BY_REF
end

type Head = {
    ---the commit id
    id: string,
    ---the first line of the commit's description
    description: string,
}

local function jj_heads(root: string, revset: string): { Head }
    local found: { Head } = {}
    for _, line in ipairs(jj_lines(root, "log", "-r", revset, "--no-graph", "-T", HEAD_TEMPLATE)) do
        local id, description = line:match("^(%x+)\t?(.*)$")
        if id and description then
            found[#found + 1] = { id = id, description = description }
        end
    end
    return found
end

local function head_text(head: Head): string
    local head_label = head.id:sub(1, SHORT_ID)
    if head.description ~= "" then
        head_label = head_label .. " (" .. head.description .. ")"
    end
    return head_label
end

type AbandonOpts = {
    ---whether to print the plan and abandon nothing
    dry: boolean?,
    ---what the heads are called in the sentences, empty when unset
    kind: string?,
}

local function abandon_heads(
    ctx: command.Ctx,
    heads: { Head },
    opts: AbandonOpts
): (number, number?)
    local dry = opts.dry
    local kind = opts.kind or "empty"
    if #heads == 0 then
        return 0, nil
    end
    if not dry then
        local argv = vcs.with(vcs.base(ctx.root, vcs.JJ), "abandon")
        for _, head in ipairs(heads) do
            argv[#argv + 1] = head.id
        end
        command.show(ctx, argv)
        local code = dev_os.run(argv) or 1
        if code ~= 0 then
            command.say(
                sentence(`Left the {kind} heads alone. The jj abandon command exited {code}`)
            )
            return 0, code
        end
    end
    for _, head in ipairs(heads) do
        command.say(
            sentence(`{dry and "Would abandon" or "Abandoned"} {kind} head {head_text(head)}`)
        )
    end
    return #heads, nil
end

local function jj_capture(root: string, ...: string): string?
    local argv = vcs.with(vcs.base(root, vcs.JJ, { quiet = true }), ...)
    local out, code = dev_os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    return out
end

local function quoted(unescaped: string): string
    local escaped = unescaped:gsub('[\\"]', "\\%0")
    return `"{escaped}"`
end

local function same_diff_as_any(root: string, head: Head, ids: { string }): boolean
    for tried, id in ipairs(ids) do
        if tried > MAX_TITLE_MATCHES then
            break
        end
        local diff = jj_capture(root, "interdiff", "--from", id, "--to", head.id, "--summary")
        if diff == "" then
            return true
        end
    end
    return false
end

local function same_title_on_trunk(root: string, head: Head): boolean
    local found = jj_capture(
        root,
        "log",
        "-r",
        `description(substring:{quoted(head.description)}) & ::trunk()`,
        "--no-graph",
        "-T",
        HEAD_TEMPLATE
    )
    local ids: { string } = {}
    for line in (found or ""):gmatch("[^\n]+") do
        local id, title = line:match("^(%x+)\t(.*)$")
        if id and title == head.description then
            ids[#ids + 1] = id
        end
    end
    return same_diff_as_any(root, head, ids)
end

local function head_landed(root: string, head: Head): boolean
    local out = jj_capture(
        root,
        "log",
        "-r",
        head.id,
        "--no-graph",
        "-T",
        'change_id ++ "\\n" ++ description'
    )
    local change = out and out:match("^(%S+)\n")
    if out and change then
        local trailer = out:match("\nChange%-Id: (I%x+)")
        local revset = change
        if trailer then
            revset = `({change} | description(substring:"Change-Id: {trailer}"))`
        end
        local on_trunk = jj_capture(
            root,
            "log",
            "-r",
            `{revset} & ::trunk()`,
            "--no-graph",
            "-T",
            'commit_id ++ "\\n"'
        )
        local ids: { string } = {}
        for id in (on_trunk or ""):gmatch("%x+") do
            ids[#ids + 1] = id
        end
        if same_diff_as_any(root, head, ids) then
            return true
        end
    end
    return head.description ~= "" and same_title_on_trunk(root, head)
end

local function landed_heads(root: string, freed: { string }): { Head }
    local landed: { Head } = {}
    for _, head in ipairs(jj_heads(root, unheld_heads(STRAY_HEADS, freed))) do
        if head_landed(root, head) then
            landed[#landed + 1] = head
        end
    end
    return landed
end

local function abandon_landed_heads(
    ctx: command.Ctx,
    freed: { string },
    opts: DryOpts
): (number, number?, { [string]: boolean })
    local total: number, code: number?, planned: { [string]: boolean } = 0, nil, {}
    for _ = 1, opts.dry and 1 or MAX_LANDED_ROUNDS do
        local landed = landed_heads(ctx.root, freed)
        if #landed == 0 then
            break
        end
        local count: number
        count, code = abandon_heads(ctx, landed, { dry = opts.dry, kind = "landed" })
        total += count
        for _, head in ipairs(landed) do
            planned[head.id] = true
        end
        if code then
            break
        end
    end
    return total, code, planned
end

local function list_strays(root: string, freed: { string }, planned: { [string]: boolean }): number
    local left = 0
    for _, head in ipairs(jj_heads(root, unheld_heads(STRAY_HEADS, freed))) do
        if not planned[head.id] then
            command.say(
                sentence("Left non-empty head " .. head_text(head) .. " alone. Nothing holds it")
            )
            left += 1
        end
    end
    for _, name in
        ipairs(jj_lines(root, "bookmark", "list", "-r", STALE_BOOKMARKS, "-T", BOOKMARK_TEMPLATE))
    do
        command.say(sentence("Left bookmark " .. name .. " alone. It is not on trunk"))
        left += 1
    end
    return left
end

local function checked_out_branches(root: string): { [string]: boolean }
    local base = vcs.base(root, vcs.GIT, { quiet = true })
    local out =
        dev_os.capture(vcs.with(base, "worktree", "list", "--porcelain"), { stderr = "null" })
    local held: { [string]: boolean } = {}
    for branch in ("\n" .. (out or "")):gmatch("\nbranch refs/heads/([^\n]+)") do
        held[branch] = true
    end
    return held
end

local function delete_merged_branches(ctx: command.Ctx, opts: DryOpts): (number, number, number?)
    local trunk = vcs.trunk(vcs.branches(ctx.root, vcs.GIT))
    if not trunk then
        return 0, 0, nil
    end
    local refs = git_trunk_refs(ctx.root, trunk)
    local base = vcs.base(ctx.root, vcs.GIT, { quiet = true })
    local held = checked_out_branches(ctx.root)
    local deleted: number, unmerged: number, failure: number? = 0, 0, nil
    for _, branch in ipairs(vcs.branches(ctx.root, vcs.GIT)) do
        if branch == trunk then
            continue
        end
        if held[branch] then
            command.say(sentence(`Left branch {branch} alone. A worktree has it checked out`))
            unmerged += 1
            continue
        end
        if not on_trunk(base, `refs/heads/{branch}`, refs) then
            command.say(sentence(`Left branch {branch} alone. It is not on trunk`))
            unmerged += 1
            continue
        end
        local ok: boolean?, why: string? = true, nil
        if not opts.dry then
            ok, why = vcs.delete_branch(ctx.root, vcs.GIT, branch)
        end
        if ok then
            command.say(
                sentence(`{opts.dry and "Would delete" or "Deleted"} merged branch {branch}`)
            )
            deleted += 1
        else
            command.say(sentence(`Left branch {branch} alone. {why or "Git did not delete it"}`))
            unmerged += 1
            failure = failure or 1
        end
    end
    return deleted, unmerged, failure
end

local function finished_cards(root: string): { [string]: boolean }?
    local finished, why = open.finished(root)
    if not finished then
        command.say(string.format("Skipped the card test. %s", sentence(why or "")))
    end
    return finished
end

---Forget the finished workspaces of the current project and abandon its empty heads.
---
---A jj workspace or git worktree is pruned when its folder is gone, or when
---its name is the short id of a done card on the project's board and its
---folder sits at the path `ws new` makes. A project with no readable board
---skips the card test and says so.
---
---With `--idle`, a workspace that no done card names is pruned too when its
---folder sits where `ws new` makes it and it holds nothing: a jj working copy that
---is empty with no description on a parent in trunk, or a clean git worktree whose
---HEAD is in trunk.
---
---The default workspace, the main worktree, the workspace dev runs in and any
---folder with changes not in a commit are never pruned. A jj project also
---abandons the empty heads that nothing holds and lists the rest.
---
---The trash of the repo is purged of entries over one day old, even when no
---workspace is pruned.
---
---`--dry-run` prints the plan and removes nothing, and lists the trash entries
---it would purge. Each action is one line and the last line counts them.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return code the exit code
function M.prune(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
    -- Read the flag once so every step agrees on it
    local dry = opts.dry_run == true

    -- Refuse a project that has no workspaces to prune
    local backend = vcs.backend(ctx.root)
    if backend ~= vcs.JJ and backend ~= vcs.GIT then
        return command.die(ctx.root .. " is not a jj or git project.")
    end

    -- Plan which workspaces go, then prune them
    local found = backend == vcs.JJ and jj_workspaces(ctx.root) or git_worktrees(ctx.root)
    local steps, leftover =
        plan_workspaces(ctx.root, found, finished_cards(ctx.root), opts.idle == true)
    local pruned, left, failure, freed =
        prune_workspaces(ctx, steps, { backend = backend, dry = dry })
    left = left + leave_workspaces(backend == vcs.JJ and "workspace" or "worktree", leftover)

    -- Purge only this repo's trash so other repos' entries stay
    local base = workspace_root()
    local trash = fs.join(base, TRASH_DIR, repo_name(base, ctx.root))
    for _, line in ipairs(purge(trash, { dry = dry })) do
        command.say(line)
    end

    -- Clear the heads the pruned workspaces left behind
    local abandoned = 0
    if backend == vcs.JJ then
        local code: number?
        local landed: number
        local planned: { [string]: boolean }
        local empty = jj_heads(ctx.root, unheld_heads(EMPTY_HEADS, freed))
        abandoned, code = abandon_heads(ctx, empty, { dry = dry })
        failure = failure or code
        landed, code, planned = abandon_landed_heads(ctx, freed, { dry = dry })
        abandoned += landed
        failure = failure or code
        left += list_strays(ctx.root, freed, planned)
    else
        command.say("Git keeps no empty heads.")
        local deleted, unmerged, code = delete_merged_branches(ctx, { dry = dry })
        abandoned = deleted
        left += unmerged
        failure = failure or code
    end

    -- Sum up the run last so the counts cover every step above
    command.say(
        string.format(
            "%s %s and %s. Left %s alone.",
            dry and "Would prune" or "Pruned",
            text.count(pruned, backend == vcs.JJ and "workspace" or "worktree"),
            text.count(abandoned, "head"),
            text.count(left, "item")
        )
    )
    return failure or 0
end

type AdoptOpts = {
    ---nil when unset, called with the command before it runs
    show: ((argv: { string }) -> ())?,
}

local function run_shown(argv: { string }, opts: AdoptOpts): number
    if opts.show then
        opts.show(argv)
    end
    return dev_os.run(argv) or 1
end

local function adopt_parents(path: string): ({ string }?, Reason?)
    local argv = vcs.with(
        vcs.base(path, vcs.JJ, { quiet = true }),
        "log",
        "-r",
        ADOPT_PARENTS,
        "--no-graph",
        "-T",
        'commit_id ++ "\\n"'
    )
    local out, code, err = vcs.read(argv)
    if code ~= 0 or out == "" then
        return nil, { reason = Refusal.UNREADABLE, path = path, detail = vcs.first_line(err, out) }
    end
    local ids: { string } = {}
    for id in out:gmatch("%x+") do
        ids[#ids + 1] = id
    end
    return ids, nil
end

M.__adopt_parents = adopt_parents

local function adopt_jj(
    root: string,
    space: Workspace,
    target: string,
    opts: AdoptOpts
): RemoveResult?
    local clean, why = M.__clean(vcs.JJ, space.path, { refresh = true })
    if not clean then
        return refused(assert(why))
    end
    local parents, unread = adopt_parents(space.path)
    if parents == nil then
        return refused(assert(unread))
    end
    local forget = vcs.with(vcs.base(root, vcs.JJ), "workspace", "forget", space.name)
    local code = run_shown(forget, opts)
    if code ~= 0 then
        return refused({ reason = Refusal.COMMAND_FAILED, command = forget[1], code = code })
    end
    local add = vcs.with(vcs.base(root, vcs.JJ), "workspace", "add", "--name", space.name)
    for _, id in ipairs(parents) do
        add = vcs.with(add, "-r", id)
    end
    code = run_shown(vcs.with(add, target), opts)
    if code ~= 0 then
        return refused({
            reason = Refusal.COMMAND_FAILED,
            command = add[1],
            code = code,
            stayed = space.path,
            detail = "workspace " .. space.name .. " is forgotten",
        })
    end
    return nil
end

---Move a workspace folder of the project at `root` into the central root.
---
---A jj workspace with nothing outside a commit is forgotten and added again at
---`<root>/<repo>/<name>` on the same parent commit, as jj cannot relocate one.
---Its old folder then moves to the trash. A git worktree moves with
---`git worktree move`. Nothing moves when the folder is not one of the
---project's workspaces, is already under the central root, is the folder dev
---runs in, would land on a path that exists, or holds a jj change outside a commit.
---@param root absolute path of the project root dev runs in
---@param path the workspace folder to adopt
---@param opts what to show
---@return the removal result
function M.adopt(root: string, path: string, opts: AdoptOpts?): RemoveResult
    local options: AdoptOpts = opts or {}
    local backend = vcs.backend(root)
    if backend ~= vcs.JJ and backend ~= vcs.GIT then
        return refused({ reason = Refusal.NO_VCS, path = root })
    end
    local base = workspace_root()
    local real = fs.realpath(path)
    if real == nil or not fs.is_dir(real) or fs.is_link(path) then
        return refused({ reason = Refusal.NOT_WORKSPACE, path = path })
    end
    local real_base = fs.realpath(base)
    if real_base and under(real, real_base) then
        return refused({ reason = Refusal.ADOPTED, path = path, base = base })
    end
    if real == fs.realpath(root) then
        return refused({ reason = Refusal.RUNNING_HERE, path = path })
    end
    local space: Workspace?
    for _, found in ipairs(backend == vcs.JJ and jj_workspaces(root) or git_worktrees(root)) do
        if fs.realpath(found.path) == real then
            space = { name = found.name, path = real }
        end
    end
    if space == nil then
        return refused({ reason = Refusal.NOT_WORKSPACE, path = path })
    end
    local repo = repo_name(base, root)
    local target = fs.join(base, repo, space.name)
    if fs.exists(target) then
        return refused({ reason = Refusal.EXISTS, path = target })
    end
    local made, why = fs.mkdir(fs.dirname(target), { parents = true })
    if not made then
        return refused({ reason = Refusal.FILESYSTEM, detail = why })
    end
    if backend == vcs.GIT then
        local move = vcs.with(vcs.base(root, vcs.GIT), "worktree", "move", real, target)
        local code = run_shown(move, options)
        if code ~= 0 then
            return refused({ reason = Refusal.COMMAND_FAILED, command = move[1], code = code })
        end
        return { ok = true, message = "Moved " .. path .. " to " .. target .. ".", purged = {} }
    end
    local failed = adopt_jj(root, space, target, options)
    if failed then
        return failed
    end
    local trashed = move_to_trash(root, space.name, {
        trash = fs.join(base, TRASH_DIR, repo),
        path = real,
    })
    if trashed.ok then
        trashed.message = "Adopted " .. space.name .. " at " .. target .. ". " .. trashed.message
    else
        trashed.detail = string.format(
            "workspace %s is now at %s and its old folder stays at %s: %s",
            space.name,
            target,
            real,
            tostring(trashed.detail)
        )
    end
    return trashed
end

---Move a workspace folder of the current project into the central root.
---
---A clean jj workspace is forgotten and added again under ROOT/<repo> on the
---same parent commit, and its old folder goes to the trash. A git worktree
---moves with `git worktree move`. A folder that is not a workspace of this
---project, one already under the root, one with changes not in a commit, and
---a target that exists are refused and left in place.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return code the exit code
function M.adopt_path(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
    local path = args.path
    if type(path) ~= "string" then
        return command.usage_error(ctx, "PATH is one workspace folder, got " .. tostring(path))
    end
    local result = M.adopt(ctx.root, path, {
        show = function(argv: { string })
            command.show(ctx, argv)
        end,
    })
    if not result.ok then
        if result.code and not result.stayed then
            return result.code
        end
        return command.die(M.describe(result))
    end
    command.say(result.message)
    for _, line in ipairs(result.purged) do
        command.say(line)
    end
    return 0
end

return M
