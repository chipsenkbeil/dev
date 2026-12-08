--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local BINARY = "pomb"
local MISSING_LINE = "pomb: not on PATH. Install it from pomb's release, as `dev help boards` says."

---Locate the pomb binary and describe its state for the status line.
local M = {}

---Find the pomb binary on PATH.
---@return the path of the binary, nil when PATH holds none
function M.locate(): string?
    return os.which(BINARY)
end

---Build the line `dev board status` prints about the binary.
---@return the path of the binary, or the words that say it is missing and how to get it
function M.status_line(): string
    local path = M.locate()
    if path then
        return `pomb: {path}`
    end
    return MISSING_LINE
end

return M
