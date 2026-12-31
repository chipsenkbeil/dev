--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local read = require("@dev/board/cli/read")
local review = require("@dev/board/review")
local ui = require("@dev/ui")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local V2 = board_support.V2
local add_as_planner = board_support.add_as_planner
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local BODY_COLUMN = board_support.BODY_COLUMN
local with_comments = board_support.with_comments
local colored = board_support.colored

test("show prints the card line, its description and its comments", function()
    -- Give a card a two-line description and two comments
    local cards = sample()
    cards[1].description = table.concat({ "Why it matters.", "Second line." }, "\n")
    local backend = with_comments()
    backend.cards = function()
        return cards
    end
    backend.card = function(_: board.Backend, id: string)
        for _, card in ipairs(cards) do
            if card.id == id then
                return card
            end
        end
        return nil, "no card " .. id
    end

    -- Show the card line, the description and the comments
    local result = cmd_board.run("show", { "11111111-a" }, backend)
    eq(
        result.output,
        table.concat({
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "",
            "Why it matters.",
            "Second line.",
            "",
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  first line",
            (" "):rep(BODY_COLUMN) .. "second",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
        }, "\n")
    )
    eq(backend.calls[#backend.calls], { "family", ID_A })

    -- Refuse a card that is not there
    result = cmd_board.run("show", { "bbbbbbbb-b" }, fake(sample()))
    eq(result.code, 1)

    -- Show a card with no description and no comments
    result = cmd_board.run("show", { "11111111-b" }, fake(sample()))
    eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )

    -- Refuse a missing card and an unknown card
    eq(cmd_board.run("show", {}, backend).code, 2)
    eq(cmd_board.run("show", { "deadbeef" }, backend).code, 1)
end)

---Build a backend whose first card has a heading, two outcomes, a link and a parent.
local function drawn_backend()
    local cards = sample()
    cards[1].description = "## Problem\nWhy it matters."
    cards[1].outcomes = {
        { name = "A done", done = true },
        { name = "B open", done = false },
    }
    local backend = fake(cards)
    backend.kin = { parent = { id = ID_B, name = "Epic" } }
    function backend:card_url(id)
        return "https://pomb.example/t/" .. id
    end
    return backend
end

test("show with colour off prints the plain text, which claimed_view keeps", function()
    -- Show the card with no screen, then with a screen that has colour off
    local plain = cmd_board.run("show", { "11111111-a" }, drawn_backend()).output
    local screen = ui.context({ color = false, interactive = false, width = 100 })
    local off = cmd_board.run("show", { "11111111-a" }, drawn_backend(), nil, screen).output

    -- Expect the raw markdown, the link, the parent line and the unpainted outcomes
    local want = table.concat({
        "11111111  Ready  1 Pomodoro  docs  Write docs",
        "link: https://pomb.example/t/" .. ID_A,
        "parent: 11111111 Epic",
        "",
        "## Problem",
        "Why it matters.",
        "",
        "done when:",
        "- [x] A done",
        "- [ ] B open",
        "",
        "no comments",
    }, "\n")
    eq(plain, want)
    eq(off, want)

    -- Expect the claim's view to be the same text under the claim's own output
    local backend = drawn_backend()
    local card = assert(backend:card(ID_A))
    eq(read.claimed_view(backend, card, { output = "took" }).output, "took\n\n" .. want)
end)

test("show on a colour screen renders the markdown and paints outcomes, link and kin", function()
    -- Show the card on a colour screen as wide as the cap
    local screen = ui.context({ color = true, interactive = true, width = 300 })
    local output = cmd_board.run("show", { "11111111-a" }, drawn_backend(), nil, screen).output

    -- Expect a bold heading with no literal marker, then the painted lines
    eq(
        output,
        table.concat({
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "\27[2mlink: https://pomb.example/t/" .. ID_A .. "\27[0m",
            "\27[2mparent: 11111111 Epic\27[0m",
            "",
            "\27[1mProblem\27[0m",
            "",
            "Why it matters.",
            "",
            "done when:",
            "\27[32m- [x] A done\27[0m",
            "- [ ] B open",
            "",
            "no comments",
        }, "\n")
    )
    ok(not output:find("##", 1, true), "no literal heading marker remains")
end)

test("show on a colour screen wraps the description at the cap of 100 columns", function()
    -- Give the card a paragraph of 30 five-letter words on a very wide screen
    local backend = drawn_backend()
    assert(backend:card(ID_A)).description = string.rep("word ", 30)
    local screen = ui.context({ color = true, interactive = true, width = 300 })
    local output = cmd_board.run("show", { "11111111-a" }, backend, nil, screen).output

    -- Expect every description line to fit 100 columns and the paragraph to span lines
    local lines = 0
    for line in output:gmatch("[^\n]*word[^\n]*") do
        lines += 1
        ok(#line <= 100, "a description line fits the cap")
    end
    ok(lines >= 2, "the paragraph wraps")
end)

test("show on a narrow colour screen wraps at the screen width", function()
    -- Give the card a long paragraph and a screen of 60 columns
    local backend = drawn_backend()
    assert(backend:card(ID_A)).description = string.rep("word ", 30)
    local screen = ui.context({ color = true, interactive = true, width = 60 })
    local output = cmd_board.run("show", { "11111111-a" }, backend, nil, screen).output

    -- Expect every description line to fit 60 columns
    local lines = 0
    for line in output:gmatch("[^\n]*word[^\n]*") do
        lines += 1
        ok(#line <= 60, "a description line fits the screen")
    end
    ok(lines >= 3, "the paragraph wraps at the narrow width")
end)

test("show on a colour screen draws a card with no link, no kin and no description", function()
    -- Show a card on a backend with no host, no family and an empty description
    local screen = ui.context({ color = true, interactive = true, width = 100 })
    local output = cmd_board.run("show", { "11111111-b" }, fake(sample()), nil, screen).output

    -- Expect no escape for the missing parts and the placeholder text
    eq(
        output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )
end)

test("show prints one fixed line per seat with a dash for each missing value", function()
    -- Give the card a decided seat, an unanswered one and a holder with a space in it
    local backend = fake(sample())
    backend.seats = function(_: board.Backend, id: string)
        eq(id, ID_B)
        return {
            {
                name = review.Kind.CODE,
                holder = "dev/worker/1",
                verdict = review.SeatVerdict.APPROVED,
                revision = "abc",
            },
            { name = review.Kind.STYLE },
            {
                name = review.Kind.TEST,
                holder = "member u-7",
                verdict = review.SeatVerdict.CHANGES_NEEDED,
                revision = "def",
            },
        }
    end

    -- Expect the seats block between the description and the comments
    local output = cmd_board.run("show", { "11111111-b" }, backend).output
    eq(
        output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "",
            "no description",
            "",
            "seats:",
            "- code dev/worker/1 approved abc",
            "- style - - -",
            "- test member_u-7 changes_needed def",
            "",
            "no comments",
        }, "\n")
    )
end)

test("show prints no seats section for a backend with no seats or a card with none", function()
    -- Show a card on a backend that has no seats method
    local backend = fake(sample())
    eq(backend.seats, nil)
    local output = cmd_board.run("show", { "11111111-b" }, backend).output
    ok(not output:find("seats:", 1, true), output)

    -- Show a card whose backend answers an empty list
    backend.seats = function()
        return {}
    end
    output = cmd_board.run("show", { "11111111-b" }, backend).output
    ok(not output:find("seats:", 1, true), output)
end)

test("show fails with the reason when the seats cannot be read", function()
    -- Make the seat read fail
    local backend = fake(sample())
    backend.seats = function()
        return nil, "pomb is down"
    end

    -- Expect a failure that carries the reason
    local result = cmd_board.run("show", { "11111111-b" }, backend)
    eq(result.code, 1)
    eq(result.message, "Pomb is down.")
end)

test("show lists an open ask's choices and marks the recommended one", function()
    -- Give a card an open ask and an answered one
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = "Which way?",
            kind = "question",
            question = {
                text = "Which way?",
                recommended = 2,
                choices = {
                    { label = "left", column = support.COLUMN_NAME.READY },
                    { label = "right", column = support.COLUMN_NAME.BACKLOG },
                },
            },
        },
        {
            id = COMMENT_2,
            who = "worker",
            at = "2026-10-27T10:00:00Z",
            body = "Done?",
            kind = "question",
            question = {
                answer = "1",
                choices = { { label = "yes", column = support.COLUMN_NAME.DONE } },
            },
        },
    }

    -- Show the card and trim the indent off each line
    local result = cmd_board.run("show", { "11111111-a" }, backend)
    local lines = {}
    for line in result.output:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%s*(.-)$")
    end

    -- Find the open ask's choices and mark the recommended one
    local want = {
        "1. left (" .. support.COLUMN_NAME.READY .. ")",
        "2. right (" .. support.COLUMN_NAME.BACKLOG .. ") [recommended]",
    }
    local at = 0
    for index, line in ipairs(lines) do
        if line == want[1] then
            at = index
        end
    end

    -- Check the open ask's choices and leave out the answered one's
    ok(at > 0, result.output)
    eq({ lines[at], lines[at + 1] }, want)
    ok(not result.output:find("1. yes", 1, true), result.output)
