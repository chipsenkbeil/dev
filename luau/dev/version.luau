--!strict
local runtime = require("@dev/runtime")
local semver = require("@dev/semver")

---Why a version could not be had.
export type Reason = "unreadable" | "malformed"

type ReasonSet = {
    ---the version could not be read
    UNREADABLE: Reason,
    ---the version text has no major, minor and patch
    MALFORMED: Reason,
}

local Reason: ReasonSet = { UNREADABLE = "unreadable", MALFORMED = "malformed" }

local M = { Reason = Reason }

---Read the version of this dev, which the binary carries.
---@return the version as `MAJOR.MINOR.PATCH`
function M.current(): string
    return runtime.version
end

---Order two semantic versions.
---@param a first version
---@param b second version
---@return order -1 when `a` is older than `b`, 0 when they match, 1 when newer
---@return the reason `MALFORMED` when `order` is nil
---@return the malformed argument, nil when `order` is set
function M.compare(a: string, b: string): (number?, Reason?, string?)
    local order = semver.compare(a, b)
    if order ~= nil then
        return order, nil, nil
    end
    return nil, M.Reason.MALFORMED, if semver.parse(a) == nil then a else b
end

return M
