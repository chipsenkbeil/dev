--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local READY_COLUMN = board_support.READY_COLUMN
local BACKLOG_COLUMN = board_support.BACKLOG_COLUMN
local ICEBOX_COLUMN = board_support.ICEBOX_COLUMN
local PROGRESS_COLUMN = board_support.PROGRESS_COLUMN
local REVIEW_COLUMN = support.column_id(support.Column.REVIEW)
local BLOCKED_COLUMN = support.column_id(support.Column.BLOCKED)
local DONE_COLUMN = support.column_id(support.Column.DONE)
local fake = board_support.fake
local sample = board_support.sample
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local curl_with = board_sandbox_support.curl_with
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local far_sandbox = board_sandbox_support.far_sandbox
local state_file = board_sandbox_support.state_file
local export_fetches = board_sandbox_support.export_fetches
local answering = board_sandbox_support.answering

test("a full id skips the list and reads the task detail", function()
    -- Add a note by full id
    local root, home = sandbox({ export = '{"tasks":[]}' })
    local out, code = dev(root, home, { "board", "note", ID_A, "hello" })
    eq(code, 0, out)

    -- Check the list was skipped and the task detail was read
    local calls = requests(root)
    eq(calls:find("export-data", 1, true), nil)
    eq(calls:find("/tasks?limit=1000", 1, true), nil)
    ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
end)

test("a full id of a card on another board is refused like an unknown prefix", function()
    -- Seed a card on another board
    local root, home = far_sandbox("far-ready")

    -- Add a note by that card's full id
    local out, code = dev(root, home, { "board", "note", ID_D, "hello" })
    eq(code, 1, out)
    ok(out:find("No card starts with " .. ID_D, 1, true), out)

    -- Check the lookup fell back to the list and wrote no comment
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_D, 1, true), calls)
    ok(calls:find("/tasks?limit=1000", 1, true), calls)
    eq(calls:find("/comments", 1, true), nil)
end)

test("a prefix of a card on another board is refused like an unknown prefix", function()
    -- Seed a card on another board
    local root, home = far_sandbox("far-ready")

    -- Add a note by that card's prefix
    local out, code = dev(root, home, { "board", "note", "dddddddd-d", "hello" })
    eq(code, 1, out)
    ok(out:find("No card starts with dddddddd-d.", 1, true), out)

    -- Check the lookup fell back to the list and wrote no comment
    local calls = requests(root)
    ok(calls:find("/api/tasks/dddddddd-d body=", 1, true), calls)
    ok(calls:find("/tasks?limit=1000", 1, true), calls)
    eq(calls:find("/comments", 1, true), nil)
end)

test("a short word makes no task request", function()
    -- Add a note by each short word
    local root, home = sandbox()
    for _, word in ipairs({ "1111111", "11111111-z" }) do
        local out, code = dev(root, home, { "board", "note", word, "hello" })
        eq(code, 1, out)
        ok(out:find("A card id needs at least 8 hex characters: " .. word, 1, true), out)
    end

    -- Check no task was requested by those words
    local calls = requests(root)
    eq(calls:find("/api/tasks/1111111", 1, true), nil)
    ok(calls:find("/tasks?limit=1000", 1, true), calls)
end)

test("one pomb backend reads the export once across cards and dwell", function()
    -- Read cards, dwell and cards again through one backend
    local root, home = sandbox()
    local fetches =
        export_fetches(root, home, "assert(b:cards()); assert(b:dwell()); assert(b:cards())")

    -- Check the export was fetched once
    eq(fetches, 1)
end)

test("a pomb write drops the cached export so the next read fetches it again", function()
    -- Read cards, write a note and read cards again through one backend
    local root, home = sandbox()
    local fetches = export_fetches(
        root,
        home,
        string.format("assert(b:cards()); assert(b:note(%q, 'hello')); assert(b:cards())", ID_A)
    )

    -- Check the export was fetched twice
    eq(fetches, 2)
end)

local function item(id, name, column)
    return '{"id":"'
        .. id
        .. '","name":"'
        .. name
        .. '","column_id":"'
        .. column
        .. '","swimlane_id":null,"position":1,"labels":["docs"],"claim":null}'
end

local function paged_summaries(root)
    override(root, {
        {
            path = "*/tasks?limit=1000&cursor=c2",
            body = '{"items":[' .. item(ID_C, "Early", BACKLOG_COLUMN) .. '],"next_cursor":null}',
        },
        {
            path = "*/tasks?limit=1000",
            body = '{"items":[' .. item(ID_A, "First", READY_COLUMN) .. "," .. item(
                ID_B,
                "Second",
                READY_COLUMN
            ) .. '],"next_cursor":"c2"}',
        },
    })
end

