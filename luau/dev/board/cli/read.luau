--!strict
local check = require("@dev/board/check")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local guards = require("@dev/board/guards")
local json = require("@dev/json")
local land = require("@dev/board/land")
local render = require("@dev/board/render")
local review = require("@dev/board/review")
local runner = require("@dev/board/runner")
local shape = require("@dev/shape")
local text = require("@dev/text")
local ui = require("@dev/ui")
local markdown = require("@dev/ui/markdown")

---The subcommands that only read the board.
local M = {}

local STAMP_CHARS = 16
local HUMAN_ACTOR = "human"
local MARKDOWN_WIDTH_COLS = 100
local usage = guards.usage
local failure = guards.failure
local stages_of = common.stages_of
local card_line = common.card_line
local link_suffix = common.link_suffix
local find_card = common.find_card
local home_of = common.home_of
local named_lane = common.named_lane
local named_column = common.named_column
local sized = common.sized

type Result = common.Result

type ChainHead = {
    ---the unblocked card that ends the chain
    head: core.Card,
    ---the Ready card the chain holds up
    start: core.Card,
}

---How `comment_lines` draws the comments.
export type CommentOpts = {
    ---whether every body line is printed
    whole: boolean?,
    ---the card's checks rows, which name each row of a `dev-check:` record
    checks: { string }?,
}

type AgeUnit = {
    ---the letter after the count
    suffix: string,
    ---how many seconds one unit holds
    seconds: number,
}

---Suffix and seconds for each age unit, largest first
local AGE_UNITS: { AgeUnit } = {
    { suffix = "d", seconds = 86400 },
    { suffix = "h", seconds = 3600 },
    { suffix = "m", seconds = 60 },
}

---List the cards of the board, one table row each.
---@param backend the board
---@param opts the flags of `ls`
---@param _args the named arguments, which `ls` has none of
---@param _now the clock, which `ls` does not read
---@param screen the terminal `ls` draws for, left nil for the plain lines
---@return result the listing
function M.ls(
    backend: core.Backend,
    opts: command.Opts,
    _args: command.Args,
    _now: number?,
    screen: ui.Context?
): Result
    local lane: string? = nil
    local lane_word = shape.text(opts.lane)
    if lane_word then
        local named, err = named_lane(backend, lane_word)
        if not named then
            return err or failure(nil)
        end
        lane = named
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
    local want: string? = nil
    local column_word = shape.text(opts.column)
    if column_word then
        local column, err = named_column(backend, column_word)
        if not column then
            return err or failure(nil)
        end
        want = column
    end
    local cards, message = backend:cards({
        skip_archived = lane == nil,
        column = want,
        open = want == nil,
    })
    if not cards then
        return failure(message)
    end
    local label_word = shape.text(opts.label)
    local shown_cards: { core.Card } = {}
    local stages = stages_of(backend)
    local holders, progress, lanes = false, false, false
    for _, card in ipairs(cards) do
        local shown = card.column == want or (not want and not card.done)
        if shown and label_word then
            shown = false
            for _, label in ipairs(card.labels) do
                shown = shown or label == label_word
            end
        end
        if shown and color then
            shown = core.has_color(card, color)
        end
        if shown and lane then
            shown = card.lane == lane
        end
        if shown then
            shown_cards[#shown_cards + 1] = card
            holders = holders or core.holder_text(card, stages) ~= nil
            progress = progress or #card.outcomes > 0
            lanes = lanes or card.lane ~= nil
        end
    end
    if #shown_cards == 0 then
        return { output = "No cards." }
    end
    if screen and screen.color then
        local lines = render.ls(screen, shown_cards, {
            holders = holders,
            lanes = lanes,
            grouped = opts.group == true,
            want = want,
            stages = stages,
        })
        return { output = table.concat(lines, "\n"), page = true }
    end
    local rows: { { string } } = {}
    for _, card in ipairs(shown_cards) do
        rows[#rows + 1] = core.cells(card, {
            holders = holders,
            progress = progress,
            lanes = lanes,
            stages = stages,
        })
    end
    return { output = table.concat(core.table_lines(rows), "\n") }
end

