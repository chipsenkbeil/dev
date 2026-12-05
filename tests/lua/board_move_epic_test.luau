--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local PROGRESS_COLUMN = board_support.PROGRESS_COLUMN
local READY_COLUMN = board_support.READY_COLUMN
local LEAD_USER = board_support.LEAD_USER
local DETAIL = board_sandbox_support.DETAIL
local COLORS = board_sandbox_support.COLORS
local export_with_first_card = board_sandbox_support.export_with_first_card
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local base_url = board_sandbox_support.base_url
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local request_count = board_sandbox_support.request_count
local queue_file = board_sandbox_support.queue_file
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local SUBTASKS_EXPORT = board_sandbox_support.SUBTASKS_EXPORT
local BACKLOG_EXPORT = board_sandbox_support.BACKLOG_EXPORT
local WORK_SECRET = board_sandbox_support.WORK_SECRET
local LEAD_SECRET = board_sandbox_support.LEAD_SECRET
local epic_sandbox = board_sandbox_support.epic_sandbox
local export_with_subtasks_card = board_sandbox_support.export_with_subtasks_card
local two_tokens = board_sandbox_support.two_tokens

testing.test("a worker's move of an epic into Done is refused before the move", function()
    local root, home = epic_sandbox(2, true)
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = "dotfiles/implementer/82f0e002/1" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("Only the lead closes an epic", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

local function epic_on_other_board()
    -- Start from an epic that two tickets close
    local root, home = epic_sandbox(2, true)

    -- Add a second board
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-2","name":"General","archived":false}]'
        )
    )

    -- Give it the columns of the first
    assert(
        fs.write(
            root .. "/general.json",
            (DETAIL:gsub('"id":"board%-1","name":"dotfiles"', '"id":"board-2","name":"General"'))
        )
    )
    return root, home
end

testing.test("the lead closes an epic given as BOARD:PREFIX with the lead token", function()
    local root, home = epic_on_other_board()
    local out, code = dev(
        root,
        home,
        { "board", "move", "General:11111111", support.Column.DONE },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    local sent = block_with(requests(root), "/move") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the move did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
end)

testing.test(
    "a worker's move of a BOARD:PREFIX epic into Done is refused before it is sent",
    function()
        local root, home = epic_on_other_board()
        local out, code = dev(
            root,
            home,
            { "board", "move", "General:11111111", support.Column.DONE },
            { agent = "dotfiles/implementer/82f0e002/1" }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead closes an epic", 1, true), out)
        testing.eq(block_with(requests(root), "/move"), nil)
        testing.eq(requests(root):find("/move", 1, true), nil)
    end
)

local function across_sandbox(opts)
    -- Derive the second board's columns from the first's
    opts = opts or {}
    local root, home = sandbox({ export = opts.export })
    local general = DETAIL
        :gsub('"id":"board%-1","name":"dotfiles"', '"id":"board-2","name":"General"')
        :gsub('"id":"col%-', '"id":"g-col-')

    -- Write the files the second board answers from
    for name, body in pairs({
        ["boards.json"] = '[{"id":"board-1","name":"dotfiles","archived":false},'
            .. '{"id":"board-2","name":"General","archived":false}]',
        ["general.json"] = general,
        ["general_colors.json"] = opts.colors or COLORS,
        ["general_fields.json"] = opts.fields or support.FIELDS,
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Route the palette and field requests of the second board
    override(root, {
        { path = "*/board-2/colors", body = opts.colors or COLORS },
        { path = "*/board-2/fields", body = opts.fields or support.FIELDS },
    })
    return root, home
end

local function move_across(root, home, column)
    return dev(root, home, { "board", "move", "11111111-a", column, "--to-board", "General" })
end

testing.test("move to board moves a card to the named column of the other board", function()
    -- Give two boards with the same palette and fields
    local root, home = across_sandbox()

    -- Move a card to Backlog on the other board
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Backlog on board General\n")

    -- Expect the move request to name the other board's column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"g-col-backlog"', 1, true), calls)
end)

testing.test("move to board refuses a target with a different palette", function()
    local root, home = across_sandbox({ colors = COLORS:gsub('"Two"', '"Deux"') })
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("Board General has a different palette", 1, true), out)
    testing.ok(out:find("Two (green)", 1, true), out)
    testing.ok(out:find("Deux (green)", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses a target missing a field key", function()
    local root, home = across_sandbox({
        fields = '[{"id":"f1","key":"runner.checks","label":"Checks","kind":"table",'
            .. '"options":[],"columns":[],"required":true}]',
    })
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("Board General lacks the field keys", 1, true), out)
    testing.ok(out:find("runner.allow", 1, true), out)
    testing.ok(out:find("runner.files", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses a missing column and a Done column", function()
    -- Give two boards with the same palette and fields
    local root, home = across_sandbox()

    -- Refuse a column the other board lacks
    local out, code = move_across(root, home, "Nowhere")
    testing.eq(code, 1, out)
    testing.eq(out, "Board General has no Nowhere column.\n")

    -- Refuse a Done column and expect no move request
    out, code = move_across(root, home, "Done")
    testing.eq(code, 1, out)
    testing.ok(out:find("is a Done column", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board moves a Done card to the Done column of the other board", function()
    -- Seed a Done card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = support.column_id(support.Column.DONE) }),
    })

    -- Move the card to the Done column of the other board
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Done on board General\n")

    -- Check the move request named the other board's Done column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"g-col-done"', 1, true), calls)
end)

