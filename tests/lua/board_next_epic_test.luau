--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local LEAD = board_support.LEAD
local LIVE_LEASE = board_support.LIVE_LEASE
local V2 = board_support.V2
local LEAD_USER = board_support.LEAD_USER
local fake = board_support.fake
local aged = board_support.aged
local DETAIL = board_sandbox_support.DETAIL
local export_with_first_card = board_sandbox_support.export_with_first_card
local EXPORT = board_sandbox_support.EXPORT
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local PLANNED_DONE_EXPORT = board_sandbox_support.PLANNED_DONE_EXPORT
local WORKING_EXPORT = board_sandbox_support.WORKING_EXPORT
local requests = board_sandbox_support.requests
local link_a = board_sandbox_support.link_a
local curl_with = board_sandbox_support.curl_with
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local two_tokens = board_sandbox_support.two_tokens
local EPIC_TASK = board_sandbox_support.EPIC_TASK
local far_sandbox = board_sandbox_support.far_sandbox

testing.test("next skips an epic that has an open child", function()
    -- Seed an epic with an open child
    local root, home = sandbox({ task = EPIC_TASK:format(1) })

    -- Ask for the next card in each column and check the epic is skipped
    for _, args in ipairs({
        { "board", "next" },
        { "board", "next", "--column", support.Column.REVIEW },
    }) do
        local out, code = dev(root, home, args)
        testing.eq(code, 0, out)
        testing.ok(out:find("^No ", 1), out)
    end

    -- Reseed the epic with every child Done and check it is offered
    root, home = sandbox({ task = EPIC_TASK:format(3) })
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("First", 1, true), out)
end)

testing.test("ls marks an epic and its children", function()
    -- Seed an epic with one done child
    local export = EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1) })

    -- List the board and check only the epic is marked
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 0, out)
    testing.ok(out:find("[epic 2 of 3 open] First", 1, true), out)
    testing.eq(out:find("[epic", out:find("Second", 1, true), true), nil)

    -- Show the epic and check its kind and children
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("kind: epic, 2 open\n", 1, true), out)
    testing.ok(out:find("children: 1 of 3 done\n", 1, true), out)
end)

testing.test("an epic move is refused by the board settings", function()
    -- Seed an epic on a board with a WIP-limited Backlog
    local detail = DETAIL:gsub('"name":"Backlog"', '"name":"Backlog","wip_limit":2', 1)
        :gsub('{"id":"col%-blocked"', '{"id":"col-verify","name":"Verify"},%0', 1)
    local export = WORKING_EXPORT:gsub('"done":false', '"done":true'):gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home =
        sandbox({ export = export, task = EPIC_TASK:format(1), detail = detail, user = LEAD_USER })
    two_tokens(root)

    -- Move the epic into the limited and the Done columns
    for _, column in ipairs({ support.Column.BACKLOG, support.Column.DONE }) do
        local out, code = dev(
            root,
            home,
            { "board", "move", "11111111-a", column },
            { agent = LEAD }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("is an epic and cannot enter", 1, true), out)
        testing.ok(out:find("2 of 3 children are open.", 1, true), out)
    end

    -- Check no move was sent
    testing.eq(requests(root):find("/move", 1, true), nil)

    -- Move the epic into Review and check it went through
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/move", 1, true), requests(root))
end)

testing.test("an epic move reports the refusal Pomb answers", function()
    -- Seed an epic whose task read shows every child done
    local text =
        "the epic still has open children (2), so it cannot enter a WIP-limited or Done column"
    local export = WORKING_EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":3',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3) })

    -- Make Pomb refuse the move with an epic error
    curl_with(
        root,
        table.concat({
            '*/move) body=\'{"code":"epic_has_open_children","message":"'
                .. text
                .. "\"}'; status=409 ;;",
            "*/owner/release) body= ;;",
        }, "\n")
    )

    -- Move the epic into Review
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })

    -- Check dev reports the refusal Pomb gave
    testing.eq(code, 1, out)
    testing.ok(out:find(text, 1, true), out)
