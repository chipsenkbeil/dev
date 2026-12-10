--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local LEAD = board_support.LEAD
local WORK_SECRET = board_sandbox_support.WORK_SECRET
local LEAD_SECRET = board_sandbox_support.LEAD_SECRET
local two_tokens = board_sandbox_support.two_tokens
local LEAD_USER = board_support.LEAD_USER
local READY_COLUMN = board_support.READY_COLUMN
local ICEBOX_COLUMN = board_support.ICEBOX_COLUMN
local PROGRESS_NAME = board_support.PROGRESS_NAME
local with_taste = board_support.with_taste
local export_with_first_card = board_sandbox_support.export_with_first_card
local EXPORT = board_sandbox_support.EXPORT
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local WORKING_EXPORT = board_sandbox_support.WORKING_EXPORT
local requests = board_sandbox_support.requests
local link_a = board_sandbox_support.link_a
local curl_with = board_sandbox_support.curl_with
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local far_sandbox = board_sandbox_support.far_sandbox
local QUESTION_COMMENT = board_sandbox_support.QUESTION_COMMENT

local function owner_card_sandbox()
    local export = EXPORT:gsub(
        '"labels":%["docs"%],"description":"Why it matters',
        '"labels":["docs","needs:human"],"description":"Why it matters',
        1
    )
    return sandbox({ export = export })
end

test("ask prints the refusal as worded", function()
    -- Make Pomb refuse the question
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/ask_refusal", '{"message":"question.why is required"}'))

    -- Ask a question with no why
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        })
    )

    -- Check the refusal is printed as worded
    eq(code, 1)
    ok(out:find("question.why is required", 1, true), out)
end)

test("ask names a choice whose column the board lacks and posts nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Ask a question whose choice names a missing column
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--choice",
            "Nowhere=Lost",
        })
    )

    -- Check the refusal names the choice and nothing was posted
    eq(code, 1)
    ok(out:find("Choice 1 names Nowhere, which is no column.", 1, true), out)
    ok(not requests(root):find("POST /", 1, true), requests(root))
end)

test("answer records the choice through Pomb", function()
    -- Seed an open question followed by a plain comment
    local root, home = owner_card_sandbox()
    local plain = '{"id":"pppppppp-2222-4222-8222-222222222222","author":"x","actor_kind":"user",'
        .. '"token_name":null,"created_at":"2026-10-27T10:00:00Z","body":"later","question":null}'
    local listed = QUESTION_COMMENT:format("null")
    assert(fs.write(root .. "/comments.json", listed:sub(1, -2) .. "," .. plain .. "]"))

    -- Answer the question with choice 2
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
    )
    eq(out, "answered 11111111 with choice 2\n")
    eq(code, 0)

    -- Check the answer was posted to the question's comment
    local calls = requests(root)
    ok(
        calls:find(
            "/api/tasks/" .. ID_A .. "/comments/qqqqqqqq-1111-4111-8111-111111111111/answer",
            1,
            true
        ),
        calls
    )
    ok(calls:find('"choice":2', 1, true), calls)
    ok(calls:find('"quote":"go with two"', 1, true), calls)
end)

test("answer --other posts the other text and the quote with no choice", function()
    -- Seed an open owner question
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))

    -- Answer it with other text and a quote
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--other", "see b1f24406", "--quote", "go with it" }
    )
    eq(out, "answered 11111111 with other text\n")
    eq(code, 0)

    -- Check the posted body has other and quote and no choice
    local calls = requests(root)
    ok(calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true), calls)
    ok(calls:find('"other":"see b1f24406"', 1, true), calls)
    ok(calls:find('"quote":"go with it"', 1, true), calls)
    ok(not calls:find('"choice"', 1, true), calls)
end)

test("answer with both --choice and --other, or neither, calls Pomb not at all", function()
    -- Seed an open owner question
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))

    -- Answer with both flags and then with neither
    local _, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "1", "--other", "x", "--quote", "y" }
    )
    eq(code, 2)
    _, code = dev(root, home, { "board", "answer", "11111111-a", "--quote", "y" })
    eq(code, 2)

    -- Check nothing was posted
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

local ROLE = "reviewer"
local NOT_ADDRESSEE = "this question asks " .. ROLE .. ", and only " .. ROLE .. " answers it"
local ADDRESSED_COMMENT =
    QUESTION_COMMENT:gsub('"why":"w",', '"why":"w","addressee":"' .. ROLE .. '",')

