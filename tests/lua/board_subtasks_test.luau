--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local V2 = board_support.V2
local EXPORT = board_sandbox_support.EXPORT
local requests = board_sandbox_support.requests
local link_a = board_sandbox_support.link_a
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev

testing.test("add --done-when posts one subtask per outcome after the card", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card with two outcomes
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A works",
        "--done-when",
        "B works",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )

    -- Count the subtask posts that followed the card
    local calls = requests(root)
    local first = calls:find("/api/tasks --", 1, true) or calls:find("POST /", 1, true)
    testing.ok(first, calls)
    local count, at = 0, 1
    while true do
        local found, stop = calls:find("/api/tasks/" .. ID_A .. "/subtasks", at, true)
        if not found then
            break
        end
        count, at = count + 1, stop + 1
    end
    testing.eq(count, 2)

    -- Check each outcome's name was sent
    testing.ok(calls:find('body={"name":"A works"}', 1, true), calls)
    testing.ok(calls:find('body={"name":"B works"}', 1, true), calls)
end)

testing.test(
    "a failed subtask names the card and what was not added, and is never queued",
    function()
        -- Make the second subtask fail
        local root, home = sandbox()
        assert(fs.write(root .. "/sub_fail", "2"))

        -- Add a card with three outcomes
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            "1",
            "--done-when",
            "A",
            "--done-when",
            "B",
            "--done-when",
            "C",
        })

        -- Check the failure names the card and was not queued
        testing.eq(code, 1)
        testing.ok(
            out:find("11111111 was added to Backlog but outcome 2 of 3 was not:", 1, true),
            out
        )
        testing.eq(out:find("queued", 1, true), nil)
    end
)

testing.test(
    "add to Ready with outcomes creates in Backlog and moves after the subtasks",
    function()
        -- Set up an empty board
        local root, home = sandbox()

        -- Add a card to Ready with outcomes
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
            "--column",
            support.Column.READY,
            "--size",
            "1",
            "--description",
            V2,
            "--checks",
            "dev test",
            "--done-when",
            "a " .. board.JUDGEMENT,
            "--done-when",
            "b " .. board.JUDGEMENT,
            "--done-when",
            "c " .. board.JUDGEMENT,
        })
        testing.eq(code, 0, out)

        -- Check the card was created in Backlog and moved after its subtasks
        local calls = requests(root)
        testing.ok(calls:find('"column_id":"col-backlog"', 1, true), calls)
        local sub = calls:find("/subtasks", 1, true)
        local move = calls:find("/move", 1, true)
        testing.ok(sub and move and sub < move, calls)
    end
)

testing.test("show and ls read the subtasks from the export", function()
    -- Serve an export whose card holds two subtasks
    local export = EXPORT:gsub(
        '"description":"Why it matters.",',
        '"description":"Why it matters.","subtasks":[{"id":"s1","name":"Docs written","done":true},'
            .. '{"id":"s2","name":"Lint clean","done":false}],'
    )
    local root, home = sandbox({ export = export })

    -- Show the card and check its outcomes
    local out = dev(root, home, { "board", "show", "11111111-a" })
    testing.ok(
        out:find(
            table.concat({ "done when:", "- [x] Docs written", "- [ ] Lint clean", "" }, "\n"),
            1,
            true
        ),
        out
    )

    -- List the board and check the outcome count
    out = dev(root, home, { "board", "ls" })
    testing.ok(out:find("1/2", 1, true), out)
end)

testing.test("add --label needs:human reaches pomb after the card and its outcomes", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a locked card with an outcome
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })
    testing.eq(code, 0)
    testing.ok(out:find("added 11111111", 1, true), out)

    -- Check the label was sent after the card and its outcome
    local calls = requests(root)
    local created = calls:find("/api/tasks body=", 1, true)
    local outcome = calls:find("/subtasks", 1, true)
    local labelled = calls:find('body={"labels":["needs:human"]}', 1, true)
    testing.ok(created and outcome and labelled, calls)
    testing.ok(created < outcome and outcome < labelled, calls)

    -- Check the label was sent once
    local _, hits = calls:gsub("needs:human", "")
    testing.eq(hits, 1)
end)

testing.test("a failed subtask on add --label needs:human still labels the card", function()
    -- Make the only subtask fail
    local root, home = sandbox()
    assert(fs.write(root .. "/sub_fail", "1"))

    -- Add a locked card with an outcome
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })

    -- Check the failure is reported and the label was still sent
    testing.eq(code, 1)
    testing.ok(out:find("outcome 1 of 1 was not", 1, true), out)
    testing.ok(requests(root):find('body={"labels":["needs:human"]}', 1, true))
