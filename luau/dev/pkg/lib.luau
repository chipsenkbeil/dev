--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local kinds = require("@dev/pkg/kinds")
local note = require("@dev/command").note

local stdout = os.stdout
local Channel, NO_PROBE_BINARY = kinds.Channel, kinds.NO_PROBE_BINARY

local PACKAGE_WORD = "^[A-Za-z0-9@._+][A-Za-z0-9@._+%-]*$"
local REPO_WORD = "^[A-Za-z0-9._][A-Za-z0-9._%-]*/[A-Za-z0-9._%-]+$"
local UNAVAILABLE_CELL = "-"

export type Cell = {
    ---the part before the first colon of the head
    channel: string,
    ---the package name, or a script's source and arguments
    package: string,
    ---the `repo:` part
    repo: string,
    ---the `bin:` part
    bin: string,
}

export type Row = {
    ---the tool's name
    name: string,
    ---the command to probe, `-` for none
    binary: string,
    ---the cell's package
    package: string,
    ---the cell's channel
    channel: string,
    ---the cell's repo
    repo: string,
}

export type CommandOpts = {
    ---the file the command's output is appended to, empty or nil for the terminal
    log_file: string?,
    ---variables to set over dev's own
    env: { [string]: string | number }?,
    ---the folder to run in
    cwd: string?,
    ---sleeps before a retry, `dev.os.nap` when nil
    nap: ((seconds: number) -> ())?,
}

export type InstallOpts = CommandOpts & {
    ---whether to print the commands without running them
    dry_run: boolean,
    ---whether to reinstall what is present
    force: boolean,
    ---path of the pins file `release:` rows read
    releases: string,
}

local M = {}

