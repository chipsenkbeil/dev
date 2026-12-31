--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local json = require("@dev/json")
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
local override = board_sandbox_support.override

local function owner_card_sandbox()
    local export = EXPORT:gsub(
        '"labels":%["docs"%],"description":"Why it matters',
        '"labels":["docs","needs:human"],"description":"Why it matters',
        1
    )
    return sandbox({ export = export })
end

local STORED_AT = "2026-10-27T10:00:00Z"
local RECORDER = "dev/implementer/09e70b68"

---Write the comments an answer reads, the history that lets it through and the stored answer.
---@param root the sandbox directory
---@param asked the comment list before the answer, which may hold several questions
---@param stored the comment list Pomb shows once the answer was posted
---@param reply a route that replaces the answer route's reply
local function seed_answer(root, asked, stored, reply)
    assert(fs.write(root .. "/comments.json", asked))
    assert(fs.write(root .. "/history.json", support.UNCHANGED_HISTORY))
    override(root, support.answer_plan(stored, reply))
end

---Build a question's stored answer as Pomb returns it.
---@param fields the choice or other text and the quote, as JSON members
local function stored_answer(fields)
    return `\{{fields},"answered_by":"chip","answered_at":"{STORED_AT}"}`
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
    local stored = QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"'))
        :sub(1, -2)
    seed_answer(root, listed:sub(1, -2) .. "," .. plain .. "]", stored .. "," .. plain .. "]")

    -- Answer the question with choice 2
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--via",
        "typed",
        "--quote",
        "go with two",
        "--unchanged",
        "the description stands",
    })
    eq(code, 0, out)
    eq(
        out,
        "answered 11111111 with choice 2\n"
            .. `stored qqqqqqqq: answered_by chip, answered_at {STORED_AT}\n`
            .. "reason posted as a decision note\n"
    )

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
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"other":"see b1f24406","quote":"go with it"'))
    )

    -- Answer it with other text and a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--other",
        "see b1f24406",
        "--via",
        "typed",
        "--quote",
        "go with it",
        "--unchanged",
        "the description stands",
    })
    eq(code, 0, out)
    ok(out:find("answered 11111111 with other text\n", 1, true) == 1, out)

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
    local _, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--other",
        "x",
        "--via",
        "typed",
        "--quote",
        "y",
        "--unchanged",
        "stands",
    })
    eq(code, 2)
    _, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--via",
        "typed",
        "--quote",
        "y",
        "--unchanged",
        "stands",
    })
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
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )

    -- Answer it with a choice alone
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--unchanged", "stands" }
    )

    -- Check the answer was posted with no quote
    eq(code, 0, out)
    ok(out:find("answered 11111111 with choice 2\n", 1, true) == 1, out)
    local calls = requests(root)
    ok(calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true), calls)
    ok(calls:find('"choice":2', 1, true), calls)
    ok(not calls:find('"quote"', 1, true), calls)
end)

local function answer_as(agent)
    local root, home = sandbox({ user = LEAD_USER })
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )
    two_tokens(root)
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--unchanged", "stands" },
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
        { "board", "answer", "11111111-a", "--choice", "2", "--unchanged", "stands" },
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
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":1,"quote":"yes"'))
    )

    -- Answer it with no quote
    local _, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "1", "--unchanged", "stands" }
    )

    -- Check the refusal sent nothing
    eq(code, 2)
    ok(not requests(root):find("/answer", 1, true), requests(root))

    -- Answer it with a quote
    local out
    out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "yes",
        "--unchanged",
        "stands",
    })

    -- Check the answer was posted with the quote
    eq(code, 0, out)
    ok(out:find("answered 11111111 with choice 1\n", 1, true) == 1, out)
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
    assert(fs.write(root .. "/history.json", support.UNCHANGED_HISTORY))
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--unchanged", "stands" }
    )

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
    local stored = '"choice":2,"quote":"go with two"'
    local both = QUESTION_COMMENT:format(stored_answer(stored)):sub(2, -2)
    local second_stored = second:gsub('"answer":null', `"answer":{stored_answer(stored)}`)
    seed_answer(
        root,
        "[" .. first .. "," .. second .. "]",
        "[" .. both .. "," .. second_stored .. "]"
    )

    -- Answer with choice 2
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--via",
        "typed",
        "--quote",
        "go with two",
        "--unchanged",
        "stands",
    })
    eq(code, 0, out)
    ok(out:find("answered 11111111 with choice 2\n", 1, true) == 1, out)
    ok(out:find("stored qqqqqqqq: answered_by chip", 1, true), out)
    ok(out:find("stored rrrrrrrr: answered_by chip", 1, true), out)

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
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--via",
        "typed",
        "--quote",
        "go with two",
        "--unchanged",
        "stands",
    })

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
    assert(fs.write(root .. "/history.json", support.UNCHANGED_HISTORY))
    local settled =
        other:gsub('"answer":null', `"answer":{stored_answer('"choice":2,"quote":"go with two"')}`)
    override(root, support.answer_plan("[" .. first .. "," .. settled .. "]"))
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
        "--via",
        "typed",
        "--quote",
        "go with two",
        "--question",
        "RRRRRRRR",
        "--unchanged",
        "the first question still holds the card",
    })
    eq(code, 0, out)
    ok(out:find("The card stays held on 1 open owner question: qqqqqqqq.", 1, true), out)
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
            "--via",
            "typed",
            "--quote",
            "go with two",
            "--question",
            prefix,
            "--unchanged",
            "stands",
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
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "yes",
        "--unchanged",
        "stands",
    })

    -- Check the answer was refused before calling Pomb
    eq(code, 1)
    ok(out:find("no open question", 1, true), out)
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