end)

testing.test("an epic closes when the task read shows every child Done", function()
    -- Seed an epic whose children are all done
    local export = PLANNED_DONE_EXPORT:gsub('"name":"First"', '"name":"First","kind":"epic"', 1)
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3), user = LEAD_USER })
    two_tokens(root)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the move was sent
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/api/tasks/" .. ID_A .. "/move", 1, true), requests(root))
end)

testing.test("an epic with an open child in the task read is refused", function()
    -- Seed an epic with an open child
    local export = PLANNED_DONE_EXPORT:gsub('"name":"First"', '"name":"First","kind":"epic"', 1)
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1), user = LEAD_USER })
    two_tokens(root)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the close was refused and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("is an epic and cannot enter", 1, true), out)
    testing.ok(out:find("2 of 3 children are open.", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("an epic with open children can be reopened out of Done", function()
    -- Seed an epic with an open child in the Done column
    local export = PLANNED_EXPORT:gsub(
        '"name":"First","column_id":"col%-ready"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1,"column_id":"col-done"',
        1
    )
    local task = EPIC_TASK:format(1):gsub("col%-ready", "col-done", 1)
    local root, home = sandbox({ export = export, task = task })

    -- Move the epic back to Backlog
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BACKLOG })
    testing.eq(code, 0, out)

    -- Check the move request named the Backlog column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"col-backlog"', 1, true), calls)
end)

testing.test("next skips a card held by a blocker that is not in Done", function()
    -- Seed a card blocked by a card that is not done
    local root, home = sandbox({
        links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]',
    })

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")

    -- Ask for the next ready card
    out, code = dev(root, home, { "board", "next" })
    testing.ok(code == 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next skips a listed Ready card whose task read shows a live claim", function()
    -- Ask a board with an unclaimed top card, which the fake server lists alone
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("First", 1, true), out)

    -- Seed the same card with a live claim the server did not filter out of the list
    local claimed = export_with_first_card({
        holder = "dotfiles/implementer/x",
        lease_expires_at = LIVE_LEASE,
    })
    root, home = sandbox({ export = claimed })

    -- Ask for the next ready card and check the claimed card is not offered
    out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test(
    "next names the head of the first blocked chain when every Ready card is blocked",
    function()
        -- Seed both Ready cards blocked by the open Backlog card Early
        local root, home = sandbox({
            links = '[{"kind":"blocked_by","target_id":"' .. ID_C .. '"}]',
        })

        -- Ask for the next ready card
        local out, code = dev(root, home, { "board", "next" })

        -- Check the head is named and the blocked cards are not
        testing.eq(code, 0, out)
        testing.ok(out:find("Early", 1, true), out)
        testing.ok(out:find("head", 1, true), out)
        testing.ok(not out:find("First", 1, true), out)
        testing.ok(not out:find("Second", 1, true), out)
    end
)

local function chained(columns, links)
    local cards = aged(columns, { 0, 0, 0, 0 })
    local backend = fake(cards)
    function backend:next() end
    function backend:links(id)
        return links[id] or {}
    end
    return backend, cards
end

testing.test(
    "next follows a blocked chain to its unblocked head and skips closed blockers",
    function()
        -- Chain card 1 behind card 2 behind card 3, with a Release card below card 3
        local READY, BACKLOG = support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG
        local ids = {}
        for i = 1, 4 do
            ids[i] = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", i)
        end
        local backend = chained({ READY, BACKLOG, BACKLOG, support.COLUMN_NAME.RELEASE }, {
            [ids[1]] = { { kind = "blocked_by", id = ids[2] } },
            [ids[2]] = { { kind = "blocked_by", id = ids[3] } },
            [ids[3]] = { { kind = "blocked_by", id = ids[4] } },
        })

        -- Ask for the next ready card
        local result = cmd_board.run("next", {}, backend)

        -- Check the head is card 3 and the line says whose chain it is
        testing.ok(result.output:find("is:\n00000003", 1, true), result.output)
        testing.ok(result.output:find("holds up 00000001", 1, true), result.output)
    end
)

