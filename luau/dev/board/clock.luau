--!strict
local core = require("@dev/board/core")
local claims = require("@dev/board/claims")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local text = require("@dev/text")

local SUFFIX = ".clock"
local BEAT_SUFFIX = ".beat"
local STOPPING_SUFFIX = ".stopping"
local SECONDS_PER_MINUTE = 60
local START = "start"
local STOP = "stop"

export type Reason = "dropped" | "not_started"

---Why a clock could not follow a card.
local Reason: { DROPPED: "dropped", NOT_STARTED: "not_started" } = {
    DROPPED = "dropped",
    NOT_STARTED = "not_started",
}

type ColumnRole = {
    ---the stage the column holds
    stage: "icebox" | "backlog" | "progress" | "review" | "blocked",
    ---the role of its holder
    role: string,
}

---The role of a column's holder, by stage name, in board order.
local COLUMN_ROLES: { ColumnRole } = {
    { stage = "icebox", role = "scoper" },
    { stage = "backlog", role = "planner" },
    { stage = "progress", role = "implementer" },
    { stage = "review", role = "reviewer" },
    { stage = "blocked", role = "lead" },
}

---The role clock `dev board time start` runs: one state file per card beside
---the claim state, holding the role and the start time on this machine.
local M = { Reason = Reason }

---The most minutes one entry logs.
M.MAX_MINUTES = 1440

---The words after `dev board time` that run the clock.
M.WORDS = { [START] = true, [STOP] = true }

---Trim a role flag and refuse a blank one or one with control characters.
---@param flag the `--as` value
---@return role the role, nil when the flag is missing or unusable
function M.role(flag: string?): string?
    local role = flag and flag:match("^%s*(.-)%s*$")
    if not role or role == "" or role:find("%c") then
        return nil
    end
    return role
end

export type State = {
    ---the card's full id
    card: string,
    ---the role the stretch counts for
    role: string,
    ---the epoch seconds the clock started
    start: number,
}

export type Running = {
    ---the card's full id
    id: string,
    ---the role the clock counts for
    role: string,
    ---the whole minutes it has run
    minutes: number,
    ---the card's name
    name: string,
}

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = {
    ---what to print on success
    output: string?,
    ---what went wrong
    message: string?,
    ---2 for a usage error, 1 for a failure or a lint finding, nil on success
    code: number?,
    ---lines for standard error when the change still went through
    warnings: { string }?,
    ---whether the output goes through the pager when it is taller than the screen
    page: boolean?,
    ---true when the refusal must not be queued for a later sync, as a move to Done is not
    unqueued: boolean?,
    ---true when the landing turn was lost before the landing
    lost: boolean?,
    ---true when trunk moved under the turn and nothing was pushed
    moved: boolean?,
    ---true when the change is on trunk although the result is a failure
    landed: boolean?,
    ---true when a card word named no one card, as opposed to a board that failed to answer
    unresolved: boolean?,
    ---true when the board refused the time entry of a clock stop
    refused: boolean?,
}

local function refuse(
    made: { read code: number?, read message: string? },
    refused: boolean?
): Result
    return { code = made.code, message = made.message, refused = refused }
end

---Read the seconds since the epoch. Tests replace it.
---@return seconds the current time
function M.now(): number
    return os.time()
end

---Name the state file of a card's clock.
---@param card the card's full id
---@return path the file
function M.path(card: string): string
    return claims.path(card) .. SUFFIX
end

---Name the file a stop moves the clock to while it logs the stretch.
---@param card the card's full id
---@return path the file
function M.stopping_path(card: string): string
    return M.path(card) .. STOPPING_SUFFIX
end

---Read a card's running clock.
---@param card the card's full id
---@return the clock, nil when none runs
function M.read(card: string): State?
    local contents = fs.read(M.path(card))
    local start = contents and tonumber(contents:match("start=(%d+)"))
    local role = contents and contents:match("role=([^\n]+)")
    if not start or not role then
        return nil
    end
    return { card = card, role = role, start = start }
end

---Count the minutes a stretch logs, rounded and held within 1 to 1440, or 0 under a minute.
---@param seconds the elapsed seconds
---@return minutes the minutes
function M.minutes(seconds: number): number
    if seconds < SECONDS_PER_MINUTE then
        return 0
    end
    local minutes = math.floor(seconds / SECONDS_PER_MINUTE + 0.5)
    return math.min(M.MAX_MINUTES, minutes)
end

