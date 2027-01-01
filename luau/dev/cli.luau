--!strict
local activity = require("@dev/board/activity")
local command = require("@dev/command")
local config = require("@dev/config")
local os = require("@dev/os")
local fetch = require("@dev/fetch")
local fs = require("@dev/fs")
local help = require("@dev/help")
local host = require("@dev/host")
local log = require("@dev/log")
local lintset = require("@dev/lintset")
local luautypes = require("@dev/luautypes")
local project = require("@dev/project")
local registry = require("@dev/registry")
local remote = require("@dev/remote")
local root = require("@dev/root")
local shape = require("@dev/shape")
local spec = require("@dev/spec")
local stack = require("@dev/stack")
local vcs = require("@dev/vcs")
local version = require("@dev/version")
local ws = require("@dev/cmd/ws")

local stderr = os.stderr
local ROOT_REFUSAL =
    "As root, dev runs only `dev project tools install` and `dev project tools check`."

---The global flags and the words after them, as the core reads them from the command line.
export type Globals = {
    ---number of words after the first `--`, 0 when none was typed
    after: number,
    ---name `--agent` gives, nil when it was not given
    agent: string?,
    ---the command words and their arguments, without the first `--` and the verbosity words
    args: { string },
    ---whether `--local` and `--remote` were both given
    conflict: boolean,
    ---whether a `--` was typed, even with nothing after it
    dashed: boolean,
    ---whether `--detach` was given
    detach: boolean,
    ---whether `DEV_REMOTE` says 0, no or false
    env_local: boolean,
    ---the `--job-timeout` value, empty when the flag had none, nil when it was not given
    job_timeout: string?,
    ---verbosity, from 0 to the highest the log allows
    level: number,
    ---whether `--local` was given
    local_flag: boolean,
    ---whether `--priority` was given
    priority: boolean,
    ---whether `-q` or `--quiet` was given, which `-qq` and `--silent` imply
    quiet: boolean,
    ---whether `--remote` or `DEV_REMOTE` asks for a remote run, and `--local` does not
    remote: boolean,
    ---whether `-qq`, a second `-q` or `--silent` was given
    silent: boolean,
    ---verbosity words taken from after the first command word, with where each one stood
    stripped: { { at: number, word: string } },
}

type AgentLocalOpts = {
    ---the project root
    project_root: string,
    ---the command words
    words: { string },
    ---whether the command declares `remote: false`
    never_remote: boolean,
    ---whether the command is a global script
    is_global: boolean,
    ---the command word as typed when it carries a source prefix
    prefixed_name: string?,
}

local M = {}

local function default_is_remote(project_root: string): boolean
    local setting = config.prefer_user(project_root, "remote.default")
    if setting ~= nil and setting ~= "remote" and setting ~= "local" then
        command.die(
            'The `remote.default` setting must be "remote" or "local", not '
                .. tostring(setting)
                .. "."
        )
    end
    return setting ~= "local"
end

local function require_min_version(project_root: string)
    local wanted = config.get(project_root, "dev.min_version")
    if wanted == nil then
        return
    end
    local malformed = "The `dev.min_version` setting must be MAJOR.MINOR.PATCH, not "
    if type(wanted) ~= "string" then
        command.die(malformed .. tostring(wanted) .. ".")
        return
    end
    local current = version.current()
    local order, _, bad = version.compare(current, wanted)
    if order == nil then
        command.die(malformed .. tostring(bad) .. ".")
        return
    end
    if order < 0 then
        command.die(
            `This project needs dev {wanted} or newer, and this dev is {current}. Run dev upgrade.`
        )
    end
end

---Built-in command names that act on dev itself and read no project command.
local ACTS_ON_DEV: { [string]: boolean } = { self = true, doctor = true, help = true }

local function acts_on_dev(row: registry.Row?, name: string): boolean
    return row ~= nil and row.kind == registry.Kind.BUILTIN and ACTS_ON_DEV[name] == true
end

local function remote_default(
    project_root: string,
    words: { string },
    never_remote: boolean
): boolean
    if os.getuid() == 0 or never_remote then
        return false
    end
    return default_is_remote(project_root) and remote.has_default_job(project_root, words)
end

local function fetches(parsed: Globals, project_root: string): boolean
    if parsed.remote then
        return true
    end
    return not (parsed.local_flag or parsed.env_local or os.getuid() == 0)
        and default_is_remote(project_root)
end

local function refuse_agent_local(opts: AgentLocalOpts)
    if (os.getenv("DEV_AGENT") or "") == "" then
        return
    end
    if remote.refuses_agent_local(opts.project_root, opts.words, opts.never_remote) then
        local name = table.concat(opts.words, " ")
        local advice = "Use `dev --remote " .. name .. "` instead, which runs it on ci."
        if opts.is_global then
            advice = "`" .. name .. "` is your global script and runs only here."
        elseif opts.prefixed_name then
            name = opts.prefixed_name
            advice = "`" .. name .. "` runs only here."
        end
        command.error(`dev {name}: DEV_AGENT is set. {advice}`)
        os.exit(2)
    end
end

local function repo_guarded(project_root: string): { [string]: boolean }
    local names = config.get(project_root, "agent.primary_guarded")
    local listed: { [string]: boolean } = {}
    if names == nil then
        return listed
    end
    local malformed = "The `agent.primary_guarded` setting in "
        .. project_root
        .. "/.dev/config.toml must be a list of command names."
    if type(names) ~= "table" then
        return command.die(malformed)
    end
    for _, name in ipairs(shape.items(names)) do
        if type(name) ~= "string" then
            return command.die(malformed)
        end
        listed[name] = true
    end
    return listed
