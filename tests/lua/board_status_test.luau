--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local trigger = require("@dev/board/trigger")
local trunk = require("@dev/board/trunk")
local pombcli = require("@dev/board/pombcli")
local core = require("@dev/board/core")
local land = require("@dev/board/land")
local open = require("@dev/board/open")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local READY_COLUMN = board_support.READY_COLUMN
local FIRST_CARD = board_sandbox_support.FIRST_CARD
local EXPORT = board_sandbox_support.EXPORT
local requests = board_sandbox_support.requests
local request_count = board_sandbox_support.request_count
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local GREEN = string.rep("a", 40)
local RED = string.rep("b", 40)
local MID = string.rep("d", 40)
local IN_RANGE = string.rep("1", 40)
local BEFORE = string.rep("2", 40)

test("every subcommand without a [board] section says so and exits 1", function()
    -- Give a project with no board section
    local root, home = sandbox({ project = "" })

    -- Run each subcommand and expect the refusal
    for _, args in ipairs({ { "board", "status" }, { "board", "ls" }, { "board", "next" } }) do
        local out, code = dev(root, home, args)
        eq(out, "This project has no board.\n")
        eq(code, 1)
    end

    -- Expect no call to pass and no request
    eq(read(root, "calls"), "")
    eq(requests(root), "")
end)

test("status prints the backend and the board and writes nothing to the board", function()
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" })
    eq(out, `backend: pomb\nboard: dotfiles\npomb: {root}/bin/pomb\n`)
    eq(code, 0)

    -- Expect the token read through gpg and only the reads that list the open cards
    ok(read(root, "calls"):find("gpg read secrets/worker/token/pomb", 1, true), read(root, "calls"))
    local sent = {}
    for line in requests(root):gmatch("[^\n]+") do
        if line:sub(1, 2) ~= "  " then
            sent[#sent + 1] = line
        end
    end
    eq(sent, {
        "GET /api/boards body=",
        "GET /api/boards/board-1 body=",
        "GET /api/boards/board-1/colors body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-icebox body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-backlog body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-ready body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-progress body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-review body=",
        "GET /api/boards/board-1/tasks?limit=1000&column_id=col-blocked body=",
    })
end)

test("status on a pomb board with no pomb on PATH says so and still exits 0", function()
    -- Hide pomb and every other tool from the command's PATH
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" }, { env = { PATH = `{root}/none` } })

    -- Expect the missing line after the board line, a warning for the unreadable board, exit 0
    eq(code, 0, out)
    eq(
        out,
        "backend: pomb\nboard: dotfiles\n"
            .. "pomb: not on PATH. Install it from pomb's release, as `dev help boards` says.\n"
            .. "The epics in flight could not be read: Board unavailable: The password store is locked or has no entry secrets/worker/token/pomb.\n"
    )
end)

test("locate returns the pomb on PATH and nil when PATH holds none", function()
    -- Find the stub the sandbox puts first on PATH
    local root = board_sandbox_support.sandbox()
    support.with_env("PATH", `{root}/bin:{os.getenv("PATH")}`, function()
        eq(pombcli.locate(), `{root}/bin/pomb`)
    end)

    -- Find none on a PATH without it
    support.with_env("PATH", `{root}/none`, function()
        eq(pombcli.locate(), nil)
    end)
end)

test("status on a local board prints no pomb line", function()
    -- Keep a pomb on PATH so only the backend can explain its absence
    local root, home = board_sandbox_support.local_sandbox()
    local out, code = dev(root, home, { "board", "status" })

    -- Expect no pomb line
    eq(code, 0, out)
    eq(out:find("pomb:", 1, true), nil, out)
end)

test("boards lists every board the token sees and columns reads one by name", function()
    -- Give the token two boards
    local boards = '[{"id":"board-1","name":"dotfiles","archived":false},'
        .. '{"id":"board-2","name":"General","archived":false}]'
    local root, home = sandbox()
    assert(fs.write(root .. "/boards.json", boards))
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"General","swimlanes":[],"columns":['
                .. '{"id":"c1","name":"Todo"},{"id":"c2","name":"Doing"},'
                .. '{"id":"c3","name":"Finished","is_done":true}]}'
        )
    )

    -- List the boards
    local out, code = dev(root, home, { "board", "boards" })
    eq(code, 0, out)
    eq(out, "dotfiles\nGeneral\n")

    -- Read the columns of the default board and of the other board by name
    local columns = table.concat({
        "Icebox",
        "Backlog",
        "Ready",
        "In Progress",
        "Review",
        "Blocked",
        "Done (done)",
        "",
    }, "\n")
    out, code = dev(root, home, { "board", "columns" })
    eq(code, 0, out)
    eq(out, columns)
    out, code = dev(root, home, { "board", "columns", "General" })
    eq(code, 0, out)
    eq(out, table.concat({ "Todo", "Doing", "Finished (done)", "" }, "\n"))
    out, code = dev(root, home, { "board", "columns", "dotfiles" })
    eq(code, 0, out)
    eq(out, columns)

    -- Refuse an unknown board and a stray argument
    out, code = dev(root, home, { "board", "columns", "nosuch" })
    eq(code, 1, out)
    ok(out:find("no board named nosuch", 1, true), out)
    out, code = dev(root, home, { "board", "columns", "dotfiles", "extra" })
    eq(code, 2, out)
end)

test("columns marks a column that clears blockers or is blocked", function()
    -- Give a second board with a clearing, a blocked and a done column
    local root, home = sandbox()
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-2","name":"General","archived":false}]'
        )
    )
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"General","swimlanes":[],"columns":['
                .. '{"id":"c1","name":"Todo"},'
                .. '{"id":"c2","name":"Released","clears_blockers":true},'
                .. '{"id":"c3","name":"Stuck","is_blocked":true},'
                .. '{"id":"c4","name":"Finished","is_done":true,"clears_blockers":true}]}'
        )
    )

    -- Read its columns
    local out, code = dev(root, home, { "board", "columns", "General" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "Todo",
            "Released (clears blockers)",
            "Stuck (blocked)",
            "Finished (done) (clears blockers)",
            "",
        }, "\n")
    )
end)

test("columns marks the gate pending column after the other marks", function()
    -- Give a board with a plain, a gate pending and a blocked gate pending column
    local root, home = sandbox()
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-2","name":"General","archived":false}]'
        )
    )
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"General","swimlanes":[],"columns":['
                .. '{"id":"c1","name":"Todo","gate_pending":false},'
                .. '{"id":"c2","name":"Released","gate_pending":true},'
                .. '{"id":"c3","name":"Stuck","is_blocked":true,"gate_pending":true},'
                .. '{"id":"c4","name":"Finished","is_done":true,"clears_blockers":true,'
                .. '"is_blocked":true,"gate_pending":true}]}'
        )
    )

    -- Read its columns
    local out, code = dev(root, home, { "board", "columns", "General" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "Todo",
            "Released (gate pending)",
            "Stuck (blocked) (gate pending)",
            "Finished (done) (clears blockers) (blocked) (gate pending)",
            "",
        }, "\n")
    )
end)

test("the board name defaults to the project directory", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            "",
        }, "\n"),
    })
    local out = dev(root, home, { "board", "status" })
    eq(
        out,
        `backend: pomb\nboard: {fs.basename(root)}\npomb: {root}/bin/pomb\n`
            .. `The epics in flight could not be read: Board unavailable: Pomb has no board named {fs.basename(
                root
            )}.\n`
    )
end)

test("a local board that was never laid out says to run init", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "ls" })
    ok(out:find("Run `dev board init`.\n", 1, true), out)
    eq(code, 1)
    out, code = dev(root, home, { "board", "status" })
    local name = fs.basename(root)
    eq(
        out,
        `backend: local\nboard: {name}\nThe epics in flight could not be read: No local board at {home}/state/dev/boards/{name}.json. Run \`dev board init\`.\n`
    )
end)

test("an unknown backend is refused", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "jira"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "status" })
    ok(out:find('must be "pomb" or "local"', 1, true), out)
    eq(code, 1)
end)

test("ls lists the cards in column order through pass and http", function()
    -- Run ls against the fake server
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the cards in column order
    eq(code, 0)
    eq(
        out,
        table.concat({
            "cccccccc  Backlog  Unsized     -     Early",
            "11111111  Ready    1 Pomodoro  docs  First",
            "11111111  Ready    unsized     -     Second",
            "",
        }, "\n")
    )

    -- Expect the token read through gpg without a prompt and the Ready list fetched over http
    local calls = read(root, "calls")
    ok(
        calls:find(
            "gpg read secrets/worker/token/pomb args=--batch --quiet --pinentry-mode error --decrypt",
            1,
            true
        ),
        calls
    )
    local list = "GET /api/boards/board-1/tasks?limit=1000&column_id=" .. READY_COLUMN
    ok(requests(root):find(list, 1, true), requests(root))
end)

---Run `ls` on an export of `extra` more cards and count the requests it made.
---@param extra how many cards to add to the export
---@return the requests the list made
local function ls_cost(extra)
    -- Build the extra cards
    local tasks = {}
    for index = 1, extra do
        tasks[#tasks + 1] = support.pomb_export_task({
            id = string.format("%08x-eeee-4eee-8eee-eeeeeeeeeeee", index),
            name = "Card " .. index,
            column_id = READY_COLUMN,
            position = index + 10,
            color_id = "yellow-id",
            fields = FIRST_CARD.fields,
        })
    end

    -- Run ls on an export that holds them
    local more = #tasks > 0 and (table.concat(tasks, ",") .. ",") or ""
    local root, home = sandbox({ export = (EXPORT:gsub('^{"tasks":%[', '{"tasks":[' .. more, 1)) })
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 0, out)

    -- Count the requests it made
    return request_count(requests(root))
end

test("ls makes the same requests for 3 cards as for 60", function()
    local few = ls_cost(0)
    eq(ls_cost(57), few)
end)

