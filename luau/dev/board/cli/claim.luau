--!strict
local claims = require("@dev/board/claims")
local clock = require("@dev/board/clock")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local config = require("@dev/config")
local core = require("@dev/board/core")
local device = require("@dev/board/device")
local epics = require("@dev/board/epics")
local gates = require("@dev/board/cli/gates")
local guards = require("@dev/board/guards")
local initboard = require("@dev/board/initboard")
local preview = require("@dev/board/preview")
local move = require("@dev/board/cli/move")
local open = require("@dev/board/open")
local pomb = require("@dev/board/pomb")
local read = require("@dev/board/cli/read")
local runcard = require("@dev/board/runcard")
local runner = require("@dev/board/runner")
local setup = require("@dev/board/setup")
local shape = require("@dev/shape")
local text = require("@dev/text")
local vcs = require("@dev/vcs")
local ws = require("@dev/cmd/ws")

---The board subcommands that take and release a claim, keep a run card and make a board.
local M = {}

local failure = guards.failure
local usage = guards.usage
local agent_name = guards.agent_name
local claimant = runner.claimant
local find_card = common.find_card
local stages_of = common.stages_of
local ON_FLAG = gates.ON_FLAG

local ADMIN_SCOPE = "admin"
local DRY_ADMIN =
    "Dry run: reading with the lead token and signing in as no admin. A step the lead token cannot read is named below."
local CLIENT_CHARS = 80
local FROM_FLAG = "--from"
local LEAD_TOKEN_SET =
    "Set it to a `pass:`, `keychain:`, `age:`, `env:`, `file:` or `sops:` reference"

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = common.Result

---Makes the workspace of a card, which returns its folder, why there is none and whether it is new.
export type Maker = (root: string, short: string, on: string?) -> (string?, string?, boolean?)

---Finds the workspace folder of a card, nil when it has none.
export type Finder = (root: string, short: string) -> string?

---What a take reads besides the flags, which tests replace.
export type TakeOpts = gates.WaitOpts & {
    ---makes a card's workspace, `new_workspace` when nil
    new_workspace: Maker?,
    ---finds a card's workspace, `workspace_of` when nil
    workspace_of: Finder?,
}

---The two cards of a stacked take and the claim that took.
type NoteStackOpts = {
    ---the card that took
    card: core.Card,
    ---the card its workspace starts on
    on: core.Card,
    ---the fence of the taker's claim
    fence: number,
}

---Roles that take an Icebox or Backlog card unplanned
local PLANNING_ROLES: { [string]: boolean } = { planner = true, scoper = true }

---Make the workspace of a card that a take claimed, or find the one it already has.
---@param root absolute path of the project root dev runs in
---@param short the card's short id, which names its workspace
---@param on nil when unset, the short id of the card whose change the workspace starts on
---@return path the workspace folder, nil when none was made
---@return why what stopped it, nil when the project has no version control
---@return fresh true when this call made the workspace
function M.new_workspace(root: string, short: string, on: string?): (string?, string?, boolean?)
    if not vcs.backend(root) then
        return nil, nil, nil
    end
    local found = ws.path(root, short)
    if found then
        return found, nil, nil
    end
    local path, message, code = ws.make(
        root,
        short,
        function() end,
        { on = on, warn = command.note }
    )
    if path then
        return path, nil, true
    end
    return nil, message or `the version control command exited {code}`, nil
end

---Find the folder of a card's workspace.
---@param root absolute path of the project root dev runs in
---@param short the card's short id, which names its workspace
---@return path the workspace folder, nil when the card has none
function M.workspace_of(root: string, short: string): string?
    return ws.path(root, short)
end

---Count a card's children and say whether it is an epic.
---@param backend the board
---@param card the card
---@return the card's family, nil when the board failed
---@return the reason the board could not be read, nil when it was read
local function family_shape(backend: core.Backend, card: core.Card): (gates.Shape?, string?)
    if card.epic == nil and card.kind ~= core.Kind.EPIC then
        return { children = 0, epic = false }, nil
    end
    local family, why = backend:family(card.id)
    if not family then
        return nil, why
    end
    return { children = family.children and family.children.total or 0, epic = true }, nil