---Split a manager cell into its channel, package, repo and binary.
---@param cell `[channel:]package[,repo:owner/project][,bin:override]`
---@return the parts, nil for the `-` cell that means not available here
function M.parse_cell(cell: string): Cell?
    if cell == UNAVAILABLE_CELL then
        return nil
    end
    local head = cell:match("^[^,]*") or ""
    local parsed: Cell = { channel = Channel.BARE, package = head, repo = "", bin = "" }
    local colon = head:find(":", 1, true)
    if colon then
        parsed.channel = head:sub(1, colon - 1)
        parsed.package = head:sub(colon + 1)
    end
    for seg in cell:sub(#head + 2):gmatch("[^,]+") do
        if seg:sub(1, 5) == "repo:" then
            parsed.repo = seg:sub(6)
        elseif seg:sub(1, 4) == "bin:" then
            parsed.bin = seg:sub(5)
        end
    end
    return parsed
end

---Say whether a cell's package and repo are plain words that cannot become an option.
---@param parsed the parsed cell
---@return whether the cell is a script, which is a path or URL, or holds plain words
function M.valid_package(parsed: Cell): boolean
    if parsed.channel == Channel.SCRIPT then
        return true
    end
    if not parsed.package:find(PACKAGE_WORD) then
        return false
    end
    return parsed.repo == "" or parsed.repo:find(REPO_WORD) ~= nil
end

local FAILURE_TAIL_LINES = 20

local pending_failure: { path: string, from: number }?

local function log_size(path: string): number
    return #(fs.read(path) or "")
end

local function print_tail(path: string, from: number)
    local text = (fs.read(path) or ""):sub(from + 1)
    local lines = {}
    for line in text:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    for i = math.max(1, #lines - FAILURE_TAIL_LINES + 1), #lines do
        note("      " .. lines[i])
    end
end

---Run a command, appending its output to the log file when there is one.
---
---A failing command with a log file is remembered, and `flush_failure` prints the tail of its
---output.
---@param argv the command and its arguments
---@param opts the log file, environment and directory
---@return the command's exit status
function M.run(argv: { string }, opts: CommandOpts?): number
    local options: CommandOpts = opts or {}
    local run_opts: os.RunOpts = { env = options.env, cwd = options.cwd }
    local log_file = options.log_file or ""
    local logged = log_file ~= ""
    local from = 0
    if logged then
        run_opts.stdout = log_file
        run_opts.stderr = "stdout"
        from = log_size(log_file)
    end
    local code = os.run(argv, run_opts)
    pending_failure = nil
    if logged and code ~= 0 then
        pending_failure = { path = log_file, from = from }
    end
    return code
end

local INSTALL_TRIES = 3
---Seconds to wait before the second and the third try
local RETRY_PAUSES_SECS = { 5, 15 }

local function retry_pause(attempt: number): number
    local fixed = tonumber(os.getenv("DEV_TOOLS_RETRY_PAUSE"))
    return fixed or RETRY_PAUSES_SECS[attempt - 1]
end

---Run one command of a package manager's plan, the install command again up to twice on failure.
---
---Each retry prints a line and then waits, 5 seconds and then 15, or the `DEV_TOOLS_RETRY_PAUSE`
---seconds when that is set.
---@param row the tool
---@param argv the command and its arguments
---@param opts the log file, environment and directory, and `nap` to wait with
---@param install whether this is the install command, which retries, and not a setup step
---@return the exit status of the last try
function M.run_step(row: Row, argv: { string }, opts: CommandOpts?, install: boolean): number
    if not install then
        return M.run(argv, opts)
    end
    local nap = opts and opts.nap or os.nap
    local code = 0
    for attempt = 1, INSTALL_TRIES do
        if attempt > 1 then
            stdout:write(`Retrying {row.name} (attempt {attempt} of {INSTALL_TRIES}).\n`)
            nap(retry_pause(attempt))
        end
        code = M.run(argv, opts)
        if code == 0 then
            break
        end
    end
    return code
end

---Print the last lines of the output of the most recent failed command, once.
function M.flush_failure()
    local failure = pending_failure
    pending_failure = nil
    if failure then
        print_tail(failure.path, failure.from)
    end
end

---Find the binary to probe on PATH.
---@param binary the binary, `-` for none
---@return where it is, nil when there is no binary or it is not on PATH
function M.on_path(binary: string): string?
    if binary == NO_PROBE_BINARY then
        return nil
    end
    return os.which(binary)
end

---Say whether a command exits 0 with its output thrown away.
---@param argv the command and its arguments
---@return whether it exits 0
function M.succeeds(argv: { string }): boolean
    return os.run(argv, { stdin = "null", stdout = "null", stderr = "null" }) == 0
end

---Prefix a command with sudo unless this process is root.
---@param argv the command and its arguments
---@return the command, behind sudo for a user
function M.privileged(argv: { string }): { string }
    if os.getuid() == 0 then
        return argv
    end
    return { "sudo", table.unpack(argv) }
end

---Join a command into the text a dry run and a failure message print.
---@param argv the command and its arguments
---@return the words joined by spaces
function M.line(argv: { string }): string
    return table.concat(argv, " ")
end

---Join a privileged command, with the sudo prefix a user gets, into the text a dry run prints.
---
---Root gets no sudo, and its line starts with a space.
---@param argv the command without sudo
---@return the words joined by spaces
function M.privileged_line(argv: { string }): string
    if os.getuid() == 0 then
        return " " .. M.line(argv)
    end
    return M.line(M.privileged(argv))
end

export type Probes = {
    ---whether the manager's registry has the package
    registered: () -> boolean,
    ---where else the tool is, tried last
    elsewhere: (() -> string?)?,
}

---Print a status line for a tool found on PATH or in the manager's registry.
---@param row the tool
---@param probes how to find it beyond PATH
---@return 0 when the tool is present
function M.report(row: Row, probes: Probes): number
    local path = M.on_path(row.binary)
    if path then
        stdout:write("[x] ", row.name, "\t(", path, ")\n")
        return 0
    end
    if probes.registered() then
        if row.binary == NO_PROBE_BINARY then
            stdout:write("[x] ", row.name, "\t(installed)\n")
        else
            stdout:write("[~] ", row.name, "\t(installed, not on PATH)\n")
        end
        return 0
    end
    local elsewhere = probes.elsewhere
    path = if elsewhere then elsewhere() else nil
    if path then
        stdout:write("[x] ", row.name, "\t(", path, ")\n")
        return 0
    end
    stdout:write("[ ] ", row.name, "\n")
    return 1
end

---Print that a tool is skipped, and return the success code.
---@param row the tool
---@param reason why, such as `already on PATH`
---@return 0
function M.skip(row: Row, reason: string): number
    stdout:write("  = ", row.name, " ", reason, ", skipping\n")
    return 0
end

---Skip a tool whose binary is on PATH.
---@param row the tool
---@return whether it was on PATH and the skip line was printed
function M.skip_on_path(row: Row): boolean
    if M.on_path(row.binary) then
        M.skip(row, "already on PATH")
        return true
    end
    return false
end

---Print a dry run's plan for a tool, and return the success code.
---@param row the tool
---@param lines the commands the run would make
---@return 0
function M.dry_run(row: Row, lines: { string }): number
    stdout:write("  + ", row.name, " (dry-run):\n")
    for _, line in ipairs(lines) do
        stdout:write("      ", line, "\n")
    end
    return 0
end

---Print that a command failed, and return the failure code.
---@param row the tool
---@param line the command as `line` printed it
---@return 1
function M.failed(row: Row, line: string): number
    note("  ! " .. row.name .. ': "' .. line .. '" failed')
    M.flush_failure()
    return 1
end

return M
