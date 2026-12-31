--!strict
local box = require("@dev/cmd/box")
local ciclient = require("@dev/ciclient")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local picker = require("@dev/ui/picker")
local shape = require("@dev/shape")
local ui = require("@dev/ui")
local command = require("@dev/command")
local dirs = require("@dev/dirs")

local present = json.present
local stderr = dev_os.stderr
local State, Exit = box.State, box.Exit
local PROJECTS_DIR = "/srv/projects"
local NEW_VALUE = "__new__"
local MAX_DIR_NAME = 64
local MAX_USER = 32
local MAX_HOST = 253
local MAX_NAME = 40
local NO_CONNECT = 2
local OLD_CI_MESSAGE = "no box config"

local M = {}

type AttachOpts = {
    ---whether to go through `ci ssh` instead of `et`
    ssh: boolean,
}

---Say why connecting stops.
---@param message what is wrong, as a sentence
local function say(message: string)
    command.note(message)
end

---Say why a box cannot be connected to yet and exit.
---@param message what is missing
local function not_ready(message: string): never
    say(message)
    return dev_os.exit(Exit.NOT_READY)
end

---Find the file where ci keeps the host keys of the boxes it shows.
---@return path the known_hosts file
local function known_hosts(): string
    return dirs.state() .. "/ci/known_hosts"
end

---Check a project directory against the names ci can make.
---@param dir the directory on the box
---@return ok whether it is `/srv/projects` or one name below it
local function safe_dir(dir: string): boolean
    if dir == PROJECTS_DIR then
        return true
    end
    local name = dir:match("^" .. PROJECTS_DIR .. "/([A-Za-z0-9][A-Za-z0-9._%-]*)$")
    return name ~= nil and #name <= MAX_DIR_NAME
end

---Check a login name before it can reach an ssh command line.
---@param user the name ci gave
---@return ok whether it is a plain account name
local function safe_user(user: string): boolean
    return #user <= MAX_USER and user:find("^[a-z_][a-z0-9_%-]*$") ~= nil
end

---Check a host name before it can reach an ssh command line.
---@param host the name ci gave
---@return ok whether it is a plain host name
local function safe_host(host: string): boolean
    return #host <= MAX_HOST and host:find("^[A-Za-z0-9][A-Za-z0-9.%-]*$") ~= nil
end

---Write a value with every unusual character as a hex escape.
---@param value the text
---@return shown the text that is safe to print
local function printable(value: string): string
    return (
        value:gsub("[^%w/._%-]", function(char: string): string
            return string.format("\\x%02x", char:byte())
        end)
    )
end

---Replace this process with a command, or say it cannot run.
---@param argv the command and its arguments
---@return code the exit code of a command that could not start
local function exec(argv: { string }): number
    local _, message = dev_os.exec(argv)
    command.note("Cannot run " .. argv[1] .. ". " .. message)
    return dev_os.EXEC_FAILED
end

---Name the ssh host that ci's config reaches a connectable by.
---@param name the connectable's name
---@return alias the name itself when it starts with `ci-`, else `ci-<name>`
local function alias(name: string): string
    if name:sub(1, 3) == "ci-" then
        return name
    end
    return "ci-" .. name
end

---Refuse a field of the box that is missing or not a plain value.
---@param name the box's name
---@param field the field, `tailnet_name` or `ssh_user`
---@param value what ci sent, a string or `json.null`
---@param valid the rule the value must meet
---@return value the valid value
local function checked(
    name: string,
    field: string,
    value: unknown,
    valid: (string) -> boolean
): string
    local plain_value: unknown = present(value)
    if type(plain_value) ~= "string" or plain_value == "" then
        return not_ready("The box " .. name .. " has no " .. field .. " yet.")
    end
    if not valid(plain_value) then
        return not_ready("The box " .. name .. " has an invalid " .. field .. ".")
    end
    return plain_value
end