end)

test("notes prints an answered question's choice and quote and an open one's menu", function()
    -- Give a card an answered question and an open one
    local backend = fake(sample())
    local choices = {
        { label = "left", column = support.COLUMN_NAME.READY },
        { label = "right", column = support.COLUMN_NAME.BACKLOG },
    }
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = "Which way?",
            kind = "question",
            question = {
                text = "Which way?",
                choices = choices,
                answer = { choice = 2, quote = "go right" },
            },
        },
        {
            id = COMMENT_2,
            who = "worker",
            at = "2026-10-27T10:00:00Z",
            body = "And now?",
            kind = "question",
            question = { text = "And now?", choices = choices },
        },
    }

    -- Expect notes to show the answer under the first question and the menu under the open one
    local lines = {}
    for line in cmd_board.run("notes", { "cccccccc" }, backend).output:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%s*(.-)$")
    end
    eq(#lines, 6)
    ok(lines[1]:find("Which way?", 1, true), lines[1])
    eq(lines[2], "answered: 2. right (" .. support.COLUMN_NAME.BACKLOG .. ")")
    eq(lines[3], "quote: go right")
    ok(lines[4]:find("And now?", 1, true), lines[4])
    eq(lines[5], "1. left (" .. support.COLUMN_NAME.READY .. ")")
    eq(lines[6], "2. right (" .. support.COLUMN_NAME.BACKLOG .. ")")

    -- Expect show to keep the open question's menu and show the answer too
    local shown = cmd_board.run("show", { "cccccccc" }, backend).output
    ok(shown:find("quote: go right", 1, true), shown)
    ok(shown:find("1. left (" .. support.COLUMN_NAME.READY .. ")", 1, true), shown)
end)