test("the token reaches the server in a header and nowhere else", function()
    -- Run ls with the most verbose output
    local root, home = sandbox()
    local out = dev(root, home, { "-vv", "board", "ls" })

    -- Expect the token in the request header and nowhere else
    ok(requests(root):find("  Authorization: Bearer " .. TOKEN .. "\n", 1, true), requests(root))
    eq(out:find(TOKEN, 1, true), nil)
    eq(read(root, "calls"):find(TOKEN, 1, true), nil)

    -- Expect no token in the output of a move either
    out = dev(root, home, { "-v", "board", "move", "11111111-a", support.Column.DONE })
    eq(out:find(TOKEN, 1, true), nil)
end)

test("status files one Ready card for a failed trunk run and never a second", function()
    -- Fail the newest trunk run on ci
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)

    -- Run status twice
    local first, code = dev(root, home, { "board", "status" })
    eq(code, 0, first)
    local second = dev(root, home, { "board", "status" })

    -- Expect the same card named both times, with the run and the short commit
    local id = first:match("card (%x+)\n$")
    ok(id, first)
    eq(first, `backend: local\nboard: mine\ntrunk: run f52f00 failed at bfc52869, card {id}\n`)
    eq(second, first)

    -- Expect one card in Ready and ci asked for the pipelines, then the runs of the one on trunk
    local listed = dev(root, home, { "board", "ls" })
    eq(select(2, listed:gsub("trunk run", "")), 1, listed)
    ok(
        listed:find(support.COLUMN_NAME.READY, 1, true)
            and listed:find("trunk run f52f00 failed at bfc52869", 1, true),
        listed
    )
    local calls = read(root, "ci_calls")
    ok(calls:find("run --list --all --json", 1, true), calls)
    ok(calls:find("ps -a --repo mine --pipeline trunk --json -n 50", 1, true), calls)
end)

test("dev picks every ci form by the client protocol for the trunk verdict", function()
    -- Fail the newest trunk run on a protocol 134 client
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    local out, code = dev(root, home, { "board", "status" }, { env = { CI_PROTOCOL = "134" } })
    eq(code, 0, out)

    -- Expect the new forms
    local calls = read(root, "ci_calls")
    ok(calls:find("run ls --all --json", 1, true), calls)
    ok(calls:find("ps -a --project mine --pipeline trunk --json -n 50", 1, true), calls)
    eq(calls:find("--list", 1, true), nil, calls)
    eq(calls:find("--repo", 1, true), nil, calls)
end)

test("a protocol 145 client lists the trunk pipelines with run --list", function()
    -- Fail the newest trunk run on a protocol 145 client
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    local out, code = dev(root, home, { "board", "status" }, { env = { CI_PROTOCOL = "145" } })
    eq(code, 0, out)

    -- Expect --list with the new project flag and no ls form
    local calls = read(root, "ci_calls")
    ok(calls:find("run --list --all --json", 1, true), calls)
    ok(calls:find("ps -a --project mine --pipeline trunk --json -n 50", 1, true), calls)
    eq(calls:find("run ls", 1, true), nil, calls)
end)

test("status prints nothing for a passed, running, interrupted or missing trunk run", function()
    -- Pass the newest trunk run
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.PASSED)
    eq(dev(root, home, { "board", "status" }), "backend: local\nboard: mine\n")

    -- Keep the newest run going
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.RUNNING)
    eq(dev(root, home, { "board", "status" }), "backend: local\nboard: mine\n")

    -- Interrupt the newest run
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.INTERRUPTED)
    eq(dev(root, home, { "board", "status" }), "backend: local\nboard: mine\n")

    -- List no run at all
    assert(fs.remove(root .. "/ci.json"))
    eq(dev(root, home, { "board", "status" }), "backend: local\nboard: mine\n")
    eq(dev(root, home, { "board", "ls" }):find("trunk run", 1, true), nil)
end)

test("status says the trunk verdict is unknown when ci cannot be read", function()
    -- Make ci fail
    local root, home = board_sandbox_support.local_sandbox()
    assert(fs.write(root .. "/ci_down", ""))
    local out, code = dev(root, home, { "board", "status" })
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\ntrunk: verdict unknown, ci could not be read\n")

    -- Make ci print what is not JSON
    assert(fs.remove(root .. "/ci_down"))
    assert(fs.write(root .. "/ci.json", "not json"))
    out, code = dev(root, home, { "board", "status" })
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\ntrunk: verdict unknown, ci could not be read\n")

    -- Make ci list a run with no commit
    assert(fs.write(root .. "/ci.json", '{"runs":[{"status":"failed"}]}'))
    out, code = dev(root, home, { "board", "status" })
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\ntrunk: verdict unknown, ci could not be read\n")
end)

test("status names the failed trunk run and files no card when the board cannot be read", function()
    -- Fail the newest trunk run and take the board server down
    local root, home = sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    board_sandbox_support.refuse_connections(root)

    -- Expect the failure named without a card and the exit code unchanged
    local out, code = dev(root, home, { "board", "status" })
    eq(code, 0, out)
    ok(out:find("\ntrunk: run f52f00 failed at bfc52869, no card filed: ", 1, true), out)
end)

---Run the trunk verdict against the stub ci of a sandbox.
local function trunk_report(root, opener, add, holds)
    local line
    support.with_env("ROOT", root, function()
        support.with_env("PATH", `{root}/bin:{os.getenv("PATH")}`, function()
            line = trunk.report(root, "mine", opener, add, holds)
        end)
    end)
    return line
end

---The commits each revision holds
local HELD_BY = {
    [GREEN] = { [GREEN] = true, [BEFORE] = true },
    [RED] = { [RED] = true, [GREEN] = true, [BEFORE] = true, [IN_RANGE] = true },
}

---Read the commits the tip holds and the base lacks by `HELD_BY`, as land.range does.
---
---A tip outside the table is a commit the repo lacks and a base outside it leaves the whole tip.
local function held_by_range(_, tip, base)
    local held = HELD_BY[tip]
    if held == nil then
        return nil
    end
    local lacked = HELD_BY[base] or {}
    local commits = {}
    for commit in pairs(held) do
        commits[commit] = not lacked[commit] or nil
    end
    return commits
end

---Make a range reader that counts its calls over `HELD_BY`.
local function counting_range()
    local reader = { calls = 0 }
    reader.read = function(...: string)
        reader.calls += 1
        return held_by_range(...)
    end
    return reader
end

