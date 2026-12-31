--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local guards = require("@dev/board/guards")
local runner = require("@dev/board/runner")

export type Result = runner.Result

-- guards.agent_name has no declared type, so the analyzer cannot read its signature
local agent_name = guards.agent_name :: () -> (string?, Result?)
local claimant = runner.claimant
local claim_card = runner.claim_card

---The run command, which keeps a session's orders and resume steps on one run card.
local M = { END_FLAG = "--end", ORDERS_FLAG = "--orders" }

---Build a usage error result.
---@param message what the caller got wrong
---@return the error with the usage code
local function usage(message: string): Result
    local result = guards.usage(message)
    return { message = result.message, code = result.code }
end

---Build a failure result, making a single-line message a full sentence.
---@param message what went wrong
---@return the error with the failure code
local function failure(message: string?): Result
    if message == nil then
        return { code = guards.FAILURE }
    end
    local result = guards.failure(message)
    return { message = result.message, code = result.code }
end

export type Deps = {
    ---runs a board subcommand
    dispatch: (sub: string, args: { string }, backend: core.Backend) -> Result,
    ---adds a card
    add: (backend: core.Backend, args: { string }) -> Result,
    ---finds a card
    find_card: (backend: core.Backend, word: string?) -> (core.Card?, Result?),
    ---names a card on one line
    card_line: (card: core.Card) -> string,
    ---the lines that follow a card, which are its epic line and the epics-in-flight block
    under: (backend: core.Backend, card: core.Card) -> (string, { string }),
    ---the longest card name
    name_chars: number,
}

export type Plan = {
    ---whether the run ends
    ending: boolean,
    ---the quoted lines of the orders, nil unless the run starts
    quoted: { string }?,
    ---the session's claimant name
    name: string,
}

export type Opts = {
    ---the `--orders` value
    orders: string?,
    ---whether `--end` was given
    ["end"]: boolean?,
}

type Held = {
    ---the board's cards
    cards: { core.Card },
    ---the session's run card
    run: core.Card,
    ---the session's claimant name
    name: string,
}

---Read the stages the runner set on the board before the command.
---@param backend the board
---@return the board's column set
local function stages_of(backend: core.Backend): core.Stages
    local stages = backend.stages
    assert(stages, "The board's stages are not set.")
    return stages
end

---Find the open run card of a session.
---@param cards the board's cards
---@param name the session's claimant name
---@return the run card, nil when the session has none
local function run_card_for(cards: { core.Card }, name: string): core.Card?
    for _, card in ipairs(cards) do
        if
            core.labelled(card, core.RUN)
            and not card.done
            and card.name == core.RUN_NAME .. name
        then
            return card
        end
    end
    return nil
end