test("answer to a role question sends no quote and needs no label", function()
    -- Seed an open question to a role on a card without needs:human
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", ADDRESSED_COMMENT:format("null")))

    -- Answer it with a choice alone
    local out, code = dev(root, home, { "board", "answer", "11111111-a", "--choice", "2" })

    -- Check the answer was posted with no quote
    eq(out, "answered 11111111 with choice 2\n")
    eq(code, 0)
    local calls = requests(root)
    ok(calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true), calls)
    ok(calls:find('"choice":2', 1, true), calls)
    ok(not calls:find('"quote"', 1, true), calls)
end)

local function answer_as(agent)
    local root, home = sandbox({ user = LEAD_USER })
    assert(fs.write(root .. "/comments.json", ADDRESSED_COMMENT:format("null")))
    two_tokens(root)
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2" },
        { agent = agent }
    )
    return root, out, code
end

test("answer sends the lead token on the wire for a lead name", function()
    -- Answer a question to lead as a lead name
    local root, out, code = answer_as(LEAD)

    -- Expect the lead secret on the wire and the worker secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. LEAD_SECRET, 1, true), sent)
    eq(sent:find(WORK_SECRET, 1, true), nil)
end)

test("answer sends the worker token on the wire for an implementer name", function()
    -- Answer the same question as an implementer name
    local root, out, code = answer_as("dotfiles/implementer/82f0e002")

    -- Expect the worker secret on the wire and the lead secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. WORK_SECRET, 1, true), sent)
    eq(sent:find(LEAD_SECRET, 1, true), nil)
end)

test("answer as a lead with no lead_token says how to set it and sends nothing", function()
    -- Answer as a lead name on a board with the worker token only
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", ADDRESSED_COMMENT:format("null")))
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2" },
        { agent = LEAD }
    )

    -- Expect exit 1 naming the setting and no request
    eq(code, 1, out)
    ok(out:find("Set `lead_token` in `[board.pomb]`", 1, true), out)
    eq(requests(root), "")
end)

local function note_as(agent, kind, tokens)
    local root, home = sandbox({ export = WORKING_EXPORT, user = tokens and LEAD_USER or nil })
    if tokens then
        two_tokens(root)
    end
    local out, code = dev(
        root,
        home,
        { "board", "note", "11111111-a", "--kind", kind, "because" },
        { agent = agent }
    )
    return root, out, code
end

test("a lead's decision note sends the lead token on the wire", function()
    -- Post a decision note as a lead name
    local root, out, code = note_as(LEAD, board.NoteKind.DECISION, true)

    -- Expect the lead secret on the wire and the worker secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find('"kind":"' .. board.NoteKind.DECISION .. '"', 1, true), sent)
    ok(sent:find("Bearer " .. LEAD_SECRET, 1, true), sent)
    eq(sent:find(WORK_SECRET, 1, true), nil)
end)

test("a lead's status note sends the worker token on the wire", function()
    -- Post a status note as a lead name
    local root, out, code = note_as(LEAD, board.NoteKind.STATUS, true)

    -- Expect the worker secret on the wire and the lead secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. WORK_SECRET, 1, true), sent)
    eq(sent:find(LEAD_SECRET, 1, true), nil)
end)

test("an implementer's decision note sends the worker token on the wire", function()
    -- Post a decision note as an implementer name
    local root, out, code = note_as("dotfiles/implementer/82f0e002", board.NoteKind.DECISION, true)

    -- Expect the worker secret on the wire and the lead secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. WORK_SECRET, 1, true), sent)
    eq(sent:find(LEAD_SECRET, 1, true), nil)
end)

test("a lead's decision note with no lead_token says how to set it and sends nothing", function()
    -- Post a decision note as a lead name on a board with the worker token only
    local root, out, code = note_as(LEAD, board.NoteKind.DECISION, false)

    -- Expect exit 1 naming the setting and no request
    eq(code, 1, out)
    ok(out:find("Set `lead_token` in `[board.pomb]`", 1, true), out)
    eq(requests(root), "")
end)

