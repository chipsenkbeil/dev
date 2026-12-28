--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local core = require("@dev/board/core")
local ACTOR, KIND = core.ACTOR, core.NoteKind
local json = require("@dev/json")
local support = require("./support")
local board_support = require("./board_support")
local fake, aged = board_support.fake, board_support.aged

local MUSE = "aaaaaaa1-1111-4111-8111-111111111111"
local OTHER = "bbbbbbb2-2222-4222-8222-222222222222"
local HUMAN = "ccccccc3-3333-4333-8333-333333333333"
local REPLY = "ddddddd4-4444-4444-8444-444444444444"

local function said(id, body, who)
    return {
        id = id,
        body = body,
        actor = who.actor or ACTOR.AGENT,
        kind = who.kind,
        at = "2026-01-01T00:00:00Z",
    }
end

local function fake_board(name, columns, replies)
    local days = {}
    for i = 1, #columns do
        days[i] = 1
    end
    local cards, times = aged(columns, days)
    local backend = fake(cards, times)
    function backend:describe()
        return "pomb " .. name
    end
    function backend:comments(id)
        for i, card in ipairs(cards) do
            if card.id == id then
                return replies[i] or {}
            end
        end
        return {}
    end
    return backend, cards
end

local function lines_of(output)
    local rows = {}
    for line in output:gmatch("[^\n]+") do
        local row = {}
        for word in line:gmatch("%S+") do
            row[#row + 1] = word
        end
        rows[#rows + 1] = row
    end
    return rows
end

-- A muse review no later comment names is listed, and one a later comment names by prefix is not
test("unanswered lists a muse-review comment and leaves out one a later comment names", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.VERIFY }, {
        { said(MUSE, "Finding on line 3", { kind = "muse-review" }) },
        {
            said(OTHER, "Finding on line 9", { kind = "muse-review" }),
            said(REPLY, "Fixed the point of bbbbbbb2 in the next commit", {}),
        },
    })
    local result = board.run("unanswered", {}, backend)
    eq(result.output, "fake  00000001  Review  aaaaaaa1")
end)

-- Only the comment nothing names is listed when a card holds two outside comments
test("unanswered lists the ids of the unanswered comments of a card", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        {
            said(MUSE, "First", { kind = "muse-review" }),
            said(OTHER, "Second", { kind = "muse-review" }),
            said(REPLY, "Answered aaaaaaa1 in the commit", {}),
        },
    })

    eq(board.run("unanswered", {}, backend).output, "fake  00000001  Review  bbbbbbb2")
end)

-- The id counts anywhere in the whole body of a later comment, not only on its first line
test("unanswered finds the id on a later line of a multi-line reply", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        {
            said(MUSE, "Finding", { kind = "muse-review" }),
            said(REPLY, "Fixed the points.\n\nDetails\nAnswers AAAAAAA1 in full.", {}),
        },
    })

    eq(board.run("unanswered", {}, backend).output, "No unanswered comments.")
end)

-- A comment cannot answer itself, and a reply before the comment answers nothing
test("unanswered counts only a later comment as an answer", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        {
            said(REPLY, "Early mention of aaaaaaa1", {}),
            said(MUSE, "Finding that quotes aaaaaaa1", { kind = "muse-review" }),
        },
    })

    eq(board.run("unanswered", {}, backend).output, "fake  00000001  Review  aaaaaaa1")
end)

-- A human comment is outside, and the comments dev writes itself are not
test("unanswered counts a human account but not a dev-written comment", function()
    local backend = fake_board("fake", {
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.VERIFY,
    }, {
        { said(HUMAN, "Why this order?", { actor = ACTOR.HUMAN }) },
        { said(OTHER, "dev-claim: by=dev/implementer/x", { kind = ACTOR.AGENT }) },
        {
            said(MUSE, "Built it", { kind = KIND.STATUS }),
            said(REPLY, "Chose option two", { kind = KIND.DECISION }),
            said(HUMAN, "Done", { kind = KIND.DONE }),
            said(OTHER, "Stuck", { kind = KIND.BLOCKED }),
            said(REPLY, "Which one?", { kind = KIND.QUESTION }),
        },
        { said(MUSE, "A note with no kind", {}) },
    })

    eq(board.run("unanswered", {}, backend).output, "fake  00000001  Ready  ccccccc3")
end)

