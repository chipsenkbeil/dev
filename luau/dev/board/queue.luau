--!strict
local core = require("@dev/board/core")
local fs = require("@dev/fs")
local json = require("@dev/json")
local store = require("@dev/board/store")

local PRIVATE: store.Opts = { private = true }
local FILE_NAME_UNSAFE = "[^%w._-]"

export type Reason = "read" | "malformed"

---Why the queue file could not be used.
local Reason: { READ: "read", MALFORMED: "malformed" } = { READ = "read", MALFORMED = "malformed" }

export type Replay = "done" | "stop"

local Replay: { DONE: "done", STOP: "stop" } = { DONE = "done", STOP = "stop" }

---The changes made while Pomb could not be reached, kept in order in one file
---beside the local boards. The file holds the commands as typed and never a
---token, and only its owner can read it.
local M = { Replay = Replay, Reason = Reason }

export type Entry = {
    ---the subcommand, such as `move`
    sub: string,
    ---its arguments as typed
    args: { string },
    ---when it was queued, as an RFC 3339 stamp, nil in a file written by hand
    at: string?,
}

type QueueFields = {
    ---the queue's file
    path: string,
}

local Queue = {}
Queue.__index = Queue

export type Queue = typeof(setmetatable({} :: QueueFields, Queue))

---Open the queue of a board.
---@param name the board's name
---@return the queue, which may be empty
function M.new(name: string): Queue
    local safe = name:gsub(FILE_NAME_UNSAFE, "_")
    return setmetatable({ path = store.dir() .. "/" .. safe .. ".queue" }, Queue)
end

local function line_of(text: string, offset: number): number
    local _, breaks = text:sub(1, offset - 1):gsub("\n", "")
    return breaks + 1
end

local function entry_of(value: unknown): Entry?
    -- Refuse a value that is no table
    if type(value) ~= "table" then
        return nil
    end

    -- Read the three fields, each checked before the entry is built
    local fields = value :: { [string]: unknown }
    local sub, args, at = fields.sub, fields.args, fields.at
    if type(sub) ~= "string" or type(args) ~= "table" or (at ~= nil and type(at) ~= "string") then
        return nil
    end

    -- Read each argument, which must be a string
    local words: { string } = {}
    for _, word in ipairs(args :: { unknown }) do
        if type(word) ~= "string" then
            return nil
        end
        words[#words + 1] = word
    end
    return { sub = sub, args = words, at = at }
end

local function load(path: string): ({ Entry }?, string?, Reason?)
    if not fs.exists(path) then
        return {}, nil, nil
    end
    local text, err = fs.read(path)
    if not text then
        return nil, tostring(err), Reason.READ
    end
    local doc: unknown, message: string? = json.decode(text)
    if doc == nil then
        local offset = tonumber(tostring(message):match("offset (%d+)")) or 1
        return nil,
            path .. ":" .. line_of(text, offset) .. ": " .. tostring(message),
            Reason.MALFORMED
    end
    if type(doc) ~= "table" then
        return nil, path .. ":1: not a list of queued commands", Reason.MALFORMED
    end
    local list = doc :: { unknown } -- Decoded JSON holds anything, and each item is checked next
    if doc == json.null or (next(list) ~= nil and list[1] == nil) then
        return nil, path .. ":1: not a list of queued commands", Reason.MALFORMED
    end
    local entries: { Entry } = {}
    for index, item in ipairs(list) do
        local entry = entry_of(item)
        if not entry then
            return nil, path .. ": entry " .. index .. " is not a queued command", Reason.MALFORMED
        end
        entries[#entries + 1] = entry
    end
    return entries, nil, nil
end

local function save(path: string, entries: { Entry }): (true?, string?)
    if #entries == 0 then
        fs.remove(path)
        return true, nil
    end
    local text, err = json.encode(entries)
    if not text then
        return nil, tostring(err)
    end
    local ok, message, reason, detail = store.write(path, text .. "\n", PRIVATE)
    if not ok then
        return nil, core.file_refusal(reason, message, detail)
    end
    return true, nil
end

local function locked<T>(path: string, fn: () -> (T?, string?)): (T?, string?)
    local first, message, reason, detail = store.locked(path, PRIVATE, fn)
    if first == nil and reason then
        message = core.file_refusal(reason, message, detail)
    end
    return first, message
end

---List the queued changes.
---@return the changes in the order they were made, nil when the file could not be read
---@return why the file could not be read
function Queue.list(self: Queue): ({ Entry }?, string?, Reason?)
    return load(self.path)
end

---Count the queued changes.
---@return how many are waiting, 0 when there is no file, nil when it is malformed
---@return why the file could not be used
---@return the kind of failure, nil when the file loads
function Queue.count(self: Queue): (number?, string?, Reason?)
    local entries, message, reason = load(self.path)
    if not entries then
        return nil, message, reason
    end
    return #entries, nil, nil
end

---Add a change at the end.
---@param sub the subcommand
---@param args its arguments as typed
---@return ok true on success
---@return why it could not be kept
---@return the kind of failure when the file could not be loaded
function Queue.push(self: Queue, sub: string, args: { string }): (true?, string?, Reason?)
    local load_reason: Reason? = nil
    local ok, failure = locked(self.path, function(): (true?, string?)
        local entries, message, reason = load(self.path)
        if not entries then
            load_reason = reason
            return nil, message
        end
        entries[#entries + 1] = { sub = sub, args = args, at = store.stamp() }
        return save(self.path, entries)
    end)
    return ok, failure, load_reason
end

---Replay the changes in order while holding the queue's lock.
---
---Each change leaves the file as soon as `replay` has dealt with it. A process
---that dies while `replay` runs leaves that change queued, so delivery is at
---least once. The first change that `replay` answers `M.Replay.STOP` for stays,
---with every change behind it.
---@param replay deals with one change
---@return how many left the queue, nil when the file could not be used
---@return why it could not be used
---@return the kind of failure when the file could not be loaded
function Queue.drain(self: Queue, replay: (entry: Entry) -> Replay): (number?, string?, Reason?)
    local load_reason: Reason? = nil
    local drained, failure = locked(self.path, function(): (number?, string?)
        local entries, message, reason = load(self.path)
        if not entries then
            load_reason = reason
            return nil, message
        end
        local handled = 0
        while #entries > 0 do
            if replay(entries[1]) == Replay.STOP then
                break
            end
            table.remove(entries, 1)
            handled = handled + 1
            local ok, err = save(self.path, entries)
            if not ok then
                return nil, err
            end
        end
        return handled, nil
    end)
    return drained, failure, load_reason
end

return M
