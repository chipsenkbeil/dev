--!strict
local box = require("@dev/cmd/box")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local index_of = require("@dev/text").index_of
local store = require("@dev/board/store")

---The audit command, which lists the cards an agent decided and the ticks a lead made.
local M = {}

export type Report = {
    ---the table of cards, nil on a failure
    output: string?,
    ---what went wrong
    message: string?,
    ---the exit code, nil on success
    code: number?,
}

type Tick = {
    ---the card's id prefix
    id: string,
    ---the card's column
    column: string,
    ---the outcome's number
    number: number,
    ---the ticker's name
    name: string,
    ---when the tick record was written, in seconds since the epoch
    at: number,
    ---the reason of the decision note that follows the record, nil when none does
    reason: string?,
}

local NONE = "No agent-decided cards."
local NO_TICKS = "No lead ticks."
local NO_REASON = "no reason"

local function failed(message: string): Report
    local result = guards.failure(message)
    return { message = result.message, code = result.code }
end

---Collect the ticks of a lead on one card, from its tick records and its reason notes.
---
---A reason note, or the note that quotes the owner's instruction on a local-action card, joins
---the latest record of the same name and outcome that has no reason yet.
---A lead's reason note with no such record is listed as a tick of its own, which covers a tick
---by `DEV_AGENT` alone on an unclaimed card, where the note is written and no record.
---@param card the card
---@param comments the card's comments in the order the board lists them
---@param floor the earliest time to list, in seconds since the epoch, nil for no bound
---@return the lead's ticks on the card
local function card_ticks(card: core.Card, comments: { core.Comment }, floor: number?): { Tick }
    local found: { Tick } = {}
    local open: { [string]: Tick } = {}
    for _, comment in ipairs(comments) do
        local at = box.parse_time(comment.at)
        local name, written
        if comment.body:sub(1, #core.TICK_PREFIX) == core.TICK_PREFIX then
            name, written =
                comment.body:sub(#core.TICK_PREFIX + 1):match("^ by=(%S+) outcome=(%d+)$")
        end
        local number = tonumber(written)
        if name and number and at and guards.is_lead(name, false) then
            local tick: Tick = {
                id = card.id:sub(1, core.MIN_PREFIX),
                column = card.column,
                number = number,
                name = name,
                at = at,
            }
            found[#found + 1] = tick
            open[`{name} {number}`] = tick
        else
            local who, outcome, reason =
                comment.body:match("^(%S+) ticked outcome (%d+)%. Reason: (.*)$")
            if not who then
                who, outcome, reason =
                    comment.body:match("^(%S+) ticked outcome (%d+)%. Owner's instruction: (.*)$")
            end
            local noted = tonumber(outcome)
            if who and noted and reason and at and guards.is_lead(who, false) then
                local key = `{who} {noted}`
                local tick = open[key]
                if tick then
                    tick.reason = (reason:gsub("%s+", " "))
                    open[key] = nil
                else
                    found[#found + 1] = {
                        id = card.id:sub(1, core.MIN_PREFIX),
                        column = card.column,
                        number = noted,
                        name = who,
                        at = at,
                        reason = (reason:gsub("%s+", " ")),
                    }
                end
            end
        end
    end
    local kept: { Tick } = {}
    for _, tick in ipairs(found) do
        if not floor or tick.at >= floor then
            kept[#kept + 1] = tick
        end
    end
    return kept
end

---List every card that carries the decided-by-agent label.
---@param backend board backend to read
---@return the table of cards, or the failure
function M.audit(backend: core.Backend): Report
    local cards, message = backend:cards()
    if not cards then
        return failed(message or "")
    end
    local rows: { { string } } = {}
    for _, card in ipairs(cards) do
        if index_of(card.labels, core.DECIDED_BY_AGENT) then
            rows[#rows + 1] = {
                card.id:sub(1, core.MIN_PREFIX),
                card.column,
                card.size,
                card.name,
            }
        end
    end
    if #rows == 0 then
        return { output = NONE }
    end
    return { output = table.concat(core.table_lines(rows), "\n") }
end

---List every tick a lead made, with the reason a decision note kept for it.
---@param backend board backend to read
---@param days the number of days back to list, nil for every tick
---@param now the time in seconds since the epoch that the days count back from, the clock when nil
---@return the table of ticks, oldest first, or the failure
function M.ticks(backend: core.Backend, days: number?, now: number?): Report
    local cards, message = backend:cards()
    if not cards then
        return failed(message or "")
    end
    local floor = if days then (now or store.now()) - days * box.SECONDS_PER_DAY else nil
    local ticks: { Tick } = {}
    for _, card in ipairs(cards) do
        local comments, why = backend:comments(card.id)
        if not comments then
            return failed(`Could not read the comments of {card.id}. {why or ""}`)
        end
        for _, tick in ipairs(card_ticks(card, comments, floor)) do
            ticks[#ticks + 1] = tick
        end
    end
    if #ticks == 0 then
        return { output = NO_TICKS }
    end
    table.sort(ticks, function(a: Tick, b: Tick): boolean
        if a.at ~= b.at then
            return a.at < b.at
        end
        if a.id ~= b.id then
            return a.id < b.id
        end
        return a.number < b.number
    end)
    local rows: { { string } } = {}
    for _, tick in ipairs(ticks) do
        rows[#rows + 1] = {
            tick.id,
            tick.column,
            tostring(tick.number),
            tick.name,
            os.date("!%Y-%m-%d %H:%M", tick.at) :: string,
            tick.reason or NO_REASON,
        }
    end
    return { output = table.concat(core.table_lines(rows), "\n") }
end

return M