test("show prints an Other answer's text and a bare answer's quote only", function()
    -- Answer with Other, with only a quote, with an empty Other and with both
    local backend = fake(sample())
    local choices = { { label = "left" }, { label = "right" } }
    local function asked(id, text, answer)
        return {
            id = id,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = text,
            kind = "question",
            question = { text = text, choices = choices, answer = answer },
        }
    end
    backend.listed = {
        asked(COMMENT_1, "Which way?", { other = "up instead", quote = "go up" }),
        asked(COMMENT_2, "And now?", { quote = "no pick" }),
        asked("dddddddd-3333-4333-8333-333333333333", "Last?", { other = "", quote = "blank" }),
        asked("eeeeeeee-4444-4444-8444-444444444444", "Both?", { choice = 1, other = "x" }),
    }

    -- Expect the Other text before its quote and no answered line for the other two
    local lines = {}
    for line in cmd_board.run("show", { "cccccccc" }, backend).output:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%s*(.-)$")
    end
    local at = {}
    for i, line in ipairs(lines) do
        at[line] = i
    end
    ok(at["answered: other: up instead"], table.concat(lines, "\n"))
    eq(at["answered: other: up instead"] + 1, at["quote: go up"])
    ok(at["answered: 1. left"], "the choice wins over other")
    ok(at["quote: no pick"], "quote kept without an answered line")
    ok(at["quote: blank"], "quote kept for an empty other")
    for line in pairs(at) do
        ok(
            not line:find("^answered:")
                or line == "answered: other: up instead"
                or line == "answered: 1. left",
            line
        )
    end
end)

