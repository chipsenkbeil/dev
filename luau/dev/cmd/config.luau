--!strict
local config = require("@dev/config")
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local review = require("@dev/board/review")
local term = require("@dev/term")
local text = require("@dev/text")
local toml = require("@dev/toml")

local PASS_ENTRY = "^[%w_./][%w_. /-]*$"
local MAX_PORT = 65535
local MAX_PORT_DIGITS = 5

---How an answer for a key becomes a value.
export type Kind = "string" | "integer" | "list" | "pass"

type KindSet = {
    ---the answer is kept as typed
    STRING: Kind,
    ---the answer is a whole number from 1 to 65535
    INTEGER: Kind,
    ---the answer is a comma separated list
    LIST: Kind,
    ---the answer is a `pass:<entry>` reference
    PASS: Kind,
}
local Kind: KindSet = { STRING = "string", INTEGER = "integer", LIST = "list", PASS = "pass" }

---What an answer becomes once converted.
export type Value = string | number | { string }

export type Key = {
    ---the dotted key
    name: string,
    ---how an answer for the key becomes a value
    kind: Kind,
    ---whether a blank answer is refused
    required: boolean,
    ---the prompt shown for the key
    ask: string,
    ---the value the setting takes when it is unset, listed beside the key
    default: number?,
}

type Answer = {
    ---the dotted key
    key: string,
    ---the converted answer
    value: Value,
}

local M = {}

M.KEYS = {
    { name = "board.pomb.url", kind = Kind.STRING, required = true, ask = "Pomb URL" },
    {
        name = "board.pomb.token",
        kind = Kind.PASS,
        required = true,
        ask = "Pomb token reference, as pass:<entry>",
    },
    { name = "gerrit.host", kind = Kind.STRING, required = false, ask = "Gerrit host" },
    {
        name = "board.pomb.field_prefix",
        kind = Kind.STRING,
        required = false,
        ask = "Pomb field prefix",
    },
    { name = "gerrit.port", kind = Kind.INTEGER, required = false, ask = "Gerrit port" },
    {
        name = "board.ship.source_roots",
        kind = Kind.LIST,
        required = false,
        ask = "Source roots, comma separated",
    },
    {
        name = review.ROUND_CAP_KEY,
        kind = Kind.INTEGER,
        required = false,
        ask = "Review round cap",
        default = review.DEFAULT_ROUND_CAP,
    },
} :: { Key }

---The sentence that says why `toml.set` wrote nothing, before the parser's line when it has one
local SET_REFUSALS: { [string]: string } = {
    [toml.SetRefusal.BAD_KEY] = "The key is not a plain dotted key",
    [toml.SetRefusal.BAD_VALUE] = "The value cannot be written",
    [toml.SetRefusal.ALREADY_SET] = "The key is already set",
    [toml.SetRefusal.UNPARSEABLE] = "The file does not parse, line",
    [toml.SetRefusal.RESULT_INVALID] = "The file would not parse after the key was added, line",
}

local function user_path(): string
    local home = os.getenv("HOME")
    if not home or home == "" then
        return command.die("HOME is not set.")
    end
    return home .. "/.config/dev/config.toml"
end