---Write one line of `ci run --list --all --json`.
local function pipeline_json(name, on)
    local triggers = {}
    for _, key in ipairs({ "change", "nightly", "trunk" }) do
        triggers[#triggers + 1] = `"{key}":{on[key] == true}`
    end
    return `\{"name":"{name}","on":\{{table.concat(triggers, ",")}}}`
end

---Write the runs a pipeline lists, newest first.
local function runs_file(root, pipeline, runs)
    local items = {}
    for i, run in ipairs(runs) do
        local commit = if run.commit then `"{run.commit}"` else "null"
        items[i] = `\{"run":"{run.run}","commit":{commit},"pipeline":"{pipeline}",`
            .. `"source":"{run.source or "pushed@abcdef012345"}","trigger":"trunk",`
            .. `"status":"{run.status}","follow":{run.follow or "null"},`
            .. `"created_at":{run.created_at or 1000}}`
    end
    assert(fs.write(`{root}/ci_{pipeline}.json`, `\{"runs":[{table.concat(items, ",")}]}`))
end

---Read the value that follows a flag in the arguments of `board add`.
local function flag(argv, name)
    return argv[table.find(argv, name) + 1]
end

---Read every value that follows a repeated flag in the arguments of `board add`.
local function flags(argv, name)
    local values = {}
    for i, word in ipairs(argv) do
        if word == name then
            values[#values + 1] = argv[i + 1]
        end
    end
    return values
end

---Make a board that lists the cards and records what the verdict does to it.
---
---A card with a `landed` commit has a land note, and `links` holds each card's links by id.
local function fake_board(cards, links)
    local board = { added = {}, linked = {}, read = {}, noted = {} }
    local backend =
        { stages = { ready = support.COLUMN_NAME.READY, release = support.COLUMN_NAME.RELEASE } }
    function backend.cards()
        local listed = {}
        for i, card in ipairs(cards) do
            listed[i] = {
                id = card.id,
                name = card.name,
                column = card.column,
                done = card.done,
                kind = card.kind,
            }
        end
        return listed
    end
    function backend.comments(_, id)
        board.read[#board.read + 1] = id
        for _, card in ipairs(cards) do
            if card.id == id and card.landed then
                local landed = `Landed commit {card.landed} (change x) on trunk, run by n.`
                local list = { { body = landed } }
                for _, note in ipairs(board.noted) do
                    if note.id == id then
                        list[#list + 1] = { body = note.text }
                    end
                end
                return list
            end
            if card.id == id and card.notes_fail then
                return nil, "The board could not be read."
            end
            if card.id == id and card.notes then
                return card.notes
            end
        end
        return {}
    end
    function backend.card(_, id)
        for _, card in ipairs(cards) do
            if card.id == id then
                return { id = id, description = card.description }
            end
        end
        return nil, "no card"
    end
    function backend.note(_, id, text, _, opts)
        board.noted[#board.noted + 1] = { id = id, text = text, kind = opts.kind }
        return true
    end
    function backend.entered()
        local stamps = {}
        for id, done in pairs(board.done_at or {}) do
            stamps[id] = board_support.stamp(done)
        end
        return stamps
    end
    function backend.links(_, id)
        return (links or {})[id] or {}
    end
    function backend.link(_, id, kind, other)
        if board.refuse_links then
            return nil, board.refuse_links
        end
        board.linked[#board.linked + 1] = { id, kind, other }
        return true
    end
    board.open = function()
        return backend
    end
    board.add = function(_: core.Backend, argv: { string })
        board.added[#board.added + 1] = argv
        return { output = `card-{#board.added}` }
    end
    return board
end

test("trunk report names the failed run when the card cannot be filed", function()
    -- Fail the newest trunk run and give a board that lists no card and refuses an add
    local root = board_sandbox_support.sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    local backend = {
        stages = { ready = support.COLUMN_NAME.READY },
        cards = function()
            return {}
        end,
    }
    local line = trunk_report(root, function()
        return backend
    end, function()
        return { message = "Board refused." }
    end)

    -- Expect the refusal in the line
    eq(line, "trunk: run f52f00 failed at bfc52869, no card filed: Board refused.")
end)

test("trunk report reads each pipeline that runs on trunk or nightly and no other", function()
    -- List four pipelines, two of them started by a trigger, and fail the newest run of both
    local root = board_sandbox_support.sandbox()
    assert(fs.write(
        `{root}/ci_pipelines`,
        table.concat({
            pipeline_json("jobs", { change = true }),
            pipeline_json("macos", {}),
            pipeline_json("soak", { nightly = true }),
            pipeline_json("trunk", { trunk = true, nightly = true }),
            "",
        }, "\n")
    ))
    runs_file(root, "soak", { { run = "s1", commit = RED, status = "failed" } })
    runs_file(root, "trunk", { { run = "t1", commit = RED, status = "failed" } })
    local board = fake_board({})

    -- Expect one card and one line for each, and no read of the other pipelines
    local line = trunk_report(root, board.open, board.add)
    eq(
        line,
        "soak: run s1 failed at bbbbbbbb, card card-1\n"
            .. "trunk: run t1 failed at bbbbbbbb, card card-2"
    )
    eq(board.added[1][1], "soak run s1 failed at bbbbbbbb")
    eq(board.added[2][1], "trunk run t1 failed at bbbbbbbb")
    local calls = board_sandbox_support.read(root, "ci_calls")
    ok(calls:find("--pipeline soak", 1, true), calls)
    ok(calls:find("--pipeline trunk", 1, true), calls)
    eq(calls:find("--pipeline jobs", 1, true), nil)
    eq(calls:find("--pipeline macos", 1, true), nil)
end)

test("the verdict files a card for a red nightly-only pipeline", function()
    -- List a pipeline that only the nightly trigger starts and fail its newest run
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, pipeline_json("soak", { nightly = true }) .. "\n"))
    runs_file(root, "soak", { { run = "s1", commit = RED, status = "failed" } })
    local board = fake_board({})

    -- Expect one card and one line for it
    local line = trunk_report(root, board.open, board.add)
    eq(line, "soak: run s1 failed at bbbbbbbb, card card-1")
    eq(board.added[1][1], "soak run s1 failed at bbbbbbbb")
end)

---Read the pipelines with no green run that holds RED, against the stub ci of a sandbox.
local function uncovered(root, holds)
    local waiting, readable
    support.with_env("ROOT", root, function()
        support.with_env("PATH", `{root}/bin:{os.getenv("PATH")}`, function()
            waiting, readable = trigger.uncovered(root, "mine", RED, holds)
        end)
    end)
    return waiting, readable
end

test("trunk uncovered names each trunk pipeline with no green run holding the commit", function()
    -- List one pipeline for each trigger and give each a passed run of a commit that holds RED
    local root = board_sandbox_support.sandbox()
    assert(fs.write(
        `{root}/ci_pipelines`,
        table.concat({
            pipeline_json("jobs", { change = true }),
            pipeline_json("soak", { nightly = true }),
            pipeline_json("alpha", { trunk = true }),
            pipeline_json("beta", { trunk = true }),
            pipeline_json("gamma", { trunk = true }),
            "",
        }, "\n")
    ))
    runs_file(root, "alpha", { { run = "a1", commit = GREEN, status = "passed" } })
    runs_file(root, "beta", { { run = "b1", commit = BEFORE, status = "passed" } })
    runs_file(root, "gamma", { { run = "g1", commit = GREEN, status = "failed" } })

    -- Expect only the trunk pipelines with no passed run that holds RED, in name order
    local holds = function(_: string, commit: string, rev: string)
        return commit == RED and (rev == GREEN or rev == RED)
    end
    local waiting, readable = uncovered(root, holds)
    eq(readable, true)
    eq(waiting, { "beta", "gamma" })
    local calls = board_sandbox_support.read(root, "ci_calls")
    eq(calls:find("--pipeline soak", 1, true), nil)
    eq(calls:find("--pipeline jobs", 1, true), nil)
end)

test("trunk uncovered ignores a green run that follows another and a local one", function()
    -- Pass a rerun and a local run of a commit that holds RED
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, pipeline_json("trunk", { trunk = true }) .. "\n"))
    runs_file(root, "trunk", {
        { run = "r2", commit = GREEN, status = "passed", follow = '"r1"' },
        { run = "r3", commit = nil, status = "passed", source = "local" },
    })

    -- Expect the pipeline to wait
    local waiting, readable = uncovered(root, function()
        return true
    end)
    eq(readable, true)
    eq(waiting, { "trunk" })
end)

test("trunk uncovered waits for nothing in a repo with no trunk pipeline", function()
    -- List a nightly pipeline only
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, pipeline_json("soak", { nightly = true }) .. "\n"))
    local waiting, readable = uncovered(root, function()
        return true
    end)
    eq(readable, true)
    eq(waiting, {})
end)

test("trunk uncovered reads as unreadable when ci is down or missing", function()
    -- Make ci fail
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_down`, ""))
    local waiting, readable = uncovered(root, function()
        return true
    end)
    eq(readable, false)
    eq(waiting, {})

    -- Leave ci off the path
    local bare
    support.with_env("PATH", "/nonexistent", function()
        bare = { trigger.uncovered(root, "mine", RED) }
    end)
    eq(bare[2], false)
end)

---Make `root` a git checkout that sits behind an origin holding files it lacks.
---@param root the sandbox root, which becomes the checkout
---@param files the text of each file the newer commits add, by path
---@param commits how many commits the origin holds past the checkout, the first adding the files
---@return tip the full id of the origin's newest commit
local function checkout_behind(root, files, commits)
    -- Push a base commit to a bare origin
    local origin = `{support.tempdir()}/origin.git`
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "commit", "-q", "--allow-empty", "-m", "base")
    support.git(root, "init", "-q", "--bare", "-b", "master", origin)
    support.git(root, "remote", "add", "origin", origin)
    support.git(root, "push", "-q", "origin", "master")

    -- Push the newer commits, the first holding the files
    for i = 1, commits do
        if i == 1 then
            for path, text in pairs(files) do
                assert(fs.mkdir(fs.dirname(`{root}/{path}`), { parents = true }))
                assert(fs.write(`{root}/{path}`, text))
                support.git(root, "add", path)
            end
        end
        support.git(root, "commit", "-q", "--allow-empty", "-m", `ahead {i}`)
        support.git(root, "push", "-q", "origin", "master")
    end

    -- Leave the checkout on the base commit
    local tip = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):match("^%x+")
    support.git(root, "reset", "-q", "--hard", `HEAD~{commits}`)
    return tip
end

test("the trunk report reads the pipelines of trunk, which the working copy lacks", function()
    -- Give trunk a nightly pipeline file the checkout lacks and fail its newest run
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, ""))
    local files = {
        [".ci/nightly"] = pipeline_json("nightly", { nightly = true }) .. "\n",
        [".ci/deep"] = pipeline_json("deep", { nightly = true }) .. "\n",
    }
    local tip = checkout_behind(root, files, 1)
    runs_file(root, "nightly", { { run = "n1", commit = tip, status = "failed" } })
    runs_file(root, "deep", { { run = "d1", commit = tip, status = "passed" } })
    local board = fake_board({})

    -- Expect the card for the run, though the working copy holds no `.ci` folder
    local line = trunk_report(root, board.open, board.add)
    eq(fs.exists(`{root}/.ci`), false)
    eq(line, `nightly: run n1 failed at {tip:sub(1, 8)}, card card-1`)
    eq(board.added[1][1], `nightly run n1 failed at {tip:sub(1, 8)}`)

    -- Expect ci to list a scratch copy of every file under trunk's folder, removed afterwards
    local calls = board_sandbox_support.read(root, "ci_calls")
    eq(calls:find(`-C {root} run --list`, 1, true), nil, calls)
    ok(calls:find("--pipeline deep", 1, true), calls)
    local scratch = calls:match("%-C (%S+) run %-%-list %-%-all %-%-json")
    ok(scratch, calls)
    eq(fs.exists(scratch), false)
end)

test("the trunk report lists no pipeline trunk removed", function()
    -- Leave a pipeline in the working copy listing that trunk's files no longer hold
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, pipeline_json("old", { nightly = true }) .. "\n"))
    local files = { [".ci/new"] = pipeline_json("new", { nightly = true }) .. "\n" }
    local tip = checkout_behind(root, files, 1)
    runs_file(root, "old", { { run = "o1", commit = tip, status = "failed" } })
    runs_file(root, "new", { { run = "n1", commit = tip, status = "passed" } })

    -- Expect no line and no read of the removed pipeline's runs
    local board = fake_board({})
    eq(trunk_report(root, board.open, board.add), nil)
    local calls = board_sandbox_support.read(root, "ci_calls")
    eq(calls:find("--pipeline old", 1, true), nil, calls)
    ok(calls:find("--pipeline new", 1, true), calls)
end)

test("the freeze reads the pipelines of trunk, which the working copy lacks", function()
    -- Turn the freeze on in trunk's config and fail the newest run of a pipeline only trunk holds
    local root = board_sandbox_support.sandbox()
    assert(fs.write(`{root}/ci_pipelines`, ""))
    local files = {
        [".ci/gate"] = pipeline_json("gate", { trunk = true }) .. "\n",
        [".dev/config.toml"] = "[board.trunk]\nfreeze_on_red = true\n",
    }
    local tip = checkout_behind(root, files, 1)
    runs_file(root, "gate", { { run = "g1", commit = tip, status = "failed" } })
    local board = fake_board({})

    -- Expect the freeze to name the run, with no line that the working copy is behind
    local problem
    support.with_env("ROOT", root, function()
        support.with_env("PATH", `{root}/bin:{os.getenv("PATH")}`, function()
            problem = trunk.freeze_problem(root, "mine", board.open(), nil)
        end)
    end)
    eq(
        problem,
        "Trunk is red and `freeze_on_red` is set: the gate pipeline's run g1 failed at "
            .. `{tip:sub(1, 8)}. Land waits until a newer run of it passes. Only a card `
            .. "labelled `trunk-blocker` lands past the freeze."
    )
end)

test("the main checkout behind trunk is counted in commits and says dev vcs follow", function()
    -- Leave a checkout two commits behind its origin, then one
    local root = board_sandbox_support.sandbox()
    checkout_behind(root, { ["a.txt"] = "a\n" }, 2)
    eq(trunk.behind_line(root, "mine"), "main checkout: 2 commits behind trunk, run dev vcs follow")
    support.git(root, "merge", "-q", "--ff-only", "origin/master~1")
    eq(trunk.behind_line(root, "mine"), "main checkout: 1 commit behind trunk, run dev vcs follow")

    -- Expect no line once it holds trunk
    support.git(root, "merge", "-q", "--ff-only", "origin/master")
    eq(trunk.behind_line(root, "mine"), nil)
end)

test("the main checkout on the commit of the last ship is no warning", function()
    -- Leave a checkout one commit behind and record a ship onto its own commit
    local root, home = board_sandbox_support.sandbox()
    checkout_behind(root, { ["a.txt"] = "a\n" }, 1)
    local head = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):match("^%x+")
    local line, recorded, after
    support.with_env("XDG_STATE_HOME", `{home}/state`, function()
        line = trunk.behind_line(root, "mine")
        recorded = trunk.record_ship("mine", head)
        after = trunk.behind_line(root, "mine")
    end)

    -- Expect the line before the ship and none once it names the checkout's commit
    eq(line, "main checkout: 1 commit behind trunk, run dev vcs follow")
    eq(recorded, true)
    eq(after, nil)
end)

test("the main checkout line is left out when trunk cannot be read", function()
    -- Make a checkout with a commit and no origin
    local root = board_sandbox_support.sandbox()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "commit", "-q", "--allow-empty", "-m", "base")
    eq(trunk.behind_line(root, "mine"), nil)
end)

test("the main checkout behind a commit other than the last ship is still counted", function()
    -- Record a ship onto a commit the checkout is not on
    local root, home = board_sandbox_support.sandbox()
    local tip = checkout_behind(root, { ["a.txt"] = "a\n" }, 1)
    local line
    support.with_env("XDG_STATE_HOME", `{home}/state`, function()
        trunk.record_ship("mine", tip)
        line = trunk.behind_line(root, "mine")
    end)
    eq(line, "main checkout: 1 commit behind trunk, run dev vcs follow")
end)

test(
    "board status says when the main checkout is behind trunk, and not with no checkout",
    function()
        -- Run status in a sandbox with no checkout
        local root, home = board_sandbox_support.local_sandbox()
        eq(dev(root, home, { "board", "status" }), "backend: local\nboard: mine\n")

        -- Leave the sandbox one commit behind its origin
        checkout_behind(root, { ["a.txt"] = "a\n" }, 1)
        local out, code = dev(root, home, { "board", "status" })
        eq(code, 0, out)
        eq(
            out,
            "backend: local\nboard: mine\nmain checkout: 1 commit behind trunk, run dev vcs follow\n"
        )
    end
)

test("trunk report files one Ready card with the run, the range and the cards", function()
    -- Fail the newest run, with an interrupted run between it and the last green one
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "failed" },
        { run = "r2", commit = MID, status = "interrupted" },
        { run = "r1", commit = GREEN, status = "passed" },
    })

    -- Land one card inside the range, one before it, one that waits in Release and one epic
    local done, release = support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE
    local board = fake_board({
        { id = "aaaaaaaa-1", name = "In range", column = done, done = true, landed = IN_RANGE },
        { id = "bbbbbbbb-2", name = "Before", column = done, done = true, landed = BEFORE },
        { id = "cccccccc-3", name = "Waiting", column = release, landed = IN_RANGE },
        { id = "dddddddd-4", name = "No land note", column = done, done = true },
        {
            id = "ffffffff-5",
            name = "Epic",
            column = done,
            done = true,
            kind = core.Kind.EPIC,
            landed = IN_RANGE,
        },
    })
    local line = trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the card at the top of Ready with the run, the range and the two cards
    eq(line, "trunk: run r3 failed at bbbbbbbb, card card-1")
    local argv = board.added[1]
    eq(argv[1], "trunk run r3 failed at bbbbbbbb")
    eq(flag(argv, "--column"), support.COLUMN_NAME.READY)
    eq(flag(argv, "--size"), "2")
    eq(flag(argv, "--label"), core.TRUNK_BLOCKER)
    ok(table.find(argv, "--top"), "--top")
    local problem = flag(argv, "--problem")
    ok(problem:find("the range is aaaaaaaa..bbbbbbbb", 1, true), problem)
    ok(problem:find("aaaaaaaa In range, cccccccc Waiting.", 1, true), problem)
    eq(problem:find("Before", 1, true), nil)
    eq(problem:find("Epic", 1, true), nil)

    -- Expect each card in the range blocked by the new card and no other
    eq(board.linked, {
        { "aaaaaaaa-1", core.LinkKind.BLOCKED_BY, "card-1" },
        { "cccccccc-3", core.LinkKind.BLOCKED_BY, "card-1" },
    })
end)

test("trunk report files outcomes that its own checks rows prove", function()
    -- Fail the newest run and file the card through the fake board
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({})
    trunk_report(root, board.open, board.add, held_by_range)
    local argv = board.added[1]
    local outcomes = flags(argv, "--done-when")
    local rows = flags(argv, "--checks")

    -- Expect the cause note, lint and the suite, on the two bare rows
    eq(outcomes, {
        `The cause of run r2 is named in a note {core.JUDGEMENT}`,
        `Lint passes on the fix {core.CHECK_OPEN}dev --remote lint)`,
        `The suite passes on the fix {core.CHECK_OPEN}dev --remote test)`,
    })
    eq(rows, { "dev --remote lint", "dev --remote test" })

    -- Expect every outcome to name a row or the judgement, at most one judgement and no warning
    eq(core.unnamed_checks(outcomes, rows), {})
    ok(#core.judgement_outcomes(outcomes) <= 1, "at most one judgement")
    for _, outcome in ipairs(outcomes) do
        eq(core.outcome_warning(outcome), nil)
    end
end)

test("trunk report counts a card waiting in the gate column of a Pomb board", function()
    -- Fail the newest run on a board whose gate column is Landed
    local root, home = sandbox({ detail = board_sandbox_support.GATED_DETAIL })
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local waiting = { id = "cccccccc-3", name = "Waiting", column = "Landed", landed = IN_RANGE }
    local board = fake_board({ waiting })
    board_sandbox_support.sync(root)

    -- Open the board through open.open and read its cards from the fake
    local line
    support.with_env("HOME", home, function()
        support.with_env("DEV_BOARD_TOKEN", "pomb_SECRETtoken0123456789", function()
            line = trunk_report(root, function()
                local backend = assert(open.open({
                    backend = core.Backend.POMB,
                    name = "dotfiles",
                    root = root,
                    columns = {},
                }))
                for name, method in pairs(board.open()) do
                    if type(method) == "function" then
                        backend[name] = method
                    end
                end
                return backend
            end, board.add, held_by_range)
        end)
    end)

    -- Expect the card in the range and its verdict noted on it
    eq(line, "trunk: run r3 failed at bbbbbbbb, card card-1")
    ok(flag(board.added[1], "--problem"):find("cccccccc Waiting.", 1, true))
    eq(board.linked, { { "cccccccc-3", core.LinkKind.BLOCKED_BY, "card-1" } })
    eq(board.noted, {
        {
            id = "cccccccc-3",
            text = `dev-trunk: pipeline=trunk run=r3 from={GREEN} to={RED} verdict=failed`,
            kind = core.NoteKind.STATUS,
        },
    })
end)

---Write the record `ci ps RUN --json` prints for a failed run.
local function record_file(root, run, fields)
    assert(fs.write(`{root}/ci_run_{run}.json`, `\{"run":"{run}","status":"failed",{fields}}`))
end

---Count the times ci was asked for a run's record, which the placement check always reads once.
local function record_reads(root, run)
    local calls = board_sandbox_support.read(root, "ci_calls")
    local text = `ps {run} --json`
    local count, at = 0, 1
    while calls:find(text, at, true) do
        count += 1
        at = calls:find(text, at, true) + 1
    end
    return count
end

test("trunk report names the first bad commit that ci's record carries", function()
    -- Fail the newest run and give its record a first bad commit
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":"{MID}","no_first_bad":null`)
    local board = fake_board({})
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the card to name the whole commit
    local problem = flag(board.added[1], "--problem")
    ok(problem:find(`The ci bisect names {MID} as the first bad commit.`, 1, true), problem)
    eq(problem:find("no first bad commit", 1, true), nil)
    ok(board_sandbox_support.read(root, "ci_calls"):find("ps r2 --json", 1, true))
