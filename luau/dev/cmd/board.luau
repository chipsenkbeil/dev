--!strict
local claim = require("@dev/board/cli/claim")
local cli_setup = require("@dev/board/cli/setup")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local config = require("@dev/config")
local core = require("@dev/board/core")
local cycle = require("@dev/board/cli/cycle")
local diff = require("@dev/board/diff")
local edit = require("@dev/board/cli/edit")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local migrate = require("@dev/board/migrate")
local move = require("@dev/board/cli/move")
local open = require("@dev/board/open")
local os = require("@dev/os")
local pomb = require("@dev/board/pomb")
local queue = require("@dev/board/queue")
local read = require("@dev/board/cli/read")
local roadmap = require("@dev/board/roadmap")
local runcard = require("@dev/board/runcard")
local session = require("@dev/board/cli/session")
local setup = require("@dev/board/setup")
local shape = require("@dev/shape")
local trunk = require("@dev/board/trunk")
local ui = require("@dev/ui")
local wait = require("@dev/board/wait")
local write = require("@dev/board/cli/write")

local USAGE = guards.USAGE
local FAILURE = guards.FAILURE
local queue_unreadable = common.queue_unreadable
local not_lead_message = common.not_lead_message
local QUEUE_RULES = common.QUEUE_RULES
local reparse = common.reparse
local idempotent = common.idempotent

local agent_name = guards.agent_name
local index_of = require("@dev/text").index_of
local LEAD_TOKEN_KEY = open.LEAD_TOKEN_KEY
local REVIEWER_TOKEN_KEY = open.REVIEWER_TOKEN_KEY
local VERIFIER_TOKEN_KEY = open.VERIFIER_TOKEN_KEY
local NO_BIN = "This board keeps no recycle bin. Dev cannot delete a card from it."
local AS_FLAG = guards.AS_FLAG
local QUEUED_NOTICE = "queued: Pomb unreachable, will sync"

export type Result = common.Result

---The flags and arguments of a subcommand's words.
type Parsed = {
    ---the parsed flags
    opts: command.Opts,
    ---the parsed arguments
    args: command.Args,
    ---the words after `--`, nil when none were given
    passthrough: { string }?,
}

---A subcommand that runs against a board, parsed.
type Handler = (
    backend: core.Backend,
    opts: command.Opts,
    args: command.Args,
    now: number?,
    screen: ui.Context?,
    raw: cycle.Raw
) -> Result

---A subcommand that parses its own words.
type Internal = (
    backend: core.Backend,
    argv: { string },
    now: number?,
    screen: ui.Context?
) -> Result

local M = {}

local commands: { [string]: Handler } = {}

local internal: { [string]: Internal } = {}

---Parse the words of a subcommand.
---@param sub the subcommand
---@param argv the words after the subcommand
---@return parsed the flags and arguments, nil when the words are wrong
---@return failed the usage error, set when parsed is nil
local function parse(sub: string, argv: { string }): (Parsed?, Result?)
    local opts, rest, passthrough = reparse(sub, argv)
    if not opts then
        -- reparse puts the usage error in the second slot when it returns no flags
        return nil, rest :: Result
    else
        -- reparse puts the parsed arguments in the second slot when it returns flags
        return { opts = opts, args = rest :: command.Args, passthrough = passthrough }, nil
    end
end

---Parse the words of a subcommand, or print the usage error and exit.
---@param ctx the command context
---@param sub the subcommand
---@param argv the words after the subcommand
---@return parsed the flags and arguments
local function parse_or_usage(ctx: command.Ctx, sub: string, argv: { string }): Parsed
    local parsed, failed = parse(sub, argv)
    if not parsed then
        return command.usage_error(ctx, assert(failed).message or "")
    end
    return parsed
end

---Run one board subcommand against a backend, parsing its words through the subcommand's spec.
---@param sub the subcommand, such as `ls`, `move` or `outcome`
---@param argv the words after the subcommand
---@param backend the board
---@param now the time in seconds since the epoch that `stale` counts from, the clock when nil
---@param screen the terminal `ls` and `show` draw for, left nil for the plain text
---@return result the output, or a message and the exit code
function M.run(
    sub: string,
    argv: { string },
    backend: core.Backend,
    now: number?,
    screen: ui.Context?
): Result
    if not backend.loaded then
        local finished = backend:done_columns() or {}
        core.retarget(backend, backend.column_map, backend.root, finished)
    end
    if internal[sub] then
        return internal[sub](backend, argv, now, screen)
    end
    local parsed, failed = parse(sub, argv)
    if not parsed then
        return assert(failed)
    end
    return commands[sub](
        backend,
        parsed.opts,
        parsed.args,
        now,
        screen,
        { passthrough = parsed.passthrough }
    )