test("answer on a needs:human card with no question drops the label and posts the quote", function()
    -- Seed a needs:human card with no question comment
    local root, home = owner_card_sandbox()

    -- Answer it with a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "the description stands",
    })

    -- Check the output names the column the card stays in and the move command
    eq(code, 0, out)
    eq(
        out,
        "answered 11111111 with choice 1. The card stays in "
            .. support.COLUMN_NAME.READY
            .. ". Move it with: dev board move 11111111 COLUMN\n"
            .. "reason posted as a decision note\n"
    )
    ok(requests(root):find("the description stands", 1, true), requests(root))

    -- Check the label was removed first and the other labels kept, then the quote posted
    local calls = requests(root)
    local patched = calls:find("PATCH /api/tasks/" .. ID_A, 1, true)
    local posted = calls:find("POST /api/tasks/" .. ID_A .. "/comments", 1, true)
    ok(patched and posted and patched < posted, calls)
    ok(calls:find('"labels":["docs"]', patched, true), calls)
    ok(not calls:find(board.NEEDS_HUMAN, patched, true), calls)
    local note = "Owner's answer: choice 1, quote: go ahead"
    ok(calls:find(note, 1, true), calls)
    ok(calls:find('"kind":"' .. board.NoteKind.DECISION .. '"', 1, true), calls)
    ok(not calls:find("/answer", 1, true), calls)
    ok(not calls:find("/move", 1, true), calls)
end)

test("answer --other on a needs:human card with no question posts the other text", function()
    -- Seed a needs:human card with no question comment
    local root, home = owner_card_sandbox()

    -- Answer it with other text and a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--other",
        "see b1f24406",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "stands",
    })

    -- Check the note holds the other text and the quote
    eq(code, 0, out)
    local note = "Owner's answer: other: see b1f24406, quote: go ahead"
    ok(requests(root):find(note, 1, true), requests(root))
end)

test("answer names the lost label and the note command when Pomb refuses the note", function()
    -- Make Pomb refuse the note after the label goes
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/ask_refusal", '{"message":"refused"}'))

    -- Answer it with a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "stands",
    })

    -- Check the exit and that the output names the lost label and the note command
    eq(code, 1, out)
    ok(out:find("refused", 1, true), out)
    ok(out:find("The label is gone. Post the answer with: dev board note 11111111", 1, true), out)
end)

test("answer refuses a card with no question and no needs:human before writing", function()
    -- Seed a planned card that holds no question and no needs:human label
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Answer it with a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "stands",
    })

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
    local _, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        " ",
        "--unchanged",
        "stands",
    })

    -- Check the answer was refused before calling Pomb
    eq(code, 2)
    ok(not requests(root):find("POST /", 1, true), requests(root))
end)

local ANSWER_ARGS = {
    "board",
    "answer",
    "11111111-a",
    "--choice",
    "2",
    "--via",
    "typed",
    "--quote",
    "go with two",
}

local function answer_with(extra)
    local args = {}
    for _, word in ipairs(ANSWER_ARGS) do
        args[#args + 1] = word
    end
    for _, word in ipairs(extra) do
        args[#args + 1] = word
    end
    return args
end

local function posts_to_answer(root)
    return select(2, requests(root):gsub("POST [^\n]*/answer", ""))
end

local function description_hash(prefix_length)
    local task = json.decode(support.export_task(EXPORT, ID_A))
    return hash.sha256(task.description):sub(1, prefix_length)
end

local CHANGED_HISTORY = '{"rows":[{"id":"e1","kind":"created","time":"2026-10-01T08:00:00Z",'
    .. '"user":"admin","old_value":null,"new_value":null},'
    .. '{"id":"e2","kind":"description_updated","time":"2026-10-27T09:45:00Z",'
    .. '"user":"admin","old_value":"a","new_value":"b"}],"next_cursor":null}'

local function bound_sandbox(history)
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"'))
    )
    assert(fs.write(root .. "/history.json", history))
    return root, home
end

test("answer refuses a description changed after the question and names its hash", function()
    -- Seed a history with a description change newer than the question
    local root, home = bound_sandbox(CHANGED_HISTORY)

    -- Answer it without --seen
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))

    -- Check the refusal names both times and the real hash prefix, and nothing posted
    local prefix = description_hash(8)
    eq(code, 1, out)
    ok(out:find("changed at 2026-10-27T09:45:00Z", 1, true), out)
    ok(out:find("asked at 2026-10-27T09:30:12Z", 1, true), out)
    eq(prefix, "749b9801")
    ok(out:find(`sha256 starts {prefix}`, 1, true), out)
    ok(out:find(`--seen {prefix}`, 1, true), out)
    eq(posts_to_answer(root), 0)

    -- Answer with a prefix of another description and expect the same refusal
    out, code = dev(root, home, answer_with({ "--unchanged", "stands", "--seen", "deadbeef" }))
    eq(code, 1, out)
    eq(posts_to_answer(root), 0)

    -- Answer with the current prefix and expect the answer posted
    out, code = dev(root, home, answer_with({ "--unchanged", "stands", "--seen", prefix }))
    eq(code, 0, out)
    eq(posts_to_answer(root), 1)
end)