end)

test("trunk report names the reason ci gave for no first bad commit", function()
    -- Fail the newest run and give its record a reason in place of a commit
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":null,"no_first_bad":"no earlier passed run"`)
    local board = fake_board({})
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the reason in the card and no commit named
    local problem = flag(board.added[1], "--problem")
    ok(
        problem:find("The ci bisect found no first bad commit (no earlier passed run).", 1, true),
        problem
    )
    eq(problem:find("as the first bad commit", 1, true), nil)
end)

test("trunk report names no culprit while the bisect runs or when the record is unread", function()
    -- Fail the newest run while its record holds neither answer
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":null,"no_first_bad":null`)
    local board = fake_board({})
    local line = trunk_report(root, board.open, board.add, held_by_range)

    -- Expect a card with no bisect sentence
    eq(line, "trunk: run r2 failed at bbbbbbbb, card card-1")
    eq(flag(board.added[1], "--problem"):find("bisect", 1, true), nil)

    -- Expect the same when ci has no record to print
    assert(fs.remove(`{root}/ci_run_r2.json`))
    board = fake_board({})
    line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 failed at bbbbbbbb, card card-1")
    eq(flag(board.added[1], "--problem"):find("bisect", 1, true), nil)
end)

test("trunk report takes a pipeline's newest run from the runs that follow no other", function()
    -- Pass a bisect probe and a rerun that sit newer than the failed run
    local root = board_sandbox_support.sandbox()
    local bisect = `\{"run":"r2","kind":"bisect"}`
    local rerun = `\{"run":"r2","kind":"rerun","cause":"scp: Connection closed"}`
    runs_file(root, "trunk", {
        { run = "p2", commit = GREEN, status = "passed", follow = rerun },
        { run = "p1", commit = MID, status = "passed", follow = bisect },
        { run = "r2", commit = RED, status = "failed" },
    })

    -- Expect the failed run to be the verdict
    local board = fake_board({})
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 failed at bbbbbbbb, card card-1")

    -- Fail a probe newer than a passed run and expect no verdict at all
    runs_file(root, "trunk", {
        { run = "p1", commit = MID, status = "failed", follow = bisect },
        { run = "g1", commit = GREEN, status = "passed" },
    })
    board = fake_board({})
    eq(trunk_report(root, board.open, board.add, held_by_range), nil)
    eq(board.added, {})
end)

