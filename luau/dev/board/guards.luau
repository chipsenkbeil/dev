--!strict
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local review = require("@dev/board/review")
local trigger = require("@dev/board/trigger")
local command = require("@dev/command")
local config = require("@dev/config")
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

---The refusals and guards a board change runs before it acts.
local M = {}

local USAGE = 2
local FAILURE = 1
local CLAIMANT_CHARS = 200
local AS_FLAG = "--as"

---One step of a command that a queue keeps when Pomb is unreachable.
export type Step = {
    ---the subcommand
    sub: string,
    ---its arguments as typed
    args: { string },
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
    ---the steps a queue keeps when Pomb is unreachable, nil to queue the command as typed
    queue: { Step }?,
}

---Build a usage error result.
---@param message what the caller got wrong
---@return result the error with the usage code
local function usage(message: string): Result
    return { message = message, code = USAGE }
end

---Build a failure result, making a single-line message a full sentence.
---@param message what went wrong
---@return result the error with the failure code
local function failure(message: string?): Result
    if type(message) == "string" and not message:find("\n") and not message:find("[?!]%s*$") then
        message = text.sentence(message)
    end
    return { message = message, code = FAILURE }
end

---Mark a refusal as one a queue must not keep.
---@param result the refusal
---@return result the same refusal, marked unqueued
local function unqueued(result: Result): Result
    result.unqueued = true
    return result
end

---Read the agent name from a flag or DEV_AGENT.
---@param flag the name given with the flag, nil to read DEV_AGENT
---@return name the name, nil when none is set
---@return err the usage error, set when the name is malformed
local function agent_name(flag: string?): (string?, Result?)
    local name = flag
    if name == nil then
        name = os.getenv("DEV_AGENT")
    end
    if name == nil or (flag == nil and name == "") then
        return nil, nil
    end
    if #name > CLAIMANT_CHARS or not name:find("^[%w._/-]+$") then
        return nil,
            usage(
                "An agent name is one word of letters, digits and . - _ / up to "
                    .. CLAIMANT_CHARS
                    .. " characters."
            )
    end
    return name, nil
end

---Refuse a board that still has the In Review column and lacks a stage column.
---@param backend the board
---@return refusal naming `dev board init`, nil when the board needs no migration
local function stage_refusal(backend: core.Backend): Result?
    local rows = backend:columns()
    if type(rows) ~= "table" then
        return nil
    end
    local has: { [string]: boolean } = {}
    for _, row in ipairs(rows) do
        has[row.name:lower()] = true
    end
    if not has["in review"] then
        return nil
    end
    local stages = backend.stages or core.stages()
    for _, name in ipairs({ stages.review, stages.verify, stages.release }) do
        if not has[name:lower()] then
            return failure(
                "The board has an In Review column and no "
                    .. name
                    .. " column. Run `dev board init` to move the board to the stage columns."
            )
        end
    end
    return nil
end

---Refuse the first checks row that is not a plain command.
---@param runs the rows as given
---@param root the workspace the rows run in, nil to skip the PATH and path checks
---@return refusal a usage error naming the row, nil when every row is plain
local function row_refusal(runs: { string }, root: string?): Result?
    for _, run in ipairs(runs) do
        local why = check.refusal(run) or root and check.unrunnable(run, root)
        if why then
            return usage(why)
        end
    end
    return nil
end

---Refuse a command run outside the jj workspace `dev vcs ws new` names for the card.
---@param backend the board the command runs on
---@param short the card's short id
---@return refusal a failure naming the workspace found, nil when the command may go on
local function workspace_refusal(backend: core.Backend, short: string): Result?
    if not backend.root then
        return nil
    end
    local problem = land.workspace_problem(backend.root, short)
    if problem then
        return failure(problem)
    end
    return nil
end

---Open the Pomb board named `name` with this board's column map, root and stages.
---@param backend the board the command runs on
---@param name the other board's name
---@return home the named board, nil when it cannot be opened
---@return why the reason, set when home is nil
local function other_home(backend: core.Backend, name: string): (core.Backend?, string?)
    local home, why = backend:other_board(name)
    if not home then
        return nil, why
    end
    local found, message = home:find()
    if found == nil then
        return nil, message
    end
    if not found then
        return nil, "Pomb has no board named " .. name .. "."
    end
    local finished = home:done_columns()
    core.retarget(home, backend.column_map, backend.root, finished)
    return home, nil
