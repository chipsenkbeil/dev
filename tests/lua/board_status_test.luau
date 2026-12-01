--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local fs = require("@dev/fs")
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

testing.test("every subcommand without a [board] section says so and exits 1", function()
    -- Give a project with no board section
    local root, home = sandbox({ project = "" })

    -- Run each subcommand and expect the refusal
    for _, args in ipairs({ { "board", "status" }, { "board", "ls" }, { "board", "next" } }) do
        local out, code = dev(root, home, args)
        testing.eq(out, "This project has no board.\n")
        testing.eq(code, 1)
    end

    -- Expect no call to pass and no request
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)

testing.test("status prints the backend and the board without reaching out", function()
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: pomb\nboard: dotfiles\n")
    testing.eq(code, 0)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)

testing.test("boards lists every board the token sees and columns reads one by name", function()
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
    testing.eq(code, 0, out)
    testing.eq(out, "dotfiles\nGeneral\n")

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
    testing.eq(code, 0, out)
    testing.eq(out, columns)
    out, code = dev(root, home, { "board", "columns", "General" })
    testing.eq(code, 0, out)
    testing.eq(out, table.concat({ "Todo", "Doing", "Finished (done)", "" }, "\n"))
    out, code = dev(root, home, { "board", "columns", "dotfiles" })
    testing.eq(code, 0, out)
    testing.eq(out, columns)

    -- Refuse an unknown board and a stray argument
    out, code = dev(root, home, { "board", "columns", "nosuch" })
    testing.eq(code, 1, out)
    testing.ok(out:find("no board named nosuch", 1, true), out)
    out, code = dev(root, home, { "board", "columns", "dotfiles", "extra" })
    testing.eq(code, 2, out)
end)

testing.test("columns marks a column that clears blockers or is blocked", function()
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
    testing.eq(code, 0, out)
    testing.eq(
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

testing.test("the board name defaults to the project directory", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            "",
        }, "\n"),
    })
    local out = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: pomb\nboard: " .. fs.basename(root) .. "\n")
end)

testing.test("a local board that was never laid out says to run init", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "ls" })
    testing.ok(out:find("Run `dev board init`.\n", 1, true), out)
    testing.eq(code, 1)
    out, code = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: local\nboard: " .. fs.basename(root) .. "\n")
end)

testing.test("an unknown backend is refused", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "jira"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "status" })
    testing.ok(out:find('must be "pomb" or "local"', 1, true), out)
    testing.eq(code, 1)
end)

testing.test("ls lists the cards in column order through pass and http", function()
    -- Run ls against the fake server
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the cards in column order
    testing.eq(code, 0)
    testing.eq(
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
    testing.ok(
        calls:find(
            "pass show secrets/worker/token/pomb opts=--pinentry-mode error --batch",
            1,
            true
        ),
        calls
    )
    testing.ok(requests(root):find("GET /api/boards/board-1/export-data", 1, true), requests(root))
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
    testing.eq(code, 0, out)

    -- Count the requests it made
    return request_count(requests(root))
end

testing.test("ls makes the same requests for 3 cards as for 60", function()
    local few = ls_cost(0)
    testing.eq(ls_cost(57), few)
end)

testing.test("the token reaches the server in a header and nowhere else", function()
    -- Run ls with the most verbose output
    local root, home = sandbox()
    local out = dev(root, home, { "-vv", "board", "ls" })

    -- Expect the token in the request header and nowhere else
    testing.ok(
        requests(root):find("  Authorization: Bearer " .. TOKEN .. "\n", 1, true),
        requests(root)
    )
    testing.eq(out:find(TOKEN, 1, true), nil)
    testing.eq(read(root, "calls"):find(TOKEN, 1, true), nil)

    -- Expect no token in the output of a move either
    out = dev(root, home, { "-v", "board", "move", "11111111-a", support.Column.DONE })
    testing.eq(out:find(TOKEN, 1, true), nil)
end)
