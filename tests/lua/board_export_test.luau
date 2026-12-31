--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local os = require("@dev/os")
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
local DETAIL = board_sandbox_support.DETAIL
local export_with_files = board_sandbox_support.export_with_files
local VERIFY_COLUMN = support.column_id(support.Column.VERIFY)
local RELEASE_COLUMN = support.column_id(support.Column.RELEASE)
local FLOW_DETAIL = DETAIL:gsub(
    '{"id":"col%-review","name":"Review"},',
    '%0{"id":"'
        .. VERIFY_COLUMN
        .. '","name":"Verify"},{"id":"'
        .. RELEASE_COLUMN
        .. '","name":"Release"},'
)
local REVIEW_ID = "22222222-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local VERIFY_ID = "33333333-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local RELEASE_ID = "55555555-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local OVERLAP_FILES = "src/a.rs\\nlib/b.lua"
local FLIGHT = {
    { id = ID_B, column = "progress", files = "src" },
    { id = REVIEW_ID, column = "review", files = "src/a.rs" },
    { id = VERIFY_ID, column = "verify", files = "lib/" },
    { id = ID_C, column = "ready", files = "src/a.rs" },
}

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

test("ls names the owner a Review list row keeps after its lease ended", function()
    -- Serve a Review list with an ended owner, a live one and a card never claimed
    local root, home = sandbox()
    local function owned(id, name, owner)
        return '{"id":"'
            .. id
            .. '","name":"'
            .. name
            .. '","column_id":"'
            .. REVIEW_COLUMN
            .. '","swimlane_id":null,"position":1,"labels":[],"claim":null,"owner":'
            .. owner
            .. "}"
    end
    local ended = '{"holder":{"kind":"agent","name":"dev/implementer/aaaa"},'
        .. '"lease_expires_at":null,"live":false,"fence":3}'
    local live = '{"holder":{"kind":"agent","name":"dev/reviewer/bbbb"},'
        .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":4}'
    override(root, {
        {
            path = `*/tasks?limit=1000&column_id={REVIEW_COLUMN}*`,
            body = '{"items":['
                .. owned(ID_A, "Ended", ended)
                .. ","
                .. owned(ID_B, "Live", live)
                .. ","
                .. owned(ID_C, "Never", "null")
                .. '],"next_cursor":null}',
        },
    })

    -- List the Review column and check each cell
    local out, code = dev(root, home, { "board", "ls", "--column", support.Column.REVIEW })
    eq(code, 0, out)
    ok(out:find("%(dev/implementer/aaaa%) +Ended"), out)
    ok(out:find("dev/reviewer/bbbb +Live"), out)
    eq(out:find("%(dev/reviewer"), nil, out)
    ok(out:find("%- +Never"), out)

    -- Check no request went beyond the column lists
    local calls = requests(root)
    eq(calls:find("/comments", 1, true), nil, calls)
    eq(calls:find("/owner", 1, true), nil, calls)
    eq(calls:find("export-data", 1, true), nil, calls)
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
        { "board", "session", "--end" },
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

local function warnings(errors)
    local lines = {}
    for line in errors:gmatch("Warning: [^\n]*") do
        lines[#lines + 1] = line
    end
    table.sort(lines)
    return lines
end

local function count(calls, needle)
    local _, found = calls:gsub(needle:gsub("%p", "%%%0"), "")
    return found
end

test("take and next warn of a file overlap from the column lists with no export request", function()
    -- Ask for the next card on a board with cards in flight in three columns
    local export = export_with_files(OVERLAP_FILES, FLIGHT)
    local root, home = sandbox({ export = export, detail = FLOW_DETAIL })
    local _, code, errors = dev(root, home, { "board", "next" }, { split = true })

    -- Check each card in flight is warned about, read by id, and no export was asked for
    eq(code, 0, errors)
    local expected = {
        "Warning: card 11111111 in In Progress lists src, which overlaps src/a.rs of this card.",
        "Warning: card 22222222 in Review lists src/a.rs, which overlaps src/a.rs of this card.",
        "Warning: card 33333333 in Verify lists lib/, which overlaps lib/b.lua of this card.",
    }
    eq(warnings(errors), expected)
    local calls = requests(root)
    eq(calls:find("export-data", 1, true), nil)
    ok(calls:find("column_id=" .. PROGRESS_COLUMN, 1, true), calls)
    ok(calls:find("column_id=" .. VERIFY_COLUMN, 1, true), calls)
    ok(calls:find("/api/tasks/" .. VERIFY_ID, 1, true), calls)
    eq(calls:find("/api/tasks/" .. ID_C, 1, true), nil)

    -- Take the same card on a fresh board and check the same warnings
    root, home = sandbox({ export = export, detail = FLOW_DETAIL })
    local out
    out, code, errors = dev(root, home, { "board", "take", ID_A }, { split = true })
    eq(code, 0, errors)
    ok(out:find("took 11111111", 1, true), out)
    eq(warnings(errors), expected)

    -- Run only the warning of take and check it asks for no export
    root, home = sandbox({ export = export, detail = FLOW_DETAIL })
    local fetches = export_fetches(
        root,
        home,
        "local read = require('@dev/board/cli/read'); "
            .. `local card = assert(b:card('{ID_A}')); `
            .. "b.stages = require('@dev/board/core').stages(b.column_map, b:done_columns() or {}); "
            .. "read.warn_file_overlaps(b, card)"
    )
    eq(fetches, 0)
    ok(requests(root):find("/api/tasks/" .. VERIFY_ID, 1, true), requests(root))
end)

test("next names the chain head from the Ready list and each blocker read by id", function()
    -- Block both Ready cards behind the open Backlog card Early
    local root, home = sandbox({
        links = '[{"kind":"blocked_by","target_id":"' .. ID_C .. '"}]',
    })
    local out, code = dev(root, home, { "board", "next" })

    -- Check the head is named and the Ready list was read, with the blocker read by id once for
    -- each of the two Ready cards that it blocks
    eq(code, 0, out)
    ok(out:find("Early", 1, true), out)
    ok(out:find("head", 1, true), out)
    local calls = requests(root)
    ok(calls:find("limit=1000&column_id=" .. READY_COLUMN, 1, true), calls)
    eq(count(calls, "GET /api/tasks/" .. ID_C .. " "), 2)

    -- Walk the chain on a backend that records what it was asked to read
    local cards = sample()
    local backend = fake(cards)
    local lists = {}
    local reads = {}
    function backend:next() end
    function backend:cards(opts)
        lists[#lists + 1] = opts and opts.column or "all"
        return cards
    end
    function backend:card(id)
        reads[#reads + 1] = id
        return cards[2]
    end
    function backend:links(id)
        return if id == ID_A then { { kind = "blocked_by", id = ID_B } } else {}
    end
    local result = board.run("next", {}, backend)

    -- Check the head is named from the Ready column and the blocker read by id
    ok(result.output:find("Fix lint", 1, true), result.output)
    eq(lists, { support.COLUMN_NAME.READY })
    eq(reads, { ID_B })
end)

local LIMIT_DETAIL = FLOW_DETAIL:gsub(
    "%]}$",
    '],"limit_groups":[{"id":"g1","column_ids":["'
        .. PROGRESS_COLUMN
        .. '","'
        .. REVIEW_COLUMN
        .. '"],"limit":4,"count":1}]}'
)
local BLOCKED_LINK = '[{"kind":"blocked_by","target_id":"' .. ID_C .. '"}]'

test("a whole take and a whole next send no export request under a limit group", function()
    -- Ask for the next card and take it on a board whose limit group covers In Progress
    local export = export_with_files(nil, { { id = ID_B, column = "progress", files = "x" } })
    local root, home = sandbox({ export = export, detail = LIMIT_DETAIL })
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "take", ID_A })
    eq(code, 0, out)
    ok(out:find("took 11111111", 1, true), out)

    -- Check the limit check listed its columns and no whole-board read was sent
    local calls = requests(root)
    eq(calls:find("export-data", 1, true), nil)
    eq(calls:find("/tasks?limit=1000 ", 1, true), nil)
    ok(calls:find("column_id=" .. PROGRESS_COLUMN, 1, true), calls)
    ok(calls:find("column_id=" .. REVIEW_COLUMN, 1, true), calls)
end)

test("a move into a column no limit covers sends no export or task-list request", function()
    -- Move a planned Ready card into Backlog, which no limit covers
    local export = export_with_files(nil, { { id = ID_B, column = "progress", files = "x" } })
    local root, home = sandbox({ export = export, detail = LIMIT_DETAIL })
    local out, code = dev(root, home, { "board", "move", ID_A, "Backlog" })
    eq(code, 0, out)

    -- Check the move was sent and neither the export nor the whole task list was read
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    eq(calls:find("export-data", 1, true), nil)
    eq(calls:find("/tasks?limit=1000 ", 1, true), nil)
    eq(calls:find("column_id=" .. PROGRESS_COLUMN, 1, true), nil)
    eq(calls:find("column_id=" .. REVIEW_COLUMN, 1, true), nil)
end)

test("a same-board blocker is read by id and holds a card that is missing", function()
    -- Block the Ready card behind the open Backlog card and take it
    local export = export_with_files(nil, { { id = ID_C, column = "backlog", files = "x" } })
    local root, home = sandbox({ export = export, detail = LIMIT_DETAIL, links = BLOCKED_LINK })
    local out, code = dev(root, home, { "board", "take", ID_A })

    -- Check the take was refused after the blocker's own read and no export was asked for
    eq(code, 1, out)
    ok(out:find("blocked by open card cccccccc", 1, true), out)
    local calls = requests(root)
    ok(calls:find("GET /api/tasks/" .. ID_C .. " ", 1, true), calls)
    eq(calls:find("export-data", 1, true), nil)
    eq(calls:find("/owner", 1, true), nil)

    -- Answer the blocker's read with not found and check it still holds the card
    override(root, { { path = "/api/tasks/" .. ID_C, status = 404, body = '{"message":"gone"}' } })
    out, code = dev(root, home, { "board", "take", ID_A })
    eq(code, 1, out)
    ok(out:find("blocked by open card cccccccc", 1, true), out)

    -- Fail the blocker's read and check the take fails with Pomb's answer
    override(root, { { path = "/api/tasks/" .. ID_C, status = 500, body = "{}" } })
    out, code = dev(root, home, { "board", "take", ID_A })
    eq(code, 1, out)
    ok(out:find("Pomb answered 500", 1, true), out)
    eq(requests(root):find("/owner", 1, true), nil)

    -- Move the card into In Progress and check the same read refuses it
    override(root, nil)
    out, code = dev(root, home, { "board", "move", ID_A, "In Progress" })
    eq(code, 1, out)
    ok(out:find("blocked by open card cccccccc", 1, true), out)
    eq(requests(root):find("export-data", 1, true), nil)
end)

test("order reads the paged list of the column and never the export", function()
    -- Order the first Ready card to the end and the second ahead of it, on a list the fake keeps
    local root, home =
        sandbox({ export = board_sandbox_support.export_with_first_card({ position = 3 }) })
    local out, code = dev(root, home, { "board", "order", "--last", ID_A })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "order", ID_B, ID_A })
    eq(code, 0, out)

    -- Check only the Ready list was read, each named card moved to its place and no export asked
    local calls = requests(root)
    ok(calls:find("column_id=" .. READY_COLUMN, 1, true), calls)
    for _, other in ipairs({ ICEBOX_COLUMN, BACKLOG_COLUMN, PROGRESS_COLUMN, REVIEW_COLUMN }) do
        eq(calls:find("column_id=" .. other, 1, true), nil)
    end
    eq(calls:find("/tasks?limit=1000 ", 1, true), nil)
    ok(calls:find('"position":1', 1, true), calls)
    ok(calls:find('"position":0', 1, true), calls)
    ok(calls:find("/api/tasks/" .. ID_B .. "/move", 1, true), calls)
    ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    eq(calls:find("export-data", 1, true), nil)
end)

