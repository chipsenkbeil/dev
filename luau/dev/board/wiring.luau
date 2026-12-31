--!strict
local core = require("@dev/board/core")
local check = require("@dev/board/check")
local activity = require("@dev/board/activity")
local claims = require("@dev/board/claims")
local conditions = require("@dev/board/conditions")
local config = require("@dev/config")
local fs = require("@dev/fs")
local os = require("@dev/os")
local text = require("@dev/text")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local landrows = require("@dev/board/landrows")
local landrun = require("@dev/board/landrun")
local pomb = require("@dev/board/pomb")
local hold = require("@dev/board/hold")
local remote = require("@dev/remote")
local runner = require("@dev/board/runner")
local select = require("@dev/board/select")
local scm = require("@dev/scm")
local standalone = require("@dev/standalone")
local store = require("@dev/board/store")
local trigger = require("@dev/board/trigger")
local trunk = require("@dev/board/trunk")
local turn = require("@dev/board/turn")
local unanswered = require("@dev/board/unanswered")
local vcs = require("@dev/vcs")
local command = require("@dev/command")
local clock = require("@dev/board/clock")
local shape = require("@dev/shape")
local time = require("@dev/time")

---The parsing, refusals and turn waits behind the `board` check and land commands.
local M = {}

local function usage(message: string): clock.Result
    local result = guards.usage(message)
    return { message = result.message, code = result.code }
end

local function failure(message: string?): clock.Result
    if message == nil then
        return { code = guards.FAILURE }
    end
    local result = guards.failure(message)
    return { message = result.message, code = result.code }
end

---Read the project root the runner set on the board before the command.
---@param backend the board
local function root_of(backend: core.Backend): string
    local root = backend.root
    assert(root, "The board's root is not set.")
    return root
end

---Read the stages the runner set on the board before the command.
---@param backend the board
local function stages_of(backend: core.Backend): core.Stages
    local stages = backend.stages
    assert(stages, "The board's stages are not set.")
    return stages
end

local function land_state(root: string): (check.State?, string)
    local state, message = land.state(root)
    return state, message or ""
end

local TIMEOUT_FLAG = "--timeout"
local RUN_FLAG = "--run"
local ROW_FLAG = "--row"
local ROWS_FLAG = "--rows"
local ROWS_CONFLICT = "The --rows flag does not take --run, --row, --expect-fail or several cards."
local HOLD_USAGE = "The --hold flag takes neither --expect-fail nor --run."
local MIN_RUN_COMMIT = 7
local REQUIRE_CHANGE_RUN = "board.land.require_change_run"
local REQUIRE_RECHECK = land.REQUIRE_RECHECK_KEY
local REVIEWER_TOKEN_SETTING = "board.pomb.reviewer_token"
local VERIFIER_TOKEN_SETTING = "board.pomb.verifier_token"
local RECORD_TRIES = 3
local RECORD_PAUSE_SECONDS = 2