test("note --edit and --delete resolve the comment by prefix", function()
    local backend = with_comments()
    local result =
        cmd_board.run("note", { "cccccccc", "--edit", "bbbbbbbb", "fixed", "it" }, backend)
    eq(result.output, "edited cccccccc bbbbbbbb")
    eq(backend.calls[2], { "edit_note", ID_C, COMMENT_2, "fixed it" })
    result = cmd_board.run("note", { "cccccccc", "--delete", "aaaaaaaa-1" }, backend)
    eq(result.output, "deleted cccccccc aaaaaaaa")
    eq(backend.calls[4], { "delete_note", ID_C, COMMENT_1 })
end)

test("note --edit and --delete refuse a bad comment prefix or a bad shape", function()
    -- Refuse a short, unknown or mistaken comment id
    local backend = with_comments()
    for _, args in ipairs({
        { "cccccccc", "--edit", "bbbb", "x" },
        { "cccccccc", "--delete", "zzzzzzzz" },
        { "cccccccc", "--delete", "cccccccc" },
    }) do
        local result = cmd_board.run("note", args, backend)
        eq(result.code, 1)
    end

    -- Name the length a comment id needs
    eq(
        cmd_board.run("note", { "cccccccc", "--delete", "bbbb" }, backend).message,
        "A comment id needs at least 8 hex characters: bbbb."
    )

    -- Name the id no comment starts with
    eq(
        cmd_board.run("note", { "cccccccc", "--delete", "cccccccc" }, backend).message,
        "No comment starts with cccccccc."
    )

    -- Refuse a missing id, a missing body and a stray word
    for _, args in ipairs({
        { "cccccccc", "--edit", "bbbbbbbb" },
        { "cccccccc", "--edit" },
        { "cccccccc", "--delete" },
        { "cccccccc", "--delete", "bbbbbbbb", "extra" },
    }) do
        eq(cmd_board.run("note", args, backend).code, 2)
    end

    -- Change nothing on the board
    for _, call in ipairs(backend.calls) do
        ok(call[1] == "comments", call[1])
    end
end)

