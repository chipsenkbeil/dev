--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local BODY_COLUMN = board_support.BODY_COLUMN
local with_comments = board_support.with_comments

test("note refuses a stray flag as the first body word", function()
    -- Refuse a stray flag in place of the body
    local backend = fake(sample())
    local result = board.run("note", { "cccccccc", "--text", "body" }, backend)
    eq(result.code, 2)
    ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Refuse a stray flag after a kind
    result = board.run("note", { "cccccccc", "--kind", "decision", "--text", "x" }, backend)
    eq(result.code, 2)
    ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Send nothing
    eq(#backend.calls, 0)
end)

test("note posts a body that starts with a single dash", function()
    local backend = fake(sample())
    local result = board.run("note", { "cccccccc", "-", "first", "item" }, backend)
    eq(result.output, "noted cccccccc")
    eq(backend.calls[1], { "note", ID_C, "- first item", { agent = true } })
end)

test("note accepts a sentence that holds one id", function()
    local backend = fake(sample())
    local result = board.run(
        "note",
        { "cccccccc", "Card", "2af0e003", "is", "blocked", "on", "the", "hub." },
        backend
    )
    eq(result.output, "noted cccccccc")
end)

test("note accepts a short body of ids and paths", function()
    local backend = fake(sample())
    local result = board.run("note", { "cccccccc", "a/b.lua", "2af0e003", "c/d.md" }, backend)
    eq(result.output, "noted cccccccc")
end)

test("notes lists each comment with its id prefix, writer, time and whole body", function()
    -- List the comments with the later lines of a body indented and a one-line body alone
    local backend = with_comments()
    local result = board.run("notes", { "cccccccc" }, backend)
    eq(
        result.output,
        table.concat({
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  first line",
            (" "):rep(BODY_COLUMN) .. "second",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
        }, "\n")
    )

    -- Say so when a card has no comments
    eq(board.run("notes", { "cccccccc" }, fake(sample())).output, "no comments")

    -- Refuse a missing card and an unknown card
    eq(board.run("notes", {}, backend).code, 2)
    eq(board.run("notes", { "deadbeef" }, backend).code, 1)
end)

test("show and notes indent the rest of a multi-line body under its body", function()
    -- Give a card two comments with multi-line bodies
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = "1. first\r\n\r\n2. second\n\n",
            kind = "decision",
            author = "reviewer",
        },
        { id = COMMENT_2, who = "human", at = "2026-10-27T10:00:00Z", body = "ok\nmore" },
    }

    -- Indent the rest of each body under its first line
    local result = board.run("show", { "cccccccc" }, backend)
    eq(
        result.output,
        table.concat({
            "cccccccc  Done  unsized  -  Old thing",
            "",
            "no description",
            "",
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  1. first",
            "",
            (" "):rep(BODY_COLUMN) .. "2. second",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
            (" "):rep(BODY_COLUMN) .. "more",
        }, "\n")
    )

    -- Print the same indented lines in the notes listing
    eq(
        board.run("notes", { "cccccccc" }, backend).output,
        table.concat({
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  1. first",
            "",
            (" "):rep(BODY_COLUMN) .. "2. second",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
            (" "):rep(BODY_COLUMN) .. "more",
        }, "\n")
    )
end)

test("note --board files the note on the crossboard card's board", function()
    -- Give the board a sibling to write on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Note the sibling's card by naming its board
    local result =
        board.run("note", { "11111111-a", "--board", "ci", "--kind", "decision", "ok" }, backend)

    -- Write the note on the sibling and leave this board alone
    eq(result.output, "noted 11111111")
    eq(backend.calls, { { "other_board", "ci" } })
    eq(sibling.calls[1], { "note", ID_A, "ok", { kind = "decision", agent = true } })
end)

test("show --board prints the crossboard card from the named board", function()
    -- Give the board a sibling whose card has another name
    local backend = fake(sample())
    local far = sample()
    far[1].name = "Far card"
    local sibling = fake(far)
    backend.sibling = sibling

    -- Show the sibling's card by naming its board
    local result = board.run("show", { "11111111-a", "--board", "ci" }, backend)

    -- Print the sibling's card and leave this board alone
    eq(result.code, nil)
    ok(result.output:find("Far card", 1, true), result.output)
    eq(backend.calls, { { "other_board", "ci" } })
    eq(sibling.calls[1], { "comments", ID_A })
end)

