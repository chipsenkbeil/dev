--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local fake = board_support.fake
local sample = board_support.sample

testing.test("label adds and removes labels and sends the whole list", function()
    -- Add two labels and send the whole list
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "+needs:lead", "+x" }, backend)
    testing.eq(result.output, "labelled 11111111 docs,needs:lead,x")
    testing.eq(backend.calls[1], { "set_labels", ID_A, { "docs", "needs:lead", "x" }, nil })

    -- Remove the last label and send an empty list
    result = cmd_board.run("label", { "11111111-a", "--remove", "docs" }, backend)
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[2], { "set_labels", ID_A, {}, nil })

    -- Make no call when the labels end up unchanged
    result = cmd_board.run("label", { "11111111-a", "new", "--remove", "new", "+docs" }, backend)
    testing.eq(result.output, "labelled 11111111 docs")
    testing.eq(#backend.calls, 2)

    -- Mix bare words, additions and removals
    result = cmd_board.run(
        "label",
        { "11111111-a", "x", "--remove", "docs", "--remove", "x", "y" },
        backend
    )
    testing.eq(result.output, "labelled 11111111 y")
    testing.eq(backend.calls[3], { "set_labels", ID_A, { "y" }, nil })
end)

testing.test("label applies every addition before every --remove", function()
    -- Remove a label before and after additions that name it again
    local backend = fake(sample())
    local words = { "11111111-a", "--remove", "docs", "+new", "--remove", "new", "+docs" }
    local result = cmd_board.run("label", words, backend)

    -- Expect the additions to go first, so both removals take their labels out
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[1], { "set_labels", ID_A, {}, nil })
end)

testing.test("label replays a queued removal given with --remove", function()
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "--remove", "docs" }, backend)
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[1], { "set_labels", ID_A, {}, nil })
end)

