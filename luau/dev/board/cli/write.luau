--!strict
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local os = require("@dev/os")
local outcome_lock = require("@dev/board/outcome_lock")
local runner = require("@dev/board/runner")
local shape = require("@dev/shape")
local text = require("@dev/text")

---The subcommands that write a card's text, size, labels, outcomes and checks.
local M = {}

local EDIT_FLAG = "--edit"
local DELETE_FLAG = "--delete"
local KIND_FLAG = "--kind"
local REASON_FLAG = "--reason"
local CONVERT_FLAG = "--convert"
local AS_FLAG = guards.AS_FLAG
local CONVERT_MODE = "convert"
local MULTI_TEXT_USAGE = "The outcome text is more than one argument. "
    .. "Quote the outcome as one argument and run outcome once per outcome."
local NEEDS_OUTCOME_USAGE = "Needs a card and the outcome text, or --rename N TEXT --reason TEXT, "
    .. "--tick N, --untick N, --delete N --reason TEXT or --convert."
local usage = guards.usage
local failure = guards.failure
local unqueued = guards.unqueued
local index_of = text.index_of
local stages_of = common.stages_of
local listed = common.listed
local home_of = common.home_of
local find_card = common.find_card
local other_card = common.other_card
local link_suffix = common.link_suffix
local named_column = common.named_column
local named_lane = common.named_lane
local named_field_problem = common.named_field_problem
local plain = common.plain
local sized = common.sized
local unready = common.unready
local missing_flags = common.missing_flags
local owner_holds = runner.owner_holds

type Result = common.Result

---Whether the parsed flags of `add` held the `--id-only` switch.
type AddHeld = {
    ---whether only the new card id is printed
    id_only: boolean?,
}

type LabelEdit = {
    ---whether the label is added, false when it is removed
    add: boolean,
    ---the label
    word: string,
}

---The fields `convert_outcomes` reads from the outcome call.
type ConvertOpts = {
    ---the claim fence the writes are checked against
    fence: number?,
    ---the ticker name given with `--as`
    flag: string?,
}

---The forms an outcome command takes
local OutcomeMode = {
    ADD = "add",
    RENAME = "rename",
    TICK = "tick",
    UNTICK = "untick",
    DELETE = "delete",
}

---Outcome flags mapped to their modes
local OUTCOME_FLAGS: { [string]: string } = {
    ["--rename"] = OutcomeMode.RENAME,
    ["--tick"] = OutcomeMode.TICK,
    ["--untick"] = OutcomeMode.UNTICK,
    [DELETE_FLAG] = OutcomeMode.DELETE,
}

---Past-tense word reported for each outcome mode
local OUTCOME_SAID: { [string]: string } = {
    [OutcomeMode.DELETE] = "deleted",
    [OutcomeMode.RENAME] = "reworded",
    [OutcomeMode.TICK] = "ticked",
    [OutcomeMode.UNTICK] = "unticked",
}

---Link a new card as blocked by each blocker, and name the first link that fails.
---@param backend the board the card is on
---@param card the card just added
---@param blockers the cards that block it
---@return refused the failure, nil when every link is made
local function link_blockers(
    backend: core.Backend,
    card: core.Card,
    blockers: { core.Card }
): Result?
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    for linked, blocker in ipairs(blockers) do
        local ok, why = backend:link(card.id, core.LinkKind.BLOCKED_BY, blocker.id)
        if not ok then
            local blocker_prefix = blocker.id:sub(1, core.MIN_PREFIX)
            return {
                message = `{card_prefix} was added to {card.column} but its blocked_by link to {blocker_prefix} was not. {linked - 1} of {#blockers} links were made before it. Reason: {why}.`,
                code = guards.FAILURE,
                unqueued = true,
            }
        end
    end
    return nil
end