-- A card in a finished column is listed like any other
test("unanswered lists a card in a finished column", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE }, {
        { said(MUSE, "Late finding", { kind = "muse-review" }) },
        { said(HUMAN, "Late question", { actor = ACTOR.HUMAN }) },
    })

    eq(lines_of(board.run("unanswered", {}, backend).output), {
        { "fake", "00000001", "Done", "aaaaaaa1" },
        { "fake", "00000002", "Release", "ccccccc3" },
    })
end)

-- Say so when nothing waits
test("unanswered says so when no card holds an unanswered comment", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})

    eq(board.run("unanswered", {}, backend).output, "No unanswered comments.")
end)

-- The other boards are left alone without the flag, and every board the token sees is read with it
test("unanswered --all-boards walks every board and the plain form reads one", function()
    local home = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        { said(MUSE, "Finding", { kind = "muse-review" }) },
    })
    local ci = fake_board("ci", { support.COLUMN_NAME.DONE }, {
        { said(HUMAN, "Question", { actor = ACTOR.HUMAN }) },
    })
    local docs = fake_board("docs", { support.COLUMN_NAME.VERIFY }, {
        { said(OTHER, "Finding", { kind = "muse-review" }) },
    })
    function home:boards()
        return { "fake", "docs", "ci" }
    end
    local opened = {}
    function home:other_board(name)
        opened[#opened + 1] = name
        return ({ ci = ci, docs = docs })[name]
    end

    eq(board.run("unanswered", {}, home).output, "fake  00000001  Review  aaaaaaa1")
    eq(opened, {})
    eq(lines_of(board.run("unanswered", { "--all-boards" }, home).output), {
        { "fake", "00000001", "Review", "aaaaaaa1" },
        { "ci", "00000001", "Done", "ccccccc3" },
        { "docs", "00000001", "Verify", "bbbbbbb2" },
    })
end)

-- A board that cannot be opened is a warning, and the rest still print
test("unanswered --all-boards warns about a board it cannot open", function()
    local home = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        { said(MUSE, "Finding", { kind = "muse-review" }) },
    })
    function home:boards()
        return { "fake", "gone" }
    end
    function home:other_board()
        return nil, "no such board"
    end
    local result = board.run("unanswered", { "--all-boards" }, home)
    eq(result.output, "fake  00000001  Review  aaaaaaa1")
    eq(result.warnings, { "Could not open board gone. no such board" })
end)

-- A board that opens but whose cards cannot be read is a warning, and the home rows still print
test("unanswered --all-boards warns about a board whose cards cannot be read", function()
    local home = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {
        { said(MUSE, "Finding", { kind = "muse-review" }) },
    })
    local broken = fake_board("broken", {}, {})
    function broken:cards()
        return nil, "timed out"
    end
    function home:boards()
        return { "fake", "broken" }
    end
    function home:other_board()
        return broken
    end
    local result = board.run("unanswered", { "--all-boards" }, home)
    eq(result.output, "fake  00000001  Review  aaaaaaa1")
    eq(result.warnings, { "Could not read board broken. timed out" })
end)

-- A dev kind in another case, and an empty kind, are not outside
test("unanswered ignores a dev kind in any case and an empty kind", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.READY }, {
        { said(MUSE, "Built it", { kind = "Status" }) },
        { said(OTHER, "Plain", { kind = "" }) },
    })

    eq(board.run("unanswered", {}, backend).output, "No unanswered comments.")
end)

-- The flag fails when the board names cannot be read
test("unanswered --all-boards fails when the board names cannot be read", function()
    local home = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})
    function home:boards()
        return nil, "Pomb refused"
    end
    local result = board.run("unanswered", { "--all-boards" }, home)
    eq(result.message, "Pomb refused.")
    eq(result.code, 1)
end)

