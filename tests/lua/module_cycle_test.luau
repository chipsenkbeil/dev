--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local runtime = require("@dev/runtime")

local ROOT = "luau/dev"

---Read every embedded module under a folder, keyed by its require name.
local function modules(dir: string, prefix: string, found: { [string]: string })
    for _, name in ipairs(runtime.assets(dir)) do
        local path = `{dir}/{name}`
        local text = runtime.asset(path)
        if text and name:find("%.luau$") then
            local stem = name:gsub("%.luau$", "")
            if stem == "init" and prefix ~= "" then
                found[`@dev/{prefix:sub(1, -2)}`] = text
            else
                found[`@dev/{prefix}{stem}`] = text
            end
        elseif not text then
            modules(path, `{prefix}{name}/`, found)
        end
    end
end

---Read the modules a source requires, outside a comment line.
---
---A require that joins a name onto a folder, such as `require("@dev/pkg/" .. name)`, counts as a
---require of every module in that folder.
local function requires(source: string, names: { string }): { string }
    local found = {}
    for line in (source .. "\n"):gmatch("(.-)\n") do
        if not line:find("^%s*%-%-") then
            for name in line:gmatch('require%("(@dev/[%w_/]+)"%)') do
                found[#found + 1] = name
            end
            for folder in line:gmatch('require%("(@dev/[%w_/]+/)"%s*%.%.') do
                for _, name in ipairs(names) do
                    if name:sub(1, #folder) == folder then
                        found[#found + 1] = name
                    end
                end
            end
        end
    end
    return found
end

---Find a module that reaches itself through requires, as the path it takes.
local function cycle(graph: { [string]: { string } }): { string }?
    local state: { [string]: string } = {}
    local path: { string } = {}
    local function visit(name: string): { string }?
        if state[name] == "open" then
            local from = table.find(path, name) :: number
            return { table.unpack(path, from) }
        end
        if state[name] then
            return nil
        end
        state[name] = "open"
        path[#path + 1] = name
        for _, dep in ipairs(graph[name] or {}) do
            local found = visit(dep)
            if found then
                return found
            end
        end
        path[#path] = nil
        state[name] = "done"
        return nil
    end
    local names = {}
    for name in pairs(graph) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
        local found = visit(name)
        if found then
            return found
        end
    end
    return nil
end

local sources: { [string]: string } = {}
modules(ROOT, "", sources)
local names: { string } = {}
for name in pairs(sources) do
    names[#names + 1] = name
end
table.sort(names)

test("no module under luau/dev reaches itself through require", function()
    -- Build the graph of the modules that dev embeds, a require inside a function included
    local graph: { [string]: { string } } = {}
    for name, source in pairs(sources) do
        graph[name] = requires(source, names)
    end
    ok(#(graph["@dev/board/core"] or {}) > 0, "the board core module has no edges")
    ok(#graph["@dev/board"] > 0, "the board module has no edges")

    -- Expect no module on a cycle
    eq(cycle(graph), nil)
end)

test("a cycle and a self-require are found", function()
    -- Find a cycle through two modules, and one through a module and itself
    eq(cycle({ a = { "b" }, b = { "a" } }), { "a", "b" })
    eq(cycle({ a = { "b" }, b = { "c" }, c = {}, d = { "d" } }), { "d" })

    -- Expect a graph with no cycle to find none
    eq(cycle({ a = { "b", "c" }, b = { "c" }, c = {} }), nil)
end)

test("a require outside a comment line is read, as is one that joins a name", function()
    -- Read a source with a plain require, a commented one and a joined one
    local source = table.concat({
        'local a = require("@dev/one")',
        '-- local b = require("@dev/two")',
        '    local c = require("@dev/dir/" .. name)',
        "",
    }, "\n")
    local found = requires(source, { "@dev/dir/x", "@dev/dir/y", "@dev/other" })

    -- Expect the plain require and every module of the joined folder
    eq(found, { "@dev/one", "@dev/dir/x", "@dev/dir/y" })
end)

test("no board module and no board command requires @dev/board", function()
    -- Gather the board modules and the commands that run them
    local board = { "@dev/cmd/board", "@dev/cmd/ws" }
    for _, name in ipairs(names) do
        if name:find("^@dev/board/") then
            board[#board + 1] = name
        end
    end

    -- Expect none of them to require the module that wraps the core
    local reaching = {}
    for _, name in ipairs(board) do
        if table.find(requires(assert(sources[name], name), names), "@dev/board") then
            reaching[#reaching + 1] = name
        end
    end
    eq(reaching, {})
end)
