--!nonstrict
-- Strict typing is adopted folder by folder.
local core = require("@dev/board/core")
local open = require("@dev/board/open")
local setup = require("@dev/board/setup")
local config = require("@dev/config")
local os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local pomb = require("@dev/board/pomb")
local queue = require("@dev/board/queue")
local runcard = require("@dev/board/runcard")
local store = require("@dev/board/store")
local ui = require("@dev/ui")
local command = require("@dev/command")
local wait = require("@dev/board/wait")
local claim = require("@dev/board/cli/claim")
local common = require("@dev/board/cli/common")
local cycle = require("@dev/board/cli/cycle")
local edit = require("@dev/board/cli/edit")
local move = require("@dev/board/cli/move")
local read = require("@dev/board/cli/read")
local session = require("@dev/board/cli/session")
local cli_setup = require("@dev/board/cli/setup")
local write = require("@dev/board/cli/write")

local USAGE = guards.USAGE
local FAILURE = guards.FAILURE
local queue_unreadable = common.queue_unreadable
local not_lead_message = common.not_lead_message
local QUEUE_RULES = common.QUEUE_RULES
local reparse = common.reparse
local idempotent = common.idempotent
local home_of = common.home_of
local named_column = common.named_column
local named_lane = common.named_lane
local unready = common.unready
local named_field_problem = common.named_field_problem

local agent_name = guards.agent_name
local index_of = require("@dev/text").index_of
local LEAD_TOKEN_KEY = open.LEAD_TOKEN_KEY
local REVIEWER_TOKEN_KEY = open.REVIEWER_TOKEN_KEY
local VERIFIER_TOKEN_KEY = open.VERIFIER_TOKEN_KEY
local NO_BIN = "This board keeps no recycle bin. Dev cannot delete a card from it."
local AS_FLAG = guards.AS_FLAG
local QUEUED_NOTICE = "queued: Pomb unreachable, will sync"

export type Result = common.Result

local M = {}

local commands = {}

commands.ls = read.ls
commands.next = read.next
commands.notes = read.notes
commands.history = read.history
commands.flow = read.flow
commands.show = read.show
commands.questions = read.questions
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

function commands.discard(backend, opts, args)
    return move.discard(backend, opts, args, M.run)
end

local internal = {}

internal.discard_move = move.discard_move

commands.time = edit.time
commands.rename = edit.rename
commands.allow = edit.allow
commands.tests = edit.tests
commands.files = edit.files
commands.link = edit.link
commands.unlink = edit.unlink
commands.epic = edit.epic
commands.due = edit.due
commands.delete = edit.delete
commands.restore = edit.restore
commands.attachments = edit.attachments
commands.detach = edit.detach
commands.download = edit.download

commands.check = cycle.check
commands.review = cycle.review
commands.land = cycle.land
commands.turn = cycle.turn

function commands.ship(backend, opts, _, _, _, raw)
    return cycle.ship(backend, opts, raw, M.run)
end

M.new_workspace = claim.new_workspace
M.workspace_of = claim.workspace_of

commands.whoami = session.whoami
commands.permissions = session.permissions
commands.column = session.column
commands.stale = session.stale
commands.audit = session.audit

commands.take = claim.take
commands.release = claim.release

function commands.run(backend, opts)
    return claim.run(backend, opts, M.run)
end

M.take = claim.take_words

---Run one board subcommand against a backend, parsing its words through the subcommand's spec.
---@param sub string the subcommand, such as `ls`, `move` or `outcome`
---@param argv string[] the words after the subcommand
---@param backend the board
---@param now integer? the time in seconds since the epoch that `stale` counts from, the clock when nil
---@param screen the terminal `ls` draws for, left nil for the plain lines
---@return the output, or a message and the exit code
function M.run(sub, argv, backend, now, screen)
    local finished = backend:done_columns() or {}
    core.retarget(backend, backend.column_map, backend.root, finished)
    if internal[sub] then
        return internal[sub](backend, argv, now, screen)
    end
    local opts, args, passthrough = reparse(sub, argv)
    if not opts then
        return args
    end
    return commands[sub](
        backend,
        opts,
        args,
        now,
        screen,
        { argv = argv, passthrough = passthrough }
    )
end

local settings = open.settings

local function description_args(argv)
    local opts, args = reparse("edit", argv)
    if not opts then
        return nil, args.message
    end
    if args.card == nil or args.text ~= nil then
        return nil, "Needs a card, and the description from --file PATH or standard input."
    end
    local body_text, message
    if opts.file then
        body_text, message = fs.read(opts.file)
        if not body_text then
            return nil, "Cannot read " .. opts.file .. ": " .. tostring(message) .. "."
        end
    elseif os.isatty(0) then
        return nil, "Needs the description from --file PATH or standard input."
    else
        body_text = os.stdin:read("*a")
    end
    body_text = body_text:gsub("%s+$", "")
    if body_text == "" then
        return nil, "The new description is empty."
    end
    if opts.board then
        return { args.card, "--board", opts.board, body_text }
    end
    return { args.card, body_text }
