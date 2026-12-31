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
local NAME = "^[a-z][a-z0-9]*$"
local KIND_PREFIX = "<!-- kind:"
local KIND_WORD = "^<!%-%- kind: (%S+) %-%->$"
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
local PROJECT_HELP = ".dev/help"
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

---The members of each subject of the help tree, by the subject.
type Tree = { [string]: { [string]: boolean } }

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
    gather(DISK, `{root}/{PROJECT_HELP}`, false, files)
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

local function is_slot(word: string): boolean
    return word:find("^[<%[]") ~= nil or word:find("^[A-Z][A-Z0-9_]*$") ~= nil
end

local function missing_sub(path: { string }, word: string): string
    return `dev {table.concat(path, " ")} has no subcommand {word}`
end

local function walk(
    reg: registry.Registry,
    words: { string },
    first: number
): ({ string }, number, string?)
    local i = first
    local path = { words[i] }
    while reg:is_parent(path) do
        local next_word = words[i + 1] or ""
        if is_placeholder(next_word) then
            break
        end
        if not has_sub(reg, path, next_word) then
            return path, i, missing_sub(path, next_word)
        end
        path[#path + 1] = next_word
        i = i + 1
    end
    return path, i, nil
end

local function help_error(
    reg: registry.Registry,
    tree: Tree,
    words: { string },
    last: number
): string?
    local named: { string } = {}
    for j = last + 1, #words do
        local word = words[j]
        if COMMAND_END[word] or word:sub(1, 1) == "#" then
            break
        end
        if word:sub(1, 1) ~= "-" and not word:find("^%[%-") then
            named[#named + 1] = word
        end
    end
    local first = named[1]
    if not first then
        return nil
    end
    for _, word in ipairs(named) do
        if is_slot(word) then
            return `dev help {word} holds a placeholder, not a command or a page`
        end
    end
    if reg:find({ first }) then
        local path, _, err = walk(reg, named, 1)
        if not err and #path < #named then
            err = missing_sub(path, named[#path + 1])
        end
        return err
    end
    local members = tree[first]
    if not members then
        return `dev help {first} names no command and no page`
    elseif #named == 1 or (#named == 2 and members[named[2]]) then
        return nil
    elseif #named == 2 then
        return `help page {first} has no member {named[2]}`
    end
    return `dev help {first} takes at most one member word`
end

local function command_error(reg: registry.Registry, tree: Tree, line: string): string?
    local words = words_of(line)
    local i = skip_global(words, 2)
    local name = words[i] or ""
    if is_placeholder(name) or name:sub(1, 2) == "__" then
        return nil
    end
    if not reg:find({ name }) then
        return "no command " .. name
    end
    local path, last, walked = walk(reg, words, i)
    if walked then
        return walked
    end
    i = last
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
    if shown == registry.HELP then
        return help_error(reg, tree, words, i)
    end
    return nil
end

local function command_names(subject: string): { string }
    local names = { subject }
    if subject:sub(-2) == "es" then
        names[#names + 1] = subject:sub(1, -3)
    end
    if subject:sub(-1) == "s" then
        names[#names + 1] = subject:sub(1, -2)
    end
    return names
end

local function check_layout(source: Source, dir: string, out: { Problem })
    local function problem(path: string, message: string)
        out[#out + 1] = { file = path, line = 1, message = message }
    end
    local function is_folder(path: string): boolean
        local name = path:match("[^/]*$") or ""
        return not name:find(".", 1, true) and not source.is_file(path)
    end
    local entries = source.list(dir)
    local files: { [string]: boolean } = {}
    for _, entry in ipairs(entries) do
        local name = entry:match("^([^.].*)%.md$")
        if name and source.is_file(`{dir}/{entry}`) then
            files[name] = true
        end
    end
    for _, entry in ipairs(entries) do
        local path = `{dir}/{entry}`
        if is_folder(path) then
            if files[entry] then
                problem(path, `help page {entry} is both a file and a folder`)
            end
            if not source.is_file(`{path}/{FRONT}.md`) then
                problem(path, `the help folder {entry} holds no {FRONT}.md front page`)
            end
            for _, inner in ipairs(source.list(path)) do
                if is_folder(`{path}/{inner}`) then
                    problem(`{path}/{inner}`, "a help folder may not hold a folder")
                end
            end
        end
    end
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

local function check_guide(text: string, problem: (line: number, message: string) -> ())
    -- Name the owner's limits for a guide
    local GUIDE_MAX_LINES = 100
    local GUIDE_MAX_WORDS = 600
    local LINES_PER_FENCED_LINE = 5
    local GUIDE_MIN_TASKS = 3
    local GUIDE_MAX_TASKS = 5
    local READ_NEXT = "Read next"

    -- Count the lines, the lines inside fences and the second-level headings outside them
    local total = 0
    local fenced = 0
    local fence = false
    local headings: { number } = {}
    local titles: { [number]: string } = {}
    local has_entry = false
    for line in (text .. (text:sub(-1) == "\n" and "" or "\n")):gmatch("([^\n]*)\n") do
        total += 1
        if line:sub(1, 3) == "```" then
            fence = not fence
        elseif fence then
            fenced += 1
        elseif line:sub(1, 3) == "## " then
            headings[#headings + 1] = total
            titles[total] = line:sub(4)
            has_entry = false
        elseif line:find("^[-*] ") or line:find("^%d+%. ") then
            has_entry = true
        end
    end
    local words = 0
    for _ in text:gmatch("%S+") do
        words += 1
    end

    -- Report each limit the page is over with the count found
    if total > GUIDE_MAX_LINES then
        problem(1, `a guide holds at most {GUIDE_MAX_LINES} lines, this one holds {total}`)
    end
    if words > GUIDE_MAX_WORDS then
        problem(1, `a guide holds at most {GUIDE_MAX_WORDS} words, this one holds {words}`)
    end
    if fenced * LINES_PER_FENCED_LINE < total then
        problem(
            1,
            `a guide holds at least a fifth of its lines inside fences, `
                .. `this one holds {fenced} of {total}`
        )
    end

    -- Hold the sections to three to five tasks and a last Read next list
    local last = headings[#headings]
    local ends_on_next = last ~= nil and titles[last] == READ_NEXT
    local tasks = #headings - (if ends_on_next then 1 else 0)
    if tasks < GUIDE_MIN_TASKS or tasks > GUIDE_MAX_TASKS then
        problem(
            1,
            `a guide holds {GUIDE_MIN_TASKS} to {GUIDE_MAX_TASKS} task sections, `
                .. `this one holds {tasks}`
        )
    end
    if not ends_on_next then
        problem(last or 1, `a guide must end on a "## {READ_NEXT}" section`)
    elseif not has_entry then
        problem(last, `the "## {READ_NEXT}" section holds no list entry`)
    end
end

local function check_file(reg: registry.Registry, tree: Tree, file: File, out: { Problem })
    local shown = file.builtin and file.path or shown_path(reg.root, file.path)
    local function problem(line: number, message: string)
        out[#out + 1] = { file = shown, line = line, message = message }
    end
    local member = file.member
    if not file.name:find(NAME) or (member and not member:find(NAME)) then
        problem(1, "the help page name must use only lowercase letters and digits, from a letter")
    end
    if member then
        for _, command_name in ipairs(command_names(file.name)) do
            if has_sub(reg, { command_name }, member) then
                problem(1, `help member {member} is also a subcommand of dev {command_name}`)
            end
        end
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
    local second = text:match("^[^\n]*\n([^\n]*)") or ""
    local word = second:match(KIND_WORD)
    if second:sub(1, #KIND_PREFIX) == KIND_PREFIX and not (word and KINDS[word]) then
        problem(2, 'the kind line must be "<!-- kind: guide -->" or "<!-- kind: reference -->"')
    end
    if file.kind == KINDS.guide then
        check_guide(text, problem)
    end
    local fence = false
    local number = 0
    for line in (text .. (text:sub(-1) == "\n" and "" or "\n")):gmatch("([^\n]*)\n") do
        number = number + 1
        if line:sub(1, 3) == "```" then
            fence = not fence
        elseif fence then
            if line:sub(1, 4) == "dev " then
                local err = command_error(reg, tree, line)
                if err then
                    problem(number, err)
                end
            end
        else
            if line:sub(1, 1) ~= "|" and can_wrap(line) then
                problem(number, "the line is wider than 80 columns")
            end
            for span in line:gmatch("`(dev [^`]*)`") do
                local err = command_error(reg, tree, span)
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
---`# <name> <member>: <summary>`. A subject and a member are lowercase letters and digits from a
---letter, a subject is a file or a folder and never both, a folder holds a `README.md` and no
---folder, and a member is no subcommand of the command named like its subject, or like it less a
---final `s` or `es`. A subject may not clash with a built-in topic or a command. A second line that
---starts `<!-- kind:` must name `guide` or `reference`. Each backticked `dev ...` span or fenced
---`dev ...` line must name a real command or subcommand and only flags `Registry:flags` or
---`Registry:shadowed_flags` lists, and a `dev help` one a command or a page of the tree, with no
---placeholder. A page of kind `guide` holds at most 100 lines and 600 words, at least a fifth of
---its lines inside fences, three to five task sections and a last `## Read next` section with a
---list entry, and no other page is held to a limit. A project command whose spec declares `-h`
---or `--help` is a problem too.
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
    if own then
        check_layout(under(reg.root), DOCS, out)
    end
    check_layout(under(reg.root), PROJECT_HELP, out)
    local tree: Tree = {}
    for _, file in ipairs(if own then checked else files) do
        local members = tree[file.name] or {}
        tree[file.name] = members
        if file.member then
            members[file.member] = true
        end
    end
    for _, file in ipairs(checked) do
        check_file(reg, tree, file, out)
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
