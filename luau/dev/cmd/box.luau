--!strict
local ciclient = require("@dev/ciclient")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local term = require("@dev/term")
local text = require("@dev/text")
local time = require("@dev/time")
local ui = require("@dev/ui")
local picker = require("@dev/ui/picker")
local command = require("@dev/command")

local shape = require("@dev/shape")

local present = json.present
local field = shape.field
local stderr = dev_os.stderr
local MAX_NAME = 40
local SECONDS_PER_MINUTE = 60
local SECONDS_PER_HOUR = 3600
local SECONDS_PER_DAY = 86400
local MISSING_CI = "The ci client is not found. Install it and put it on PATH."

local M = {
    SECONDS_PER_HOUR = SECONDS_PER_HOUR,
    SECONDS_PER_DAY = SECONDS_PER_DAY,
    State = { RUNNING = "running", STOPPED = "stopped" },
    Exit = { FAILED = 1, NOT_FOUND = 3, NOT_READY = 6 },
}

local State, Exit = M.State, M.Exit

---A value of `T`, or the `json.null` that a decoded document holds for none.
type Nullable<T> = T | typeof(json.null)

type Project = {
    ---the project's name, or `json.null`
    name: Nullable<string>,
    ---where the project is on the box, or `json.null`
    path: Nullable<string>,
}

export type Box = {
    ---the box's name
    name: string,
    ---`running`, `stopped`, `creating` and so on
    state: string,
    ---where the box runs
    target: string,
    ---the size ci gave it
    shape: string,
    ---processor count
    cpu: number,
    ---memory in GiB
    memory_gib: number,
    ---the projects on the box
    projects: { Project },
    ---the host name on the tailnet, or `json.null`
    tailnet_name: Nullable<string>,
    ---the user to log in as, shown for a single box, or `json.null`
    ssh_user: Nullable<string>,
    ---the machine the box runs on, or `json.null`
    machine: Nullable<string>,
    ---who made the box
    created_by: string,
    ---the lifetime in hours, `json.null` when kept
    ttl_hours: Nullable<number>,
    ---RFC 3339 time a running box ends, or `json.null`
    expires_at: Nullable<string>,
    ---RFC 3339 time the box was stopped, or `json.null`
    stopped_at: Nullable<string>,
    ---RFC 3339 time a stopped box is deleted, or `json.null`
    delete_after: Nullable<string>,
    ---the sessions, `json.null` when unknown
    tmux_sessions: Nullable<{ unknown }>,
    ---the archive of a deleted box, or `json.null`
    archive: Nullable<{ [string]: unknown }>,
    ---what went wrong with the box, or `json.null`
    error: Nullable<string>,
}

type Cap = {
    ---boxes running
    running: number,
    ---most boxes that may run
    running_max: number,
    ---memory promised to running boxes
    memory_limits_gib: number,
    ---memory the machines have
    memory_max_gib: number,
}

type Machine = {
    ---the machine's name
    name: string,
    ---boxes running on it
    running: number,
    ---memory promised to its running boxes
    memory_limits_gib: number,
    ---memory a new box could still get, negative when overcommitted
    new_box_room_gib: number,
    ---memory the machine has, `json.null` where it reads no meminfo
    host_total_gib: Nullable<number>,
    ---whether ci could ask the machine
    reachable: boolean,
}

type Installed = {
    ---the project's name
    project: string,
    ---whether it has a `.dev/tools.tsv`
    manifest: boolean,
}

type Doc = {
    ---true for a document ci succeeded with
    ok: boolean,
    ---the box a one-box subcommand answers about
    box: Box?,
    ---the boxes `ls` lists
    boxes: { Box }?,
    ---the cap `ls` reports
    cap: Cap?,
    ---the machines `ls` reports
    machines: { Machine }?,
    ---the projects `ci box tools install` handled
    installed: { Installed }?,
}

export type Flags = {
    ---whether to include every box
    all: boolean?,
    ---whether to print the ci document
    json: boolean?,
    ---the target to run or move to
    target: string?,
    ---the shape of the box
    shape: string?,
    ---the architecture
    arch: string?,
    ---who made the box
    by: string?,
    ---the hours to live
    ttl: string?,
    ---whether the box has no expiry
    keep: boolean?,
    ---whether the box queues ahead of normal jobs
    priority: boolean?,
    ---how long ci waits for room
    wait: string?,
    ---whether to skip the delete question
    yes: boolean?,
    ---whether a delete skips the archive
    no_archive: boolean?,
    ---whether to connect through `ci ssh`
    ssh: boolean?,
}

export type Words = {
    ---the box name
    box: string?,
    ---the words after the box name
    rest: { string }?,
    ---the projects a create names
    projects: { string }?,
}

type Args = {
    ---the `--target` value
    target: string?,
    ---the `--shape` value
    shape: string?,
    ---the `--arch` value
    arch: string?,
    ---the `--by` value
    by: string?,
    ---the `--ttl` hours
    ttl: string?,
    ---whether `--priority` was given
    priority: boolean,
    ---whether `--keep` was given
    keep: boolean,
    ---the `--wait` duration
    wait: string?,
    ---whether `-y` or `--yes` was given
    yes: boolean,
    ---whether `--all` was given
    all: boolean,
    ---whether `--json` was given
    json: boolean,
    ---whether `--ssh` was given
    ssh: boolean,
    ---whether `--no-archive` was given
    no_archive: boolean,
    ---the positional arguments
    pos: { string },
}

type CreateOpts = {
    ---the target to create on, ci's default when nil
    target: string?,
    ---the shape to create, ci's default when nil
    shape: string?,
    ---the architecture to create on, ci's default (x86_64) when nil
    arch: string?,
    ---who asks, `human:` and the user when nil
    by: string?,
    ---the lifetime in hours
    ttl: string?,
    ---whether the box queues ahead of normal jobs
    priority: boolean,
    ---whether the box is kept
    keep: boolean,
    ---how long ci waits for room, ci's default when nil
    wait: string?,
    ---the projects to put on the box
    projects: { string },
}

---Render a decoded value for a message, null as `null`.
---@param value a decoded value
local function interp(value: unknown): string
    local shown: unknown = present(value)
    if shown == nil then
        return "null"
    end
    return tostring(shown)
end

---Render a decoded value for a table cell, null as nothing.
---@param value a decoded value
local function cell(value: unknown): string
    local shown: unknown = present(value)
    if shown == nil then
        return ""
    end
    return tostring(shown)
end

---Read the sessions of a box.
---@param value the box's `tmux_sessions`
---@return the sessions, nil when unknown
local function sessions_of(value: unknown): { unknown }?
    local shown: unknown = present(value)
    if type(shown) ~= "table" then
        return nil
    end

    -- type() proved a table, and sessions are listed as an array
    return shown :: { unknown }
end

---Read an RFC 3339 time, with optional fractional seconds and `Z` or an offset.
---@param stamp the time as ci writes it, which is nil or `json.null` when ci gives none
---@return seconds since the epoch, nil when it does not parse
function M.parse_time(stamp: unknown): number?
    if type(stamp) ~= "string" then
        return nil
    end
    local parsed = time.parse(stamp)
    return if parsed then parsed.seconds else nil
end

---Name a span in its largest whole unit.
---@param seconds the span
---@return days, hours or minutes, such as `6d`
local function span(seconds: number): string
    if seconds >= SECONDS_PER_DAY then
        return math.floor(seconds / SECONDS_PER_DAY) .. "d"
    elseif seconds >= SECONDS_PER_HOUR then
        return math.floor(seconds / SECONDS_PER_HOUR) .. "h"
    end
    return math.floor(seconds / SECONDS_PER_MINUTE) .. "m"
