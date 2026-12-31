--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local json = require("@dev/json")
local os = require("@dev/os")
local shape = require("@dev/shape")

local M = {}

---The first ci protocol that speaks the forms of ci deploy 86.
---
---Those are `ci run ls` until `RUN_LIST_PROTOCOL`, `ci box new`, `ci box rm`, `ci box targets` and
---`ps --project`. It also refuses a bare number on a time flag. Every client installed before it is
---at protocol 132.
M.NEW_FORMS_PROTOCOL = 134

---The first ci protocol that lists runs with `ci run --list` again.
---
---From it on, `ci run ls` runs a pipeline named `ls`, and `--all` and `-o` need `--list`.
M.RUN_LIST_PROTOCOL = 145

---The first ci protocol that has `ci project update`.
---
---It refreshes the Luau types of the ci table under `.ci/types` and merges the aliases into
---`.ci/.luaurc`. A client below it refuses the command.
M.PROJECT_UPDATE_PROTOCOL = 146

---The first ci protocol whose `ci box targets` prints the shapes document alone.
---
---Its targets come from `ci target ls --json`, which holds a row for each machine that offers each
---target. Every client from `NEW_FORMS_PROTOCOL` up to the one before it prints both documents.
M.SPLIT_TARGETS_PROTOCOL = 143

---The first ci protocol that calls the box group `ci machine`.
---
---From it on, `ci box` is refused. `targets` is `sizes`, `--shape` is `--size` and `retag` is
---`move NAME TARGET`. `extend` takes its lifetime or `keep` as a word and not as `--ttl` or
---`--keep`, `__complete boxes` is `__complete machines` and the settings table is `[machine]`.
M.MACHINE_PROTOCOL = 150

---The first ci protocol that takes `--tree local|pushed|ID`.
---
---It replaced `--local`, `--pushed` and `--source-tree`, and a client from it on refuses the old
---flags. Every client below it refuses `--tree`.
M.TREE_PROTOCOL = 150

---The first ci protocol whose `ci ssh` is a leaf that takes a machine, session or host name.
---
---From it on, `ci ssh config` and `ci ssh ls` look for a thing named `config` or `ls`. ci writes
---its ssh config after `ci machine` and `ci host ls`, and `ci host ls` lists the connectable hosts.
M.SSH_PROTOCOL = 150

local SECONDS_PER_HOUR = 3600
---Seconds in each duration unit.
local UNIT_SECONDS: { [string]: number } = { s = 1, m = 60, h = SECONDS_PER_HOUR, d = 86400 }

local protocol: number? = nil

local function attempt(): (number?, string)
    local errfile = fs.mktemp({ prefix = "dev-ciclient" })
    local out, code = os.capture({ "ci", "--json", "--version" }, { stderr = errfile })
    local errors = if errfile then fs.read(errfile) else nil
    if errfile then
        fs.remove(errfile)
    end
    local found = if code == 0 then shape.field(json.decode(out), "protocol") else nil
    if type(found) == "number" then
        return found, ""
    end
    local text = `{out}{errors or ""}`
    local shown = text:gsub("%s+$", "")
    local what = "The command `ci --json --version` gave no protocol."
    return nil, `{what} It exited {code} and printed: {shown}`
end

local function read_protocol(): number
    local found, why = attempt()
    if found == nil then
        return command.die(why)
    end
    return found
end

---Say whether `ci --json --version` answers with a protocol, without ending the run when it does
---not.
---
---A caller that can go on without ci asks this before any form pick, which would end the run.
---@return whether the protocol is known, read now when no earlier call did
function M.reachable(): boolean
    if protocol ~= nil then
        return true
    end
    protocol = (attempt())
    return protocol ~= nil
end

---Say whether the ci client speaks the forms of ci deploy 86.
---
---The first call reads the protocol from `ci --json --version` and every later call in the same
---process answers from that read. A read that fails, or whose answer holds no protocol, ends the
---run with an error that names the command and its output. dev never guesses a protocol and never
---tries one form and falls back to the other.
---@return whether the client's protocol is `NEW_FORMS_PROTOCOL` or above
function M.new_forms(): boolean
    local known: number = protocol or read_protocol()
    protocol = known
    return known >= M.NEW_FORMS_PROTOCOL
end

---Pick the word that lists jobs, which follows `ci run`.
---
---A client from `RUN_LIST_PROTOCOL` on runs a pipeline named `ls` for `ci run ls`, so it takes
---`--list` again. `ls` holds only from `NEW_FORMS_PROTOCOL` up to that protocol.
---@return `--list` below `NEW_FORMS_PROTOCOL` and from `RUN_LIST_PROTOCOL` on, `ls` between them
function M.run_list(): string
    local known: number = protocol or read_protocol()
    protocol = known
    if known >= M.NEW_FORMS_PROTOCOL and known < M.RUN_LIST_PROTOCOL then
        return "ls"
    end
    return "--list"
