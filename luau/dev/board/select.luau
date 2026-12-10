--!strict
local config = require("@dev/config")
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")

---The test suites a change touches, which a card's check runs in place of the whole suite.
local M = {}

export type Sources = { [string]: string }

export type Names = { [string]: string }

export type Users = { [string]: { [string]: boolean } }

local ROW = { "dev", "--remote", "test" }
local TESTS_PREFIX = "tests/"
---The paths a project holds its tests under when it names none.
M.DEFAULT_TEST_PATHS = { TESTS_PREFIX }
local REQUIRE = "require%s*%(?%s*[\"']([%w_%.%-]+)[\"']"
local PREFIX_REQUIRE = "require%s*%(?%s*[\"']([%w_%.%-]+%.)[\"']%s*%.%."

local function is_suite(path: string): boolean
    if path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX then
        return false
    end
    local base = path:match("[^/]+$")
    if not base then
        return false
    end
    return base:match("_test%.lua$") ~= nil
        or base:match("%.bats$") ~= nil
        or base:match("_test%.sh$") ~= nil
        or base:match("^test%-.*%.sh$") ~= nil
end

---Say whether a path sits under one of the test paths.
---@param path a path from the project root
---@param prefixes the test paths, which default to `tests/`
---@return whether the path is a test or a test helper
function M.is_test_path(path: string, prefixes: { string }?): boolean
    for _, prefix in ipairs(prefixes or M.DEFAULT_TEST_PATHS) do
        if path:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

local function module_name(path: string): string?
    local tail = ("/" .. path):match("/lua/(.+)%.lua$")
    if not tail then
        return nil
    end
    return (tail:gsub("/init$", ""):gsub("/", "."))
end

local function is_command(path: string): boolean
    return path:match("%.lua$") ~= nil
        and path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX
        and module_name(path) == nil
end

local function requires(text: string): () -> ...string
    return text:gmatch(REQUIRE)
end

---Find the modules that load a module, by name and by the prefix of a concatenated require.
---@param sources the text of each file by path
---@param names the module name of each Lua path
---@return users the loaders by required name
---@return prefix_users the loaders by name prefix
local function loaders(sources: Sources, names: Names): (Users, Users)
    local users: Users = {}
    local prefix_users: Users = {}
    for path, text in pairs(sources) do
        local name = names[path] or path
        for dep in requires(text) do
            users[dep] = users[dep] or {}
            users[dep][name] = true
        end
        for prefix in text:gmatch(PREFIX_REQUIRE) do
            prefix_users[prefix] = prefix_users[prefix] or {}
            prefix_users[prefix][name] = true
        end
    end
    return users, prefix_users
end

