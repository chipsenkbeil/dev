--!nonstrict
-- Strict typing is adopted folder by folder.
local M = {}

---The `.luaurc` of the temporary project the floor step analyses.
M.LUAURC = '{ "languageMode": "nonstrict", "lint": { "*": false }, "globals": ["arg"], '
    .. '"aliases": { "dev": "./.dev/types", "lib": "./.dev/lib" } }\n'

---The command of the temporary project, whose run makes the floor dev write its declarations.
M.COMMAND = "declare"

---The file of that command, which does nothing.
M.COMMAND_FILE = 'return require("@dev/command")({ summary = "Do nothing", remote = false, '
    .. "run = function() return 0 end })\n"

---The folder of the temporary project that holds the floor's declarations.
M.TYPES = ".dev/types"

---A strict file that requires one floor module, which fails when the `dev` alias does not resolve.
M.PROBE = '--!strict\nlocal fs = require("@dev/fs")\nreturn fs\n'

local MESSAGE_LIMIT_CHARS = 200

local function lines_of(text)
    local lines = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Tell whether a command file sets `remote = false` in its spec.
---@param text contents of a command file
---@return whether a line sets it
function M.sets_remote_false(text)
    for _, line in ipairs(lines_of(text)) do
        if line:match("^%s*remote%s*=%s*false%s*,?%s*$") then
            return true
        end
    end
    return false
end

---Find the `require("PREFIXNAME")` calls of a file.
---@param text contents of a Luau file
---@param prefix the alias with its slash, as `@dev/`
---@return a list of tables with the module `name` and the `line`
function M.requires(text, prefix)
    local found = {}
    for number, line in ipairs(lines_of(text)) do
        for name in line:gmatch("require%(%s*[\"']" .. prefix .. "([%w_/]+)[\"']%s*%)") do
            found[#found + 1] = { name = name, line = number }
        end
    end
    return found
end

---List the `.dev/lib` modules that files reach through `@lib` requires, and those they reach.
---@param seeds the texts of the files that start the search
---@param read reads a file relative to the root, nil when it is missing
---@return the paths of the reached modules relative to the root, in byte order
function M.reached_libs(seeds, read)
    local seen = {}
    local order = {}
    local queue = { table.unpack(seeds) }
    while #queue > 0 do
        local text = table.remove(queue)
        for _, found in ipairs(M.requires(text, "@lib/")) do
            local path = `.dev/lib/{found.name}.luau`
            local body = read(path)
            if body and not seen[path] then
                seen[path] = true
                order[#order + 1] = path
                queue[#queue + 1] = body
            end
        end
    end
    table.sort(order)
    return order
end

---Find the `@dev` requires of files that name a module the floor does not hold.
---@param texts the file contents keyed by path
---@param has tells whether the floor holds a module by its name under `@dev/`
---@return a list of tables with the `file`, the `line` and the `name`
function M.missing_modules(texts, has)
    local paths = {}
    for path in pairs(texts) do
        paths[#paths + 1] = path
    end
    table.sort(paths)
    local missing = {}
    for _, path in ipairs(paths) do
        for _, found in ipairs(M.requires(texts[path], "@dev/")) do
            if not has(found.name) then
                missing[#missing + 1] = { file = path, line = found.line, name = found.name }
            end
        end
    end
    return missing
end

---Turn the `--!strict` first line of a file into `--!nonstrict`, which keeps every line number.
---@param text contents of a Luau file
---@return the text with the mode line changed
function M.nonstrict(text)
    local changed = text:gsub("^%-%-!strict([\r\n])", "--!nonstrict%1")
    return changed
end

---Sort the `.dev` files into what the floor step requires, copies and type-checks.
---
---A command that sets `remote = false` and every helper run under the installed dev, so they are
---type-checked with the `.dev/lib` modules they reach. Every command, helper and reached module
---has its `@dev` requires checked. The copies hold every `.dev/lib` module and each file that is
---type-checked, read as nonstrict.
---@param commands the paths of the `.dev/commands` files
---@param helpers the paths of the `.dev/helpers` files
---@param libs the paths of the `.dev/lib` files
---@param read reads a file by its path relative to the root, nil when it is missing
---@return a table with `required` and `copies` as file text keyed by path, and `analyzed` as paths
function M.plan(commands, helpers, libs, read)
    local texts = {}
    local analyzed = {}
    local seeds = {}
    for _, file in ipairs(commands) do
        texts[file] = read(file) or ""
        if M.sets_remote_false(texts[file]) then
            analyzed[#analyzed + 1] = file
            seeds[#seeds + 1] = texts[file]
        end
    end
    for _, file in ipairs(helpers) do
        texts[file] = read(file) or ""
        analyzed[#analyzed + 1] = file
        seeds[#seeds + 1] = texts[file]
    end
    local copies = {}
    for _, file in ipairs(libs) do
        copies[file] = M.nonstrict(read(file) or "")
    end
    for _, file in ipairs(M.reached_libs(seeds, read)) do
        texts[file] = read(file) or ""
        analyzed[#analyzed + 1] = file
    end
    for _, file in ipairs(analyzed) do
        copies[file] = M.nonstrict(texts[file])
    end
    return { required = texts, analyzed = analyzed, copies = copies }
end

---Read the findings of a luau-analyze run, none from the declarations folder.
---@param out the luau-analyze output
---@param root the folder of the analysed project, which a path in the output may start with
---@return a list of tables with the `file`, the `line` and the first line of the `message`
function M.findings(out, root)
    local found = {}
    for _, line in ipairs(lines_of(out)) do
        local file, number, message = line:match("^(%S+)%((%d+),%d+%): (.*)$")
        if file and number and message then
            if file:sub(1, #root + 1) == root .. "/" then
                file = file:sub(#root + 2)
            end
            file = file:gsub("^%./", "")
            if file:sub(1, #M.TYPES + 1) ~= M.TYPES .. "/" then
                if #message > MESSAGE_LIMIT_CHARS then
                    message = message:sub(1, MESSAGE_LIMIT_CHARS) .. "..."
                end
                found[#found + 1] = { file = file, line = tonumber(number), message = message }
            end
        end
    end
    return found
end

return M