---Start a card's clock.
---@param card the card
---@param role the role the stretch counts for
---@return result the refusal, or the start line
function M.start(card: core.Card, role: string): Result
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    for _, label in ipairs(card.labels or {}) do
        if label == core.NEEDS_HUMAN then
            return refuse(
                guards.failure(
                    "Card " .. prefix .. " is " .. core.NEEDS_HUMAN .. ". Nobody works it."
                )
            )
        end
    end
    local running = M.read(card.id)
    if running then
        return refuse(
            guards.failure(
                "Card " .. prefix .. " already has a running " .. running.role .. " clock."
            )
        )
    end
    fs.remove(M.stopping_path(card.id))
    local ok, message = fs.mkdir(claims.dir(), { parents = true })
    if ok then
        ok, message = fs.write(
            M.path(card.id),
            string.format("card=%s\nrole=%s\nstart=%d\n", card.id, role, M.now())
        )
    end
    if not ok then
        return refuse(guards.failure(message or ""))
    end
    return { output = "started the " .. role .. " clock on " .. prefix }
end

---Name the file where the keep-alive loop leaves the time of its last renewal.
---@param card the card's full id
---@return path the file
function M.beat_path(card: string): string
    return claims.path(card) .. BEAT_SUFFIX
end

---Find the second a running clock stopped counting.
---
---A live claim keeps the clock counting up to now. A claim that went quiet for longer than its
---lease stops it at the last renewal, or at its start when none came. A clock with no claim
---stops at twice the card's size.
---@param card the card, whose size sets the cap
---@param running the clock
---@param now the epoch seconds the caller counts to
---@return ended the epoch seconds the clock stopped counting
function M.ended(card: core.Card, running: State, now: number): number
    local contents = fs.read(M.beat_path(card.id))
    local beat = contents and tonumber(contents:match("^%d+"))
    if beat and beat < running.start then
        beat = nil
    end
    if claims.read(card.id) then
        local last = beat or running.start
        return now - last <= claims.TTL_SECONDS and now or last
    end
    if beat then
        return math.min(beat, now)
    end
    local _, minutes = claims.cap(card.size or "")
    return math.min(now, running.start + minutes * SECONDS_PER_MINUTE)
end

---Stop a card's clock and log its stretch on the card.
---@param backend the board
---@param card the card
---@param note the note stored with the entry
---@param at the epoch seconds to count to, now when nil
---@return result the refusal, or the line naming the logged minutes
function M.stop(backend: core.Backend, card: core.Card, note: string?, at: number?): Result
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    local running = M.read(card.id)
    if not running then
        return refuse(guards.failure("Card " .. prefix .. " has no running clock."))
    end
    local minutes = M.minutes((at or M.now()) - running.start)
    local claimed = M.stopping_path(card.id)
    local ok, message = fs.move(M.path(card.id), claimed)
    if not ok then
        return refuse(
            guards.failure("Card " .. prefix .. " has a clock another stop already claimed.")
        )
    end
    if minutes == 0 then
        ok = true
    else
        ok, message = backend:log_time(card.id, minutes, running.role, note)
    end
    if not ok then
        local refusal: string = message or ""
        local restored, why, reason = fs.move(claimed, M.path(card.id))
        if not restored then
            local cause = if reason == fs.Reason.EXISTS
                then "Another clock was started for the card meanwhile."
                else why or ""
            return refuse(guards.failure(refusal .. " The clock could not be put back: " .. cause))
        end
        return refuse(guards.failure(refusal), minutes > 0)
    end
    fs.remove(claimed)
    fs.remove(M.beat_path(card.id))
    if minutes == 0 then
        return { output = `logged nothing as {running.role} on {prefix}, under a minute` }
    end
    return { output = `logged {text.count(minutes, "minute")} as {running.role} on {prefix}` }
end