---Check the parsed flags and card of `board check`.
---@param root the project root, whose config sets the default row wait
---@param given the flags the spec parsed
---@param card the card word, nil when none was given
---@return flags the checked flags, nil on a usage error
---@return err the usage error
local function check_options(
    root: string,
    given: CheckGiven,
    card: string?
): (CheckFlags?, clock.Result?)
    local opts: CheckParse = {
        expect_fail = given.expect_fail == true,
        hold = given.hold == true,
    }
    if opts.hold and (opts.expect_fail or given.run ~= nil) then
        return nil, usage(HOLD_USAGE)
    end
    if given.timeout ~= nil then
        local seconds = time.duration(given.timeout)
        if
            not seconds
            or seconds ~= math.floor(seconds)
            or seconds < 1
            or seconds > check.MAX_SECONDS
        then
            return nil,
                usage(
                    "The "
                        .. TIMEOUT_FLAG
                        .. " flag needs whole seconds or a duration such as 20m, from 1s to "
                        .. check.MAX_SECONDS
                        .. "s."
                )
        end
        opts.seconds = seconds
    end
    if given.run ~= nil then
        opts.run = given.run:match("^%x+$")
        if not opts.run then
            return nil, usage("The " .. RUN_FLAG .. " flag needs a ci run id.")
        end
    end
    if given.row ~= nil then
        local value = given.row:match("^%d+$")
        opts.row = value and tonumber(value)
        if not opts.row or opts.row < 1 then
            return nil, usage("The " .. ROW_FLAG .. " flag needs a row number from 1.")
        end
        if not opts.run then
            return nil, usage("The " .. ROW_FLAG .. " flag needs " .. RUN_FLAG .. ".")
        end
        if opts.expect_fail then
            return nil, usage("The " .. ROW_FLAG .. " flag does not take --expect-fail.")
        end
    end
    if given.rows ~= nil then
        if opts.run or given.row ~= nil or opts.expect_fail then
            return nil, usage(ROWS_CONFLICT)
        end
        local seen: { [number]: boolean } = {}
        local rows: { number } = {}
        opts.rows = rows
        for word in (given.rows .. ","):gmatch("([^,]*),") do
            local value = word:match("^%d+$")
            local place = value and tonumber(value)
            if not place or place < 1 then
                return nil,
                    usage("The " .. ROWS_FLAG .. " flag needs row numbers from 1, as in 1,3.")
            end
            if seen[place] then
                return nil, usage("The " .. ROWS_FLAG .. " flag names row " .. place .. " twice.")
            end
            seen[place] = true
            rows[#rows + 1] = place
        end
        table.sort(rows)
    end
    if not card then
        return nil, usage("Needs a card.")
    end
    return {
        expect_fail = opts.expect_fail,
        hold = opts.hold,
        seconds = opts.seconds or check.row_seconds(root),
        run = opts.run,
        row = opts.row,
        rows = opts.rows,
        card = card,
    },
        nil
end

---Render the rows as lines with each failing row's tail under it.
---@param rows the rows that ran
---@return lines the lines
local function check_lines(rows: { check.Row }): { string }
    local lines: { string } = {}
    for i, row in ipairs(rows) do
        lines[#lines + 1] = check.line(i, row)
        if row.result ~= check.Result.PASS and row.tail ~= "" then
            for line in row.tail:gmatch("[^\n]+") do
                lines[#lines + 1] = "    " .. line
            end
        end
    end
    return lines
end

type CheckFlags = {
    ---whether every row should fail
    expect_fail: boolean,
    ---whether the card holds the next landing while the rows run
    hold: boolean,
    ---the longest each row may run
    seconds: number,
    ---the ci run to record the rows from instead of starting one
    run: string?,
    ---the place of the timed-out row that `run` replaces in the earlier record
    row: number?,
    ---the places of the only rows to run, in order, nil to run every row
    rows: { number }?,
    ---the card word
    card: string,
}

type CheckParse = {
    ---whether every row should fail
    expect_fail: boolean,
    ---whether the card holds the next landing while the rows run
    hold: boolean,
    ---the longest each row may run, nil to take the default
    seconds: number?,
    ---the ci run to record the rows from instead of starting one
    run: string?,
    ---the place of the timed-out row that `run` replaces in the earlier record
    row: number?,
    ---the places of the only rows to run, in order
    rows: { number }?,
}

type CheckGiven = {
    ---whether `--expect-fail` was given
    expect_fail: boolean?,
    ---whether `--hold` was given
    hold: boolean?,
    ---the `--timeout` value
    timeout: string?,
    ---the `--run` value
    run: string?,
    ---the `--row` value
    row: string?,
    ---the `--rows` value
    rows: string?,
}

---Renew the caller's claim on a card, and say so when it could not be.
---@param backend the board backend
---@param card the card whose claim to renew
---@param name the caller's agent name
---@param seconds the seconds the claim must outlast when that passes the size's cap
---@param retake whether a lapsed claim is taken again and another holder is named
local function renew_claim(
    backend: core.Backend,
    card: core.Card,
    name: string?,
    seconds: number?,
    retake: boolean?
)
    local why = runner.renew_claim(backend, card, name, seconds, retake)
    if why then
        command.note("The claim was not renewed. " .. text.sentence(why))
    end
end

---@param notes the sentences a rebase left about the workspaces it moved
local function note_all(notes: { string }?)
    for _, line in ipairs(notes or {}) do
        command.note(line)
    end
end

type CheckRowsOpts = {
    ---the caller's agent name
    name: string?,
    ---the board backend
    backend: core.Backend,
    ---the card whose rows run
    card: core.Card,
    ---the commit the rows run on
    before: check.State,
    ---one command per row
    argvs: { { string } },
    ---the parsed flags
    options: CheckFlags,
    ---the cards the rows belong to with each one's places among the rows, nil for the card alone
    members: { { card: core.Card, places: { number }? } }?,
}

---Renew the claim of every card a check carries.
---@param opts the check's card, caller and members
---@param seconds the seconds each claim must outlast
local function renew_check_claims(opts: CheckRowsOpts, seconds: number?)
    renew_claim(opts.backend, opts.card, opts.name, seconds, true)
    for _, member in ipairs(opts.members or {}) do
        if member.card.id ~= opts.card.id then
            renew_claim(opts.backend, member.card, opts.name, seconds, true)
        end
    end
end

---Make the callback that renews the claims of a check before each window of a queue wait.
---@param opts the check's card, caller and members
---@return renew the callback that `check.run` and `check.run_group` call with the window's seconds
local function queue_renewer(opts: CheckRowsOpts): (seconds: number) -> ()
    return function(seconds: number)
        renew_check_claims(opts, seconds)
    end
end

---Make the callback that renews the claims of a landing before each row and each queue window.
---@param backend the board backend
---@param card the card that lands
---@param others the other cards the same change carries
---@param name the caller's agent name
---@param held the landing turn held across the rows, nil when none is
---@return renew the callback that the land rows call with the seconds a row or window may take
local function land_renewer(
    backend: core.Backend,
    card: core.Card,
    others: { core.Card },
    name: string,
    held: turn.Turn?
): (seconds: number) -> ()
    return function(seconds: number)
        renew_claim(backend, card, name, seconds)
        for _, other in ipairs(others) do
            renew_claim(backend, other, name, seconds)
        end
        if held then
            turn.stretch(backend, held, seconds)
        end
    end
end

---Read whether a check attaches the patch of the commit it records.
---
---An `attach_patch` that is not a boolean ends the process with exit 1.
---@param root the project root
---@return enabled whether the setting is true, which it is not when unset
local function patch_enabled(root: string): boolean
    local key = "board.check.attach_patch"
    local value: unknown = config.get(root, key)
    if value == nil then
        return false
    end
    if type(value) ~= "boolean" then
        return command.die(`The \`{key}\` setting must be true or false.`)
    end
    return value
end

---Attach the patch of the checked commit to each card the check carries.
---
---A card that already holds the file is skipped. Every failure prints one line and goes on.
---@param opts the check's card, backend, commit and members
local function attach_patch(opts: CheckRowsOpts)
    -- Name the file for the full commit id
    local backend, commit = opts.backend, opts.before.commit
    local name = commit .. ".patch"

    -- Hold the temporary file and any reason it could not be made
    local dir: string?
    local file: string?
    local failed: string?

    -- Write the patch to a temporary file once, however many cards take it
    local function written(): (string?, string?)
        if file or failed then
            return file, failed
        end
        local patch, why = land.patch(root_of(backend), commit)
        if not patch then
            failed = why
            return nil, failed
        end
        local made, temp_why = fs.mktemp({ prefix = "dev-board-patch", dir = true })
        if not made then
            failed = temp_why
            return nil, failed
        end
        dir = made
        local path = fs.join(made, name)
        local ok, write_why = fs.write(path, patch)
        if not ok then
            failed = write_why
            return nil, failed
        end
        file = path
        return file, nil
    end

    -- Attach the file to each card that lacks it
    for _, member in ipairs(opts.members or { { card = opts.card } }) do
        local id = member.card.id
        local short = id:sub(1, core.MIN_PREFIX)
        local held, why = backend:attachments(id)
        local already = false
        for _, attachment in ipairs(held or {}) do
            already = already or attachment.name == name
        end
        local problem: string?
        if not held then
            problem = why or "The attachments of the card cannot be read."
        elseif already then
            command.note(`Card {short} already holds {name}.`)
        else
            local path, patch_why = written()
            if not path then
                problem = patch_why
            else
                local made, attach_why = backend:attach(id, path)
                if made then
                    command.note(`Attached {name} to card {short}.`)
                else
                    problem = attach_why or "The board refused it."
                end
            end
        end
        if problem then
            command.note(
                `The patch of commit {land.short(commit)} was not attached to card {short}. {text.sentence(
                    problem
                )}`
            )
        end
    end

    -- Remove the temporary file
    if dir then
        fs.remove(dir, { recursive = true })
    end
end

---Run the rows of a plan as one ci run.
---
---The run takes the label a `dev --remote` row would give it. `ci` refuses a run that has no
---`DEV_AGENT` and no terminal.
---@param opts the card, its commit and the flags
---@param plan the rows that share the run
---@param env variables set for the run
---@return rows the finished rows by their place in the card's checks
local function run_shared(
    opts: CheckRowsOpts,
    plan: check.Plan,
    env: { [string]: string | number }
): { check.Row }
    local places: { string } = {}
    for _, entry in ipairs(plan.rows) do
        places[#places + 1] = tostring(entry.index)
    end
    local places_text = table.concat(places, ", ")
    local attach = opts.options.run
    command.note(
        attach
                and string.format(
                    "Waiting on ci run %s for rows %s of %d.",
                    attach,
                    places_text,
                    #opts.argvs
                )
            or string.format("running rows %s of %d as one ci run", places_text, #opts.argvs)
    )
    local label = remote.run_label(root_of(opts.backend), {
        DEV_AGENT = os.getenv("DEV_AGENT"),
        DEV_CI_COMMAND = shape.text(env[remote.COMMAND_ENV]),
        DEV_CI_CARD = shape.text(env[remote.CARD_ENV]),
    }, { tty = false })
    local run_env: { [string]: string | number } = {}
    if env[check.TREE_ENV] then
        run_env[check.TREE_ENV] = env[check.TREE_ENV]
    end
    if label then
        run_env.DEV_AGENT = label
    end
    local target = remote.default_target(root_of(opts.backend))
    if target then
        run_env.CI_DEFAULT_TARGET = target
    end
    local done = check.run_group({
        root = root_of(opts.backend),
        plan = plan,
        seconds = opts.options.seconds,
        env = run_env,
        attach = attach,
        on_wait = queue_renewer(opts),
        on_run_id = function(run_id: string)
            command.note(string.format("rows %s run %s", places_text, run_id))
        end,
    })
    local rows: { check.Row } = {}
    for k, entry in ipairs(plan.rows) do
        rows[entry.index] = done[k]
    end
    return rows
end

---Find the landed card whose commit the working copy sits on.
---
---A card the board holds in Release names the commit `land` put on trunk, and `land` passed its
---checks first, so trunk was green at that commit.
---@param backend the board backend
---@return proof the card and the commit as `CARD@COMMIT`, nil when no card proves it
local function trunk_proof(backend: core.Backend): string?
    local base: string? = land.base_commit(root_of(backend))
    if not base then
        return nil
    end
    local release = stages_of(backend).release
    local cards = backend:cards({ column = release })
    for _, card in ipairs(cards or {}) do
        local comments = card.column == release and backend:comments(card.id)
        local landed: string? = comments and land.landed_commit(comments) or nil
        if landed and (base:sub(1, #landed) == landed or landed:sub(1, #base) == base) then
            return card.id:sub(1, core.MIN_PREFIX) .. "@" .. land.short(base)
        end
    end
    return nil
end

---Read the test files the project lists as mac-only.
---
---A `mac_only` that is not a list of file paths ends the process with exit 1.
---@param root the project root
---@return listed the listed files as a set, empty when none is set
local function mac_only_files(root: string): { [string]: boolean }
    local key = "board.check.mac_only"
    local value = config.get(root, key)
    local listed: { [string]: boolean } = {}
    if value == nil then
        return listed
    end
    local items = shape.items(value)
    local bad = type(value) ~= "table" or (#items == 0 and next(value) ~= nil)
    for _, path in ipairs(if bad then {} else items) do
        if type(path) == "string" and path:find("%S") then
            listed[path] = true
        else
            bad = true
        end
    end
    if bad then
        command.die("The `" .. key .. "` setting must be a list of file paths.")
    end
    return listed
end

---Read the rows the project lets stage a copy of the tree.
---
---A `source_tree_rows` that is not a list of non-blank command rows ends the process with exit 1.
---@param root the project root
---@return listed the words of each listed row, empty when none is set
local function source_tree_rows(root: string): { { string } }
    local key = "board.check.source_tree_rows"
    local value = config.get(root, key)
    local listed: { { string } } = {}
    if value == nil then
        return listed
    end
    local items = shape.items(value)
    local bad = type(value) ~= "table" or (#items == 0 and next(value) ~= nil)
    for _, row in ipairs(if bad then {} else items) do
        local argv = if type(row) == "string" then check.argv(row) else nil
        if argv then
            listed[#listed + 1] = argv
        else
            bad = true
        end
    end
    if bad then
        command.die(`The \`{key}\` setting must be a list of command rows.`)
    end
    return listed
end

---Tell whether the card already holds a record with the same commit, change, mode and sum.
---@param backend the board backend
---@param id the card id
---@param body the record being written
---@return held true when the card holds it, nil when the notes could not be read
local function holds_record(backend: core.Backend, id: string, body: string): boolean?
    local wanted = check.parse(body)
    local comments = backend:comments(id)
    if not wanted or not comments then
        return nil
    end
    for _, comment in ipairs(comments) do
        local record = check.parse(comment.body)
        if
            record
            and record.commit == wanted.commit
            and record.change == wanted.change
            and record.mode == wanted.mode
            and record.sum == wanted.sum
        then
            return true
        end
    end
    return false
end

---Write the comment that records a run, and write it again after a gateway answer only when the
---card does not hold it yet.
---
---A gateway status or a timeout may follow a comment Pomb stored, and a comment add is not safe to
---send twice, so each failed try reads the notes before the next one.
---@param backend the board backend
---@param id the card id
---@param body the record
---@param fence the claim's fence
---@return ok true when the card holds the record
---@return message why it could not be written
local function write_record(
    backend: core.Backend,
    id: string,
    body: string,
    fence: number?
): (boolean?, string?)
    local ok, message
    for _ = 1, RECORD_TRIES do
        ok, message = backend:note(id, body, fence, { kind = core.NoteKind.STATUS })
        if ok then
            return true, nil
        end
        local failure = backend.failure and backend:failure(message)
        if not pomb.unreachable(failure, true) then
            return nil, message
        end
        os.nap(RECORD_PAUSE_SECONDS)
        local held = holds_record(backend, id, body)
        if held then
            return true, nil
        elseif held == nil then
            return nil, message
        end
    end
    return nil, message
end

---Read the description of a commit as commit text, write each hit in a comment and name them.
---
---The comment is advice that sits beside the record of the run and no row of it, so the rows and
---the sum of the record stay as they are. A description with no hit writes nothing.
---@param backend the board backend
---@param card the card the check ran for
---@param commit the full commit id the check ran at
---@return lines the hits to print, with the line that says a comment was not written
local function description_notes(backend: core.Backend, card: core.Card, commit: string): { string }
    local found = land.description_findings(root_of(backend), commit)
    if found == nil or #found == 0 then
        return {}
    end
    local lines = {
        string.format(
            "The description of commit %s has %s, and land refuses %d.",
            land.short(commit),
            text.count(#found, "hit"),
            land.description_refusals(found)
        ),
    }
    for _, finding in ipairs(found) do
        lines[#lines + 1] = "  " .. land.description_line(finding)
    end
    local held = claims.read(card.id)
    local ok, message =
        write_record(backend, card.id, land.description_record(commit, found), held and held.fence)
    if not ok then
        lines[#lines + 1] = string.format(
            "The description comment was NOT written on card %s. %s",
            card.id:sub(1, core.MIN_PREFIX),
            text.sentence(message or "")
        )
    end
    return lines
end

---Name the commands that adopt each passed ci run of a card, for a record that was not written.
---
---A row kept from an earlier record is left out, as the card holds it already.
---@param short the card's id prefix
---@param rows the card's rows by place
---@return lines one line for each row that passed on a ci run of this check
local function adopt_lines(short: string, rows: { check.Row }): { string }
    local lines: { string } = {}
    for place, row in ipairs(rows) do
        if row.result == check.Result.PASS and row.run_id ~= "-" and not row.skipped then
            lines[#lines + 1] =
                `Row {place} passed on ci run {row.run_id}. Record it with \`dev board check {short} --run {row.run_id} --row {place}\`.`
        end
    end
    return lines
end

---Record the rows that passed, when more passed than the last record holds.
---
---The record holds every row up to the last one that passed, and each place before it that did not
---pass is a not-run row. A record that cannot be written costs only the saving, so it is told and
---the check goes on. A working copy that moved off the checked commit gets no record.
---@param opts the card, its commit and the flags
---@param rows the finished rows by their place in the card's checks
---@param commands the rows as the card holds them
---@param posted how many passed rows the newest record of this run holds
---@param hold holds the finished rows to the checked tree, called with the rows
---@return posted how many passed rows the newest record holds now
local function post_partial(
    opts: CheckRowsOpts,
    rows: { check.Row },
    commands: { string },
    posted: number,
    hold: (rows: { check.Row }) -> ()
): number
    -- Name the pieces of the card every later step reads
    local backend, card, before = opts.backend, opts.card, opts.before

    -- Hold the finished rows to the checked tree before any counts as passed
    hold(rows)

    -- Count the rows that passed and find the last of them
    local count, last = 0, 0
    for place = 1, #commands do
        if rows[place] and rows[place].result == check.Result.PASS then
            count, last = count + 1, place
        end
    end

    -- Leave the record alone when nothing new passed or the working copy moved
    local now = check.state(root_of(backend))
    if count <= posted or not now or now.commit ~= before.commit then
        return posted
    end

    -- Write the rows up to the last pass as a partial record
    local held = claims.read(card.id)
    local leading: { check.Row } = {}
    for place = 1, last do
        local row = rows[place]
        leading[place] = row and row.result == check.Result.PASS and row
            or check.not_run(commands[place])
    end
    local stamped: check.State = { commit = before.commit, change = before.change }
    local ok, message = backend:note(
        card.id,
        check.record(stamped, leading, check.Mode.PARTIAL),
        held and held.fence,
        { kind = core.NoteKind.STATUS }
    )
    if not ok then
        command.note("The rows that passed were not saved. " .. text.sentence(message or ""))
        return posted
    end
    return count
end

type StartRowsOpts = {
    ---the card, its commit and the flags
    check: CheckRowsOpts,
    ---the rows as the card holds them
    commands: { string },
    ---the rows' words after narrowing
    argvs: { { string } },
    ---the finished rows by their place, which a row ended at its start joins
    rows: { check.Row },
    ---the places that run another way, one set for each way
    skip: { { [number]: boolean } },
    ---variables set for each start
    env: { [string]: string | number },
    ---the test for a command that starts its own ci run, from `check.runs_own`
    own: (name: string) -> boolean,
}

---Start every ci row that runs on its own, to queue their runs in ci together.
---
---A row that ends at its start, failed or passed, is left in `rows`, and a refused start ends the
---starting. A serial run starts none.
---@param opts the rows and where they start
---@return pending the ci run id of each started row by its place
local function start_rows(opts: StartRowsOpts): { [number]: string }
    local commands, argvs, rows = opts.commands, opts.argvs, opts.rows
    local backend, flags = opts.check.backend, opts.check.options
    local pending: { [number]: string } = {}
    if flags.expect_fail or flags.run then
        return pending
    end
    for i, argv in ipairs(argvs) do
        local apart = false
        for _, set in ipairs(opts.skip) do
            apart = apart or set[i] == true
        end
        if not rows[i] and not apart and check.detachable(commands[i], argv, opts.own) then
            renew_check_claims(opts.check, flags.seconds)
            local run_id, ended = check.start({
                root = root_of(backend),
                run = commands[i],
                argv = argv,
                seconds = flags.seconds,
                env = opts.env,
            })
            if run_id then
                pending[i] = run_id
                command.note(
                    string.format(
                        "started row %d of %d as ci run %s: %s",
                        i,
                        #argvs,
                        run_id,
                        commands[i]
                    )
                )
            else
                rows[i] = ended
                if ended and ended.refused then
                    break
                end
            end
        end
    end
    return pending
end

---Record the named test rows that rode on the plain test row's ci run.
---
---A host with no ci run id, as on a ci box, left nothing to read, so each guest runs on its own.
---So does a guest beside a host that an earlier run of this commit kept, since that run's log
---may not hold the guest's files.
type SettleGuestsOpts = {
    ---the card, its commit and the flags
    check: CheckRowsOpts,
    ---the host and its guests
    fold: check.Fold,
    ---the rows as the card holds them
    commands: { string },
    ---the rows' words after narrowing
    argvs: { { string } },
    ---the finished rows by their place, which the guests join
    rows: { check.Row },
    ---rows an earlier run passed, by place
    kept: { [number]: check.RecordRow },
    ---variables set for each row
    env: { [string]: string | number },
    ---the jobs the rows of the host's run name, nil when the host ran alone
    named: { [string]: boolean }?,
}

---@param settle the rows and where they ran
---@return refused the place of a guest the ci hub refused, nil when none was
local function settle_guests(settle: SettleGuestsOpts): number?
    -- Collect the guests no run has covered yet, and stop when none are left
    local opts, fold, commands, argvs, rows =
        settle.check, settle.fold, settle.commands, settle.argvs, settle.rows
    local backend, flags = opts.backend, opts.options
    local host = rows[fold.host]
    local open: { number } = {}
    for _, place in ipairs(fold.guests) do
        if not rows[place] then
            open[#open + 1] = place
        end
    end
    if not host or #open == 0 then
        return nil
    end

    -- Run a guest on its own and say whether the hub refused it
    local function run_alone(place: number): boolean
        renew_check_claims(opts, flags.seconds)
        command.note(string.format("running %d of %d: %s", place, #argvs, commands[place]))
        rows[place] = check.judge_named(
            check.run({
                root = root_of(backend),
                run = commands[place],
                argv = argvs[place],
                seconds = flags.seconds,
                expect_fail = flags.expect_fail,
                env = settle.env,
                on_wait = queue_renewer(opts),
                on_run_id = function(run_id: string)
                    command.note(string.format("row %d run %s", place, run_id))
                end,
            }),
            flags.expect_fail
        )
        return rows[place].refused ~= nil
    end

    -- Ask the hub for the guests only when the host run left room for them
    if host.run_id ~= "-" and not settle.kept[fold.host] then
        local asked: { check.Guest } = {}
        for k, place in ipairs(open) do
            local _, words = check.job_row(argvs[place])
            asked[k] = { run = commands[place], words = words or {} }
        end
        command.note(
            string.format(
                "reading rows %s from the test log of ci run %s",
                table.concat(open, ", "),
                host.run_id
            )
        )
        local unread: { number } = {}
        local read, bare = check.folded(host, asked, flags.expect_fail, settle.named)
        for k, row in ipairs(read) do
            rows[open[k]] = row
            if row.unread then
                unread[#unread + 1] = open[k]
            end
        end
        if bare then
            local places = table.concat(open, ", ")
            command.note(
                `read rows {places} from ci run {host.run_id} with no test result in its log, so none runs alone`
            )
        end
        open = unread
    end
    for _, place in ipairs(open) do
        if run_alone(place) then
            return place
        end
    end
    return nil
end

---Say why a row cannot be recorded from a later ci run.
---@param refusal one of `check.Refusal`
---@param row the place of the row
---@return sentence the reason
local function row_refusal(refusal: string?, row: number): string
    local reasons: { [string]: string } = {
        [check.Refusal.NO_ROW] = `The card has no row {row}.`,
        [check.Refusal.NEGATED] = `Row {row} is a negated row, which starts no ci job.`,
        [check.Refusal.NOT_JOB] = `Row {row} is not a plain \`dev --remote JOB\` row.`,
        [check.Refusal.OTHER_ROWS] = "The newest record at this commit holds other checks rows than the card has now.",
        [check.Refusal.NOT_TIMEOUT] = `Row {row} did not time out in the newest record at this commit.`,
    }
    return reasons[refusal or ""] or ""
end

---Run the card's rows and record the result.
---
---Each row that passes is saved in a partial record, and a rerun at the same commit skips those
---rows.
---
---An `--expect-fail` run on a commit with a trunk proof runs the rows the card adds only. Without
---a proof it runs every row, which is then the only sign that trunk was green.
---@param opts the card, its commit and the commands
---@return result the check's outcome
local function check_rows(opts: CheckRowsOpts): clock.Result
    -- Resolve the card's short id and flags once for all rows
    local backend, card, before, argvs, flags =
        opts.backend, opts.card, opts.before, opts.argvs, opts.options
    local short = card.id:sub(1, core.MIN_PREFIX)
    local patching = patch_enabled(root_of(backend))
    local own = check.runs_own(root_of(backend), function()
        return remote.default_jobs(root_of(backend))
    end)
    local message: string?
    local rows: { check.Row } = {}
    local last, gaps = 0, false
    local commands, skipped = card.checks, 0
    local proof = flags.expect_fail and not flags.run and trunk_proof(backend) or nil
    if proof then
        local baseline = check.baseline(card.checks, argvs, own)
        commands, argvs, skipped = baseline.commands, baseline.argvs, baseline.skipped
    end
    local named: { [number]: boolean }? = nil
    if flags.rows then
        named = {}
        for _, place in ipairs(flags.rows) do
            named[place] = true
        end
    end
    local narrowed: { [number]: number } = {}
    local plain = argvs
    argvs = select.narrow_rows(root_of(backend), commands, argvs, function()
        return land.card_touched(root_of(backend))
    end, function(row: number, count: number, added: { string })
        narrowed[row] = count
        if not named or named[row] then
            local text = `Row {row} narrowed to {count} suites.`
            if #added > 0 then
                local names = table.concat(added, ", ")
                text ..= ` {#added} of them only because their text names a changed file`
                text ..= ` or quotes a folder that holds it: {names}.`
            end
            text ..= " " .. select.full_run_note(root_of(backend))
            command.note(text)
        end
    end, function(row: number, reached: number)
        if not named or named[row] then
            command.note(`Row {row} reaches {reached} suites, so it runs whole.`)
        end
    end)
    ---words narrowing added per row after the `--`, which `record` writes as ran=
    local ran: { [number]: { string } } = {}
    for row in pairs(narrowed) do
        ran[row] = { table.unpack(argvs[row], #plain[row] + 2) }
    end
    local expected = land.tree_id(root_of(backend), before.commit)
    local env: { [string]: string | number } = {
        [remote.COMMAND_ENV] = remote.Command.CHECK,
        [remote.CARD_ENV] = short,
    }
    if expected then
        env[check.TREE_ENV] = expected
    end
    local listed = mac_only_files(root_of(backend))
    local staging = source_tree_rows(root_of(backend))
    local mac: { [number]: boolean } = {}
    for i, argv in ipairs(argvs) do
        if not flags.run and check.mac_only(argv, listed, own) then
            mac[i] = true
        end
    end

    -- Leave out the rows a --rows run does not name
    local chosen: { [number]: boolean }? = nil
    local apart: { [number]: boolean } = mac
    if flags.rows then
        chosen, apart = {}, {}
        for _, place in ipairs(flags.rows) do
            chosen[place] = true
        end
        for i = 1, #argvs do
            apart[i] = mac[i] or not chosen[i]
        end
    end

    -- Take the named test rows out, to read their results from the plain test row's run
    local fold = not flags.run and check.fold(commands, argvs, apart, own) or nil
    local guest: { [number]: boolean } = {}
    local planned: { string } = commands
    local planned_argvs: { { string } } = argvs
    local origin: { number }? = nil
    if fold or chosen then
        argvs = table.clone(argvs)
        if fold then
            argvs[fold.host] = fold.argv
            for _, place in ipairs(fold.guests) do
                guest[place] = true
            end
        end
        local kept_commands: { string } = {}
        local kept_argvs: { { string } } = {}
        local kept_places: { number } = {}
        for i, argv in ipairs(argvs) do
            if not guest[i] and (not chosen or chosen[i]) then
                kept_commands[#kept_commands + 1] = commands[i]
                kept_argvs[#kept_argvs + 1] = argv
                kept_places[#kept_places + 1] = i
            end
        end
        planned, planned_argvs, origin = kept_commands, kept_argvs, kept_places
    end
    local plan: check.Plan?
    if not flags.expect_fail or flags.run then
        plan = check.plan(planned, planned_argvs, function()
            return shape.words(remote.default_jobs(root_of(backend)))
        end, own)
        if plan and origin then
            for _, entry in ipairs(plan.rows) do
                entry.index = origin[entry.index]
            end
        end
    end
    for i in pairs(mac) do
        if not chosen or chosen[i] then
            plan = nil
        end
    end
    if flags.run then
        if flags.row then
            local planned_row, refusal = check.row_plan(commands, argvs, flags.row, own)
            plan = planned_row
            local earlier, partial
            if plan then
                earlier, refusal, partial = check.earlier_rows(
                    backend:comments(card.id) or {},
                    before.commit,
                    commands,
                    flags.row
                )
            end
            if not earlier then
                return failure(
                    string.format(
                        "Row %d of card %s cannot be recorded from ci run %s. %s Nothing was recorded.",
                        flags.row,
                        short,
                        flags.run,
                        row_refusal(refusal, flags.row)
                    )
                )
            end
            for place, row in pairs(earlier) do
                rows[place] = row
                last = math.max(last, place)
                if partial and row.result == check.Result.NOT_RUN then
                    gaps = true
                end
            end
            last = math.max(last, flags.row)
            for place = 1, #commands do
                if place ~= flags.row and not rows[place] then
                    rows[place] = check.not_run(commands[place])
                    gaps = true
                end
            end
        else
            plan = plan or check.single_plan(commands, argvs, own)
        end
        if not plan then
            return failure(
                string.format(
                    "Card %s has no rows that share one ci run, so --run has nothing to record.",
                    short
                )
            )
        end
        local at = check.run_commit(flags.run)
        local full = before.commit
        local width = at and math.min(#at, #full) or 0
        local built = at ~= nil
            and width >= MIN_RUN_COMMIT
            and at:sub(1, width) == full:sub(1, width)
        if not built and at and width >= MIN_RUN_COMMIT then
            built = land.same_tree(root_of(backend), at)
        end
        if not built then
            return failure(
                string.format(
                    "The ci run %s is of commit %s, not the checked commit %s, and its tree differs. Nothing was recorded on card %s.",
                    flags.run,
                    at and at:sub(1, 12) or "unknown",
                    land.short(full),
                    short
                )
            )
        end
    end
    local shared: { [number]: boolean } = {}
    local places: { number } = {}
    for _, entry in ipairs(plan and plan.rows or {}) do
        shared[entry.index] = true
        places[#places + 1] = entry.index
    end

    -- Keep the rows that already passed at this commit
    local kept: { [number]: check.RecordRow } = {}
    if not flags.expect_fail and not flags.run then
        local past = backend:comments(card.id)
        kept = check.resume(past or {}, before.commit, commands, places, check.run_passed)
        for i = 1, #commands do
            local row = kept[i]
            if row then
                rows[i] = {
                    run = commands[i],
                    run_id = row.run_id,
                    result = row.result,
                    code = 0,
                    tail = "",
                    ran = row.ran,
                    tree = row.tree,
                    reused = row.reused,
                    held = true,
                    skipped = true,
                }
                local where = row.run_id == "-" and "" or " in ci run " .. row.run_id
                command.note(
                    string.format(
                        "Row %d of %d passed%s at this commit, so it is skipped.",
                        i,
                        #argvs,
                        where
                    )
                )
            end
        end
    end
    for i = 1, #commands do
        if chosen and not chosen[i] and not rows[i] then
            rows[i] = check.not_run(commands[i])
            last, gaps = #commands, true
        end
    end
    local posted = 0
    for i = 1, #commands do
        if rows[i] then
            posted = posted + 1
        end
    end

    -- Hold each finished row to the tree of the checked commit, once
    local tree_notes: { string } = {}
    local function hold(finished: { check.Row })
        for _, found in
            ipairs(check.hold_trees({
                rows = finished,
                argvs = argvs,
                own = own,
                expected = expected,
                expect_fail = flags.expect_fail,
                staging = staging,
            }))
        do
            tree_notes[#tree_notes + 1] = found
        end
    end

    -- Tell a reader of the card that the rows have started
    if not flags.run then
        if patching and not flags.expect_fail then
            attach_patch(opts)
        end
        local held = claims.read(card.id)
        local ok, why = backend:note(
            card.id,
            string.format(
                "Check started at commit %s on %d rows, by %s.",
                land.short(before.commit),
                #argvs,
                opts.name or "an unnamed caller"
            ),
            held and held.fence,
            { kind = core.NoteKind.STATUS }
        )
        if not ok then
            command.note("The start of the check was not noted. " .. text.sentence(why or ""))
        end
    end
    local pending = start_rows({
        check = opts,
        commands = commands,
        argvs = argvs,
        rows = rows,
        skip = { mac, shared, guest },
        env = env,
        own = own,
    })
    for i = 1, #argvs do
        local argv = argvs[i]
        if mac[i] then
            if not chosen or chosen[i] then
                command.note(
                    string.format(
                        "Not running row %d of %d. It is a mac-only test: %s",
                        i,
                        #argvs,
                        commands[i]
                    )
                )
            end
            rows[i] = check.not_run(commands[i])
        elseif guest[i] then
            if not rows[i] then
                command.note(
                    string.format(
                        "Row %d of %d waits for the test log of row %d.",
                        i,
                        #argvs,
                        fold and fold.host or 0
                    )
                )
            end
        elseif plan and shared[i] then
            if not rows[i] then
                renew_check_claims(opts, flags.seconds)
                local done = run_shared(opts, plan, env)
                for _, entry in ipairs(plan.rows) do
                    rows[entry.index] = check.judge_named(done[entry.index], flags.expect_fail)
                end
            end
        elseif not rows[i] and not pending[i] then
            renew_check_claims(opts, flags.seconds)
            command.note(string.format("running %d of %d: %s", i, #argvs, commands[i]))
            rows[i] = check.judge_named(
                check.run({
                    root = root_of(backend),
                    run = commands[i],
                    argv = argv,
                    seconds = flags.seconds,
                    expect_fail = flags.expect_fail,
                    env = env,
                    on_wait = queue_renewer(opts),
                    on_run_id = function(run_id: string)
                        command.note(string.format("row %d run %s", i, run_id))
                    end,
                }),
                flags.expect_fail
            )
        end
        if rows[i] and rows[i].refused then
            return failure(
                string.format(
                    "The ci hub refused row %d (%s). Nothing was recorded on card %s. The hub said: %s",
                    i,
                    commands[i],
                    short,
                    rows[i].refused or ""
                )
            )
        end
        if not flags.expect_fail and not flags.row and i < #argvs then
            posted = post_partial(opts, rows, commands, posted, hold)
        end
    end

    -- Wait for the started rows in card order
    local waiting: { number } = {}
    for i = 1, #argvs do
        if pending[i] then
            waiting[#waiting + 1] = i
        end
    end
    for k, i in ipairs(waiting) do
        renew_check_claims(opts, flags.seconds)
        command.note(string.format("waiting on row %d of %d, ci run %s", i, #argvs, pending[i]))
        local job = check.job_row(argvs[i], own)
        rows[i] = check.judge_named(
            check.run_group({
                root = root_of(backend),
                plan = { rows = { { index = i, job = job, run = commands[i] } }, args = {} },
                seconds = flags.seconds,
                attach = pending[i],
                on_wait = queue_renewer(opts),
            })[1],
            flags.expect_fail
        )
        command.note(string.format("row %d of %d ended: %s", i, #argvs, rows[i].result))
        if k < #waiting then
            posted = post_partial(opts, rows, commands, posted, hold)
        end
    end
    if fold then
        local named: { [string]: boolean }? = nil
        if plan and shared[fold.host] then
            named = {}
            for _, entry in ipairs(plan.rows) do
                if entry.job then
                    named[entry.job] = true
                end
            end
        end
        local refused = settle_guests({
            check = opts,
            fold = fold,
            commands = commands,
            argvs = argvs,
            rows = rows,
            kept = kept,
            env = env,
            named = named,
        })
        if refused then
            return failure(
                string.format(
                    "The ci hub refused row %d (%s). Nothing was recorded on card %s. The hub said: %s",
                    refused,
                    commands[refused],
                    short,
                    rows[refused].refused or ""
                )
            )
        end
    end
    hold(rows)
    local lines = check_lines(rows)
    for _, found in ipairs(tree_notes) do
        lines[#lines + 1] = found
    end
    local told: { [string]: boolean } = {}
    for i, row in ipairs(rows) do
        local asked = not flags.row or i == flags.row
        if
            asked
            and row.result == check.Result.TIMEOUT
            and row.run_id ~= "-"
            and not told[row.run_id]
        then
            told[row.run_id] = true
            local whole = not flags.row and (#argvs == 1 or shared[i])
            lines[#lines + 1] = string.format(
                "The wait ended while ci run %s was still going. Record it when it ends with `dev board check %s --run %s%s`.",
                row.run_id,
                short,
                row.run_id,
                if whole then "" else ` --row {i}`
            )
        end
    end
    local after = check.state(root_of(backend))
    if not after or after.commit ~= before.commit then
        return failure(
            string.format(
                "The working copy changed while the checks ran, from commit %s to commit %s. The result belongs to no commit, so it was NOT recorded on card %s.\n%s",
                land.short(before.commit),
                after and land.short(after.commit) or "unknown",
                short,
                table.concat(lines, "\n")
            )
        )
    end
    local mode: boolean | check.Mode = flags.expect_fail
    if gaps then
        rows = { table.unpack(rows, 1, last) }

        -- The Mode table's values infer as plain strings, which the Mode union names
        mode = check.Mode.PARTIAL :: check.Mode
    end
    local stamped: check.State = { commit = before.commit, change = before.change, proof = proof }
    for i, row in ipairs(rows) do
        if row.result ~= check.Result.NOT_RUN then
            row.ran = row.ran or ran[i]
        end
    end
    local members: { { card: core.Card, places: { number }? } } = opts.members
        or { { card = card } }
    local shorts: { string } = {}
    local ok: boolean?
    for n, member in ipairs(members) do
        local own: { check.Row } = rows
        if member.places then
            own = {}
            for place_n, place in ipairs(member.places) do
                own[place_n] = rows[place]
            end
        end
        local member_short = member.card.id:sub(1, core.MIN_PREFIX)
        local held = claims.read(member.card.id)
        ok, message = write_record(
            backend,
            member.card.id,
            check.record(stamped, own, mode),
            held and held.fence
        )
        if not ok then
            local shown: { string } = { table.unpack(lines) }
            local adopts: { string } = if flags.expect_fail
                then {}
                else adopt_lines(member_short, own)
            for _, adopt in ipairs(adopts) do
                shown[#shown + 1] = adopt
            end
            return failure(
                string.format(
                    "The result was NOT recorded on card %s. %s The board may or may not hold it. Read `dev board notes` before trusting or repeating it.%s\n%s",
                    member_short,
                    text.sentence(message or ""),
                    n > 1
                            and string.format(
                                " The cards named before it in the call were recorded: %s.",
                                table.concat(shorts, ", ")
                            )
                        or "",
                    table.concat(shown, "\n")
                )
            )
        end
        shorts[#shorts + 1] = member_short
    end

    -- Post the hits of the description as advice, which no row of the record holds
    for _, line in ipairs(description_notes(backend, card, before.commit)) do
        lines[#lines + 1] = line
    end
    local summary = check.summarize(rows, flags.expect_fail)
    local verdict = string.format(
        "recorded on %s at commit %s: %d of %s passed",
        table.concat(shorts, ", "),
        land.short(before.commit),
        summary.passed,
        text.count(#rows, "row")
    )
    if flags.expect_fail and summary.proves_nothing > 0 then
        verdict = verdict
            .. ". With --expect-fail every row but the plain lint and test rows should fail, so the passing ones prove nothing."
    elseif flags.expect_fail and summary.errors == 0 and not summary.good then
        verdict = verdict .. ". With --expect-fail a new row should fail, and none did."
    end
    if flags.expect_fail and summary.errors > 0 then
        verdict = verdict
            .. (verdict:sub(-1) == "." and " " or ". ")
            .. "With --expect-fail a row that never started proves nothing. Fix the row."
    end
    if proof and skipped > 0 then
        verdict = verdict
            .. string.format(
                "%sThe baseline left out %s that trunk proof %s covers.",
                verdict:sub(-1) == "." and " " or ". ",
                text.count(skipped, "standard row"),
                proof
            )
    end
    lines[#lines + 1] = verdict
    if not summary.good then
        return failure(table.concat(lines, "\n"))
    end
    return { output = table.concat(lines, "\n") }
end

type LandWho = {
    ---the caller's agent name
    name: string,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---true when no turn is held, so the turn's own trunk compare decides
    untaken: boolean?,
    ---the reason to land past a failed gerrit change run
    ignore_change_run: string?,
    ---true when the change run was read before the rebase
    change_run_read: boolean?,
}

---Print the line that says what a change run lookup found instead, and pass its refusal on.
---@param problem the refusal
---@param seen the line that says what was found instead
---@return problem the refusal
local function noted_run_problem(problem: string?, seen: string?): string?
    if seen then
        command.note(seen)
    end
    return problem
end

---Name why a failed gerrit change run of the commit stops the landing.
---@param root the project root
---@param commit the commit whose run is read
---@param ignore the reason to land past the run
---@return problem the refusal, nil when the landing may go on
local function failed_change_run(root: string, commit: string, ignore: string?): string?
    if ignore then
        return nil
    end
    local required = config.get(root, REQUIRE_CHANGE_RUN) == true
    local problem, seen, found = land.change_run_problem(root, commit, { require_run = required })
    if found == false and not required then
        seen = nil
    end
    return noted_run_problem(problem, seen)
end

---Name the failed local run of the commit, whose refusal the rebase decides.
---@param root the project root
---@param commit the commit whose run is read
---@param ignore the reason to land past the run
---@return failed the failed local run, nil when there is none or the landing ignores it
local function failed_local_run(root: string, commit: string, ignore: string?): land.LocalRun?
    if ignore then
        return nil
    end
    return land.failed_local_run(root, commit)
end

---Name why the change run of a commit the rebase rewrote stops the landing, when the project
---requires one.
---@param root the project root
---@param ignore the reason to land past the run
---@return problem the refusal, nil when the landing may go on
local function rebased_change_run(root: string, ignore: string?): string?
    if ignore or config.get(root, REQUIRE_CHANGE_RUN) ~= true then
        return nil
    end
    local state, bad = land_state(root)
    if not state then
        return command.vcs_sentence(bad, root)
    end
    return noted_run_problem(land.rebased_run_problem(root, state.commit))
end

local function minute_of(stamp: string): string
    local moment = stamp:sub(1, 16):gsub("T", " ")
    return moment
end

---Say how long another claimant's claim lasts and when its holder was last heard from.
---@param card the card, which a claimant holds
---@param comments the card's comments, oldest first
---@return trail the sentences, empty when nothing is known
local function claimant_trail(card: core.Card, comments: { core.Comment }): string
    local claimant = card.claimant or ""
    local trail = ""
    if card.lease_ends then
        trail ..= ` Its lease ends {minute_of(card.lease_ends)} UTC.`
    end
    for index = #comments, 1, -1 do
        if comments[index].agent == claimant then
            trail ..= ` Its newest comment is from {minute_of(comments[index].at)}.`
            break
        end
    end
    local stamp = activity.read(activity.path(claimant))
    if stamp then
        trail ..= ` It last ran a dev command on this machine at {activity.clock(stamp.at)} UTC.`
    end
    return trail
end

---Judge the column, the claim and the outcomes of the card into the ledger.
---@param ledger the ledger of conditions
---@param backend the board backend
---@param card the card
---@param who the caller and the card's comments
local function card_conditions(
    ledger: conditions.Ledger,
    backend: core.Backend,
    card: core.Card,
    who: LandWho
)
    local stages = stages_of(backend)
    local misplaced: { string } = {}
    if card.column ~= stages.verify then
        misplaced[1] = "It is in "
            .. card.column
            .. ", and only a card in "
            .. stages.verify
            .. " lands."
        if card.column == stages.progress then
            local move = `dev board move {card.id:sub(1, core.MIN_PREFIX)} review`
            misplaced[1] ..= ` Move it to {stages.review} with \`{move}\`.`
        end
    end
    conditions.add(
        ledger,
        conditions.KIND.COLUMN,
        misplaced,
        `The card is in {card.column}.`,
        { column = card.column, wanted = stages.verify }
    )
    local foreign: { string } = {}
    if card.claimant and card.claimant ~= who.name then
        foreign[1] = "It is claimed by "
            .. card.claimant
            .. ", and only that claimant lands it, not "
            .. who.name
            .. "."
            .. claimant_trail(card, who.comments)
    end
    conditions.add(
        ledger,
        conditions.KIND.CLAIMANT,
        foreign,
        `The caller {who.name} may land the card.`,
        { claimant = card.claimant, caller = who.name }
    )
    local open = guards.done_refusal(card, stages:done_column())
    conditions.add(
        ledger,
        conditions.KIND.OUTCOMES,
        if open then { open.message or "" } else {},
        "Every outcome is ticked.",
        conditions.tick_evidence(card.outcomes, who.comments)
    )
end

---List what keeps the card from landing under the caller.
---@param backend the board backend
---@param card the card
---@param who the caller and the card's comments
---@return problems the reasons, empty when none apply
local function card_problems(backend: core.Backend, card: core.Card, who: LandWho): { string }
    local ledger = conditions.new()
    card_conditions(ledger, backend, card, who)
    return conditions.texts(ledger)
end

---Name each review and tick recorded on the credential that claimed the card.
---
---Nothing is checked unless `[board.pomb] reviewer_token` or `verifier_token` is set on this
---machine.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@return problems one line per review or tick
local function credential_problems(comments: { core.Comment }, state: check.State): { string }
    if
        config.user(REVIEWER_TOKEN_SETTING) == nil
        and config.user(VERIFIER_TOKEN_SETTING) == nil
    then
        return {}
    end
    local problems: { string } = {}
    for _, shared in ipairs(land.shared_credentials(comments, state)) do
        if shared.kind == land.TICK_KIND then
            problems[#problems + 1] = string.format(
                "The tick of outcome %s by %s was recorded on the credential of %s, which "
                    .. "claimed the card. Tick the outcome again from a verifier credential, "
                    .. "which a verifier holds only when its agent name has the form "
                    .. "PROJECT/verifier/CARD.",
                shared.outcome,
                shared.by,
                shared.claimant
            )
            continue
        end
        problems[#problems + 1] = string.format(
            "The %s review by %s was recorded on the credential of %s, which claimed the card. "
                .. "Record a new %s review from a reviewer credential, which a reviewer holds only "
                .. "when its agent name has the form PROJECT/SEAT-reviewer/CARD "
                .. "(for example PROJECT/%s-reviewer/CARD).",
            shared.kind,
            shared.by,
            shared.claimant,
            shared.kind,
            shared.kind
        )
    end
    return problems
end

---List the card's seats that do not approve the commit to land.
---
---A backend with no `seats` method adds nothing.
---@param backend the board backend
---@param card the card
---@param state the commit that would land
---@param opts the carried commit and the card's comments
---@return problems one line per seat, or one naming a failed read
---@return seats the seats read, nil when none could be
local function seat_problems(
    backend: core.Backend,
    card: core.Card,
    state: check.State,
    opts: land.SeatsProblemOpts
): ({ string }, { core.Seat }?)
    if type(backend.seats) ~= "function" then
        return {}, nil
    end
    local seats, message = backend:seats(card.id)
    if not seats then
        return { "The card's seats could not be read: " .. tostring(message) }, nil
    end
    return land.seats_problem(seats, state.commit, opts), seats
end

type TestReviewOpts = {
    ---the project root
    root: string,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---the commit that would land
    state: check.State,
    ---the paths the commit touches, nil when they could not be read
    touched: { string }?,
    ---the label of the version control tool, for a failed read
    tool: string,
    ---the commit whose reviews carry over, nil when none do
    carried: string?,
}

---Judge whether the change needs a test review and has one.
---@param ledger the ledger of conditions
---@param opts the project, the comments and the commit
local function test_review_conditions(ledger: conditions.Ledger, opts: TestReviewOpts)
    local test_paths, test_paths_problem = land.test_paths(opts.root)
    local rust_tests = opts.touched and land.rust_tests(opts.root, opts.state.commit, opts.touched)
    local lines: { string } = {}
    if not test_paths and test_paths_problem then
        lines[#lines + 1] = test_paths_problem
    end
    if opts.touched and not rust_tests then
        lines[#lines + 1] = `{opts.tool} could not read the diff of the Rust files.`
    end
    local missing = land.missing_test_review(opts.comments, opts.state, {
        root = opts.root,
        touched = opts.touched,
        test_paths = test_paths,
        rust_tests = rust_tests,
        carried = opts.carried,
    })
    if missing then
        lines[#lines + 1] = missing
    end
    conditions.add(
        ledger,
        conditions.KIND.TEST_REVIEW,
        lines,
        "A test review is recorded where the change needs one.",
        { rust_tests = rust_tests, test_paths = test_paths }
    )
end

---Add the advisory records, which show what a lead reads and refuse nothing.
---@param ledger the ledger of conditions
---@param comments the card's comments, oldest first
---@param touched the paths the commit touches, nil when they could not be read
local function advisory_conditions(
    ledger: conditions.Ledger,
    comments: { core.Comment },
    touched: { string }?
)
    local open = unanswered.open_ids(comments)
    conditions.add(
        ledger,
        conditions.KIND.UNANSWERED,
        if #open > 0
            then { `No later comment answers an outside comment on the card, {#open} in all.` }
            else {},
        "No outside comment is left unanswered.",
        { comments = open },
        false
    )
    if touched then
        conditions.add(
            ledger,
            conditions.KIND.CHECK_DEFINITION,
            {},
            "Check definitions in the diff are listed.",
            { paths = land.check_definition_paths(touched) },
            false
        )
    end
end

type LandConditions = {
    ---the conditions in the order they were judged
    ledger: conditions.Ledger,
    ---the commit to land, nil when it could not be read
    state: check.State?,
    ---the commit whose check and reviews carry over, nil when none do
    carried: string?,
    ---true when only the check carries and the reviews are judged apart
    check_only: boolean?,
}

---Judge every condition that keeps the card from landing, from its column to the trunk and the
---reviews.
---@param backend the board backend
---@param card the card
---@param who the caller and the card's comments
---@return found the conditions, the commit judged and what carried over
local function land_conditions(backend: core.Backend, card: core.Card, who: LandWho): LandConditions
    local ledger = conditions.new()
    card_conditions(ledger, backend, card, who)
    local state, message = land_state(root_of(backend))
    if not state then
        conditions.add(
            ledger,
            conditions.KIND.COMMIT,
            { command.vcs_sentence(message, root_of(backend)) },
            ""
        )
        return { ledger = ledger }
    end
    state = land.resolved(who.comments, state, root_of(backend))
    local tool = vcs.LABEL[vcs.backend(root_of(backend)) or vcs.JJ]
    local described = land.description_findings(root_of(backend), state.commit)
    local description_lines: { string } = {}
    if described == nil then
        description_lines[1] = `The description of the commit could not be read with {tool}.`
    else
        for _, finding in ipairs(described) do
            if finding.refuses then
                description_lines[#description_lines + 1] = "The description fails the prose check at "
                    .. land.description_line(finding)
            end
        end
    end
    conditions.add(
        ledger,
        conditions.KIND.DESCRIPTION,
        description_lines,
        "The description of the commit passes the prose check.",
        { hits = if described then #described else nil }
    )
    local added = land.added(root_of(backend), state.commit)
    local standalone_problem = tool .. " could not list the files the commit adds."
    if added then
        standalone_problem = standalone.land_problem(added, card.labels)
    end
    conditions.add(
        ledger,
        conditions.KIND.STANDALONE,
        if standalone_problem then { standalone_problem } else {},
        "The commit adds no standalone file the card does not allow.",
        { added = added }
    )
    local touched = land.touched(root_of(backend), state.commit)
    local template_problem = tool .. " could not list the files the commit touches."
    if touched then
        template_problem = land.template_problem(root_of(backend), touched)
    end
    conditions.add(
        ledger,
        conditions.KIND.TEMPLATE,
        if template_problem then { template_problem } else {},
        "The commit touches no synced template the baked dev lacks.",
        { touched = touched }
    )
    local trigger_problem =
        trigger.row_problem(root_of(backend), { checks = card.checks, labels = card.labels })
    conditions.add(
        ledger,
        conditions.KIND.TRIGGER,
        if trigger_problem then { trigger_problem } else {},
        "No checks row runs a trigger-only pipeline.",
        { checks = card.checks }
    )
    local repo = shape.text(config.get(root_of(backend), "board.name"))
        or fs.basename(root_of(backend))
    local frozen = trunk.freeze_problem(root_of(backend), repo, backend, card.labels)
    conditions.add(
        ledger,
        conditions.KIND.FREEZE,
        if frozen then { frozen } else {},
        "No freeze holds the landing."
    )
    local waiver = land.review_waiver(root_of(backend), card.checks)
    local lacking: { string } = shape.words(land.missing_reviews(who.comments, state, nil, waiver))
    local unproven = land.checks_problem(who.comments, state, card.checks)
    local carried: string?
    local carry_why: string?
    local check_only: boolean?
    local review_lines: { string } = {}
    if #lacking > 0 or unproven then
        carried, carry_why, check_only = land.carry({
            root = root_of(backend),
            comments = who.comments,
            state = state,
            rows = card.checks,
            waiver = waiver,
        })
        if check_only and not unproven then
            carried, carry_why, check_only = nil, nil, nil
        end
        if carried and check_only then
            unproven = nil
            lacking =
                shape.words(land.missing_reviews(who.comments, state, root_of(backend), waiver))
            if #lacking > 0 then
                review_lines[#review_lines + 1] = string.format(
                    "The check at commit %s carries over to this commit. Its reviews do not carry over.",
                    land.short(carried)
                )
            end
        elseif carried then
            lacking, unproven = {}, nil
        elseif #lacking > 0 then
            lacking =
                shape.words(land.missing_reviews(who.comments, state, root_of(backend), waiver))
            if carry_why then
                review_lines[#review_lines + 1] = carry_why
            end
        end
    end
    ledger.carried = carried
    ledger.reviews_carried = if check_only then nil else carried
    local refused = shape.words(land.refused_reviews(who.comments, state, root_of(backend)))
    for _, missing in ipairs(lacking) do
        if not (carry_why and string.find(carry_why, missing, 1, true)) then
            review_lines[#review_lines + 1] = missing
        end
    end
    for _, line in ipairs(refused) do
        review_lines[#review_lines + 1] = line
    end
    conditions.add(
        ledger,
        conditions.KIND.REVIEWS,
        review_lines,
        "The code and style reviews are clean at the commit.",
        conditions.review_evidence(who.comments)
    )
    conditions.add(
        ledger,
        conditions.KIND.TICKS,
        land.tick_problems(who.comments, card.outcomes, state, {
            short = card.id:sub(1, core.MIN_PREFIX),
            root = root_of(backend),
            carried = ledger.reviews_carried,
        }),
        "Every ticked outcome was ticked at the patch to land.",
        conditions.tick_evidence(card.outcomes, who.comments)
    )
    test_review_conditions(ledger, {
        root = root_of(backend),
        comments = who.comments,
        state = state,
        touched = touched,
        tool = tool,
        carried = not check_only and carried or nil,
    })
    conditions.add(
        ledger,
        conditions.KIND.CREDENTIAL,
        credential_problems(who.comments, state),
        "No review or tick sits on the credential that claimed the card."
    )
    local waived = land.reviews_waived(who.comments, state, waiver)
        or (
            carried ~= nil
            and land.reviews_waived(
                who.comments,
                { commit = carried, change = state.change },
                waiver
            )
        )
    local seat_lines, seats = seat_problems(backend, card, state, {
        carried = not check_only and carried or nil,
        comments = who.comments,
        root = root_of(backend),
        waived = waived,
    })
    conditions.add(
        ledger,
        conditions.KIND.SEATS,
        seat_lines,
        "Every seat approves the commit.",
        if seats then conditions.seat_evidence(seats) else nil
    )
    local recheck_lines: { string } = {}
    if not waived and config.get(root_of(backend), REQUIRE_RECHECK) == true then
        recheck_lines =
            land.required_rechecks(who.comments, state, root_of(backend), conditions.texts(ledger))
    end
    conditions.add(
        ledger,
        conditions.KIND.RECHECKS,
        recheck_lines,
        "Every required recheck is clean at the commit."
    )
    conditions.add(
        ledger,
        conditions.KIND.CHECK,
        if unproven then { unproven } else {},
        "The newest check run passed every row.",
        conditions.check_evidence(who.comments, carried or state.commit, card.checks)
    )
    if not conditions.blocked(ledger) and not carried and not who.untaken then
        local moved = land.trunk_problem(root_of(backend))
        conditions.add(
            ledger,
            conditions.KIND.TRUNK,
            if moved then { moved } else {},
            "The change sits on the fetched trunk."
        )
    end
    if not who.change_run_read then
        local unfinished = failed_change_run(root_of(backend), state.commit, who.ignore_change_run)
        conditions.add(
            ledger,
            conditions.KIND.CHANGE_RUN,
            if unfinished then { unfinished } else {},
            "No failed change run holds the commit."
        )
    end
    advisory_conditions(ledger, who.comments, touched)
    conditions.stamp(ledger, state.commit)
    return { ledger = ledger, state = state, carried = carried, check_only = check_only }
end

---List what keeps the card from landing, from its column to the trunk and the reviews.
---@param backend the board backend
---@param card the card
---@param who the caller and the card's comments
---@return problems the reasons, empty when none apply
---@return state the commit to land, nil when it could not be read
---@return carried the commit whose check and reviews carry over, nil when none do
---@return check_only true when only the check carries and the reviews are judged apart
local function land_problems(
    backend: core.Backend,
    card: core.Card,
    who: LandWho
): ({ string }, check.State?, string?, boolean?)
    local found = land_conditions(backend, card, who)
    return conditions.texts(found.ledger), found.state, found.carried, found.check_only
end

type AwaitTurnOpts = {
    ---the board backend
    backend: core.Backend,
    ---the caller's agent name
    name: string,
    ---the full id of the card that lands
    id: string,
    ---the short id of the card that lands
    short: string,
    ---the seconds to keep asking
    wait: number,
    ---a hold and the lease it asks for
    take: turn.TakeOpts?,
}

---Ask for the landing turn until it is free or the wait ends.
---@param opts the board, the asker and the wait
---@return hold the turn, nil when it stayed taken
---@return message why it was not taken
local function await_turn(opts: AwaitTurnOpts): (turn.Turn?, string?)
    local deadline = store.now() + opts.wait
    local asker = { name = opts.name, card = opts.short, seconds = opts.wait }
    if opts.wait > 0 then
        local ok, why = turn.ask(opts.backend, asker)
        if not ok then
            return nil, why
        end
    end

    -- turn is nonstrict, so the analyzer cannot match the poller's metatable to its Poll type
    local poll = turn.poller() :: turn.Poll
    while true do
        if opts.wait > 0 then
            local current = opts.backend:card(opts.id)
            if current and current.done then
                turn.leave(opts.backend, opts.name, opts.short)
                return nil, "Card " .. opts.short .. " is done. There is nothing to wait for."
            end
        end
        local taken_turn, message, place = turn.take(opts.backend, opts.name, opts.short, opts.take)
        if taken_turn or opts.wait == 0 then
            return taken_turn, message
        end
        local kept = not opts.take and turn.held(opts.backend, opts.name, opts.short)
        if kept then
            return kept, nil
        end
        local left = deadline - store.now()
        if left <= 0 then
            turn.leave(opts.backend, opts.name, opts.short)
            return nil, message
        end
        os.nap(math.min(poll:pace(place), left))
    end
end

type Prepared = {
    ---the commit that was checked and rebased onto trunk
    state: check.State,
    ---the commit whose check and reviews carry over
    carried: string?,
    ---true when only the check carries over
    check_only: boolean?,
    ---the other cards that land with it, each read after the rebase
    companions: { core.Card },
    ---the recheck or compile rows that reran or were skipped on the rebased commit, empty when none
    reruns: { land.Rerun },
    ---the always rows that ran on the landing commit, nil when none did
    always: { string }?,
    ---the reason the failed change run was ignored
    ignore_change_run: string?,
}

type LandPrepareOpts = {
    ---the board backend
    backend: core.Backend,
    ---the card that lands
    card: core.Card,
    ---the other cards the same change carries, empty when none
    companions: { core.Card },
    ---the caller's agent name
    name: string,
    ---a hold the caller already has, stretched for the recheck
    hold: turn.Turn?,
    ---the reason to land past a failed gerrit change run
    ignore_change_run: string?,
}

---End a landed card's claim, or say that it stays when no local claim holds a fence to send.
---@param backend the board backend
---@param card the landed card, read after its move
---@param held the local claim file of the card
local function release_landed(backend: core.Backend, card: core.Card, held: claims.State?)
    local sent, stuck, reason, detail = claims.finish(backend, card.id, held)
    if sent == nil then
        command.note(
            string.format(
                "Landed, and the card stays claimed by %s until the claim lapses "
                    .. "or its owner releases it.",
                card.claimant
            )
        )
    elseif not sent then
        command.note(
            "Landed, but the claim was not released. "
                .. core.release_refusal(reason, stuck, detail, held and held.fence)
        )
    end
end

type MoveFn = (b: core.Backend, args: { string }) -> clock.Result

type FinishCompanionOpts = {
    ---the board backend
    backend: core.Backend,
    ---moves the card to its column
    move: MoveFn,
    ---the card that landed with the first one
    other: core.Card,
    ---the card that ran the landing
    first: core.Card,
    ---the first card's done note
    text: string,
    ---the column the landed cards move to
    target: string,
}

---Write the done note on a card that landed with the first one, move it and end its claim.
---@param opts the two cards and the note
---@return problem what went wrong, nil when the card is done
local function finish_companion(opts: FinishCompanionOpts): string?
    local backend, other = opts.backend, opts.other
    local short = other.id:sub(1, core.MIN_PREFIX)
    local held = claims.read(other.id)
    local noted, message = backend:note(
        other.id,
        opts.text .. " It landed with card " .. opts.first.id:sub(1, core.MIN_PREFIX) .. ".",
        held and held.fence,
        { kind = core.NoteKind.DONE }
    )
    if not noted then
        return string.format(
            "The done note was NOT written on card %s, and the card was not moved. %s Write the note and move the card to %s by hand.",
            short,
            text.sentence(message or ""),
            opts.target
        )
    end
    local moved = opts.move(backend, { other.id, opts.target })
    if moved.code then
        return string.format(
            "Card %s was noted, but the move to %s failed. %s",
            short,
            opts.target,
            text.sentence(moved.message or "")
        )
    end
    local left = backend:card(other.id)
    if left and left.claimant then
        release_landed(backend, left, held)
    end
    return nil
end

---Renew the claim, check the card still lands and rebase the change onto trunk.
---@param backend the board backend
---@param card the card that lands
---@param name the caller's agent name
---@return refused the refusal, nil when the rebase ran
---@return rebased true when the rebase moved the change
local function land_rebase(
    backend: core.Backend,
    card: core.Card,
    name: string
): (clock.Result?, boolean?)
    local short = card.id:sub(1, core.MIN_PREFIX)
    renew_claim(backend, card, name)
    local current = card_problems(backend, card, { name = name, comments = {} })
    if #current > 0 then
        return failure(
            "Card "
                .. short
                .. " cannot land for these reasons.\n  - "
                .. table.concat(current, "\n  - ")
        ),
            nil
    end
    local rebased, why, notes = scm.workspace(root_of(backend)):rebase()
    if rebased == nil then
        return failure("Card " .. short .. " cannot land. " .. text.sentence(why or "")), nil
    end
    note_all(notes)
    return nil, rebased
end

---Write the record that holds the recheck and compile rows a land passed on the landing commit.
---
---Nothing is written when an earlier record already held every row. A write that fails leaves the
---land going, which then reruns those rows on the next land.
---@param opts the board backend, the card, the landing commit and the rows that passed
local function record_land_rows(
    opts: {
        ---the board backend
        backend: core.Backend,
        ---the card that lands
        card: core.Card,
        ---the landing commit
        state: check.State,
        ---the rows that passed or that an earlier record held
        landed: { landrows.LandedRow },
    }
)
    local backend, card, state, landed = opts.backend, opts.card, opts.state, opts.landed
    local fresh = false
    for _, row in ipairs(landed) do
        fresh = fresh or not row.covered
    end
    if not fresh then
        return
    end
    local held = claims.read(card.id)
    local ok, message =
        write_record(backend, card.id, landrows.rows_record(state, landed), held and held.fence)
    if not ok then
        command.note(
            "The rows that passed were not recorded on card "
                .. card.id:sub(1, core.MIN_PREFIX)
                .. ", so a later land of this commit runs them again. "
                .. text.sentence(message or "")
        )
    end
end

---Rebase the change onto trunk, check what may land and rerun the recheck rows, with no turn taken.
---@param opts the card and the hold the caller already has
---@return result the refusal, nil when the change may go to the turn
---@return prepared the commit the turn lands, nil on a refusal
local function land_prepare(opts: LandPrepareOpts): (clock.Result?, Prepared?)
    local backend, card, name, held_turn = opts.backend, opts.card, opts.name, opts.hold
    local short = card.id:sub(1, core.MIN_PREFIX)
    local message: string?
    local state_ok, bad = land_state(root_of(backend))
    if not state_ok then
        return failure(
            "Card "
                .. short
                .. " cannot land for these reasons.\n  - "
                .. command.vcs_sentence(bad, root_of(backend))
        ),
            nil
    end
    local uploaded = failed_change_run(root_of(backend), state_ok.commit, opts.ignore_change_run)
    if uploaded then
        return failure("Card " .. short .. " cannot land for these reasons.\n  - " .. uploaded), nil
    end
    local root = root_of(backend)
    local stale = failed_local_run(root, state_ok.commit, opts.ignore_change_run)
    local before = stale and land.base_commit(root)
    local refused, rebased = land_rebase(backend, card, name)
    if refused then
        return refused, nil
    end
    if stale and not rebased then
        return failure(
            `Card {short} cannot land for these reasons.\n  - {land.local_run_problem(root, stale)}`
        ),
            nil
    end
    if stale then
        command.note(land.local_run_line(stale, before, land.base_commit(root)))
    end
    local problem = rebased and rebased_change_run(root_of(backend), opts.ignore_change_run)
    if problem then
        return failure(
            "Card "
                .. short
                .. " cannot land for these reasons.\n  - "
                .. problem
                .. "\nThe change was rebased onto trunk."
        ),
            nil
    end
    local fresh: { core.Comment }?
    fresh, message = backend:comments(card.id)
    if not fresh then
        return failure(message), nil
    end
    local rebase_note = rebased and "\nThe change was rebased onto trunk." or ""
    local problems, state, carried, check_only = land_problems(backend, card, {
        name = name,
        comments = fresh,
        untaken = not held_turn,
        ignore_change_run = opts.ignore_change_run,
        change_run_read = true,
    })
    if #problems > 0 then
        return failure(
            "Card "
                .. short
                .. " cannot land for these reasons.\n  - "
                .. table.concat(problems, "\n  - ")
                .. rebase_note
        ),
            nil
    end
    if not state then
        return failure("Card " .. short .. " cannot land. The commit to land could not be read."),
            nil
    end
    local others: { core.Card } = {}
    for _, listed in ipairs(opts.companions) do
        local other = backend:card(listed.id)
        local other_short = listed.id:sub(1, core.MIN_PREFIX)
        if not other then
            return failure(
                "Card " .. other_short .. " cannot land with " .. short .. ". It is gone."
            ),
                nil
        end
        renew_claim(backend, other, name)
        local other_comments, other_message = backend:comments(other.id)
        if not other_comments then
            return failure(other_message), nil
        end
        local who: LandWho = {
            name = name,
            comments = other_comments,
            untaken = not held_turn,
            ignore_change_run = opts.ignore_change_run,
            change_run_read = true,
        }
        local other_problems = card_problems(backend, other, who)
        local other_carried: string?
        local other_check_only: boolean?
        if #other_problems == 0 then
            local other_state: check.State?
            other_problems, other_state, other_carried, other_check_only =
                land_problems(backend, other, who)
            if not other_state and #other_problems == 0 then
                other_problems[1] = "The commit to land could not be read."
            end
        end
        if #other_problems > 0 then
            return failure(
                "Card "
                    .. other_short
                    .. " cannot land with "
                    .. short
                    .. " for these reasons.\n  - "
                    .. table.concat(other_problems, "\n  - ")
                    .. rebase_note
            ),
                nil
        end
        local full = (carried and not check_only) or (other_carried and not other_check_only)
        carried = carried or other_carried
        check_only = carried ~= nil and not full
        others[#others + 1] = other
    end
    local trunk_text, read_why = land.trunk_config(root_of(backend))
    if not trunk_text then
        return failure("Card " .. short .. " cannot land. " .. text.sentence(read_why or "")), nil
    end
    local trunk_always = config.get_text(root_of(backend), "board.land.always", trunk_text)
    if (carried or trunk_always ~= nil) and held_turn then
        local stretched = turn.stretch(backend, held_turn, turn.RECHECK_LEASE_SECONDS)
        if not stretched.ok then
            local lost = failure("Card " .. short .. " cannot land. " .. (stretched.message or ""))
            lost.lost = true
            return lost, nil
        end
    end
    local unchecked: string?
    local compiled: { string }?
    local reruns: { land.Rerun } = {}
    local function report(rerun: land.Rerun)
        reruns[#reruns + 1] = rerun
    end
    local always: { string }?
    local ran: { string } = {}

    local renew_rows = land_renewer(backend, card, others, name, held_turn)
    local landed: { landrows.LandedRow } = {}
    local earlier = landrows.earlier_rows(fresh, state.commit)
    if carried then
        local rechecked

        -- A malformed setting must reach the land module's row check, which refuses it
        local recheck_rows = (
            config.get_text(root_of(backend), "board.land.recheck", trunk_text) :: unknown
        ) :: { string }
        unchecked, rechecked = land.recheck_problem({
            root = root_of(backend),
            commit = carried,
            card = short,
            rows = recheck_rows,
            note = command.note,
            report = report,
            renew = renew_rows,
            earlier = earlier,
            landed = landed,
        })
        if rechecked then
            local held: { [string]: boolean } = {}
            for _, row in ipairs(landed) do
                held[row.run] = held[row.run] or row.covered == true
            end
            for _, row in ipairs(shape.words(recheck_rows)) do
                if not held[row] then
                    ran[#ran + 1] = row
                end
            end
        end
        if not unchecked and not rechecked then
            unchecked, compiled = land.compile_problem({
                root = root_of(backend),
                commit = carried,
                card = short,
                rows = config.get_text(root_of(backend), "board.land.compile", trunk_text),
                note = command.note,
                report = report,
                renew = renew_rows,
                earlier = earlier,
                landed = landed,
            })
            ran = compiled or ran
        end
        if not unchecked then
            record_land_rows({ backend = backend, card = card, state = state, landed = landed })
        end
    end
    if not unchecked then
        unchecked, always = land.always_problem({
            root = root_of(backend),
            commit = state.commit,
            card = short,
            rows = trunk_always,
            skip = ran,
            note = command.note,
            renew = renew_rows,
        })
    end
    renew_claim(backend, card, name)
    if unchecked then
        if held_turn then
            turn.renew(backend, held_turn)
        end
        return failure(
            "Card " .. short .. " cannot land for these reasons.\n  - " .. unchecked .. rebase_note
        ),
            nil
    end
    return nil,
        {
            state = state,
            carried = carried,
            check_only = check_only,
            companions = others,
            reruns = reruns,
            always = always,
            ignore_change_run = opts.ignore_change_run,
        }
end

export type LandHeldOpts = {
    ---the board backend
    backend: core.Backend,
    ---the card that lands
    card: core.Card,
    ---the caller's agent name
    name: string,
    ---the landing turn in hand
    hold: turn.Turn,
    ---the rebased and checked commit to push
    prepared: Prepared,
    ---moves the card to its column
    move: MoveFn,
    ---removes the bookmark and workspace
    clean_up: (root: string, short: string) -> string,
}

---Land the checked commit while the turn is held, or say that trunk moved and nothing was pushed.
---@param opts the card and the turn in hand
---@return result the landing's outcome, with `moved` set when trunk moved
local function land_held(opts: LandHeldOpts): clock.Result
    local backend, card, name, held_turn = opts.backend, opts.card, opts.name, opts.hold
    local short = card.id:sub(1, core.MIN_PREFIX)
    local message: string?
    local stopped, rebased = land_rebase(backend, card, name)
    if stopped then
        return stopped
    end
    local state, carried = opts.prepared.state, opts.prepared.carried
    local check_only = opts.prepared.check_only
    local now, bad = land_state(root_of(backend))
    if not now then
        return failure(
            "Card "
                .. short
                .. " cannot land for these reasons.\n  - "
                .. command.vcs_sentence(bad, root_of(backend))
        )
    end
    if rebased or now.commit ~= state.commit then
        return { moved = true }
    end
    local companions: { core.Card } = {}
    for _, listed in ipairs(opts.prepared.companions) do
        local other = backend:card(listed.id)
        local other_short = listed.id:sub(1, core.MIN_PREFIX)
        if not other then
            return failure(
                "Card " .. other_short .. " cannot land with " .. short .. ". It is gone."
            )
        end
        renew_claim(backend, other, name)
        local other_problems = card_problems(backend, other, { name = name, comments = {} })
        if #other_problems > 0 then
            return failure(
                "Card "
                    .. other_short
                    .. " cannot land with "
                    .. short
                    .. " for these reasons.\n  - "
                    .. table.concat(other_problems, "\n  - ")
            )
        end
        companions[#companions + 1] = other
    end
    local renewal = turn.renew(backend, held_turn)
    if not renewal.ok then
        local lost = failure("Card " .. short .. " cannot land. " .. (renewal.message or ""))
        lost.lost = true
        return lost
    end
    local in_git = vcs.backend(root_of(backend)) == vcs.GIT
    local landed, output, dropped = scm.workspace(root_of(backend)):merge_into_trunk()
    if not landed then
        local push_output = output:gsub("\n$", "")
        local touched = land.touched(root_of(backend), state.commit)
        local drift = touched and land.template_drift(push_output, touched)
        return failure(
            "Card "
                .. short
                .. " stays in "
                .. card.column
                .. ". `"
                .. (in_git and "git push" or "jj land")
                .. "` failed with this output.\n"
                .. push_output
                .. (drift and ("\n" .. drift) or "")
        )
    end
    local dropped_text = if #dropped > 0 then "\n" .. table.concat(dropped, "\n") else ""
    local on_trunk = land.trunk_commit(root_of(backend), state.change)
    local commit = land.short(on_trunk or state.commit)
    local held = claims.read(card.id)
    local freed, unfreed = hold.release(backend, card)
    if not freed then
        command.note(
            `The landing hold on card {short} was not released. {text.sentence(unfreed or "")}`
        )
    end
    local done_note: string
    if in_git then
        done_note = string.format("Landed commit %s on trunk, run by %s.", commit, name)
        if not on_trunk then
            done_note = string.format(
                "Landed commit %s, run by %s. Trunk could not be read after the push. "
                    .. "The commit may not be on it.",
                commit,
                name
            )
        end
    elseif on_trunk then
        done_note = string.format(
            "Landed commit %s (change %s) on trunk, run by %s.",
            commit,
            state.change,
            name
        )
    else
        done_note = land.unreadable_note(state.change, name, commit)
    end
    if carried and check_only then
        done_note = string.format(
            "%s The check was carried over from commit %s: the change id is the same and its patch is unchanged.",
            done_note,
            land.short(carried)
        )
    elseif carried then
        done_note = string.format(
            "%s The check and reviews were carried over from commit %s: the change id is the same, the interdiff is empty, and the rebase left no conflict.",
            done_note,
            land.short(carried)
        )
    end
    local function quoted(listed: { string }): string
        local rows: { string } = {}
        for i, row in ipairs(listed) do
            rows[i] = `\`{row}\``
        end
        return table.concat(rows, " and ")
    end
    local always = opts.prepared.always
    local reran = land.reran_text(opts.prepared.reruns)
    if always then
        reran ..= string.format(
            "%sLand ran the always rows %s on the landing commit.",
            reran == "" and "" or " ",
            quoted(always)
        )
    end
    if reran ~= "" then
        done_note ..= " " .. reran
    end
    done_note = land.ignored_run_note(done_note, opts.prepared.ignore_change_run)
    local deploys = config.get(root_of(backend), "board.land.deploys") == true
    local deployed = config.get(root_of(backend), "board.land.deployed")
    if deploys and type(deployed) == "table" and #shape.items(deployed) > 0 then
        deploys = land.deploys(land.touched(root_of(backend), state.commit), shape.words(deployed))
    end
    local stages = stages_of(backend)
    local target = if deploys or stages.gate then stages.release else stages:done_column()
    done_note ..= land.waiting_text(target, stages.gate ~= nil, deploys)
    local noted: boolean?
    noted, message =
        backend:note(card.id, done_note, held and held.fence, { kind = core.NoteKind.DONE })
    local first_problem: string?
    if not noted then
        first_problem = string.format(
            "Landed commit %s. The done note was NOT written on card %s, and the card was not moved. %s Rerun `dev board land %s` from this workspace to write the note and move the card to %s.",
            commit,
            short,
            text.sentence(message or ""),
            short,
            target
        )
    else
        local moved = opts.move(backend, { card.id, target })
        if moved.code then
            first_problem = string.format(
                "Landed commit %s and noted it on card %s. The move to %s failed. %s",
                commit,
                short,
                target,
                text.sentence(moved.message or "")
            )
        end
    end
    local left = not first_problem and backend:card(card.id)
    if left and left.claimant then
        release_landed(backend, left, held)
    end
    local together = ""
    local unfinished: { string } = {}
    for _, other in ipairs(companions) do
        local refused = finish_companion({
            backend = backend,
            move = opts.move,
            other = other,
            first = card,
            text = done_note,
            target = target,
        })
        if refused then
            unfinished[#unfinished + 1] = refused
        else
            together = together .. " and " .. other.id:sub(1, core.MIN_PREFIX)
        end
    end
    if first_problem or #unfinished > 0 then
        local lines: { string } = { first_problem or ("Landed commit " .. commit .. ".") }
        for _, line in ipairs(unfinished) do
            lines[#lines + 1] = line
        end
        local tail = first_problem and "" or opts.clean_up(root_of(backend), short)
        local refused = failure(table.concat(lines, " ") .. dropped_text .. tail)
        refused.landed = true
        return refused
    end
    return {
        output = string.format(
            "landed %s%s at commit %s%s and moved %s to %s",
            short,
            together,
            commit,
            on_trunk and ""
                or " (the commit from before the land, which may differ: trunk could not be read)",
            together == "" and "it" or "them",
            target
        )
            .. (reran == "" and "" or ". " .. reran)
            .. dropped_text
            .. opts.clean_up(root_of(backend), short),
    }
end

---A change that trunk already holds with the same patch as the working copy's.
export type Pushed = {
    ---the change id of the working copy
    change: string,
    ---the trunk commit that holds the change
    commit: string,
    ---the working-copy commit
    local_commit: string,
}

type SettleOpts = {
    ---the board backend
    backend: core.Backend,
    ---the card in Verify
    card: core.Card,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---the caller's agent name
    name: string,
    ---why the working copy holds nothing to land
    empty: string?,
    ---the change trunk holds already, as after a land that stopped following its push
    pushed: Pushed?,
    ---moves the card to its column
    move: MoveFn,
    ---removes its bookmark and workspace
    clean_up: (root: string, short: string) -> string,
}

---Finish the board half of a landing whose change already reached trunk.
---
---It runs when the working copy holds nothing to land, as after a land whose done note or move
---failed, or when trunk holds the working copy's change with the same patch, as after a land that
---stopped following its push. The reviews, the check and the checks rows must back the newest
---checked commit, and trunk must hold that change. No land runs.
---@param opts the card and its comments
---@return result nil when no checked change of the card is on trunk
local function settle(opts: SettleOpts): clock.Result?
    local backend, card = opts.backend, opts.card
    local short = card.id:sub(1, core.MIN_PREFIX)
    local record: check.Record?
    for _, comment in ipairs(opts.comments) do
        local parsed = check.parse(comment.body)
        if parsed and parsed.mode == check.Mode.RUN then
            record = parsed
        end
    end
    if not record and opts.empty then
        return failure(
            "Card "
                .. short
                .. " cannot land. "
                .. command.vcs_sentence(opts.empty, root_of(backend))
                .. " No run of `dev board check` is recorded on the card, so a change already on trunk cannot be matched to it."
        )
    end
    local pushed = opts.pushed
    local on_trunk: string?
    if record and pushed then
        if record.change == pushed.change then
            on_trunk = pushed.commit
        end
    else
        on_trunk = record and land.settled_commit(root_of(backend), record)
    end
    if not on_trunk or not record then
        if record and opts.empty then
            return failure(
                "Card "
                    .. short
                    .. " cannot land. "
                    .. command.vcs_sentence(opts.empty, root_of(backend))
                    .. " Trunk does not hold the change checked at commit "
                    .. land.short(record.commit)
                    .. "."
            )
        end
        return nil
    end
    local state: check.State = { commit = record.commit, change = record.change }
    local waiver = land.review_waiver(root_of(backend), card.checks)
    local problems = land.missing_reviews(opts.comments, state, root_of(backend), waiver)
    for _, line in ipairs(land.refused_reviews(opts.comments, state, root_of(backend))) do
        problems[#problems + 1] = line
    end
    for _, line in
        ipairs(land.tick_problems(opts.comments, card.outcomes, state, {
            short = short,
            root = root_of(backend),
        }))
    do
        problems[#problems + 1] = line
    end
    local unproven = land.checks_problem(opts.comments, state, card.checks)
    if unproven then
        problems[#problems + 1] = unproven
    end
    if #problems > 0 then
        return failure(
            "Card "
                .. short
                .. " landed on trunk at commit "
                .. land.short(on_trunk)
                .. ", but its board half cannot finish for these reasons.\n  - "
                .. table.concat(problems, "\n  - ")
        )
    end
    local commit = land.short(on_trunk)
    local done_note = string.format("Landed commit %s on trunk, run by %s.", commit, opts.name)
    if record.change ~= "-" then
        done_note = string.format(
            "Landed commit %s (change %s) on trunk, run by %s.",
            commit,
            record.change,
            opts.name
        )
    end
    local stopped = if pushed then " stopped following its push" else "'s board call failed"
    done_note = done_note .. ` A rerun of land finished the card after the first land{stopped}.`
    local deploys = config.get(root_of(backend), "board.land.deploys") == true
    local deployed = config.get(root_of(backend), "board.land.deployed")
    if deploys and type(deployed) == "table" and #shape.items(deployed) > 0 then
        deploys = land.deploys(land.touched(root_of(backend), on_trunk), shape.words(deployed))
    end
    local stages = stages_of(backend)
    local target = if deploys or stages.gate then stages.release else stages:done_column()
    done_note ..= land.waiting_text(target, stages.gate ~= nil, deploys)
    local held = claims.read(card.id)
    local noted, message =
        backend:note(card.id, done_note, held and held.fence, { kind = core.NoteKind.DONE })
    if not noted then
        return failure(
            string.format(
                "Landed commit %s. The done note was NOT written on card %s, and the card was not moved. %s Rerun `dev board land %s` from this workspace to write the note and move the card to %s.",
                commit,
                short,
                text.sentence(message or ""),
                short,
                target
            )
        )
    end
    local moved = opts.move(backend, { card.id, target })
    if moved.code then
        return failure(
            string.format(
                "Landed commit %s and noted it on card %s. The move to %s failed. %s",
                commit,
                short,
                target,
                text.sentence(moved.message or "")
            )
        )
    end
    local left = backend:card(card.id)
    if left and left.claimant then
        release_landed(backend, left, held)
    end
    local dropped = if pushed
        then "\n" .. landrun.drop_pushed(root_of(backend), pushed.local_commit, pushed.commit)
        else ""
    return {
        output = string.format("settled %s at commit %s and moved it to %s", short, commit, target)
            .. dropped
            .. opts.clean_up(root_of(backend), short),
    }
end

---Tell the caller its landing turn is still held after a refusal.
---@param short the card's short id
---@return note the text to append to the refusal
local function kept_note(short: string): string
    return "\nThe landing turn you hold for "
        .. short
        .. " stays held while its lease lasts. Fix this and land again, or give it back with `dev board turn "
        .. short
        .. " --release`."
end

M.check_options = check_options
M.check_lines = check_lines
M.check_rows = check_rows
M.renew_claim = renew_claim
M.renew_check_claims = renew_check_claims
M.queue_renewer = queue_renewer
M.land_renewer = land_renewer
M.card_problems = card_problems
M.land_problems = land_problems
M.land_conditions = land_conditions
M.credential_problems = credential_problems
M.seat_problems = seat_problems
M.await_turn = await_turn
M.land_prepare = land_prepare
M.land_held = land_held
M.settle = settle
M.kept_note = kept_note
M.release_landed = release_landed

return M