end

---Say whether a planner or scoper takes a card in the column where it plans.
---@param stages the board's columns
---@param card the card
---@param name the agent name from --as, nil for the environment's
---@return plans true for a planner or scoper taking an Icebox or Backlog card
local function plans_card(stages: core.Stages, card: core.Card, name: string?): boolean
    local role = core.agent_role(claimant(name))
    return role ~= nil
        and PLANNING_ROLES[role] == true
        and (card.column == stages.icebox or card.column == stages.backlog)
end

---Read the card that a take with `--on` starts on, refusing one that is not in flight or has no
---workspace.
---@param backend the board
---@param card the card being taken
---@param word the card word that `--on` names
---@param finder_opts the workspace finder, injected by tests
---@return the card to start on, nil on a failure
---@return the failure, nil when the card may start on it
local function stack_base(
    backend: core.Backend,
    card: core.Card,
    word: string,
    finder_opts: TakeOpts?
): (core.Card?, Result?)
    local stages = stages_of(backend)
    local base, err = find_card(backend, word)
    if not base then
        return nil, err
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local under = base.id:sub(1, core.MIN_PREFIX)
    if base.id == card.id then
        return nil, failure(`Card {short} cannot start on itself.`)
    end
    if
        base.column ~= stages.progress
        and base.column ~= stages.review
        and base.column ~= stages.verify
    then
        return nil,
            failure(
                `Card {under} is in {base.column}, not in {stages.progress}, {stages.review} or {stages.verify}, so card {short} cannot start on it.`
            )
    end
    local root = backend.root
    if root and vcs.backend(root) then
        local override = finder_opts and finder_opts.workspace_of
        local find: Finder = override or M.workspace_of
        if not find(root, under) then
            return nil,
                failure(`Card {under} has no workspace, so card {short} has no change to start on.`)
        end
    end
    return base, nil
end

---Note on both cards that the taken card's workspace starts on the other card's change.
---@param backend the board
---@param opts the two cards and the claim
local function note_stack(backend: core.Backend, opts: NoteStackOpts)
    -- Name the two cards and the way to post a note on one
    local short = opts.card.id:sub(1, core.MIN_PREFIX)
    local under = opts.on.id:sub(1, core.MIN_PREFIX)

    ---Post one note, and say on standard error when the board refused it.
    ---@param id the card to note on
    ---@param body the note
    ---@param fence the claim's fence, nil when the note is not the taker's
    ---@param note_opts the note's kind, nil for the default
    local function post(id: string, body: string, fence: number?, note_opts: core.NoteOpts?)
        local ok, message = backend:note(id, body, fence, note_opts)
        if not ok then
            command.note(
                `Card {short} is stacked on {under}, but a note was not posted. {message or ""}`
            )
        end
    end

    -- Note on each card that the two are stacked
    post(
        opts.card.id,
        `stacked: the workspace starts on card {under}'s change, and landing waits until card {under} has landed.`,
        opts.fence,
        { kind = core.NoteKind.STATUS }
    )
    post(
        opts.on.id,
        `stacked: card {short} was taken with {ON_FLAG} {under}, and its workspace builds on this card's change. Rewriting this change rebases it.`,
        nil,
        nil
    )
end

---Refuse a take that `--from` cannot satisfy: a card with no claim, another holder or itself.
---@param card the card being taken
---@param from the name `--from` gives
---@param name the agent name from --as, nil for the environment's
---@return the failure, nil when the hand-off may go on
local function from_refusal(card: core.Card, from: string, name: string?): Result?
    local short = card.id:sub(1, core.MIN_PREFIX)
    if card.claimant == nil then
        return failure(`Card {short} has no claim. {FROM_FLAG} has nothing to take over.`)
    end
    if card.claimant ~= from then
        return failure(`Card {short} is claimed by {card.claimant}, not by {from}.`)
    end
    if from == claimant(name) then
        return failure(`{from} already holds card {short}.`)
    end
    return nil