---Stop every clock whose claim lapsed or whose cap passed, and name the ones still running.
---@param backend the board
---@param cards the board's cards
---@param now the epoch seconds to count to
---@return the clocks still counting
---@return warnings why a clock could not be stopped
function M.sweep(
    backend: core.Backend,
    cards: { core.Card },
    now: number
): ({ Running }, { string })
    local running: { Running } = {}
    local warnings: { string } = {}
    if backend.timed == false then
        return running, warnings
    end
    local by_id: { [string]: core.Card } = {}
    for _, card in ipairs(cards) do
        by_id[card.id] = card
    end
    for _, entry in ipairs(fs.list(claims.dir()) or {}) do
        local id = entry:match("^(.+)" .. SUFFIX:gsub("%.", "%%.") .. "$")
        local card = if id then by_id[id] else nil
        local clock = if id and card then M.read(id) else nil
        if id and card and clock then
            local ended = M.ended(card, clock, now)
            if ended < now then
                local stopped = M.stop(backend, card, nil, ended)
                if stopped.code then
                    warnings[#warnings + 1] = "Could not stop the clock on "
                        .. id:sub(1, core.MIN_PREFIX)
                        .. ". "
                        .. (stopped.message or "")
                end
            else
                running[#running + 1] = {
                    id = id,
                    role = clock.role,
                    minutes = math.floor((now - clock.start) / SECONDS_PER_MINUTE),
                    name = card.name or "",
                }
            end
        end
    end
    return running, warnings
end

---Name the role a card's holder works in while it sits in a column.
---
---Icebox is the scoper's, Backlog the planner's, In Progress the implementer's, Review the
---reviewer's and Blocked the lead's. Ready and Verify take the role from the claimant's name,
---`repo/role/card`, and any other column counts no time.
---@param stages the board's stages
---@param column the column the card sits in
---@param claimant the name the claim is held under
---@return role the role, nil when the column counts no time
function M.column_role(stages: core.Stages, column: string, claimant: string): string?
    local columns = {
        icebox = stages.icebox,
        backlog = stages.backlog,
        progress = stages.progress,
        review = stages.review,
        blocked = stages.blocked,
    }
    for _, pair in ipairs(COLUMN_ROLES) do
        if columns[pair.stage] == column then
            return pair.role
        end
    end
    if column == stages.ready or column == stages.verify then
        return claimant:match("^[^/]+/([^/]+)")
    end
    return nil
end

---Move a card's clock to a column: log the running stretch and start the column's role.
---
---A stop the board refuses drops the clock with a warning and a status note on the card naming
---the lost minutes, so a card never keeps a stale clock.
---@param backend the board
---@param card the card
---@param column the column the card is in now, nil to only stop
---@param claimant the name the claim is held under
---@return why the clock could not follow, nil when it did
---@return detail the clock's own message for the reason
---@return lost the minutes the board refused to log, nil when none
function M.follow(
    backend: core.Backend,
    card: core.Card,
    column: string?,
    claimant: string
): (Reason?, string?, number?)
    if backend.timed == false then
        return nil, nil, nil
    end
    local role = column and M.column_role(assert(backend.stages), column, claimant)
    local running = M.read(card.id)
    if running and running.role == role then
        return nil, nil, nil
    end
    local reason: Reason?
    local detail: string?
    local refused_minutes: number?
    if running then
        local stopped = M.stop(backend, card)
        if stopped.code then
            local lost = M.minutes(M.now() - running.start)
            fs.remove(M.path(card.id))
            reason, detail = M.Reason.DROPPED, stopped.message
            if stopped.refused and lost > 0 then
                refused_minutes = lost
                local refusal = (stopped.message or ""):gsub("%.$", "")
                backend:note(
                    card.id,
                    `The {running.role} clock dropped {text.count(lost, "minute")}. The board refused the log: {refusal}.`,
                    nil,
                    { kind = core.NoteKind.STATUS }
                )
            end
        end
    end
    if role and not core.labelled(card, core.NEEDS_HUMAN) then
        local started = M.start(card, role)
        if started.code and not reason then
            reason, detail = M.Reason.NOT_STARTED, started.message
        end
    end
    return reason, detail, refused_minutes
end

---Run `time start` or `time stop` from its parsed words and flags.
---@param backend the board
---@param positional the words, the clock word then the card
---@param as_flag the `--as` value
---@param note the `--note` value
---@param find the card lookup
---@return result the outcome of the command
function M.run(
    backend: core.Backend,
    positional: { string },
    as_flag: string?,
    note: string?,
    find: (word: string) -> (core.Card?, Result?)
): Result
    local word = positional[1]
    local role = M.role(as_flag)
    if #positional ~= 2 then
        return refuse(guards.usage("Needs a card after " .. word .. "."))
    elseif word == START and not role then
        return refuse(
            guards.usage("The " .. guards.AS_FLAG .. " flag needs the role the clock counts for.")
        )
    elseif word == STOP and as_flag then
        return refuse(
            guards.usage("A stop takes no " .. guards.AS_FLAG .. " flag. The clock keeps its role.")
        )
    end
    local card, missing = find(positional[2])
    if not card then
        return assert(missing)
    end
    if word == START and role then
        return M.start(card, role)
    end
    return M.stop(backend, card, note)
end

return M