test("a summary card list follows the cursor across pages", function()
    -- Serve the summaries over two pages
    local root, home = sandbox()
    paged_summaries(root)

    -- Read the summary cards through one backend
    export_fetches(
        root,
        home,
        "local cards = assert(b:cards({summary = true})); assert(#cards == 3, #cards); "
            .. "assert(cards[1].name == 'Early'); assert(cards[2].column == 'Ready'); "
            .. "assert(cards[2].description == nil)"
    )

    -- Check both pages were requested
    local calls = requests(root)
    ok(calls:find("/tasks?limit=1000 body=", 1, true))
    ok(calls:find("/tasks?limit=1000&cursor=c2", 1, true), calls)
end)

test("summary cards read no export request", function()
    -- Serve the summaries over two pages
    local root, home = sandbox()
    paged_summaries(root)

    -- Read the summary cards through one backend
    local fetches = export_fetches(root, home, "assert(b:cards({summary = true}))")

    -- Check no export was fetched
    eq(fetches, 0)
end)

test("ls --column fetches one column's list and no export", function()
    -- List the Backlog column of a board with cards in two columns
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls", "--column", "Backlog" })
    eq(code, 0, out)

    -- Check only that column's card came back, from one list request
    ok(out:find("Early", 1, true), out)
    eq(out:find("First", 1, true), nil)
    local calls = requests(root)
    local _, lists = calls:gsub("/tasks%?limit=1000", "")
    eq(lists, 1)
    ok(calls:find("column_id=" .. BACKLOG_COLUMN, 1, true), calls)
    eq(calls:find("export-data", 1, true), nil)
end)

test("ls with no column reads every column not marked done and never Done", function()
    -- List the open cards of the board
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 0, out)

    -- Check each open column was listed and the Done column was not requested
    local calls = requests(root)
    for _, column in ipairs({
        ICEBOX_COLUMN,
        BACKLOG_COLUMN,
        READY_COLUMN,
        PROGRESS_COLUMN,
        REVIEW_COLUMN,
        BLOCKED_COLUMN,
    }) do
        ok(calls:find("column_id=" .. column, 1, true), calls)
    end
    eq(calls:find(DONE_COLUMN, 1, true), nil)
    eq(calls:find("export-data", 1, true), nil)
end)

test("a column list follows its cursor and the next column starts again", function()
    -- Serve the Ready list over two pages and the Backlog list over one
    local root, home = sandbox()
    override(root, {
        {
            path = `*/tasks?limit=1000&column_id={READY_COLUMN}&cursor=c2*`,
            body = '{"items":[' .. item(ID_B, "Second", READY_COLUMN) .. '],"next_cursor":null}',
        },
        {
            path = `*/tasks?limit=1000&column_id={READY_COLUMN}*`,
            body = '{"items":[' .. item(ID_A, "First", READY_COLUMN) .. '],"next_cursor":"c2"}',
        },
        {
            path = `*/tasks?limit=1000&column_id={BACKLOG_COLUMN}*`,
            body = '{"items":[' .. item(ID_C, "Early", BACKLOG_COLUMN) .. '],"next_cursor":null}',
        },
        { path = "*/tasks?limit=1000&column_id=*", body = '{"items":[],"next_cursor":null}' },
    })

    -- Read the open cards through one backend
    local fetches = export_fetches(
        root,
        home,
        "local cards = assert(b:cards({open = true})); assert(#cards == 3, #cards); "
            .. "for _, card in ipairs(cards) do assert(card.description == nil) end"
    )

    -- Check every page came, the cursor stayed with its column and no export was read
    eq(fetches, 0)
    local calls = requests(root)
    ok(calls:find(`column_id={READY_COLUMN}&cursor=c2`, 1, true), calls)
    eq(calls:find(BACKLOG_COLUMN .. "&cursor", 1, true), nil)
end)

test("ls --column Done requests only the Done column", function()
    -- List the Done column
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls", "--column", "Done" })
    eq(code, 0, out)

    -- Check no other column was requested
    local calls = requests(root)
    ok(calls:find("column_id=" .. DONE_COLUMN, 1, true), calls)
    eq(calls:find(BACKLOG_COLUMN, 1, true), nil)
    eq(calls:find(READY_COLUMN, 1, true), nil)
end)

test("ls prints the colour and the outcomes the paged list carries", function()
    -- List the Ready column of a board whose first card has three outcomes
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "ls", "--column", "Ready" })
    eq(code, 0, out)

    -- Check the size, the labels and the ticks of each card
    ok(out:find("Ready +1 Pomodoro +docs +0/3 +First"), out)
    ok(out:find("Ready +unsized +%- +%- +Second"), out)
    eq(out:find("Early", 1, true), nil)
end)

test("ls fails when a column's list is refused", function()
    -- Refuse the Backlog column's list
    local root, home = sandbox()
    override(root, {
        {
            path = `*/tasks?limit=1000&column_id={BACKLOG_COLUMN}*`,
            status = 500,
            body = '{"message":"boom"}',
        },
    })

    -- List that column and check the refusal is reported
    local out, code = dev(root, home, { "board", "ls", "--column", "Backlog" })
    eq(code, 1, out)
    ok(out:find("Pomb answered 500", 1, true), out)
end)