test("answer follows next_cursor and sees a description change on the second page", function()
    -- Seed a first page with only an old event and a second page with the change
    local first = '{"rows":[{"id":"e1","kind":"created","time":"2026-10-01T08:00:00Z",'
        .. '"user":"admin","old_value":null,"new_value":null}],"next_cursor":"c2"}'
    local root, home = bound_sandbox(first)
    assert(
        fs.write(
            root .. "/history_next.json",
            '{"rows":[{"id":"e2","kind":"description_updated","time":"2026-10-27T09:45:00Z",'
                .. '"user":"admin","old_value":"a","new_value":"b"}],"next_cursor":null}'
        )
    )

    -- Answer it and check the second page's change refuses the answer
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("changed at 2026-10-27T09:45:00Z", 1, true), out)
    ok(requests(root):find("/history?cursor=c2", 1, true), requests(root))
    eq(posts_to_answer(root), 0)
end)

test("answer refuses a history with no event as old as the question", function()
    -- Seed a history that starts after the question
    local after = '{"rows":[{"id":"e1","kind":"moved","time":"2026-10-28T08:00:00Z",'
        .. '"user":"admin","old_value":"a","new_value":"b"}],"next_cursor":null}'
    local root, home = bound_sandbox(after)

    -- Answer it and check the refusal says the history cannot tell
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("keeps no history event as old as the question", 1, true), out)
    ok(out:find(`sha256 starts {description_hash(8)}`, 1, true), out)
    eq(posts_to_answer(root), 0)

    -- Answer with the current prefix and expect the answer posted
    out, code =
        dev(root, home, answer_with({ "--unchanged", "stands", "--seen", description_hash(12) }))
    eq(code, 0, out)
    eq(posts_to_answer(root), 1)
end)

test("answer posts when the description changed before the question was asked", function()
    -- Seed a history whose only description change predates the question
    local older = '{"rows":[{"id":"e1","kind":"created","time":"2026-10-01T08:00:00Z",'
        .. '"user":"admin","old_value":null,"new_value":null},'
        .. '{"id":"e2","kind":"description_updated","time":"2026-10-20T09:45:00Z",'
        .. '"user":"admin","old_value":"a","new_value":"b"}],"next_cursor":null}'
    local root, home = bound_sandbox(older)

    -- Answer it without --seen and expect the answer posted
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 0, out)
    eq(posts_to_answer(root), 1)
end)

test("answer on a freed card writes the --file description after posting", function()
    -- Seed an answerable question and a description file
    local root, home = bound_sandbox(support.UNCHANGED_HISTORY)
    assert(
        fs.write(
            root .. "/next.md",
            table.concat({ "## Problem", "The answer settled it.", "", "" }, "\n")
        )
    )

    -- Answer it with the file
    local out, code = dev(root, home, answer_with({ "--file", root .. "/next.md" }))

    -- Check the description went out after the answer, trailing blank lines trimmed
    eq(code, 0, out)
    ok(out:find("description written", 1, true), out)
    local calls = requests(root)
    local posted = calls:find("/answer", 1, true)
    local written = calls:find("PATCH /api/tasks/" .. ID_A, 1, true)
    ok(posted and written and posted < written, calls)
    ok(calls:find('"description":"## Problem\\nThe answer settled it."', 1, true), calls)
end)

test("answer names the command that finishes a failed description write", function()
    -- Make Pomb refuse the description write after the answer
    local root, home = bound_sandbox(support.UNCHANGED_HISTORY)
    assert(
        fs.write(
            root .. "/next.md",
            table.concat({ "## Problem", "The answer settled it.", "" }, "\n")
        )
    )
    assert(fs.write(root .. "/label_fail", "1"))

    -- Answer it with the file
    local out, code = dev(root, home, answer_with({ "--file", root .. "/next.md" }))

    -- Check the exit, the stored answer and the finishing command
    eq(code, 1, out)
    ok(out:find("The answer is stored", 1, true), out)
    ok(out:find(`dev board edit 11111111 --file {root}/next.md`, 1, true), out)
    eq(posts_to_answer(root), 1)
end)

test("answer names the command that finishes a failed --unchanged decision note", function()
    -- Make Pomb refuse the decision note after the answer
    local root, home = bound_sandbox(support.UNCHANGED_HISTORY)
    assert(fs.write(root .. "/ask_refusal", '{"message":"refused"}'))

    -- Answer it with the reason
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))

    -- Check the exit, the stored answer, the finishing command and the single answer POST
    eq(code, 1, out)
    ok(out:find("The answer is stored", 1, true), out)
    ok(out:find("dev board note 11111111 --kind decision TEXT", 1, true), out)
    eq(posts_to_answer(root), 1)
end)

test("answer refuses --file before posting while another owner question is open", function()
    -- Seed two owner questions and answer only the second
    local root, home = two_menus()
    assert(fs.write(root .. "/next.md", table.concat({ "## Problem", "Half settled.", "" }, "\n")))

    -- Answer the second with the file
    local out, code =
        dev(root, home, answer_with({ "--question", "rrrrrrrr", "--file", root .. "/next.md" }))

    -- Check the refusal names the open question and nothing posted or changed
    eq(code, 1, out)
    ok(out:find("qqqqqqqq", 1, true), out)
    ok(out:find("--unchanged", 1, true), out)
    eq(posts_to_answer(root), 0)
    ok(not requests(root):find("PATCH /", 1, true), requests(root))
end)