end

---Split a card word into the board it names and the card prefix.
---@param word the card word
---@return board the board name, nil when the word names no board
---@return prefix the card prefix after the board name
local function split_board(word: string?): (string?, string?)
    return (word or ""):match("^(.+):([^:]*)$")
end

---Move to the board named by a `BOARD:PREFIX` card word or a `--board NAME` right after the card.
---
---The card word in `rest` is the bare prefix. Without either, this board stays.
---@param backend the board the command runs on
---@param args the command's words, the card first
---@return home the board to act on, nil when refused
---@return rest the words with the board named off, nil when refused
---@return refused the usage error or failure, set when home is nil
local function on_board(
    backend: core.Backend,
    args: { string }
): (core.Backend?, { string }?, Result?)
    local named, prefix = split_board(args[1])
    if named and prefix then
        local home, why = other_home(backend, named)
        if not home then
            return nil, nil, failure(why)
        end
        return home, { prefix, table.unpack(args, 2) }, nil
    end
    if args[2] ~= "--board" then
        return backend, args, nil
    end
    if not args[3] then
        return nil, nil, usage("The `--board` flag needs a board name.")
    end
    local home, why = other_home(backend, args[3])
    if not home then
        return nil, nil, failure(why)
    end
    return home, { args[1], table.unpack(args, 4) }, nil
end

---Refuse a card given as BOARD:PREFIX to a command that only works on this board.
---@param word the card word
---@param command_name the command's name
---@return refused the failure naming the board, nil when the card is on this board
local function foreign_refusal(word: string?, command_name: string): Result?
    local named = split_board(word)
    if not named or not word then
        return nil
    end
    return failure(
        "The command "
            .. command_name
            .. " works only on this board's cards, and "
            .. word
            .. " is on the board "
            .. named
            .. ". Run it from that board."
    )
end

---Refuse a move of an epic with an open child into Ready, a WIP-limited column or a done column.
---@param backend the board
---@param card the card
---@param column the column it moves to
---@param kids the epic's children from its task read
---@return err the refusal, nil when the move is allowed
local function children_refusal(
    backend: core.Backend,
    card: core.Card,
    column: string,
    kids: { done: number, total: number }?
): Result?
    local unfinished = core.open_children(kids)
    if not kids or unfinished == 0 or card.column == column then
        return nil
    end
    local stages = backend.stages or core.stages()
    if column == stages.ready then
        return unqueued(
            failure(
                string.format(
                    "Card %s is an epic and cannot enter %s. %d of %d children are open.",
                    card.id:sub(1, core.MIN_PREFIX),
                    column,
                    unfinished,
                    kids.total
                )
            )
        )
    end
    local rows, why = backend:columns()
    if not rows then
        return unqueued(failure(why))
    end
    for _, row in ipairs(rows) do
        local kind = row.is_done and "done" or row.wip_limit and "WIP-limited"
        if kind and row.name:lower() == column:lower() then
            return unqueued(
                failure(
                    string.format(
                        "Card %s is an epic and cannot enter %s, a %s column. "
                            .. "%d of %d children are open.",
                        card.id:sub(1, core.MIN_PREFIX),
                        row.name,
                        kind,
                        unfinished,
                        kids.total
                    )
                )
            )
        end
    end
    return nil
end

---Refuse a move into a column when Pomb sent the card's outcomes in a form dev cannot read.
---@param card the card
---@param column the column name the refusal names
---@return err the refusal, nil when the outcomes are readable
local function unreadable_refusal(card: core.Card, column: string): Result?
    if card.outcomes_unreadable then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " cannot move to "
                .. column
                .. ". Its outcomes cannot be read from Pomb. They cannot be checked."
        )
    end
    return nil
end

