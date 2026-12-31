--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local registry = require("@dev/registry")
local spec = require("@dev/spec")
local SEE_ALSO_FIELD = spec.SEE_ALSO_FIELD
local runtime = require("@dev/runtime")
local text_width = require("@dev/text").width

local MAX_WIDTH = 80
local CODEPOINT = "[%z\1-\127\194-\244][\128-\191]*"
local NAME = "^[A-Za-z0-9_-]+$"
local ACCEPTED_FLAGS: { [string]: boolean } = { ["--"] = true, ["-h"] = true, ["--help"] = true }
for _, flag in ipairs(registry.GLOBAL_FLAGS) do
    ACCEPTED_FLAGS[flag] = true
end
local COMMAND_END: { [string]: boolean } =
    { ["|"] = true, ["||"] = true, ["&&"] = true, [";"] = true, [">"] = true }
local RESERVED_FLAGS_MESSAGE = "the spec declares -h or --help, which dev reserves before --"
local DOCS = "docs"
local OVERVIEW = "overview"
local SYNC_BASE = ".dev/sync-base"
local FRONT = "README"
local KIND_LINE = "^([^\n]*\n)<!%-%- kind: (%a+) %-%->(.*)$"

export type Kind = "guide" | "reference"

---The kind words a page may declare, by the word.
local KINDS: { [string]: Kind } = { guide = "guide", reference = "reference" }

export type File = {
    ---the topic's name
    name: string,
    ---the asset path of a built-in topic, the absolute path of a project one
    path: string,
    ---whether it ships with dev rather than with the project
    builtin: boolean,
    ---the member word of a page inside a folder, nil for a one-file page and a front page
    member: string?,
    ---the kind the second line declares, `guide` or `reference`, nil when it declares none
    kind: Kind?,
}

type Source = {
    ---the names inside a folder
    list: (path: string) -> { string },
    ---whether a path is a file
    is_file: (path: string) -> boolean,
    ---the text of a file
    read: (path: string) -> string?,
}

export type Problem = {
    ---path shown for the problem, relative to the project when inside it
    file: string,
    ---the line of the problem
    line: number,
    ---what is wrong
    message: string,
}

local M = {}

M.OVERVIEW = OVERVIEW

M.Kind = { GUIDE = KINDS.guide, REFERENCE = KINDS.reference }

local function is_own(root: string): boolean
    return fs.is_file(root .. "/luau/dev/cli.luau")
end

local EMBEDDED: Source = {
    list = runtime.assets,
    is_file = function(path: string): boolean
        return runtime.asset(path) ~= nil
    end,
    read = runtime.asset,
}

local DISK: Source = {
    list = function(path: string): { string }
        return fs.list(path) or {}
    end,
    is_file = fs.is_file,
    read = function(path: string): string?
        return (fs.read(path))
    end,
}

local function under(root: string): Source
    return {
        list = function(path: string): { string }
            return DISK.list(`{root}/{path}`)
        end,
        is_file = function(path: string): boolean
            return fs.is_file(`{root}/{path}`)
        end,
        read = function(path: string): string?
            return DISK.read(`{root}/{path}`)
        end,
    }
end

local function split_kind(body: string): (string, Kind?)
    local head, word, rest = body:match(KIND_LINE)
    local kind = if word then KINDS[word] else nil
    if not (head and kind) or (rest ~= "" and rest:sub(1, 1) ~= "\n") then
        return body, nil
    end
    return head .. rest:sub(2), kind
end

local function raw(file: File): string
    return (if file.builtin then runtime.asset(file.path) else fs.read(file.path)) or ""
end