test("answer reads the question back and exits 1 when the stored answer differs", function()
    -- Seed a Pomb that stores choice 1 for the answer of choice 2
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":1,"quote":"go with two"'))
    )

    -- Answer with choice 2
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))

    -- Check the mismatch is named and no description sync followed
    eq(code, 1, out)
    ok(out:find("stores choice 1, not the choice 2 that was sent", 1, true), out)
    ok(not out:find("reason posted", 1, true), out)
    ok(not requests(root):find("stands", 1, true), requests(root))
end)

test("answer reads back a stored quote that differs and exits 1", function()
    -- Seed a Pomb that stores the right choice with another quote
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"something else"'))
    )

    -- Answer with choice 2 and check the quote mismatch is named
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("stores the quote something else, not the quote that was sent", 1, true), out)
    ok(not requests(root):find("stands", 1, true), requests(root))
end)

test("answer reads back an accepted answer whose question is still open", function()
    -- Seed a Pomb that accepts the POST and keeps the question open
    local root, home = owner_card_sandbox()
    seed_answer(root, QUESTION_COMMENT:format("null"), QUESTION_COMMENT:format("null"))

    -- Answer it and check the refusal says the question reads back open
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("Pomb accepted the answer. Question qqqqqqqq reads back open", 1, true), out)
    ok(not requests(root):find("stands", 1, true), requests(root))
end)

test("answer exits 1 when only one of two questions reads back stored", function()
    -- Seed two questions where Pomb stores the first answer and leaves the second open
    local root, home = owner_card_sandbox()
    local second =
        open_question("rrrrrrrr-1111-4111-8111-111111111111", "Which order?", SHIP_OR_PARK)
    local first = QUESTION_COMMENT:format("null"):sub(2, -2)
    local stored = QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"'))
    seed_answer(root, `[{first},{second}]`, `[{stored:sub(2, -2)},{second}]`)

    -- Answer both and check the open one is named and no note followed
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("Question rrrrrrrr reads back open", 1, true), out)
    ok(not requests(root):find("stands", 1, true), requests(root))
end)

test("answer reads the question again after a 502 and never posts twice", function()
    -- Seed a Pomb whose gateway answers 502 although it stored the answer
    local root, home = owner_card_sandbox()
    local gateway =
        { method = "POST", path = "*/answer", status = 502, body = "{}", advance = true }
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"')),
        gateway
    )

    -- Answer it and expect one POST and the stored receipt
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 0, out)
    ok(out:find("found by reading the question again", 1, true), out)
    eq(posts_to_answer(root), 1)
end)

test("answer exits 1 when the read back fails after Pomb sent no reply", function()
    -- Seed a Pomb that drops the answer's reply and then fails the comments read
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
    assert(fs.write(root .. "/history.json", support.UNCHANGED_HISTORY))
    override(root, {
        steps = {
            { prepend = { { method = "POST", path = "*/answer", status = 0, advance = true } } },
            {
                prepend = {
                    {
                        method = "GET",
                        path = "*/comments",
                        status = 500,
                        body = '{"message":"down"}',
                    },
                },
            },
        },
    })

    -- Answer it and check the read failure is named and nothing was posted twice
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 1, out)
    ok(out:find("so dev cannot tell what is stored", 1, true), out)
    eq(posts_to_answer(root), 1)
end)

test("answer trims the --other words before sending and comparing them", function()
    -- Seed a Pomb that stores the trimmed words
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"other":"Keep both","quote":"go with two"'))
    )

    -- Answer with padded words and expect the stored answer to match
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--other",
        "  Keep both ",
        "--via",
        "typed",
        "--quote",
        "go with two",
        "--unchanged",
        "stands",
    })
    eq(code, 0, out)
    ok(requests(root):find('"other":"Keep both"', 1, true), requests(root))
end)

test("answer with no reply reads the question again and never posts twice", function()
    -- Seed a Pomb that closes the answer's connection but stores the answer
    local root, home = owner_card_sandbox()
    local lost = { method = "POST", path = "*/answer", status = 0, advance = true }
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"')),
        lost
    )

    -- Answer it and expect the receipt of the stored answer
    local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
    eq(code, 0, out)
    ok(out:find("stored qqqqqqqq: answered_by chip", 1, true), out)
    ok(out:find("found by reading the question again", 1, true), out)
    eq(posts_to_answer(root), 1)

    -- Seed a Pomb that closes the connection and keeps the question open
    root, home = owner_card_sandbox()
    seed_answer(root, QUESTION_COMMENT:format("null"), QUESTION_COMMENT:format("null"), lost)
    out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))

    -- Check it exits 1, says nothing was posted twice and still sent one POST
    eq(code, 1, out)
    ok(out:find("is still open, so the answer did not land", 1, true), out)
    eq(posts_to_answer(root), 1)
end)

local function comment_json(id, body)
    return `\{"id":"{id}-2222-4222-8222-222222222222","author":"x","actor_kind":"user",`
        .. `"token_name":null,"created_at":"2026-10-27T10:00:00Z","body":"{body}","question":null}`
end

test("answer from the owner writes a dev-answer record naming the recorder", function()
    -- Seed an owner question
    local root, home = bound_sandbox(support.UNCHANGED_HISTORY)

    -- Answer it with the owner's quote under an agent name
    local out, code =
        dev(root, home, answer_with({ "--unchanged", "stands" }), { agent = RECORDER })

    -- Check one status record names the agent, the question, the choice and the owner source
    eq(code, 0, out)
    local calls = requests(root)
    local record = `dev-answer: by={RECORDER} question=qqqqqqqq choice=2 source=owner`
    ok(calls:find(record, 1, true), calls)
    ok(calls:find('"kind":"' .. board.NoteKind.STATUS .. '"', 1, true), calls)
    ok(not calls:find("decided-by", 1, true), calls)
    ok(not calls:find("PATCH /api/tasks/" .. ID_A, 1, true), calls)
    eq(posts_to_answer(root), 1)
end)

