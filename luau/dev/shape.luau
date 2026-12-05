--!strict
local M = {}

type Entries = { [unknown]: unknown }

---Read one key of a value that arrived untyped, such as a decoded JSON document.
---@param value the value, which may be any Lua value
---@param key the key to read
---@return found the entry, nil when the value is not a table or has no such key
function M.field(value: unknown, key: unknown): unknown
    if type(value) ~= "table" then
        return nil
    end

    -- type() proved a table, and a lookup in any table is safe
    return (value :: Entries)[key]
end

---List the array part of a value that arrived untyped, such as a decoded JSON document.
---@param value the value, which may be any Lua value
---@return items the entries from 1 up to the first gap, empty when the value is not a table
function M.items(value: unknown): { unknown }
    local out: { unknown } = {}
    if type(value) ~= "table" then
        return out
    end

    -- type() proved a table, and every entry is read as unknown
    for _, item in ipairs(value :: { unknown }) do
        out[#out + 1] = item
    end
    return out
end

return M
