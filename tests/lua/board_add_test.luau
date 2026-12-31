--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local core = require("@dev/board/core")
local board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local COMPOSED = board_support.COMPOSED
local fake = board_support.fake
local sample = board_support.sample

test("add --checks refuses the rows checks refuses and writes nothing", function()
    for _, row in ipairs({ 'rg "a" f', "rg 'a f", "grep a.*b f", "dev.--remote.lint" }) do
        local backend = fake(sample())
        local result = board.run(
            "add",
            { "X", "--problem", "x", "--checks", "dev test", "--checks", row },
            backend
        )
        eq(result.code, 2)
        ok(result.message:find(row, 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add refuses a stray second word, names it and writes nothing", function()
    local strays = {
        { args = { "X", "--label", "one", "two" }, word = "two" },
        { args = { "--label", "one", "two", "X" }, word = "X" },
        { args = { "X", "--blocked-by", "11111111", "two" }, word = "two" },
        { args = { "--blocked-by", "11111111", "two", "X" }, word = "X" },
        { args = { "X", "--done-when", "first", "two" }, word = "two" },
        { args = { "--done-when", "first", "two", "X" }, word = "X" },
        { args = { "X", "--checks", "dev lint", "two" }, word = "two" },
        { args = { "--checks", "dev lint", "two", "X" }, word = "X" },
        { args = { "X", "--change", "first", "two" }, word = "two" },
        { args = { "--change", "first", "two", "X" }, word = "X" },
        { args = { "First", "second" }, word = "second" },
    }
    for _, stray in ipairs(strays) do
        local backend = fake(sample())
        local result = board.run("add", stray.args, backend)
        eq(result.code, 2)
        ok(result.message:find(`Unexpected argument {stray.word}.`, 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add refuses a blank name and writes nothing", function()
    local backend = fake(sample())
    local result = board.run("add", { "  " }, backend)
    eq(result.code, 2)
    eq(#backend.calls, 0)
end)

test("add takes a single quoted name of several words as given", function()
    local backend = fake(sample())
    local args = { "A quoted card name", "--column", support.Column.ICEBOX }
    local result = board.run("add", args, backend)
    eq(result.code, nil)
    ok(result.output:find("^added "), result.message or result.output)
    eq(backend.calls[1][2], "A quoted card name")
end)

test("add refuses a second --problem, --out-of-scope or --source and names the flag", function()
    for _, flag in ipairs({ "--problem", "--out-of-scope", "--source" }) do
        local backend = fake(sample())
        local result = board.run("add", { "X", flag, "a", flag, "b" }, backend)
        eq(result.code, 2)
        ok(result.message:find(flag, 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add takes one value of each section flag into the card", function()
    local backend = fake(sample())
    local result = board.run("add", {
        "X",
        "--problem",
        "why it hurts",
        "--change",
        "x",
        "--out-of-scope",
        "other things",
        "--source",
        "the owner said so",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    ok(result.output:find("^added "), result.output)
    local description = backend.calls[1][4]
    ok(description:find("why it hurts", 1, true), description)
    ok(description:find("other things", 1, true), description)
    ok(description:find("the owner said so", 1, true), description)
end)

test("add accepts a title that opens with dev board", function()
    local backend = fake(sample())
    local result = board.run("add", {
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
    ok(result.output:find("^added "), result.output)
    eq(backend.calls[1][2], "dev board ls shows a stray column")
end)

test("add --board puts the card on the named board and leaves this one alone", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = board.run("add", {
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
    eq(result.output, "added cccccccc Backlog")
    eq(backend.calls[1], { "other_board", "ci" })
    eq(#backend.calls, 1)
    eq(sibling.calls[1], { "add", "Far", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
end)

test("add --board reports a target with no Backlog column and files nothing", function()
    -- Give the board a sibling that has no Backlog column
    local backend = fake(sample())
    local sibling = fake(sample())
    function sibling:add(name)
        sibling.calls[#sibling.calls + 1] = { "refused", name }
        return nil, "the board has no Backlog column"
    end
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = board.run("add", {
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
    eq(result.code, 1)
    ok(result.message:find("The board has no Backlog column", 1, true), result.message)
    eq(sibling.calls, { { "refused", "Far" } })
    eq(#backend.calls, 1)
end)

test("add --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = board.run("add", { "Far", "--board", "nope", "--size", "1" }, backend)
    eq(result.code, 1)
    ok(result.message:find("no board named nope", 1, true), result.message)
    local sibling = fake(sample())
    function sibling:find()
        return false
    end
    backend.sibling = sibling
    result = board.run("add", { "Far", "--board", "ci", "--size", "1" }, backend)
    eq(result.code, 1)
    ok(result.message:find("no board named ci", 1, true), result.message)
    eq(#sibling.calls, 0)
end)

test("add --blocked-by links the new card to each blocker", function()
    local backend = fake(sample())
    local result = board.run("add", {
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
    eq(result.output, "added cccccccc Backlog")
    eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    eq(#backend.calls, 3)
end)

test("add --from links the new card as related to the card it came from", function()
    local backend = fake(sample())
    local result = board.run("add", {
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
    eq(result.output, "added cccccccc Backlog")
    eq(backend.calls[2], { "link", ID_C, "related", ID_A })
    eq(#backend.calls, 2)
end)

test("add --from refuses an unknown card before it adds", function()
    local backend = fake(sample())
    local result = board.run("add", {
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
    eq(result.code, 1)
    eq(#backend.calls, 0)
end)

test("add --blocked-by refuses an unknown blocker before it adds", function()
    local backend = fake(sample())
    local result = board.run("add", {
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
    eq(result.code, 1)
    eq(#backend.calls, 0)
end)

test("add --board with --blocked-by looks the blocker up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that is blocked by one of the sibling's cards
    board.run("add", {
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
    eq(sibling.calls[2], { "link", ID_C, "blocked_by", ID_A })
    eq(#backend.calls, 1)
end)

test("add names the card when its blocked-by link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = board.run("add", {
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
    eq(result.code, 1)
    ok(
        result.message:find("cccccccc was added to Backlog but its blocked_by link", 1, true),
        result.message
    )
    ok(result.unqueued)
end)

test("add reports the links made before a failing blocked-by", function()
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
    local result = board.run("add", {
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
    eq(result.code, 1)
    eq(
        result.message,
        "cccccccc was added to Backlog but its blocked_by link to 11111111 was not. "
            .. "1 of 2 links were made before it. Reason: pomb refused."
    )

    -- Record both link attempts and no more
    eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    eq(#backend.calls, 3)
end)

test("add names the card when its from link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = board.run("add", {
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
    eq(result.code, 1)
    ok(
        result.message:find("cccccccc was added to Backlog but its related link", 1, true),
        result.message
    )
    ok(result.unqueued)
end)

test("add --board with --from looks the card up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that came from one of the sibling's cards
    board.run("add", {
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
    eq(sibling.calls[2], { "link", ID_C, "related", ID_A })
    eq(#backend.calls, 1)
end)

test("add --blocked-by drops a repeated blocker and reaches BOARD:CARD", function()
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
    board.run("add", {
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
    eq(backend.calls[1], { "other_board", "ci" })
    eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
    eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_A })
    eq(backend.calls[4], { "link", ID_C, "blocked_by", far })
    eq(#backend.calls, 4)
end)

test("add --change prefixes each line with a dash", function()
    local backend = fake(sample())
    board.run("add", {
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
    eq(backend.calls[#backend.calls], {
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

test("add --change keeps a line that already starts with a dash", function()
    local backend = fake(sample())
    board.run("add", {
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
    eq(backend.calls[#backend.calls], {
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

test("add --size passes the colour its size word names", function()
    -- Add a card at each size word and read the colour it passes
    local backend = fake(sample())
    for word, color in pairs({ ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }) do
        board.run("add", {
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
        eq(
            backend.calls[#backend.calls],
            { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, color }
        )
    end

    -- Refuse an unsized card outside Icebox and add nothing
    local calls = #backend.calls
    local refused = board.run(
        "add",
        { "X", "--problem", "x", "--size", "UNSIZED", "--done-when", "a" },
        backend
    )
    eq(refused.code, 2)
    ok(refused.message:find("a size", 1, true), refused.message)
    eq(#backend.calls, calls)

    -- Allow an unsized card in Icebox
    board.run(
        "add",
        { "X", "--column", support.Column.ICEBOX, "--size", "UNSIZED", "--description", "loose" },
        backend
    )
    eq(backend.calls[#backend.calls], { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", "white" })

    -- Refuse an unknown size and a size flag with no value
    local result = board.run("add", { "X", "--size", "4" }, backend)
    eq(result.code, 2)
    ok(result.message:find("Unknown size 4", 1, true), result.message)
    eq(board.run("add", { "X", "--size" }, backend).code, 2)
end)

test("add refuses a card outside Icebox with the flags for what it lacks", function()
    -- Build the add arguments with one part left out
    local backend = fake(sample())
    local icebox = support.COLUMN_NAME.ICEBOX
    local whole = {
        ["--problem"] = "x",
        ["--change"] = "x",
        ["--out-of-scope"] = "y",
        ["--size"] = "1",
        ["--done-when"] = "a",
    }
    local function args(without, extra)
        local list = { "X", "--column", support.Column.BACKLOG }
        for _, flag in ipairs({ "--problem", "--change", "--out-of-scope", "--size", "--done-when" }) do
            if flag ~= without then
                list[#list + 1] = flag
                list[#list + 1] = whole[flag]
            end
        end
        for _, word in ipairs(extra or {}) do
            list[#list + 1] = word
        end
        return list
    end

    -- Name only the flag of the one part that is missing
    for _, flag in ipairs({ "--problem", "--change", "--out-of-scope", "--size", "--done-when" }) do
        local list = args(flag)
        if flag == "--size" then
            list = args(flag, { "--size", "UNSIZED" })
        end
        local result = board.run("add", list, backend)
        eq(result.code, 2)
        ok(
            result.message:find("Pass " .. flag .. ", or add it to " .. icebox, 1, true),
            result.message
        )
    end

    -- Name every flag for a bare card and keep the Icebox alternative
    local result = board.run("add", { "X", "--column", support.Column.BACKLOG }, backend)
    eq(result.code, 2)
    for _, flag in ipairs({ "--size", "--problem", "--change", "--out-of-scope", "--done-when" }) do
        ok(result.message:find(flag, 1, true), result.message)
    end
    ok(result.message:find("or add it to " .. icebox, 1, true), result.message)

    -- Name no flag when passing one again cannot fix the card
    result = board.run("add", args("--problem", { "--problem", "x\nChange: y" }), backend)
    eq(result.code, 2)
    ok(not result.message:find("Pass", 1, true), result.message)
    ok(result.message:find("Add it to " .. icebox, 1, true), result.message)
    result = board.run(
        "add",
        args("--done-when", {
            "--epic",
            "--done-when",
            "a",
            "--done-when",
            "b",
            "--done-when",
            "c",
            "--done-when",
            "d",
        }),
        backend
    )
    eq(result.code, 2)
    ok(not result.message:find("Pass", 1, true), result.message)
    eq(#backend.calls, 0)
end)

local function ready_args(extra)
    local list = {
        "X",
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--checks",
        "dev test",
    }
    for _, name in ipairs({ "a", "b", "c" }) do
        list[#list + 1] = "--done-when"
        list[#list + 1] = name .. " (check: dev test)"
    end
    for _, word in ipairs(extra) do
        list[#list + 1] = word
    end
    return list
end

test("add-from-files-to-backlog files a follow-up to Backlog and refuses another column", function()
    -- File a follow-up with no column into Backlog
    local backend = fake(sample())
    local result = board.run("add", ready_args({ "--from", "11111111-a" }), backend)
    eq(result.output, "added cccccccc Backlog")

    -- Refuse a follow-up aimed at any other column, naming the flag and Backlog
    for _, column in ipairs({ support.Column.READY, support.Column.PROGRESS }) do
        backend = fake(sample())
        result =
            board.run("add", ready_args({ "--from", "11111111-a", "--column", column }), backend)
        eq(result.code, 2)
        ok(result.message:find("--from enters Backlog", 1, true), result.message)
        eq(#backend.calls, 0)
    end

    -- Keep Backlog and Icebox open to a follow-up
    for _, column in ipairs({ support.Column.BACKLOG, support.Column.ICEBOX }) do
        backend = fake(sample())
        result =
            board.run("add", ready_args({ "--from", "11111111-a", "--column", column }), backend)
        eq(result.code, nil, result.message)
    end
end)

test("add-column-ready-is-refused-for-a-runner names the role and Backlog", function()
    for _, name in ipairs({
        "dotfiles/implementer/aa26ddd3",
        "dotfiles/verifier",
        "dotfiles/x",
    }) do
        local backend = fake(sample())
        local result
        support.with_env("DEV_AGENT", name, function()
            result = board.run("add", ready_args({ "--column", support.Column.READY }), backend)
        end)
        eq(result.code, 2, name)
        local role = name:match("^[^/]*/([^/]*)")
        ok(
            result.message:find("Only a planner or lead may file into Ready", 1, true),
            result.message
        )
        ok(result.message:find("the role " .. role .. " is not one", 1, true), result.message)
        ok(result.message:find("Add the card to Backlog", 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add-column-ready-passes-for-a-runner when the card is a trunk-blocker", function()
    local backend = fake(sample())
    local result
    support.with_env("DEV_AGENT", "dotfiles/implementer/aa26ddd3", function()
        result = board.run(
            "add",
            ready_args({ "--column", support.Column.READY, "--label", core.TRUNK_BLOCKER }),
            backend
        )
    end)
    eq(result.output, "added cccccccc Ready")
end)

test("add-column-ready-passes-for-a-planner-and-a-lead files the card to Ready", function()
    for _, name in ipairs({ "dotfiles/planner", "dotfiles/lead", "dotfiles/lead/1" }) do
        local backend = fake(sample())
        local result
        support.with_env("DEV_AGENT", name, function()
            result = board.run("add", ready_args({ "--column", support.Column.READY }), backend)
        end)
        eq(result.output, "added cccccccc Ready", name)
    end
end)

test("size sets the colour of each size word and resolves the card by prefix", function()
    local backend = fake(sample())
    local want = { ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }
    for word, color in pairs(want) do
        local result = board.run("size", { "cccccccc", word }, backend)
        eq(result.output, "sized cccccccc " .. word)
        eq(backend.calls[#backend.calls], { "set_size", ID_C, color, nil })
    end
end)

test("size unsized is refused outside Icebox and works inside it", function()
    local backend = fake(sample())
    local result = board.run("size", { "cccccccc", "unsized" }, backend)
    eq(result.code, 1)
    ok(result.message:find("keeps a size", 1, true), result.message)
    eq(#backend.calls, 0)
    local cards = sample()
    cards[3].column = support.COLUMN_NAME.ICEBOX
    backend = fake(cards)
    result = board.run("size", { "cccccccc", "unsized" }, backend)
    eq(result.output, "sized cccccccc unsized")
    eq(backend.calls[#backend.calls], { "set_size", ID_C, "white", nil })
end)

test("size refuses a bad size, a missing argument and an unknown card", function()
    -- Refuse a size outside the list
    local backend = fake(sample())
    local result = board.run("size", { "cccccccc", "4" }, backend)
    eq(result.code, 2)
    ok(result.message:find("The sizes are 1, 2, 3, 3+, unsized", 1, true), result.message)

    -- Refuse a missing or surplus argument
    eq(board.run("size", { "cccccccc" }, backend).code, 2)
    eq(board.run("size", { "cccccccc", "2", "3" }, backend).code, 2)

    -- Refuse an unknown card and call nothing
    result = board.run("size", { "deadbeef", "2" }, backend)
    eq(result.code, 1)
    eq(#backend.calls, 0)
end)

test("ls --size keeps the cards of one colour and counts no colour as unsized", function()
    -- Give each card a size colour
    local cards = sample()
    cards[1].color = "yellow"
    cards[2].color = "white"
    cards[3].color = "blue"

    -- Keep the cards of one size
    local result = board.run("ls", { "--size", "1" }, fake(cards))
    eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs")

    -- Count a white card and a card with no colour as unsized
    result = board.run("ls", { "--size", "unsized" }, fake(cards))
    eq(result.output, "11111111  Backlog  unsized  -  Fix lint")
    cards[2].color = nil
    result = board.run("ls", { "--size", "unsized" }, fake(cards))
    eq(result.output, "11111111  Backlog  unsized  -  Fix lint")

    -- Combine the size with a column
    result = board.run("ls", { "--size", "3", "--column", support.Column.DONE }, fake(cards))
    eq(result.output, "cccccccc  Done  unsized  -  Old thing")

    -- Say so when no card has the size
    result = board.run("ls", { "--size", "2" }, fake(cards))
    eq(result.output, "No cards.")
    eq(board.run("ls", { "--size", "9" }, fake(cards)).code, 2)
end)

test("add --label may repeat and drops a duplicate", function()
    local backend = fake(sample())
    board.run("add", {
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
    eq(
        backend.calls[1],
        { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", { "a", "needs:lead" } }
    )
    board.run("add", {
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
    eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", nil })
end)

local function titled(name: string, column: string, files: { string }?)
    return {
        id = "44444444-dddd-4ddd-8ddd-dddddddddddd",
        name = name,
        column = column,
        size = "unsized",
        labels = {},
        checks = {},
        files = files,
        outcomes = {},
    }
end

local function warned(result: any, needle: string): boolean
    for _, line in ipairs(result.warnings or {}) do
        if line:find(needle, 1, true) then
            return true
        end
    end
    return false
end

test("board add names the open cards with a close title", function()
    local open = support.COLUMN_NAME.READY
    for _, case in ipairs({
        { held = "Fix lint comment spacing check", new = "Lint comment spacing check fails" },
        { held = "Fix lint comment spacing check", new = "Fix the lint comment spacing checks" },
        { held = "Fix lint", new = "fix lint" },
    }) do
        local backend = fake({ titled(case.held, open) })
        local result = board.run("add", { case.new, "--column", support.Column.ICEBOX }, backend)
        eq(result.code, nil)
        ok(result.output:find("^added "), result.output)
        eq(backend.calls[1][1], "add")
        ok(
            warned(result, "Card 44444444 in " .. open .. " is open"),
            table.concat(result.warnings or {}, "|")
        )
        ok(warned(result, case.held), table.concat(result.warnings or {}, "|"))
    end
end)

test("board add prints no warning for a distinct title or a closed card", function()
    local backend = fake({
        titled("Fix lint comment spacing check", support.COLUMN_NAME.READY),
        titled("Rename the widget colours", support.COLUMN_NAME.DONE),
    })
    local result = board.run(
        "add",
        { "Rename the widget colours", "--column", support.Column.ICEBOX },
        backend
    )
    eq(result.code, nil)
    eq(backend.calls[1][1], "add")
    eq(result.warnings, {})
    result = board.run(
        "add",
        { "Replace the nightly backup job", "--column", support.Column.ICEBOX },
        backend
    )
    eq(result.warnings, {})
end)

test("board add warns at half shared words and not below it", function()
    local held = "Fix lint comment spacing check"
    local cases = {
        { new = "Lint widget colours", close = false },
        { new = "Fix lint widget colour palette theme", close = false },
        { new = "Fix lint widget", close = true },
        { held = "Fix this lint bug", new = "Rename this lint widget", close = false },
    }
    for _, case in ipairs(cases) do
        local backend = fake({ titled(case.held or held, support.COLUMN_NAME.READY) })
        local asked = {}
        local cards = backend.cards
        function backend:cards(opts: any)
            asked[#asked + 1] = opts
            return cards(self)
        end
        local result = board.run("add", { case.new, "--column", support.Column.ICEBOX }, backend)
        eq(#(result.warnings or {}) > 0, case.close, case.new)
        eq(asked, { { open = true } })
    end
end)

test("board files names the open cards that list the same source path", function()
    local shared = { "src/a.rs", "tests/a_test.luau", "docs/x.md", "README.md" }
    local backend = fake({
        {
            id = ID_A,
            name = "Mine",
            column = support.COLUMN_NAME.PROGRESS,
            labels = {},
            checks = {},
            outcomes = {},
        },
        titled("Other open card", support.COLUMN_NAME.READY, shared),
        titled("Closed card", support.COLUMN_NAME.DONE, { "src/a.rs", "src/gone.rs" }),
    })
    local result =
        board.run("paths", { "11111111-a", "src/a.rs", "docs/x.md", "README.md" }, backend)
    eq(result.code, nil)
    eq(#result.warnings, 1)
    ok(
        warned(
            result,
            "Card 44444444 in " .. support.COLUMN_NAME.READY .. " is open and lists src/a.rs"
        )
    )
    result = board.run(
        "paths",
        { "11111111-a", "--add", "tests/a_test.luau", "--reason", "why" },
        backend
    )
    eq(#result.warnings, 1)
    ok(warned(result, "lists tests/a_test.luau"))
    result = board.run("paths", { "11111111-a", "docs/x.md", "CLAUDE.md", "src/gone.rs" }, backend)
    eq(result.warnings, {})
end)