test("note and show --board refuse a crossboard board that is not there", function()
    -- Refuse a note on a board that is not there
    local backend = fake(sample())
    local result = board.run("note", { "11111111-a", "--board", "nope", "ok" }, backend)
    eq(result.code, 1)
    ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a show on a board that is not there
    result = board.run("show", { "11111111-a", "--board", "nope" }, backend)
    eq(result.code, 1)
    ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a board flag with no value and look nothing more up
    result = board.run("show", { "11111111-a", "--board" }, backend)
    eq(result.code, 2)
    eq(#backend.calls, 2)
end)

test("note --board edits and deletes a comment on the named board", function()
    local backend = fake(sample())
    local sibling = with_comments()
    backend.sibling = sibling
    local result = board.run(
        "note",
        { "11111111-a", "--board", "ci", "--edit", "bbbbbbbb", "fixed", "it" },
        backend
    )
    eq(result.code, nil)
    eq(result.output, "edited 11111111 bbbbbbbb")
    eq(sibling.calls[2], { "edit_note", ID_A, COMMENT_2, "fixed it" })
    result = board.run("note", { "11111111-a", "--board", "ci", "--delete", "aaaaaaaa-1" }, backend)
    eq(result.output, "deleted 11111111 aaaaaaaa")
    eq(sibling.calls[4], { "delete_note", ID_A, COMMENT_1 })
    eq(backend.calls, { { "other_board", "ci" }, { "other_board", "ci" } })
end)

test("note --kind question names dev board ask", function()
    -- Count the calls before any note
    local backend = fake(sample())
    local count = #backend.calls

    -- Refuse a question note in either case and name the ask command
    for _, args in ipairs({
        { "cccccccc", "--kind", "question", "Which way?" },
        { "cccccccc", "--kind", "Question", "Which way?" },
    }) do
        local result = board.run("note", args, backend)
        eq(result.code, 2)
        ok(
            result.message:find(
                "dev board ask CARD --question TEXT --choice COLUMN=LABEL --recommend N --why TEXT",
                1,
                true
            ),
            result.message
        )
    end

    -- Send nothing
    eq(#backend.calls, count)
end)

test("note sends a lowercase kind and a trimmed role, and refuses a bad one", function()
    -- Send a lowercase kind and a trimmed role
    local backend = fake(sample())
    local args = { "cccccccc", "--kind", "Decision", "--as", " reviewer ", "go", "ahead" }
    local result = board.run("note", args, backend)
    eq(result.output, "noted cccccccc")
    eq(
        backend.calls[1],
        { "note", ID_C, "go ahead", { kind = "decision", author = "reviewer", agent = true } }
    )

    -- Send a role without a kind
    result = board.run("note", { "cccccccc", "--as", "planner", "text" }, backend)
    eq(backend.calls[2], { "note", ID_C, "text", { author = "planner", agent = true } })

    -- Refuse a bad kind or role and send nothing
    local count = #backend.calls
    for _, bad in ipairs({
        { "cccccccc", "--kind", "chatter", "text" },
        { "cccccccc", "--kind" },
        { "cccccccc", "--as", "   ", "text" },
        { "cccccccc", "--as", string.rep("x", 81), "text" },
        { "cccccccc", "--as", "a\nb", "text" },
    }) do
        eq(board.run("note", bad, backend).code, 2)
    end
    eq(#backend.calls, count)

    -- Keep a flag-like word inside one quoted body word
    result = board.run("note", { "cccccccc", "see the --as flag" }, backend)
    eq(backend.calls[count + 1], { "note", ID_C, "see the --as flag", { agent = true } })

    -- Keep dashed words after a literal --
    result = board.run("note", { "cccccccc", "--", "--as", "flag" }, backend)
    eq(backend.calls[count + 2], { "note", ID_C, "--as flag", { agent = true } })

    -- Refuse an undeclared flag after the text and send nothing
    result = board.run("note", { "cccccccc", "some text", "--no-such-flag" }, backend)
    eq(result.code, 2)
    ok(result.message:find("Unknown flag --no-such-flag.", 1, true), result.message)
    eq(#backend.calls, count + 2)

    -- Refuse a kind beside --edit
    eq(
        board.run("note", { "cccccccc", "--kind", "done", "--edit", "bbbbbbbb", "x" }, backend).code,
        2
    )

    -- Accept a role at the length limit
    eq(
        #board.run("note", { "cccccccc", "--as", string.rep("x", 80), "t" }, backend).output > 0,
        true
    )
end)