---Refuse a move to Done that the card's outcomes do not allow.
---@param card the card
---@param column the board's Done column name the refusal names
---@return err the refusal, nil when every outcome is ticked
local function done_refusal(card: core.Card, column: string): Result?
    local id: string = card.id:sub(1, core.MIN_PREFIX)
    local unreadable = unreadable_refusal(card, column)
    if unreadable then
        return unqueued(unreadable)
    end
    if core.children_closed(card.epic) then
        return nil
    end
    local open: { string } = {}
    for i, outcome in ipairs(card.outcomes) do
        if not outcome.done then
            open[#open + 1] = i .. ". " .. outcome.name
        end
    end
    if #open == 0 then
        return nil
    end
    return unqueued(
        failure(
            string.format(
                "Card %s cannot move to %s. %d of %d outcomes are unticked (%s). "
                    .. "The reviewer ticks them with `dev board outcome CARD --tick N --as NAME`, "
                    .. "or `dev board discard CARD` drops it.",
                id,
                column,
                #open,
                #card.outcomes,
                table.concat(open, ", ")
            )
        )
    )
end

---Refuse a move into Done of a no-change card whose newest check record has a failed row.
---
---The record is not matched to a commit, since a no-change card is checked on an empty commit. A
---record made with `--expect-fail` is skipped, and a card with no record is not refused.
---@param backend the board
---@param card the card being moved
---@param column the board's Done column name the refusal names
---@return err the refusal, nil when no row of the newest record failed
local function no_change_check_refusal(
    backend: core.Backend,
    card: core.Card,
    column: string
): Result?
    local id: string = card.id:sub(1, core.MIN_PREFIX)
    local comments, why = backend:comments(card.id)
    if not comments then
        return unqueued(failure(why))
    end
    local latest: check.Record?
    for _, comment in ipairs(comments) do
        local record = check.parse(comment.body)
        if record and record.mode ~= check.Mode.EXPECT_FAIL then
            latest = record
        end
    end
    local bad: { string } = {}
    for i, row in ipairs(latest and latest.rows or {}) do
        if row.result ~= check.Result.PASS and row.result ~= check.Result.NOT_RUN then
            bad[#bad + 1] = string.format(
                "Row %d, `%s`, ended with %s (run %s).",
                i,
                (card.checks or {})[i] or "?",
                row.result,
                row.run_id or "-"
            )
        end
    end
    if #bad == 0 then
        return nil
    end
    return unqueued(
        failure(
            string.format(
                "Card %s cannot move to %s. Its newest check run did not pass every row. %s "
                    .. "Fix the row and run `dev board check` again, or `dev board discard CARD` drops it.",
                id,
                column,
                table.concat(bad, " ")
            )
        )
    )
end

---Refuse a move into Review or Verify by a card that skipped the stage before it.
---@param stages the board's columns
---@param card the card being moved
---@param column the column it moves to
---@return err the refusal, nil when the move keeps the stage order
local function skipped_refusal(stages: core.Stages, card: core.Card, column: string): Result?
    if card.column == column then
        return nil
    end
    local first: string
    if column == stages.review then
        local claimed = card.column == stages.progress and card.claimant
        if claimed or card.column == stages.verify then
            return nil
        end
        first = stages.progress .. " under a claim"
    elseif column == stages.verify then
        if card.column == stages.review then
            local ticked = #card.outcomes > 0
            for _, outcome in ipairs(card.outcomes) do
                ticked = ticked and outcome.done == true
            end
            if ticked then
                return nil
            end
            return failure(
                string.format(
                    "Card %s cannot move to %s from %s. "
                        .. "The verifier's tick of its last open outcome moves it there.",
                    card.id:sub(1, core.MIN_PREFIX),
                    column,
                    card.column
                )
            )
        end
        first = stages.review
    else
        return nil
    end
    return failure(
        string.format(
            "Card %s cannot move to %s from %s. It must pass %s first.",
            card.id:sub(1, core.MIN_PREFIX),
            column,
            card.column,
            first
        )
    )
end

export type ProofRefusalOpts = {
    ---reads the commit to prove, `land.state` when nil
    state: ((root: string) -> (check.State?, string?))?,
}

---Name the routes that close a card which lands nothing or landed in another card's commit.
---@param card the card being moved
---@param column the column the move named
---@return the no-change and landed-with sentences both refusals print
local function no_change_route(card: core.Card, column: string): string
    local short = card.id:sub(1, core.MIN_PREFIX)
    return `To close a card that lands nothing, run \`dev board label {short} +{core.NO_CHANGE}\`, then move it to Done. `
        .. `To close a card whose change landed in the commit of another card, run \`dev board move {short} {column} --landed-with OTHER\`.`
end

---Say whether a card's notes tie it to a commit, by a land note or a check record.
---@param comments the card's comments
---@return true when a land note or a check record at a commit exists
local function tied_to_commit(comments: { core.Comment }): boolean
    if land.landed_commit(comments) then
        return true
    end
    for _, comment in ipairs(comments) do
        local record = check.parse(comment.body)
        if record and record.mode ~= check.Mode.EXPECT_FAIL then
            return true
        end
    end
    return false
end

---Refuse a move into Release or Done that the check, the reviews and the outcomes do not back.
---@param backend the board
---@param card the card being moved
---@param column the column it moves to
---@param opts how to read the commit
---@return err the refusal, nil when the card is proven or the project has no version control to prove it against
local function proof_refusal(
    backend: core.Backend,
    card: core.Card,
    column: string,
    opts: ProofRefusalOpts?
): Result?
    local root = backend.root
    local read = opts and opts.state or root and vcs.backend(root) and land.state
    if not root or not read then
        return nil
    end
    local problems: { string } = {}
    local state, why = read(root)
    if state then
        local comments = backend:comments(card.id) or {}
        state = land.resolved(comments, state, root)
        local waiver = land.review_waiver(root, card.checks or {})
        for _, line in ipairs(land.missing_reviews(comments, state, root, waiver)) do
            problems[#problems + 1] = line
        end
        for _, line in ipairs(land.refused_reviews(comments, state, root)) do
            problems[#problems + 1] = line
        end
        for _, line in
            ipairs(land.tick_problems(comments, card.outcomes, state, {
                short = card.id:sub(1, core.MIN_PREFIX),
                root = root,
            }))
        do
            problems[#problems + 1] = line
        end
        local unproven = land.checks_problem(comments, state, card.checks or {})
        if unproven then
            problems[#problems + 1] = unproven
        end
        if not (opts and opts.state) then
            local line = string.format(
                "Its change is not on trunk. Run `dev board land %s` first.",
                card.id:sub(1, core.MIN_PREFIX)
            )
            if not tied_to_commit(comments) then
                line ..= " " .. no_change_route(card, column)
            end
            problems[#problems + 1] = line
        end
    else
        if why == land.EMPTY then
            problems[1] = `{why} {no_change_route(card, column)}`
        else
            problems[1] = command.vcs_sentence(why or "", root)
        end
    end
    local open = done_refusal(card, column)
    if #problems == 0 then
        return open
    end
    local head = open and open.message
        or string.format("Card %s cannot move to %s.", card.id:sub(1, core.MIN_PREFIX), column)
    return failure(head .. " " .. table.concat(problems, " "))
end

---Refuse a tick that the claimant or a missing name does not allow.
---@param card the card
---@param flag the ticker name given with the flag
---@return err the refusal, nil when the tick may go on
---@return ticker the ticker name, set when the tick may go on
local function tick_refused(card: core.Card, flag: string?): (Result?, string?)
    if not card.claimant and not flag then
        local named = agent_name(nil)
        return nil, named
    end
    local ticker, why = agent_name(flag)
    if why then
        return why, nil
    end
    if not card.claimant then
        return nil, ticker
    end
    if not ticker then
        return usage(
            "Ticking an outcome on a claimed card needs the ticker's name. Pass it with `"
                .. AS_FLAG
                .. " NAME`, or set DEV_AGENT."
        ),
            nil
    end
    if ticker == card.claimant then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " is claimed by "
                .. ticker
                .. ". Its claimant cannot tick its outcomes."
        ),
            nil
    end
    return nil, ticker
end

---Refuse a tick whose credential claimed the card, as land would when it reads the record.
---
---Nothing is refused on a board with no credential to read, with neither standing token set, when
---the credential or the comments cannot be read, or when no claim comment shares the credential.
---@param backend the board
---@param card the card
---@param ticker the ticker name the tick will record
---@param outcome the number of the outcome to tick, as typed
---@return err the refusal, nil when the tick may go on
local function tick_credential_refused(
    backend: core.Backend,
    card: core.Card,
    ticker: string,
    outcome: string
): Result?
    if not land.credential_rule_set() or not backend.whoami then
        return nil
    end
    local who = backend:whoami()
    local comments = backend:comments(card.id)
    if not who or not comments or who.name == "?" then
        return nil
    end
    local posted: core.Comment = { id = "", who = who.name, at = "", body = "" }
    local claimant = land.claimant_sharing(comments, posted)
    if not claimant then
        return nil
    end
    return failure(land.shared_tick_text(outcome, ticker, claimant, false))
end

---Refuse a tick by a named agent on a card only a human can act on.
---@param card the card
---@param flag the ticker name given with the flag
---@param reason the reason given with the flag
---@param quote the owner's instruction given with the flag
---@return err the refusal, nil when the tick may go on
---@return agent the agent's name, set when the tick writes a decision note
local function human_tick_refused(
    card: core.Card,
    flag: string?,
    reason: string?,
    quote: string?
): (Result?, string?)
    local agent = agent_name(flag)
    if not agent then
        return nil, nil
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if table.find(card.labels, core.NEEDS_HUMAN) then
        return failure(
            `Card {prefix} carries {core.NEEDS_HUMAN}, so only the owner ticks its outcomes. An agent cannot tick them.`
        ),
            nil
    end
    local action = card.action
    if not action or not table.find(core.HUMAN_ACTIONS, action) then
        if reason and reason:find("%S") then
            return nil, agent
        end
        return nil, nil
    end
    if action == "local-action" then
        if not quote or not quote:find("%S") then
            return failure(
                `Card {prefix} has the action {action}, so an agent ticks its outcomes only with \`--tick N --quote TEXT\` holding the owner's instruction.`
            ),
                nil
        end
        return nil, agent
    end
    if not reason or not reason:find("%S") then
        return usage(
            `Card {prefix} has the action {action}. An agent ticks its outcomes one at a time with \`--tick N --reason TEXT\`, which posts the reason as a decision note.`
        ),
            nil
    end
    return nil, agent
end

---Read the role segment of an agent name.
---@param name the agent name
---@return role the segment after the first slash, nil when the name has none
local function role_of(name: string): string?
    return name:match("^[^/]*/([^/]*)")
end

---Check whether a name carries no role and stdin is a terminal, as a person's call does.
---@param name the agent name
---@param interactive whether stdin is a terminal, nil to read it
---@return person true when a person runs the command
local function is_person(name: string, interactive: boolean?): boolean
    if name:find("/", 1, true) then
        return false
    end
    if interactive == nil then
        return os.isatty(0)
    end
    return interactive
end

---Check whether a name is the lead or carries no role at a terminal.
---@param name the agent name
---@param interactive whether stdin is a terminal, nil to read it
---@return lead true when the name may run lead-only commands
local function is_lead(name: string, interactive: boolean?): boolean
    return is_person(name, interactive) or role_of(name) == "lead"
end

---Check whether a name has a reviewing role, which is a review kind followed by `-reviewer`.
---@param name the agent name
---@return reviewer true for the reviewer of one of the review kinds
local function is_reviewer(name: string): boolean
    local role = role_of(name)
    for _, kind in ipairs(review.KINDS) do
        if role == kind .. "-reviewer" then
            return true
        end
    end
    return false
end

---Check whether a name has the verifier role.
---@param name the agent name
---@return verifier true for the verifier
local function is_verifier(name: string): boolean
    return role_of(name) == "verifier"
end

---Check whether a name has a role that edits a card without building it.
---@param name the agent name
---@return edits true for the lead and planner roles
local function edits_without_building(name: string): boolean
    local role = role_of(name)
    return role == "lead" or role == "planner"
end

---Refuse a change to a claimed card by an agent that claimed it now or before, or is not the lead.
---@param backend the board
---@param card the card
---@param opts the change refused and the name given with the flag
---@return err the refusal, nil when the caller may change the card
local function claimant_refused(
    backend: core.Backend,
    card: core.Card,
    opts: { what: string, as: string? }
): Result?
    local names: { string } = {}
    local given, env = opts.as, os.getenv("DEV_AGENT")
    if given and given:find("/", 1, true) then
        names[#names + 1] = given
    end
    if env and env:find("/", 1, true) then
        names[#names + 1] = env
    end
    local claimant = card.claimant
    local held_by_other = claimant and not is_lead(env or "")
    if #names == 0 and not held_by_other then
        return nil
    end
    local past, why = backend:comments(card.id)
    if not past then
        return failure(why)
    end
    for _, name in ipairs(names) do
        if name == claimant or (not edits_without_building(name) and core.worked(past, name)) then
            return failure(
                "Card "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. (name == claimant and " is" or " was")
                    .. " claimed by "
                    .. name
                    .. ". "
                    .. name
                    .. " cannot "
                    .. opts.what
                    .. ". Pass the change back with a note instead."
            )
        end
    end
    if claimant and held_by_other then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " is claimed by "
                .. claimant
                .. ". Only the lead may "
                .. opts.what
                .. " while it is claimed. Move the card to Backlog or ask the lead."
        )
    end
    return nil
end

export type Refusal = "not_lead"
local Refusal: { NOT_LEAD: "not_lead" } = { NOT_LEAD = "not_lead" }

---Refuse a lead-only command run under another agent name.
---@return `NOT_LEAD` when the caller is not a lead, nil otherwise
local function delete_refusal(): Refusal?
    if not is_lead(os.getenv("DEV_AGENT") or "") then
        return Refusal.NOT_LEAD
    end
    return nil
end

---What a command does to the roadmap board, as `roadmap_refusal` judges it.
export type RoadmapAct = {
    ---`add` files a card, `move` moves one and `discard` drops one
    kind: "add" | "move" | "discard",
    ---the column word the card goes to, nil when the command names none
    column: string?,
    ---the board a move across goes to, nil for a move or an add on the board itself
    to_board: string?,
    ---the owner's words that `--source` gave, nil when none were given
    source: string?,
}

---Find the board named by the roadmap setting when `backend` is it or `other` names it.
---@param backend the board a command acts on
---@param other the name of the board a move across goes to, nil to ask about `backend` itself
---@return name the name the setting gives, nil when the setting is unset or names another board
local function roadmap_board(backend: core.Backend, other: string?): string?
    local root = backend.root
    if not root then
        return nil
    end
    local value: unknown = config.get(root, epics.ROADMAP_KEY)
    if type(value) ~= "string" or value == "" then
        return nil
    end
    if other then
        return if other:lower() == value:lower() then value else nil
    end
    local board = backend:other_board(value)
    if board and board:describe():lower() == backend:describe():lower() then
        return value
    end
    return nil
end

---Refuse a command that ranks a card on the roadmap board when its caller may not.
---
---A person at a terminal needs nothing. A lead moves a card into the Backlog or Done of the board,
---or discards one, only with `--source`. Every other agent adds or moves a card there only in its
---Icebox, and moves or discards no card already on it. The guarded board is the one the
---`board.roadmap.board` setting names, found from the board the command resolved.
---@param backend the board the command acts on, after `--board` and a card prefix
---@param act what the command does
---@return refusal the failure, or a usage error for a `--source` on another board, nil when allowed
---@return guarded whether the command acts on the roadmap board, so a source is worth a note
local function roadmap_refusal(backend: core.Backend, act: RoadmapAct): (Result?, boolean)
    local here = roadmap_board(backend, nil)
    local into = if act.to_board then roadmap_board(backend, act.to_board) else nil
    local name = here or into
    if not name then
        if act.source then
            return usage(
                "The --source flag goes only with a move or a discard on the roadmap board."
            ),
                false
        end
        return nil, false
    end
    local who = os.getenv("DEV_AGENT") or ""
    if is_person(who) then
        return nil, true
    end
    local refusal = failure(
        `The board {name} is the roadmap board, so a lead moves a card into its Backlog or Done, `
            .. "or discards one, only with --source TEXT and the words of the owner, "
            .. "and every other agent only adds or moves a card into its Icebox."
    )
    local lead = role_of(who) == "lead"
    local has_source = act.source ~= nil and act.source:find("%S") ~= nil
    if act.kind == "discard" then
        return if lead and has_source then nil else refusal, true
    end
    if act.column == nil then
        return nil, true
    end
    if here and act.to_board then
        return refusal, true
    end
    local stages = backend.stages or core.stages()
    if not here and into and act.to_board then
        local target = other_home(backend, act.to_board)
        stages = (target and target.stages) or core.stages()
    end
    local column = stages:column(act.column)
    if column == nil then
        return nil, true
    end
    if act.kind == "move" and here and not act.to_board then
        local closing = column == stages.backlog or column == stages:done_column()
        if lead and has_source and closing then
            return nil, true
        end
        return refusal, true
    end
    if column == stages.icebox then
        return nil, true
    end
    if act.kind == "move" and lead and has_source and column == stages.backlog then
        return nil, true
    end
    return refusal, true
end

M.USAGE = USAGE
M.FAILURE = FAILURE
M.CLAIMANT_CHARS = CLAIMANT_CHARS
M.AS_FLAG = AS_FLAG
M.usage = usage
M.failure = failure
M.unqueued = unqueued
M.agent_name = agent_name
M.stage_refusal = stage_refusal
M.row_refusal = row_refusal
---Say whether the commit a card's land note names is already on trunk.
---@param backend the board
---@param card the card
---@param opts `holds` reads the ancestry, `land.holds` when nil
---@return landed true when trunk holds the landed commit
local function landed_on_trunk(
    backend: core.Backend,
    card: core.Card,
    opts: { holds: trigger.Holds? }?
): boolean
    local root = backend.root
    local holds = opts and opts.holds
    if not root or not (holds or vcs.backend(root)) then
        return false
    end
    local comments = backend:comments(card.id)
    local commit = comments and land.landed_commit(comments)
    if not commit then
        return false
    end
    return (holds or land.holds)(root, commit, vcs.backend(root) == vcs.GIT and "HEAD" or "trunk()")
end

---Read the trunk pipelines with no green run that holds a commit.
export type Uncovered = (root: string, repo: string, commit: string) -> ({ string }, boolean)

---Say why a card in the gate column cannot leave it for Done yet.
---
---The card leaves once a green run of every pipeline that runs on a trunk move holds its landed
---commit. A card with no landed commit, or a ci that cannot be read, stays too.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param landed the card's landed commit, nil when its notes name none
---@param uncovered reads the pipelines with no covering run, `trigger.uncovered` when nil
---@return reason why the card stays, nil when every trunk pipeline covers its commit
local function gate_reason(
    root: string,
    repo: string,
    landed: string?,
    uncovered: Uncovered?
): string?
    if not landed then
        return "It has no landed commit in its notes, so no trunk run can cover it."
    end
    local waiting, readable = (uncovered or trigger.uncovered)(root, repo, landed)
    if not readable then
        return "The ci runs could not be read, so its trunk runs are unknown."
    end
    if #waiting == 0 then
        return nil
    end
    local noun = if #waiting == 1 then "the trunk pipeline" else "the trunk pipelines"
    return `No green run of {noun} {table.concat(waiting, ", ")} holds its landed commit `
        .. `{land.short(landed)} yet.`
end

M.landed_on_trunk = landed_on_trunk
M.gate_reason = gate_reason
M.workspace_refusal = workspace_refusal
M.other_home = other_home
M.on_board = on_board
M.foreign_refusal = foreign_refusal
M.children_refusal = children_refusal
M.unreadable_refusal = unreadable_refusal
M.done_refusal = done_refusal
M.no_change_check_refusal = no_change_check_refusal
M.skipped_refusal = skipped_refusal
M.proof_refusal = proof_refusal
M.tick_refused = tick_refused
M.tick_credential_refused = tick_credential_refused
M.human_tick_refused = human_tick_refused
M.claimant_refused = claimant_refused
M.is_lead = is_lead
M.is_person = is_person
M.roadmap_refusal = roadmap_refusal
M.edits_without_building = edits_without_building
M.role_of = role_of
M.is_reviewer = is_reviewer
M.is_verifier = is_verifier
M.delete_refusal = delete_refusal
M.Refusal = Refusal

return M
