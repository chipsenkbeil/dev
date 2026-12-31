--!strict
local audit = require("@dev/board/audit")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local guards = require("@dev/board/guards")
local leadlog = require("@dev/board/leadlog")
local open = require("@dev/board/open")
local pomb = require("@dev/board/pomb")
local pombcli = require("@dev/board/pombcli")
local queue = require("@dev/board/queue")
local setup = require("@dev/board/cli/setup")
local shape = require("@dev/shape")
local stale = require("@dev/board/stale")
local tokenfile = require("@dev/board/tokenfile")
local trunk = require("@dev/board/trunk")
local unanswered = require("@dev/board/unanswered")
local wait = require("@dev/board/wait")

---The subcommands of the lead and the session: column flags, stale cards, the audit, the
---credential, tokens, seats, status, waiting and syncing the queue.
local M = {}

local usage = guards.usage
local failure = guards.failure
local find_card = common.find_card
local queue_unreadable = common.queue_unreadable
local SEAT_NAME_PATTERN = "^[%w_-]+$"
local DEVICE_CODE_PATTERN = "^[%w-]+$"
local CLEARS_BLOCKERS_FLAG = "--clears-blockers"
local BLOCKED_FLAG = "--blocked"
local GATE_PENDING_FLAG = "--gate-pending"

type Result = common.Result

---The column field each flag sets.
local COLUMN_SWITCHES: { [string]: string } = {
    clears_blockers = "clears_blockers",
    blocked = "is_blocked",
    gate_pending = "gate_pending",
}

---What a handler needs from the dispatcher to open a board and reach what it replays and reports.
export type Openers = {
    ---open the board and replay what queued while Pomb was unreachable
    open_board: (ctx: command.Ctx) -> (core.Backend, queue.Queue?),
    ---open the board with the lead's token, for the action named
    open_lead: (ctx: command.Ctx, action: string?, permission: string?) -> core.Backend,
    ---open the board with the `[board.pomb]` token for a lead's action
    open_configured: (ctx: command.Ctx, action: string) -> core.Backend,
    ---replay the queued changes, printing a line for each
    replay: (
        backend: core.Backend,
        pending: queue.Queue,
        say: (line: string) -> ()
    ) -> (number?, string?, queue.Reason?),
    ---print a line for each trigger pipeline whose newest run failed
    say_trunk: (
        ctx: command.Ctx,
        found: open.Settings,
        board_opener: () -> (core.Backend?, string?)
    ) -> (),
}

---Join the names a credential reaches or holds into one line.
---@param items the names, or the one word that stands for all of them
---@return line the names joined by commas, or `none`
local function name_list(items: { string } | string): string
    if type(items) == "string" then
        return items
    end
    if #items > 0 then
        return table.concat(items, ", ")
    end
    return "none"
end

