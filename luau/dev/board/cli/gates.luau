--!strict
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local config = require("@dev/config")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local os = require("@dev/os")
local runner = require("@dev/board/runner")
local shape = require("@dev/shape")
local store = require("@dev/board/store")
local turn = require("@dev/board/turn")

---The refusals and waits that more than one group of board subcommands shares.
local M = {}

local failure = guards.failure
local usage = guards.usage

local ON_FLAG = "--on"
local WAIT_FLAG = "--wait"
local MAX_WAIT_SECONDS = 86400

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = common.Result

---How a try loop sleeps and tells time.
export type WaitOpts = {
    ---sleeps between tries, `dev.os.nap` when nil
    nap: ((seconds: number) -> ())?,
    ---jitters the sleeps, `turn.entropy` when nil
    random: turn.Random?,
    ---the clock in seconds since the epoch, `store.now` when nil
    now: (() -> number)?,
}

---What a card's family says about it.
export type Shape = {
    ---how many children the card has
    children: number,
    ---whether the card is an epic
    epic: boolean,
}

---Refuse a card whose size cannot enter Ready.
---@param card the card
---@return refusal the failure, nil when the card has a size of 1 to 3
local function size_refusal(card: core.Card): Result?
    if not common.unready(card.color) then
        return nil
    end
    local why = if card.color == core.SIZES["3+"]
        then " is red, more than 3 Pomodori. Split it, since a red card cannot enter Ready."
        else " has no size. It cannot enter Ready."
    return failure(
        `Card {card.id:sub(1, core.MIN_PREFIX)}{why} Size it with \`dev board size CARD 1\`, \`2\` or \`3\`.`
    )
end

---Say whether a card sits in a column where work has not started.
---@param stages the board's columns
---@param card the card
---@return before true in Icebox, Backlog or Ready
local function before_work(stages: core.Stages, card: core.Card): boolean
    return card.column == stages.icebox
        or card.column == stages.backlog
        or card.column == stages.ready
end

---Refuse a card that has not started while an open card blocks it.
---@param backend the board
---@param card the card
---@param on the card the take starts on, which may block it, nil when unset
---@return refusal the failure, nil when the card has started or is free
local function blocker_refusal(backend: core.Backend, card: core.Card, on: core.Card?): Result?
    if not before_work(common.stages_of(backend), card) then
        return nil
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local blocked, blocker = backend:blocked(card.id)
    if blocked == nil then
        return failure(blocker)
    end
    if on then
        if not blocked then
            return failure(
                `Card {short} is not blocked by card {on.id:sub(1, core.MIN_PREFIX)}. {ON_FLAG} starts a card on the open card that blocks it.`
            )
        end
        local rest, other = backend:blocked(card.id, on.id)
        if rest == nil then
            return failure(other)
        end
        if not rest then
            return nil
        end
        blocker = other
    end
    if not blocked then
        return nil
    end
    return failure(`Card {short} is blocked by open card {blocker}. Finish that card first.`)
end

---Refuse a card with no checks row and no children.
---@param backend the board
---@param card the card
---@param children how many children the card has
---@return refusal the failure, nil when the card has a row or children
local function checks_refusal(backend: core.Backend, card: core.Card, children: number): Result?
    if #card.checks > 0 or children > 0 then
        return nil
    end
    if card.prefix_mismatch then
        return failure(card.prefix_mismatch)
    end
    local why, problem = common.named_field_problem(backend, core.CHECKS_FIELD)
    if problem then
        return problem
    end
    return failure(
        why
            or `Card {card.id:sub(1, core.MIN_PREFIX)} has no checks row and cannot enter Ready. Give it one with \`dev board checks CARD CMD\`.`
    )
end

