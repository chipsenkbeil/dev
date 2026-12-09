--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local remote = require("@dev/remote")
local command = require("@dev/command")
local shape = require("@dev/shape")
local vcs = require("@dev/vcs")

local M = {}

---The environment variable that holds the path of the file a command's `fetch` header pulled.
M.ENV = "DEV_FETCHED"

type Opts = {
    ---whether the job is a patch job
    patch: boolean?,
    ---the words that reach the job as `ci.args`
    words: { string }?,
}

local ARCHES: { [string]: string } =
    { arm64 = "aarch64", aarch64 = "aarch64", x86_64 = "x86_64", amd64 = "x86_64" }
local KERNELS: { [string]: string } = { macos = "Darwin", freebsd = "FreeBSD", windows = "Windows" }
local LOCAL_HINT = "Pass `--local` to build it here."
local LOG_TAIL_LINES = 20

---Name the kernel and machine of this host, as `uname -sm` prints them.
---@return the kernel, such as `Darwin`
---@return the machine, such as `arm64`
function M.platform(): (string, string)
    local out, code = os.capture({ "uname", "-sm" }, { stderr = "null" })
    local kernel, machine = out:match("^(%S+)%s+(%S+)")
    if code ~= 0 or not kernel or not machine then
        return command.die(
            "The command `uname -sm` failed, so dev cannot tell this host's platform."
        ),
            ""
    end
    return kernel, machine
end

---Name the kernel a ci target runs, from the OS word its name starts with.
---@param target the target name, such as `macos-vm-rust`
---@return the kernel name, `Linux` for a target whose OS word is not listed
function M.target_kernel(target: string): string
    local word = target:match("^(%a+)")
    return if word then KERNELS[word] or "Linux" else "Linux"
end

local function pipeline_of(doc: unknown): string
    local declared = shape.field(doc, "name")
    if type(declared) == "string" and declared ~= "" then
        return declared
    end
    local path = shape.field(doc, "pipeline")
    return (fs.basename(if type(path) == "string" then path else ""):gsub("%.lua$", ""))
end

---Find the pipeline and target that run a job on a kernel.
---@param listing the lines of `ci run --list --all --json`, one document per pipeline
---@param job the job name
---@param kernel the kernel from `M.platform`
---@return the pipeline's declared name, nil when none runs the job on the kernel
---@return the first target of the job that runs the kernel, nil when there is none
function M.pick(listing: string, job: string, kernel: string): (string?, string?)
    for line in listing:gmatch("[^\n]+") do
        local doc: unknown = json.decode(line)
        for _, entry in ipairs(shape.items(shape.field(doc, "jobs"))) do
            if shape.field(entry, "name") == job then
                for _, target in ipairs(shape.items(shape.field(entry, "targets"))) do
                    if type(target) == "string" and M.target_kernel(target) == kernel then
                        return pipeline_of(doc), target
                    end
                end
            end
        end
    end
    return nil, nil
end

---Find the pipeline and first target that run a job, whatever the target's OS.
---@param listing the lines of `ci run --list --all --json`, one document per pipeline
---@param job the job name
---@return the pipeline's declared name, nil when none lists the job
---@return the first target the job lists, nil when there is none
function M.first(listing: string, job: string): (string?, string?)
    for line in listing:gmatch("[^\n]+") do
        local doc: unknown = json.decode(line)
        for _, entry in ipairs(shape.items(shape.field(doc, "jobs"))) do
            local first = shape.items(shape.field(entry, "targets"))[1]
            if shape.field(entry, "name") == job and type(first) == "string" then
                return pipeline_of(doc), first
            end
        end
    end
    return nil, nil
end

local function ci_env(root: string): { [string]: string | number }?
    local name = remote.run_label(root, {
        DEV_AGENT = os.getenv("DEV_AGENT"),
        DEV_CI_COMMAND = os.getenv(remote.COMMAND_ENV),
        DEV_CI_CARD = os.getenv(remote.CARD_ENV),
    }, { tty = os.isatty(0) })
    if name then
        return { DEV_AGENT = name }
    end
    return nil
