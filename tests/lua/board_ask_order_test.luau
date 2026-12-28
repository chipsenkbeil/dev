--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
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

local function with_unchanged(args)
    local full = {}
    for _, word in ipairs(args) do
        full[#full + 1] = word
    end
    full[#full + 1] = "--unchanged"
    full[#full + 1] = "stands"
    return full
end

local function settled_description()
    return table.concat({ "## Problem", "Settled.", "" }, "\n")
end

local function answer_call(backend)
    local found
    for _, call in ipairs(backend.calls) do
        if call[1] == "answer" then
            found = call
        end
    end
    return found
end

local SETTLED = "\nreason posted as a decision note"

test("ask refuses an unplanned card, naming what it lacks, and posts nothing", function()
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
        eq(result.code, 1, case.id)
        ok(result.message:find("is not planned", 1, true), result.message)
        for _, item in ipairs(case.lacks) do
            ok(result.message:find(item, 1, true), result.message)
        end
        eq(#backend.calls, 0)
    end
end)

test("answer refuses a card with no open question and writes nothing", function()
    -- Give a plain backend with no needs:human label and no question
    local cards = sample()
    local backend = fake(cards)

    -- Answer a card
    local result = cmd_board.run(
        "answer",
        with_unchanged({ "11111111-a", "--choice", "1", "--via", "typed", "--quote", "yes" }),
        backend
    )

    -- Expect a refusal and no write
    eq(result.code, 1)
    ok(result.message:find("holds no open question", 1, true), result.message)
    eq(#backend.calls, 1)
    eq(backend.calls[1][1], "comments")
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

test("answer needs a quote on a needs:human card with no open question", function()
    -- Give a blocked card and no comments
    local backend = fake(blocked_cards())

    -- Answer it without a quote
    local result =
        cmd_board.run("answer", with_unchanged({ "11111111-a", "--choice", "1" }), backend)

    -- Expect a usage refusal and no answer sent
    eq(result.code, 2)
    eq(#backend.calls, 1)
    eq(backend.calls[1][1], "comments")
end)

test("answer with neither --file nor --unchanged, or with both, exits 2 before any call", function()
    -- Give a card with an open owner question and a readable description file
    local backend = fake(sample())
    backend.listed = { question_comment(nil) }
    local file = support.tempdir() .. "/next.md"
    assert(fs.write(file, settled_description()))

    -- Answer with neither flag, with both, with a blank reason and with an unreadable file
    for _, args in ipairs({
        { "11111111-a", "--choice", "1", "--via", "typed", "--quote", "go" },
        {
            "11111111-a",
            "--choice",
            "1",
            "--via",
            "typed",
            "--quote",
            "go",
            "--file",
            file,
            "--unchanged",
            "stands",
        },
        { "11111111-a", "--choice", "1", "--via", "typed", "--quote", "go", "--unchanged", "  " },
        {
            "11111111-a",
            "--choice",
            "1",
            "--via",
            "typed",
            "--quote",
            "go",
            "--file",
            file .. ".missing",
        },
        {
            "11111111-a",
            "--choice",
            "1",
            "--via",
            "typed",
            "--quote",
            "go",
            "--unchanged",
            "x",
            "--seen",
            "abc",
        },
    }) do
        local result = cmd_board.run("answer", args, backend)

        -- Expect a usage refusal before the backend was called
        eq(result.code, 2, table.concat(args, " "))
    end
    eq(#backend.calls, 0)
end)

test("answer refuses --file before posting while another owner question stays open", function()
    -- Give a card with two open owner questions
    local backend = fake(sample())
    backend.listed = {
        question_comment(nil, "aaaaaaaa-1111-4111-8111-111111111111"),
        question_comment(nil, "bbbbbbbb-1111-4111-8111-111111111111"),
    }
    local file = support.tempdir() .. "/next.md"
    assert(fs.write(file, settled_description()))

    -- Answer the first with --file and expect a refusal that names the second
    local args = {
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "go",
        "--question",
        "aaaaaaaa",
        "--file",
        file,
    }
    local result = cmd_board.run("answer", args, backend)
    eq(result.code, 1)
    ok(result.message:find("bbbbbbbb", 1, true), result.message)
    eq(answer_call(backend), nil)

    -- Answer it with --unchanged and expect the answer and the held card named
    result = cmd_board.run(
        "answer",
        with_unchanged({
            "11111111-a",
            "--choice",
            "1",
            "--via",
            "typed",
            "--quote",
            "go",
            "--question",
            "aaaaaaaa",
        }),
        backend
    )
    ok(answer_call(backend) ~= nil)
    ok(result.output:find("The card stays held on 1 open owner question: bbbbbbbb.", 1, true))
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "note" and call[1] ~= "set_description", call[1])
    end
end)

test("answer ignores an answered owner question beside an open role question", function()
    -- Give a card with an answered owner question and an open role question
    local backend = fake(sample())
    backend.listed = {
        question_comment(nil, "aaaaaaaa-1111-4111-8111-111111111111", { choice = 1 }),
        question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111"),
    }

    -- Answer with no quote
    local result =
        cmd_board.run("answer", with_unchanged({ "11111111-a", "--choice", "1" }), backend)

    -- Expect the answer sent with no quote
    eq(result.output, "answered 11111111 with choice 1" .. SETTLED)
    eq(answer_call(backend), { "answer", ID_A, { choice = 1 }, nil, nil })
end)

test("answer --question narrows the quote rule to the named question", function()
    -- Give a card with an open owner question and an open role question
    local backend = fake(sample())
    backend.listed = {
        question_comment(nil, "aaaaaaaa-1111-4111-8111-111111111111"),
        question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111"),
    }

    -- Answer only the role question with no quote
    local result = cmd_board.run(
        "answer",
        with_unchanged({ "11111111-a", "--choice", "1", "--question", "bbbbbbbb" }),
        backend
    )
    ok(result.output:find("answered 11111111 with choice 1", 1, true) == 1, result.output)

    -- Answer only the owner question with no quote and expect a usage refusal
    result = cmd_board.run(
        "answer",
        with_unchanged({ "11111111-a", "--choice", "1", "--question", "aaaaaaaa" }),
        backend
    )
    eq(result.code, 2)
end)

test("answer to a question with an addressee needs no quote and no label", function()
    -- Give a card with no needs:human label and an open question to a role
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE) }

    -- Answer it with a choice alone
    local result =
        cmd_board.run("answer", with_unchanged({ "11111111-a", "--choice", "2" }), backend)

    -- Expect the answer sent with no quote
    eq(result.output, "answered 11111111 with choice 2" .. SETTLED)
    eq(answer_call(backend), { "answer", ID_A, { choice = 2 }, nil, nil })
end)

test("answer to an owner question still needs a quote, label or not", function()
    -- Give a card with no label and an open question that has no addressee
    local backend = fake(sample())
    backend.listed = { question_comment(nil) }

    -- Answer it without a quote
    local result =
        cmd_board.run("answer", with_unchanged({ "11111111-a", "--choice", "2" }), backend)

    -- Expect a usage refusal and no answer sent
    eq(result.code, 2)
    ok(result.message:find("--quote", 1, true), result.message)
    eq(#backend.calls, 1)

    -- Answer it with a quote and expect the answer sent
    result = cmd_board.run(
        "answer",
        with_unchanged({ "11111111-a", "--choice", "2", "--via", "typed", "--quote", "go" }),
        backend
    )
    eq(result.output, "answered 11111111 with choice 2" .. SETTLED)
    eq(answer_call(backend), { "answer", ID_A, { choice = 2 }, "go", nil })
end)

test("answer needs a quote when one of several open questions asks the owner", function()
    -- Give a card with an open question to a role and one to the owner
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE), question_comment(nil) }

    -- Answer both with no quote
    local result =
        cmd_board.run("answer", with_unchanged({ "11111111-a", "--choice", "1" }), backend)

    -- Expect a usage refusal and no answer sent
    eq(result.code, 2)
    ok(result.message:find("--quote", 1, true), result.message)
    eq(#backend.calls, 1)
end)

test("answer refuses an empty quote, a bad choice and missing flags", function()
    -- Give a blocked card a plain backend
    local backend = fake(blocked_cards())

    -- Answer with each malformed argument list
    for _, args in ipairs({
        { "11111111-a", "--choice", "1", "--via", "typed", "--quote" },
        { "11111111-a", "--choice", "1", "--via", "typed", "--quote", "  " },
        { "11111111-a", "--choice", "0", "--via", "typed", "--quote", "yes" },
        { "11111111-a", "--choice", "x", "--via", "typed", "--quote", "yes" },
        { "11111111-a", "--via", "typed", "--quote", "yes" },
        { "11111111-a", "--choice", "1", "--other", "x", "--via", "typed", "--quote", "yes" },
        { "11111111-a", "--other", "  ", "--via", "typed", "--quote", "yes" },
        { "11111111-a" },
    }) do
        local result = cmd_board.run("answer", with_unchanged(args), backend)
        eq(result.code, 2, table.concat(args, " "))
    end

    -- Expect no write
    for _, call in ipairs(backend.calls) do
        eq(call[1], "comments")
    end
end)

test("answer --other sends the other text to the backend and no choice", function()
    -- Give a card with an open role question
    local backend = fake(sample())
    backend.listed = { question_comment(ROLE, "bbbbbbbb-1111-4111-8111-111111111111") }

    -- Answer with other text and a quote
    local result = cmd_board.run(
        "answer",
        with_unchanged({
            "11111111-a",
            "--other",
            "see b1f24406",
            "--via",
            "typed",
            "--quote",
            "go",
        }),
        backend
    )

    -- Expect an answer table that holds other and no choice
    eq(result.output, "answered 11111111 with other text" .. SETTLED)
    eq(answer_call(backend), { "answer", ID_A, { other = "see b1f24406" }, "go", nil })
end)

test("answer --other on an owner question needs a quote and sends nothing", function()
    -- Give a blocked card and no comments, which asks the owner
    local backend = fake(blocked_cards())

    -- Answer with other text and no quote
    local result = cmd_board.run(
        "answer",
        with_unchanged({ "11111111-a", "--other", "see b1f24406" }),
        backend
    )

    -- Expect a usage refusal and no answer sent
    eq(result.code, 2)
    ok(result.message:find("--quote", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        eq(call[1], "comments")
    end
end)

test("a needs:human card moves within its own column and not out of it", function()
    -- Label an Icebox card needs:human
    local cards = sample()
    cards[1].labels = { "needs:human" }
    cards[1].column = support.COLUMN_NAME.ICEBOX
    local backend = fake(cards)

    -- Move it within its own column
    local result = cmd_board.run("move", { "11111111-a", support.Column.ICEBOX }, backend)
    eq(result.output, "moved 11111111 to Icebox")
    eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.ICEBOX } })

    -- Refuse a move out of it
    result = cmd_board.run("move", { "11111111-a", support.Column.BACKLOG }, backend)
    eq(result.code, 1)
    ok(result.message:find("needs:human", 1, true), result.message)
    eq(#backend.calls, 1)
end)

local function column_of_three()
    local cards = sample()
    cards[2].column = support.COLUMN_NAME.READY
    cards[3].column = support.COLUMN_NAME.READY
    cards[3].labels = { "needs:human" }
    return cards
end

test("order moves the named cards to positions 0, 1, 2 and prints the column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Order two of them
    local result = cmd_board.run("order", { "cccccccc", "11111111-a" }, backend)

    -- Expect the moves and the column as printed
    eq(result.code, nil)
    eq(backend.calls, {
        { "move", ID_C, support.COLUMN_NAME.READY, 0 },
        { "move", ID_A, support.COLUMN_NAME.READY, 1 },
    })
    eq(
        result.output,
        table.concat({
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "11111111  Ready  unsized  -  Fix lint",
        }, "\n")
    )
end)

test("order repeats the moves once when the first pass leaves an unnamed card on top", function()
    -- Give a board that drops the first two moves
    local backend = fake(column_of_three())
    backend.ignore_moves = 2

    -- Order two cards
    local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

    -- Expect a second pass and the column as printed
    eq(result.code, nil)
    eq(#backend.calls, 4)
    eq(
        result.output,
        table.concat({
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  unsized  -  Fix lint",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
        }, "\n")
    )
end)

test("order fails when an unnamed card stays on top after the repeat", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order two cards
    local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

    -- Expect a refusal that names the card and the column
    eq(result.code, 1)
    ok(result.message:find("11111111", 1, true), result.message)
    ok(result.message:find("Ready", 1, true), result.message)
    eq(#backend.calls, 4)
end)

test("order names every misplaced card when the repeat does not fix them", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order the two cards that sit below the first
    local result = cmd_board.run("order", { "11111111-b", "cccccccc" }, backend)

    -- Expect one refusal that names both cards the order did not move
    eq(result.code, 1)
    local _, named = result.message:gsub("11111111", "")
    eq(named, 2)
    ok(result.message:find("cards ", 1, true), result.message)
    eq(#backend.calls, 4)
end)

test("order checks the top of the named cards' lane and not of the column", function()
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
    eq(result.code, nil)
    eq(#backend.calls, 2)
end)

test("order --last puts one card after every other card of its column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Send the first card to the bottom
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the move to the last place and the column as printed
    eq(result.code, nil)
    eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 2 } })
    eq(
        result.output,
        table.concat({
            "11111111  Ready  unsized  -  Fix lint",
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
        }, "\n")
    )
end)

local function listing(backend, passes)
    local real = backend.cards
    local reads = {}
    function backend:cards(opts)
        reads[#reads + 1] = if opts then opts.column else "all"
        if #reads > passes then
            return nil, "boom"
        end
        return real(self, opts)
    end
    return reads
end

test("order lists only the column of the named cards, before and after its moves", function()
    -- Order a card to the bottom and read which lists were asked for
    local backend = fake(column_of_three())
    local reads = listing(backend, 2)
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect one list of Ready for the count and one for the check, and nothing wider
    eq(result.code, nil)
    eq(reads, { support.COLUMN_NAME.READY, support.COLUMN_NAME.READY })
end)

test("order returns the message of a failed column list", function()
    -- Fail the list that counts the places for --last
    local backend = fake(column_of_three())
    listing(backend, 0)
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the failure and no move
    eq(result.code, 1)
    eq(result.message, "Boom.")
    eq(backend.calls, {})

    -- Fail the list that checks the column after the moves
    backend = fake(column_of_three())
    listing(backend, 0)
    result = cmd_board.run("order", { "11111111-b", "11111111-a" }, backend)

    -- Expect the failure after the moves went out
    eq(result.code, 1)
    eq(result.message, "Boom.")
    ok(#backend.calls > 0, "the moves were sent first")
end)

test("order --last counts the places of the named cards' lane only", function()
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
    eq(result.code, nil)
    eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 1 } })
    local lane_one = {}
    for _, card in ipairs(cards) do
        if card.lane == "lane-one" then
            lane_one[#lane_one + 1] = card.id
        end
    end
    eq(lane_one, { ID_B, ID_A })
end)

test("order --last keeps the order named at the bottom of over 100 cards", function()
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
    eq(result.code, nil)
    eq(#backend.calls, 3)
    eq(backend.calls[1][4], 119)
    eq(backend.calls[3][4], 119)
    local ids = {}
    for _, card in ipairs(cards) do
        ids[#ids + 1] = card.id
    end
    eq({ ids[118], ids[119], ids[120] }, named)
    eq(ids[1], id_of(2))
    eq(ids[117], id_of(120))
end)

test("order --last fails when a card stays among the named cards after the repeat", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 2

    -- Send the first card to the bottom
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect a refusal that names the column
    eq(result.code, 1)
    ok(result.message:find("Ready", 1, true), result.message)
    eq(#backend.calls, 2)
end)

test("order makes no second pass when the first is right", function()
    local backend = fake(column_of_three())
    local result = cmd_board.run("order", { "11111111-a", "11111111-b" }, backend)
    eq(result.code, nil)
    eq(#backend.calls, 2)
end)

test("order refuses cards of two columns, an unknown card and a card named twice", function()
    -- Refuse cards of two columns
    local cards = sample()
    local backend = fake(cards)
    local result = cmd_board.run("order", { "11111111-a", "11111111-b", "cccccccc" }, backend)
    eq(result.code, 1)
    ok(result.message:find("one column", 1, true), result.message)

    -- Refuse an unknown card
    result = cmd_board.run("order", { "11111111-a", "deadbeef" }, backend)
    eq(result.code, 1)

    -- Refuse a card named twice
    cards = column_of_three()
    backend = fake(cards)
    result = cmd_board.run("order", { "11111111-a", "11111111-a" }, backend)
    eq(result.code, 1)
    ok(result.message:find("twice", 1, true), result.message)

    -- Refuse a missing card list and an unknown flag, and expect no write
    eq(cmd_board.run("order", {}, backend).code, 2)
    eq(cmd_board.run("order", { "--bogus" }, backend).code, 2)
    eq(#backend.calls, 0)
end)

test("label refuses to add needs:human in every column and names dev board ask", function()
    -- Refuse the label on a card and point at dev board ask
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "+needs:human" }, backend)
    eq(result.code, 1)
    ok(result.message:find("dev board ask", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Refuse the label on a new card
    local added = cmd_board.run("add", { "Idea", "--label", "needs:human" }, backend)
    eq(added.code, 2)
    eq(#backend.calls, 0)

    -- Refuse the label in the columns that hold needs:human cards
    for _, column in ipairs({ support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.ICEBOX }) do
        local cards = sample()
        cards[1].column = column
        backend = fake(cards)
        result = cmd_board.run("label", { "11111111-a", "needs:human" }, backend)
        eq(result.code, 1, column)
        ok(result.message:find("dev board ask", 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("ask sends one ask call and no label call", function()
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
    eq(result.output, "asked 11111111")
    eq(#backend.calls, 1)
    eq(backend.calls[1][1], "ask")
end)

test("move to Ready allows an epic and a card without children", function()
    -- Give a green card two open children
    local backend = fake({ colored("green") })
    backend.kin = { children = { done = 0, total = 2 } }

    -- Move it to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.output, "moved cccccccc to Ready")

    -- Move it back to Backlog
    result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
    eq(result.output, "moved cccccccc to Backlog")
end)
