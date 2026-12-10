--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local shape = require("@dev/shape")
local kinds = require("@dev/pkg/kinds")
local lib = require("@dev/pkg/lib")
local note = require("@dev/command").note

local stdout = os.stdout
local Channel, Verb = kinds.Channel, kinds.Verb

local APPLICATIONS = "/Applications"
local QUARANTINE = "com.apple.quarantine"

local M = {}

local function cask_app(cask: string): string?
    local out, code = os.capture({ "brew", "info", "--json=v2", "--cask", cask }, {
        stdin = "null",
        stderr = "null",
    })
    local doc: unknown = code == 0 and json.decode(out)
    local first = shape.items(shape.field(doc, "casks"))[1]
    for _, artifact in ipairs(shape.items(shape.field(first, "artifacts"))) do
        local app = shape.items(shape.field(artifact, "app"))[1]
        if type(app) == "string" then
            return app
        end
    end
    return nil
end

local function app_directories(): { string }
    local dirs = { APPLICATIONS }
    local home = os.getenv("HOME")
    if home then
        dirs[2] = home .. "/Applications"
    end
    return dirs
end

local function installed_app(app: string): string?
    for _, dir in ipairs(app_directories()) do
        if fs.is_dir(dir .. "/" .. app) then
            return dir .. "/" .. app
        end
    end
    return nil
end

local function clear_quarantine(cask: string)
    local app = cask_app(cask)
    if not app then
        return
    end
    local path = APPLICATIONS .. "/" .. app
    if not fs.is_dir(path) then
        return
    end
    if
        lib.succeeds({ "xattr", "-p", QUARANTINE, path })
        and not lib.succeeds({ "spctl", "--assess", "--type", "execute", path })
    then
        stdout:write("  ~ clearing quarantine on ", app, "\n")
        os.run({ "xattr", "-cr", path })
    end
end

local function listed(package: string): boolean
    return lib.succeeds({ "brew", "list", package })
end

---Print whether a tool is present, as a line starting `[x]`, `[~]` or `[ ]`.
---@param row the tool
---@return 0 when present
function M.check(row: lib.Row): number
    return lib.report(row, {
        registered = function(): boolean
            return listed(row.package)
        end,
        elsewhere = function(): string?
            if row.channel ~= Channel.CASK then
                return nil
            end
            local app = cask_app(row.package)
            return if app then installed_app(app) else nil
        end,
    })
end

local function plan(row: lib.Row, step: { verb: kinds.Verb }): { { string } }?
    if row.channel == Channel.CASK then
        return { { "brew", step.verb, "--cask", row.package } }
    elseif row.channel == Channel.TAP then
        return {
            { "brew", "tap", row.repo },
            { "brew", "trust", "--formula", `{row.repo}/{row.package}` },
            { "brew", step.verb, row.package },
        }
    elseif row.channel == Channel.BARE then
        return { { "brew", step.verb, row.package } }
    end
    return nil
end

local function skip_if_present(row: lib.Row): boolean
    if lib.skip_on_path(row) then
        return true
    elseif listed(row.package) then
        lib.skip(row, "already installed via brew")
        return true
    elseif row.channel == Channel.CASK then
        local app = cask_app(row.package)
        if app and installed_app(app) then
            lib.skip(row, "already installed as app")
            return true
        end
    end
    return false
end

---Install a tool with Homebrew unless it is present.
---@param row the tool
---@param opts the flags
---@return 0 on success
function M.install(row: lib.Row, opts: lib.InstallOpts): number
    local verb = Verb.INSTALL
    if opts.force then
        verb = listed(row.package) and Verb.REINSTALL or verb
    elseif skip_if_present(row) then
        return 0
    end
    local cmds = plan(row, { verb = verb })
    if not cmds then
        note("  ! " .. row.name .. ': unknown brew channel "' .. row.channel .. '", skipping')
        return 1
    end
    if opts.dry_run then
        local lines: { string } = {}
        for i, cmd in ipairs(cmds) do
            lines[i] = lib.line(cmd)
        end
        return lib.dry_run(row, lines)
    end
    stdout:write("  + installing ", row.name, "...\n")
    local run_opts: lib.CommandOpts =
        { log_file = opts.log_file, env = { HOMEBREW_NO_ASK = "1" }, nap = opts.nap }
    for i, cmd in ipairs(cmds) do
        if lib.run_step(row, cmd, run_opts, i == #cmds) ~= 0 then
            return lib.failed(row, lib.line(cmd))
        end
    end
    if row.channel == Channel.CASK then
        clear_quarantine(row.package)
    end
    return 0
end

return M