test("answer to an owner question on a card without needs:human needs a quote", function()
    -- Seed an open owner question on a card without needs:human, as after a relayed answer
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))

    -- Answer it with no quote
    local _, code = dev(root, home, { "board", "answer", "11111111-a", "--choice", "1" })

    -- Check the refusal sent nothing
    eq(code, 2)
    ok(not requests(root):find("/answer", 1, true), requests(root))

    -- Answer it with a quote
    local out
    out, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "yes" })

    -- Check the answer was posted with the quote
    eq(out, "answered 11111111 with choice 1\n")
    eq(code, 0)
    ok(requests(root):find('"quote":"yes"', 1, true), requests(root))
end)

test("answer prints Pomb's 403 for a caller who is not the addressee as it comes", function()
    -- Seed a question to a role and make Pomb refuse the answer
    local root, home = sandbox()
    assert(fs.write(root .. "/comments.json", ADDRESSED_COMMENT:format("null")))
    assert(
        fs.write(
            root .. "/answer_refusal",
            '{"code":"forbidden","message":"' .. NOT_ADDRESSEE .. '"}'
        )
    )

    -- Answer it as a caller that is not the addressee
    local out, code = dev(root, home, { "board", "answer", "11111111-a", "--choice", "2" })

    -- Check the message comes back verbatim with exit 1
    eq(code, 1)
    ok(out:find(NOT_ADDRESSEE, 1, true), out)
end)

local SHIP_OR_PARK = '[{"label":"Ship it","column_id":"'
    .. READY_COLUMN
    .. '"},{"label":"Park it","column_id":"'
    .. ICEBOX_COLUMN
    .. '"}]'

local function open_question(id, text, choices)
    return '{"id":"'
        .. id
        .. '","author":"api-token","actor_kind":"api_token","token_name":"worker",'
        .. '"created_at":"2026-10-27T09:30:12Z","body":"'
        .. text
        .. '","kind":"question","question":{"text":"'
        .. text
        .. '","choices":'
        .. choices
        .. ',"recommended":1,"why":"w","answer":null}}'
end

test("answer settles every open question on Pomb", function()
    -- Seed two open questions
    local root, home = owner_card_sandbox()
    local second =
        open_question("rrrrrrrr-1111-4111-8111-111111111111", "Which order?", SHIP_OR_PARK)
    local first = QUESTION_COMMENT:format("null"):sub(2, -2)
    assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. second .. "]"))

    -- Answer with choice 2
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
    )
    eq(code, 0, out)
    eq(out, "answered 11111111 with choice 2\n")

    -- Check both questions were answered in order
    local calls = requests(root)
    local first_answer = calls:find(
        "/api/tasks/" .. ID_A .. "/comments/qqqqqqqq-1111-4111-8111-111111111111/answer",
        1,
        true
    )
    local second_answer = calls:find(
        "/api/tasks/" .. ID_A .. "/comments/rrrrrrrr-1111-4111-8111-111111111111/answer",
        1,
        true
    )
    ok(first_answer and second_answer and first_answer < second_answer, calls)
    ok(calls:find('"quote":"go with two"', 1, true), calls)
end)

test("answer refuses open questions with different menus on Pomb", function()
    -- Seed two open questions whose menus differ
    local root, home = owner_card_sandbox()
    local other = open_question(
        "rrrrrrrr-1111-4111-8111-111111111111",
        "Which order?",
        '[{"label":"Ship it","column_id":"'
            .. READY_COLUMN
            .. '"},{"label":"Park it","column_id":"'
            .. READY_COLUMN
            .. '"}]'
    )
    local first = QUESTION_COMMENT:format("null"):sub(2, -2)
    assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. other .. "]"))

    -- Answer with choice 2
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
    )

    -- Check the answer was refused and sent nothing
    eq(code, 1, out)
    ok(out:find('qqqqqqqq "Which way?", rrrrrrrr "Which order?"', 1, true), out)
    ok(out:find("--question ID", 1, true), out)
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

local function two_menus()
    local root, home = owner_card_sandbox()
    local other = open_question(
        "rrrrrrrr-1111-4111-8111-111111111111",
        "Which order?",
        '[{"label":"Ship it","column_id":"'
            .. READY_COLUMN
            .. '"},{"label":"Park it","column_id":"'
            .. READY_COLUMN
            .. '"}]'
    )
    local first = QUESTION_COMMENT:format("null"):sub(2, -2)
    assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. other .. "]"))
    return root, home
end

test("answer --question answers only that question on Pomb", function()
    local root, home = two_menus()
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--quote",
        "go with two",
        "--question",
        "RRRRRRRR",
    })
    eq(code, 0, out)
    local calls = requests(root)
    ok(calls:find("/comments/rrrrrrrr-1111-4111-8111-111111111111/answer", 1, true), calls)
    ok(not calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true), calls)
