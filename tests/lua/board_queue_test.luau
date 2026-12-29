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
local restart_server = board_sandbox_support.restart_server
local requests = board_sandbox_support.requests
local link_a = board_sandbox_support.link_a
local block_with = board_sandbox_support.block_with
local queue_file = board_sandbox_support.queue_file
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local SUBTASKS_EXPORT = board_sandbox_support.SUBTASKS_EXPORT

local function queue_left(home)
    return fs.read(queue_file(home)) or ""
end

test("discard queues each step it could not take, move first, in order, once", function()
    -- Let the card lookup through and fail every later task write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route: support.Route)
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
    local move = assert(queued:find('"discard_move"', 1, true), queued)
    local label = assert(queued:find('"label"', move, true), queued)
    local note = assert(queued:find('"note"', label, true), queued)
    ok(queued:find('"Dropped"', label, true) < note, queued)
end)

test("discard warns and exits 0 when the note is refused after the move", function()
    -- Seed a Pomb that refuses every comment write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        prepend = {
            { method = "POST", path = "*/comments", status = 400, body = '{"message":"row cap"}' },
        },
    })

    -- Discard the card with a reason
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })

    -- Check the card moved, the warning names the note and nothing was queued
    eq(code, 0, out)
    ok(out:find("Moved, but the note was not written.", 1, true), out)
    ok(out:find("discarded 11111111", 1, true), out)
    ok(requests(root):find("/move", 1, true), requests(root))
    ok(not fs.exists(queue_file(home)), "queued a step")
end)

test("discard queues the label and the note when Pomb is unreachable after the move", function()
    -- Seed a Pomb that drops every label write after the move went through
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { prepend = { { method = "PATCH", path = "*/api/tasks/*", status = -1 } } })

    -- Discard the card with a reason
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })

    -- Check the card moved and the label and the note were queued without the move
    eq(code, 0, out)
    eq(out, "queued: Pomb unreachable, will sync\n")
    ok(requests(root):find("/move", 1, true), requests(root))
    local queued = assert(fs.read(queue_file(home)))
    eq(queued:find('"discard_move"', 1, true), nil)
    local label = assert(queued:find('"label"', 1, true), queued)
    ok(queued:find('"note"', label, true), queued)

    -- Bring Pomb back and check the sync replays both
    override(root, nil)
    restart_server(root, home)
    out, code = dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced label 11111111", 1, true), out)
    ok(out:find("synced note 11111111", 1, true), out)
    ok(requests(root):find("PATCH /api/tasks/", 1, true), requests(root))
    ok(requests(root):find("Dropped", 1, true), requests(root))
    eq(queue_left(home), "")
end)

test("discard queues only the note when Pomb is unreachable for the note write", function()
    -- Seed a Pomb that drops every comment write after the move went through
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { prepend = { { method = "POST", path = "*/comments", status = -1 } } })

    -- Discard the card with a reason
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })

    -- Check the card moved and only the note was queued
    eq(code, 0, out)
    eq(out, "queued: Pomb unreachable, will sync\n")
    ok(requests(root):find("/move", 1, true), requests(root))
    local queued = assert(fs.read(queue_file(home)))
    eq(queued:find('"discard_move"', 1, true), nil)
    eq(queued:find('"label"', 1, true), nil)
    ok(queued:find('"note"', 1, true), queued)

    -- Bring Pomb back and check the sync replays the note
    override(root, nil)
    restart_server(root, home)
    out, code = dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced note 11111111", 1, true), out)
    ok(requests(root):find("POST /api/tasks/", 1, true), requests(root))
    ok(requests(root):find("Dropped", 1, true), requests(root))
    eq(queue_left(home), "")
end)

local TICKED_EXPORT = (SUBTASKS_EXPORT:gsub('"done":%a+', '"done":true'))