local function gather(source: Source, dir: string, builtin: boolean, files: { File })
    local function add(name: string, path: string, member: string?)
        local _, kind = split_kind(source.read(path) or "")
        files[#files + 1] =
            { name = name, path = path, builtin = builtin, member = member, kind = kind }
    end
    for _, entry in ipairs(source.list(dir)) do
        local path = `{dir}/{entry}`
        local name = entry:match("^([^.].*)%.md$")
        if name and source.is_file(path) then
            add(name, path, nil)
        elseif not entry:find(".", 1, true) and source.is_file(`{path}/{FRONT}.md`) then
            add(entry, `{path}/{FRONT}.md`, nil)
            for _, page in ipairs(source.list(path)) do
                local member = page:match("^([^.].*)%.md$")
                if member and member ~= FRONT and source.is_file(`{path}/{page}`) then
                    add(entry, `{path}/{page}`, member)
                end
            end
        end
    end
end

---List the topic files, the built-in ones first.
---
---A folder `NAME` that holds `README.md` is one subject: its front page comes first and each other
---page of the folder follows with its member word.
---@param root project root
---@return the topics, each folder in name order
function M.files(root: string): { File }
    local files: { File } = {}
    gather(EMBEDDED, DOCS, true, files)
    gather(DISK, `{root}/.dev/help`, false, files)
    return files
end

---List the members of a subject, in member order.
---@param files the topics from `files`
---@param name the subject
---@return the members, empty for a one-file page
function M.members(files: { File }, name: string): { File }
    local out: { File } = {}
    for _, file in ipairs(files) do
        if file.name == name and file.member then
            out[#out + 1] = file
        end
    end
    table.sort(out, function(a: File, b: File): boolean
        return (a.member or "") < (b.member or "")
    end)
    return out
end

---Read a topic's text, without the kind line.
---@param file a topic from `files`
---@return text the file's text, empty when it cannot be read
function M.text(file: File): string
    return (split_kind(raw(file)))
end

---Return a topic's one-line summary, the part of its first line after the colon.
---@param file a topic from `files`
---@return summary the summary
function M.summary(file: File): string
    local first = M.text(file):match("^[^\n]*") or ""
    local cut = first:find(": ", 1, true)
    return cut and first:sub(cut + 2) or first
end

local function words_of(line: string): { string }
    local words: { string } = {}
    for word in line:gmatch("%S+") do
        words[#words + 1] = word
    end
    return words
end

local function is_placeholder(word: string): boolean
    return word == "" or word:find("^[<%[-]") ~= nil
end

local function has_sub(reg: registry.Registry, parent: { string }, sub: string): boolean
    local words = { table.unpack(parent) }
    words[#words + 1] = sub
    return reg:find(words) ~= nil
end

local function skip_global(words: { string }, start: number): number
    local i = start
    while words[i] and (registry.is_bare(words[i]) or registry.VALUE_FLAGS[words[i]]) do
        i = i + (registry.VALUE_FLAGS[words[i]] and 2 or 1)
    end
    return i
end

local function command_error(reg: registry.Registry, line: string): string?
    local words = words_of(line)
    local i = skip_global(words, 2)
    local name = words[i] or ""
    if is_placeholder(name) or name:sub(1, 2) == "__" then
        return nil
    end
    local path = { name }
    if not reg:find(path) then
        return "no command " .. name
    end
    while reg:is_parent(path) do
        local next_word = words[i + 1] or ""
        if is_placeholder(next_word) then
            break
        end
        if not has_sub(reg, path, next_word) then
            return string.format("dev %s has no subcommand %s", table.concat(path, " "), next_word)
        end
        path[#path + 1] = next_word
        i = i + 1
    end
    local valid = {}
    local shown = table.concat(path, " ")
    for _, flag in ipairs(reg:flags(path)) do
        valid[flag] = true
    end
    for _, flag in ipairs(reg:shadowed_flags(path)) do
        valid[flag] = true
    end
    for j = i + 1, #words do
        local word = words[j]
        if COMMAND_END[word] or word:sub(1, 1) == "#" then
            break
        end
        word = word:gsub("^%[", ""):gsub("%].*$", ""):gsub("=.*$", "")
        if word:sub(1, 1) == "-" and not ACCEPTED_FLAGS[word] and not registry.is_bare(word) then
            if not valid[word] then
                return string.format("dev %s takes no flag %s", shown, word)
            end
        end
    end
    return nil
end

local function shown_path(root: string, path: string): string
    local prefix = root .. "/"
    return path:sub(1, #prefix) == prefix and path:sub(#prefix + 1) or path
end

local function can_wrap(line: string): boolean
    if text_width(line) <= MAX_WIDTH then
        return false
    end
    local head = line:match("^" .. string.rep(CODEPOINT, MAX_WIDTH))
    return head ~= nil and line:find(" ", #head + 1, true) ~= nil
end

local function check_file(reg: registry.Registry, file: File, out: { Problem })
    local shown = file.builtin and file.path or shown_path(reg.root, file.path)
    local function problem(line: number, message: string)
        out[#out + 1] = { file = shown, line = line, message = message }
    end
    local member = file.member
    if not file.name:find(NAME) or (member and not member:find(NAME)) then
        problem(1, "the help page name must use only letters, digits, - and _")
    end
    local text = if file.builtin then DISK.read(`{reg.root}/{file.path}`) or "" else raw(file)
    local first = text:match("^[^\n]*") or ""
    local title = if member then `{file.name} {member}` else file.name
    local prefix = `# {title}: `
    if not (first:sub(1, #prefix) == prefix and #first > #prefix) then
        problem(1, `the first line must be "# {title}: <summary>"`)
    end
    if
        not file.builtin
        and not member
        and file.name ~= OVERVIEW
        and (
            runtime.asset(`{DOCS}/{file.name}.md`)
            or runtime.asset(`{DOCS}/{file.name}/{FRONT}.md`)
        )
    then
        problem(1, "help page " .. file.name .. " is also a built-in help page")
    end
    if not member and reg:find({ file.name }) then
        problem(1, "help page " .. file.name .. " is also a command")
    end
    local fence = false
    local number = 0
    for line in (text .. (text:sub(-1) == "\n" and "" or "\n")):gmatch("([^\n]*)\n") do
        number = number + 1
        if line:sub(1, 3) == "```" then
            fence = not fence
        elseif fence then
            if line:sub(1, 4) == "dev " then
                local err = command_error(reg, line)
                if err then
                    problem(number, err)
                end
            end
        else
            if line:sub(1, 1) ~= "|" and can_wrap(line) then
                problem(number, "the line is wider than 80 columns")
            end
            for span in line:gmatch("`(dev [^`]*)`") do
                local err = command_error(reg, span)
                if err then
                    problem(number, "`" .. span .. "`: " .. err)
                end
            end
        end
    end
end

local function declares_help(code: string?): boolean
    return code == spec.Reason.RESERVED_FLAG
end

---Check the topics and every project command's spec against the real commands and flags.
---
---The built-in topics are baked into dev, so they are checked from the `docs` folder on disk when
---the project is dev itself, detected by `luau/dev/cli.luau` existing, and the project's topics
---in every project. A topic's first line must be `# <name>: <summary>`, and a folder member's
---`# <name> <member>: <summary>`. Its name
---may not clash with a built-in topic or a command, and each backticked `dev ...` span or
---fenced `dev ...` line must name a real command or subcommand and only flags
---`Registry:flags` or `Registry:shadowed_flags` lists. A project command whose spec declares
---`-h` or `--help` is a problem too.
---@param reg the project's registry, whose warnings are ignored
---@return the problems in the order they were found
function M.check(reg: registry.Registry): { Problem }
    local out: { Problem } = {}
    local own = is_own(reg.root)

    -- Leave a page the lint sync manages to the template, whose pages follow another format
    local checked: { File } = {}
    local own_docs: { File } = {}
    if own then
        gather(under(reg.root), DOCS, true, own_docs)
    end
    for _, file in ipairs(own_docs) do
        if not fs.is_file(`{reg.root}/{SYNC_BASE}/{file.path}.base`) then
            checked[#checked + 1] = file
        end
    end
    local files = M.files(reg.root)
    for _, file in ipairs(files) do
        if not file.builtin then
            checked[#checked + 1] = file
        end
    end
    for _, file in ipairs(checked) do
        check_file(reg, file, out)
    end
    local pages: { [string]: boolean } = {}
    for _, file in ipairs(files) do
        pages[if file.member then `{file.name} {file.member}` else file.name] = true
    end
    for _, script in ipairs(reg:scripts()) do
        if script.source == registry.Source.PROJECT then
            local row: registry.SpecRow =
                { script = script.path, lang = script.lang, source = script.source }
            local ok, row_spec, _, code = pcall(reg.spec, reg, row)
            local file = shown_path(reg.root, script.path)
            if ok and declares_help(code) then
                out[#out + 1] = { file = file, line = 1, message = RESERVED_FLAGS_MESSAGE }
            end
            local loaded: command.Spec? = if ok then row_spec else nil
            local see_also: { string } = if loaded then loaded.see_also or {} else {}
            for _, page in ipairs(see_also) do
                if not pages[page] then
                    out[#out + 1] = {
                        file = file,
                        line = 1,
                        message = `the spec's {SEE_ALSO_FIELD} names {page}, which is no help page`,
                    }
                end
            end
        end
    end
    return out
end

return M
