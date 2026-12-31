--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local store = require("@dev/board/store")

local ENTROPY_BYTES = 4

---The landing turn, the claim on a card named `landing turn`.
local M = {}

M.NAME = core.TURN_NAME

M.LEASE_SECONDS = 900

M.RECHECK_LEASE_SECONDS = 3000

M.POLL_SECONDS = 5

M.POLL_MAX_SECONDS = 30

M.POLL_BACKOFF = 1.5

M.POLL_JITTER = 0.2

M.ASK_GRACE_SECONDS = 10

M.HOLD_SECONDS = 1800

M.MAX_HOLD_SECONDS = 3600

M.MAX_NOTES = core.TURN_MAX_NOTES

local RECORD_PREFIX = core.TURN_PREFIX .. " "
local HOLDER_PATTERN =
    "^dev%-turn: holder=(%S+) card=(%S+) taken=(%S+) fence=(%d+) lease=(%d+) hold=([01])$"
local LEFT_PATTERN = "^dev%-turn: left holder=(%S+) card=(%S+)$"

export type Turn = {
    ---the full id of the turn card
    card: string,
    ---the fence of the claim
    fence: number,
    ---the name that holds the turn
    holder: string,
    ---the seconds each renewal lasts
    lease: number,
    ---whether the holder asked to keep the turn across a check
    hold: boolean,
    ---the short id of the card the turn is for
    for_card: string,
    ---when the turn was first taken, an RFC 3339 stamp
    taken: string,
}

---A source of numbers in [0, 1).
export type Random = () -> number

export type PollerOpts = {
    ---`M.entropy` when nil
    random: Random?,
}

type PollFields = {
    ---the sleep before jitter, in seconds
    __delay: number,
    ---the jitter source of this waiter
    __random: Random,
    ---the line last seen by a poll, nil before the first
    __key: string?,
    ---whether a poll has been paced yet, false until the first
    __started: boolean,
}

export type Holder = {
    ---who holds the turn
    name: string,
    ---when the holder took it, an RFC 3339 stamp
    since: string?,
    ---the short id of the card it holds the turn for, nil when its note is missing
    card: string?,
    ---whether it keeps the turn across a recheck, false when its note is missing
    hold: boolean,
}

export type Record = {
    ---who took the turn
    name: string,
    ---the short id of the card it was taken for
    card: string,
    ---when it was taken, an RFC 3339 stamp
    taken: string,
    ---the fence of the claim
    fence: number,
    ---the seconds each renewal lasts
    lease: number,
    ---whether it is a hold
    hold: boolean,
}

---Parse a holder record from the body of a note.
---@param body the text of a note
---@return the fields, nil when the body is no holder record
local function record(body: string): Record?
    local name, card, taken, fence, lease, hold = body:match(HOLDER_PATTERN)
    if not name then
        return nil
    end
    return {
        name = name,
        card = card,
        taken = taken,
        fence = assert(tonumber(fence)),
        lease = assert(tonumber(lease)),
        hold = hold == "1",
    }
end

---Turn the backend's `reason` into a sentence that follows another sentence.
---@param reason the backend's message
---@return sentence a space and the reason as a capitalized sentence, empty when none
local function sentence_after(reason: string?): string
    if not reason or reason == "" then
        return ""
    end
    local lead = reason:match("^%w+") or ""
    local is_id = #lead >= 8 and lead:find("^%x+$") ~= nil
    local text = is_id and reason or reason:sub(1, 1):upper() .. reason:sub(2)
    return " " .. (text:find("[.!?]$") and text or text .. ".")
end

local function find(cards: { core.Card }): core.Card?
    local found: core.Card?
    for _, card in ipairs(cards) do
        if card.name == M.NAME and not card.done and (not found or card.id < found.id) then
            found = card
        end
    end
    return found
end

---The id of the turn card each backend read last.
local remembered: { [core.Backend]: string } = setmetatable({}, { __mode = "k" })

type LookupOpts = {
    ---true to list the board even when a turn card is remembered
    relist: boolean?,
}

