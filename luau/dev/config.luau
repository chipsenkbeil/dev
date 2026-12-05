--!strict
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local toml = require("@dev/toml")
local dev_command = require("@dev/command")

---Read dev's config files: `~/.config/dev/config.toml`, overridden key by key
---by `<project>/.dev/config.toml`.
local M = {}

type Tree = { [string]: unknown }

type FindOpts = {
    ---whether the user file wins over the project file
    user_first: boolean?,
    ---the project file's text, in place of reading it from disk
    project_text: string?,
}

---Parse one config file.
---@param path string the file
---@return tree the parsed file, an empty table when it does not exist
---@return string? message `<path>:<line>: <reason>` when it is malformed or unreadable
local function read(path: string): (Tree?, string?)
    if not fs.exists(path) then
        return {}, nil
    end
    local text, err = fs.read(path)
    if not text then
        return nil, path .. ": " .. tostring(err)
    end
    local tree, message = toml.parse(text)
    if not tree then
        return nil, path .. ":" .. tostring(message)
    end
    return tree, nil
end

local function child(value: unknown, part: string): unknown
    if type(value) ~= "table" then
        return nil
    end

    -- type() proved a table, and a config table has string keys
    return (value :: Tree)[part]
end

local function lookup(tree: Tree, parts: { string }): unknown
    local value: unknown = tree
    for _, part in ipairs(parts) do
        value = child(value, part)
    end
    return value
end

local function find(root: string, key: string, opts: FindOpts): unknown
    if dev_os.getuid() == 0 then
        return nil
    end
    local home = dev_os.getenv("HOME")
    local project = root .. "/.dev/config.toml"
    local paths = { project }
    if home and home ~= "" then
        local user = home .. "/.config/dev/config.toml"
        if opts.user_first then
            table.insert(paths, 1, user)
        else
            paths[#paths + 1] = user
        end
    end
    local parts = {}
    for part in key:gmatch("[^.]+") do
        parts[#parts + 1] = part
    end
    local trees: { Tree } = {}
    for index, path in ipairs(paths) do
        local tree: Tree?, err: string?
        if opts.project_text and path == project then
            tree, err = toml.parse(opts.project_text)
            err = err and "trunk " .. project .. ":" .. err
        else
            tree, err = read(path)
        end
        if not tree then
            return dev_command.die(err or "")
        end
        trees[index] = tree
    end
    for _, tree in ipairs(trees) do
        local value = lookup(tree, parts)
        if value ~= nil then
            return value
        end
    end
    return nil
end

---Look up a dotted key such as `remote.runner`.
---
---The project file wins over the user file. A malformed file ends the process
---with `<path>:<line>: <reason>` and exit 1. As root no file is read.
---@param root the project root
---@param key dotted key
---@return the value, or nil when neither file sets it
function M.get(root: string, key: string): unknown
    return find(root, key, {})
end

---Look up a dotted key with the project file's text given, not read from disk.
---
---The text stands for the project file and still wins over the user file, which a
---caller uses to read the file as another commit holds it. Errors end the process
---as in `get`.
---@param root string the project root
---@param key string dotted key
---@param text string the project file's text, empty when that commit has none
---@return value the value, or nil when neither the text nor the user file sets it
function M.get_text(root: string, key: string, text: string): unknown
    return find(root, key, { project_text = text })
end

---Look up a dotted key with the user file winning over the project file, for a
---setting a host chooses for itself.
---@param root string the project root
---@param key string dotted key
---@return value the value, or nil when neither file sets it
function M.prefer_user(root: string, key: string): unknown
    return find(root, key, { user_first = true })
end

---Look up a dotted key in the user file alone.
---
---A project file cannot set it, which is how a key that names a server or a
---secret stays out of a repository's reach. A malformed file ends the process
---with `<path>:<line>: <reason>` and exit 1. As root no file is read.
---@param key dotted key
---@return the value, or nil when the user file does not set it
function M.user(key: string): unknown
    local home = dev_os.getenv("HOME")
    if dev_os.getuid() == 0 or not home or home == "" then
        return nil
    end
    local tree, err = read(home .. "/.config/dev/config.toml")
    if not tree then
        return dev_command.die(err or "")
    end
    local parts = {}
    for part in key:gmatch("[^.]+") do
        parts[#parts + 1] = part
    end
    return lookup(tree, parts)
end

return M