---Attach to a running box, over `et` or over `ci ssh`.
---@param found the box to attach to
---@param opts how to attach
---@return code the exit code of a hand-off that could not start
local function attach(found: box.Box, opts: AttachOpts): number
    local name = found.name
    local state = tostring(present(found.state))
    local host: unknown = present(found.tailnet_name)
    if type(host) ~= "string" or host == "" then
        not_ready("The box " .. name .. " has no tailnet name yet (state " .. state .. ").")
    end
    checked(name, "tailnet_name", host, safe_host)
    local projects = found.projects or {}
    local first = projects[1]
    if first and present(first.path) == nil then
        not_ready("The box " .. name .. " has no project path yet (state " .. state .. ").")
    end
    local dir = tostring(first and present(first.path) or PROJECTS_DIR)
    if not safe_dir(dir) then
        say("Refusing the project path '" .. printable(dir) .. "' of " .. name .. ".")
        dev_os.exit(Exit.FAILED)
    end
    local session = tostring((first and present(first.name)) or name):gsub("[^A-Za-z0-9_-]", "_")
    local over_ssh = opts.ssh
    if not over_ssh and not dev_os.which("et") then
        say("The et command was not found. Using ssh.")
        over_ssh = true
    end
    if over_ssh then
        if present(found.ssh_user) ~= nil then
            checked(name, "ssh_user", found.ssh_user, safe_user)
        end
        return exec({
            "ci",
            "ssh",
            name,
            "--",
            "tmux",
            "new",
            "-A",
            "-s",
            session,
            "-c",
            dir,
        })
    end
    local shown = box.one("connect", { "show", name, "--json" })
    local shown_host: unknown = present(shown.tailnet_name)
    local shown_user: unknown = present(shown.ssh_user)
    if
        type(shown_host) ~= "string"
        or shown_host == ""
        or type(shown_user) ~= "string"
        or shown_user == ""
    then
        not_ready(
            "The box "
                .. name
                .. " has no tailnet name or ssh user (state "
                .. tostring(present(shown.state))
                .. ")."
        )
    end
    local checked_host = checked(name, "tailnet_name", shown_host, safe_host)
    local checked_user = checked(name, "ssh_user", shown_user, safe_user)
    return exec({
        "et",
        "--ssh-option",
        "UserKnownHostsFile=" .. known_hosts(),
        "--ssh-option",
        "StrictHostKeyChecking=yes",
        "-c",
        "tmux new -A -s " .. session .. " -c " .. dir,
        checked_user .. "@" .. checked_host,
    })
end

type Connectable = {
    ---what `ssh <alias>` reaches, the alias being the name or `ci-<name>`
    name: string,
    ---the machine it runs on
    machine: string?,
    ---what it is, `host` from `ci ssh ls` and `incus`, `tart` or `bare` from `ci host ls`
    kind: string?,
    ---the login name
    user: string?,
    ---what ci says it is doing
    state: string?,
}

type ConnectablesOpts = {
    ---whether a failure must end the run
    strict: boolean,
}

---Print what ci said when a connectable listing call failed, as one line.
---@param raw ci's output
local function connect_failed(raw: string)
    local out = raw:gsub("\n+$", "")
    local doc: unknown = json.decode(out)
    local reported = shape.field(shape.field(doc, "error"), "message")
    local message: string = shape.text(reported) or out
    local shown = message:match("^[^\n]*") or ""
    for line in message:gmatch("[^\n]+") do
        if line:find("^error:") then
            shown = line
            break
        end
    end
    message = shown
    if message ~= "" then
        command.note("Ci said: " .. message:gsub("[^\32-\126]", " "))
    end
end

---Tell whether a name from ci can reach an ssh command line as `ci-<name>`.
---@param name the value ci gave, nil when it was not text
---@return ok whether it is 1 to 40 of a-z, 0-9 and -
local function safe_name(name: string?): boolean
    return name ~= nil and #name <= MAX_NAME and name:find("^[a-z0-9%-]+$") ~= nil
end

---Keep the printable ASCII of a note from ci.
---@param text the note
---@return shown the note with unprintable bytes replaced
local function plain(text: string): string
    return (text:gsub("[^\32-\126]", " "))
end

---Run a ci command, keeping its standard error apart from its output.
---
---On success the standard error goes through to the terminal unchanged. On
---failure it is returned as the text to report. Without a temporary file ci
---writes to the terminal directly.
---@param argv the ci command
---@return output what ci wrote to standard output, or its standard error when it failed
---@return code exit status of the command
local function capture_ci(argv: { string }): (string, number)
    local errfile = fs.mktemp({ prefix = "dev-connect" })
    if not errfile then
        command.note(
            "Cannot make a temporary path for the standard error of ci. Ci will write it to the terminal."
        )
        return dev_os.capture(argv)
    end
    local run_opts: dev_os.RunOpts = { stderr = errfile }
    local ok, out, code = pcall(dev_os.capture, argv, run_opts)
    local detail = fs.read(errfile) or ""
    fs.remove(errfile)
    if not ok then
        error(out, 0)
    end
    if code ~= 0 then
        return detail, code
    end
    stderr:write(detail)
    return out, code
end

---What ci listed as connectable.
type Listing = {
    ---the connectable rows, still untyped
    entries: { unknown },
    ---what ci said about the listing
    notes: { string },
}

---Print what ci said about a failed listing, then end the run with its code when `strict` is set.
---@param raw ci's output
---@param code exit status of the call
---@param opts how to treat a failure
local function listing_failed(raw: string, code: number?, opts: ConnectablesOpts)
    connect_failed(raw)
    if opts.strict then
        dev_os.exit(code or Exit.FAILED)
    end