---Quote each line of the orders and refuse orders that are empty or over the word limit.
---@param orders the orders text
---@return the quoted lines, nil when refused
---@return the usage error, set when quoted is nil
local function quote_orders(orders: string): ({ string }?, Result?)
    local RUN_ORDERS_WORDS = 250
    local quoted: { string } = {}
    local words = 0
    for line in orders:gmatch("[^\r\n]+") do
        if line:find("%S") then
            quoted[#quoted + 1] = "> " .. (line:match("^%s*(.-)%s*$") or "")
        end
    end
    for _ in table.concat(quoted, " "):gmatch("%S+") do
        words = words + 1
    end
    if #quoted == 0 then
        return nil, usage("The " .. M.ORDERS_FLAG .. " flag needs the orders.")
    end
    if words > RUN_ORDERS_WORDS then
        return nil,
            usage(
                string.format(
                    "The orders are %d words and a run card holds at most %d. "
                        .. "Keep the rest in a file and name it in the orders.",
                    words,
                    RUN_ORDERS_WORDS
                )
            )
    end
    return quoted, nil
end

---Add the run card of a session, claim it and show it.
---@param backend the board
---@param name the session's claimant name
---@param quoted the quoted lines of the orders
---@param deps the board commands and helpers the run calls
---@return the run's outcome
local function start_run(
    backend: core.Backend,
    name: string,
    quoted: { string },
    deps: Deps
): Result
    local RUN_SIZE = "3"
    local RUN_CHECK = "dev board lint"
    local args = {
        core.RUN_NAME .. name,
        "--column",
        stages_of(backend).progress,
        "--size",
        RUN_SIZE,
        "--label",
        core.RUN,
        "--problem",
        "A run keeps its orders and resume steps on the board, so a session finds them after compaction.",
        "--out-of-scope",
        "The work on other cards. This card holds only the run's state.",
        "--done-when",
        "The orders below are carried out " .. core.JUDGEMENT,
        "--done-when",
        "Every card the run took is Done or released " .. core.JUDGEMENT,
        "--done-when",
        "Anything left over is a card on the board " .. core.JUDGEMENT,
        "--checks",
        RUN_CHECK,
    }
    for _, line in ipairs(quoted) do
        args[#args + 1] = "--change"
        args[#args + 1] = line
    end
    local added = deps.add(backend, args)
    if added.message then
        return added
    end
    local card, err = deps.find_card(backend, (added.output or ""):match("^added (%S+)"))
    if not card then
        return err or failure("The run card was not found again.")
    end
    local taken, fence = claim_card(backend, card, name)
    if not fence then
        taken.message = (taken.message or "")
            .. " `dev board session` claims the new run card again."
        return taken
    end
    local shown = deps.dispatch("show", { card.id }, backend)
    if shown.message then
        return shown
    end
    return {
        output = "started " .. card.id:sub(1, core.MIN_PREFIX) .. "\n" .. (shown.output or ""),
        warnings = added.warnings,
    }
end

---Show the session's run card with the cards it holds and the next ready card.
---@param backend the board
---@param opts the cards, the run card and the session's name
---@param deps the board commands and helpers the run calls
---@return the run card, the held cards and the next ready card
local function resume_run(backend: core.Backend, opts: Held, deps: Deps): Result
    local cards, run, name = opts.cards, opts.run, opts.name
    local warnings: { string } = {}
    if not run.claimant then
        local taken, fence = claim_card(backend, run, name)
        if not fence and taken.message then
            warnings[1] = taken.message
        end
    end
    local shown = deps.dispatch("show", { run.id }, backend)
    if shown.message then
        return shown
    end
    local held: { string } = {}
    for _, card in ipairs(cards) do
        if card.claimant == name and card.id ~= run.id and not card.done then
            held[#held + 1] = deps.card_line(card)
        end
    end
    local limit = runner.limit()
    local upcoming, message = backend:next(stages_of(backend).ready, { max_size = limit })
    if not upcoming and message then
        return failure(message)
    end
    local tail = upcoming and deps.card_line(upcoming) or "no ready cards"
    if upcoming then
        local under, notes = deps.under(backend, upcoming)
        if under ~= "" then
            tail ..= `\n{under}`
        end
        table.move(notes, 1, #notes, #warnings + 1, warnings)
    end
    return {
        output = table.concat({
            shown.output or "",
            "held by " .. name .. ":",
            #held > 0 and table.concat(held, "\n") or "nothing",
            "next:",
            tail,
        }, "\n"),
        warnings = warnings,
    }
end

---Check what a run needs before it reads or makes anything on a board.
---
---It refuses a flag mix, orders that are empty or over the word limit, a missing or too long
---session name.
---@param opts the flags the spec parsed
---@param name_chars the longest card name
---@return the parsed run, nil when refused
---@return the usage error, set when plan is nil
function M.precheck(opts: Opts, name_chars: number): (Plan?, Result?)
    local ending, orders = opts["end"] == true, opts.orders
    if ending and orders then
        return nil,
            usage("The " .. M.END_FLAG .. " and " .. M.ORDERS_FLAG .. " flags do not go together.")
    end
    local given, why = agent_name()
    if why then
        return nil, why
    end
    local session = os.getenv("CLAUDE_SESSION_ID")
    if not given and (not session or session == "") then
        return nil,
            usage("Run needs DEV_AGENT or CLAUDE_SESSION_ID, so the session keeps one name.")
    end
    local name = claimant(given)
    if #core.RUN_NAME + #name > name_chars then
        return nil, usage("The session name is too long for a card name.")
    end
    local quoted: { string }?
    if orders then
        local refused: Result?
        quoted, refused = quote_orders(orders)
        if not quoted then
            return nil, refused
        end
    end
    return { ending = ending, quoted = quoted, name = name }, nil
end

---Start, resume or end the session's run card.
---@param backend the board
---@param opts the flags the spec parsed
---@param deps the board commands and helpers the run calls
---@return the run's outcome
function M.run(backend: core.Backend, opts: Opts, deps: Deps): Result
    local RUN_USAGE = "Start one with `dev board session --orders TEXT`."
    local plan, refused = M.precheck(opts, deps.name_chars)
    if not plan then
        return refused or failure("The run was refused.")
    end
    local name, ending = plan.name, plan.ending
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return failure(message)
    end
    local run = run_card_for(cards, name)
    if plan.quoted then
        if run then
            return failure(
                name
                    .. " already has the run card "
                    .. run.id:sub(1, core.MIN_PREFIX)
                    .. ". Close it with `dev board session "
                    .. M.END_FLAG
                    .. "` first."
            )
        end
        return start_run(backend, name, plan.quoted, deps)
    end
    if not run then
        return failure("There is no open run card for " .. name .. ". " .. RUN_USAGE)
    end
    if ending then
        local closed = deps.dispatch("discard", { run.id, "--reason", "the run ended" }, backend)
        if closed.message then
            return closed
        end
        return { output = "ended " .. run.id:sub(1, core.MIN_PREFIX), warnings = closed.warnings }
    end
    return resume_run(backend, { cards = cards, run = run, name = name }, deps)
end

return M