local function lookup(backend: core.Backend, opts: LookupOpts?): (core.Card?, string?)
    local id = remembered[backend]
    if id and not (opts and opts.relist) then
        local card = backend:card(id)
        if card and card.name == M.NAME and not card.done then
            return card, nil
        end
    end
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local found = find(cards)
    remembered[backend] = found and found.id or nil
    return found, nil
end

local function turn_card(backend: core.Backend): (core.Card?, string?)
    local card, message = lookup(backend)
    if card then
        return card, nil
    end
    if message then
        return nil, "The landing turn card could not be read." .. sentence_after(message)
    end
    local added: core.Card?
    added, message = backend:add(M.NAME, assert(backend.stages).icebox, {
        once = true,
        description = core.TURN_DESCRIPTION,
    })
    if not added then
        return nil, "The landing turn card could not be added." .. sentence_after(message)
    end
    card, message = lookup(backend)
    if card then
        return card, nil
    end
    return nil, "The landing turn card could not be read." .. sentence_after(message)
end

---Find the newest holder record `name` wrote.
---@param comments the notes of the turn card, oldest first
---@param name the name that took the turn
---@return the record, nil when `name` wrote none
local function newest_note(comments: { core.Comment }, name: string): Record?
    local newest: Record?
    for _, comment in ipairs(comments) do
        local held = record(comment.body)
        if held and held.name == name then
            newest = held
        end
    end
    return newest
end

type OwnClaimOpts = {
    ---the turn card
    holding: core.Card,
    ---the notes of the turn card, oldest first
    comments: { core.Comment },
    ---the name that may hold the claim
    name: string,
    ---the short id of the card the claim was taken for
    card: string,
}

---@param opts the claim options
local function own_claim(opts: OwnClaimOpts): Turn?
    local holding = opts.holding
    if holding.claimant ~= opts.name or type(holding.claim_fence) ~= "number" then
        return nil
    end
    local newest = newest_note(opts.comments, opts.name)
    if not newest or newest.card ~= opts.card then
        return nil
    end
    return {
        card = holding.id,
        fence = holding.claim_fence,
        holder = opts.name,
        lease = newest.lease,
        hold = newest.hold,
        for_card = opts.card,
        taken = newest.taken,
    }
end

---Find the live hold `name` has on the turn card for `card`, whatever its notes say.
---
---The hold counts when its claimant is `name` and the newest holder note of `name` is a hold
---for `card`, so a stale fence or a `left` note does not hide it.
---@param backend the board backend
---@param name the name that holds
---@param card the short id of the card the claim was taken for
---@return the claim under its live fence, nil when `name` has none
---@return message why the board could not be read
function M.claimed(backend: core.Backend, name: string, card: string): (Turn?, string?)
    local holding, message = lookup(backend, { relist = true })
    if not holding then
        return nil,
            message and ("The landing turn card could not be read." .. sentence_after(message))
    end
    local comments: { core.Comment }?
    comments, message = backend:comments(holding.id)
    if not comments then
        return nil,
            "The notes of the landing turn card could not be read." .. sentence_after(message)
    end
    local own = own_claim({ holding = holding, comments = comments, name = name, card = card })
    return own and own.hold and own or nil, nil
end

local function holder_of(backend: core.Backend, card: core.Card?): (Holder?, string?)
    if not card or not card.claimant then
        return nil, nil
    end
    local comments, message = backend:comments(card.id)
    if not comments then
        return nil, message
    end
    local newest = newest_note(comments, card.claimant)
    return {
        name = card.claimant,
        since = newest and newest.taken,
        card = newest and newest.card,
        hold = newest ~= nil and newest.hold,
    },
        nil
end

---Read who holds the turn.
---@param backend the board backend
---@return who holds it, nil when no one does
---@return message why the board could not be read
function M.holder(backend: core.Backend): (Holder?, string?)
    local card, message = lookup(backend, { relist = true })
    if not card then
        return nil, message
    end
    return holder_of(backend, card)
end