local function split_list(answer: string): { string }
    local items: { string } = {}
    for item in answer:gmatch("[^,]+") do
        local trimmed = item:match("^%s*(.-)%s*$") or ""
        if trimmed ~= "" then
            items[#items + 1] = trimmed
        end
    end
    return items
end

local function convert(key: Key, answer: string): (Value?, string?)
    if key.kind == Kind.PASS then
        local entry = answer:match("^pass:(.+)$")
        if entry and entry:find(PASS_ENTRY) and not entry:find("..", 1, true) then
            return answer, nil
        end
        return nil, "The token key takes only a pass:<entry> reference. Nothing was kept for it."
    elseif key.kind == Kind.INTEGER then
        local number = answer:match("^%d+$") and #answer <= MAX_PORT_DIGITS and tonumber(answer)
        if number and number >= 1 and number <= MAX_PORT then
            return number, nil
        end
        return nil, `The key {key.name} takes a whole number from 1 to {MAX_PORT}.`
    elseif key.kind == Kind.LIST then
        local items = split_list(answer)
        if #items > 0 then
            return items, nil
        end
        return nil, `The key {key.name} takes a comma separated list.`
    end
    return answer, nil
end

local function read_answer(key: Key): string?
    if key.kind ~= Kind.PASS then
        return os.stdin:read("*l")
    end
    local restore = term.silent(0)
    local ok, line = pcall(os.stdin.read, os.stdin, "*l")
    restore()
    if not ok then
        error(line, 0)
    end
    command.say("")
    return line
end

local function ask(key: Key): Value?
    while true do
        -- Leave the cursor on the prompt line
        os.stdout:write(key.ask, key.required and ": " or " (blank to skip): ")
        os.stdout:flush()
        local line = read_answer(key)
        if line == nil then
            command.say("")
            return nil
        end
        local answer = line:match("^%s*(.-)%s*$") or ""
        if answer == "" and not key.required then
            return nil
        elseif answer ~= "" then
            local value, refusal = convert(key, answer)
            if value ~= nil then
                return value
            end
            command.say(refusal or "")
        end
    end
end

local function refusal_sentence(path: string, key: string, reason: string?, detail: string?): string
    local sentence = (SET_REFUSALS[reason or ""] or "") .. (detail and " " .. detail or "")
    return text.sentence(path .. ": " .. key .. ": " .. sentence)
end

local function write_answers(answers: { Answer })
    local path = user_path()
    local body = fs.exists(path) and fs.read(path) or ""
    for _, answer in ipairs(answers) do
        local updated, reason, detail = toml.set(body, answer.key, answer.value)
        if updated then
            body = updated
        else
            command.die(refusal_sentence(path, answer.key, reason, detail))
        end
    end
    local made, made_err = fs.mkdir(fs.dirname(path), { parents = true })
    if not made then
        command.die(text.sentence(tostring(made_err)))
    end
    local written, write_err = fs.write(path, body)
    if not written then
        command.die(text.sentence(path .. ": " .. tostring(write_err)))
    end
    for _, answer in ipairs(answers) do
        command.say("Wrote " .. answer.key .. " to " .. path .. ".")
    end
end

local function any_required(keys: { Key }): boolean
    for _, key in ipairs(keys) do
        if key.required then
            return true
        end
    end
    return false
end

local function unset_keys(): ({ Key }, { [string]: boolean })
    local unset: { Key }, is_unset: { [string]: boolean } = {}, {}
    for _, key in ipairs(M.KEYS) do
        if config.user(key.name) == nil then
            unset[#unset + 1] = key
            is_unset[key.name] = true
        end
    end
    return unset, is_unset
end

local function report(is_unset: { [string]: boolean }, interactive: boolean)
    for _, key in ipairs(M.KEYS) do
        if not interactive or not is_unset[key.name] then
            local state = "set"
            if is_unset[key.name] then
                state = key.required and "unset, required" or "unset"
                if key.default then
                    state ..= `, default {key.default}`
                end
            end
            command.say(key.name .. ": " .. state)
        end
    end
end

local function ask_all(unset: { Key }): ({ Answer }, { Key })
    local answers: { Answer }, left: { Key } = {}, {}
    for _, key in ipairs(unset) do
        local value = ask(key)
        if value == nil then
            left[#left + 1] = key
        else
            answers[#answers + 1] = { key = key.name, value = value }
        end
    end
    return answers, left
end

---Report whether a command may ask for a key.
---
---It may at a terminal when `DEV_AGENT` is unset.
---@return askable true when standard input is a terminal and `DEV_AGENT` is unset
function M.askable(): boolean
    local agent = os.getenv("DEV_AGENT")
    return (agent == nil or agent == "") and os.isatty(0)
end

---Ask for one key and write the answer to the user config.
---
---It asks only for a key the user file leaves unset, and only when `askable` holds.
---An answer is never echoed back.
---@param name the dotted key, one of `KEYS`
---@return the value written, nil when the key was not asked for or no answer came
function M.prompt(name: string): Value?
    if not M.askable() or config.user(name) ~= nil then
        return nil
    end
    for _, key in ipairs(M.KEYS) do
        if key.name == name then
            local value = ask(key)
            if value ~= nil then
                write_answers({ { key = name, value = value } })
            end
            return value
        end
    end
    return nil
end

---Report the user keys, and on a terminal ask for the ones that are unset.
---
---Without a terminal it prints each key and whether it is set, and exits 1 when
---a required key is unset. On a terminal it asks for each unset key as a line
---on standard input and appends the answers to the user config, keeping what is
---there. An answer for `board.pomb.token` that is not `pass:<entry>` is
---refused and never printed or written, and the terminal does not echo it.
---@return code 0, or 1 when a required key is still unset
function M.run(): number
    local unset, is_unset = unset_keys()
    local interactive = os.isatty(0)
    report(is_unset, interactive)
    if not interactive then
        return any_required(unset) and 1 or 0
    end
    local answers, left = ask_all(unset)
    if #answers > 0 then
        write_answers(answers)
    end
    return any_required(left) and 1 or 0
end

return M
