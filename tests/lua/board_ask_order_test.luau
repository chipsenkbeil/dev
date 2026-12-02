--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local fake = board_support.fake
local sample = board_support.sample
local colored = board_support.colored
local blocked_cards = board_support.blocked_cards
local with_taste = board_support.with_taste

testing.test("ask refuses an unplanned card, naming what it lacks, and posts nothing", function()
    for _, case in ipairs({
        { id = "11111111-b", lacks = { "a size", "## Problem" } },
        { id = "11111111-a", lacks = { "Done when outcomes" } },
    }) do
        -- Give a plain backend
        local backend = fake(sample())

        -- Ask on a card that is not planned
        local result = cmd_board.run(
            "ask",
            with_taste({
                case.id,
                "--question",
                "Which?",
                "--choice",
                "Ready=Ship it",
                "--recommend",
                "1",
                "--why",
                "w",
            }),
            backend
        )

        -- Expect a refusal that names what the card lacks and no write
        testing.eq(result.code, 1, case.id)
        testing.ok(result.message:find("is not planned", 1, true), result.message)
        for _, item in ipairs(case.lacks) do
            testing.ok(result.message:find(item, 1, true), result.message)
        end
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("answer refuses a card with no open question and writes nothing", function()
    -- Give a plain backend with no needs:human label and no question
    local cards = sample()
    local backend = fake(cards)

    -- Answer a card
    local result =
        cmd_board.run("answer", { "11111111-a", "--choice", "1", "--quote", "yes" }, backend)

    -- Expect a refusal and no write
    testing.eq(result.code, 1)
    testing.ok(result.message:find("holds no open question", 1, true), result.message)
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "comments")
end)

local ROLE = "reviewer"

local function question_comment(addressee, id, answer)
    return {
        id = id or "qqqqqqqq-1111-4111-8111-111111111111",
        who = "worker",
        actor = "agent",
        at = "2026-10-27T09:30:12Z",
        body = "Which way?",
        kind = board.NoteKind.QUESTION,
        question = { text = "Which way?", choices = {}, addressee = addressee, answer = answer },
    }
end

testing.test("answer needs a quote on a needs:human card with no open question", function()
    -- Give a blocked card and no comments
    local backend = fake(blocked_cards())

    -- Answer it without a quote
    local result = cmd_board.run("answer", { "11111111-a", "--choice", "1" }, backend)

    -- Expect a usage refusal and no answer sent
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "comments")
end)

