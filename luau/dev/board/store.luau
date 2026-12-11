--!strict
local core = require("@dev/board/core")
local lock = require("@dev/lock")
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local time = require("@dev/time")
local xdg = require("@dev/xdg")

local PRIVATE_MODE = tonumber("600", 8)
local SHARED_MODE = tonumber("644", 8)
local STATE_NAME = "dev/boards"
local ID_BYTES = 16

---The files a local board and the offline queue live in: where they sit, a
---lock that keeps two processes from writing at once, and writes that rename a
---finished file into place.
local M = {}

export type Opts = {
    ---whether the files are state no one else may read
    private: boolean?,
}

---Find the directory that holds the boards and the queues.
---@return dir the `dev/boards` directory under the state home
function M.dir(): string
    return xdg.state_home() .. "/" .. STATE_NAME
end

---Make a random id, the shape of a version 4 UUID.
---@return id the id, in lower case hex
function M.id(): string
    local bytes = assert(os.random_bytes(ID_BYTES))
    local hex = bytes:gsub(".", function(char: string): string
        return string.format("%02x", char:byte())
    end)
    return string.format(
        "%s-%s-4%s-%x%s-%s",
        hex:sub(1, 8),
        hex:sub(9, 12),
        hex:sub(14, 16),
        8 + assert(tonumber(hex:sub(17, 17), 16)) % 4,
        hex:sub(18, 20),
        hex:sub(21, 32)
    )
end

---Tell the time.
---@return seconds since the epoch
function M.now(): number
    return time.now().seconds
end

---Tell the time as an RFC 3339 stamp in UTC.
---@param at seconds since the epoch, `now()` when nil
---@return stamp the stamp, such as `2026-10-27T22:28:05Z`
function M.stamp(at: number?): string
    local stamp = time.format({ seconds = math.floor(at or M.now()), nanos = 0, offset = 0 })
    return assert(stamp)
end

---Make a directory, at mode 700 when it holds private state.
---@param dir the directory
---@param private whether the directory holds state no one else may read
---@return ok true on success
---@return message the lower layer's message, nil when the reason names the refusal
---@return reason the fixed reason it failed
---@return detail the directory the reason names
local function prepare(dir: string, private: boolean?): (true?, string?, core.FileReason?, string?)
    local ok, message = fs.mkdir(dir, { parents = true })
    if not ok then
        return nil, message, nil, nil
    end
    if private and os.run({ "chmod", "700", dir }) ~= 0 then
        return nil, nil, core.FileReason.PROTECT, dir
    end
    return true, nil, nil, nil
end

---Run a function while holding the exclusive lock beside a file.
---
---The lock is `<path>.lock` for a private file. Any other file keeps its lock in the
---state directory, named for the file's path, so the project tree gets no lock
---file. The system drops it when the process ends, so a crash never leaves one
---behind.
---@param path the file the lock guards
---@param opts whether the files are private
---@param fn what to run
---@return first what `fn` returned, nil when the lock could not be taken
---@return second the second value of `fn`, or the lower layer's message when the lock could not be taken
---@return reason the fixed reason the lock could not be taken
---@return detail the path or directory the reason names
function M.locked<A, B>(
    path: string,
    opts: Opts?,
    fn: () -> (A?, B?)
): (A?, (B | string)?, core.FileReason?, string?)
    local private = opts and opts.private
    local lock_path = path .. ".lock"
    if not private then
        lock_path = M.dir() .. "/locks/" .. path:gsub("[^%w._-]", "_") .. ".lock"
    end
    local ok, message, reason, detail = prepare(fs.dirname(lock_path), true)
    if not ok then
        return nil, message, reason, detail
    end
    ok, message, reason, detail = prepare(fs.dirname(path), private)
    if not ok then
        return nil, message, reason, detail
    end
    local handle, err = lock.lock(lock_path, { mode = PRIVATE_MODE })
    if not handle then
        return nil, tostring(err), core.FileReason.LOCK, path
    end
    local ran, first, second = pcall(fn)
    handle:release()
    if not ran then
        error(first, 0)
    end
    return first, second, nil, nil
end

---Read a JSON file.
---@param path the file
---@return doc the decoded document, nil when the file is missing or unreadable
---@return message the lower layer's message, nil when the file is missing or the reason names the refusal
---@return reason the fixed reason it could not be used
---@return detail the path the reason names
function M.read(path: string): (unknown, string?, core.FileReason?, string?)
    if not fs.exists(path) then
        return nil, nil, nil, nil
    end
    local text, err = fs.read(path)
    if not text then
        return nil, tostring(err), core.FileReason.READ, path
    end
    local doc = json.decode(text)
    if doc == nil then
        return nil, nil, core.FileReason.NOT_JSON, path
    end
    return doc, nil, nil, nil
end

---Write a file by making a temporary one beside it and renaming it over.
---@param path the file
---@param text what it holds
---@param opts whether to make it readable by its owner alone
---@return ok true on success
---@return message the lower layer's message, nil when the reason names the refusal
---@return reason the fixed reason it failed
---@return detail the path or directory the reason names
function M.write(
    path: string,
    text: string,
    opts: Opts?
): (true?, string?, core.FileReason?, string?)
    local private = opts and opts.private
    local ok, message, reason, detail = prepare(fs.dirname(path), private)
    if not ok then
        return nil, message, reason, detail
    end
    local mode = private and PRIVATE_MODE or SHARED_MODE
    ok, message = fs.write(path, text, { mode = mode, atomic = true })
    if not ok then
        return nil, tostring(message), core.FileReason.WRITE, path
    end
    return true, nil, nil, nil
end

return M
