--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local term = require("@dev/term")
local text = require("@dev/text")
local ui = require("@dev/ui")
local picker = require("@dev/ui/picker")
local dev_command = require("@dev/command")

local present = json.present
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

type Project = {
    ---the project's name, or `json.null`
    name: any,
    ---where the project is on the box, or `json.null`
    path: any,
}

type Session = {
    ---the tmux session's name
    name: string,
    ---whether a client is attached
    attached: boolean,
    ---seconds since the last use, or `json.null`
    idle_seconds: any,
}

type Archive = {
    ---where ci wrote the archive
    path: string,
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
    tailnet_name: any,
    ---the user to log in as, shown for a single box, or `json.null`
    ssh_user: any,
    ---the machine the box runs on, or `json.null`
    machine: any,
    ---who made the box
    created_by: string,
    ---the lifetime in hours, `json.null` when kept
    ttl_hours: any,
    ---RFC 3339 time a running box ends, or `json.null`
    expires_at: any,
    ---RFC 3339 time the box was stopped, or `json.null`
    stopped_at: any,
    ---RFC 3339 time a stopped box is deleted, or `json.null`
    delete_after: any,
    ---the sessions, `json.null` when unknown
    tmux_sessions: any,
    ---the archive of a deleted box, or `json.null`
    archive: any,
    ---what went wrong with the box, or `json.null`
    error: any,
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
    host_total_gib: any,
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
    ---the projects `ci box install-tools` handled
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
---@param value any a decoded value
---@return string shown the value as text
local function interp(value)
    value = present(value)
    if value == nil then
        return "null"
    end
    return tostring(value)
end

---Render a decoded value for a table cell, null as nothing.
---@param value any a decoded value
---@return string shown the value as text, or an empty string
local function cell(value)
    value = present(value)
    if value == nil then
        return ""
    end
    return tostring(value)
end

---Count the seconds from the epoch to midnight UTC of a date.
---@param year integer the year
---@param month integer the month, 1 to 12
---@param day integer the day of the month
---@return integer seconds seconds since the epoch
local function midnight(year, month, day)
    if month <= 2 then
        year = year - 1
    end
    local era = math.floor(year / 400)
    local year_of_era = year - era * 400
    local month_index = (month + 9) % 12
    local day_of_year = math.floor((153 * month_index + 2) / 5) + day - 1
    local day_of_era = year_of_era * 365
        + math.floor(year_of_era / 4)
        - math.floor(year_of_era / 100)
        + day_of_year
    return (era * 146097 + day_of_era - 719468) * SECONDS_PER_DAY
end

---Read an RFC 3339 time, with optional fractional seconds and `Z` or an offset.
---@param stamp string? the time as ci writes it
---@return integer? seconds seconds since the epoch, nil when it does not parse
function M.parse_time(stamp)
    if type(stamp) ~= "string" then
        return nil
    end
    local y, mo, d, h, mi, s, rest =
        stamp:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
    if not y then
        return nil
    end
    rest = rest:gsub("^%.%d+", "")
    local offset = 0
    if rest ~= "Z" then
        local sign, oh, om = rest:match("^([+-])(%d%d):(%d%d)$")
        if not sign then
            return nil
        end
        offset = (tonumber(oh) * SECONDS_PER_HOUR + tonumber(om) * SECONDS_PER_MINUTE)
            * (sign == "+" and 1 or -1)
    end
    return midnight(tonumber(y), tonumber(mo), tonumber(d))
        + tonumber(h) * SECONDS_PER_HOUR
        + tonumber(mi) * SECONDS_PER_MINUTE
        + tonumber(s)
        - offset
end

---Name a span in its largest whole unit.
---@param seconds number the span
---@return string span days, hours or minutes, such as `6d`
local function span(seconds)
    if seconds >= SECONDS_PER_DAY then
        return math.floor(seconds / SECONDS_PER_DAY) .. "d"
    elseif seconds >= SECONDS_PER_HOUR then
        return math.floor(seconds / SECONDS_PER_HOUR) .. "h"
    end
    return math.floor(seconds / SECONDS_PER_MINUTE) .. "m"
end

---Say how long a box has left.
---@param box Box the box as ci gives it
---@param now integer the current time in seconds since the epoch
---@return string left `3h12m left`, `kept`, `deleted in 6d`, `expired`, `deleted soon`, or an empty string
function M.left(box, now)
    local state = present(box.state)
    local expires = present(box.expires_at)
    local delete_after = present(box.delete_after)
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
---@param box Box the box as ci gives it
---@return string names the names joined by commas, or `-` for none
local function project_list(box)
    local names = {}
    for _, project in ipairs(box.projects or {}) do
        names[#names + 1] = interp(project.name)
    end
    if #names == 0 then
        return "-"
    end
    return table.concat(names, ",")
end

---The cells of a box's row in `ls` and in the picker.
---@param box Box the box as ci gives it
---@param now integer the current time in seconds since the epoch
---@return string[] cells name, state, target, projects and time left
function M.row(box, now)
    return {
        cell(box.name),
        cell(box.state),
        cell(box.target),
        project_list(box),
        M.left(box, now),
    }
end

---Say a box in one line.
---@param label string the leading word, such as `created`
---@param box Box the box as ci gives it
---@return string line the summary line
function M.summary(label, box)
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
        dev_command.die(MISSING_CI)
    end
end

---Gather the parsed flags and arguments of a box subcommand into one table.
---@param ctx dev_command.Ctx the subcommand's context, whose `name` heads the messages
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@return Args parsed the flags and the positional arguments
function M.gather(ctx, opts, args)
    local parsed = {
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
        wait = opts.wait,
        pos = {},
    }
    if opts.ttl ~= nil then
        if not opts.ttl:find("^[1-9]%d*$") then
            dev_command.usage_error(ctx, "--ttl is a whole number of hours, not " .. opts.ttl)
        end
        parsed.ttl = opts.ttl
    end
    if args.box ~= nil then
        parsed.pos[1] = args.box
    end
    for _, word in ipairs(args.rest or args.projects or {}) do
        parsed.pos[#parsed.pos + 1] = word
    end
    if parsed.ttl and parsed.keep then
        dev_command.usage_error(ctx, "--ttl and --keep cannot be combined")
    end
    return parsed
end

---Check a box name.
---@param name string the name as typed
---@return boolean ok whether it is 1 to 40 of a-z, 0-9 and -
local function valid_name(name)
    return #name <= MAX_NAME and name:find("^[a-z0-9%-]+$") ~= nil
end

---Refuse a box name that breaks the rule.
---@param ctx dev_command.Ctx the subcommand's context
---@param name string the name as typed
local function check_name(ctx, name)
    if not valid_name(name) then
        dev_command.usage_error(
            ctx,
            "bad box name " .. name .. ", a name is 1 to " .. MAX_NAME .. " of a-z, 0-9 and -"
        )
    end
end

---Take the one positional argument as a checked box name.
---@param ctx dev_command.Ctx the subcommand's context
---@param parsed Args the parsed arguments
---@return string name the box name
function M.one_name(ctx, parsed)
    if #parsed.pos == 0 then
        dev_command.usage_error(ctx, "needs a box name")
    end
    if #parsed.pos > 1 then
        dev_command.usage_error(ctx, "unexpected argument " .. parsed.pos[2])
    end
    check_name(ctx, parsed.pos[1])
    return parsed.pos[1]
end

type CallOpts = {
    ---what a spinner says on a terminal while ci runs, none by default
    label: string?,
}

---Read the box that a `ci box` document reports as retagged.
---@param doc any the decoded document, which may be no table
---@return table<string, any>? entry the first `retagged` entry, or nil when the list is missing or its first entry is no table
local function first_retagged(doc)
    local retagged = type(doc) == "table" and doc.retagged or nil
    local first = type(retagged) == "table" and retagged[1] or nil
    if type(first) == "table" then
        return first
    end
    return nil
end

---Print a failed ci document's message, or its raw text, to standard error.
---@param sub string the subcommand's name, for the messages
---@param doc any the decoded document, which may be no table
---@param out string the text the document was decoded from
local function report_failure(sub, doc, out)
    local message = type(doc) == "table"
        and doc.ok == false
        and type(doc.error) == "table"
        and doc.error.message
    local first = first_retagged(doc)
    if type(message) ~= "string" and first ~= nil then
        message = first.error
    end
    if type(message) == "string" then
        dev_command.note("dev box " .. sub .. ": " .. message)
    elseif out ~= "" then
        stderr:write(out, "\n")
    end
end

---Run `ci box` with `--json` and decode its document.
---
---A failure ends the run with ci's code, after its error message goes to
---standard error, or its output when it is no error document.
---@param sub string the subcommand's name, for the messages
---@param args string[] the arguments after `ci box`
---@param opts CallOpts? `label`
---@return Doc doc the decoded `ok` document
---@return string raw ci's output exactly as it printed it
function M.call(sub, args, opts)
    local argv = { "ci", "box" }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    local raw, code
    if opts and opts.label then
        code, raw = ui.spin(ui.context(), opts.label, argv, { capture = true })
    else
        raw, code = dev_os.capture(argv)
    end
    local out = raw:gsub("\n+$", "")
    local doc = json.decode(out)
    if code ~= 0 then
        report_failure(sub, doc, out)
        dev_os.exit(code or Exit.FAILED)
    end
    if type(doc) ~= "table" or doc.ok ~= true then
        dev_command.die("The command `ci box " .. args[1] .. "` printed no ok document.")
    end
    return doc, raw
end

---Run `ci fleet targets --box --json`, which prints the targets document
---and then the shapes document, one per line.
---
---A failure ends the run with ci's code, after each failing request's error
---message goes to standard error.
---@param sub string the subcommand's name, for the messages
---@param opts { target: string? }? the target the shapes document is limited to
---@return Doc targets the decoded targets document
---@return Doc shapes the decoded shapes document
---@return string raw ci's output exactly as it printed it
function M.fleet(sub, opts)
    local FLEET_DOCS = 2
    local argv = { "ci", "fleet", "targets", "--box" }
    local target = opts and opts.target
    if target then
        argv[#argv + 1] = "--target"
        argv[#argv + 1] = target
    end
    argv[#argv + 1] = "--json"
    local raw, code = dev_os.capture(argv)
    local docs, texts = {}, {}
    for line in raw:gmatch("[^\n]+") do
        texts[#texts + 1] = line
        docs[#texts] = json.decode(line)
    end
    if code ~= 0 then
        if #texts == 0 then
            report_failure(sub, nil, "")
        end
        for i, line in ipairs(texts) do
            if type(docs[i]) ~= "table" or docs[i].ok ~= true then
                report_failure(sub, docs[i], line)
            end
        end
        dev_os.exit(code or Exit.FAILED)
    end
    for i = 1, FLEET_DOCS do
        if type(docs[i]) ~= "table" or docs[i].ok ~= true then
            dev_command.die("The command `ci fleet targets --box` printed no ok document.")
        end
    end
    return docs[1], docs[2], raw
end

---Run `ci box` for a subcommand that answers with one box.
---@param sub string the subcommand's name, for the messages
---@param args string[] the arguments after `ci box`
---@param opts CallOpts? `label`
---@return Box box the box in ci's document
function M.one(sub, args, opts)
    local found = M.call(sub, args, opts).box
    if type(found) ~= "table" then
        dev_command.die("The command `ci box " .. args[1] .. "` printed no box.")
    end
    return found
end

---The default project: the project root's directory name.
---@param root string absolute path of the project root
---@return string? name the name, or nil outside a project or for a name that starts with `-`
function M.default_project(root)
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
        dev_command.note(
            "Not using " .. name .. " as the default project. A project name cannot start with -."
        )
        return nil
    end
    return name
end

---Add a flag to an argument list, with its value when it has one.
---@param args string[] the list to extend
---@param flag string the flag, such as `--ttl`
---@param value string|boolean|nil the flag's value, `true` for a bare flag, nil or false to add nothing
local function append_flag(args, flag, value)
    if not value then
        return
    end
    args[#args + 1] = flag
    if value ~= true then
        args[#args + 1] = value
    end
end

---Work out who asks for a box.
---@param by string? the `--by` label, if given
---@return string by the label, else `DEV_AGENT`, else `human:` and the user at a terminal
local function requester(by)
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
    dev_command.die(
        "Cannot tell who asks. Set DEV_AGENT or pass --by LABEL, such as --by human:$USER."
    )
    return ""
end

---Say a created box in one line.
---@param box Box the box as ci gives it
---@return string line `Created <name> · <target> @ <machine> · <shape> · <time left> · dev connect <name>`
function M.created_line(box)
    local machine = present(box.machine)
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
---@param opts CreateOpts what to create
---@return Box box the created box
function M.create(opts)
    local args = { "create" }
    append_flag(args, "--target", opts.target)
    append_flag(args, "--shape", opts.shape)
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
    local created = M.one("create", args)
    print(M.created_line(created))
    return created
end

---Build the arguments of a one-box subcommand.
---@param sub string the ci subcommand
---@param name string the box name
---@param parsed Args? the parsed arguments, for the lifetime flags
---@return string[] args the arguments after `ci box`
local function box_args(sub, name, parsed)
    local args = { sub, name }
    if parsed then
        append_flag(args, "--ttl", parsed.ttl)
        append_flag(args, "--keep", parsed.keep)
    end
    args[#args + 1] = "--json"
    return args
end

---Name the user who runs dev.
---@return string? user `USER`, else `LOGNAME`, nil when neither is set
local function current_user()
    for _, name in ipairs({ "USER", "LOGNAME" }) do
        local value = dev_os.getenv(name)
        if value and value ~= "" then
            return value
        end
    end
    return nil
end

---Say what is happening in a box's tmux sessions.
---@param box Box the box as ci gives it
---@return string activity `attached`, `idle 40m`, `?` when unread, `-` when none or not running
function M.activity(box)
    if present(box.state) ~= State.RUNNING then
        return "-"
    end
    local sessions = present(box.tmux_sessions)
    if sessions == nil then
        return "?"
    elseif #sessions == 0 then
        return "-"
    end
    local shortest
    for _, session in ipairs(sessions) do
        if session.attached == true then
            return "attached"
        end
        local idle = present(session.idle_seconds)
        if idle ~= nil and (shortest == nil or idle < shortest) then
            shortest = idle
        end
    end
    return shortest == nil and "idle" or "idle " .. span(shortest)
end

---Say who made a box.
---@param box Box the box as ci gives it
---@param user string? the user who runs dev
---@return string who `you`, `agent`, another human's name, or ci's label as it is
function M.who(box, user)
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
---@param screen ui.Context drawing settings
---@param opts BarLine the fill and the words
---@return string drawn the bar, a space and the words
local function bar_line(screen, opts)
    local bar = ui.bar(screen, { used = opts.used, total = opts.total, width = BAR_WIDTH })
    return bar == "" and opts.words or bar .. " " .. opts.words
end

---Draw the room lines: the hub's Boxes line, then each machine's.
---@param screen ui.Context drawing settings
---@param doc Doc ci's document
---@return string[] lines the room lines
local function room_lines(screen, doc)
    local machines = {}
    if doc.machines then
        machines = doc.machines
    end
    local width = 0
    for _, machine in ipairs(machines) do
        width = math.max(width, text.width(cell(machine.name)))
    end
    local lines = {}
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
            local total = present(machine.host_total_gib) or used + math.max(free, 0)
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
---@param box Box the box as ci gives it
---@param opts LsRowOpts how to draw the row
---@return string[] cells name, target, state, activity, who, shape, projects and time left
local function ls_row(box, opts)
    local screen, now, user = opts.screen, opts.now, opts.user
    local mark = " "
    if present(box.state) == State.RUNNING then
        mark = ui.mark(screen, ui.Mark.RUNNING)
    elseif present(box.state) == State.STOPPED then
        mark = ui.mark(screen, ui.Mark.STOPPED)
    end
    local machine = present(box.machine)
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
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.ls(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    if #parsed.pos > 0 then
        dev_command.usage_error(ctx, "unexpected argument " .. parsed.pos[1])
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
    local now, user, rows = os.time(), current_user(), {}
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

local Fit = { START = "start", WAIT = "wait", NEVER = "never" }
local WAITS_FOR_ROOM = "waits for room"
local OS_NAMES = { linux = "Linux", windows = "Windows", macos = "macOS" }

type Target = {
    ---the target's name
    target: string,
    ---`linux`, `windows` or `macos`, or `json.null`
    os: any,
    ---the machines that host it
    machines: { string },
    ---the image its boxes start from, or `json.null`
    image: any,
    ---the smallest shape it takes, `json.null` for any
    min_shape: any,
    ---whether a box could start now
    can_take_box_now: boolean,
    ---why not, when it could not, or `json.null`
    reason: any,
}

type Fit = {
    ---the machine
    machine: string,
    ---`start`, `wait` or `never`, null when ci could not ask the machine
    fits: string,
    ---why it waits or never fits, or `json.null`
    reason: any,
    ---what to watch for, or `json.null`
    warning: any,
}

type ShapeTarget = {
    ---the target's name
    target: string,
    ---whether the shape is under the target's minimum
    below_min: boolean,
    ---how the shape fits each machine
    machines: { Fit },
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

---Tell whether the user can answer a picker.
---@return boolean ok whether standard input and output are a terminal
function M.interactive()
    return ui.context().interactive
end

---Name an operating system for a table.
---@param target Target the target as ci gives it
---@return string name `Linux`, `Windows`, `macOS`, or ci's word
local function os_name(target)
    local name = cell(target.os)
    return OS_NAMES[name] or name
end

---Find the smallest shape.
---@param shapes Shape[] the shapes ci lists
---@return string name the name of the shape with the least memory, then the fewest CPUs, `-` for none
local function smallest_shape(shapes)
    local best
    for _, shape in ipairs(shapes) do
        if
            best == nil
            or shape.memory_gib < best.memory_gib
            or (shape.memory_gib == best.memory_gib and shape.cpu < best.cpu)
        then
            best = shape
        end
    end
    return best and cell(best.name) or "-"
end

---Name the least shape a target takes.
---@param target Target the target as ci gives it
---@param shapes Shape[] the shapes ci lists
---@return string name `min_shape`, else the smallest shape
local function min_shape(target, shapes)
    return present(target.min_shape) or smallest_shape(shapes)
end

---Say why a target cannot take a box now.
---@param target Target the target as ci gives it
---@return string reason ci's reason, else a plain one
local function why_not(target)
    local reason = cell(target.reason)
    return reason == "" and "cannot take a box now" or reason
end

---Say how much room a machine has.
---@param machine Machine the machine as ci gives it
---@return string room `53 GiB free`, or `unreachable`
local function room_words(machine)
    if machine.reachable == false then
        return "unreachable"
    end
    local room = present(machine.new_box_room_gib)
    if room == nil then
        return "room unknown"
    end
    return string.format("%g GiB free", math.max(room, 0))
end

---Name a count of boxes that can still start.
---@param cap Cap? the cap ci reports
---@return string words `1 more box`, `2 more boxes`, or an empty string without a cap
local function more_boxes(cap)
    if not cap or present(cap.running) == nil or present(cap.running_max) == nil then
        return ""
    end
    local more = math.max(cap.running_max - cap.running, 0)
    return more .. (more == 1 and " more box" or " more boxes")
end

---List the machines the targets run on, in the order they first appear.
---@param targets Target[] the targets ci lists
---@return string[] names the machine names
local function machines_of(targets)
    local seen, names = {}, {}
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
---@param list string[] the names
---@param name string the name to look for
---@return boolean found whether the list has it
local function has(list, name)
    for _, item in ipairs(list) do
        if item == name then
            return true
        end
    end
    return false
end

---Find a machine by name.
---@param machines Machine[]? the machines ci reports
---@param name string the machine's name
---@return Machine? machine the machine, nil when ci did not report it
local function find_machine(machines, name)
    for _, machine in ipairs(machines or {}) do
        if machine.name == name then
            return machine
        end
    end
    return nil
end

---Show the targets a box can run, grouped by machine.
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.targets(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    if #parsed.pos > 0 then
        dev_command.usage_error(ctx, "unexpected argument " .. parsed.pos[1])
    end
    M.need_ci()
    local doc, shapes, raw = M.fleet("targets")
    if parsed.json then
        dev_os.stdout:write(raw:match("^[^\n]*\n?"))
        return 0
    end
    local targets = doc.targets or {}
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
        local rows = {}
        for _, target in ipairs(targets) do
            if has(target.machines or {}, name) then
                local now = { text = "✓ fits", style = { ui.Style.GREEN } }
                if target.can_take_box_now ~= true then
                    now = { text = why_not(target), style = { ui.Style.DIM } }
                end
                rows[#rows + 1] = {
                    cell(target.target),
                    os_name(target),
                    cell(target.image),
                    min_shape(target, shapes.shapes or {}),
                    now,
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
---@param opts NothingFitsOpts what found no room, and the machines to look at
local function nothing_fits(opts)
    local running = {}
    for _, listed in ipairs(M.call("create", { "ls", "--json" }).boxes or {}) do
        local on = present(listed.machine)
        if present(listed.state) == State.RUNNING and on then
            for _, name in ipairs(opts.machines) do
                if on == name then
                    running[#running + 1] = cell(listed.name)
                end
            end
        end
    end
    dev_command.note(
        "dev box create: "
            .. opts.what
            .. " fits now, "
            .. (
                #running > 0
                    and "stop a running box to make room: " .. table.concat(running, ", ")
                or "no box is running on its machines"
            )
    )
    dev_os.exit(Exit.FAILED)
end

---Run a picker, ending the run when the user backs out.
---@param items picker.Item[] the rows
---@param opts picker.Opts how to show them
---@return string value the picked row's value
local function choose(items, opts)
    local ok, picked = pcall(picker.run, ui.context(), items, opts)
    if not ok then
        dev_command.note("dev box create: " .. tostring(picked))
        dev_os.exit(Exit.FAILED)
    end
    if not picked or picked == "" then
        dev_os.exit(Exit.FAILED)
    end
    return picked
end

---Collect each machine's room into a picker note.
---@param machines Machine[]? the machines ci reports
---@param names string[] the machines to name
---@return string note such as `example-box 53 GiB free`
local function room_note(machines, names)
    local parts = {}
    for _, name in ipairs(names) do
        local machine = find_machine(machines, name)
        if machine then
            parts[#parts + 1] = name .. " " .. room_words(machine)
        end
    end
    return table.concat(parts, ", ")
end

---Sum up how a shape fits the machines that could host a target.
---@param entry ShapeTarget? the shape's entry for the target
---@return string fits `start`, `wait` or `never`, null when ci could not ask the machine
---@return string? note the reason it never fits, or what to watch for
local function fit_of(entry)
    if not entry or entry.below_min == true then
        return Fit.NEVER, nil
    end
    local waits, never_reason
    for _, fit in ipairs(entry.machines or {}) do
        if fit.fits == Fit.WAIT then
            waits = waits or fit
        elseif fit.fits == Fit.START then
            return Fit.START, present(fit.warning)
        else
            never_reason = never_reason or present(fit.reason)
        end
    end
    if waits then
        return Fit.WAIT, present(waits.warning)
    end
    return Fit.NEVER, never_reason
end

---Find how a shape fits a target.
---@param shape Shape the shape
---@param name string the target's name
---@return ShapeTarget? entry the shape's entry for the target
local function shape_entry(shape, name)
    for _, candidate in ipairs(shape.targets or {}) do
        if candidate.target == name then
            return candidate
        end
    end
end

---Sum up whether a target can take a box now, later or never.
---@param target Target the target as ci gives it
---@param shapes Shape[] the shapes ci lists
---@return string fits `start`, `wait` or `never`
local function target_fit(target, shapes)
    if target.can_take_box_now == true then
        return Fit.START
    end
    local least = min_shape(target, shapes)
    for _, shape in ipairs(shapes) do
        if shape.name == least then
            return (fit_of(shape_entry(shape, target.target)))
        end
    end
    return Fit.NEVER
end

---Ask which target the box should run.
---@param project string? the project the box is for
---@return string target the picked target's name
local function pick_target(project)
    local doc, shapes = M.fleet("create")
    local targets = doc.targets or {}
    local items, enabled = {}, 0
    for i, target in ipairs(targets) do
        local fits = target_fit(target, shapes.shapes or {})
        items[i] = {
            value = cell(target.target),
            cells = {
                cell(target.target),
                os_name(target) .. " · " .. cell(target.image),
                "from " .. min_shape(target, shapes.shapes or {}),
                "@ " .. table.concat(target.machines or {}, ","),
                fits == Fit.WAIT and WAITS_FOR_ROOM .. " · " .. why_not(target) or nil,
            },
        }
        if fits == Fit.NEVER then
            items[i].disabled = why_not(target)
        else
            enabled = enabled + 1
        end
    end
    local names = machines_of(targets)
    if #targets == 0 then
        dev_command.note("dev box create: ci lists no targets")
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
---@param target string the target the box runs
---@return string shape the picked shape's name
local function pick_shape(target)
    local _, doc = M.fleet("create", { target = target })
    local items, enabled, initial = {}, 0, nil
    local names = {}
    for i, shape in ipairs(doc.shapes or {}) do
        local entry = shape_entry(shape, target)
        for _, fit in ipairs(entry and entry.machines or {}) do
            names[fit.machine] = true
        end
        local fits, note = fit_of(entry)
        local notes = {}
        if fits == Fit.WAIT then
            notes[1] = WAITS_FOR_ROOM
        end
        if fits ~= Fit.NEVER and note then
            notes[#notes + 1] = note
        end
        items[i] = {
            value = cell(shape.name),
            cells = {
                cell(shape.name),
                cell(shape.cpu) .. " CPU",
                cell(shape.memory_gib) .. " GiB",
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
        if shape.default == true then
            initial = cell(shape.name)
        end
    end
    local machines = {}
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

---Ask which target to run and then which shape, as `box create` does on a terminal.
---@param project string? the project the box is for
---@return string target the picked target
---@return string shape the picked shape
function M.pick_create(project)
    local target = pick_target(project)
    return target, pick_shape(target)
end

---Create a box for 4 hours by default and wait until it runs.
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.create_from_flags(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    M.need_ci()
    local projects = parsed.pos
    if #projects == 0 then
        local project = M.default_project(ctx.root)
        if project then
            projects = { project }
        end
    end
    local target, shape = parsed.target, parsed.shape
    if M.interactive() and not target then
        target = pick_target(projects[1])
        if not shape then
            shape = pick_shape(target)
        end
    end
    M.create({
        target = target,
        shape = shape,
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
---@param found Box the box as ci gives it
---@return string sessions `unknown`, `none` or the sessions with their state
local function tmux_text(found)
    local sessions = present(found.tmux_sessions)
    if sessions == nil then
        return "unknown"
    elseif #sessions == 0 then
        return "none"
    end
    local items = {}
    for i, session in ipairs(sessions) do
        local state = session.attached == true and "attached"
            or "idle " .. span(present(session.idle_seconds) or 0)
        items[i] = interp(session.name) .. " (" .. state .. ")"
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
---@param ctx dev_command.Ctx the subcommand's context
---@param parsed Args the parsed arguments
---@param opts PickNameOpts how to pick
---@return string name the box name
---@return Box[]? boxes the list ci gave when dev asked for it
local function pick_name(ctx, parsed, opts)
    if #parsed.pos > 0 then
        if not opts.rest and #parsed.pos > 1 then
            dev_command.usage_error(ctx, "unexpected argument " .. parsed.pos[2])
        end
        check_name(ctx, parsed.pos[1])
        return parsed.pos[1]
    end
    if not M.interactive() then
        dev_command.usage_error(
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
    local items = {}
    for _, candidate in ipairs(boxes) do
        if opts.keep(candidate) then
            items[#items + 1] = { value = candidate.name, cells = M.row(candidate, now) }
        end
    end
    if #items == 0 then
        dev_command.note(opts.none)
        dev_os.exit(Exit.FAILED)
    end
    local ok, picked =
        pcall(picker.run, ui.context(), items, { title = opts.title, auto = opts.auto })
    if not ok then
        dev_command.note(tostring(picked))
        dev_os.exit(Exit.FAILED)
    end
    if not picked or picked == "" then
        dev_os.exit(Exit.FAILED)
    end
    return picked, boxes
end

---Make a filter for boxes in one state.
---@param state string the state a box must be in
---@return fun(box: Box): boolean keep whether a box is in that state
local function in_state(state)
    return function(candidate)
        return present(candidate.state) == state
    end
end

---Keep every box.
---@return boolean keep always true
local function any_box()
    return true
end

---Show one box as key: value lines.
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.show(opts, args, ctx)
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
    if type(found) ~= "table" then
        dev_command.die("The command `ci box show` printed no box.")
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
    for _, key in ipairs({ "expires_at", "stopped_at", "delete_after" }) do
        if present(found[key]) ~= nil then
            lines[#lines + 1] = key .. ": " .. interp(found[key])
        end
    end
    if found.state == State.RUNNING then
        lines[#lines + 1] = "tmux_sessions: " .. tmux_text(found)
    end
    local archive = present(found.archive)
    if archive ~= nil then
        lines[#lines + 1] = "archive: " .. interp(archive.path)
    end
    if present(found.error) ~= nil then
        lines[#lines + 1] = "error: " .. interp(found.error)
    end
    print(table.concat(lines, "\n"))
    return 0
end

---Stop a box, which ci deletes later unless it is resumed.
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.stop(opts, args, ctx)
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
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.resume(opts, args, ctx)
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
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.extend(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    if not parsed.ttl and not parsed.keep then
        dev_command.usage_error(ctx, "needs --ttl HOURS or --keep")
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
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.retag(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    local name = M.one_name(ctx, parsed)
    if not parsed.target then
        dev_command.usage_error(ctx, "needs --target TARGET")
    end
    M.need_ci()
    local doc = M.call("retag", { "retag", name, "--target", parsed.target, "--json" })
    local first = first_retagged(doc)
    if first == nil then
        dev_command.die("The command `ci box retag` printed no box.")
    end
    print("retagged " .. interp(name) .. " to " .. interp(parsed.target))
    return 0
end

---Reinstall a running box's tools.
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.tools_install(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    local name = pick_name(ctx, parsed, {
        sub = "tools install",
        title = "Install tools on which box?",
        keep = in_state(State.RUNNING),
        none = "There are no running boxes to install tools on.",
        auto = true,
        rest = true,
    })
    local ci_args = box_args("install-tools", name)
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
---@return boolean ok whether `/dev/tty` opens
local function can_ask()
    local fd = term.open_tty()
    if not fd then
        return false
    end
    term.close(fd)
    return true
end

---Tell whether a tmux session is attached to a box.
---@param boxes Box[] the boxes ci lists
---@param name string the box's name
---@return boolean attached whether any session of that box has a client
local function is_attached(boxes, name)
    for _, candidate in ipairs(boxes) do
        if candidate.name == name then
            for _, session in ipairs(present(candidate.tmux_sessions) or {}) do
                if session.attached == true then
                    return true
                end
            end
        end
    end
    return false
end

---Word the question that guards a delete.
---@param name string the box's name
---@param no_archive boolean whether the projects are not archived
---@param attached boolean whether a session is attached
---@return string question what is asked
---@return string consequence what would be lost
function M.delete_prompt(name, no_archive, attached)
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
---@param opts Flags the flags the spec parsed
---@param args Words the arguments the spec parsed
---@param ctx dev_command.Ctx the command's context
---@return integer code the exit code
function M.delete(opts, args, ctx)
    local parsed = M.gather(ctx, opts, args)
    local name, boxes = pick_name(ctx, parsed, {
        sub = "delete",
        title = "Delete which box?",
        keep = any_box,
        none = "There are no boxes to delete.",
        example = " -y",
        auto = false,
    })
    local ci_args = { "delete", name }
    append_flag(ci_args, "--no-archive", parsed.no_archive)
    ci_args[#ci_args + 1] = "--json"
    if not parsed.yes then
        if not can_ask() then
            dev_command.usage_error(ctx, "no terminal to ask on, pass -y to delete " .. name)
        end
        M.need_ci()
        if not boxes then
            local raw, code = dev_os.capture({ "ci", "box", "ls", "--json" })
            local doc = code == 0 and json.decode(raw) or nil
            boxes = type(doc) == "table" and doc.boxes or {}
        end
        local question, consequence =
            M.delete_prompt(name, parsed.no_archive, is_attached(boxes, name))
        local screen = ui.context({ interactive = true, color = false })
        if not ui.confirm(screen, question, consequence) then
            dev_command.note("not deleted")
            return Exit.FAILED
        end
    end
    M.need_ci()
    local deleted = M.one("delete", ci_args, { label = "Deleting " .. name })
    local archive = present(deleted.archive)
    print(
        "Deleted "
            .. interp(deleted.name)
            .. " · "
            .. (archive == nil and "no archive" or "archive " .. interp(archive.path))
    )
    return 0
end

return M