end

---Run one board subcommand with the clock and no screen.
---@param sub the subcommand
---@param argv the words after the subcommand
---@param backend the board
---@return result the output, or a message and the exit code
local function dispatch(sub: string, argv: { string }, backend: core.Backend): Result
    return M.run(sub, argv, backend)
end

---File a card the way dev does for a red trunk run, which may carry the trunk-blocker label.
---
---Only Luau code reaches this: no command line, flag or env var selects it.
---@param backend the board
---@param argv the words after `add`
---@return result the id of the new card, or the refusal
function M.file_by_dev(backend: core.Backend, argv: { string }): Result
    if not backend.loaded then
        local finished = backend:done_columns() or {}
        core.retarget(backend, backend.column_map, backend.root, finished)
    end
    local parsed, failed = parse("add", argv)
    if not parsed then
        return assert(failed)
    end
    return write.add_by_dev(backend, parsed.opts, parsed.args)
end

commands.ls = read.ls
commands.next = read.next
commands.notes = read.notes
commands.history = read.history
commands.flow = read.flow
commands.roadmap = roadmap.run
commands.show = read.show
commands.questions = read.questions
commands["seat need"] = read.seat_need
commands.diff = diff.run
commands.add = write.add
commands.note = write.note
commands.edit = write.edit
commands.size = write.size
commands.label = write.label
commands.outcome = write.outcome
commands.checks = write.checks
commands.move = move.move
commands.order = move.order
commands.ask = move.ask
commands.answer = move.answer
commands.escalate = move.escalate
M.move = move.move_words
M.move_proved = move.move_proved
M.clean_up = move.clean_up
M.workspace_work = move.workspace_work
local closes_epic = move.closes_epic
commands.attach = cli_setup.attach
commands.boards = cli_setup.boards
commands.columns = cli_setup.columns
commands.limits = cli_setup.limits
commands.links = cli_setup.links
commands.lint = cli_setup.lint

