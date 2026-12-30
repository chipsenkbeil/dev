--!strict
local command = require("@dev/command")
local shape = require("@dev/shape")
local spec = require("@dev/spec")

---The header words dev took before the spec fields existed, and what replaces each.
local GONE: { [string]: string } = {
    flags = "Declare each flag on its own `# flag: NAME -- HELP` line.",
    ["local"] = "Write `# runs_local` instead.",
}

type RawFlag = {
    ---the flag name, with no dashes
    name: string,
    ---the help line
    help: string?,
    ---the one-letter form
    short: string?,
    ---the value kind, nil for a switch
    kind: string?,
    ---the values a choice flag accepts
    choices: { string }?,
    ---the value when the flag is absent
    default: unknown?,
    ---whether the flag may repeat
    repeatable: boolean?,
    ---whether each value splits on commas into items
    list: boolean?,
    ---whether the flag must be given
    required: boolean?,
    ---whether `dev help` leaves the flag out
    hidden: boolean?,
}

type RawArg = {
    ---the argument name
    name: string,
    ---the help line
    help: string?,
    ---whether the argument must be given
    required: boolean?,
    ---whether the argument takes the rest of the words
    list: boolean?,
}

type Draft = {
    [string]: unknown,
    ---the one-line summary
    summary: string?,
    ---the group the command lists under
    group: string?,
    ---the flags, in header order
    flags: { RawFlag },
    ---the arguments, in header order
    args: { RawArg },
    ---the programs the command needs
    requires: { string },
    ---whether the command runs through `--remote`
    remote: boolean?,
    ---whether the command takes the global flags
    globals: boolean?,
    ---the job that builds the file the command needs
    fetch: command.Fetch?,
    ---the job whose patch the command applies
    patch: command.Fetch?,
    ---the text `dev help` prints
    long: string?,
}

local M = {}

local function skipped(line: string): boolean
    return line:find("^# *shellcheck ") ~= nil
end

local function ends_header(line: string, number: number): boolean
    return number > 1 and line:find("%S") ~= nil and line:sub(1, 1) ~= "#"
end

local function split_lines(text: string): { string }
    local lines: { string } = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = (line:gsub("\r$", ""))
    end
    return lines
end

