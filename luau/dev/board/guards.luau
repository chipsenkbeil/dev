--!nonstrict
-- Strict typing is adopted folder by folder.
local core = require("@dev/board/core")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local review = require("@dev/board/review")
local command = require("@dev/command")
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

---The refusals and guards a board change runs before it acts.
local M = {}

local USAGE = 2
local FAILURE = 1
local CLAIMANT_CHARS = 200
local AS_FLAG = "--as"

---Build a usage error result.
---@param message string what the caller got wrong
---@return dev.cmd.board.Result result the error with the usage code
local function usage(message)
    return { message = message, code = USAGE }
end

---Build a failure result, making a single-line message a full sentence.
---@param message string what went wrong
---@return dev.cmd.board.Result result the error with the failure code
local function failure(message)
    if type(message) == "string" and not message:find("\n") and not message:find("[?!]%s*$") then
        message = text.sentence(message)
    end
    return { message = message, code = FAILURE }
end

---Mark a refusal as one a queue must not keep.
---@param result dev.cmd.board.Result the refusal
---@return dev.cmd.board.Result result the same refusal, marked unqueued
local function unqueued(result)
    result.unqueued = true
    return result
end

---Read the agent name from a flag or DEV_AGENT.
---@param flag string? the name given with the flag, nil to read DEV_AGENT
---@return string? name the name, nil when none is set
---@return dev.cmd.board.Result? err the usage error, set when the name is malformed
local function agent_name(flag)
    local name = flag
    if name == nil then
        name = os.getenv("DEV_AGENT")
    end
    if name == nil or (flag == nil and name == "") then
        return nil
    end
    if #name > CLAIMANT_CHARS or not name:find("^[%w._/-]+$") then
        return nil,
            usage(
                "An agent name is one word of letters, digits and . - _ / up to "
                    .. CLAIMANT_CHARS
                    .. " characters."
            )
    end
    return name
end

---Refuse a board that still has the In Review column and lacks a stage column.
---@param backend core.Backend the board
---@return dev.cmd.board.Result? refusal naming `dev board init`, nil when the board needs no migration
local function stage_refusal(backend)
    local rows = backend:columns()
    if type(rows) ~= "table" then
        return nil
    end
    local has = {}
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
---@param runs string[] the rows as given
---@param root string? the workspace the rows run in, nil to skip the PATH and path checks
---@return dev.cmd.board.Result? refusal a usage error naming the row, nil when every row is plain
local function row_refusal(runs, root)
    for _, run in ipairs(runs) do
        local why = check.refusal(run) or root and check.unrunnable(run, root)
        if why then
            return usage(why)
        end
    end
    return nil
end

---Refuse a command run outside the jj workspace `dev ws new` names for the card.
---@param backend core.Backend the board the command runs on
---@param short string the card's short id
---@return dev.cmd.board.Result? refusal a failure naming the workspace found, nil when the command may go on
local function workspace_refusal(backend, short)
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
---@param backend core.Backend the board the command runs on
---@param name string the other board's name
---@return core.Backend? home the named board, nil when it cannot be opened
---@return string? why the reason, set when home is nil
local function other_home(backend, name)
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
    core.retarget(home, backend.column_map, backend.root, home:done_columns())
    return home
end

---Split a card word into the board it names and the card prefix.
---@param word string? the card word
---@return string? board the board name, nil when the word names no board
---@return string? prefix the card prefix after the board name
local function split_board(word)
    return (word or ""):match("^(.+):([^:]*)$")
end

---Move to the board named by a `BOARD:PREFIX` card word or a `--board NAME` right after the card.
---
---The card word in `rest` is the bare prefix. Without either, this board stays.
---@param backend core.Backend the board the command runs on
---@param args string[] the command's words, the card first
---@return core.Backend? home the board to act on, nil when refused
---@return string[]? rest the words with the board named off, nil when refused
---@return dev.cmd.board.Result? refused the usage error or failure, set when home is nil
local function on_board(backend, args)
    local named, prefix = split_board(args[1])
    if named then
        local home, why = other_home(backend, named)
        if not home then
            return nil, nil, failure(why)
        end
        return home, { prefix, table.unpack(args, 2) }
    end
    if args[2] ~= "--board" then
        return backend, args
    end
    if not args[3] then
        return nil, nil, usage("The `--board` flag needs a board name.")
    end
    local home, why = other_home(backend, args[3])
    if not home then
        return nil, nil, failure(why)
    end
    return home, { args[1], table.unpack(args, 4) }