testing.test("answer ignores an answered owner question beside an open role question", function()
    -- Give a card with an answered owner question and an open role question
    local backend = fake(sample())
    backend.listed = {
        question_comment(nil, "aaaaaaaa-1111-4111-8111-111111111111", { choice = 1 }),
        question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111"),
    }

    -- Answer with no quote
    local result = cmd_board.run("answer", { "11111111-a", "--choice", "1" }, backend)

    -- Expect the answer sent with no quote
    testing.eq(result.output, "answered 11111111 with choice 1")
    testing.eq(backend.calls[#backend.calls], { "answer", ID_A, { choice = 1 }, nil, nil })
end)

testing.test("answer --question narrows the quote rule to the named question", function()
    -- Give a card with an open owner question and an open role question
    local backend = fake(sample())
    backend.listed = {
        question_comment(nil, "aaaaaaaa-1111-4111-8111-111111111111"),
        question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111"),
    }

    -- Answer only the role question with no quote
    local result = cmd_board.run(
        "answer",
        { "11111111-a", "--choice", "1", "--question", "bbbbbbbb" },
        backend
    )
    testing.eq(result.output, "answered 11111111 with choice 1")

    -- Answer only the owner question with no quote and expect a usage refusal
    result = cmd_board.run(
        "answer",
        { "11111111-a", "--choice", "1", "--question", "aaaaaaaa" },
        backend
    )
    testing.eq(result.code, 2)
end)

testing.test("answer to a question with an addressee needs no quote and no label", function()
    -- Give a card with no needs:human label and an open question to a role
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE) }

    -- Answer it with a choice alone
    local result = cmd_board.run("answer", { "11111111-a", "--choice", "2" }, backend)

    -- Expect the answer sent with no quote
    testing.eq(result.output, "answered 11111111 with choice 2")
    testing.eq(backend.calls[#backend.calls], { "answer", ID_A, { choice = 2 }, nil, nil })
end)

testing.test("answer to an owner question still needs a quote, label or not", function()
    -- Give a card with no label and an open question that has no addressee
    local backend = fake(sample())
    backend.listed = { question_comment(nil) }

    -- Answer it without a quote
    local result = cmd_board.run("answer", { "11111111-a", "--choice", "2" }, backend)

    -- Expect a usage refusal and no answer sent
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--quote", 1, true), result.message)
    testing.eq(#backend.calls, 1)

    -- Answer it with a quote and expect the answer sent
    result = cmd_board.run("answer", { "11111111-a", "--choice", "2", "--quote", "go" }, backend)
    testing.eq(result.output, "answered 11111111 with choice 2")
    testing.eq(backend.calls[#backend.calls], { "answer", ID_A, { choice = 2 }, "go", nil })
end)

testing.test("answer needs a quote when one of several open questions asks the owner", function()
    -- Give a card with an open question to a role and one to the owner
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE), question_comment(nil) }

    -- Answer both with no quote
    local result = cmd_board.run("answer", { "11111111-a", "--choice", "1" }, backend)

    -- Expect a usage refusal and no answer sent
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--quote", 1, true), result.message)
    testing.eq(#backend.calls, 1)
end)

testing.test("answer refuses an empty quote, a bad choice and missing flags", function()
    -- Give a blocked card a plain backend
    local backend = fake(blocked_cards())

    -- Answer with each malformed argument list
    for _, args in ipairs({
        { "11111111-a", "--choice", "1", "--quote" },
        { "11111111-a", "--choice", "1", "--quote", "  " },
        { "11111111-a", "--choice", "0", "--quote", "yes" },
        { "11111111-a", "--choice", "x", "--quote", "yes" },
        { "11111111-a", "--quote", "yes" },
        { "11111111-a", "--choice", "1", "--other", "x", "--quote", "yes" },
        { "11111111-a", "--other", "  ", "--quote", "yes" },
        { "11111111-a" },
    }) do
        testing.eq(cmd_board.run("answer", args, backend).code, 2, table.concat(args, " "))
    end

    -- Expect no write
    for _, call in ipairs(backend.calls) do
        testing.eq(call[1], "comments")
    end
end)

testing.test("answer --other sends the other text to the backend and no choice", function()
    -- Give a card with an open role question
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111") }

    -- Answer with other text and a quote
    local result = cmd_board.run(
        "answer",
        { "11111111-a", "--other", "see b1f24406", "--quote", "go" },
        backend
    )

    -- Expect an answer table that holds other and no choice
    testing.eq(result.output, "answered 11111111 with other text")
    testing.eq(
        backend.calls[#backend.calls],
        { "answer", ID_A, { other = "see b1f24406" }, "go", nil }
    )
end)

testing.test("answer --other on an owner question needs a quote and sends nothing", function()
    -- Give a blocked card and no comments, which asks the owner
    local backend = fake(blocked_cards())

    -- Answer with other text and no quote
    local result = cmd_board.run("answer", { "11111111-a", "--other", "see b1f24406" }, backend)

    -- Expect a usage refusal and no answer sent
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--quote", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        testing.eq(call[1], "comments")
    end
end)

testing.test("a needs:human card moves within its own column and not out of it", function()
    -- Label an Icebox card needs:human
    local cards = sample()
    cards[1].labels = { "needs:human" }
    cards[1].column = support.COLUMN_NAME.ICEBOX
    local backend = fake(cards)

    -- Move it within its own column
    local result = cmd_board.run("move", { "11111111-a", support.Column.ICEBOX }, backend)
    testing.eq(result.output, "moved 11111111 to Icebox")
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.ICEBOX } })

    -- Refuse a move out of it
    result = cmd_board.run("move", { "11111111-a", support.Column.BACKLOG }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("needs:human", 1, true), result.message)
    testing.eq(#backend.calls, 1)
end)

local function column_of_three()
    local cards = sample()
    cards[2].column = support.COLUMN_NAME.READY
    cards[3].column = support.COLUMN_NAME.READY
    cards[3].labels = { "needs:human" }
    return cards
end

testing.test("order moves the named cards to positions 0, 1, 2 and prints the column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Order two of them
    local result = cmd_board.run("order", { "cccccccc", "11111111-a" }, backend)

    -- Expect the moves and the column as printed
    testing.eq(result.code, nil)
    testing.eq(backend.calls, {
        { "move", ID_C, support.COLUMN_NAME.READY, 0 },
        { "move", ID_A, support.COLUMN_NAME.READY, 1 },
    })
    testing.eq(
        result.output,
        table.concat({
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "11111111  Ready  unsized  -  Fix lint",
        }, "\n")
    )
end)

testing.test(
    "order repeats the moves once when the first pass leaves an unnamed card on top",
    function()
        -- Give a board that drops the first two moves
        local backend = fake(column_of_three())
        backend.ignore_moves = 2

        -- Order two cards
        local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

        -- Expect a second pass and the column as printed
        testing.eq(result.code, nil)
        testing.eq(#backend.calls, 4)
        testing.eq(
            result.output,
            table.concat({
                "cccccccc  Ready  unsized  needs:human  Old thing",
                "11111111  Ready  unsized  -  Fix lint",
                "11111111  Ready  1 Pomodoro  docs  Write docs",
            }, "\n")
        )
    end
)

testing.test("order fails when an unnamed card stays on top after the repeat", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order two cards
    local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

    -- Expect a refusal that names the card and the column
    testing.eq(result.code, 1)
    testing.ok(result.message:find("11111111", 1, true), result.message)
    testing.ok(result.message:find("Ready", 1, true), result.message)
    testing.eq(#backend.calls, 4)
end)

testing.test("order names every misplaced card when the repeat does not fix them", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order the two cards that sit below the first
    local result = cmd_board.run("order", { "11111111-b", "cccccccc" }, backend)

    -- Expect one refusal that names both cards the order did not move
    testing.eq(result.code, 1)
    local _, named = result.message:gsub("11111111", "")
    testing.eq(named, 2)
    testing.ok(result.message:find("cards ", 1, true), result.message)
    testing.eq(#backend.calls, 4)
end)

testing.test("order checks the top of the named cards' lane and not of the column", function()
    -- Put the named cards in a lane of their own and drop the first two moves
    local cards = column_of_three()
    cards[1].lane = "lane-one"
    cards[2].lane = "lane-two"
    cards[3].lane = "lane-two"
    local backend = fake(cards)
    backend.ignore_moves = 2

    -- Order the two cards
    local result = cmd_board.run("order", { "11111111-b", "cccccccc" }, backend)

    -- Expect no second pass
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 2)
end)

testing.test("order --last puts one card after every other card of its column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Send the first card to the bottom
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the move to the last place and the column as printed
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 2 } })
    testing.eq(
        result.output,
        table.concat({
            "11111111  Ready  unsized  -  Fix lint",
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
        }, "\n")
    )
end)

testing.test("order --last counts the places of the named cards' lane only", function()
    -- Give two cards in each of two lanes
    local cards = column_of_three()
    cards[4] = {
        id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        name = "Fourth",
        column = support.COLUMN_NAME.READY,
        size = "unsized",
        labels = {},
    }
    cards[1].lane, cards[2].lane = "lane-one", "lane-one"
    cards[3].lane, cards[4].lane = "lane-two", "lane-two"
    local backend = fake(cards)

    -- Send the first card of lane one to the bottom of its lane
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the last place among the two cards of that lane, and the lane's last card to be it
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 1 } })
    local lane_one = {}
    for _, card in ipairs(cards) do
        if card.lane == "lane-one" then
            lane_one[#lane_one + 1] = card.id
        end
    end
    testing.eq(lane_one, { ID_B, ID_A })
end)