end)

test("answer --question refuses a prefix that matches none or several", function()
    -- Open two menus, then try prefixes that match none or several
    local root, home = two_menus()
    local function attempt(prefix)
        return dev(root, home, {
            "board",
            "answer",
            "11111111-a",
            "--choice",
            "2",
            "--quote",
            "go with two",
            "--question",
            prefix,
        })
    end

    -- Check an unknown prefix lists the open ids
    local out, code = attempt("zzzzzzzz")
    eq(code, 1, out)
    ok(out:find('qqqqqqqq "Which way?", rrrrrrrr "Which order?"', 1, true), out)

    -- Check two ids sharing the prefix are refused as ambiguous
    local twin = open_question("qqqqqqqq-2222-4222-8222-222222222222", "Which twin?", SHIP_OR_PARK)
    local first = QUESTION_COMMENT:format("null"):sub(2, -2)
    assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. twin .. "]"))
    out, code = attempt("qqqqqqqq")
    eq(code, 1, out)
    ok(out:find("More than one open question matches qqqqqqqq", 1, true), out)

    -- Check a prefix shorter than a card prefix is a usage error
    out, code = attempt("qqq")
    eq(code, 2, out)
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

test("show on Pomb names each open choice's column and marks the recommended", function()
    -- Seed an open question
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))

    -- Show the card and check each choice's column and the recommended mark
    local out, code = dev(root, home, { "board", "show", "11111111-a" })
    eq(code, 0)
    ok(out:find("1. Ship it (" .. support.COLUMN_NAME.READY .. ") [recommended]", 1, true), out)
    ok(out:find("2. Park it (" .. support.COLUMN_NAME.ICEBOX .. ")", 1, true), out)

    -- Answer the question and check its choices are no longer shown
    assert(
        fs.write(
            root .. "/comments.json",
            QUESTION_COMMENT:format('{"choice":1,"answered_by":"o","answered_at":"x"}')
        )
    )
    out = dev(root, home, { "board", "show", "11111111-a" })
    ok(not out:find("[recommended]", 1, true), out)
    ok(not out:find("2. Park it", 1, true), out)
end)

test("notes on Pomb prints the answered choice and the owner's quote", function()
    -- Seed a question the owner answered with choice 1 and a quote
    local root, home = owner_card_sandbox()
    assert(
        fs.write(
            root .. "/comments.json",
            QUESTION_COMMENT:format(
                '{"choice":1,"quote":"ship it now","answered_by":"o","answered_at":"x"}'
            )
        )
    )

    -- Expect notes to name the choice with its column and print the quote
    local out, code = dev(root, home, { "board", "notes", "11111111-a" })
    eq(code, 0, out)
    ok(out:find("answered: 1. Ship it (" .. support.COLUMN_NAME.READY .. ")", 1, true), out)
    ok(out:find("quote: ship it now", 1, true), out)

    -- Expect an open question to print no answer lines
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
    out = dev(root, home, { "board", "notes", "11111111-a" })
    ok(not out:find("answered:", 1, true), out)
    ok(not out:find("quote:", 1, true), out)
end)

test("answer refuses a card whose question is answered already before calling Pomb", function()
    -- Seed a question that is answered already
    local root, home = owner_card_sandbox()
    assert(
        fs.write(
            root .. "/comments.json",
            QUESTION_COMMENT:format('{"choice":1,"answered_by":"o","answered_at":"x"}')
        )
    )

    -- Answer the card
    local out, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "yes" })

    -- Check the answer was refused before calling Pomb
    eq(code, 1)
    ok(out:find("no open question", 1, true), out)
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

