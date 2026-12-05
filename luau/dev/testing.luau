--!strict
---A test case, named by a sentence about the behavior under test, whose body raises to fail
export type Case = {
    ---sentence naming the behavior under test
    name: string,
    ---test body, which raises to fail
    fn: () -> (),
}

---Name the error that `skip` raises.
export type Skipped = {
    ---why the test was skipped
    reason: string,
}

local M = {}

local registered: { Case } = {}

---The metatable of the error that `skip` raises
M.Skip = {}

type Entries = { [unknown]: unknown }

local function render(value: unknown, seen: { [unknown]: boolean }?): string
    if type(value) == "string" then
        return string.format("%q", value)
    end
    if type(value) ~= "table" then
        return tostring(value)
    end
    local visited: { [unknown]: boolean } = seen or {}
    if visited[value] then
        return "<cycle>"
    end
    visited[value] = true

    -- the type() check above proved a table
    local entries = value :: Entries
    local keys: { unknown } = {}
    for key in pairs(entries) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a: unknown, b: unknown): boolean
        return tostring(a) < tostring(b)
    end)
    local parts: { string } = {}
    for _, key in ipairs(keys) do
        parts[#parts + 1] =
            string.format("[%s] = %s", render(key, visited), render(entries[key], visited))
    end
    visited[value] = nil
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function same(a: unknown, b: unknown, seen: { [unknown]: { [unknown]: boolean } }?): boolean
    if type(a) ~= "table" or type(b) ~= "table" then
        return a == b
    end
    local visited: { [unknown]: { [unknown]: boolean } } = seen or {}
    local inner: { [unknown]: boolean } = visited[a] or {}
    visited[a] = inner
    if inner[b] then
        return true
    end
    inner[b] = true

    -- both values were proved tables above
    local left, right = a :: Entries, b :: Entries
    for key, value in pairs(left) do
        if not same(value, right[key], visited) then
            return false
        end
    end
    for key in pairs(right) do
        if left[key] == nil then
            return false
        end
    end
    return true
end

---Register a test case.
---@param name sentence naming the behavior under test
---@param fn test body, which raises to fail
function M.test(name: string, fn: () -> ())
    registered[#registered + 1] = { name = name, fn = fn }
end

---Fail unless `got` deeply equals `want`.
---@param got value under test
---@param want expected value
---@param message text printed under the mismatch, such as the command's output
function M.eq(got: unknown, want: unknown, message: string?)
    if not same(got, want) then
        local text = string.format("got %s, want %s", render(got), render(want))
        if message ~= nil then
            text = text .. "\n" .. tostring(message)
        end
        error(text, 2)
    end
end

---Skip the running case and print the reason beside its name.
---@param reason the behavior of this machine that the case cannot run under
function M.skip(reason: string)
    error(setmetatable({ reason = reason }, M.Skip))
end

---Fail unless `value` is truthy.
---@param value value expected to be truthy
---@param message failure message
function M.ok(value: unknown, message: string?)
    if not value then
        error(message or "expected a truthy value", 2)
    end
end

---Fail unless `fn` raises an error that matches `pattern`.
---@param fn function expected to raise
---@param pattern pattern in Lua syntax the error message must match
function M.raises(fn: () -> (), pattern: string?)
    local ok, err = pcall(fn)
    if ok then
        error("expected an error, got none", 2)
    end
    if pattern and not tostring(err):find(pattern) then
        error(string.format("error %s does not match %q", render(tostring(err)), pattern), 2)
    end
end

---List the registered test cases in registration order.
---@return every case registered so far
function M.tests(): { Case }
    return registered
end

return M