function commands.discard(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    return move.discard(backend, opts, args, dispatch)
end

internal.discard_move = move.discard_move

commands.time = edit.time
commands.rename = edit.rename
commands.allow = edit.allow
commands.tests = edit.tests
commands.paths = edit.paths
commands.link = edit.link
commands.unlink = edit.unlink
commands.epic = edit.epic
commands.due = edit.due
commands.delete = edit.delete
commands.restore = edit.restore
commands.attachments = edit.attachments
commands.detach = edit.detach
commands.replace = edit.replace
commands.download = edit.download

commands.check = cycle.check
commands.review = cycle.review
commands.lift = cycle.lift
commands.land = cycle.land
commands.turn = cycle.turn

function commands.ship(
    backend: core.Backend,
    opts: command.Opts,
    _args: command.Args,
    _now: number?,
    _screen: ui.Context?,
    raw: cycle.Raw
): Result
    return cycle.ship(backend, opts, raw, dispatch)
end

M.new_workspace = claim.new_workspace
M.workspace_of = claim.workspace_of

commands.whoami = session.whoami
commands.permissions = session.permissions
commands.column = session.column
commands.stale = session.stale
commands.audit = session.audit
commands.unanswered = session.unanswered
commands["migrate waiting"] = migrate.run

commands.take = claim.take
commands.release = claim.release

function commands.session(backend: core.Backend, opts: command.Opts): Result
    return claim.run(backend, opts, dispatch)
end

M.take = claim.take_words

local settings = open.settings

---Read the description of a card from `--file` or standard input.
---@param argv the words after `edit`
---@return words the words for `edit` that name the card and hold the description
---@return message what is wrong with the words, set when words is nil
local function description_args(argv: { string }): ({ string }?, string?)
    local parsed, failed = parse("edit", argv)
    if not parsed then
        return nil, assert(failed).message
    end
    local opts, args = parsed.opts, parsed.args
    local card = shape.text(args.card)
    if card == nil or args.text ~= nil then
        return nil, "Needs a card, and the description from --file PATH or standard input."
    end
    local body_text: string
    local file = shape.text(opts.file)
    if file then
        local text, message = fs.read(file)
        if not text then
            return nil, `Cannot read {file}: {tostring(message)}.`
        end
        body_text = text
    elseif os.isatty(0) then
        return nil, "Needs the description from --file PATH or standard input."
    else
        body_text = os.stdin:read("*a") or ""
    end
    body_text = body_text:gsub("%s+$", "")
    if body_text == "" then
        return nil, "The new description is empty."
    end
    local board = shape.text(opts.board)
    if board then
        return { card, "--board", board, body_text }, nil
    end
    return { card, body_text }, nil
end

---Read the text of a note from `--file`, kept whole in one word after a double dash.
---@param argv the words after `note`
---@param opts the parsed flags
---@return words the words with the flag replaced by the file's text, nil when refused
---@return message what is wrong with the words, set when words is nil
local function note_file_args(argv: { string }, opts: command.Opts): ({ string }?, string?)
    local file = shape.text(opts.file)
    if not file then
        return nil, "The --file flag needs a path."
    end
    local kept: { string } = {}
    local skip = false
    for _, word in ipairs(argv) do
        if skip then
            skip = false
        elseif word == "--file" then
            skip = true
        elseif not word:find("^%-%-file=") then
            kept[#kept + 1] = word
        end
    end
    local parsed = parse("note", kept)
    if not parsed then
        return nil, "The --file flag takes no other text."
    end
    if #shape.words(parsed.args.text) > 0 then
        return nil, "The --file flag takes no other text."
    end
    local text, message = fs.read(file)
    if not text then
        return nil, `Cannot read {file}: {tostring(message)}.`
    end
    text = text:gsub("%s+$", "")
    if text == "" then
        return nil, `The file {file} holds no text.`
    end
    kept[#kept + 1] = "--"
    kept[#kept + 1] = text
    return kept, nil
end

local function brief(entry: queue.Entry): string
    return entry.sub .. " " .. tostring(entry.args[1])
end

---Replay the changes queued while Pomb was unreachable, oldest first.
---
---A change Pomb refuses is reported and dropped. A change that finds Pomb
---unreachable again stays queued with the ones behind it.
---@param backend the Pomb board
---@param pending the board's queue
---@param say prints one line
---@return left how many changes are still queued, nil when the queue could not be used
---@return message why the queue could not be used, nil when it was used
---@return reason the kind of failure when the queue could not be loaded
local function replay(
    backend: core.Backend,
    pending: queue.Queue,
    say: (line: string) -> ()
): (number?, string?, queue.Reason?)
    local drained, message, reason = pending:drain(function(entry: queue.Entry): queue.Replay
        if not QUEUE_RULES[entry.sub] or type(entry.args) ~= "table" then
            local card = if type(entry.args) == "table" then " " .. tostring(entry.args[1]) else ""
            say(
                `dropped {tostring(entry.sub)}{card}: dev no longer has that command.`
                    .. " Run it again by its new name."
            )
            return queue.Replay.DONE
        end
        local result = M.run(entry.sub, entry.args, backend)
        if not result.message then
            say("synced " .. brief(entry))
            return queue.Replay.DONE
        elseif
            pomb.unreachable(backend:failure(result.message), idempotent(entry.sub, entry.args))
        then
            say("Pomb is still unreachable, " .. brief(entry) .. " stays queued")
            return queue.Replay.STOP
        end
        say("dropped " .. brief(entry) .. ": " .. result.message)
        return queue.Replay.DONE
    end)
    if not drained then
        return nil, message, reason
    end
    return pending:count()
end

local function stderr_line(line: string)
    command.note(line)
end

local function stderr_news(line: string)
    if not line:find("^Pomb is still unreachable") then
        stderr_line(line)
    end
end

---Open the board and replay what queued while Pomb was unreachable.
---@param ctx the command context
---@return backend the board
---@return pending the board's queue, nil on a local board
local function open_board(ctx: command.Ctx): (core.Backend, queue.Queue?)
    local found = settings(ctx)
    local backend, message = open.open(found)
    if not backend then
        return command.die(message or ""), nil
    end
    local pending: queue.Queue? = nil
    if found.backend == core.Backend.POMB then
        pending = queue.new(found.name)
        local waiting, why, reason = pending:count()
        if not waiting then
            stderr_line(
                queue_unreadable(pending.path, reason, why or "") .. " The queue is left in place."
            )
        elseif waiting > 0 then
            replay(backend, pending, stderr_news)
        end
    end
    return backend, pending
end

---Open the board with the lead's token, for the action named.
---@param ctx the command context
---@param action what the lead does with the token, nil for deleting a card
---@param permission the permission the action needs, nil when it names none
---@return backend the board
local function open_lead(ctx: command.Ctx, action: string?, permission: string?): core.Backend
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        return command.die(not_lead_message(action))
    end
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        return command.die(NO_BIN)
    end
    if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
        return command.die(
            "The `lead_token` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
                .. (
                    permission
                        and " The `" .. permission .. "` permission needs the lead token."
                    or ""
                )
        )
    end
    local backend, message = open.open(found, { token_key = LEAD_TOKEN_KEY })
    if not backend then
        return command.die(message or "")
    end
    return backend
end

local CREDENTIALS: { [string]: string } = {
    worker = "token",
    lead = LEAD_TOKEN_KEY,
    reviewer = REVIEWER_TOKEN_KEY,
    verifier = VERIFIER_TOKEN_KEY,
}

local function unknown_credential(name: string): string
    return `No credential is named {name}. The names are worker, lead, reviewer and verifier.`
end

---Open the board with the token one setting names, whatever the agent is called.
---@param ctx the command context
---@param key the `[board.pomb]` setting that names the token
---@return backend the board
local function open_credential(ctx: command.Ctx, key: string): core.Backend
    if key == LEAD_TOKEN_KEY then
        return open_lead(ctx, "shows the lead credential")
    end
    if config.user("board.pomb." .. key) == nil then
        return command.die(
            "The `"
                .. key
                .. "` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
        )
    end
    local backend, message = open.open(settings(ctx), { token_key = key, named = true })
    if not backend then
        return command.die(message or "")
    end
    return backend
end

---Open the board with the `[board.pomb]` token for a lead's action, whatever the agent is called.
---@param ctx the command context
---@param action what the lead does with the token
---@return backend the board
local function open_configured(ctx: command.Ctx, action: string): core.Backend
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        return command.die(not_lead_message(action))
    end
    if settings(ctx).backend ~= core.Backend.POMB then
        return command.die("A local board has no agent roles or device pairings.")
    end
    return open_credential(ctx, CREDENTIALS.worker)
end

---Print a line for each trigger pipeline whose newest run failed, filing a card for it.
---@param ctx the command context
---@param found the board settings
---@param board_opener opens the board when a card is to be filed
function M.say_trunk(
    ctx: command.Ctx,
    found: open.Settings,
    board_opener: () -> (core.Backend?, string?)
)
    local line = trunk.report(ctx.root, found.name, board_opener, M.file_by_dev)
    if line then
        command.say(line)
    end
end

M.wait = wait.wait

---What the session handlers need from this dispatcher to open a board and report the trunk.
local OPENERS: session.Openers = {
    open_board = open_board,
    open_lead = open_lead,
    open_configured = open_configured,
    replay = replay,
    say_trunk = function(
        ctx: command.Ctx,
        found: open.Settings,
        board_opener: () -> (core.Backend?, string?)
    )
        return M.say_trunk(ctx, found, board_opener)
    end,
}

---Bind a session handler to the openers the dispatcher holds.
local function with_openers(
    handler: (
        ctx: command.Ctx,
        opts: command.Opts,
        args: command.Args,
        openers: session.Openers
    ) -> number
): (ctx: command.Ctx, opts: command.Opts, args: command.Args) -> number
    return function(ctx: command.Ctx, opts: command.Opts, args: command.Args): number
        return handler(ctx, opts, args, OPENERS)
    end
end

local OWN_HANDLERS: { [string]: (ctx: command.Ctx, opts: command.Opts, args: command.Args) -> number } =
    {
        ["init"] = claim.init,
        ["token mint"] = with_openers(session.token_mint),
        ["token revoke"] = with_openers(session.token_revoke),
        ["role add"] = with_openers(session.role_add),
        ["role grant"] = with_openers(session.role_grant),
        ["device approve"] = with_openers(session.device_approve),
        ["seat reset"] = with_openers(session.seat_reset),
        ["seat ls"] = with_openers(session.seat_ls),
        ["status"] = with_openers(session.status),
        ["wait"] = with_openers(session.wait),
        ["sync"] = with_openers(session.sync),
    }

---The words of a subcommand with the environment's ticker added to an outcome tick.
---@param argv the words after `outcome`
---@param opts the parsed flags
---@return words the words, with `--as NAME` when a tick named no one and DEV_AGENT is set
local function env_ticker(argv: { string }, opts: command.Opts): { string }
    if opts.tick == nil or opts.as ~= nil then
        return argv
    end
    local name = agent_name()
    if not name then
        return argv
    end
    local with: { string } = {}
    for index, word in ipairs(argv) do
        with[index] = word
    end
    with[#with + 1] = AS_FLAG
    with[#with + 1] = name
    return with
end

local LEAD_TOKEN_READS: { [string]: string } = {
    answer = "answers",
    questions = "lists questions",
}

---Choose the backend a subcommand runs against, the lead's for the ones that need its token.
---@param sub the subcommand
---@param ctx the command context
---@param opts the parsed flags
---@param argv the words after the subcommand
---@return backend the board the subcommand runs against
---@return pending the queue of changes to replay, nil on the lead's board
local function backend_for(
    sub: string,
    ctx: command.Ctx,
    opts: command.Opts,
    argv: { string }
): (core.Backend, queue.Queue?)
    local lead_agent = function(): boolean
        return guards.is_lead(os.getenv("DEV_AGENT") or "", false)
    end
    local verb: string? = LEAD_TOKEN_READS[sub]
    local kind = shape.text(opts.kind)
    if sub == "note" and kind ~= nil and kind:lower() == core.NoteKind.DECISION then
        verb = "sends a decision note"
    end
    local pomb_board = function(): boolean
        return settings(ctx).backend == core.Backend.POMB
    end
    local credential = shape.text(opts.credential)
    if sub == "delete" then
        return open_lead(ctx), nil
    elseif verb and pomb_board() and lead_agent() then
        if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
            return command.die(
                `A lead {verb} with the lead token. Set \`lead_token\` in \`[board.pomb]\` in \`~/.config/dev/config.toml\`.`
            ),
                nil
        end
        return open_lead(ctx, verb), nil
    elseif sub == "outcome" and opts.delete ~= nil and pomb_board() then
        return open_lead(ctx, "deletes an outcome", "subtasks.delete"), nil
    elseif sub == "limits" and opts.set ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit", "columns.edit"), nil
    elseif sub == "limits" and opts.mode ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit mode", "columns.edit"), nil
    elseif sub == "column" and pomb_board() then
        return open_lead(ctx, "sets a column flag", "columns.edit"), nil
    elseif sub == "whoami" and credential ~= nil then
        local key = CREDENTIALS[credential]
        if key == nil then
            return command.usage_error(ctx, unknown_credential(credential)), nil
        end
        if pomb_board() then
            return open_credential(ctx, key), nil
        end
    end
    local backend, pending = open_board(ctx)
    if sub == "move" and pomb_board() then
        if closes_epic(backend, argv) then
            return open_lead(ctx, "closes an epic", "epics.manage"), nil
        end
    end
    return backend, pending
end

---The lead log line of a subcommand that opens the lead credential and changes the board.
---@param sub the subcommand
---@param opts the parsed flags
---@param argv the words after the subcommand
---@return action the command and its arguments, nil when the subcommand is not logged
local function lead_action(sub: string, opts: command.Opts, argv: { string }): string?
    if sub == "column" or (sub == "limits" and (opts.set ~= nil or opts.mode ~= nil)) then
        return `{sub} {table.concat(argv, " ")}`
    end
    return nil
end

---Run one board subcommand for the command line: open the board, run it and print the result.
---@param sub the subcommand, `ls` or `token mint`
---@param spec_ctx the command context, whose `argv` holds the words after the subcommand
---@return code the exit code
function M.invoke(sub: string, spec_ctx: command.Ctx): number
    local ctx = table.clone(spec_ctx)
    ctx.usage = nil
    local argv = ctx.argv
    if sub == "ship" and ctx.dashed and #(ctx.passthrough or {}) == 0 then
        return command.usage_error(ctx, "Needs a command after --.")
    end
    if sub == "ship" and ctx.passthrough and #ctx.passthrough > 0 and not index_of(argv, "--") then
        argv = { table.unpack(argv) }
        argv[#argv + 1] = "--"
        for _, word in ipairs(ctx.passthrough) do
            argv[#argv + 1] = word
        end
    end
    local parsed = parse_or_usage(ctx, sub, argv)
    local opts = parsed.opts
    local own = OWN_HANDLERS[sub]
    if own then
        return own(ctx, opts, parsed.args)
    end
    if sub == "session" and opts.orders ~= nil and not opts["end"] then
        local _, refused = runcard.precheck({ orders = shape.text(opts.orders) }, setup.NAME_CHARS)
        if refused then
            if refused.code == USAGE then
                return command.usage_error(ctx, refused.message or "")
            end
            command.note(refused.message or "")
            return refused.code or FAILURE
        end
        setup.ensure_board(ctx, function(making: command.Ctx): number
            local init_opts = reparse("init", making.argv)
            return claim.init(making, init_opts or {})
        end)
    end
    if sub == "edit" then
        local described, why = description_args(argv)
        if not described then
            return command.usage_error(ctx, why or "")
        end
        argv = described
        opts = parse_or_usage(ctx, sub, argv).opts
    end
    if sub == "note" and opts.file ~= nil then
        local filed, why = note_file_args(argv, opts)
        if not filed then
            return command.usage_error(ctx, why or "")
        end
        argv = filed
        opts = parse_or_usage(ctx, sub, argv).opts
    end
    if sub == "outcome" then
        argv = env_ticker(argv, opts)
        opts = parse_or_usage(ctx, sub, argv).opts
    end
    if sub == "lint" then
        local strict = config.get(ctx.root, "board.lint.strict")
        if strict ~= nil and type(strict) ~= "boolean" then
            return command.die("The `strict` setting of `[board.lint]` must be true or false.")
        end
        if strict and not opts.strict then
            argv = { "--strict", table.unpack(argv) }
        end
    end
    local backend, pending = backend_for(sub, ctx, opts, argv)
    local result =
        M.run(sub, argv, backend, nil, (sub == "ls" or sub == "show") and ui.context() or nil)
    if result.message then
        local note = sub == "note" and (opts.edit ~= nil or opts.delete ~= nil)
        local queued = result.queue
        local named_tick = opts.tick ~= nil and shape.text(opts.as) ~= nil
        local form_skips = sub == "outcome" and (opts.convert or opts.delete ~= nil or named_tick)
        if
            not queued
            and QUEUE_RULES[sub]
            and not result.unqueued
            and not note
            and not form_skips
        then
            queued = { { sub = sub, args = argv } }
        end
        if
            pending
            and queued
            and pomb.unreachable(
                backend:failure(result.message),
                idempotent(queued[1].sub, queued[1].args)
            )
        then
            for _, entry in ipairs(queued) do
                local ok, why, reason = pending:push(entry.sub, entry.args)
                if not ok then
                    return command.die(
                        result.message
                            .. " The change could not be queued. "
                            .. queue_unreadable(pending.path, reason, why or "")
                    )
                end
            end
            command.say(QUEUED_NOTICE)
            return 0
        end
        if result.code == USAGE then
            return command.usage_error(ctx, result.message)
        end
        command.note(result.message)
        return result.code or FAILURE
    end
    if result.page then
        ui.page((result.output or "") .. "\n")
    else
        command.say(result.output or "")
    end
    os.stdout:flush()
    for _, line in ipairs(result.warnings or {}) do
        stderr_line(line)
    end
    local logged = lead_action(sub, opts, argv)
    if logged and (result.code or 0) == 0 and settings(ctx).backend == core.Backend.POMB then
        local code = session.logged(backend, logged)
        if code ~= 0 then
            return code
        end
    end
    if sub == "next" then
        M.say_trunk(ctx, settings(ctx), function()
            return backend, nil
        end)
    end
    return result.code or 0
end

return M