test("trunk report reads a same-commit rerun as ci lists it and gives no verdict", function()
    -- List the failed run and its rerun as ci printed them for a real setup failure
    local REAL_RERUN_LIST = table.concat({
        '{"protocol":140,"runs":[',
        '{"run":"7a3200","age_secs":4199,"repo":"game","source":"pushed@1d53a67bad24",',
        '"commit":"1d53a67bad24684b31a447b736e8e80d9ca00e2a","pipeline":"platform","kind":"run",',
        '"created_by":"hub/gerrit","trigger":"trunk",',
        '"follow":{"run":"c77301","kind":"rerun","cause":"a setup failure before the first step"},',
        '"status":"passed","created_at":1798653284,"jobs":[',
        '{"job":"test-platforms:freebsd-15-rust:2","name":"test-platforms",',
        '"target":"freebsd-15-rust","shape":"medium","state":"passed","exit_code":0}]},',
        '{"run":"c77301","age_secs":9654,"repo":"game","source":"pushed@1d53a67bad24",',
        '"commit":"1d53a67bad24684b31a447b736e8e80d9ca00e2a","pipeline":"platform","kind":"run",',
        '"created_by":"hub/gerrit","trigger":"trunk","follow":null,"status":"failed",',
        '"created_at":1798647829,"jobs":[',
        '{"job":"test-platforms:linux-rust:1","name":"test-platforms",',
        '"target":"linux-rust","shape":"medium","state":"passed","exit_code":0},',
        '{"job":"test-platforms:freebsd-15-rust:2","name":"test-platforms",',
        '"target":"freebsd-15-rust","shape":"medium","state":"failed","exit_code":91}]}]}',
    })
    local root = board_sandbox_support.sandbox()
    assert(fs.write(root .. "/ci_trunk.json", REAL_RERUN_LIST))
    local setup_job = '{"job":"test-platforms:freebsd-15-rust:2","state":"failed","exit_code":91,'
        .. '"cause":"setup_failed","started_at":1798653080,"steps":[]}'
    record_file(root, "c77301", `"jobs":[{setup_job}]`)

    -- Expect the rerun to clear the failed run, so nothing is filed
    local board = fake_board({})
    eq(trunk_report(root, board.open, board.add, held_by_range), nil)
    eq(board.added, {})

    -- Record the failed job as ci prints a test that failed inside a step and expect the rerun to
    -- leave the failed run standing
    local step_job = '{"job":"test-platforms:freebsd-15-rust:2","state":"failed","exit_code":1,'
        .. '"cause":null,"started_at":1798640708,"steps":[{"step":1,"state":"failed","exit_code":100}]}'
    record_file(root, "c77301", `"jobs":[{step_job}]`)
    board = fake_board({})
    ok(trunk_report(root, board.open, board.add, held_by_range), "expected a verdict")
    eq(#board.added, 1)

    -- Read the same list with the follow link of a bisect probe and expect the failed run to stand
    record_file(root, "c77301", `"jobs":[{setup_job}]`)
    local probe = (REAL_RERUN_LIST:gsub('"kind":"rerun"', '"kind":"bisect"'))
    assert(fs.write(root .. "/ci_trunk.json", probe))
    board = fake_board({})
    ok(trunk_report(root, board.open, board.add, held_by_range), "expected a verdict")
    eq(#board.added, 1)
end)

test("trunk report skips local runs listed ahead of a pushed run", function()
    -- List a clean and a dirty local run, as a check row and `dev --remote` leave them
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "l2", status = "failed", source = "local(dirty)@4a0e7bdf16a7" },
        { run = "l1", status = "passed", source = "local@80db27e19c7b" },
        { run = "r2", commit = RED, status = "failed" },
    })

    -- Expect the pushed run to be the verdict
    local board = fake_board({})
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 failed at bbbbbbbb, card card-1")

    -- Pass the pushed run and expect no verdict to report
    runs_file(root, "trunk", {
        { run = "l2", status = "failed", source = "local(dirty)@4a0e7bdf16a7" },
        { run = "g1", commit = GREEN, status = "passed" },
    })
    board = fake_board({})
    eq(trunk_report(root, board.open, board.add, held_by_range), nil)
    eq(board.added, {})
end)

test("trunk report gives no verdict for a list of only local runs", function()
    -- List local runs alone
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "l2", status = "failed", source = "local(dirty)@4a0e7bdf16a7" },
        { run = "l1", status = "passed", source = "local@80db27e19c7b" },
    })

    -- Expect no verdict and no unreadable line
    local board = fake_board({})
    eq(trunk_report(root, board.open, board.add, held_by_range), nil)
    eq(board.added, {})
end)

test("trunk report reads a pushed run with no commit as unreadable", function()
    -- List a pushed run that lacks its commit ahead of a passed one
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "p2", status = "failed", source = "pushed@abcdef012345" },
        { run = "g1", commit = GREEN, status = "passed" },
    })

    -- Expect the unreadable line, and the same for a run with no source at all
    local board = fake_board({})
    local unknown = "trunk: verdict unknown, ci could not be read"
    eq(trunk_report(root, board.open, board.add, held_by_range), unknown)
    assert(fs.write(root .. "/ci_trunk.json", '{"runs":[{"run":"p2","status":"failed"}]}'))
    eq(trunk_report(root, board.open, board.add, held_by_range), unknown)
end)

test("trunk report starts the range at a green run that follows no other", function()
    -- Put a passed bisect probe between the failed run and the green one
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "failed" },
        {
            run = "p1",
            commit = MID,
            status = "passed",
            follow = `\{"run":"r3","kind":"bisect"}`,
        },
        { run = "g1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({})
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the range to start at the green run and not at the probe
    local problem = flag(board.added[1], "--problem")
    ok(problem:find("The last green run was g1 at aaaaaaaa", 1, true), problem)
end)

local PASSED_JOB = support.CI_JOB.PASSED
local REFUSED_JOB = support.CI_JOB.REFUSED
local FAILED_JOB = support.CI_JOB.FAILED
local STARTED_REFUSED_JOB = support.CI_JOB.STARTED_REFUSED

---Write the record of a failed run whose jobs are the given ones.
local function jobs_file(root, run, jobs)
    record_file(root, run, `"follow":null,"jobs":[{table.concat(jobs, ",")}]`)
end

test("trunk report skips a run whose failed jobs all failed at placement", function()
    -- Fail the newest run at placement beside a passed job, with a green run behind it
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "g1", commit = GREEN, status = "passed" },
    })
    jobs_file(root, "r2", { PASSED_JOB, REFUSED_JOB })
    local board = fake_board({})

    -- Expect the run named with its cause, and no card filed
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 skipped, no failed job started (cannot_run), so it reads unknown")
    eq(board.added, {})
end)

test("trunk report falls back to the newest run that ran", function()
    -- Refuse the newest run at placement and fail the one behind it for real
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "failed" },
        { run = "r2", commit = MID, status = "failed" },
        { run = "g1", commit = GREEN, status = "passed" },
    })
    jobs_file(root, "r3", { REFUSED_JOB })
    jobs_file(root, "r2", { FAILED_JOB })
    local board = fake_board({})

    -- Expect the older failure to be the verdict, with the skipped run named after it
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(
        line,
        "trunk: run r2 failed at dddddddd, card card-1\n"
            .. "trunk: run r3 skipped, no failed job started (cannot_run), so it reads unknown"
    )
    eq(board.added[1][1], "trunk run r2 failed at dddddddd")
end)

test("trunk report reads a pipeline as unknown when no run of it ran", function()
    -- Refuse every run the pipeline has at placement
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = MID, status = "failed" },
    })
    jobs_file(root, "r2", { REFUSED_JOB })
    jobs_file(root, "r1", { REFUSED_JOB })
    local board = fake_board({})

    -- Expect both runs named, and no card filed
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(
        line,
        "trunk: run r2 skipped, no failed job started (cannot_run), so it reads unknown\n"
            .. "trunk: run r1 skipped, no failed job started (cannot_run), so it reads unknown"
    )
    eq(board.added, {})
end)

test("trunk report keeps a run red when one failed job started or failed for real", function()
    -- Fail a job for real beside a placement refusal
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    jobs_file(root, "r2", { REFUSED_JOB, FAILED_JOB })
    local board = fake_board({})
    eq(
        trunk_report(root, board.open, board.add, held_by_range),
        "trunk: run r2 failed at bbbbbbbb, card card-1"
    )

    -- Expect the same when the refused job carries a start time
    jobs_file(root, "r2", { STARTED_REFUSED_JOB })
    board = fake_board({})
    eq(
        trunk_report(root, board.open, board.add, held_by_range),
        "trunk: run r2 failed at bbbbbbbb, card card-1"
    )
end)

