--!strict
local runtime = require("@dev/runtime")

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

local function parts(text: string): { number }?
    local major, minor, patch = tostring(text):match("^(%d+)%.(%d+)%.(%d+)$")
    if not (major and minor and patch) then
        return nil
    end
    return { tonumber(major) or 0, tonumber(minor) or 0, tonumber(patch) or 0 }
end

---Read the version of this dev, which the binary carries.
---@return string version `MAJOR.MINOR.PATCH`
function M.current()
    return runtime.version
end

---Order two `MAJOR.MINOR.PATCH` strings.
---@param a first version
---@param b second version
---@return order -1 when `a` is older than `b`, 0 when they match, 1 when newer
---@return the reason `MALFORMED` when `order` is nil
---@return the malformed argument, nil when `order` is set
function M.compare(a: string, b: string): (number?, Reason?, string?)
    local left, right = parts(a), parts(b)
    if not left then
        return nil, M.Reason.MALFORMED, tostring(a)
    end
    if not right then
        return nil, M.Reason.MALFORMED, tostring(b)
    end
    for index = 1, 3 do
        if left[index] ~= right[index] then
            return if left[index] < right[index] then -1 else 1, nil, nil
        end
    end
    return 0, nil, nil
end

return M