test("answer on a needs:human card with no question drops the label and posts the quote", function()
    -- Seed a needs:human card with no question comment
    local root, home = owner_card_sandbox()

    -- Answer it with a quote
    local out, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "go ahead" })

    -- Check the output names the column the card stays in and the move command
    eq(code, 0, out)
    eq(
        out,
        "answered 11111111 with choice 1. The card stays in "
            .. support.COLUMN_NAME.READY
            .. ". Move it with: dev board move 11111111 COLUMN\n"
    )

    -- Check the label was removed first and the other labels kept, then the quote posted
    local calls = requests(root)
    local patched = calls:find("PATCH /api/tasks/" .. ID_A, 1, true)
    local posted = calls:find("POST /api/tasks/" .. ID_A .. "/comments", 1, true)
    ok(patched and posted and patched < posted, calls)
    ok(calls:find('"labels":["docs"]', patched, true), calls)
    ok(not calls:find(board.NEEDS_HUMAN, patched, true), calls)
    local note = "Owner's answer, typed in this session: choice 1, quote: go ahead"
    ok(calls:find(note, 1, true), calls)
    ok(calls:find('"kind":"' .. board.NoteKind.DECISION .. '"', 1, true), calls)
    ok(not calls:find("/answer", 1, true), calls)
    ok(not calls:find("/move", 1, true), calls)
end)

test("answer --other on a needs:human card with no question posts the other text", function()
    -- Seed a needs:human card with no question comment
    local root, home = owner_card_sandbox()

    -- Answer it with other text and a quote
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--other", "see b1f24406", "--quote", "go ahead" }
    )

    -- Check the note holds the other text and the quote
    eq(code, 0, out)
    local note = "typed in this session: other: see b1f24406, quote: go ahead"
    ok(requests(root):find(note, 1, true), requests(root))
end)

test("answer names the lost label and the note command when Pomb refuses the note", function()
    -- Make Pomb refuse the note after the label goes
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/ask_refusal", '{"message":"refused"}'))

    -- Answer it with a quote
    local out, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "go ahead" })

    -- Check the exit and that the output names the lost label and the note command
    eq(code, 1, out)
    ok(out:find("refused", 1, true), out)
    ok(out:find("The label is gone. Post the answer with: dev board note 11111111", 1, true), out)
end)

test("answer refuses a card with no question and no needs:human before writing", function()
    -- Seed a planned card that holds no question and no needs:human label
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Answer it with a quote
    local out, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "go ahead" })

    -- Check the refusal and that Pomb saw no write
    eq(code, 1, out)
    ok(out:find("no open question", 1, true), out)
    ok(not requests(root):find("POST /", 1, true), requests(root))
    ok(not requests(root):find("PATCH /", 1, true), requests(root))
end)

test("answer refuses an empty quote before calling Pomb", function()
    -- Seed an open question
    local root, home = owner_card_sandbox()

    -- Answer with a blank quote
    local _, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", " " })

    -- Check the answer was refused before calling Pomb
    eq(code, 2)
    ok(not requests(root):find("POST /", 1, true), requests(root))
end)

test("order sends each position to Pomb and refuses two columns first", function()
    -- Seed two cards in one column
    local root, home = sandbox({ export = export_with_first_card({ position = 3 }) })

    -- Order the second card ahead of the first
    local out, code = dev(root, home, { "board", "order", "11111111-b", "11111111-a" })
    eq(code, 0, out)

    -- Check each position was sent in order
    local calls = requests(root)
    local first = calls:find("/api/tasks/" .. ID_B .. "/move", 1, true)
    local second = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    ok(first and second and first < second, calls)
    ok(calls:find('"position":0', 1, true), calls)
    ok(calls:find('"position":1', 1, true), calls)

    -- Refuse to order cards from two columns
    root, home = sandbox()
    out, code = dev(root, home, { "board", "order", "11111111-a", "cccccccc" })
    eq(code, 1, out)
    ok(out:find("one column", 1, true), out)
    ok(not requests(root):find("/move", 1, true), requests(root))
end)

test("links reads the task's links and names the board of a link to another board", function()
    -- Seed a card with a link on each board
    local links = '[{"id":"l1","kind":"blocked_by","target_id":"'
        .. ID_C
        .. '","board_id":"board-1"},'
        .. '{"id":"l2","kind":"blocks","target_id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","board_id":"board-2"},'
        .. '{"id":"l3","kind":"related","target_id":"'
        .. ID_B
        .. '","board_id":null}]'
    local root, home = far_sandbox("far-done", links)

    -- Read the links and check each names its kind and board
    local out, code = dev(root, home, { "board", "links", "11111111-a" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "blocked_by  cccccccc  -   Backlog",
            "blocks      dddddddd  ci  Done",
            "related     11111111  -   Ready",
            "",
        }, "\n")
    )
    ok(requests(root):find("/api/tasks/" .. ID_A .. "/links", 1, true), requests(root))

    -- Read the links of a card that has none
    root, home = sandbox()
    out, code = dev(root, home, { "board", "links", "11111111-a" })
    eq(code, 0, out)
    eq(out, "No links.\n")