test(
    "a no-change close of a card Pomb refuses to label moves first, then labels and notes",
    function()
        -- Seed a Pomb that refuses every label write until the card has moved
        local root, home = sandbox({ export = TICKED_EXPORT })
        override(root, {
            steps = {
                {
                    prepend = {
                        { method = "POST", path = "*/move", body = '{"ok":true}', advance = true },
                        {
                            method = "PATCH",
                            path = "*/api/tasks/*",
                            status = 409,
                            body = '{"message":"at most 1048576 bytes in one task"}',
                        },
                    },
                },
                {},
            },
        })

        -- Close the card as no-change
        local out, code = dev(root, home, { "board", "move", "11111111", "done", "--no-change" })

        -- Check the move went first, then the label, then the done note
        eq(code, 0, out)
        ok(out:find("moved 11111111 to Done", 1, true), out)
        ok(not out:find("was not written", 1, true), out)
        local sent = requests(root)
        local move = assert(sent:find("/move", 1, true), sent)
        local label = assert(sent:find("PATCH /api/tasks/", move, true), sent)
        ok(sent:find("Closed with no change", label, true), sent)
        ok(not fs.exists(queue_file(home)), "queued a step")
    end
)

test(
    "a no-change close queues the label and the note when Pomb is unreachable after the move",
    function()
        -- Seed a Pomb that drops every label write
        local root, home = sandbox({ export = TICKED_EXPORT })
        override(root, { prepend = { { method = "PATCH", path = "*/api/tasks/*", status = -1 } } })

        -- Close the card as no-change
        local out, code = dev(root, home, { "board", "move", "11111111", "done", "--no-change" })

        -- Check the card moved and the label and the note were queued without the move
        eq(code, 0, out)
        eq(out, "queued: Pomb unreachable, will sync\n")
        ok(requests(root):find("/move", 1, true), requests(root))
        local queued = assert(fs.read(queue_file(home)))
        eq(queued:find('"move"', 1, true), nil)
        local label = assert(queued:find('"label"', 1, true), queued)
        ok(queued:find('"note"', label, true), queued)

        -- Bring Pomb back and check the sync replays both
        override(root, nil)
        restart_server(root, home)
        out, code = dev(root, home, { "board", "sync" })
        eq(code, 0, out)
        ok(out:find("synced label 11111111", 1, true), out)
        ok(out:find("synced note 11111111", 1, true), out)
        ok(requests(root):find("Closed with no change", 1, true), requests(root))
        eq(queue_left(home), "")
    end
)

test("a no-change close with a reason queues the done note with the reason", function()
    -- Seed a Pomb that drops every label write
    local root, home = sandbox({ export = TICKED_EXPORT })
    override(root, { prepend = { { method = "PATCH", path = "*/api/tasks/*", status = -1 } } })

    -- Close the card as no-change with a reason
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", "done", "--no-change", "--reason", "Done elsewhere" },
        { DEV_AGENT = "dotfiles/one" }
    )

    -- Check the queued note carries the run-by clause and the reason
    eq(code, 0, out)
    local queued = assert(fs.read(queue_file(home)))
    ok(queued:find("Closed with no change, run by dotfiles/one.", 1, true), queued)
    ok(queued:find("Reason: Done elsewhere", 1, true), queued)

    -- Bring Pomb back and check the sync posts the same text
    override(root, nil)
    restart_server(root, home)
    out, code = dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(requests(root):find("Reason: Done elsewhere", 1, true), requests(root))
    eq(queue_left(home), "")
end)

test("a no-change close queues only the note when Pomb drops the note after the label", function()
    -- Seed a Pomb that drops every comment write
    local root, home = sandbox({ export = TICKED_EXPORT })
    override(root, { prepend = { { method = "POST", path = "*/comments", status = -1 } } })

    -- Close the card as no-change
    local out, code = dev(root, home, { "board", "move", "11111111", "done", "--no-change" })

    -- Check the label went out and only the note was queued
    eq(code, 0, out)
    eq(out, "queued: Pomb unreachable, will sync\n")
    ok(requests(root):find("PATCH /api/tasks/", 1, true), requests(root))
    local queued = assert(fs.read(queue_file(home)))
    eq(queued:find('"label"', 1, true), nil)
    ok(queued:find('"note"', 1, true), queued)

    -- Bring Pomb back and check the sync replays the note
    override(root, nil)
    restart_server(root, home)
    out, code = dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced note 11111111", 1, true), out)
    eq(queue_left(home), "")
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
