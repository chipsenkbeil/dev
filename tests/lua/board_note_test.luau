--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local check = require("@dev/board/check")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local BODY_COLUMN = board_support.BODY_COLUMN
local with_comments = board_support.with_comments
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")
local dev = board_support.dev
local pomb = board_support.pomb
local pomb_dev = board_support.pomb_dev
local queue_path = board_support.queue_path
local setup = board_support.setup

local NOTE_LINES = { "First line", '`code` and "quoted" and \\ and *', "- an item" }
local NOTE_KEPT = table.concat(NOTE_LINES, "\n")
local NOTE_TEXT = NOTE_KEPT .. "\n\n\n"

local function local_board()
    local root, home =
        setup(table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n"))
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    support.drop_turn_card(support.board_file(home, "mine"))
    out = dev(root, home, {
        "board",
        "add",
        "Card",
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
    })
    return root, home, assert(out:match("added (%x+)"), out)
end

local function note_file(text)
    local path = support.tempdir() .. "/note.txt"
    assert(fs.write(path, text))
    return path
end

local function stored_comments(home)
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    return doc.cards[1].comments or {}
end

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

test("notes --json prints each comment with the seven keys in the board's order", function()
    -- Print the comments with a missing kind and role as null and the stamp whole
    local backend = with_comments()
    backend.listed[2].actor = "human"
    local result = board.run("notes", { "cccccccc", "--json" }, backend)
    eq(result.code, nil)
    eq(
        result.output,
        table.concat({
            '[{"id":"' .. COMMENT_1 .. '","who":"worker","actor":null,"kind":"decision",',
            '"role":"reviewer","at":"2026-10-27T09:30:12Z","body":"first line\\nsecond"},',
            '{"id":"' .. COMMENT_2 .. '","who":"human","actor":"human","kind":null,',
            '"role":null,"at":"2026-10-27T10:00:00Z","body":"ok"}]',
        })
    )

    -- Keep the order of the board for two comments with the same stamp
    backend.listed[1].at = backend.listed[2].at
    backend.listed[1], backend.listed[2] = backend.listed[2], backend.listed[1]
    local entries = json.decode(board.run("notes", { "cccccccc", "--json" }, backend).output)
    eq({ entries[1].id, entries[2].id }, { COMMENT_2, COMMENT_1 })

    -- Keep a comment with an earlier stamp last when the board returned it last
    local early = "cccccccc-3333-4333-8333-333333333333"
    backend.listed[3] = { id = early, who = "worker", at = "2026-10-26T08:00:00Z", body = "old" }
    entries = json.decode(board.run("notes", { "cccccccc", "--json" }, backend).output)
    eq({ entries[1].id, entries[2].id, entries[3].id }, { COMMENT_2, COMMENT_1, early })
end)

test("notes --json prints a check record and a CRLF body exactly as stored", function()
    -- Store a record with the fields the text views drop
    local rows = {
        {
            run_id = "8cb600",
            run = "dev --remote test",
            result = "pass",
            code = 0,
            tail = "",
            ran = { "tests/lua/a_test.luau", "tests/lua/b_test.luau" },
            tree = "abc123",
        },
        { run_id = "-", run = "dev --remote lint", result = "fail", code = 1, tail = "" },
    }
    local record = check.record({ commit = "aa11", change = "chg" }, rows, false)
    local crlf = "one\r\n\r\ntwo\r\n\r\n\r\n"
    local cards = sample()
    cards[3].checks = { "dev --remote test", "dev --remote lint" }
    local backend = fake(cards)
    backend.listed = {
        { id = COMMENT_1, who = "worker", at = "2026-10-27T09:30:12Z", body = record },
        { id = COMMENT_2, who = "worker", at = "2026-10-27T09:31:12Z", body = crlf },
    }

    -- Check the text view adds the row commands to this record
    local text = board.run("notes", { "cccccccc" }, backend).output
    ok(text:find("dev --remote lint", 1, true), text)

    -- Read both bodies back whole
    local entries = json.decode(board.run("notes", { "cccccccc", "--json" }, backend).output)
    eq(entries[1].body, record)
    eq(entries[2].body, crlf)

    -- Parse the record back with its ran and tree fields
    local parsed = check.parse(entries[1].body)
    eq(parsed.rows[1].ran, rows[1].ran)
    eq(parsed.rows[1].tree, "abc123")
    eq(parsed.sum, check.fingerprint({ "dev --remote test", "dev --remote lint" }))
end)

test(
    "notes --json prints a stored body in place of the split body when a board keeps both",
    function()
        -- Give a comment a split body and the text the board stored
        local backend = fake(sample())
        backend.listed = {
            {
                id = COMMENT_1,
                who = "worker",
                actor = "agent",
                at = "2026-10-27T09:30:12Z",
                body = "text",
                stored = "text\n\ndev-agent: dev/runner/aaaaaaaa",
            },
        }

        -- Print the stored text
        local entries = json.decode(board.run("notes", { "cccccccc", "--json" }, backend).output)
        eq(entries[1].body, "text\n\ndev-agent: dev/runner/aaaaaaaa")
        eq(entries[1].actor, "agent")
    end
)

test("notes --json prints an empty array for no comments and fails with the read", function()
    -- Print [] and exit 0 for a card with no comments
    local result = board.run("notes", { "cccccccc", "--json" }, fake(sample()))
    eq(result.output, "[]")
    eq(result.code, nil)

    -- Exit 1 with no JSON when the read fails
    local backend = fake(sample())
    backend.listed_error = "boom"
    result = board.run("notes", { "cccccccc", "--json" }, backend)
    eq(result.code, 1)
    eq(result.output, nil)
end)

test("note --board puts the note on the crossboard card's board", function()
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

test("board note reads its text from a file and keeps it whole", function()
    -- Post a file that holds newlines, a backtick, quotes, a backslash and a leading dash
    local root, home, id = local_board()
    local out, code = dev(root, home, { "board", "note", id, "--file", note_file(NOTE_TEXT) })
    eq(code, 0, out)
    eq(out, "noted " .. id .. "\n")
    eq(stored_comments(home)[1].body, NOTE_KEPT)

    -- Post a file whose whole text is a flag-like word
    out, code = dev(root, home, { "board", "note", id, "--file", note_file("--as") })
    eq(code, 0, out)
    eq(stored_comments(home)[2].body, "--as")

    -- Refuse a file given beside words, a missing file and an empty file
    out, code = dev(root, home, { "board", "note", id, "--file", note_file("x"), "more" })
    eq(code, 2)
    out, code = dev(root, home, { "board", "note", id, "--file", "/no/such/note.txt" })
    eq(code, 2)
    ok(out:find("Cannot read /no/such/note.txt", 1, true), out)
    out, code = dev(root, home, { "board", "note", id, "--file", note_file("\n\n") })
    eq(code, 2)
    ok(out:find("holds no text", 1, true), out)
    eq(#stored_comments(home), 2)
end)

test("board note --file takes the equals form and keeps the kind and the role", function()
    -- Post a file with the equals form, a kind and a role
    local root, home, id = local_board()
    local path = note_file(NOTE_TEXT)
    local out, code = dev(
        root,
        home,
        { "board", "note", id, "--kind", "decision", "--as", "reviewer", "--file=" .. path }
    )
    eq(code, 0, out)
    eq(stored_comments(home)[1].body, NOTE_KEPT)

    -- See the listing show the kind and the role
    out = dev(root, home, { "board", "notes", id })
    ok(out:find("decision", 1, true) and out:find("reviewer", 1, true), out)

    -- Refuse a delete that comes with a file
    local comment = stored_comments(home)[1].id:sub(1, 8)
    out, code = dev(root, home, { "board", "note", id, "--delete", comment, "--file", path })
    eq(code, 2, out)
    eq(#stored_comments(home), 1)
end)

test("board note --file still refuses a reserved prefix and mostly ids", function()
    -- Refuse a file whose text starts with a record prefix
    local root, home, id = local_board()
    local out, code =
        dev(root, home, { "board", "note", id, "--file", note_file("dev-check: commit=abc") })
    eq(code, 1, out)

    -- Refuse a file that holds only ids and paths
    out, code = dev(root, home, {
        "board",
        "note",
        id,
        "--file",
        note_file("a/b.lua 2af0e003 c/d.md e/f.md 3bf0e004 g/h.md"),
    })
    eq(code, 2, out)
    eq(#stored_comments(home), 0)
end)

test("board note --edit takes its new text from a file", function()
    -- Post a note and replace it from a file
    local root, home, id = local_board()
    dev(root, home, { "board", "note", id, "first thought" })
    local comment = stored_comments(home)[1].id:sub(1, 8)
    local out, code =
        dev(root, home, { "board", "note", id, "--edit", comment, "--file", note_file(NOTE_TEXT) })
    eq(code, 0, out)
    eq(out, "edited " .. id .. " " .. comment .. "\n")
    eq(stored_comments(home)[1].body, NOTE_KEPT)

    -- Refuse a reserved prefix in the new text
    out, code = dev(root, home, {
        "board",
        "note",
        id,
        "--edit",
        comment,
        "--file",
        note_file("dev-check: x"),
    })
    eq(code, 1, out)
    eq(stored_comments(home)[1].body, NOTE_KEPT)
end)

test("a queued note holds the file's text and not its path", function()
    -- Take Pomb down and post a note from a file
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    local id = board_support.POMB_ID_A:sub(1, 8)
    local path = note_file(NOTE_TEXT)
    local out = pomb_dev(root, home, { "board", "note", id, "--file", path })
    eq(out, "queued: Pomb unreachable, will sync\n")

    -- Read the queue back and see it holds the text after a double dash
    local entries = assert(json.decode(assert(fs.read(queue_path(home)))))
    eq(entries[1].sub, "note")
    eq(entries[1].args, { id, "--", NOTE_KEPT })
end)