test("detail cards keep outcomes and the description without the summary flag", function()
    -- Read the detail cards through one backend
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local fetches = export_fetches(
        root,
        home,
        "local cards = assert(b:cards()); local found; "
            .. "for _, card in ipairs(cards) do if card.id == '"
            .. ID_A
            .. "' then found = card end end; "
            .. "assert(#found.outcomes == 3); assert(found.description:find('## Problem', 1, true))"
    )

    -- Check the export was fetched once
    eq(fetches, 1)
end)

test("a pomb export read after a pause with no write fetches it again", function()
    -- Read cards, let the clock pass and read cards again through one backend
    local root, home = sandbox()
    local fetches = export_fetches(
        root,
        home,
        "assert(b:cards()); local now = os.time; os.time = function() return now() + 30 end; assert(b:cards())"
    )

    -- Check the export was fetched twice
    eq(fetches, 2)
end)

test("ls adds no holder column while nobody holds a claim", function()
    -- List cards nobody holds and check there is no holder column
    local cards = sample()
    local result = board.run("ls", {}, fake(cards))
    eq(result.output:find("dev@", 1, true), nil)

    -- Hold one card and check the holder column appears
    cards[1].claimant = "dev@box:1"
    result = board.run("ls", {}, fake(cards))
    eq(
        result.output,
        table.concat({
            "11111111  Ready    1 Pomodoro  docs  dev@box:1  Write docs",
            "11111111  Backlog  unsized     -     -          Fix lint",
        }, "\n")
    )
end)

test("a release the server refuses keeps the state so it can be retried", function()
    -- Claim the card and make the server refuse the release
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/freeze", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    curl_with(root, "*/owner/release) body=; status=503 ;;")

    -- Release the card and check the refusal kept the state
    local out, code = dev(root, home, { "board", "release", "11111111-a" })
    eq(code, 1, out)
    ok(out:find("Pomb answered 503", 1, true), out)
    eq(fs.exists(state_file(home)), true)

    -- Release again once the server answers
    override(root, nil)
    local again: string
    again, code, errors = dev(root, home, { "board", "release", "11111111-a" }, { split = true })
    eq(code, 0, again .. errors)
end)

test("stale reads column_entered_at from every page of the tasks view", function()
    -- List the stale cards
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "stale" })
    eq(code, 0)

    -- Check the report names the stale and unsized cards
    ok(
        out:find(table.concat({
            "^11111111  Ready  %d+d  1 Pomodoro  First",
            "11111111  Ready  %d+d  unsized     Second",
            "",
            "newest comment is the owner's:",
            ".-",
            "",
            "unsized outside Icebox:",
            "",
        }, "\n")),
        out
    )
    ok(out:find("unsized outside Icebox:.*cccccccc  Backlog +Early.*Could not date"), out)
    ok(out:find("unsized outside Icebox:.*11111111  Ready +Second.*Could not date"), out)
    ok(out:find("Could not date cccccccc%S+ Early%.\n$"), out)

    -- Check both pages were requested
    local calls = requests(root)
    ok(calls:find("/tasks?limit=500 body=", 1, true), calls)
    ok(calls:find("/tasks?limit=500&cursor=c2", 1, true), calls)

    -- Check a bad --days is refused
    out, code = dev(root, home, { "board", "stale", "--days", "x" })
    eq(code, 2)
end)

test("the commands that list cards send no export request", function()
    -- Run each command that lists cards but reads no description or field
    local root, home = sandbox()
    for _, words in ipairs({
        { "board", "stale" },
        { "board", "audit" },
        { "board", "audit", "--ticks" },
        { "board", "unanswered" },
        { "board", "unanswered", ID_A },
        { "board", "lint", ID_A },
        { "board", "run", "--end" },
    }) do
        local before = #requests(root)
        local out, code = dev(root, home, words)
        local name = table.concat(words, " ")
        ok(code <= 1, name .. ": " .. out)
        ok(#requests(root) > before, name .. " sent no request")
    end

    -- Read the layout of the board the way board init does
    export_fetches(root, home, "assert(b:read())")

    -- Check none of them asked for the whole-board export
    eq(requests(root):find("export-data", 1, true), nil)
end)

test("a permission_denied with no board says the token lacks it everywhere", function()
    -- Answer every route with a permission refusal that names no board
    local root, home = sandbox()
    answering(
        root,
        table.concat({
            [[*) printf '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":null}\n403' ;;]],
            "",
        }, "\n")
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    eq(
        out,
        "Board refused: Pomb answered 403. This token lacks the tasks.edit permission "
            .. "on every board. Use a token that has it.\n"
    )
end)

test("a permission_denied with a board says the board is not assigned", function()
    -- Answer every route with a permission refusal that names a board
    local root, home = sandbox()
    answering(
        root,
        table.concat({
            [[*) printf '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":"board-9"}\n403' ;;]],
            "",
        }, "\n")
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    eq(
        out,
        "Board refused: This token has the tasks.edit permission but is not assigned "
            .. "to board board-9. Add the board to the token.\n"
    )
end)
