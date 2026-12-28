--!strict
local core = require("@dev/board/core")
local box = require("@dev/cmd/box")
local os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local pomb = require("@dev/board/pomb")
local store = require("@dev/board/store")
local turn = require("@dev/board/turn")
local command = require("@dev/command")
local clock = require("@dev/board/clock")
local shape = require("@dev/shape")

local index_of = require("@dev/text").index_of
local HUMAN_ACTOR = "human"

local function usage(message: string): clock.Result
    local result = guards.usage(message)
    return { message = result.message, code = result.code }
end

local function failure(message: string?): clock.Result
    if message == nil then
        return { code = guards.FAILURE }
    end
    local result = guards.failure(message)
    return { message = result.message, code = result.code }
end

---The wait command and the owner reads the other board commands share.
local M = { SETTLE_SECONDS = 60 }

local WaitFor = {
    READY = "ready",
    HUMAN = "human",
    LEAD = "lead",
    PLANNER = "planner",
    REVIEW = "review",
    VERIFY = "verify",
    RELEASE = "release",
}
local WAIT_STAGES: { [string]: boolean } = {
    [WaitFor.READY] = true,
    [WaitFor.REVIEW] = true,
    [WaitFor.VERIFY] = true,
    [WaitFor.RELEASE] = true,
}
local EventKind = {
    ADDED = "task_added",
    MOVED = "task_moved",
    UPDATED = "task_updated",
    COMMENTED = "comment_added",
}
---Event kinds a wait watches when it names no stage
local WAIT_KINDS: { string } =
    { EventKind.ADDED, EventKind.MOVED, EventKind.UPDATED, EventKind.COMMENTED }
---Event kinds each wait stage watches
local WAIT_FOR_KINDS: { [string]: { string } } = {
    [WaitFor.READY] = { EventKind.ADDED, EventKind.MOVED },
    [WaitFor.HUMAN] = { EventKind.MOVED, EventKind.COMMENTED },
    [WaitFor.LEAD] = {
        EventKind.ADDED,
        EventKind.MOVED,
        EventKind.UPDATED,
        EventKind.COMMENTED,
    },
}
WAIT_FOR_KINDS[WaitFor.PLANNER] = WAIT_FOR_KINDS[WaitFor.LEAD]
for stage in pairs(WAIT_STAGES) do
    WAIT_FOR_KINDS[stage] = WAIT_FOR_KINDS[WaitFor.READY]
end
local WAIT_RETRY_SECONDS = 30
local WAIT_LIMITED_MAX_SECONDS = 300
local WAIT_JITTER = 0.25
local WAIT_RETRIES = 10
local GONE_CARD = "pomb answered 404"
local WAIT_TRIMMED = "Events were trimmed. Check the board."
local WAIT_LIMITED_NOTICE = "Pomb holds too many open waits for this token. Waiting for one to end."