---Find the card a runner may start that holds up the first blocked Ready card.
---
---Only blocked_by links to cards on the same board are followed, and a card in Done or
---Release no longer holds anything.
---@param backend the board
---@return head the head and the card it holds up, nil when there is none
---@return why why the cards or links could not be read
local function chain_head(backend: core.Backend): (ChainHead?, string?)
    -- Read the Ready column, and each blocker by id the first time a link names it
    local stages = stages_of(backend)
    local cards, message = backend:cards({ column = stages.ready })
    if not cards then
        return nil, message
    end
    local by_id: { [string]: core.Card } = {}
    local function blocker_card(id: string): (core.Card?, string?)
        if not by_id[id] then
            local read, why = backend:card(id)
            if not read then
                return nil, why
            end
            by_id[id] = read
        end
        return by_id[id], nil
    end

    -- Name the columns and states a head must be in for a runner to start it
    local function startable(card: core.Card): boolean
        return (card.column == stages.ready or card.column == stages.backlog)
            and not card.claimant
            and not core.labelled(card, core.NEEDS_HUMAN)
            and not core.labelled(card, core.RUN)
            and not core.is_turn_card(card)
            and core.open_children(card.epic) == 0
    end

    -- Walk each Ready card's blocked_by chain to its end
    for _, start in ipairs(cards) do
        if start.column == stages.ready and not start.done then
            local at, cycle = start, false
            local seen: { [string]: boolean } = {}
            while true do
                seen[at.id] = true
                local links, links_message = backend:links(at.id)
                if not links then
                    return nil, links_message
                end
                local held: core.Card? = nil
                for _, link in ipairs(links) do
                    local blocker: core.Card? = nil
                    if link.kind == core.LinkKind.BLOCKED_BY and not link.board then
                        local read_why: string?
                        blocker, read_why = blocker_card(link.id)
                        if read_why then
                            return nil, read_why
                        end
                    end
                    if blocker and not (blocker.done or blocker.column == stages.release) then
                        held = blocker
                        break
                    end
                end
                if not held then
                    break
                end
                if seen[held.id] then
                    cycle = true
                    break
                end
                at = held
            end
            if at ~= start and not cycle and startable(at) then
                return { head = at, start = start }, nil
            end
        end
    end
    return nil, nil
end

---Write a note line for each path of a card that overlaps a path of a card in flight, and never
---refuse.
---@param backend the board
---@param card the card chosen
function M.warn_file_overlaps(backend: core.Backend, card: core.Card)
    if #(card.files or {}) == 0 then
        return
    end
    local stages = stages_of(backend)
    for _, column in ipairs({ stages.progress, stages.review, stages.verify }) do
        local listed = backend:cards({ column = column })
        if not listed then
            return
        end
        for _, row in ipairs(listed) do
            local other = if row.id ~= card.id and row.column == column
                then backend:card(row.id)
                else nil
            if not other then
                continue
            end
            for _, pair in ipairs(core.file_overlaps(card.files, other.files or {})) do
                command.note(
                    `Warning: card {other.id:sub(1, core.MIN_PREFIX)} in {other.column} lists {pair.theirs}, which overlaps {pair.mine} of this card.`
                )
            end
        end
    end
end