end)

local function add_locked(root, home)
    return dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })
end

testing.test("add --label needs:human names the card when its label is refused", function()
    -- Make the label write fail
    local root, home = sandbox()
    assert(fs.write(root .. "/label_fail", ""))

    -- Add a locked card
    local out, code = add_locked(root, home)

    -- Check the card is named in the failure
    testing.eq(code, 1)
    testing.ok(out:find("but its labels were not set. Run `dev board label` on it.", 1, true), out)
end)

testing.test("a failed subtask and a refused label on add --label needs:human say both", function()
    -- Make the subtask and the label write fail
    local root, home = sandbox()
    assert(fs.write(root .. "/sub_fail", "1"))
    assert(fs.write(root .. "/label_fail", ""))

    -- Add a locked card
    local out, code = add_locked(root, home)

    -- Check both failures are reported
    testing.eq(code, 1)
    testing.ok(out:find("outcome 1 of 1 was not", 1, true), out)
    testing.ok(out:find("Its labels were not set either.", 1, true), out)
end)

testing.test("add --size and size reach pomb with the id of the colour, not its label", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card sized 3+ and check it carries the red colour id
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "3+",
        "--done-when",
        "a",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )
    local calls = requests(root)
    testing.ok(calls:find('"color_id":"red-id"', 1, true), calls)

    -- Resize the card to 2 and check it carries the green colour id
    out, code = dev(root, home, { "board", "size", "11111111-a", "2" })
    testing.eq(code, 0)
    testing.eq(out, "sized 11111111 2\n")
    calls = requests(root)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
    testing.ok(calls:find('body={"color_id":"green-id"}', 1, true), calls)

    -- Refuse to unsize a card outside the icebox
    out, code = dev(root, home, { "board", "size", "11111111-a", "unsized" })
    testing.eq(code, 1)
    testing.ok(out:find("keeps a size", 1, true), out)
    testing.eq(requests(root):find('{"color_id":"white-id"}', 1, true), nil)

    -- Unsize a card in the icebox
    local iced = EXPORT:gsub('"column_id":"col%-backlog"', '"column_id":"col-icebox"')
    root, home = sandbox({ export = iced })
    out, code = dev(root, home, { "board", "size", "cccccccc", "unsized" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('{"color_id":"white-id"}', 1, true))
end)

testing.test("a board with no colour of the size asked for is reported", function()
    -- Give the board a palette with no yellow
    local root, home = sandbox()
    assert(
        fs.write(root .. "/colors.json", '[{"id":"white-id","value":"white","label":"Unsized"}]')
    )

    -- Size a card with the missing colour
    local out, code = dev(root, home, { "board", "size", "11111111-a", "1" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable: The board has no yellow colour", 1, true), out)

    -- Size a card with a size that does not exist
    out, code = dev(root, home, { "board", "size", "11111111-a", "7" })
    testing.eq(code, 2)
end)

testing.test("ls --size reads the colour value from the palette whatever its label", function()
    -- Set up a board with sized and unsized cards
    local root, home = sandbox()

    -- List the cards sized 1
    local out, code = dev(root, home, { "board", "ls", "--size", "1" })
    testing.eq(code, 0)
    testing.eq(out, "11111111  Ready  1 Pomodoro  docs  First\n")

    -- List the unsized cards
    out = dev(root, home, { "board", "ls", "--size", "unsized" })
    testing.eq(
        out,
        table.concat({
            "cccccccc  Backlog  Unsized  -  Early",
            "11111111  Ready    unsized  -  Second",
            "",
        }, "\n")
    )
end)

testing.test("add --label and label reach pomb as the whole list", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card with two labels
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
        "--label",
        "a",
        "--label",
        "b",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )
    testing.ok(requests(root):find('"labels":["a","b"]', 1, true), requests(root))

    -- Add a label and check the whole list was sent
    out, code = dev(root, home, { "board", "label", "11111111-a", "+needs:lead" })
    testing.eq(code, 0)
    testing.eq(out, "labelled 11111111 docs,needs:lead\n")
    local calls = requests(root)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find('body={"labels":["docs","needs:lead"]}', 1, true), calls)

    -- Remove a label and check the list emptied
    out, code = dev(root, home, { "board", "label", "11111111-a", "--remove", "docs" })
    testing.eq(code, 0)
    testing.eq(out, "labelled 11111111 -\n")
    testing.ok(requests(root):find('body={"labels":[]}', 1, true))

    -- Refuse a label with a space in it
    out, code = dev(root, home, { "board", "label", "11111111-a", "+two words" })
    testing.eq(code, 2)
end)
