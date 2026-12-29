--!strict
local dev_os = require("@dev/os")
local dirs = require("@dev/dirs")
local fs = require("@dev/fs")

local STATE_NAME = "dev/board"
local NAME_SUFFIX = ".seen"
local CARD_SUFFIX = ".cardseen"
local CARD_CHARS = 8
local FILE_MODE = tonumber("600", 8)

---The activity stamps that tell a claim's keep-alive loop whether anyone still works on its
---card: one file per agent name and one per card, each holding the epoch second and the pid of
---the dev command that wrote it.
local M = {}

export type Stamp = {
    ---the epoch second the stamp was written
    at: number,
    ---the pid of the dev process that wrote it, 0 when none is known
    pid: number,
}

---The seconds without a dev command after which a claim stops being renewed.
M.IDLE_SECONDS = 1800

---Find the directory that holds the state files and the stamps beside them.
---@return dir the `dev/board` directory under the state home
function M.dir(): string
    return dirs.state() .. "/" .. STATE_NAME
end

---Name the stamp file of an agent name, with each odd character, `/` included, written as `@`.
---@param name the agent name
---@return path the file
function M.path(name: string): string
    local plain = name:gsub("[^%w%._-]", "@")
    return M.dir() .. "/" .. plain .. NAME_SUFFIX
end

---Name the stamp file of a card.
---@param card the card's full id or a prefix of at least 8 characters
---@return path the file
function M.card_path(card: string): string
    local plain = card:sub(1, CARD_CHARS):lower():gsub("[^%w-]", "_")
    return M.dir() .. "/" .. plain .. CARD_SUFFIX
end

---Find the card an agent name works on, when its last of three segments is a card id.
---@param name the agent name, such as `repo/helper/CARD`
---@return card the segment, nil when the name has no card id
function M.card_of(name: string): string?
    local last = name:match("^[^/]+/[^/]+/([^/]+)$")
    if last and #last >= CARD_CHARS and last:find("^[%x-]+$") then
        return last
    end
    return nil
end

---Stamp an agent name as active now, and the card its name or the caller gives.
---
---A stamp that cannot be written is skipped, since no command fails for it.
---@param name the agent name
---@param card the card to stamp, nil to take the card from the name
function M.touch(name: string, card: string?)
    if not fs.mkdir(M.dir(), { parents = true }) then
        return
    end
    local body = `at={os.time()}\npid={dev_os.getpid()}\n`
    fs.write(M.path(name), body, { atomic = true, mode = FILE_MODE })
    local worked = card or M.card_of(name)
    if worked then
        fs.write(M.card_path(worked), body, { atomic = true, mode = FILE_MODE })
    end
end

---Write a moment as UTC for a message.
---@param at the epoch second
---@return text the moment as `YYYY-MM-DD HH:MM`
function M.clock(at: number): string
    return os.date("!%Y-%m-%d %H:%M", at) :: string
end

---Read a stamp file.
---@param path the stamp file
---@return stamp the stamp, nil when the file is missing or holds none
function M.read(path: string): Stamp?
    local text = fs.read(path)
    local at = text and tonumber(text:match("at=(%d+)"))
    if not text or not at then
        return nil
    end
    return { at = at, pid = tonumber(text:match("pid=(%d+)")) or 0 }
end

local function running(pid: number): boolean
    return pid > 0 and dev_os.run({ "kill", "-0", tostring(pid) }, { stderr = "null" }) == 0
end

---Test whether nobody worked on a claim for a while.
---
---A file counts as active when its stamp is younger than the limit or the dev process that wrote
---it still runs. A missing file counts as idle only once the limit has passed since `started`.
---@param paths the stamp files of the claimant and its card
---@param started the epoch second the loop began
---@param limit the idle seconds after which a claim is quiet
---@return quiet true when every file is idle
function M.quiet(paths: { string }, started: number, limit: number): boolean
    local now = os.time()
    for _, path in ipairs(paths) do
        local stamp = M.read(path)
        if stamp then
            if now - stamp.at < limit or running(stamp.pid) then
                return false
            end
        elseif now - started < limit then
            return false
        end
    end
    return true
end

return M