test("answer --decided-by on a role question records the decider and labels the card", function()
    -- Seed a question to a role
    local root, home = sandbox()
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )

    -- Answer it for the role with a decider and its evidence
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--decided-by",
        "muse",
        "--source",
        "de90d7c5",
        "--unchanged",
        "stands",
    }, { agent = RECORDER })

    -- Check the record names the decider and the source, and the card gained the label
    eq(code, 0, out)
    local calls = requests(root)
    local record =
        `dev-answer: by={RECORDER} question=qqqqqqqq choice=2 source=de90d7c5 decided-by=muse`
    ok(calls:find(record, 1, true), calls)
    local labelled = calls:find('"labels":["docs","' .. board.DECIDED .. '"]', 1, true)
    ok(labelled, calls)
end)

test("answer --decided-by referee on a question to referee records and labels", function()
    -- Seed a question addressed to referee
    local root, home = sandbox()
    local asked = QUESTION_COMMENT:gsub('"why":"w",', '"why":"w","addressee":"referee",')
    seed_answer(root, asked:format("null"), asked:format(stored_answer('"choice":1')))

    -- Record muse's answer comment as the source
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--decided-by",
        "referee",
        "--source",
        "dddddddd",
        "--unchanged",
        "stands",
    }, { agent = RECORDER })

    -- Check the record, the label and that no quote was needed
    eq(code, 0, out)
    local calls = requests(root)
    local record =
        `dev-answer: by={RECORDER} question=qqqqqqqq choice=1 source=dddddddd decided-by=referee`
    ok(calls:find(record, 1, true), calls)
    ok(calls:find('"labels":["docs","' .. board.DECIDED .. '"]', 1, true), calls)
end)

test("answer --decided-by is refused on an owner question and on a needs:human card", function()
    -- Build a refusal check that sends the flags and expects nothing posted
    local flags = { "--decided-by", "muse", "--source", "de90d7c5", "--unchanged", "stands" }
    local function refused(root, home)
        local args = { "board", "answer", "11111111-a", "--choice", "2" }
        for _, word in ipairs(flags) do
            args[#args + 1] = word
        end
        local out, code = dev(root, home, args, { agent = RECORDER })
        eq(code, 2, out)
        ok(out:find("Only the owner answers", 1, true), out)
        ok(not requests(root):find("/answer", 1, true), requests(root))
        ok(not requests(root):find("dev-answer:", 1, true), requests(root))
    end

    -- Refuse it on an owner question of a card without the label
    local root, home = sandbox()
    seed_answer(root, QUESTION_COMMENT:format("null"), QUESTION_COMMENT:format("null"))
    refused(root, home)

    -- Refuse it on a needs:human card, whoever the question asks
    root, home = owner_card_sandbox()
    seed_answer(root, ADDRESSED_COMMENT:format("null"), ADDRESSED_COMMENT:format("null"))
    refused(root, home)

    -- Refuse it on a needs:human card that holds no question
    root, home = owner_card_sandbox()
    refused(root, home)
end)

test("answer refuses --decided-by without --source and the reverse", function()
    local root, home = sandbox()
    seed_answer(root, ADDRESSED_COMMENT:format("null"), ADDRESSED_COMMENT:format("null"))
    for _, flag in ipairs({ { "--decided-by", "muse" }, { "--source", "de90d7c5" } }) do
        local args = { "board", "answer", "11111111-a", "--choice", "2", "--unchanged", "stands" }
        args[#args + 1] = flag[1]
        args[#args + 1] = flag[2]
        local out, code = dev(root, home, args)
        eq(code, 2, out)
        ok(out:find("go together", 1, true), out)
    end
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

test("answer on a held card writes the records of both answers with the last one", function()
    -- Answer one of two owner questions and expect no record while Pomb takes no note
    local root, home = two_menus()
    local out, code = dev(
        root,
        home,
        answer_with({ "--question", "rrrrrrrr", "--unchanged", "stands" }),
        { agent = RECORDER }
    )
    eq(code, 0, out)
    ok(out:find("The card stays held on 1 open owner question: qqqqqqqq.", 1, true), out)
    ok(not requests(root):find("dev-answer:", 1, true), requests(root))

    -- Answer the last one while the first stands answered, and expect a record for each
    local first = QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"earlier"'))
    local second =
        open_question("rrrrrrrr-1111-4111-8111-111111111111", "Which order?", SHIP_OR_PARK)
    local stored = stored_answer('"choice":2,"quote":"go with two"')
    local settled = second:gsub('"answer":null', `"answer":{stored}`)
    root, home = owner_card_sandbox()
    seed_answer(root, `[{first:sub(2, -2)},{second}]`, `[{first:sub(2, -2)},{settled}]`)
    out, code = dev(
        root,
        home,
        answer_with({ "--question", "rrrrrrrr", "--unchanged", "stands" }),
        { agent = RECORDER }
    )
    eq(code, 0, out)
    local calls = requests(root)
    local vias = { rrrrrrrr = "typed", qqqqqqqq = board.VIA_UNRECORDED }
    for question, via in vias do
        local record =
            `dev-answer: by={RECORDER} question={question} choice=2 source=owner via={via}`
        local _, count = calls:gsub(record:gsub("%p", "%%%0"), "")
        eq(count, 1, calls)
    end
end)

test("answer on a needs:human card with no question records question=none", function()
    -- Seed a needs:human card that holds no question
    local root, home = owner_card_sandbox()

    -- Answer it with the owner's quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "1",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "stands",
    }, { agent = RECORDER })

    -- Check the record names no question and the owner as its source
    eq(code, 0, out)
    local record = `dev-answer: by={RECORDER} question=none choice=1 source=owner`
    ok(requests(root):find(record, 1, true), requests(root))
end)

test("answer refuses a --decided-by or --source word that is not one plain word", function()
    -- Seed a question to a role
    local root, home = sandbox()
    seed_answer(root, ADDRESSED_COMMENT:format("null"), ADDRESSED_COMMENT:format("null"))

    -- Send a word with a space, a word with an equals sign and a word over the length limit
    for _, bad in ipairs({ "two words", "a=b", string.rep("x", 81) }) do
        for _, pair in ipairs({ { bad, "de90d7c5" }, { "muse", bad } }) do
            local out, code = dev(root, home, {
                "board",
                "answer",
                "11111111-a",
                "--choice",
                "2",
                "--decided-by",
                pair[1],
                "--source",
                pair[2],
                "--unchanged",
                "stands",
            })

            -- Check the usage refusal and that nothing was posted
            eq(code, 2, out)
            ok(out:find("one word", 1, true), out)
        end
    end
    ok(not requests(root):find("/answer", 1, true), requests(root))
end)

test("answer names the finishing commands when the record or the label is refused", function()
    -- Make Pomb refuse every comment after the answer stores
    local root, home = sandbox()
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )
    assert(fs.write(root .. "/ask_refusal", '{"message":"refused"}'))
    local args = {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--decided-by",
        "muse",
        "--source",
        "de90d7c5",
        "--unchanged",
        "stands",
    }

    -- Check the record refusal names the label command and the sync command
    local out, code = dev(root, home, args, { agent = RECORDER })
    eq(code, 1, out)
    ok(out:find("record was not written", 1, true), out)
    ok(out:find("dev board label 11111111 decided", 1, true), out)
    ok(out:find("dev board note 11111111 --kind decision TEXT", 1, true), out)

    -- Make Pomb refuse the label write instead, after the record is posted
    root, home = sandbox()
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )
    assert(fs.write(root .. "/label_fail", "1"))
    out, code = dev(root, home, args, { agent = RECORDER })
    eq(code, 1, out)
    ok(out:find("not labelled decided", 1, true), out)
    ok(
        out:find(
            "dev board label 11111111 decided, then finish the sync with: dev board note",
            1,
            true
        ),
        out
    )
    ok(requests(root):find("dev-answer: by=" .. RECORDER, 1, true), requests(root))
end)