end

---Refuse a card given as BOARD:PREFIX to a command that only works on this board.
---@param word string? the card word
---@param command_name string the command's name
---@return dev.cmd.board.Result? refused the failure naming the board, nil when the card is on this board
local function foreign_refusal(word, command_name)
    local named = split_board(word)
    if not named then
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
---@param backend core.Backend the board
---@param card core.Card the card
---@param column string the column it moves to
---@param kids {done: integer, total: integer}? the epic's children from its task read
---@return dev.cmd.board.Result? err the refusal, nil when the move is allowed
local function children_refusal(backend, card, column, kids)
    local unfinished = core.open_children(kids)
    if unfinished == 0 or card.column == column then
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
end

---Refuse a move into a column when Pomb sent the card's outcomes in a form dev cannot read.
---@param card core.Card the card
---@param column string the column name the refusal names
---@return dev.cmd.board.Result? err the refusal, nil when the outcomes are readable
local function unreadable_refusal(card, column)
    if card.outcomes_unreadable then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " cannot move to "
                .. column
                .. ". Its outcomes cannot be read from Pomb. They cannot be checked."
        )
    end
end

---Refuse a move to Done that the card's outcomes do not allow.
---@param card core.Card the card
---@param column string the board's Done column name the refusal names
---@return dev.cmd.board.Result? err the refusal, nil when every outcome is ticked
local function done_refusal(card, column)
    local id: string = card.id:sub(1, core.MIN_PREFIX)
    local unreadable = unreadable_refusal(card, column)
    if unreadable then
        return unqueued(unreadable)
    end
    if core.children_closed(card.epic) then
        return nil
    end
    local open = {}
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
---@param backend dev.cmd.board.Backend the board
---@param card core.Card the card being moved
---@param column string the board's Done column name the refusal names
---@return dev.cmd.board.Result? err the refusal, nil when no row of the newest record failed
local function no_change_check_refusal(backend, card, column)
    local id: string = card.id:sub(1, core.MIN_PREFIX)
    local comments, why = backend:comments(card.id)
    if not comments then
        return unqueued(failure(why))
    end
    local latest
    for _, comment in ipairs(comments) do
        local record = check.parse(comment.body)
        if record and record.mode ~= check.Mode.EXPECT_FAIL then
            latest = record
        end
    end
    local bad = {}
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
---@param stages core.Stages the board's columns
---@param card core.Card the card being moved
---@param column string the column it moves to
---@return dev.cmd.board.Result? err the refusal, nil when the move keeps the stage order
local function skipped_refusal(stages, card, column)
    if card.column == column then
        return nil
    end
    local first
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

---Name the route that closes a card which lands nothing.
---@param card the card being moved
---@return the no-change sentence both refusals print
local function no_change_route(card)
    return `To close a card that lands nothing, run \`dev board label {card.id:sub(
        1,
        core.MIN_PREFIX
    )} +{core.NO_CHANGE}\`, then move it to Done.`
end

---Say whether a card's notes tie it to a commit, by a land note or a check record.
---@param comments the card's comments
---@return true when a land note or a check record at a commit exists
local function tied_to_commit(comments)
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
---@param backend core.Backend the board
---@param card core.Card the card being moved
---@param column string the column it moves to
---@param opts how to read the commit
---@return dev.cmd.board.Result? err the refusal, nil when the card is proven or the project has no version control to prove it against
local function proof_refusal(backend, card, column, opts)
    local root = backend.root
    local read = opts and opts.state or root and vcs.backend(root) and land.state
    if not root or not read then
        return nil
    end
    local problems = {}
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
                line ..= " " .. no_change_route(card)
            end
            problems[#problems + 1] = line
        end
    else
        if why == land.EMPTY then
            problems[1] = `{why} {no_change_route(card)}`
        else
            problems[1] = command.vcs_sentence(why, root)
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
---@param card core.Card the card
---@param flag string? the ticker name given with the flag
---@return dev.cmd.board.Result? err the refusal, nil when the tick may go on
---@return string? ticker the ticker name, set when the tick may go on
local function tick_refused(card, flag)
    if not card.claimant and not flag then
        return nil
    end
    local ticker, why = agent_name(flag)
    if why then
        return why
    end
    if not card.claimant then
        return nil, ticker
    end
    if not ticker then
        return usage(
            "Ticking an outcome on a claimed card needs the ticker's name. Pass it with `"
                .. AS_FLAG
                .. " NAME`, or set DEV_AGENT."
        )
    end
    if ticker == card.claimant then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " is claimed by "
                .. ticker
                .. ". Its claimant cannot tick its outcomes."
        )
    end
    return nil, ticker