---Write the prose warnings for text just written, each ending with a note that the write happened.
---@param findings the bare warning lines from the board library
---@return warnings one line per finding
local function written_warnings(findings: { string }): { string }
    local lines: { string } = {}
    for _, line in ipairs(findings) do
        lines[#lines + 1] = `{line} The write still went through.`
    end
    return lines
end

---The words a title comparison leaves out, which too many titles share.
local COMMON_WORDS: { [string]: boolean } = {}
for _, word in ipairs({
    "a",
    "an",
    "the",
    "of",
    "to",
    "in",
    "on",
    "for",
    "and",
    "or",
    "with",
    "by",
    "is",
    "are",
    "be",
    "as",
    "at",
    "it",
    "its",
    "from",
    "that",
    "this",
    "into",
    "when",
    "which",
    "dev",
    "board",
    "card",
}) do
    COMMON_WORDS[word] = true
end

---The files fields name these basenames and folder in every card, so a shared one means nothing.
local UNCOUNTED_FILES: { [string]: boolean } = {
    ["README.md"] = true,
    ["CLAUDE.md"] = true,
    ["AGENTS.md"] = true,
}
local UNCOUNTED_FOLDER = "docs/"

---Split a title into its set of lowercase words, with a trailing plural s cut and the common words
---left out.
---@param title the card title
---@return words the set of words
local function title_words(title: string): { [string]: boolean }
    local words: { [string]: boolean } = {}
    for word in title:lower():gmatch("%w+") do
        if
            not COMMON_WORDS[word]
            and #word > 3
            and word:sub(-1) == "s"
            and word:sub(-2) ~= "ss"
        then
            word = word:sub(1, -2)
        end
        if not COMMON_WORDS[word] then
            words[word] = true
        end
    end
    return words
end

---Tell whether two titles are close: the same words, or at least two shared words that make up half
---of the words of both titles together.
---@param left the word set of one title
---@param right the word set of the other
---@return close whether the titles are close
local function titles_close(left: { [string]: boolean }, right: { [string]: boolean }): boolean
    local shared, in_left, in_right = 0, 0, 0
    for word in pairs(left) do
        in_left += 1
        if right[word] then
            shared += 1
        end
    end
    for _ in pairs(right) do
        in_right += 1
    end
    if shared == 0 then
        return false
    end
    if shared == in_left and shared == in_right then
        return true
    end
    return shared >= 2 and shared * 4 >= in_left + in_right
end

---Name the open cards whose title is close to a new card's title.
---@param backend the board
---@param card the card just added
---@return warnings one line per close open card
local function close_titles(backend: core.Backend, card: core.Card): { string }
    local open = backend:cards({ open = true })
    local lines: { string } = {}
    if not open then
        return lines
    end
    local mine = title_words(card.name)
    for _, other in ipairs(open) do
        if
            other.id ~= card.id
            and not other.done
            and titles_close(mine, title_words(other.name))
        then
            lines[#lines + 1] =
                `Card {other.id:sub(1, core.MIN_PREFIX)} in {other.column} is open and has a close title: {other.name}.`
        end
    end
    return lines
end

---Tell whether a path of a files field counts for the shared-file warning.
---@param path the path
---@return counted false for a docs path and the top-level pointer files
local function counted_file(path: string): boolean
    return not UNCOUNTED_FILES[path:match("[^/]+$") or path]
        and path:sub(1, #UNCOUNTED_FOLDER) ~= UNCOUNTED_FOLDER
end

---Name the open cards whose files field lists a path the given card just recorded, never refusing.
---@param backend the board
---@param word the card the paths were recorded on, an id prefix
---@param paths the paths recorded
---@return warnings one line per path and open card
function M.shared_files(backend: core.Backend, word: string, paths: { string }): { string }
    local lines: { string } = {}
    local mine: { string } = {}
    for _, path in ipairs(paths) do
        if counted_file(path) then
            mine[#mine + 1] = path
        end
    end
    if #mine == 0 then
        return lines
    end
    local cards = backend:cards()
    if not cards then
        return lines
    end
    local card = core.resolve(cards, word)
    if not card then
        return lines
    end
    for _, other in ipairs(cards) do
        if other.id ~= card.id and not other.done then
            for _, pair in ipairs(core.file_overlaps(mine, other.files or {})) do
                local prefix = other.id:sub(1, core.MIN_PREFIX)
                lines[#lines + 1] =
                    `Card {prefix} in {other.column} is open and lists {pair.theirs}, which overlaps {pair.mine}.`
            end
        end
    end
    return lines
end

---Check that the caller may set the trunk-blocker label by hand, and read the reason it gives.
---@param opts the parsed flags, `reason`
---@return refusal the refusal, nil when the caller is a lead who gave a reason
---@return reason the reason to post, nil on a refusal
local function trunk_blocker_reason(opts: command.Opts): (Result?, string?)
    if not guards.is_lead(os.getenv("DEV_AGENT") or "") then
        return failure(
            `Dev sets the {core.TRUNK_BLOCKER} label on a red trunk run, `
                .. "and a lead may set it by hand with --reason TEXT."
        ),
            nil
    end
    local reason = shape.text(opts.reason)
    if reason == nil or reason:find("^%s*$") then
        return usage(`Needs --reason TEXT, why the card is a {core.TRUNK_BLOCKER}.`), nil
    end
    return nil, reason
end

---Word the decision note that records why a lead set the trunk-blocker label.
---@param reason the reason the lead gave
---@return note the note text
local function trunk_blocker_note(reason: string): string
    local agent = os.getenv("DEV_AGENT") or ""
    local who = if agent:find("/", 1, true) then agent else "the owner"
    return `{who} sets the {core.TRUNK_BLOCKER} label on this card, reason: {reason}`
end

---Add a card, and record in `held` whether the parsed flags hold the --id-only switch.
---@param backend the board to add the card to
---@param opts the parsed flags of `add`
---@param args the parsed arguments of `add`
---@param held where the --id-only switch is recorded
---@param by_dev whether dev files the card itself, which skips the trunk-blocker refusal
---@return result the outcome of the add
local function add_card(
    backend: core.Backend,
    opts: command.Opts,
    args: command.Args,
    held: AddHeld,
    by_dev: boolean
): Result
    -- Read the name, the board and the description sections of the card
    local name = shape.text(args.name)
    if not name or not name:find("%S") then
        return usage("Needs a card name.")
    end
    local id_only = opts.id_only == true
    held.id_only = id_only
    local board_word = shape.text(opts.board)
    if board_word then
        local home, why = guards.other_home(backend, board_word)
        if not home then
            return failure(why)
        end
        backend = home
    end
    local problem = shape.text(opts.problem)
    local out_of_scope = shape.text(opts.out_of_scope)
    local source = shape.text(opts.source)
    local given = shape.text(opts.description)
    local epic = opts.epic == true
    local change: string? = nil
    local changes = listed(opts.change)
    if changes then
        local lines: { string } = {}
        for i, line in ipairs(changes) do
            local line_text = line:match("^%s*(.-)%s*$") or line
            lines[i] = if line_text:find("^%- ") then line_text else `- {line_text}`
        end
        change = table.concat(lines, "\n")
    end
    local sectioned = problem ~= nil or change ~= nil or out_of_scope ~= nil or source ~= nil
    if sectioned and given then
        return usage(
            "The --description flag holds the whole text, "
                .. "so it cannot go with --problem, --change, --out-of-scope or --source."
        )
    end
    local labels: { string }? = nil
    for _, label in ipairs(listed(opts.label) or {}) do
        local ok, err = plain(label)
        if not ok then
            return err or failure(nil)
        end
        local denied = require("@dev/standalone").label_problem(label)
        if denied then
            return failure(denied)
        end
        local kept = labels or {}
        labels = kept
        if not index_of(kept, label) then
            kept[#kept + 1] = label
        end
    end

    -- Refuse the trunk-blocker label from a name that is not a lead, and read a lead's reason
    local blocker_reason: string? = nil
    if index_of(labels or {}, core.TRUNK_BLOCKER) and not by_dev then
        local refusal, given = trunk_blocker_reason(opts)
        if refusal then
            return refusal
        end
        blocker_reason = given
    elseif shape.text(opts.reason) ~= nil then
        return usage(`The --reason flag goes only with --label {core.TRUNK_BLOCKER}.`)
    end
    local checks: { string } = {}
    for _, run in ipairs(listed(opts.checks) or {}) do
        if not run:find("%S") then
            return usage("The --checks flag needs a command.")
        end
        checks[#checks + 1] = run
    end
    local refused_row = guards.row_refusal(checks, backend.root)
    if refused_row then
        return refused_row
    end
    local outcomes: { string } = {}
    for _, item in ipairs(listed(opts.done_when) or {}) do
        if not item:find("%S") then
            return usage("The --done-when flag needs the outcome.")
        end
        outcomes[#outcomes + 1] = item
    end
    if #outcomes > core.MAX_OUTCOMES then
        return usage(`A card has at most {core.MAX_OUTCOMES} --done-when outcomes.`)
    end
    local color: string? = nil
    local size_word = shape.text(opts.size)
    if size_word then
        local named, err = sized(size_word)
        if not named then
            return err or failure(nil)
        end
        color = named
    end
    local stages = stages_of(backend)
    local column = stages.backlog
    local column_word = shape.text(opts.column)
    if column_word then
        local named, err = named_column(backend, column_word)
        if not named then
            return err or failure(nil)
        end
        column = named
    end

    -- Keep every filing on the roadmap board to its Icebox unless a person ranks it
    local ranked_refusal, ranked =
        guards.roadmap_refusal(backend, { kind = "add", column = column_word })
    if ranked_refusal then
        return ranked_refusal
    end
    if ranked and not column_word and not guards.is_person(os.getenv("DEV_AGENT") or "") then
        column = stages.icebox
    end
    if shape.text(opts.from) and column ~= stages.backlog and column ~= stages.icebox then
        return usage(
            `A card filed with --from enters {stages.backlog}, `
                .. `so drop --column or name {stages.backlog} or {stages.icebox}.`
        )
    end
    if column == stages.ready and not index_of(labels or {}, core.TRUNK_BLOCKER) then
        local agent = os.getenv("DEV_AGENT") or ""
        if not (guards.is_lead(agent) or guards.edits_without_building(agent)) then
            local role = guards.role_of(agent)
            local named_role = if role then `the role {role}` else "a caller with no role"
            return usage(
                `Only a planner or lead may file into {stages.ready}, `
                    .. `and {named_role} is not one. Add the card to {stages.backlog}.`
            )
        end
    end
    local lane: string? = nil
    local lane_word = shape.text(opts.lane)
    if lane_word then
        local named, err = named_lane(backend, lane_word)
        if not named then
            return err or failure(nil)
        end
        lane = named
    end
    if
        index_of(labels or {}, core.NEEDS_HUMAN)
        and column ~= stages.blocked
        and column ~= stages.icebox
    then
        return usage(
            `The {core.NEEDS_HUMAN} label lives only in Blocked or Icebox, so add the card there with --column.`
        )
    end
    if column == stages.ready and unready(color) then
        return usage(
            "A card must be sized 1, 2 or 3 before it enters Ready, "
                .. "so add it with --size or to Backlog."
        )
    end
    local description = given
    if sectioned then
        description = core.compose(problem, change, out_of_scope, source)
    elseif column ~= stages.icebox then
        description = core.scaffold(description)
    end
    if column ~= stages.icebox and column ~= stages.ready then
        local missing = core.unplanned({
            color = color,
            description = description,
            outcomes = #outcomes,
            need_outcomes = true,
            children = 0,
            epic = epic,
        })
        if #missing > 0 then
            local flags = missing_flags(missing)
            local remedy = `Add it to {stages.icebox} or fix what it lacks.`
            if #flags > 0 then
                remedy = `Pass {table.concat(flags, ", ")}, or add it to {stages.icebox}.`
            end
            local lacks = table.concat(missing, ", ")
            return usage(
                `A card outside {stages.icebox} needs a size, card format v4 and Done when outcomes, and this one lacks {lacks}. {remedy}`
            )
        end
    end
    if column == stages.ready then
        local missing = core.missing(description, #outcomes, 0, epic)
        if #missing > 0 then
            local lacks = table.concat(missing, ", ")
            return usage(
                `A card needs card format v4 before it enters Ready, and this one lacks {lacks}. Add it to Backlog or pass --problem, --change, --out-of-scope and --done-when.`
            )
        end
    end
    if #checks > 0 or column == stages.ready then
        local why, err = named_field_problem(backend, core.CHECKS_FIELD)
        if err then
            return err
        end
        if why then
            return usage(why)
        end
        if #checks == 0 then
            return usage("A card needs a checks row before it enters Ready. Pass --checks CMD.")
        end
    end
    if column == stages.ready and not epic then
        local unnamed = core.unnamed_checks(outcomes, checks)
        if #unnamed > 0 then
            local lacking = table.concat(unnamed, ", ")
            return usage(
                `An outcome needs a deciding check before the card enters Ready. These outcomes lack one: {lacking}. End each with {core.CHECK_OPEN}ROW) naming part of a checks row, or with {core.JUDGEMENT}.`
            )
        end
        local judged = core.judgement_outcomes(outcomes)
        if
            #judged > 1
            and not index_of(labels or {}, core.NO_CHANGE)
            and not index_of(labels or {}, core.TRUNK_BLOCKER)
            and not index_of(labels or {}, core.RUN)
        then
            local listing = table.concat(judged, ", ")
            return usage(
                `A card has {#judged} outcomes that end in {core.JUDGEMENT}, which no check can fail, and cannot enter Ready. These outcomes are judged: {listing}. End all but one with {core.CHECK_OPEN}ROW) naming part of a checks row, or label the card {core.NO_CHANGE}.`
            )
        end
    end
    local blockers: { core.Card } = {}
    local seen: { [string]: boolean } = {}
    for _, word in ipairs(listed(opts.blocked_by) or {}) do
        local blocker, _, err = other_card(backend, word)
        if not blocker then
            return err or failure(nil)
        end
        if not seen[blocker.id] then
            seen[blocker.id] = true
            blockers[#blockers + 1] = blocker
        end
    end
    local origin: core.Card? = nil
    local from_word = shape.text(opts.from)
    if from_word then
        local found, _, err = other_card(backend, from_word)
        if not found then
            return err or failure(nil)
        end
        origin = found
    end
    local position: number? = nil
    local top = opts.top == true
    local before_word = shape.text(opts.before)
    local after_word = shape.text(opts.after)
    local anchor_word = before_word or after_word
    if top or anchor_word then
        if
            (if top then 1 else 0)
                + (if before_word then 1 else 0)
                + (if after_word then 1 else 0)
            > 1
        then
            return usage("Give only one of --top, --before and --after. Each places the card once.")
        end
        local place = 0
        if anchor_word then
            local cards, why = backend:cards({ summary = true })
            if not cards then
                return failure(why)
            end
            local anchor, anchor_why = core.resolve(cards, anchor_word)
            if not anchor then
                return failure(anchor_why)
            end
            local anchor_prefix = anchor.id:sub(1, core.MIN_PREFIX)
            if anchor.column ~= column then
                return usage(
                    `Card {anchor_prefix} is in {anchor.column}. The new card goes to {column}.`
                )
            end
            if lane and anchor.lane ~= lane then
                return usage(
                    `Card {anchor_prefix} is in lane {anchor.lane or "none"}. The new card goes to lane {lane}.`
                )
            end
            lane = lane or anchor.lane
            for _, other in ipairs(cards) do
                if other.column == column and other.lane == anchor.lane then
                    place += 1
                end
                if other.id == anchor.id then
                    break
                end
            end
            if before_word then
                place -= 1
            end
        end
        position = place
    end
    local card, message = backend:add(name, column, {
        description = description,
        color = color,
        labels = labels,
        checks = checks,
        outcomes = outcomes,
        epic = epic or nil,
        lane = lane,
    })
    if not card then
        return failure(message)
    end
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    if blocker_reason then
        local ok, why = backend:note(
            card.id,
            trunk_blocker_note(blocker_reason),
            nil,
            { kind = core.NoteKind.DECISION }
        )
        if not ok then
            return {
                message = `{card_prefix} was added to {card.column} with the `
                    .. `{core.TRUNK_BLOCKER} label but its reason note was not posted: {why}`,
                code = guards.FAILURE,
                unqueued = true,
            }
        end
    end
    local refused = link_blockers(backend, card, blockers)
    if refused then
        return refused
    end
    if origin and not seen[origin.id] then
        local ok, why = backend:link(card.id, core.LinkKind.RELATED, origin.id)
        if not ok then
            local origin_prefix = origin.id:sub(1, core.MIN_PREFIX)
            return {
                message = `{card_prefix} was added to {card.column} but its related link to {origin_prefix} was not: {why}`,
                code = guards.FAILURE,
                unqueued = true,
            }
        end
    end
    if position then
        local ok, why, reason = backend:move(card.id, card.column, { position = position })
        if not ok then
            local refusal = core.move_refusal(reason, why, card.column)
            return {
                message = `Card {card_prefix} was added to {card.column} but not placed. {refusal}`,
                code = guards.FAILURE,
                unqueued = true,
            }
        end
    end
    local prose: string? = given
    if prose == nil and sectioned then
        prose = description
    end
    if #outcomes > 0 then
        prose = `{prose or ""}\n## Done when\n{table.concat(outcomes, "\n")}`
    end
    local warnings = written_warnings(core.prose_warnings(prose))
    for _, line in ipairs(close_titles(backend, card)) do
        warnings[#warnings + 1] = line
    end
    if index_of(labels or {}, core.NEEDS_HUMAN) then
        warnings[#warnings + 1] = `Card {card_prefix} carries {core.NEEDS_HUMAN}`
            .. " with no open question for the owner to answer."
            .. " Run `dev board ask CARD --question TEXT --choice COLUMN=LABEL...` to post one."
    end
    local output = if id_only
        then card.id
        else `added {card_prefix} {card.column}{link_suffix(backend, card)}`
    return { output = output, warnings = warnings }
end

---Add a card to the board, on behalf of the caller or of dev itself.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@param by_dev whether dev files the card itself
---@return result the id of the new card, or the refusal
local function add_as(
    backend: core.Backend,
    opts: command.Opts,
    args: command.Args,
    by_dev: boolean
): Result
    local held: AddHeld = {}
    local result = add_card(backend, opts, args, held, by_dev)
    if held.id_only and result.message then
        return unqueued(result)
    end
    return result
end

---Add a card to the board.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the id of the new card, or the refusal
function M.add(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    return add_as(backend, opts, args, false)
end

---Add a card the way dev files one itself, which may carry the trunk-blocker label with no reason.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the id of the new card, or the refusal
function M.add_by_dev(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    return add_as(backend, opts, args, true)
end

---Find the comment of a card that a word names.
---@param backend the board
---@param card the card
---@param word the comment word, an id prefix
---@return comment the comment, nil when refused
---@return refused the failure
local function find_comment(
    backend: core.Backend,
    card: core.Card,
    word: string
): (core.Comment?, Result?)
    local list, message = backend:comments(card.id)
    if not list then
        return nil, failure(message)
    end
    local comment, why = core.resolve(list, word, "comment")
    if not comment then
        return nil, failure(why)
    end
    return comment, nil
end

---Report a comment of a card as changed.
---@param verb_word the past-tense verb
---@param card the card
---@param comment the comment
---@return result the line naming the card and the comment
local function changed(verb_word: string, card: core.Card, comment: core.Comment): Result
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    return { output = `{verb_word} {card_prefix} {comment.id:sub(1, core.MIN_PREFIX)}` }
end

---Replace the text of one of the caller's own comments.
---@param backend the board the card is on
---@param comment_word the comment to edit
---@param card_word the card
---@param words the new text, one word each
---@return result the line naming the comment, or the refusal
local function edit_note(
    backend: core.Backend,
    comment_word: string,
    card_word: string?,
    words: { string }
): Result
    if #words < 1 or not card_word then
        return usage(`The {EDIT_FLAG} flag needs a comment and the new text.`)
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local comment, why = find_comment(backend, card, comment_word)
    if not comment then
        return why or failure(nil)
    end
    local edit_text = table.concat(words, " ")
    if core.reserved(comment.body) or core.reserved(edit_text) then
        return failure(common.RESERVED_NOTE)
    end
    local ok, message = backend:edit_note(card.id, comment.id, edit_text)
    if not ok then
        return failure(message)
    end
    return changed("edited", card, comment)
end

---Delete one of the caller's own comments.
---@param backend the board the card is on
---@param comment_word the comment to delete
---@param card_word the card
---@param words the words after the card, which a delete takes none of
---@return result the line naming the comment, or the refusal
local function delete_note(
    backend: core.Backend,
    comment_word: string,
    card_word: string?,
    words: { string }
): Result
    if not card_word then
        return usage(`The {DELETE_FLAG} flag needs a comment.`)
    end
    if #words > 0 then
        return usage(`Unknown argument {words[1]}.`)
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local comment, why = find_comment(backend, card, comment_word)
    if not comment then
        return why or failure(nil)
    end
    if core.reserved(comment.body) then
        return failure(common.RESERVED_NOTE)
    end
    local ok, message = backend:delete_note(card.id, comment.id)
    if not ok then
        return failure(message)
    end
    return changed("deleted", card, comment)
end

---Read the kind and the author of a note from the flags.
---@param opts the parsed flags of `note`
---@return note the kind and the author the flags name
---@return refused the usage error, nil when the flags are valid
local function note_opts(opts: command.Opts): (core.NoteOpts?, Result?)
    local note: core.NoteOpts = {}
    local kind_word = shape.text(opts.kind)
    if kind_word then
        local kind = kind_word:lower()
        note.kind = kind
        if kind == core.NoteKind.QUESTION then
            return nil,
                usage(
                    "Question is not a note kind. Ask the owner with "
                        .. "dev board ask CARD --question TEXT --choice COLUMN=LABEL "
                        .. "--recommend N --why TEXT."
                )
        end
        if not index_of(core.NOTE_KINDS, kind) then
            return nil,
                usage(
                    `Unknown kind {kind_word}. The kinds are {table.concat(core.NOTE_KINDS, ", ")}.`
                )
        end
    end
    local as_word = shape.text(opts.as)
    if as_word then
        local author = as_word:match("^%s*(.-)%s*$") or ""
        note.author = author
        if author == "" or author:find("%c") then
            return nil, usage(`The {AS_FLAG} flag needs a label with no control characters.`)
        end
        if #author > core.AUTHOR_CHARS then
            return nil, usage(`The {AS_FLAG} flag takes at most {core.AUTHOR_CHARS} characters.`)
        end
    end
    return note, nil
end

---Add, edit or delete a comment on a card.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the line naming the comment, or the refusal
function M.note(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local edit_word = shape.text(opts.edit)
    local delete_word = shape.text(opts.delete)
    if edit_word and delete_word then
        return usage(`The {EDIT_FLAG} flag cannot go with {DELETE_FLAG}.`)
    end
    local kind_word = shape.text(opts.kind)
    local as_word = shape.text(opts.as)
    if (edit_word or delete_word) and (kind_word or as_word) then
        local flag = if edit_word then EDIT_FLAG else DELETE_FLAG
        return usage(`The {flag} flag takes no {KIND_FLAG} or {AS_FLAG}.`)
    end
    local home, word, refused = home_of(backend, shape.text(args.card), shape.text(opts.board))
    if not home then
        return refused or failure(nil)
    end
    local words = shape.words(args.text)
    if edit_word then
        return edit_note(home, edit_word, word, words)
    elseif delete_word then
        return delete_note(home, delete_word, word, words)
    end
    if not word or #words < 1 then
        return usage("Needs a card and the note.")
    end
    local note, bad = note_opts(opts)
    if not note then
        return bad or failure(nil)
    end
    note.agent = true
    local card, err = find_card(home, word)
    if not card then
        return err or failure(nil)
    end
    local note_text = table.concat(words, " ")
    if core.reserved(note_text) then
        return failure(common.RESERVED_NOTE)
    end
    if core.mostly_ids(note_text) then
        return usage(
            "That note is mostly ids, hashes and paths. Write two or three sentences for a person."
        )
    end
    local held = claims.read(card.id)
    local ok, message = home:note(card.id, note_text, held and held.fence, note)
    if not ok then
        return failure(message)
    end
    return { output = `noted {card.id:sub(1, core.MIN_PREFIX)}` }
end

---Set the size of a card.
---@param backend the board
---@param _opts the parsed flags, which `size` has none of
---@param args the parsed arguments
---@return result the line naming the card and its size, or the refusal
function M.size(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    local size_word = shape.text(args.size)
    if not card_word or not size_word then
        return usage("Needs a card and a size.")
    end
    local color, err = sized(size_word)
    if not color then
        return err or failure(nil)
    end
    local card, found = find_card(backend, card_word)
    if not card then
        return found or failure(nil)
    end
    local stages = stages_of(backend)
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    if
        color == core.SIZES.unsized
        and (os.getenv("DEV_AGENT") or "") ~= ""
        and index_of(card.labels, core.NEEDS_HUMAN)
    then
        return failure(
            `Card {card_prefix} carries {core.NEEDS_HUMAN} and keeps the owner's size. Only the owner sets it unsized.`
        )
    end
    if color == core.SIZES.unsized and card.column ~= stages.icebox then
        return failure(
            `Card {card_prefix} is outside {stages.icebox} and keeps a size. Move it to {stages.icebox} first.`
        )
    end
    local held = claims.read(card.id)
    local ok, message = backend:set_size(card.id, color, held and held.fence)
    if not ok then
        return failure(message)
    end
    return { output = `sized {card_prefix} {size_word:lower()}` }
end

---Read the label changes, every addition first and then every removal.
---@param opts the parsed flags
---@param args the parsed arguments
---@return edits the changes in order
local function label_edits(opts: command.Opts, args: command.Args): { LabelEdit }
    local edits: { LabelEdit } = {}
    for _, arg in ipairs(shape.words(args.rest)) do
        edits[#edits + 1] = { add = true, word = (arg:gsub("^%+", "")) }
    end
    for _, word in ipairs(listed(opts.remove) or {}) do
        edits[#edits + 1] = { add = false, word = word }
    end
    return edits
end

---Add labels to a card and remove others.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the line naming the card and its labels, or the refusal
function M.label(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local edits = label_edits(opts, args)
    for _, change in ipairs(edits) do
        local ok, err = plain(change.word)
        if not ok then
            return err or failure(nil)
        end
    end
    local card_word = shape.text(args.card)
    if not card_word or #edits == 0 then
        return usage("Needs a card and one or more labels to add or --remove label.")
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    local labels: { string } = table.clone(card.labels)
    local blocker_reason: string? = nil
    for _, change in ipairs(edits) do
        if change.add and change.word == core.NEEDS_HUMAN then
            return failure(
                `Card {card_prefix} cannot take {core.NEEDS_HUMAN} by label. Pomb locks the card and refuses the question after it.`
                    .. " Run `dev board ask CARD --question TEXT --choice COLUMN=LABEL...` instead,"
                    .. " which posts the question and sets the label in one write."
            )
        end
        if change.add and change.word == core.TRUNK_BLOCKER then
            local refusal, given = trunk_blocker_reason(opts)
            if refusal then
                return refusal
            end
            blocker_reason = given
        end
        local denied = require("@dev/standalone").label_problem(change.word)
        if change.add and denied then
            return failure(denied)
        end
        local at = index_of(labels, change.word)
        if change.add and not at then
            labels[#labels + 1] = change.word
        elseif not change.add and at then
            table.remove(labels, at)
        end
    end
    if blocker_reason == nil and shape.text(opts.reason) ~= nil then
        return usage(`The --reason flag goes only with a {core.TRUNK_BLOCKER} label to add.`)
    end
    if table.concat(labels, "\0") ~= table.concat(card.labels, "\0") then
        local held = claims.read(card.id)
        local fence = held and held.fence
        local ok, message = backend:set_labels(card.id, labels, fence)
        if not ok then
            return failure(message)
        end

        -- Post the reason, and take the label off again when the note fails
        if blocker_reason then
            local noted, why = backend:note(
                card.id,
                trunk_blocker_note(blocker_reason),
                fence,
                { kind = core.NoteKind.DECISION }
            )
            if not noted then
                local restored, restore_why = backend:set_labels(card.id, card.labels, fence)
                local left = if restored
                    then ""
                    else ` The {core.TRUNK_BLOCKER} label stays on it. {restore_why}`
                return guards.unqueued(
                    failure(`The reason note of {card_prefix} was not posted. {why}{left}`)
                )
            end
        end
    end
    local shown = if #labels > 0 then table.concat(labels, ",") else "-"
    return { output = `labelled {card_prefix} {shown}` }
end

---Read an outcome number and check it names an outcome of the card.
---@param word the number as written
---@param count how many outcomes the card has
---@return the number, nil when refused
---@return the usage error or failure, nil when the number is accepted
local function outcome_number(word: string, count: number): (number?, Result?)
    local number = tonumber(word)
    if not number or not word:match("^%d+$") or number < 1 then
        return nil, usage(`Outcome numbers count from 1, not {word}.`)
    end
    if number > count then
        return nil,
            failure(
                `The card has {count} {if count == 1 then "outcome" else "outcomes"}. There is no outcome {number}.`
            )
    end
    return number, nil
end

---Name the form an outcome command takes from its flags.
---@param opts the parsed flags of `outcome`
---@return mode an `OutcomeMode`, or `convert`, nil when more than one form was given
local function outcome_mode(opts: command.Opts): string?
    local found: string? = nil
    for _, mode in ipairs({
        OutcomeMode.RENAME,
        OutcomeMode.TICK,
        OutcomeMode.UNTICK,
        OutcomeMode.DELETE,
    }) do
        if opts[mode] ~= nil then
            if found then
                return nil
            end
            found = mode
        end
    end
    if opts.convert then
        return if found == nil then CONVERT_MODE else nil
    end
    return found or OutcomeMode.ADD
end

---Refuse an outcome change on a card in a column the board locks.
---@param backend the board
---@param card the card whose outcomes change
---@param what the change, as the refusal names it
---@return refused the refusal, nil when the card's outcomes may change
local function outcomes_locked_refusal(
    backend: core.Backend,
    card: core.Card,
    what: string
): Result?
    local rows, why = backend:columns()
    if not rows then
        return unqueued(failure(`Cannot read the board's columns to check its outcome lock: {why}`))
    end
    local locked = outcome_lock.refusal(rows, card.column, what)
    if locked then
        return unqueued(failure(locked))
    end
    return nil
end

---Read the commit and change of the working copy a tick runs in, as `check` reads them.
---@param backend the board
---@return rev the working-copy commit and change, nil when they cannot be read
local function tick_rev(backend: core.Backend): core.TickRev?
    local root = backend.root
    if not root then
        return nil
    end
    local state = check.state(root)
    if not state then
        return nil
    end
    return { commit = state.commit, change = state.change }
end

---Turn the Done when checklist of a card into outcomes.
---@param backend the board
---@param card the card
---@param opts the claim fence and the ticker name
---@return result the line naming the card, or the refusal
local function convert_outcomes(backend: core.Backend, card: core.Card, opts: ConvertOpts): Result
    local fence = opts.fence
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if #card.outcomes > 0 then
        return { output = `Outcomes of card {prefix} are left alone. It already has outcomes.` }
    end
    local items, rest = core.split_checklist(card.description)
    if not items or not rest then
        return {
            output = `Outcomes of card {prefix} are left alone. It has no Done when checklist.`,
        }
    end
    local ticks = false
    for _, item in ipairs(items) do
        ticks = ticks or item.done
    end
    local refused: Result? = nil
    local ticker: string? = nil
    if ticks then
        refused = guards.human_tick_refused(card, opts.flag, nil)
        if not refused then
            refused, ticker = guards.tick_refused(card, opts.flag)
        end
        if not refused and ticker then
            for number, item in ipairs(items) do
                if item.done then
                    refused =
                        guards.tick_credential_refused(backend, card, ticker, tostring(number))
                    break
                end
            end
        end
    end
    if refused then
        return refused
    end
    for _, item in ipairs(items) do
        local ok, message = backend:add_outcome(card.id, item.name, fence)
        if not ok then
            return failure(message)
        end
    end
    local fresh, why = backend:card(card.id)
    if not fresh then
        return failure(why)
    end
    if #fresh.outcomes ~= #items then
        return failure("The outcomes were added but could not be read back to tick them.")
    end
    local rev = if ticker then tick_rev(backend) else nil
    for i, item in ipairs(items) do
        if not item.done then
            continue
        end
        local ok, message =
            backend:set_outcome(card.id, fresh.outcomes[i].id, { done = true }, fence)
        if not ok then
            return failure(message)
        end
        if ticker then
            ok, message = backend:note(
                card.id,
                core.tick_record(ticker, i, rev),
                fence,
                { kind = core.NoteKind.STATUS }
            )
            if not ok then
                return failure(message)
            end
        end
    end
    local ok, message = backend:set_description(card.id, rest, fence)
    if not ok then
        return failure(message)
    end
    return {
        output = `outcome {prefix} converted {#items} {if #items == 1
            then "outcome"
            else "outcomes"}`,
    }
end

---Say why the words after an outcome card look like a flag or a number in the wrong place.
---@param words the outcome text followed by the words after it
---@return refusal the usage text, nil when the words look like an outcome
local function misplaced_outcome_form(words: { string }): string?
    local first = words[1]
    if first:sub(1, 2) == "--" then
        local flag, value = first:match("^(%-%-[^=]+)=(.*)$")
        if flag then
            return `The outcome text starts with {first}. Write the flag as {flag} {value}.`
        end
        return `The outcome text starts with {first}, which is not an outcome flag.`
    end
    local number: string? = nil
    for _, word in ipairs(words) do
        if word:match("^%d+$") then
            number = number or word
        end
        local mode = OUTCOME_FLAGS[word]
        if mode or word == CONVERT_FLAG then
            if mode and number then
                return `Put the flag before the number: dev board outcome CARD {word} {number}.`
            end
            return `The outcome text holds the flag {word}, which goes right after the card.`
        end
    end
    local only = table.concat(words, " "):match("^%s*(%d+)%s*$")
    if only then
        return `The outcome text is only a number. To tick it use dev board outcome CARD --tick {only}.`
    end
    return nil
end

---Append, reword, tick, untick or delete an outcome of a card.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the line naming the outcome, or the refusal
function M.outcome(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local ticker_flag = shape.text(opts.as)
    local mode = outcome_mode(opts)
    if not mode then
        return usage(
            "Give one outcome form: the text, --rename N TEXT --reason TEXT, "
                .. "--tick N, --untick N, --delete N --reason TEXT or --convert."
        )
    end
    local card_word = shape.text(args.card)
    local foreign = guards.foreign_refusal(card_word, "outcome")
    if foreign then
        return foreign
    end
    local rest = listed(args.rest) or {}
    local given_text = shape.text(args.text)
    if not card_word or (mode == OutcomeMode.ADD and not given_text) then
        return usage(NEEDS_OUTCOME_USAGE)
    end
    local outcome_text = ""
    local word = ""
    local reason = ""
    if mode == CONVERT_MODE then
        if given_text then
            return usage(`The {CONVERT_FLAG} flag takes only the card.`)
        end
        local card, err = find_card(backend, card_word)
        if not card then
            return err or failure(nil)
        end
        local refused =
            guards.claimant_refused(backend, card, { what = "add its outcomes", as = ticker_flag })
        if refused then
            return refused
        end
        refused = outcomes_locked_refusal(backend, card, CONVERT_FLAG)
        if refused then
            return refused
        end
        local held = claims.read(card.id)
        return convert_outcomes(backend, card, { fence = held and held.fence, flag = ticker_flag })
    elseif mode == OutcomeMode.ADD then
        if not given_text then
            return usage(NEEDS_OUTCOME_USAGE)
        end
        local misplaced = misplaced_outcome_form({ given_text, table.unpack(rest) })
        if misplaced then
            return usage(misplaced)
        end
        if #rest > 0 then
            return usage(MULTI_TEXT_USAGE)
        end
        outcome_text = given_text
    elseif mode == OutcomeMode.RENAME then
        if not given_text then
            return usage("The --rename flag needs an outcome number and the new text.")
        end
        local reason_text = shape.text(opts.reason)
        if reason_text == nil then
            return usage(`The --rename flag needs {REASON_FLAG} TEXT.`)
        end
        if #rest > 0 then
            return usage(
                `The new text and the {REASON_FLAG} flag each take one argument. Quote an outcome or a reason of more than one word.`
            )
        end
        word = shape.text(opts.rename) or ""
        outcome_text = given_text
        reason = reason_text
        if not reason:find("%S") then
            return usage(`The {REASON_FLAG} flag needs the reason.`)
        end
    elseif mode == OutcomeMode.DELETE then
        local reason_text = shape.text(opts.reason)
        if reason_text == nil then
            return usage(`The {DELETE_FLAG} flag needs an outcome number and {REASON_FLAG} TEXT.`)
        end
        word = shape.text(opts.delete) or ""
        local words = { reason_text }
        if given_text then
            words[#words + 1] = given_text
        end
        for _, more in ipairs(rest) do
            words[#words + 1] = more
        end
        outcome_text = table.concat(words, " ")
        if not outcome_text:find("%S") then
            return usage(`The {REASON_FLAG} flag needs the reason.`)
        end
        if not guards.is_lead(os.getenv("DEV_AGENT") or "") then
            return failure(
                common.not_lead_message(
                    "deletes an outcome",
                    ", with the card, the number and the reason"
                )
            )
        end
    else
        if given_text then
            return usage(`The --{mode} flag needs one outcome number.`)
        end
        word = shape.text(opts[mode]) or ""
    end
    local carries_text = mode == OutcomeMode.ADD
        or mode == OutcomeMode.RENAME
        or mode == OutcomeMode.DELETE
    if carries_text and not outcome_text:find("%S") then
        return usage("The outcome text is empty.")
    end
    local card, found = find_card(backend, card_word)
    if not card then
        return found or failure(nil)
    end
    local ticker: string? = nil
    local noted_by: string? = nil
    if carries_text then
        local refused = guards.claimant_refused(
            backend,
            card,
            { what = `{mode} its outcomes`, as = ticker_flag }
        )
        if refused then
            return refused
        end
        refused = outcomes_locked_refusal(
            backend,
            card,
            if mode == OutcomeMode.ADD then "adding an outcome" else mode
        )
        if refused then
            return refused
        end
    elseif mode == OutcomeMode.TICK then
        local refused: Result? = nil
        refused, noted_by = guards.human_tick_refused(
            card,
            ticker_flag,
            shape.text(opts.reason),
            shape.text(opts.quote)
        )
        if refused then
            return refused
        end
        refused, ticker = guards.tick_refused(card, ticker_flag)
        if not refused and ticker then
            refused = guards.tick_credential_refused(backend, card, ticker, word)
        end
        if refused then
            return refused
        end
    end
    local held = claims.read(card.id)
    local fence = held and held.fence
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if mode == OutcomeMode.ADD then
        local ok, message = backend:add_outcome(card.id, outcome_text, fence)
        if not ok then
            return failure(message)
        end
        return {
            output = `outcome {prefix} {#card.outcomes + 1} added`,
            warnings = written_warnings(core.text_warnings(outcome_text)),
        }
    end
    local number, number_err = outcome_number(word, #card.outcomes)
    if not number then
        return number_err or failure(nil)
    end
    if mode == OutcomeMode.DELETE then
        local row = card.outcomes[number]
        local deleted_text = row.name
        local ok, message = backend:delete_outcome(card.id, row.id, fence)
        if not ok then
            return unqueued(failure(message))
        end
        local body = `Deleted outcome {number}: {deleted_text} Reason: {outcome_text}`
        ok, message = backend:note(card.id, body, fence, { kind = core.NoteKind.DECISION })
        if not ok then
            return unqueued(
                failure(
                    `Outcome {prefix} {number} was deleted, but the note failed. {message} Its text was "{deleted_text}". Its reason was "{outcome_text}".`
                )
            )
        end
        return { output = `outcome {prefix} {number} deleted` }
    end
    local fields: core.OutcomeFields = if mode == OutcomeMode.RENAME
        then { name = outcome_text }
        else { done = mode == OutcomeMode.TICK }
    local old_text = card.outcomes[number].name
    local cleared = mode == OutcomeMode.RENAME and card.outcomes[number].done == true
    if cleared then
        fields.done = false
    end
    local rev = if mode == OutcomeMode.TICK and ticker then tick_rev(backend) else nil
    local ok, message = backend:set_outcome(card.id, card.outcomes[number].id, fields, fence)
    if not ok then
        return failure(message)
    end
    if mode == OutcomeMode.TICK and ticker then
        ok, message = backend:note(
            card.id,
            core.tick_record(ticker, number, rev),
            fence,
            { kind = core.NoteKind.STATUS }
        )
        if not ok then
            return unqueued(
                failure(
                    `Outcome {prefix} {number} was ticked, but its tick record failed. {message}`
                )
            )
        end
    end
    if mode == OutcomeMode.TICK and noted_by then
        local quoted = card.action == "local-action"
        local words = if quoted then shape.text(opts.quote) else shape.text(opts.reason)
        local label = if quoted then "Owner's instruction" else "Reason"
        local body = `{noted_by} ticked outcome {number}. {label}: {words}`
        ok, message = backend:note(card.id, body, fence, { kind = core.NoteKind.DECISION })
        if not ok then
            return unqueued(
                failure(
                    `Outcome {prefix} {number} was ticked, but its note failed. {message} The note read "{body}".`
                )
            )
        end
    end
    if mode == OutcomeMode.RENAME then
        local body = `Renamed outcome {number} from: {old_text} to: {outcome_text} Reason: {reason}`
        if cleared then
            body = `{body} The tick was cleared.`
        end
        ok, message = backend:note(card.id, body, fence, { kind = core.NoteKind.DECISION })
        if not ok then
            return unqueued(
                failure(
                    `Outcome {prefix} {number} was renamed, but the note failed. {message} Its old text was "{old_text}". Its reason was "{reason}".`
                )
            )
        end
    end
    local said = `outcome {prefix} {number} {OUTCOME_SAID[mode]}`
    if cleared then
        said = `{said}, tick cleared`
    end
    if mode == OutcomeMode.TICK and ticker then
        said = `{said} by {ticker}`
    end
    local result: Result = { output = said }
    local stages = stages_of(backend)
    if mode == OutcomeMode.TICK and card.column == stages.review then
        local others_open = false
        for i, outcome in ipairs(card.outcomes) do
            others_open = others_open or (i ~= number and not outcome.done)
        end
        if not others_open then
            local moved, why, code = backend:move(card.id, stages.verify, { fence = fence })
            if not moved then
                local refusal = core.move_refusal(code, why, stages.verify)
                return failure(`{said}, but the move to Verify failed. {refusal}`)
            end
            result.output = `{said}\nmoved {prefix} to {stages.verify}`
        end
    end
    if mode == OutcomeMode.RENAME then
        result.warnings = written_warnings(core.text_warnings(outcome_text))
    end
    return result
end

---Replace the description of a card.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return result the line naming the card, or the refusal
function M.edit(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local home, word, refused = home_of(backend, shape.text(args.card), shape.text(opts.board))
    if not home then
        return refused or failure(nil)
    end
    backend = home
    local desc_text = shape.text(args.text)
    if not word or not desc_text then
        return usage("Needs a card and the new description.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held_back = owner_holds(card)
    if held_back then
        return held_back
    end
    local rendered = core.rendered_blocks(desc_text)
    if rendered then
        return failure(
            `The text holds the rendered line \`{rendered}\`. The outcomes and checks have their own commands, \`dev board outcome\` and \`dev board checks\`.`
        )
    end
    local card_prefix = card.id:sub(1, core.MIN_PREFIX)
    local icebox = stages_of(backend).icebox
    if card.column ~= icebox then
        local missing = core.backlog_missing(desc_text)
        if #missing > 0 then
            local lacks = table.concat(missing, ", ")
            return failure(
                `Card {card_prefix} is outside {icebox} and keeps card format v4. That text lacks {lacks}.`
            )
        end
    end
    local held = claims.read(card.id)
    local ok, message = backend:set_description(card.id, desc_text, held and held.fence)
    if not ok then
        return failure(message)
    end
    return {
        output = `edited {card_prefix}`,
        warnings = written_warnings(core.prose_warnings(desc_text)),
    }
end

---Replace the checks rows of a card.
---@param backend the board
---@param _opts the parsed flags, which `checks` has none of
---@param args the parsed arguments
---@return result the line naming the card and the row count, or the refusal
function M.checks(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local runs = shape.words(args.rows)
    local card_word = shape.text(args.card)
    if not card_word or #runs < 1 then
        return usage("Needs a card and one or more commands to run as its checks.")
    end
    for _, run in ipairs(runs) do
        if not run:find("%S") then
            return usage("A check needs a command.")
        end
    end
    local refused_row = guards.row_refusal(runs, backend.root)
    if refused_row then
        return refused_row
    end
    local found, err = find_card(backend, card_word)
    if not found then
        return err or failure(nil)
    end
    local refused = guards.claimant_refused(backend, found, { what = "change its checks" })
    if refused then
        return refused
    end
    local short, written = common.write_field(
        backend,
        card_word,
        core.CHECKS_FIELD,
        function(id: string, fence: number?)
            return backend:set_checks(id, runs, fence)
        end
    )
    if not short then
        return written or failure(nil)
    end
    return { output = `set checks {short}, {text.count(#runs, "row")}` }
end

return M
