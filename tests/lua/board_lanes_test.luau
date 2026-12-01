--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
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
local DETAIL = board_sandbox_support.DETAIL
local export_with_first_card = board_sandbox_support.export_with_first_card
local PLANNED_TEXT = board_sandbox_support.PLANNED_TEXT
local READY_FIELDS = board_sandbox_support.READY_FIELDS
local SUBTASKS = board_sandbox_support.SUBTASKS
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local QUESTION_COMMENT = board_sandbox_support.QUESTION_COMMENT

local LANES = '"swimlanes":[{"id":"lane-parity","name":"Parity"},'
    .. '{"id":"lane-fixes","name":"Fixes"}]'

local ARCHIVED_LANES = '"swimlanes":[{"id":"lane-parity","name":"Parity"},'
    .. '{"id":"lane-fixes","name":"Fixes","archived":true}]'

local function laned(lane_fields, lanes)
    local tasks = {}
    for _, task in ipairs(lane_fields) do
        local column_id = task.column or READY_COLUMN
        tasks[#tasks + 1] = support.pomb_export_task({
            id = task.id,
            name = task.name,
            column_id = column_id,
            swimlane_id = task.lane,
            position = task.position,
            color_id = false,
        })
    end
    return sandbox({
        detail = (DETAIL:gsub('"swimlanes":%[%]', lanes or LANES, 1)),
        export = '{"tasks":[' .. table.concat(tasks, ",") .. "]}",
    })
end

