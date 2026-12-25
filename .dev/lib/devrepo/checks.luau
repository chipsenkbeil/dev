--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local lintset = require("@dev/lintset")

local M = {}

---The directories whose Luau files the lint and format commands cover.
local LUA_ROOTS = {
    "luau/dev",
    "tests/lua",
    ".dev",
}

---The directories whose shell scripts the shell checks cover.
local SHELL_ROOTS = {
    "bin",
    "board",
    "scripts",
    "tests",
    ".dev",
}

local function lines_of(text)
    local lines = {}
    for line in text:gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    local rest = text:match("([^\n]+)$")
    if rest then
        lines[#lines + 1] = rest
    end
    return lines
end

---Find the regular files under the roots that exist, hidden and ignored ones included.
---@param root absolute project root
---@param roots paths relative to `root`
---@param include globs a file must match one of, every file when empty
---@param exclude globs that skip a file or folder, none when absent
---@return relative paths in byte order
function M.find(root, roots, include, exclude)
    local files = {}
    for _, path in ipairs(roots) do
        local walked = glob.walk(fs.join(root, path), {
            hidden = true,
            gitignore = false,
            include = include,
            exclude = exclude,
        })
        for _, file in ipairs(walked or {}) do
            files[#files + 1] = path .. "/" .. file
        end
    end
    table.sort(files)
    return files
end

---Append every file to a command prefix.
---@param prefix the command and its leading arguments
---@param files the files to add
---@return a new list
function M.with_files(prefix, files)
    local argv = { table.unpack(prefix) }
    for _, file in ipairs(files) do
        argv[#argv + 1] = file
    end
    return argv
end

---The Luau files the lint and format commands cover.
---@param root absolute project root
---@return relative paths in byte order within each root
function M.lua_files(root)
    local files = {}
    for _, path in ipairs(LUA_ROOTS) do
        for _, file in ipairs(M.find(root, { path }, { "*.luau" })) do
            files[#files + 1] = file
        end
    end
    return files
end

---Append the period to each Luau doc summary that lacks one, outside hidden folders.
---@param run the lint run for the command
---@param root absolute project root
---@return nil with the reason when a file cannot be read or written
function M.fix_summary_periods(run, root)
    local hidden = run.skip_hidden
    run.skip_hidden = true
    local _, luau_files = lintset.split_lua(run:all_lua())
    run.skip_hidden = hidden
    for _, file in ipairs(luau_files) do
        local ok, err = lintset.fix_summary_periods(root, file)
        if not ok then
            return nil, tostring(err)
        end
    end
    return true
end

---The Lua files of the ci pipelines, which ci runs as Lua.
---@param root absolute project root
---@return relative paths in byte order
function M.ci_files(root)
    return M.find(root, { ".ci" }, { "*.lua" })
end

---Read the first line of a file.
---@param root absolute project root
---@param file path relative to `root`
---@return the first line, empty for an empty or unreadable file
function M.first_line(root, file)
    local text = fs.read(fs.join(root, file)) or ""
    return text:match("^[^\n]*")
end

---The scripts the shell checks cover: a `.sh` name or a first line that names bash.
---@param root absolute project root
---@return relative paths in byte order
function M.shell_files(root)
    local files = {}
    for _, file in ipairs(M.find(root, SHELL_ROOTS, {}, { "*.bats", "*.md" })) do
        if file:find("%.sh$") or M.first_line(root, file):find("bash", 1, true) then
            files[#files + 1] = file
        end
    end
    return files
end

---The bats files under tests.
---@param root absolute project root
---@return relative paths in byte order
function M.bats_files(root)
    return M.find(root, { "tests" }, { "*.bats" })
end

---The Markdown files of the dev docs and the topic files.
---@param root absolute project root
---@return relative paths in byte order
function M.doc_files(root)
    return M.find(root, { "docs", ".dev/help" }, { "*.md" })
end

---Find the prose lines wider than a limit.
---
---Fenced code, table rows and lines that hold a URL are skipped.
---@param text contents of a Markdown file
---@param limit the widest a prose line may be, in columns
---@return line numbers of the findings
function M.long_lines(text, limit)
    local found = {}
    local fenced = false
    for number, line in ipairs(lines_of(text)) do
        if line:match("^%s*```") then
            fenced = not fenced
        elseif not fenced and not line:match("^%s*|") and not line:find("://", 1, true) then
            local _, continuations = line:gsub("[\128-\191]", "")
            if #line - continuations > limit then
                found[#found + 1] = number
            end
        end
    end
    return found
end

---Find the lines that are a whole `[[ ... ]]` test, which never fails a test under bash 3.2.
---@param text contents of a bats file
---@return line numbers of the findings
function M.bare_assertions(text)
    local found = {}
    for number, line in ipairs(lines_of(text)) do
        local body = line:gsub("^%s+", ""):gsub("%s+$", "")
        if #body >= 4 and body:sub(1, 2) == "[[" and body:sub(-2) == "]]" then
            found[#found + 1] = number
        end
    end
    return found
end

---Tell whether a `cargo tree --prefix none` listing holds a crate.
---@param tree the listing, one crate and version per line
---@param name the crate to look for
---@return whether some line starts with the crate's name and a space
function M.lists_crate(tree, name)
    for _, line in ipairs(lines_of(tree)) do
        if line:sub(1, #name + 1) == name .. " " then
            return true
        end
    end
    return false
end

return M