---Show the next card a runner takes.
---@param backend the board
---@param opts the flags of `next`
---@return result the card line and its comment count
function M.next(backend: core.Backend, opts: command.Opts): Result
    local lane: string? = nil
    local lane_word = shape.text(opts.lane)
    if lane_word then
        local named, err = named_lane(backend, lane_word)
        if not named then
            return err or failure(nil)
        end
        lane = named
    end
    local limit, bad = runner.limit(shape.text(opts.max_size))
    if bad then
        return bad
    end
    local stages = stages_of(backend)
    local column = stages.ready
    local column_word = shape.text(opts.column)
    if column_word then
        local named, err = named_column(backend, column_word)
        if not named then
            return err or failure(nil)
        end
        local takes = named == stages.ready
            or named == stages.backlog
            or named == stages.icebox
            or named == stages.blocked
            or named == stages.review
            or named == stages.verify
            or named == stages.release
        if not takes then
            return usage(
                "Next --column takes Ready, Backlog, Icebox, Review, Verify, Release or Blocked."
            )
        end
        column = named
    end
    local for_word = shape.text(opts["for"])
    local asked = for_word and for_word:lower()
    if asked and (column ~= stages.blocked or not core.BLOCKED_LABELS[asked]) then
        return usage("Next --for takes planner or lead, with --column Blocked.")
    end
    local tier: core.TierFn? = nil
    if column == stages.ready then
        local cap, refusal = epics.max_started(backend.root)
        if not cap then
            return failure(refusal)
        end
        tier = epics.tier_of(backend, cap, function(reason: string)
            command.note(
                `The open columns could not be read, so next ranks no epic as started: {reason}`
            )
        end)
    end
    local card, message = backend:next(column, {
        label = column == stages.blocked and core.BLOCKED_LABELS[asked or "lead"] or nil,
        max_size = limit,
        lane = lane,
        tier = tier,
    })
    if not card then
        if message then
            return failure(message)
        end
        if column == stages.ready then
            local found: ChainHead? = nil
            local why: string? = nil
            if not lane and not limit then
                found, why = chain_head(backend)
            end
            if why then
                return failure(why)
            end
            if found then
                local held = found.start.id:sub(1, core.MIN_PREFIX)
                local line = card_line(found.head) .. link_suffix(backend, found.head)
                return {
                    output = `No ready card is free. The head of the first blocked chain, which holds up {held}, is:\n{line}`,
                }
            end
            return { output = "No ready cards." }
        end
        return { output = `No cards in {column}.` }
    end
    local list, why = backend:comments(card.id)
    if not list then
        return failure(why)
    end
    M.warn_file_overlaps(backend, card)
    local owners = 0
    for _, comment in ipairs(list) do
        if comment.actor == HUMAN_ACTOR then
            owners += 1
        end
    end
    local under, warnings = epics.under(backend, card)
    for _, warning in ipairs(warnings) do
        command.note(warning)
    end
    return {
        output = string.format(
            "%s  %d %s, %d the owner's",
            card_line(card),
            #list,
            #list == 1 and "comment" or "comments",
            owners
        ) .. link_suffix(backend, card) .. (if under == "" then "" else `\n{under}`),
    }
end