end

---Say how long a box has left.
---@param box the box as ci gives it
---@param now the current time in seconds since the epoch
---@return `3h12m left`, `kept`, `deleted in 6d`, `expired`, `deleted soon`, or an empty string
function M.left(box: Box, now: number): string
    local state: unknown = present(box.state)
    local expires: unknown = present(box.expires_at)
    local delete_after: unknown = present(box.delete_after)
    if state == State.RUNNING then
        if expires == nil then
            return "kept"
        end
        local at = M.parse_time(expires)
        if not at then
            return ""
        end
        local seconds = math.floor(at - now)
        if seconds <= 0 then
            return "expired"
        elseif seconds >= SECONDS_PER_HOUR then
            return string.format(
                "%dh%dm left",
                math.floor(seconds / SECONDS_PER_HOUR),
                math.floor((seconds % SECONDS_PER_HOUR) / SECONDS_PER_MINUTE)
            )
        end
        return math.floor(seconds / SECONDS_PER_MINUTE) .. "m left"
    elseif state == State.STOPPED and delete_after ~= nil then
        local at = M.parse_time(delete_after)
        if not at then
            return ""
        end
        local seconds = math.floor(at - now)
        if seconds <= 0 then
            return "deleted soon"
        end
        return "deleted in " .. span(seconds)
    end
    return ""
end