test("answer leaves a card that already carries decided as it is", function()
    -- Seed a role question on a card that is labelled decided already
    local export = EXPORT:gsub('"labels":%["docs"%]', `"labels":["docs","{board.DECIDED}"]`, 1)
    local root, home = sandbox({ export = export })
    seed_answer(
        root,
        ADDRESSED_COMMENT:format("null"),
        ADDRESSED_COMMENT:format(stored_answer('"choice":2'))
    )

    -- Answer it for the role
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--decided-by",
        "muse",
        "--source",
        "de90d7c5",
        "--unchanged",
        "stands",
    })

    -- Check the record went out and the labels were not written again
    eq(code, 0, out)
    ok(requests(root):find("source=de90d7c5 decided-by=muse", 1, true), requests(root))
    ok(not requests(root):find("PATCH /api/tasks/" .. ID_A, 1, true), requests(root))
end)

test("parse_answer reads a whole record and nothing malformed", function()
    local whole = board.parse_answer("dev-answer: by=a/b question=qqqqqqqq choice=2 source=owner")
    eq(whole.by, "a/b")
    eq(whole.source, "owner")
    eq(whole.decided_by, nil)
    local decided =
        board.parse_answer("dev-answer: by=a/b question=q choice=other source=x decided-by=muse")
    eq(decided.decided_by, "muse")
    eq(board.parse_answer("dev-answer: by=a/b question=q choice=2"), nil)
    eq(board.parse_answer("dev-answer: by=a/b question=q choice=2 source=x junk"), nil)
    eq(board.parse_answer("dev-answer: by=a/b question=q choice=2 source=x decided-by="), nil)
    eq(board.parse_answer("a note that says dev-answer: by=a question=q choice=2 source=x"), nil)
end)

test("note refuses a body that starts with dev-answer:", function()
    local root, home = sandbox()
    local out, code = dev(
        root,
        home,
        { "board", "note", "11111111-a", "dev-answer: by=dotfiles/one question=qqqqqqqq" }
    )
    eq(code, 1, out)
    ok(out:find("dev-answer:", 1, true) and out:find("dev board answer", 1, true), out)
    ok(not requests(root):find("POST /api/tasks/" .. ID_A .. "/comments", 1, true), requests(root))
    ok(board.reserved("  DEV-ANSWER: x"), "the prefix is reserved")
end)

