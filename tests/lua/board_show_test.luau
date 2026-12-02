--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local BODY_COLUMN = board_support.BODY_COLUMN
local with_comments = board_support.with_comments
local colored = board_support.colored

testing.test("show prints the card line, its description and its comments", function()
    -- Give a card a two-line description and two comments
    local cards = sample()
    cards[1].description = table.concat({ "Why it matters.", "Second line." }, "\n")
    local backend = with_comments()
    backend.cards = function()
        return cards
    end
    backend.card = function(_, id)
        for _, card in ipairs(cards) do
            if card.id == id then
                return card
            end
        end
        return nil, "no card " .. id
    end

    -- Show the card line, the description and the comments
    local result = cmd_board.run("show", { "11111111-a" }, backend)
    testing.eq(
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
    testing.eq(backend.calls[#backend.calls], { "family", ID_A })

    -- Refuse a card that is not there
    result = cmd_board.run("show", { "bbbbbbbb-b" }, fake(sample()))
    testing.eq(result.code, 1)

    -- Show a card with no description and no comments
    result = cmd_board.run("show", { "11111111-b" }, fake(sample()))
    testing.eq(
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
    testing.eq(cmd_board.run("show", {}, backend).code, 2)
    testing.eq(cmd_board.run("show", { "deadbeef" }, backend).code, 1)
end)

testing.test("show lists an open ask's choices and marks the recommended one", function()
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
    testing.ok(at > 0, result.output)
    testing.eq({ lines[at], lines[at + 1] }, want)
    testing.ok(not result.output:find("1. yes", 1, true), result.output)
end)

testing.test(
    "notes prints an answered question's choice and quote and an open one's not",
    function()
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

        -- Expect notes to show the answer under the first question and nothing under the open one
        local lines = {}
        for line in cmd_board.run("notes", { "cccccccc" }, backend).output:gmatch("[^\n]+") do
            lines[#lines + 1] = line:match("^%s*(.-)$")
        end
        testing.eq(#lines, 4)
        testing.ok(lines[1]:find("Which way?", 1, true), lines[1])
        testing.eq(lines[2], "answered: 2. right (" .. support.COLUMN_NAME.BACKLOG .. ")")
        testing.eq(lines[3], "quote: go right")
        testing.ok(lines[4]:find("And now?", 1, true), lines[4])

        -- Expect show to keep the open question's menu and show the answer too
        local shown = cmd_board.run("show", { "cccccccc" }, backend).output
        testing.ok(shown:find("quote: go right", 1, true), shown)
        testing.ok(shown:find("1. left (" .. support.COLUMN_NAME.READY .. ")", 1, true), shown)
    end
)

testing.test("show prints an Other answer's text and a bare answer's quote only", function()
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
    testing.ok(at["answered: other: up instead"], table.concat(lines, "\n"))
    testing.eq(at["answered: other: up instead"] + 1, at["quote: go up"])
    testing.ok(at["answered: 1. left"], "the choice wins over other")
    testing.ok(at["quote: no pick"], "quote kept without an answered line")
    testing.ok(at["quote: blank"], "quote kept for an empty other")
    for line in pairs(at) do
        testing.ok(
            not line:find("^answered:")
                or line == "answered: other: up instead"
                or line == "answered: 1. left",
            line
        )
    end
end)

testing.test("note --edit and --delete resolve the comment by prefix", function()
    local backend = with_comments()
    local result =
        cmd_board.run("note", { "cccccccc", "--edit", "bbbbbbbb", "fixed", "it" }, backend)
    testing.eq(result.output, "edited cccccccc bbbbbbbb")
    testing.eq(backend.calls[2], { "edit_note", ID_C, COMMENT_2, "fixed it" })
    result = cmd_board.run("note", { "cccccccc", "--delete", "aaaaaaaa-1" }, backend)
    testing.eq(result.output, "deleted cccccccc aaaaaaaa")
    testing.eq(backend.calls[4], { "delete_note", ID_C, COMMENT_1 })
end)

testing.test("note --edit and --delete refuse a bad comment prefix or a bad shape", function()
    -- Refuse a short, unknown or mistaken comment id
    local backend = with_comments()
    for _, args in ipairs({
        { "cccccccc", "--edit", "bbbb", "x" },
        { "cccccccc", "--delete", "zzzzzzzz" },
        { "cccccccc", "--delete", "cccccccc" },
    }) do
        local result = cmd_board.run("note", args, backend)
        testing.eq(result.code, 1)
    end

    -- Name the length a comment id needs
    testing.eq(
        cmd_board.run("note", { "cccccccc", "--delete", "bbbb" }, backend).message,
        "A comment id needs at least 8 hex characters: bbbb."
    )

    -- Name the id no comment starts with
    testing.eq(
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
        testing.eq(cmd_board.run("note", args, backend).code, 2)
    end

    -- Change nothing on the board
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] == "comments", call[1])
    end
end)

testing.test("move and note refuse before the backend is called", function()
    -- Refuse a column the board does not have
    local backend = fake(sample())
    local result = cmd_board.run("move", { "cccccccc", "doing" }, backend)
    testing.eq(result.code, 2)

    -- Refuse an unknown card
    result = cmd_board.run("move", { "deadbeef", support.Column.READY }, backend)
    testing.eq(result.code, 1)

    -- Refuse a note with no body
    result = cmd_board.run("note", { "cccccccc" }, backend)
    testing.eq(result.code, 2)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test(
    "add to Ready refuses a card with no size or a red one before the backend is called",
    function()
        -- Refuse a Ready card with no size, an unsized one or a red one
        local backend = fake(sample())
        for _, args in ipairs({
            { "X", "--column", support.Column.READY },
            { "X", "--column", support.Column.READY, "--size", "unsized" },
            { "X", "--column", support.Column.READY, "--size", "3+" },
        }) do
            testing.eq(cmd_board.run("add", args, backend).code, 2)
        end
        testing.eq(#backend.calls, 0)

        -- Accept a sized Backlog card
        testing.eq(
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
            "a " .. board.JUDGEMENT,
            "--done-when",
            "b " .. board.JUDGEMENT,
            "--done-when",
            "c " .. board.JUDGEMENT,
            "--checks",
            "dev test",
        }
        testing.eq(cmd_board.run("add", full, backend).code, nil)
    end
)

testing.test(
    "move to Ready refuses a white, uncoloured or red card and names dev board size",
    function()
        -- Refuse a white or red card and name dev board size
        for _, color in ipairs({ "white", "red" }) do
            local backend = fake({ colored(color) })
            local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("dev board size", 1, true), result.message)
            testing.eq(#backend.calls, 0)
        end

        -- Refuse an uncoloured card
        local backend = fake({ colored(nil) })
        local result = cmd_board.run("move", { "cccccccc", support.COLUMN_NAME.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("has no size", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
)

testing.test(
    "add scaffolds the v3 headings, fills Problem and keeps a text that has them",
    function()
        -- Refuse a bare description that lacks the other sections
        local backend = fake(sample())
        local result = cmd_board.run(
            "add",
            { "X", "--description", "It breaks.", "--size", "1", "--done-when", "a" },
            backend
        )
        testing.eq(result.code, 2)
        testing.ok(result.message:find(board.TEXT_UNDER .. "Change", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Keep a text that already has the headings
        cmd_board.run(
            "add",
            { "X", "--description", V2, "--size", "1", "--done-when", "a" },
            backend
        )
        testing.eq(backend.calls[1][4], V2)

        -- Keep an Icebox description as typed
        cmd_board.run(
            "add",
            { "X", "--column", support.Column.ICEBOX, "--description", "loose" },
            backend
        )
        testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", nil })

        -- Add an Icebox card with no description
        cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend)
        testing.eq(backend.calls[3], { "add", "X", support.COLUMN_NAME.ICEBOX, nil, nil })
    end
)

testing.test(
    "add composes the three sections from --problem, --change and --out-of-scope",
    function()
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
        testing.eq(result.output, "added cccccccc Backlog")
        testing.eq(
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
        testing.eq(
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
    end
)

testing.test("add refuses --description together with a section flag", function()
    -- Refuse a description beside each section flag
    local backend = fake(sample())
    for _, flag in ipairs({ "--problem", "--change", "--out-of-scope", "--source" }) do
        local result = cmd_board.run("add", { "X", "--description", "text", flag, "y" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--description", 1, true), result.message)
    end

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("add writes a Source section after Out of scope from --source", function()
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
    testing.eq(result.output, "added cccccccc Backlog")

    -- Write the trimmed source after Out of scope
    testing.eq(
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
