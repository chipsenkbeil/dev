--!strict
local core = require("@dev/board/core")
local check = require("@dev/board/check")
local config = require("@dev/config")
local follow = require("@dev/cmd/follow")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local shape = require("@dev/shape")
local release = require("@dev/board/release")
local revert = require("@dev/board/revert")
local command = require("@dev/command")
local suspects = require("@dev/board/suspects")
local trigger = require("@dev/board/trigger")
local trunk = require("@dev/board/trunk")
local wiring = require("@dev/board/wiring")

local usage = guards.usage
local failure = guards.failure

local REV_ENV = "DEV_SHIP_REV"

---The ship command, which moves every Release card a tested revision holds to Done.
local M = {}

---The start of the name of the workspace a ship runs its rows in.
M.WORKSPACE_PREFIX = "ship-"

export type Run = {
    ---the command's words
    argv: { string },
    ---the command as one line
    run: string,
}

export type Handler = (backend: core.Backend, args: { string }) -> guards.Result

type Pin = {
    ---the workspace the rows run in
    root: string,
    ---the commit the workspace holds
    commit: string,
}

export type MoveCard = (
    backend: core.Backend,
    args: { string },
    uncovered: guards.Uncovered?
) -> guards.Result

export type Deps = {
    ---moves a card, against a given trunk read when one is passed
    move_card: MoveCard,
    ---edits outcomes
    outcome: Handler,
    ---counts a noun
    count_text: (count: number, noun: string) -> string,
}

---Read the commands a ship runs: the words after `--`, else the `[board.release]` checks rows.
---@param backend the board
---@param release_argv the words after `--`, empty when none were given
---@return the commands, nil on a refusal
---@return err the refusal
local function ship_runs(
    backend: core.Backend,
    release_argv: { string }
): ({ Run }?, guards.Result?)
    if #release_argv > 0 then
        return { { argv = release_argv, run = table.concat(release_argv, " ") } }, nil
    end
    local rows = config.get(assert(backend.root), "board.release.checks")
    if rows == nil then
        return nil, usage("Needs a release command after --, or checks rows under [board.release].")
    end
    if type(rows) ~= "table" or #rows == 0 then
        return nil, failure("The `[board.release]` checks must be a list of commands.")
    end
    local runs: { Run } = {}
    for i, row in ipairs(shape.items(rows)) do
        if type(row) ~= "string" then
            return nil, failure("Row " .. i .. " of the `[board.release]` checks is not a string.")
        end
        local argv, why = check.argv(row)
        if not argv then
            return nil,
                failure(
                    "Row " .. i .. " of the `[board.release]` checks cannot run. " .. (why or "")
                )
        end
        runs[i] = { argv = argv, run = row }
    end
    return runs, nil
end

---Read the ci pipeline that builds and publishes the release after the rows.
---@param backend the board
---@param release_argv the words after `--`, which replace the rows and the pipeline
---@return pipeline the name under `[board.release]`, nil when none is set or a command was given
---@return refusal why the key is not a name, nil when it is one or unset
local function release_pipeline(backend: core.Backend, release_argv: { string }): (string?, string?)
    if #release_argv > 0 then
        return nil, nil
    end
    local name = config.get(assert(backend.root), "board.release.pipeline")
    if name == nil then
        return nil, nil
    end
    if type(name) ~= "string" or name == "" then
        return nil, "The `[board.release]` pipeline must be a pipeline name."
    end
    return name, nil
end

---Check whether a command is a `dev release` one, whose failure has no test suspect.
---@param argv the command's words
local function is_release(argv: { string }): boolean
    if argv[1] ~= "dev" then
        return false
    end
    local at = check.find_command(argv)
    return at ~= nil and argv[at] == "release"
end