end

local function requires_word(requires: { string }, wanted: string): boolean
    for _, word in ipairs(requires) do
        if word == wanted then
            return true
        end
    end
    return false
end

local function refuse_agent_primary(
    project_root: string,
    words: { string },
    requires: { string },
    patched: boolean
)
    local agent = os.getenv("DEV_AGENT") or ""
    if agent == "" then
        return
    end
    local role = agent:match("^[^/]*/([^/]*)")
    local name = table.concat(words, " ")
    local guarded: boolean? = nil
    local who = ""
    if role == "lead" then
        guarded = requires_word(requires, "lead")
        who = "lead role"
    elseif role and command.WORKSPACE_ROLES[role] then
        guarded = patched or requires_word(requires, "workspace")
        who = "workspace role " .. role
    end
    local listed = repo_guarded(project_root)
    if not (guarded or listed[words[1]] or listed[name]) then
        return
    end
    local backend = vcs.backend(project_root)
    if not backend then
        return
    end
    local here = fs.realpath(project_root)
    local main = fs.realpath(vcs.main_root(project_root, backend))
    if not (here and here == main) then
        return
    end
    local reason
    if guarded then
        reason = "DEV_AGENT is the " .. who .. ", which never runs it in the primary checkout."
    else
        reason = "the repo's `agent.primary_guarded` lists it, and DEV_AGENT never runs "
            .. "it in the primary checkout."
    end
    local card = agent:match("^[^/]*/[^/]*/([^/]+)")
    local folder = card and ws.path(project_root, card) or "WS"
    command.error(`dev {name}: {reason} Use \`dev -C {folder} {name}\` from your own workspace.`)
    os.exit(2)
end

local function root_gate(args: { string })
    if os.getuid() ~= 0 then
        return
    end
    if not root.allowed(args) then
        command.error(ROOT_REFUSAL)
        os.exit(2)
    end
    if os.name() ~= "Linux" then
        command.error("As root, dev runs only on Linux.")
        os.exit(2)
    end
end

local function exec_or_exit(argv: { string })
    os.defaults.show = false
    local _, message = os.exec(argv)
    command.error(`The command \`{argv[1]}\` could not run: {message}.`)
    os.exit(os.EXEC_FAILED)
end

