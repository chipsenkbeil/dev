--!strict
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local conditions = require("@dev/board/conditions")
local config = require("@dev/config")
local core = require("@dev/board/core")
local follow = require("@dev/cmd/follow")
local fs = require("@dev/fs")
local gates = require("@dev/board/cli/gates")
local guards = require("@dev/board/guards")
local hold = require("@dev/board/hold")
local land = require("@dev/board/land")
local move = require("@dev/board/cli/move")
local open = require("@dev/board/open")
local review = require("@dev/board/review")
local runner = require("@dev/board/runner")
local shape = require("@dev/shape")
local ship = require("@dev/board/ship")
local text = require("@dev/text")
local tokenfile = require("@dev/board/tokenfile")
local turn = require("@dev/board/turn")
local vcs = require("@dev/vcs")
local wiring = require("@dev/board/wiring")
local ws = require("@dev/cmd/ws")

---The board subcommands that check, review, land and ship cards and hold the landing turn.
local M = {}

local failure = guards.failure
local usage = guards.usage
local agent_name = guards.agent_name
local find_card = common.find_card
local listed = common.listed
local owner_holds = runner.owner_holds
local index_of = text.index_of
local bare_refusal = gates.bare_refusal
local wait_seconds = gates.wait_seconds

local KIND_FLAG = "--kind"
local BY_FLAG = "--by"
local REV_FLAG = "--rev"
local REASON_FLAG = "--reason"
local IGNORE_CHANGE_RUN_FLAG = "--ignore-change-run"
local COMMIT_CHARS = 12
local SEAT_HELD_CODE = "seat_held"
local OWNER_SEAT_CODE = "owner_seat"

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = common.Result

---The words a ship reads that the flags do not carry.
export type Raw = {
    ---the words after `--`, nil when none were given
    passthrough: { string }?,
}

---One card of a check that carries several, with its places among the joined rows.
type CheckMember = {
    ---the card
    card: core.Card,
    ---where each of its rows sits among the joined rows
    places: { number }?,
}

---The rows of the cards one check carries, joined.
type CheckUnion = {
    ---the first card with the rows of every card, each once
    card: core.Card,
    ---one command line per row
    argvs: { { string } },
    ---each card with its places among the rows
    members: { CheckMember },
}

---The cards that land together and the caller.
type CompanionOpts = {
    ---the board
    backend: core.Backend,
    ---the card words, the first of which names the workspace's card
    words: { string },
    ---the card the first word names
    primary: core.Card,
    ---the caller's agent name
    name: string,
}