testing.test("order --last keeps the order named at the bottom of over 100 cards", function()
    -- Give a Ready column of 120 cards
    local function id_of(n)
        return string.format("%08x-0000-4000-8000-%012x", n, n)
    end
    local cards = {}
    for n = 1, 120 do
        cards[n] = {
            id = id_of(n),
            name = "Card " .. n,
            column = support.COLUMN_NAME.READY,
            size = "unsized",
            labels = {},
        }
    end
    local backend = fake(cards)

    -- Send three cards from the top and the middle to the bottom, in a new order
    local named = { id_of(60), id_of(1), id_of(100) }
    local result = cmd_board.run("order", { "--last", named[1], named[2], named[3] }, backend)

    -- Expect the three last places in the order named, and the others in their old order
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 3)
    testing.eq(backend.calls[1][4], 119)
    testing.eq(backend.calls[3][4], 119)
    local ids = {}
    for _, card in ipairs(cards) do
        ids[#ids + 1] = card.id
    end
    testing.eq({ ids[118], ids[119], ids[120] }, named)
    testing.eq(ids[1], id_of(2))
    testing.eq(ids[117], id_of(120))
end)

testing.test(
    "order --last fails when a card stays among the named cards after the repeat",
    function()
        -- Give a board that drops the moves of both passes
        local backend = fake(column_of_three())
        backend.ignore_moves = 2

        -- Send the first card to the bottom
        local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

        -- Expect a refusal that names the column
        testing.eq(result.code, 1)
        testing.ok(result.message:find("Ready", 1, true), result.message)
        testing.eq(#backend.calls, 2)
    end
)

testing.test("order makes no second pass when the first is right", function()
    local backend = fake(column_of_three())
    local result = cmd_board.run("order", { "11111111-a", "11111111-b" }, backend)
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 2)
end)

