--!strict
local lib = require("@dev/pkg/lib")

local M = {}

---Print whether a tool installed outside dev project tools is on PATH, as `[x]` or `[ ]`.
---@param row the tool
---@return code 0 when present
function M.check(row: lib.Row): number
    return lib.report(row, {
        registered = function()
            return false
        end,
    })
end

---Install nothing: something outside dev project tools installs the tool.
---@param row the tool
---@param _opts the flags, which this driver never reads
---@return code 0
function M.install(row: lib.Row, _opts: lib.InstallOpts): number
    return lib.skip(row, "installed outside dev project tools")
end

return M