---Describe `holder` for a refusal.
---@param holder who holds the turn
---@return text the holder and since when
function M.describe(holder: Holder): string
    local since = holder.since and (" since " .. holder.since) or ""
    if holder.hold and holder.card then
        return string.format(
            "The landing turn is held by %s for card %s%s, which is rechecking.",
            holder.name,
            holder.card,
            since
        )
    end
    return string.format("The landing turn is held by %s%s.", holder.name, since)
end

type Asker = {
    ---the name that waits
    name: string,
    ---the short id of the card that wants to land
    card: string,
    ---when the wait ends, an RFC 3339 stamp
    expires: string,
}

local function queue(comments: { core.Comment }): { Asker }
    local ASK_PATTERN = "^dev%-turn: ask holder=(%S+) card=(%S+) until=(%S+)$"
    local line: { Asker } = {}
    local function drop(name: string, card: string)
        for i = #line, 1, -1 do
            if line[i].name == name and line[i].card == card then
                table.remove(line, i)
            end
        end
    end
    for _, comment in ipairs(comments) do
        local name, card, expires = comment.body:match(ASK_PATTERN)
        if name and card and expires then
            drop(name, card)
            line[#line + 1] = { name = name, card = card, expires = expires }
        end
        local gone: string?, gone_card: string?
        gone, gone_card = comment.body:match(LEFT_PATTERN)
        if not gone then
            local held = record(comment.body)
            if held then
                gone, gone_card = held.name, held.card
            end
        end
        if gone and gone_card then
            drop(gone, gone_card)
        end
    end
    local now = store.stamp()
    local live: { Asker } = {}
    for _, asker in ipairs(line) do
        if asker.expires > now then
            live[#live + 1] = asker
        end
    end
    return live
end

local function note_ask(backend: core.Backend, id: string, asker: Asker): (boolean?, string?)
    return backend:note(
        id,
        string.format(
            "%sask holder=%s card=%s until=%s",
            RECORD_PREFIX,
            asker.name,
            asker.card,
            asker.expires
        ),
        nil,
        { kind = core.NoteKind.STATUS }
    )
end

local function rotate(
    backend: core.Backend,
    card: core.Card,
    comments: { core.Comment }
): (core.Card?, string?)
    local line = queue(comments)
    local current = backend:card(card.id)
    if not current or current.claimant then
        return card, nil
    end
    local done = assert(backend.stages):done_column()
    local moved, message, reason = backend:move(card.id, done)
    if not moved then
        return nil,
            "The full landing turn card could not be retired." .. sentence_after(
                message or core.move_refusal(reason, nil, done)
            )
    end
    local fresh_card: core.Card?
    fresh_card, message = turn_card(backend)
    if not fresh_card then
        return nil, message
    end
    for _, asker in ipairs(line) do
        local ok: boolean?
        ok, message = note_ask(backend, fresh_card.id, asker)
        if not ok then
            return nil, message
        end
    end
    return fresh_card, nil
end

local function open_card(backend: core.Backend): (core.Card?, { core.Comment }?, string?)
    local holding, message = turn_card(backend)
    if not holding then
        return nil, nil, message
    end
    local comments: { core.Comment }?
    comments, message = backend:comments(holding.id)
    if not comments then
        return nil, nil, message
    end
    if holding.claimant or #comments < M.MAX_NOTES then
        return holding, comments, nil
    end
    holding, message = rotate(backend, holding, comments)
    if not holding then
        return nil, nil, message
    end
    comments, message = backend:comments(holding.id)
    if not comments then
        return nil, nil, message
    end
    return holding, comments, nil
end

export type AskOpts = {
    ---the name that waits
    name: string,
    ---the short id of the card that wants to land
    card: string,
    ---how long the wait lasts
    seconds: number,
}

---Join the line for the turn.
---@param backend the board backend
---@param opts the asker and how long it waits
---@return ok true once the ask is on the board
---@return message why it could not be written
function M.ask(backend: core.Backend, opts: AskOpts): (boolean?, string?)
    local holding, _, message = open_card(backend)
    if not holding then
        return nil, message
    end
    local expires = store.stamp(store.now() + opts.seconds + M.ASK_GRACE_SECONDS)
    return note_ask(backend, holding.id, { name = opts.name, card = opts.card, expires = expires })
end

---Leave the line for the turn, which a live hold of the same name and card survives.
---@param backend the board backend
---@param name the name that waited
---@param card the short id of the card that wanted to land
function M.leave(backend: core.Backend, name: string, card: string)
    local holding = turn_card(backend)
    if holding and not M.held(backend, name, card) then
        backend:note(
            holding.id,
            string.format("%sleft holder=%s card=%s", RECORD_PREFIX, name, card),
            nil,
            { kind = core.NoteKind.STATUS }
        )
    end
end

local function note_holder(backend: core.Backend, held: Turn): (boolean?, string?)
    return backend:note(
        held.card,
        string.format(
            "%sholder=%s card=%s taken=%s fence=%d lease=%d hold=%d",
            RECORD_PREFIX,
            held.holder,
            held.for_card,
            held.taken,
            held.fence,
            held.lease,
            held.hold and 1 or 0
        ),
        held.fence,
        { kind = core.NoteKind.STATUS }
    )
end

export type TakeOpts = {
    ---whether to keep the turn across a check, which needs `seconds`
    hold: boolean?,
    ---the lease of a hold, `LEASE_SECONDS` when nil
    seconds: number?,
}

---Ask for the turn once, which only the first card in line gets.
---@param backend the board backend
---@param name the name that asks
---@param card the short id of the card that wants to land
---@param opts a hold and how long its lease lasts
---@return the turn, nil when it is not free
---@return message who holds it, or why the board failed
---@return place a key for `Poll:pace` that changes with the line or the holder, nil when this card takes the turn or the board could not be read
function M.take(
    backend: core.Backend,
    name: string,
    card: string,
    opts: TakeOpts?
): (Turn?, string?, string?)
    local seconds = opts and opts.seconds
    local lease = seconds or M.LEASE_SECONDS
    local hold = opts and opts.hold or false
    local holding, comments, message = open_card(backend)
    if not holding or not comments then
        return nil, message, nil
    end
    local line = queue(comments)
    local place = #line + 1
    for index, asker in ipairs(line) do
        if asker.name == name and asker.card == card then
            place = index
            break
        end
    end
    local first = line[1]
    local own = own_claim({ holding = holding, comments = comments, name = name, card = card })
    if first and not own and not (first.name == name and first.card == card) then
        local holder = holder_of(backend, holding)
        local ahead = "next for " .. first.name .. "."
        return nil,
            holder and (M.describe(holder) .. " It is " .. ahead)
                or ("The landing turn is " .. ahead),
            place .. ":" .. (holder and holder.name or "")
    end
    if own and own.hold then
        if store.stamp(store.now() - M.MAX_HOLD_SECONDS) >= own.taken then
            local released, reason = M.release(backend, own)
            local ending = released and "It is given back and has to be asked for again." or reason
            return nil,
                string.format(
                    "The landing turn has been held since %s, the most it may be kept "
                        .. "(%d seconds). %s",
                    own.taken,
                    M.MAX_HOLD_SECONDS,
                    ending
                ),
                nil
        end
        lease, hold = seconds or own.lease, true
    end
    local fence: number?
    fence, message =
        backend:claim(holding.id, name, { ttl = lease, lease = true, fence = own and own.fence })
    if fence then
        local canonical: core.Card?
        canonical, message = lookup(backend, { relist = true })
        if not canonical then
            backend:release(holding.id, fence)
            return nil, "The landing turn card could not be read." .. sentence_after(message), nil
        end
        if canonical.id ~= holding.id then
            backend:release(holding.id, fence)
            return M.take(backend, name, card, opts)
        end
    end
    if not fence then
        local holder = holder_of(backend, lookup(backend) or holding)
        return nil,
            holder and M.describe(holder)
                or ("The landing turn could not be taken." .. sentence_after(message)),
            place .. ":" .. (holder and holder.name or "")
    end
    local mine: Turn = {
        card = holding.id,
        fence = fence,
        holder = name,
        lease = lease,
        hold = hold,
        for_card = card,
        taken = own and own.hold and own.taken or store.stamp(),
    }
    local noted: boolean?
    noted, message = note_holder(backend, mine)
    if not noted then
        backend:release(holding.id, fence)
        return nil,
            "The landing turn was taken but could not be noted." .. sentence_after(message),
            nil
    end
    return mine, nil, nil
end

local Poll = {}
Poll.__index = Poll

export type Poll = typeof(setmetatable({} :: PollFields, Poll))

---Draw a number in [0, 1) from the system's random bytes.
---@return fraction the number drawn
function M.entropy(): number
    local bytes = assert(os.random_bytes(ENTROPY_BYTES))
    local n = 0
    for i = 1, ENTROPY_BYTES do
        n = n * 256 + bytes:byte(i)
    end
    return n / 4294967296
end

---Start pacing the polls of one waiter.
---@param opts the source of jitter
---@return the state `Poll:pace` advances
function M.poller(opts: PollerOpts?): Poll
    local random = opts and opts.random or M.entropy
    return setmetatable({ __delay = M.POLL_SECONDS, __random = random, __started = false }, Poll)
end

---Say how long to sleep before the next poll.
---
---The delay grows from `POLL_SECONDS` toward `POLL_MAX_SECONDS` while `key` stays the
---same and starts over when it changes, and jitter shortens each sleep by up to `POLL_JITTER`.
---@param key the place `take` returned, nil when the board failed
---@return seconds how long to sleep
function Poll.pace(self: Poll, key: string?): number
    if self.__started and key == self.__key then
        self.__delay = math.min(self.__delay * M.POLL_BACKOFF, M.POLL_MAX_SECONDS)
    else
        self.__delay = M.POLL_SECONDS
    end
    self.__started = true
    self.__key = key
    return self.__delay * (1 - M.POLL_JITTER * self.__random())
end

---Find the turn `name` took with a hold for `card`.
---
---A hold stays on the board until its holder lands, gives it back or loses it,
---so a hold whose claim is gone is reported as lost, and a card that never
---held one gets neither a turn nor a message.
---@param backend the board backend
---@param name the name that holds
---@param card the short id of the card the hold is for
---@return the turn in hand, nil with no live hold
---@return message why a hold that was taken is gone, or why the board failed
---@return lost true when the hold ran out or was taken by another, nil otherwise
function M.held(backend: core.Backend, name: string, card: string): (Turn?, string?, boolean?)
    local holding, message = lookup(backend)
    if not holding and message then
        return nil, "The landing turn card could not be read." .. sentence_after(message), nil
    end
    if not holding then
        return nil, nil, nil
    end
    local comments: { core.Comment }?
    comments, message = backend:comments(holding.id)
    if not comments then
        return nil,
            "The notes of the landing turn card could not be read." .. sentence_after(message),
            nil
    end
    local newest: Record?
    for _, comment in ipairs(comments) do
        local held = record(comment.body)
        if held and held.name == name and held.card == card then
            newest = held
        end
        local left, left_card = comment.body:match(LEFT_PATTERN)
        if left == name and left_card == card then
            newest = nil
        end
    end
    if not newest or not newest.hold then
        return nil, nil, nil
    end
    local seen: string?
    if not holding.claimant then
        seen = "The landing turn card has no live claim."
    elseif holding.claimant ~= name then
        seen = string.format("The landing turn card is claimed by %s.", holding.claimant)
    elseif holding.claim_fence ~= newest.fence then
        seen = string.format(
            "The note holds fence %d, and the claim fence is %s.",
            newest.fence,
            tostring(holding.claim_fence)
        )
    end
    if seen then
        return nil,
            string.format(
                "The landing turn held for %s ran out or was taken by another. %s "
                    .. "Take it again with dev board turn %s.",
                card,
                seen,
                card
            ),
            true
    end
    return {
        card = holding.id,
        fence = newest.fence,
        holder = name,
        lease = newest.lease,
        hold = true,
        for_card = card,
        taken = newest.taken,
    },
        nil,
        nil
end

export type RenewReason = "lost" | "capped" | "not_noted"

---Why a turn was not renewed.
M.RenewReason = { LOST = "lost", CAPPED = "capped", NOT_NOTED = "not_noted" }

export type RenewFailure = {
    ---one of `RenewReason`
    code: RenewReason,
}

---Renew `turn`, which fails once another card has it.
---@param backend the board backend
---@param turn the turn in hand
---@return ok true when the turn was renewed
---@return message why it was not
---@return details the `RenewFailure` of a refusal
function M.renew(backend: core.Backend, turn: Turn): (boolean?, string?, RenewFailure?)
    if turn.hold and store.stamp(store.now() - M.MAX_HOLD_SECONDS) >= turn.taken then
        return nil,
            string.format(
                "The landing turn has been held since %s, the most it may be kept (%d seconds). "
                    .. "It is given back and has to be asked for again.",
                turn.taken,
                M.MAX_HOLD_SECONDS
            ),
            { code = M.RenewReason.CAPPED }
    end
    local fence, message = backend:claim(
        turn.card,
        turn.holder,
        { ttl = turn.lease, fence = turn.fence, lease = true }
    )
    if not fence then
        return nil,
            "The landing turn was lost." .. sentence_after(message),
            { code = M.RenewReason.LOST }
    end
    if fence ~= turn.fence then
        backend:release(turn.card, fence)
        return nil,
            "The landing turn ran out and was lost. Ask for it again.",
            { code = M.RenewReason.LOST }
    end
    return true, nil, nil
end

---Renew `turn` for at least `seconds`, then go back to the lease the holder asked for.
---@param backend the board backend
---@param turn the turn in hand
---@param seconds the lease of this one renewal, never below the turn's own lease
---@return ok true when the turn was renewed
---@return message why it was not
---@return details the `RenewFailure` of a refusal
function M.stretch(
    backend: core.Backend,
    turn: Turn,
    seconds: number
): (boolean?, string?, RenewFailure?)
    local own = turn.lease
    turn.lease = math.max(own, seconds)
    local renewed, message, details = M.renew(backend, turn)
    turn.lease = own
    return renewed, message, details
end

---Renew a hold for `seconds` and record that lease, so a later landing renews to it.
---
---Sets `held.lease` to `seconds` before renewing and keeps it when the renewal fails.
---@param backend the board backend
---@param held the hold in hand
---@param seconds the new lease
---@return ok true when the hold was renewed and its lease noted
---@return message why it was not
---@return details the `RenewFailure` of a refusal, `NOT_NOTED` when only the note failed
function M.extend(
    backend: core.Backend,
    held: Turn,
    seconds: number
): (boolean?, string?, RenewFailure?)
    held.lease = seconds
    local renewed, message, details = M.renew(backend, held)
    if not renewed then
        return nil, message, details
    end
    local noted, note_message = note_holder(backend, held)
    if not noted then
        return nil,
            "The hold was renewed but its lease could not be noted." .. sentence_after(note_message),
            { code = M.RenewReason.NOT_NOTED }
    end
    return true, nil, nil
end

---Give `turn` back, and end a hold on the board too, so a later `held` finds nothing.
---@param backend the board backend
---@param turn the turn in hand
---@return ok true when the claim was released
---@return message why the claim was not released
function M.release(backend: core.Backend, turn: Turn): (boolean?, string?)
    local released, message, reason, detail = backend:release(turn.card, turn.fence)
    if released and turn.hold then
        M.leave(backend, turn.holder, turn.for_card)
    end
    if not released then
        local why = message or core.release_refusal(reason, nil, detail, turn.fence)
        return nil, "The landing turn could not be released." .. sentence_after(why)
    end
    return released, nil
end

return M