local function tail(list: { string }, from: number): { string }
    local out: { string } = {}
    for i = from, #list do
        out[#out + 1] = list[i]
    end
    return out
end

local function is_help(word: string): boolean
    return word == "-h" or word == "--help"
end

local function help_flag(rest: { string }, after: number): string?
    for i = 1, #rest - after do
        if is_help(rest[i]) then
            return rest[i]
        end
    end
    return nil
end

local function parent_usage_error(reg: registry.Registry, words: { string }, message: string): never
    command.error(`dev {table.concat(words, " ")}: {message}\n`)
    help.parent(reg, words, { stderr = true })
    return os.exit(2)
end

---The words after the command words as the command's parser reads them, with `--` back in place
---when words follow it.
local function with_dashes(rest: { string }, after: number): { string }
    if after == 0 then
        return rest
    end
    local out: { string } = {}
    local split = #rest - after
    for i = 1, split do
        out[#out + 1] = rest[i]
    end
    out[#out + 1] = "--"
    for i = split + 1, #rest do
        out[#out + 1] = rest[i]
    end
    return out
end

local UNSAFE_WORD = "[^%w_%-%./:=@%%%+,]"

---Run-placement flags mapped to whether each takes a value word
local PLACEMENT_FLAGS: { [string]: boolean } = {
    ["--local"] = false,
    ["--remote"] = false,
    ["--detach"] = false,
    ["--priority"] = false,
    ["--job-timeout"] = true,
    ["-C"] = true,
    ["--agent"] = true,
    ["--agent-key"] = true,
}

---Refuse a run-placement flag written after the command word, before a remote run is queued.
---
---Only the words before `--` count, and a flag the command declares itself stays its own.
---@param ctx the command's context, whose `words` build the corrected line
---@param resolved_spec the spec of the resolved command
---@param rest the words after the command words
---@param after how many of them follow `--`
local function refuse_misplaced_global(
    ctx: command.Ctx,
    resolved_spec: command.Spec?,
    rest: { string },
    after: number
)
    -- Note each flag the command declares itself and whether it takes a value
    local owned: { [string]: boolean } = {}
    for _, flag in ipairs(resolved_spec and resolved_spec.flags or {}) do
        local takes_value = flag.kind ~= "boolean"
        owned["--" .. flag.name] = takes_value
        if flag.short then
            owned["-" .. flag.short] = takes_value
        end
    end

    -- Collect each misplaced flag with the value it takes
    local split = #rest - after
    local moved: { string } = {}
    local skipped: { [number]: boolean } = {}
    local i = 1
    while i <= split do
        local word = rest[i]
        local takes = PLACEMENT_FLAGS[word]
        if owned[word] ~= nil then
            i += owned[word] and 1 or 0
        elseif takes ~= nil then
            moved[#moved + 1] = word
            skipped[i] = true
            local value = rest[i + 1]
            if takes and i < split and not (word == "--job-timeout" and value:find("^%-")) then
                moved[#moved + 1] = value
                skipped[i + 1] = true
                i += 1
            end
        end
        i += 1
    end
    if #moved == 0 then
        return
    end

    -- Build the line with the flags moved before the command word
    local kept: { string } = {}
    for index, word in ipairs(rest) do
        if not skipped[index] then
            kept[#kept + 1] = word
        end
    end
    local line: { string } = { "dev" }
    for _, group in ipairs({ moved, ctx.words, with_dashes(kept, after) }) do
        for _, word in ipairs(group) do
            line[#line + 1] = if word == "" or word:find(UNSAFE_WORD) then os.quote(word) else word
        end
    end
    local fixed = table.concat(line, " ")
    command.usage_error(
        ctx,
        `The flag \`{moved[1]}\` goes before the command word. Run \`{fixed}\` instead.`
    )
end

---Find a flag the command declares with `remote = false` among the words before `--`.
---@param resolved_spec the spec of the resolved command
---@param rest the words after the command words
---@param after how many of them follow `--`
---@return name the long name of the first such flag given, nil when none is
local function local_only_flag(
    resolved_spec: command.Spec?,
    rest: { string },
    after: number
): string?
    -- Map each spelling of a local-only flag to its long name
    local spelled: { [string]: string } = {}
    for _, flag in ipairs(resolved_spec and resolved_spec.flags or {}) do
        if flag.remote == false then
            spelled["--" .. flag.name] = flag.name
            if flag.short then
                spelled["-" .. flag.short] = flag.name
            end
        end
    end
    if next(spelled) == nil then
        return nil
    end

    -- Match each word before the double dash, with its `=VALUE` cut off
    for i = 1, #rest - after do
        local word = rest[i]
        local long = word:match("^(%-%-[^=]+)=")
        local found = spelled[word] or (long and spelled[long])
        if found then
            return found
        end
    end
    return nil
end

---Give the stripped verbosity words back to a command that opted out of the globals or declares
---its own `-v`, `-q` or `--quiet`, and return the level that is left.
---@param resolved_spec the spec of the resolved command
---@param parsed the global flags, whose `args` get the words back
---@return level the verbosity after the retake
---@return back the positions of the retaken words, nil when none came back
local function retake_verbosity(
    resolved_spec: command.Spec?,
    parsed: Globals
): (number, { [number]: boolean }?)
    local level = log.verbosity()
    if not resolved_spec or #parsed.stripped == 0 then
        return level, nil
    end
    local owned: { [string]: boolean } = {}
    for _, flag in ipairs(resolved_spec.flags or {}) do
        owned["--" .. flag.name] = true
        if flag.short then
            owned["-" .. flag.short] = true
        end
    end
    local entries: { { at: number, word: string } } = {}
    local indexes: { number } = {}
    for index, entry in ipairs(parsed.stripped) do
        local own = owned[entry.word]
            or (entry.word:find("^%-v+$") ~= nil and owned["-v"])
            or (entry.word:find("^%-q+$") ~= nil and owned["-q"])
        if resolved_spec.globals == false or own then
            entries[#entries + 1] = entry
            indexes[#indexes + 1] = index
        end
    end
    if #indexes == 0 then
        return level, nil
    end
    level = log.retake(indexes)
    local back: { [number]: boolean } = {}
    for i = #entries, 1, -1 do
        table.insert(parsed.args, entries[i].at, entries[i].word)
        back[entries[i].at] = true
    end
    return level, back
end

---The words after the command path once the retaken words are back in `args`.
---
---A retaken word may sit inside the path (`dev board -q land`), so the path is the first
---`path_length` words that were not retaken, and every other word is a command word.
---@param args the words with the retaken ones put back
---@param back the positions of the retaken words
---@param path_length how many words name the command
---@return rest the words after the command path
local function words_after_path(
    args: { string },
    back: { [number]: boolean }?,
    path_length: number
): { string }
    local rest: { string } = {}
    local seen = 0
    for index, word in ipairs(args) do
        if seen < path_length and not (back and back[index]) then
            seen = seen + 1
        else
            rest[#rest + 1] = word
        end
    end
    return rest
end

local function prepare(ctx: command.Ctx)
    os.defaults.env.DEV_ROOT = ctx.root
    if ctx.verbose >= 1 then
        os.defaults.env.VERBOSE = tostring(ctx.verbose)
    else
        os.defaults.unset = { "VERBOSE" }
    end
end

local function flag_environment(flag_spec: command.Spec, opts: { [string]: unknown })
    local unset = os.defaults.unset or {}
    for _, flag in ipairs(flag_spec.flags or {}) do
        local value = opts[(flag.name:gsub("-", "_"))]
        local text: string?
        if type(value) == "table" then
            local items: { string } = {}
            for _, item in ipairs(shape.items(value)) do
                items[#items + 1] = tostring(item)
            end
            text = table.concat(items, "\n")
        elseif value == true then
            text = "1"
        elseif value ~= nil and value ~= false then
            text = tostring(value)
        end
        local key = "DEV_FLAG_" .. flag.name:upper():gsub("-", "_")
        if text == nil then
            unset[#unset + 1] = key
        else
            os.defaults.env[key] = text
        end
    end
    os.defaults.unset = unset
end

---Return the spec a `.sh` command's words are checked against, open to any words when the
---script declares no `# arg:` line.
local function open_words_spec(base_spec: command.Spec): command.Spec
    if base_spec.args and #base_spec.args > 0 then
        return base_spec
    end
    local open = table.clone(base_spec)
    open.args = { { name = "words", list = true } }
    return open
end

local function positional_words(
    words_spec: command.Spec,
    args: { [string]: unknown },
    passthrough: { string }?
): { string }
    local words: { string } = {}
    for _, arg in ipairs(words_spec.args or {}) do
        local value = args[arg.name]
        if type(value) == "table" then
            for _, word in ipairs(shape.items(value)) do
                words[#words + 1] = tostring(word)
            end
        elseif value ~= nil then
            words[#words + 1] = tostring(value)
        end
    end
    for _, word in ipairs(passthrough or {}) do
        words[#words + 1] = word
    end
    return words
end

local function folder_key(folder: string): string
    local slashed = folder:gsub("\\", "/")
    local trimmed = slashed:gsub("/+$", "")
    return trimmed:lower()
end

---Find the first bash.exe in the PATH folders that lie outside the Windows folder.
---
---The Windows folder holds the WSL launcher, which maps paths and the working folder its own way.
---Each folder is resolved first, so a link or a relative entry into the Windows folder is barred
---too, and an entry that does not resolve is skipped. Without a resolvable SystemRoot it gives
---back nil and the reason.
---@return bash the absolute path of the bash.exe, or nil when none qualifies
---@return reason why SystemRoot is unusable, or nil, which with a nil bash means none was found
local function windows_bash(): (string?, string?)
    -- Resolve the Windows folder, which has to exist to tell the launcher apart
    local windows = os.getenv("SystemRoot")
    local real_windows = if windows and windows ~= "" then fs.realpath(windows) else nil
    if not real_windows then
        return nil,
            "SystemRoot is empty or names no folder, so the Windows folder cannot be told apart."
    end

    -- Split PATH the way the real OS does
    local barred = folder_key(real_windows)
    local separator = if os.name() == host.Kernel.WINDOWS then ";" else ":"

    -- Take the first resolvable folder outside the Windows folder that holds a bash.exe
    for entry in (os.getenv("PATH") or ""):gmatch(`[^{separator}]+`) do
        local folder = fs.realpath((entry:gsub('"', "")))
        if folder then
            local key = folder_key(folder)
            local inside = key == barred or key:sub(1, #barred + 1) == barred .. "/"
            local candidate = `{folder}/bash.exe`
            if not inside and fs.is_file(candidate) then
                return candidate, nil
            end
        end
    end
    return nil, nil
end

local function shell_argv(row: registry.Row, script: string): { string }
    if row.lang == registry.Lang.PS1 then
        if host.kernel() ~= host.Kernel.WINDOWS then
            command.die("A .ps1 command runs only on Windows.")
        end
        local pwsh = os.which("pwsh")
        if not pwsh then
            return command.die("A .ps1 command needs pwsh on PATH, and none was found.")
        end
        return { pwsh, "-File", script }
    elseif host.kernel() == host.Kernel.WINDOWS then
        local bash, reason = windows_bash()
        if reason then
            return command.die(`A .sh command on Windows needs Git Bash, and {reason}`)
        elseif not bash then
            return command.die(
                "A .sh command on Windows needs Git Bash, and no bash.exe on PATH sits outside "
                    .. "the Windows folder. The WSL launcher does not count."
            )
        end
        return if log.xtrace() then { bash, "-x", script } else { bash, script }
    elseif log.xtrace() then
        return { "bash", "-x", script }
    end
    return { script }
end

local function run_shell(
    row: registry.Row,
    script: string,
    shell_spec: command.Spec,
    ctx: command.Ctx
)
    local checked = open_words_spec(shell_spec)
    local opts, args, passthrough = spec.parse(checked, ctx.argv)
    ctx.usage = ctx.usage or command.usage_line(ctx.name, shell_spec)
    if not opts then
        command.usage_error(ctx, tostring(args))
        return
    end
    prepare(ctx)
    flag_environment(shell_spec, opts)
    local words = positional_words(checked, args, passthrough)
    local relative = registry.relative({ source = row.source, script = script }, ctx.root)
    local argv = shell_argv(row, script)
    if ctx.verbose >= 1 then
        stderr:write("+ ", relative, #words > 0 and " " or "", table.concat(words, " "), "\n")
    end
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    exec_or_exit(argv)
end

type Checks = { lintset.Check<any> }

type RevRun = {
    ---the revision the words name
    rev: string,
    ---the change the revision makes
    change: vcs.Change,
}

---Pick the checks that the words typed after the command select.
---
---A run with paths keeps the files checks alone, and the paths it names go back with them. A run
---with a revision keeps the files and change checks, and the files the revision leaves go back in
---place of paths.
---@param table_spec the spec that holds the check table and the `only` and `skip` flags
---@param all the check table
---@param rest the words after the command words
---@param after how many of them follow `--`
---@param root the project root, which the paths start from
---@return the picked checks, nil when the words do not parse, name no check or refuse the paths
---@return the paths the words name, as typed, or the files the revision leaves
---@return the revision the words name with the change it makes, nil for a run with none
local function pick_checks(
    table_spec: command.Spec,
    all: Checks,
    rest: { string },
    after: number,
    root: string
): (Checks?, { string }, RevRun?)
    -- Drop the KEY=value words as the command does before it parses its words
    local words = with_dashes(rest, after)
    if not table_spec.positional then
        words = command.split_vars(words)
    end
    local opts, args = spec.parse(table_spec, words)
    if not opts then
        return nil, {}, nil
    end
    local only = shape.words(opts.only)
    local picked = lintset.select_checks(all, only, shape.words(opts.skip))
    local paths = shape.words(shape.field(args, "paths"))
    local rev = shape.text(opts.rev)
    if rev and picked then
        -- Keep the files and change checks of a revision, and leave a refusal to the command
        local change = if #paths == 0 then vcs.change_at(root, rev) else nil
        local narrowed = if change then lintset.narrow_rev(picked, only) else nil
        if not (change and narrowed) then
            return nil, paths, nil
        end
        return narrowed.kept, vcs.present(change), { rev = rev, change = change }
    end
    if not picked or #paths == 0 then
        return picked, paths, nil
    end

    -- Keep the files checks of a run that names paths, and leave a refusal to the command
    local resolved = lintset.resolve_paths(root, paths)
    local narrowed = if resolved then lintset.narrow(picked, only) else nil
    if not narrowed then
        return nil, paths, nil
    end
    return narrowed.kept, paths, nil
end

---Build the `--only` words that pick exactly the checks of a list, then the paths of the run.
---
---A run with a revision names it in place of the paths, for the checks that stay with the caller.
local function only_argv(list: Checks, paths: { string }, rev: string?): { string }
    local argv: { string } = {}
    for _, check in ipairs(list) do
        argv[#argv + 1] = "--only"
        argv[#argv + 1] = check.word
    end
    if rev then
        argv[#argv + 1] = "--rev"
        argv[#argv + 1] = rev
        return argv
    end
    for _, path in ipairs(paths) do
        argv[#argv + 1] = path
    end
    return argv
end

local function words_of(list: Checks): string
    local words: { string } = {}
    for _, check in ipairs(list) do
        words[#words + 1] = check.word
    end
    return if #words > 0 then table.concat(words, ", ") else "none"
end

type JobState = "none" | "blocked" | "refused" | "ran"

---The shape of the table of ci job states.
type JobStates = {
    ---no job was due
    NONE: JobState,
    ---a check here failed before the job
    BLOCKED: JobState,
    ---ci started no run
    REFUSED: JobState,
    ---the job ran
    RAN: JobState,
}

---The states of the ci job a run ends in, by name.
local Job: JobStates = {
    NONE = "none",
    BLOCKED = "blocked",
    REFUSED = "refused",
    RAN = "ran",
}

type JobEnd = {
    ---what became of the ci job
    state: JobState,
    ---the id of the ci run, nil when ci lists none
    run: string?,
}

---Say which checks ran here, which ran on ci and which the run left out.
---@param plan where each check of the run went
---@param job what became of the ci job
---@return the one line that ends the run
local function summary_line(plan: lintset.Placement<any>, job: JobEnd): string
    local listed = words_of(plan.ci)
    local on_ci = `Ran on ci: {listed}.`
    if job.state == Job.BLOCKED then
        on_ci = `Ran on ci: none, since a check here failed. Left to ci: {listed}.`
    elseif job.state == Job.REFUSED then
        on_ci = `Ran on ci: none, since no ci run started. Left to ci: {listed}.`
    elseif job.state == Job.RAN and job.run then
        on_ci = `Ran on ci (run {job.run}): {listed}.`
    end
    return `Ran here: {words_of(plan.here)}. {on_ci} Left out: {words_of(plan.left)}.`
end

---Run a command in this process on the checks of a list alone, over the paths of the run.
local function run_checks_here(
    ctx: command.Ctx,
    script: string,
    table_spec: command.Spec,
    list: Checks,
    paths: { string },
    rev: string?
): number
    local argv = only_argv(list, paths, rev)
    local here_ctx = table.clone(ctx)
    here_ctx.argv = argv
    here_ctx.args = argv
    here_ctx.passthrough = {}
    here_ctx.after = 0
    here_ctx.dashed = false
    prepare(ctx)
    os.defaults.show = ctx.verbose >= 1
    return command.run(script, here_ctx, table_spec)
end

type SplitRun = {
    ---the command's context
    ctx: command.Ctx,
    ---the command's script
    script: string,
    ---the command's spec
    table_spec: command.Spec,
    ---where each check of the run goes
    plan: lintset.Placement<any>,
    ---the paths the run names, as typed, or the files its revision leaves
    paths: { string },
    ---the revision the run names and the change it makes, nil for a run with none
    rev: RevRun?,
    ---the arguments for the job when every check goes to it
    args: { string },
    ---how to start the job
    flags: remote.Flags,
}

---Run the checks that stay with the caller here, then the job for the rest.
---
---A failed check here ends the run with its code and starts no job.
---@param split the run
---@return code the exit code
local function run_split(split: SplitRun): number
    -- Say why a check went to ci or was left out
    local plan = split.plan
    local at = split.rev
    for _, line in ipairs(plan.notes) do
        command.note(line)
    end

    -- Refuse a job for a revision whose files differ from the tree ci would read
    if at and #plan.ci > 0 then
        local drift = vcs.drift(split.ctx.root, at.change)
        if #drift > 0 then
            return command.usage_error(
                split.ctx,
                `The file {drift[1]} differs between {at.rev} and the working tree, and ci reads `
                    .. `the tree. Run from a workspace at {at.rev}.`
            )
        end
    end

    -- Run the checks that stay with the caller first
    local code = 0
    if #plan.here > 0 then
        code = run_checks_here(
            split.ctx,
            split.script,
            split.table_spec,
            plan.here,
            split.paths,
            at and at.rev
        )
    end
    if code ~= 0 or #plan.ci == 0 then
        local state = if #plan.ci > 0 then Job.BLOCKED else Job.NONE
        command.note(summary_line(plan, { state = state }))
        return code
    end

    -- Start no job for a revision that leaves no file, which a job would take for the whole tree
    if at and #split.paths == 0 then
        command.note("The revision leaves no file for ci.")
        command.note(summary_line(plan, { state = Job.NONE }))
        return 0
    end

    -- Start the job with only the checks that did not run here
    local job_ctx = split.ctx
    local args = split.args
    if #plan.here > 0 or #plan.notes > 0 or at then
        args = only_argv(plan.ci, split.paths)
        job_ctx = table.clone(split.ctx)
        job_ctx.args = args
        job_ctx.dashed = false
    end
    local job_code, run = remote.run_found(job_ctx, split.ctx.words, args, split.flags)
    local state = if job_code == 0 or run then Job.RAN else Job.REFUSED
    command.note(summary_line(plan, { state = state, run = run }))
    return job_code
end

---What a run of the hook check reads and leaves behind.
type HookState = {
    ---the options the run parsed
    opts: command.Opts,
    ---the arguments the run parsed
    args: command.Args,
    ---the context of the run
    ctx: command.Ctx,
    ---the exit code of the project lint, 0 until it runs
    code: number,
}

type HookRun = (opts: command.Opts, args: command.Args, ctx: command.Ctx) -> number?

---Make the flags dev reads in a lint with no table, which a lint that declares one keeps.
local function owned_flags(): { command.Flag }
    return {
        { name = "only", kind = "string", list = true, help = "run only this check" },
        { name = "skip", kind = "string", list = true, help = "leave this check out" },
        {
            name = "list",
            kind = "boolean",
            remote = false,
            help = "print the selected checks and run none",
        },
        {
            name = "explain",
            kind = "string",
            remote = false,
            help = "print what one check is and run none",
        },
        { name = "rev", kind = "string", help = "lint this revision" },
    }
end

---Tell a lint that has no check table and declares none of the flags dev owns.
local function is_unconverted(words: { string }, base: command.Spec): boolean
    if #words ~= 1 or words[1] ~= "lint" or base.checks ~= nil then
        return false
    end
    for _, owned in ipairs(owned_flags()) do
        for _, flag in ipairs(base.flags or {}) do
            if flag.name == owned.name then
                return false
            end
        end
    end
    return true
end

---Run the words a lint takes when its table is the one hook check.
---
---Every word after `--` reaches the project lint, and a selection without the hook check, and a
---path or revision, run it never.
---@param checks the table of the lint
---@param inner the run function of the project lint
---@return the exit code of the lint, 2 for words that select nothing
local function run_hook(
    checks: { lintset.Check<HookState> },
    inner: HookRun,
    opts: command.Opts,
    args: command.Args,
    ctx: command.Ctx
): number
    -- Describe the check or category that `--explain` names and run nothing
    local explain = shape.text(opts.explain)
    if explain then
        local lines, reason = lintset.explain_lines(checks, explain)
        if not lines then
            return command.usage_error(ctx, reason or "The word names nothing.")
        end
        for _, line in ipairs(lines) do
            command.say(line)
        end
        return 0
    end

    -- Pick the checks the words select, or refuse the words
    local only = shape.words(opts.only)
    local selected, why = lintset.select_checks(checks, only, shape.words(opts.skip))
    if not selected then
        return command.usage_error(ctx, why or "The selection is empty.")
    end
    local picked: { lintset.Check<HookState> } = selected

    -- Leave the tree and change checks out of a run that names a path or a revision
    local paths = shape.words(shape.field(args, "paths"))
    local rev = shape.text(opts.rev)
    if #paths > 0 or rev then
        local resolved, missing = lintset.resolve_paths(ctx.root, paths)
        if not resolved then
            return command.usage_error(ctx, missing or "A path is no file or folder.")
        end
        local narrowed, refusal = lintset.narrow(picked, only)
        if not narrowed then
            local left: { lintset.Check<HookState> } = {}
            local named = false
            for _, check in ipairs(picked) do
                if lintset.judges_of(check) ~= lintset.Judges.FILES then
                    left[#left + 1] = check
                    named = named or table.find(only, check.word) ~= nil
                end
            end
            local text = refusal or "The selection leaves no check to run."
            if not named then
                local cause = if rev then "A revision" else "A path"
                local words = lintset.words_of(left)
                text = `{cause} leaves out the tree and change checks: {words}. {text}`
            end
            return command.usage_error(ctx, text)
        end
        picked = narrowed.kept
        if #narrowed.left > 0 then
            command.note(
                `A path leaves out the tree and change checks: {lintset.words_of(narrowed.left)}.`
            )
        end
    end

    -- Print the picked checks in place of a run
    if opts.list == true then
        for _, line in ipairs(lintset.list_lines(picked)) do
            command.say(line)
        end
        return 0
    end

    -- Run each picked check in order
    local state: HookState = { opts = opts, args = args, ctx = ctx, code = 0 }
    for _, check in ipairs(picked) do
        check.run(state)
        if state.code ~= 0 then
            break
        end
    end
    return state.code
end

---Give a lint that declares no checks a table of one heavy check, the lint itself.
---
---The spec keeps its own flags and words. A lint that takes no arguments of its own also gets the
---`paths` argument and a `--` that passes its words on.
---@param base the spec of the project lint
---@return the spec that holds the table and the flags dev owns
local function hooked(base: command.Spec): command.Spec
    -- Make the one check, which runs the project lint on the words dev does not own
    local description = "The project lint, run as one check until it declares its checks."
    local inner = base.run :: HookRun
    local checks = lintset.join_checks({
        {
            word = "hook",
            category = "project",
            judges = lintset.Judges.TREE,
            description = description,
            needs = {},
            heavy = true,
            run = function(state: HookState)
                state.code = inner(state.opts, state.args, state.ctx) or 0
            end,
        },
    }, {})

    -- Add the flags dev owns after the flags of the project
    local flags = table.clone(base.flags or {})
    for _, flag in ipairs(owned_flags()) do
        table.insert(flags, flag)
    end

    -- Take paths and the words after `--` only for a lint with no arguments of its own
    local wrapped = table.clone(base)
    if #(base.args or {}) == 0 then
        wrapped.args = { { name = "paths", list = true, help = "lint the files at these paths" } }
        wrapped.passthrough = true
    end
    wrapped.checks = checks :: { unknown }
    wrapped.flags = flags
    wrapped.run = function(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
        return run_hook(checks, inner, opts, args, ctx)
    end
    return wrapped
end

local function run_as_root(parsed: Globals): number
    local args = parsed.args
    local is_driver = args[1] == root.DRIVER
    local words = if is_driver then { args[1] } else { args[1], args[2], args[3] }
    local rest = tail(args, #words + 1)
    local ctx: command.Ctx = {
        name = table.concat(words, " "),
        words = words,
        root = project.root(),
        args = rest,
        argv = rest,
        passthrough = {},
        after = 0,
        dashed = false,
        vars = {},
        usage = root.usage(words),
        source = registry.Source.BUILTIN,
        verbose = (log.verbosity()),
    }
    local reg = registry.load(ctx.root):view(registry.Source.BUILTIN)
    local row = reg:find(words)
    local script = row and row.script
    if not (row and script) then
        return help.usage_error(ctx, reg, "unknown command " .. ctx.name)
    end
    if parsed.remote and not help_flag(rest, parsed.after) then
        local never_remote = reg:declared(words)
        os.exit(remote.run(ctx, words, tail(rest, math.max(1, #rest - parsed.after + 1)), {
            detach = parsed.detach,
            priority = parsed.priority,
            job_timeout = parsed.job_timeout,
            never_remote = never_remote == false,
        }))
    end
    prepare(ctx)
    return command.run(script, ctx, (reg:spec(row)))
end

local function check_flags(parsed: Globals)
    if parsed.conflict then
        command.error("The flags `--local` and `--remote` cannot be used together.")
        os.exit(2)
    end
    if parsed.detach and not parsed.remote then
        command.error("The flag `--detach` needs `--remote`.")
        os.exit(2)
    end
    if parsed.priority and not parsed.remote then
        command.error("The flag `--priority` needs `--remote`.")
        os.exit(2)
    end
    if parsed.job_timeout and not parsed.remote then
        command.error("The flag `--job-timeout` needs `--remote`.")
        os.exit(2)
    end
    if parsed.job_timeout == "" then
        command.error("The flag `--job-timeout` needs a duration.")
        os.exit(2)
    end
end

---Walk a parent command's subcommands down to the row that runs.
local function descend(
    reg: registry.Registry,
    words: { string },
    start: { string },
    parsed: Globals
): (registry.Row?, { string })
    local row = reg:find(words)
    local rest = start
    while row and row.parent do
        local first = rest[1]
        local sub: registry.Row?
        if first and first ~= "help" and not is_help(first) then
            words[#words + 1] = first
            sub = reg:find(words)
            words[#words] = nil
        end
        if not sub then
            if not first then
                parent_usage_error(reg, words, "needs a subcommand")
                return row, rest
            end
            if first == "help" or help_flag(rest, parsed.after) then
                os.exit(help.parent(reg, words))
            end
            parent_usage_error(reg, words, "unknown subcommand " .. first)
            return row, rest
        end
        words[#words + 1] = first
        row, rest = sub, tail(rest, 2)
    end
    return row, rest
end

---Run `dev` with the parsed global flags and return the exit code.
---
---The checks of the global flags, the root gate and the usage errors come first. A command found
---in the registry runs in this process when it is a `.luau` file and replaces dev when it is a
---`.sh` or `.ps1` file. A command the registry does not know is a usage error.
---@param parsed the global flags and the words after them, from the core
---@return code the exit code, nil for 0
function M.main(parsed: Globals): number?
    -- Check the flags and find the command to run
    check_flags(parsed)
    if parsed.local_flag then
        os.setenv("DEV_LOCAL", "1")
    end
    root_gate(parsed.args)
    if os.getuid() == 0 then
        return run_as_root(parsed)
    end
    local agent = os.getenv("DEV_AGENT") or ""
    if agent ~= "" and not (parsed.args[1] == "__board" and parsed.args[2] == "keepalive") then
        activity.touch(agent)
    end
    local on_remote_host = remote.is_remote_host()
    if on_remote_host then
        parsed.remote = false
    end
    local args = parsed.args
    local name = args[1] or "help"
    if is_help(name) then
        name = "help"
    end
    local project_root = project.root()
    local reg = registry.load(project_root)
    local source, bare = registry.split(name)
    if source then
        local found, reason = reg:find({ name })
        if not found then
            command.error(registry.sentence(reason or ""))
            os.exit(2)
        end
        if parsed.remote then
            command.error("The flag `--remote` does not take a command with a source prefix.")
            os.exit(2)
        end
        reg, name = reg:view(source), bare or name
    end
    local words = { name }
    local named, rest = descend(reg, words, tail(args, 2), parsed)
    local typed = words
    local target: registry.Row? = if named and named.short_for
        then reg:find(named.short_for)
        else nil
    local row = target or named
    if target then
        words = { table.unpack(target.words) }
    end
    if not acts_on_dev(row, words[1]) then
        require_min_version(project_root)
    end
    if not parsed.dashed and #rest == 0 then
        local exported, refusal = remote.exported_args(words)
        if refusal then
            command.error(refusal)
            os.exit(2)
        end
        for _, word in ipairs(exported or {}) do
            parsed.args[#parsed.args + 1] = word
            rest[#rest + 1] = word
        end
    end
    os.setenv("CI_ARGS", nil)
    local level, back = retake_verbosity(row and row.script and (reg:spec(row)) or nil, parsed)
    if back then
        rest = words_after_path(parsed.args, back, #typed)
    end
    local passthrough = parsed.after > 0 and tail(rest, #rest - parsed.after + 1) or {}
    local ctx: command.Ctx = {
        name = table.concat(words, " "),
        words = words,
        root = project_root,
        args = rest,
        argv = with_dashes(rest, parsed.after),
        passthrough = passthrough,
        after = parsed.after,
        dashed = parsed.dashed,
        vars = {},
        source = row and row.source or nil,
        verbose = level,
    }
    local flag: string?
    if name ~= "help" then
        flag = help_flag(rest, parsed.after)
    elseif is_help(rest[1]) then
        flag = rest[1]
    end
    local never_remote, requires = reg:declared(words)
    local row_spec: command.Spec?
    local broken: string?
    if row and row.script then
        row_spec, broken = reg:spec(row)

        -- Give a project lint that declares no checks a table of the one hook check
        local owned = row.lang == registry.Lang.LUAU and row.source ~= registry.Source.GLOBAL
        if row_spec and owned and is_unconverted(words, row_spec) then
            row_spec = hooked(row_spec)
        end
    end
    local fetch_job = row_spec and row_spec.fetch
    local patch_job = row_spec and row_spec.patch
    local pinned = if row_spec then local_only_flag(row_spec, rest, parsed.after) else nil
    local runs_local = row_spec ~= nil
        and (row_spec.runs_local == true or fetch_job ~= nil or patch_job ~= nil or pinned ~= nil)
    if flag then
        return help.command(ctx, reg, { words = typed, short = flag == "-h" })
    end
    if name == "help" and not parsed.remote and not (row and row.script) then
        return help.run(ctx, reg)
    end
    local refusal, notice = stack.refresh(project_root)
    if notice then
        command.note(notice)
    end
    if refusal then
        command.error(refusal)
        os.exit(1)
    end
    local failed = luautypes.refresh(project_root)
    if failed then
        command.warn(`The declarations were not written. {failed}`)
    end
    if pinned and parsed.remote then
        return command.usage_error(
            ctx,
            `--{pinned} runs on this machine only, so --remote does not apply`
        )
    end
    local is_global = row ~= nil and row.source == registry.Source.GLOBAL
    local script = row and row.script

    -- Place the checks the typed words select, for a command that holds a check table
    local plan: lintset.Placement<any>?
    local paths: { string } = {}
    local at: RevRun?
    local unpicked = false
    if row_spec and row_spec.checks and not (on_remote_host or source or is_global) then
        local all = row_spec.checks :: Checks
        local picked: Checks?
        picked, paths, at = pick_checks(row_spec, all, rest, parsed.after, project_root)
        if picked then
            plan = lintset.place(all, picked, { remote = parsed.remote, rev = at ~= nil })
        else
            unpicked = true
        end
    end

    -- Keep a selection that needs no ci here, and let the command refuse words that pick no check
    local stays_here = not parsed.remote and (unpicked or (plan ~= nil and #plan.ci == 0))
    runs_local = runs_local or stays_here
    if parsed.remote and not fetch_job and not patch_job then
        refuse_misplaced_global(ctx, row_spec, rest, parsed.after)
        local job_args = tail(rest, math.max(1, #rest - parsed.after + 1))
        local flags: remote.Flags = {
            detach = parsed.detach,
            priority = parsed.priority,
            job_timeout = parsed.job_timeout,
            never_remote = never_remote == false,
        }
        if plan and script and row_spec then
            return run_split({
                ctx = ctx,
                script = script,
                table_spec = row_spec,
                plan = plan,
                paths = paths,
                rev = at,
                args = job_args,
                flags = flags,
            })
        end
        return remote.run(ctx, words, job_args, flags)
    end
    if
        not (
            parsed.local_flag
            or parsed.env_local
            or on_remote_host
            or source
            or runs_local
            or is_global
        ) and remote_default(project_root, words, never_remote == false)
    then
        refuse_misplaced_global(ctx, row_spec, rest, parsed.after)
        local flags: remote.Flags = { detach = false, priority = false }
        if plan and script and row_spec then
            return run_split({
                ctx = ctx,
                script = script,
                table_spec = row_spec,
                plan = plan,
                paths = paths,
                rev = at,
                args = rest,
                flags = flags,
            })
        end
        return remote.run(ctx, words, rest, flags)
    end
    if not on_remote_host and not runs_local then
        refuse_agent_local({
            project_root = project_root,
            words = words,
            never_remote = never_remote == false,
            is_global = is_global,
            prefixed_name = source and args[1],
        })
    end
    if not on_remote_host then
        refuse_agent_primary(project_root, words, requires, patch_job ~= nil)
    end
    if not (row and script) then
        return help.usage_error(ctx, reg, "unknown command " .. name)
    end
    if not row_spec then
        return command.die(command.load_failure(ctx.name, broken))
    end
    if patch_job and not on_remote_host and fetches(parsed, project_root) then
        return fetch.apply(project_root, patch_job, ctx.passthrough)
    end
    if fetch_job and not on_remote_host and fetches(parsed, project_root) then
        os.setenv(fetch.ENV, fetch.pull(project_root, fetch_job))
    end
    if row.lang == registry.Lang.LUAU then
        prepare(ctx)
        os.defaults.show = ctx.verbose >= 1
        local code = command.run(script, ctx, row_spec)
        if plan and stays_here then
            command.note(summary_line(plan, { state = Job.NONE }))
        end
        return code
    end
    run_shell(row, script, row_spec, ctx)
    return nil
end

return M