test("move and note refuse before the backend is called", function()
    -- Refuse a column the board does not have
    local backend = fake(sample())
    local result = cmd_board.run("move", { "cccccccc", "doing" }, backend)
    eq(result.code, 2)

    -- Refuse an unknown card
    result = cmd_board.run("move", { "deadbeef", support.Column.READY }, backend)
    eq(result.code, 1)

    -- Refuse a note with no body
    result = cmd_board.run("note", { "cccccccc" }, backend)
    eq(result.code, 2)

    -- Send nothing
    eq(#backend.calls, 0)
end)

test(
    "add to Ready refuses a card with no size or a red one before the backend is called",
    function()
        -- Refuse a Ready card with no size, an unsized one or a red one
        local backend = fake(sample())
        for _, args in ipairs({
            { "X", "--column", support.Column.READY },
            { "X", "--column", support.Column.READY, "--size", "unsized" },
            { "X", "--column", support.Column.READY, "--size", "3+" },
        }) do
            eq(add_as_planner(args, backend).code, 2)
        end
        eq(#backend.calls, 0)

        -- Accept a sized Backlog card
        eq(
            cmd_board.run("add", {
                "X",
                "--column",
                support.Column.BACKLOG,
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
            }, backend).code,
            nil
        )

        -- Accept a full Ready card
        local full = {
            "X",
            "--column",
            support.Column.READY,
            "--size",
            "3",
            "--description",
            V2,
            "--done-when",
            "a " .. board.CHECK_OPEN .. "dev test)",
            "--done-when",
            "b " .. board.CHECK_OPEN .. "dev test)",
            "--done-when",
            "c " .. board.JUDGEMENT,
            "--checks",
            "dev test",
        }
        eq(add_as_planner(full, backend).code, nil)
    end
)

test("move to Ready refuses a white, uncoloured or red card and names dev board size", function()
    -- Refuse a white or red card and name dev board size
    for _, color in ipairs({ "white", "red" }) do
        local backend = fake({ colored(color) })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        eq(result.code, 1)
        ok(result.message:find("dev board size", 1, true), result.message)
        eq(#backend.calls, 0)
    end

    -- Refuse an uncoloured card
    local backend = fake({ colored(nil) })
    local result = cmd_board.run("move", { "cccccccc", support.COLUMN_NAME.READY }, backend)
    eq(result.code, 1)
    ok(result.message:find("has no size", 1, true), result.message)
    eq(#backend.calls, 0)
end)

test("add scaffolds the v3 headings, fills Problem and keeps a text that has them", function()
    -- Refuse a bare description that lacks the other sections
    local backend = fake(sample())
    local result = cmd_board.run(
        "add",
        { "X", "--description", "It breaks.", "--size", "1", "--done-when", "a" },
        backend
    )
    eq(result.code, 2)
    ok(result.message:find(board.TEXT_UNDER .. "Change", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Keep a text that already has the headings
    cmd_board.run("add", { "X", "--description", V2, "--size", "1", "--done-when", "a" }, backend)
    eq(backend.calls[1][4], V2)

    -- Keep an Icebox description as typed
    cmd_board.run(
        "add",
        { "X", "--column", support.Column.ICEBOX, "--description", "loose" },
        backend
    )
    eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", nil })

    -- Add an Icebox card with no description
    cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend)
    eq(backend.calls[3], { "add", "X", support.COLUMN_NAME.ICEBOX, nil, nil })
end)

test("add composes the three sections from --problem, --change and --out-of-scope", function()
    -- Compose the three sections from their flags
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "It breaks.",
        "--change",
        "- fix it",
        "--out-of-scope",
        "nothing",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    eq(result.output, "added cccccccc Backlog")
    eq(
        backend.calls[1][4],
        table.concat({
            "## Problem",
            "It breaks.",
            "",
            "## Change",
            "- fix it",
            "",
            "## Out of scope",
            "nothing",
            "",
        }, "\n")
    )

    -- Trim the space around each section
    cmd_board.run("add", {
        "X",
        "--problem",
        "  only  ",
        "--change",
        " x ",
        "--out-of-scope",
        " y ",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    eq(
        backend.calls[2][4],
        table.concat({
            "## Problem",
            "only",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n")
    )
end)

test("add refuses --description together with a section flag", function()
    -- Refuse a description beside each section flag
    local backend = fake(sample())
    for _, flag in ipairs({ "--problem", "--change", "--out-of-scope", "--source" }) do
        local result = cmd_board.run("add", { "X", "--description", "text", flag, "y" }, backend)
        eq(result.code, 2)
        ok(result.message:find("--description", 1, true), result.message)
    end

    -- Send nothing
    eq(#backend.calls, 0)
end)

test("add writes a Source section after Out of scope from --source", function()
    -- Add a card with a padded source
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "p",
        "--change",
        "- c",
        "--out-of-scope",
        "n",
        "--source",
        '  "Ship it." 2026-11-17 https://example.com/c/1  ',
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    eq(result.output, "added cccccccc Backlog")

    -- Write the trimmed source after Out of scope
    eq(
        backend.calls[1][4],
        table.concat({
            "## Problem",
            "p",
            "",
            "## Change",
            "- c",
            "",
            "## Out of scope",
            "n",
            "",
            "## Source",
            '"Ship it." 2026-11-17 https://example.com/c/1',
            "",
        }, "\n")
    )
end)
