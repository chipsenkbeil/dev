--!strict

---The forms dev hands to ci, for the parts of them that are not a plain word.
---
---dev reads no ci protocol. It speaks protocol 150 and a client below it fails on its own argument
---error, as the hub refuses it anyway.
local M = {}

local SECONDS_PER_HOUR = 3600
---Seconds in each duration unit.
local UNIT_SECONDS: { [string]: number } = { s = 1, m = 60, h = SECONDS_PER_HOUR, d = 86400 }

---Give a time flag a value with a unit.
---@param value the duration as the user gave it
---@return the value with `s` after it when it was all digits, else the value as it was
function M.duration(value: string): string
    if value:find("^%d+$") then
        return `{value}s`
    end
    return value
end

---Give a box lifetime the form ci takes.
---
---ci takes a duration with a unit, so a whole number of hours gets an `h` and a sum of terms of a
---count and a unit `d`, `h`, `m` or `s` passes through as given, as ci reads it. Zero, a fraction
---and any other text are refused.
---@param value the `--ttl` value as the user gave it
---@return the lifetime to hand to ci, nil when ci refuses the value
---@return the refusal text, nil when the value is taken
function M.ttl(value: string): (string?, string?)
    local refusal = `The \`--ttl\` value must be whole hours or terms such as 1h30m, not {value}.`
    if value:find("^[1-9]%d*$") ~= nil then
        return `{value}h`, nil
    end
    local seconds = 0
    local rebuilt = ""
    for count, unit in value:gmatch("(%d+)(%a)") do
        local size = if unit then UNIT_SECONDS[unit] else nil
        if size == nil then
            return nil, refusal
        end

        -- The pattern matched digits, so the conversion succeeds
        seconds += tonumber(count) :: number * size
        rebuilt ..= `{count}{unit}`
    end
    if rebuilt ~= value or seconds == 0 then
        return nil, refusal
    end
    return value, nil
end

return M