local CHAIN_IDS = {}

for i = 1, 2 do
    CHAIN_IDS[i] = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", i)
end

local function held_by_second()
    return { [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2] } } }
end

testing.test("next names no head for a blocked_by cycle", function()
    local backend = chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, {
        [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2] } },
        [CHAIN_IDS[2]] = { { kind = "blocked_by", id = CHAIN_IDS[1] } },
    })
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head that a runner already claimed", function()
    local backend, cards =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    cards[2].claimant = "dotfiles/implementer/x"
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head whose only blocker is Done", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.DONE }, held_by_second())
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head in a column a runner may not start from", function()
    for _, column in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
    }) do
        local backend = chained({ support.COLUMN_NAME.READY, column }, held_by_second())
        testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.", column)
    end
end)

testing.test("next names no head labelled needs:human or run, and none that is an epic", function()
    for _, label in ipairs({ "needs:human", "run" }) do
        local backend, cards =
            chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
        cards[2].labels = { label }
        testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.", label)
    end
    local backend, cards =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    cards[2].epic = { done = 0, total = 2 }
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next ignores a blocked_by link to a card on another board", function()
    local backend = chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, {
        [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2], board = "ci" } },
    })
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head under --max-size", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    testing.eq(cmd_board.run("next", { "--max-size", "3" }, backend).output, "No ready cards.")
end)

testing.test("next reports a chain it cannot read", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    function backend:links()
        return nil, "links are down"
    end
    local result = cmd_board.run("next", {}, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("Links are down", 1, true), result.message)
end)

testing.test("next offers a Ready card whose blocker on another board is Done", function()
    -- Seed a card blocked by a Done card on another board
    local root, home = far_sandbox("far-done")

    -- Ask for the next ready card
    local out, code = dev(root, home, { "board", "next" })
    testing.ok(code == 0, out)
    testing.ok(out:find("First", 1, true), out)
    testing.ok(requests(root):find("&ready=true", 1, true), requests(root))

    -- Ask for the next Backlog card
    out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })
    testing.ok(code == 0, out)
    testing.ok(out:find("First", 1, true), out)
end)

testing.test("next skips a backlog card whose blocker on another board cannot be read", function()
    -- Seed a blocker on another board that fails to read
    local root, home = far_sandbox("far-done")
    assert(fs.write(root .. "/far.json", '{"message":"gone"}'))
    assert(fs.write(root .. "/far_gone", ""))

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")
end)

testing.test("next skips a Ready card whose blocker on another board is open", function()
    -- Seed a card blocked by an open card on another board
    local root, home = far_sandbox("far-ready")

    -- Ask for the next ready card
    local out, code = dev(root, home, { "board", "next" })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next skips a backlog card whose blocker on another board is open", function()
    -- Seed a card blocked by an open card on another board
    local root, home = far_sandbox("far-ready")

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")
end)

testing.test("add posts the card to the named column", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card to Ready with its outcomes
    local out, code = dev(root, home, {
        "board",
        "add",
        "New card",
        "--column",
        support.Column.READY,
        "--description",
        V2,
        "--done-when",
        "a " .. board.JUDGEMENT,
        "--done-when",
        "b " .. board.JUDGEMENT,
        "--done-when",
        "c " .. board.JUDGEMENT,
        "--size",
        "1",
        "--checks",
        "dev test",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )

    -- Check the create request carried the checks and the column
    local calls = requests(root)
    testing.ok(calls:find('"fields":{"runner.checks":[{"run":"dev test"}]}', 1, true), calls)
    testing.ok(calls:find("POST /", 1, true), calls)
    testing.ok(
        calls:find('body={"name":"New card","column_id":"col-ready","description":"why"}', 1, true)
            or calls:find('"column_id":"col-ready"', 1, true),
        calls
    )
end)
