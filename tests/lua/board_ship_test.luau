--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local ship = require("@dev/board/ship")
local trunk = require("@dev/board/trunk")
local revert = require("@dev/board/revert")
local cmd_board = require("@dev/cmd/board")
local command = require("@dev/command")
local ws = require("@dev/cmd/ws")
local builtin_os: any = os
local os = require("@dev/os")
local localboard = require("@dev/board/localboard")
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")

local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }
local BOARD = "mine"

local PASSING_RELEASE = table.concat({
    "",
    "[board.release]",
    'checks = ["true"]',
    "",
}, "\n")
local FAILING_RELEASE = table.concat({
    "",
    "[board.release]",
    'checks = ["false"]',
    "",
}, "\n")

local function must(first, second)
    local code = type(first) == "number" and first or second
    assert(code == 0, tostring(first))
end

local function jj(root, ...)
    local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
    local out, code = os.capture(argv, { stderr = "null", env = IDENT })
    assert(code == 0, out)
    return out
end

local function project(extra, files)
    -- Sandbox the project with a local board config
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "' .. BOARD .. '"',
        "",
    }, "\n")
    local laid = { [".dev/config.toml"] = config .. (extra or "") }
    for path, text in pairs(files or {}) do
        laid[path] = text
    end
    local root = support.sandbox(laid, {})

    -- Give the project an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")

    -- Make the bare remote and a jj repo that points at it
    local bare = support.tempdir()
    must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, { stdout = "null" }))
    must(os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null", env = IDENT }))
    jj(root, "git", "remote", "add", "origin", bare)

    -- Push a seed commit as trunk
    assert(fs.write(root .. "/seed.txt", "seed\n"), "write failed")
    jj(root, "commit", "-m", "base")
    jj(root, "bookmark", "create", "master", "-r", "@-")
    jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
    return root, home
end

local function dev(root, home, args, extra)
    local env = {
        HOME = home,
        XDG_STATE_HOME = home .. "/state",
        JJ_USER = "t",
        JJ_EMAIL = "t@example.com",
        DEV_AGENT = "dotfiles/shipper",
        GIT_AUTHOR_NAME = "t",
        GIT_AUTHOR_EMAIL = "t@example.com",
        GIT_COMMITTER_NAME = "t",
        GIT_COMMITTER_EMAIL = "t@example.com",
    }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return support.dev(root, args, { env = env })
end

local READY_OUTCOMES = {
    "It works (reviewer judgement)",
    "It reads well (check: dev --remote lint)",
    "It is documented (check: dev --remote lint)",
}
local READY_CHECKS = "dev --remote lint"

local function trunk_commit(root)
    return jj(root, "log", "-r", "master@origin", "--no-graph", "-T", "commit_id")
end

local function land_note(root, home, id, commit)
    must(dev(root, home, {
        "board",
        "note",
        id,
        "Landed commit " .. commit .. " (change abc) on trunk, run by x.",
    }))
end

local function push_commit(root, name)
    assert(fs.write(root .. "/" .. name .. ".txt", name .. "\n"), "write failed")
    jj(root, "commit", "-m", name)
    jj(root, "bookmark", "set", "master", "-r", "@-")
    jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
    return trunk_commit(root)
end

local function release_card(root, home, name, outcomes, landed)
    -- Build the add command with one flag per outcome
    local argv = {
        "board",
        "add",
        name,
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
    }
    for _, outcome in ipairs(outcomes) do
        argv[#argv + 1] = "--done-when"
        argv[#argv + 1] = outcome
    end

    -- Add the card and read its id
    local out = dev(root, home, argv)
    local id = assert(out:match("added (%x+)"), out)

    -- Move the card into Release
    support.place(support.board_file(home, BOARD), id, support.COLUMN_NAME.RELEASE)

    -- Note the landing unless the card is meant to have none
    if landed ~= false then
        land_note(root, home, id, landed or trunk_commit(root))
    end
    return id
end

local function tick(root, home, id)
    must(dev(root, home, { "board", "outcome", id, "--tick", "1", "--as", "verifier" }))
end

local function state(home, id)
    local doc = assert(
        json.decode(assert(fs.read(support.board_file(home, BOARD)), "read failed")),
        "decode failed"
    )
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            for _, column in ipairs(doc.columns) do
                if column.id == card.column_id then
                    return column.name, card.comments or {}
                end
            end
        end
    end
end

local function red_notes(home, id)
    local count = 0
    for _, comment in ipairs(select(2, state(home, id))) do
        if comment.body:find("^Ship went red") then
            count = count + 1
        end
    end
    return count
end

local function label_owner_hold(home, id)
    local file = support.board_file(home, BOARD)
    local doc = assert(json.decode(assert(fs.read(file), "read failed")), "decode failed")
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            card.labels = card.labels or {}
            card.labels[#card.labels + 1] = "needs:human"
            return assert(fs.write(file, (assert(json.encode(doc), "encode failed"))))
        end
    end
    error("no card " .. id)
end

local function done_notes(comments)
    local found = {}
    for _, comment in ipairs(comments) do
        if comment.kind == "done" then
            found[#found + 1] = comment.body
        end
    end
    return found
end

---Ship in this process with `ws.remove` replaced by `remove(real, seen, root, name, opts)`.
---@return whether the ship returned, what it raised or returned, the stderr lines and `seen`
local function ship_removing(root, home, remove)
    local backend = localboard.new({
        name = BOARD,
        path = support.board_file(home, BOARD),
        private = true,
    })
    backend.root = root
    backend.stages = board.stages(nil, {})
    local seen: { calls: number, name: string?, path: string?, missing: string? } = { calls = 0 }
    local lines: { string } = {}
    local real, note = ws.remove, command.note
    ws.remove = function(at: string, name: string, opts: any): any
        seen.calls += 1
        seen.name = name
        seen.path = seen.path or ws.path(at, name)
        return remove(real, seen, at, name, opts)
    end
    command.note = function(text: string)
        lines[#lines + 1] = text
    end
    os.setenv("DEV_WS_ROOT", support.tempdir())
    local passed, result = pcall(cmd_board.run, "ship", { "--", "true" }, backend)
    os.setenv("DEV_WS_ROOT", nil)
    ws.remove = real
    command.note = note
    return passed, result, lines, seen
end

local function left_lines(lines)
    local found = {}
    for _, line in ipairs(lines) do
        if line:find("was left at", 1, true) then
            found[#found + 1] = line
        end
    end
    return found
end

if os.which("jj") then
    test("ship moves every release card with ticked outcomes to Done", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land three cards in Release and tick one outcome on each
        local first = release_card(root, home, "First", { "It works" })
        local second = release_card(root, home, "Second", { "It works" })
        local open = release_card(root, home, "Open", { "It works", "It ships" })
        tick(root, home, first)
        tick(root, home, second)
        tick(root, home, open)

        -- Ship the board
        local trunk = trunk_commit(root)
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)

        -- Check the finished cards moved to Done with one note naming trunk
        for _, id in ipairs({ first, second }) do
            local column, comments = state(home, id)
            eq(column, support.COLUMN_NAME.DONE)
            local notes = done_notes(comments)
            eq(#notes, 1)
            ok(notes[1]:find(trunk:sub(1, 12), 1, true), notes[1])
        end

        -- Check the unfinished card stayed and the report names it
        eq((state(home, open)), support.COLUMN_NAME.RELEASE)
        ok(out:find("shipped 2 cards", 1, true), out)
        ok(out:find("These cards stay in Release:", 1, true), out)
        ok(out:find(open:sub(1, 4), 1, true), out)
    end)

    test("ship counts a card moved with --landed-with in the release of the other card", function()
        -- Start a project with a landed card in Release and a card in Verify with no land note
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local first = release_card(root, home, "First", { "It works" })
        tick(root, home, first)
        local second = release_card(root, home, "Second", { "It works" }, false)
        support.place(support.board_file(home, BOARD), second, support.COLUMN_NAME.VERIFY)
        tick(root, home, second)

        -- Move the second card into Release as landed with the first
        local trunk = trunk_commit(root)
        local moved, moved_code =
            dev(root, home, { "board", "move", second, "release", "--landed-with", first })
        eq(moved_code, 0, moved)
        local column, comments = state(home, second)
        eq(column, support.COLUMN_NAME.RELEASE)
        local notes = done_notes(comments)
        eq(#notes, 1)
        ok(
            notes[1]:find("^Landed commit " .. trunk .. " on trunk, in the commit of card "),
            notes[1]
        )
        ok(notes[1]:find(first:sub(1, board.MIN_PREFIX), 1, true), notes[1])

        -- Ship the board and check both cards moved to Done with the release's commit
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        ok(out:find("shipped 2 cards", 1, true), out)
        local shipped, shipped_comments = state(home, second)
        eq(shipped, support.COLUMN_NAME.DONE)
        local shipped_notes = done_notes(shipped_comments)
        eq(#shipped_notes, 2)
        ok(shipped_notes[2]:find(trunk:sub(1, 12), 1, true), shipped_notes[2])
    end)

    test("ship lists a card moved with no done note and exits 1", function()
        -- Start a project with a ticked card in Release
        local root, home = project()
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Wrap the board so that every note is refused
        local backend = localboard.new({
            name = BOARD,
            path = support.board_file(home, BOARD),
            private = true,
        })
        backend.root = root
        backend.stages = board.stages(nil, {})
        backend.note = function()
            return nil, "The board refused the note."
        end

        -- Ship through the wrapped board and read the report
        os.setenv("DEV_WS_ROOT", support.tempdir())
        local result = cmd_board.run("ship", { "--", "true" }, backend)
        os.setenv("DEV_WS_ROOT", nil)
        eq(result.code, 1, result.message)
        ok(
            result.message:find(
                "These cards moved to Done with no done note. Write each note by hand:",
                1,
                true
            ),
            result.message
        )
        ok(
            result.message:find(
                id:sub(1, board.MIN_PREFIX) .. " First: The board refused the note.",
                1,
                true
            ),
            result.message
        )

        -- Check the card still moved to Done without a note
        local column, comments = state(home, id)
        eq(column, support.COLUMN_NAME.DONE)
        eq(#done_notes(comments), 0)
    end)

    local UNHELD = string.rep("c", 40)

    ---Put a stub ci first on PATH that lists the given trigger pipelines and their runs.
    ---@param root the project root
    ---@param pipelines the trigger pipelines and their runs, a run's jobs held as JSON
    ---@return env the variables that point dev at the stub's files
    local function trigger_ci(root, pipelines)
        local dir = support.tempdir()
        local listed = {}
        for i, pipeline in ipairs(pipelines) do
            listed[i] = string.format(
                '{"name":"%s","on":{"change":false,"nightly":%s,"trunk":%s}}',
                pipeline.name,
                tostring(pipeline.nightly_only == true),
                tostring(pipeline.nightly_only ~= true)
            )
            local runs = {}
            for j, run in ipairs(pipeline.runs) do
                runs[j] = string.format(
                    '{"run":"%s","commit":"%s","pipeline":"%s","status":"%s","created_at":1000}',
                    run.run,
                    run.commit,
                    pipeline.name,
                    run.status
                )
            end
            assert(fs.write(`{dir}/{pipeline.name}.json`, `\{"runs":[{table.concat(runs, ",")}]}`))
            for _, run in ipairs(pipeline.runs) do
                if run.jobs then
                    assert(
                        fs.write(
                            `{dir}/run_{run.run}.json`,
                            `\{"run":"{run.run}","status":"{run.status}","jobs":[{run.jobs}]}`
                        )
                    )
                end
            end
        end
        listed[#listed + 1] = ""
        assert(fs.write(`{dir}/pipelines`, table.concat(listed, "\n")))
        local body = table.concat({
            "#!/bin/sh",
            [[[ "$*" != "--json --version" ] || { echo '{"protocol":132}'; exit 0; }]],
            'echo "$*" >> "$CI_DIR/calls"',
            '[ ! -e "$CI_DIR/down" ] || exit 1',
            'case "$*" in',
            '*"run --list"*)',
            '    cat "$CI_DIR/pipelines"',
            "    exit 0",
            "    ;;",
            '*" ps -a "*)',
            "    ;;",
            '*" ps "*)',
            '    for arg in "$@"; do',
            '        [ "$last" = ps ] && run=$arg',
            "        last=$arg",
            "    done",
            '    cat "$CI_DIR/run_$run.json" 2>/dev/null || exit 1',
            "    exit 0",
            "    ;;",
            "esac",
            'for arg in "$@"; do',
            '    [ "$prev" = --pipeline ] && pipeline=$arg',
            "    prev=$arg",
            "done",
            'cat "$CI_DIR/$pipeline.json"',
            "",
        }, "\n")
        assert(fs.mkdir(`{root}/bin`, { parents = true }), "mkdir failed")
        assert(fs.write(`{root}/bin/ci`, body), "write failed")
        must(os.run({ "chmod", "755", `{root}/bin/ci` }))
        return { CI_DIR = dir }
    end

    test("ship refuses before any row runs when a trigger run at its commit is red", function()
        -- Start a project whose release row fails, and whose trunk run failed with a card
        local root, home = project(FAILING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = trunk, status = "failed" } } },
        })
        local red = release_card(
            root,
            home,
            `trunk run r1 failed at {trunk:sub(1, 8)}`,
            { "It works" },
            false
        )
        local waiting = release_card(root, home, "Waiting", { "It works" })
        tick(root, home, waiting)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect the refusal to name the run, its sha and its card, and no row to have run
        eq(code, 1, out)
        ok(out:find("trunk run r1 failed at " .. trunk:sub(1, 8), 1, true), out)
        ok(out:find("red card " .. red:sub(1, board.MIN_PREFIX), 1, true), out)
        ok(out:find("No row ran and no card moved.", 1, true), out)
        eq(out:find("Ship went red", 1, true), nil)
        eq((state(home, waiting)), support.COLUMN_NAME.RELEASE)
        eq(red_notes(home, waiting), 0)
    end)

    test("ship refuses on a red nightly-only pipeline", function()
        -- Fail the newest run of a pipeline that only the nightly trigger starts
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            {
                name = "soak",
                nightly_only = true,
                runs = { { run = "n1", commit = trunk, status = "failed" } },
            },
        })
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the refusal to name the run and no card to have moved
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 1, out)
        ok(out:find("soak run n1 failed at " .. trunk:sub(1, 8), 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship refuses on a red run at an ancestor of its commit", function()
        -- Fail the only run, which tested the commit before the one trunk holds
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local base = trunk_commit(root)
        push_commit(root, "later")
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = base, status = "failed" } } },
        })

        -- Expect the refusal to name the run at the ancestor
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 1, out)
        ok(out:find("trunk run r1 failed at " .. base:sub(1, 8), 1, true), out)
    end)

    test("ship names a red run that has no card yet", function()
        -- Fail the trunk run and file no card for it
        local root, home = project(FAILING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = trunk, status = "failed" } } },
        })

        -- Expect the refusal to say no card exists
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 1, out)
        ok(out:find("no red card yet", 1, true), out)
    end)

    local PASSED_JOB = support.CI_JOB.PASSED
    local REFUSED_JOB = support.CI_JOB.REFUSED
    local FAILED_JOB = support.CI_JOB.FAILED

    test("ship falls back past a run that failed at placement and says which", function()
        -- Refuse the newest run at placement with a green run behind it
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            {
                name = "trunk",
                runs = {
                    {
                        run = "r2",
                        commit = trunk,
                        status = "failed",
                        jobs = PASSED_JOB .. "," .. REFUSED_JOB,
                    },
                    { run = "r1", commit = trunk, status = "passed" },
                },
            },
        })
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the ship to run, and the output to name the skipped run and its cause
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 0, out)
        ok(
            out:find(
                "trunk: run r2 skipped, no failed job started (cannot_run), so it reads unknown",
                1,
                true
            ),
            out
        )
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship proceeds when no run of a pipeline ran at its commit", function()
        -- Refuse the pipeline's only run at placement
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            {
                name = "trunk",
                runs = { { run = "r1", commit = trunk, status = "failed", jobs = REFUSED_JOB } },
            },
        })
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the ship to run with no refusal and the skipped run named
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 0, out)
        ok(out:find("trunk: run r1 skipped", 1, true), out)
        eq(out:find("Trunk is red", 1, true), nil)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship refuses a run with one real failure beside a placement refusal", function()
        -- Fail one job for real in the same run that has a placement refusal
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local trunk = trunk_commit(root)
        local ci = trigger_ci(root, {
            {
                name = "trunk",
                runs = {
                    {
                        run = "r1",
                        commit = trunk,
                        status = "failed",
                        jobs = REFUSED_JOB .. "," .. FAILED_JOB,
                    },
                },
            },
        })

        -- Expect the refusal to name the run
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 1, out)
        ok(out:find("trunk run r1 failed at " .. trunk:sub(1, 8), 1, true), out)
        eq(out:find("skipped", 1, true), nil)
    end)

    test("ship proceeds when every trigger run at or before its commit is green", function()
        -- Fail a run on a commit trunk does not hold, and an older run behind a newer green one
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local base = trunk_commit(root)
        local trunk = push_commit(root, "later")
        local ci = trigger_ci(root, {
            {
                name = "soak",
                runs = {
                    { run = "s2", commit = trunk, status = "passed" },
                    { run = "s1", commit = base, status = "failed" },
                },
            },
            {
                name = "nightly",
                runs = {
                    { run = "n2", commit = UNHELD, status = "failed" },
                    { run = "n1", commit = trunk, status = "passed" },
                },
            },
            { name = "trunk", runs = { { run = "t1", commit = trunk, status = "passed" } } },
        })
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the ship to run and move the card to Done
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship proceeds when a trigger pipeline has no run at or before its commit", function()
        -- List one pipeline with no run and one whose only run is on a commit trunk does not hold
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local ci = trigger_ci(root, {
            { name = "nightly", runs = { { run = "n1", commit = UNHELD, status = "failed" } } },
            { name = "trunk", runs = {} },
        })
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the ship to run and move the card to Done
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship goes on and says so when ci cannot be read", function()
        -- Make the stub ci fail
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local ci = trigger_ci(root, {})
        assert(fs.write(`{ci.CI_DIR}/down`, ""))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Expect the ship to run and the output to say the runs were not read
        local out, code = dev(root, home, { "board", "ship" }, ci)
        eq(code, 0, out)
        ok(out:find("could not be read from ci", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    ---Make a project whose Release column is flagged gate pending, with a ticked card landed in it.
    ---@param runs the runs of the one trunk pipeline, a function of the base commit
    ---@return root the project root
    ---@return home the home that holds the board
    ---@return id the card's id
    ---@return ci the variables that point dev at the stub ci
    ---@return base the commit the card landed in
    local function gated_card(runs)
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local ci = trigger_ci(root, { { name = "trunk", runs = runs(base) } })
        return root, home, id, ci, base
    end

    test("move to Done keeps a gate card no trunk run covers and names the pipeline", function()
        -- Give the trunk pipeline no run at all
        local root, home, id, ci = gated_card(function()
            return {}
        end)

        -- Expect the refusal to name the pipeline and the card to stay
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("stays in Release and cannot move to Done.", 1, true), out)
        ok(out:find("No green run of the trunk pipeline trunk holds its landed", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("move to Done keeps a gate column card whose only trunk run failed", function()
        -- Fail the one run, which tested the landed commit
        local root, home, id, ci = gated_card(function(base: string)
            return { { run = "r1", commit = base, status = "failed" } }
        end)

        -- Expect the card to stay
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("No green run of the trunk pipeline trunk", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("move to Done keeps a gate card whose green run is older than its commit", function()
        -- Pass a run that tested the commit before the landed one
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local older = trunk_commit(root)
        push_commit(root, "later")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = older, status = "passed" } } },
        })

        -- Expect the card to stay
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("No green run of the trunk pipeline trunk", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("move to Done passes a gate card a green run of its trunk pipeline holds", function()
        -- Pass a run of the landed commit
        local root, home, id, ci = gated_card(function(base: string)
            return { { run = "r1", commit = base, status = "passed" } }
        end)

        -- Expect the card to move
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("move to Done passes a gate column card a green run of a later commit holds", function()
        -- Pass a run of a commit pushed after the card landed
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local later = push_commit(root, "later")
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = later, status = "passed" } } },
        })

        -- Expect the card to move
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("move to Done keeps a gate card when one of two trunk pipelines is not green", function()
        -- Pass one pipeline and give the other no run
        local root, home, id = gated_card(function()
            return {}
        end)
        local base = trunk_commit(root)
        local ci = trigger_ci(root, {
            { name = "alpha", runs = { { run = "a1", commit = base, status = "passed" } } },
            { name = "beta", runs = {} },
        })

        -- Expect the refusal to name only the pipeline that has not passed
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("No green run of the trunk pipeline beta holds", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("move to Done passes a gate column card when the repo has no trunk pipeline", function()
        -- List no pipeline at all
        local root, home, id = gated_card(function()
            return {}
        end)
        local ci = trigger_ci(root, {})

        -- Expect the card to move
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("move to Done keeps a gate column card and names ci when ci cannot be read", function()
        -- Make the stub ci fail
        local root, home, id, ci = gated_card(function(base: string)
            return { { run = "r1", commit = base, status = "passed" } }
        end)
        assert(fs.write(`{ci.CI_DIR}/down`, ""))

        -- Expect the card to stay with a reason that names ci
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("The ci runs could not be read, so its trunk runs are unknown.", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("move to Done with --no-change keeps a gate card no trunk run covers", function()
        -- Give the trunk pipeline no run at all
        local root, home, id, ci = gated_card(function()
            return {}
        end)

        -- Expect the flag to open no way past the trunk runs
        local out, code = dev(root, home, { "board", "move", id, "done", "--no-change" }, ci)
        eq(code, 1, out)
        ok(out:find("stays in Release and cannot move to Done.", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("discard moves a gate card no trunk run covers to Done", function()
        -- Give the trunk pipeline no run at all
        local root, home, id, ci = gated_card(function()
            return {}
        end)

        -- Expect the drop to go through with no landed commit needed
        local out, code = dev(root, home, { "board", "discard", id, "--reason", "dropped" }, ci)
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("move to Done keeps a gate column card with no landed commit in its notes", function()
        -- Place a ticked card in the gate column with no land note
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local id = release_card(root, home, "First", { "It works" }, false)
        tick(root, home, id)
        local ci = trigger_ci(root, {})

        -- Expect the card to stay
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)
        eq(code, 1, out)
        ok(out:find("It has no landed commit in its notes", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    ---Make a gated project with a partner card landed at the base commit and a ticked gate card.
    ---@param own the commit of the gate card's own land note, a function of the base commit, nil for none
    ---@param runs the runs of the one trunk pipeline, a function of the base and the later commit
    ---@param partner_later true to land the partner at the later commit, else at the base
    ---@return root the project root
    ---@return home the home that holds the board
    ---@return id the gate card's id
    ---@return partner the partner card's id
    ---@return ci the variables that point dev at the stub ci
    ---@return base the commit the partner landed in
    local function partnered_card(own, runs, partner_later)
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local later = push_commit(root, "later")
        local at = if partner_later then later else base
        local partner = release_card(root, home, "Partner", { "It works" }, at)
        local landed = if own then own(base, later) else false
        local id = release_card(root, home, "Own", { "It works" }, landed)
        tick(root, home, id)
        local ci = trigger_ci(root, { { name = "trunk", runs = runs(base, later) } })
        return root, home, id, partner, ci, base
    end

    test(
        "move to Done with --landed-with passes a gate card with no land note a green run",
        function()
            -- Hold the commit of the partner with a green run
            local root, home, id, partner, ci = partnered_card(nil, function(base: string)
                return { { run = "r1", commit = base, status = "passed" } }
            end)

            -- Expect the card to move
            local out, code =
                dev(root, home, { "board", "move", id, "done", "--landed-with", partner }, ci)
            eq(code, 0, out)
            eq((state(home, id)), support.COLUMN_NAME.DONE)
        end
    )

    test(
        "move to Done with --landed-with keeps a gate card with no land note and no run",
        function()
            -- Give the trunk pipeline no run at all
            local root, home, id, partner, ci = partnered_card(nil, function()
                return {}
            end)

            -- Expect the refusal to name the pipeline and the card to stay
            local out, code =
                dev(root, home, { "board", "move", id, "done", "--landed-with", partner }, ci)
            eq(code, 1, out)
            ok(out:find("No green run of the trunk pipeline trunk holds", 1, true), out)
            eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        end
    )

    test("move to Done with --landed-with keeps a gate card newer than its partner", function()
        -- Land the card after the partner and hold only the partner commit with a green run
        local root, home, id, partner, ci, base = partnered_card(function(_: string, later: string)
            return later
        end, function(base: string)
            return { { run = "r1", commit = base, status = "passed" } }
        end)

        -- Expect the refusal to name both commits, the card to stay and no done note
        local out, code =
            dev(root, home, { "board", "move", id, "done", "--landed-with", partner }, ci)
        eq(code, 1, out)
        ok(out:find("Its own landed commit", 1, true), out)
        ok(out:find(base:sub(1, 12), 1, true), out)
        local column, comments = state(home, id)
        eq(column, support.COLUMN_NAME.RELEASE)
        eq(#done_notes(comments), 0)
    end)

    test("move to Release with --landed-with keeps a card newer than its partner", function()
        -- Land the card after the partner, with the card in Verify
        local root, home, id, partner, ci = partnered_card(function(_: string, later: string)
            return later
        end, function()
            return {}
        end)
        support.place(support.board_file(home, BOARD), id, support.COLUMN_NAME.VERIFY)

        -- Expect the refusal to name both commits and no move
        local out, code =
            dev(root, home, { "board", "move", id, "release", "--landed-with", partner }, ci)
        eq(code, 1, out)
        ok(out:find("Its own landed commit", 1, true), out)
        local column, comments = state(home, id)
        eq(column, support.COLUMN_NAME.VERIFY)
        eq(#done_notes(comments), 0)
    end)

    for _, case in ipairs({ { "equal", false }, { "ancestor", true } }) do
        local name, partner_later = case[1], case[2]
        test(
            `move to Done with --landed-with passes a gate card whose own commit is {name}`,
            function()
                -- Land the card at the base, with the partner at the base or after it
                local root, home, id, partner, ci = partnered_card(function(base: string)
                    return base
                end, function(base: string, later: string)
                    return {
                        {
                            run = "r1",
                            commit = if partner_later then later else base,
                            status = "passed",
                        },
                    }
                end, partner_later)

                -- Expect the card to move
                local out, code =
                    dev(root, home, { "board", "move", id, "done", "--landed-with", partner }, ci)
                eq(code, 0, out)
                eq((state(home, id)), support.COLUMN_NAME.DONE)
            end
        )
    end

    test("ship keeps the cards no trunk run covers and moves the rest", function()
        -- Land one card at the base and one later, and pass a run of the base only
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local covered = release_card(root, home, "Covered", { "It works" })
        tick(root, home, covered)
        push_commit(root, "later")
        local waiting = release_card(root, home, "Waiting", { "It works" })
        tick(root, home, waiting)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = base, status = "passed" } } },
        })

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect the ship to succeed, to move the covered card and to name the pipeline
        eq(code, 0, out)
        eq((state(home, covered)), support.COLUMN_NAME.DONE)
        eq((state(home, waiting)), support.COLUMN_NAME.RELEASE)
        ok(out:find("shipped 1 card", 1, true), out)
        ok(out:find("These cards stay in Release:", 1, true), out)
        ok(out:find("No green run of the trunk pipeline trunk holds its landed", 1, true), out)
    end)

    test("ship keeps a gate column card and names ci when ci cannot be read", function()
        -- Make the stub ci fail
        local root, home, id, ci = gated_card(function(base: string)
            return { { run = "r1", commit = base, status = "passed" } }
        end)
        assert(fs.write(`{ci.CI_DIR}/down`, ""))

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect the ship to go on, keep the card and name ci
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        ok(out:find("The ci runs could not be read, so its trunk runs are unknown.", 1, true), out)
    end)

    ---Count the stub ci calls whose arguments hold a text.
    ---@param ci the variables `trigger_ci` returned
    ---@param needle the text the call's arguments must hold
    ---@return count the calls so far
    local function ci_calls(ci, needle)
        local count = 0
        for line in (fs.read(`{ci.CI_DIR}/calls`) or ""):gmatch("[^\n]+") do
            if line:find(needle, 1, true) then
                count += 1
            end
        end
        return count
    end

    test("ship reads the trunk runs once for the gate and moves two covered gate cards", function()
        -- Land two ticked cards at the base and pass a run of it
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local first = release_card(root, home, "First", { "It works" })
        tick(root, home, first)
        local second = release_card(root, home, "Second", { "It works" })
        tick(root, home, second)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = base, status = "passed" } } },
        })

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect both cards to move, with one pipeline listing and one run read each for the
        -- trigger check and the gate
        eq(code, 0, out)
        eq((state(home, first)), support.COLUMN_NAME.DONE)
        eq((state(home, second)), support.COLUMN_NAME.DONE)
        eq(ci_calls(ci, " run --list"), 2)
        eq(ci_calls(ci, " ps -a "), 2)
    end)

    test("ship tries the gate read once when ci is down and keeps two gate cards", function()
        -- Land two ticked cards at the base and make the stub ci fail
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local first = release_card(root, home, "First", { "It works" })
        tick(root, home, first)
        local second = release_card(root, home, "Second", { "It works" })
        tick(root, home, second)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = base, status = "passed" } } },
        })
        assert(fs.write(`{ci.CI_DIR}/down`, ""))

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect both cards to stay with the ci reason, and one failed listing each for the
        -- trigger check and the gate
        eq(code, 0, out)
        eq((state(home, first)), support.COLUMN_NAME.RELEASE)
        eq((state(home, second)), support.COLUMN_NAME.RELEASE)
        eq(select(2, out:gsub("The ci runs could not be read", "")), 2)
        eq(ci_calls(ci, " run --list"), 2)
        eq(ci_calls(ci, " ps -a "), 0)
    end)

    test("ship judges each gate card by its own commit against one read", function()
        -- Land one card at the base and one later, and pass a run of the base only
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        support.flag_gate(support.board_file(home, BOARD), support.COLUMN_NAME.RELEASE)
        local base = trunk_commit(root)
        local covered = release_card(root, home, "Covered", { "It works" })
        tick(root, home, covered)
        push_commit(root, "later")
        local waiting = release_card(root, home, "Waiting", { "It works" })
        tick(root, home, waiting)
        local ci = trigger_ci(root, {
            { name = "trunk", runs = { { run = "r1", commit = base, status = "passed" } } },
        })

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" }, ci)

        -- Expect the covered card to move, the other to stay, and one read for the trigger check
        -- and one for the gate
        eq(code, 0, out)
        eq((state(home, covered)), support.COLUMN_NAME.DONE)
        eq((state(home, waiting)), support.COLUMN_NAME.RELEASE)
        eq(ci_calls(ci, " run --list"), 2)
        eq(ci_calls(ci, " ps -a "), 2)
    end)

    test("a lone move to Done reads the trunk runs itself", function()
        -- Land a ticked gate card at the base and pass a run of it
        local root, home, id, ci = gated_card(function(base: string)
            return { { run = "r1", commit = base, status = "passed" } }
        end)

        -- Move the card
        local out, code = dev(root, home, { "board", "move", id, "done" }, ci)

        -- Expect the card to move after one pipeline listing and one run read
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
        eq(ci_calls(ci, " run --list"), 1)
        eq(ci_calls(ci, " ps -a "), 1)
    end)

    local function push_file(root, path, text)
        local dir = fs.dirname(root .. "/" .. path)
        assert(fs.mkdir(dir, { parents = true }), "mkdir failed")
        assert(fs.write(root .. "/" .. path, text or "changed\n"), "write failed")
        jj(root, "commit", "-m", "touch " .. path)
        jj(root, "bookmark", "set", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
        return trunk_commit(root)
    end

    local SYNC_TEMPLATES = table.concat({
        "",
        "[update]",
        'templates = [ "dotfiles/claude/.claude/skills/style/lint",'
            .. ' "dotfiles/claude/.claude/skills/style/lintset.lua", "init/README.md"]',
        "",
    }, "\n")

    local function ship_template_run(path, sync)
        -- Start a project whose config may list sync templates
        local root, home = project(PASSING_RELEASE .. (sync == nil and SYNC_TEMPLATES or sync))
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card that touched the path
        local id = release_card(root, home, "First", { "It works" }, push_file(root, path))
        tick(root, home, id)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        return out
    end

    test("ship names a changed lint template", function()
        local path = "dotfiles/claude/.claude/skills/style/lint/lua/stylua.toml"
        local out = ship_template_run(path)
        ok(out:find("The dev sync templates changed.", 1, true), out)
        ok(out:find(path, 1, true), out)
        ok(out:find("Synced repos run dev sync", 1, true), out)
        local lib = "dotfiles/claude/.claude/skills/style/lintset.lua"
        ok(ship_template_run(lib):find(lib, 1, true))
    end)

    test("ship names a changed readme guide template", function()
        local path = "init/README.md"
        local out = ship_template_run(path)
        ok(out:find("The dev sync templates changed.", 1, true), out)
        ok(out:find(path, 1, true), out)
    end)

    test("ship lists the templates update.templates names", function()
        local sync = table.concat({
            "",
            "[update]",
            'templates = ["docs/other.md"]',
            "",
        }, "\n")
        local out = ship_template_run("docs/other.md", sync)
        ok(out:find("The dev sync templates changed.", 1, true), out)
        ok(out:find("  docs/other.md", 1, true), out)
    end)

    test("ship says nothing about templates without update.templates", function()
        local out = ship_template_run("docs/other.md", "")
        ok(not out:find("The dev sync templates changed.", 1, true), out)
        local lint = "dotfiles/claude/.claude/skills/style/lint/lua/stylua.toml"
        ok(not ship_template_run(lint, ""):find("sync templates changed", 1, true))
    end)

    test("ship ignores templates listed under the old sync table", function()
        local old = table.concat({
            "",
            "[sync]",
            'templates = ["docs/other.md"]',
            "",
        }, "\n")
        local out = ship_template_run("docs/other.md", old)
        ok(not out:find("The dev sync templates changed.", 1, true), out)
    end)

    test("ship prints no template line when none changed", function()
        local out = ship_template_run("docs/other.md")
        ok(not out:find("The dev sync templates changed.", 1, true), out)
    end)

    test("ship runs the release command with DEV_CI_PRIORITY set to 1", function()
        -- Write a release check that records the priority variable
        local dir = support.tempdir()
        local mark = dir .. "/priority"
        local script = dir .. "/prio.sh"
        local body = table.concat({
            "#!/bin/sh",
            'printf %s "$DEV_CI_PRIORITY" >"' .. mark .. '"',
            "",
        }, "\n")
        assert(fs.write(script, body))
        must(os.run({ "chmod", "755", script }))

        -- Start a project whose release row runs that check
        local config = table.concat({
            "",
            "[board.release]",
            'checks = ["' .. script .. '"]',
            "",
        }, "\n")
        local root, home = project(config)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship the board and read what the check saw
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        eq(fs.read(mark), "1")
    end)

    local function follow_script(root)
        local script = root .. "/.dev/commands/vcs/follow.sh"
        assert(fs.mkdir(fs.dirname(script), { parents = true }))
        local body = table.concat({
            "#!/bin/sh",
            'echo "followed $PWD"',
            "",
        }, "\n")
        assert(fs.write(script, body), "write failed")
        must(os.run({ "chmod", "755", script }))
    end

    local function trunk_workspace(root)
        local dir = assert(fs.realpath(support.tempdir())) .. "/ship"
        jj(root, "workspace", "add", "-r", "master@origin", dir)
        return dir
    end

    test("ship runs the project follow script after a passing ship", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release and give the project a follow command
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        follow_script(root)

        -- Ship from a workspace on trunk
        local out, code = dev(trunk_workspace(root), home, { "board", "ship" })
        eq(code, 0, out)
        ok(out:find("followed " .. root, 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship moves a clean main checkout onto trunk", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Push a newer trunk commit from another clone
        local remote = jj(root, "git", "remote", "list"):match("^origin (%S+)")
        local parent = assert(fs.realpath(support.tempdir()))
        local other = parent .. "/other"
        must(os.run({ "git", "clone", "-q", remote, other }, { stdout = "null" }))
        assert(fs.write(other .. "/later.txt", "later\n"), "write failed")
        local function git(...)
            local argv = { "git", "-C", other, "-c", "user.name=t", "-c", "user.email=t@t", ... }
            must(os.run(argv, { stdout = "null", stderr = "null" }))
        end
        git("add", "later.txt")
        git("commit", "-q", "-m", "later")
        git("push", "-q", "origin", "master")
        local trunk = os.capture({ "git", "-C", other, "rev-parse", "HEAD" }):gsub("\n$", "")

        -- Fetch it and ship from a workspace on the new trunk
        jj(root, "git", "fetch")
        local out, code = dev(trunk_workspace(root), home, { "board", "ship" })
        eq(code, 0, out)
        ok(out:find(root .. " is on trunk " .. trunk:sub(1, 12), 1, true), out)
        eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), trunk)
    end)

    test("ship with no rev stays on the tested commit when trunk moves", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local tested = trunk_commit(root)

        -- Stage a newer commit in another clone
        local remote = jj(root, "git", "remote", "list"):match("^origin (%S+)")
        local parent = assert(fs.realpath(support.tempdir()))
        local other = parent .. "/other"
        must(os.run({ "git", "clone", "-q", remote, other }, { stdout = "null" }))
        assert(fs.write(other .. "/later.txt", "later\n"), "write failed")
        local function git(...)
            local argv = { "git", "-C", other, "-c", "user.name=t", "-c", "user.email=t@t", ... }
            must(os.run(argv, { stdout = "null", stderr = "null" }))
        end
        git("add", "later.txt")
        git("commit", "-q", "-m", "later")

        -- Ship with a command that pushes the commit while the rows run
        local push = "git -C " .. os.quote(other) .. " push -q origin master"
        local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", push })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)

        -- Check the checkout stayed on the tested commit
        ok(out:find(root .. " is on " .. tested:sub(1, 12), 1, true), out)
        eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), tested)
        eq(fs.exists(root .. "/later.txt"), false)

        -- Expect status to take the checkout as on the last ship, though trunk is a commit ahead
        local shipped
        support.with_env("XDG_STATE_HOME", `{home}/state`, function()
            shipped = trunk.shipped_path(BOARD)
        end)
        eq(fs.read(shipped), tested .. "\n")
        local quiet = dev(root, home, { "board", "status" })
        eq(quiet:find("behind trunk", 1, true), nil, quiet)

        -- Expect the line once the record is gone
        assert(fs.remove(shipped))
        local behind = dev(root, home, { "board", "status" })
        ok(behind:find("main checkout: 1 commit behind trunk, run dev vcs follow", 1, true), behind)
    end)

    test("trunk files reads every file under a folder of a jj trunk", function()
        -- Commit two files, one nested, to a trunk that the checkout also holds
        local root = project(nil, { [".ci/a"] = "a\n", [".ci/sub/b"] = "b\n" })

        -- Expect both files with their text, read from outside the folder
        local files, why = land.trunk_files(root, ".ci")
        eq(why, nil)
        eq(files, { [".ci/a"] = "a\n", [".ci/sub/b"] = "b\n" })
    end)

    test("ship skips follow when a release row fails", function()
        -- Start a project whose release row fails
        local root, home = project(FAILING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release and give the project a follow command
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        follow_script(root)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 1, out)
        eq(out:find("followed", 1, true), nil, out)
    end)

    test("ship with a failing row moves no card and names the row", function()
        -- Start a project whose second release row fails
        local config = table.concat({
            "",
            "[board.release]",
            'checks = ["true", "false"]',
            "",
        }, "\n")
        local root, home = project(config)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 1, out)
        ok(out:find("No card moved", 1, true), out)
        ok(out:find("false", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        eq(#done_notes(select(2, state(home, id))), 0)
    end)

    local SHIP_ROOTS = table.concat({
        "",
        "[board.ship]",
        'source_roots = ["luau/"]',
        "",
    }, "\n")

    local function red_ship(failing, landed, extra)
        -- Start a project that names its source roots
        local root, home = project(extra or SHIP_ROOTS)
        must(dev(root, home, { "board", "init" }))

        -- Land each change, as a ticked card when it has a name
        local pushed = {}
        for _, card in ipairs(landed) do
            if card.name then
                local id = release_card(
                    root,
                    home,
                    card.name,
                    { "It works" },
                    push_file(root, card.path, card.text)
                )
                tick(root, home, id)
                pushed[#pushed + 1] = id
            else
                push_file(root, card.path, card.text)
            end
        end

        -- Ship with a command that fails and check no card moved
        local echo = "echo " .. (failing and "FAIL " .. failing or "no failure line") .. "; exit 1"
        local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
        eq(code, 1, out)
        ok(out:find("No card moved", 1, true), out)
        for _, id in ipairs(pushed) do
            eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        end
        return out
    end

    test("ship names the landed card that touched a failing test", function()
        local out = red_ship("tests/lua/x_test.lua", {
            { name = "Touched", path = "tests/lua/x_test.lua" },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("Suspects among the landed cards:", 1, true), out)
        ok(out:find("tests/lua/x_test.lua:\n", 1, true), out)
        ok(out:find("Touched", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship says no landed card touched a failing test", function()
        local out = red_ship("tests/lua/y_test.lua", {
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("tests/lua/y_test.lua: no landed card in this batch touched it", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship names the card that touched code a failing test loads", function()
        local module = "luau/dev/zmod.luau"
        local out = red_ship("tests/lua/z_test.luau", {
            { path = "tests/lua/z_test.luau", text = 'require("@dev/zmod")\n' },
            { name = "Loaded", path = module },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("tests/lua/z_test.luau:\n", 1, true), out)
        ok(out:find("Loaded", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship names the card that touched code a failing test loads through a chain", function()
        local luau = "luau/dev/"
        local out = red_ship("tests/lua/c_test.luau", {
            { path = "tests/lua/c_test.luau", text = 'require("@dev/mid")\n' },
            { path = luau .. "mid.luau", text = 'require("@dev/leaf")\n' },
            { name = "Leafy", path = luau .. "leaf/init.luau" },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("tests/lua/c_test.luau:\n", 1, true), out)
        ok(out:find("Leafy", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship names the card that touched code a module loads by a relative path", function()
        local luau = "luau/dev/"
        local out = red_ship("tests/lua/e_test.luau", {
            { path = "tests/lua/e_test.luau", text = 'require("@dev/mid")\n' },
            { path = luau .. "mid.luau", text = 'require("./leaf")\n' },
            { name = "Leafy", path = luau .. "leaf/init.luau" },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("tests/lua/e_test.luau:\n", 1, true), out)
        ok(out:find("Leafy", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship follows the dotted requires of a Lua project", function()
        local out = red_ship("tests/lua/d_test.lua", {
            { path = "tests/lua/d_test.lua", text = 'require("dev.mid")\n' },
            { path = "lua/dev/mid.lua", text = 'require("dev.leaf")\n' },
            { name = "Leafy", path = "lua/dev/leaf/init.lua" },
            { name = "Bystander", path = "docs/other.md" },
        }, table.concat({ "", "[board.ship]", 'source_roots = ["lua/"]', "" }, "\n"))
        ok(out:find("tests/lua/d_test.lua:\n", 1, true), out)
        ok(out:find("Leafy", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship names the card that touched a file the failing test names", function()
        local out = red_ship("tests/lua/q_test.lua", {
            {
                path = "tests/lua/q_test.lua",
                text = table.concat(
                    { 'local a = "agents/q.md"', 'local b = "agents/missing.md"', "" },
                    "\n"
                ),
            },
            { name = "Quoted", path = "agents/q.md" },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("tests/lua/q_test.lua:\n", 1, true), out)
        ok(out:find("Quoted", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
        eq(out:find("missing", 1, true), nil)
    end)

    test("ship still follows requires of a lua file the failing test quotes", function()
        local luau = "luau/dev/"
        local out = red_ship("tests/lua/r_test.luau", {
            {
                path = "tests/lua/r_test.luau",
                text = table.concat(
                    { 'local a = "' .. luau .. 'mid.luau"', 'require("@dev/mid")', "" },
                    "\n"
                ),
            },
            { path = luau .. "mid.luau", text = 'require("@dev/leaf")\n' },
            { name = "Leafy", path = luau .. "leaf.luau" },
            { name = "Bystander", path = "docs/other.md" },
        })
        ok(out:find("Leafy", 1, true), out)
        eq(out:find("Bystander", 1, true), nil)
    end)

    test("ship suspects follow no require without source_roots", function()
        local luau = "luau/dev/"
        local out = red_ship("tests/lua/n_test.luau", {
            { path = "tests/lua/n_test.luau", text = 'require("@dev/zmod")\n' },
            { name = "Loaded", path = luau .. "zmod.luau" },
            { name = "Bystander", path = "docs/other.md" },
        }, "")
        ok(out:find("tests/lua/n_test.luau: no landed card in this batch", 1, true), out)
        eq(out:find("Loaded", 1, true), nil)
    end)

    test("ship says a row with no fail line names no suspect", function()
        local out = red_ship(nil, { { name = "Bystander", path = "docs/other.md" } })
        ok(out:find("printed no FAIL line, so no suspect is named", 1, true), out)
    end)

    test("ship prints no suspect line when a dev release row fails", function()
        -- Ship a dev release row, with a bare and a valued global flag before the command
        local root, home = project(SHIP_ROOTS)
        must(dev(root, home, { "board", "init" }))
        local id =
            release_card(root, home, "Pushed", { "It works" }, push_file(root, "a.txt", "a\n"))
        tick(root, home, id)
        local row = { "board", "ship", "--", "dev", "-v", "-C", root, "release", "nope" }
        local out, code = dev(root, home, row)
        eq(code, 1, out)

        -- Check the output holds the failure and names no suspect
        ok(out:find("No card moved", 1, true), out)
        eq(out:find("suspect", 1, true), nil, out)
        eq(out:find("FAIL line", 1, true), nil, out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship keeps the no FAIL line message when a dev row that is no release fails", function()
        -- Ship a dev row that is not a release row and fails
        local root, home = project(SHIP_ROOTS)
        must(dev(root, home, { "board", "init" }))
        local id =
            release_card(root, home, "Pushed", { "It works" }, push_file(root, "a.txt", "a\n"))
        tick(root, home, id)
        local out, code = dev(root, home, { "board", "ship", "--", "dev", "nope" })
        eq(code, 1, out)

        -- Check the suspect line stays
        ok(out:find("printed no FAIL line, so no suspect is named", 1, true), out)
    end)

    local RED_FILE = "tests/lua/x_test.lua"
    local REVERT_NOW = table.concat({
        "",
        "[board.release]",
        "revert_after = 0",
        "",
    }, "\n")

    local function red_card(extra)
        -- Start a project with the given release config
        local root, home = project(extra)
        must(dev(root, home, { "board", "init" }))

        -- Land a change to the red file as a Release card
        local landed = push_file(root, RED_FILE)
        local id = release_card(root, home, "Touched", READY_OUTCOMES, landed)

        -- Give the card its checks and tick every outcome
        must(dev(root, home, { "board", "checks", id, READY_CHECKS }))
        for n = 1, #READY_OUTCOMES do
            must(
                dev(
                    root,
                    home,
                    { "board", "outcome", id, "--tick", tostring(n), "--as", "verifier" }
                )
            )
        end
        return root, home, id
    end

    local function red_ship_again(root, home, case)
        local echo = "echo FAIL " .. RED_FILE .. "; exit 1"
        if case then
            echo = string.format(
                "echo '> %s'; echo 'not ok - %s'; echo 'FAIL %s'; exit 1",
                RED_FILE,
                case,
                RED_FILE
            )
        end
        return dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    end

    local function red_bodies(home, id)
        local bodies = {}
        for _, comment in ipairs(select(2, state(home, id))) do
            if comment.body:find("^Ship went red") then
                bodies[#bodies + 1] = comment.body
            end
        end
        return bodies
    end

    test("ship notes each suspect once when red", function()
        local root, home, id = red_card()
        local out, code = red_ship_again(root, home)
        eq(code, 1, out)
        ok(out:find("First red, so the card is noted.", 1, true), out)
        eq(red_notes(home, id), 1)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship keeps a suspect red within revert after", function()
        local root, home, id = red_card()
        red_ship_again(root, home)
        local out, code = red_ship_again(root, home)
        eq(code, 1, out)
        ok(out:find("Reverted after 3600", 1, true), out)
        eq(red_notes(home, id), 1)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship reverts a suspect red past revert after", function()
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)
        local out, code = red_ship_again(root, home)
        eq(code, 1, out)
        ok(out:find("until it lands", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        ok(jj(root, "log", "-r", "@-", "--no-graph", "-T", "description"):find("Revert"))
    end)

    test("ship keeps a reverted card in release until its revert lands", function()
        -- Revert a suspect that is red twice
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)
        red_ship_again(root, home)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        ok(dev(root, home, { "board", "show", id }):find("[x]", 1, true), "outcomes ticked")

        -- Ship again before the revert lands on trunk
        jj(root, "new", "master@origin")
        local out, code = dev(root, home, { "board", "ship", "--", "true" })
        eq(code, 0, out)

        -- Check the card kept its place and its ticks
        ok(out:find("has not landed", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        ok(dev(root, home, { "board", "show", id }):find("[x]", 1, true), "outcomes ticked")
    end)

    test("ship names no suspect for a card with a pending revert", function()
        -- Revert a suspect that is red twice
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)
        red_ship_again(root, home)

        -- Ship red again before the revert lands on trunk
        jj(root, "new", "master@origin")
        local out, code = red_ship_again(root, home)
        eq(code, 1, out)
        eq(out:find("until it lands", 1, true), nil)

        -- Check the card got one revert note and kept its place
        local reverts = 0
        for _, comment in ipairs(select(2, state(home, id))) do
            if comment.body:find("^Reverted landed commit") then
                reverts = reverts + 1
            end
        end
        eq(reverts, 1)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship requeues a card whose revert landed", function()
        -- Revert a suspect that is red twice
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)
        red_ship_again(root, home)

        -- Land the revert on trunk
        jj(root, "bookmark", "set", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Ship and check the card returned to Ready with its ticks cleared
        local out, code = dev(root, home, { "board", "ship", "--", "true" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.READY)
        eq(dev(root, home, { "board", "show", id }):find("[x]", 1, true), nil)
        eq(#done_notes(select(2, state(home, id))), 0)
    end)

    test("ship leaves a suspect red on a different case", function()
        -- Ship red on one case, then on another
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home, "first case")
        local out, code = red_ship_again(root, home, "other case")

        -- Check the card is noted again and not reverted
        eq(code, 1, out)
        ok(out:find("First red, so the card is noted.", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)

        -- Check each note names its own case
        local bodies = red_bodies(home, id)
        eq(#bodies, 2)
        ok(bodies[1]:find(" on first case with this card", 1, true), bodies[1])
        ok(bodies[2]:find(" on other case with this card", 1, true), bodies[2])
    end)

    test("ship reverts a suspect red twice on the same case", function()
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home, "same case")
        local out, code = red_ship_again(root, home, "same case")
        eq(code, 1, out)
        ok(out:find("until it lands", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship reverts a suspect red twice on a case name with a semicolon", function()
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home, "odd; case")
        local out, code = red_ship_again(root, home, "odd; case")
        eq(code, 1, out)
        ok(out:find("until it lands", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("red text round-trips a case name with a semicolon and a space", function()
        local cases = { "a; b", "plain", "", "back\\slash", "end\\", " x", "x ", "", ";; \\; x" }
        local text = revert.red_text("abc1234", 100, cases)
        eq(revert.red_cases(text), cases)
    end)

    test("red cases reads a note written with plain case names", function()
        local text = "Ship went red at commit abc1234 on first case; other case with this card "
            .. "a suspect (epoch 100)."
        eq(revert.red_cases(text), { "first case", "other case" })
    end)

    test("ship keys a red by its file when no case is printed", function()
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)
        local bodies = red_bodies(home, id)
        ok(bodies[1]:find(" on " .. RED_FILE .. " with this card", 1, true), bodies[1])
        local out = red_ship_again(root, home)
        ok(out:find("until it lands", 1, true), out)
    end)

    test("ship starts a suspect over when it lands again", function()
        -- Ship red once for a landed card
        local root, home, id = red_card(REVERT_NOW)
        red_ship_again(root, home)

        -- Land the card again with a newer commit
        land_note(root, home, id, push_file(root, RED_FILE, "again\n"))

        -- Ship red and check the card is noted as a first red
        local out, code = red_ship_again(root, home)
        eq(code, 1, out)
        ok(out:find("First red, so the card is noted.", 1, true), out)
        eq(red_notes(home, id), 2)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship leaves a suspect whose revert conflicts", function()
        -- Change the red file again after the card landed
        local root, home, id = red_card(REVERT_NOW)
        push_file(root, RED_FILE, "later\n")

        -- Ship red twice
        red_ship_again(root, home)
        local out, code = red_ship_again(root, home)

        -- Check the conflict is reported and nothing was reverted
        eq(code, 1, out)
        ok(out:find("conflicts with later changes", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "description"):find("Revert"), nil)
    end)

    test("ship with a command runs it once in place of the rows", function()
        -- Start a project whose release row would fail
        local root, home = project(FAILING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship with a command that logs each run
        local log = support.tempdir() .. "/ran"
        local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", "echo x >>" .. log })
        eq(code, 0, out)
        eq(fs.read(log), "x\n")
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship with neither a command nor rows refuses", function()
        -- Start a project with no release rows
        local root, home = project()
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 2, out)
        ok(out:find("[board.release]", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship with a bare -- refuses and does not run the rows", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship with a dash and no command
        local out, code = dev(root, home, { "board", "ship", "--" })
        eq(code, 2, out)
        ok(out:find("Needs a command after --.", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship writes no note for a refused move", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release that waits on the owner
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        label_owner_hold(home, id)

        -- Ship twice and check each run refuses without a note
        for _ = 1, 2 do
            local out, code = dev(root, home, { "board", "ship" })
            eq(code, 1, out)
            ok(out:find("waits on the owner", 1, true), out)
            ok(out:find("These cards stay in Release:", 1, true), out)
            eq((state(home, id)), support.COLUMN_NAME.RELEASE)
            eq(#done_notes(select(2, state(home, id))), 0)
        end
    end)

    test("a ship rerun after a refused move writes one note", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release that waits on the owner
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        label_owner_hold(home, id)

        -- Ship once and see the move refused
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 1, out)

        -- Release the hold, ship again and check the card moved with one note
        must(dev(root, home, { "board", "label", id, "--remove", "needs:human" }))
        out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
        eq(#done_notes(select(2, state(home, id))), 1)
    end)

    test("ship leaves a card landed after the rev in release", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land one card at the pinned commit and one after it
        local early = release_card(root, home, "Early", { "It works" })
        local pinned = trunk_commit(root)
        local late = release_card(root, home, "Late", { "It works" }, push_commit(root, "later"))
        tick(root, home, early)
        tick(root, home, late)

        -- Ship at the pinned commit
        jj(root, "new", pinned)
        local out, code = dev(root, home, { "board", "ship", "--rev", pinned })
        eq(code, 0, out)

        -- Check the early card moved with a note naming the pinned commit
        eq((state(home, early)), support.COLUMN_NAME.DONE)
        local notes = done_notes(select(2, state(home, early)))
        eq(#notes, 1)
        ok(notes[1]:find(pinned:sub(1, 12), 1, true), notes[1])

        -- Check the late card stayed and the checkout sits on the pinned commit
        eq((state(home, late)), support.COLUMN_NAME.RELEASE)
        ok(out:find("These cards stay in Release:", 1, true), out)
        ok(out:find(late:sub(1, 4), 1, true), out)
        ok(out:find("is not in", 1, true), out)
        eq(#done_notes(select(2, state(home, late))), 0)
        ok(out:find(root .. " is on " .. pinned:sub(1, 12), 1, true), out)
        eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), pinned)
    end)

    test("ship reads a pomb land note and moves the card", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a card whose only note is a pomb land note
        local id = release_card(root, home, "Pomb", { "It works" }, false)
        must(
            dev(
                root,
                home,
                { "board", "note", id, "landed " .. trunk_commit(root) .. " on origin/main" }
            )
        )
        tick(root, home, id)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship reads the newest land note", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a card at a newer commit and note an older landing last
        local pinned = trunk_commit(root)
        local id = release_card(root, home, "Twice", { "It works" }, push_commit(root, "later"))
        land_note(root, home, id, pinned)
        tick(root, home, id)

        -- Ship at the older commit
        jj(root, "new", pinned)
        local out, code = dev(root, home, { "board", "ship", "--rev", pinned })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship runs the rows in a workspace at the rev and removes it", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Dirty the checkout
        assert(fs.write(root .. "/extra.txt", "extra\n"), "write failed")

        -- Ship with a command that records where it ran
        local log = support.tempdir() .. "/ran"
        local record = `pwd >{log}; ls >>{log}; echo "$DEV_SHIP_REV" >>{log}`
        local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", record })
        eq(code, 0, out)
        local ran = assert(fs.read(log), "read failed")
        local where = ran:match("^[^\n]+")
        ok(where ~= root and where:find("/ship-", 1, true), ran)
        ok(ran:find("seed.txt", 1, true), ran)
        ok(not ran:find("extra.txt", 1, true), ran)
        ok(ran:find(trunk_commit(root), 1, true), ran)
        ok(not fs.exists(where), "the workspace stayed")
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship removes its workspace and reports the error when a row raises", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local backend = localboard.new({
            name = BOARD,
            path = support.board_file(home, BOARD),
            private = true,
        })
        backend.root = root
        backend.stages = board.stages(nil, {})

        -- Make the row raise and ship into a scratch workspace root
        local ran_in
        local run = check.run
        check.run = function(opts: check.RunOpts)
            ran_in = opts.root
            assert(fs.exists(ran_in), "the workspace was missing during the row")
            error("the row blew up", 0)
        end
        os.setenv("DEV_WS_ROOT", support.tempdir())
        local passed, err = pcall(cmd_board.run, "ship", { "--", "true" }, backend)
        os.setenv("DEV_WS_ROOT", nil)
        check.run = run

        -- Expect the error to reach the caller and the workspace the row ran in to be gone
        ok(not passed, "the error was swallowed")
        ok(tostring(err):find("the row blew up", 1, true), tostring(err))
        ok(ran_in and ran_in:find("/" .. ship.WORKSPACE_PREFIX, 1, true), tostring(ran_in))
        ok(not fs.exists(ran_in), "the workspace stayed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship makes a second rows workspace in the same second", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local backend = localboard.new({
            name = BOARD,
            path = support.board_file(home, BOARD),
            private = true,
        })
        backend.root = root
        backend.stages = board.stages(nil, {})

        -- Pin the clock and ship again from inside the first ship's row
        local spots: { string } = {}
        local inner: any
        local run = check.run
        local time = builtin_os.time
        check.run = function(opts: check.RunOpts)
            spots[#spots + 1] = opts.root
            assert(fs.exists(opts.root), "the workspace was missing during the row")
            if #spots == 1 then
                local _, code = pcall(cmd_board.run, "ship", { "--", "true" }, backend)
                inner = code
            end
            error("the row stopped", 0)
        end
        builtin_os.time = function(): number
            return 1000
        end
        os.setenv("DEV_WS_ROOT", support.tempdir())
        pcall(cmd_board.run, "ship", { "--", "true" }, backend)
        os.setenv("DEV_WS_ROOT", nil)
        builtin_os.time = time
        check.run = run

        -- Expect both ships to reach their rows in different workspaces with the ship prefix
        eq(#spots, 2, tostring(inner))
        ok(spots[1] ~= spots[2], spots[1])
        for _, spot in ipairs(spots) do
            ok(spot:find("/" .. ship.WORKSPACE_PREFIX, 1, true), spot)
            ok(not fs.exists(spot), "the workspace stayed")
        end
    end)

    test("ship removes its workspace when a row is interrupted with SIGINT", function()
        -- Start a project with a ticked card in Release
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship with a row that records its workspace and interrupts dev
        local log = support.tempdir() .. "/ran"
        local record = `pwd >{log}; kill -INT $PPID; sleep 30`
        local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", record })

        -- Expect the interrupt exit and no workspace left behind
        eq(code, 130, out)
        local where = assert(fs.read(log), "read failed"):match("^[^\n]+")
        ok(where:find("/" .. ship.WORKSPACE_PREFIX, 1, true), where)
        ok(not fs.exists(where), "the workspace stayed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    local function released_project()
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        tick(root, home, release_card(root, home, "First", { "It works" }))
        return root, home
    end

    test("ship removes its workspace when an interrupt hits the removal before the move", function()
        -- Start a project with a ticked card in Release
        local root, home = released_project()

        -- Interrupt the first removal before it does anything
        local passed, err, lines, seen = ship_removing(
            root,
            home,
            function(real: any, seen: any, at: string, name: string, opts: any)
                if seen.calls == 1 then
                    error("interrupted!", 0)
                end
                return real(at, name, opts)
            end
        )

        -- Expect the interrupt to end the ship and the retry to leave no folder and no workspace
        ok(not passed, "the interrupt was swallowed")
        ok(tostring(err):find("interrupted!", 1, true), tostring(err))
        eq(seen.calls, 2)
        ok(not fs.exists(seen.path), "the workspace folder stayed")
        ok(not jj(root, "workspace", "list"):find(seen.name .. ":", 1, true), "jj still lists it")
        eq(#left_lines(lines), 0)
    end)

    test("ship forgets its workspace when an interrupt hits the removal after the move", function()
        -- Start a project with a ticked card in Release
        local root, home = released_project()

        -- Move the folder away as the removal does, then interrupt before jj forgets it
        local passed, err, lines, seen = ship_removing(
            root,
            home,
            function(real: any, seen: any, at: string, name: string, opts: any)
                if seen.calls == 1 then
                    assert(fs.move(seen.path, seen.path .. ".moved"), "move failed")
                    error("interrupted!", 0)
                end
                seen.missing = opts and opts.missing
                return real(at, name, opts)
            end
        )

        -- Expect the retry to name the folder as missing and jj to forget the workspace
        ok(not passed, "the interrupt was swallowed")
        ok(tostring(err):find("interrupted!", 1, true), tostring(err))
        eq(seen.calls, 2)
        eq(seen.missing, seen.path)
        ok(not jj(root, "workspace", "list"):find(seen.name .. ":", 1, true), "jj still lists it")
        eq(#left_lines(lines), 0)
    end)

    test(
        "ship removes nothing twice when an interrupt hits the removal after the forget",
        function()
            -- Start a project with a ticked card in Release
            local root, home = released_project()

            -- Finish the removal, then interrupt before it returns
            local passed, err, lines, seen = ship_removing(
                root,
                home,
                function(real: any, _seen: any, at: string, name: string, opts: any)
                    real(at, name, opts)
                    error("interrupted!", 0)
                end
            )

            -- Expect one removal call, the interrupt and a quiet standard error
            ok(not passed, "the interrupt was swallowed")
            ok(tostring(err):find("interrupted!", 1, true), tostring(err))
            eq(seen.calls, 1)
            ok(not fs.exists(seen.path), "the workspace folder stayed")
            eq(#left_lines(lines), 0)
        end
    )

    test("ship names the workspace on standard error when the second removal raises", function()
        -- Start a project with a ticked card in Release
        local root, home = released_project()

        -- Interrupt the first removal and the second one too
        local passed, err, lines, seen = ship_removing(
            root,
            home,
            function(_real: any, _seen: any, _at: string, _name: string, _opts: any)
                error("interrupted!", 0)
            end
        )

        -- Expect the interrupt to reach the caller and the line to name the workspace and folder
        ok(not passed, "the interrupt was swallowed")
        ok(tostring(err):find("interrupted!", 1, true), tostring(err))
        eq(seen.calls, 2)
        eq(#left_lines(lines), 1)
        local expected = `The workspace {seen.name} was left at {seen.path}: `
        ok(lines[#lines]:sub(1, #expected) == expected, lines[#lines])
        ok(lines[#lines]:find("interrupted!", 1, true), lines[#lines])
    end)

    test("ship names the workspace on standard error when the second removal is refused", function()
        -- Start a project with a ticked card in Release
        local root, home = released_project()

        -- Interrupt the first removal and refuse the second one
        local passed, err, lines, seen = ship_removing(
            root,
            home,
            function(_real: any, seen: any, _at: string, _name: string, _opts: any)
                if seen.calls == 1 then
                    error("interrupted!", 0)
                end
                return {
                    ok = false,
                    reason = ws.Refusal.NOT_WORKSPACE,
                    path = seen.path,
                    purged = {},
                }
            end
        )

        -- Expect the interrupt to reach the caller and the line to name the refusal
        ok(not passed, "the interrupt was swallowed")
        ok(tostring(err):find("interrupted!", 1, true), tostring(err))
        eq(seen.calls, 2)
        eq(#left_lines(lines), 1)
        local why = ws.describe({ reason = ws.Refusal.NOT_WORKSPACE, path = seen.path })
        eq(lines[#lines], `The workspace {seen.name} was left at {seen.path}: {why}.`)
    end)

    test("ship removes its workspace once when the removal is refused", function()
        -- Start a project with a ticked card in Release
        local root, home = released_project()

        -- Refuse the only removal
        local passed, result, lines, seen = ship_removing(
            root,
            home,
            function(_real: any, seen: any)
                return {
                    ok = false,
                    reason = ws.Refusal.NOT_WORKSPACE,
                    path = seen.path,
                    purged = {},
                }
            end
        )

        -- Expect one call and no retry line on standard error
        ok(passed, tostring(result))
        eq(seen.calls, 1)
        eq(#left_lines(lines), 0)
    end)

    test("ship tags the rev when the checkout moves between rows", function()
        -- Write a row that moves the checkout onto a new commit and one that tags the rev
        local dir = support.tempdir()
        local mover = dir .. "/move.sh"
        local tagger = dir .. "/tag.sh"
        local root, home
        local function script(path, lines)
            assert(fs.write(path, table.concat(lines, "\n") .. "\n"), "write failed")
            must(os.run({ "chmod", "755", path }))
        end
        local config = table.concat({
            "",
            "[board.release]",
            'checks = ["' .. mover .. '", "' .. tagger .. '"]',
            "",
        }, "\n")
        root, home = project(config)
        must(dev(root, home, { "board", "init" }))
        script(mover, {
            "#!/bin/sh",
            'echo moved >"' .. root .. '/moved.txt"',
            'jj --no-pager -R "' .. root .. '" commit -m moved',
        })
        script(tagger, {
            "#!/bin/sh",
            'jj --no-pager tag set v9.9.9 -r "$DEV_SHIP_REV"',
        })

        -- Ship a ticked card
        local pinned = trunk_commit(root)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)

        -- Check the checkout moved and the tag still names the rev
        ok(fs.exists(root .. "/moved.txt"), "the checkout did not move")
        local tagged = jj(root, "log", "-r", "v9.9.9", "--no-graph", "-T", "commit_id")
        eq(tagged, pinned)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship runs the rows on an older rev while trunk is newer", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card on a newer trunk and move the working copy back
        local pinned = trunk_commit(root)
        local id = release_card(root, home, "Late", { "It works" }, push_commit(root, "later"))
        tick(root, home, id)
        jj(root, "new", pinned)

        -- Ship the board at its default rev
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship leaves a card with no landed commit in release and says why", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Put a ticked card in Release with no landing note
        local id = release_card(root, home, "Bare", { "It works" }, false)
        tick(root, home, id)

        -- Ship the board
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        ok(out:find("no landed commit", 1, true), out)
    end)

    test("ship names an unticked outcome as the reason", function()
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local id = release_card(root, home, "Open", { "It works" })
        local out, code = dev(root, home, { "board", "ship" })
        eq(code, 0, out)
        ok(out:find("outcome is not ticked", 1, true), out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship takes --rev with a command", function()
        -- Start a project with no release rows
        local root, home = project()
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card at the pinned commit
        local pinned = trunk_commit(root)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship at that commit with a command
        local out, code = dev(root, home, { "board", "ship", "--rev", pinned, "--", "true" })
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship with --rev and a bare -- refuses", function()
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))
        local out, code = dev(root, home, { "board", "ship", "--rev", "master@origin", "--" })
        eq(code, 2, out)
        ok(out:find("Needs a command after --.", 1, true), out)
    end)

    test("ship with an unreadable rev moves no card", function()
        -- Start a project with a passing release row
        local root, home = project(PASSING_RELEASE)
        must(dev(root, home, { "board", "init" }))

        -- Land a ticked card in Release
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)

        -- Ship at a rev that does not exist
        local out, code = dev(root, home, { "board", "ship", "--rev", "nosuchrev" })
        eq(code, 1, out)
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    local TAGGED_RELEASE = table.concat({
        "",
        "[board.release]",
        'checks = ["echo v1.2.3"]',
        'pipeline = "platforms"',
        "",
    }, "\n")
    local ARTIFACTS = table.concat({
        '{"status":"passed","artifacts":[',
        '{"path":"linux.1.linux-rust/dev-v1.2.3-x86_64-unknown-linux-musl","bytes":1},',
        '{"path":"windows.1.windows-rust/dev-v1.2.3-x86_64-pc-windows-msvc","bytes":1},',
        '{"path":"linux.1.linux-rust/notes.txt","bytes":1}]}',
    }, "")

    ---Make a project whose ship names v1.2.3 and releases it through a fake ci and a stub publish.
    ---
    ---The fake ci appends its arguments to `ci` and its `DEV_AGENT` to `agent` under `logs`.
    ---A `fail`, `failcp`, `failtag` or `failpublish` file there makes the run, a pull, the tag push
    ---or the publish fail. The stub publish writes the tag and the folder's names to `publish`.
    ---The stub tag appends a line of the expected tag and `DEV_SHIP_REV` per call to `tag`, and
    ---copies the ci log as it stood to `tagci`.
    ---The fakes read `logs` from `LOGS`.
    ---@param config the `[board.release]` table
    ---@param artifacts the document the fake `ci ps` prints
    ---@return root the project root
    ---@return home the home of the board
    ---@return logs the folder that holds the logs the fakes write
    local function releasing(config, artifacts)
        local logs = support.tempdir()
        local publish = table.concat({
            'local command = require("@dev/command")',
            'local fs = require("@dev/fs")',
            'local os = require("@dev/os")',
            "return command({",
            '    summary = "A stub publish",',
            '    group = "Release",',
            "    remote = false,",
            '    args = { { name = "tag", required = true } },',
            '    flags = { { name = "dir", kind = "string", default = "artifacts" } },',
            "    run = function(opts, args)",
            '        local logs = assert(os.getenv("LOGS"))',
            '        if fs.exists(logs .. "/failpublish") then',
            "            return 1",
            "        end",
            "        local names = fs.list(opts.dir) or {}",
            "        table.sort(names)",
            '        local seen = args.tag .. " " .. table.concat(names, ",")',
            '        assert(fs.write(logs .. "/publish", seen))',
            "        return 0",
            "    end,",
            "})",
            "",
        }, "\n")
        local tagging = table.concat({
            'local command = require("@dev/command")',
            'local fs = require("@dev/fs")',
            'local os = require("@dev/os")',
            "return command({",
            '    summary = "A stub tag",',
            '    group = "Release",',
            "    remote = false,",
            '    args = { { name = "rev" } },',
            "    flags = {",
            '        { name = "next", kind = "boolean" },',
            '        { name = "expect", kind = "string" },',
            "    },",
            "    run = function(opts)",
            '        local logs = assert(os.getenv("LOGS"))',
            '        if fs.exists(logs .. "/failtag") then',
            '            command.die("The remote refused the tag.")',
            "        end",
            '        local calls = fs.read(logs .. "/tag") or ""',
            '        local seen = opts.expect .. " " .. os.getenv("DEV_SHIP_REV") .. "\\n"',
            '        assert(fs.write(logs .. "/tag", calls .. seen))',
            '        assert(fs.write(logs .. "/tagci", fs.read(logs .. "/ci") or ""))',
            "        return 0",
            "    end,",
            "})",
            "",
        }, "\n")
        local root, home = project(config, {
            [".dev/commands/release/publish.luau"] = publish,
            [".dev/commands/release/tag.luau"] = tagging,
        })
        must(dev(root, home, { "board", "init" }))
        assert(fs.write(`{logs}/ps.json`, artifacts))
        local ci = table.concat({
            "#!/bin/sh",
            [[[ "$*" != "--json --version" ] || { echo "{\"protocol\":${CI_PROTOCOL:-132}}"; exit 0; }]],
            'echo "$*" >> "$LOGS/ci"',
            'case "$*" in *"run --list"*) exit 0 ;; esac',
            'dir=""',
            '[ "$1" != -C ] || { dir=$2; shift 2; }',
            'case "$1" in',
            "run)",
            '    echo "$DEV_AGENT" >> "$LOGS/agent"',
            '    echo "$dir" >> "$LOGS/dir"',
            '    ls "$dir" >> "$LOGS/tree"',
            '    echo "run abc123"',
            '    [ ! -f "$LOGS/fail" ] || exit 1',
            "    ;;",
            "ps)",
            '    cat "$LOGS/ps.json"',
            "    ;;",
            "logs)",
            '    cat "$LOGS/testlog" 2>/dev/null',
            "    ;;",
            "cp)",
            '    [ ! -f "$LOGS/failcp" ] || exit 1',
            '    mkdir -p "$3/${2##*/}"',
            '    echo built > "$3/${2##*/}/dev"',
            "    ;;",
            "esac",
            "",
        }, "\n")
        assert(fs.mkdir(`{root}/bin`, { parents = true }), "mkdir failed")
        assert(fs.write(`{root}/bin/ci`, ci), "write failed")
        must(os.run({ "chmod", "755", `{root}/bin/ci` }))
        return root, home, logs
    end

    ---Ship a project made by `releasing`.
    ---@param root the project root
    ---@param home the home of the board
    ---@param logs the folder the fakes log to
    ---@param args the words after `board ship`
    ---@param env more environment variables
    ---@return out what ship printed
    ---@return code its exit code
    local function ship_with(root, home, logs, args, env)
        local words = { "board", "ship" }
        for _, word in ipairs(args or {}) do
            words[#words + 1] = word
        end
        local vars = { LOGS = logs }
        for name, value in pairs(env or {}) do
            vars[name] = value
        end
        return dev(root, home, words, vars)
    end

    test("ship runs the release pipeline at the tag and publishes the tested artifacts", function()
        -- Ship a ticked card whose rows name v1.2.3
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 0, out)

        -- Expect the pipeline started by name at the tag, and only the tagged binaries pulled
        local ran = assert(fs.read(`{logs}/ci`), "read failed")
        local dir = assert(fs.read(`{logs}/dir`), "read failed"):match("^[^\n]+")
        eq(
            ran:match("[^\n]*run platforms[^\n]*"),
            `-C {dir} run platforms --local --follow --priority -- v1.2.3`
        )
        ok(not ran:find("--revision", 1, true), ran)
        local linux = "cp abc123:linux.1.linux-rust/dev-v1.2.3-x86_64-unknown-linux-musl"
        local windows = "cp abc123:windows.1.windows-rust/dev-v1.2.3-x86_64-pc-windows-msvc"
        ok(ran:find(linux, 1, true), ran)
        ok(ran:find(windows, 1, true), ran)
        eq(ran:find("notes.txt", 1, true), nil)

        -- Expect those binaries published, the run named and the card moved with it in its note
        eq(
            assert(fs.read(`{logs}/publish`), "read failed"),
            "v1.2.3 dev-v1.2.3-x86_64-pc-windows-msvc,dev-v1.2.3-x86_64-unknown-linux-musl"
        )
        ok(out:find("Published v1.2.3 from ci run abc123.", 1, true), out)
        local column, comments = state(home, id)
        eq(column, support.COLUMN_NAME.DONE)
        ok(done_notes(comments)[1]:find("Released v1.2.3 from ci run abc123.", 1, true), out)

        -- Expect the run to carry the caller's label
        eq(assert(fs.read(`{logs}/agent`), "read failed"), "dotfiles/shipper\n")
    end)

    test("board check and release pass the tree flag to a protocol 150 client", function()
        -- Ship a ticked card against a protocol 150 client
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs, nil, { CI_PROTOCOL = "150" })
        eq(code, 0, out)

        -- Expect the pipeline started with the tree flag and not the local flag
        local ran = assert(fs.read(`{logs}/ci`), "read failed")
        local dir = assert(fs.read(`{logs}/dir`), "read failed"):match("^[^\n]+")
        eq(
            ran:match("[^\n]*run platforms[^\n]*"),
            `-C {dir} run platforms --tree local --follow --priority -- v1.2.3`
        )
        ok(not ran:find("--local", 1, true), ran)
    end)

    test("ship pushes the tag once, after the pull, and publishes that run's artifacts", function()
        -- Ship a ticked card whose rows name v1.2.3
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local pinned = trunk_commit(root)
        local out, code = ship_with(root, home, logs)
        eq(code, 0, out)

        -- Expect the tag pushed at the pinned commit with the run and both pulls already logged
        eq(assert(fs.read(`{logs}/tag`), "read failed"), `v1.2.3 {pinned}\n`)
        local seen = assert(fs.read(`{logs}/tagci`), "read failed")
        ok(seen:find("run platforms", 1, true), seen)
        ok(seen:find("cp abc123:linux.1.linux-rust/dev-v1.2.3", 1, true), seen)
        ok(seen:find("cp abc123:windows.1.windows-rust/dev-v1.2.3", 1, true), seen)

        -- Expect one pipeline run in all, and its artifacts published
        local _, runs = assert(fs.read(`{logs}/ci`), "read failed"):gsub("run platforms", "")
        eq(runs, 1)
        ok(assert(fs.read(`{logs}/publish`), "read failed"):find("^v1.2.3 dev%-v1.2.3"), out)
    end)

    test("ship publishes nothing and moves no card when the tag push is refused", function()
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        assert(fs.write(`{logs}/failtag`, ""), "write failed")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("The tag v1.2.3 was not pushed after ci run abc123 passed.", 1, true), out)
        ok(out:find("The remote refused the tag.", 1, true), out)
        ok(out:find("Nothing was published and no card moved.", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship labels the release run by the board when the caller names no agent", function()
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs, {}, { DEV_AGENT = "" })
        eq(code, 0, out)
        eq(assert(fs.read(`{logs}/agent`), "read failed"), `{BOARD}/release\n`)
    end)

    test("ship exits 1 naming the run and publishes nothing when a release job failed", function()
        -- Fail the pipeline run
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        assert(fs.write(`{logs}/fail`, ""), "write failed")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)

        -- Expect the run named, nothing published and the card kept
        eq(code, 1, out)
        local named = "The release pipeline platforms run abc123 did not pass at v1.2.3."
        ok(out:find(named, 1, true), out)
        ok(out:find("Nothing was published and no card moved.", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        ok(not fs.exists(`{logs}/tag`), "the tag was pushed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship publishes nothing when the run saved no artifact of the tag", function()
        local root, home, logs = releasing(TAGGED_RELEASE, '{"status":"passed","artifacts":[]}')
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("The ci run abc123 saved no dev-v1.2.3-TRIPLE artifact.", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        ok(not fs.exists(`{logs}/tag`), "the tag was pushed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship publishes nothing when the artifact list cannot be read", function()
        local root, home, logs = releasing(TAGGED_RELEASE, '{"status":"passed"}')
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("The artifacts of ci run abc123 could not be read.", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        ok(not fs.exists(`{logs}/tag`), "the tag was pushed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship publishes nothing when an artifact cannot be pulled", function()
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        assert(fs.write(`{logs}/failcp`, ""), "write failed")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("of ci run abc123 could not be pulled.", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        ok(not fs.exists(`{logs}/tag`), "the tag was pushed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship moves no card when the publish command fails", function()
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        assert(fs.write(`{logs}/failpublish`, ""), "write failed")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("The release v1.2.3 was not published from ci run abc123.", 1, true), out)
        ok(fs.exists(`{logs}/tag`), "the tag was not pushed before the publish")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship runs the pipeline at the newest tag a row printed", function()
        -- Print an older tag, the tag, then a line that is no tag
        local config = TAGGED_RELEASE:gsub(
            'checks = %["echo v1.2.3"%]',
            'checks = ["echo v1.2.2", "echo v1.2.3", "echo noise"]'
        )
        local root, home, logs = releasing(config, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 0, out)
        ok(assert(fs.read(`{logs}/ci`)):find("--priority -- v1.2.3", 1, true), out)
    end)

    test("ship runs the pipeline on the workspace at the tag, not the root", function()
        -- Land a card, then push a newer commit and ship at the card's commit
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        local pinned = trunk_commit(root)
        push_commit(root, "later")
        tick(root, home, id)
        local out, code = ship_with(root, home, logs, { "--rev", pinned })
        eq(code, 0, out)

        -- Expect the run in a ship workspace holding the seed file and not the later one
        local dir = assert(fs.read(`{logs}/dir`), "read failed"):match("^[^\n]+")
        ok(dir ~= root and dir:find("/ship-", 1, true), dir)
        local tree = assert(fs.read(`{logs}/tree`), "read failed")
        ok(tree:find("seed.txt", 1, true), tree)
        ok(not tree:find("later.txt", 1, true), tree)
    end)

    test("ship refuses a pipeline when no row printed a tag", function()
        local config = TAGGED_RELEASE:gsub("echo v1.2.3", "true")
        local root, home, logs = releasing(config, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        eq(code, 1, out)
        ok(out:find("needs a tag, and no row printed one.", 1, true), out)
        ok(not (fs.read(`{logs}/ci`) or ""):find("run platforms", 1, true), "the pipeline ran")
        ok(not fs.exists(`{logs}/tag`), "the tag was pushed")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship with a command after -- skips the release pipeline", function()
        local root, home, logs = releasing(TAGGED_RELEASE, ARTIFACTS)
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs, { "--", "echo", "v1.2.3" })
        eq(code, 0, out)
        ok(not (fs.read(`{logs}/ci`) or ""):find("run platforms", 1, true), "the pipeline ran")
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    local NAMED_RELEASE = table.concat({
        "",
        "[board.release]",
        'checks = ["echo v1.2.3", "dev --remote test -- tests/y_test.lua"]',
        'pipeline = "platforms"',
        "",
    }, "\n")

    local function ship_named(test_log)
        -- Give the named row a fake dev that starts ci run abc123, whose test log is given
        local root, home, logs = releasing(NAMED_RELEASE, ARTIFACTS)
        local stub = table.concat({ "#!/bin/sh", 'echo "run abc123"', "" }, "\n")
        assert(fs.write(`{root}/bin/dev`, stub), "write failed")
        must(os.run({ "chmod", "755", `{root}/bin/dev` }))
        assert(fs.write(`{logs}/testlog`, table.concat({ test_log, "" }, "\n")), "write failed")
        local id = release_card(root, home, "First", { "It works" })
        tick(root, home, id)
        local out, code = ship_with(root, home, logs)
        return out, code, home, id, logs
    end

    test("ship refuses a named row whose own run log names no such test", function()
        local out, code, home, id, logs = ship_named("PASS tests/x_test.lua")
        eq(code, 1, out)
        local named = "The release command `dev --remote test -- tests/y_test.lua` failed"
        ok(out:find(named, 1, true), out)
        ok(out:find("no result line names tests/y_test.lua", 1, true), out)
        ok(not fs.exists(`{logs}/publish`), "the release was published")
        eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    end)

    test("ship goes on past a named row whose own run log names the test", function()
        local out, code, home, id = ship_named("PASS tests/y_test.lua")
        eq(code, 0, out)
        eq((state(home, id)), support.COLUMN_NAME.DONE)
    end)

    test("ship refuses a pipeline key that is not a name before any row runs", function()
        for _, bad in ipairs({ "3", '""' }) do
            -- Make the row a ci call, which the fake logs, so a row that ran shows
            local config = table.concat({
                "",
                "[board.release]",
                'checks = ["ci rowran"]',
                `pipeline = {bad}`,
                "",
            }, "\n")
            local root, home, logs = releasing(config, ARTIFACTS)
            local id = release_card(root, home, "First", { "It works" })
            tick(root, home, id)
            local out, code = ship_with(root, home, logs)

            -- Expect the refusal, no row and the card kept
            eq(code, 1, out)
            ok(out:find("The `[board.release]` pipeline must be a pipeline name.", 1, true), out)
            ok(not (fs.read(`{logs}/ci`) or ""):find("rowran", 1, true), "a row ran")
            eq((state(home, id)), support.COLUMN_NAME.RELEASE)
        end
    end)
end

local function git(root, ...)
    local argv = {
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "-c",
        "commit.gpgsign=false",
        ...,
    }
    must(os.run(argv, { stdout = "null", stderr = "null" }))
end

local function git_head(root)
    return (os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", ""))
end

local function git_project(revert_after)
    -- Sandbox the project with a local board config
    local lines = {
        "[board]",
        'backend = "local"',
        'name = "' .. BOARD .. '"',
        "[board.release]",
        'checks = ["true"]',
    }
    if revert_after then
        lines[#lines + 1] = "revert_after = " .. revert_after
    end
    lines[#lines + 1] = ""
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat(lines, "\n"),
    }, {})

    -- Give the project an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")

    -- Make the bare remote and a git repo that points at it
    local bare = assert(fs.realpath(support.tempdir()))
    must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, { stdout = "null" }))
    must(os.run({ "git", "init", "-q", "-b", "master", root }, { stdout = "null" }))
    git(root, "remote", "add", "origin", bare)

    -- Push a seed commit as trunk
    assert(fs.write(root .. "/seed.txt", "seed\n"), "write failed")
    git(root, "add", "seed.txt", ".dev")
    git(root, "commit", "-q", "-m", "base")
    git(root, "push", "-q", "origin", "master")
    return root, home
end

local function git_push_commit(root, name)
    assert(fs.write(root .. "/" .. name .. ".txt", name .. "\n"), "write failed")
    git(root, "add", name .. ".txt")
    git(root, "commit", "-q", "-m", name)
    git(root, "push", "-q", "origin", "master")
    return git_head(root)
end

local function git_release_card(root, home, name, landed, outcomes)
    -- A release card must carry an outcome, so default to one
    outcomes = outcomes or { "It works" }

    -- Build the add command with one flag per outcome
    local argv = {
        "board",
        "add",
        name,
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
    }
    for _, outcome in ipairs(outcomes) do
        argv[#argv + 1] = "--done-when"
        argv[#argv + 1] = outcome
    end

    -- Add the card and move it into Release
    local out = dev(root, home, argv)
    local id = assert(out:match("added (%x+)"), out)
    support.place(support.board_file(home, BOARD), id, support.COLUMN_NAME.RELEASE)

    -- Note the landing and tick every outcome
    land_note(root, home, id, landed)
    for n = 1, #outcomes do
        must(dev(root, home, { "board", "outcome", id, "--tick", tostring(n), "--as", "verifier" }))
    end
    return id
end

test("ship in a git project moves a card landed in trunk", function()
    -- Start a git project with a card landed on trunk
    local root, home = git_project()
    must(dev(root, home, { "board", "init" }))
    local id = git_release_card(root, home, "First", git_head(root))
    local trunk = git_head(root)

    -- Ship the board
    local out, code = dev(root, home, { "board", "ship" })
    eq(code, 0, out)

    -- Check the card moved to Done with one note naming trunk
    eq((state(home, id)), support.COLUMN_NAME.DONE)
    local notes = done_notes(select(2, state(home, id)))
    eq(#notes, 1)
    ok(notes[1]:find(trunk:sub(1, 12), 1, true), notes[1])
    ok(out:find("shipped 1 card", 1, true), out)
end)

test("ship in a git project leaves a card landed after the rev", function()
    -- Start a git project with one card at the pinned commit and one after it
    local root, home = git_project()
    must(dev(root, home, { "board", "init" }))
    local pinned = git_head(root)
    local early = git_release_card(root, home, "Early", pinned)
    local late = git_release_card(root, home, "Late", git_push_commit(root, "later"))

    -- Ship at the pinned commit
    git(root, "checkout", "-q", "--detach", pinned)
    local out, code = dev(root, home, { "board", "ship", "--rev", pinned })
    eq(code, 0, out)

    -- Check only the early card moved
    eq((state(home, early)), support.COLUMN_NAME.DONE)
    eq((state(home, late)), support.COLUMN_NAME.RELEASE)
    ok(out:find("is not in", 1, true), out)
    eq(#done_notes(select(2, state(home, late))), 0)
end)

test("ship reverts a suspect in a git project", function()
    -- Start a git project with a landed card whose checks are set
    local root, home = git_project(0)
    must(dev(root, home, { "board", "init" }))
    local landed = git_push_commit(root, "g_test")
    local id = git_release_card(root, home, "Touched", landed, READY_OUTCOMES)
    must(dev(root, home, { "board", "checks", id, READY_CHECKS }))

    -- Ship red once and see the card noted
    local echo = "echo FAIL g_test.txt; exit 1"
    local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    eq(code, 1, out)
    ok(out:find("First red, so the card is noted.", 1, true), out)

    -- Ship red again and see the card reverted
    out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    eq(code, 1, out)
    ok(out:find("until it lands", 1, true), out)
    eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    local subject = os.capture({ "git", "-C", root, "log", "-1", "--format=%s" })
    ok(subject:find("Revert", 1, true), subject)

    -- Land the revert and check the card returned to Ready
    git(root, "push", "-q", "origin", "master")
    out, code = dev(root, home, { "board", "ship" })
    eq(code, 0, out)
    eq((state(home, id)), support.COLUMN_NAME.READY)
    eq(dev(root, home, { "board", "show", id }):find("[x]", 1, true), nil)
end)

test("ship leaves a suspect whose git revert conflicts", function()
    -- Start a git project with a landed card
    local root, home = git_project(0)
    must(dev(root, home, { "board", "init" }))
    local id = git_release_card(root, home, "Touched", git_push_commit(root, "g_test"))

    -- Change the same file again after the card landed
    assert(fs.write(root .. "/g_test.txt", "later\n"), "write failed")
    git(root, "commit", "-q", "-am", "later edit")
    git(root, "push", "-q", "origin", "master")

    -- Ship red twice
    local echo = "echo FAIL g_test.txt; exit 1"
    dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })

    -- Check the conflict is reported and the tree is untouched
    eq(code, 1, out)
    ok(out:find("conflicts with later changes", 1, true), out)
    eq((state(home, id)), support.COLUMN_NAME.RELEASE)
    eq(os.capture({ "git", "-C", root, "status", "--porcelain" }), "")
    local subject = os.capture({ "git", "-C", root, "log", "-1", "--format=%s" })
    eq(subject:find("Revert", 1, true), nil)
end)

test("ship reverts suspects newest landed first by short commit id", function()
    -- Start a git project with two commits that both touch the red file
    local root, home = git_project(0)
    must(dev(root, home, { "board", "init" }))
    local older = git_push_commit(root, "g_test")
    local more = table.concat({ "g_test", "more", "" }, "\n")
    assert(fs.write(root .. "/g_test.txt", more), "write failed")
    git(root, "commit", "-q", "-am", "newer edit")
    git(root, "push", "-q", "origin", "master")
    local newer = git_head(root)

    -- Land a card for each of them and one for an unrelated commit
    local old_id = git_release_card(root, home, "Older", older:sub(1, 12), READY_OUTCOMES)
    local new_id = git_release_card(root, home, "Newer", newer:sub(1, 12), READY_OUTCOMES)
    local other = git_push_commit(root, "bystander")
    local other_id = git_release_card(root, home, "Bystander", other:sub(1, 12), READY_OUTCOMES)
    must(dev(root, home, { "board", "checks", old_id, READY_CHECKS }))
    must(dev(root, home, { "board", "checks", new_id, READY_CHECKS }))

    -- Ship red twice
    local echo = "echo FAIL g_test.txt; exit 1"
    dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })

    -- Check the newest card was reverted first and the bystander was spared
    eq(code, 1, out)
    ok(state(home, new_id) == support.COLUMN_NAME.RELEASE, out)
    ok(state(home, old_id) == support.COLUMN_NAME.RELEASE, out)
    ok(out:find("until it lands", 1, true), out)
    eq((state(home, other_id)), support.COLUMN_NAME.RELEASE)
    eq(out:find("conflicts with later changes", 1, true), nil)
end)

test("ship names no suspect when every card matches", function()
    -- Start a git project with two commits that both touch the red file
    local root, home = git_project(0)
    must(dev(root, home, { "board", "init" }))
    local first = git_push_commit(root, "g_test")
    local more = table.concat({ "g_test", "more", "" }, "\n")
    assert(fs.write(root .. "/g_test.txt", more), "write failed")
    git(root, "commit", "-q", "-am", "second edit")
    git(root, "push", "-q", "origin", "master")
    local second = git_head(root)

    -- Land a card for each of them
    local a_id = git_release_card(root, home, "First", first:sub(1, 12), READY_OUTCOMES)
    local b_id = git_release_card(root, home, "Second", second:sub(1, 12), READY_OUTCOMES)

    -- Ship red and check no card is named a suspect
    local echo = "echo FAIL g_test.txt; exit 1"
    local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    eq(code, 1, out)
    ok(out:find("Every landed card matches the failing files", 1, true), out)
    eq(out:find("First red", 1, true), nil)

    -- Ship red again and check neither card was noted
    dev(root, home, { "board", "ship", "--", "sh", "-c", echo })
    eq((state(home, a_id)), support.COLUMN_NAME.RELEASE)
    eq((state(home, b_id)), support.COLUMN_NAME.RELEASE)
    eq(red_notes(home, a_id), 0)
    eq(red_notes(home, b_id), 0)
end)

test("ship in a git project runs the rows at the rev when HEAD is elsewhere", function()
    -- Start a git project with a card landed after the pinned commit
    local root, home = git_project()
    must(dev(root, home, { "board", "init" }))
    local pinned = git_head(root)
    local landed = git_push_commit(root, "later")
    local id = git_release_card(root, home, "Late", landed)

    -- Move HEAD back to the pinned commit and ship with a command that records its commit
    git(root, "checkout", "-q", "--detach", pinned)
    local log = support.tempdir() .. "/ran"
    local record = `git rev-parse HEAD >{log}; pwd >>{log}`
    local out, code = dev(root, home, { "board", "ship", "--", "sh", "-c", record })
    eq(code, 0, out)

    -- Check the row ran at the rev in a workspace that is gone
    local ran = assert(fs.read(log), "read failed")
    eq(ran:match("^%x+"), landed)
    local where = ran:match("\n([^\n]+)\n$")
    ok(where ~= root and not fs.exists(where), ran)
    eq((state(home, id)), support.COLUMN_NAME.DONE)
end)

test("ship drops the worktree record when an interrupt hits the removal after the move", function()
    -- Start a git project with a card landed on trunk
    local root, home = git_project()
    must(dev(root, home, { "board", "init" }))
    git_release_card(root, home, "First", git_head(root))

    -- Move the folder away as the removal does, then interrupt before git prunes the record
    local passed, err, lines, seen = ship_removing(
        root,
        home,
        function(real: any, seen: any, at: string, name: string, opts: any)
            if seen.calls == 1 then
                assert(fs.move(seen.path, seen.path .. ".moved"), "move failed")
                error("interrupted!", 0)
            end
            return real(at, name, opts)
        end
    )

    -- Expect the interrupt to end the ship and git to list no worktree for the folder
    ok(not passed, "the interrupt was swallowed")
    ok(tostring(err):find("interrupted!", 1, true), tostring(err))
    eq(seen.calls, 2)
    local listed = os.capture({ "git", "-C", root, "worktree", "list", "--porcelain" })
    ok(not listed:find(seen.name, 1, true), listed)
    eq(#left_lines(lines), 0)
end)