---Read a list of checks rows from the `[board.lint]` table.
---@param backend the board
---@param key the setting, `required` or `bare_rows`
---@return rows the listed rows, nil when the project lists none
---@return refused the failure when the setting is not a list of commands
local function lint_rows(backend: core.Backend, key: string): ({ string }?, Result?)
    local root = backend.root
    if not root then
        return nil, nil
    end
    local rows = config.get(root, `board.lint.{key}`)
    if rows == nil then
        return nil, nil
    end
    local bad = failure(`The \`{key}\` setting of \`[board.lint]\` must be a list of commands.`)
    local items = shape.items(rows)

    -- The type() test proved a table, and next only asks whether it holds any key
    if type(rows) ~= "table" or (#items == 0 and next(rows :: { [unknown]: unknown }) ~= nil) then
        return nil, bad
    end
    local listed: { string } = {}
    for _, item in ipairs(items) do
        local row = shape.text(item)
        if not row or not row:find("%S") then
            return nil, bad
        end
        listed[#listed + 1] = row
    end
    return listed, nil
end

---Refuse a card whose checks lack a row the project requires.
---@param backend the board
---@param card the card
---@return refusal the failure, nil when the card holds every required row or is no-change
local function required_refusal(backend: core.Backend, card: core.Card): Result?
    if core.labelled(card, core.NO_CHANGE) then
        return nil
    end
    local required, err = lint_rows(backend, "required")
    if err then
        return err
    end
    local missing = core.missing_rows(card.checks, required or {})
    if #missing == 0 then
        return nil
    end
    return failure(
        `Card {card.id:sub(1, core.MIN_PREFIX)} lacks the required row {table.concat(missing, ", ")} and cannot enter Ready. Add it with \`dev board checks CARD CMD...\`.`
    )
end

---Refuse a card whose checks lack a bare row the project lists in `bare_rows`.
---@param backend the board
---@param card the card
---@param action what the refusal says the card cannot do, such as `enter Ready`
---@return refusal the failure, nil when the card holds every bare row
local function bare_refusal(backend: core.Backend, card: core.Card, action: string): Result?
    local bare, err = lint_rows(backend, "bare_rows")
    if err then
        return err
    end
    local missing = core.missing_bare_rows(card.checks, bare or {})
    if #missing == 0 then
        return nil
    end
    return failure(
        `Card {card.id:sub(1, core.MIN_PREFIX)} lacks the bare row {table.concat(missing, ", ")} and cannot {action}. A named row such as \`{missing[1]} -- FILE\` does not count. Add it with \`dev board checks CARD CMD...\`.`
    )
end

---Refuse a card that fails the Ready requirements past its size.
---@param backend the board
---@param card the card
---@param family the card's children and whether it is an epic
---@return refusal the failure, nil when the card meets them
local function ready_refusal(backend: core.Backend, card: core.Card, family: Shape): Result?
    local children, epic = family.children, family.epic
    local short = card.id:sub(1, core.MIN_PREFIX)
    local unreadable = guards.unreadable_refusal(card, common.stages_of(backend).ready)
    if unreadable then
        return unreadable
    end
    if card.action and table.find(core.HUMAN_ACTIONS, card.action) then
        return failure(
            `Card {short} has the action {card.action}, which only a human can take, so it cannot enter Ready or In Progress. Answer it with \`dev board answer\` or move it to Blocked, Icebox or Done.`
        )
    end
    local missing = core.missing(card.description, #card.outcomes, children, epic)
    if #missing > 0 then
        return failure(
            `Card {short} is not in card format v4 and cannot enter Ready. It lacks {table.concat(
                missing,
                ", "
            )}. Add outcomes with \`dev board outcome\` and fix the description with \`dev board edit\`.`
        )
    end
    local unchecked = checks_refusal(backend, card, children)
    if unchecked then
        return unchecked
    end
    if children == 0 and not epic then
        local unrequired = required_refusal(backend, card)
        if unrequired then
            return unrequired
        end
        local unbare = bare_refusal(backend, card, "enter Ready")
        if unbare then
            return unbare
        end
    end
    if children == 0 and not epic and not card.outcomes_unreadable then
        local unnamed = core.unnamed_checks(core.outcome_names(card.outcomes), card.checks)
        if #unnamed > 0 then
            return failure(
                `Card {short} has an outcome that names no deciding check and cannot enter Ready. These outcomes lack one: {table.concat(
                    unnamed,
                    ", "
                )}. End each with {core.CHECK_OPEN}ROW) naming part of a checks row, or with {core.JUDGEMENT}.`
            )
        end
        local judged = core.judgement_outcomes(core.outcome_names(card.outcomes))
        if
            #judged > 1
            and not core.labelled(card, core.NO_CHANGE)
            and not core.labelled(card, core.TRUNK_BLOCKER)
            and not core.labelled(card, core.RUN)
        then
            return failure(
                `Card {short} has {#judged} outcomes that end in {core.JUDGEMENT}, which no check can fail, and cannot enter Ready. These outcomes are judged: {table.concat(
                    judged,
                    ", "
                )}. End all but one with {core.CHECK_OPEN}ROW) naming part of a checks row, or label the card {core.NO_CHANGE}.`
            )
        end
    end
    if children == 0 then
        local unrunnable = guards.row_refusal(card.checks, backend.root)
        if unrunnable then
            return failure(
                `Card {short} has a checks row that cannot run and cannot enter Ready. {unrunnable.message}`
            )
        end
    end
    local comments, why = backend:comments(card.id)
    if not comments then
        return failure(why)
    end
    local asked = core.open_question(comments)
    if asked then
        return failure(
            `Card {short} has an unanswered question, comment {asked.id:sub(1, core.MIN_PREFIX)}, and cannot enter Ready. Answer it with a decision note first.`
        )
    end
    return nil
end

---Read the `--wait` flag, 0 when it is absent.
---@param opts the parsed flags, which hold `wait` as typed
---@return seconds the wait in seconds, nil when the value is not a whole number up to the bound
---@return refused the usage result when the value is refused
local function wait_seconds(opts: command.Opts?): (number?, Result?)
    local given = opts and shape.text(opts.wait)
    if not given then
        return 0, nil
    end
    local seconds = if given:match("^%d+$") then tonumber(given) else nil
    if not seconds or seconds > MAX_WAIT_SECONDS then
        return nil,
            usage(`The {WAIT_FLAG} flag needs a whole number of seconds up to {MAX_WAIT_SECONDS}.`)
    end
    return seconds, nil
end

---Run `try` again after a growing pause while it answers a full column, until `wait` seconds pass.
---@param wait_secs the seconds to keep trying, 0 for one try
---@param opts how to sleep and tell time
---@param try one whole try
---@return result the result of the last try
local function until_room(wait_secs: number, opts: WaitOpts?, try: () -> Result): Result
    local nap = opts and opts.nap or os.nap
    local now_fn = opts and opts.now or store.now
    local poll = turn.poller({ random = opts and opts.random })
    local deadline = now_fn() + wait_secs
    while true do
        local result = try()
        local left = deadline - now_fn()
        if result.code ~= runner.FULL or left <= 0 then
            return result
        end
        nap(math.min(poll:pace(tostring(runner.FULL)), left))
    end
end

M.ON_FLAG = ON_FLAG
M.size_refusal = size_refusal
M.before_work = before_work
M.blocker_refusal = blocker_refusal
M.lint_rows = lint_rows
M.bare_refusal = bare_refusal
M.ready_refusal = ready_refusal
M.wait_seconds = wait_seconds
M.until_room = until_room

return M