---Show the credential behind the token in use.
---@param backend the board
---@return result the lines that describe the credential
function M.whoami(backend: core.Backend): Result
    local whoami = backend.whoami
    if not whoami then
        return failure("This board holds no credential. There is nobody to show.")
    end
    local who, message = whoami(backend)
    if not who then
        return failure(message)
    end
    local expires = if who.expires then os.date("!%Y-%m-%dT%H:%M:%SZ", who.expires) else "never"
    local lines = {
        `name: {who.name}`,
        `kind: {who.kind}`,
        `scope: {who.scope}`,
        `role: {who.role or "none"}`,
        `label: {who.label or "none"}`,
        `issuer: {who.issuer or "none"}`,
        `expires: {expires}`,
        `boards: {name_list(who.boards)}`,
        `permissions: {name_list(who.permissions)}`,
        `all: {if who.all then "yes" else "no"}`,
        `setting: {who.setting}`,
    }
    local drift: { string } = {}
    if who.drift and #who.drift.beyond > 0 then
        drift[#drift + 1] = `beyond {table.concat(who.drift.beyond, ", ")}`
    end
    if who.drift and #who.drift.lacks > 0 then
        drift[#drift + 1] = `lacks {table.concat(who.drift.lacks, ", ")}`
    end
    lines[#lines + 1] = `drift: {if #drift > 0 then table.concat(drift, "; ") else "none"}`
    if who.preset then
        table.insert(lines, 5, `preset: {who.preset}`)
    end
    return { output = table.concat(lines, "\n") }
end

---Show the permission catalog.
---@param backend the board
---@return result one line for each permission
function M.permissions(backend: core.Backend): Result
    local permissions = backend.permissions
    if not permissions then
        return failure("This board holds no credential. There is no catalog to show.")
    end
    local catalog, message = permissions(backend)
    if not catalog then
        return failure(message)
    end
    local lines: { string } = {}
    for i, entry in ipairs(catalog) do
        local presets = if #entry.presets > 0 then table.concat(entry.presets, ", ") else "none"
        lines[i] = `{entry.name} ({entry.group}): {presets}`
    end
    return { output = table.concat(lines, "\n") }
end

---Set the flags of a column.
---@param backend the board
---@param opts the flags, `clears_blockers`, `blocked` and `gate_pending`
---@param args the named arguments, `name`
---@return result the confirmation
function M.column(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.name)
    if word == nil then
        return usage("Needs a column name.")
    end
    local fields: { [string]: boolean } = {}
    for flag, field in pairs(COLUMN_SWITCHES) do
        local value = opts[flag]
        if value ~= nil then
            if value ~= "on" and value ~= "off" then
                local dashed = flag:gsub("_", "-")
                return usage(`The --{dashed} flag takes on or off.`)
            end
            fields[field] = value == "on"
        end
    end
    if next(fields) == nil then
        return usage(`Needs {CLEARS_BLOCKERS_FLAG}, {BLOCKED_FLAG} or {GATE_PENDING_FLAG}.`)
    end
    local rows, message = backend:columns()
    if not rows then
        return failure(message)
    end
    local name: string? = nil
    for _, column in ipairs(rows) do
        if column.name:lower() == word:lower() then
            name = column.name
        end
    end
    if not name then
        return failure(`The board has no column {word}.`)
    end
    local done
    done, message = backend:set_column(name, fields)
    if not done then
        return setup.board_edit_failure(backend, message)
    end
    return { output = `Set the flags of {name}.` }
end

---Report the cards that sat in a column too long.
---@param backend the board
---@param opts the flags, `days` and `icebox_days`
---@param _args the named arguments, which `stale` has none of
---@param now the time in seconds since the epoch that the days count from, the clock when nil
---@return result the report
function M.stale(
    backend: core.Backend,
    opts: command.Opts,
    _args: command.Args,
    now: number?
): Result
    return stale.stale(backend, opts, now)
end

---List the cards holding an outside comment that no later comment answers.
---@param backend the board
---@param opts the flags, `all_boards` and `json`
---@param args the named arguments, `card`
---@return result the rows and the warnings
function M.unanswered(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local only: core.Card?
    local word = shape.text(args.card)
    if word then
        if opts.all_boards == true then
            return usage("A card word and --all-boards cannot go together.")
        end
        local found, refused = find_card(backend, word)
        if not found then
            return refused or failure("The card could not be read.")
        end
        only = found
    end
    local report = unanswered.unanswered(backend, opts, only)
    return {
        output = report.output,
        message = report.message,
        code = report.code,
        warnings = report.warnings,
    }
end

---List the cards that carry the decided label, or with `--ticks` the ticks a lead made.
---@param backend the board
---@param opts the flags, `ticks` and `since`
---@param _args the named arguments, which `audit` has none of
---@param now the time in seconds since the epoch that `--since` counts back from, the clock when nil
---@return result the table of cards or ticks
function M.audit(
    backend: core.Backend,
    opts: command.Opts,
    _args: command.Args,
    now: number?
): Result
    local since = shape.text(opts.since)
    if opts.ticks ~= true then
        if since then
            return usage("The --since flag needs --ticks.")
        end
        local report = audit.audit(backend)
        return { output = report.output, message = report.message, code = report.code }
    end
    local days: number? = nil
    if since then
        days = if since:find("^%d+$") then tonumber(since) else nil
        if not days or days < 1 then
            return usage(`The --since flag needs a whole number of days, 1 or more: {since}.`)
        end
    end
    local report = audit.ticks(backend, days, now)
    return { output = report.output, message = report.message, code = report.code }
end

---Write the lead log line of a lead-only action that succeeded, failing when it is not written.
---@param backend the board, opened with the lead's token
---@param action the command and its arguments
---@return code 0 once the line is written, else 1
function M.logged(backend: core.Backend, action: string): number
    local why = leadlog.record(backend, action)
    if why then
        return command.die(`The command succeeded, but its lead log line was not written: {why}`)
    end
    return 0
end

---Issue a role token as a child of the lead's token.
---@param ctx the command context
---@param opts the flags, `role`, `as`, `hours` and `renew`
---@param _args the named arguments, which `token mint` has none of
---@param openers how to open the board
---@return code the exit code
function M.token_mint(
    ctx: command.Ctx,
    opts: command.Opts,
    _args: command.Args,
    openers: Openers
): number
    local role, name = shape.text(opts.role), shape.text(opts.as)
    if not role or not name or name == "" then
        return command.usage_error(ctx, "needs --role ROLE and --as NAME")
    end
    local given = shape.text(opts.hours)
    local hours = if given and given:match("^%d+$") then tonumber(given) else nil
    if given and (not hours or hours < 1 or hours > pomb.MAX_TOKEN_HOURS) then
        return command.usage_error(
            ctx,
            `--hours takes a whole number from 1 to {pomb.MAX_TOKEN_HOURS}`
        )
    end
    local backend = openers.open_lead(ctx, "mints a role token")
    local mint = backend.mint
    if not mint then
        return command.die("A local board issues no role tokens.")
    end
    local issued, message = mint(backend, role, name, { hours = hours, renew = opts.renew == true })
    if not issued then
        return command.die(message or "")
    end
    local stamp = if issued.expires > 0
        then os.date("!%Y-%m-%dT%H:%M:%SZ", issued.expires)
        else "never"
    command.say(
        string.format(
            "minted role %s as %s, label %s, expires %s",
            issued.role,
            name,
            issued.label,
            stamp
        )
    )
    local action = `token mint --role {role} --as {name}`
    if hours then
        action ..= ` --hours {hours}`
    end
    if opts.renew == true then
        action ..= " --renew"
    end
    return M.logged(backend, action)
end

---Delete a role token.
---@param ctx the command context
---@param opts the flags, `as`
---@param _args the named arguments, which `token revoke` has none of
---@param openers how to open the board
---@return code the exit code
function M.token_revoke(
    ctx: command.Ctx,
    opts: command.Opts,
    _args: command.Args,
    openers: Openers
): number
    local name = shape.text(opts.as)
    if not name or name == "" then
        return command.usage_error(ctx, "needs --as NAME")
    end
    local backend = openers.open_lead(ctx, "revokes a role token")
    local revoke = backend.revoke
    if not revoke then
        return command.die("A local board issues no role tokens.")
    end
    local done, message = revoke(backend, name)
    if not done then
        return command.die(message or "")
    end
    command.say(
        if done.revoked
            then `Revoked the role token of {name}`
            else `Nothing was left to revoke for {name}.`
    )
    return M.logged(backend, `token revoke --as {name}`)
end

---Make an agent role.
---@param ctx the command context
---@param opts the flags, `permission`
---@param args the named arguments, `name`
---@param openers how to open the board
---@return code the exit code
function M.role_add(
    ctx: command.Ctx,
    opts: command.Opts,
    args: command.Args,
    openers: Openers
): number
    local name = shape.text(args.name)
    local permissions = common.listed(opts.permission)
    if not name or not permissions then
        return command.usage_error(ctx, "needs NAME and at least one --permission")
    end
    local backend = openers.open_configured(ctx, "makes an agent role")
    local add = backend.add_role
    if not add then
        return command.die("A local board has no agent roles.")
    end
    local made, message = add(backend, name, permissions)
    if not made then
        return command.die(message or "")
    end
    command.say(`added role {made.name} {made.id:sub(1, core.MIN_PREFIX)}`)
    return 0
end

---Grant an agent role on boards.
---@param ctx the command context
---@param _opts the flags, which `role grant` has none of
---@param args the named arguments, `name` and `boards`
---@param openers how to open the board
---@return code the exit code
function M.role_grant(
    ctx: command.Ctx,
    _opts: command.Opts,
    args: command.Args,
    openers: Openers
): number
    local name = shape.text(args.name)
    local boards = common.listed(args.boards)
    if not name or not boards then
        return command.usage_error(ctx, "needs NAME and at least one BOARD")
    end
    local backend = openers.open_configured(ctx, "grants an agent role")
    local grant = backend.grant_role
    if not grant then
        return command.die("A local board has no agent roles.")
    end
    local done, message = grant(backend, name, boards, function(board: string)
        command.say(`granted {name} on {board}`)
    end)
    if not done then
        return command.die(message or "")
    end
    return 0
end

---Approve a device pairing as an agent role, when the token holds the opt-in.
---@param ctx the command context
---@param opts the flags, `role`
---@param args the named arguments, `code`
---@param openers how to open the board
---@return code the exit code
function M.device_approve(
    ctx: command.Ctx,
    opts: command.Opts,
    args: command.Args,
    openers: Openers
): number
    local code, role = shape.text(args.code), shape.text(opts.role)
    if not code or not role then
        return command.usage_error(ctx, "needs CODE and --role NAME")
    elseif not code:find(DEVICE_CODE_PATTERN) then
        return command.usage_error(ctx, "CODE is the letters, digits and dashes the device shows")
    end
    local backend = openers.open_configured(ctx, "approves a device pairing")
    local approve, whoami = backend.approve_device, backend.whoami
    if not approve or not whoami then
        return command.die("A local board has no device pairings.")
    end
    local who, why = whoami(backend)
    if not who then
        return command.die(why or "")
    end
    if not who.issues_roots then
        return command.die(
            "The token in `[board.pomb] token` lacks the issues_roots opt-in, which only the browser sets when it makes a token. Approve the pairing in the browser, or make an opted-in token there."
        )
    end
    local approved, message = approve(backend, code, role)
    if not approved then
        return command.die(message or "")
    end
    command.say(`approved {code} as {role}`)
    return 0
end

---Open a seat of a card again, and note who held it.
---@param ctx the command context
---@param _opts the flags, which `seat reset` has none of
---@param args the named arguments, `card` and `seat`
---@param openers how to open the board
---@return code the exit code
function M.seat_reset(
    ctx: command.Ctx,
    _opts: command.Opts,
    args: command.Args,
    openers: Openers
): number
    local word, seat = shape.text(args.card), shape.text(args.seat)
    if word == nil or seat == nil then
        return command.usage_error(ctx, "needs CARD and SEAT")
    elseif not seat:find(SEAT_NAME_PATTERN) then
        return command.usage_error(
            ctx,
            "SEAT is a seat name such as code, style, test or recheck-code"
        )
    end
    local found = open.settings(ctx)
    if found.backend ~= core.Backend.POMB then
        return command.die("A local board has no seats to reset.")
    end
    local backend = openers.open_lead(ctx, "resets a seat", "seats.manage")
    local card, err = find_card(backend, word)
    if not card then
        return command.die(err and err.message or "")
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local reset = backend.reset_seat
    if not reset then
        return command.die("A local board has no seats to reset.")
    end
    local done, why, missing, previous = reset(backend, card.id, seat)
    if not done then
        if missing then
            return command.die(
                string.format(
                    "The reset of seat %s on card %s needs the %s permission, and Pomb refused this token (%s).",
                    seat,
                    short,
                    missing,
                    why or ""
                )
            )
        end
        return command.die(why or "")
    end
    if not previous then
        command.say(string.format("Added seat %s to card %s, open.", seat, short))
        return 0
    end
    local holder = previous.holder or "no one"
    local verdict = previous.verdict or "no verdict"
    command.say(
        `Reset seat {seat} on card {short}. It was held by {holder} with verdict {verdict}, and is open again.`
    )
    local body = `The lead reset seat {seat}. It was held by {holder} with verdict {verdict}.`
    local noted, note_why = backend:note(card.id, body, nil, { kind = core.NoteKind.DECISION })
    if not noted then
        return command.die(
            `Seat {seat} on card {short} was reset, but its decision note failed ({note_why}). It was held by {holder} with verdict {verdict}.`
        )
    end
    return 0
end

---List the reviewer seats of a board.
---@param ctx the command context
---@param opts the flags, `board`
---@param _args the named arguments, which `seat ls` has none of
---@param openers how to open the board
---@return code the exit code
function M.seat_ls(
    ctx: command.Ctx,
    opts: command.Opts,
    _args: command.Args,
    openers: Openers
): number
    local found = open.settings(ctx)
    local other = shape.text(opts.board)
    if found.backend ~= core.Backend.POMB and other == nil then
        return command.die("A local board has no seats.")
    end
    local backend = openers.open_board(ctx)
    if other ~= nil then
        local home, why = guards.other_home(backend, other)
        if not home then
            return command.die(why or "")
        end
        backend = home
    end
    local seats, message = backend:board_seats()
    if not seats then
        return command.die(message or "")
    end
    if #seats == 0 then
        command.say("No seats.")
        return 0
    end
    for _, seat in ipairs(seats) do
        command.say(string.format("%s %s", seat.name, seat.role or "?"))
    end
    return 0
end

---Print the cards that wait on the owner, on every board the token sees.
---@param found the board settings
local function print_needs_human(found: open.Settings)
    local backend, message = open.open(found)
    if not backend then
        command.die(message or "")
        return
    end
    local rows, unreadable = backend:needs_human()
    if not rows then
        command.die(if type(unreadable) == "string" then unreadable else "")
        return
    end
    if #rows == 0 then
        command.say("No cards.")
    else
        local cells: { { string } } = {}
        for i, row in ipairs(rows) do
            cells[i] = {
                row.board,
                row.id:sub(1, core.MIN_PREFIX),
                `blocks {row.blocks}`,
                row.state,
                row.epic,
                row.name,
                row.link,
            }
        end
        command.say(table.concat(core.table_lines(cells), "\n"))
    end
    if type(unreadable) == "table" and #unreadable > 0 then
        command.say(`unreadable: {table.concat(unreadable, ", ")}`)
    end
end

---Print the board, its queue, its tokens and the failed trigger pipelines.
---@param ctx the command context
---@param opts the flags, `all`
---@param _args the named arguments, which `status` has none of
---@param openers how to open the board and report the trunk
---@return code the exit code
function M.status(
    ctx: command.Ctx,
    opts: command.Opts,
    _args: command.Args,
    openers: Openers
): number
    local found = open.settings(ctx)
    command.say(`backend: {found.backend}`)
    command.say(`board: {found.name}`)
    if found.backend == core.Backend.POMB then
        command.say(pombcli.status_line())
        local pending = queue.new(found.name)
        local waiting, why, reason = pending:count()
        if not waiting then
            command.note(
                `{queue_unreadable(pending.path, reason, why or "")} The queue is left in place.`
            )
        elseif waiting > 0 then
            local backend = open.open(found)
            if backend then
                openers.replay(backend, pending, command.note)
            end
            local left = pending:count()
            if left and left > 0 then
                command.say(`queued: {left}`)
            end
        end
    end
    local soon, expired = tokenfile.expiring(os.time())
    if soon > 0 or expired > 0 then
        command.say(string.format("tokens: %d expire within an hour, %d expired", soon, expired))
    end
    if opts.all == true then
        print_needs_human(found)
    end
    openers.say_trunk(ctx, found, function()
        return open.open(found)
    end)
    local behind = trunk.behind_line(ctx.root, found.name)
    if behind then
        command.say(behind)
    end
    local backend, why = open.open(found)
    local block: string?
    if backend then
        block, why = epics.inflight(backend)
    end
    if block then
        command.say(block)
    elseif why then
        command.note(`The epics in flight could not be read: {why}`)
    end
    return 0
end

---Wait on the board for a change that matters to the caller.
---@param ctx the command context
---@param opts the flags the wait takes
---@param _args the named arguments, which `wait` has none of
---@param openers how to open the board
---@return code the exit code
function M.wait(ctx: command.Ctx, opts: command.Opts, _args: command.Args, openers: Openers): number
    local found = open.settings(ctx)
    if found.backend ~= core.Backend.POMB then
        return command.die("A local board has nothing to wait on.")
    end
    local backend = openers.open_board(ctx)
    local result = wait.wait(backend, opts, { stem = wait.cursor_path(found.name) })
    if result.message then
        if result.code == guards.USAGE then
            return command.usage_error(ctx, result.message)
        end
        return command.die(result.message)
    end
    command.say(result.output or "")
    return 0
end

---Replay the changes queued while Pomb was unreachable.
---@param ctx the command context
---@param _opts the flags, which `sync` has none of
---@param _args the named arguments, which `sync` has none of
---@param openers how to open the board and replay the queue
---@return code the exit code
function M.sync(
    ctx: command.Ctx,
    _opts: command.Opts,
    _args: command.Args,
    openers: Openers
): number
    local found = open.settings(ctx)
    if found.backend ~= core.Backend.POMB then
        return command.die("A local board has nothing to sync.")
    end
    local pending = queue.new(found.name)
    local waiting, message, reason = pending:count()
    if not waiting then
        return command.die(
            `{queue_unreadable(pending.path, reason, message or "")} The queue is left in place.`
        )
    end
    if waiting == 0 then
        command.say("Nothing is queued.")
        return 0
    end
    local backend, why = open.open(found)
    if not backend then
        return command.die(why or "")
    end
    local left
    left, message, reason = openers.replay(backend, pending, print)
    if not left then
        return command.die(
            `{queue_unreadable(pending.path, reason, message or "")} The queue is left in place.`
        )
    end
    if left > 0 then
        command.say(`queued: {left}`)
        return 1
    end
    command.say("synced")
    return 0
end

return M
