--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local log = require("@dev/log")
local runtime = require("@dev/runtime")
local spec = require("@dev/spec")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

local stdout = os.stdout
local INTERRUPTED = "interrupted!"

type Refusal = {
    ---what is wrong with the spec
    reason: string,
    ---the `validate` reason code, when it gives one
    code: string?,
}

local REFUSAL = {
    __tostring = function(refusal: Refusal): string
        return refusal.reason
    end,
}

export type Ctx = {
    ---the command as typed, a parent command and its subcommand joined by a space
    name: string,
    ---the command words
    words: { string },
    ---absolute path of the project root
    root: string,
    ---the words after the command words, unparsed, with `--` kept when words follow it
    argv: { string },
    ---the words after the command words, with the `--` that `argv` keeps left out
    args: { string },
    ---the `KEY=value` words, whose key starts with an uppercase letter, for a global or project
    ---command that is not `positional`
    vars: { [string]: string },
    ---the words after `--` when the spec sets `passthrough`, else empty
    passthrough: { string },
    ---the line a usage error prints under its message
    usage: string?,
    ---`builtin`, `global` or `project`
    source: string?,
    ---how many words of `argv` follow a `--`, 0 when none was typed
    after: number?,
    ---whether a `--` was typed, even with nothing after it
    dashed: boolean?,
    ---the verbosity after the flags and `VERBOSE`
    verbose: number,
}

---A candidate a shell is offered, with the text shown beside it.
export type CompleteItem = {
    ---the word a shell inserts
    value: string,
    ---the text shown beside it
    desc: string?,
}

---What completion tells a function that lists the values of a flag or an argument.
export type CompleteCtx = {
    ---the project root
    root: string,
    ---the words before the one being typed, command words first
    words: { string },
    ---the words of `words` after the command that are arguments
    positional: { string },
    ---the word being typed
    cur: string,
    ---the flag whose value is being typed
    flag: string?,
    ---the home folder, for `~` in a file word
    home: string?,
}

---Where completion gets the values of a flag or an argument: a provider name, a list of values or
---a function that returns them.
export type CompleteSource =
    string
    | { string }
    | (CompleteCtx) -> { string } | (CompleteCtx) -> { CompleteItem }

export type Flag = {
    ---the name after `--`
    name: string,
    ---the one letter after `-`
    short: string?,
    ---what the flag takes, `string` when nil
    kind: ("string" | "number" | "duration" | "boolean")?,
    ---the line `dev help` shows
    help: string?,
    ---the value when the flag is absent
    default: unknown?,
    ---whether the flag may repeat and gathers a list
    repeatable: boolean?,
    ---whether each value splits on commas into items, and the flag repeats
    list: boolean?,
    ---whether the flag must be given
    required: boolean?,
    ---the words a string flag may take
    choices: { string }?,
    ---where completion gets values
    complete: CompleteSource?,
    ---false when a run that gives the flag stays on this machine and refuses `--remote`
    remote: boolean?,
}

export type Arg = {
    ---the key in `args`
    name: string,
    ---the line `dev help` shows
    help: string?,
    ---whether the arg must be given
    required: boolean?,
    ---whether the arg takes the rest, for the last arg only
    list: boolean?,
    ---where completion gets values
    complete: CompleteSource?,
}

---A ci job and the file it keeps, named by a command's `fetch` or `patch` header.
export type Fetch = {
    ---the ci job
    job: string,
    ---the file the job keeps, relative to its artifact directory
    file: string,
}

---The parsed flags of a command, by flag name, for a handler to narrow.
export type Opts = { [string]: unknown }

---The parsed positional arguments of a command, by argument name, for a handler to narrow.
export type Args = { [string]: unknown }

