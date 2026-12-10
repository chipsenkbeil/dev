--!strict
local core = require("@dev/board/core")
local claims = require("@dev/board/claims")
local command = require("@dev/command")
local text = require("@dev/text")
local guards = require("@dev/board/guards")
local store = require("@dev/board/store")

---The landing hold, a stamped note on a card that keeps other lands off while its check runs.
local M = {}

---The seconds a hold lasts after it is posted.
M.SECONDS = 7200

local COMMIT_CHARS = 12
local HOLD_PATTERN = "^dev%-hold: holder=(%S+) card=(%S+) commit=(%x+) at=(%S+) expires=(%S+)$"
local RELEASE_PATTERN = "^dev%-hold: released holder=(%S+) card=(%S+)$"

export type Hold = {
    ---the name that posted the hold
    holder: string,
    ---the short id of the card that holds
    card: string,
    ---the commit whose check runs under the hold
    commit: string,
    ---when the hold was posted, an RFC 3339 stamp
    at: string,
    ---when the hold lapses, an RFC 3339 stamp
    expires: string,
    ---the full id of the card that holds, set when the hold was read off the board
    id: string?,
}

---What a check returns to the command: output on success, a failure code and message otherwise.
export type Result = {
    ---the exit code of a failure, nil on success
    code: number?,
    ---what a failure says
    message: string?,
    ---what a success prints
    output: string?,
}

local function refuse(made: { read code: number?, read message: string? }): Result
    return { code = made.code, message = made.message }
end

local function record(holder: string, card: string, commit: string): string
    local start = store.now()
    local at, expires = store.stamp(start), store.stamp(start + M.SECONDS)
    return `{core.HOLD_PREFIX} holder={holder} card={card} commit={commit} at={at} expires={expires}`
end

local function released(holder: string, card: string): string
    return `{core.HOLD_PREFIX} released holder={holder} card={card}`
end

local function parse(body: string): (Hold?, boolean)
    local holder, card, commit, at, expires = body:match(HOLD_PATTERN)
    if holder then
        return { holder = holder, card = card, commit = commit, at = at, expires = expires }, false
    end
    return nil, body:match(RELEASE_PATTERN) ~= nil
end

---Find the hold a card carries, which is its newest hold note unless a release came after.
---@param comments the card's comments, oldest first
---@return hold the live hold, nil when none or it lapsed
local function active(comments: { core.Comment }): Hold?
    local newest: Hold?
    for _, comment in ipairs(comments) do
        local hold, ended = parse(comment.body)
        if hold then
            newest = hold
        elseif ended then
            newest = nil
        end
    end
    if newest and newest.expires > store.stamp() then
        return newest
    end
    return nil
end

local function older(first: Hold, second: Hold): boolean
    if first.at ~= second.at then
        return first.at < second.at
    end
    return (first.id or "") < (second.id or "")
end

---Find the hold that keeps a land off.
---
---The oldest live hold on the cards in Review and Verify wins. It keeps a land off unless its
---card is one of the cards that land, so two holders never refuse each other.
---@param backend the board
---@param landing the full ids of the cards that land now
---@return hold the winning hold, nil when none or it belongs to a landing card
---@return message why the cards could not be read
function M.blocking(backend: core.Backend, landing: { string }): (Hold?, string?)
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local winner: Hold?
    for _, card in ipairs(cards) do
        local stages = assert(backend.stages)
        local staged = card.column == stages.review or card.column == stages.verify
        if staged then
            local comments, why = backend:comments(card.id)
            if not comments then
                return nil, why
            end
            local hold = active(comments)
            if hold then
                hold.id = card.id
                if not winner or older(hold, winner) then
                    winner = hold
                end
            end
        end
    end
    if winner and winner.id and table.find(landing, winner.id) then
        return nil, nil
    end
    return winner, nil
end

---Say why a hold refuses a land.
---@param hold the hold that wins
---@param short the short id of the card that tried to land
---@return sentence the refusal
function M.refusal(hold: Hold, short: string): string
    local commit = hold.commit:sub(1, COMMIT_CHARS)
    return `Card {short} cannot land. Card {hold.card} holds the next landing for its check at commit {commit} until {hold.expires}, set by {hold.holder}. Land after it lands, or when the hold lapses.`
end

local function fence_of(card: core.Card): number?
    local held = claims.read(card.id)
    return held and held.fence
end

local function write(backend: core.Backend, card: core.Card, body: string): (boolean?, string?)
    return backend:note(card.id, body, fence_of(card), { kind = core.NoteKind.STATUS })
end

---Release a card's hold when it has a live one.
---@param backend the board
---@param card the card that held
---@return ok true when nothing was held or the release note was written
---@return message why the note was not written
function M.release(backend: core.Backend, card: core.Card): (boolean?, string?)
    local comments, message = backend:comments(card.id)
    if not comments then
        return nil, message
    end
    local hold = active(comments)
    if not hold then
        return true, nil
    end
    return write(backend, card, released(hold.holder, card.id:sub(1, core.MIN_PREFIX)))
end

---Release a card's hold after a failed check, and say so when the release could not be written.
---@param backend the board
---@param card the card whose check failed
function M.give_back(backend: core.Backend, card: core.Card)
    local freed, reason = M.release(backend, card)
    if not freed then
        local short = card.id:sub(1, core.MIN_PREFIX)
        command.note(
            `The landing hold on card {short} was not released. {text.sentence(reason or "")} It lapses by itself.`
        )
    end
end

---Run a card's check under a hold, and give the hold back when the check fails.
---@param backend the board
---@param card the card whose check runs, in Review or Verify
---@param who the name that holds
---@param commit the commit the check runs on
---@param run the check, which returns a result that carries a `code` when it failed
---@return result the check's result, or the refusal to hold
function M.during(
    backend: core.Backend,
    card: core.Card,
    who: string,
    commit: string,
    run: () -> Result
): Result
    local short = card.id:sub(1, core.MIN_PREFIX)
    local stages = assert(backend.stages)
    if card.column ~= stages.review and card.column ~= stages.verify then
        return refuse(
            guards.failure(
                `Card {short} is in {card.column}. A hold counts only in {stages.review} or {stages.verify}.`
            )
        )
    end
    local posted, why = write(backend, card, record(who, short, commit))
    if not posted then
        return refuse(
            guards.failure(
                `The landing hold was NOT posted on card {short}. {text.sentence(why or "")} Nothing ran.`
            )
        )
    end
    command.note(
        `Holding the next landing for card {short} for {M.SECONDS} seconds, until its land or a failed check gives it back.`
    )
    local result = run()
    if result.code then
        M.give_back(backend, card)
    end
    return result
end

return M