end

---Claim a card once, refusing with the full-column code when the in-flight limit is full.
---@param backend the board
---@param opts the parsed flags
---@param word the card word, nil when none was given
---@param maker_opts the workspace maker, injected by tests
---@return the output, or a message and the exit code
local function take_once(
    backend: core.Backend,
    opts: command.Opts,
    word: string?,
    maker_opts: TakeOpts?
): Result
    -- Read the flags and find the card
    if word == nil then
        return usage("Needs a card.")
    end
    local name, why = agent_name(shape.text(opts.as))
    if why then
        return why
    end
    local limit, bad = runner.limit(shape.text(opts.max_size))
    if bad then
        return bad
    end
    local card, err = find_card(backend, word)
    if not card then
        return assert(err)
    end
    local from = shape.text(opts.from)
    local short = card.id:sub(1, core.MIN_PREFIX)
    if from then
        local refused = from_refusal(card, from, name)
        if refused then
            return refused
        end
    end

    -- Read the card the workspace starts on
    local on: core.Card?
    local on_word = shape.text(opts.on)
    if on_word then
        local why_on
        on, why_on = stack_base(backend, card, on_word, maker_opts)
        if not on then
            return assert(why_on)
        end
    end

    -- Refuse a card the runner may not take
    local refused = runner.refusal(card, limit)
    if refused then
        return refused
    end
    local stages = stages_of(backend)
    if not plans_card(stages, card, name) then
        refused = gates.blocker_refusal(backend, card, on)
        if refused then
            return refused
        end
    end
    local rival = not from and card.claimant ~= nil and card.claimant ~= claimant(name)
    if card.claimant == nil or from then
        local shaped = runner.shape_refusal(name)
        if shaped then
            return shaped
        end
    end
    if
        card.claimant == nil
        and gates.before_work(stages, card)
        and not plans_card(stages, card, name)
    then
        local family, why_family = family_shape(backend, card)
        if not family then
            return failure(why_family or "")
        end
        refused = gates.size_refusal(card) or gates.ready_refusal(backend, card, family)
        if refused then
            return refused
        end
    end
    local limited = card.column ~= stages.progress and not claims.read(card.id) and not rival
    if limited then
        refused = runner.limited(backend, card, stages.progress)
        if refused then
            return runner.full(refused.message or "")
        end
    end

    -- Hand the claim over, then take it
    if from then
        local held = claims.read(card.id)
        local fence = held and held.fence
        local released, stuck, reason, detail = backend:release(card.id, fence, from)
        if not released then
            return failure(core.release_refusal(reason, stuck, detail, fence))
        end
        claims.stop(card.id)
    end
    local result, fence = runner.claim_card(backend, card, name)
    if not fence then
        local refusal = result.message
        if rival and refusal and refusal:find("owned by", 1, true) then
            result.message =
                `{refusal} To take it over, run dev board take {short} {FROM_FLAG} {card.claimant}.`
        end
        return result
    end
    if card.column == stages.ready then
        local moved, stuck, refusal = backend:move(card.id, stages.progress, {
            fence = fence,
            force = core.labelled(card, core.TRUNK_BLOCKER) or nil,
        })
        if not moved then
            claims.stop(card.id)
            backend:release(card.id, fence)
            return failure(core.move_refusal(refusal, stuck, stages.progress))
        end
        card.column = stages.progress
    end
    local reason, detail, lost = clock.follow(backend, card, card.column, claimant(name))
    if reason then
        command.note(
            common.clock_note(
                `Took card {short}, but its clock did not follow.`,
                reason,
                detail or ""
            )
        )
    end
    if lost then
        result.output = `{result.output or ""}\n{common.dropped_line(card, lost, detail or "")}`
    end
    if from then
        local ok, message = backend:note(
            card.id,
            `handoff: {from} released the claim and {claimant(name)} took it`,
            fence,
            { kind = core.NoteKind.STATUS }
        )
        if not ok then
            command.note(`Took card {short}, but the handoff note was not posted. {message or ""}`)
        end
    end

    -- Make the workspace of a card that is in flight
    local root = backend.root
    if root and card.column == stages.progress and card.kind ~= core.Kind.EPIC then
        local under = on and on.id:sub(1, core.MIN_PREFIX)
        local override = maker_opts and maker_opts.new_workspace
        local make: Maker = override or M.new_workspace
        local path, why_made, fresh = make(root, short, under)
        if path then
            result.output = `{result.output or ""}\nworkspace {path}`
            if on and fresh then
                result.output = `{result.output}\nstacked on {under}`
                note_stack(backend, { card = card, on = on, fence = fence })
            elseif on then
                command.note(
                    `Card {short} already had a workspace, so {ON_FLAG} did not stack it on card {under}.`
                )
            end
        elseif why_made then
            command.note(
                `Took card {short}, but its workspace was not made. {text.sentence(why_made)}`
            )
        end
    end
    read.warn_file_overlaps(backend, card)
    return read.claimed_view(backend, card, result)