---Run each command once and stop at the first that fails.
---@param backend the board
---@param runs the commands
---@param pin the workspace the rows run in and the commit it holds
---@param name_suspects the lines naming the cards behind a failed row
---@param pipeline the ci pipeline that publishes the release after the rows, nil for none
---@return err the failure naming the command, nil when every one passed
---@return released what the publish printed, nil when no pipeline ran
local function ship_ran(
    backend: core.Backend,
    runs: { Run },
    pin: Pin,
    name_suspects: (row: check.Row) -> { string },
    pipeline: string?
): (guards.Result?, release.Released?)
    local remote = require("@dev/remote")
    local root = assert(backend.root)
    local rows: { check.Row } = {}
    for i, one in ipairs(runs) do
        command.note(string.format("Running row %d of %d with `%s`.", i, #runs, one.run))
        rows[i] = check.judge_named(check.run({
            root = pin.root,
            run = one.run,
            argv = one.argv,
            seconds = check.row_seconds(root),
            env = {
                [remote.COMMAND_ENV] = remote.Command.RELEASE,
                [remote.PRIORITY_ENV] = "1",
                [REV_ENV] = pin.commit,
            },
        }))
        if rows[i].result ~= check.Result.PASS then
            local lines = wiring.check_lines(rows)
            if not is_release(one.argv) then
                for _, line in ipairs(name_suspects(rows[i])) do
                    lines[#lines + 1] = line
                end
            end
            return failure(
                string.format(
                    "The release command `%s` failed. No card moved.\n%s",
                    one.run,
                    table.concat(lines, "\n")
                )
            ),
                nil
        end
    end
    if not pipeline then
        return nil, nil
    end

    -- Build and test at the tag the rows name, then push it and publish, where the ship runs
    local released, refusal = release.publish({
        root = root,
        workspace = pin.root,
        commit = pin.commit,
        pipeline = pipeline,
        rows = rows,
        seconds = check.row_seconds(root),
    })
    if not released then
        return failure(refusal), nil
    end
    return nil, released
end

local Ship = { DEFAULT_REV = land.TRUNK_REVSET }

---Say why a Release card cannot ship at a revision.
---@param backend the board
---@param card the Release card
---@param commit the commit the ship covers
---@param name what to call that revision
---@return reason why it stays, nil when it may move
---@return landed the card's landed commit when it may move
---@return reverted true when the card's revert is in the revision, so it goes back to Ready
function Ship.reason(
    backend: core.Backend,
    card: core.Card,
    commit: string,
    name: string
): (string?, string?, boolean?)
    if guards.done_refusal(card, assert(backend.stages):done_column()) then
        return "An outcome is not ticked.", nil, nil
    end
    local comments = backend:comments(card.id)
    local landed = comments and land.landed_commit(comments)
    if not comments or not landed then
        return "The card has no landed commit in its notes.", nil, nil
    end
    local root = assert(backend.root)
    if not land.holds(root, landed, commit) then
        return "Its landed commit " .. land.short(landed) .. " is not in " .. name .. ".", nil, nil
    end
    local pending = revert.reverted(comments)
    if pending then
        if land.reverts(root, pending, commit) then
            return nil, landed, true
        end
        return "Its revert of " .. pending .. " has not landed in " .. name .. ".", landed, nil
    end
    return nil, landed, nil
end

---Untick a reverted card's outcomes and send it back to Ready, once its revert is on trunk.
---@param backend the board
---@param card the Release card
---@param deps the board commands the move calls
---@return refusal why the card stays in Release, nil when it moved
function Ship.reopen(backend: core.Backend, card: core.Card, deps: Deps): string?
    for number, outcome in ipairs(card.outcomes) do
        if outcome.done then
            local untick = deps.outcome(backend, { card.id, "--untick", tostring(number) })
            if untick.code then
                return string.format(
                    "outcome %d stays ticked. %s",
                    number,
                    tostring(untick.message)
                )
            end
        end
    end
    backend:note(
        card.id,
        "The revert of this card landed on trunk. Plan the change again, then take it.",
        nil,
        { kind = core.NoteKind.DECISION }
    )
    local ready = assert(backend.stages).ready
    local moved = deps.move_card(backend, { card.id, ready })
    if moved.code then
        return "The move to " .. ready .. " was refused. " .. (moved.message or "")
    end
    return nil
end

---Name the dev sync templates the landed commits of a batch changed.
---@param root the project root
---@param landed the landed commits of the shipped cards
---@return lines the heading and one line per changed template, empty when none changed
local function ship_templates(root: string, landed: { string }): { string }
    local set: { [string]: boolean } = {}
    for _, commit in ipairs(landed) do
        for _, path in ipairs(land.touched(root, commit) or {}) do
            set[path] = true
        end
    end
    local paths: { string } = {}
    for path in pairs(set) do
        paths[#paths + 1] = path
    end
    local prefixes = land.sync_templates(root)
    if not prefixes then
        return {}
    end
    local synced: { string } = {}
    for _, path in ipairs(paths) do
        if land.is_synced_template(prefixes, path) then
            synced[#synced + 1] = path
        end
    end
    table.sort(synced)
    if #synced == 0 then
        return {}
    end
    local lines = { "The dev sync templates changed. Synced repos run dev sync:" }
    for _, path in ipairs(synced) do
        lines[#lines + 1] = "  " .. path
    end
    return lines
end

---Move every Release card the shipped revision holds to Done, each with a done note.
---@param backend the board
---@param cards the Release cards
---@param rev the revset the ship covers
---@param commit the full commit the revset names
---@param deps the board commands the batch calls
---@param released the tag and ci run of the release the ship published, nil when none
---@param repo the repo name ci knows the runs by
---@return lines what moved and what stayed
---@return ok false when a note or a move failed
local function ship_batch(
    backend: core.Backend,
    cards: { core.Card },
    rev: string,
    commit: string,
    deps: Deps,
    released: release.Released?,
    repo: string
): ({ string }, boolean)
    local stages = assert(backend.stages)
    local name = rev == Ship.DEFAULT_REV and "trunk" or rev
    local text = string.format("Shipped in %s, commit %s.", name, land.short(commit))
    if released then
        text = text .. string.format(" Released %s from ci run %s.", released.tag, released.run)
    end
    local moved: { string } = {}
    local kept: { string } = {}
    local stranded: { string } = {}
    local reopened: { string } = {}
    local ok = true
    local landed_commits: { string } = {}
    local uncovered = trigger.reader()
    for _, card in ipairs(cards) do
        local short = card.id:sub(1, core.MIN_PREFIX)
        local reason, landed, reverted = Ship.reason(backend, card, commit, name)
        if landed then
            landed_commits[#landed_commits + 1] = landed
        end
        if not reason and not reverted and stages.gate and card.column == stages.gate then
            reason = guards.gate_reason(assert(backend.root), repo, landed, uncovered)
        end
        if reason then
            kept[#kept + 1] = "  " .. short .. " " .. card.name .. ": " .. reason
        elseif reverted then
            local refusal = Ship.reopen(backend, card, deps)
            if refusal then
                ok = false
                kept[#kept + 1] = "  " .. short .. " " .. card.name .. ": " .. refusal
            else
                reopened[#reopened + 1] = "  " .. short .. " " .. card.name
            end
        else
            local result = deps.move_card(backend, { card.id, stages:done_column() }, uncovered)
            local moved_ok = result ~= nil and not result.code
            local noted: boolean?, why: string? = moved_ok, nil
            if moved_ok then
                noted, why = backend:note(card.id, text, nil, { kind = core.NoteKind.DONE })
            end
            if moved_ok and noted then
                moved[#moved + 1] = "  " .. short .. " " .. card.name
            elseif moved_ok then
                ok = false
                stranded[#stranded + 1] = "  "
                    .. short
                    .. " "
                    .. card.name
                    .. ": "
                    .. (if why then why else "The note was not written.")
            else
                ok = false
                kept[#kept + 1] = "  "
                    .. short
                    .. " "
                    .. card.name
                    .. ": "
                    .. (result and result.message or why or "")
            end
        end
    end
    local lines: { string } = {
        string.format(
            "shipped %s at %s commit %s",
            deps.count_text(#moved, "card"),
            name,
            land.short(commit)
        ),
    }
    for _, line in ipairs(moved) do
        lines[#lines + 1] = line
    end
    if #reopened > 0 then
        lines[#lines + 1] = "These cards were reverted and are back in " .. stages.ready .. ":"
        for _, line in ipairs(reopened) do
            lines[#lines + 1] = line
        end
    end
    if #kept > 0 then
        lines[#lines + 1] = "These cards stay in " .. stages.release .. ":"
        for _, line in ipairs(kept) do
            lines[#lines + 1] = line
        end
    end
    if #stranded > 0 then
        lines[#lines + 1] = "These cards moved to "
            .. stages:done_column()
            .. " with no done note. Write each note by hand:"
        for _, line in ipairs(stranded) do
            lines[#lines + 1] = line
        end
    end
    for _, line in ipairs(ship_templates(assert(backend.root), landed_commits)) do
        lines[#lines + 1] = line
    end
    return lines, ok
end

---Revert a suspect's landed commit and note it, leaving the card in Release until the revert lands.
---@param backend the board
---@param entry the suspect
---@param seconds how long it has been red
---@return said what happened, as sentences
function Ship.requeue(backend: core.Backend, entry: suspects.Entry, seconds: number): string
    local short = land.short(entry.landed)
    local ok, reason, detail = revert.apply(assert(backend.root), entry.landed)
    if not ok then
        if reason == revert.Reason.CONFLICT then
            return "The revert of " .. short .. " conflicts with later changes, so it is left."
        end
        return "The revert of " .. short .. " failed. " .. tostring(detail)
    end
    backend:note(
        entry.card.id,
        string.format(
            "Reverted landed commit %s after the batch stayed red for %d seconds. "
                .. "Land the revert, then ship again.",
            short,
            seconds
        ),
        nil,
        { kind = core.NoteKind.DECISION }
    )
    return "Reverted "
        .. short
        .. ". The card stays in "
        .. assert(backend.stages).release
        .. " until it lands."
end

---Note each red suspect, and revert the landed commit of one that stayed red past `revert_after`.
---@param backend the board
---@param named the suspect cards the failed ship named
---@param commit the full commit the ship tested
---@param cases the failing cases of the ship
---@return lines what happened to each suspect
function Ship.settle(
    backend: core.Backend,
    named: { suspects.Entry },
    commit: string,
    cases: { string }
): { string }
    local root = assert(backend.root)
    local after = tonumber((config.get(root, "board.release.revert_after"))) or revert.AFTER_SECONDS
    local now = os.time()
    local lines: { string } = {}
    for _, entry in ipairs(revert.newest_first(root, named)) do
        local since = revert.red_since(backend:comments(entry.card.id) or {}, cases)
        local said: string
        if not since then
            local ok, why = backend:note(
                entry.card.id,
                revert.red_text(land.short(commit), now, cases),
                nil,
                { kind = core.NoteKind.STATUS }
            )
            said = ok and "First red, so the card is noted."
                or ("First red, but the note failed. " .. tostring(why))
        elseif now - since < after then
            said = string.format("Red for %d seconds. Reverted after %d.", now - since, after)
        else
            said = Ship.requeue(backend, entry, now - since)
        end
        lines[#lines + 1] = "  " .. entry.label .. ": " .. said
    end
    return lines
end

type SuspectsOpts = {
    ---the failing test files the command printed
    files: { string },
    ---the failing cases the command printed, nil when it printed none
    cases: { string }?,
    ---the revset the ship covers
    rev: string,
    ---the full commit the revset names
    commit: string,
}

---Name the cards of a batch that touched the files a failed release command left failing.
---@param backend the board
---@param opts the failing test files and cases the command printed, the revset the ship covers and the full commit it names
---@return lines the suspect list
function Ship.suspects(backend: core.Backend, opts: SuspectsOpts): { string }
    local files, commit = opts.files, opts.commit
    local name = opts.rev == Ship.DEFAULT_REV and "trunk" or opts.rev
    local release_column = assert(backend.stages).release
    local cards = backend:cards({ column = release_column }) or {}
    local entries: { suspects.Entry } = {}
    for _, card in ipairs(cards) do
        if card.column == release_column then
            local reason, landed, reverted = Ship.reason(backend, card, commit, name)
            if not reason and landed and not reverted then
                entries[#entries + 1] = {
                    label = card.id:sub(1, core.MIN_PREFIX) .. " " .. card.name,
                    landed = landed,
                    card = card,
                }
            end
        end
    end
    local lines, named = suspects.lines(assert(backend.root), files, entries)
    for _, line in ipairs(Ship.settle(backend, named, commit, opts.cases or {})) do
        lines[#lines + 1] = line
    end
    return lines
end

export type Opts = {
    ---the revision to ship, trunk when nil
    rev: string?,
    ---the release command after `--`, empty for the `[board.release]` rows
    command: { string },
    ---the repo name ci knows the runs by
    repo: string,
}

---Refuse the ship while a trigger pipeline's newest run at or before the commit is red.
---@param backend the board
---@param repo the repo name ci knows the runs by
---@param commit the full commit the ship names
---@return refusal nil when no such run is red
local function trigger_refusal(backend: core.Backend, repo: string, commit: string): guards.Result?
    -- Read the newest run of each trigger pipeline at or before the commit
    local readings, readable, skipped = trigger.newest_at(assert(backend.root), repo, commit)
    if not readable then
        command.note("Trigger runs could not be read from ci, so the ship did not check them.")
        return nil
    end
    for _, skip in ipairs(skipped) do
        command.note(trigger.skip_line(skip))
    end

    -- Collect the runs that failed
    local red: { trigger.Reading } = {}
    for _, reading in ipairs(readings) do
        if reading.run.status == trigger.FAILED then
            red[#red + 1] = reading
        end
    end
    if #red == 0 then
        return nil
    end

    -- Name each red run with its sha and the card it has
    local cards = backend:cards({ summary = true }) or {}
    local lines: { string } = {}
    for i, reading in ipairs(red) do
        local id = trunk.card_for(cards, reading)
        local card = if id then `red card {id:sub(1, core.MIN_PREFIX)}` else "no red card yet"
        lines[i] = `{reading.pipeline} run {reading.run.run} failed at `
            .. `{land.short(reading.run.commit)}, {card}.`
    end
    return failure(
        `Trunk is red at or before {land.short(commit)}.\n{table.concat(lines, "\n")}\n`
            .. "Fix trunk forward or revert, then ship again. No row ran and no card moved."
    )
end

---Try once more to remove a ship workspace after an interrupt hit its removal.
---
---The folder is removed when it is still there. A folder already in the trash
---leaves a record that jj or git still lists, which is dropped. A second
---attempt that is refused or raises is named on standard error.
---@param root the project's root
---@param name the workspace's name
---@param path the workspace's folder
local function finish_removal(root: string, name: string, path: string)
    local ws = require("@dev/cmd/ws")
    local ok, result = pcall(function(): any
        if ws.path(root, name) then
            return ws.remove(root, name, {})
        elseif ws.listed(root, name) then
            return ws.remove(root, name, { missing = path })
        end
        return nil
    end)
    local reason: string? = nil
    if not ok then
        reason = tostring(result)
    elseif result and not result.ok then
        reason = ws.describe(result)
    end
    if reason then
        command.note(`The workspace {name} was left at {path}: {reason}.`)
    end
end

---Ship the Release cards a tested revision holds.
---@param backend the board
---@param opts the revision and the release command
---@param deps the board commands the ship calls
---@return result the ship's outcome
function M.ship(backend: core.Backend, opts: Opts, deps: Deps): guards.Result
    local rev = opts.rev or Ship.DEFAULT_REV
    local runs, err = ship_runs(backend, opts.command)
    if not runs then
        return assert(err)
    end
    local pipeline, bad = release_pipeline(backend, opts.command)
    if bad then
        return failure(bad)
    end
    local root = backend.root
    if not root then
        return failure("`dev board ship` needs the project's root.")
    end
    local commit = land.fetched_commit(root, rev)
    if not commit then
        return failure("Revision " .. rev .. " does not name one commit. No card moved.")
    end
    local refusal = trigger_refusal(backend, opts.repo, commit)
    if refusal then
        return refusal
    end
    local ws = require("@dev/cmd/ws")
    local stem = `{M.WORKSPACE_PREFIX}{land.short(commit)}-{os.time()}`
    local name, taken = stem, 1
    while ws.path(root, name) do
        taken += 1
        name = `{stem}-{taken}`
    end
    local path, why, code = ws.make(root, name, function() end, { at = commit })
    if not path then
        return failure(
            string.format(
                "The workspace for the rows could not be made at %s. %s No card moved.",
                land.short(commit),
                why or `The vcs command exited {code}.`
            )
        )
    end
    local pin: Pin = { root = path, commit = commit }
    local ran, failed, released = pcall(ship_ran, backend, runs, pin, function(row: check.Row)
        local failing = { files = row.failed or {}, cases = row.cases, rev = rev, commit = commit }
        return Ship.suspects(backend, failing)
    end, pipeline)
    local removal, removed = pcall(function(): any
        return ws.remove(root, name, {})
    end)
    if not removal then
        finish_removal(root, name, path)
        error(if ran then removed else failed, 0)
    end
    if not ran then
        error(failed, 0)
    end
    local left = if removed.ok
        then ""
        else string.format(
            "\nThe workspace %s was left at %s: %s.",
            name,
            path,
            ws.describe(removed)
        )
    if failed then
        failed.message = (failed.message or "") .. left
        return failed
    end
    local release_column = assert(backend.stages).release
    local cards, message = backend:cards({ column = release_column })
    if not cards then
        return failure(message)
    end
    local waiting: { core.Card } = {}
    for _, card in ipairs(cards) do
        if card.column == release_column then
            waiting[#waiting + 1] = card
        end
    end
    local lines, ok = ship_batch(backend, waiting, rev, commit, deps, released, opts.repo)
    if released then
        table.insert(lines, 1, released.text)
    end
    local main = follow.main(root)
    if main then
        trunk.record_ship(opts.repo, commit)
        lines[#lines + 1] = follow.launch(main, commit)
    end
    local text = table.concat(lines, "\n") .. left
    if not ok then
        return failure(text)
    end
    return { output = text }
end

return M