local function split_words(text: string): { string }
    local words: { string } = {}
    for word in text:gmatch("[^,]+") do
        words[#words + 1] = word
    end
    return words
end

local function declaration_of(line: string, path: string): (RawFlag?, string?)
    local name = line:match("^# *flag: *(.*)$")
    local body, help = line:match("^# *flag: *(.-) +%-%- *(.*)$")
    if not name then
        return nil, nil
    end
    body = body or name
    local words: { string } = {}
    for word in body:gmatch("%S+") do
        words[#words + 1] = word
    end
    local flag_name = table.remove(words, 1)
    if flag_name == nil then
        return nil, "The flag line of " .. path .. " has no name."
    end
    local flag: RawFlag = { name = flag_name, help = help }
    local default_text: string?
    for _, word in ipairs(words) do
        local key, value = word:match("^(%a+)=(.*)$")
        local text = value or ""
        if key == "short" then
            flag.short = text
        elseif key == "kind" then
            flag.kind = text
        elseif key == "choices" then
            flag.choices = split_words(text)
        elseif key == "default" then
            default_text = text
        elseif word == "repeatable" then
            flag.repeatable = true
        elseif word == "list" then
            flag.list = true
        elseif word == "required" then
            flag.required = true
        elseif word == "hidden" then
            flag.hidden = true
        else
            return nil,
                "The flag line of "
                    .. path
                    .. " for "
                    .. flag.name
                    .. " holds `"
                    .. word
                    .. "`, which dev does not know."
        end
    end
    if default_text ~= nil then
        if flag.repeatable or flag.list then
            flag.default = split_words(default_text)
        elseif flag.kind == "number" then
            flag.default = tonumber(default_text)
        elseif flag.kind == "boolean" then
            flag.default = default_text == "true"
        else
            flag.default = default_text
        end
        if flag.default == nil then
            return nil, "The flag line of " .. path .. " for " .. flag.name .. " has a bad default."
        end
    end
    return flag, nil
end

local function arg_of(line: string, path: string): (RawArg?, string?)
    local body, help = line:match("^# *arg: *(.-) +%-%- *(.*)$")
    body = body or line:match("^# *arg: *(.*)$") or ""
    local words: { string } = {}
    for word in body:gmatch("%S+") do
        words[#words + 1] = word
    end
    local arg_name = table.remove(words, 1)
    if arg_name == nil then
        return nil, "The arg line of " .. path .. " has no name."
    end
    local arg: RawArg = { name = arg_name, help = help }
    for _, word in ipairs(words) do
        if word == "required" then
            arg.required = true
        elseif word == "list" then
            arg.list = true
        else
            return nil,
                "The arg line of "
                    .. path
                    .. " for "
                    .. arg.name
                    .. " holds `"
                    .. word
                    .. "`, which dev does not know."
        end
    end
    return arg, nil
end

---Read one line into the spec, and say whether it was a header word.
local function apply(draft: Draft, line: string, path: string): (boolean, string?)
    local value = line:match("^# *summary: *(.*)$")
    if value then
        draft.summary = value
        return true, nil
    end
    value = line:match(`^# *{spec.SEE_ALSO_FIELD}:(.*)$`)
    if value then
        local names: { string } = {}
        for _, name in ipairs(shape.items(draft[spec.SEE_ALSO_FIELD])) do
            if type(name) == "string" then
                names[#names + 1] = name
            end
        end
        for name in value:gmatch("%S+") do
            names[#names + 1] = name
        end
        draft[spec.SEE_ALSO_FIELD] = names
        return true, nil
    end
    value = line:match("^# *group: *(.*)$")
    if value then
        draft.group = value
        return true, nil
    end
    if line:find("^# *flag:") then
        local flag, reason = declaration_of(line, path)
        if not flag then
            return true, reason
        end
        draft.flags[#draft.flags + 1] = flag
        return true, nil
    end
    if line:find("^# *arg:") then
        local arg, reason = arg_of(line, path)
        if not arg then
            return true, reason
        end
        draft.args[#draft.args + 1] = arg
        return true, nil
    end
    local requires = line:match("^# *requires:(.*)$")
    if requires then
        for word in requires:gmatch("%S+") do
            draft.requires[#draft.requires + 1] = word
        end
        return true, nil
    end
    if line:find("^# *remote: *false *$") then
        draft.remote = false
        return true, nil
    end
    if line:find("^# *globals: *false *$") then
        draft.globals = false
        return true, nil
    end
    local job, file = line:match("^# *fetch +(%S+) +(%S+) *$")
    if job and file then
        draft.fetch = draft.fetch or { job = job, file = file }
        return true, nil
    end
    job, file = line:match("^# *patch +(%S+) +(%S+) *$")
    if job and file then
        draft.patch = draft.patch or { job = job, file = file }
        return true, nil
    end
    local word = line:match("^# *([%a_]+) *$")
    if
        word == "hidden"
        or word == "passthrough"
        or word == "runs_local"
        or word == "positional"
        or word == "inherit"
    then
        draft[word] = true
        return true, nil
    end
    local gone = line:match("^# *(%a+):") or word
    if gone and GONE[gone] then
        return true,
            "The header of " .. path .. " uses `" .. gone .. "`, which is gone. " .. GONE[gone]
    end
    return false, nil
end

---Parse the header of a `.sh` or `.ps1` command into a spec.
---
---The header is the comment block after the shebang. It ends at the first line that is not a
---comment. The grammar, one line each:
---
---    # summary: TEXT
---    # group: TEXT
---    # see_also: NAME [NAME...]
---    # hidden
---    # flag: NAME [short=S] [kind=K] [choices=a,b] [repeatable] [list] [required] [hidden]
---        [default=V] -- HELP
---    # arg: NAME [required] [list] -- HELP
---    # remote: false
---    # requires: WORD...
---    # passthrough
---    # runs_local
---    # positional
---    # inherit
---    # globals: false
---    # fetch JOB FILE
---    # patch JOB FILE
---
---The first plain comment is the summary when no `summary:` line is given, and the other plain
---comments are `long`, the text `dev help` prints. Lines that name `shellcheck` are skipped.
---@param text contents of the script
---@param path script path, named in the reasons
---@return spec the checked spec, with no `run`
---@return what is wrong with the header, nil when the header is valid
---@return code the code `validate` gives a spec it refuses for a reserved flag
function M.parse(text: string, path: string): (command.Spec?, string?, string?)
    local lines = split_lines(text)
    local first = lines[1] and lines[1]:sub(1, 2) == "#!" and 2 or 1
    local header_spec: Draft = { flags = {}, args = {}, requires = {} }
    local first_comment: number?
    local long: { string } = {}
    for number = first, #lines do
        local line = lines[number]
        if ends_header(line, number) then
            break
        end
        if line:sub(1, 1) == "#" and not skipped(line) then
            local known, reason = apply(header_spec, line, path)
            if reason then
                return nil, reason, nil
            end
            if not known then
                local plain = (line:gsub("^# ?", ""))
                long[#long + 1] = plain
                if first_comment == nil and plain ~= "" then
                    first_comment = #long
                end
            end
        end
    end
    if header_spec.summary == nil then
        header_spec.summary = first_comment and long[first_comment] or ""
        if first_comment then
            table.remove(long, first_comment)
            while long[1] == "" do
                table.remove(long, 1)
            end
        end
    end
    header_spec.long = #long > 0 and table.concat(long, "\n") or nil
    local checked, reason, code = spec.validate(header_spec)
    if not checked then
        return nil, `The header of {path} is wrong. {reason}`, code
    end
    return checked, nil, nil
end

return M
