--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local host = require("@dev/host")
local kinds = require("@dev/pkg/kinds")
local manifest = require("@dev/manifest")
local lib = require("@dev/pkg/lib")
local release = require("@dev/pkg/release")
local script = require("@dev/pkg/script")
local system = require("@dev/pkg/system")
local note = require("@dev/command").note

local stdout = os.stdout
local Channel, Scope, Manager, NO_PROBE_BINARY =
    kinds.Channel, kinds.Scope, kinds.Manager, kinds.NO_PROBE_BINARY
local parse_cell, valid_package = lib.parse_cell, lib.valid_package

local USAGE = "usage: dev __pkg check [--manifest FILE] [--group NAME]\n"
    .. "       dev __pkg install [--manifest FILE] [--dry-run] [--force] [--group NAME]"
    .. " [--scope system|user] [--log-file FILE] [name...]\n"
local SHELL_SPECIAL = "[ \t\n!\"$&'()*;<>?%[\\%]^`{|}]"

export type Opts = {
    ---path of the manifest
    manifest: string,
    ---keep only the rows listing this group, an unknown group when empty
    group: string?,
    ---install only the rows of this scope
    scope: kinds.Scope?,
    ---whether to print the commands without running them
    dry_run: boolean,
    ---whether to reinstall what is already present
    force: boolean,
    ---the file the drivers append their commands' output to, empty for the terminal
    log_file: string,
    ---install only these tools, every tool when empty
    names: { string },
}

type Args = {
    ---path of the manifest, nil until the command line gives it
    manifest: string?,
    ---keep only the rows listing this group
    group: string?,
    ---install only the rows of this scope
    scope: kinds.Scope?,
    ---whether to print the commands without running them
    dry_run: boolean,
    ---whether to reinstall what is already present
    force: boolean,
    ---the file the drivers append their commands' output to, empty for the terminal
    log_file: string,
    ---install only these tools
    names: { string },
}

type Rows = typeof(assert(manifest.parse("")))

type ManifestRow = {
    ---the tool's name
    name: string,
    ---the command to probe
    binary: string,
    ---the cell of the package manager's column
    cell: string,
}

type Installer = {
    ---install a tool
    install: (row: lib.Row, opts: lib.InstallOpts) -> number,
}

type Driver = Installer & {
    ---print whether a tool is present
    check: (row: lib.Row) -> number,
}

type CheckCtx = {
    ---the flags
    opts: Opts,
    ---the OS's package manager
    manager: kinds.Manager,
    ---the driver of the primary manager
    driver: Driver,
}

type InstallState = {
    ---the flags
    opts: Opts,
    ---the OS's package manager
    manager: kinds.Manager,
    ---the names of the tools that failed
    failed: { string },
    ---the third-party rows that were skipped
    third_party: { string },
}

local M = {}

local MANAGER_DRIVERS: { [string]: () -> Driver } = {
    [Manager.BREW] = function()
        return require("@dev/pkg/brew")
    end,
    [Manager.PACMAN] = function()
        return require("@dev/pkg/pacman")
    end,
    [Manager.DNF] = function()
        return require("@dev/pkg/dnf")
    end,
    [Manager.APT] = function()
        return require("@dev/pkg/apt")
    end,
}

local INSTALLERS: { [string]: () -> Installer } = {
    [Channel.CARGO] = function()
        return require("@dev/pkg/cargo")
    end,
    [Channel.LUAROCKS] = function()
        return require("@dev/pkg/luarocks")
    end,
    [Channel.SCRIPT] = function()
        return require("@dev/pkg/script")
    end,
    [Channel.RELEASE] = function()
        return require("@dev/pkg/release")
    end,
    [Channel.SYSTEM] = function()
        return require("@dev/pkg/system")
    end,
}

local function shell_quote(text: string): string
    if text == "" then
        return "''"
    end
    if text:find("[%c\127]") then
        local escaped = text:gsub("[\\']", "\\%0"):gsub("[%c\127]", function(char: string): string
            if char == "\n" then
                return "\\n"
            elseif char == "\t" then
                return "\\t"
            end
            return string.format("\\%03o", char:byte())
        end)
        return "$'" .. escaped .. "'"
    end
    local quoted = text:gsub(SHELL_SPECIAL, "\\%0")
    if quoted:find("^[#~]") then
        quoted = "\\" .. quoted
    end
    return quoted
end

local function printable(name: string): string
    return (name:gsub("%z", "\\0"))
end

