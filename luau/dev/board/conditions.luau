--!strict
local check = require("@dev/board/check")
local core = require("@dev/board/core")
local json = require("@dev/json")
local review = require("@dev/board/review")

---The land conditions of a card as typed records, each with its state, commit and evidence.
local M = {}

---The kinds of condition, in the order land judges them.
M.KIND = {
    COLUMN = "column",
    CLAIMANT = "claimant",
    OUTCOMES = "outcomes",
    COMMIT = "commit",
    DESCRIPTION = "description",
    STANDALONE = "standalone",
    TEMPLATE = "template",
    TRIGGER = "trigger",
    FREEZE = "freeze",
    REVIEWS = "reviews",
    TEST_REVIEW = "test_review",
    CREDENTIAL = "credential",
    SEATS = "seats",
    RECHECKS = "rechecks",
    CHECK = "check",
    TRUNK = "trunk",
    CHANGE_RUN = "change_run",
    UNANSWERED = "unanswered",
    CHECK_DEFINITION = "check_definition",
}

export type Condition = {
    ---one of `KIND`
    kind: string,
    ---whether the condition holds
    met: boolean,
    ---whether an unmet condition refuses the land, false for an advisory record
    blocks: boolean,
    ---the full id of the commit it was judged at, nil when none could be read
    commit: string?,
    ---the earlier commit whose check or reviews carry over to the judged one, nil when none do
    carried: string?,
    ---the line land prints when it is unmet, or what holds when it is met
    text: string,
    ---what the judgement read, nil when it listed nothing
    evidence: { [string]: unknown }?,
}

export type Ledger = {
    ---the conditions in the order they were judged
    list: { Condition },
    ---the earlier commit whose check carries over, set once it is known
    carried: string?,
    ---the earlier commit whose reviews carry over too, nil when only the check does
    reviews_carried: string?,
}

export type Trunk = {
    ---the fetched trunk commit, nil when it could not be read
    commit: string?,
    ---the commit the change sits on, nil when it could not be read
    base: string?,
    ---whether the change sits on the fetched trunk, nil when either commit is unread
    on_trunk: boolean?,
}

export type Report = {
    ---the card's full id
    card: string,
    ---the commit judged, nil when it could not be read
    commit: string?,
    ---the earlier commit whose check and reviews carry over, nil when none do
    carried: string?,
    ---whether every blocking condition is met
    lands: boolean,
    ---true when `lands` holds but the change does not sit on trunk, so land rebases and reruns rows
    provisional: boolean,
    ---the fetched trunk and whether the change sits on it
    trunk: Trunk,
    ---every condition, met or not
    conditions: { Condition },
}

---Start an empty ledger.
---@return ledger the ledger
function M.new(): Ledger
    return { list = {} }
end

---Record one condition, as one met record when no line is unmet and one unmet record per line.
---@param ledger the ledger
---@param kind one of `KIND`
---@param lines the refusal lines, empty when the condition holds
---@param held what holds when the condition is met
---@param evidence what the judgement read
---@param blocks false for an advisory condition, which refuses nothing
function M.add(
    ledger: Ledger,
    kind: string,
    lines: { string },
    held: string,
    evidence: { [string]: unknown }?,
    blocks: boolean?
)
    local blocking = blocks ~= false
    local carried: string? = nil
    if kind == M.KIND.CHECK then
        carried = ledger.carried
    elseif kind == M.KIND.REVIEWS or kind == M.KIND.SEATS then
        carried = ledger.reviews_carried
    end
    if #lines == 0 then
        ledger.list[#ledger.list + 1] = {
            kind = kind,
            met = true,
            blocks = blocking,
            carried = carried,
            text = held,
            evidence = evidence,
        }
        return
    end
    for _, line in ipairs(lines) do
        ledger.list[#ledger.list + 1] = {
            kind = kind,
            met = false,
            blocks = blocking,
            carried = carried,
            text = line,
            evidence = evidence,
        }
    end
end