---Split a comment body into its lines, with the trailing blank lines dropped.
---@param body the comment body
local function body_lines(body: string): { string }
    local trimmed = body:gsub("\r\n?", "\n"):gsub("\n+$", "")
    local lines: { string } = {}
    for line in (trimmed .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Measure the width of the cells before the first body line of a comment row.
---@param rows the comment rows
local function body_column(rows: { { string } }): number
    local marked: { { string } } = {}
    for i, row in ipairs(rows) do
        marked[i] = { row[1], row[2], row[3], row[4], row[5], "x" }
    end
    return text.width(core.table_lines(marked)[1]) - text.width("x")
end

---Add each row's command to a `dev-check:` record that ran the card's current checks rows.
---@param lines the comment body's lines
---@param body the comment body
---@param checks the card's checks rows
---@return lines the lines, with a command after each row line when the record matches
local function named_rows(lines: { string }, body: string, checks: { string }): { string }
    local record = check.parse(body)
    if not record or #record.rows ~= #checks or record.sum ~= check.fingerprint(checks) then
        return lines
    end
    local named: { string } = {}
    for i, line in ipairs(lines) do
        local index = line:match("^(%d+) ")
        local number = if index then tonumber(index) else nil
        local row = number and record.rows[number]
        local bare = line:gsub(" %a+=%S+", "")
        if number and row and row.ran then
            named[i] = `{bare} {checks[number]} -- {table.concat(row.ran, " ")}`
        elseif number then
            named[i] = `{bare} {checks[number]}`
        else
            named[i] = line
        end
    end
    return named
end

---List what the owner chose, wrote and quoted under an answered question.
---
---Each line is returned only when the answer names it.
---@param question the question, which holds its choices as the board sent them
---@param record the answer's dev-answer record, nil when the card holds none
local function answer_lines(question: core.Question, record: core.AnswerRecord?): { string }
    local answer = question.answer
    if type(answer) ~= "table" then
        return {}
    end
    local lines: { string } = {}
    local index = tonumber(answer.choice)
    local choice = if index then question.choices[index] else nil
    if choice then
        local suffix = if choice.column then ` ({choice.column})` else ""
        lines[1] = `answered: {index}. {choice.label}{suffix}`
    elseif index then
        lines[1] = `answered: {index}`
    elseif type(answer.other) == "string" and answer.other ~= "" then
        lines[1] = `answered: other: {answer.other}`
    end
    if type(answer.quote) == "string" and answer.quote ~= "" then
        lines[#lines + 1] = `quote: {answer.quote}`
    end
    if record then
        local decider = if record.decided_by then `, decided by {record.decided_by}` else ""
        local via = if record.via then `, via: {record.via}` else ""
        lines[#lines + 1] = `recorded by {record.by}{decider}, source: {record.source}{via}`
    end
    return lines
end

---Write the numbered choices of an open question, with the recommended one marked.
---@param question the question, which holds its choices as the board sent them
local function choice_lines(question: core.Question): { string }
    local lines: { string } = {}
    for index, choice in ipairs(question.choices) do
        local where = if choice.column then ` ({choice.column})` else ""
        local mark = if question.recommended == index then " [recommended]" else ""
        lines[#lines + 1] = `{index}. {choice.label}{where}{mark}`
    end
    return lines
end

---Format the comments as aligned table rows, one per comment.
---@param list the comments, oldest first
---@param opts `whole` prints every body line, and `checks` names each row of a `dev-check:` record
---@return the rows, joined by newlines
local function comment_lines(list: { core.Comment }, opts: CommentOpts?): string
    if #list == 0 then
        return "no comments"
    end
    local rows: { { string } } = {}
    local rests: { { string } } = {}
    local answers: { [string]: core.AnswerRecord } = {}
    for _, comment in ipairs(list) do
        local record = core.parse_answer(comment.body)
        if record then
            answers[record.question] = record
        end
    end
    for i, comment in ipairs(list) do
        local lines = body_lines(comment.body)
        if opts and opts.checks then
            lines = named_rows(lines, comment.body, opts.checks)
        end
        local stamp = comment.at:sub(1, STAMP_CHARS):gsub("T", " ")
        rows[i] = {
            comment.id:sub(1, core.MIN_PREFIX),
            comment.who,
            comment.kind or "-",
            comment.author or "-",
            stamp,
            lines[1],
        }
        local rest: { string } = {}
        rests[i] = rest
        local question = comment.question
        if opts and opts.whole then
            for j = 2, #lines do
                rest[#rest + 1] = lines[j]
            end
            if question and not question.answer then
                for _, line in ipairs(choice_lines(question)) do
                    rest[#rest + 1] = line
                end
            end
        end
        if question and question.answer then
            local record = answers[comment.id:sub(1, core.MIN_PREFIX)]
            for _, line in ipairs(answer_lines(question, record)) do
                rest[#rest + 1] = line
            end
        end
    end
    local indent = string.rep(" ", body_column(rows))
    local out: { string } = {}
    for i, line in ipairs(core.table_lines(rows)) do
        out[#out + 1] = line
        for _, rest in ipairs(rests[i]) do
            out[#out + 1] = if rest:match("^%s*$") then "" else indent .. rest
        end
    end
    return table.concat(out, "\n")
end

---Write the comments as one compact JSON array, with each body as the board stores it.
---@param list the comments, in the order the board returned them
---@return the JSON text
local function comment_json(list: { core.Comment }): string
    local entries: { { [string]: unknown } } = {}
    for i, comment in ipairs(list) do
        entries[i] = {
            id = comment.id,
            who = comment.who,
            actor = comment.actor or json.null,
            kind = comment.kind or json.null,
            role = comment.author or json.null,
            at = comment.at,
            body = comment.stored or comment.body,
        }
    end
    local order = { "id", "who", "actor", "kind", "role", "at", "body" }
    return assert(json.encode(entries, { order = order }))
end

---Print a card's comments.
---@param backend the board
---@param opts the flags of `notes`, where `json` prints the stored comments as JSON
---@param args the named arguments
---@return result the comments as table rows, or as a JSON array
function M.notes(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local home, word, refused = home_of(backend, card_word)
    if not home or not word then
        return refused or failure(nil)
    end
    local card, err = find_card(home, word)
    if not card then
        return err or failure(nil)
    end
    local list, message = home:comments(card.id)
    if not list then
        return failure(message)
    end
    if opts.json == true then
        return { output = comment_json(list) }
    end
    return { output = comment_lines(list, { whole = true, checks = card.checks }) }
end

---The exit code of `seat need --seat` for a seat that already counts or is past its cap.
M.SEAT_REFUSED = 3

---Say what a seat's newest review is and whether it counts at the commit.
---@param record the newest review of the seat, nil when none is recorded
---@param counted true when the review counts at the commit
---@param first_round true when a first-round review of the seat is recorded on the change
---@return the words that follow `review:`
local function seat_review_words(
    record: review.Record?,
    counted: boolean,
    first_round: boolean
): string
    if not record then
        return "none"
    end
    return string.format(
        "%s at %s, %s%s",
        record.verdict or "no verdict",
        land.short(record.commit),
        if counted then "counts" else "does not count",
        if first_round then "" else ", no first-round review of the change"
    )
end

---Say which seats a commit of a card still needs, as `dev board seat need` does.
---
---With `--seat` it answers for one seat by its exit code: 0 when a dispatch is allowed, 3 when the
---seat's review already counts or the round cap is reached, and the error code for any failure.
---@param backend the board
---@param opts the flags of `seat need`
---@param args the named arguments
---@return result the seats, or the reason a dispatch is refused
function M.seat_need(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local only = shape.text(opts.seat)
    if only and not text.index_of(review.OF_KINDS, only) then
        return usage(`Unknown seat {only}. The seats are {table.concat(review.OF_KINDS, ", ")}.`)
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local root = backend.root
    if not root then
        return failure("The project's root is missing, and `dev board seat need` needs it.")
    end
    local comments, why = backend:comments(card.id)
    if not comments then
        return failure(why)
    end
    local landing, message = land.state(root)
    if not landing then
        return failure(command.vcs_sentence(message or "", root))
    end
    local state = land.resolved(comments, landing, root)
    local short = card.id:sub(1, core.MIN_PREFIX)
    local cap = review.round_cap(root)
    local seats: { core.Seat }? = nil
    if type(backend.seats) == "function" then
        local held, held_why = backend:seats(card.id)
        if not held then
            return failure(held_why or "The card's seats could not be read.")
        end
        seats = held
    end
    local lines = { `card {short} at commit {land.short(state.commit)}` }
    if only then
        local reason = land.seat_refusal(comments, state, root, only, short, cap, seats)
        if reason then
            return { output = reason, code = M.SEAT_REFUSED }
        end
        return { output = `dispatch of the {only} review allowed` }
    end
    local waiver = land.review_waiver(root, card.checks)
    local waived = land.reviews_waived(comments, state, waiver)
    local tests, tests_why = land.test_need(root, state.commit)
    if not tests then
        return failure(tests_why)
    end
    for _, kind in ipairs(review.OF_KINDS) do
        local required = land.seat_required(kind, waived, tests)
        local found = land.seat_review(comments, state, root, kind)
        local reason = land.seat_refusal(comments, state, root, kind, short, cap, seats)
        lines[#lines + 1] = string.format(
            "%s: %s, review: %s, dispatch: %s",
            kind,
            if required then "required" else "not required",
            seat_review_words(found.record, found.counted, found.first_round),
            reason or "allowed"
        )
    end
    local rounds = review.standing(comments, state.commit)
    local round_reason = review.cap_refusal(short, comments, state.commit, cap)
    lines[#lines + 1] =
        string.format("rounds: %d of %d, dispatch: %s", rounds, cap, round_reason or "allowed")
    local linted = land.row_passed(comments, state, { prefix = check.LINT_ROW, rows = card.checks })
    lines[#lines + 1] =
        `lint: {if linted then "passed" else "not passed"} at commit {land.short(state.commit)}`
    return { output = table.concat(lines, "\n") }
end

---Print a card's history.
---@param backend the board
---@param _opts the flags of `history`, which it has none of
---@param args the named arguments
---@return result the card's events
function M.history(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local events, message = backend:history(card.id)
    if not events then
        return failure(message)
    end
    return { output = render.history(events) }
end

---Find the value at a percentile of a sorted list, by the nearest-rank rule.
---@param sorted the values, ascending and not empty
---@param percent the percentile from 1 to 100
local function percentile(sorted: { number }, percent: number): number
    return sorted[math.max(1, math.ceil(#sorted * percent / 100))]
end

---Print how long cards took from Verify to Done.
---@param backend the board
---@return result the count of landed cards with their median and p90 minutes
function M.flow(backend: core.Backend): Result
    local landed, message = backend:dwell()
    if not landed then
        return failure(message)
    end
    local minutes: { number } = {}
    for _, card in ipairs(landed) do
        minutes[#minutes + 1] = (card.done - card.verify) // 60
    end
    table.sort(minutes)
    local lines = { `landed {#minutes}` }
    if #minutes > 0 then
        lines[#lines + 1] = `median {percentile(minutes, 50)} min`
        lines[#lines + 1] = `p90 {percentile(minutes, 90)} min`
    end
    return { output = table.concat(lines, "\n") }
end

---Write the parent and children lines of a card.
---@param family the card's epic and children
local function kin_lines(family: core.Family): string
    local lines = ""
    if family.parent then
        lines = `{lines}parent: {family.parent.id:sub(1, core.MIN_PREFIX)} {family.parent.name}\n`
    end
    if family.children then
        lines = `{lines}children: {family.children.done} of {family.children.total} done\n`
        for _, child in ipairs(family.children.items or {}) do
            local board = if child.board then `[{child.board}] ` else ""
            local column = if child.column then ` ({child.column})` else ""
            lines = `{lines}- {board}{child.id:sub(1, core.MIN_PREFIX)} {child.name}{column}\n`
        end
    end
    return lines
end

---Write the seats block of a card, empty for a backend with no seats or a card holding none.
---@param backend the board
---@param id the card's id
---@return block the `seats:` heading and one line per seat, then a blank line
---@return failure why the read failed
local function seat_block(backend: core.Backend, id: string): (string?, string?)
    if type(backend.seats) ~= "function" then
        return "", nil
    end
    local seats, message = backend:seats(id)
    if not seats then
        return nil, message or "The card's seats could not be read."
    end
    if #seats == 0 then
        return "", nil
    end
    local lines = { "seats:" }
    for _, seat in ipairs(seats) do
        local fields = { seat.name, seat.holder or "-", seat.verdict or "-", seat.revision or "-" }
        for index, field in ipairs(fields) do
            fields[index] = if field == "" then "-" else field:gsub("%s+", "_")
        end
        lines[#lines + 1] = `- {table.concat(fields, " ")}`
    end
    return `{table.concat(lines, "\n")}\n\n`, nil
end

---Format a card as `show` prints it, with every comment in full.
---@param backend the board
---@param card the card
---@param screen the terminal `show` draws for, left nil for the plain text
---@return view the card line, kin, description, outcomes, blocks and comments, nil on a failure
---@return failure the failure when the comments or family could not be read
function M.card_view(
    backend: core.Backend,
    card: core.Card,
    screen: ui.Context?
): (string?, Result?)
    local list, message = backend:comments(card.id)
    if not list then
        return nil, failure(message)
    end
    local family, family_message = backend:family(card.id)
    if not family then
        return nil, failure(family_message)
    end
    local kin = kin_lines(family)
    if family.epic then
        local open_count = core.open_children(family.children)
        local open = if open_count > 0 then `, {open_count} open` else ""
        kin = `kind: epic{open}\n{kin}`
    end
    if card.due then
        kin = `due: {card.due}\n{kin}`
    end
    local description = (card.description or ""):match("^%s*(.-)%s*$") or ""
    if #card.outcomes > 0 then
        local _, rest = core.split_checklist(description)
        description = rest or description
    end
    if description == "" then
        description = "no description"
    end
    local drawn = if screen and screen.color then screen else nil
    local link = link_suffix(backend, card)
    if drawn then
        local width = math.min(drawn.width, MARKDOWN_WIDTH_COLS)
        local rendered = markdown(description, { width = width, color = true })
        description = (rendered:gsub("\n+$", ""))
        kin = kin:gsub("[^\n]+", function(line: string)
            return ui.paint(drawn, line, "dim")
        end)
        if link ~= "" then
            link = `\n{ui.paint(drawn, link:sub(2), "dim")}`
        end
    end
    local outcomes = ""
    if #card.outcomes > 0 then
        local lines: { string } = {}
        for _, outcome in ipairs(card.outcomes) do
            local mark = if outcome.done then "x" else " "
            local line = `- [{mark}] {outcome.name}`
            if drawn and outcome.done then
                line = ui.paint(drawn, line, "green")
            end
            lines[#lines + 1] = line
        end
        outcomes = `done when:\n{table.concat(lines, "\n")}\n\n`
    end
    local lists: { [string]: { string } } = {
        checks = card.checks,
        allow = card.allow,
        tests = card.tests,
        files = card.files,
    }
    local blocks = ""
    for _, field in ipairs(core.BLOCK_FIELDS) do
        local names = lists[field]
        if names and #names > 0 then
            blocks = `{blocks}{field}:\n- {table.concat(names, "\n- ")}\n\n`
        end
    end
    local seats, seats_message = seat_block(backend, card.id)
    if not seats then
        return nil, failure(seats_message)
    end
    local comments = comment_lines(list, { whole = true, checks = card.checks })
    return `{card_line(card)}{link}\n{kin}\n{description}\n\n{outcomes}{blocks}{seats}{comments}`,
        nil
end

---Print a card as `show` draws it.
---@param backend the board
---@param opts the flags of `show`
---@param args the named arguments
---@param _now the clock, which `show` does not read
---@param screen the terminal `show` draws for, left nil for the plain text
---@return result the card with its comments
function M.show(
    backend: core.Backend,
    opts: command.Opts,
    args: command.Args,
    _now: number?,
    screen: ui.Context?
): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local home, word, refused = home_of(backend, card_word, shape.text(opts.board))
    if not home or not word then
        return refused or failure(nil)
    end
    local card, err = find_card(home, word)
    if not card then
        return err or failure(nil)
    end
    local view, view_err = M.card_view(home, card, screen)
    if not view then
        return view_err or failure(nil)
    end
    return { output = view }
end

---Append the card as `show` prints it to the output of a claim that just succeeded.
---@param backend the board
---@param card the claimed card
---@param result the claim's result
---@return result the claim's result with the card view after its line
function M.claimed_view(backend: core.Backend, card: core.Card, result: Result): Result
    local view, err = M.card_view(backend, card)
    if not view then
        local why = if err then err.message or "" else ""
        command.note(`Took card {card.id:sub(1, core.MIN_PREFIX)}, but its view failed. {why}`)
        return result
    end
    result.output = `{result.output or ""}\n\n{view}`
    return result
end

---Word an age in whole seconds as its largest whole unit.
---@param seconds the age in whole seconds
local function age_text(seconds: number): string
    for _, unit in ipairs(AGE_UNITS) do
        if seconds >= unit.seconds then
            return `{seconds // unit.seconds}{unit.suffix}`
        end
    end
    return `{seconds}s`
end

---List the questions open for the calling token.
---@param backend the board
---@return result the open questions as table rows
function M.questions(backend: core.Backend): Result
    local open_questions, message = backend:questions()
    if not open_questions then
        return failure(message)
    end
    if #open_questions == 0 then
        return { output = "No question is open." }
    end
    local rows: { { string } } = {}
    for _, question in ipairs(open_questions) do
        rows[#rows + 1] = {
            question.card:sub(1, core.MIN_PREFIX),
            question.comment:sub(1, core.MIN_PREFIX),
            question.board,
            question.column,
            question.asker,
            age_text(question.seconds),
            question.title,
        }
    end
    return { output = table.concat(core.table_lines(rows), "\n") }
end

return M