local function closure_of(start: string, users: Users, prefix_users: Users): { [string]: boolean }
    local closure, queue = { [start] = true }, { start }
    local head = 1
    while head <= #queue do
        local name = queue[head]
        local found = { users[name] or {} }
        for prefix, loading in pairs(prefix_users) do
            if name:sub(1, #prefix) == prefix then
                found[#found + 1] = loading
            end
        end
        for _, set in ipairs(found) do
            for user in pairs(set) do
                if not closure[user] then
                    closure[user] = true
                    queue[#queue + 1] = user
                end
            end
        end
        head = head + 1
    end
    return closure
end

---Pick the suites that cover a change from the text of every Lua file and suite.
---
---A touched suite is picked itself. A touched Lua module picks every Lua suite that requires it,
---directly, through the modules that require it, or through a concatenated require, and no other.
---A touched file that is not a Lua module or a suite, a touched test helper, or a touched module
---that no Lua suite reaches or that a command file loads leaves the map unsure.
---@param sources the text of each Lua file and suite by path from the root
---@param touched the paths the change touches
---@return the sorted suite paths, nil when the whole suite should run
function M.pick(sources: Sources, touched: { string }): { string }?
    if #touched == 0 then
        return nil
    end
    local names: Names = {}
    for path in pairs(sources) do
        local name = module_name(path)
        if name then
            names[path] = name
        end
    end
    local users, prefix_users = loaders(sources, names)
    local selected: { [string]: boolean } = {}
    local changed: { string } = {}
    for _, path in ipairs(touched) do
        local name = names[path]
        if is_suite(path) then
            if sources[path] then
                selected[path] = true
            end
        elseif name and path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX then
            changed[#changed + 1] = name
        else
            return nil
        end
    end
    for _, name in ipairs(changed) do
        local closure = closure_of(name, users, prefix_users)
        for member in pairs(closure) do
            if sources[member] and is_command(member) then
                return nil
            end
        end
        local reached = false
        for suite, text in pairs(sources) do
            if is_suite(suite) and suite:match("%.lua$") then
                for dep in requires(text) do
                    if closure[dep] then
                        selected[suite] = true
                        reached = true
                    end
                end
            end
        end
        if not reached then
            return nil
        end
    end
    local out: { string } = {}
    for path in pairs(selected) do
        out[#out + 1] = path
    end
    if #out == 0 then
        return nil
    end
    table.sort(out)
    return out
end

---Read the text of every Lua file and suite under a project.
---@param root the project root
---@return the text by path, nil when the files could not be listed
function M.sources(root: string): Sources?
    local out, code = os.capture({
        "find",
        root,
        "(",
        "-name",
        ".jj",
        "-o",
        "-name",
        ".git",
        ")",
        "-prune",
        "-o",
        "-type",
        "f",
        "(",
        "-name",
        "*.lua",
        "-o",
        "-name",
        "*.bats",
        "-o",
        "-name",
        "*.sh",
        ")",
        "-print0",
    }, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    local sources: Sources = {}
    local prefix = root:gsub("/+$", "") .. "/"
    for full in out:gmatch("([^%z]+)%z") do
        local path = full:sub(#prefix + 1)
        if path:match("%.lua$") or is_suite(path) then
            local text = fs.read(full)
            if text then
                sources[path] = text
            end
        end
    end
    return sources
end

---Say whether the project lets check and the land recheck narrow a test row.
---
---A `[board.check]` table with `narrow = false` turns narrowing off, and a value that is not a
---boolean ends the process with exit 1.
---@param root the project root
---@return whether narrowing is on, which it is unless the setting is false
function M.enabled(root: string): boolean
    local key = "board.check.narrow"
    local value: unknown = config.get(root, key)
    if value == nil then
        return true
    end
    if type(value) ~= "boolean" then
        return command.die("The `" .. key .. "` setting must be true or false.")
    end
    return value
end

---Narrow a plain `dev --remote test` row to the suites a change covers.
---@param root the project root
---@param argv the row's words
---@param touched the paths the change touches, called for a plain test row only
---@return the row with `-- SUITES` after it, or the row as given when unsure
---@return how many suites the row names, 0 when it is unchanged
function M.narrow(root: string, argv: { string }, touched: () -> { string }?): ({ string }, number)
    if #argv ~= #ROW then
        return argv, 0
    end
    for i, word in ipairs(ROW) do
        if argv[i] ~= word then
            return argv, 0
        end
    end
    if not M.enabled(root) then
        return argv, 0
    end
    local paths = touched()
    local sources = paths and M.sources(root)
    local suites = if paths and sources then M.pick(sources, paths) else nil
    if not suites then
        return argv, 0
    end
    local out = { table.unpack(argv) }
    out[#out + 1] = "--"
    for _, suite in ipairs(suites) do
        out[#out + 1] = suite
    end
    return out, #suites
end

---Narrow every plain test row of a card's checks, leaving a negated row as it is.
---@param root the project root
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words
---@param touched the paths the change touches
---@param note says which row was narrowed
---@return the rows' words after narrowing
function M.narrow_rows(
    root: string,
    commands: { string },
    argvs: { { string } },
    touched: () -> { string }?,
    note: (row: number, count: number) -> ()
): { { string } }
    local out: { { string } } = {}
    for i, argv in ipairs(argvs) do
        local count = 0
        out[i] = argv
        if not commands[i]:match("^! ") then
            out[i], count = M.narrow(root, argv, touched)
        end
        if count > 0 then
            note(i, count)
        end
    end
    return out
end

return M