end

---Start the job and return its run.
---
---A fetch job runs on the first target that matches this host's OS and at its architecture. A
---patch job runs on its first listed target with no architecture. The listing names the user
---config's target, as `--remote` picks it, for a job that pins none.
---@param root the project root
---@param spec the job and file the command's header names
---@param opts which kind of job it is
---@return the ci run id
---@return the target the job runs on
local function start(root: string, spec: command.Fetch, opts: Opts): (string, string)
    local list_env: { [string]: string | number }?
    local run_env: { [string]: string | number }? = ci_env(root)
    local default = if opts.patch then remote.default_target(root) else nil
    if default then
        list_env = { CI_DEFAULT_TARGET = default }
        run_env = run_env or {}
        run_env.CI_DEFAULT_TARGET = default
    end
    local errfile = fs.mktemp({ prefix = "dev-fetch" })
    local listing, listed = os.capture(
        { "ci", "-C", root, "run", "--list", "--all", "--json" },
        { stderr = errfile, env = list_env }
    )
    local detail = errfile and fs.read(errfile) or ""
    if errfile then
        fs.remove(errfile)
    end
    if listed ~= 0 then
        detail = detail:gsub("%s+$", "")
        local reason = if detail ~= "" then ` The error was: {detail}.` else ""
        return command.die(`The command \`ci run --list --all\` failed.{reason} {LOCAL_HINT}`), ""
    end
    local pipeline: string?
    local target: string?
    local arch: string?
    local platform: string
    if opts.patch then
        pipeline, target = M.first(listing, spec.job)
        platform = "ci"
    else
        local kernel, machine = M.platform()
        arch = ARCHES[machine]
        pipeline, target = M.pick(listing, spec.job, kernel)
        platform = kernel .. " " .. machine
    end
    local function no_entry(): (string, string)
        return command.die(
            "The ci job "
                .. spec.job
                .. " has no matrix entry for "
                .. platform
                .. ". "
                .. LOCAL_HINT
        ),
            ""
    end
    if not target then
        return no_entry()
    end
    if not pipeline then
        return no_entry()
    end
    if not opts.patch and not arch then
        return no_entry()
    end
    local argv: { string } = {
        "ci",
        "-C",
        root,
        "run",
        pipeline,
        "--local",
        "--detach",
        "--job",
        spec.job .. ":" .. target,
    }
    if arch then
        argv[#argv + 1] = "--arch"
        argv[#argv + 1] = arch
    end
    if opts.words and #opts.words > 0 then
        argv[#argv + 1] = "--"
        for _, word in ipairs(opts.words) do
            argv[#argv + 1] = word
        end
    end
    local started, code, err = vcs.read(argv, { env = run_env })
    local run = started:match("(%w+)%s*$")
    if code ~= 0 or not run then
        return command.die(
            "The ci job "
                .. spec.job
                .. " could not start on "
                .. target
                .. " for "
                .. platform
                .. ": "
                .. ((err .. started):gsub("%s+$", ""))
                .. ". "
                .. LOCAL_HINT
        ),
            ""
    end
    return run, target
end

---Wait for a run and return the matrix index of its passed job.
---@param root the project root
---@param spec the job and file the command's header names
---@param run the ci run id
---@param target the target the job runs on
---@param opts which kind of job it is
---@return index the job's matrix index, which names its artifact directory
local function await(
    root: string,
    spec: command.Fetch,
    run: string,
    target: string,
    opts: Opts
): number
    os.run({ "ci", "-C", root, "ps", run, "-w" })
    local status, code = os.capture({ "ci", "-C", root, "ps", run, "--json" })
    local doc: unknown = code == 0 and json.decode(status)
    for _, entry in ipairs(shape.items(shape.field(doc, "jobs"))) do
        local index = shape.field(entry, "index")
        if
            shape.field(doc, "status") == "passed"
            and shape.field(entry, "name") == spec.job
            and shape.field(entry, "target") == target
            and type(index) == "number"
        then
            return index
        end
    end
    local shown = ""
    if opts.patch then
        local log = os.capture(
            { "ci", "-C", root, "logs", run, "--job", spec.job },
            { stderr = "null" }
        )
        local lines: { string } = {}
        for line in log:gmatch("[^\n]+") do
            lines[#lines + 1] = line
        end
        local first = math.max(1, #lines - LOG_TAIL_LINES + 1)
        shown = "\n" .. table.concat(lines, "\n", first, #lines)
    end
    return command.die(
        "The ci run "
            .. run
            .. " of job "
            .. spec.job
            .. " did not pass. Read it with `ci logs "
            .. run
            .. "`."
            .. shown
    )
end

---@param root the project root
---@param spec the job and file the command's header names
---@param opts which kind of job it is
---@return the pulled file, in a new temporary directory
---@return the ci run id
local function download(root: string, spec: command.Fetch, opts: Opts): (string, string)
    if not os.which("ci") then
        return command.die("The ci client is not found. Install it and put it on PATH."), ""
    end
    local run, target = start(root, spec, opts)
    local index = await(root, spec, run, target, opts)
    local dest = assert(fs.mktemp({ prefix = "dev-fetch", dir = true }))
    local artifact = table.concat({ spec.job, index, target }, ".") .. "/" .. spec.file
    local pulled = os.run({ "ci", "-C", root, "cp", run .. ":" .. artifact, dest, "--force" })
    if pulled ~= 0 then
        return command.die(`The command \`ci cp {run}:{artifact}\` failed.`), ""
    end
    return `{dest}/{fs.basename(spec.file)}`, run
end

---Run a command's `fetch` job on ci for this host's platform and pull the file it keeps.
---
---The job runs on the first target of its pipeline whose OS matches this host and at this host's
---architecture. It ends the process when ci cannot run it, when the run fails or when no
---target matches. The pulled file stays in a new temporary directory that the command owns.
---@param root the project root
---@param spec the job and file the command's header names
---@return the pulled file
function M.pull(root: string, spec: command.Fetch): string
    return (download(root, spec, {}))
end

---Run a command's `patch` job on ci and apply the patch it keeps to the project root.
---
---The job runs on its first listed target with no architecture. An empty patch changes nothing.
---A patch that does not apply changes nothing either, because `git apply` is all or nothing. The
---process then ends naming the run and the kept patch. The temporary directory of a patch that
---applied or was empty is removed.
---@param root the project root
---@param spec the job and file the command's header names
---@param words the words after `--`, which reach the job as `ci.args`
---@return code the exit code, 0 once the patch applied or was empty
function M.apply(root: string, spec: command.Fetch, words: { string }): number
    local path, run = download(root, spec, { patch = true, words = words })
    local dir = fs.dirname(path)
    local text = fs.read(path)
    if not text or not text:find("%S") then
        fs.remove(dir, { recursive = true })
        command.say("No file changed.")
        return 0
    end
    local env: { [string]: string | number } = { GIT_CEILING_DIRECTORIES = fs.dirname(root) }
    local function git_apply(argv: { string }): (string, number)
        return os.capture(argv, { cwd = root, stderr = "stdout", env = env })
    end
    local numstat, code = git_apply({ "git", "apply", "--numstat", path })
    local failure = numstat
    if code == 0 then
        failure, code = git_apply({ "git", "apply", path })
    end
    if code ~= 0 then
        return command.die(
            "The patch of ci run "
                .. run
                .. " does not apply and no file changed. It is kept at "
                .. path
                .. ".\n"
                .. (failure:gsub("%s+$", ""))
        )
    end
    fs.remove(dir, { recursive = true })
    command.relay(numstat)
    return 0
end

return M
