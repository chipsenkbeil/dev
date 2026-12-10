--!strict
local os = require("@dev/os")
local forge = require("@dev/forge")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local command = require("@dev/command")
local shape = require("@dev/shape")

local REMOTE_NAMES = { "origin", "gerrit" }

export type Store = {
    ---the git command prefix that runs on the project's store
    git: { string },
    ---the git store under `.jj`, nil on a git project
    dir: string?,
    ---the remotes a tag command works on
    remotes: { string },
}

export type Reason = "no_trunk" | "detached" | "no_remote"

type ReasonSet = {
    ---the project has no master or main bookmark
    NO_TRUNK: Reason,
    ---HEAD is detached
    DETACHED: Reason,
    ---the project has no origin or gerrit remote
    NO_REMOTE: Reason,
}

---The reasons a push finds nothing to send
local Reason: ReasonSet = { NO_TRUNK = "no_trunk", DETACHED = "detached", NO_REMOTE = "no_remote" }

type Plan = {
    ---the version control tool of the project
    backend: vcs.Backend,
    ---the trunk bookmark, or the current branch on a git project
    ref: string?,
    ---the commit HEAD names on a git project
    sha: string?,
    ---the forge of the project
    forge: forge.Forge,
    ---the remotes of the project that a push may name
    named: { string },
    ---the remotes a push goes to when none is named
    remotes: { string },
}

local M = { Reason = Reason }

local words_of = shape.words

