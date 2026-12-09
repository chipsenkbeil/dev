--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")
local config = require("@dev/config")
local os = require("@dev/os")
local fetch = require("@dev/fetch")
local fs = require("@dev/fs")
local help = require("@dev/help")
local log = require("@dev/log")
local luautypes = require("@dev/luautypes")
local project = require("@dev/project")
local registry = require("@dev/registry")
local remote = require("@dev/remote")
local root = require("@dev/root")
local spec = require("@dev/spec")
local stack = require("@dev/stack")
local vcs = require("@dev/vcs")
local version = require("@dev/version")

local stderr = os.stderr
local ROOT_REFUSAL = "As root, dev runs only `dev tools install` and `dev tools check`.\n"

local M = {}

local function default_is_remote(project_root)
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

local function require_min_version(project_root)
    local wanted = config.get(project_root, "dev.min_version")
    if wanted == nil then
        return
    end
    local current = version.current()
    local order, _, bad = version.compare(current, wanted)
    if order == nil then
        command.die("The `dev.min_version` setting must be MAJOR.MINOR.PATCH, not " .. bad .. ".")
    end
    if order < 0 then
        command.die(
            "This project needs dev " .. wanted .. " or newer, and this dev is " .. current .. "."
        )
    end
end

local function remote_default(project_root, words, never_remote)
    if os.getuid() == 0 or never_remote then
        return false
    end
    return default_is_remote(project_root) and remote.has_default_job(project_root, words)
end

local function fetches(parsed, project_root)
    if parsed.remote then
        return true
    end
    return not (parsed.local_flag or parsed.env_local or os.getuid() == 0)
        and default_is_remote(project_root)
end

local function refuse_agent_local(opts)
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
        stderr:write("dev ", name, ": DEV_AGENT is set. ", advice, "\n")
        os.exit(2)
    end
end

local function repo_guarded(project_root)
    local names = config.get(project_root, "agent.primary_guarded")
    local listed = {}
    if names == nil then
        return listed
    end
    local malformed = "The `agent.primary_guarded` setting in "
        .. project_root
        .. "/.dev/config.toml must be a list of command names."
    if type(names) ~= "table" then
        command.die(malformed)
    end
    for _, name in ipairs(names) do
        if type(name) ~= "string" then
            command.die(malformed)
        end
        listed[name] = true
    end
    return listed
end

local function requires_word(requires, wanted)
    for _, word in ipairs(requires) do
        if word == wanted then
            return true
        end
    end
    return false
end

local function refuse_agent_primary(project_root, words, requires)
    local agent = os.getenv("DEV_AGENT") or ""
    if agent == "" then
        return
    end
    local role = agent:match("^[^/]*/([^/]*)")
    local name = table.concat(words, " ")
    local guarded, who
    if role == "lead" then
        guarded = requires_word(requires, "lead")
        who = "lead role"
    elseif role and command.WORKSPACE_ROLES[role] then
        guarded = requires_word(requires, "workspace")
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
    stderr:write(
        "dev ",
        name,
        ": ",
        reason,
        " Use `dev -C WS ",
        name,
        "` from your own workspace.\n"
    )
    os.exit(2)
end

local function root_gate(args)
    if os.getuid() ~= 0 then
        return
    end
    if not root.allowed(args) then
        stderr:write(ROOT_REFUSAL)
        os.exit(2)
    end
    if os.name() ~= "Linux" then
        stderr:write("As root, dev runs only on Linux.\n")
        os.exit(2)
    end
end

local function exec_or_exit(argv, opts)
    os.defaults.show = false
    local _, message = os.exec(argv, opts)
    stderr:write("The command `", argv[1], "` could not run: ", message, ".\n")
    os.exit(os.EXEC_FAILED)
end