local function refusal(row: ManifestRow, parsed: lib.Cell): string?
    for _, text in ipairs({ row.name, row.binary, row.cell }) do
        if text:find("\0", 1, true) then
            return shell_quote(row.name .. " " .. row.binary .. " " .. row.cell)
        end
    end
    if not valid_package(parsed) then
        return shell_quote(parsed.package .. " " .. parsed.repo)
    end
    return nil
end

local function detect_manager(): kinds.Manager?
    local kernel = host.kernel()
    if kernel == "Darwin" then
        return host.arch() == "x86_64" and Manager.DARWIN_X86_64 or Manager.BREW
    elseif kernel == "Linux" then
        for _, candidate in ipairs(kinds.LINUX_MANAGERS) do
            if os.which(candidate.binary) then
                return candidate.manager
            end
        end
    end
    return nil
end

local DARWIN_X86_64_CHANNELS: { [string]: boolean } = {
    [Channel.RELEASE] = true,
    [Channel.SCRIPT] = true,
    [Channel.CARGO] = true,
    [Channel.SYSTEM] = true,
}

local function misplaced(manager: kinds.Manager, parsed: lib.Cell): string?
    if manager == Manager.DARWIN_X86_64 and not DARWIN_X86_64_CHANNELS[parsed.channel] then
        return "a " .. manager .. " cell takes release:, script:, cargo: or system:"
    end
    return nil
end

local function load_rows(opts: Opts, manager: kinds.Manager): (Rows?, number?)
    local text = fs.read(opts.manifest)
    local rows, reason = nil, nil
    if text then
        rows, reason = manifest.parse(text)
    end
    if reason then
        note(`{opts.manifest}: {reason}`)
        return nil, nil
    end
    local column = if rows then manifest.column(rows, manager) else nil
    if not rows or not column then
        note('Manager column "' .. manager .. '" not found in ' .. opts.manifest .. " header.")
        return nil, nil
    end
    return rows, column
end

local function select_rows(
    rows: Rows,
    select_opts: { column: number, group: string? }
): { ManifestRow }?
    local selected, err = manifest.select(rows, select_opts)
    if not selected then
        note(err or "")
    end
    return selected
end

local function driver_opts(opts: Opts): lib.InstallOpts
    return {
        dry_run = opts.dry_run,
        force = opts.force,
        log_file = opts.log_file,
        releases = fs.join(fs.dirname(opts.manifest), "releases.tsv"),
    }
end

local function load_manager_driver(name: string): Driver?
    local load = if kinds.DRIVERS[name] then MANAGER_DRIVERS[name] else nil
    if load then
        return load()
    end
    note("No driver named " .. name .. ".")
    return nil
end

local function load_installer(name: string): Installer?
    local load = if kinds.DRIVERS[name] then (MANAGER_DRIVERS[name] or INSTALLERS[name]) else nil
    if load then
        return load()
    end
    note("No driver named " .. name .. ".")
    return nil
end

local function check_script_row(opts: Opts, name: string, package: string): boolean
    if package:find("^https?://") or package:find("^file:///") then
        stdout:write("[?] ", name, "\t(remote script, no probe)\n")
        return true
    elseif os.getuid() == 0 then
        stdout:write("[?] ", name, "\t(script row, never run as root)\n")
        return true
    elseif script.probe(package, driver_opts(opts)) then
        stdout:write("[x] ", name, "\t(script --check)\n")
        return true
    end
    stdout:write("[ ] ", name, "\n")
    return false
end

local function check_row(ctx: CheckCtx, row: ManifestRow): boolean
    local opts, manager, driver = ctx.opts, ctx.manager, ctx.driver
    local parsed = parse_cell(row.cell)
    if not parsed then
        return true
    end
    local name = printable(row.name)
    local wrong = misplaced(manager, parsed)
    if wrong then
        stdout:write("[ ] ", name, "\t(", wrong, ")\n")
        return false
    end
    local refused = refusal(row, parsed)
    if refused then
        stdout:write(
            "[ ] ",
            name,
            "\t(refusing the package or repo ",
            refused,
            " in the manifest)\n"
        )
        return false
    end
    local binary = parsed.bin ~= "" and parsed.bin or row.binary
    if parsed.channel == Channel.SCRIPT and binary == NO_PROBE_BINARY then
        return check_script_row(opts, name, parsed.package)
    end
    local probed: lib.Row = {
        name = row.name,
        binary = binary,
        package = parsed.package,
        channel = parsed.channel,
        repo = parsed.repo,
    }
    if parsed.channel == Channel.RELEASE then
        return release.check(probed, driver_opts(opts)) == 0
    elseif parsed.channel == Channel.SYSTEM or manager == Manager.DARWIN_X86_64 then
        return system.check(probed) == 0
    end
    return driver.check(probed) == 0
