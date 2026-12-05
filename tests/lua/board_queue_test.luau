--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local READY_COLUMN = board_support.READY_COLUMN
local DETAIL = board_sandbox_support.DETAIL
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local TASK = board_sandbox_support.TASK
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local link_a = board_sandbox_support.link_a
local block_with = board_sandbox_support.block_with
local queue_file = board_sandbox_support.queue_file
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local SUBTASKS_EXPORT = board_sandbox_support.SUBTASKS_EXPORT

test("discard queues each step it could not take, in order, once", function()
    -- Let the comment through and fail every later task write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path:find("/api/tasks/", 1, true) ~= nil
                end,
            },
            { prepend = { { path = "*/api/tasks/*", status = -1 } } },
        },
    })

    -- Discard the card
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })
    eq(code, 0, out)
    eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check each step that failed was queued in order
    local queued = assert(fs.read(queue_file(home)))
    local note = assert(queued:find('"note"', 1, true), queued)
    local label = assert(queued:find('"label"', note, true), queued)
    local move = assert(queued:find('"discard_move"', label, true), queued)
    ok(queued:find('"Dropped"', 1, true) and move > label, queued)
end)

test("discard does not queue the note again once it has been posted", function()
    -- Let the comment through and fail every later task write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path == "*/comments"
                end,
            },
            {
                transform = function(route)
                    if route.path:find("/api/tasks/", 1, true) or route.path == "*" then
                        route.status = 502
                    end
                    return route
                end,
            },
        },
    })

    -- Discard the card
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })
    eq(code, 0)
    eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check the posted note was not queued again
    local queued = assert(fs.read(queue_file(home)))
    ok(not queued:find('"note"', 1, true), queued)
    ok(queued:find('"label"', 1, true) < queued:find('"discard_move"', 1, true), queued)
end)

test("move to Done on a Pomb board names the open outcomes, and discard still closes it", function()
    -- Seed a card with an unticked outcome
    local root, home = sandbox({ export = SUBTASKS_EXPORT })

    -- Move the card to Done and check the open outcomes are named
    local out, code = dev(root, home, { "board", "move", "11111111", support.Column.DONE })
    eq(code, 1, out)
    ok(out:find("1 of 2 outcomes are unticked (1. A works)", 1, true), out)
    ok(not requests(root):find("/move", 1, true), requests(root))

    -- Discard the card and check it closed
    out, code = dev(root, home, { "board", "discard", "11111111" })
    eq(code, 0, out)
    eq(out, "discarded 11111111\n")
end)

test("move to Done on a Pomb board refuses subtasks dev cannot read", function()
    -- Seed a card whose subtasks are not a list
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = "yellow-id",
            labels = { "docs" },
            description = "Why.",
            subtasks = '"oops"',
        })
        .. "]}"
    local root, home = sandbox({ export = export })

    -- Move the card to Done
    local out, code = dev(root, home, { "board", "move", "11111111", support.Column.DONE })

    -- Check the move was refused and sent nothing
    eq(code, 1, out)
    ok(out:find("cannot be read from Pomb", 1, true), out)
    ok(not requests(root):find("/move", 1, true), requests(root))
end)

test("outcome sends the claim's fence on the subtask call", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    eq(code, 0, out)

    -- Tick an outcome as the reviewer
    out, code =
        dev(root, home, { "board", "outcome", "11111111-a", "--tick", "1", "--as", "reviewer" })
    eq(code, 0, out)

    -- Check the subtask call carried the claim's fence
    local patch = block_with(
        requests(root),
        "PATCH /api/tasks/" .. ID_A .. "/subtasks/" .. support.READY_OUTCOMES[1].id
    )
    ok(patch and patch:find("If-Owner-Fence: 7", 1, true), requests(root))
    ok(patch:find('body={"done":true}', 1, true), patch)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

test("a renamed Pomb board is read through the column map and is_done", function()
    -- Rename the Ready column and add an old Done column
    local detail = DETAIL:gsub('"Ready"', '"Next"'):gsub(
        '"Done","is_done":true}',
        '"Shipped","is_done":true},{"id":"col-old","name":"Old","is_done":true}'
    )
    local root, home = sandbox({
        detail = detail,
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
            "[board.columns]",
            'ready = "Next"',
            "",
        }, "\n"),
    })

    -- Ask for the next card through the renamed column
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "11111111  Next  1 Pomodoro  docs  First  2 comments, 1 the owner's",
            link_a(root),
            "",
        }, "\n")
    )
    ok(requests(root):find("ready=true&column_id=col-ready", 1, true), requests(root))

    -- List each column by its name or its is_done flag
    out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    eq(code, 0, out)
    ok(out:find("Next", 1, true), out)
    out, code = dev(root, home, { "board", "ls", "--column", "old" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "ls", "--column", support.COLUMN_NAME.PROGRESS })
    eq(code, 0, out)
end)

test("board-columns-collision refuses two stages on one column and loads the rest", function()
    -- Refuse Ready mapped onto the Review column
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
            "[board.columns]",
            'ready = "Review"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "next" })
    ok(code ~= 0, out)
    ok(out:find("`ready`", 1, true), out)
    ok(out:find("`review`", 1, true), out)
    ok(out:find("`Review`", 1, true), out)

    -- Refuse the same collision when the case differs
    root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
            "[board.columns]",
            'ready = "review"',
            "",
        }, "\n"),
    })
    out, code = dev(root, home, { "board", "next" })
    ok(code ~= 0, out)
    ok(out:find("both map", 1, true), out)

    -- Load the rest of the board when Ready is mapped to a free column
    root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
            "[board.columns]",
            'ready = "Next"',
            "",
        }, "\n"),
    })
    out, code = dev(root, home, { "board", "ls" })
    ok(not out:find("both map", 1, true), out)

    -- Load a board with no column map
    root, home = sandbox()
    out, code = dev(root, home, { "board", "ls" })
    eq(code, 0, out)
end)

test("next never offers the landing turn card on a pomb board", function()
    -- Seed a board whose only card is the landing turn
    local root, home = sandbox({ task = TASK:gsub('"First"', '"landing turn"') })

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })

    -- Check no card is offered
    eq(code, 0, out)
    eq(out, "No ready cards.\n")
end)

test("next asks for the unclaimed unblocked top of Ready", function()
    -- Set up a board with a ready card
    local root, home = sandbox()

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 0)
    eq(
        out,
        table.concat({
            "11111111  "
                .. support.COLUMN_NAME.READY
                .. "  1 Pomodoro  docs  First  2 comments, 1 the owner's",
            link_a(root),
            "",
        }, "\n")
    )

    -- Check the request asked for an unclaimed ready card
    ok(
        requests(root):find(
            "/api/boards/board-1/tasks?limit=50&claimed=false&ready=true&column_id=col-ready",
            1,
            true
        ),
        requests(root)
    )
end)