end

---Claim a card, and with `--wait SECONDS` try again while the in-flight limit is full.
---@param backend the board
---@param opts the parsed flags
---@param word the card word, nil when none was given
---@param time_opts how to sleep and tell time
---@return the result of the last try
local function take_card(
    backend: core.Backend,
    opts: command.Opts,
    word: string?,
    time_opts: TakeOpts?
): Result
    local take_wait, bad_wait = gates.wait_seconds(opts)
    if not take_wait then
        return assert(bad_wait)
    end
    return gates.until_room(take_wait, time_opts, function()
        return take_once(backend, opts, word, time_opts)
    end)
end

---Claim a card, retrying a full in-flight limit until room frees when `--wait` is given.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed arguments
---@return the result of the last try
function M.take(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    return take_card(backend, opts, shape.text(args.card), nil)
end

---Claim a card from the words after `take`, which tests call with their own sleep and workspace.
---@param backend the board
---@param argv the arguments after `take`
---@param take_opts how to sleep, tell time and make a workspace
---@return the result of the last try
function M.take_words(backend: core.Backend, argv: { string }, take_opts: TakeOpts?): Result
    backend.stages = backend.stages or core.stages(backend.column_map, backend:done_columns() or {})
    local opts, parsed = common.reparse("take", argv)
    if not opts then
        -- The reparse call returns the usage error in the second slot when it gives no flags
        return parsed :: Result
    end
    return take_card(backend, opts, shape.text(shape.field(parsed, "card")), take_opts)
end

---Give up the claim that `take` made on a card.
---@param backend the board
---@param _opts the parsed flags
---@param args the parsed arguments
---@return the output, or a message and the exit code
function M.release(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    if word == nil then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return assert(err)
    end
    local held = claims.read(card.id)
    if not held then
        return failure(`No claim was taken for {word} with \`dev board take\`.`)
    end
    local ok, message, reason, detail = backend:release(card.id, held.fence)
    if not ok then
        return failure(core.release_refusal(reason, message, detail, held.fence))
    end
    claims.stop(card.id)
    local stuck, cause = clock.follow(backend, card, nil, "")
    if stuck then
        command.note(common.clock_note("Released, but the clock did not stop.", stuck, cause or ""))
    end
    return { output = `released {card.id:sub(1, core.MIN_PREFIX)}, fence {held.fence}` }
end

---Keep a session's orders and resume steps on one run card.
---@param backend the board
---@param opts the parsed flags
---@param run runs one board subcommand
---@return the run's outcome
function M.run(backend: core.Backend, opts: command.Opts, run: move.Runner): Result
    return runcard.run(
        backend,
        { orders = shape.text(opts.orders), ["end"] = opts["end"] == true },
        {
            dispatch = run,
            add = function(home: core.Backend, argv: { string })
                return run("add", argv, home)
            end,
            find_card = function(home: core.Backend, word: string?)
                return find_card(home, word or "")
            end,
            card_line = common.card_line,
            under = epics.under,
            name_chars = setup.NAME_CHARS,
        }
    )
end

---Write why the layout change stopped.
---@param message the backend's message
---@param reason what `initboard.run` named
---@return the sentence
local function init_refusal(message: string, reason: initboard.Reason?): string
    if reason == initboard.Reason.NEEDS_ADMIN then
        return (text.sentence(message):gsub("%.$", ""))
            .. ". This token may not change this board, so run `dev board init --admin`."
    end
    return text.sentence(message)
end

---Print one warning from the layout change, with the hint when the token may not change the board.
---@param line a `Warning`, or a finished sentence
---@param detail the backend's message for a `Warning`
---@param reason what `initboard.run` named
local function init_warning(line: string, detail: string?, reason: initboard.Reason?)
    if line == initboard.Warning.ROLES_UNREADABLE then
        line = `Agent roles were not checked. The roles list could not be read. {detail or ""}`
    end
    command.note(if reason then init_refusal(line, reason) else line)
end

---Read an open board as the layout `initboard.run` changes.
---@param backend the open board
---@return the same board, typed as a layout
local function layout_of(backend: unknown): core.Layout
    -- Both backends implement the layout methods, but their receiver types do not say so
    return backend :: core.Layout
end

---Say how many changes the layout change made.
---@param name the board's name
---@param changes how many changes were made
---@param done whether every step ran, false when one was left undone
---@param dry whether the run wrote nothing
---@return the line to print
local function changes_line(name: string, changes: number, done: boolean, dry: boolean): string
    if changes == 0 and done then
        return `Board {name} already follows the standard. Nothing changed.`
    end
    local line = `board {name}: {text.count(changes, "change")}`
    return if dry then `{line} (dry run, nothing written)` else line
end

---Bring a local board to the standard.
---@param ctx the command context
---@param name the `--name` flag, nil when none was given
---@param admin whether `--admin` was given
---@param dry whether `--dry-run` was given
---@return code the exit code
local function init_local(ctx: command.Ctx, name: string?, admin: boolean, dry: boolean): number
    if admin then
        command.usage_error(ctx, "--admin applies to a Pomb board, not a local one")
    end
    if dry then
        command.usage_error(ctx, "--dry-run applies to a Pomb board, not a local one")
    end
    local found = open.settings(ctx)
    if name and name ~= found.name then
        command.usage_error(ctx, `--name {name} is not the [board] name {found.name}`)
    end
    local backend, message = open.open(found)
    if not backend then
        return command.die(message or "")
    end
    local changes, why, reason = initboard.run(layout_of(backend), found.name, command.say, {
        stages = core.stages(found.columns, nil, nil, core.gate_of(backend)),
        limit_stages = setup.config_limit_stages(ctx),
        lanes = setup.config_lanes(ctx),
        warn_first_lane = false,
        warn = init_warning,
    })
    if not changes then
        return command.die(init_refusal(why or "", reason))
    end
    command.say(changes_line(found.name, changes, true, false))
    return 0
end

---Write why the device sign-in ended with no token.
---@param reason the reason `device.pair` named
---@param detail the url and curl exit, or the status and Pomb's message
---@return the sentence
local function sign_in_refusal(reason: device.Reason?, detail: device.Detail?): string
    local Reason = device.Reason
    local info: device.Detail = detail or {}
    if reason == Reason.UNREACHABLE then
        return `Cannot reach {info.url} (curl exit {info.curl_exit}).`
    elseif reason == Reason.UNREADABLE then
        return "Pomb sent an answer dev cannot read."
    elseif reason == Reason.REFUSED then
        local said = info.message
        local tail = if said then `{(said:gsub("%.$", ""))}.` else "no message."
        return `Pomb answered {info.status}: {tail}`
    elseif reason == Reason.NO_CODE then
        return "Pomb sent a sign-in with no code."
    elseif reason == Reason.BAD_TOKEN then
        return "Pomb sent a token that is not plain text."
    elseif reason == Reason.DENIED then
        return "The sign-in was denied."
    elseif reason == Reason.EXPIRED then
        return "The sign-in was not approved in time."
    elseif reason == Reason.UNKNOWN then
        return "Pomb no longer knows this sign-in."
    elseif reason == Reason.QUOTA then
        return "The account holds too many tokens. Revoke one and run it again."
    end
    return "The sign-in ended for a reason dev does not know."
end

---Make or bring a board to the standard, for `dev board init`.
---@param ctx the command context
---@param init_opts the parsed flags, `name`, `admin` and `dry_run`
---@return code the exit code
function M.init(ctx: command.Ctx, init_opts: command.Opts): number
    -- Read the flags and hand a local board to its own layout
    local admin = init_opts.admin == true
    local dry = init_opts.dry_run == true
    local flags: { [string]: string } = {}
    local flag_name = shape.text(init_opts.name)
    if flag_name then
        flags["--name"] = flag_name
    end
    if config.get(ctx.root, "board.backend") == core.Backend.LOCAL then
        return init_local(ctx, flag_name, admin, dry)
    end

    -- Open the board with the lead's token, or sign in as an admin, and never sign in on a dry run
    local limit_stages = setup.config_limit_stages(ctx)
    local with_lead = dry or not admin
    if with_lead and guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        command.die(common.not_lead_message("initializes a board"))
    end
    local name, missing = setup.board_name(ctx, flags)
    local url = shape.text(config.user("board.pomb.url"))
    local token = shape.text(config.user("board.pomb.lead_token"))
    if with_lead and token == nil then
        command.die(
            "The `lead_token` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`. "
                .. (
                    if dry
                        then LEAD_TOKEN_SET .. ", since a dry run signs in nowhere."
                        else LEAD_TOKEN_SET .. " or run with `--admin`."
                )
        )
    end
    if url == nil then
        return command.die(open.POMB_REFUSALS[pomb.Reason.BAD_URL])
    end
    local pomb_opts: pomb.Opts = {
        url = url,
        token = token,
        name = name,
        lead = with_lead,
        setting = open.LEAD_TOKEN_KEY,
    }
    local backend, refused = pomb.new(pomb_opts)
    if not backend then
        return command.die(open.POMB_REFUSALS[refused or pomb.Reason.BAD_URL])
    end
    backend.stages = core.stages(open.column_map(ctx.root))
    if dry and admin then
        command.note(DRY_ADMIN)
    end
    if admin and not dry then
        local client = `dev-board-init@{setup.host()}`
        local secret, sign_in_reason, detail = device.pair({
            url = pomb_opts.url,
            client_name = client:sub(1, CLIENT_CHARS),
            scope = ADMIN_SCOPE,
            say = print,
        })
        if not secret then
            return command.die(sign_in_refusal(sign_in_reason, detail))
        end
        backend:authorize(secret)
        local ok, message = backend:admin()
        if not ok then
            return command.die(message or "")
        end
    end

    -- Lay the board out and say what changed
    local layout = if dry then preview.wrap(backend) else layout_of(backend)
    local changes, why, init_reason = initboard.run(layout, name, command.say, {
        stages = backend.stages,
        waiting = true,
        limit_stages = limit_stages,
        lanes = setup.config_lanes(ctx),
        warn_first_lane = true,
        dry = dry,
        warn = init_warning,
    })
    if not changes then
        return command.die(init_refusal(why or "", init_reason))
    end
    if missing and dry then
        command.say("would write [board] to .dev/config.toml")
    elseif missing then
        local written, failed = setup.write_section(ctx.root, name)
        if not written then
            command.die(`Cannot write {ctx.root}/.dev/config.toml. {text.sentence(failed or "")}`)
        end
        command.say("wrote [board] to .dev/config.toml")
    end
    command.say(changes_line(name, changes, init_reason == nil, dry))
    if init_reason then
        command.die(init_refusal("Some steps were left undone", init_reason))
    end
    return 0
end

return M