testing.test("adding a label the card has or removing one it lacks sends nothing", function()
    -- Add a label the card already has
    local backend = fake(sample())
    testing.eq(
        cmd_board.run("label", { "11111111-a", "+docs" }, backend).output,
        "labelled 11111111 docs"
    )

    -- Remove a label the card lacks
    testing.eq(
        cmd_board.run("label", { "11111111-a", "--remove", "nope" }, backend).output,
        "labelled 11111111 docs"
    )

    -- Send nothing for either
    testing.eq(#backend.calls, 0)
end)

testing.test("label refuses a bad label, a bad --remove value and a missing card", function()
    -- Refuse a malformed label word
    local backend = fake(sample())
    for _, word in ipairs({ "+two words", "+--x", "+", "-", "+a\tb", "two words" }) do
        testing.eq(cmd_board.run("label", { "11111111-a", word }, backend).code, 2)
    end

    -- Refuse a missing or malformed --remove value
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove" }, backend).code, 2)
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove", "a b" }, backend).code, 2)
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove", "-a" }, backend).code, 2)

    -- Refuse a call that names no label and a malformed add --label
    testing.eq(cmd_board.run("label", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("add", { "X", "--label", "a b" }, backend).code, 2)
    testing.eq(cmd_board.run("add", { "X", "--label", "-a" }, backend).code, 2)

    -- Refuse an unknown card
    testing.eq(cmd_board.run("label", { "deadbeef", "+x" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("edit sends the whole new description and prints one line", function()
    -- Write a whole new description
    local backend = fake(sample())
    local text = table.concat({
        "## Problem",
        "new plan",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
    }, "\n")

    -- Edit the card with it
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)

    -- Print one line and send the text whole
    testing.eq(result.output, "edited 11111111")
    testing.eq(backend.calls[1], { "set_description", ID_A, text, nil })
end)

testing.test("edit --board changes the description on the named board", function()
    -- Give the board a sibling and write a whole new description
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling
    local text = table.concat({
        "## Problem",
        "new plan",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
    }, "\n")

    -- Edit the sibling's card with it
    local result = cmd_board.run("edit", { "11111111-a", "--board", "ci", text }, backend)

    -- Write on the sibling and leave this board alone
    testing.eq(result.output, "edited 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls], { "set_description", ID_A, text, nil })
end)

testing.test("note BOARD:ID writes the note on the named board's card", function()
    -- Give the board a sibling to write on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Note a card by its board-qualified id
    local result = cmd_board.run("note", { "ci:11111111-a", "Seen" }, backend)

    -- Write the note on the sibling and leave this board alone
    testing.eq(result.output, "noted 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls][1], "note")
    testing.eq(sibling.calls[#sibling.calls][2], ID_A)
end)

testing.test("show BOARD:ID prints the named board's card", function()
    -- Give the board a sibling to read from
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Show a card by its board-qualified id
    local result = cmd_board.run("show", { "ci:11111111-a" }, backend)

    -- Print the sibling's card and leave this board alone
    testing.ok(result.output:find("11111111", 1, true), result.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("notes BOARD:ID lists the named board's card notes", function()
    -- Give the board a sibling to read from
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- List the notes of a card by its board-qualified id
    local result = cmd_board.run("notes", { "ci:11111111-a" }, backend)

    -- Succeed and leave this board alone
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("outcome refuses a card on another board and names the board", function()
    local backend = fake(sample())
    local result = cmd_board.run("outcome", { "ci:11111111-a", "--tick", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("the board ci", 1, true), result.message)
    testing.eq(backend.calls, {})
end)

testing.test("edit --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("edit", { "11111111-a", "--board", "nope", "text" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    result = cmd_board.run("edit", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 1)
end)

testing.test("edit refuses a text that holds a rendered block", function()
    -- Write a text that holds a rendered block
    local backend = fake(sample())
    local text = table.concat({
        "## Problem",
        "words",
        "",
        "done when:",
        "- [ ] one (check: x)",
        "",
    }, "\n")

    -- Refuse the edit
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)
    testing.eq(result.code, 1)

    -- Name the commands that own the block and write nothing
    testing.ok(result.message:find("`dev board outcome`", 1, true), result.message)
    testing.ok(result.message:find("`dev board checks`", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("rendered_blocks finds a whole block line and ignores prose", function()
    testing.eq(board.rendered_blocks(table.concat({ "a", "checks:", "- x" }, "\n")), "checks:")
    testing.eq(board.rendered_blocks("see the checks: row and done when: it ends"), nil)
    testing.eq(board.rendered_blocks(nil), nil)
end)

testing.test("edit outside Icebox refuses a text that drops a v3 section", function()
    -- Refuse a text that drops sections outside Icebox
    local backend = fake(sample())
    local text = table.concat({ "## Problem", "new plan" }, "\n")
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("## Change, ## Out of scope", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Move the card into Icebox
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.ICEBOX
    backend = fake(cards)

    -- Accept the loose text there
    testing.eq(cmd_board.run("edit", { "11111111-a", "loose" }, backend).code, nil)
    testing.eq(#backend.calls, 1)
end)

testing.test("rename sends the new title and prints renamed", function()
    -- Rename a card with a multi-word title
    local backend = fake(sample())
    local result = cmd_board.run("rename", { "11111111-a", "Better", "title" }, backend)
    testing.eq(result.output, "renamed 11111111")
    testing.eq(backend.calls[1], { "set_name", ID_A, "Better title", nil })

    -- Refuse a missing, blank, flagged or quoted title
    testing.eq(cmd_board.run("rename", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", "  " }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", "x", "--force" }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", 'say "hi"' }, backend).code, 2)

    -- Refuse an unknown card and send nothing more
    testing.eq(cmd_board.run("rename", { "deadbeef", "x" }, backend).code, 2)
    testing.eq(#backend.calls, 1)
end)

testing.test("rename of a missing card is a usage error", function()
    local backend = fake(sample())
    local result = cmd_board.run("rename", { "deadbeef", "x" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("rename of a card on an unreadable board still fails with exit 1", function()
    -- Make the board unreadable
    local backend = fake(sample())
    backend.cards = function()
        return nil, "Board unavailable"
    end

    -- Rename a card on it
    local result = cmd_board.run("rename", { "11111111-a", "x" }, backend)

    -- Fail with exit 1 and name the problem
    testing.eq(result.code, 1)
    testing.eq(result.message, "Board unavailable.")
end)

testing.test("discard posts the reason, labels the card and moves it to Done", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Not needed" }, backend)
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls[1], { "note", ID_A, "Not needed", { kind = "decision" } })
    testing.eq(backend.calls[2][1], "set_labels")
    testing.ok(table.concat(backend.calls[2][3], ","):find("discarded", 1, true) ~= nil)
    testing.eq(backend.calls[3], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(#backend.calls, 3)
end)

testing.test("discard without a reason only labels and moves, and refuses a blank one", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a" }, backend)
    testing.eq(result.output, "discarded 11111111")
    testing.eq(#backend.calls, 2)
    testing.eq(backend.calls[2], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(cmd_board.run("discard", { "11111111-a", "--reason", " " }, backend).code, 2)
    testing.eq(cmd_board.run("discard", {}, backend).code, 2)
    testing.eq(cmd_board.run("discard", { "deadbeef" }, backend).code, 1)
    testing.eq(#backend.calls, 2)
end)

testing.test("discard refuses a needs:human card before anything is written", function()
    -- Hand a card to the human
    local cards = sample()
    cards[1].labels = { "needs:human" }
    local backend = fake(cards)

    -- Try to discard it
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Dropped" }, backend)

    -- Refuse and write nothing
    testing.eq(result.code, 1)
    testing.ok(result.message:find("needs:human", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("discard --board discards the card on the named board", function()
    -- Give the board a sibling to discard on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Discard a card on it with a reason
    local result = cmd_board.run(
        "discard",
        { "11111111-a", "--board", "ci", "--reason", "Duplicate" },
        backend
    )

    -- Write the note, the label and the move on the sibling, in that order
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls - 1][1], "set_labels")
    testing.eq(
        sibling.calls[#sibling.calls - 2],
        { "note", ID_A, "Duplicate", { kind = "decision" } }
    )
    testing.eq(sibling.calls[#sibling.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("discard --board queues no step a failed write leaves", function()
    -- Give the board a sibling whose label write fails
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling
    function sibling:set_labels()
        return false, "boom"
    end

    -- Discard a card on it
    local result = cmd_board.run("discard", { "11111111-a", "--board", "ci" }, backend)

    -- Fail without queueing the steps the write left undone
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(result.queue, nil)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("discard --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a", "--board", "nope" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    result = cmd_board.run("discard", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 1)
end)