end

---Read the role segment of an agent name.
---@param name string the agent name
---@return string? role the segment after the first slash, nil when the name has none
local function role_of(name)
    return name:match("^[^/]*/([^/]*)")
end

---Check whether a name is the lead or carries no role at a terminal.
---@param name string the agent name
---@param interactive boolean? whether stdin is a terminal, nil to read it
---@return boolean lead true when the name may run lead-only commands
local function is_lead(name, interactive)
    if not name:find("/", 1, true) then
        if interactive == nil then
            return os.isatty(0)
        end
        return interactive
    end
    return role_of(name) == "lead"
end

---Check whether a name has a reviewing role, which is a review kind followed by `-reviewer`.
---@param name string the agent name
---@return boolean reviewer true for the reviewer of one of the review kinds
local function is_reviewer(name)
    local role = role_of(name)
    for _, kind in ipairs(review.KINDS) do
        if role == kind .. "-reviewer" then
            return true
        end
    end
    return false
end

---Check whether a name has the verifier role.
---@param name string the agent name
---@return boolean verifier true for the verifier
local function is_verifier(name)
    return role_of(name) == "verifier"
end

---Check whether a name has a role that edits a card without building it.
---@param name string the agent name
---@return boolean edits true for the lead and planner roles
local function edits_without_building(name)
    local role = role_of(name)
    return role == "lead" or role == "planner"
end

---Refuse a change to a claimed card by an agent that claimed it now or before, or is not the lead.
---@param backend core.Backend the board
---@param card core.Card the card
---@param opts {what: string, as: string?} the change refused and the name given with the flag
---@return dev.cmd.board.Result? err the refusal, nil when the caller may change the card
local function claimant_refused(backend, card, opts)
    local names = {}
    local given, env = opts.as, os.getenv("DEV_AGENT")
    if given and given:find("/", 1, true) then
        names[#names + 1] = given
    end
    if env and env:find("/", 1, true) then
        names[#names + 1] = env
    end
    local held_by_other = card.claimant and not is_lead(env or "")
    if #names == 0 and not held_by_other then
        return nil
    end
    local past, why = backend:comments(card.id)
    if not past then
        return failure(why)
    end
    for _, name in ipairs(names) do
        if
            name == card.claimant
            or (not edits_without_building(name) and core.worked(past, name))
        then
            return failure(
                "Card "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. (name == card.claimant and " is" or " was")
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
    if held_by_other then
        return failure(
            "Card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. " is claimed by "
                .. card.claimant
                .. ". Only the lead may "
                .. opts.what
                .. " while it is claimed. Move the card to Backlog or ask the lead."
        )
    end
end

export type Refusal = "not_lead"
local Refusal = { NOT_LEAD = "not_lead" }

---Refuse a lead-only command run under another agent name.
---@return `NOT_LEAD` when the caller is not a lead, nil otherwise
local function delete_refusal()
    if not is_lead(os.getenv("DEV_AGENT") or "") then
        return Refusal.NOT_LEAD
    end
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
---@param backend core.Backend the board
---@param card core.Card the card
---@param opts {holds: (fun(root: string, commit: string, rev: string): boolean)?}? `holds` reads the ancestry, `land.holds` when nil
---@return boolean landed true when trunk holds the landed commit
local function landed_on_trunk(backend, card, opts)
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

M.landed_on_trunk = landed_on_trunk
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
M.claimant_refused = claimant_refused
M.is_lead = is_lead
M.is_reviewer = is_reviewer
M.is_verifier = is_verifier
M.delete_refusal = delete_refusal
M.Refusal = Refusal

return M
