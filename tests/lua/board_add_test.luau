--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local COMPOSED = board_support.COMPOSED
local fake = board_support.fake
local sample = board_support.sample

testing.test("add --checks refuses the rows checks refuses and writes nothing", function()
    for _, row in ipairs({ "rg 'a' f", "rg a.*b f", "dev.--remote.lint" }) do
        local backend = fake(sample())
        local result = cmd_board.run(
            "add",
            { "X", "--problem", "x", "--checks", "dev test", "--checks", row },
            backend
        )
        testing.eq(result.code, 2)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add refuses a name word that reads as a checks row", function()
    for _, row in ipairs({ "rg -n X FILE", "dev --remote lint", "! rg -n X FILE" }) do
        local backend = fake(sample())
        local result = cmd_board.run("add", {
            "X",
            "--problem",
            "x",
            "--checks",
            "dev --remote test -- tests/lua/board_test.lua",
            row,
        }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--checks", 1, true), result.message)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add accepts a title that opens with dev board", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "dev board ls shows a stray column",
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
    }, backend)
    testing.ok(result.output:find("^added "), result.output)
    testing.eq(backend.calls[1][2], "dev board ls shows a stray column")
end)

testing.test("add --board files on the named board and leaves this one alone", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = cmd_board.run("add", {
        "Far",
        "--board",
        "ci",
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
    }, backend)

    -- Look the sibling up and leave this board alone
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(#backend.calls, 1)
    testing.eq(sibling.calls[1], { "add", "Far", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
end)

testing.test("add --board reports a target with no Backlog column and files nothing", function()
    -- Give the board a sibling that has no Backlog column
    local backend = fake(sample())
    local sibling = fake(sample())
    function sibling:add(name)
        sibling.calls[#sibling.calls + 1] = { "refused", name }
        return nil, "the board has no Backlog column"
    end
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = cmd_board.run("add", {
        "Far",
        "--board",
        "ci",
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
    }, backend)

    -- Report the refusal and file nothing
    testing.eq(result.code, 1)
    testing.ok(result.message:find("The board has no Backlog column", 1, true), result.message)
    testing.eq(sibling.calls, { { "refused", "Far" } })
    testing.eq(#backend.calls, 1)
end)

testing.test("add --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", { "Far", "--board", "nope", "--size", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    local sibling = fake(sample())
    function sibling:find()
        return false
    end
    backend.sibling = sibling
    result = cmd_board.run("add", { "Far", "--board", "ci", "--size", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named ci", 1, true), result.message)
    testing.eq(#sibling.calls, 0)
end)

testing.test("add --blocked-by links the new card to each blocker", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-b",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    testing.eq(#backend.calls, 3)
end)

testing.test("add --from links the new card as related to the card it came from", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "11111111-a",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[2], { "link", ID_C, "related", ID_A })
    testing.eq(#backend.calls, 2)
end)

testing.test("add --from refuses an unknown card before it adds", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "deadbeef",
    }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("add --blocked-by refuses an unknown blocker before it adds", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "deadbeef",
    }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("add --board with --blocked-by looks the blocker up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that is blocked by one of the sibling's cards
    cmd_board.run("add", {
        "X",
        "--board",
        "ci",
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
        "--blocked-by",
        "11111111-a",
    }, backend)

    -- Link on the sibling and leave this board alone
    testing.eq(sibling.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(#backend.calls, 1)
end)

testing.test("add names the card when its blocked-by link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
    }, backend)
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cccccccc was added to Backlog but its blocked_by link", 1, true),
        result.message
    )
    testing.ok(result.unqueued)
end)

testing.test("add reports the links made before a failing blocked-by", function()
    -- Refuse the link to the second blocker after recording the first
    local backend = fake(sample())
    local link = backend.link
    function backend:link(id, kind, other)
        link(self, id, kind, other)
        if other == ID_B then
            return nil, "pomb refused"
        end
        return true
    end

    -- Add a card with two blockers
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-b",
    }, backend)

    -- Report how many links were made before the refusal
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "cccccccc was added to Backlog but its blocked_by link to 11111111 was not. "
            .. "1 of 2 links were made before it. Reason: pomb refused."
    )

    -- Record both link attempts and no more
    testing.eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    testing.eq(#backend.calls, 3)
end)

testing.test("add names the card when its from link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "11111111-a",
    }, backend)
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cccccccc was added to Backlog but its related link", 1, true),
        result.message
    )
    testing.ok(result.unqueued)
end)

testing.test("add --board with --from looks the card up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that came from one of the sibling's cards
    cmd_board.run("add", {
        "X",
        "--board",
        "ci",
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
        "--from",
        "11111111-a",
    }, backend)

    -- Link on the sibling and leave this board alone
    testing.eq(sibling.calls[2], { "link", ID_C, "related", ID_A })
    testing.eq(#backend.calls, 1)
end)

testing.test("add --blocked-by drops a repeated blocker and reaches BOARD:CARD", function()
    -- Give the board a sibling that holds a far card
    local backend = fake(sample())
    local far = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    local far_card = {
        id = far,
        name = "Far",
        column = support.COLUMN_NAME.READY,
        labels = {},
        checks = {},
    }
    backend.sibling = {
        cards = function()
            return { far_card }
        end,
        card = function()
            return far_card
        end,
    }

    -- Add a card blocked by a repeated local card and a card on the sibling
    cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "ci:dddddddd",
    }, backend)

    -- Link each distinct blocker once
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[4], { "link", ID_C, "blocked_by", far })
    testing.eq(#backend.calls, 4)
end)

testing.test("add --change prefixes each line with a dash", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "first",
        "--change",
        "second",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(backend.calls[#backend.calls], {
        "add",
        "X",
        support.COLUMN_NAME.BACKLOG,
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "- first",
            "- second",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n"),
        "yellow",
    })
end)

testing.test("add --change keeps a line that already starts with a dash", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "- first",
        "--change",
        "second",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(backend.calls[#backend.calls], {
        "add",
        "X",
        support.COLUMN_NAME.BACKLOG,
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "- first",
            "- second",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n"),
        "yellow",
    })
end)

testing.test("add --size passes the colour its size word names", function()
    -- Add a card at each size word and read the colour it passes
    local backend = fake(sample())
    for word, color in pairs({ ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }) do
        cmd_board.run("add", {
            "X",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            word,
            "--done-when",
            "a",
        }, backend)
        testing.eq(
            backend.calls[#backend.calls],
            { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, color }
        )
    end

    -- Refuse an unsized card outside Icebox and add nothing
    local calls = #backend.calls
    local refused = cmd_board.run(
        "add",
        { "X", "--problem", "x", "--size", "UNSIZED", "--done-when", "a" },
        backend
    )
    testing.eq(refused.code, 2)
    testing.ok(refused.message:find("a size", 1, true), refused.message)
    testing.eq(#backend.calls, calls)

    -- Allow an unsized card in Icebox
    cmd_board.run(
        "add",
        { "X", "--column", support.Column.ICEBOX, "--size", "UNSIZED", "--description", "loose" },
        backend
    )
    testing.eq(
        backend.calls[#backend.calls],
        { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", "white" }
    )

    -- Refuse an unknown size and a size flag with no value
    local result = cmd_board.run("add", { "X", "--size", "4" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown size 4", 1, true), result.message)
    testing.eq(cmd_board.run("add", { "X", "--size" }, backend).code, 2)
end)

testing.test("size sets the colour of each size word and resolves the card by prefix", function()
    local backend = fake(sample())
    local want = { ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }
    for word, color in pairs(want) do
        local result = cmd_board.run("size", { "cccccccc", word }, backend)
        testing.eq(result.output, "sized cccccccc " .. word)
        testing.eq(backend.calls[#backend.calls], { "set_size", ID_C, color, nil })
    end
end)

testing.test("size unsized is refused outside Icebox and works inside it", function()
    local backend = fake(sample())
    local result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("keeps a size", 1, true), result.message)
    testing.eq(#backend.calls, 0)
    local cards = sample()
    cards[3].column = support.COLUMN_NAME.ICEBOX
    backend = fake(cards)
    result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
    testing.eq(result.output, "sized cccccccc unsized")
    testing.eq(backend.calls[#backend.calls], { "set_size", ID_C, "white", nil })
end)

testing.test("size refuses a bad size, a missing argument and an unknown card", function()
    -- Refuse a size outside the list
    local backend = fake(sample())
    local result = cmd_board.run("size", { "cccccccc", "4" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("The sizes are 1, 2, 3, 3+, unsized", 1, true), result.message)

    -- Refuse a missing or surplus argument
    testing.eq(cmd_board.run("size", { "cccccccc" }, backend).code, 2)
    testing.eq(cmd_board.run("size", { "cccccccc", "2", "3" }, backend).code, 2)

    -- Refuse an unknown card and call nothing
    result = cmd_board.run("size", { "deadbeef", "2" }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("ls --size keeps the cards of one colour and counts no colour as unsized", function()
    -- Give each card a size colour
    local cards = sample()
    cards[1].color = "yellow"
    cards[2].color = "white"
    cards[3].color = "blue"

    -- Keep the cards of one size
    local result = cmd_board.run("ls", { "--size", "1" }, fake(cards))
    testing.eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs")

    -- Count a white card and a card with no colour as unsized
    result = cmd_board.run("ls", { "--size", "unsized" }, fake(cards))
    testing.eq(result.output, "11111111  Backlog  unsized  -  Fix lint")
    cards[2].color = nil
    result = cmd_board.run("ls", { "--size", "unsized" }, fake(cards))
    testing.eq(result.output, "11111111  Backlog  unsized  -  Fix lint")

    -- Combine the size with a column
    result = cmd_board.run("ls", { "--size", "3", "--column", support.Column.DONE }, fake(cards))
    testing.eq(result.output, "cccccccc  Done  unsized  -  Old thing")

    -- Say so when no card has the size
    result = cmd_board.run("ls", { "--size", "2" }, fake(cards))
    testing.eq(result.output, "No cards.")
    testing.eq(cmd_board.run("ls", { "--size", "9" }, fake(cards)).code, 2)
end)

testing.test("add --label may repeat and drops a duplicate", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
        "--label",
        "a",
        "--label",
        "needs:lead",
        "--label",
        "a",
    }, backend)
    testing.eq(
        backend.calls[1],
        { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", { "a", "needs:lead" } }
    )
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
    }, backend)
    testing.eq(
        backend.calls[2],
        { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", nil }
    )
end)