local function tail(list, from)
    local out = {}
    for i = from, #list do
        out[#out + 1] = list[i]
    end
    return out
end

local function is_help(word)
    return word == "-h" or word == "--help"
end

local function help_flag(rest, after)
    for i = 1, #rest - after do
        if is_help(rest[i]) then
            return rest[i]
        end
    end
end

local function parent_usage_error(reg, words, message)
    stderr:write("dev ", table.concat(words, " "), ": ", message, "\n\n")
    help.parent(reg, words, { stderr = true })
    os.exit(2)
end

---The words after the command words as the command's parser reads them, with `--` back in place
---when words follow it.
local function with_dashes(rest, after)
    if after == 0 then
        return rest
    end
    local out = {}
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
local PLACEMENT_FLAGS = {
    ["--local"] = false,
    ["--remote"] = false,
    ["--detach"] = false,
    ["--priority"] = false,
    ["--job-timeout"] = true,
    ["-C"] = true,
    ["--agent"] = true,
}

---Refuse a run-placement flag written after the command word, before a remote run is queued.
---
---Only the words before `--` count, and a flag the command declares itself stays its own.
---@param ctx the command's context, whose `words` build the corrected line
---@param resolved_spec the spec of the resolved command
---@param rest the words after the command words
---@param after how many of them follow `--`
local function refuse_misplaced_global(ctx, resolved_spec, rest, after)
    -- Note each flag the command declares itself and whether it takes a value
    local owned = {}
    for _, flag in ipairs(resolved_spec and resolved_spec.flags or {}) do
        local takes_value = flag.kind ~= "boolean"
        owned["--" .. flag.name] = takes_value
        if flag.short then
            owned["-" .. flag.short] = takes_value
        end
    end

    -- Collect each misplaced flag with the value it takes
    local split = #rest - after
    local moved, skipped = {}, {}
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
    local kept = {}
    for index, word in ipairs(rest) do
        if not skipped[index] then
            kept[#kept + 1] = word
        end
    end
    local line = { "dev" }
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

---Give the stripped verbosity words back to a command that opted out of the globals or declares
---its own `-v`, `-q` or `--quiet`, and return the level that is left.
---@param resolved_spec command.Spec? the spec of the resolved command
---@param parsed dev.globals the global flags, whose `args` get the words back
---@return integer level the verbosity after the retake
local function retake_verbosity(resolved_spec, parsed)
    local level = log.verbosity()
    if not resolved_spec or #parsed.stripped == 0 then
        return level
    end
    local owned = {}
    for _, flag in ipairs(resolved_spec.flags or {}) do
        owned["--" .. flag.name] = true
        if flag.short then
            owned["-" .. flag.short] = true
        end
    end
    local entries, indexes = {}, {}
    for index, entry in ipairs(parsed.stripped) do
        local own = owned[entry.word] or (entry.word:find("^%-v+$") ~= nil and owned["-v"])
        if resolved_spec.globals == false or own then
            entries[#entries + 1] = entry
            indexes[#indexes + 1] = index
        end
    end
    if #indexes == 0 then
        return level
    end
    level = log.retake(indexes)
    local back = {}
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
---@param args string[] the words with the retaken ones put back
---@param back table<integer, boolean>? the positions of the retaken words
---@param path_length integer how many words name the command
---@return string[] rest the words after the command path
local function words_after_path(args, back, path_length)
    local rest, seen = {}, 0
    for index, word in ipairs(args) do
        if seen < path_length and not (back and back[index]) then
            seen = seen + 1
        else
            rest[#rest + 1] = word
        end
    end
    return rest
end

local function prepare(ctx)
    os.defaults.env.DEV_ROOT = ctx.root
    if ctx.verbose >= 1 then
        os.defaults.env.VERBOSE = tostring(ctx.verbose)
    else
        os.defaults.unset = { "VERBOSE" }
    end
end

local function flag_environment(flag_spec, opts)
    local unset = os.defaults.unset or {}
    for _, flag in ipairs(flag_spec.flags or {}) do
        local value = opts[(flag.name:gsub("-", "_"))]
        local text
        if type(value) == "table" then
            text = table.concat(value, "\n")
        elseif value == true then
            text = "1"
        elseif value ~= nil and value ~= false then
            text = tostring(value)
        end
        local key = "DEV_FLAG_" .. flag.name:upper():gsub("-", "_")
        os.defaults.env[key] = text
        if text == nil then
            unset[#unset + 1] = key
        end
    end
    os.defaults.unset = unset
end

---Return the spec a `.sh` command's words are checked against, open to any words when the
---script declares no `# arg:` line.
local function open_words_spec(base_spec)
    if #base_spec.args > 0 then
        return base_spec
    end
    local open = {}
    for key, value in pairs(base_spec) do
        open[key] = value
    end
    open.args = { { name = "words", list = true } }
    return open
end

local function positional_words(words_spec, args, passthrough)
    local words = {}
    for _, arg in ipairs(words_spec.args) do
        local value = args[arg.name]
        if type(value) == "table" then
            for _, word in ipairs(value) do
                words[#words + 1] = word
            end
        elseif value ~= nil then
            words[#words + 1] = value
        end
    end
    for _, word in ipairs(passthrough or {}) do
        words[#words + 1] = word
    end
    return words
end

local function run_shell(row, shell_spec, ctx)
    local checked = open_words_spec(shell_spec)
    local opts, args, passthrough = spec.parse(checked, ctx.argv)
    ctx.usage = ctx.usage or command.usage_line(ctx.name, shell_spec)
    if not opts then
        command.usage_error(ctx, tostring(args))
    end
    prepare(ctx)
    flag_environment(shell_spec, opts)
    local words = positional_words(checked, args, passthrough)
    local relative = registry.relative(row, ctx.root)
    if ctx.verbose >= 1 then
        stderr:write("+ ", relative, #words > 0 and " " or "", table.concat(words, " "), "\n")
    end
    local argv
    if row.lang == "ps1" then
        if os.name() ~= "Windows" then
            command.die("A .ps1 command runs only on Windows.")
        end
        argv = { "pwsh", "-File", row.script }
    elseif log.xtrace() then
        argv = { "bash", "-x", row.script }
    else
        argv = { row.script }
    end
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    exec_or_exit(argv)
end

local function run_as_root(parsed)
    local args = parsed.args
    local is_driver = args[1] == root.DRIVER
    local words = is_driver and { args[1] } or { args[1], args[2] }
    local rest = tail(args, #words + 1)
    local ctx = {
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
    if not (row and row.script) then
        help.usage_error(ctx, reg, "unknown command " .. ctx.name)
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
    return command.run(row.script, ctx, (reg:spec(row)))
end

local function check_flags(parsed)
    if parsed.conflict then
        stderr:write("The flags `--local` and `--remote` cannot be used together.\n")
        os.exit(2)
    end
    if parsed.detach and not parsed.remote then
        stderr:write("The flag `--detach` needs `--remote`.\n")
        os.exit(2)
    end
    if parsed.priority and not parsed.remote then
        stderr:write("The flag `--priority` needs `--remote`.\n")
        os.exit(2)
    end
    if parsed.job_timeout and not parsed.remote then
        stderr:write("The flag `--job-timeout` needs `--remote`.\n")
        os.exit(2)
    end
    if parsed.job_timeout == "" then
        stderr:write("The flag `--job-timeout` needs a duration.\n")
        os.exit(2)
    end
end

---Walk a parent command's subcommands down to the row that runs.
local function descend(reg, words, rest, parsed)
    local row = reg:find(words)
    while row and row.parent do
        local first = rest[1]
        local sub
        if first and first ~= "help" and not is_help(first) then
            words[#words + 1] = first
            sub = reg:find(words)
            words[#words] = nil
        end
        if not sub then
            if not first then
                parent_usage_error(reg, words, "needs a subcommand")
            end
            if first == "help" or help_flag(rest, parsed.after) then
                os.exit(help.parent(reg, words))
            end
            parent_usage_error(reg, words, "unknown subcommand " .. first)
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
---@param parsed dev.globals the global flags and the words after them, from the core
---@return integer? code the exit code, nil for 0
function M.main(parsed)
    check_flags(parsed)
    if parsed.local_flag then
        os.setenv("DEV_LOCAL", "1")
    end
    root_gate(parsed.args)
    if os.getuid() == 0 then
        return run_as_root(parsed)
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
    require_min_version(project_root)
    local reg = registry.load(project_root)
    local source, bare = registry.split(name)
    if source then
        local found, reason = reg:find({ name })
        if not found then
            stderr:write(registry.sentence(reason), "\n")
            os.exit(2)
        end
        if parsed.remote then
            stderr:write("The flag `--remote` does not take a command with a source prefix.\n")
            os.exit(2)
        end
        reg, name = reg:view(source), bare
    end
    local words, rest = { name }, tail(args, 2)
    local row
    row, rest = descend(reg, words, rest, parsed)
    local level, back = retake_verbosity(row and row.script and (reg:spec(row)) or nil, parsed)
    if back then
        rest = words_after_path(parsed.args, back, #words)
    end
    local passthrough = parsed.after > 0 and tail(rest, #rest - parsed.after + 1) or {}
    local ctx = {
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
    local flag
    if name ~= "help" then
        flag = help_flag(rest, parsed.after)
    elseif is_help(rest[1]) then
        flag = rest[1]
    end
    local never_remote, requires = reg:declared(words)
    local row_spec, broken
    if row and row.script then
        row_spec, broken = reg:spec(row)
    end
    local fetch_job = row_spec and row_spec.fetch
    local patch_job = row_spec and row_spec.patch
    local runs_local = row_spec ~= nil
        and (row_spec.runs_local == true or fetch_job ~= nil or patch_job ~= nil)
    if flag then
        return help.command(ctx, reg, { words = words, short = flag == "-h" })
    end
    if name == "help" and not parsed.remote and not (row and row.script) then
        return help.run(ctx, reg)
    end
    local refusal, notice = stack.refresh(project_root)
    if notice then
        stderr:write(notice, "\n")
    end
    if refusal then
        stderr:write(refusal, "\n")
        os.exit(1)
    end
    local failed = luautypes.refresh(project_root)
    if failed then
        stderr:write("The declarations were not written. ", failed, "\n")
    end
    if parsed.remote and not fetch_job and not patch_job then
        refuse_misplaced_global(ctx, row_spec, rest, parsed.after)
        return remote.run(ctx, words, tail(rest, math.max(1, #rest - parsed.after + 1)), {
            detach = parsed.detach,
            priority = parsed.priority,
            job_timeout = parsed.job_timeout,
            never_remote = never_remote == false,
        })
    end
    local is_global = row ~= nil and row.source == registry.Source.GLOBAL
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
        return remote.run(ctx, words, rest, { detach = false, priority = false })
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
        refuse_agent_primary(project_root, words, requires)
    end
    if not (row and row.script) then
        help.usage_error(ctx, reg, "unknown command " .. name)
    end
    if not row_spec then
        command.die(command.load_failure(ctx.name, broken))
    end
    if patch_job and not on_remote_host and fetches(parsed, project_root) then
        return fetch.apply(project_root, patch_job, ctx.passthrough)
    end
    if fetch_job and not on_remote_host and fetches(parsed, project_root) then
        os.setenv(fetch.ENV, fetch.pull(project_root, fetch_job))
    end
    if row.lang == "luau" then
        prepare(ctx)
        os.defaults.show = ctx.verbose >= 1
        return command.run(row.script, ctx, row_spec)
    end
    run_shell(row, row_spec, ctx)
end

return M