testing.test("move to board reads no list of either board", function()
    -- Seed a Done card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = support.column_id(support.Column.DONE) }),
    })

    -- Move the card to the other board
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 0, out)

    -- Check no list or export was fetched
    local log = requests(root)
    testing.eq(log:find("export-data", 1, true), nil, log)
    testing.eq(log:find("/tasks?", 1, true), nil, log)
    testing.eq(request_count(log), 11, log)
end)

testing.test("move to board refuses an open card a move into the Done column", function()
    -- Seed an open card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = PROGRESS_COLUMN }),
    })

    -- Try to move the card into the other board's Done column
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 1, out)
    testing.ok(out:find("is a Done column", 1, true), out)

    -- Check nothing moved
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses the flags that only apply to one board", function()
    -- Set up two boards
    local root, home = across_sandbox()

    -- Move across boards with a lane flag
    local out, code = dev(root, home, {
        "board",
        "move",
        "11111111-a",
        "Backlog",
        "--to-board",
        "General",
        "--lane",
        "x",
    })

    -- Check the flags were refused before any move
    testing.eq(code, 2, out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board of a claimed card sends the claim fence", function()
    -- Claim the card, which holds fence 7
    local root, home = across_sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    local taken = #requests(root)

    -- Move the card to the other board
    out, code = move_across(root, home, "Backlog")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Backlog on board General\n")

    -- Check the move request carried the fence
    local moved = block_with(requests(root):sub(taken + 1), "/move")
    testing.ok(moved and moved:find("If-Owner-Fence: 7", 1, true), moved)

    -- Give the claim back
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("move to board of a claimed card prints Pomb's stale fence refusal", function()
    -- Claim the card, then make Pomb refuse the move
    local root, home = across_sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    local taken = #requests(root)
    override(root, {
        { path = "*/move", status = 409, body = '{"message":"the fence is stale"}' },
    })

    -- Move the card to the other board
    out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("the fence is stale", 1, true), out)

    -- Check the move carried the fence and the only other write was a renew of the claim
    local log = requests(root):sub(taken + 1)
    testing.ok(block_with(log, "/move"):find("If-Owner-Fence: 7", 1, true), log)
    for line in log:gmatch("[^\n]+") do
        if line:find("^[A-Z]+ ") and not line:find("^GET ") then
            testing.ok(line:find("/move ", 1, true) or line:find("/owner/renew ", 1, true), line)
        end
    end

    -- Give the claim back
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("the lead's close of an epic names the open children", function()
    -- Seed an epic with an open child
    local root, home = epic_sandbox(1, true)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the close was refused and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("1 of 2 children are open", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
end)

testing.test(
    "a full id resolves an epic whose children are closed with its outcomes unticked",
    function()
        -- Seed an epic whose children are closed
        local root, home = epic_sandbox(2, false)

        -- Close the epic by its full id as the lead
        local out, code = dev(
            root,
            home,
            { "board", "move", ID_A, support.Column.DONE },
            { agent = LEAD }
        )

        -- Check the close went through
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to Done\n")
    end
)

testing.test("closed epic moves to Done with its outcomes unticked on Pomb", function()
    -- Seed an epic whose children are closed
    local root, home = epic_sandbox(2, false)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the move reached Pomb
    testing.eq(code, 0, out)
    testing.ok(block_with(requests(root), "/move") ~= nil, "the move was not sent")
end)

testing.test("an unplanned epic with every child Done is closed with the lead token", function()
    -- Seed an unsized epic with no sections whose children are all Done
    local export = export_with_subtasks_card({
        color_id = false,
        description = "loose",
        subtasks = "[]",
        kind = "epic",
    })
    local task = '{"id":"'
        .. ID_A
        .. '","name":"First","column_id":"'
        .. READY_COLUMN
        .. '","kind":"epic","children_total":2,"children_done":2,"labels":[]}'
    local root, home = sandbox({ export = export, task = task, user = LEAD_USER })
    two_tokens(root)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the move went out on the lead token alone
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Done\n")
    local sent = block_with(requests(root), "/move") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the move did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
end)

testing.test("the lead's close of an epic with no lead token set names epics.manage", function()
    -- Seed an epic with open children
    local root, home = epic_sandbox(2, true)

    -- Configure the board with the worker token only
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            'url = "' .. base_url(root) .. '"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    ))

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the refusal names the permission and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("epics.manage", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
end)

testing.test("the lead's close of an epic is not queued when Pomb is unreachable", function()
    -- Make every move fail to connect
    local root, home = epic_sandbox(2, true)
    override(root, { { path = "*/move", status = 0 } })

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the failure left no queued write
    testing.eq(code, 1, out)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("outcome past the last subtask exits 1 and changes nothing", function()
    -- Seed a card with two outcomes
    local root, home = sandbox({ export = SUBTASKS_EXPORT })

    -- Tick an outcome past the last one
    local out, code = dev(root, home, { "board", "outcome", "11111111", "--tick", "3" })
    testing.eq(code, 1)
    testing.ok(out:find("The card has 2 outcomes. There is no outcome 3.", 1, true), out)

    -- Check no write was sent
    testing.eq(requests(root):find("PATCH /", 1, true), nil)
end)

testing.test("outcome queues a tick but not an append when the write cannot reach Pomb", function()
    -- Make every subtask write fail
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    override(root, { { path = "*/subtasks*", status = 502 } })

    -- Append an outcome and check it was not queued
    local out, code = dev(root, home, { "board", "outcome", "11111111", "C works" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)

    -- Delete an outcome as the lead and check it was not queued
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)

    -- Tick an outcome as a worker and check the tick was queued
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/b" }
    )
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(queued:find('"outcome"', 1, true) and queued:find('"--tick"', 1, true), queued)
    testing.ok(queued:find('"--as"', 1, true) and queued:find('"project-run/b"', 1, true), queued)
end)

testing.test("outcome --rename is never queued when the write cannot reach Pomb", function()
    -- Make every subtask write fail to connect
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { { path = "*/subtasks*", status = 0 } })

    -- Rename an outcome
    local out, code =
        dev(root, home, { "board", "outcome", "11111111", "--rename", "1", "New", "--reason", "r" })

    -- Check the rename was refused and not queued
    testing.eq(code, 1, out)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("an unclaimed card's tick ignores an invalid DEV_AGENT", function()
    -- Seed an unclaimed card with outcomes
    local root, home = sandbox({ export = SUBTASKS_EXPORT })

    -- Tick an outcome under an invalid agent name
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "bad name" }
    )

    -- Check the tick went through
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 1 ticked\n", out)
    testing.ok(requests(root):find('body={"done":true}', 1, true), out)
end)

testing.test("rename is queued while Pomb is unreachable", function()
    -- Make every task write fail
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { { path = "*/api/tasks/*", status = 502 } })

    -- Rename the card
    local out, code = dev(root, home, { "board", "rename", "11111111", "Better", "title" })
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check the rename was queued
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(queued:find('"rename"', 1, true) and queued:find('"Better"', 1, true), queued)
end)

testing.test("a request the fake resets and stops on reads as a refused connect", function()
    for _ = 1, 20 do
        -- Reset the connection on the task read once the colors are read
        local root, home = sandbox({ export = SUBTASKS_EXPORT })
        override(root, {
            steps = {
                {
                    advance = function(route)
                        return route.path:find("/colors", 1, true) ~= nil
                    end,
                },
                { prepend = { { path = "*/api/tasks/*", status = -1 } } },
            },
        })

        -- Show the card
        local out, code = dev(root, home, { "board", "show", "11111111" })

        -- Check the reset read as a refused connect
        testing.eq(code, 1, out)
        testing.ok(out:find("(curl exit 7)", 1, true), out)
    end
end)