end

---Name the words that run the local tree for a client of one protocol.
---
---The pick reads nothing, so a caller that holds a protocol asks this and `local_tree` asks it for
---the client's own.
---@param known the client's protocol
---@return `--tree` and `local` from `TREE_PROTOCOL` on, `--local` below it
function M.tree_words(known: number): { string }
    if known >= M.TREE_PROTOCOL then
        return { "--tree", "local" }
    end
    return { "--local" }
end

---Pick the words that run the local tree.
---
---The read follows the rule of `new_forms`: one read per process, and a failed read ends the run.
---@return the words of `tree_words` for the client's protocol
function M.local_tree(): { string }
    local known: number = protocol or read_protocol()
    protocol = known
    return M.tree_words(known)
end

---Say whether the ci client has `ci project update`.
---
---The read follows the rule of `new_forms`: one read per process, and a failed read ends the run.
---@return whether the client's protocol is `PROJECT_UPDATE_PROTOCOL` or above
function M.project_update(): boolean
    local known: number = protocol or read_protocol()
    protocol = known
    return known >= M.PROJECT_UPDATE_PROTOCOL
end

---Pick the flag that names the project a run belongs to in `ci ps`.
---@return `--project` for a new client, `--repo` for an old one
function M.project_flag(): string
    if M.new_forms() then
        return "--project"
    end
    return "--repo"
end

---Say whether the ci client reads box targets from `ci target ls` and the shapes from `ci box
---targets`.
---
---It reads the protocol the way `new_forms` does and shares its read.
---@return whether the client's protocol is `SPLIT_TARGETS_PROTOCOL` or above
function M.split_targets(): boolean
    local known: number = protocol or read_protocol()
    protocol = known
    return known >= M.SPLIT_TARGETS_PROTOCOL
end

---Say whether the ci client speaks the machine words of `MACHINE_PROTOCOL`.
---
---The read follows the rule of `new_forms`: one read per process, and a failed read ends the run.
---@return whether the client's protocol is `MACHINE_PROTOCOL` or above
function M.machine_words(): boolean
    local known: number = protocol or read_protocol()
    protocol = known
    return known >= M.MACHINE_PROTOCOL
end

---Say whether `ci ssh` is a leaf that takes a name, with no `config` or `ls` subcommand.
---
---One read per process, and a failed read ends the run.
---@return whether the client's protocol is `SSH_PROTOCOL` or above
function M.ssh_leaf(): boolean
    local known: number = protocol or read_protocol()
    protocol = known
    return known >= M.SSH_PROTOCOL
end

---Give a time flag a value with a unit, which both clients take.
---
---The pick does not depend on the protocol, so it never reads one.
---@param value the duration as the user gave it
---@return the value with `s` after it when it was all digits, else the value as it was
function M.duration(value: string): string
    if value:find("^%d+$") then
        return `{value}s`
    end
    return value
end

---Give a box lifetime the form the client takes.
---
---A new client takes a duration with a unit, so a whole number of hours gets an `h` and a sum of
---terms of a count and a unit `d`, `h`, `m` or `s` passes through as given, as ci reads it. An old
---client takes only a whole number of hours, bare, so such a sum becomes its hours, rounded up.
---Zero, a fraction and any other text are refused for both.
---@param value the `--ttl` value as the user gave it
---@return the lifetime to hand to ci, nil when the client refuses the value
---@return the refusal text, nil when the value is taken
function M.ttl(value: string): (string?, string?)
    local refusal = `The \`--ttl\` value must be whole hours or terms such as 1h30m, not {value}.`
    local hours = value:find("^[1-9]%d*$") ~= nil
    local newest = M.new_forms()
    if hours then
        return if newest then `{value}h` else value, nil
    end
    local seconds = 0
    local rebuilt = ""
    for count, unit in value:gmatch("(%d+)(%a)") do
        local size = if unit then UNIT_SECONDS[unit] else nil
        if size == nil then
            return nil, refusal
        end

        -- The pattern matched digits, so the conversion succeeds
        seconds += tonumber(count) :: number * size
        rebuilt ..= `{count}{unit}`
    end
    if rebuilt ~= value or seconds == 0 then
        return nil, refusal
    end
    if newest then
        return value, nil
    end
    return tostring(math.ceil(seconds / SECONDS_PER_HOUR)), nil
end

return M
