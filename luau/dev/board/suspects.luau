--!strict
local core = require("@dev/board/core")
local config = require("@dev/config")
local fs = require("@dev/fs")
local land = require("@dev/board/land")
local select = require("@dev/board/select")

---The landed cards of a red ship batch that touched a failing test's files.
local M = {}

---The suffixes a dotted Lua module path may carry
local LUA_SUFFIXES = { ".lua", "/init.lua" }

---The suffixes an `@alias/x/y` Luau module path may carry
local LUAU_SUFFIXES = { ".luau", "/init.luau" }

export type Entry = {
    ---the card as the ship prints it
    label: string,
    ---the card's landed commit
    landed: string,
    ---the card
    card: core.Card,
}

---Read the folder prefixes a required module is searched under.
---They come from `board.ship.source_roots`.
---@param root the project root
---@return the prefixes, empty when the key is unset
local function source_roots(root: string): { string }
    local roots = config.get(root, "board.ship.source_roots")
    local found: { string } = {}
    if type(roots) == "table" then
        -- A decoded config list holds anything, and each item is checked as it is read
        for _, base in ipairs(roots :: { unknown }) do
            if type(base) == "string" then
                found[#found + 1] = base
            end
        end
    end
    return found
end

local function module_file(root: string, roots: { string }, from: string, name: string): string?
    if name:sub(1, 1) == "." then
        for _, path in ipairs(select.relative(from, name)) do
            if fs.read(root .. "/" .. path) then
                return path
            end
        end
        return nil
    end
    local relative = (name:gsub("%.", "/"))
    local suffixes = LUA_SUFFIXES
    if name:sub(1, 1) == "@" then
        relative = name:sub(2)
        suffixes = LUAU_SUFFIXES
    end
    for _, base in ipairs(roots) do
        for _, suffix in ipairs(suffixes) do
            local path = base .. relative .. suffix
            if fs.read(root .. "/" .. path) then
                return path
            end
        end
    end
    return nil
end

---Add each existing repo file that the text names in a quoted string.
---@param root the project root
---@param text the text to scan
---@param found the paths found so far, updated in place
local function add_quoted(root: string, text: string, found: { [string]: boolean })
    for _, pattern in ipairs({ '"([^"\n]+)"', "'([^'\n]+)'" }) do
        for name in text:gmatch(pattern) do
            if fs.read(root .. "/" .. name) then
                found[name] = true
            end
        end
    end
end

---List a file, the Lua files it loads with `require`, directly or through another, and the repo
---files it names in a quoted string.
---A quoted file counts as itself. Only the first file is scanned for quoted names, and a quoted
---file is not traversed.
---@param root the project root
---@param path the file, relative to the root
---@return the paths, the file itself included
function M.loaded(root: string, path: string): { [string]: boolean }
    local seen: { [string]: boolean } = { [path] = true }
    local queue: { string } = { path }
    local quoted: { [string]: boolean } = {}
    local roots = source_roots(root)
    add_quoted(root, fs.read(root .. "/" .. path) or "", quoted)
    local at = 1
    while queue[at] do
        local from = queue[at]
        local text = fs.read(root .. "/" .. from) or ""
        at = at + 1
        for name in text:gmatch('require%("([%w_.%-@/]+)"%)') do
            local file = module_file(root, roots, from, name)
            if file and not seen[file] then
                seen[file] = true
                queue[#queue + 1] = file
            end
        end
    end
    for name in pairs(quoted) do
        seen[name] = true
    end
    return seen
end

---Name, for each failing test file, the cards whose landed commit touched what it loads.
---@param root the project root
---@param failed the failing test files
---@param entries the cards that would ship
---@return the suspect list
---@return each card the list names, once
function M.lines(root: string, failed: { string }, entries: { Entry }): ({ string }, { Entry })
    if #failed == 0 then
        return { "The failing row printed no FAIL line, so no suspect is named." }, {}
    end
    local named: { Entry } = {}
    local listed: { [number]: boolean } = {}
    local touched: { { [string]: boolean } } = {}
    local unread: { string } = {}
    for i, entry in ipairs(entries) do
        local set: { [string]: boolean } = {}
        local files = land.touched(root, entry.landed)
        if not files then
            unread[#unread + 1] = "  The files of " .. entry.label .. " could not be read."
        end
        for _, path in ipairs(files or {}) do
            set[path] = true
        end
        touched[i] = set
    end
    local lines = { "Suspects among the landed cards:" }
    for _, line in ipairs(unread) do
        lines[#lines + 1] = line
    end
    for _, path in ipairs(failed) do
        local loaded = M.loaded(root, path)
        local hits: { string } = {}
        for i, entry in ipairs(entries) do
            for file in pairs(loaded) do
                if touched[i][file] then
                    if not listed[i] then
                        listed[i] = true
                        named[#named + 1] = entry
                    end
                    hits[#hits + 1] = "    "
                        .. entry.label
                        .. " ("
                        .. land.short(entry.landed)
                        .. ")"
                    break
                end
            end
        end
        if #hits == 0 then
            lines[#lines + 1] = "  "
                .. path
                .. ": no landed card in this batch touched it or the code it loads."
        else
            lines[#lines + 1] = "  " .. path .. ":"
            for _, hit in ipairs(hits) do
                lines[#lines + 1] = hit
            end
        end
    end
    if #entries > 1 and #named == #entries then
        return { "Every landed card matches the failing files, so no suspect is named." }, {}
    end
    return lines, named
end

return M