end

local function brief(entry)
    return entry.sub .. " " .. tostring(entry.args[1])
end

---Replay the changes queued while Pomb was unreachable, oldest first.
---
---A change Pomb refuses is reported and dropped. A change that finds Pomb
---unreachable again stays queued with the ones behind it.
---@param backend the Pomb board
---@param pending the board's queue
---@param say prints one line
---@return how many changes are still queued, nil when the queue could not be used
---@return why the queue could not be used, nil when it was used
---@return the kind of failure when the queue could not be loaded
local function replay(backend, pending, say)
    local drained, message, reason = pending:drain(function(entry)
        if not QUEUE_RULES[entry.sub] or type(entry.args) ~= "table" then
            say("dropped " .. tostring(entry.sub) .. ": not a change dev queues")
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

local function stderr_line(line)
    command.note(line)
end

local function stderr_news(line)
    if not line:find("^Pomb is still unreachable") then
        stderr_line(line)
    end
end

local function open_board(ctx)
    local found = settings(ctx)
    local backend, message = open.open(found)
    if not backend then
        command.die(message)
    end
    local pending
    if found.backend == core.Backend.POMB then
        pending = queue.new(found.name)
        local waiting, why, reason = pending:count()
        if not waiting then
            stderr_line(
                queue_unreadable(pending.path, reason, why) .. " The queue is left in place."
            )
        elseif waiting > 0 then
            replay(backend, pending, stderr_news)
        end
    end
    return backend, pending
end

local function open_lead(ctx, action, permission)
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        command.die(not_lead_message(action))
    end
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        command.die(NO_BIN)
    end
    if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
        command.die(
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
        command.die(message)
    end
    return backend
end

local CREDENTIALS = {
    worker = "token",
    lead = LEAD_TOKEN_KEY,
    reviewer = REVIEWER_TOKEN_KEY,
    verifier = VERIFIER_TOKEN_KEY,
}

local function unknown_credential(name: string): string
    return `No credential is named {name}. The names are worker, lead, reviewer and verifier.`
end

---Open the board with the token one setting names, whatever the agent is called.
local function open_credential(ctx, key: string): core.Backend
    if key == LEAD_TOKEN_KEY then
        return open_lead(ctx, "shows the lead credential")
    end
    if config.user("board.pomb." .. key) == nil then
        command.die(
            "The `"
                .. key
                .. "` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
        )
    end
    local backend, message = open.open(settings(ctx), { token_key = key, named = true })
    if not backend then
        command.die(message)
    end
    return backend
end

---Print a line for each trigger pipeline whose newest run failed, filing a card for it.
---@param ctx the command context
---@param found the board settings
---@param board_opener opens the board when a card is to be filed
function M.say_trunk(ctx: command.Ctx, found: any, board_opener: () -> (any, string?))
    local line = require("@dev/board/trunk").report(
        ctx.root,
        found.name,
        board_opener,
        function(on, argv)
            return M.run("add", argv, on)
        end
    )
    if line then
        command.say(line)
    end
end

M.wait = wait.wait

---What the session handlers need from this dispatcher to open a board and report the trunk.
local OPENERS = {
    open_board = open_board,
    open_lead = open_lead,
    replay = replay,
    say_trunk = function(ctx, found, board_opener)
        return M.say_trunk(ctx, found, board_opener)
    end,
}

---Bind a session handler to the openers the dispatcher holds.
local function with_openers(handler)
    return function(ctx, opts, args)
        return handler(ctx, opts, args, OPENERS)
    end
end

local OWN_HANDLERS = {
    ["init"] = claim.init,
    ["token mint"] = with_openers(session.token_mint),
    ["token revoke"] = with_openers(session.token_revoke),
    ["seat reset"] = with_openers(session.seat_reset),
    ["seat ls"] = with_openers(session.seat_ls),
    ["status"] = with_openers(session.status),
    ["wait"] = with_openers(session.wait),
    ["sync"] = with_openers(session.sync),
}

---The words of a subcommand with the environment's ticker added to an outcome tick.
---@param argv string[] the words after `outcome`
---@param opts table<string, any> the parsed flags
---@return string[] argv the words, with `--as NAME` when a tick named no one and DEV_AGENT is set
local function env_ticker(argv, opts)
    if opts.tick == nil or opts.as ~= nil then
        return argv
    end
    local name = agent_name()
    if not name then
        return argv
    end
    local with = {}
    for index, word in ipairs(argv) do
        with[index] = word
    end
    with[#with + 1] = AS_FLAG
    with[#with + 1] = name
    return with
end

local LEAD_TOKEN_READS = {
    answer = "answers",
    questions = "lists questions",
}

---Choose the backend a subcommand runs against, the lead's for the ones that need its token.
---@param sub string the subcommand
---@param ctx the command context
---@param opts table<string, any> the parsed flags
---@param argv string[] the words after the subcommand
---@return the board the subcommand runs against
---@return the queue of changes to replay, nil on the lead's board
local function backend_for(sub, ctx, opts, argv)
    local lead_agent = function()
        return guards.is_lead(os.getenv("DEV_AGENT") or "", false)
    end
    local verb = LEAD_TOKEN_READS[sub]
    if sub == "note" and opts.kind ~= nil and opts.kind:lower() == core.NoteKind.DECISION then
        verb = "sends a decision note"
    end
    local pomb_board = function()
        return settings(ctx).backend == core.Backend.POMB
    end
    if sub == "delete" then
        return open_lead(ctx)
    elseif verb and pomb_board() and lead_agent() then
        if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
            command.die(
                `A lead {verb} with the lead token. Set \`lead_token\` in \`[board.pomb]\` in \`~/.config/dev/config.toml\`.`
            )
        end
        return open_lead(ctx, verb)
    elseif sub == "outcome" and opts.delete ~= nil and pomb_board() then
        return open_lead(ctx, "deletes an outcome", "subtasks.delete")
    elseif sub == "limits" and opts.set ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit", "columns.edit")
    elseif sub == "limits" and opts.mode ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit mode", "columns.edit")
    elseif sub == "column" and pomb_board() then
        return open_lead(ctx, "sets a column flag", "columns.edit")
    elseif sub == "whoami" and opts.credential ~= nil then
        local key = CREDENTIALS[opts.credential]
        if key == nil then
            command.usage_error(ctx, unknown_credential(opts.credential))
        end
        if pomb_board() then
            return open_credential(ctx, key)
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

---Run one board subcommand for the command line: open the board, run it and print the result.
---@param sub string the subcommand, `ls` or `token mint`
---@param ctx the command context, whose `argv` holds the words after the subcommand
---@return integer code the exit code
function M.invoke(sub, ctx)
    local argv = ctx.argv
    if sub == "ship" and ctx.dashed and #(ctx.passthrough or {}) == 0 then
        command.usage_error(ctx, "Needs a command after --.")
    end
    if sub == "ship" and ctx.passthrough and #ctx.passthrough > 0 and not index_of(argv, "--") then
        argv = { table.unpack(argv) }
        argv[#argv + 1] = "--"
        for _, word in ipairs(ctx.passthrough) do
            argv[#argv + 1] = word
        end
    end
    local opts, args = reparse(sub, argv)
    if not opts then
        command.usage_error(ctx, args.message)
    end
    local own = OWN_HANDLERS[sub]
    if own then
        return own(ctx, opts, args)
    end
    if sub == "run" and opts.orders ~= nil and not opts["end"] then
        local _, refused = runcard.precheck(opts, setup.NAME_CHARS)
        if refused then
            if refused.code == USAGE then
                command.usage_error(ctx, refused.message)
            end
            command.note(refused.message)
            return refused.code or FAILURE
        end
        setup.ensure_board(ctx, function(making)
            local init_opts = reparse("init", making.argv)
            return claim.init(making, init_opts or {})
        end)
    end
    if sub == "edit" then
        local why
        argv, why = description_args(argv)
        if not argv then
            command.usage_error(ctx, why)
        end
        opts, args = reparse(sub, argv)
    end
    if sub == "outcome" then
        argv = env_ticker(argv, opts)
        opts, args = reparse(sub, argv)
    end
    if sub == "lint" then
        local strict = config.get(ctx.root, "board.lint.strict")
        if strict ~= nil and type(strict) ~= "boolean" then
            command.die("The `strict` setting of `[board.lint]` must be true or false.")
        end
        if strict and not opts.strict then
            argv = { "--strict", table.unpack(argv) }
        end
    end
    local backend, pending = backend_for(sub, ctx, opts, argv)
    local result = M.run(sub, argv, backend, nil, sub == "ls" and ui.context() or nil)
    if result.message then
        local note = sub == "note" and (opts.edit ~= nil or opts.delete ~= nil)
        local queued = result.queue
        local form_skips = sub == "outcome" and (opts.convert or opts.delete ~= nil)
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
                    command.die(
                        result.message
                            .. " The change could not be queued. "
                            .. queue_unreadable(pending.path, reason, why)
                    )
                end
            end
            command.say(QUEUED_NOTICE)
            return 0
        end
        if result.code == USAGE then
            command.usage_error(ctx, result.message)
        end
        command.note(result.message)
        return result.code or FAILURE
    end
    if result.page then
        ui.page(result.output .. "\n")
    else
        command.say(result.output)
    end
    os.stdout:flush()
    for _, line in ipairs(result.warnings or {}) do
        stderr_line(line)
    end
    if sub == "next" then
        M.say_trunk(ctx, settings(ctx), function()
            return backend
        end)
    end
    return result.code or 0
end

return M