testing.test(
    "order refuses cards of two columns, an unknown card and a card named twice",
    function()
        -- Refuse cards of two columns
        local cards = sample()
        local backend = fake(cards)
        local result = cmd_board.run("order", { "11111111-a", "11111111-b", "cccccccc" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("one column", 1, true), result.message)

        -- Refuse an unknown card
        result = cmd_board.run("order", { "11111111-a", "deadbeef" }, backend)
        testing.eq(result.code, 1)

        -- Refuse a card named twice
        cards = column_of_three()
        backend = fake(cards)
        result = cmd_board.run("order", { "11111111-a", "11111111-a" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("twice", 1, true), result.message)

        -- Refuse a missing card list and an unknown flag, and expect no write
        testing.eq(cmd_board.run("order", {}, backend).code, 2)
        testing.eq(cmd_board.run("order", { "--bogus" }, backend).code, 2)
        testing.eq(#backend.calls, 0)
    end
)

testing.test("label refuses to add needs:human in every column and names dev board ask", function()
    -- Refuse the label on a card and point at dev board ask
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "+needs:human" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("dev board ask", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Refuse the label on a new card
    local added = cmd_board.run("add", { "Idea", "--label", "needs:human" }, backend)
    testing.eq(added.code, 2)
    testing.eq(#backend.calls, 0)

    -- Refuse the label in the columns that hold needs:human cards
    for _, column in ipairs({ support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.ICEBOX }) do
        local cards = sample()
        cards[1].column = column
        backend = fake(cards)
        result = cmd_board.run("label", { "11111111-a", "needs:human" }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("dev board ask", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("ask sends one ask call and no label call", function()
    -- Give the first card a judgement outcome
    local cards = sample()
    cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
    local backend = fake(cards)

    -- Ask a question with two choices
    local result = cmd_board.run(
        "ask",
        with_taste({
            "11111111-a",
            "--question",
            "Which?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        }),
        backend
    )

    -- Expect one ask call and no label call
    testing.eq(result.output, "asked 11111111")
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "ask")
end)

testing.test("move to Ready allows an epic and a card without children", function()
    -- Give a green card two open children
    local backend = fake({ colored("green") })
    backend.kin = { children = { done = 0, total = 2 } }

    -- Move it to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.output, "moved cccccccc to Ready")

    -- Move it back to Backlog
    result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
    testing.eq(result.output, "moved cccccccc to Backlog")
end)
