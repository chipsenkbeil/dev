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

---List the string entries of the array part of a value that arrived untyped.
---@param value the value, which may be any Lua value
---@return words the entries that are strings, empty when the value is not a table
function M.words(value: unknown): { string }
    local out: { string } = {}
    for _, word in ipairs(M.items(value)) do
        if type(word) == "string" then
            out[#out + 1] = word
        end
    end
    return out
end

---Read a value that arrived untyped as a string.
---@param value the value, which may be any Lua value
---@return found the value, nil when it is no string
function M.text(value: unknown): string?
    if type(value) == "string" then
        return value
    end
    return nil
end

---Read a value that arrived untyped as a number.
---@param value the value, which may be any Lua value
---@return found the value, nil when it is no number
function M.number(value: unknown): number?
    if type(value) == "number" then
        return value
    end
    return nil
end

return M
