--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local fs = require("@dev/fs")
local dirs = require("@dev/dirs")

local STATE_NAME = "dev/board"
local LOOP_MARK = "__board keepalive"
local CAP_MINUTES = { ["1 pomodoro"] = 50, ["2 pomodori"] = 100 }
local CAP_DEFAULT_MINUTES = 150

---The claims `dev board take` holds: one state file per card, with the pid of
---the keep-alive loop and the fence of the claim. A state file never holds the
---token.
local M = {}

export type State = {
    ---the card's full id
    card: string,
    ---the fence of the claim
    fence: number,
    ---the keep-alive loop's process id
    pid: number?,
}

---The minutes between two renewals.
M.TICK_MINUTES = 5

---The seconds between two renewals.
M.TICK_SECONDS = M.TICK_MINUTES * 60

---The claim's lease in seconds.
M.TTL_SECONDS = 900

---Find the directory that holds the state files.
---@return dir the `dev/board` directory under the state home
function M.dir(): string
    return dirs.state() .. "/" .. STATE_NAME
end

---Name the state file of a card.
---@param card the card's full id, which must be a plain id
---@return path the file
function M.path(card: string): string
    if not core.is_card_id(card) then
        error(`not a plain card id: {string.format("%q", tostring(card))}`)
    end
    return M.dir() .. "/" .. card
end

---Count the renewals a card's loop may make before it ends by itself.
---
---The loop lives for twice the card's size: 50 minutes for 1 Pomodoro, 100 for
---2 Pomodori and 150 for anything else, or the given seconds when those run
---longer.
---@param size the card's size label
---@param seconds the seconds a stretch of work needs the claim for
---@return ticks the renewals
---@return minutes the loop's lifetime in minutes
function M.cap(size: string, seconds: number?): (number, number)
    local minutes = CAP_MINUTES[size:lower()] or CAP_DEFAULT_MINUTES
    if seconds then
        minutes = math.max(minutes, math.ceil(seconds / 60))
    end
    return math.ceil(minutes / M.TICK_MINUTES), minutes
end

---Read a card's state.
---@param card the card's full id
---@return the state, nil when the card has none
function M.read(card: string): State?
    local text = fs.read(M.path(card))
    local fence = text and tonumber(text:match("fence=(%d+)"))
    if not text or not fence then
        return nil
    end
    return { card = card, fence = fence, pid = tonumber(text:match("pid=(%d+)")) }
end

---Write a card's state with mode 600.
---@param state the state to keep
---@return ok true on success
---@return message the lower layer's message, nil when the reason names the refusal
---@return reason the fixed reason it failed
---@return detail the path or directory the reason names
function M.write(state: State): (true?, string?, core.FileReason?, string?)
    local dir = M.dir()
    local ok, message = fs.mkdir(dir, { parents = true })
    if not ok then
        return nil, message, nil, nil
    end
    local path = M.path(state.card)
    local pending = path .. ".new"
    if os.run({ "chmod", "700", dir }) ~= 0 then
        return nil, nil, core.FileReason.PROTECT, dir
    end
    local made = os.run({ "sh", "-c", 'umask 077 && : >"$1"', "sh", pending })
    if made ~= 0 then
        return nil, nil, core.FileReason.WRITE, path
    end
    local body =
        string.format("card=%s\nfence=%d\npid=%d\n", state.card, state.fence, state.pid or 0)
    ok, message = fs.write(pending, body)
    if not ok then
        return nil, message, nil, nil
    end
    if os.run({ "mv", "-f", pending, path }) ~= 0 then
        return nil, nil, core.FileReason.WRITE, path
    end
    return true, nil, nil, nil
end

local function alive(pid: number): boolean
    local out = os.capture({ "ps", "-p", tostring(pid), "-o", "command=" }, { stderr = "null" })
    return out:find(LOOP_MARK, 1, true) ~= nil
end

---End a landed card's claim, sending a release only when the claim file held a fence.
---@param backend the board backend
---@param card the card's full id
---@param held the claim state read before the landing
---@return sent true when the release went, false when it failed, nil when no fence exists
---@return stuck why the release failed, nil when the backend named a reason
---@return reason the reason the backend named
---@return detail the holder or the card id the backend named
function M.finish(
    backend: core.Backend,
    card: string,
    held: State?
): (boolean?, string?, core.ReleaseReason?, string?)
    M.stop(card)
    if not held then
        return nil, nil, nil, nil
    end
    local released, stuck, reason, detail = backend:release(card, held.fence)
    return if released then true else false, stuck, reason, detail
end

---Stop a card's loop and forget its claim state.
---@param card the card's full id
---@return what was kept, nil when the card had no state
function M.stop(card: string): State?
    local state = M.read(card)
    if not state then
        return nil
    end
    fs.remove(M.path(card))
    if state.pid and state.pid > 0 and alive(state.pid) then
        os.run({ "kill", tostring(state.pid) }, { stderr = "null" })
    end
    return state
end

---Keep a card's state with a new loop and stop the loop it had.
---@param state the state with the new loop's pid
---@param old_pid the pid of the loop to stop
---@return ok true on success
---@return message the lower layer's message, nil when the reason names the refusal
---@return reason the fixed reason the state could not be written
---@return detail the path or directory the reason names
function M.replace(state: State, old_pid: number?): (true?, string?, core.FileReason?, string?)
    local ok, message, reason, detail = M.write(state)
    if ok and old_pid and old_pid > 0 and old_pid ~= state.pid and alive(old_pid) then
        os.run({ "kill", tostring(old_pid) }, { stderr = "null" })
    end
    return ok, message, reason, detail
end

return M