test("trunk report skips a run for each cause ci gives a job it could not place", function()
    for _, cause in ipairs({
        "cannot_run",
        "machine_down",
        "hub_upgraded",
        "queue_timed_out",
        "left_queue",
        "agent_unavailable",
    }) do
        -- Fail the only run at placement with the cause
        local root = board_sandbox_support.sandbox()
        runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
        jobs_file(root, "r2", { support.unstarted_job(cause) })
        local board = fake_board({})

        -- Expect the run skipped with that cause and no card filed
        local line = trunk_report(root, board.open, board.add, held_by_range)
        eq(line, `trunk: run r2 skipped, no failed job started ({cause}), so it reads unknown`)
        eq(board.added, {})
    end
end)

test("trunk report keeps a run red when an unstarted job failed for another cause", function()
    -- Fail a job that never started with a cause that is no placement refusal
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    jobs_file(root, "r2", { support.unstarted_job("job_timed_out") })
    local board = fake_board({})

    -- Expect the run to stay red
    eq(
        trunk_report(root, board.open, board.add, held_by_range),
        "trunk: run r2 failed at bbbbbbbb, card card-1"
    )
end)

test("trunk report keeps a run red when its record has no failed job or cannot be read", function()
    -- Record a failed run whose jobs all passed
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    jobs_file(root, "r2", { PASSED_JOB })
    local board = fake_board({})
    eq(
        trunk_report(root, board.open, board.add, held_by_range),
        "trunk: run r2 failed at bbbbbbbb, card card-1"
    )

    -- Expect the same when ci has no record to print
    assert(fs.remove(`{root}/ci_run_r2.json`))
    board = fake_board({})
    eq(
        trunk_report(root, board.open, board.add, held_by_range),
        "trunk: run r2 failed at bbbbbbbb, card card-1"
    )
end)

---The card a failed run r2 already has, with the fields a test sets.
local function red_card(fields)
    local card = {
        id = "eeeeeeee-9",
        name = "trunk run r2 failed at bbbbbbbb",
        column = support.COLUMN_NAME.READY,
    }
    for key, value in pairs(fields or {}) do
        card[key] = value
    end
    return card
end

test("trunk report reads no record for a card that already names a culprit", function()
    -- Fail the newest run and give its card a Problem that names the first bad commit
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":"{MID}","no_first_bad":null`)
    local board = fake_board({
        red_card({ description = `The ci bisect names {MID} as the first bad commit.` }),
    })
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect no card filed, no note and no read of the run's record beyond the placement check
    eq(board.added, {})
    eq(board.noted, {})
    eq(record_reads(root, "r2"), 1)
end)

test("trunk report notes the first bad commit on a card filed before ci had it", function()
    -- Give the run a card that names no culprit and a record that now holds one
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":"{MID}","no_first_bad":null`)
    local board = fake_board({ red_card({ description = "The run failed." }) })
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect one note with the commit and no new card
    eq(board.added, {})
    eq(board.noted, {
        {
            id = "eeeeeeee-9",
            text = `Late answer from ci. The ci bisect names {MID} as the first bad commit.`,
            kind = core.NoteKind.STATUS,
        },
    })

    -- Expect the reason in place of a commit when ci found none
    record_file(root, "r2", `"follow":null,"first_bad":null,"no_first_bad":"no earlier passed run"`)
    board = fake_board({ red_card() })
    trunk_report(root, board.open, board.add, held_by_range)
    eq(
        board.noted[1].text,
        "Late answer from ci. The ci bisect found no first bad commit (no earlier passed run)."
    )
end)

test("trunk report adds no note while the bisect runs or when the record is unread", function()
    -- Leave the record without an answer
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":null,"no_first_bad":null`)
    local board = fake_board({ red_card() })
    trunk_report(root, board.open, board.add, held_by_range)
    eq(board.noted, {})

    -- Expect the same when ci has no record to print
    assert(fs.remove(`{root}/ci_run_r2.json`))
    trunk_report(root, board.open, board.add, held_by_range)
    eq(board.noted, {})
end)

---Run the verdict against a red card and an answered record, and say whether it read the record.
local function late_run(fields)
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r2", commit = RED, status = "failed" } })
    record_file(root, "r2", `"follow":null,"first_bad":"{MID}","no_first_bad":null`)
    local board = fake_board({ red_card(fields) })
    trunk_report(root, board.open, board.add, held_by_range)
    return board, record_reads(root, "r2") > 1
end

test("trunk report adds no second note to a card that already got the late note", function()
    -- Give the card the late note and ci an answer
    local late = `Late answer from ci. The ci bisect names {MID} as the first bad commit.`
    local board, read = late_run({ notes = { { body = late } } })

    -- Expect no note and no read of the run's record
    eq(board.noted, {})
    eq(read, false)
end)

test("trunk report adds no note to a card in a finished column", function()
    -- Finish the card while ci has an answer
    local board, read = late_run({ done = true })

    -- Expect no note and no read of the run's record
    eq(board.noted, {})
    eq(read, false)
end)

test("trunk report adds no note when the card's notes cannot be read", function()
    -- Make the notes unreadable while ci has an answer
    local board, read = late_run({ notes_fail = true })

    -- Expect no note, so a failed read never repeats the late note
    eq(board.noted, {})
    eq(read, false)
end)

test("trunk report names no range when no green run is among the runs it read", function()
    -- Fail the only run the pipeline has
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r1", commit = RED, status = "failed" } })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
    })
    local line = trunk_report(root, board.open, board.add, held_by_range)

    -- Expect a card that says the range is unknown and no card read or linked
    eq(line, "trunk: run r1 failed at bbbbbbbb, card card-1")
    local problem = flag(board.added[1], "--problem")
    ok(problem:find("the range is unknown", 1, true), problem)
    eq(board.linked, {})
    eq(board.read, {})
end)

test("trunk report files and links nothing again once the range is linked", function()
    -- Give the failed run a card that already blocks a card
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
        {
            id = "eeeeeeee-9",
            name = "trunk run r2 failed at bbbbbbbb",
            column = support.COLUMN_NAME.READY,
        },
    }, { ["eeeeeeee-9"] = { { kind = core.LinkKind.BLOCKS, id = "aaaaaaaa-1" } } })

    -- Expect the same card named, no add or link, and the red card's notes then the range read
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 failed at bbbbbbbb, card eeeeeeee")
    eq(board.added, {})
    eq(board.linked, {})
    eq(board.read, { "eeeeeeee-9", "aaaaaaaa-1" })
end)

test("trunk report links the range of a card whose first link attempt failed", function()
    -- Give the failed run a card that blocks nothing yet
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
        {
            id = "eeeeeeee-9",
            name = "trunk run r2 failed at bbbbbbbb",
            column = support.COLUMN_NAME.READY,
        },
    })

    -- Expect the card linked and still no second card
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(line, "trunk: run r2 failed at bbbbbbbb, card eeeeeeee")
    eq(board.added, {})
    eq(board.linked, { { "aaaaaaaa-1", core.LinkKind.BLOCKED_BY, "eeeeeeee-9" } })
end)

test("trunk report names the card it could not link", function()
    -- Refuse every link
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
    })
    board.refuse_links = "Pomb said no."

    -- Expect the card named with the reason
    local line = trunk_report(root, board.open, board.add, held_by_range)
    eq(
        line,
        "trunk: run r2 failed at bbbbbbbb, card card-1, card aaaaaaaa was not linked: Pomb said no."
    )
end)

test("trunk report links the cards after one the board refused", function()
    -- Refuse the link of the first card only
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local done = support.COLUMN_NAME.DONE
    local board = fake_board({
        { id = "aaaaaaaa-1", name = "First", column = done, done = true, landed = IN_RANGE },
        { id = "bbbbbbbb-2", name = "Second", column = done, done = true, landed = IN_RANGE },
    })
    local refusing = board.open()
    local link = refusing.link
    function refusing.link(self, id, kind, other)
        if id == "aaaaaaaa-1" then
            return nil, "Pomb said no."
        end
        return link(self, id, kind, other)
    end

    -- Expect the second card linked and the first named
    local line = trunk_report(root, function()
        return refusing
    end, board.add, held_by_range)
    eq(
        line,
        "trunk: run r2 failed at bbbbbbbb, card card-1, card aaaaaaaa was not linked: Pomb said no."
    )
    eq(board.linked, { { "bbbbbbbb-2", core.LinkKind.BLOCKED_BY, "card-1" } })
end)

test("trunk report links no card when the failed commit is not in the local repo", function()
    -- Hold nothing, as a checkout that never fetched the commit does
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
    })
    local line = trunk_report(root, board.open, board.add, function()
        return nil
    end)

    -- Expect a card that says why it links nothing
    eq(line, "trunk: run r2 failed at bbbbbbbb, card card-1")
    local problem = flag(board.added[1], "--problem")
    ok(problem:find("The failed commit is not in the local repo", 1, true), problem)
    eq(problem:find("No card landed in the range", 1, true), nil)
    eq(board.linked, {})
end)

test("trunk report reads a Done card that has no entered time", function()
    -- Give the board a list of entered times that lacks the card
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed", created_at = 100000 },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "Unknown",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
    })
    board.done_at = {}

    -- Expect the card read and linked
    trunk_report(root, board.open, board.add, held_by_range)
    eq(board.linked, { { "aaaaaaaa-1", core.LinkKind.BLOCKED_BY, "card-1" } })
end)

---Make the board of a range with one landed card inside it, one before it and one waiting.
local function ranged_board()
    local done, release = support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE
    return fake_board({
        { id = "aaaaaaaa-1", name = "In range", column = done, done = true, landed = IN_RANGE },
        { id = "bbbbbbbb-2", name = "Before", column = done, done = true, landed = BEFORE },
        { id = "cccccccc-3", name = "Waiting", column = release, landed = IN_RANGE },
    })
end