test("show prints who recorded each answer and its source under the quote", function()
    -- Seed an answered question and its record, and a second answer decided by an agent
    local root, home = owner_card_sandbox()
    local answered = QUESTION_COMMENT:format(
        '{"choice":1,"quote":"ship it now","answered_by":"o","answered_at":"x"}'
    )
    local record = comment_json(
        "pppppppp",
        `dev-answer: by={RECORDER} question=qqqqqqqq choice=1 source=owner`
    )
    assert(fs.write(root .. "/comments.json", `[{answered:sub(2, -2)},{record}]`))

    -- Check the owner answer names its recorder and source
    local out, code = dev(root, home, { "board", "show", "11111111-a" })
    eq(code, 0, out)
    ok(out:find("quote: ship it now", 1, true), out)
    ok(out:find(`recorded by {RECORDER}, source: owner`, 1, true), out)

    -- Check a decided answer names the decider and the evidence
    local decided = comment_json(
        "pppppppp",
        `dev-answer: by={RECORDER} question=qqqqqqqq choice=1 source=de90d7c5 decided-by=muse`
    )
    assert(fs.write(root .. "/comments.json", `[{answered:sub(2, -2)},{decided}]`))
    out = dev(root, home, { "board", "show", "11111111-a" })
    ok(out:find(`recorded by {RECORDER}, decided by muse, source: de90d7c5`, 1, true), out)

    -- Check an answer with no record prints no recorder line
    assert(fs.write(root .. "/comments.json", answered))
    out = dev(root, home, { "board", "show", "11111111-a" })
    ok(not out:find("recorded by", 1, true), out)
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

    -- Check only the column's paged list was read and the export never
    ok(calls:find("column_id=col-ready", 1, true), calls)
    eq(calls:find("column_id=col-backlog", 1, true), nil)
    eq(calls:find("/tasks?limit=1000 ", 1, true), nil)
    eq(calls:find("export-data", 1, true), nil)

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
            (" "):rep(42) .. "line",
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
    ok(calls:find('body={"body":"better\\n\\ndev-agent: dotfiles/one"}', 1, true), calls)

    -- Delete a note and check the delete
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "aaaaaaaa" })
    eq(code, 0)
    eq(out, "deleted 11111111 aaaaaaaa\n")
    ok(requests(root):find("DELETE /", 1, true), requests(root))
end)

test("notes --json prints the stored text and who wrote each Pomb comment", function()
    -- Seed a free note with a trailer, a token's decision and an owner's note
    local root, home = sandbox()
    local token_id = "aaaaaaaa-1111-4111-8111-111111111111"
    local decision_id = "bbbbbbbb-1111-4111-8111-111111111111"
    local owner_id = "cccccccc-1111-4111-8111-111111111111"
    local free = '{"id":"'
        .. token_id
        .. '","author":"api-token","actor_kind":"api_token","token_name":"worker",'
        .. '"created_at":"2026-10-27T09:30:12.345Z","body":"first\\r\\n\\r\\n\\ndev-agent: dotfiles/one"}'
    local decision = '{"id":"'
        .. decision_id
        .. '","author":"reviewer","actor_kind":"api_token","token_name":"worker",'
        .. '"created_at":"2026-10-27T09:31:00Z","kind":"decision","body":"chose"}'
    local owner = '{"id":"'
        .. owner_id
        .. '","author":"x","actor_kind":"user","token_name":null,'
        .. '"created_at":"2026-10-27T10:00:00Z","body":"mine"}'
    assert(
        fs.write(root .. "/comments.json", "[" .. free .. "," .. decision .. "," .. owner .. "]")
    )

    -- Print the notes as JSON
    local out, code = dev(root, home, { "board", "notes", "11111111-a", "--json" })
    eq(code, 0, out)
    local entries = json.decode(out)

    -- Keep the free note's trailer and the stamp as Pomb sent it
    eq(entries[1].body, "first\r\n\r\n\ndev-agent: dotfiles/one")
    eq(entries[1].at, "2026-10-27T09:30:12.345Z")
    eq({ entries[1].who, entries[1].actor }, { "worker", "agent" })
    eq({ entries[1].kind, entries[1].role }, { json.null, json.null })

    -- Name the token's kind and role
    eq({ entries[2].kind, entries[2].role }, { "decision", "reviewer" })

    -- Read an owner's note as human
    eq({ entries[3].who, entries[3].actor, entries[3].role }, { "human", "human", "x" })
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
    local page = '{"rows":[' .. rows .. '],"next_cursor":' .. cursor .. "}"

    -- Write both pages for the fake to serve
    assert(fs.write(root .. "/history.json", page))
    assert(
        fs.write(
            root .. "/history_next.json",
            '{"rows":[' .. (more or "") .. '],"next_cursor":null}'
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

test("ask tags the question with its list key", function()
    -- Ask once under each list key and once with no key
    for _, key in ipairs({ "secrets", "destroy", "spend", "restart", "taste" }) do
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, {
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--list",
            key,
        })

        -- Check the posted text starts with the key's tag
        eq(code, 0, out)
        ok(requests(root):find(`"text":"[list:{key}] Which way?"`, 1, true), requests(root))
    end

    -- Ask once with a search and no key
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, {
        "board",
        "ask",
        "11111111-a",
        "--question",
        "Which way?",
        "--choice",
        "Ready=Ship it",
        "--searched",
        "no earlier answer",
    })

    -- Check a question with no key carries no tag
    eq(code, 0, out)
    ok(requests(root):find('"text":"Which way?"', 1, true), requests(root))
end)

---Make the seeded question's text carry a list tag.
---@param key the list key
---@return the comment list with the tag in the question text
local function tagged_question(key)
    local tagged = QUESTION_COMMENT:gsub('"text":"Which way%?"', `"text":"[list:{key}] Which way?"`)
    return tagged
end

local RELAY_ARGS = {
    "board",
    "answer",
    "11111111-a",
    "--choice",
    "2",
    "--via",
    "relay:peer",
    "--quote",
    "go with two",
    "--unchanged",
    "stands",
}

test("answer refuses a relay quote on a closed list question", function()
    for _, key in ipairs({ "secrets", "destroy", "spend", "restart" }) do
        -- Seed an owner question asked under the key
        local root, home = owner_card_sandbox()
        seed_answer(
            root,
            tagged_question(key):format("null"),
            tagged_question(key):format(stored_answer('"choice":2,"quote":"go with two"'))
        )

        -- Answer it with a relayed quote
        local out, code = dev(root, home, RELAY_ARGS)

        -- Check the refusal names the key and nothing was posted
        eq(code, 1, out)
        ok(out:find(`--list {key}`, 1, true), out)
        ok(out:find("--via relay:peer", 1, true), out)
        eq(posts_to_answer(root), 0)
    end
end)

test("answer accepts a typed quote on a closed list question", function()
    for _, key in ipairs({ "secrets", "destroy", "spend", "restart" }) do
        -- Seed an owner question asked under the key
        local root, home = owner_card_sandbox()
        seed_answer(
            root,
            tagged_question(key):format("null"),
            tagged_question(key):format(stored_answer('"choice":2,"quote":"go with two"'))
        )

        -- Answer it with a typed quote and expect the one post
        local out, code = dev(root, home, answer_with({ "--unchanged", "stands" }))
        eq(code, 0, out)
        eq(posts_to_answer(root), 1)
    end
end)

test("answer refuses a quote with no via", function()
    -- Seed an owner question
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        QUESTION_COMMENT:format("null"),
        QUESTION_COMMENT:format(stored_answer('"choice":2,"quote":"go with two"'))
    )

    -- Answer with a quote and no --via, and with a --via and no quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--quote",
        "go with two",
        "--unchanged",
        "stands",
    })
    eq(code, 2, out)
    ok(out:find("The --quote flag needs --via", 1, true), out)
    out, code = dev(root, home, {
        "board",
        "answer",
        "11111111-a",
        "--choice",
        "2",
        "--via",
        "typed",
        "--unchanged",
        "stands",
    })
    eq(code, 2, out)
    ok(out:find("The --via flag goes with --quote", 1, true), out)

    -- Check a malformed --via is refused too and nothing was posted
    local toolong = "relay:" .. ("x"):rep(board.AUTHOR_CHARS + 1)
    for _, via in ipairs({ "told", "relay:", "relay:two words", toolong }) do
        out, code = dev(root, home, {
            "board",
            "answer",
            "11111111-a",
            "--choice",
            "2",
            "--via",
            via,
            "--quote",
            "go with two",
            "--unchanged",
            "stands",
        })
        eq(code, 2, out)
        ok(out:find("The --via flag takes typed or relay:NAME", 1, true), out)
    end
    eq(posts_to_answer(root), 0)