end

---Report which of the manifest's tools are present.
---@param opts the manifest, the drivers' directory and the group
---@return 0 with every tool present, 1 with one missing or an unusable manifest, 2 for a bad group
function M.check(opts: Opts): number
    local manager = detect_manager()
    if not manager then
        note("No supported package manager is detected on this OS.")
        return 1
    end
    local driver: Driver = system
    if manager ~= Manager.DARWIN_X86_64 then
        local loaded = load_manager_driver(manager)
        if not loaded then
            return 1
        end
        driver = loaded
    end
    local rows, column = load_rows(opts, manager)
    if not rows or not column then
        return 1
    end
    local selected = select_rows(rows, { column = column, group = opts.group })
    if not selected then
        return 1
    end
    if opts.group ~= nil and (opts.group == "" or #selected == 0) then
        note("unknown group: " .. opts.group)
        return 2
    end
    local missing = false
    for _, row in ipairs(selected) do
        missing = not check_row({ opts = opts, manager = manager, driver = driver }, row) or missing
    end
    return missing and 1 or 0
end

local function names_of(rows: { ManifestRow }): { [string]: boolean }
    local names: { [string]: boolean } = {}
    for _, row in ipairs(rows) do
        names[row.name] = true
    end
    return names
end

local function wants(names: { string }, name: string): boolean
    if #names == 0 then
        return true
    end
    for _, wanted in ipairs(names) do
        if wanted == name then
            return true
        end
    end
    return false
end

local function skipped_by_scope(scope: kinds.Scope?, row_scope: kinds.Scope): boolean
    return (scope == Scope.SYSTEM and row_scope == Scope.USER)
        or (scope == Scope.USER and row_scope ~= Scope.USER)
end

local function install_row(state: InstallState, row: ManifestRow)
    local opts = state.opts
    local parsed = parse_cell(row.cell)
    if not parsed then
        return
    end
    local row_scope, handler = kinds.route(parsed.channel, state.manager)
    if skipped_by_scope(opts.scope, row_scope) then
        return
    end
    local name = printable(row.name)
    local wrong = misplaced(state.manager, parsed)
    if wrong then
        note("  ! " .. name .. ": " .. wrong)
        state.failed[#state.failed + 1] = name
        return
    end
    if opts.scope == Scope.SYSTEM and row_scope == Scope.THIRD_PARTY then
        state.third_party[#state.third_party + 1] = name .. " (" .. parsed.channel .. ":)"
        return
    end
    local refused = refusal(row, parsed)
    if refused then
        note("  ! " .. name .. ": refusing the package or repo " .. refused .. " in the manifest")
        state.failed[#state.failed + 1] = name
        return
    end
    local driver = load_installer(handler)
    if not driver then
        state.failed[#state.failed + 1] = name
        return
    end
    local status = driver.install({
        name = row.name,
        binary = parsed.bin ~= "" and parsed.bin or row.binary,
        package = parsed.package,
        channel = parsed.channel,
        repo = parsed.repo,
    }, driver_opts(opts))
    if status ~= 0 then
        state.failed[#state.failed + 1] = name
        lib.flush_failure()
    end
end

---Install the manifest's tools.
---@param opts the manifest, the drivers' directory, the group, the scope and the flags
---@return 0 on success, 1 with a failed tool or bad manifest, 2 for an unknown group or tool
function M.install(opts: Opts): number
    local manager = detect_manager()
    if not manager then
        note("No supported package manager is detected on this OS.")
        return 1
    end
    local all_rows, column = load_rows(opts, manager)
    if not all_rows or not column then
        return 1
    end
    local all = select_rows(all_rows, { column = column })
    if not all then
        return 1
    end
    local rows: { ManifestRow } = all
    if opts.group ~= nil then
        local grouped: { ManifestRow }? = {}
        if opts.group ~= "" then
            grouped = select_rows(all_rows, { column = column, group = opts.group })
        end
        if not grouped or #grouped == 0 then
            note("unknown group: " .. opts.group)
            return 2
        end
        rows = grouped
    end
    if #rows == 0 then
        return 0
    end
    local in_rows, in_all = names_of(rows), names_of(all)
    for _, name in ipairs(opts.names) do
        if not in_rows[name] then
            if in_all[name] then
                note("tool " .. name .. " is not in group " .. (opts.group or ""))
            else
                note("unknown tool: " .. name)
            end
            return 2
        end
    end

    local state: InstallState = { opts = opts, manager = manager, failed = {}, third_party = {} }
    for _, row in ipairs(rows) do
        if wants(opts.names, row.name) then
            install_row(state, row)
        end
    end
    if #state.third_party > 0 then
        stdout:write(
            "skipped third-party rows (built into the image, not installed with root): ",
            table.concat(state.third_party, " "),
            "\n"
        )
    end
    if #state.failed > 0 then
        note("install failed: " .. table.concat(state.failed, " "))
        return 1
    end
    return 0
end

local function need_value(args: { string }, i: number): boolean
    if i + 1 > #args then
        note(args[i] .. " needs a value")
        return false
    end
    return true
end

local function parse_check(args: { string }, opts: Args): boolean
    local i = 1
    while i <= #args do
        if args[i] == "--manifest" or args[i] == "--group" then
            if not need_value(args, i) then
                return false
            end
            if args[i] == "--manifest" then
                opts.manifest = args[i + 1]
            else
                opts.group = args[i + 1]
            end
            i = i + 2
        else
            note("unknown arg: " .. args[i])
            return false
        end
    end
    return true
end

local function parse_install(args: { string }, opts: Args): boolean
    local i = 1
    while i <= #args do
        local arg = args[i]
        if arg == "--dry-run" then
            opts.dry_run = true
            i = i + 1
        elseif arg == "--force" then
            opts.force = true
            i = i + 1
        elseif
            arg == "--manifest"
            or arg == "--group"
            or arg == "--scope"
            or arg == "--log-file"
        then
            if not need_value(args, i) then
                return false
            end
            local value = args[i + 1]
            if arg == "--scope" then
                if value == Scope.SYSTEM then
                    opts.scope = Scope.SYSTEM
                elseif value == Scope.USER then
                    opts.scope = Scope.USER
                else
                    note("--scope takes system or user, got " .. value)
                    return false
                end
            elseif arg == "--manifest" then
                opts.manifest = value
            elseif arg == "--group" then
                opts.group = value
            else
                opts.log_file = value
            end
            i = i + 2
        elseif arg:sub(1, 1) == "-" then
            note("unknown arg: " .. arg)
            return false
        else
            opts.names[#opts.names + 1] = arg
            i = i + 1
        end
    end
    if opts.force and #opts.names == 0 then
        note("--force needs at least one tool name")
        return false
    end
    return true
end

local function tool_dirs(): { string }
    local dirs: { string } = {}
    local home = os.getenv("HOME")
    local cargo = os.getenv("CARGO_HOME")
    if not cargo or cargo == "" then
        cargo = if home and home ~= "" then fs.join(home, ".cargo") else nil
    end
    local bin = os.getenv("DEV_TOOLS_BIN")
    if not bin or bin == "" then
        bin = if home and home ~= "" then fs.join(home, ".local", "bin") else nil
    end
    if cargo then
        dirs[#dirs + 1] = fs.join(cargo, "bin")
    end
    if bin then
        dirs[#dirs + 1] = bin
    end
    return dirs
end

---Run `check` or `install` from a command line.
---@param argv the arguments after the program name, starting with the subcommand
---@return the exit code
function M.main(argv: { string }): number
    local sub = argv[1]
    local args = { table.unpack(argv, 2) }
    local parsed: Args = {
        dry_run = false,
        force = false,
        log_file = "",
        names = {},
    }
    if sub == nil or sub == "" or sub == "-h" or sub == "--help" then
        stdout:write(USAGE)
        return 0
    end
    if (sub == "check" or sub == "install") and os.getuid() ~= 0 then
        os.append_path(tool_dirs())
    end
    if sub == "check" or sub == "install" then
        local parse = if sub == "check" then parse_check else parse_install
        if not parse(args, parsed) then
            return 2
        end
        local manifest_file = parsed.manifest
        if not manifest_file then
            note("The " .. sub .. " subcommand needs `--manifest FILE`.")
            return 2
        end
        local opts: Opts = {
            manifest = manifest_file,
            group = parsed.group,
            scope = parsed.scope,
            dry_run = parsed.dry_run,
            force = parsed.force,
            log_file = parsed.log_file,
            names = parsed.names,
        }
        return if sub == "check" then M.check(opts) else M.install(opts)
    end
    note("unknown subcommand: " .. sub)
    stdout:write(USAGE)
    return 2
end

return M