test("trunk report notes a failed run's verdict once on each card in its range", function()
    -- Fail the newest run, with a green run before it
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = ranged_board()
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect one note naming the pipeline, run, range and verdict on each card in the range only
    local text = `dev-trunk: pipeline=trunk run=r2 from={GREEN} to={RED} verdict=failed`
    eq(board.noted, {
        { id = "aaaaaaaa-1", text = text, kind = core.NoteKind.STATUS },
        { id = "cccccccc-3", text = text, kind = core.NoteKind.STATUS },
    })

    -- Expect a second verdict on the same runs to write nothing new
    trunk_report(root, board.open, board.add, held_by_range)
    eq(#board.noted, 2)
end)

test("trunk report notes a passed run's verdict from the green run before it", function()
    -- Pass the newest run, with an older green run and a failed run between them
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "passed" },
        { run = "r2", commit = MID, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = ranged_board()
    local line = trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the note on the cards in the range, no card filed and nothing to print
    local text = `dev-trunk: pipeline=trunk run=r3 from={GREEN} to={RED} verdict=passed`
    eq(board.noted, {
        { id = "aaaaaaaa-1", text = text, kind = core.NoteKind.STATUS },
        { id = "cccccccc-3", text = text, kind = core.NoteKind.STATUS },
    })
    eq(line, nil)
    eq(board.added, {})
    eq(board.linked, {})

    -- Expect a rerun to write nothing new
    trunk_report(root, board.open, board.add, held_by_range)
    eq(#board.noted, 2)
end)

test("trunk report notes a later run on a card that holds the note of an earlier one", function()
    -- Give the card the note of run r2, then pass a newer run r3 over the same range
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r3", commit = RED, status = "passed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = ranged_board()
    local earlier = `dev-trunk: pipeline=trunk run=r2 from={GREEN} to={MID} verdict=failed`
    board.noted[1] = { id = "aaaaaaaa-1", text = earlier }
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the new run noted on both cards
    eq(#board.noted, 3)
    eq(board.noted[2].id, "aaaaaaaa-1")
    ok(board.noted[2].text:find("run=r3 ", 1, true), board.noted[2].text)
    eq(board.noted[3].id, "cccccccc-3")
    ok(board.noted[3].text:find("run=r3 ", 1, true), board.noted[3].text)
end)

test("trunk report notes the cards after one whose note the board refused", function()
    -- Refuse the note of the first card in the range
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = ranged_board()
    local backend = board.open()
    local note = backend.note
    function backend.note(self, id, text, fence, opts)
        if id == "aaaaaaaa-1" then
            return nil, "refused"
        end
        return note(self, id, text, fence, opts)
    end
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the second card noted
    eq(#board.noted, 1)
    eq(board.noted[1].id, "cccccccc-3")
end)

test("trunk report notes no verdict when no green run starts the range", function()
    -- Pass and fail pipelines that have no earlier green run
    local root = board_sandbox_support.sandbox()
    assert(fs.write(
        `{root}/ci_pipelines`,
        table.concat({
            pipeline_json("soak", { nightly = true }),
            pipeline_json("trunk", { trunk = true }),
            "",
        }, "\n")
    ))
    runs_file(root, "soak", { { run = "s1", commit = RED, status = "passed" } })
    runs_file(root, "trunk", { { run = "t1", commit = RED, status = "failed" } })
    local board = ranged_board()
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect no note
    eq(board.noted, {})
end)

test("trunk report notes no verdict when the run's commit is not in the local repo", function()
    -- Hold nothing, as a checkout that never fetched the commit does
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "passed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local board = ranged_board()
    trunk_report(root, board.open, board.add, function()
        return nil
    end)

    -- Expect no note and no board read
    eq(board.noted, {})
    eq(board.read, {})
end)

test("trunk report reads the range once for fifty landed cards of a failed run", function()
    -- Land fifty cards, half inside the range and half before it
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local cards = {}
    for i = 1, 50 do
        cards[i] = {
            id = `{string.format("%08x", i)}-{i}`,
            name = `Card {i}`,
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = if i % 2 == 0 then IN_RANGE else BEFORE,
        }
    end
    local board = fake_board(cards)
    local reader = counting_range()
    trunk_report(root, board.open, board.add, reader.read)

    -- Expect one range read, and a name for each of the twenty-five cards in the range only
    eq(reader.calls, 1)
    local problem = flag(board.added[1], "--problem")
    ok(problem:find("Card 2,", 1, true), problem)
    ok(problem:find("Card 50.", 1, true), problem)
    eq(problem:find("Card 1,", 1, true), nil)
    eq(problem:find("Card 49", 1, true), nil)
end)

test("trunk report reads no range for a green run with no earlier green run", function()
    -- Pass the only run and land a card
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", { { run = "r1", commit = RED, status = "passed" } })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "In range",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = IN_RANGE,
        },
    })
    local reader = counting_range()

    -- Expect no line, no card, no range read and no board read
    eq(trunk_report(root, board.open, board.add, reader.read), nil)
    eq(reader.calls, 0)
    eq(board.added, {})
    eq(board.read, {})
end)

test("trunk report leaves the range open at its start when the green commit is unknown", function()
    -- Fail a run whose last green commit the repo lacks
    local root = board_sandbox_support.sandbox()
    local unknown = string.rep("e", 40)
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = unknown, status = "passed" },
    })
    local board = fake_board({
        {
            id = "aaaaaaaa-1",
            name = "Old",
            column = support.COLUMN_NAME.DONE,
            done = true,
            landed = BEFORE,
        },
    })
    trunk_report(root, board.open, board.add, held_by_range)

    -- Expect the card named, as the whole history of the failed commit is the range
    local problem = flag(board.added[1], "--problem")
    ok(problem:find("aaaaaaaa Old.", 1, true), problem)
end)

local RANGE_SCRIPT = table.concat({
    'local trunk = require("@dev/board/trunk")',
    'local os = require("@dev/os")',
    "local landed = {}",
    'for id in os.getenv("LANDED"):gmatch("%x+") do',
    "    landed[#landed + 1] = id",
    "end",
    "local reads = 0",
    "local backend = { stages = { ready = 'Ready', release = 'Release' } }",
    "function backend.cards()",
    "    local listed = {}",
    "    for i = 1, #landed do",
    "        listed[i] = { id = `card{i}-x`, name = `Card {i}`, column = 'Done', done = true }",
    "    end",
    "    return listed",
    "end",
    "function backend.comments(_, id)",
    "    reads += 1",
    "    local at = landed[tonumber(id:match('%d+'))]",
    "    return { { body = `Landed commit {at} (change x) on trunk, run by n.` } }",
    "end",
    "function backend.card(_, id) return { id = id, description = '' } end",
    "function backend.note() return true end",
    "function backend.links() return {} end",
    "function backend.link() return true end",
    "local line = trunk.report(os.getenv('ROOT'), 'mine', function() return backend end,",
    "    function() return { output = 'card-1' } end)",
    "print(`reads={reads} {line}`)",
    "",
}, "\n")

