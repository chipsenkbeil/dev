--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local registry = require("@dev/registry")
local shape = require("@dev/shape")
local topics = require("@dev/topics")

local VALUE_FLAGS = registry.VALUE_FLAGS
local GLOBAL_FLAGS = registry.GLOBAL_FLAGS
local HELP_FLAGS = { "-h", "--help" }

export type Item = command.CompleteItem

export type Context = command.CompleteCtx & {
    ---the project's registry
    reg: registry.Registry,
}

---The part of a flag or an argument that tells completion where its values come from.
export type Def = {
    ---the values the flag or argument takes
    choices: { string }?,
    ---a provider name, a list of values or a function that returns them
    complete: command.CompleteSource?,
}

type Provider = {
    ---the values the provider offers for the word being typed
    candidates: (ctx: Context) -> { Item },
}

local M = {}

local function item(entry: unknown): Item?
    if type(entry) == "string" then
        return { value = entry }
    end
    local value = shape.field(entry, "value") or shape.field(entry, 1)
    local desc = shape.field(entry, "desc") or shape.field(entry, 2)
    if type(value) ~= "string" then
        return nil
    end
    return { value = value, desc = if type(desc) == "string" then desc else nil }
end

local function items_of(list: unknown): { Item }
    local out: { Item } = {}
    for _, entry in ipairs(shape.items(list)) do
        local found = item(entry)
        if found then
            out[#out + 1] = found
        end
    end
    return out
end

local function provider(name: string): Provider?
    local file = name:gsub("-", "_")
    local ok, module = pcall(require, "@dev/complete/" .. file)
    if ok and type(module) == "table" and type(module.candidates) == "function" then
        return module
    end
    return nil
end

---List the values a flag or an argument's `complete` field names.
---@param def the flag or arg of a spec
---@param ctx the completion context
---@return the items, nothing when the provider errors
function M.values(def: Def?, ctx: Context): { Item }
    if not def then
        return {}
    end
    local source = def.complete
    local ok: boolean, found: unknown = true, nil
    if type(source) == "function" then
        local fn: (ctx: command.CompleteCtx) -> unknown = source
        ok, found = pcall(fn, ctx)
    elseif type(source) == "string" then
        local module = provider(source)
        ok, found = false, nil
        if module then
            ok, found = pcall(module.candidates, ctx)
        end
    elseif type(source) == "table" then
        found = source
    elseif def.choices then
        found = def.choices
    end
    return if ok then items_of(found) else {}
end

---List the commands as completion items, hidden ones left out.
---@param reg the project's registry
---@return one item per command
function M.commands(reg: registry.Registry): { Item }
    local out: { Item } = {}
    for _, row in ipairs(reg:commands()) do
        if not row.hidden then
            out[#out + 1] = { value = row.name, desc = row.desc }
        end
    end
    return out
end

---List the subcommands of a parent command as completion items.
---@param reg the project's registry
---@param words the parent's words
---@return one item per subcommand
function M.subs(reg: registry.Registry, words: { string }): { Item }
    local out: { Item } = {}
    if reg:is_parent(words) then
        for _, row in ipairs(reg:subs(words)) do
            out[#out + 1] = { value = row.words[#row.words], desc = row.desc }
        end
    end
    return out
end

---List the help pages as completion items.
---@param root the project root
---@return one item per help page
function M.topics(root: string): { Item }
    local out: { Item } = {}
    local seen: { [string]: boolean } = {}
    for _, file in ipairs(topics.files(root)) do
        if not seen[file.name] and not file.member then
            seen[file.name] = true
            out[#out + 1] = { value = file.name, desc = topics.summary(file) }
        end
    end
    return out
end

---List the members of a help page's folder as completion items.
---@param root the project root
---@param name the subject
---@return one item per member, empty for a page with none
function M.members(root: string, name: string): { Item }
    local out: { Item } = {}
    for _, file in ipairs(topics.members(topics.files(root), name)) do
        out[#out + 1] = { value = file.member or "", desc = topics.summary(file) }
    end
    return out
end

local function flag_words(spec: command.Spec?): { Item }
    local out: { Item } = {}
    for _, flag in ipairs(if spec and spec.flags then spec.flags else {}) do
        out[#out + 1] = { value = "--" .. flag.name, desc = flag.help }
        if flag.short then
            out[#out + 1] = { value = "-" .. flag.short, desc = flag.help }
        end
    end
    return out
end

local function flag_index(spec: command.Spec?): { [string]: command.Flag }
    local index: { [string]: command.Flag } = {}
    for _, flag in ipairs(if spec and spec.flags then spec.flags else {}) do
        index["--" .. flag.name] = flag
        if flag.short then
            index["-" .. flag.short] = flag
        end
    end
    return index
end

local function global_items(): { Item }
    local out: { Item } = {}
    for _, flag in ipairs(GLOBAL_FLAGS) do
        out[#out + 1] = { value = flag }
    end
    return out
end

local function leading_globals(words: { string }): (number, string?, string?)
    local root_dir: string?
    local i = 1
    while words[i] do
        local word = words[i]
        if VALUE_FLAGS[word] then
            if not words[i + 1] then
                return i, root_dir, word
            end
            if word == "-C" then
                root_dir = words[i + 1]
            end
            i = i + 2
        elseif registry.is_bare(word) then
            i = i + 1
        else
            break
        end
    end
    return i, root_dir, nil
end

local function walk_arguments(
    spec: command.Spec?,
    rest: { string }
): ({ string }, command.Flag?, { [string]: command.Flag })
    local index = flag_index(spec)
    local positional: { string } = {}
    local pending: command.Flag?
    local i = 1
    while i <= #rest do
        local word = rest[i]
        local flag = index[word]
        if word == "--" then
            break
        elseif flag and flag.kind ~= "boolean" then
            if i == #rest then
                pending = flag
            end
            i = i + 2
        elseif word:sub(1, 1) == "-" and #word > 1 then
            i = i + 1
        else
            positional[#positional + 1] = word
            i = i + 1
        end
    end
    return positional, pending, index
end

local function arg_def(spec: command.Spec?, count: number): command.Arg?
    local args: { command.Arg } = if spec and spec.args then spec.args else {}
    local def = args[count + 1]
    if not def and #args > 0 and args[#args].list then
        def = args[#args]
    end
    return def
end

---List what the word being typed can become.
---
---`words` holds every word typed after `dev`, the last being the one under the cursor. The list
---is not filtered by that word.
---@param root the project root
---@param reg the project's registry
---@param words the words, the last one possibly empty
---@return the candidates
---@return the word being typed
function M.candidates(root: string, reg: registry.Registry, words: { string }): ({ Item }, string)
    local typed = { table.unpack(words) }
    local cur = table.remove(typed) or ""
    local start, dir, waiting = leading_globals(typed)
    local home = os.getenv("HOME")
    if dir then
        if home and home ~= "" and (dir == "~" or dir:sub(1, 2) == "~/") then
            dir = home .. dir:sub(2)
        end
        root = dir
        reg = registry.load(dir, { warn = function() end })
    end
    if waiting then
        if waiting == "-C" then
            local ctx: Context =
                { root = root, reg = reg, words = {}, positional = {}, cur = cur, home = home }
            return M.values({ complete = "file" }, ctx), cur
        end
        return {}, cur
    end
    local prior = { table.unpack(typed, start) }
    if #prior == 0 then
        if cur:sub(1, 1) == "-" then
            return global_items(), cur
        end
        return M.commands(reg), cur
    end
    local path = { prior[1] }
    local found = reg:find(path)
    if not found then
        return {}, cur
    end
    local row: registry.Row = found
    local at = 2
    while row.parent do
        local word = prior[at]
        if not word then
            if cur:sub(1, 1) == "-" then
                return items_of(HELP_FLAGS), cur
            end
            return M.subs(reg, path), cur
        end
        path[#path + 1] = word
        local deeper = reg:find(path)
        if not deeper then
            return {}, cur
        end
        row = deeper
        at = at + 1
    end
    local ok, loaded = pcall(reg.spec, reg, row)
    local spec: command.Spec? = if ok then loaded else nil
    local rest = { table.unpack(prior, at) }
    local positional, pending, index = walk_arguments(spec, rest)
    local ctx: Context = {
        root = root,
        reg = reg,
        words = prior,
        positional = positional,
        cur = cur,
        home = home,
    }
    for _, word in ipairs(rest) do
        if word == "--" then
            return {}, cur
        end
    end
    if pending then
        ctx.flag = pending.name
        return M.values(pending, ctx), cur
    end
    local name, value = cur:match("^(%-%-[^=]+)=(.*)$")
    local named = if name then index[name] else nil
    if name and value and named and named.kind ~= "boolean" then
        ctx.flag = named.name
        ctx.cur = value
        local out: { Item } = {}
        for _, found in ipairs(M.values(named, ctx)) do
            out[#out + 1] = { value = name .. "=" .. found.value, desc = found.desc }
        end
        return out, cur
    end
    if cur:sub(1, 1) == "-" then
        local out = flag_words(spec)
        for _, flag in ipairs(HELP_FLAGS) do
            out[#out + 1] = { value = flag }
        end
        for _, global in ipairs(global_items()) do
            out[#out + 1] = global
        end
        return out, cur
    end
    local def = arg_def(spec, #positional)
    return M.values(if def then { complete = def.complete } else nil, ctx), cur
end

---Print `value<TAB>description` for each candidate that starts with the word being typed.
---@param root the project root
---@param reg the project's registry
---@param words the words typed after `dev`, the last one being completed
---@return code 0, also when a provider fails or has nothing
function M.run(root: string, reg: registry.Registry, words: { string }): number
    local ok, items, cur = pcall(M.candidates, root, reg, words)
    if not ok then
        return 0
    end
    local seen: { [string]: boolean } = {}
    for _, found in ipairs(items) do
        if found.value:sub(1, #cur) == cur and not seen[found.value] then
            seen[found.value] = true
            local desc = if found.desc and found.desc ~= "" then "\t" .. found.desc else ""

            -- Raw write: the TAB between value and description must reach the shell as it is.
            os.stdout:write(found.value, desc, "\n")
        end
    end
    return 0
end

return M
