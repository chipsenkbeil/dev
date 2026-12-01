--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local cmd_board = require("@dev/cmd/board")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local BODY_COLUMN = board_support.BODY_COLUMN
local with_comments = board_support.with_comments

testing.test("note refuses a stray flag as the first body word", function()
    -- Refuse a stray flag in place of the body
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "--text", "body" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Refuse a stray flag after a kind
    result = cmd_board.run("note", { "cccccccc", "--kind", "decision", "--text", "x" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("note posts a body that starts with a single dash", function()
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "-", "first", "item" }, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(backend.calls[1], { "note", ID_C, "- first item", {} })
end)

testing.test("note accepts a sentence that holds one id", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "note",
        { "cccccccc", "Card", "2af0e003", "is", "blocked", "on", "the", "hub." },
        backend
    )
    testing.eq(result.output, "noted cccccccc")
end)

testing.test("note accepts a short body of ids and paths", function()
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "a/b.lua", "2af0e003", "c/d.md" }, backend)
    testing.eq(result.output, "noted cccccccc")
end)

testing.test("notes lists each comment with its id prefix, writer, time and first line", function()
    -- List the comments with the first line of each body
    local backend = with_comments()
    local result = cmd_board.run("notes", { "cccccccc" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  first line",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
        }, "\n")
    )

    -- Say so when a card has no comments
    testing.eq(cmd_board.run("notes", { "cccccccc" }, fake(sample())).output, "no comments")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("notes", {}, backend).code, 2)
    testing.eq(cmd_board.run("notes", { "deadbeef" }, backend).code, 1)
end)

testing.test(
    "show indents the rest of a multi-line body under its body, notes keeps one line",
    function()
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
        local result = cmd_board.run("show", { "cccccccc" }, backend)
        testing.eq(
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

        -- Keep one line per comment in the notes listing
        testing.eq(
            cmd_board.run("notes", { "cccccccc" }, backend).output,
            table.concat({
                "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  1. first",
                "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
            }, "\n")
        )
    end
)

testing.test("note --board files the note on the crossboard card's board", function()
    -- Give the board a sibling to write on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Note the sibling's card by naming its board
    local result = cmd_board.run(
        "note",
        { "11111111-a", "--board", "ci", "--kind", "decision", "ok" },
        backend
    )

    -- Write the note on the sibling and leave this board alone
    testing.eq(result.output, "noted 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[1], { "note", ID_A, "ok", { kind = "decision" } })
end)

testing.test("show --board prints the crossboard card from the named board", function()
    -- Give the board a sibling whose card has another name
    local backend = fake(sample())
    local far = sample()
    far[1].name = "Far card"
    local sibling = fake(far)
    backend.sibling = sibling

    -- Show the sibling's card by naming its board
    local result = cmd_board.run("show", { "11111111-a", "--board", "ci" }, backend)

    -- Print the sibling's card and leave this board alone
    testing.eq(result.code, nil)
    testing.ok(result.output:find("Far card", 1, true), result.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[1], { "comments", ID_A })
end)

testing.test("note and show --board refuse a crossboard board that is not there", function()
    -- Refuse a note on a board that is not there
    local backend = fake(sample())
    local result = cmd_board.run("note", { "11111111-a", "--board", "nope", "ok" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a show on a board that is not there
    result = cmd_board.run("show", { "11111111-a", "--board", "nope" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a board flag with no value and look nothing more up
    result = cmd_board.run("show", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 2)
end)

testing.test("note --board edits and deletes a comment on the named board", function()
    local backend = fake(sample())
    local sibling = with_comments()
    backend.sibling = sibling
    local result = cmd_board.run(
        "note",
        { "11111111-a", "--board", "ci", "--edit", "bbbbbbbb", "fixed", "it" },
        backend
    )
    testing.eq(result.code, nil)
    testing.eq(result.output, "edited 11111111 bbbbbbbb")
    testing.eq(sibling.calls[2], { "edit_note", ID_A, COMMENT_2, "fixed it" })
    result =
        cmd_board.run("note", { "11111111-a", "--board", "ci", "--delete", "aaaaaaaa-1" }, backend)
    testing.eq(result.output, "deleted 11111111 aaaaaaaa")
    testing.eq(sibling.calls[4], { "delete_note", ID_A, COMMENT_1 })
    testing.eq(backend.calls, { { "other_board", "ci" }, { "other_board", "ci" } })
end)

testing.test("note --kind question names dev board ask", function()
    -- Count the calls before any note
    local backend = fake(sample())
    local count = #backend.calls

    -- Refuse a question note in either case and name the ask command
    for _, args in ipairs({
        { "cccccccc", "--kind", "question", "Which way?" },
        { "cccccccc", "--kind", "Question", "Which way?" },
    }) do
        local result = cmd_board.run("note", args, backend)
        testing.eq(result.code, 2)
        testing.ok(
            result.message:find(
                "dev board ask CARD --question TEXT --choice COLUMN=LABEL --recommend N --why TEXT",
                1,
                true
            ),
            result.message
        )
    end

    -- Send nothing
    testing.eq(#backend.calls, count)
end)

testing.test("note sends a lowercase kind and a trimmed role, and refuses a bad one", function()
    -- Send a lowercase kind and a trimmed role
    local backend = fake(sample())
    local args = { "cccccccc", "--kind", "Decision", "--as", " reviewer ", "go", "ahead" }
    local result = cmd_board.run("note", args, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(
        backend.calls[1],
        { "note", ID_C, "go ahead", { kind = "decision", author = "reviewer" } }
    )

    -- Send a role without a kind
    result = cmd_board.run("note", { "cccccccc", "--as", "planner", "text" }, backend)
    testing.eq(backend.calls[2], { "note", ID_C, "text", { author = "planner" } })

    -- Refuse a bad kind or role and send nothing
    local count = #backend.calls
    for _, bad in ipairs({
        { "cccccccc", "--kind", "chatter", "text" },
        { "cccccccc", "--kind" },
        { "cccccccc", "--as", "   ", "text" },
        { "cccccccc", "--as", string.rep("x", 81), "text" },
        { "cccccccc", "--as", "a\nb", "text" },
    }) do
        testing.eq(cmd_board.run("note", bad, backend).code, 2)
    end
    testing.eq(#backend.calls, count)

    -- Keep a flag-like word inside the body
    result = cmd_board.run("note", { "cccccccc", "see", "the", "--as", "flag" }, backend)
    testing.eq(backend.calls[count + 1], { "note", ID_C, "see the --as flag", {} })

    -- Refuse a kind beside --edit
    testing.eq(
        cmd_board.run("note", { "cccccccc", "--kind", "done", "--edit", "bbbbbbbb", "x" }, backend).code,
        2
    )

    -- Accept a role at the length limit
    testing.eq(
        #cmd_board.run("note", { "cccccccc", "--as", string.rep("x", 80), "t" }, backend).output > 0,
        true
    )
end)
