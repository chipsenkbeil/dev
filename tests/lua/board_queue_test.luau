--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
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

testing.test("discard queues each step it could not take, in order, once", function()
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
    testing.eq(code, 0, out)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check each step that failed was queued in order
    local queued = assert(fs.read(queue_file(home)))
    local note = assert(queued:find('"note"', 1, true), queued)
    local label = assert(queued:find('"label"', note, true), queued)
    local move = assert(queued:find('"discard_move"', label, true), queued)
    testing.ok(queued:find('"Dropped"', 1, true) and move > label, queued)
end)

testing.test("discard does not queue the note again once it has been posted", function()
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
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check the posted note was not queued again
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(not queued:find('"note"', 1, true), queued)
    testing.ok(queued:find('"label"', 1, true) < queued:find('"discard_move"', 1, true), queued)
end)

testing.test(
    "move to Done on a Pomb board names the open outcomes, and discard still closes it",
    function()
        -- Seed a card with an unticked outcome
        local root, home = sandbox({ export = SUBTASKS_EXPORT })

        -- Move the card to Done and check the open outcomes are named
        local out, code = dev(root, home, { "board", "move", "11111111", support.Column.DONE })
        testing.eq(code, 1, out)
        testing.ok(out:find("1 of 2 outcomes are unticked (1. A works)", 1, true), out)
        testing.ok(not requests(root):find("/move", 1, true), requests(root))

        -- Discard the card and check it closed
        out, code = dev(root, home, { "board", "discard", "11111111" })
        testing.eq(code, 0, out)
        testing.eq(out, "discarded 11111111\n")
    end
)

testing.test("move to Done on a Pomb board refuses subtasks dev cannot read", function()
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
    testing.eq(code, 1, out)
    testing.ok(out:find("cannot be read from Pomb", 1, true), out)
    testing.ok(not requests(root):find("/move", 1, true), requests(root))
end)

testing.test("outcome sends the claim's fence on the subtask call", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)

    -- Tick an outcome as the reviewer
    out, code =
        dev(root, home, { "board", "outcome", "11111111-a", "--tick", "1", "--as", "reviewer" })
    testing.eq(code, 0, out)

    -- Check the subtask call carried the claim's fence
    local patch = block_with(
        requests(root),
        "PATCH /api/tasks/" .. ID_A .. "/subtasks/" .. support.READY_OUTCOMES[1].id
    )
    testing.ok(patch and patch:find("If-Owner-Fence: 7", 1, true), requests(root))
    testing.ok(patch:find('body={"done":true}', 1, true), patch)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a renamed Pomb board is read through the column map and is_done", function()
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
    testing.eq(code, 0, out)
    testing.eq(
        out,
        table.concat({
            "11111111  Next  1 Pomodoro  docs  First  2 comments, 1 the owner's",
            link_a(root),
            "",
        }, "\n")
    )
    testing.ok(requests(root):find("ready=true&column_id=col-ready", 1, true), requests(root))

    -- List each column by its name or its is_done flag
    out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    testing.eq(code, 0, out)
    testing.ok(out:find("Next", 1, true), out)
    out, code = dev(root, home, { "board", "ls", "--column", "old" })
    testing.eq(code, 0, out)
    out, code = dev(root, home, { "board", "ls", "--column", support.COLUMN_NAME.PROGRESS })
    testing.eq(code, 0, out)
end)

testing.test(
    "board-columns-collision refuses two stages on one column and loads the rest",
    function()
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
        testing.ok(code ~= 0, out)
        testing.ok(out:find("`ready`", 1, true), out)
        testing.ok(out:find("`review`", 1, true), out)
        testing.ok(out:find("`Review`", 1, true), out)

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
        testing.ok(code ~= 0, out)
        testing.ok(out:find("both map", 1, true), out)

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
        testing.ok(not out:find("both map", 1, true), out)

        -- Load a board with no column map
        root, home = sandbox()
        out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 0, out)
    end
)

testing.test("next never offers the landing turn card on a pomb board", function()
    -- Seed a board whose only card is the landing turn
    local root, home = sandbox({ task = TASK:gsub('"First"', '"landing turn"') })

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })

    -- Check no card is offered
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next asks for the unclaimed unblocked top of Ready", function()
    -- Set up a board with a ready card
    local root, home = sandbox()

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0)
    testing.eq(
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
    testing.ok(
        requests(root):find(
            "/api/boards/board-1/tasks?limit=50&claimed=false&ready=true&column_id=col-ready",
            1,
            true
        ),
        requests(root)
    )
end)
