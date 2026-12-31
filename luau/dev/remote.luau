--!strict
local ciclient = require("@dev/ciclient")
local config = require("@dev/config")
local runtime = require("@dev/runtime")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local command = require("@dev/command")
local pipelines = require("@dev/pipelines")
local project = require("@dev/project")
local shape = require("@dev/shape")

local stderr = dev_os.stderr

local UNSAFE_WORD = "[^%w_%-%./:=@%%%+,]"

local JOB_NAME = "^[A-Za-z0-9-]+$"
local LOCAL_HINT = "Rerun it, or pass `--local` to run it here."
local AGENT_HINT = "An agent runs it on ci, so fix ci and rerun."

export type Run = {
    ---the command words, a parent command and its subcommand as two
    words: { string },
    ---the arguments for the job, untouched
    args: { string },
    ---whether `--detach` was given
    detach: boolean,
    ---whether `--priority` was given
    priority: boolean,
    ---the `--job-timeout` duration for `ci run --timeout`
    job_timeout: string?,
    ---absolute path of the project root
    root: string,
    ---0, or 1 to 4 for `-v` to `-vvvv`
    verbose: number,
}

export type Flags = {
    ---whether to start the job and return
    detach: boolean,
    ---whether to start its ci jobs ahead of normal ones
    priority: boolean,
    ---the run's time limit
    job_timeout: string?,
    ---whether the command declares `remote: false`
    never_remote: boolean?,
}

local SIGNAL_NAMES: { [number]: string } = { [1] = "SIGHUP", [2] = "SIGINT", [15] = "SIGTERM" }

local RUN_CLOCK_SLACK_SECS = 10

local M = {}

---Path of the file ci writes into a dev box, which `DEV_BOX_MARKER` overrides.
M.BOX_MARKER = "/etc/ci-box"

---Check whether dev runs inside a ci job (`CI=true`) or a dev box.
function M.is_remote_host(): boolean
    local marker = dev_os.getenv("DEV_BOX_MARKER")
    return dev_os.getenv("CI") == "true"
        or fs.exists(marker ~= nil and marker ~= "" and marker or M.BOX_MARKER)
end

---Read the run's arguments that ci exports as `CI_ARGS` to a bare dev line.
---
---They apply only inside a ci job (`CI=true`) whose `CI_JOB` is the command's default job, the
---words joined with a hyphen. An unset, empty or `[]` value gives no words.
---@param words the command words
---@return args the words to run the command with, nil when none apply or the value is refused
---@return refusal the line to print when `CI_ARGS` is not a JSON array of strings
function M.exported_args(words: { string }): ({ string }?, string?)
    if dev_os.getenv("CI") ~= "true" or dev_os.getenv("CI_JOB") ~= table.concat(words, "-") then
        return nil, nil
    end
    local raw = dev_os.getenv("CI_ARGS")
    if raw == nil or raw == "" then
        return nil, nil
    end
    local doc: unknown = json.decode(raw)
    local items = shape.items(doc)
    local valid = type(doc) == "table" and not json.is_object(doc) and doc ~= json.null
    for _, item in ipairs(items) do
        valid = valid and type(item) == "string"
    end
    if not valid then
        return nil, "The environment variable `CI_ARGS` must be a JSON array of strings."
    end
    if #items == 0 then
        return nil, nil
    end
    return shape.words(items), nil
end

---Check whether `ci` lists a job for the command, for the remote default.
---A project with no pipeline file has no job and `ci` is not asked. A missing
---`ci` or a failed listing ends the process with the hint, `LOCAL_HINT` unless
---the caller passes another.
---@param root the project root
---@param words the command words
---@param hint the text added to a failed ci error, else `LOCAL_HINT`
function M.has_default_job(root: string, words: { string }, hint: string?): boolean
    hint = hint or LOCAL_HINT
    local job = table.concat(words, "-")
    if not job:find(JOB_NAME) then
        return false
    end
    local pipelines: { string } = fs.list(root .. "/.ci") or {}
    local found = false
    for _, name in ipairs(pipelines) do
        found = found or name:find("%.luau?$") ~= nil
    end
    if not found then
        return false
    end
    if not dev_os.which("ci") then
        stderr:write("The ci client is not on PATH. ", hint, "\n")
        dev_os.exit(1)
    end
    return M.has_job(root, job, nil, hint)