export type Spec = {
    [string]: unknown,
    ---the one line `dev help` shows
    summary: string?,
    ---the heading in `dev help`
    group: string?,
    ---whether `dev help` shows it only for `-a`
    hidden: boolean?,
    ---false when the command never runs on a remote runner
    remote: boolean?,
    ---whether the command runs here even when remote is the default
    runs_local: boolean?,
    ---the check table, `lintset.Check` entries that the `only` and `skip` flags select
    checks: { unknown }?,
    ---the preconditions, `workspace` and `lead`
    requires: { string }?,
    ---whether `KEY=value` words stay arguments
    positional: boolean?,
    ---whether a script that replaces a built-in also takes its guards
    inherit: boolean?,
    ---the ci job whose file the command fetches first
    fetch: Fetch?,
    ---the ci job whose patch the command applies
    patch: Fetch?,
    ---the flags in help order
    flags: { Flag }?,
    ---the positional arguments in order
    args: { Arg }?,
    ---false when the command takes no global flag after its name
    globals: boolean?,
    ---whether flags and words the spec does not declare go, in typed order, to the trailing list
    ---arg
    pass_unknown: boolean?,
    ---whether words after `--` reach `ctx.passthrough`
    passthrough: boolean?,
    ---the markdown `dev help` prints for a shell command
    long: string?,
    ---the help pages `dev help` points at
    see_also: { string }?,
    ---the words of the one command a top-level short form stands for, the only field it sets
    short_for: { string }?,
    ---runs the command
    run: (opts: Opts, args: Args, ctx: Ctx) -> number?,
}

local WORKSPACE_ROLES: { [string]: boolean } = {
    runner = true,
    coder = true,
    implementer = true,
    planner = true,
    reviewer = true,
    verifier = true,
}

local M = {
    ---Agent roles that work in a workspace, never the primary checkout
    WORKSPACE_ROLES = WORKSPACE_ROLES,
}

---Name the role of the caller's `DEV_AGENT`, the middle part of `repo/role/card`.
---@return nil when `DEV_AGENT` is unset or names no role
function M.agent_role(): string?
    return (os.getenv("DEV_AGENT") or ""):match("^[^/]*/([^/]*)")
end

local PLACEHOLDERS: { [string]: string } = { string = "NAME", integer = "N", number = "N" }