-- A card whose comments cannot be read is a warning
test("unanswered warns about a card whose comments cannot be read", function()
    local backend, cards = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})
    function backend:comments()
        return nil, "timed out"
    end
    local result = board.run("unanswered", {}, backend)
    eq(result.output, "No unanswered comments.")
    eq(result.warnings, { "Could not read the comments of fake " .. cards[1].id .. " Card 1." })
end)

-- The board's own cards failing is a failure
test("unanswered fails when the cards of the board cannot be read", function()
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})
    function backend:cards()
        return nil, "Pomb is down"
    end
    local result = board.run("unanswered", {}, backend)
    eq(result.message, "Pomb is down.")
    eq(result.code, 1)
end)

-- Wrap the reads of a fake board so a test can see which cards and comments it asked for
local function recorded(backend)
    local reads = { lists = {}, comments = {} }
    local list, comments = backend.cards, backend.comments
    function backend:cards(opts)
        reads.lists[#reads.lists + 1] = if opts and opts.summary then "summary" else "full"
        return list(self, opts)
    end
    function backend:comments(id)
        reads.comments[#reads.comments + 1] = id
        return comments(self, id)
    end
    return reads
end

-- A card word reads that card's comments alone and never the board's full card list
test("unanswered with a card word reads only that card", function()
    -- Give two cards a comment each and record the reads
    local backend, cards = fake_board(
        "fake",
        { support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.DONE },
        {
            { said(MUSE, "First", { kind = "muse-review" }) },
            { said(OTHER, "Second", { kind = "muse-review" }) },
        }
    )
    local reads = recorded(backend)

    -- Ask about the second card
    local result = board.run("unanswered", { cards[2].id }, backend)

    -- Expect its row alone, its comments alone and no list
    eq(result.output, "fake  00000002  Done  bbbbbbb2")
    eq(reads.comments, { cards[2].id })
    eq(reads.lists, {})
end)

-- A word that names no card is refused with the lookup's message and reads no comment
test("unanswered refuses a word that names no card", function()
    -- Ask about a word no card starts with
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})
    local reads = recorded(backend)
    local result = board.run("unanswered", { "00000009" }, backend)

    -- Expect the refusal and no comment read
    eq(result.code, 1)
    ok(result.message:find("No card starts with", 1, true), result.message)
    eq(reads.comments, {})
end)

-- The plain form reads the paged list and still counts every column
test("unanswered with no card word reads the summary list", function()
    -- Give a Review and a Done card a comment each and ask about the board
    local backend = fake_board("fake", { support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.DONE }, {
        { said(MUSE, "First", { kind = "muse-review" }) },
        { said(OTHER, "Second", { kind = "muse-review" }) },
    })
    local reads = recorded(backend)
    local result = board.run("unanswered", {}, backend)

    -- Expect both rows from one summary list
    eq(result.output, "fake  00000001  Review  aaaaaaa1\nfake  00000002  Done    bbbbbbb2")
    eq(reads.lists, { "summary" })
end)

-- A card word and --all-boards name two scopes, so it is a usage error
test("unanswered refuses a card word with --all-boards", function()
    local backend, cards = fake_board("fake", { support.COLUMN_NAME.REVIEW }, {})
    local result = board.run("unanswered", { cards[1].id, "--all-boards" }, backend)
    eq(result.code, 2)
    eq(result.message, "A card word and --all-boards cannot go together.")
end)

-- The JSON form holds full ids and one object per card
test("unanswered --json prints the cards with their full ids", function()
    local backend, cards = fake_board("fake", { support.COLUMN_NAME.DONE }, {
        {
            said(MUSE, "Finding", { kind = "muse-review" }),
            said(HUMAN, "Question", { actor = ACTOR.HUMAN }),
        },
    })
    local result = board.run("unanswered", { "--json" }, backend)
    eq(json.decode(result.output), {
        { board = "fake", card = cards[1].id, column = "Done", comments = { MUSE, HUMAN } },
    })
    eq(board.run("unanswered", { "--json" }, fake_board("fake", {}, {})).output, "[]")
end)
