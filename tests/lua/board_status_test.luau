--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local trunk = require("@dev/board/trunk")
local pombcli = require("@dev/board/pombcli")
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

test("status prints the backend and the board without reaching out", function()
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" })
    eq(out, `backend: pomb\nboard: dotfiles\npomb: {root}/bin/pomb\n`)
    eq(code, 0)
    eq(read(root, "calls"), "")
    eq(requests(root), "")
end)

test("status on a pomb board with no pomb on PATH says so and still exits 0", function()
    -- Hide pomb and every other tool from the command's PATH
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" }, { env = { PATH = `{root}/none` } })

    -- Expect the missing line after the board line and a clean exit
    eq(code, 0, out)
    eq(
        out,
        "backend: pomb\nboard: dotfiles\n"
            .. "pomb: not on PATH. Install it from pomb's release, as `dev help boards` says.\n"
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

test("the board name defaults to the project directory", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            "",
        }, "\n"),
    })
    local out = dev(root, home, { "board", "status" })
    eq(out, `backend: pomb\nboard: {fs.basename(root)}\npomb: {root}/bin/pomb\n`)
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
    eq(out, "backend: local\nboard: " .. fs.basename(root) .. "\n")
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

    -- Expect the token read through pass and the export fetched over http
    local calls = read(root, "calls")
    ok(
        calls:find(
            "pass show secrets/worker/token/pomb opts=--pinentry-mode error --batch",
            1,
            true
        ),
        calls
    )
    ok(requests(root):find("GET /api/boards/board-1/export-data", 1, true), requests(root))
end)

---Run `ls` on an export of `extra` more cards and count the requests it made.
---@param extra integer how many cards to add to the export
---@return integer requests the requests the list made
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

test("status files one Icebox card for a failed trunk run and never a second", function()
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

    -- Expect one card in Icebox and ci asked only for the newest trunk run of the board
    local listed = dev(root, home, { "board", "ls" })
    eq(select(2, listed:gsub("Trunk run", "")), 1, listed)
    ok(
        listed:find(support.COLUMN_NAME.ICEBOX, 1, true)
            and listed:find("Trunk run f52f00 failed at bfc52869", 1, true),
        listed
    )
    ok(read(root, "ci_calls"):find("ps -a --repo mine --pipeline trunk --json -n 1", 1, true))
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
    eq(dev(root, home, { "board", "ls" }):find("Trunk run", 1, true), nil)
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

test("trunk report names the failed run when the card cannot be filed", function()
    -- Fail the newest trunk run and give a board that lists no card and refuses an add
    local root = board_sandbox_support.sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    local backend = {
        stages = { icebox = support.COLUMN_NAME.ICEBOX },
        cards = function()
            return {}
        end,
    }
    local line
    support.with_env("ROOT", root, function()
        support.with_env("PATH", `{root}/bin:{os.getenv("PATH")}`, function()
            line = trunk.report(root, "mine", function()
                return backend
            end, function()
                return { message = "Board refused." }
            end)
        end)
    end)

    -- Expect the refusal in the line
    eq(line, "trunk: run f52f00 failed at bfc52869, no card filed: Board refused.")
end)

test("status prints nothing about trunk on a machine without ci", function()
    -- Hide ci from the command's PATH
    local root, home = board_sandbox_support.local_sandbox()
    local out, code = dev(root, home, { "board", "status" }, { env = { PATH = root .. "/none" } })

    -- Expect only the usual lines
    eq(code, 0, out)
    eq(out, "backend: local\nboard: mine\n")
end)