local function must(first, second)
    local code = if type(first) == "number" then first else second
    assert(code == 0, tostring(first))
end

local function release_sandbox(overrides)
    -- Make a git repo of a board whose Release card names the base commit as landed
    local export = export_with_files(nil, { { id = RELEASE_ID, column = "release", files = "x" } })
    local root, home = sandbox({ export = export, detail = FLOW_DETAIL })
    local git = { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com" }
    local function run(...)
        local argv = table.move(git, 1, #git, 1, {})
        for _, word in ipairs({ ... }) do
            argv[#argv + 1] = word
        end
        must(os.run(argv, { stdout = "null" }))
    end
    must(os.run({ "git", "init", "-q", root }, { stdout = "null" }))
    assert(fs.write(root .. "/.git/info/exclude", "*\n"))
    run("commit", "-q", "--allow-empty", "-m", "landed")
    run("commit", "-q", "--allow-empty", "-m", "head")
    local base = os.capture({ "git", "-C", root, "rev-parse", "HEAD^" }):gsub("\n$", "")

    -- Answer the Release card's comments with a land note that names the base commit
    local routes = {
        {
            path = `*/api/tasks/{RELEASE_ID}/comments*`,
            body = `[\{"id":"aaaaaaaa-1111-4111-8111-111111111111","author":"x","actor_kind":"user","token_name":null,"created_at":"2026-10-27T09:30:12Z","body":"Landed commit {base} by a runner"}]`,
        },
    }

    -- Let the routes a caller gives win over the default
    for _, route in ipairs(overrides or {}) do
        table.insert(routes, 1, route)
    end
    override(root, routes)
    return root, home
end

test("expect-fail reads only the release column to find its proof", function()
    -- Check a card against the Release column of a repo whose base commit a card landed
    local root, home = release_sandbox()
    local out = dev(root, home, { "board", "check", ID_A, "--expect-fail" })

    -- Check the Release column and its card's comments were read and no export was asked for
    local calls = requests(root)
    eq(calls:find("export-data", 1, true), nil)
    ok(calls:find("column_id=" .. RELEASE_COLUMN, 1, true), out)
    ok(calls:find(`/api/tasks/{RELEASE_ID}/comments`, 1, true), out)
    eq(calls:find("column_id=" .. READY_COLUMN, 1, true), nil)
end)

test("convert reads back one card by id and sends no export request", function()
    -- Convert the checklist of a card that holds no outcomes
    local checklist = "Why.\\n\\n## Done when\\n\\n- [ ] It works (check: dev test)\\n"
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = PROGRESS_COLUMN,
            color_id = "yellow-id",
            description = checklist,
        })
        .. "]}"
    local root, home = sandbox({ export = export })
    local out, code = dev(root, home, { "board", "outcome", ID_A, "--convert" })

    -- Check the outcome was added and the read-back, which the fixture cannot satisfy, was refused
    eq(code, 1, out)
    ok(out:find("could not be read back", 1, true), out)
    local calls = requests(root)
    ok(calls:find("POST /api/tasks/" .. ID_A .. "/subtasks", 1, true), calls)
    ok(count(calls, "GET /api/tasks/" .. ID_A .. " ") >= 2, calls)
    eq(calls:find("export-data", 1, true), nil)
    eq(calls:find("/tasks?limit=1000 ", 1, true), nil)
end)

test("add once reads the open columns and ignores a Done card of that name", function()
    -- Seed an open card and a Done card, and look each name up
    local export = export_with_files(nil, {
        { id = ID_C, column = "backlog", files = "x" },
        { id = ID_B, column = "done", files = "x" },
    })
    local root, home = sandbox({ export = export })
    local fetches = export_fetches(
        root,
        home,
        "local open, why, existed = b:add('Other 1', 'Backlog', {once = true}); "
            .. "assert(existed and open.id == '"
            .. ID_C
            .. "', why); local _, _, again = b:add('Other 2', 'Backlog', {once = true}); "
            .. "assert(again ~= true)"
    )

    -- Check the open columns were listed, Done was not and no export was asked for
    eq(fetches, 0)
    local calls = requests(root)
    ok(calls:find("column_id=" .. BACKLOG_COLUMN, 1, true), calls)
    eq(calls:find("column_id=" .. DONE_COLUMN, 1, true), nil)
    ok(calls:find("POST /api/tasks ", 1, true), calls)
end)

test("a failed read keeps its result in each of the readers", function()
    -- Refuse the In Progress list and check next goes on, with one ranking warning and no overlap
    local export = export_with_files(OVERLAP_FILES, FLIGHT)
    local root, home = sandbox({ export = export, detail = FLOW_DETAIL })
    override(root, {
        { path = `*/tasks?limit=1000&column_id={PROGRESS_COLUMN}*`, status = 500, body = "{}" },
    })
    local out, code, errors = dev(root, home, { "board", "next" }, { split = true })
    eq(code, 0, errors)
    ok(out:find("11111111  Ready", 1, true), out)
    ok(errors:find("open columns could not be read", 1, true), errors)
    eq(errors:find("overlaps", 1, true), nil)

    -- Refuse the Ready list and check the chain walk returns the message
    local links = '[{"kind":"blocked_by","target_id":"' .. ID_C .. '"}]'
    root, home = sandbox({ links = links })
    override(root, {
        { path = `*/tasks?limit=1000&column_id={READY_COLUMN}*`, status = 500, body = "{}" },
    })
    out, code = dev(root, home, { "board", "next" })
    eq(code, 1, out)
    ok(out:find("Pomb answered 500", 1, true), out)

    -- Refuse the blocker's task and check the chain walk returns the message
    root, home = sandbox({ links = links })
    override(root, { { path = "/api/tasks/" .. ID_C, status = 500, body = "{}" } })
    out, code = dev(root, home, { "board", "next" })
    eq(code, 1, out)
    ok(out:find("Pomb answered 500", 1, true), out)

    -- Refuse the open columns and check the name lookup returns the message
    root, home = sandbox()
    override(root, { { path = "*/tasks?limit=1000&column_id=*", status = 500, body = "{}" } })
    export_fetches(
        root,
        home,
        "local none, why = b:add('First', 'Backlog', {once = true}); "
            .. "assert(none == nil and why:find('500', 1, true), why)"
    )

    -- Refuse the Release list and check the proof read stopped there and no comment was read
    root, home = release_sandbox({
        { path = `*/tasks?limit=1000&column_id={RELEASE_COLUMN}*`, status = 500, body = "{}" },
    })
    dev(root, home, { "board", "check", ID_A, "--expect-fail" })
    local calls = requests(root)
    ok(calls:find("column_id=" .. RELEASE_COLUMN, 1, true), calls)
    eq(calls:find(`/api/tasks/{RELEASE_ID}/comments`, 1, true), nil)
end)

test("a failed read-back of a converted card returns the read's message", function()
    -- Make the card unreadable once an outcome was added
    local card = sample()[1]
    card.description = "Why.\n\n## Done when\n\n- [ ] It works (check: dev test)\n"
    local backend = fake({ card })
    local read = backend.card
    function backend:card(id)
        if #self.calls > 0 then
            return nil, "boom"
        end
        return read(self, id)
    end

    -- Convert the checklist and check the message is the read's
    local result = board.run("outcome", { "11111111-a", "--convert" }, backend)
    eq(result.code, 1)
    eq(result.message, "Boom.")
end)