---Make a repo of six commits in a sandbox root, as git or as jj, and list the commit ids.
local function repo_of_six(root, kind)
    local quiet = { stdout = "null", stderr = "null" }
    local ids = {}
    if kind == "git" then
        eq(os.run({ "git", "init", "-q", "-b", "main", root }, quiet), 0)
    else
        eq(os.run({ "jj", "git", "init", root }, quiet), 0)
    end
    for i = 1, 6 do
        assert(fs.write(`{root}/chain{i}.txt`, `{i}\n`))
        if kind == "git" then
            eq(os.run({ "git", "-C", root, "add", "-A" }, quiet), 0)
            local commit = {
                "git",
                "-C",
                root,
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "-m",
                `feat: {i}`,
            }
            eq(os.run(commit, quiet), 0)
            ids[i] = (os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", ""))
        else
            eq(os.run({ "jj", "-R", root, "commit", "-m", `feat: {i}` }, quiet), 0)
            local argv = { "jj", "-R", root, "log", "-r", "@-", "--no-graph", "-T", "commit_id" }
            ids[i] = (os.capture(argv))
        end
    end
    return ids
end

---Run the trunk report of a failed run over four landed cards at -vv and count its range reads.
local function range_spawns(kind)
    -- Fail the sixth commit after a green second one, with three cards between and one before
    local root = board_sandbox_support.sandbox()
    local ids = repo_of_six(root, kind)
    runs_file(root, "trunk", {
        { run = "r2", commit = ids[6], status = "failed" },
        { run = "r1", commit = ids[2], status = "passed" },
    })
    local script = `{support.tempdir()}/range.luau`
    assert(fs.write(script, RANGE_SCRIPT))

    -- Run the report with every spawn logged
    local env = {
        ROOT = root,
        PATH = `{root}/bin:{os.getenv("PATH")}`,
        LANDED = table.concat({ ids[1], ids[3], ids[4], ids[5] }, " "),
        CI = "",
        DEV_REMOTE = "0",
        XDG_CONFIG_HOME = support.tempdir(),
    }
    local out = os.capture({ support.DEV, "-vv", "-l", script }, {
        cwd = root,
        stderr = "stdout",
        env = env,
    })

    -- Count the finished spawns that read a range of commits, each logged once with its exit code
    local reads = 0
    for line in out:gmatch("[^\n]+") do
        local ended = line:find(": exit ", 1, true)
        if ended and line:find(if kind == "git" then "rev-list" else "::(", 1, true) then
            reads += 1
        end
    end
    return reads, out
end

for _, kind in ipairs({ "git", "jj" }) do
    if kind == "git" or os.which("jj") then
        test(`trunk report starts one {kind} process for the range of four landed cards`, function()
            -- Expect one range spawn and a read of every landed card's notes
            local reads, out = range_spawns(kind)
            eq(reads, 1, out)
            ok(out:find("reads=4 trunk: run r2 failed", 1, true), out)
        end)
    end
end

test("trunk report files a card for the red pipeline and none for the green one", function()
    -- List two trigger pipelines, one red and one green
    local root = board_sandbox_support.sandbox()
    assert(fs.write(
        `{root}/ci_pipelines`,
        table.concat({
            pipeline_json("soak", { nightly = true }),
            pipeline_json("trunk", { trunk = true }),
            "",
        }, "\n")
    ))
    runs_file(root, "soak", { { run = "s1", commit = RED, status = "passed" } })
    runs_file(root, "trunk", { { run = "t1", commit = RED, status = "failed" } })
    local board = fake_board({})

    -- Expect a line and a card for the red one only
    local line = trunk_report(root, board.open, board.add)
    eq(line, "trunk: run t1 failed at bbbbbbbb, card card-1")
    eq(#board.added, 1)
end)

test("trunk report files the card of a failed run through the local board", function()
    -- Open a real local board with one card waiting in Release and fail a run
    local root, home = board_sandbox_support.local_sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local backend = require("@dev/board/localboard").new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })
    local waiting = assert(backend:add("Waiting", support.COLUMN_NAME.RELEASE, {}))
    assert(backend:note(waiting.id, `Landed commit {IN_RANGE} (change x) on trunk, run by n.`))

    -- Report the run with the real board command filing the card
    local board = require("@dev/cmd/board")
    local line = trunk_report(root, function()
        return backend
    end, board.file_by_dev, held_by_range)

    -- Expect the card filed, then the board to hold the link in both directions
    local filed = assert(line:match("card (%x+)$"), line)
    local links = assert(backend:links(waiting.id))
    eq(#links, 1)
    eq(links[1].kind, core.LinkKind.BLOCKED_BY)
    eq(links[1].id:sub(1, #filed), filed)
    local back = assert(backend:links(links[1].id))
    eq(back[1].kind, core.LinkKind.BLOCKS)
    eq(back[1].id, waiting.id)
end)

test("a red trunk run files its card under a name that is not a lead", function()
    -- Open a real local board and fail a run
    local root, home = board_sandbox_support.local_sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed" },
    })
    local backend = require("@dev/board/localboard").new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })

    -- Report the run as an implementer, then try the same words by hand
    local board = require("@dev/cmd/board")
    local line, by_hand
    board_support.as_agent("dev/implementer/55bfb17f", function()
        line = trunk_report(root, function()
            return backend
        end, board.file_by_dev, held_by_range)
        by_hand = board.run("add", { "By hand", "--label", core.TRUNK_BLOCKER }, backend)
    end)

    -- Expect the run's card filed with the label and no note, and the hand-made one refused
    local filed = assert(line:match("card (%x+)$"), line)
    local found = {}
    for _, card in ipairs(assert(backend:cards())) do
        if card.name == "By hand" or card.id:sub(1, #filed) == filed then
            found[#found + 1] = card
        end
    end
    eq(#found, 1)
    eq(found[1].id:sub(1, #filed), filed)
    eq(found[1].labels, { core.TRUNK_BLOCKER })
    eq(#assert(backend:comments(found[1].id)), 0)
    eq(by_hand.code, 1)
end)

---Read what the trunk verdict reads from a board: the land commit and the comment count of a card
---with a land note and one without.
local function verdict_reads(backend, landed_id, bare_id)
    local landed = assert(backend:comments(landed_id))
    local bare = assert(backend:comments(bare_id))
    return {
        landed_commit = land.landed_commit(landed),
        landed_count = #landed,
        bare_commit = land.landed_commit(bare),
        bare_count = #bare,
    }
end

test("the fake board answers comments as the real local board does", function()
    -- Add a Done card with a land note and one without to a real local board
    local _, home = board_sandbox_support.local_sandbox()
    local real = require("@dev/board/localboard").new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })
    local done = support.COLUMN_NAME.DONE
    local noted = assert(real:add("Noted", done, {}))
    local bare = assert(real:add("Bare", done, {}))
    assert(real:note(noted.id, `Landed commit {IN_RANGE} (change x) on trunk, run by n.`))

    -- Give the fake the same two cards
    local board = fake_board({
        { id = "aaaaaaaa-1", name = "Noted", column = done, done = true, landed = IN_RANGE },
        { id = "bbbbbbbb-2", name = "Bare", column = done, done = true },
    })
    local fake = board.open()

    -- Expect the verdict's reads to give the same answers on both
    local real_reads = verdict_reads(real, noted.id, bare.id)
    local fake_reads = verdict_reads(fake, "aaaaaaaa-1", "bbbbbbbb-2")
    eq(fake_reads, real_reads)
    eq(real_reads.landed_commit, IN_RANGE)
    eq(real_reads.landed_count, 1)
    eq(real_reads.bare_commit, nil)
    eq(real_reads.bare_count, 0)
end)

test("a free-form note opening with Landed change does not hide the land commit", function()
    -- Post a runner's status note after dev board land's own note
    local _, home = board_sandbox_support.local_sandbox()
    local backend = require("@dev/board/localboard").new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })
    local card = assert(backend:add("Landed", support.COLUMN_NAME.RELEASE, {}))
    assert(backend:note(card.id, `Landed commit {IN_RANGE} (change x) on trunk, run by n.`))
    assert(backend:note(card.id, "Landed change snksspqxmutq as commit 371eb6b995c6"))

    -- Expect the land note's commit to be read through the runner's note
    eq(land.landed_commit(assert(backend:comments(card.id))), IN_RANGE)
end)

test("the land note written when trunk could not be read still names no commit", function()
    -- Write the note dev board land leaves when it could not read trunk after the land
    local done_note = land.unreadable_note("snksspqxmutq", "dev/implementer/ebd04a08", IN_RANGE)

    -- Expect it to stop the search over an older land note
    eq(
        land.landed_commit({
            { body = `Landed commit {BEFORE} (change x) on trunk, run by n.` },
            { body = done_note },
        }),
        nil
    )
end)

test("trunk report reads no card that finished before the last green run began", function()
    -- Fail a run whose green run began at 100000
    local root = board_sandbox_support.sandbox()
    runs_file(root, "trunk", {
        { run = "r2", commit = RED, status = "failed" },
        { run = "r1", commit = GREEN, status = "passed", created_at = 100000 },
    })
    local done = support.COLUMN_NAME.DONE
    local board = fake_board({
        { id = "aaaaaaaa-1", name = "Old", column = done, done = true, landed = IN_RANGE },
        { id = "bbbbbbbb-2", name = "New", column = done, done = true, landed = IN_RANGE },
    })
    board.done_at = { ["aaaaaaaa-1"] = 1000, ["bbbbbbbb-2"] = 99999 }
    local guarded = board.open()
    function guarded.dwell()
        error("the trunk range must not read the history of every card")
    end

    -- Expect only the card done after it to be read and linked
    trunk_report(root, function()
        return guarded
    end, board.add, held_by_range)
    eq(board.read, { "bbbbbbbb-2" })
    eq(board.linked, { { "bbbbbbbb-2", core.LinkKind.BLOCKED_BY, "card-1" } })
end)

test("status prints nothing about trunk on a machine without ci", function()
    -- Hide ci from the command's PATH
    local root, home = board_sandbox_support.local_sandbox()
    local out, code = dev(root, home, { "board", "status" }, { env = { PATH = root .. "/none" } })

    -- Expect only the usual lines
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\n")
end)

-- Seed a local board with cards, each a number, a column and optionally a kind and an epic number
local function epic_board(cards)
    local root, home = board_sandbox_support.local_sandbox()
    local tracked = root .. "/.dev/board.json"
    local path = if fs.exists(tracked) then tracked else support.board_file(home, "mine")
    support.drop_turn_card(path)
    local doc = assert(json.decode(assert(fs.read(path))))
    local columns = {}
    for _, column in ipairs(doc.columns) do
        columns[column.name] = column.id
    end
    local function id_of(number)
        return string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", number)
    end
    for _, card in ipairs(cards) do
        local links = {}
        if card.epic then
            links[1] = { kind = core.LinkKind.PARENT, target_id = id_of(card.epic) }
        end
        doc.cards[#doc.cards + 1] = {
            id = id_of(card.number),
            name = `card{card.number}`,
            column_id = columns[card.column],
            kind = card.kind,
            labels = {},
            links = links,
            outcomes = {},
            checks = {},
            comments = {},
        }
    end
    assert(fs.write(path, assert(json.encode(doc))))
    return root, home
end

test("status prints the epics in flight block with one line per started epic", function()
    -- Seed a started epic with work in each stage, an epic that has not started and a plain card
    local column = support.COLUMN_NAME
    local root, home = epic_board({
        { number = 1, column = column.BACKLOG, kind = core.Kind.EPIC },
        { number = 2, column = column.PROGRESS, epic = 1 },
        { number = 3, column = column.READY, epic = 1 },
        { number = 4, column = column.READY, epic = 1 },
        { number = 5, column = column.DONE, epic = 1 },
        { number = 6, column = column.BACKLOG, kind = core.Kind.EPIC },
        { number = 7, column = column.READY, epic = 6 },
        { number = 8, column = column.READY },
    })
    local out, code = dev(root, home, { "board", "status" })

    -- Expect the block after the board line, with the started epic alone and its open stages
    eq(code, 0, out)
    eq(
        out,
        "backend: local\nboard: mine\nepics in flight:\n"
            .. "  00000001 card1: 1 of 4 done, 1 Progress, 2 Ready\n"
    )
end)

test("status prints no epics-in-flight block when no epic is started", function()
    -- Seed an epic whose only child waits in Ready
    local column = support.COLUMN_NAME
    local root, home = epic_board({
        { number = 1, column = column.BACKLOG, kind = core.Kind.EPIC },
        { number = 2, column = column.READY, epic = 1 },
    })
    local out, code = dev(root, home, { "board", "status" })

    -- Expect only the usual lines
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\n")
end)

test("status warns once and keeps its lines when the board cannot be read", function()
    -- Break the board file after the sandbox laid it out
    local root, home = board_sandbox_support.local_sandbox()
    assert(fs.write(support.board_file(home, "mine"), "not json"))
    local out, code = dev(root, home, { "board", "status" })

    -- Expect the usual lines and one warning that names the block
    eq(code, 0, out)
    ok(out:find("backend: local\nboard: mine\n", 1, true), out)
    local _, warnings = out:gsub("The epics in flight could not be read", "")
    eq(warnings, 1, out)
end)