local LANED_TASKS = {
    { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
    { id = ID_B, name = "Bravo", lane = "lane-parity", position = 3 },
    { id = ID_C, name = "Charlie", lane = "lane-parity", position = 2 },
}

testing.test("pomb orders cards by lane then position", function()
    -- Hold cards in two lanes
    local root, home = laned(LANED_TASKS)

    -- List the Ready column
    local out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    testing.eq(code, 0, out)

    -- Read each row's lane and name
    local rows = {}
    local pattern = support.COLUMN_NAME.READY .. "%s+(%S+)%s+%S+%s+%S+%s+(%S+)"
    for lane, name in out:gmatch(pattern) do
        rows[#rows + 1] = lane .. " " .. name
    end

    -- Expect the lanes in order and the cards by position
    testing.eq(rows, { "Parity Charlie", "Parity Bravo", "Fixes Alpha" })
end)

testing.test("pomb puts column order before lane order", function()
    -- Hold cards in two lanes with one in the Backlog
    local root, home = laned({
        { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
        { id = ID_B, name = "Bravo", lane = "lane-parity", position = 3 },
        {
            id = ID_C,
            name = "Charlie",
            lane = "lane-fixes",
            position = 2,
            column = BACKLOG_COLUMN,
        },
    })

    -- List every column
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 0, out)

    -- Read each row's name
    local names = {}
    for line in out:gmatch("[^\n]+") do
        names[#names + 1] = line:match("(%S+)$")
    end

    -- Expect the column order to come before the lane order
    testing.eq(names, { "Charlie", "Bravo", "Alpha" })
end)

testing.test("pomb sorts a card in an unknown lane last with no lane name", function()
    -- Hold a card in a lane the board lacks beside the laned cards
    local tasks = { { id = ID_D, name = "Delta", lane = "lane-gone", position = 0 } }
    for _, task in ipairs(LANED_TASKS) do
        tasks[#tasks + 1] = task
    end
    local root, home = laned(tasks)

    -- List the Ready column
    local out = dev(root, home, { "board", "ls", "--column", support.Column.READY })

    -- Read each row's lane and name
    local rows = {}
    local pattern = support.COLUMN_NAME.READY .. "%s+(%S+)%s+%S+%s+%S+%s+(%S+)"
    for lane, name in out:gmatch(pattern) do
        rows[#rows + 1] = lane .. " " .. name
    end

    -- Expect the unknown lane last with no lane name
    testing.eq(rows, { "Parity Charlie", "Parity Bravo", "Fixes Alpha", "- Delta" })
end)

testing.test("ls and show print the lane of a card", function()
    local root, home = laned(LANED_TASKS)
    local out = dev(root, home, { "board", "show", "11111111-a" })
    testing.ok(out:find(support.COLUMN_NAME.READY .. "  Fixes  ", 1, true), out)
    root, home = sandbox()
    out = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    testing.ok(not out:find("Fixes", 1, true), out)
    testing.ok(not out:find("Parity", 1, true), out)
end)

testing.test("add with a lane puts the card in that lane", function()
    -- Hold a laned board
    local root, home = laned(LANED_TASKS)

    -- Build an add with no lane
    local args = {
        "board",
        "add",
        "New",
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--done-when",
        "a",
    }

    -- Add it and expect no lane sent
    local out, code = dev(root, home, args)
    testing.eq(code, 0, out)
    testing.ok(not requests(root):find("swimlane_id", 1, true), requests(root))

    -- Add it again with a lane and expect that lane sent
    table.insert(args, "--lane")
    table.insert(args, "fixes")
    out, code = dev(root, home, args)
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"swimlane_id":"lane-fixes"', 1, true), requests(root))
end)

testing.test("move keeps the lane unless a lane is given", function()
    -- Hold a laned board
    local root, home = laned(LANED_TASKS)

    -- Move a card with no lane given and expect none sent
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.ICEBOX })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/api/tasks/" .. ID_A .. "/move", 1, true), out)
    testing.ok(not requests(root):find("swimlane_id", 1, true), requests(root))

    -- Move a card with a lane and expect that lane sent
    out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.ICEBOX, "--lane", "Parity" }
    )
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"swimlane_id":"lane-parity"', 1, true), requests(root))
end)

testing.test("ls and next with a lane list only that lane", function()
    -- Hold a laned board
    local root, home = laned(LANED_TASKS)

    -- List a column for one lane
    local out, code =
        dev(root, home, { "board", "ls", "--column", support.Column.READY, "--lane", "parity" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Charlie", 1, true) and out:find("Bravo", 1, true), out)
    testing.ok(not out:find("Alpha", 1, true), out)

    -- Ask for the next card of another lane
    out, code = dev(root, home, { "board", "next", "--lane", "Fixes" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("&swimlane_id=lane-fixes", 1, true), requests(root))
end)

testing.test("a lane the board lacks is refused", function()
    -- Hold a laned board
    local root, home = laned(LANED_TASKS)

    -- Name a lane it lacks in four commands
    for _, args in ipairs({
        { "board", "ls", "--lane", "Features" },
        { "board", "next", "--lane", "Features" },
        { "board", "move", "11111111-a", support.Column.ICEBOX, "--lane", "Features" },
        { "board", "add", "New", "--lane", "Features" },
    }) do
        local out, code = dev(root, home, args)
        testing.eq(code, 2, out)
        testing.ok(out:find("Unknown lane Features. The lanes are Parity, Fixes.", 1, true), out)
    end

    -- Name a lane on a board with no lanes
    root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls", "--lane", "Parity" })
    testing.eq(code, 2, out)
    testing.ok(out:find("The board has no lanes", 1, true), out)
end)

testing.test("pomb next asks each lane in lane order", function()
    local root, home = laned(LANED_TASKS)
    local _, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0)
    local calls = requests(root)
    local parity = calls:find("&swimlane_id=lane-parity", 1, true)
    testing.ok(parity, calls)
    local fixes = calls:find("&swimlane_id=lane-fixes", 1, true)
    testing.ok(fixes == nil or parity < fixes, calls)
end)

testing.test("pomb next-last-pass asks each lane, then once with no lane filter", function()
    local root, home = laned(LANED_TASKS)
    override(root, { { path = "*?*swimlane_id=*", body = '{"items":[],"next_cursor":null}' } })
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    local calls = requests(root)
    local parity = calls:find("&swimlane_id=lane-parity", 1, true)
    local fixes = calls:find("&swimlane_id=lane-fixes", 1, true)
    testing.ok(parity and fixes and parity < fixes, calls)
    local last_ready
    for line in calls:gmatch("[^\n]+") do
        if line:find("ready=true", 1, true) then
            last_ready = line
        end
    end
    testing.ok(last_ready and not last_ready:find("swimlane_id", 1, true), calls)
    testing.ok(calls:find(last_ready, 1, true) > fixes, calls)
end)

testing.test("pomb next on a one lane board sends no lane filter", function()
    local root, home = sandbox()
    local _, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0)
    testing.eq(requests(root):find("swimlane_id", 1, true), nil)
end)

testing.test("board-ls-archived-lane", function()
    local root, home = laned(LANED_TASKS, ARCHIVED_LANES)
    local out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    testing.eq(code, 0, out)
    testing.ok(out:find("Charlie", 1, true) and out:find("Bravo", 1, true), out)
    testing.ok(not out:find("Alpha", 1, true), out)
    out, code =
        dev(root, home, { "board", "ls", "--column", support.Column.READY, "--lane", "Fixes" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Alpha", 1, true), out)
    testing.ok(not out:find("Bravo", 1, true), out)
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Alpha", 1, true), out)
end)

testing.test("board-next-archived-lane", function()
    local only_archived = {
        { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
    }
    local root, home = laned(only_archived, ARCHIVED_LANES)
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(not out:find(ID_A:sub(1, 8), 1, true), out)
    testing.ok(not requests(root):find("&swimlane_id=lane-fixes", 1, true), requests(root))
    root, home = laned(LANED_TASKS, ARCHIVED_LANES)
    out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(not out:find(ID_A:sub(1, 8), 1, true), out)
end)

testing.test("pomb next skips a Ready card whose question is unanswered", function()
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("pomb next offers a Ready card whose question is answered", function()
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format('{"choice":1}')))
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Ready", 1, true), out)
end)

testing.test("pomb move to Ready refuses a card with an unanswered question", function()
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
    })
    local root, home = sandbox({ export = export })
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.READY })
    testing.eq(code, 1, out)
    testing.ok(out:find("unanswered question, comment qqqqqqqq", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("pomb next falls through to the next lane when one has no card", function()
    local root, home = laned(LANED_TASKS)
    override(
        root,
        { { path = "*?*swimlane_id=lane-parity*", body = '{"items":[],"next_cursor":null}' } }
    )
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find(ID_A:sub(1, 8), 1, true), out)
    local calls = requests(root)
    testing.ok(calls:find("&swimlane_id=lane-fixes", 1, true), calls)
end)