end)

test("unlink deletes the link the token holds and reports a refused delete plainly", function()
    -- Seed a card with one link
    local links = '[{"id":"l1","kind":"blocked_by","target_id":"'
        .. ID_C
        .. '","board_id":"board-1"}]'
    local root, home = sandbox({ links = links })

    -- Unlink the link and check the delete was sent
    local out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
    eq(code, 0, out)
    eq(out, "unlinked 11111111 blocked_by cccccccc\n")
    local calls = requests(root)
    ok(calls:find("DELETE /", 1, true), calls)
    ok(calls:find("/api/tasks/" .. ID_A .. "/links/l1", 1, true), calls)
    local _, deletes_before = requests(root):gsub("DELETE /", "")

    -- Unlink a link the card does not hold and check no delete was sent
    out, code = dev(root, home, { "board", "unlink", "11111111-a", "related", "cccccccc" })
    eq(code, 1, out)
    ok(
        out:find("The card holds no related link to cccccccc. Its links are listed below.", 1, true),
        out
    )
    local _, deletes_after = requests(root):gsub("DELETE /", "")
    eq(deletes_after, deletes_before)

    -- Make Pomb refuse the delete of a link another token made
    root, home = sandbox({ links = links })
    curl_with(
        root,
        table.concat({
            [[*/links/l1) body='{"code":"permission_denied","permission":"links.delete","message":"m","board_id":null}'; status=403 ;;]],
            "*/owner/release) body= ;;",
        }, "\n")
    )
    out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
    eq(code, 1, out)
    eq(
        out,
        "Pomb kept the link: this token can delete only the links it created, and this one"
            .. " was made by another token or before Pomb 0.5.40.\n"
    )
    ok(requests(root):find("/api/tasks/" .. ID_A .. "/links/l1", 1, true), requests(root))

    -- Make Pomb refuse the delete for another permission
    root, home = sandbox({ links = links })
    curl_with(
        root,
        table.concat({
            [[*/links/l1) body='{"code":"permission_denied","permission":"tasks.edit","message":"no write","board_id":"board-9"}'; status=403 ;;]],
            "*/owner/release) body= ;;",
        }, "\n")
    )
    out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
    eq(code, 1, out)
    ok(not out:find("kept the link", 1, true), out)
end)

test("unlink of a blocks view deletes the blocked_by link on the holder's task", function()
    -- Seed a blocks link whose holder carries the blocked_by link
    local links = '[{"id":"l1","kind":"blocks","target_id":"' .. ID_C .. '","board_id":"board-1"}]'
    local holder = '[{"id":"l9","kind":"blocked_by","target_id":"'
        .. ID_A
        .. '","board_id":"board-1"}]'
    local root, home = sandbox({ links = links, holder_links = holder })

    -- Unlink the blocks view
    local out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocks", "cccccccc" })
    eq(code, 0, out)
    eq(out, "unlinked 11111111 blocks cccccccc\n")

    -- Check the holder's link was the one deleted
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_C .. "/links/l9", 1, true), calls)
    ok(not calls:find("/api/tasks/" .. ID_A .. "/links/l1", 1, true), calls)
end)

test("notes, note --edit and note --delete reach pomb's comment routes", function()
    -- Set up a board whose card holds two comments
    local root, home = sandbox()

    -- List the card's notes
    local out, code = dev(root, home, { "board", "notes", "11111111-a" })
    eq(code, 0)
    eq(
        out,
        table.concat({
            "aaaaaaaa  worker  -  -  2026-10-27 09:30  first",
            "dddddddd  human   -  x  2026-10-27 10:00  mine? no",
            "",
        }, "\n")
    )

    -- Show the card with its notes
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    eq(code, 0)
    eq(
        out,
        table.concat({
            "11111111  " .. support.COLUMN_NAME.READY .. "  1 Pomodoro  docs  First",
            link_a(root),
            "",
            "Why it matters.",
            "",
            "checks:",
            "- dev test",
            "- dev lint",
            "",
            "aaaaaaaa  worker  -  -  2026-10-27 09:30  first",
            (" "):rep(42) .. "line",
            "dddddddd  human   -  x  2026-10-27 10:00  mine? no",
            "",
        }, "\n")
    )

    -- Edit a note and check the patch
    out, code = dev(root, home, { "board", "note", "11111111-a", "--edit", "aaaaaaaa", "better" })
    eq(code, 0)
    eq(out, "edited 11111111 aaaaaaaa\n")
    local calls = requests(root)
    ok(calls:find("PATCH /", 1, true), calls)
    ok(
        calls:find(
            "/api/tasks/" .. ID_A .. "/comments/aaaaaaaa-1111-4111-8111-111111111111",
            1,
            true
        ),
        calls
    )
    ok(calls:find('body={"body":"better"}', 1, true), calls)

    -- Delete a note and check the delete
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "aaaaaaaa" })
    eq(code, 0)
    eq(out, "deleted 11111111 aaaaaaaa\n")
    ok(requests(root):find("DELETE /", 1, true), requests(root))
