--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local registry = require("@dev/registry")
local runtime = require("@dev/runtime")
local support = require("./support")

local BASE = "luau/dev/commands/"
local DIR = `{BASE}board/`

---Collect the command files and the folders under a built-in folder.
local function walk(dir: string, files: { string }, folders: { string })
    folders[#folders + 1] = dir
    for _, name in ipairs(runtime.assets(dir)) do
        if name:find("%.luau$") then
            files[#files + 1] = dir .. name
        elseif name ~= "DESCRIPTION" then
            walk(`{dir}{name}/`, files, folders)
        end
    end
end

local function walked()
    local files, folders = {}, {}
    walk(DIR, files, folders)
    return files, folders
end

---Spell the command words a file path names below its base folder.
local function words_of(path: string, base: string): { string }
    local words = {}
    for word in path:sub(#base + 1):gsub("%.luau$", ""):gmatch("[^/]+") do
        words[#words + 1] = word
    end
    return words
end

---Name each file that is not the script of the row its path spells.
local function unreachable(view, base: string, files: { string }): { string }
    local problems = {}
    for _, path in ipairs(files) do
        local words = words_of(path, base)
        local row = view:find(words)
        if not (row and row.script == path) then
            problems[#problems + 1] =
                `{path} is not the script of the command {table.concat(words, " ")}`
        end
    end
    return problems
end

local function builtin_view()
    local root = support.tempdir()
    local reg = registry.load(root, { warn = function() end })
    return reg:view(registry.Source.BUILTIN)
end

test("the walk of the board folder finds command files", function()
    local files, folders = walked()
    ok(#files > 0, "no board command file found")
    ok(#folders > 1, "no nested board folder found")
end)

test("every board command file is the script of the row its path names", function()
    local files = walked()
    eq(unreachable(builtin_view(), BASE, files), {})
end)

test("a flat file that shadows its folder is named at the nested file", function()
    -- Place a flat file beside a folder of the same name
    local root = support.tempdir()
    local body = table.concat({
        'local command = require("@dev/command")',
        'return command({ summary = "Run it.", run = function() return 0 end })',
        "",
    }, "\n")
    local base = `{root}/.dev/commands/`
    for _, name in ipairs({ "board/seat.luau", "board/seat/ls.luau" }) do
        assert(fs.mkdir(fs.dirname(base .. name), { parents = true }))
        assert(fs.write(base .. name, body))
    end
    local view = registry.load(root, { warn = function() end }):view(registry.Source.PROJECT)

    -- Expect only the nested file named
    local problems =
        unreachable(view, base, { `{base}board/seat.luau`, `{base}board/seat/ls.luau` })
    eq(#problems, 1)
    ok(problems[1]:find("board/seat/ls.luau", 1, true), problems[1])
end)

test("every board command file loads as a valid spec through the registry", function()
    local view = builtin_view()
    local files = walked()
    local failures = {}
    for _, path in ipairs(files) do
        local row = view:find(words_of(path, BASE))
        local spec, reason = view:spec(row or {})
        if not spec then
            failures[#failures + 1] = `{path}: {tostring(reason)}`
        end
    end
    eq(failures, {})
end)

test("every board folder has a description", function()
    local _, folders = walked()
    local missing = {}
    for _, dir in ipairs(folders) do
        if not runtime.asset(dir .. "DESCRIPTION") then
            missing[#missing + 1] = dir
        end
    end
    eq(missing, {})
end)