end

---Write ci's ssh_config and list the hosts of `ci ssh ls`, apart from boxes and sessions.
---
---A ci with no `ssh config` exits 2, which shows boxes only, with one note. An
---older ci that reads `config` as a box name exits 1 with `no box config`,
---which counts the same.
---@param opts how to treat a failure
---@return the host rows and ci's notes, nil when the listing is missing or failed
local function ssh_listing(opts: ConnectablesOpts): Listing?
    local raw, code = capture_ci({ "ci", "ssh", "config" })
    local old_ci = code == 1 and raw:find(OLD_CI_MESSAGE, 1, true) ~= nil
    if code == 0 then
        raw, code = capture_ci({ "ci", "ssh", "ls", "--json" })
    end
    if code == NO_CONNECT or old_ci then
        command.note("This ci has no ssh command, so only the boxes are listed.")
        return nil
    end
    if code ~= 0 then
        listing_failed(raw, code, opts)
        return nil
    end
    local doc: unknown = json.decode((raw:gsub("\n+$", "")))
    if type(doc) ~= "table" then
        command.die("The `ci ssh ls` command printed no document.")
    end
    local hosts: { unknown } = {}
    for _, entry in ipairs(shape.items(shape.field(doc, "things"))) do
        if shape.field(entry, "kind") == "host" then
            hosts[#hosts + 1] = entry
        end
    end
    return { entries = hosts, notes = shape.words(shape.field(doc, "notes")) }
end

---List the connectable hosts of `ci host ls --json`, which also writes ci's ssh_config.
---
---An empty `connectables` with a note in `connectable_notes` means ci could not ask, and
---the notes reach the user like any other.
---@param opts how to treat a failure
---@return the host rows and ci's notes, nil when the call failed
local function host_listing(opts: ConnectablesOpts): Listing?
    local raw, code = capture_ci({ "ci", "host", "ls", "--json" })
    if code ~= 0 then
        listing_failed(raw, code, opts)
        return nil
    end
    local doc: unknown = json.decode((raw:gsub("\n+$", "")))
    if type(doc) ~= "table" then
        command.die("The `ci host ls` command printed no document.")
    end
    return {
        entries = shape.items(shape.field(doc, "connectables")),
        notes = shape.words(shape.field(doc, "connectable_notes")),
    }
end

---List the connectable hosts, in ci's order.
---
---From `SSH_PROTOCOL` they come from `ci host ls --json`, with no config call. Below it
---dev writes the config and reads `ci ssh ls --json`.
---Any failure prints ci's message as one line, then ends the run with ci's code
---when `strict` is set and lists boxes only otherwise.
---@param opts how to treat a failure
---@return the connectables, in ci's order
local function connectables(opts: ConnectablesOpts): { Connectable }
    local listing = if ciclient.ssh_leaf() then host_listing(opts) else ssh_listing(opts)
    if listing == nil then
        return {}
    end
    for _, note in ipairs(listing.notes) do
        command.note("Ci said: " .. plain(note))
    end
    local found: { Connectable } = {}
    for _, entry in ipairs(listing.entries) do
        local name = shape.text(shape.field(entry, "name"))
        if name ~= nil and safe_name(name) then
            found[#found + 1] = {
                name = name,
                machine = shape.text(shape.field(entry, "machine")),
                kind = shape.text(shape.field(entry, "kind")),
                user = shape.text(shape.field(entry, "user")),
                state = shape.text(shape.field(entry, "state")),
            }
        else
            command.note("Skipping a connectable with an invalid name.")
        end
    end
    local listed: { [string]: boolean } = {}
    for _, entry in ipairs(found) do
        listed[entry.name] = true
    end
    local kept: { Connectable } = {}
    for _, entry in ipairs(found) do
        local reached = alias(entry.name)
        if reached ~= entry.name and listed[reached] then
            command.note(
                "Skipping "
                    .. entry.name
                    .. ", because its alias "
                    .. reached
                    .. " is the name of another connectable."
            )
        else
            kept[#kept + 1] = entry
        end
    end
    return kept
end

---The cells of a connectable's row in the picker.
---@param entry the connectable
---@return cells name, state, kind, machine and user
local function connectable_row(entry: Connectable): { string }
    local function cell(value: string?): string
        if value == nil or value == "" then
            return "-"
        end
        return plain(value)
    end
    return {
        entry.name,
        cell(entry.state),
        cell(entry.kind),
        cell(entry.machine),
        cell(entry.user),
    }
end

---Tell whether a box carries a project.
---@param candidate the box
---@param project the project's name
---@return found whether one of its projects has that name
local function in_project(candidate: box.Box, project: string): boolean
    for _, entry in ipairs(candidate.projects or {}) do
        if entry.name == project then
            return true
        end
    end
    return false
end

---Make the picker's rows: the project's boxes, the others, the connectables, then a new-box row.
---@param boxes the boxes ci lists
---@param others the connectables ci lists
---@param project the current project, empty outside one
---@return the rows
local function items_for(
    boxes: { box.Box },
    others: { Connectable },
    project: string
): { picker.Item }
    local now = os.time()
    local ordered: { box.Box } = {}
    for _, wanted in ipairs({ true, false }) do
        for _, candidate in ipairs(boxes) do
            if in_project(candidate, project) == wanted then
                ordered[#ordered + 1] = candidate
            end
        end
    end
    local items: { picker.Item } = {}
    for i, candidate in ipairs(ordered) do
        items[i] = { value = candidate.name, cells = box.row(candidate, now) }
    end
    for _, entry in ipairs(others) do
        items[#items + 1] = { value = entry.name, cells = connectable_row(entry) }
    end
    if project ~= "" then
        items[#items + 1] = { value = NEW_VALUE, cells = { "new box for " .. project } }
    end
    return items
end

---Ask which box or connectable to connect to.
---@param boxes the boxes ci lists
---@param others the connectables ci lists
---@param project the current project, empty outside one
---@param ctx the context of `connect` or `machine connect`, whose usage line a refusal leaves out
---@return value the picked name, or `__new__`
local function choose(
    boxes: { box.Box },
    others: { Connectable },
    project: string,
    ctx: command.Ctx
): string
    local items = items_for(boxes, others, project)
    if #items == 0 then
        command.note("There are no boxes. Create one with dev machine new.")
        dev_os.exit(Exit.FAILED)
    end
    if not box.interactive() then
        local bare = table.clone(ctx)
        bare.usage = nil
        command.usage_error(
            bare,
            "No box given and no terminal to pick one. Pass a name, like dev machine connect ci-example."
        )
    end
    local opts: picker.Opts = {
        title = "Connect to a box",
        auto = not (#items == 1 and project ~= ""),
    }
    local ok, picked = pcall(picker.run, ui.context(), items, opts)
    if not ok then
        say(tostring(picked))
        dev_os.exit(Exit.FAILED)
    end
    if type(picked) ~= "string" or picked == "" then
        return dev_os.exit(Exit.FAILED)
    end
    return picked
end

---Tell whether ci lists a box with a name.
---@param boxes the boxes ci lists
---@param name the name
---@return found whether one of the boxes has it
local function has_box(boxes: { box.Box }, name: string): boolean
    for _, candidate in ipairs(boxes) do
        if candidate.name == name then
            return true
        end
    end
    return false
end

---Connect to a box or a connectable, picking, resuming or creating one first.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the context of `connect` or `machine connect`
---@return code the exit code of a hand-off that could not start
local function run(opts: box.Flags, args: box.Words, ctx: command.Ctx): number
    ctx.name = "machine connect"
    local parsed = box.gather(ctx, opts, args)
    if #parsed.pos > 1 then
        command.usage_error(ctx, "unexpected argument " .. parsed.pos[2])
    end
    local given: string?
    if #parsed.pos == 1 then
        given = box.one_name(ctx, parsed)
    end
    box.need_ci()
    local project = box.default_project(ctx.root) or ""
    local boxes: { box.Box } = box.call("connect", { "ls", "--json" }).boxes or {}
    local others: { Connectable } = {}
    if not given or not has_box(boxes, given) then
        others = connectables({ strict = given ~= nil })
    end
    local choice = given or choose(boxes, others, project, ctx)
    local found: box.Box?
    for _, entry in ipairs(others) do
        if entry.name == choice and not has_box(boxes, choice) then
            return exec({ "ssh", alias(entry.name) })
        end
    end
    if choice == NEW_VALUE then
        local target: string?, size: string?
        if box.interactive() then
            target, size = box.pick_create(project ~= "" and project or nil)
        end
        found = box.create({
            target = target,
            shape = size,
            keep = false,
            priority = false,
            projects = if project ~= "" then { project } else {},
        })
    else
        for _, candidate in ipairs(boxes) do
            if candidate.name == choice then
                found = candidate
            end
        end
        if not found then
            say("No box is named " .. choice .. ".")
            return dev_os.exit(Exit.NOT_FOUND)
        end
        local state: unknown = present(found.state)
        if state == State.STOPPED then
            found = box.one("connect", { "resume", choice, "--json" })
            print(box.summary("resumed", found))
        elseif state ~= State.RUNNING then
            not_ready(
                "The box "
                    .. choice
                    .. " is "
                    .. tostring(state)
                    .. ". It must be running or stopped to connect."
            )
        end
    end
    return attach(assert(found), { ssh = parsed.ssh })
end

M.run = run

return M