end)

local HISTORY = '{"id":"e1","kind":"created","time":"2026-11-17T08:00:00Z",'
    .. '"user":"admin","old_value":"(none)","new_value":"(none)"},'
    .. '{"id":"e2","kind":"moved","time":"2026-11-18T09:30:12Z",'
    .. '"user":"api-token (dotfiles/implementer/x)",'
    .. ('"old_value":"%s","new_value":"%s"},'):format(support.COLUMN_NAME.READY, PROGRESS_NAME)
    .. '{"id":"e3","kind":"moved","time":"2026-11-18T10:00:00Z","user":"admin",'
    .. ('"old_value":"%s","new_value":"%s"}'):format(PROGRESS_NAME, support.COLUMN_NAME.REVIEW)

local function history_sandbox(rows, more)
    -- Set up an empty board
    local root, home = sandbox()

    -- Build the first page, pointing at a second page when there is one
    local cursor = more and '"c2"' or "null"
    local page = '{"items":[' .. rows .. '],"next_cursor":' .. cursor .. "}"

    -- Write both pages for the fake to serve
    assert(fs.write(root .. "/history.json", page))
    assert(
        fs.write(
            root .. "/history_next.json",
            '{"items":[' .. (more or "") .. '],"next_cursor":null}'
        )
    )

    -- Hand back the sandbox
    return root, home
end

test("history prints each entry newest first with its actor and token name", function()
    -- Seed a card with a created event and two moves
    local root, home = history_sandbox(HISTORY)

    -- Print the history and check each entry, newest first
    local out, code = dev(root, home, { "board", "history", "11111111-a" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            ("2026-11-18 10:00  moved    %s -> %s  admin      -"):format(
                PROGRESS_NAME,
                support.COLUMN_NAME.REVIEW
            ),
            ("2026-11-18 09:30  moved    %s -> %s   api-token  dotfiles/implementer/x"):format(
                support.COLUMN_NAME.READY,
                PROGRESS_NAME
            ),
            "2026-11-17 08:00  created  -                      admin      -",
            "",
        }, "\n")
    )

    -- Refuse a call with no card id
    out, code = dev(root, home, { "board", "history" })
    eq(code, 2, out)

    -- Refuse a call with an unknown card id
    out, code = dev(root, home, { "board", "history", "deadbeef" })
    eq(code, 1, out)
end)

test("history shows a dash for a browser move and none for a card without events", function()
    -- Seed a card with a browser move
    local root, home = history_sandbox(HISTORY)

    -- Check the browser move shows a dash for its token
    local out = dev(root, home, { "board", "history", "11111111-a" })
    local browser = out:match(("[^\n]+%s[^\n]*"):format(support.COLUMN_NAME.REVIEW))
    ok(browser:find("admin      %-$"), browser)

    -- Read the history of a card without events
    root, home = history_sandbox("")
    out = dev(root, home, { "board", "history", "11111111-a" })
    eq(out, "no history\n")
end)

test("history follows the card route across next_cursor pages", function()
    -- Seed a second page of history
    local second = '{"id":"e4","kind":"comment_added","time":"2026-11-18T10:05:00Z",'
        .. '"user":"admin","old_value":"(none)","new_value":"(none)"},'
        .. '{"id":"e5","kind":"moved","time":"2026-11-18T11:00:00Z","user":"admin",'
        .. ('"old_value":"%s","new_value":"%s"}'):format(
            support.COLUMN_NAME.REVIEW,
            support.COLUMN_NAME.DONE
        )
    local root, home = history_sandbox(HISTORY, second)

    -- Read the history across both pages
    local out, code = dev(root, home, { "board", "history", "11111111-a" })
    eq(code, 0, out)

    -- Check the moves of both pages are listed and the comment is not
    eq(select(2, out:gsub("\n", "")), 4, out)
    ok(out:find("2026-11-18 11:00  moved    " .. support.COLUMN_NAME.REVIEW, 1, true) == 1, out)
    ok(not out:find("comment_added", 1, true), out)

    -- Check each page was requested
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_A .. "/history", 1, true), calls)
    ok(calls:find("/api/tasks/" .. ID_A .. "/history?cursor=c2", 1, true), calls)