---List the refusal lines of a ledger, in the order they were judged.
---@param ledger the ledger
---@return lines the text of every unmet condition that refuses the land
function M.texts(ledger: Ledger): { string }
    local lines: { string } = {}
    for _, condition in ipairs(ledger.list) do
        if not condition.met and condition.blocks then
            lines[#lines + 1] = condition.text
        end
    end
    return lines
end

---Say whether an unmet condition that refuses the land is on the ledger.
---@param ledger the ledger
---@return blocked true when land would refuse
function M.blocked(ledger: Ledger): boolean
    return #M.texts(ledger) > 0
end

---Stamp the judged commit on every condition that names none.
---@param ledger the ledger
---@param commit the full commit id
function M.stamp(ledger: Ledger, commit: string?)
    for _, condition in ipairs(ledger.list) do
        condition.commit = condition.commit or commit
    end
end

---Describe the newest check record at a commit and the rows it ran.
---@param comments the card's comments, oldest first
---@param commit the full commit id the rows ran on
---@param rows the card's checks rows
---@return evidence the commit, the fingerprint and each row with its result and ci run
function M.check_evidence(
    comments: { core.Comment },
    commit: string,
    rows: { string }
): { [string]: unknown }
    local latest: check.Record? = nil
    for _, comment in ipairs(comments) do
        local record: check.Record? = check.parse(comment.body)
        if record and record.commit == commit and record.mode == check.Mode.RUN then
            latest = record
        end
    end
    local listed: { { [string]: unknown } } = {}
    if latest then
        for index, row in ipairs(latest.rows) do
            listed[#listed + 1] = {
                row = index,
                command = rows[index],
                result = row.result,
                run = if row.run_id == "-" then nil else row.run_id,
                reason = row.reason,
                reused = row.reused,
            }
        end
    end
    return { recorded = latest ~= nil, rows = listed, wanted = #rows }
end

---Describe the newest review of each kind and recheck, whatever commit it names.
---@param comments the card's comments, oldest first
---@return evidence one entry per slot with its reviewer, verdict and commit
function M.review_evidence(comments: { core.Comment }): { [string]: unknown }
    local newest: { [string]: review.Record } = {}
    local order: { string } = {}
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if record then
            local slot = record.kind .. ":" .. (record.of or "")
            if not newest[slot] then
                order[#order + 1] = slot
            end
            newest[slot] = record
        end
    end
    local listed: { { [string]: unknown } } = {}
    for _, slot in ipairs(order) do
        local record = newest[slot]
        listed[#listed + 1] = {
            kind = record.kind,
            of = record.of,
            by = record.by,
            verdict = record.verdict,
            commit = record.commit,
        }
    end
    return { reviews = listed }
end

---Describe each seat of the card with its holder, verdict and revision.
---@param seats the card's seats
---@return evidence one entry per seat
function M.seat_evidence(seats: { core.Seat }): { [string]: unknown }
    local listed: { { [string]: unknown } } = {}
    for _, seat in ipairs(seats) do
        listed[#listed + 1] = {
            name = seat.name,
            role = seat.role,
            holder = seat.holder,
            verdict = seat.verdict,
            revision = seat.revision,
        }
    end
    return { seats = listed }
end

---Describe each outcome of the card with whether it is ticked and who ticked it last.
---@param outcomes the card's outcomes
---@param comments the card's comments, oldest first
---@return evidence one entry per outcome
function M.tick_evidence(
    outcomes: { core.Outcome },
    comments: { core.Comment }
): { [string]: unknown }
    local tickers: { [string]: string } = {}
    for _, comment in ipairs(comments) do
        if (comment.body or ""):sub(1, #core.TICK_PREFIX) == core.TICK_PREFIX then
            local by, number =
                comment.body:sub(#core.TICK_PREFIX + 1):match("^ by=(%S+) outcome=(%d+)$")
            if by and number then
                tickers[number] = by
            end
        end
    end
    local listed: { { [string]: unknown } } = {}
    for index, outcome in ipairs(outcomes) do
        listed[#listed + 1] = {
            outcome = index,
            name = outcome.name,
            ticked = outcome.done,
            by = if outcome.done then tickers[tostring(index)] else nil,
        }
    end
    return { outcomes = listed }
end

---Build the report of a dry run from a ledger.
---@param card the card's full id
---@param ledger the ledger the one evaluation filled
---@param commit the commit judged, nil when it could not be read
---@param trunk the fetched trunk and whether the change sits on it
---@return report the report
function M.report(card: string, ledger: Ledger, commit: string?, trunk: Trunk): Report
    local lands = not M.blocked(ledger)
    return {
        card = card,
        commit = commit,
        carried = ledger.carried,
        lands = lands,
        provisional = lands and trunk.on_trunk ~= true,
        trunk = trunk,
        conditions = ledger.list,
    }
end

---Render a report as lines for a person.
---@param report the report
---@return text the report
function M.render(report: Report): string
    local lines: { string } = {}
    local short = report.card:sub(1, core.MIN_PREFIX)
    local at = if report.commit then report.commit:sub(1, 12) else "no commit"
    lines[#lines + 1] = `Dry run for card {short} at commit {at}.`
    for _, condition in ipairs(report.conditions) do
        local state = if condition.met then "met" else "not met"
        if not condition.blocks then
            state ..= " (advisory)"
        end
        lines[#lines + 1] = `  {state}: {condition.kind}. {condition.text}`
    end
    local trunk = report.trunk
    local tip = (trunk.commit or ""):sub(1, 12)
    local base = (trunk.base or ""):sub(1, 12)
    if trunk.on_trunk == nil then
        lines[#lines + 1] = "Trunk could not be compared with the change."
    elseif trunk.on_trunk then
        lines[#lines + 1] = `The change sits on trunk at {tip}.`
    else
        lines[#lines + 1] = `Trunk is at {tip} and the change is built on {base}.`
    end
    if not report.lands then
        lines[#lines + 1] = "Land would refuse the card."
    elseif report.provisional then
        lines[#lines + 1] =
            "Every condition is met, but trunk has moved. Land rebases and reruns rows first."
    else
        lines[#lines + 1] = "Land would take the card."
    end
    return table.concat(lines, "\n")
end

---Encode a report as JSON.
---@param report the report
---@return text the JSON document
function M.encode(report: Report): string
    return assert(json.encode(report))
end

return M