---Name a box's projects.
---@param box the box as ci gives it
---@return the names joined by commas, or `-` for none
local function project_list(box: Box): string
    local names: { string } = {}
    for _, project in ipairs(box.projects or {}) do
        names[#names + 1] = interp(project.name)
    end
    if #names == 0 then
        return "-"
    end
    return table.concat(names, ",")
end

---The cells of a box's row in `ls` and in the picker.
---@param box the box as ci gives it
---@param now the current time in seconds since the epoch
---@return name, state, target, projects and time left
function M.row(box: Box, now: number): { string }
    return {
        cell(box.name),
        cell(box.state),
        cell(box.target),
        project_list(box),
        M.left(box, now),
    }
end

---Say a box in one line.
---@param label the leading word, such as `created`
---@param box the box as ci gives it
function M.summary(label: string, box: Box): string
    local left = M.left(box, os.time())
    return string.format(
        "%s %s (%s, %s, %s), %s, host %s",
        label,
        interp(box.name),
        interp(box.target),
        interp(box.shape),
        project_list(box),
        left == "" and interp(box.state) or left,
        interp(present(box.tailnet_name) or "-")
    )
end

---Refuse unless `ci` is on PATH.
function M.need_ci()
    if not dev_os.which("ci") then
        command.die(MISSING_CI)
    end
end

---Gather the parsed flags and arguments of a box subcommand into one table.
---@param ctx the subcommand's context, whose `name` heads the messages
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
function M.gather(ctx: command.Ctx, opts: Flags, args: Words): Args
    local parsed: Args = {
        keep = opts.keep == true,
        priority = opts.priority == true,
        yes = opts.yes == true,
        all = opts.all == true,
        json = opts.json == true,
        ssh = opts.ssh == true,
        no_archive = opts.no_archive == true,
        target = opts.target,
        shape = opts.shape,
        arch = opts.arch,
        by = opts.by,
        wait = if opts.wait ~= nil then ciclient.duration(opts.wait) else nil,
        pos = {},
    }
    local ttl = opts.ttl
    if ttl ~= nil and parsed.keep then
        command.usage_error(ctx, "--ttl and --keep cannot be combined")
    end
    if ttl ~= nil then
        M.need_ci()
        local lifetime, refusal = ciclient.ttl(ttl)
        if lifetime == nil then
            command.usage_error(ctx, refusal or "The `--ttl` value is not a duration.")
        end
        parsed.ttl = lifetime
    end
    if args.box ~= nil then
        parsed.pos[1] = args.box
    end
    for _, word in ipairs(args.rest or args.projects or {}) do
        parsed.pos[#parsed.pos + 1] = word
    end
    return parsed
end

---Check a box name.
---@param name the name as typed
---@return whether it is 1 to 40 of a-z, 0-9 and -
local function valid_name(name: string): boolean
    return #name <= MAX_NAME and name:find("^[a-z0-9%-]+$") ~= nil
end

---Refuse a box name that breaks the rule.
---@param ctx the subcommand's context
---@param name the name as typed
local function check_name(ctx: command.Ctx, name: string)
    if not valid_name(name) then
        command.usage_error(
            ctx,
            "bad box name " .. name .. ", a name is 1 to " .. MAX_NAME .. " of a-z, 0-9 and -"
        )
    end
end

---Take the one positional argument as a checked box name.
---@param ctx the subcommand's context
---@param parsed the parsed arguments
function M.one_name(ctx: command.Ctx, parsed: Args): string
    if #parsed.pos == 0 then
        command.usage_error(ctx, "needs a box name")
    end
    if #parsed.pos > 1 then
        command.usage_error(ctx, "unexpected argument " .. parsed.pos[2])
    end
    check_name(ctx, parsed.pos[1])
    return parsed.pos[1]
end

type CallOpts = {
    ---what a spinner says on a terminal while ci runs, none by default
    label: string?,
}

---Read the box that a `ci box` document reports as retagged.
---@param doc the decoded document, which may be no table
---@return the first `retagged` entry, or nil when the list or its first entry is missing
local function first_retagged(doc: unknown): { [string]: unknown }?
    local retagged = field(doc, "retagged")
    if type(retagged) ~= "table" then
        return nil
    end

    -- type() proved a table, and an index into any table is safe
    local first = (retagged :: { unknown })[1]
    if type(first) == "table" then
        -- type() proved a table, and a lookup in any table is safe
        return first :: { [string]: unknown }
    end
    return nil
end

---Print a failed ci document's message, or its raw text, to standard error.
---@param sub the subcommand's name, for the messages
---@param doc the decoded document, which may be no table
---@param out the text the document was decoded from
local function report_failure(sub: string, doc: unknown, out: string)
    local message: unknown = nil
    if field(doc, "ok") == false then
        message = field(field(doc, "error"), "message")
    end
    local first = first_retagged(doc)
    if type(message) ~= "string" and first ~= nil then
        message = first.error
    end
    if type(message) == "string" then
        command.note("dev machine " .. sub .. ": " .. message)
    elseif out ~= "" then
        stderr:write(out, "\n")
    end
end

---Name the word that heads the ci group of boxes.
---@return `machine` for a client at `MACHINE_PROTOCOL` or above, `box` below it
local function group(): string
    return if ciclient.machine_words() then "machine" else "box"
end

---Run `ci box` or `ci machine` with `--json` and decode its document.
---
---A failure ends the run with ci's code, after its error message goes to
---standard error, or its output when it is no error document.
---@param sub the subcommand's name, for the messages
---@param args the arguments after the group word
---@param opts the label a spinner says while ci runs
---@return the decoded `ok` document
---@return ci's output exactly as it printed it
function M.call(sub: string, args: { string }, opts: CallOpts?): (Doc, string)
    local argv = { "ci", group() }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    local raw: string, code: number
    if opts and opts.label then
        local spun, captured = ui.spin(ui.context(), opts.label, argv, { capture = true })
        code, raw = spun, captured or ""
    else
        raw, code = dev_os.capture(argv)
    end
    local out = raw:gsub("\n+$", "")
    local doc: unknown = json.decode(out)
    if code ~= 0 then
        report_failure(sub, doc, out)
        dev_os.exit(code or Exit.FAILED)
    end
    if field(doc, "ok") ~= true then
        command.die("The command `ci " .. argv[2] .. " " .. args[1] .. "` printed no ok document.")
    end

    -- ci answered ok, which only a table can say, and its document keeps this shape
    return doc :: Doc, raw
end

type Target = {
    ---the target's name
    target: string,
    ---`linux`, `windows` or `macos`, or `json.null`
    os: Nullable<string>,
    ---the machines that host it
    machines: { string },
    ---the image its boxes start from, or `json.null`
    image: Nullable<string>,
    ---the smallest shape it takes, `json.null` for no minimum
    min_shape: Nullable<string>,
    ---whether a box could start now
    can_take_box_now: boolean,
    ---why not, when it could not, or `json.null`
    reason: Nullable<string>,
}

type MachineFit = {
    ---the machine
    machine: string,
    ---`start`, `wait` or `never`, null when ci could not ask the machine
    fits: string,
    ---why it waits or never fits, or `json.null`
    reason: Nullable<string>,
    ---what to watch for, or `json.null`
    warning: Nullable<string>,
}

type ShapeTarget = {
    ---the target's name
    target: string,
    ---whether the shape is under the target's minimum
    below_min: boolean,
    ---how the shape fits each machine
    machines: { MachineFit },
}

type Shape = {
    ---the shape's name
    name: string,
    ---processor count
    cpu: number,
    ---memory in GiB
    memory_gib: number,
    ---whether ci picks it when none is named
    default: boolean,
    ---how it fits each target
    targets: { ShapeTarget },
}

type TargetsDoc = {
    ---true for a document ci succeeded with
    ok: boolean,
    ---the targets a box can run on
    targets: { Target }?,
}

type ShapesDoc = {
    ---true for a document ci succeeded with
    ok: boolean,
    ---the shapes a box can have
    shapes: { Shape }?,
    ---the machines ci reports
    machines: { Machine }?,
    ---the cap ci reports
    cap: Cap?,
}

type TargetsOpts = {
    ---the target the shapes document is limited to
    target: string?,
}

type TargetRow = {
    ---the target's name
    target: string,
    ---the names a job may use in its place, a list that may be empty
    aliases: { string }?,
    ---the machine that offers it
    machine: string,
    ---the image verdict, `ok` or what is wrong with it
    image: Nullable<string>,
    ---the agent build, `linux-x86_64 (nix, rev 0123456789ab)` or `no agent`
    agent: Nullable<string>,
    ---whether a job can run on the machine, which takes an agent and a safe image
    usable: boolean?,
    ---why the target takes no new launches, or `json.null`
    drained: Nullable<string>,
    ---why the machine takes no new launches, or `json.null`
    held: Nullable<string>,
}

---Run `ci box` or `ci machine` for a subcommand that answers with one box.
---@param sub the subcommand's name, for the messages
---@param args the arguments after the group word
---@param opts the label a spinner says while ci runs
function M.one(sub: string, args: { string }, opts: CallOpts?): Box
    local found = M.call(sub, args, opts).box
    if found == nil or type(found) ~= "table" then
        return command.die("The command `ci " .. group() .. " " .. args[1] .. "` printed no box.")
    end
    return found
end

---The default project: the project root's directory name.
---@param root absolute path of the project root
---@return the name, or nil outside a project or for a name that starts with `-`
function M.default_project(root: string): string?
    if
        not (fs.is_dir(root .. "/.jj") or fs.exists(root .. "/.git") or fs.is_dir(root .. "/.dev"))
    then
        return nil
    end
    local name = root:match("([^/]+)/*$")
    if not name then
        return nil
    end
    if name:sub(1, 1) == "-" then
        command.note(
            "Not using " .. name .. " as the default project. A project name cannot start with -."
        )
        return nil
    end
    return name
end

---Add a flag to an argument list, with its value when it has one.
---@param args the list to extend
---@param flag the flag, such as `--ttl`
---@param value the flag's value, `true` for a bare flag, nil or false to add nothing
local function append_flag(args: { string }, flag: string, value: (string | boolean)?)
    if not value then
        return
    end
    args[#args + 1] = flag
    if value ~= true then
        args[#args + 1] = value
    end
end

---Work out who asks for a box.
---@param by the `--by` label, if given
---@return the label, else `DEV_AGENT`, else `human:` and the user at a terminal
local function requester(by: string?): string
    if by then
        return by
    end
    local agent = dev_os.getenv("DEV_AGENT")
    if agent and agent ~= "" then
        return agent
    end
    if dev_os.isatty(0) then
        local user, logname = dev_os.getenv("USER"), dev_os.getenv("LOGNAME")
        if user and user ~= "" then
            return "human:" .. user
        elseif logname and logname ~= "" then
            return "human:" .. logname
        end
    end
    command.die("Cannot tell who asks. Set DEV_AGENT or pass --by LABEL, such as --by human:$USER.")
    return ""
end

---Say a created box in one line.
---@param box the box as ci gives it
---@return `Created <name> · <target> @ <machine> · <shape> · <time left> · dev connect <name>`
function M.created_line(box: Box): string
    local machine: unknown = present(box.machine)
    local left = M.left(box, os.time())
    return string.format(
        "Created %s · %s%s · %s · %s · dev connect %s",
        interp(box.name),
        interp(box.target),
        machine and " @ " .. tostring(machine) or "",
        interp(box.shape),
        left == "" and interp(box.state) or left,
        interp(box.name)
    )
end

---Create a box and print its summary.
---@param opts what to create
function M.create(opts: CreateOpts): Box
    local args = { if ciclient.new_forms() then "new" else "create" }
    append_flag(args, "--target", opts.target)
    append_flag(args, if ciclient.machine_words() then "--size" else "--shape", opts.shape)
    append_flag(args, "--arch", opts.arch)
    append_flag(args, "--by", requester(opts.by))
    append_flag(args, "--ttl", opts.ttl)
    append_flag(args, "--keep", opts.keep)
    append_flag(args, "--priority", opts.priority)
    append_flag(args, "--wait", opts.wait)
    args[#args + 1] = "--json"
    if #opts.projects > 0 then
        args[#args + 1] = "--"
        for _, project in ipairs(opts.projects) do
            args[#args + 1] = project
        end
    end
    local created = M.one("new", args)
    print(M.created_line(created))
    return created
end

---Build the arguments of a one-box subcommand.
---@param sub the ci subcommand
---@param name the box name
---@param parsed the parsed arguments, for the lifetime flags
---@return the arguments after the group word
local function box_args(sub: string, name: string, parsed: Args?): { string }
    local args = { sub, name }
    if parsed and sub == "extend" and ciclient.machine_words() then
        args[#args + 1] = if parsed.keep then "keep" else parsed.ttl :: string
    elseif parsed then
        append_flag(args, "--ttl", parsed.ttl)
        append_flag(args, "--keep", parsed.keep)
    end
    args[#args + 1] = "--json"
    return args
end

---Name the user who runs dev.
---@return `USER`, else `LOGNAME`, nil when neither is set
local function current_user(): string?
    for _, name in ipairs({ "USER", "LOGNAME" }) do
        local value = dev_os.getenv(name)
        if value and value ~= "" then
            return value
        end
    end
    return nil
end

---Say what is happening in a box's tmux sessions.
---@param box the box as ci gives it
---@return `attached`, `idle 40m`, `?` when unread, `-` when none or not running
function M.activity(box: Box): string
    if present(box.state) ~= State.RUNNING then
        return "-"
    end
    local sessions = sessions_of(box.tmux_sessions)
    if sessions == nil then
        return "?"
    elseif #sessions == 0 then
        return "-"
    end
    local shortest: number? = nil
    for _, session in ipairs(sessions) do
        if field(session, "attached") == true then
            return "attached"
        end
        local idle = shape.number(field(session, "idle_seconds"))
        if idle ~= nil and (shortest == nil or idle < shortest) then
            shortest = idle
        end
    end
    if shortest == nil then
        return "idle"
    end
    return "idle " .. span(shortest)
end

---Say who made a box.
---@param box the box as ci gives it
---@param user the user who runs dev
---@return `you`, `agent`, another human's name, or ci's label as it is
function M.who(box: Box, user: string?): string
    local made = cell(box.created_by)
    local human = made:match("^human:(.+)$")
    if human then
        return human == user and "you" or human
    elseif made:find("^agent:") then
        return "agent"
    end
    return made == "" and "-" or made
end

local BAR_WIDTH = 20

type BarLine = {
    ---amount filled
    used: number,
    ---amount that fills the bar
    total: number,
    ---what the numbers say
    words: string,
}

---Draw a bar and the words beside it, or the words alone off a terminal.
---@param screen drawing settings
---@param opts the fill and the words
local function bar_line(screen: ui.Context, opts: BarLine): string
    local bar = ui.bar(screen, { used = opts.used, total = opts.total, width = BAR_WIDTH })
    return bar == "" and opts.words or bar .. " " .. opts.words
end

---Draw the room lines: the hub's Boxes line, then each machine's.
---@param screen drawing settings
---@param doc ci's document
local function room_lines(screen: ui.Context, doc: Doc): { string }
    local machines: { Machine } = {}
    if doc.machines then
        machines = doc.machines
    end
    local width = 0
    for _, machine in ipairs(machines) do
        width = math.max(width, text.width(cell(machine.name)))
    end
    local lines: { string } = {}
    local cap = doc.cap
    if cap and present(cap.running) ~= nil and present(cap.running_max) ~= nil then
        local more = math.max(cap.running_max - cap.running, 0)
        lines[#lines + 1] = string.rep(" ", width)
            .. (width > 0 and text.GAP or "")
            .. "Boxes   "
            .. bar_line(screen, {
                used = cap.running,
                total = cap.running_max,
                words = string.format(
                    "%d of %d running · %d more can start",
                    cap.running,
                    cap.running_max,
                    more
                ),
            })
    end
    for _, machine in ipairs(machines) do
        local name = cell(machine.name)
        local head = ui.paint(screen, name, ui.Style.BOLD)
            .. string.rep(" ", width - text.width(name))
            .. text.GAP
        if machine.reachable == false then
            lines[#lines + 1] = head .. ui.paint(screen, "unreachable", ui.Style.DIM)
        else
            local blank = string.rep(" ", width) .. text.GAP
            lines[#lines + 1] = head .. string.format("Boxes   %d running", machine.running)
            local used = machine.memory_limits_gib
            local free = machine.new_box_room_gib
            local host_total = shape.number(present(machine.host_total_gib))
            local total = host_total or used + math.max(free, 0)
            local room = if free < 0
                then string.format("overcommitted by %g GiB", -free)
                else string.format("%g GiB free", free)
            lines[#lines + 1] = blank
                .. "Memory  "
                .. bar_line(screen, {
                    used = used,
                    total = total,
                    words = string.format("%g of %g GiB used · %s", used, total, room),
                })
        end
    end
    return lines
end

local LS_HEADERS =
    { "NAME", "TARGET", "STATE", "ACTIVITY", "WHO", "SHAPE", "PROJECTS", "TIME LEFT" }

type LsRowOpts = {
    ---drawing settings
    screen: ui.Context,
    ---the current time in seconds since the epoch
    now: number,
    ---the user who runs dev
    user: string?,
}

---The cells of a box's row in `ls`.
---@param box the box as ci gives it
---@param opts how to draw the row
---@return name, target, state, activity, who, shape, projects and time left
local function ls_row(box: Box, opts: LsRowOpts): { TableCell }
    local screen, now, user = opts.screen, opts.now, opts.user
    local mark = " "
    if present(box.state) == State.RUNNING then
        mark = ui.mark(screen, ui.Mark.RUNNING)
    elseif present(box.state) == State.STOPPED then
        mark = ui.mark(screen, ui.Mark.STOPPED)
    end
    local machine: unknown = present(box.machine)
    local left = M.left(box, now)
    return {
        mark .. " " .. ui.paint(screen, cell(box.name), ui.Style.BOLD),
        cell(box.target) .. (machine and " @ " .. tostring(machine) or ""),
        cell(box.state),
        M.activity(box),
        M.who(box, user),
        cell(box.shape),
        project_list(box),
        left == "" and "-" or left,
    }
end

---Show the room on each machine and the boxes.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.ls(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    if #parsed.pos > 0 then
        command.usage_error(ctx, "unexpected argument " .. parsed.pos[1])
    end
    M.need_ci()
    local ci_args = { "ls", "--json" }
    append_flag(ci_args, "--all", parsed.all)
    local doc, raw = M.call("ls", ci_args)
    if parsed.json then
        dev_os.stdout:write(raw)
        return 0
    end
    local screen = ui.context()
    if not screen.interactive then
        screen.width = math.huge
    end
    for _, line in ipairs(room_lines(screen, doc)) do
        print(line)
    end
    local boxes = doc.boxes or {}
    if #boxes == 0 then
        print("no boxes")
        return 0
    end
    local now, user = os.time(), current_user()
    local rows: { { TableCell } } = {}
    for i, listed in ipairs(boxes) do
        rows[i] = ls_row(listed, { screen = screen, now = now, user = user })
    end
    print()
    for _, line in ipairs(ui.table(screen, LS_HEADERS, rows)) do
        print(line)
    end
    return 0
end

type NothingFitsOpts = {
    ---what found no room, such as `no target`
    what: string,
    ---the machines whose running boxes could be stopped
    machines: { string },
}

type TableCell = string | {
    ---text shown in the cell
    text: string,
    ---style names from `Style` to paint the text with
    style: { string }?,
}

local Fit = { START = "start", WAIT = "wait", NEVER = "never" }
local WAITS_FOR_ROOM = "waits for room"
local OS_NAMES: { [string]: string } = { linux = "Linux", windows = "Windows", macos = "macOS" }

---Tell whether the user can answer a picker.
---@return whether standard input and output are a terminal
function M.interactive(): boolean
    return ui.context().interactive
end

---Name an operating system for a table.
---@param target the target as ci gives it
---@return `Linux`, `Windows`, `macOS`, or ci's word
local function os_name(target: Target): string
    local name = cell(target.os)
    return OS_NAMES[name] or name
end

---Find the smallest shape.
---@param shapes the shapes ci lists
---@return the name of the shape with the least memory, then the fewest CPUs, `-` for none
local function smallest_shape(shapes: { Shape }): string
    local best: Shape? = nil
    for _, candidate in ipairs(shapes) do
        if
            best == nil
            or candidate.memory_gib < best.memory_gib
            or (candidate.memory_gib == best.memory_gib and candidate.cpu < best.cpu)
        then
            best = candidate
        end
    end
    return best and cell(best.name) or "-"
end

---Name the least shape a target takes.
---@param target the target as ci gives it
---@param shapes the shapes ci lists
---@return `min_shape`, else the smallest shape
local function min_shape(target: Target, shapes: { Shape }): string
    return shape.text(present(target.min_shape)) or smallest_shape(shapes)
end

---Say why a target cannot take a box now.
---@param target the target as ci gives it
---@return ci's reason, else a plain one
local function why_not(target: Target): string
    local reason = cell(target.reason)
    return reason == "" and "cannot take a box now" or reason
end

---Say how much room a machine has.
---@param machine the machine as ci gives it
---@return `53 GiB free`, or `unreachable`
local function room_words(machine: Machine): string
    if machine.reachable == false then
        return "unreachable"
    end
    local room = shape.number(present(machine.new_box_room_gib))
    if room == nil then
        return "room unknown"
    end
    return string.format("%g GiB free", math.max(room, 0))
end

---Name a count of boxes that can still start.
---@param cap the cap ci reports
---@return `1 more box`, `2 more boxes`, or an empty string without a cap
local function more_boxes(cap: Cap?): string
    if not cap or present(cap.running) == nil or present(cap.running_max) == nil then
        return ""
    end
    local more = math.max(cap.running_max - cap.running, 0)
    return more .. (more == 1 and " more box" or " more boxes")
end

---List the machines the targets run on, in the order they first appear.
---@param targets the targets ci lists
local function machines_of(targets: { Target }): { string }
    local seen: { [string]: boolean } = {}
    local names: { string } = {}
    for _, target in ipairs(targets) do
        for _, name in ipairs(target.machines or {}) do
            if not seen[name] then
                seen[name] = true
                names[#names + 1] = name
            end
        end
    end
    return names
end

---Tell whether a list holds a name.
---@param list the names
---@param name the name to look for
local function has(list: { string }, name: string): boolean
    for _, item in ipairs(list) do
        if item == name then
            return true
        end
    end
    return false
end

---Find a machine by name.
---@param machines the machines ci reports
---@param name the machine's name
---@return the machine, nil when ci did not report it
local function find_machine(machines: { Machine }?, name: string): Machine?
    for _, machine in ipairs(machines or {}) do
        if machine.name == name then
            return machine
        end
    end
    return nil
end

---Say whether a target can take a box now.
---@param target the target as ci gives it
---@return a green `✓ fits`, or a dim reason
local function now_cell(target: Target): TableCell
    if target.can_take_box_now ~= true then
        return { text = why_not(target), style = { ui.Style.DIM } }
    end
    return { text = "✓ fits", style = { ui.Style.GREEN } }
end

---Show the targets a box can run, grouped by machine.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.targets(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    if #parsed.pos > 0 then
        command.usage_error(ctx, "unexpected argument " .. parsed.pos[1])
    end
    M.need_ci()
    local doc, shapes, raw = M.ci_targets("targets")
    if parsed.json then
        dev_os.stdout:write(raw:match("^[^\n]*\n?") or "")
        return 0
    end
    local targets: { Target } = doc.targets or {}
    if #targets == 0 then
        print("no targets")
        return 0
    end
    local screen = ui.context()
    if not screen.interactive then
        screen.width = math.huge
    end
    local first = true
    for _, name in ipairs(machines_of(targets)) do
        if not first then
            print()
        end
        first = false
        local machine = find_machine(shapes.machines, name)
        local head = ui.paint(screen, name, ui.Style.BOLD)
        if machine then
            local more = more_boxes(shapes.cap)
            head = head .. text.GAP .. room_words(machine) .. (more == "" and "" or " · " .. more)
        end
        print(head)
        local rows: { { TableCell } } = {}
        for _, target in ipairs(targets) do
            if has(target.machines or {}, name) then
                rows[#rows + 1] = {
                    cell(target.target),
                    os_name(target),
                    cell(target.image),
                    min_shape(target, shapes.shapes or {}),
                    now_cell(target),
                }
            end
        end
        local headers = { "TARGET", "OS", "IMAGE", "MIN SHAPE", "NOW" }
        for _, line in ipairs(ui.table(screen, headers, rows, { bold_column = 1 })) do
            print("  " .. line)
        end
    end
    return 0
end

---Stop with a message that names the boxes whose machines are full.
---@param opts what found no room, and the machines to look at
local function nothing_fits(opts: NothingFitsOpts): never
    local running: { string } = {}
    for _, listed in ipairs(M.call("new", { "ls", "--json" }).boxes or {}) do
        local on: unknown = present(listed.machine)
        if present(listed.state) == State.RUNNING and on then
            for _, name in ipairs(opts.machines) do
                if on == name then
                    running[#running + 1] = cell(listed.name)
                end
            end
        end
    end
    local advice = if #running > 0
        then `Stop a running box to make room: {table.concat(running, ", ")}.`
        else "No box is running on its machines."
    local what = opts.what:sub(1, 1):upper() .. opts.what:sub(2)
    command.note(`{what} fits now. {advice}`)
    return dev_os.exit(Exit.FAILED)
end

---Run a picker, ending the run when the user backs out.
---@param items the rows
---@param opts how to show them
---@return the picked row's value
local function choose(items: { picker.Item }, opts: picker.Opts): string
    local ok, picked = pcall(picker.run, ui.context(), items, opts)
    if not ok then
        command.note(tostring(picked))
        dev_os.exit(Exit.FAILED)
    end
    if type(picked) == "string" and picked ~= "" then
        return picked
    end
    return dev_os.exit(Exit.FAILED)
end

---Collect each machine's room into a picker note.
---@param machines the machines ci reports
---@param names the machines to name
---@return such as `example-box 53 GiB free`
local function room_note(machines: { Machine }?, names: { string }): string
    local parts: { string } = {}
    for _, name in ipairs(names) do
        local machine = find_machine(machines, name)
        if machine then
            parts[#parts + 1] = name .. " " .. room_words(machine)
        end
    end
    return table.concat(parts, ", ")
end

---Sum up how a shape fits the machines that could host a target.
---@param entry the shape's entry for the target
---@return `start`, `wait` or `never`, null when ci could not ask the machine
---@return the reason it never fits, or what to watch for
local function fit_of(entry: ShapeTarget?): (string, string?)
    if not entry or entry.below_min == true then
        return Fit.NEVER, nil
    end
    local waits: MachineFit? = nil
    local never_reason: string? = nil
    for _, fit in ipairs(entry.machines or {}) do
        if fit.fits == Fit.WAIT then
            waits = waits or fit
        elseif fit.fits == Fit.START then
            return Fit.START, shape.text(present(fit.warning))
        else
            never_reason = never_reason or shape.text(present(fit.reason))
        end
    end
    if waits then
        return Fit.WAIT, shape.text(present(waits.warning))
    end
    return Fit.NEVER, never_reason
end

---Find how a shape fits a target.
---@param size the shape
---@param name the target's name
---@return the shape's entry for the target, nil when no entry names the target
local function shape_entry(size: Shape, name: string): ShapeTarget?
    for _, candidate in ipairs(size.targets or {}) do
        if candidate.target == name then
            return candidate
        end
    end
    return nil
end

---Run a ci command that prints one document a line and decode each line.
---
---A failure ends the run with ci's code, after the error message of each failing line goes to
---standard error.
---@param sub the subcommand's name, for the messages
---@param argv the command and its arguments
---@return the decoded lines
---@return ci's output exactly as it printed it
local function ci_docs(sub: string, argv: { string }): ({ unknown }, string)
    local raw, code = dev_os.capture(argv)
    local docs: { unknown }, texts: { string } = {}, {}
    for line in raw:gmatch("[^\n]+") do
        texts[#texts + 1] = line
        docs[#texts] = json.decode(line)
    end
    if code ~= 0 then
        if #texts == 0 then
            report_failure(sub, nil, "")
        end
        for i, line in ipairs(texts) do
            if field(docs[i], "ok") ~= true then
                report_failure(sub, docs[i], line)
            end
        end
        dev_os.exit(code or Exit.FAILED)
    end
    return docs, raw
end

---Name the operating system an agent build is for.
---@param agent the row's `agent`
---@return the word before the first `-`, such as `linux`, nil for `no agent` and the like
local function os_of(agent: unknown): string?
    local text = shape.text(present(agent))
    return text and text:match("^(%a+)%-")
end

---Say whether a target can take a box now, and why not.
---@param entry the entry of the target's least shape
---@param rows the target's rows
---@return whether a machine that is not drained, held or unusable starts the shape now
---@return why not, nil when it can or ci gave no reason
local function takes_now(entry: ShapeTarget?, rows: { TargetRow }): (boolean, string?)
    local barred: { [string]: string } = {}
    for _, row in ipairs(rows) do
        local why = shape.text(present(row.drained)) or shape.text(present(row.held))
        barred[row.machine] = why or (row.usable == false and "not usable" or nil)
    end
    local reason: string? = nil
    for _, fit in ipairs(entry and entry.machines or {}) do
        if fit.fits == Fit.START and barred[fit.machine] == nil then
            return true, nil
        end
        reason = reason or barred[fit.machine] or shape.text(present(fit.reason))
    end
    return false, reason
end

---Build the targets a box can run from the rows `ci target ls` lists and the shapes `ci box
---targets` lists.
---
---A target without an entry in any shape makes no boxes and is left out. Each keeps the machines
---its shapes name, in the order of its rows.
---@param rows the rows of `ci target ls`
---@param shapes the shapes ci lists
---@return the targets, in the order their first row appears
local function targets_of(rows: { TargetRow }, shapes: { Shape }): { Target }
    local order: { string } = {}
    local grouped: { [string]: { TargetRow } } = {}
    for _, row in ipairs(rows) do
        if grouped[row.target] == nil then
            grouped[row.target] = {}
            order[#order + 1] = row.target
        end
        table.insert(grouped[row.target], row)
    end
    local targets: { Target } = {}
    for _, name in ipairs(order) do
        local hosts: { [string]: boolean } = {}
        local least: Shape? = nil
        local entry: ShapeTarget? = nil
        for _, size in ipairs(shapes) do
            local found = shape_entry(size, name)
            for _, fit in ipairs(found and found.machines or {}) do
                hosts[fit.machine] = true
            end
            if found and least == nil and found.below_min ~= true then
                least, entry = size, found
            end
        end
        local members: { TargetRow } = {}
        local machines: { string } = {}
        for _, row in ipairs(grouped[name]) do
            if hosts[row.machine] then
                members[#members + 1] = row
                machines[#machines + 1] = row.machine
            end
        end
        if #members > 0 then
            local can, why = takes_now(entry, members)
            targets[#targets + 1] = {
                target = name,
                os = os_of(members[1].agent) or json.null,
                machines = machines,
                image = members[1].image,
                min_shape = least and least.name or json.null,
                can_take_box_now = can,
                reason = why or json.null,
            }
        end
    end
    return targets
end

---Read the box targets from a client at `SPLIT_TARGETS_PROTOCOL` or above.
---@param sub the subcommand's name, for the messages
---@param target the target the shapes are limited to, by name or alias
---@return the targets document, built from the rows
---@return the decoded shapes document
---@return both outputs, the rows' first
local function split_targets(sub: string, target: string?): (TargetsDoc, ShapesDoc, string)
    -- Read the rows of every target
    local listed, listed_raw = ci_docs(sub, { "ci", "target", "ls", "--json" })
    local rows = field(listed[1], "targets")
    if type(rows) ~= "table" then
        command.die("The command `ci target ls --json` printed no targets document.")
    end

    -- type() proved a table, and each row keeps the shape ci documents
    local kept = rows :: { TargetRow }
    local named = target
    if target then
        local matching: { TargetRow } = {}
        for _, row in ipairs(kept) do
            if row.target == target or has(row.aliases or {}, target) then
                named = row.target
                matching[#matching + 1] = row
            end
        end
        kept = matching
    end
    local argv = { "ci", group(), if ciclient.machine_words() then "sizes" else "targets" }
    if named then
        argv[#argv + 1] = "--target"
        argv[#argv + 1] = named
    end
    argv[#argv + 1] = "--json"
    local docs, shapes_raw = ci_docs(sub, argv)
    if field(docs[1], "ok") ~= true then
        command.die("The command `" .. table.concat(argv, " ", 1, 3) .. "` printed no ok document.")
    end

    -- ci answered ok, which only a table can say, and the document keeps its shape
    local shapes = docs[1] :: ShapesDoc
    return { ok = true, targets = targets_of(kept, shapes.shapes or {}) },
        shapes,
        listed_raw .. shapes_raw
end

---Run `ci box targets --json` on a client from protocol 134 up to the one before
---`SPLIT_TARGETS_PROTOCOL`, which prints the targets document and then the shapes document, one per
---line.
---@param sub the subcommand's name, for the messages
---@param target the target the shapes document is limited to
---@return the decoded targets document
---@return the decoded shapes document
---@return ci's output exactly as it printed it
local function paired_targets(sub: string, target: string?): (TargetsDoc, ShapesDoc, string)
    local TARGETS_DOCS = 2
    local argv = { "ci", "box", "targets" }
    if target then
        argv[#argv + 1] = "--target"
        argv[#argv + 1] = target
    end
    argv[#argv + 1] = "--json"
    local docs, raw = ci_docs(sub, argv)
    for i = 1, TARGETS_DOCS do
        if field(docs[i], "ok") ~= true then
            command.die("The command `ci box targets` printed no ok document.")
        end
    end

    -- ci answered ok for both lines, which only a table can say, and each keeps its shape
    return docs[1] :: TargetsDoc, docs[2] :: ShapesDoc, raw
end

---Read what a box can run.
---
---A client at `SPLIT_TARGETS_PROTOCOL` or above gives the targets in `ci target ls --json`, one row
---for each machine that offers each target, and the shapes in `ci box targets --json`. Dev builds
---each target from its rows and the shapes. An older client prints both documents from
---`ci box targets --json`. A failure ends the run with ci's code, after each failing request's
---error message goes to standard error.
---@param sub the subcommand's name, for the messages
---@param opts the target the shapes document is limited to
---@return the decoded targets document
---@return the decoded shapes document
---@return ci's output exactly as it printed it
function M.ci_targets(sub: string, opts: TargetsOpts?): (TargetsDoc, ShapesDoc, string)
    local target = opts and opts.target
    if ciclient.split_targets() then
        return split_targets(sub, target)
    end
    return paired_targets(sub, target)
end

---Sum up whether a target can take a box now, later or never.
---@param target the target as ci gives it
---@param shapes the shapes ci lists
---@return `start`, `wait` or `never`
local function target_fit(target: Target, shapes: { Shape }): string
    if target.can_take_box_now == true then
        return Fit.START
    end
    local least = min_shape(target, shapes)
    for _, size in ipairs(shapes) do
        if size.name == least then
            return (fit_of(shape_entry(size, target.target)))
        end
    end
    return Fit.NEVER
end

---Ask which target the box should run.
---@param project the project the box is for
local function pick_target(project: string?): string
    local doc, shapes = M.ci_targets("new")
    local targets: { Target } = doc.targets or {}
    local items: { picker.Item } = {}
    local enabled = 0
    for i, target in ipairs(targets) do
        local fits = target_fit(target, shapes.shapes or {})
        local cells = {
            cell(target.target),
            os_name(target) .. " · " .. cell(target.image),
            "from " .. min_shape(target, shapes.shapes or {}),
            "@ " .. table.concat(target.machines or {}, ","),
        }
        if fits == Fit.WAIT then
            cells[#cells + 1] = WAITS_FOR_ROOM .. " · " .. why_not(target)
        end
        items[i] = { value = cell(target.target), cells = cells }
        if fits == Fit.NEVER then
            items[i].disabled = why_not(target)
        else
            enabled = enabled + 1
        end
    end
    local names = machines_of(targets)
    if #targets == 0 then
        command.note("The ci client lists no targets.")
        dev_os.exit(Exit.FAILED)
    end
    if enabled == 0 then
        nothing_fits({ what = "no target", machines = names })
    end
    return choose(items, {
        title = "What should the " .. (project and project .. " " or "") .. "box run?",
        note = room_note(shapes.machines, names),
    })
end

---Ask which shape the box should have.
---@param target the target the box runs
local function pick_shape(target: string): string
    local _, doc = M.ci_targets("new", { target = target })
    local items: { picker.Item } = {}
    local enabled = 0
    local initial: string? = nil
    local names: { [string]: boolean } = {}
    for i, size in ipairs(doc.shapes or {}) do
        local entry = shape_entry(size, target)
        for _, fit in ipairs(entry and entry.machines or {}) do
            names[fit.machine] = true
        end
        local fits, note = fit_of(entry)
        local notes: { string } = {}
        if fits == Fit.WAIT then
            notes[1] = WAITS_FOR_ROOM
        end
        if fits ~= Fit.NEVER and note then
            notes[#notes + 1] = note
        end
        items[i] = {
            value = cell(size.name),
            cells = {
                cell(size.name),
                cell(size.cpu) .. " CPU",
                cell(size.memory_gib) .. " GiB",
                table.concat(notes, " · "),
            },
        }
        if fits == Fit.NEVER then
            items[i].disabled = entry
                    and entry.below_min == true
                    and "below " .. target .. "'s minimum"
                or note
                or "does not fit"
        else
            enabled = enabled + 1
        end
        if size.default == true then
            initial = cell(size.name)
        end
    end
    local machines: { string } = {}
    for _, machine in ipairs(doc.machines or {}) do
        if names[machine.name] then
            machines[#machines + 1] = machine.name
        end
    end
    if enabled == 0 then
        nothing_fits({ what = "no shape of " .. target, machines = machines })
    end
    return choose(items, {
        title = "Pick a shape for " .. target .. " on " .. table.concat(machines, ", "),
        note = room_note(doc.machines, machines),
        initial = initial,
    })
end

---Ask which target to run and then which shape, as `box new` does on a terminal.
---@param project the project the box is for
---@return the picked target
---@return the picked shape
function M.pick_create(project: string?): (string, string)
    local target = pick_target(project)
    return target, pick_shape(target)
end

---Create a box for 4 hours by default and wait until it runs.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.create_from_flags(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    M.need_ci()
    local projects = parsed.pos
    if #projects == 0 then
        local project = M.default_project(ctx.root)
        if project then
            projects = { project }
        end
    end
    local target, size = parsed.target, parsed.shape
    if M.interactive() and not target then
        target = pick_target(projects[1])
        if not size then
            size = pick_shape(target)
        end
    end
    M.create({
        target = target,
        shape = size,
        arch = parsed.arch,
        by = parsed.by,
        ttl = parsed.ttl,
        keep = parsed.keep,
        priority = parsed.priority,
        wait = parsed.wait,
        projects = projects,
    })
    return 0
end

---Render a box's tmux sessions.
---@param found the box as ci gives it
---@return `unknown`, `none` or the sessions with their state
local function tmux_text(found: Box): string
    local sessions = sessions_of(found.tmux_sessions)
    if sessions == nil then
        return "unknown"
    elseif #sessions == 0 then
        return "none"
    end
    local items: { string } = {}
    for i, session in ipairs(sessions) do
        local idle = shape.number(field(session, "idle_seconds")) or 0
        local state = field(session, "attached") == true and "attached" or "idle " .. span(idle)
        items[i] = interp(field(session, "name")) .. " (" .. state .. ")"
    end
    return table.concat(items, ", ")
end

type PickNameOpts = {
    ---the subcommand's name, for ci's messages
    sub: string,
    ---the picker's title
    title: string,
    ---whether the command can act on a box
    keep: (box: Box) -> boolean,
    ---what to say when no box qualifies
    none: string,
    ---words that follow the example name in the usage error
    example: string?,
    ---whether a single row skips the screen
    auto: boolean?,
    ---whether more positional arguments may follow the name
    rest: boolean?,
}

---Take the box from the arguments, or pick one on a terminal.
---@param ctx the subcommand's context
---@param parsed the parsed arguments
---@param opts how to pick
---@return the box name
---@return the list ci gave when dev asked for it
local function pick_name(ctx: command.Ctx, parsed: Args, opts: PickNameOpts): (string, { Box }?)
    if #parsed.pos > 0 then
        if not opts.rest and #parsed.pos > 1 then
            command.usage_error(ctx, "unexpected argument " .. parsed.pos[2])
        end
        check_name(ctx, parsed.pos[1])
        return parsed.pos[1], nil
    end
    if not M.interactive() then
        command.usage_error(
            ctx,
            "No box given and no terminal to pick one. Pass a name, like dev "
                .. ctx.name
                .. " ci-example"
                .. (opts.example or "")
                .. "."
        )
    end
    M.need_ci()
    local boxes = M.call(opts.sub, { "ls", "--json" }).boxes or {}
    local now = os.time()
    local items: { picker.Item } = {}
    for _, candidate in ipairs(boxes) do
        if opts.keep(candidate) then
            items[#items + 1] = { value = candidate.name, cells = M.row(candidate, now) }
        end
    end
    if #items == 0 then
        command.note(opts.none)
        dev_os.exit(Exit.FAILED)
    end
    local pick_opts: picker.Opts = { title = opts.title, auto = opts.auto }
    local ok, picked = pcall(picker.run, ui.context(), items, pick_opts)
    if not ok then
        command.note(tostring(picked))
        dev_os.exit(Exit.FAILED)
    end
    local value = if type(picked) == "string" then picked else ""
    if value == "" then
        dev_os.exit(Exit.FAILED)
    end
    return value, boxes
end

---Make a filter for boxes in one state.
---@param state the state a box must be in
local function in_state(state: string): (Box) -> boolean
    return function(candidate: Box): boolean
        return present(candidate.state) == state
    end
end

---Keep every box.
local function any_box(): boolean
    return true
end

---Show one box as key: value lines.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.show(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    local name = pick_name(ctx, parsed, {
        sub = "show",
        title = "Show which box?",
        keep = any_box,
        none = "There are no boxes to show.",
        auto = true,
    })
    M.need_ci()
    local doc, raw = M.call("show", box_args("show", name))
    if parsed.json then
        dev_os.stdout:write(raw)
        return 0
    end
    local found = doc.box
    if found == nil or type(found) ~= "table" then
        return command.die("The command `ci " .. group() .. " show` printed no box.")
    end
    local lines = {
        "name: " .. interp(found.name),
        "state: " .. interp(found.state),
        "target: " .. interp(found.target),
        "shape: " .. interp(found.shape),
        "cpu: " .. interp(found.cpu),
        "memory_gib: " .. interp(found.memory_gib),
        "projects: " .. project_list(found),
        "tailnet_name: " .. interp(present(found.tailnet_name) or "-"),
        "created_by: " .. interp(found.created_by),
        "ttl_hours: " .. interp(present(found.ttl_hours) or "kept"),
    }
    local stamps: { [string]: unknown } = {
        expires_at = found.expires_at,
        stopped_at = found.stopped_at,
        delete_after = found.delete_after,
    }
    for _, key in ipairs({ "expires_at", "stopped_at", "delete_after" }) do
        if present(stamps[key]) ~= nil then
            lines[#lines + 1] = key .. ": " .. interp(stamps[key])
        end
    end
    if found.state == State.RUNNING then
        lines[#lines + 1] = "tmux_sessions: " .. tmux_text(found)
    end
    local archive: unknown = present(found.archive)
    if archive ~= nil then
        lines[#lines + 1] = "archive: " .. interp(field(archive, "path"))
    end
    if present(found.error) ~= nil then
        lines[#lines + 1] = "error: " .. interp(found.error)
    end
    print(table.concat(lines, "\n"))
    return 0
end

---Stop a box, which ci deletes later unless it is resumed.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.stop(opts: Flags, args: Words, ctx: command.Ctx): number
    local name = pick_name(ctx, M.gather(ctx, opts, args), {
        sub = "stop",
        title = "Stop which box?",
        keep = in_state(State.RUNNING),
        none = "There are no running boxes to stop.",
        auto = false,
    })
    M.need_ci()
    local stopped = M.one("stop", box_args("stop", name))
    local line = "stopped " .. interp(stopped.name)
    local at = M.parse_time(present(stopped.delete_after))
    if at then
        local days = math.max(math.ceil((at - os.time()) / SECONDS_PER_DAY), 0)
        line = line .. ", deleted in " .. days .. "d unless resumed"
    end
    print(line)
    return 0
end

---Start a stopped box again.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.resume(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    local name = pick_name(ctx, parsed, {
        sub = "resume",
        title = "Resume which box?",
        keep = in_state(State.STOPPED),
        none = "There are no stopped boxes to resume.",
        auto = true,
    })
    M.need_ci()
    print(M.summary("resumed", M.one("resume", box_args("resume", name, parsed))))
    return 0
end

---Replace a running box's lifetime, counted from now.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.extend(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    if not parsed.ttl and not parsed.keep then
        command.usage_error(ctx, "needs --ttl HOURS or --keep")
    end
    local name = pick_name(ctx, parsed, {
        sub = "extend",
        title = "Extend which box?",
        keep = in_state(State.RUNNING),
        none = "There are no running boxes to extend.",
        example = " --keep",
        auto = true,
    })
    M.need_ci()
    print(M.summary("extended", M.one("extend", box_args("extend", name, parsed))))
    return 0
end

---Move a box to another target its machine offers.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.retag(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    local name = M.one_name(ctx, parsed)
    if not parsed.target then
        return command.usage_error(ctx, "needs --target TARGET")
    end
    M.need_ci()
    local argv = if ciclient.machine_words()
        then { "move", name, parsed.target, "--json" }
        else { "retag", name, "--target", parsed.target, "--json" }
    local doc = M.call("retag", argv)
    local first = first_retagged(doc)
    if first == nil then
        command.die("The command `ci " .. group() .. " " .. argv[1] .. "` printed no box.")
    end
    print("retagged " .. interp(name) .. " to " .. interp(parsed.target))
    return 0
end

---Reinstall a running box's tools.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.tools_install(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    local name = pick_name(ctx, parsed, {
        sub = "tools install",
        title = "Install tools on which box?",
        keep = in_state(State.RUNNING),
        none = "There are no running boxes to install tools on.",
        auto = true,
        rest = true,
    })
    local ci_args = { "tools", "install", name, "--json" }
    if #parsed.pos > 1 then
        ci_args[#ci_args + 1] = "--"
        for i = 2, #parsed.pos do
            ci_args[#ci_args + 1] = parsed.pos[i]
        end
    end
    M.need_ci()
    local installed = M.call("tools install", ci_args).installed or {}
    if #installed == 0 then
        print("no projects")
    end
    for _, item in ipairs(installed) do
        if item.manifest == true then
            print(interp(item.project) .. ": tools installed")
        else
            print(interp(item.project) .. ": no .dev/tools.tsv, nothing installed")
        end
    end
    return 0
end

---Tell whether a question can be asked on the controlling terminal.
---@return whether `/dev/tty` opens
local function can_ask(): boolean
    local fd = term.open_tty()
    if not fd then
        return false
    end
    term.close(fd)
    return true
end

---Tell whether a tmux session is attached to a box.
---@param boxes the boxes ci lists
---@param name the box's name
local function is_attached(boxes: { Box }, name: string): boolean
    for _, candidate in ipairs(boxes) do
        if candidate.name == name then
            for _, session in ipairs(sessions_of(candidate.tmux_sessions) or {}) do
                if field(session, "attached") == true then
                    return true
                end
            end
        end
    end
    return false
end

---Word the question that guards a delete.
---@param name the box's name
---@param no_archive whether the projects are not archived
---@param attached whether a session is attached
---@return what is asked
---@return what would be lost
function M.delete_prompt(name: string, no_archive: boolean, attached: boolean): (string, string)
    local question, consequence = "Delete " .. name .. "?", "Its projects are archived first."
    if no_archive then
        question, consequence =
            "Delete " .. name .. " without an archive?", "Anything not pushed is lost."
    end
    if attached then
        consequence = "You're attached to it. " .. consequence
    end
    return question, consequence
end

---Archive a box's projects and delete it, asking first on a terminal unless `-y` is given.
---@param opts the flags the spec parsed
---@param args the arguments the spec parsed
---@param ctx the command's context
---@return the exit code
function M.delete(opts: Flags, args: Words, ctx: command.Ctx): number
    local parsed = M.gather(ctx, opts, args)
    local name, boxes = pick_name(ctx, parsed, {
        sub = "rm",
        title = "Delete which box?",
        keep = any_box,
        none = "There are no boxes to delete.",
        example = " -y",
        auto = false,
    })
    if not parsed.yes then
        if not can_ask() then
            command.usage_error(ctx, "no terminal to ask on, pass -y to delete " .. name)
        end
        M.need_ci()
        local known: { Box }
        if boxes then
            known = boxes
        else
            local raw, code = dev_os.capture({ "ci", group(), "ls", "--json" })
            local doc: unknown = if code == 0 then json.decode(raw) else nil
            local listed = field(doc, "boxes")

            -- type() proved a table, and ci lists its boxes as an array of this shape
            known = if type(listed) == "table" then listed :: { Box } else {}
        end
        local question, consequence =
            M.delete_prompt(name, parsed.no_archive, is_attached(known, name))
        local screen = ui.context({ interactive = true, color = false })
        if not ui.confirm(screen, question, consequence) then
            command.note("not deleted")
            return Exit.FAILED
        end
    end
    M.need_ci()
    local ci_args = { if ciclient.new_forms() then "rm" else "delete", name }
    append_flag(ci_args, "--no-archive", parsed.no_archive)
    ci_args[#ci_args + 1] = "--json"
    local deleted = M.one("rm", ci_args, { label = "Deleting " .. name })
    local archive: unknown = present(deleted.archive)
    print(
        "Deleted "
            .. interp(deleted.name)
            .. " · "
            .. (archive == nil and "no archive" or "archive " .. interp(field(archive, "path")))
    )
    return 0
end

return M