end)

local function moved_event(at, to)
    return ('{"id":"m","kind":"moved","detail":"Moved","actor":"admin","created_at":"%s","to":"%s"}'):format(
        at,
        to
    )
end

test("flow prints the landed count and the median and p90 minutes", function()
    -- Build a card helper that carries a move history
    local done = support.column_id(support.Column.DONE)
    local function card(id, column, events, labels)
        return support.pomb_export_task({
            id = id,
            name = "Card",
            column_id = column,
            labels = labels,
            history = "[" .. table.concat(events, ",") .. "]",
        })
    end

    -- Seed landed, open, discarded and skipped-verify cards
    local verify, landed = support.COLUMN_NAME.VERIFY, support.COLUMN_NAME.DONE
    local export = '{"tasks":['
        .. table.concat({
            card(ID_A, done, {
                moved_event("2026-11-18T08:00:00Z", verify),
                moved_event("2026-11-18T10:00:00Z", verify),
                moved_event("2026-11-18T10:30:00Z", landed),
            }),
            card(ID_B, done, {
                moved_event("2026-11-18T09:00:00Z", verify),
                moved_event("2026-11-18T11:00:00Z", landed),
            }),
            card(ID_C, READY_COLUMN, { moved_event("2026-11-18T09:00:00Z", verify) }),
            card("dddddddd-4444-4444-8444-444444444444", done, {
                moved_event("2026-11-18T09:00:00Z", verify),
                moved_event("2026-11-18T23:00:00Z", landed),
            }, { "discarded" }),
            card("eeeeeeee-5555-4555-8555-555555555555", done, {
                moved_event("2026-11-18T09:00:00Z", support.COLUMN_NAME.READY),
                moved_event("2026-11-18T09:05:00Z", landed),
            }),
        }, ",")
        .. "]}"
    local root, home = sandbox({ export = export })

    -- Read the flow and check the landed count and the minutes
    local out, code = dev(root, home, { "board", "flow" })
    eq(code, 0, out)
    eq(out, table.concat({ "landed 2", "median 30 min", "p90 120 min", "" }, "\n"))

    -- Refuse a stray argument
    out, code = dev(root, home, { "board", "flow", "extra" })
    eq(code, 2, out)
end)

local function ask_args(to)
    local args = with_taste({
        "board",
        "ask",
        "11111111-a",
        "--question",
        "Which way?",
        "--choice",
        "Ready=Ship it",
        "--recommend",
        "1",
        "--why",
        "w",
    })
    if to then
        args[#args + 1] = "--to"
        args[#args + 1] = to
    end
    return args
end

test("ask --to puts the trimmed addressee in the question body", function()
    -- Ask a role on a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, ask_args("  reviewer "))

    -- Check the body names the role and the verb says no label was added
    eq(code, 0, out)
    ok(out:find("No " .. board.NEEDS_HUMAN .. " label was added", 1, true), out)
    ok(requests(root):find('"addressee":"reviewer"', 1, true), requests(root))
end)

test("ask without --to and with a blank --to sends no addressee", function()
    for _, to in ipairs({ false, "  " }) do
        -- Ask the owner
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, ask_args(to))

        -- Check today's output and a body with no addressee
        eq(code, 0, out)
        eq(out, "asked 11111111\n", tostring(to))
        ok(requests(root):find("POST /", 1, true), requests(root))
        ok(not requests(root):find("addressee", 1, true), requests(root))
    end
end)

test("ask --to prints Pomb's refusal of the addressee as worded", function()
    -- Make Pomb refuse the name
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local refusal = "question.addressee is too long (max 100 bytes)"
    assert(fs.write(root .. "/ask_refusal", '{"message":"' .. refusal .. '"}'))

    -- Ask a name
    local out, code = dev(root, home, ask_args("somebody"))

    -- Check the refusal reaches the user as worded
    eq(code, 1)
    ok(out:find(refusal, 1, true), out)
end)