---Read the newest comment of a card.
---
---A card in Done has none, and neither does a card whose comments answer 404.
---@param backend the board
---@param card the card
---@return read whether the comments could be read
---@return newest the newest comment, nil when there is none
---@return why the reason the comments could not be read
local function newest_comment(
    backend: core.Backend,
    card: core.Card
): (boolean, core.Comment?, string?)
    if card.done then
        return true, nil, nil
    end
    local list, message = backend:comments(card.id)
    if not list then
        if message and message:lower():find(GONE_CARD, 1, true) then
            return true, nil, nil
        end
        return false, nil, `Could not read the comments of {card.id} {card.name}.`
    end
    return true, list[#list], nil
end

---Check whether the newest comment on a card is the owner's.
---
---A card in Done never counts, and neither does a card whose comments answer 404. Without
---`since`, a comment of any age counts.
---@param backend the board
---@param card the card
---@param since the time in seconds since the epoch, only a comment newer than it counts
---@return answered whether the newest comment is the owner's, nil when they could not be read
---@return why the reason the comments could not be read
function M.commented(backend: core.Backend, card: core.Card, since: number?): (boolean?, string?)
    local read, newest, why = newest_comment(backend, card)
    if not read then
        return nil, why
    end
    if newest == nil or newest.actor ~= HUMAN_ACTOR then
        return false, nil
    end
    if since == nil then
        return true, nil
    end
    local at = box.parse_time(newest.at)
    return at ~= nil and at > since, nil
end

---Check whether `next` would skip an unclaimed card: a run card, an epic with an open child, or a
---card an open card blocks.
---@param backend the board
---@param card the card
---@return skipped whether the card is skipped, nil when the board could not be read
---@return why the reason the board could not be read
function M.skipped_by_next(backend: core.Backend, card: core.Card): (boolean?, string?)
    if core.labelled(card, core.RUN) or core.open_children(card.epic) > 0 then
        return true, nil
    end
    return backend:blocked(card.id)
end

---Name the file that holds a board's wait cursor.
---@param name the board's name
---@return the cursor file's path stem
function M.cursor_path(name: string): string
    return store.dir() .. "/" .. name:gsub("[^%w._-]", "_")
end

local function read_cursor(path: string): string?
    local text: string? = if fs.exists(path) then fs.read(path) else nil
    if text then
        text = text:gsub("%s+", "")
    end
    return if text ~= nil and text ~= "" then text else nil
end

local function lead_cards(
    backend: core.Backend,
    stages: core.Stages,
    label: string
): ({ [string]: boolean }?, { [string]: boolean }?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, nil, message
    end
    local waiting: { [string]: boolean } = {}
    local held: { [string]: boolean } = {}
    for _, card in ipairs(cards) do
        if
            card.column == stages.blocked
            and not card.claimant
            and index_of(card.labels, label)
            and not index_of(card.labels, core.NEEDS_HUMAN)
        then
            local skipped, why = M.skipped_by_next(backend, card)
            if skipped == nil then
                return nil, nil, why
            end
            if skipped then
                held[card.id] = true
            else
                waiting[card.id] = true
            end
        end
    end
    return waiting, held, nil
end

---Check whether one reply moved a card into the done column.
---@param events the events of one reply
---@param stages the column names
---@return reached true when a card moved to the done column
local function reached_done(events: { core.Event }, stages: core.Stages): boolean
    for _, event in ipairs(events) do
        if event.kind == EventKind.MOVED and event.column == stages:done_column() then
            return true
        end
    end
    return false
end

type ReleasedLinesOpts = {
    ---the ids waiting now
    leads: { [string]: boolean },
    ---the ids still skipped now
    skipped: { [string]: boolean },
    ---whether this reply moved a card into the done column
    done: boolean,
    ---the column names
    stages: core.Stages,
    ---the needs label the wait watches
    label: string,
}

---Name the held cards that a done move has freed, once each.
---
---A freed card is named once and then forgotten.
---@param held the ids skipped so far, changed in place
---@param opts what the latest reply showed
---@return one line per freed card
local function released_lines(held: { [string]: boolean }, opts: ReleasedLinesOpts): { string }
    local leads, skipped, done = opts.leads, opts.skipped, opts.done
    local ids: { string } = {}
    for id in pairs(skipped) do
        held[id] = true
    end
    for id in pairs(held) do
        if done and leads[id] then
            ids[#ids + 1] = id
            held[id] = nil
        elseif not skipped[id] and not leads[id] then
            held[id] = nil
        end
    end
    table.sort(ids)
    local lines: { string } = {}
    for _, id in ipairs(ids) do
        lines[#lines + 1] = id:sub(1, core.MIN_PREFIX)
            .. " is labelled "
            .. opts.label
            .. " in "
            .. opts.stages.blocked
    end
    return lines
end

---Check whether the newest comment on a card is an open question to a role, newer than `since`.
---@param backend the board
---@param card the card
---@param role the lowercase addressee the question must name
---@param since the time in seconds since the epoch the comment must be newer than
---@return asked whether the question is open and to the role, nil when it could not be read
---@return why the reason the comments could not be read
local function asked_of(
    backend: core.Backend,
    card: core.Card,
    role: string,
    since: number
): (boolean?, string?)
    local read, newest, why = newest_comment(backend, card)
    if not read then
        return nil, why
    end
    local question = if newest then newest.question else nil
    if not question or question.answer or not question.addressee then
        return false, nil
    end
    if question.addressee:lower() ~= role then
        return false, nil
    end
    local at = box.parse_time(assert(newest).at)
    return at ~= nil and at > since, nil
end

---Find the cards the owner commented on, or that a comment asked a role a question, since the wait
---began.
---@param backend the board
---@param events the events of one reply
---@param since the time in seconds since the epoch a comment must be newer than
---@param skip the ids of the cards already reported, which are not read again
---@param role the role whose open questions count, nil to count the owner's comments
---@return spoke the ids of the cards, nil when the board could not be read
---@return why the reason the board could not be read
local function comments(
    backend: core.Backend,
    events: { core.Event },
    since: number,
    skip: { [string]: boolean },
    role: string?
): ({ [string]: boolean }?, string?)
    local spoke: { [string]: boolean } = {}
    local cards: { [string]: core.Card }?
    for _, event in ipairs(events) do
        if
            event.kind == EventKind.COMMENTED
            and type(event.task_id) == "string"
            and not skip[event.task_id]
        then
            if not cards then
                local list, message = backend:cards({ summary = true })
                if not list then
                    return nil, message
                end
                local by_id: { [string]: core.Card } = {}
                for _, card in ipairs(list) do
                    by_id[card.id] = card
                end
                cards = by_id
            end
            local card = assert(cards)[event.task_id]
            if card then
                local found, why
                if role then
                    found, why = asked_of(backend, card, role, since)
                else
                    found, why = M.commented(backend, card, since)
                end
                if found == nil then
                    return nil, why
                end
                spoke[card.id] = found or nil
            end
        end
    end
    return spoke, nil
end

---Collect the cards that sat in Blocked or Icebox and have left them or the board.
---
---Remove each departed card from `sat`, so it is reported once.
---@param backend the board
---@param sat the column of each card that sat in Blocked or Icebox
---@return lines one line per card that left, nil when the board could not be read
---@return why the reason the board could not be read
local function departed(backend: core.Backend, sat: { [string]: string }): ({ string }?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local now: { [string]: string } = {}
    for _, card in ipairs(cards) do
        now[card.id] = card.column
    end
    local lines: { string } = {}
    for id, from in pairs(sat) do
        if now[id] ~= from then
            sat[id] = nil
            lines[#lines + 1] = "moved " .. id:sub(1, core.MIN_PREFIX) .. " out of " .. from
        end
    end
    table.sort(lines)
    return lines, nil
end

---Collect the cards that sit in Blocked or Icebox.
---@param backend the board
---@param stages the column names
---@return sat the column of each card in Blocked or Icebox
---@return why the reason the board could not be read
local function sitting(backend: core.Backend, stages: core.Stages): ({ [string]: string }?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local sat: { [string]: string } = {}
    for _, card in ipairs(cards) do
        local held = card.column == stages.blocked or card.column == stages.icebox
        if held and not core.is_turn_card(card) then
            sat[card.id] = card.column
        end
    end
    return sat, nil
end

---Collect the unclaimed cards of a column.
---@param backend the board
---@param column the column's name
---@return waiting the ids of the unclaimed cards, nil when the board could not be read
---@return why the reason the board could not be read
local function stage_cards(backend: core.Backend, column: string): ({ [string]: boolean }?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local waiting: { [string]: boolean } = {}
    for _, card in ipairs(cards) do
        if card.column == column and not card.claimant then
            waiting[card.id] = true
        end
    end
    return waiting, nil
end

local function stage_column(stages: core.Stages, only: string): string
    return assert(stages:column(only), "a wait stage names no column")
end

type LineOpts = {
    ---the `--for` word, nil when the wait names none
    only: string?,
    ---the column names
    stages: core.Stages,
    ---the label a lead or planner wait matches, set in those waits
    needs_label: string?,
    ---the ids waiting for a lead or a planner, set in those waits
    leads: { [string]: boolean }?,
    ---the ids of the cards the owner commented on, set in the human wait, or the ids of the cards
    ---with an open question to the role, set in a lead or planner wait
    spoke: { [string]: boolean }?,
    ---the ids of the unclaimed cards of the stage, set in a stage wait
    stage: { [string]: boolean }?,
    ---when the wait began, in seconds since the epoch
    started: number,
}

local function wait_line(event: core.Event, opts: LineOpts): string?
    local only, stages, leads = opts.only, opts.stages, opts.leads
    local spoke = opts.spoke
    local id = event.task_id:sub(1, core.MIN_PREFIX)
    local added = event.kind == EventKind.ADDED
    if only == WaitFor.LEAD or only == WaitFor.PLANNER then
        local waiting = assert(leads, "a lead wait holds its cards")
        if event.kind ~= EventKind.COMMENTED and waiting[event.task_id] then
            waiting[event.task_id] = nil
            local label = assert(opts.needs_label, "a lead wait names its label")
            return id .. " is labelled " .. label .. " in " .. stages.blocked
        end
        local asked = assert(spoke, "a lead wait holds its askers")
        if event.kind == EventKind.COMMENTED and asked[event.task_id] then
            asked[event.task_id] = nil
            return `{id} has a question for {only :: string}`
        end
    elseif only == WaitFor.HUMAN then
        if
            event.kind == EventKind.MOVED
            and event.from_column == stages.blocked
            and event.actor == HUMAN_ACTOR
            and event.at
            and event.at >= opts.started
        then
            return "moved " .. id .. " out of " .. stages.blocked
        end
        local heard = assert(spoke, "a human wait holds its commenters")
        if event.kind == EventKind.COMMENTED and heard[event.task_id] then
            heard[event.task_id] = nil
            return "the owner commented on " .. id
        end
    elseif only and WAIT_STAGES[only] then
        local column = stage_column(stages, only)
        if
            event.column == column
            and (added or event.kind == EventKind.MOVED)
            and assert(opts.stage, "a stage wait holds its cards")[event.task_id]
        then
            return (if added then "added " else "moved ") .. id .. " to " .. column
        end
    elseif added then
        return "added " .. id .. " to " .. tostring(event.column)
    elseif event.kind == EventKind.MOVED then
        return "moved " .. id .. " to " .. tostring(event.column or "another board")
    elseif event.kind == EventKind.UPDATED then
        return "updated " .. id
    elseif event.kind == EventKind.COMMENTED then
        return "commented on " .. id
    end
    return nil
end

type Random = () -> number

---Work out the pause before a retry, doubled per step up to the cap and cut by a random fraction.
---@param step how many retries came before this one
---@param random a number in [0, 1) that spreads the pause
---@return the seconds to pause
local function backoff_pause(step: number, random: Random): number
    local pause = math.min(WAIT_RETRY_SECONDS * 2 ^ step, WAIT_LIMITED_MAX_SECONDS)
    return pause * (1 - WAIT_JITTER * random())
end

export type WaitOpts = {
    ---the path the cursor files start with, one per `--for` mode
    stem: string,
    ---sleeps between retries, `dev.os.nap` when nil
    nap: ((seconds: number) -> ())?,
    ---spreads the pause, entropy from the system when nil
    random: Random?,
    ---prints the one line about too many open waits, standard error when nil
    notice: ((line: string) -> ())?,
    ---the clock in seconds since the epoch, `store.now` when nil
    now: (() -> number)?,
}

type CardState = {
    ---the card's column
    column: string,
    ---how many `dev-review:` comments the card holds
    reviews: number,
    ---how many outcomes are ticked
    ticked: number,
}

---Read the state of one card that `wait_card` compares between polls.
---@param backend the board
---@param id the card's full id
---@return the card's state, nil when the board could not be read
---@return why the reason the board could not be read
local function card_state(backend: core.Backend, id: string): (CardState?, string?)
    local card, message = backend:card(id)
    if not card then
        return nil, message
    end
    local list: { core.Comment }?
    list, message = backend:comments(id)
    if not list then
        return nil, message
    end
    local reviews, ticked = 0, 0
    for _, comment in ipairs(list) do
        if comment.body:find(core.REVIEW_PREFIX, 1, true) == 1 then
            reviews = reviews + 1
        end
    end
    for _, outcome in ipairs(card.outcomes or {}) do
        if outcome.done then
            ticked = ticked + 1
        end
    end
    return { column = tostring(card.column), reviews = reviews, ticked = ticked }, nil
end

---Name the readings of one card state as one line, the same line when nothing changed.
---@param state the state to name
---@return the column, the review count and the ticked count
local function card_line(state: CardState): string
    return string.format("%s|%d|%d", state.column, state.reviews, state.ticked)
end

---Describe what changed between two states of a card.
---@param id the card's full id
---@param was the first reading
---@param now the latest reading
---@return one line naming each change
local function card_change(id: string, was: CardState, now: CardState): string
    local parts: { string } = {}
    if now.column ~= was.column then
        parts[#parts + 1] = "moved to " .. now.column
    end
    if now.reviews ~= was.reviews then
        parts[#parts + 1] = string.format("reviews %d to %d", was.reviews, now.reviews)
    end
    if now.ticked ~= was.ticked then
        parts[#parts + 1] = string.format("ticked outcomes %d to %d", was.ticked, now.ticked)
    end
    return id:sub(1, core.MIN_PREFIX) .. " " .. table.concat(parts, ", ")
end

---Hold until one card changes its column, its review count or its ticked outcome count.
---
---The card is polled, paced by the turn poller so the sleep grows while nothing changes. A Pomb
---that cannot be read is retried like `wait` and fails once ten tries in a row run out.
---@param backend the Pomb board
---@param word the card's id or a prefix of it
---@param opts the sleep and the jitter
---@return the line naming the change, or a message and the exit code
function M.wait_card(backend: core.Backend, word: string, opts: WaitOpts): clock.Result
    local nap = opts.nap or os.nap
    local random = opts.random or turn.entropy

    -- turn is nonstrict, so the analyzer cannot match the poller's metatable to its Poll type
    local poll = turn.poller({ random = random }) :: turn.Poll
    local id: string?
    local first: CardState?
    local failures = 0
    while true do
        local state: CardState?
        local message: string?
        if not id then
            local cards: { core.Card }?
            cards, message = backend:cards({ summary = true })
            if cards then
                local found, why = core.resolve(cards, word)
                if not found then
                    return failure(why)
                end
                id = found.id
            end
        end
        if id then
            state, message = card_state(backend, id)
        end
        if state then
            failures = 0
            first = first or state
            local line = card_line(state)
            if line ~= card_line(first) then
                return { output = card_change(assert(id), first, state) }
            end
            nap(poll:pace(line))
        elseif pomb.unreachable(backend:failure(message), true) then
            failures = failures + 1
            if failures >= WAIT_RETRIES then
                return failure(message)
            end
            nap(backoff_pause(failures - 1, random))
        else
            return failure(message)
        end
    end
end

---Hold until the board changes in a way the caller asked for.
---
---The cursor is saved after every reply, and `--for human` saves it when it
---prints its held lines, so a restart misses nothing. A Pomb
---that cannot be asked is retried and fails once ten tries in a row run out. A
---refusal for too many open waits on the token is never a failure: the wait
---is reported once and retried with a pause that doubles from 30 seconds to
---5 minutes, spread by a random fraction so sessions do not retry together.
---A cursor Pomb no longer holds is replaced and reported as a notice, not an
---error. With `--card CARD` it waits on that one card and keeps no cursor.
---@param backend the Pomb board
---@param flags the flags the spec parsed
---@param opts where the cursor lives and how to sleep
---@return the lines for the matching events, or a message and the exit code
function M.wait(backend: core.Backend, flags: command.Opts, opts: WaitOpts): clock.Result
    local card = shape.text(flags.card)
    local only = shape.text(flags["for"])
    if card then
        if only then
            return usage("Takes --card or --for, not both.")
        end
        return M.wait_card(backend, card, opts)
    end
    if only and not WAIT_FOR_KINDS[only] then
        return usage(
            "Unknown --for "
                .. only
                .. ". The choices are ready, review, verify, release, human, lead and planner."
        )
    end
    local stages = backend.stages or core.stages()
    local legacy: clock.Result? = guards.stage_refusal(backend)
    if legacy then
        return legacy
    end
    local nap = opts.nap or os.nap
    local random = opts.random or turn.entropy
    local notice = opts.notice or command.note
    local limited = 0
    local told = false
    local time = opts.now or store.now
    local started = time()
    local needs_label: string? = if only then core.BLOCKED_LABELS[only] else nil
    local held: { string } = {}
    local touched: { [string]: boolean } = {}
    local last: number?
    local watched: { [string]: boolean } = {}
    local sat: { [string]: string }?
    if only == WaitFor.HUMAN then
        local why: string?
        sat, why = sitting(backend, stages)
        if not sat then
            return failure(why)
        end
    end
    local path = opts.stem .. "." .. (only or "all") .. ".cursor"
    local cursor = read_cursor(path)
    local function flush(result: clock.Result): clock.Result
        if #held == 0 then
            return result
        end
        if only == WaitFor.HUMAN then
            local saved, why, reason, detail =
                store.write(path, assert(cursor) .. "\n", { private = true })
            if not saved and not result.message then
                result = failure(core.file_refusal(reason, why, detail))
            end
        end
        local lines = table.concat(held, "\n")
        if result.message then
            return { message = lines .. "\n" .. result.message, code = result.code }
        end
        if result.output then
            lines = lines .. "\n" .. result.output
        end
        return { output = lines }
    end
    local failures = 0
    while true do
        local reply, message, oldest, refused = backend:wait(
            cursor,
            (only and WAIT_FOR_KINDS[only]) or WAIT_KINDS,
            last and math.max(1, M.SETTLE_SECONDS - (time() - last))
        )
        local leads: { [string]: boolean }?
        local skipped: { [string]: boolean }?
        if reply and needs_label and #reply.events > 0 then
            local found, second, why = lead_cards(backend, stages, needs_label)
            if found then
                leads, skipped = found, second
            else
                if not pomb.unreachable(backend:failure(why), true) then
                    return failure(why)
                end
                reply, message = nil, why
            end
        end
        local spoke: { [string]: boolean }?
        local unread = false
        if reply and (only == WaitFor.HUMAN or only == WaitFor.LEAD or only == WaitFor.PLANNER) then
            local why: string?
            spoke, why = comments(
                backend,
                reply.events,
                started,
                touched,
                if only == WaitFor.HUMAN then nil else only
            )
            if not spoke then
                reply, message, unread = nil, why, true
            end
        end
        if reply then
            failures = 0
            limited = 0
            if type(reply.cursor) ~= "string" then
                return flush(failure("Pomb answered without a cursor."))
            end
            local stage: { [string]: boolean }?
            if only and WAIT_STAGES[only] and #reply.events > 0 then
                local why: string?
                stage, why = stage_cards(backend, stage_column(stages, only))
                if not stage then
                    return failure(why)
                end
            end
            if only ~= WaitFor.HUMAN then
                local saved, why, reason, detail =
                    store.write(path, reply.cursor .. "\n", { private = true })
                if not saved then
                    return flush(failure(core.file_refusal(reason, why, detail)))
                end
            end
            cursor = reply.cursor
            local lines: { string } = {}
            local matched = false
            for _, event in ipairs(reply.events) do
                local line = if type(event.task_id) == "string"
                    then wait_line(event, {
                        only = only,
                        stages = stages,
                        needs_label = needs_label,
                        leads = leads,
                        spoke = spoke,
                        stage = stage,
                        started = started,
                    })
                    else nil
                if line then
                    matched = true
                    if only ~= WaitFor.HUMAN then
                        lines[#lines + 1] = line
                    elseif not touched[event.task_id] then
                        touched[event.task_id] = true
                        held[#held + 1] = line
                    end
                end
            end
            if leads and skipped and needs_label then
                local freed = released_lines(watched, {
                    leads = leads,
                    skipped = skipped,
                    done = reached_done(reply.events, stages),
                    stages = stages,
                    label = needs_label,
                })
                for _, line in ipairs(freed) do
                    lines[#lines + 1] = line
                end
            end
            if #lines > 0 then
                return { output = table.concat(lines, "\n") }
            end
            if matched then
                last = time()
            end
            if #held > 0 and not matched then
                if #reply.events == 0 or time() - assert(last) >= M.SETTLE_SECONDS then
                    return flush({})
                end
            end
        elseif oldest then
            if only ~= WaitFor.HUMAN or #held == 0 then
                local saved, why, reason, detail =
                    store.write(path, oldest .. "\n", { private = true })
                if not saved then
                    return flush(failure(core.file_refusal(reason, why, detail)))
                end
            end
            if only and WAIT_STAGES[only] then
                cursor = oldest
            elseif only ~= WaitFor.HUMAN then
                return flush({ output = WAIT_TRIMMED })
            else
                local gone, reason = departed(backend, assert(sat))
                if not gone then
                    return flush(failure(reason))
                end
                for _, line in ipairs(gone) do
                    held[#held + 1] = line
                end
                cursor = oldest
                if #held > 0 then
                    return flush({ output = WAIT_TRIMMED })
                end
            end
        elseif refused then
            failures = 0
            if not told then
                told = true
                notice(WAIT_LIMITED_NOTICE)
            end
            nap(backoff_pause(limited, random))
            limited = limited + 1
        elseif unread or pomb.unreachable(backend:failure(message), true) then
            failures = failures + 1
            if failures >= WAIT_RETRIES then
                return flush(failure(message))
            end
            nap(backoff_pause(failures - 1, random))
        else
            return flush(failure(message))
        end
    end
end

return M