---Read each card after the first that a call names, once each and free of an owner's hold.
---@param backend the board
---@param words the card words, the first of which names the workspace's card
---@param primary the card the first word names
---@param each the rule each card must meet, which returns a refusal or nil
---@return cards the other cards, nil on a refusal
---@return err the refusal
local function extra_cards(
    backend: core.Backend,
    words: { string },
    primary: core.Card,
    each: (core.Card, string) -> Result?
): ({ core.Card }?, Result?)
    local cards: { core.Card } = {}
    local seen: { [string]: boolean } = { [primary.id] = true }
    for i = 2, #words do
        local card, err = find_card(backend, words[i])
        if not card then
            return nil, err
        end
        local short = card.id:sub(1, core.MIN_PREFIX)
        if seen[card.id] then
            return nil, usage(`Names card {short} twice.`)
        end
        seen[card.id] = true
        local held_back = owner_holds(card)
        if held_back then
            return nil, held_back
        end
        local refused = each(card, short)
        if refused then
            return nil, refused
        end
        cards[#cards + 1] = card
    end
    return cards, nil
end

---Refuse a card that cannot be checked along with the first one.
---@param backend the board
---@param card the card
---@param short the card's short id
---@param name the caller's agent name
---@return refused the refusal, nil when the card may join
local function check_joiner_refusal(
    backend: core.Backend,
    card: core.Card,
    short: string,
    name: string
): Result?
    if #card.checks == 0 then
        return failure(`Card {short} has no checks rows. Set them with \`dev board checks\`.`)
    end
    if card.claimant ~= name then
        local who = if card.claimant then `is claimed by {card.claimant}` else "is not claimed"
        return failure(
            `Card {short} {who}, and only its claimant checks it with the others, not {name}.`
        )
    end
    local own = if backend.root then ws.path(backend.root, short) else nil
    if own then
        return failure(
            `Card {short} has its own workspace at {own}. Check it from there, or end that workspace first.`
        )
    end
    if card.epic == nil and card.kind ~= core.Kind.EPIC then
        return bare_refusal(backend, card, "be checked")
    end
    return nil
end

---Join the rows of the cards into one list, each distinct row once.
---@param primary the card whose fields the joined card keeps
---@param cards every card the check carries, the first card included
---@return union the rows and where each card's rows sit among them, nil on a refusal
---@return err the refusal
local function join_check_rows(primary: core.Card, cards: { core.Card }): (CheckUnion?, Result?)
    local rows: { string } = {}
    local argvs: { { string } } = {}
    local at: { [string]: number } = {}
    local members: { CheckMember } = {}
    for _, card in ipairs(cards) do
        local short = card.id:sub(1, core.MIN_PREFIX)
        local places: { number } = {}
        for i, run in ipairs(card.checks) do
            local place = at[run]
            if not place then
                local argv, why = check.argv(run)
                if not argv then
                    return nil, failure(`Row {i} of the checks of card {short} cannot run. {why}`)
                end
                place = #rows + 1
                rows[place], argvs[place], at[run] = run, argv, place
            end
            places[i] = place
        end
        members[#members + 1] = { card = card, places = places }
    end
    local merged = table.clone(primary)
    merged.checks = rows
    return { card = merged, argvs = argvs, members = members }, nil
end

---Join the rows of every card one check carries, each distinct row once.
---
---Each card after the first must be claimed by the caller and must not have a workspace named
---for it, which would check it on its own.
---@param backend the board
---@param words the card words, the first of which names the workspace's card
---@param primary the card the first word names
---@param name the caller's agent name, nil when none is set
---@return union the rows and where each card's rows sit among them, nil on a refusal
---@return err the refusal
local function check_union(
    backend: core.Backend,
    words: { string },
    primary: core.Card,
    name: string?
): (CheckUnion?, Result?)
    if not name then
        return nil, usage("Needs DEV_AGENT, the name that claims the cards.")
    end
    local others, refused = extra_cards(
        backend,
        words,
        primary,
        function(card: core.Card, short: string)
            return check_joiner_refusal(backend, card, short, name)
        end
    )
    if not others then
        return nil, refused
    end
    local cards: { core.Card } = { primary }
    for _, other in ipairs(others) do
        cards[#cards + 1] = other
    end
    return join_check_rows(primary, cards)
end

---Run the rows of a card's checks, as `dev board check` does.
---@param backend the board
---@param given the parsed flags
---@param args the parsed card and the other cards
---@return result the output, or a message and the exit code
function M.check(backend: core.Backend, given: command.Opts, args: command.Args): Result
    local root = backend.root
    if not root then
        return failure("`dev board check` needs the project's root.")
    end
    local flags, flags_err = wiring.check_options(root, {
        expect_fail = given.expect_fail == true,
        hold = given.hold == true,
        timeout = shape.text(given.timeout),
        run = shape.text(given.run),
        row = shape.text(given.row),
        rows = shape.text(given.rows),
    }, shape.text(args.card))
    if not flags then
        return flags_err or failure(nil)
    end
    local words: { string } = { flags.card }
    for _, word in ipairs(listed(args.rest) or {}) do
        words[#words + 1] = word
    end
    if #words > 1 and (flags.expect_fail or flags.run or flags.hold or flags.rows) then
        return usage(
            "Several cards take a plain check, with no --expect-fail, --run, --hold or --rows."
        )
    end
    local card, err = find_card(backend, flags.card)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not flags.expect_fail then
        local elsewhere = guards.workspace_refusal(backend, short)
        if elsewhere and #words > 1 then
            return elsewhere
        end
        if elsewhere then
            return failure(
                `{elsewhere.message} To check it with the card whose workspace this is, run \`dev board check FIRST {short}\` from here.`
            )
        end
    end
    if #card.checks == 0 then
        return failure(
            card.prefix_mismatch
                or `Card {short} has no checks rows. Set them with \`dev board checks\`.`
        )
    end
    for _, place in ipairs(flags.rows or {}) do
        if place > #card.checks then
            return usage(
                `The --rows flag names row {place}, and card {short} has {text.count(
                    #card.checks,
                    "row"
                )}.`
            )
        end
    end
    if card.epic == nil and card.kind ~= core.Kind.EPIC then
        local unbare = bare_refusal(backend, card, "be checked")
        if unbare then
            return unbare
        end
    end
    local argvs: { { string } } = {}
    for i, run in ipairs(card.checks) do
        local argv, why = check.argv(run)
        if not argv then
            return failure(`Row {i} of the checks of card {short} cannot run. {why}`)
        end
        argvs[i] = argv
    end
    local before, message = check.state(root)
    if not before then
        return failure(command.vcs_sentence(message or "", root))
    end
    local stack = land.stack_note(root)
    if stack then
        command.note(stack)
    end
    local exempt = flags.expect_fail or core.labelled(card, core.NO_CHANGE)
    local empty = not exempt and check.empty_refusal(root, short)
    if empty then
        return failure(empty)
    end
    local name = agent_name()
    local target: core.Card = card
    local target_argvs = argvs
    local members: { CheckMember }? = nil
    if #words > 1 then
        local union, refused = check_union(backend, words, card, name)
        if not union then
            return refused or failure(nil)
        end
        target, target_argvs, members = union.card, union.argvs, union.members
    end
    if name then
        local held_turn, held_why = turn.held(backend, name, short)
        if not held_turn and held_why then
            command.note(held_why)
        end
        if held_turn then
            local released, reason = turn.release(backend, held_turn)
            if not released then
                return failure(reason)
            end
            command.note(
                "A check never holds the landing turn. It was given back, and dev board land takes it again."
            )
        end
    end
    local function rows(): Result
        return wiring.check_rows({
            name = name,
            backend = backend,
            card = target,
            before = before,
            argvs = target_argvs,
            options = flags,
            members = members,
        })
    end
    if not flags.hold then
        local result = rows()
        if result.code then
            hold.give_back(backend, target)
        end
        return result
    end
    if not name then
        return usage("Set `DEV_AGENT` to the name that holds the next landing.")
    end
    return hold.during(backend, target, name, before.commit, rows)
end

---Record a review of a card's commit, as `dev board review` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card
---@return result the output, or a message and the exit code
function M.review(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local kind = shape.text(opts.kind)
    if not kind then
        return usage(`Needs {KIND_FLAG}.`)
    end
    local by_word = shape.text(opts.by)
    if not by_word then
        return usage(`Needs {BY_FLAG}.`)
    end
    local rev_word = shape.text(opts.rev)
    if not rev_word then
        return usage(`Needs {REV_FLAG}.`)
    end
    local verdict = shape.text(opts.verdict)
    if not verdict then
        return usage(`Needs {review.VERDICT_FLAG}.`)
    end
    if not index_of(review.KINDS, kind) then
        return usage(`Unknown kind {kind}. The kinds are {table.concat(review.KINDS, ", ")}.`)
    end
    local of = shape.text(opts.of)
    if kind == review.Kind.RECHECK then
        if not of or not index_of(review.OF_KINDS, of) then
            return usage(`A recheck needs {review.OF_FLAG} {table.concat(review.OF_KINDS, "|")}.`)
        end
    elseif of then
        return usage(`The {review.OF_FLAG} flag goes only with --kind recheck.`)
    end
    if not index_of(review.VERDICTS, verdict) then
        return usage(
            `Unknown verdict {verdict}. The verdicts are {table.concat(review.VERDICTS, ", ")}.`
        )
    end
    local by, why = agent_name(by_word)
    if not by then
        return why or failure(nil)
    end
    local named = agent_name()
    if named and named ~= by then
        return failure(
            `{named} cannot record a review by {by}. A review is recorded under the caller's own name.`
        )
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local caller = named or runner.claimant()
    local past, comments_why = backend:comments(card.id)
    if not past then
        return failure(comments_why)
    end
    local claimed = core.claimants(past)
    local owner = card.claimant
    for _, name in ipairs({ by, caller }) do
        if name == owner or claimed[name] then
            local verb = if name == owner then "is" else "was"
            return failure(
                `Card {short} {verb} claimed by {name}. {name} cannot review its own change. A reviewer other than {name} must record it.`
            )
        end
    end
    local root = backend.root
    if not root then
        return failure("`dev board review` needs the project's root.")
    end
    local rev, message = review.resolve(root, rev_word)
    if not rev then
        return failure(command.vcs_sentence(message or "", root))
    end
    local recorded: string?
    local seen: { [string]: boolean } = {}
    for _, comment in ipairs(past) do
        local reviewed = review.parse(comment.body)
        local checked = if reviewed then nil else check.parse(comment.body)
        if reviewed then
            recorded = reviewed.change
        elseif checked and checked.mode ~= check.Mode.EXPECT_FAIL then
            recorded = checked.change
        end
        if recorded then
            seen[recorded] = true
        end
    end
    local current = review.workspace_change(root, short, land.workspace_card)
    if current and rev.change ~= review.NO_CHANGE and rev.change ~= current.change then
        local where = `Card {short} holds change {current.change} `
            .. `at commit {current.commit} in its workspace.`
        local case: string
        if land.holds(root, rev.commit, land.TRUNK_REVSET) then
            case = `Commit {rev.commit} is on trunk, not in the change of card {short}.`
        elseif seen[rev.change] then
            case = `Commit {rev.commit} is of change {rev.change}, `
                .. `which the records on card {short} name, but the work moved to a new change.`
        else
            case = `Commit {rev.commit} is of change {rev.change}, `
                .. `another change than the one of card {short}.`
        end
        return failure(`{case} {where} Review commit {current.commit}.`)
    end
    if
        not current
        and recorded
        and recorded ~= rev.change
        and recorded ~= review.NO_CHANGE
        and rev.change ~= review.NO_CHANGE
    then
        return failure(
            `Card {short} records change {recorded} but this commit is change {rev.change}. Run \`dev board review\` from the change's workspace, or run \`dev board check\` at this commit first to re-point the card.`
        )
    end
    if kind == review.Kind.RECHECK and of then
        local seats: { core.Seat }? = nil
        if type(backend.seats) == "function" then
            seats = backend:seats(card.id)
        end
        local settled = if type(backend.seats) == "function" and not seats
            then nil
            else land.seat_settled(
                past,
                { commit = rev.commit, change = rev.change },
                root,
                of,
                seats
            )
        if settled then
            return failure(`{settled} A recheck of the {of} seat has nothing to cover.`)
        end
    end
    local ok: boolean?
    local seat_message: string?
    local warnings: { string }?
    local seat_note = ""
    if backend.seat_verdict then
        local refusal: core.SeatReason?
        local seat = review.seat(kind, of)
        ok, seat_message, refusal =
            backend:seat_verdict(card.id, seat, by, review.SEAT_VERDICTS[verdict], rev.commit)
        local held = (seat_message or ""):find(SEAT_HELD_CODE, 1, true)
        if not ok and kind == review.Kind.RECHECK and held then
            seat_note =
                `\nThe {seat} seat is already held, so only the card records this review. A lead frees it with \`dev board seat reset {short} {seat}\`.`
        elseif not ok then
            local detail = core.seat_refusal(
                if held then core.SeatReason.HELD else refusal,
                seat_message or "",
                seat,
                short
            )
            if (seat_message or ""):find(OWNER_SEAT_CODE, 1, true) and not tokenfile.read(by) then
                local key = if guards.is_verifier(by)
                    then open.VERIFIER_TOKEN_KEY
                    else open.REVIEWER_TOKEN_KEY
                detail =
                    `{detail} No minted reviewer token file was found for {by}. The lead mints one with \`dev board token mint --role reviewer --as {by}\`, or sets \`{key}\` in \`[board.pomb]\`.`
            end
            warnings = {
                `The {seat} seat of card {short} was NOT set, so Pomb holds no seat verdict for this review. {detail} The review is still recorded on the card.`,
            }
        end
    end
    local held = claims.read(card.id)
    local noted, note_message = backend:note(
        card.id,
        review.record(kind, by, rev, verdict, of),
        held and held.fence,
        { kind = core.NoteKind.STATUS }
    )
    if not noted then
        return failure(
            `The review was NOT recorded on card {short}. {note_message} The board may or may not hold it. Read \`dev board notes\` before repeating it.`
        )
    end
    return {
        output = `recorded {kind} review by {by} on {short} at commit {rev.commit:sub(
            1,
            COMMIT_CHARS
        )}{seat_note}`,
        warnings = warnings,
    }
end

---Lift the review round cap of a card, as `dev board lift` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card
---@return result the output, or a message and the exit code
function M.lift(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local given = shape.text(opts.reason)
    local reason = given and (given:gsub("%s+", " "):match("^ ?(.-) ?$"))
    if not reason or reason == "" then
        return usage(`Needs {REASON_FLAG} with the reason the cap is lifted.`)
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local by = agent_name() or runner.claimant()
    if not guards.is_lead(by) then
        return failure(
            `{by} cannot lift the review round cap of card {short}. Only a lead lifts it. Ask the lead.`
        )
    end
    local past, comments_why = backend:comments(card.id)
    if not past then
        return failure(comments_why)
    end
    local claimed = core.claimants(past)
    if by == card.claimant or claimed[by] then
        local verb = if by == card.claimant then "is" else "was"
        return failure(
            `Card {short} {verb} claimed by {by}. {by} cannot lift the review round cap of its own card. A lead other than {by} must lift it.`
        )
    end
    local held = claims.read(card.id)
    local noted, note_message = backend:note(
        card.id,
        review.lift_record(by, reason),
        held and held.fence,
        { kind = core.NoteKind.STATUS }
    )
    if not noted then
        return failure(
            `The lift was NOT recorded on card {short}. {note_message} The board may or may not hold it. Read \`dev board notes\` before repeating it.`
        )
    end
    return { output = `lifted the review round cap of {short} for {by}` }
end

---Read the other cards that land with the first one, each held to the same early rules.
---@param opts the board, the words and the caller
---@return cards the other cards, nil on a refusal
---@return err the refusal, nil when every other card may land with the first
local function companion_cards(opts: CompanionOpts): ({ core.Card }?, Result?)
    local backend, name = opts.backend, opts.name
    return extra_cards(backend, opts.words, opts.primary, function(card: core.Card, short: string)
        local list, message = backend:comments(card.id)
        if not list then
            return failure(message)
        end
        local early = wiring.card_problems(backend, card, { name = name, comments = list })
        if #early > 0 then
            local reasons = table.concat(early, "\n  - ")
            return failure(
                `Card {short} cannot land with the others for these reasons.\n  - {reasons}`
            )
        end
        return nil
    end)
end

---Refuse a landing while another card's hold keeps the turn from it.
---@param backend the board
---@param landing the ids of the cards that land
---@param short the short id of the card the call names
---@return refusal the refusal, nil when no hold blocks the landing
local function hold_refusal(backend: core.Backend, landing: { string }, short: string): Result?
    local keeping, unread = hold.blocking(backend, landing)
    if unread then
        command.note(`The landing holds were not read. {text.sentence(unread)}`)
    end
    return if keeping then failure(hold.refusal(keeping, short)) else nil
end

---Judge every land condition of a card and print them, taking no turn and moving nothing.
---
---The report goes to standard output on a met and on an unmet card alike, with exit code 1 while a
---blocking condition is unmet. A failure to read the board prints no report and a message on
---standard error instead.
---@param backend the board
---@param card the card
---@param who the caller's name and the card's comments
---@param opts the parsed flags, `json` among them
---@return result the report, with exit code 1 while the card would not land
local function dry_run(
    backend: core.Backend,
    card: core.Card,
    who: { name: string, comments: { core.Comment }, ignore: string? },
    opts: command.Opts
): Result
    local found = wiring.land_conditions(backend, card, {
        name = who.name,
        comments = who.comments,
        untaken = true,
        ignore_change_run = who.ignore,
    })
    local tip, base, on_trunk = land.trunk_standing(backend.root or "")
    local report = conditions.report(
        card.id,
        found.ledger,
        if found.state then found.state.commit else nil,
        { commit = tip, base = base, on_trunk = on_trunk }
    )
    local output = if opts.json == true
        then conditions.encode(report)
        else conditions.render(report)
    return { output = output, code = if report.lands then nil else guards.FAILURE }
end

---Land a card, as `dev board land` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card and the other cards that land with it
---@return result the output, or a message and the exit code
function M.land(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local MAX_LAND_ATTEMPTS = 5
    local HOLD_AFTER_LOST_PASSES = 1
    local HELD_PASS_WAIT_SECONDS = 600
    local named_word = shape.text(args.card)
    local workspace: string?
    if not named_word then
        if not backend.root then
            return usage("Needs a card.")
        end
        workspace = fs.basename(backend.root)
    end
    local card_word: string = named_word or land.workspace_card(workspace or "")
    local words: { string } = { card_word }
    for _, word in ipairs(listed(args.rest) or {}) do
        words[#words + 1] = word
    end
    local land_wait, bad_wait = wait_seconds(opts)
    if not land_wait then
        return bad_wait or failure(nil)
    end
    local ignore = shape.text(opts.ignore_change_run)
    if ignore and not ignore:find("%S") then
        return usage(`The {IGNORE_CHANGE_RUN_FLAG} flag needs a reason.`)
    end
    local name, why = agent_name()
    if why then
        return why
    end
    if not name then
        return usage("Needs DEV_AGENT, the name that lands the card.")
    end
    local legacy = guards.stage_refusal(backend)
    if legacy then
        return legacy
    end
    local card, err = find_card(backend, card_word)
    if not card then
        if workspace and err and err.message then
            return failure(
                `Cannot land the workspace {workspace} as a card. {text.sentence(err.message)}`
            )
        end
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local elsewhere = guards.workspace_refusal(backend, short)
    if elsewhere then
        return elsewhere
    end
    local held_back = owner_holds(card)
    if held_back then
        return held_back
    end
    local root = backend.root
    if not root then
        return failure("`dev board land` needs the project's root.")
    end
    local own = config.get(root, "board.land.command")
    if type(own) == "string" and own ~= "" then
        return failure(
            `This repo lands cards with \`{own}\`, so \`dev board land\` refuses to land card {short}. Run \`{own}\` instead.`
        )
    end
    local list, message = backend:comments(card.id)
    if not list then
        return failure(message)
    end
    if opts.json == true and opts.dry_run ~= true then
        return usage("The `--json` flag needs `--dry-run`.")
    end
    if opts.dry_run == true then
        if #words > 1 then
            return usage("The `--dry-run` flag takes one card.")
        end
        return dry_run(backend, card, { name = name, comments = list, ignore = ignore }, opts)
    end
    local early = wiring.card_problems(backend, card, { name = name, comments = list })
    if #early > 0 then
        local all = wiring.land_problems(
            backend,
            card,
            { name = name, comments = list, ignore_change_run = ignore }
        )
        local kept = turn.held(backend, name, short)
        local kept_note = if kept then wiring.kept_note(short) else ""
        return failure(
            `Card {short} cannot land for these reasons.\n  - {table.concat(all, "\n  - ")}{kept_note}`
        )
    end
    local function land_move(home: core.Backend, move_words: { string }): Result
        return move.move_card(home, move_words, { landed = true })
    end
    local state, empty = land.state(root)
    local pushed: wiring.Pushed?
    local on_trunk = if state and #words == 1 then land.pushed_commit(root, state) else nil
    if state and on_trunk then
        pushed = { change = state.change, commit = on_trunk, local_commit = state.commit }
    end
    if #words == 1 and (vcs.backend(root) == vcs.GIT or empty or pushed) then
        local settled = wiring.settle({
            backend = backend,
            card = card,
            comments = list,
            name = name,
            empty = empty,
            pushed = pushed,
            move = land_move,
            clean_up = move.clean_up,
        })
        if settled then
            return settled
        end
    end
    local companions, companion_err = companion_cards({
        backend = backend,
        words = words,
        primary = card,
        name = name,
    })
    if not companions then
        return companion_err or failure(nil)
    end
    local landing: { string } = { card.id }
    for _, other in ipairs(companions) do
        landing[#landing + 1] = other.id
    end
    local landing_turn, turn_message, lost = turn.held(backend, name, short)
    if lost then
        local claimed, claim_message = turn.claimed(backend, name, short)
        if claim_message then
            return failure(`Card {short} cannot land. {claim_message}`)
        end
        if claimed then
            landing_turn, turn_message = claimed, nil
        end
    end
    if lost and land_wait > 0 and not landing_turn then
        turn_message = nil
    end
    if turn_message then
        return failure(`Card {short} cannot land. {turn_message}`)
    end
    local held_early = landing_turn
    local waiting = if held_early then nil else hold_refusal(backend, landing, short)
    if waiting then
        return waiting
    end
    local deploys = config.get(root, "board.land.deploys") == true
    local main = follow.main(root)
    local auto: turn.Turn?
    for pass = 1, MAX_LAND_ATTEMPTS do
        local current, current_err = find_card(backend, card_word)
        if not current then
            if auto then
                turn.release(backend, auto)
            end
            return current_err or failure(nil)
        end
        if not held_early and not auto and pass > HOLD_AFTER_LOST_PASSES then
            local taken, taken_message = wiring.await_turn({
                backend = backend,
                name = name,
                id = card.id,
                short = short,
                wait = math.max(land_wait, HELD_PASS_WAIT_SECONDS),
                take = { hold = true, seconds = turn.RECHECK_LEASE_SECONDS },
            })
            if not taken then
                return failure(`Card {short} cannot land. {taken_message}`)
            end
            auto = taken
            command.note(
                `Trunk moved during the first pass. Holding the landing turn for card {short} `
                    .. "until it lands or is refused, so other lands wait."
            )
        end
        local refused, prepared = wiring.land_prepare({
            backend = backend,
            card = current,
            companions = companions,
            name = name,
            hold = held_early or auto,
            ignore_change_run = ignore,
        })
        if refused then
            if held_early and refused.code and not refused.lost then
                refused.message = `{refused.message}{wiring.kept_note(short)}`
                return refused
            end
            local mine = held_early or auto
            if mine then
                turn.release(backend, mine)
            end
            return refused
        end
        local plan = assert(prepared, "a landing that is not refused has a plan")
        landing_turn = held_early or auto
        if not landing_turn then
            landing_turn, turn_message = wiring.await_turn({
                backend = backend,
                name = name,
                id = card.id,
                short = short,
                wait = land_wait,
            })
        end
        if not landing_turn then
            return failure(`Card {short} cannot land. {turn_message}`)
        end
        local keeping = hold_refusal(backend, landing, short)
        if keeping then
            if landing_turn.hold and landing_turn ~= auto then
                keeping.message = `{keeping.message}{wiring.kept_note(short)}`
            else
                turn.release(backend, landing_turn)
            end
            return keeping
        end
        local reread, reread_err = find_card(backend, card_word)
        if not reread then
            if landing_turn == auto or not landing_turn.hold then
                turn.release(backend, landing_turn)
            end
            return reread_err or failure(nil)
        end
        local result = wiring.land_held({
            backend = backend,
            card = reread,
            name = name,
            hold = landing_turn,
            prepared = plan,
            move = land_move,
            clean_up = move.clean_up,
        })
        if not result.moved then
            if not result.code and not (result.output or ""):find("^landed") then
                result = failure(
                    `Card {short} cannot land. The landing stopped after the recheck without pushing, and no step said why. Run \`dev board land {short}\` again.`
                )
            end
            local kept = landing_turn.hold and landing_turn ~= auto
            if kept and result.code and not result.landed and not result.lost then
                result.message = `{result.message}{wiring.kept_note(short)}`
                return result
            end
            turn.release(backend, landing_turn)
            if main and not result.code then
                local output = result.output or ""
                local landed = output:match(" at commit (%x+)")
                local follow_line = if deploys
                    then follow.left_line(main, landed)
                    else follow.launch(main, nil, landed)
                result.output = `{output}\n{follow_line}`
            end
            return result
        end
        if not landing_turn.hold then
            turn.release(backend, landing_turn)
        end
        command.note("Trunk moved while the card was rechecked. Rebasing and rechecking again.")
    end
    if auto then
        turn.release(backend, auto)
    end
    local kept_note = if held_early then wiring.kept_note(short) else ""
    return failure(
        `Card {short} cannot land. Trunk moved during each of {MAX_LAND_ATTEMPTS} rechecks. Nothing was pushed.{kept_note}`
    )
end

---Move every Release card a tested revision holds to Done, as `dev board ship` does.
---@param backend the board
---@param opts the parsed flags
---@param raw the words after `--`
---@param run runs one board subcommand, which the ship uses to edit outcomes
---@return result the output, or a message and the exit code
function M.ship(backend: core.Backend, opts: command.Opts, raw: Raw, run: move.Runner): Result
    local repo = if backend.root then open.settings({ root = backend.root }).name else ""
    return ship.ship(
        backend,
        { rev = shape.text(opts.rev), command = raw.passthrough or {}, repo = repo },
        {
            move_card = function(
                home: core.Backend,
                words: { string },
                uncovered: guards.Uncovered?
            ): Result
                return move.move_card(
                    home,
                    words,
                    if uncovered then { uncovered = uncovered } else nil
                )
            end,
            outcome = function(home: core.Backend, argv: { string }): Result
                return run("outcome", argv, home)
            end,
            count_text = text.count,
        }
    )
end

---Take, renew or give back the landing turn of a card, as `dev board turn` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card
---@return result the output, or a message and the exit code
function M.turn(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local releasing = opts.release == true
    local card_word = shape.text(args.card)
    if not card_word or listed(args.rest) then
        return usage("Name the one card to take the landing turn for.")
    end
    local seconds: number = turn.HOLD_SECONDS
    local hold_word = shape.text(opts.hold)
    if hold_word then
        local value = if hold_word:match("^%d+$") then tonumber(hold_word) else nil
        if not value or value < 1 or value > turn.MAX_HOLD_SECONDS then
            return usage(
                `The --hold flag needs a whole number of seconds up to {turn.MAX_HOLD_SECONDS}.`
            )
        end
        seconds = value
    end
    local turn_wait, bad_wait = wait_seconds(opts)
    if not turn_wait then
        return bad_wait or failure(nil)
    end
    local name, why = agent_name()
    if why then
        return why
    end
    if not name then
        return usage("Set `DEV_AGENT` to the name that holds the turn.")
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not releasing then
        local elsewhere = guards.workspace_refusal(backend, short)
        if elsewhere then
            return elsewhere
        end
    end
    local taken_turn, message, lost = turn.held(backend, name, short)
    if releasing then
        if message and not lost then
            return failure(message)
        end
        local claimed, claim_message
        if not taken_turn then
            claimed, claim_message = turn.claimed(backend, name, short)
        end
        if claim_message then
            return failure(claim_message)
        end
        taken_turn = taken_turn or claimed
        if not taken_turn and message then
            turn.leave(backend, name, short)
            return { output = `The landing turn held for {short} was already gone.` }
        end
        if not taken_turn then
            turn.leave(backend, name, short)
            return failure(`Agent {name} holds no landing turn for card {short}.`)
        end
        local released, reason = turn.release(backend, taken_turn)
        if not released then
            return failure(reason)
        end
        return { output = `Gave back the landing turn held for {short}.` }
    end
    if message and not lost then
        return failure(message)
    end
    if card.done then
        return failure(`Card {short} is done. There is nothing to land.`)
    end
    if taken_turn then
        local extended, extend_message, details = turn.extend(backend, taken_turn, seconds)
        if extended then
            return {
                output = `Renewed the landing turn held for {short} for {seconds} more seconds.`,
            }
        end
        message = extend_message
        local code = details and details.code
        if code == turn.RenewReason.CAPPED then
            turn.release(backend, taken_turn)
            return failure(message)
        end
        if code == turn.RenewReason.NOT_NOTED then
            return failure(message)
        end
        if turn.held(backend, name, short) then
            return failure(message)
        end
    end
    taken_turn, message = wiring.await_turn({
        backend = backend,
        name = name,
        id = card.id,
        short = short,
        wait = turn_wait,
        take = { hold = true, seconds = seconds },
    })
    if not taken_turn then
        return failure(`Card {short} cannot take the landing turn. {message}`)
    end
    return {
        output = `Holding the landing turn for {short} for {seconds} seconds. Rebase, then run \`dev board land {short}\`, which lands under it. Run \`dev board turn {short}\` again to renew it, or add \`--release\` to give it back.`,
    }
end

return M