end

---Check whether an agent's local run must be refused: the command declares no
---`remote: false` and `ci` lists its default job, which the agent runs on ci.
---@param root the project root
---@param words the command words
---@param never_remote whether the command declares `remote: false`
function M.refuses_agent_local(root: string, words: { string }, never_remote: boolean): boolean
    return not never_remote and M.has_default_job(root, words, AGENT_HINT)
end

---List the job names of the default pipeline.
---@param root the project root
---@return the job names in `ci` order, nil when `ci` cannot list them
function M.default_jobs(root: string): { string }?
    if not ciclient.reachable() then
        return nil
    end
    local out, code = dev_os.capture(
        { "ci", "-C", root, "run", ciclient.run_list(), "--json" },
        { stderr = "null" }
    )
    local doc: unknown = code == 0 and json.decode(out)
    local jobs = shape.field(doc, "jobs")
    if type(jobs) ~= "table" then
        return nil
    end
    local names: { string } = {}
    for _, entry in ipairs(shape.items(jobs)) do
        local name = shape.field(entry, "name")
        if type(name) == "string" then
            names[#names + 1] = name
        end
    end
    return names
end

---Check whether a pipeline lists a job.
---@param root the project root
---@param job the job name
---@param pipeline a pipeline under `.ci/`, else the default one
---@param hint text added to the error line of a failed listing
function M.has_job(root: string, job: string, pipeline: string?, hint: string?): boolean
    local list_word = ciclient.run_list()
    local errfile = fs.mktemp({ prefix = "dev-remote" })
    local list = { "ci", "-C", root, "run", list_word }
    if pipeline then
        list[#list + 1] = pipeline
    end
    list[#list + 1] = "--json"
    local out, code = dev_os.capture(list, { stderr = errfile })
    local detail = errfile and fs.read(errfile) or ""
    if errfile then
        fs.remove(errfile)
    end
    local doc: unknown = code == 0 and json.decode(out)
    local jobs = shape.field(doc, "jobs")
    if code ~= 0 or type(jobs) ~= "table" then
        detail = detail:gsub("%s+$", "")
        stderr:write(
            `The command \`ci run {list_word}\` failed.`,
            detail ~= "" and (" The error was: " .. detail .. ".") or "",
            hint and (" " .. hint) or "",
            "\n"
        )
        dev_os.exit(code ~= 0 and code or 1)
    end
    for _, entry in ipairs(shape.items(jobs)) do
        if shape.field(entry, "name") == job then
            return true
        end
    end
    return false
end

local function trace(argv: { string }, verbosity: number)
    if verbosity >= 1 then
        stderr:write("+ ", table.concat(argv, " "), "\n")
    end
end

---The environment variable that names the command of a ci run, as `DEV_CI_COMMAND`.
M.COMMAND_ENV = "DEV_CI_COMMAND"

---The environment variable that names the card of a ci run, as `DEV_CI_CARD`.
M.CARD_ENV = "DEV_CI_CARD"

---The environment variable that starts the ci run ahead of normal jobs, as `DEV_CI_PRIORITY=1`.
M.PRIORITY_ENV = "DEV_CI_PRIORITY"

---The commands dev puts in a ci run label when the caller names none.
M.Command = { CHECK = "check", REMOTE = "remote", RELEASE = "release" }

---Name the ci run dev starts, as `repo/command` or `repo/command/card`.
---@param root the project root
---@param command_name the role, such as `remote`, `check`, `land` or `release`
---@param card the card's short id
---@return the run's label
local function label(root: string, command_name: string, card: string?): string
    local configured = config.get(root, "board.name")
    local board = if type(configured) == "string" or type(configured) == "number"
        then tostring(configured)
        else fs.basename(root)
    local name = board .. "/" .. command_name
    if card ~= nil and card ~= "" then
        name = name .. "/" .. card
    end
    return name
end

type RunLabelOpts = {
    ---whether stdin is a terminal
    tty: boolean,
}

---Choose the `DEV_AGENT` label for a run dev starts on ci.
---
---A check run is always labelled by its command and card. Otherwise a caller's non-empty
---`DEV_AGENT` wins, a bare run from a terminal carries none, and any other run is
---labelled by its command and card.
---@param root the project root
---@param env `DEV_AGENT`, `DEV_CI_COMMAND` and `DEV_CI_CARD`
---@param opts the run label options
---@return the label to set, or nil to set none
function M.run_label(root: string, env: { [string]: string? }, opts: RunLabelOpts): string?
    local command_name = env.DEV_CI_COMMAND or ""
    if command_name == M.Command.CHECK then
        return label(root, command_name, env.DEV_CI_CARD)
    end
    if env.DEV_AGENT ~= nil and env.DEV_AGENT ~= "" then
        return nil
    end
    if command_name == "" then
        if opts.tty then
            return nil
        end
        command_name = M.Command.REMOTE
    end
    return label(root, command_name, env.DEV_CI_CARD)
end

type CiRunnerOpts = {
    ---1 or more prints the ci command first
    verbosity: number,
    ---a pipeline under `.ci/` to run the job from, else the default one
    pipeline: string?,
}

---Read the target ci starts a job on when the pipeline names none.
---
---A `CI_DEFAULT_TARGET` already in the environment wins, so a caller's own choice stands.
---@param root the project root
---@return the user config's target, nil to keep the ci default
function M.default_target(root: string): string?
    if (dev_os.getenv("CI_DEFAULT_TARGET") or "") ~= "" then
        return nil
    end
    return pipelines.target(project.detect_type(root) == project.Kind.RUST)
end

local function is_interrupt(err: unknown): boolean
    return tostring(err):find("interrupted!", 1, true) ~= nil
end

---Name the caller as ci labels its runs: `DEV_AGENT`, else `human:USER`.
local function caller_name(): string
    local agent = dev_os.getenv("DEV_AGENT")
    if agent ~= nil and agent ~= "" then
        return agent
    end
    local user: string = dev_os.getenv("USER") or dev_os.getenv("LOGNAME") or ""
    return `human:{user}`
end

---Choose the label a run from this process carries, from its environment.
---@param root the project root
---@return the `DEV_AGENT` label to set, nil to set none
local function env_label(root: string): string?
    return M.run_label(root, {
        DEV_AGENT = dev_os.getenv("DEV_AGENT"),
        DEV_CI_COMMAND = dev_os.getenv(M.COMMAND_ENV),
        DEV_CI_CARD = dev_os.getenv(M.CARD_ENV),
    }, { tty = dev_os.isatty(0) })
end

---Find the newest ci run a caller started since a time.
---@param root the project root
---@param by who ci recorded as the run's creator
---@param since the epoch second the remote run began
---@return the run id, nil when ci lists none
local function newest_run(root: string, by: string, since: number): string?
    local out, code = dev_os.capture(
        { "ci", "-C", root, "ps", "-a", "--json", "-n", "50" },
        { stderr = "null" }
    )
    local doc: unknown = code == 0 and json.decode(out)
    local runs = shape.field(doc, "runs")
    if type(runs) ~= "table" then
        return nil
    end
    local found: string?
    local newest = since - RUN_CLOCK_SLACK_SECS
    for _, entry in ipairs(shape.items(runs)) do
        if shape.field(entry, "created_by") == by then
            local at = shape.field(entry, "created_at")
            if type(at) == "number" and at >= newest then
                local id = shape.field(entry, "run")
                found = if type(id) == "string" or type(id) == "number" then tostring(id) else nil
                newest = at
            end
        end
    end
    return found
end

---Say why an interrupted ci run has no result, and name its run id when ci has one.
---@param root the project root
---@param by who ci recorded as the run's creator
---@param started the epoch second the remote run began
---@return 128 plus the signal that interrupted dev
local function report_interrupt(root: string, by: string, started: number): number
    local code = dev_os.interrupt_code()
    local number = code - dev_os.SIGNAL_EXIT_BASE
    local signal = SIGNAL_NAMES[number] or `signal {number}`
    local run = newest_run(root, by, started)
    local tail = if run
        then `The ci run {run} may still be going. Watch it with \`ci ps {run} -w\`.`
        else `No ci run by {by} is listed from this start, so there is no run id.`
    stderr:write(`Dev stopped on {signal} before ci reported a result. {tail}\n`)
    return code
end

---Name the ci jobs a verb's remote run starts.
---
---The `[remote.jobs]` table of the project's `.dev/config.toml` maps a verb's job name to the
---list of ci jobs it runs. A verb with no entry runs its own job. A list that is empty or holds
---anything but job names ends the process.
---@param root the project root
---@param job the verb's job name
---@return the ci job names, in the order the entry lists them
function M.jobs_for(root: string, job: string): { string }
    local remote_jobs = config.get(root, "remote.jobs")
    local listed = shape.field(remote_jobs, job)
    if listed == nil then
        return { job }
    end
    local malformed = `The \`remote.jobs.{job}\` setting must be a list of job names, not empty.`
    if type(listed) ~= "table" then
        return command.die(malformed)
    end
    local names: { string } = {}
    for _, name in ipairs(shape.items(listed)) do
        if type(name) ~= "string" or not name:find(JOB_NAME) then
            return command.die(malformed)
        end
        names[#names + 1] = name
    end
    if #names == 0 then
        return command.die(malformed)
    end
    return names
end

---Run a job on ci and return its exit code.
---@param run the run
---@param opts the ci runner options
---@return code the exit code
function M.ci_runner(run: Run, opts: CiRunnerOpts): number
    local pipeline = opts.pipeline
    local job = table.concat(run.words, "-")
    if not job:find(JOB_NAME) then
        command.die(
            "The flag `--remote` needs a job name, not " .. table.concat(run.words, " ") .. "."
        )
    end
    if not dev_os.which("ci") then
        stderr:write("The ci client is not found. Install it and put it on PATH.\n")
        return 1
    end
    local jobs = M.jobs_for(run.root, job)
    for _, name in ipairs(jobs) do
        if not M.has_job(run.root, name, pipeline) then
            command.die(
                "No job named "
                    .. name
                    .. " exists in the project's "
                    .. (pipeline and ("pipeline " .. pipeline) or "default pipeline (.ci/jobs.lua)")
                    .. ". Add one to run it with `--remote`."
            )
        end
    end
    local argv = { "ci", "-C", run.root, "run" }
    if pipeline then
        argv[#argv + 1] = pipeline
    end
    local mode = run.detach and "--detach" or "--follow"
    local name = env_label(run.root)
    local words = ciclient.local_tree()
    words[#words + 1] = mode
    for _, entry in ipairs(jobs) do
        words[#words + 1] = "--job"
        words[#words + 1] = entry
    end
    local agent = dev_os.getenv("DEV_AGENT")
    if name == nil and agent ~= nil and agent ~= "" then
        words[#words + 1] = "--by"
        words[#words + 1] = agent
    end
    if run.priority or dev_os.getenv(M.PRIORITY_ENV) == "1" then
        words[#words + 1] = "--priority"
    end
    if run.job_timeout then
        words[#words + 1] = "--timeout"
        words[#words + 1] = ciclient.duration(run.job_timeout)
    end
    words[#words + 1] = "--"
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    for _, word in ipairs(run.args) do
        argv[#argv + 1] = word
    end
    trace(argv, opts.verbosity)
    local env: { [string]: string | number } = {}
    if name then
        env.DEV_AGENT = name
    end
    local target = M.default_target(run.root)
    if target then
        env.CI_DEFAULT_TARGET = target
    end
    local started = os.time()
    local ran, code = pcall(function()
        return dev_os.run(argv, { env = env })
    end)
    if not ran then
        if is_interrupt(code) then
            return report_interrupt(run.root, name or caller_name(), started)
        end
        error(code, 0)
    end
    if code == nil then
        command.die("The command `ci` could not run.")
    end
    return code
end

local function file_runner(path: string, run: Run): number
    local source, reason = fs.read(path)
    if not source then
        return command.die(`The file {path} cannot be read: {tostring(reason)}.`)
    end
    local chunk, message = runtime.load(source, "@" .. path)
    local ok: boolean, runner: unknown = false, message
    if chunk then
        ok, runner = pcall(chunk)
    end
    if not ok then
        return command.die(tostring(runner))
    end
    if type(runner) ~= "function" then
        return command.die(`The file {path} must return a function.`)
    end

    -- type() proved a function, and a runner file takes the run
    local done, outcome = pcall(runner :: (run: Run) -> unknown, run)
    if not done then
        if is_interrupt(outcome) then
            return dev_os.interrupt_code()
        end
        return command.die(tostring(outcome))
    end
    if outcome == nil then
        return 0
    end
    if type(outcome) ~= "number" or outcome % 1 ~= 0 then
        return command.die(`The file {path} returned {tostring(outcome)}, not an exit code.`)
    end
    return outcome % 256
end

---Run a command somewhere else and return its exit code.
---
---The runner is `.dev/helpers/remote.luau` when the project has one, else `ci`. A
---command that declares `remote: false` is refused whatever the runner. Without a `--` every
---argument reaches the job. Arguments on both sides of a `--` are a usage error.
---@param ctx the command's context, whose `args` are every argument after the command words
---@param words the command words
---@param args the arguments after `--`
---@param flags how to start the job
---@return code the runner's exit code
function M.run(ctx: command.Ctx, words: { string }, args: { string }, flags: Flags): number
    if flags.never_remote then
        return command.usage_error(ctx, "runs on this machine only, so --remote does not apply")
    end
    if ctx.dashed and #ctx.args > #args then
        local shown: { string } = {}
        for i, word in ipairs(ctx.args) do
            shown[i] = if word == "" or word:find(UNSAFE_WORD) then dev_os.quote(word) else word
        end
        return command.usage_error(
            ctx,
            "--remote takes arguments on one side of -- only. Run `dev --remote "
                .. table.concat(words, " ")
                .. " -- "
                .. table.concat(shown, " ")
                .. "` instead."
        )
    end
    local run = {
        words = words,
        args = ctx.dashed and args or ctx.args,
        detach = flags.detach,
        priority = flags.priority,
        job_timeout = flags.job_timeout,
        root = ctx.root,
        verbose = ctx.verbose,
    }
    local override = ctx.root .. "/.dev/helpers/remote.luau"
    if fs.is_file(override) then
        return file_runner(override, run)
    end
    return M.ci_runner(run, { verbosity = ctx.verbose })
end

---Run a command somewhere else as `run` does, and find the ci run it started.
---@param ctx the command's context
---@param words the command words
---@param args the arguments after `--`
---@param flags how to start the job
---@return code the runner's exit code
---@return run the id of the newest ci run the caller started since the call, nil when ci lists none
function M.run_found(
    ctx: command.Ctx,
    words: { string },
    args: { string },
    flags: Flags
): (number, string?)
    local started = os.time()
    local code = M.run(ctx, words, args, flags)
    local by = env_label(ctx.root) or caller_name()
    return code, newest_run(ctx.root, by, started)
end

return M