end)

test("answer accepts a relay quote on a taste question", function()
    -- Seed an owner question asked under the taste key
    local root, home = owner_card_sandbox()
    seed_answer(
        root,
        tagged_question("taste"):format("null"),
        tagged_question("taste"):format(stored_answer('"choice":2,"quote":"go with two"'))
    )

    -- Answer it with a relayed quote
    local out, code = dev(root, home, RELAY_ARGS, { agent = RECORDER })

    -- Check the answer was posted and the record names the relay
    eq(code, 0, out)
    eq(posts_to_answer(root), 1)
    local record =
        `dev-answer: by={RECORDER} question=qqqqqqqq choice=2 source=owner via=relay:peer`
    ok(requests(root):find(record, 1, true), requests(root))
end)

test("answer record keeps via and show prints it", function()
    -- Answer a typed quote and check the record carries it
    local root, home = bound_sandbox(support.UNCHANGED_HISTORY)
    local out, code =
        dev(root, home, answer_with({ "--unchanged", "stands" }), { agent = RECORDER })
    eq(code, 0, out)
    local record = `dev-answer: by={RECORDER} question=qqqqqqqq choice=2 source=owner via=typed`
    ok(requests(root):find(record, 1, true), requests(root))

    -- Check show prints the via after the source
    local answered = QUESTION_COMMENT:format(
        '{"choice":1,"quote":"ship it now","answered_by":"o","answered_at":"x"}'
    )
    local stored = comment_json("pppppppp", (record:gsub("choice=2", "choice=1")))
    assert(fs.write(root .. "/comments.json", `[{answered:sub(2, -2)},{stored}]`))
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    eq(code, 0, out)
    ok(out:find(`recorded by {RECORDER}, source: owner, via: typed`, 1, true), out)
end)

test("parse_answer reads via beside decided-by and refuses it out of order", function()
    local parsed =
        board.parse_answer("dev-answer: by=a question=q choice=2 source=x via=relay:p decided-by=m")
    eq(parsed.via, "relay:p")
    eq(parsed.decided_by, "m")
    eq(board.parse_answer("dev-answer: by=a question=q choice=2 source=x").via, nil)
    eq(
        board.parse_answer("dev-answer: by=a question=q choice=2 source=x decided-by=m via=typed"),
        nil
    )
    eq(board.parse_answer("dev-answer: by=a question=q choice=2 source=x via=typed junk"), nil)
end)