local function resolve(root: string, tags_only: boolean?): (Plan?, string?)
    local backend, err = vcs.require(root)
    if not backend then
        return nil, err
    end
    local ref: string?
    local sha: string?
    if backend == vcs.JJ then
        ref = vcs.trunk(vcs.branches(root, backend))
        if not ref and not tags_only then
            return nil, Reason.NO_TRUNK
        end
    else
        local branch, code =
            os.capture({ "git", "-C", root, "symbolic-ref", "--short", "-q", "HEAD" })
        if code ~= 0 and not tags_only then
            return nil, Reason.DETACHED
        end
        ref = text.trim(branch)
        sha = text.trim(os.capture({ "git", "-C", root, "rev-parse", "HEAD" }))
    end
    local found, forge_err, read = forge.resolve(root)
    local remotes = if found then found.remotes else (read or {})
    local named: { string } = {}
    for _, name in ipairs(REMOTE_NAMES) do
        if text.contains(remotes, name) then
            named[#named + 1] = name
        end
    end
    if #named == 0 then
        return nil, Reason.NO_REMOTE
    end
    if not found then
        return nil, forge_err
    end
    if not text.contains(named, found.remote) then
        named[#named + 1] = found.remote
    end
    return {
        backend = backend,
        ref = ref,
        sha = sha,
        forge = found,
        named = named,
        remotes = { found.remote },
    },
        nil
end

local function refusal(root: string, err: string?): string
    if err == Reason.NO_TRUNK then
        return `No master or main bookmark in {root}.`
    elseif err == Reason.DETACHED then
        return `HEAD is detached in {root}. A push needs a branch.`
    elseif err == Reason.NO_REMOTE then
        return "No origin or gerrit remote."
    end
    return command.vcs_sentence(err or "", root)
end

local function argv_for(root: string, plan: Plan, remote: string): { string }
    if plan.backend == vcs.JJ then
        return vcs.with(
            vcs.base(root, plan.backend, { quiet = true }),
            "git",
            "push",
            "--remote",
            remote,
            "-b",
            plan.ref or ""
        )
    end
    return vcs.git_push(remote, { `{plan.sha}:refs/heads/{plan.ref}` })
end

local function store_dir(root: string, plan: Plan): string?
    if plan.backend ~= vcs.JJ then
        return nil
    end
    local dir = os.capture(vcs.with(vcs.base(root, plan.backend), "git", "root"))
    return text.trim(dir)
end

---Find the commit a tag points at in the output of `git ls-remote REF REF^{}`.
---@param out the `git ls-remote` output
---@param ref the full tag ref, such as `refs/tags/v1`
---@return the peeled commit or the ref's own object, nil when the remote lacks the ref
function M.peeled(out: string, ref: string): string?
    local found: string?
    for line in out:gmatch("[^\n]+") do
        local sha, name = line:match("^(%x+)%s+(%S+)$")
        if name == ref then
            found = sha
        elseif name == ref .. "^{}" then
            return sha
        end
    end
    return found
end

local function check_tags(
    git: { string },
    tags: { string },
    remotes: { string }
): { [string]: { string } }
    local shas: { [string]: string } = {}
    for _, tag in ipairs(tags) do
        local sha, code = os.capture(
            vcs.with(git, "rev-parse", "-q", "--verify", "refs/tags/" .. tag .. "^{commit}"),
            { stderr = "null" }
        )
        if code ~= 0 then
            command.die("There is no local tag " .. tag .. ". No tag was pushed.")
        end
        shas[tag] = text.trim(sha)
    end
    local todo: { [string]: { string } } = {}
    for _, remote in ipairs(remotes) do
        todo[remote] = {}
        for _, tag in ipairs(tags) do
            local ref = "refs/tags/" .. tag
            local out, code, err = vcs.read(vcs.with(git, "ls-remote", remote, ref, ref .. "^{}"))
            if code ~= 0 then
                local detail = if err ~= "" then err else out
                command.die(`The tags of {remote} cannot be read. No tag was pushed.\n{detail}`)
            end
            local held = M.peeled(out, ref)
            if held and held ~= shas[tag] then
                command.die(
                    "The remote "
                        .. remote
                        .. " holds tag "
                        .. tag
                        .. " at "
                        .. held
                        .. ", not "
                        .. tostring(shas[tag])
                        .. ". Dev refuses to overwrite it and no tag was pushed."
                )
            end
            if not held then
                todo[remote][#todo[remote] + 1] = tag
            end
        end
    end
    return todo
end

local function push_tags(
    ctx: command.Ctx,
    plan: Plan,
    tags: { string },
    remotes: { string }
): number
    local dir = store_dir(ctx.root, plan)
    local git = dir and { "git", "--git-dir=" .. dir } or { "git", "-C", ctx.root }
    local todo = check_tags(git, tags, remotes)
    local status = 0
    for _, remote in ipairs(remotes) do
        for _, tag in ipairs(tags) do
            if not text.contains(todo[remote], tag) then
                command.say("Tag " .. tag .. " is already on " .. remote .. ".")
            end
        end
        if #todo[remote] > 0 then
            local refspecs = {}
            for _, tag in ipairs(todo[remote]) do
                refspecs[#refspecs + 1] = `refs/tags/{tag}:refs/tags/{tag}`
            end
            local argv = vcs.git_push(remote, refspecs, { git_dir = dir })
            command.show(ctx, argv)
            local out, code = os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
            local shown = table.concat(todo[remote], " ")
            if code == 0 then
                command.say("Pushed tags " .. shown .. " to " .. remote .. ".")
            else
                command.say("The push of tags " .. shown .. " to " .. remote .. " failed.")
                status = 1
            end
            out = out:gsub("\n+$", "")
            if out ~= "" then
                os.stdout:write("    ", (out:gsub("\n", "\n    ")), "\n")
            end
        end
    end
    return status
end

---Find the git command and the remotes a tag command works on.
---@param root absolute path of the project root
---@return the store, nil when there is none
---@return why there is no store, nil when there is one
function M.store(root: string): (Store?, string?)
    local plan, err = resolve(root, true)
    if not plan then
        return nil, refusal(root, err)
    end
    local dir = store_dir(root, plan)
    local git = dir and { "git", `--git-dir={dir}` } or { "git", "-C", root }
    return { git = git, dir = dir, remotes = plan.named }, nil
end

---The command lines `dev help push` shows.
---@param root absolute path of the project root
---@return lines one command per line, or a single message line
function M.commands(root: string): { string }
    local plan, err = resolve(root)
    if not plan then
        return { refusal(root, err) }
    end
    local lines = {}
    for _, remote in ipairs(plan.remotes) do
        lines[#lines + 1] = table.concat(argv_for(root, plan, remote), " ")
    end
    return lines
end

---Push the trunk to the remote of record, or to the remotes named.
---
---With `--tag NAME` it pushes only those tags, never overwriting one.
---
---It prints the forge, the remote and why, then one line per remote with the
---command's output indented under it.
---@param opts the flags
---@param args the remote names to push to, a list of names, empty for the remote of record
---@param ctx the command's context
---@return code 0, or 1 when a push fails
function M.run(opts: { [string]: unknown }, args: unknown, ctx: command.Ctx): number
    local tags: { string } = {}
    local names = words_of(args)
    for _, tag in ipairs(words_of(opts.tag)) do
        if not text.contains(tags, tag) then
            tags[#tags + 1] = tag
        end
    end
    local resolved, err = resolve(ctx.root, #tags > 0)
    local plan = if resolved then resolved else command.die(refusal(ctx.root, err))
    local remotes: { string } = plan.remotes
    if #names > 0 then
        remotes = {}
        for _, name in ipairs(names) do
            if not text.contains(plan.named, name) then
                command.usage_error(
                    ctx,
                    "no remote "
                        .. name
                        .. " to push to, the project has: "
                        .. table.concat(plan.named, " ")
                        .. " "
                )
            end
            remotes[#remotes + 1] = name
        end
    end
    os.stdout:write(
        "forge ",
        plan.forge.kind,
        ", remote of record ",
        plan.forge.remote,
        " (",
        plan.forge.why,
        ")\n"
    )
    if #tags > 0 then
        return push_tags(ctx, plan, tags, remotes)
    end
    local status = 0
    for _, remote in ipairs(remotes) do
        local argv = argv_for(ctx.root, plan, remote)
        command.show(ctx, argv)
        local out, code = os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
        if code == 0 then
            command.say("Pushed " .. tostring(plan.ref) .. " to " .. remote .. ".")
        else
            command.say("The push of " .. tostring(plan.ref) .. " to " .. remote .. " failed.")
            status = 1
        end
        out = out:gsub("\n+$", "")
        if out ~= "" then
            os.stdout:write("    ", (out:gsub("\n", "\n    ")), "\n")
        end
    end
    return status
end

return M
