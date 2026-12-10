--!strict
local os = require("@dev/os")
local kinds = require("@dev/pkg/kinds")
local lib = require("@dev/pkg/lib")
local note = require("@dev/command").note

local stdout = os.stdout
local Channel, Verb = kinds.Channel, kinds.Verb

local M = {}

---Print whether a tool is present, as a line starting `[x]`, `[~]` or `[ ]`.
---@param row the tool
---@return 0 when present
function M.check(row: lib.Row): number
    return lib.report(row, {
        registered = function(): boolean
            return lib.succeeds({ "rpm", "-q", "--", row.package })
        end,
    })
end

local function ensure_copr_plugin(): boolean
    if lib.succeeds({ "dnf", "copr", "--help" }) then
        return true
    end
    return os.run(lib.privileged({ "dnf", "install", "-y", "dnf-plugins-core" })) == 0
end

local function plan(row: lib.Row, step: { verb: kinds.Verb }): { { string } }?
    local install = { "dnf", step.verb, "-y", "--", row.package }
    if row.channel == Channel.BARE then
        return { install }
    elseif row.channel == Channel.COPR then
        return { { "dnf", "copr", "enable", "-y", row.repo }, install }
    end
    return nil
end

---Install a tool with dnf, enabling its COPR first for a `copr:` cell.
---@param row the tool
---@param opts the flags
---@return 0 on success
function M.install(row: lib.Row, opts: lib.InstallOpts): number
    local verb = Verb.INSTALL
    if opts.force then
        verb = lib.succeeds({ "rpm", "-q", row.package }) and Verb.REINSTALL or verb
    elseif lib.skip_on_path(row) then
        return 0
    elseif lib.succeeds({ "rpm", "-q", row.package }) then
        return lib.skip(row, "already installed via dnf")
    end
    local cmds = plan(row, { verb = verb })
    if not cmds then
        note("  ! " .. row.name .. ': unknown dnf channel "' .. row.channel .. '", skipping')
        return 1
    end
    if opts.dry_run then
        local lines: { string } = {}
        for i, cmd in ipairs(cmds) do
            lines[i] = lib.privileged_line(cmd)
        end
        return lib.dry_run(row, lines)
    end
    if row.channel == Channel.COPR and not ensure_copr_plugin() then
        return 1
    end
    stdout:write("  + installing ", row.name, "...\n")
    for i, cmd in ipairs(cmds) do
        if lib.run_step(row, lib.privileged(cmd), opts, i == #cmds) ~= 0 then
            return lib.failed(row, lib.privileged_line(cmd))
        end
    end
    return 0
end

return M