---Return the usage line of a command, drawn from its spec.
---@param name the command words joined by spaces
---@param cmd_spec the command's spec
---@return the usage line, `usage: dev NAME [--flag] --required VALUE <arg> [arg...]`
function M.usage_line(name: string, cmd_spec: Spec): string
    local parts = { "usage: dev " .. name }
    for _, flag in ipairs(cmd_spec.flags or {}) do
        local label = "--" .. flag.name
        if flag.kind and flag.kind ~= "boolean" then
            label = label .. " " .. (PLACEHOLDERS[flag.kind] or flag.kind:upper())
        end
        parts[#parts + 1] = flag.required and label or "[" .. label .. "]"
    end
    for _, arg in ipairs(cmd_spec.args or {}) do
        local label = arg.name .. (arg.list and "..." or "")
        parts[#parts + 1] = arg.required and "<" .. label .. ">" or "[" .. label .. "]"
    end
    return table.concat(parts, " ")
end

---Print `dev <name>: <msg>` and exit 2, with the context's `usage` line under it when it has one.
---
---Both lines are written at the error level, so `-q` shows them.
---@param ctx the command's context
---@param msg what is wrong with the arguments
function M.usage_error(ctx: Ctx, msg: string): never
    log.line("error", `dev {ctx.name}: {msg}`)
    if ctx.usage then
        log.line("error", ctx.usage)
    end
    return os.exit(2)
end

---Refuse any positional argument, for a command that takes no positional arguments.
---@param ctx the command's context
function M.no_args(ctx: Ctx)
    local argv: { string } = ctx.argv or {}
    local arg = argv[1]
    if arg == nil then
        return
    end
    if arg:sub(1, 1) == "-" then
        M.usage_error(ctx, "Unknown flag " .. arg .. ".")
    end
    M.usage_error(
        ctx,
        "Unknown argument " .. arg .. ". This command takes no positional arguments."
    )
end

---Write `msg` and a newline to standard output.
---@param msg the whole message
function M.say(msg: string)
    stdout:write(msg, "\n")
end

---Write a captured text to standard output without its one trailing newline, and nothing for an
---empty text.
---@param output_text the captured command output
function M.relay(output_text: string)
    if output_text == "" then
        return
    end
    M.say((output_text:gsub("\n$", "")))
end

---Write `msg` and a newline to standard error at the info level, which `-q` hides.
---
---A command that fails under `-q` having written no error line prints the newest of the hidden
---notes as it ends, so a refusal sent through `note` is never lost.
---@param msg the whole message
function M.note(msg: string)
    log.line("info", msg)
end

---Write `msg` and a newline to standard error at the warn level, which `-q` hides like a note.
---@param msg the whole message
function M.warn(msg: string)
    log.line("warn", msg)
end

---Write `msg` and a newline to standard error at the error level, which `-q` shows.
---@param msg the whole message
function M.error(msg: string)
    log.line("error", msg)
end

---Write the sentence for the error of `vcs.require`, `vcs.backend` or `forge.resolve`.
---@param err a `vcs.Reason`, or another error that becomes a sentence as it is
---@param root absolute path of the project root
---@return the message to show
function M.vcs_sentence(err: string, root: string): string
    if err == vcs.Reason.NO_CHECKOUT then
        return "Neither .jj nor .git found in " .. root .. "."
    end
    if err == vcs.Reason.NO_JJ then
        return "The tool jj was not found. Install jj and put it on PATH."
    end
    return text.sentence(err)
end

---The sentence that says a command did not load, with the reason it gave.
---@param name the command name
---@param reason the reason the load gave
---@return the full sentence
function M.load_failure(name: string, reason: unknown): string
    return "The command " .. name .. " did not load: " .. (tostring(reason):gsub("%.$", "")) .. "."
end

---Print `msg` at the error level and exit 1.
---@param msg the whole message
function M.die(msg: string): never
    M.error(msg)
    return os.exit(1)
end

---Print the command on standard error as `+ command` when `ctx.verbose` is 1 or more.
---@param ctx the command's context
---@param argv the command and its arguments, joined with spaces
function M.show(ctx: Ctx, argv: { string })
    if ctx.verbose >= 1 then
        M.note("+ " .. table.concat(argv, " "))
    end
end

---Exit 1 with one line when `binary` is not on PATH.
---@param binary the program the command needs
---@param hint the sentence that says how to get it, as the warning shows
function M.need(binary: string, hint: string)
    if not os.which(binary) then
        M.die("Tool " .. binary .. " not found. " .. hint)
    end
end

---Split the `KEY=value` words, whose key starts with an uppercase letter, from the other words.
---
---The words after a `--` stay where they are.
---@param words the words after the command words
---@return the other words, in order
---@return the `KEY=value` words by key
function M.split_vars(words: { string }): ({ string }, { [string]: string })
    local plain: { string }, vars: { [string]: string } = {}, {}
    local dashed = false
    for _, word in ipairs(words) do
        local key: string?, value: string?
        if not dashed then
            dashed = word == "--"
            key, value = word:match("^(%u[^=]*)=(.*)$")
        end
        if key and value then
            vars[key] = value
        else
            plain[#plain + 1] = word
        end
    end
    return plain, vars
end

local function read_source(path: string, embedded: boolean?): (string?, string?)
    if embedded then
        local asset_text = runtime.asset(path)
        if not asset_text then
            return nil, "the embedded file " .. path .. " is missing"
        end
        return asset_text, nil
    end
    local file_text, reason = fs.read(path)
    if not file_text then
        return nil, "cannot read " .. path .. (reason and (": " .. tostring(reason)) or "")
    end
    return file_text, nil
end

local function strip_position(raw_message: string, path: string): string
    local head, rest = raw_message:match("^([^\n]-):%d+: (.*)$")
    if head and rest and (head == path or head:sub(1, 3) == "...") then
        return rest
    end
    return raw_message
end

---Load a `.luau` command file and return its checked spec.
---
---The chunk runs in a fresh environment that reads the globals, so a command file keeps its names
---to itself. The file must return a spec table with a `run` function.
---@param path the file, or the embedded asset path for a builtin command
---@param embedded whether `path` is an embedded asset
---@return the checked spec, nil when the file cannot load or fails the checks
---@return what is wrong, with no position of the chunk, nil when the load succeeded
---@return code the reason code the refusal carries, when it carries one
function M.load(path: string, embedded: boolean?): (Spec?, string?, string?)
    local source, why = read_source(path, embedded)
    if not source then
        return nil, why, nil
    end
    local env = setmetatable({}, { __index = _G })
    local chunk, message = runtime.load(source, "@" .. path, env)
    if not chunk then
        return nil, strip_position(tostring(message), path), nil
    end
    local ok, result = pcall(chunk)
    if not ok then
        if type(result) == "table" and getmetatable(result) == REFUSAL then
            local refusal: Refusal = result
            return nil, refusal.reason, refusal.code
        end
        return nil, strip_position(tostring(result), path), nil
    end
    if type(result) ~= "table" then
        return nil, "the file returned " .. tostring(result) .. ", not a command spec", nil
    end
    local checked, reason, code = spec.validate(result)
    if not checked then
        return nil, reason, code
    end
    local checked_spec: Spec = checked
    if checked_spec.short_for then
        local others: { string } = {}
        for key in pairs(checked_spec) do
            if key ~= "short_for" then
                others[#others + 1] = tostring(key)
            end
        end
        table.sort(others)
        if #others > 0 then
            return nil,
                `the short form {path} sets \`{others[1]}\` beside \`short_for\`, and a short form sets no other field`,
                nil
        end
        return checked_spec, nil, nil
    end
    if type(checked_spec.run) ~= "function" then
        return nil, "the command spec has no `run` function", nil
    end
    return checked_spec, nil, nil
end

---Run a `.luau` command in this process.
---
---A file that fails to load, an error the command raises and a command that returns anything but
---an integer all end the run with a message and no traceback. Words that do not fit the spec end
---it with a usage message and exit 2.
---@param path the `.luau` file, or its embedded asset path when `ctx.source` is `builtin`
---@param ctx the context the command gets
---@param loaded the spec the registry loaded already
---@return code the command's exit code modulo 256 as a shell takes it, 0 when it returns nothing
function M.run(path: string, ctx: Ctx, loaded: Spec?): number
    local command_spec: Spec?, reason: string? = loaded, nil
    if not command_spec then
        command_spec, reason = M.load(path, ctx.source == "builtin")
    end
    if not command_spec then
        if tostring(reason):find(INTERRUPTED, 1, true) then
            return os.interrupt_code()
        end
        M.error(M.load_failure(ctx.name, reason))
        return 1
    end
    local words = ctx.argv or {}
    if ctx.source ~= "builtin" and not command_spec.positional then
        words, ctx.vars = M.split_vars(words)
    end
    ctx.vars = ctx.vars or {}
    local opts, args, passthrough = spec.parse(command_spec, words)
    ctx.usage = ctx.usage or M.usage_line(ctx.name, command_spec)
    if not opts then
        return M.usage_error(ctx, tostring(args))
    end
    ctx.passthrough = passthrough or {}
    local ok, result = pcall(command_spec.run, opts, args, ctx)
    if not ok then
        local failure_text = tostring(result)
        if failure_text:find(INTERRUPTED, 1, true) then
            return os.interrupt_code()
        end
        M.error(strip_position(failure_text, path))
        return 1
    end
    if result == nil then
        return 0
    end
    if type(result) ~= "number" or result % 1 ~= 0 then
        M.error("The script returned " .. tostring(result) .. ", not an exit code.")
        return 1
    end
    return result % 256
end

setmetatable(M, {
    __call = function(_: unknown, given_spec: { [any]: any })
        local checked, reason, code = spec.validate(given_spec)
        if not checked then
            error(setmetatable({ reason = reason, code = code }, REFUSAL), 0)
        end
        return checked
    end,
})

return M
