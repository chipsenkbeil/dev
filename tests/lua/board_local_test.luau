--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local dev_os = require("@dev/os")
local runtime = require("@dev/runtime")
local board = require("@dev/board")
local localboard = require("@dev/board/localboard")
local review = require("@dev/board/review")
local store = require("@dev/board/store")
local fs = require("@dev/fs")
local json = require("@dev/json")
local board_support = require("./board_support")
local support = require("./support")

local Column = support.Column
local READY_COLUMN = support.column_id(Column.READY)

local TOKEN = board_support.TOKEN
local ID_A = board_support.POMB_ID_A
local ID_B = board_support.POMB_ID_B
local ID_C = "cccccccc-1111-4ccc-8ccc-cccccccccccc"

local PLANNED = support.READY_DESCRIPTION
local JUDGED = "done (reviewer judgement)"
local CHECKED = "done (check: dev test)"
local YELLOW_ID = board_support.YELLOW_ID
local BLUE_ID = board_support.BLUE_ID

local SERVERS = board_support.SERVERS
local EXPORT = board_support.EXPORT
local DETAIL = board_support.DETAIL
local setup = board_support.setup
local env_of = board_support.env_of
local run_dev = board_support.dev

---Run dev, filing a card into Ready as a planner, the role that may.
---@param root the project root
---@param home the home directory
---@param args the command line after `dev`
---@param extra variables to add to the environment
---@return the output
---@return the exit code
local function dev(root, home, args, extra)
    if args[1] == "board" and args[2] == "add" and table.find(args, Column.READY) then
        extra = extra or { DEV_AGENT = "dotfiles/planner" }
    end
    return run_dev(root, home, args, extra)
end
local sync = board_support.sync
local sent_bodies = board_support.sent_bodies
local pomb = board_support.pomb
local pomb_dev = board_support.pomb_dev
local queue_path = board_support.queue_path
local calls = board_support.calls

local LOCAL_PROJECT = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
}, "\n")

local function local_board(project)
    local root, home = setup(project or LOCAL_PROJECT)
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    local tracked = root .. "/.dev/board.json"
    support.drop_turn_card(fs.exists(tracked) and tracked or support.board_file(home, "mine"))
    return root, home
end

local function file_of(home)
    return support.board_file(home, "mine")
end

local function document(path)
    return assert(json.decode(assert(fs.read(path))))
end

local function prefix_of(out)
    return assert(out:match("added (%x+)"), out)
end

local function hold_for_owner(home, id)
    local doc = document(file_of(home))
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            card.labels = { board.NEEDS_HUMAN }
            assert(fs.write(file_of(home), assert(json.encode(doc))))
            return
        end
    end
    error("no card " .. id)
end

local function tick_first(root, home, id)
    local out, code =
        dev(root, home, { "board", "outcome", id, "--tick", "1", "--as", "r/reviewer" })
    ok(code == 0, out)
end

local function add_outcomes(root, home, id)
    for number = 1, 3 do
        local text = if number < 3 then CHECKED else JUDGED
        local out, code = dev(root, home, { "board", "outcome", id, text })
        ok(code == 0, out)
    end
end

local function tick_all(root, home, id)
    for number = 1, 3 do
        local out, code = dev(
            root,
            home,
            { "board", "outcome", id, "--tick", tostring(number), "--as", "r/reviewer" }
        )
        ok(code == 0, out)
    end
end

local function mode(path)
    return string.format("%o", bit32.band(assert(fs.stat(path)).mode, 511))
end

test("init lays out the nine columns and the palette and is idempotent", function()
    -- Init a fresh local board and expect every column added
    local root, home = setup(LOCAL_PROJECT)
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    ok(out:find("created board mine with no template", 1, true), out)
    for _, column in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    }) do
        ok(out:find("added column " .. column, 1, true), out)
    end
    ok(out:find('named yellow "1 Pomodoro"', 1, true), out)
    ok(out:find('named white "Unsized"', 1, true), out)
    ok(out:find("made white the default colour", 1, true), out)

    -- Read the stored columns back in order
    local doc = document(file_of(home))
    local names = {}
    for _, column in ipairs(doc.columns) do
        names[#names + 1] = column.name
    end
    eq(names, {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    })
    eq(doc.columns[9].is_done, true)

    -- Read the stored palette back in order
    local labels = {}
    for _, color in ipairs(doc.colors) do
        labels[#labels + 1] = color.value .. "=" .. color.label
    end
    eq(labels, {
        "yellow=1 Pomodoro",
        "green=2 Pomodori",
        "blue=3 Pomodori",
        "red=>3 Pomodori",
        "white=Unsized",
    })

    -- Init again and expect nothing changed
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    eq(out, "Board mine already follows the standard. Nothing changed.\n")
end)

test("init renames a local In Review column to Review and keeps its card", function()
    -- Park a card in a column named In Review
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "add", "Held", "--column", Column.ICEBOX })
    eq(code, 0, out)
    local doc = document(file_of(home))
    local review
    for _, column in ipairs(doc.columns) do
        if column.name == support.COLUMN_NAME.REVIEW then
            review = column
        end
    end
    local id = review.id
    review.name = support.COLUMN_NAME.IN_REVIEW
    doc.cards[1].column_id = id
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Run init to rename the column
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)

    -- Check the column keeps its id and the card stays in it
    doc = document(file_of(home))
    local renamed
    for _, column in ipairs(doc.columns) do
        if column.id == id then
            renamed = column
        end
    end
    eq(renamed.name, support.COLUMN_NAME.REVIEW)
    eq(doc.cards[1].column_id, id)

    -- Run init again and expect no change
    local first = assert(fs.read(file_of(home)))
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    eq(out, "Board mine already follows the standard. Nothing changed.\n")
    eq(assert(fs.read(file_of(home))), first)
end)

test("a local init makes one landing turn card and a second init adds none", function()
    -- Run init on a new local board
    local root, home = setup(LOCAL_PROJECT)
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)

    -- Count the landing turn cards in the board file
    local function turn_cards()
        local found = 0
        for _, card in ipairs(document(file_of(home)).cards) do
            found = found + (card.name == board.TURN_NAME and 1 or 0)
        end
        return found
    end
    eq(turn_cards(), 1)

    -- Run init again and expect still one turn card
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    eq(turn_cards(), 1)
end)

test("the board file is private and writes leave no temporary file", function()
    local root, home = local_board()
    dev(root, home, {
        "board",
        "add",
        "One",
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
    eq(mode(file_of(home)), "600")
    eq(mode(home .. "/state/dev/boards"), "700")
    local names = fs.list(home .. "/state/dev/boards")
    eq(names, { "mine.json", "mine.json.lock" })
end)

test("show and note refuse a crossboard --board on a local board", function()
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "show", "11111111", "--board", "other" })
    eq(code, 1, out)
    eq(out, "A local board links only its own cards, so other is not reachable.\n")
    out, code = dev(root, home, { "board", "note", "11111111", "--board", "other", "text" })
    eq(code, 1, out)
    eq(out, "A local board links only its own cards, so other is not reachable.\n")
end)

test("edit --board reaches the dispatcher and a local board refuses it", function()
    local root, home = local_board()
    assert(fs.write(root .. "/plan.md", table.concat({ "## Problem", "from a file", "" }, "\n")))
    local out, code = dev(
        root,
        home,
        { "board", "edit", "11111111", "--board", "other", "--file", root .. "/plan.md" }
    )
    eq(code, 1, out)
    eq(out, "A local board links only its own cards, so other is not reachable.\n")
end)

test("move to board on a local board names Pomb and refuses", function()
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Write docs",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })
    eq(code, 0, out)
    local id = prefix_of(out)
    out, code = dev(root, home, { "board", "move", id, Column.READY, "--to-board", "other" })
    eq(code, 1, out)
    eq(out, "A local board cannot move a card to other. Moving between boards needs Pomb.\n")
end)

test("boards and columns answer for a local board's own name only", function()
    -- List the boards and expect only this one
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "boards" })
    eq(code, 0, out)
    eq(out, "mine\n")

    -- List the columns by default and by the board's own name
    local columns = table.concat({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        "Done (done)",
        "",
    }, "\n")
    out, code = dev(root, home, { "board", "columns" })
    eq(code, 0, out)
    eq(out, columns)
    out, code = dev(root, home, { "board", "columns", "mine" })
    eq(code, 0, out)
    eq(out, columns)

    -- Refuse another board and a stray argument
    out, code = dev(root, home, { "board", "columns", "other" })
    eq(code, 1, out)
    eq(out, "A local board knows only its own columns, so other is not reachable.\n")
    out, code = dev(root, home, { "board", "columns", "mine", "extra" })
    eq(code, 2, out)
    out, code = dev(root, home, { "board", "boards", "extra" })
    eq(code, 2, out)
end)

test("add, ls, next, move, size and label work on a local board", function()
    -- Add a ready card with a size and labels
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Write docs",
        "--column",
        Column.READY,
        "--size",
        "2",
        "--label",
        "docs",
        "--label",
        "needs:lead",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })
    eq(code, 0, out)
    local a = prefix_of(out)
    ok(out:find(support.COLUMN_NAME.READY, 1, true), out)

    -- Add a second card to the backlog
    out = dev(root, home, {
        "board",
        "add",
        "Second",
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
    local b = prefix_of(out)

    -- List the cards, then filter by size and label
    out = dev(root, home, { "board", "ls" })
    eq(
        out,
        table.concat({
            b .. "  Backlog  1 Pomodoro  -                0/1  Second",
            a .. "  Ready    2 Pomodori  docs,needs:lead  0/3  Write docs",
            "",
        }, "\n")
    )
    out = dev(root, home, { "board", "ls", "--size", "3+" })
    eq(out, "No cards.\n")
    out = dev(root, home, { "board", "ls", "--label", "docs" })
    ok(out:find("Write docs", 1, true), out)

    -- Offer the next ready card, then move it out of Ready
    out = dev(root, home, { "board", "next" })
    eq(out, a .. "  Ready  2 Pomodori  docs,needs:lead  Write docs  0 comments, 0 the owner's\n")
    out = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, a)
    eq(out, "moved " .. a .. " to Review\n")
    out = dev(root, home, { "board", "next" })
    eq(out, "No ready cards.\n")

    -- Resize one card and relabel the other
    out = dev(root, home, { "board", "size", b, "1" })
    eq(out, "sized " .. b .. " 1\n")
    out = dev(root, home, { "board", "label", a, "+extra", "--remove", "docs" })
    eq(out, "labelled " .. a .. " needs:lead,extra\n")

    -- Finish the first card and expect it in Done
    tick_all(root, home, a)
    out = dev(root, home, { "board", "move", a, Column.DONE })
    out = dev(root, home, { "board", "ls" })
    eq(out, b .. "  Backlog  1 Pomodoro  -  0/1  Second\n")
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find("Done  2 Pomodori", 1, true), out)
end)

test("edit replaces a local card's description from a file or standard input", function()
    -- Add a card with an old description
    local root, home = local_board()
    local a = prefix_of(
        (
            dev(
                root,
                home,
                { "board", "add", "Card", "--column", Column.ICEBOX, "--description", "old" }
            )
        )
    )

    -- Replace the description from a file
    assert(
        fs.write(root .. "/plan.md", table.concat({ "## Problem", "from a file", "", "" }, "\n"))
    )
    local out, code = dev(root, home, { "board", "edit", a, "--file", root .. "/plan.md" })
    eq(code, 0, out)
    eq(out, "edited " .. a .. "\n")
    eq(document(file_of(home)).cards[1].description, "## Problem\nfrom a file")

    -- Replace it again from standard input
    out, code = support.dev(
        root,
        { "board", "edit", a },
        { env = env_of(home), input = "from standard input\n" }
    )
    eq(code, 0, out)
    out = dev(root, home, { "board", "show", a })
    eq(out, a .. "  Icebox  Unsized  -  Card\n\nfrom standard input\n\nno comments\n")
end)

test("stale does not mark a local needs:human card that only an agent has commented on", function()
    -- Hold a card for the owner
    local root, home = local_board()
    local a = prefix_of((dev(root, home, { "board", "add", "First", "--column", Column.ICEBOX })))
    hold_for_owner(home, a)

    -- Comment on it as an agent
    local out, code = dev(root, home, { "board", "note", a, "still open" })
    eq(code, 0, out)

    -- Expect the stale report to leave it unanswered
    out = dev(root, home, { "board", "stale" })
    ok(out:find("for the owner (needs:human):", 1, true), out)
    ok(not out:find("answered", 1, true), out)
end)

test("stale marks a local needs:human card whose newest comment is the owner's", function()
    -- Hold a card for the owner
    local root, home = local_board()
    local a = prefix_of((dev(root, home, { "board", "add", "First", "--column", Column.ICEBOX })))
    hold_for_owner(home, a)

    -- Comment on it as an agent
    local out, code = dev(root, home, { "board", "note", a, "which way" })
    eq(code, 0, out)

    -- Rewrite that comment as the owner's
    local doc = document(file_of(home))
    doc.cards[1].comments[1].who = "human"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect the stale report to list the card as answered
    out = dev(root, home, { "board", "stale" })
    ok(out:find("(answered, waiting for your move)", 1, true), out)
end)

test("stale lists a local card the owner moved out of Blocked", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Moved",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Leave the owner's label on it from long ago
    local doc = document(file_of(home))
    doc.cards[1].labels = { board.NEEDS_HUMAN }
    doc.cards[1].entered_at = "2020-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect the stale report to list it as moved by the owner
    local out = dev(root, home, { "board", "stale" })
    ok(out:find("moved by the owner, remove needs:human:", 1, true), out)
    ok(out:find(a .. "  Ready  ", 1, true), out)
end)

test("answer posts the quote and frees a local needs:human card", function()
    -- Hold a card for the owner
    local root, home = local_board()
    local a = prefix_of((dev(root, home, { "board", "add", "First", "--column", Column.ICEBOX })))
    hold_for_owner(home, a)

    -- Answer it with a choice and a quote
    local out, code = dev(root, home, {
        "board",
        "answer",
        a,
        "--choice",
        "2",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--unchanged",
        "the description stands",
    })
    eq(code, 0, out)
    eq(
        out,
        "answered "
            .. a
            .. " with choice 2. The card stays in "
            .. support.COLUMN_NAME.ICEBOX
            .. ". Move it with: dev board move "
            .. a
            .. " COLUMN\nreason posted as a decision note\n"
    )

    -- Expect the answer recorded and the hold freed
    out = dev(root, home, { "board", "show", a })
    ok(out:find("Owner's answer: choice 2, quote: go ahead", 1, true), out)
    ok(not out:find("needs:human", 1, true), out)

    -- Expect notes to show the recorded choice and quote on a local board too
    out = dev(root, home, { "board", "notes", a })
    ok(out:find("choice 2, quote: go ahead", 1, true), out)

    -- Expect the reason posted as a decision note beside the answer
    ok(out:find("the description stands", 1, true), out)

    -- Refuse a second answer
    out, code = dev(root, home, {
        "board",
        "answer",
        a,
        "--choice",
        "2",
        "--via",
        "typed",
        "--quote",
        "again",
        "--unchanged",
        "stands",
    })
    eq(code, 1, out)
end)

test("answer --other records the other text in a local decision note", function()
    -- Hold a card for the owner
    local root, home = local_board()
    local a = prefix_of((dev(root, home, { "board", "add", "First", "--column", Column.ICEBOX })))
    hold_for_owner(home, a)

    -- Answer it with other text and a quote
    local file = support.tempdir() .. "/next.md"
    assert(fs.write(file, table.concat({ "## Problem", "The answer settled it.", "" }, "\n")))
    local out, code = dev(root, home, {
        "board",
        "answer",
        a,
        "--other",
        "see b1f24406",
        "--via",
        "typed",
        "--quote",
        "go ahead",
        "--file",
        file,
    })
    eq(code, 0, out)
    eq(
        out,
        "answered "
            .. a
            .. " with other text. The card stays in "
            .. support.COLUMN_NAME.ICEBOX
            .. ". Move it with: dev board move "
            .. a
            .. " COLUMN\ndescription written\n"
    )

    -- Expect the file to be the card's description
    ok(dev(root, home, { "board", "show", a }):find("The answer settled it.", 1, true))

    -- Expect the other text and quote in the note
    out = dev(root, home, { "board", "notes", a })
    ok(out:find("Owner's answer: other: see b1f24406, quote: go ahead", 1, true), out)
end)

test("next --column backlog skips a needs:human card", function()
    -- Add two cards and hold the first for the owner
    local root, home = local_board()
    local a = prefix_of((dev(root, home, { "board", "add", "First", "--column", Column.ICEBOX })))
    local b = prefix_of((dev(root, home, { "board", "add", "Second", "--column", Column.ICEBOX })))
    hold_for_owner(home, a)

    -- Expect next to skip the held card
    local out, code = dev(root, home, { "board", "next", "--column", Column.ICEBOX })
    eq(code, 0, out)
    ok(out:find(b, 1, true) and not out:find(a, 1, true), out)

    -- Expect nothing offered from Backlog
    out = dev(root, home, { "board", "next", "--column", Column.BACKLOG })
    eq(out, "No cards in Backlog.\n")
end)

test("next --column icebox never offers the landing turn card", function()
    -- Add a card named like the landing turn card
    local root, home = local_board()
    dev(root, home, { "board", "add", "landing turn", "--column", Column.ICEBOX })

    -- Expect next to offer nothing
    local out = dev(root, home, { "board", "next", "--column", Column.ICEBOX })
    eq(out, "No cards in Icebox.\n")

    -- Add a real card and expect it alone is offered
    local other =
        prefix_of((dev(root, home, { "board", "add", "Other", "--column", Column.ICEBOX })))
    out = dev(root, home, { "board", "next", "--column", Column.ICEBOX })
    ok(out:find(other, 1, true) and not out:find("landing turn", 1, true), out)
end)

test("next --column blocked returns the top unclaimed needs:lead card only", function()
    -- Define a helper that adds a card to Blocked
    local root, home = local_board()
    local function blocked(name, label)
        local out, code = dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.BLOCKED,
            "--size",
            "1",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--done-when",
            "a",
            "--label",
            label,
        })
        eq(code, 0, out)
        return prefix_of(out)
    end

    -- Add one card per label
    blocked("Plain", "docs")
    blocked("Human", "needs:human")
    local claimed = blocked("Claimed", "needs:lead")
    local free = blocked("Free", "needs:lead")

    -- Claim one needs:lead card
    local out, code = dev(root, home, { "board", "take", claimed })
    eq(code, 0, out)

    -- Expect next to name the free needs:lead card
    out, code = dev(root, home, { "board", "next", "--column", Column.BLOCKED })
    eq(code, 0, out)
    ok(out:find(free, 1, true) and out:find("Free", 1, true), out)

    -- Hold the free card and expect nothing offered
    hold_for_owner(home, free)
    out = dev(root, home, { "board", "next", "--column", Column.BLOCKED })
    eq(out, "No cards in Blocked.\n")
end)

test("next --column verify and review skip a claimed card", function()
    local root, home = local_board()
    for _, column in ipairs({ Column.VERIFY, Column.REVIEW }) do
        -- Put a claimed and an unclaimed card in the stage column
        local function staged(name)
            local out, code = dev(root, home, {
                "board",
                "add",
                name,
                "--column",
                column,
                "--size",
                "1",
                "--problem",
                "x",
                "--change",
                "x",
                "--out-of-scope",
                "y",
                "--done-when",
                "a",
                "--checks",
                "dev test",
            })
            eq(code, 0, out)
            return prefix_of(out)
        end
        local claimed = staged("Claimed " .. column)
        local free = staged("Free " .. column)
        local out, code = dev(root, home, { "board", "take", claimed })
        eq(code, 0, out)

        -- Expect next to name only the unclaimed card
        out, code = dev(root, home, { "board", "next", "--column", column })
        eq(code, 0, out)
        ok(out:find(free, 1, true) and out:find("Free " .. column, 1, true), out)
        eq(out:find(claimed, 1, true), nil)

        -- Claim the last one and expect the column to read as empty
        out, code = dev(root, home, { "board", "take", free })
        eq(code, 0, out)
        out = dev(root, home, { "board", "next", "--column", column })
        eq(out, "No cards in " .. support.COLUMN_NAME[column:upper()] .. ".\n")
    end
end)

test("rename sets a local card's title and refuses a blank one", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Rename it
    local out, code = dev(root, home, { "board", "rename", a, "Better title" })
    eq(code, 0, out)
    eq(out, "renamed " .. a .. "\n")
    eq(document(file_of(home)).cards[1].name, "Better title")

    -- Refuse a blank title
    out, code = dev(root, home, { "board", "rename", a, " " })
    eq(code, 2, out)
    eq(document(file_of(home)).cards[1].name, "Better title")
end)

test("next --column backlog and icebox skip a claimed card", function()
    local root, home = local_board()
    for _, column in ipairs({ Column.BACKLOG, Column.ICEBOX }) do
        -- Define a helper that adds a planned card to the column
        local function planned(name)
            local out, code = dev(root, home, {
                "board",
                "add",
                name,
                "--column",
                column,
                "--size",
                "1",
                "--problem",
                "x",
                "--change",
                "x",
                "--out-of-scope",
                "y",
                "--done-when",
                CHECKED,
                "--done-when",
                CHECKED,
                "--done-when",
                JUDGED,
                "--checks",
                "dev test",
            })
            eq(code, 0, out)
            return prefix_of(out)
        end

        -- Add a claimed and an unclaimed card
        local claimed = planned("Claimed " .. column)
        local free = planned("Free " .. column)
        local out, code = dev(root, home, { "board", "take", claimed })
        eq(code, 0, out)

        -- Expect next to name only the unclaimed card
        out, code = dev(root, home, { "board", "next", "--column", column })
        eq(code, 0, out)
        ok(out:find(free, 1, true) and out:find("Free " .. column, 1, true), out)
        eq(out:find(claimed, 1, true), nil)
    end
end)

test("discard notes the reason, labels the card and moves it to Done", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Discard it with a reason
    local out, code = dev(root, home, { "board", "discard", a, "--reason", "Not needed" })
    eq(code, 0, out)
    eq(out, "discarded " .. a .. "\n")

    -- Expect the reason noted and the card labelled
    local card = document(file_of(home)).cards[1]
    eq(card.comments[1].kind, board.NoteKind.DECISION)
    eq(card.comments[1].body, "Not needed")
    eq(card.labels[1], "discarded")

    -- Expect the card in Done
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find(a, 1, true), out)
end)

test("discard refuses a needs:human card and writes nothing", function()
    -- Add a card in Blocked
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.BLOCKED,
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
    })))

    -- Hold it for the owner
    hold_for_owner(home, a)

    -- Refuse to discard it
    local out, code = dev(root, home, { "board", "discard", a, "--reason", "Dropped" })
    eq(code, 1, out)
    ok(out:find("needs:human", 1, true), out)

    -- Expect nothing written to the card
    local card = document(file_of(home)).cards[1]
    eq(#(card.comments or {}), 0)
    eq(card.labels[1], "needs:human")
end)

test("discard closes an unplanned Icebox card given a reason", function()
    -- Add an unplanned card
    local root, home = local_board()
    local a = prefix_of(
        (
            dev(
                root,
                home,
                { "board", "add", "Card", "--column", Column.ICEBOX, "--description", "keep" }
            )
        )
    )

    -- Discard it with a reason
    local out, code = dev(root, home, { "board", "discard", a, "--reason", "Answered" })
    eq(code, 0, out)
    eq(out, "discarded " .. a .. "\n")

    -- Expect the reason noted and the card labelled
    local card = document(file_of(home)).cards[1]
    eq(card.comments[1].body, "Answered")
    eq(card.labels[1], "discarded")

    -- Expect the card in Done
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find(a, 1, true), out)
end)

test("discard refuses an unplanned Icebox card without a reason and writes nothing", function()
    -- Add an unplanned card
    local root, home = local_board()
    local a = prefix_of(
        (
            dev(
                root,
                home,
                { "board", "add", "Card", "--column", Column.ICEBOX, "--description", "keep" }
            )
        )
    )

    -- Refuse to discard it without a reason
    local out, code = dev(root, home, { "board", "discard", a })
    eq(code, 1, out)
    ok(out:find("is not planned and cannot be discarded", 1, true), out)

    -- Expect nothing written to the card
    local card = document(file_of(home)).cards[1]
    eq(#(card.comments or {}), 0)
    eq(#(card.labels or {}), 0)

    -- Expect the card to stay in Icebox
    out = dev(root, home, { "board", "ls", "--column", Column.ICEBOX })
    ok(out:find(a, 1, true), out)
end)

test("discard refuses an unplanned card outside Icebox even with a reason", function()
    -- Add a card in Backlog
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.BACKLOG,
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
    })))

    -- Give it a description that is no plan
    local doc = document(file_of(home))
    doc.cards[1].description = "keep"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Refuse to discard it even with a reason
    local out, code = dev(root, home, { "board", "discard", a, "--reason", "Dropped" })
    eq(code, 1, out)
    ok(out:find("is not planned and cannot be discarded", 1, true), out)

    -- Expect nothing written and the card to stay in Backlog
    local card = document(file_of(home)).cards[1]
    eq(#(card.comments or {}), 0)
    out = dev(root, home, { "board", "ls", "--column", Column.BACKLOG })
    ok(out:find(a, 1, true), out)
end)

local function sized_icebox(root, home, size)
    local args = { "board", "add", "Card", "--column", Column.ICEBOX, "--description", "keep" }
    if size then
        args[#args + 1] = "--size"
        args[#args + 1] = size
    end
    return prefix_of((dev(root, home, args)))
end

test("move --no-change --reason closes a sized unplanned Icebox card as done", function()
    -- Add a sized Icebox card with no plan
    local root, home = local_board()
    local a = sized_icebox(root, home, "1")

    -- Close it with no change and a reason
    local out, code = dev(
        root,
        home,
        { "board", "move", a, Column.DONE, "--no-change", "--reason", "Done in the other repo" }
    )
    eq(code, 0, out)

    -- Expect the no-change label, no discarded label and the done note
    local card = document(file_of(home)).cards[1]
    eq(card.labels, { "no-change" })
    eq(
        card.comments[1].body,
        "Closed with no change, run by dotfiles/one. "
            .. "The card carries the no-change label. Reason: Done in the other repo"
    )
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find(a, 1, true), out)
end)

test("move --no-change --reason refuses an unsized Icebox card and writes nothing", function()
    -- Add an Icebox card with no size
    local root, home = local_board()
    local a = sized_icebox(root, home)

    -- Refuse the close for the size
    local out, code = dev(
        root,
        home,
        { "board", "move", a, Column.DONE, "--no-change", "--reason", "Done elsewhere" }
    )
    eq(code, 1, out)
    ok(out:find("It lacks a size", 1, true), out)

    -- Expect nothing written and the card in Icebox
    local card = document(file_of(home)).cards[1]
    eq(#(card.comments or {}), 0)
    eq(#(card.labels or {}), 0)
    out = dev(root, home, { "board", "ls", "--column", Column.ICEBOX })
    ok(out:find(a, 1, true), out)
end)

test("move --no-change of an unplanned Icebox card without a reason names --reason", function()
    -- Add a sized Icebox card with no plan
    local root, home = local_board()
    local a = sized_icebox(root, home, "1")

    -- Refuse the close and point at the reason
    local out, code = dev(root, home, { "board", "move", a, Column.DONE, "--no-change" })
    eq(code, 1, out)
    ok(out:find("is not planned and cannot enter Done", 1, true), out)
    ok(out:find("--no-change --reason TEXT", 1, true), out)

    -- Expect nothing written to the card
    local card = document(file_of(home)).cards[1]
    eq(#(card.comments or {}), 0)
    eq(#(card.labels or {}), 0)
end)

test("move to Done waits for every outcome to be ticked, and discard drops an open card", function()
    -- Add a card with one outcome
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
        "First works",
    })))

    -- Expect the move to Done refused while the outcome is unticked
    local out, code = dev(root, home, { "board", "move", a, Column.DONE })
    eq(code, 1, out)
    ok(out:find("1 of 1 outcomes are unticked (1. First works)", 1, true), out)

    -- Tick the outcome and expect the move to go through
    out, code = dev(root, home, { "board", "outcome", a, "--tick", "1", "--as", "r/reviewer" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", a, Column.DONE })
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Done\n")

    -- Add a second card and discard it
    local b = prefix_of((dev(root, home, {
        "board",
        "add",
        "Dropped",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "Never works",
    })))
    out, code = dev(root, home, { "board", "discard", b, "--reason", "Not needed" })
    eq(code, 0, out)
    eq(out, "discarded " .. b .. "\n")

    -- Expect the discarded card in Done
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find(b, 1, true), out)
end)

test("edit refuses empty text, a missing file and an extra word", function()
    -- Add a card with a description
    local root, home = local_board()
    local a = prefix_of(
        (
            dev(
                root,
                home,
                { "board", "add", "Card", "--column", Column.ICEBOX, "--description", "keep" }
            )
        )
    )

    -- Refuse blank standard input
    local out, code = support.dev(
        root,
        { "board", "edit", a },
        { env = env_of(home), input = table.concat({ " ", "", "" }, "\n") }
    )
    eq(code, 2, out)

    -- Refuse a missing file and an extra word
    out, code = dev(root, home, { "board", "edit", a, "--file", root .. "/missing.md" })
    eq(code, 2, out)
    out, code = dev(root, home, { "board", "edit", a, "extra" })
    eq(code, 2, out)

    -- Expect the description unchanged
    eq(document(file_of(home)).cards[1].description, "keep")
end)

test("edit is refused under another process's claim fence", function()
    -- Add a card and take it
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.ICEBOX,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))
    dev(root, home, { "board", "take", a })

    -- Move the claim fence on as another process would
    local doc = document(file_of(home))
    doc.cards[1].claim.fence = 9
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect the edit refused and the description kept
    local out, code = support.dev(
        root,
        { "board", "edit", a },
        { env = env_of(home), input = "new\n" }
    )
    eq(code, 1, out)
    eq(document(file_of(home)).cards[1].description, PLANNED)
end)

test("show prints a local card's description and notes", function()
    -- Add a card with a description
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.ICEBOX,
        "--description",
        "why it matters",
    })))

    -- Show the card with no comments
    local out = dev(root, home, { "board", "show", a })
    eq(out, a .. "  Icebox  Unsized  -  Card\n\nwhy it matters\n\nno comments\n")

    -- Show it again after a note
    dev(root, home, { "board", "note", a, "hello" })
    out = dev(root, home, { "board", "show", a })
    ok(out:find("\n\nwhy it matters\n\n%x+  agent  .-  hello\n$"), out)
end)

test("notes, edit and delete work on a local board and refuse another author's", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Add two notes and read their ids
    local out = dev(root, home, { "board", "note", a, "first", "thought" })
    eq(out, "noted " .. a .. "\n")
    dev(root, home, { "board", "note", a, "second" })
    out = dev(root, home, { "board", "notes", a })
    local first = assert(out:match("^(%x+)"))
    ok(out:find("agent  ", 1, true) and out:find("first thought", 1, true), out)
    local second = assert(out:match("\n(%x+)"))

    -- Edit the first note and delete the second
    out = dev(root, home, { "board", "note", a, "--edit", first, "better", "words" })
    eq(out, "edited " .. a .. " " .. first .. "\n")
    out = dev(root, home, { "board", "note", a, "--delete", second })
    eq(out, "deleted " .. a .. " " .. second .. "\n")
    out = dev(root, home, { "board", "notes", a })
    ok(out:find("better words", 1, true) and not out:find("second", 1, true), out)

    -- Refuse an edit of a comment the owner wrote
    local doc = document(file_of(home))
    doc.cards[1].comments[1].who = "human"
    assert(fs.write(file_of(home), assert(json.encode(doc))))
    out = dev(root, home, { "board", "note", a, "--edit", first, "x" })
    eq(out, "That comment is not yours to change.\n")
end)

test("note --kind and --as are stored on a local comment and notes prints them", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Add a decision note by a role and a plain note
    dev(root, home, { "board", "note", a, "--kind", "decision", "--as", "reviewer", "ship", "it" })
    dev(root, home, { "board", "note", a, "plain" })

    -- Expect notes to print the kind and the role
    local out = dev(root, home, { "board", "notes", a })
    ok(out:find("agent  decision  reviewer  ", 1, true) and out:find("ship it", 1, true), out)
    ok(out:find("agent  agent     -         ", 1, true), out)

    -- Refuse an unknown kind
    out = dev(root, home, { "board", "note", a, "--kind", "chatter", "x" })
    ok(out:find("Unknown kind chatter", 1, true), out)

    -- Edit a note and expect its kind and role kept
    local first = assert(dev(root, home, { "board", "notes", a }):match("^(%x+)"))
    dev(root, home, { "board", "note", a, "--edit", first, "changed" })
    out = dev(root, home, { "board", "notes", a })
    ok(out:find("decision  reviewer  ", 1, true) and out:find("changed", 1, true), out)
end)

test("note refuses an undeclared flag after its text and keeps quoted and dashed words", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Refuse a trailing undeclared flag by name and post nothing
    local out, code = dev(root, home, { "board", "note", a, "some text", "--no-such-flag" })
    eq(code, 2)
    ok(out:find("Unknown flag --no-such-flag.", 1, true), out)
    eq(dev(root, home, { "board", "notes", a }), "no comments\n")

    -- Post a quoted word that holds a flag inside it
    dev(root, home, { "board", "note", a, "see the --as flag" })
    ok(dev(root, home, { "board", "notes", a }):find("see the --as flag", 1, true))

    -- Post words after a literal -- verbatim
    out, code = dev(root, home, { "board", "note", a, "--", "--dashed", "words" })
    eq(code, 0)
    ok(dev(root, home, { "board", "notes", a }):find("--dashed words", 1, true))
end)

test("local time refuses with a message and writes nothing", function()
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))
    local out, code = dev(root, home, { "board", "time", a, "5", "--as", "planner" })
    eq(code, 1, out)
    ok(out:find("A local board holds no time entries.", 1, true), out)
    eq(#document(file_of(home)).cards[1].comments, 0)
end)

test("local time --day refuses with the documented message", function()
    -- Count a day on a local board
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "time", "--day", "2026-11-24" })
    eq(code, 1, out)
    ok(out:find("A local board holds no time entries. Read them on a Pomb board.", 1, true), out)
end)

test("local escalate swaps the label in one write", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
    })))

    -- Park it in Blocked under another needs label
    dev(root, home, { "board", "move", a, Column.BLOCKED })
    dev(root, home, { "board", "label", a, "+docs", "+needs:planner" })

    -- Escalate it with a reason
    local out, code = dev(root, home, { "board", "escalate", a, "pick", "one" })
    eq(code, 0, out)
    eq(out, "escalated " .. a .. " to needs:lead\n")

    -- Expect the label swapped and the reason noted
    local card = document(file_of(home)).cards[1]
    eq(card.labels, { "docs", "needs:lead" })
    eq(#card.comments, 1)
    eq(card.comments[1].kind, board.NoteKind.BLOCKED)
    eq(card.comments[1].body, "pick one")
end)

test("link stores blocked_by, blocks and related on a local board and keeps next honest", function()
    -- Define a helper that adds a ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Add three cards and link them in the three kinds
    local first, second, third = add("First"), add("Second"), add("Third")
    local out, code = dev(root, home, { "board", "link", first, "blocked_by", second })
    eq(out, "linked " .. first .. " blocked_by " .. second .. "\n")
    eq(code, 0)
    eq(dev(root, home, { "board", "link", first, "blocked_by", second }), out)
    out = dev(root, home, { "board", "link", third, "blocks", second })
    eq(out, "linked " .. third .. " blocks " .. second .. "\n")
    out = dev(root, home, { "board", "link", first, "related", third })
    eq(out, "linked " .. first .. " related " .. third .. "\n")

    -- Read the stored links back from each card
    local held = {}
    for _, card in ipairs(document(file_of(home)).cards) do
        held[card.id:sub(1, 8)] = card.links
    end
    eq(#held[first], 2)
    eq(held[first][1].kind, "blocked_by")
    eq(held[first][1].target_id:sub(1, 8), second)
    eq(held[first][2].kind, "related")
    eq(#held[second], 1)
    eq(held[second][1].kind, "blocked_by")
    eq(held[second][1].target_id:sub(1, 8), third)
    eq(held[third], nil)

    -- Finish each blocker in turn and expect next to follow the chain
    out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. third), out)
    tick_all(root, home, third)
    dev(root, home, { "board", "move", third, Column.DONE })
    out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. second), out)
    tick_all(root, home, second)
    dev(root, home, { "board", "move", second, Column.DONE })
    out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. first), out)
end)

test("a blocker in Release does not hold a card on a local board", function()
    -- Define a helper that adds a ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Add a card and link it behind a blocker
    local blocked, blocker = add("Blocked"), add("Blocker")
    dev(root, home, { "board", "link", blocked, "blocked_by", blocker })

    -- Define a helper that moves the blocker to a column
    local function place(name)
        local doc = document(file_of(home))
        local column_id
        for _, column in ipairs(doc.columns) do
            if column.name == name then
                column_id = column.id
            end
        end
        for _, card in ipairs(doc.cards) do
            if card.id:sub(1, #blocker) == blocker then
                card.column_id = column_id
            end
        end
        assert(fs.write(file_of(home), assert(json.encode(doc))))
    end

    -- Expect a blocker in Verify to hold the card
    place(support.COLUMN_NAME.VERIFY)
    eq(dev(root, home, { "board", "next" }), "No ready cards.\n")

    -- Expect a blocker in Release to let it through
    place(support.COLUMN_NAME.RELEASE)
    local out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. blocked), out)
end)

test("next returns a card whose blocker the board no longer holds", function()
    -- Define a helper that adds a ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Add a card, link it behind a blocker and expect next to offer the blocker
    local blocked, blocker = add("Blocked"), add("Blocker")
    dev(root, home, { "board", "link", blocked, "blocked_by", blocker })
    local out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. blocker), out)

    -- Drop the blocker from the board file
    local doc = document(file_of(home))
    local kept = {}
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, 8) ~= blocker then
            kept[#kept + 1] = card
        end
    end
    doc.cards = kept
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect next to offer the blocked card
    out = dev(root, home, { "board", "next" })
    ok(out:find("^" .. blocked), out)
end)

test("links lists a card's own links and the reverse side of links other cards hold", function()
    -- Add three cards
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "A",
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
    })))
    local b = prefix_of((dev(root, home, {
        "board",
        "add",
        "B",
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
    })))
    local c = prefix_of((dev(root, home, {
        "board",
        "add",
        "C",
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
    })))

    -- Link the first card behind one and beside the other
    dev(root, home, { "board", "link", a, "blocked_by", b })
    dev(root, home, { "board", "link", a, "related", c })

    -- Expect each card to list its own links and the reverse side of the rest
    local out, code = dev(root, home, { "board", "links", a })
    eq(code, 0, out)
    eq(out, "blocked_by  " .. b .. "  -  Backlog\nrelated     " .. c .. "  -  Backlog\n")
    out = dev(root, home, { "board", "links", b })
    eq(out, "blocks  " .. a .. "  -  Backlog\n")
    out = dev(root, home, { "board", "links", c })
    eq(out, "related  " .. a .. "  -  Backlog\n")

    -- Link the reverse of a related link and expect no second entry
    dev(root, home, { "board", "link", c, "related", a })
    out = dev(root, home, { "board", "links", c })
    eq(out, "related  " .. a .. "  -  Backlog\n")

    -- Read a card with no links and an unknown card
    local d = prefix_of((dev(root, home, {
        "board",
        "add",
        "D",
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
    })))
    out = dev(root, home, { "board", "links", d })
    eq(out, "No links.\n")
    out, code = dev(root, home, { "board", "links", "deadbeef" })
    eq(code, 1, out)
end)

test("unlink removes a link from the card that holds it, and refuses one it lacks", function()
    -- Add three cards
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "A",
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
    })))
    local b = prefix_of((dev(root, home, {
        "board",
        "add",
        "B",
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
    })))
    local c = prefix_of((dev(root, home, {
        "board",
        "add",
        "C",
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
    })))

    -- Link the first card behind one and beside the other
    dev(root, home, { "board", "link", a, "blocked_by", b })
    dev(root, home, { "board", "link", a, "related", c })

    -- Unlink the related card and expect the blocked_by link left
    local out, code = dev(root, home, { "board", "unlink", a, "related", c })
    eq(code, 0, out)
    eq(out, "unlinked " .. a .. " related " .. c .. "\n")
    eq(dev(root, home, { "board", "links", a }), "blocked_by  " .. b .. "  -  Backlog\n")

    -- Refuse an unlink from a card that holds no such link
    out, code = dev(root, home, { "board", "unlink", c, "related", a })
    eq(code, 1, out)

    -- Unlink the blocked_by link from its reverse side
    out, code = dev(root, home, { "board", "unlink", b, "blocks", a })
    eq(code, 0, out)
    eq(dev(root, home, { "board", "links", a }), "No links.\n")

    -- Refuse to unlink a link that is already gone
    out, code = dev(root, home, { "board", "unlink", a, "blocked_by", b })
    eq(code, 1, out)
    ok(out:find("The card holds no blocked_by link to " .. b, 1, true), out)
end)

test("link refuses itself, a cycle, another board and a bad kind on a local board", function()
    -- Add three cards
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "A",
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
    })))
    local b = prefix_of((dev(root, home, {
        "board",
        "add",
        "B",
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
    })))
    local c = prefix_of((dev(root, home, {
        "board",
        "add",
        "C",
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
    })))

    -- Refuse a link from a card to itself
    local out, code = dev(root, home, { "board", "link", a, "related", a })
    eq(code, 1, out)
    ok(out:find("itself", 1, true), out)

    -- Chain two links and refuse the ones that close a cycle
    dev(root, home, { "board", "link", a, "blocked_by", b })
    dev(root, home, { "board", "link", b, "blocked_by", c })
    out, code = dev(root, home, { "board", "link", c, "blocked_by", a })
    eq(code, 1, out)
    ok(out:find("wait on each other", 1, true), out)
    out, code = dev(root, home, { "board", "link", a, "blocks", c })
    eq(code, 1, out)

    -- Refuse another board and an unknown kind
    out, code = dev(root, home, { "board", "link", a, "related", "other:" .. b })
    eq(code, 1, out)
    ok(out:find("links only its own cards", 1, true), out)
    out, code = dev(root, home, { "board", "link", a, "needs", b })
    eq(code, 2, out)

    -- Expect only the two valid links stored
    local links = 0
    for _, card in ipairs(document(file_of(home)).cards) do
        links = links + #(card.links or {})
    end
    eq(links, 2)
end)

test("a local board refuses what the needs:human and epic rules forbid", function()
    -- Define a helper that adds a plain card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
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
        })))
    end

    -- Add two cards and an epic
    local card, child = add("Card"), add("Child")
    local epic = prefix_of((dev(root, home, {
        "board",
        "add",
        "Epic",
        "--size",
        "2",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Refuse the owner's label on a card
    local out, code = dev(root, home, { "board", "label", card, "needs:human" })
    eq(code, 1, out)
    ok(out:find("dev board ask", 1, true), out)

    -- Hold the card in Blocked and expect its moves and edits refused
    dev(root, home, { "board", "move", card, Column.BLOCKED })
    hold_for_owner(home, card)
    out, code = dev(root, home, { "board", "move", card, Column.BACKLOG })
    eq(code, 1, out)
    ok(out:find("needs:human", 1, true), out)
    assert(fs.write(root .. "/plan.md", "new text\n"))
    out, code = dev(root, home, { "board", "edit", card, "--file", root .. "/plan.md" })
    eq(code, 1, out)
    ok(out:find("needs:human", 1, true), out)

    -- Expect a note allowed and the card movable once released
    out, code = dev(root, home, { "board", "note", card, "still allowed" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "label", card, "--remove", "needs:human" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", card, Column.BACKLOG })
    eq(code, 0, out)

    -- Make the epic and refuse its move to Ready while a child is open
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 1, out)
    ok(out:find("cannot enter Ready. 1 of 1 children are open.", 1, true), out)

    -- Finish the child and expect the epic to move
    tick_first(root, home, child)
    dev(root, home, { "board", "move", child, Column.DONE })
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 0, out)
end)

test("show prints no responsible line for a local card that still stores one", function()
    -- Add a card
    local root, home = local_board()
    local card = prefix_of((dev(root, home, {
        "board",
        "add",
        "Coordinated",
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--done-when",
        "a",
    })))

    -- Store a responsible session on the card the way an older board file did
    local doc = document(file_of(home))
    doc.cards[1].responsible = "dotfiles/lead"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect show to print no responsible line
    local out, code = dev(root, home, { "board", "show", card })
    eq(code, 0, out)
    ok(not out:lower():find("responsible", 1, true), out)
    ok(not out:find("dotfiles/lead", 1, true), out)
end)

test("links prints the column of each linked card", function()
    -- Define a helper that adds a card to a column
    local root, home = local_board()
    local function plain(name, column)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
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
            "--column",
            column,
        })))
    end

    -- Add three cards and link the first to the others
    local a = plain("A", Column.BACKLOG)
    local b = plain("B", Column.ICEBOX)
    local c = plain("C", Column.BACKLOG)
    dev(root, home, { "board", "link", a, "blocked_by", b })
    dev(root, home, { "board", "link", a, "related", c })

    -- Expect links to name the column of each linked card
    local out, code = dev(root, home, { "board", "links", a })
    eq(code, 0, out)
    eq(out, "blocked_by  " .. b .. "  -  Icebox\nrelated     " .. c .. "  -  Backlog\n")

    -- Move a linked card and expect links to follow it
    out, code = dev(root, home, { "board", "move", b, Column.BACKLOG })
    eq(code, 0, out)
    out = dev(root, home, { "board", "links", a })
    eq(out, "blocked_by  " .. b .. "  -  Backlog\nrelated     " .. c .. "  -  Backlog\n")
end)

test("link parent sets one epic and show and links report it", function()
    -- Define a helper that adds a plain card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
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
        })))
    end

    -- Add four cards and make three of them epics
    local epic, one, two, other = add("Epic"), add("One"), add("Two"), add("Other")
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "epic", one })
    dev(root, home, { "board", "epic", other })

    -- Link a child to the epic and expect a repeat to change nothing
    local out, code = dev(root, home, { "board", "link", one, "parent", epic })
    eq(out, "linked " .. one .. " parent " .. epic .. "\n")
    eq(code, 0)
    eq(dev(root, home, { "board", "link", one, "parent", epic }), out)
    dev(root, home, { "board", "link", two, "parent", epic })

    -- Refuse a second parent and a cycle of epics
    out, code = dev(root, home, { "board", "link", one, "parent", other })
    eq(code, 1, out)
    ok(out:find("already has an epic", 1, true), out)
    out, code = dev(root, home, { "board", "link", other, "parent", one })
    eq(code, 0, out)
    out = dev(root, home, { "board", "show", one })
    ok(out:find("\nchildren: 0 of 1 done\n", 1, true), out)
    out, code = dev(root, home, { "board", "link", epic, "parent", other })
    eq(code, 1, out)
    ok(out:find("cycle of epics", 1, true), out)
    ok(out:find(epic, 1, true) and out:find(other, 1, true), out)
    out, code = dev(root, home, { "board", "link", epic, "parent", epic })
    eq(code, 1, out)

    -- Expect show to report the parent and the child count
    out = dev(root, home, { "board", "show", one })
    ok(out:find("\nparent: " .. epic .. " Epic\n", 1, true), out)
    out = dev(root, home, { "board", "show", epic })
    ok(out:find("\nchildren: 0 of 2 done\n", 1, true), out)

    -- Refuse to finish a child that still has open children, then finish both
    tick_first(root, home, one)
    out, code = dev(root, home, { "board", "move", one, Column.DONE })
    eq(code, 1, out)
    ok(out:find("1 of 1 children are open", 1, true), out)
    tick_first(root, home, other)
    dev(root, home, { "board", "move", other, Column.DONE })
    out, code = dev(root, home, { "board", "move", one, Column.DONE })
    eq(code, 0, out)
    out = dev(root, home, { "board", "show", epic })
    ok(out:find("\nchildren: 1 of 2 done\n", 1, true), out)

    -- Expect links to name the parent and the child
    out = dev(root, home, { "board", "links", one })
    ok(out:find("parent", 1, true) and out:find(epic, 1, true), out)
    out = dev(root, home, { "board", "links", epic })
    ok(out:find("child", 1, true) and out:find(one, 1, true), out)
end)

test("stale counts the days a card sat in its column", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Old",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Add a second ready card
    prefix_of((dev(root, home, {
        "board",
        "add",
        "New",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Age the first card by years
    local doc = document(file_of(home))
    doc.cards[1].entered_at = "2020-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect only the aged card listed as stale
    local out = dev(root, home, { "board", "stale" })
    ok(out:find(a .. "  Ready  ", 1, true) and out:find("Old", 1, true), out)
    ok(not out:find("New", 1, true), out)
end)

test("a local board keeps an unsized or red card out of Ready", function()
    -- Add an unsized card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Loose",
        "--column",
        Column.ICEBOX,
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Refuse its move to Ready or Backlog without a size
    local out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1)
    ok(out:find("dev board size", 1, true), out)
    out, code = dev(root, home, { "board", "move", a, Column.BACKLOG })
    eq(code, 1)
    ok(out:find("a size", 1, true), out)

    -- Refuse a direct add without a size
    out, code = dev(root, home, { "board", "add", "Direct", "--column", Column.READY })
    eq(code, 2)
    out, code = dev(root, home, { "board", "add", "Direct", "--problem", "x" })
    eq(code, 2)
    ok(out:find("a size", 1, true), out)

    -- Size it red and expect Ready to refuse it
    dev(root, home, { "board", "size", a, "3+" })
    out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1)
    ok(out:find("red", 1, true), out)

    -- Size it right and expect Ready to take it
    dev(root, home, { "board", "size", a, "2" })
    out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 0, out)
    eq(dev(root, home, { "board", "stale" }), "No stale cards.\n")
end)

test(
    "a local board scaffolds the v3 headings and keeps a card without them out of Ready",
    function()
        -- Add a card with only a problem and expect the headings scaffolded
        local root, home = local_board()
        local a = prefix_of((dev(root, home, {
            "board",
            "add",
            "Plain",
            "--column",
            Column.ICEBOX,
            "--problem",
            "x",
            "--size",
            "1",
            "--checks",
            "dev test",
        })))
        eq(
            document(file_of(home)).cards[1].description,
            "## Problem\nx\n\n## Change\n\n## Out of scope\n"
        )

        -- Refuse its move to Ready without outcomes
        local out, code = dev(root, home, { "board", "move", a, Column.READY })
        eq(code, 1)
        ok(out:find("3 to 7 Done when outcomes", 1, true), out)

        -- Refuse a direct add to Ready
        out, code =
            dev(root, home, { "board", "add", "Direct", "--column", Column.READY, "--size", "1" })
        eq(code, 2)
        ok(out:find("card format v4", 1, true), out)

        -- Show an Icebox card that has no description
        local ice =
            prefix_of((dev(root, home, { "board", "add", "Loose", "--column", Column.ICEBOX })))
        out = dev(root, home, { "board", "show", ice })
        ok(out:find("no description", 1, true), out)

        -- Give the card a plan and outcomes and expect Ready to accept it
        local file = root .. "/v1.md"
        assert(fs.write(file, PLANNED))
        out, code = dev(root, home, { "board", "edit", a, "--file", file })
        eq(code, 0, out)
        add_outcomes(root, home, a)
        out, code = dev(root, home, { "board", "move", a, Column.READY })
        eq(code, 0, out)
    end
)

test("a local board keeps --done-when outcomes on the card and shows them", function()
    -- Add a card with two outcomes
    local root, home = local_board()
    local out, code = dev(root, home, {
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
        "A works",
        "--done-when",
        "B works",
    })
    eq(code, 0, out)
    local a = prefix_of(out)

    -- Expect the outcomes stored unticked
    local outcomes = document(file_of(home)).cards[1].outcomes
    eq(#outcomes, 2)
    eq(outcomes[1].name, "A works")
    eq(outcomes[1].done, false)

    -- Expect show and ls to report them
    out = dev(root, home, { "board", "show", a })
    ok(out:find("done when:\n- [ ] A works\n- [ ] B works\n", 1, true), out)
    out = dev(root, home, { "board", "ls" })
    ok(out:find("0/2", 1, true), out)
end)

test("a local board appends, rewords, ticks and unticks outcomes by number", function()
    -- Add a card with two outcomes
    local root, home = local_board()
    local out, code = dev(root, home, {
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
        "A works",
        "--done-when",
        "B works",
    })
    eq(code, 0, out)
    local a = prefix_of(out)

    -- Append an outcome, tick one and reword another
    out, code = dev(root, home, { "board", "outcome", a, "C works" })
    eq(out, "outcome " .. a .. " 3 added\n")
    out = dev(root, home, { "board", "outcome", a, "--tick", "2" })
    eq(out, "outcome " .. a .. " 2 ticked by dotfiles/one\n")
    out = dev(
        root,
        home,
        { "board", "outcome", a, "--rename", "1", "A holds", "--reason", "clearer" }
    )
    eq(out, "outcome " .. a .. " 1 reworded\n")

    -- Expect show to list the new text and the tick
    out = dev(root, home, { "board", "show", a })
    ok(out:find("done when:\n- [ ] A holds\n- [x] B works\n- [ ] C works\n", 1, true), out)

    -- Untick one and expect the stored rows to follow
    out = dev(root, home, { "board", "outcome", a, "--untick", "2" })
    eq(out, "outcome " .. a .. " 2 unticked\n")
    local rows = document(file_of(home)).cards[1].outcomes
    eq(#rows, 3)
    eq(rows[1].name, "A holds")
    eq(rows[2].done, false)
    eq(rows[2].name, "B works")

    -- Refuse a number past the last outcome
    out, code = dev(root, home, { "board", "outcome", a, "--tick", "4" })
    eq(code, 1)
    ok(out:find("The card has 3 outcomes. There is no outcome 4.", 1, true), out)
end)

test(
    "a local board lets only the lead delete an outcome, renumbers and keeps its text in a note",
    function()
        -- Add a card with three outcomes
        local root, home = local_board()
        local out, code = dev(root, home, {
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
            "A works",
            "--done-when",
            "B works",
            "--done-when",
            "C works",
        })
        eq(code, 0, out)
        local a = prefix_of(out)

        -- Refuse a delete that gives no reason
        local lead = { DEV_AGENT = "dotfiles/lead/1" }
        out, code = dev(root, home, { "board", "outcome", a, "--delete", "2" }, lead)
        eq(code, 2, out)

        -- Refuse a delete from a role other than the lead
        out, code = dev(
            root,
            home,
            { "board", "outcome", a, "--delete", "2", "--reason", "never possible" },
            { DEV_AGENT = "dotfiles/implementer/95f0e009/1" }
        )
        eq(code, 1, out)
        ok(out:find("Only the lead deletes an outcome", 1, true), out)
        ok(out:find("DEV_AGENT dotfiles/implementer/95f0e009/1 is refused", 1, true), out)
        ok(out:find("Ask the lead, with the card, the number and the reason.", 1, true), out)
        for _, rule in ipairs({ "role segment", "slash", "terminal", "lead name" }) do
            eq(out:find(rule, 1, true), nil, out)
        end
        eq(#document(file_of(home)).cards[1].outcomes, 3)

        -- Delete as the lead with a reason
        out, code = dev(
            root,
            home,
            { "board", "outcome", a, "--delete", "2", "--reason", "never possible" },
            lead
        )
        eq(code, 0, out)
        eq(out, "outcome " .. a .. " 2 deleted\n")

        -- Expect the rest renumbered and the deleted text kept in a note
        local card = document(file_of(home)).cards[1]
        eq(#card.outcomes, 2)
        eq(card.outcomes[1].name, "A works")
        eq(card.outcomes[2].name, "C works")
        local note = card.comments[#card.comments]
        eq(note.kind, board.NoteKind.DECISION)
        eq(note.body, "Deleted outcome 2: B works Reason: never possible")
    end
)

test("outcome delete on a local board needs no lead token", function()
    -- Add a card with two outcomes
    local root, home = local_board()
    local out, code = dev(root, home, {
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
        "A works",
        "--done-when",
        "B works",
    })
    eq(code, 0, out)
    local a = prefix_of(out)

    -- Expect the user config to hold no lead token
    eq(fs.read(home .. "/.config/dev/config.toml"):find("lead_token", 1, true), nil)

    -- Delete an outcome as the lead anyway
    out, code = dev(
        root,
        home,
        { "board", "outcome", a, "--delete", "1", "--reason", "never possible" },
        { DEV_AGENT = "dotfiles/lead/1" }
    )
    eq(code, 0, out)
    eq(out, "outcome " .. a .. " 1 deleted\n")
    eq(#document(file_of(home)).cards[1].outcomes, 1)
end)

test("outcome delete works in any column on a local board, which has no lock", function()
    -- Add a card whose outcomes carry checks
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Card",
        "--problem",
        "x",
        "--size",
        "1",
        "--done-when",
        "A works " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "B works " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "C works " .. board.CHECK_OPEN .. "dev test)",
        "--change",
        "y",
        "--out-of-scope",
        "z",
        "--checks",
        "dev test",
    })
    eq(code, 0, out)
    local a = prefix_of(out)

    -- Move it to Ready as the lead
    local lead = { DEV_AGENT = "dotfiles/lead/1" }
    out, code = dev(root, home, { "board", "move", a, Column.READY }, lead)
    eq(code, 0, out)

    -- Delete an outcome there as the lead
    out, code = dev(
        root,
        home,
        { "board", "outcome", a, "--delete", "1", "--reason", "never possible" },
        lead
    )
    eq(code, 0, out)
    eq(out, "outcome " .. a .. " 1 deleted\n")
    eq(#document(file_of(home)).cards[1].outcomes, 2)
end)

test("a local board converts a v1 checklist into outcomes and ticks", function()
    -- Add a card whose description holds a v1 checklist
    local root, home = local_board()
    local v1 = table.concat({
        "## Problem",
        "P",
        "",
        "## Change",
        "C",
        "",
        "## Done when",
        "- [ ] A works",
        "- [x] B works",
        "- [ ] C works",
        "",
        "## Out of scope",
        "None",
        "",
    }, "\n")
    local out, code = dev(root, home, {
        "board",
        "add",
        "Old",
        "--column",
        Column.ICEBOX,
        "--description",
        v1,
        "--size",
        "1",
    })
    eq(code, 0, out)
    local a = prefix_of(out)

    -- Convert the checklist into outcomes
    out, code = dev(root, home, { "board", "outcome", a, "--convert" })
    eq(code, 0, out)
    eq(out, "outcome " .. a .. " converted 3 outcomes\n")

    -- Expect the ticks kept and the checklist dropped from the description
    local card = document(file_of(home)).cards[1]
    eq(#card.outcomes, 3)
    eq(card.outcomes[1].name, "A works")
    eq(card.outcomes[1].done, false)
    eq(card.outcomes[2].done, true)
    eq(card.outcomes[3].done, false)
    ok(not card.description:find("Done when", 1, true), card.description)
    ok(
        card.description:find("## Problem\nP\n\n## Change\nC\n\n## Out of scope\nNone", 1, true),
        card.description
    )

    -- Convert again and expect it left alone
    out, code = dev(root, home, { "board", "outcome", a, "--convert" })
    eq(code, 0, out)
    eq(out, "Outcomes of card " .. a .. " are left alone. It already has outcomes.\n")
    eq(#document(file_of(home)).cards[1].outcomes, 3)
end)

test("a local board refuses a v1 checklist in place of outcomes on a move to Ready", function()
    local root, home = local_board()
    local v1 = table.concat({
        "## Problem",
        "P",
        "",
        "## Change",
        "C",
        "",
        "## Out of scope",
        "None",
        "",
        "## Done when",
        "- [ ] A",
        "- [ ] B",
        "- [ ] C",
        "",
    }, "\n")
    local out, code = dev(root, home, {
        "board",
        "add",
        "Old",
        "--column",
        Column.ICEBOX,
        "--description",
        v1,
        "--size",
        "1",
        "--checks",
        "dev test",
    })
    eq(code, 0, out)
    local a = prefix_of(out)
    out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1, out)
    ok(out:find("3 to 7 Done when outcomes", 1, true), out)
end)

test("outcome --convert leaves a card with no checklist alone", function()
    -- Add a card with no checklist
    local root, home = local_board()
    local a = prefix_of(
        (dev(root, home, { "board", "add", "Plain", "--column", Column.ICEBOX, "--problem", "x" }))
    )

    -- Convert it and expect it left alone
    local out, code = dev(root, home, { "board", "outcome", a, "--convert" })
    eq(code, 0, out)
    eq(out, "Outcomes of card " .. a .. " are left alone. It has no Done when checklist.\n")

    -- Refuse a stray argument
    out, code = dev(root, home, { "board", "outcome", a, "--convert", "extra" })
    eq(code, 2)
end)

test("a local board ticks an outcome while this machine holds the claim", function()
    -- Add a card whose first outcome is a judgement
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
        "A works " .. board.JUDGEMENT,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--checks",
        "dev test",
    })))

    -- Take the card
    local out, code = dev(root, home, { "board", "take", a })
    eq(code, 0, out)

    -- Refuse a tick from the holder
    out, code = dev(root, home, { "board", "outcome", a, "--tick", "1" })
    eq(code, 1, out)
    eq(document(file_of(home)).cards[1].outcomes[1].done, false)

    -- Tick it as a reviewer
    out, code = dev(root, home, { "board", "outcome", a, "--tick", "1", "--as", "r/reviewer" })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].outcomes[1].done, true)
end)

local function card_named(doc, name)
    for _, card in ipairs(doc.cards) do
        if card.name == name then
            return card
        end
    end
end

test(
    "take --as and move into progress name the holder, and an epic is claimed like any card",
    function()
        -- Define a helper that adds a ready card
        local root, home = local_board()
        local function ready(name)
            return prefix_of((dev(root, home, {
                "board",
                "add",
                name,
                "--column",
                Column.READY,
                "--size",
                "1",
                "--description",
                PLANNED,
                "--done-when",
                CHECKED,
                "--done-when",
                CHECKED,
                "--done-when",
                JUDGED,
                "--checks",
                "dev test",
            })))
        end

        -- Add three cards and take one under a name
        local a, b, c = ready("Alpha"), ready("Beta"), ready("Gamma")
        local out, code = dev(root, home, { "board", "take", a, "--as", "r/one" })
        eq(code, 0, out)
        eq(card_named(document(file_of(home)), "Alpha").claim.claimant, "r/one")

        -- Refuse a claim name with a space
        _, code = dev(root, home, { "board", "take", b, "--as", "bad name" })
        eq(code, 2)

        -- Move a card into progress as another agent and expect it named
        out, code = dev(
            root,
            home,
            { "board", "move", b, Column.PROGRESS },
            { DEV_AGENT = "r/two" }
        )
        eq(code, 0, out)
        eq(card_named(document(file_of(home)), "Beta").claim.claimant, "r/two")
        out = dev(root, home, { "board", "ls" })
        ok(out:find("r/two", 1, true), out)

        -- Make the claimed card an epic and expect a move to keep its claim
        dev(root, home, { "board", "epic", a })
        dev(root, home, { "board", "link", c, "parent", a })
        out, code = dev(
            root,
            home,
            { "board", "move", a, Column.PROGRESS },
            { DEV_AGENT = "r/three" }
        )
        eq(code, 0, out)
        eq(card_named(document(file_of(home)), "Alpha").claim.claimant, "r/one")

        -- Release it and expect the next mover to claim it
        dev(root, home, { "board", "release", a })
        out, code = dev(
            root,
            home,
            { "board", "move", a, Column.PROGRESS },
            { DEV_AGENT = "r/three" }
        )
        eq(code, 0, out)
        eq(card_named(document(file_of(home)), "Alpha").claim.claimant, "r/three")
    end
)

local function planned_in(root, home, name, column)
    local out, code = dev(root, home, {
        "board",
        "add",
        name,
        "--column",
        column,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })
    eq(code, 0, out)
    return prefix_of(out)
end

local function column_of(doc, card)
    for _, column in ipairs(doc.columns) do
        if column.id == card.column_id then
            return column.name
        end
    end
end

test("take of a Ready card leaves it In Progress under the named claim", function()
    -- Add a ready card
    local root, home = local_board()
    local a = planned_in(root, home, "Alpha", Column.READY)

    -- Take it under a name
    local out, code = dev(root, home, { "board", "take", a, "--as", "r/one" })
    eq(code, 0, out)

    -- Expect it In Progress under that claim
    local doc = document(file_of(home))
    local card = card_named(doc, "Alpha")
    eq(column_of(doc, card), support.COLUMN_NAME.PROGRESS)
    eq(card.claim.claimant, "r/one")
end)

test("take of a card in Review renews the claim and leaves the column", function()
    -- Add a card in Review
    local root, home = local_board()
    local a = planned_in(root, home, "Alpha", Column.REVIEW)

    -- Take it twice under the same name
    local out, code = dev(root, home, { "board", "take", a, "--as", "r/one" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "take", a, "--as", "r/one" })
    eq(code, 0, out)

    -- Expect it still in Review under that claim
    local doc = document(file_of(home))
    local card = card_named(doc, "Alpha")
    eq(column_of(doc, card), support.COLUMN_NAME.REVIEW)
    eq(card.claim.claimant, "r/one")
end)

test("take of a Backlog card leaves it in Backlog", function()
    -- Add a card in Backlog
    local root, home = local_board()
    local a = planned_in(root, home, "Alpha", Column.BACKLOG)

    -- Take it under a name
    local out, code = dev(root, home, { "board", "take", a, "--as", "r/one" })
    eq(code, 0, out)

    -- Expect it still in Backlog under that claim
    local doc = document(file_of(home))
    local card = card_named(doc, "Alpha")
    eq(column_of(doc, card), support.COLUMN_NAME.BACKLOG)
    eq(card.claim.claimant, "r/one")
end)

test("move out of progress releases the claim and warns about nothing", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Take it and expect the claim held
    dev(root, home, { "board", "take", a })
    ok(document(file_of(home)).cards[1].claim ~= nil, "claim held")

    -- Move it to Review and expect the claim released
    local out, code = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, a)
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Review\n")
    eq(document(file_of(home)).cards[1].claim, nil)
end)

test("move out of progress waits for a note of what was built, tried and learned", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Take it and move it into progress
    dev(root, home, { "board", "take", a })
    dev(root, home, { "board", "move", a, Column.PROGRESS })

    -- Refuse every move out of progress while no note says what was built
    for _, column in ipairs({ Column.REVIEW, Column.READY, Column.BLOCKED }) do
        local out, code = dev(root, home, { "board", "move", a, column })
        eq(code, 1, out)
        ok(out:find("built, tried and learned", 1, true), out)
        ok(document(file_of(home)).cards[1].claim ~= nil, "claim kept")
    end

    -- Refuse a move after a note of the wrong kind
    dev(root, home, { "board", "note", a, "--kind", "decision", "ruled" })
    local out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 1, out)

    -- Move on after the built, tried and learned note and expect the claim released
    out, code = dev(root, home, { "board", "note", a, "built, tried, learned" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].claim, nil)
end)

test("a second claim needs a fresh note of what was built, tried and learned", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Work it once with a note and send it back to Ready
    dev(root, home, { "board", "take", a })
    dev(root, home, { "board", "move", a, Column.PROGRESS })
    dev(root, home, { "board", "note", a, "built, tried, learned" })
    local out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 0, out)

    -- Claim it again and refuse a move to Review without a fresh note
    dev(root, home, { "board", "take", a })
    dev(root, home, { "board", "move", a, Column.PROGRESS })
    out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 1, out)
    ok(out:find("built, tried and learned", 1, true), out)
end)

local function card_in(root, home, column)
    local args = {
        "board",
        "add",
        "Card",
        "--column",
        column,
        "--size",
        "1",
        "--description",
        support.READY_DESCRIPTION,
        "--checks",
        support.READY_CHECKS[1],
    }
    for _, outcome in ipairs(support.READY_OUTCOMES) do
        args[#args + 1] = "--done-when"
        args[#args + 1] = outcome.name
    end
    return prefix_of((dev(root, home, args)))
end

test("move to Review refuses a card that is not in progress under a claim", function()
    local root, home = local_board()
    for _, column in ipairs({ Column.BACKLOG, Column.READY }) do
        -- Add a card in the column
        local a = card_in(root, home, column)

        -- Refuse its move to Review
        local out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
        eq(code, 1, out)
        ok(out:find("cannot move to " .. support.COLUMN_NAME.REVIEW .. " from", 1, true), out)
        ok(out:find("It must pass In Progress under a claim first.", 1, true), out)

        -- Expect Review to stay empty
        out = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
        eq(out, "No cards.\n")
    end
end)

local function lapsed_in_progress(root, home)
    -- Add a ready card with a judgement outcome
    local a = card_in(root, home, Column.READY)
    dev(root, home, { "board", "outcome", a, "First works " .. board.JUDGEMENT })

    -- Take it, move it into progress and note the work
    local steps = {
        { "board", "take", a },
        { "board", "move", a, Column.PROGRESS },
        { "board", "note", a, "built, tried, learned" },
    }
    for _, args in ipairs(steps) do
        local out, code = dev(root, home, args)
        eq(code, 0, out)
    end

    -- Let its lease lapse
    local doc = document(file_of(home))
    doc.cards[1].claim.expires_at = "2020-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))
    return a
end

test("a move by the last claimant after the lease lapsed takes the claim again", function()
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)
    local out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Review\n")
end)

test("a move by another name after the lease lapsed is refused", function()
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)
    local out, code = dev(root, home, { "board", "move", a, Column.REVIEW }, {
        DEV_AGENT = "dotfiles/other",
    })
    eq(code, 1, out)
    ok(out:find("The claim of ", 1, true), out)
    ok(out:find(" lapsed. Take card ", 1, true), out)
    ok(out:find("`dev board take " .. a:sub(1, 8), 1, true), out)
end)

local function without_claim_state(home)
    local dir = home .. "/state/dev/board"
    for _, name in ipairs(fs.list(dir) or {}) do
        assert(fs.remove(dir .. "/" .. name))
    end
end

test("a move out of Blocked by another name keeps the last claimant", function()
    -- Work a card whose lease has lapsed
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)

    -- Park it in Blocked behind a note
    local out, code =
        dev(root, home, { "board", "note", a, "--kind", "blocked", "waiting on an answer" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", a, Column.BLOCKED })
    eq(code, 0, out)

    -- Lapse the lease again and drop the claim state
    local doc = document(file_of(home))
    doc.cards[1].claim.expires_at = "2020-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))
    without_claim_state(home)

    -- Move it out of Blocked as another name and expect a warning
    local errors
    out, code, errors = support.dev(root, { "board", "move", a, Column.PROGRESS }, {
        env = env_of(home, { DEV_AGENT = "dotfiles/other" }),
        split = true,
    })
    eq(code, 0, out)
    ok(errors:find("Moved without a claim: the last claimant of " .. a, 1, true), errors)

    -- Expect the last claimant kept and the card In Progress
    eq(document(file_of(home)).cards[1].claim.expires_at, "2020-01-01T00:00:00Z")
    out = dev(root, home, { "board", "ls", "--column", Column.PROGRESS })
    ok(out:find(a, 1, true), out)
end)

test("a move by the claimant with no claim state on this machine releases the claim", function()
    -- Work a card whose lease has lapsed
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)

    -- Extend its lease and drop the claim state
    local doc = document(file_of(home))
    doc.cards[1].claim.expires_at = "2999-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))
    without_claim_state(home)

    -- Move it as the claimant and expect the claim released
    local out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Review\n")
    eq(document(file_of(home)).cards[1].claim, nil)
end)

test("ls names the claim record's holder once a move into Review released the claim", function()
    -- Take a card, note the work and move it into Review
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)
    local out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].claim, nil)

    -- Read the name its newest claim record holds
    local holder
    for _, comment in ipairs(document(file_of(home)).cards[1].comments) do
        holder = comment.body:match("^dev%-claim: by=(%S+)$") or holder
    end
    ok(holder, "a claim record names the holder")

    -- List the Review column and expect the holder in parentheses
    out, code = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
    eq(code, 0, out)
    ok(out:find("(" .. holder .. ")", 1, true), out)

    -- Take the card under a second name, release it and expect the newer record's name
    out, code = dev(root, home, { "board", "take", a, "--as", "r/two" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "release", a }, { DEV_AGENT = "r/two" })
    eq(code, 0, out)
    out = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
    ok(out:find("(r/two)", 1, true), out)
    eq(out:find("(" .. holder .. ")", 1, true), nil, out)

    -- Add a Review card never claimed and expect a dash in its held by cell
    local other = card_in(root, home, Column.REVIEW)
    out = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
    local line = assert(out:match(other .. "[^\n]*"), out)
    ok(line:find("%- +Card$"), line)
end)

test("a move by another name with no claim state leaves the claim held", function()
    -- Work a card whose lease has lapsed
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)

    -- Extend its lease and drop the claim state
    local doc = document(file_of(home))
    doc.cards[1].claim.expires_at = "2999-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))
    without_claim_state(home)

    -- Move it as another name and expect the claim kept
    dev(root, home, { "board", "move", a, Column.REVIEW }, {
        DEV_AGENT = "dotfiles/other",
    })
    ok(document(file_of(home)).cards[1].claim ~= nil, "claim kept")
end)

test("a move while another claimant holds the card is refused", function()
    -- Lapse a claimed card
    local root, home = local_board()
    local a = lapsed_in_progress(root, home)

    -- Another claimant takes the lapsed card
    local out, code = dev(root, home, { "board", "take", a }, { DEV_AGENT = "dotfiles/other" })
    eq(code, 0, out)

    -- The first claimant's move is refused
    out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    ok(code ~= 0, out)

    -- Review stays empty
    out = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
    eq(out, "No cards.\n")
end)

test("move to Verify refuses a card that is not in Review", function()
    -- Add cards in Backlog, Ready and In Progress
    local root, home = local_board()
    local backlog = card_in(root, home, Column.BACKLOG)
    local ready = card_in(root, home, Column.READY)
    local working = card_in(root, home, Column.READY)
    dev(root, home, { "board", "move", working, Column.PROGRESS })

    -- Refuse each move to Verify
    for _, id in ipairs({ backlog, ready, working }) do
        local out, code = dev(root, home, { "board", "move", id, Column.VERIFY })
        eq(code, 1, out)
        ok(out:find("cannot move to " .. support.COLUMN_NAME.VERIFY .. " from", 1, true), out)
        ok(out:find("It must pass Review first.", 1, true), out)
    end

    -- Expect Verify to stay empty
    local out = dev(root, home, { "board", "ls", "--column", Column.VERIFY })
    eq(out, "No cards.\n")
end)

test("a claimed card with a note moves to Review and a Verify card moves back", function()
    -- Add a ready card with a judgement outcome and take it
    local root, home = local_board()
    local a = card_in(root, home, Column.READY)
    dev(root, home, { "board", "outcome", a, "First works " .. board.JUDGEMENT })
    dev(root, home, { "board", "take", a })

    -- Move it to Review with a note
    local out, code = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, a)
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Review\n")

    -- Tick the outcome and move the card back to Review
    tick_first(root, home, a)
    out, code = dev(root, home, { "board", "move", a, Column.REVIEW })
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Review\n")

    -- Move a staged Verify card to Review
    local staged = card_in(root, home, Column.VERIFY)
    out, code = dev(root, home, { "board", "move", staged, Column.REVIEW })
    eq(code, 0, out)
    eq(out, "moved " .. staged .. " to Review\n")
end)

local function in_review(root, home)
    local a = card_in(root, home, Column.READY)
    dev(root, home, { "board", "take", a })
    local out, code = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, a)
    eq(code, 0, out)
    return a
end

test("on a local board a plain move from Review to Verify is refused", function()
    -- Take a card to Review
    local root, home = local_board()
    local a = in_review(root, home)

    -- Refuse a plain move to Verify
    local out, code = dev(root, home, { "board", "move", a, Column.VERIFY })
    eq(code, 1, out)
    ok(
        out:find(
            "cannot move to "
                .. support.COLUMN_NAME.VERIFY
                .. " from "
                .. support.COLUMN_NAME.REVIEW,
            1,
            true
        ),
        out
    )
    ok(out:find("verifier's tick of its last open outcome", 1, true), out)

    -- Expect Verify to stay empty
    out = dev(root, home, { "board", "ls", "--column", Column.VERIFY })
    eq(out, "No cards.\n")
end)

test("on a local board the last tick moves a Review card to Verify", function()
    -- Take a card to Review
    local root, home = local_board()
    local a = in_review(root, home)

    -- Tick every outcome but the last
    for number = 1, 2 do
        dev(root, home, { "board", "outcome", a, "--tick", tostring(number), "--as", "r/verifier" })
    end

    -- Tick the last outcome and expect the card moved
    local out, code =
        dev(root, home, { "board", "outcome", a, "--tick", "3", "--as", "r/verifier" })
    eq(code, 0, out)
    eq(out, "outcome " .. a .. " 3 ticked by r/verifier\nmoved " .. a .. " to Verify\n")

    -- Expect it listed in Verify
    out = dev(root, home, { "board", "ls", "--column", Column.VERIFY })
    ok(out:find(a, 1, true), out)
end)

test("on a local board an early tick keeps a Review card in Review", function()
    -- Take a card to Review
    local root, home = local_board()
    local a = in_review(root, home)

    -- Add an outcome as the planner
    local out, code = dev(
        root,
        home,
        { "board", "outcome", a, "Second works" },
        { DEV_AGENT = "dotfiles/planner" }
    )
    eq(code, 0, out)

    -- Tick the first outcome and expect the card to stay in Review
    out, code = dev(root, home, { "board", "outcome", a, "--tick", "1", "--as", "r/verifier" })
    eq(code, 0, out)
    eq(out, "outcome " .. a .. " 1 ticked by r/verifier\n")
    out = dev(root, home, { "board", "ls", "--column", Column.REVIEW })
    ok(out:find(a, 1, true), out)
end)

test("take holds a claim with an expiry and no loop, and release gives it up", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Take it and expect fence 1 and a lease in the future
    local out, code = dev(root, home, { "board", "take", a })
    eq(code, 0, out)
    eq(out:find("took " .. a .. ", fence 1, held for 50m\n\n", 1, true), 1, out)
    local doc = document(file_of(home))
    eq(doc.cards[1].claim.fence, 1)
    ok(doc.cards[1].claim.expires_at > os.date("!%Y-%m-%dT%H:%M:%SZ"), "expiry in the future")

    -- Expect the holder shown, next empty and another name refused
    out = dev(root, home, { "board", "ls" })
    ok(out:find("dotfiles/one", 1, true), out)
    out = dev(root, home, { "board", "next" })
    eq(out, "No ready cards.\n")
    out, code = dev(root, home, { "board", "take", a }, { DEV_AGENT = "dotfiles/other" })
    eq(code, 1)
    ok(out:find("is claimed by dotfiles/one", 1, true), out)

    -- Take it again as the holder, then release it and expect it still In Progress
    out = dev(root, home, { "board", "take", a })
    eq(out:find("took " .. a .. ", fence 1, held for 50m\n\n", 1, true), 1, out)
    out = dev(root, home, { "board", "release", a })
    eq(out, "released " .. a .. ", fence 1\n")
    out = dev(root, home, { "board", "ls", "--column", Column.PROGRESS })
    ok(out:find("Card", 1, true), out)

    -- Take it as another name and expect the next fence
    out = dev(root, home, { "board", "take", a }, { DEV_AGENT = "dotfiles/other" })
    eq(out:find("took " .. a .. ", fence 2, held for 50m\n\n", 1, true), 1, out)
end)

local function unnamed_card()
    local root, home = local_board()
    local out = dev(root, home, {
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
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })
    return root, home, prefix_of(out)
end

test("a caller with no DEV_AGENT claims nothing on a local board", function()
    local root, home, a = unnamed_card()
    local out, code = dev(root, home, { "board", "take", a }, { DEV_AGENT = "" })
    eq(code, 2, out)
    ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    eq(document(file_of(home)).cards[1].claim, nil)
end)

test("take --from with no DEV_AGENT keeps the old claim", function()
    local root, home, a = unnamed_card()
    local out, code = dev(root, home, { "board", "take", a })
    eq(code, 0, out)
    out, code = dev(
        root,
        home,
        { "board", "take", a, "--from", "dotfiles/one" },
        { DEV_AGENT = "" }
    )
    eq(code, 2, out)
    ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    eq(document(file_of(home)).cards[1].claim.claimant, "dotfiles/one")
end)

test("a stale fence is refused once another process holds the claim", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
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
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Take it and move the fence on as another process would
    dev(root, home, { "board", "take", a })
    local doc = document(file_of(home))
    doc.cards[1].claim.fence = 9
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect a write under the old fence refused
    local out, code = dev(root, home, { "board", "note", a, "hello" })
    eq(code, 1)
    ok(out:find("is held by dotfiles/one", 1, true) and out:find("fence 9", 1, true), out)
end)

test("an expired claim does not block the card", function()
    -- Add a ready card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Card",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
        "--checks",
        "dev test",
    })))

    -- Take it and let the lease lapse
    dev(root, home, { "board", "take", a })
    local doc = document(file_of(home))
    doc.cards[1].claim.expires_at = "2020-01-01T00:00:00Z"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect the card listed and open to writes
    local out = dev(root, home, { "board", "ls", "--column", Column.PROGRESS })
    ok(out:find("Card", 1, true), out)
    out = dev(root, home, { "board", "note", a, "still works" })
    eq(out, "noted " .. a .. "\n")
end)

test("a tracked path keeps the board in the project, readable by everyone", function()
    -- Add a card to a board kept in the project
    local root, home = local_board(table.concat({
        "[board]",
        'backend = "local"',
        'path = ".dev/board.json"',
        "",
    }, "\n"))
    local out = dev(root, home, {
        "board",
        "add",
        "Tracked",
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
    prefix_of(out)

    -- Expect the board file in the project and not in the state directory
    ok(fs.exists(root .. "/.dev/board.json"))
    eq(fs.exists(support.board_file(home, "mine")), false)
    eq(document(root .. "/.dev/board.json").cards[1].name, "Tracked")

    -- Expect it readable by everyone and one line per card
    ok(mode(root .. "/.dev/board.json") ~= "600", "not private")
    local text = assert(fs.read(root .. "/.dev/board.json"))
    ok(select(2, text:gsub("\n", "")) > 4, "one line per card")
end)

test("a path outside the project, or on a pomb board, is refused", function()
    for _, path in ipairs({ "../board.json", "/etc/board.json", "a//b.json", ".dev/../x.json" }) do
        local root, home = setup(table.concat({
            "[board]",
            'backend = "local"',
            'path = "' .. path .. '"',
            "",
        }, "\n"))
        local out, code = dev(root, home, { "board", "ls" })
        eq(code, 1, path)
        ok(out:find("The `path` setting of `[board]` must be a relative path", 1, true), out)
    end
    local root, home = setup(table.concat({
        "[board]",
        'backend = "pomb"',
        'path = ".dev/board.json"',
        "",
    }, "\n"))
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find('only applies to `backend = "local"`.', 1, true), out)
end)

test("a local board's name has to make a file name unless a path is set", function()
    local root, home = setup(table.concat({
        "[board]",
        'backend = "local"',
        'name = "a/b"',
        "",
    }, "\n"))
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find("name must be letters, digits", 1, true), out)
end)

test("init refuses --admin on a local board and a different --name", function()
    local root, home = setup(LOCAL_PROJECT)
    local out, code = dev(root, home, { "board", "init", "--admin" })
    eq(code, 2, out)
    out, code = dev(root, home, { "board", "init", "--name", "other" })
    eq(code, 2, out)
end)

test("sync on a local board says there is nothing to sync", function()
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "sync" })
    eq(code, 1)
    eq(out, "A local board has nothing to sync.\n")
end)

test("wait on a local board says there is nothing to wait on", function()
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "wait", "--for", Column.READY })
    eq(code, 1)
    eq(out, "A local board has nothing to wait on.\n")
end)

test("six processes writing at once lose no card", function()
    -- Add six cards from six processes at once
    local root, home = local_board()
    local script = string.format(
        'for i in 1 2 3 4 5 6; do %s board add "card $i" --problem x --change x --out-of-scope y --size 1 --done-when a & done; wait',
        dev_os.quote(runtime.exe)
    )
    local out, code = dev_os.capture({ "sh", "-c", script }, {
        cwd = root,
        stderr = "stdout",
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            DEV_SELF = runtime.exe,
        },
    })
    eq(code, 0, out)

    -- Expect six cards with six distinct ids
    local doc = document(file_of(home))
    eq(#doc.cards, 6)
    local ids = {}
    for _, card in ipairs(doc.cards) do
        ids[card.id] = true
    end
    local count = 0
    for _ in pairs(ids) do
        count = count + 1
    end
    eq(count, 6)

    -- Expect only the board file and its lock left behind
    eq(fs.list(home .. "/state/dev/boards"), { "mine.json", "mine.json.lock" })
end)

test("six simultaneous session --orders calls leave one open run card", function()
    -- Run six session --orders calls at once
    local root, home = local_board()
    local script = string.format(
        'for i in 1 2 3 4 5 6; do %s board session --orders "go" 2>&1 || echo "exit $?" & done; wait',
        dev_os.quote(runtime.exe)
    )
    local out, code = dev_os.capture({ "sh", "-c", script }, {
        cwd = root,
        stderr = "stdout",
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            DEV_AGENT = "dotfiles/one",
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            DEV_SELF = runtime.exe,
        },
    })
    eq(code, 0, out)

    -- Expect exactly one open run card
    local runs = 0
    for _, card in ipairs(document(file_of(home)).cards) do
        if #card.labels > 0 then
            runs = runs + 1
        end
    end
    eq(runs, 1, out)

    -- Expect the five other calls to lose and fail
    local losers = select(2, out:gsub("already has the run card", ""))
    eq(losers, 5, out)
    local failed = select(2, out:gsub("exit 1", ""))
    eq(failed, 5, out)
end)

local WORKING_EXPORT = '{"tasks":['
    .. support.pomb_export_task({
        id = ID_A,
        name = "First",
        column_id = support.column_id(Column.PROGRESS),
        color_id = YELLOW_ID,
        description = "## Problem\\nx\\n\\n## Change\\n- x\\n\\n## Out of scope\\nnone",
        subtasks = '[{"id":"s1","name":"a (reviewer judgement)","done":false},'
            .. '{"id":"s2","name":"b (reviewer judgement)","done":false},'
            .. '{"id":"s3","name":"c (reviewer judgement)","done":false}]',
        holder = "dotfiles/one",
    })
    .. ","
    .. support.pomb_export_task({
        id = ID_B,
        name = "Second",
        column_id = READY_COLUMN,
        position = 2,
        color_id = false,
    })
    .. "]}"

local QUEUED = "queued: Pomb unreachable, will sync\n"

test("writes while Pomb is unreachable are queued and the queue is private", function()
    -- Take Pomb down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))

    -- Write a move, a note, an add, a size and a label while it is down
    local out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    eq(out, QUEUED)
    eq(code, 0)
    out = pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "kept", "words" })
    eq(out, QUEUED)
    out = pomb_dev(root, home, {
        "board",
        "add",
        "Later",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
        "--label",
        "docs",
    })
    eq(out, QUEUED)
    out = pomb_dev(root, home, { "board", "size", ID_B:sub(1, 8), "3" })
    eq(out, QUEUED)
    out = pomb_dev(root, home, { "board", "label", ID_B:sub(1, 8), "+x" })
    eq(out, QUEUED)

    -- Read back the queue, its modes and Pomb's call log
    local entries = document(queue_path(home))
    eq(#entries, 5)
    eq(entries[1].sub, "move")
    eq(entries[1].args, { ID_A:sub(1, 8), Column.REVIEW })
    eq(entries[2].args, { ID_A:sub(1, 8), "kept", "words" })
    eq(entries[3].sub, "add")
    eq(mode(queue_path(home)), "600")
    eq(mode(home .. "/state/dev/boards"), "700")
    ok(not assert(fs.read(queue_path(home))):find(TOKEN, 1, true), "no token in the queue")
    eq(calls(root), "")
end)

test("a queued note keeps its kind and role", function()
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    local args = { ID_A:sub(1, 8), "--kind", "decision", "--as", "reviewer", "kept" }
    eq(pomb_dev(root, home, { "board", "note", table.unpack(args) }), QUEUED)
    eq(document(queue_path(home))[1].args, args)
end)

test("a queued discard replays its move without the outcome check", function()
    -- Serve a card whose detail read fails once
    local root, home = pomb()
    assert(fs.write(root .. "/export.json", '{"tasks":[' .. support.pomb_export_task({
        id = ID_A,
        name = "First",
        column_id = READY_COLUMN,
        color_id = YELLOW_ID,
        description = "## Problem\\nx\\n\\n## Change\\n- x\\n\\n## Out of scope\\nnone",
        subtasks = '[{"id":"s1","name":"Never works","done":false}]',
    }) .. "]}"))
    assert(fs.write(root .. "/detail_once", ""))

    -- Discard the card and see the write queue
    local out, code =
        pomb_dev(root, home, { "board", "discard", ID_A:sub(1, 8), "--reason", "Dropped" })
    eq(code, 0, out)
    eq(out, QUEUED)

    -- Sync once Pomb answers and see the move replayed
    assert(fs.remove(root .. "/detail_once"))
    SERVERS[root] = support.fake_http({})
    out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced discard_move aaaaaaaa", 1, true), out)
    ok(calls(root):find("/move", 1, true), calls(root))
end)

test("a move to Done is refused and not queued while Pomb is unreachable", function()
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    local out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.DONE })
    eq(code, 1, out)
    ok(out:find("Board unavailable", 1, true), out)
    eq(fs.exists(queue_path(home)), false)
end)

test("after a gateway error only a change that is safe to repeat is queued", function()
    -- Make Pomb answer with a gateway error and queue a repeatable move
    local root, home = pomb()
    assert(fs.write(root .. "/gateway", ""))
    local out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    eq(out, QUEUED)
    eq(code, 0)

    -- Refuse a note and an add that a repeat would duplicate
    out, code = pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "once" })
    eq(code, 1, out)
    out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Once",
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
    eq(code, 1, out)

    -- Keep only the move in the queue
    eq(#document(queue_path(home)), 1)
end)

test("a hand-edited board file keeps its other keys and gets its name back", function()
    -- Hand-edit the board file to drop its name and add a key
    local root, home = local_board()
    local doc = document(file_of(home))
    doc.name = nil
    doc.note = "kept"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Add a card through the CLI
    dev(root, home, {
        "board",
        "add",
        "One",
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

    -- Check the extra key survived and the name came back
    doc = document(file_of(home))
    eq(doc.note, "kept")
    eq(doc.name, "mine")
end)

test("a tracked board leaves no lock file in the project", function()
    local root, home = local_board(table.concat({
        "[board]",
        'backend = "local"',
        'path = ".dev/board.json"',
        "",
    }, "\n"))
    dev(root, home, {
        "board",
        "add",
        "One",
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
    eq(fs.list(root .. "/.dev"), { "board.json", "config.toml" })
end)

test("show reads the epic and the children of a card from the task view", function()
    local root, home = pomb()
    local out, code = pomb_dev(root, home, { "board", "show", ID_A:sub(1, 8) })
    eq(code, 0, out)
    ok(out:find("\nparent: bbbbbbbb Epic\nchildren: 1 of 3 done\n\n", 1, true), out)
end)

test("a locked pass queues a write the same way", function()
    local root, home = pomb({ locked = true })
    local out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    eq(out, QUEUED)
    eq(code, 0)
    eq(#document(queue_path(home)), 1)
end)

test("reads, usage errors and refusals are not queued", function()
    -- Take Pomb down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))

    -- Fail a read instead of queueing it
    local out, code = pomb_dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find("Cannot reach", 1, true), out)

    -- Fail a bad move, a bad note and a take without queueing them
    out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), "nowhere" })
    eq(code, 2, out)
    out, code = pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "--edit", "aaaaaaaa", "x" })
    eq(code, 1, out)
    out, code = pomb_dev(root, home, { "board", "take", ID_A:sub(1, 8) })
    eq(code, 1, out)
    eq(fs.exists(queue_path(home)), false)
end)

test("queued add --board replays on the named board with its flags as typed", function()
    -- Serve a second board and take Pomb down
    local root, home = pomb()
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-3","name":"ci","archived":false}]'
        )
    )
    assert(
        fs.write(
            root .. "/ci.json",
            '{"id":"board-3","name":"ci","columns":[{"id":"col-ci-backlog","name":"'
                .. support.COLUMN_NAME.BACKLOG
                .. '"}]}'
        )
    )
    assert(fs.write(root .. "/down", ""))

    -- Queue an add aimed at the second board
    local args = {
        "Later",
        "--board",
        "ci",
        "--blocked-by",
        ID_B:sub(1, 8),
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
    }
    local words = { "board", "add" }
    for _, word in ipairs(args) do
        words[#words + 1] = word
    end
    local out, code = pomb_dev(root, home, words)
    eq(out, QUEUED)
    eq(code, 0)
    local entries = document(queue_path(home))
    eq(#entries, 1)
    eq(entries[1].sub, "add")
    eq(entries[1].args, args)

    -- Bring Pomb back and replay the add on that board
    assert(fs.remove(root .. "/down"))
    out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced add", 1, true), out)
    local bodies = sent_bodies(root)
    ok(bodies:find("col-ci-backlog", 1, true), bodies)
    ok(calls(root):find("/api/boards/board-3", 1, true), calls(root))
end)

test("a crossboard note replays on the named board once Pomb is back", function()
    -- Serve a second board and take Pomb down
    local root, home = pomb()
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-3","name":"ci","archived":false}]'
        )
    )
    assert(
        fs.write(
            root .. "/ci.json",
            '{"id":"board-3","name":"ci","columns":[{"id":"col-ci-backlog","name":"'
                .. support.COLUMN_NAME.BACKLOG
                .. '"}]}'
        )
    )
    assert(fs.write(root .. "/down", ""))

    -- Queue a note aimed at the second board
    local args = { ID_A:sub(1, 8), "--board", "ci", "kept", "words" }
    local out, code = pomb_dev(root, home, { "board", "note", table.unpack(args) })
    eq(out, QUEUED)
    eq(code, 0)
    local entries = document(queue_path(home))
    eq(#entries, 1)
    eq(entries[1].sub, "note")
    eq(entries[1].args, args)

    -- Bring Pomb back and replay the note on that board
    assert(fs.remove(root .. "/down"))
    out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    ok(out:find("synced note aaaaaaaa", 1, true), out)
    ok(calls(root):find("/api/boards/board-3", 1, true), calls(root))
    local note_call = "POST /api/tasks/" .. ID_A .. "/comments"
    ok(calls(root):find(note_call, 1, true), calls(root))
    ok(sent_bodies(root):find("kept words", 1, true), "note body was not sent")
    local left = fs.exists(queue_path(home)) and document(queue_path(home)) or {}
    eq(#left, 0)
end)

test("link posts to the task and queues while Pomb is unreachable", function()
    -- Link two cards while Pomb answers
    local root, home = pomb()
    local out, code =
        pomb_dev(root, home, { "board", "link", ID_A:sub(1, 8), "blocks", ID_B:sub(1, 8) })
    eq(code, 0, out)
    eq(out, "linked aaaaaaaa blocks bbbbbbbb\n")
    ok(calls(root):find("/api/tasks/" .. ID_A .. "/links", 1, true), calls(root))
    eq(sent_bodies(root), '{"kind":"blocks","target_id":"' .. ID_B .. '"}\n')

    -- Link again while Pomb is down and see the write queue
    assert(fs.write(root .. "/down", ""))
    out, code = pomb_dev(root, home, { "board", "link", ID_B:sub(1, 8), "related", ID_A:sub(1, 8) })
    eq(out, QUEUED)
    eq(code, 0)
    local entries = document(queue_path(home))
    eq(#entries, 1)
    eq(entries[1].sub, "link")
    eq(entries[1].args, { ID_B:sub(1, 8), "related", ID_A:sub(1, 8) })

    -- Bring Pomb back and replay the link
    assert(fs.remove(root .. "/down"))
    out = pomb_dev(root, home, { "board", "sync" })
    eq(out, "synced link bbbbbbbb\nsynced\n")
    ok(calls(root):find("/api/tasks/" .. ID_B .. "/links", 1, true), calls(root))
end)

local WAITING = table.concat({
    "## Problem",
    "waiting plan",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
}, "\n")

test("edit patches the task, and a queued edit replays with its text", function()
    -- Edit a card from a file while Pomb answers
    local root, home = pomb()
    assert(fs.write(
        root .. "/plan.md",
        table.concat({
            "## Problem",
            "new plan",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n")
    ))
    local out, code =
        pomb_dev(root, home, { "board", "edit", ID_A:sub(1, 8), "--file", root .. "/plan.md" })
    eq(code, 0, out)
    eq(out, "edited aaaaaaaa\n")
    ok(calls(root):find("/api/tasks/" .. ID_A .. "\n", 1, true), calls(root))
    eq(
        sent_bodies(root),
        '{"description":"## Problem\\nnew plan\\n\\n## Change\\n- x\\n\\n## Out of scope\\nnone"}\n'
    )

    -- Edit another card from stdin while Pomb is down and see the text queue
    assert(fs.write(root .. "/down", ""))
    sync(root, home)
    out, code = support.dev(root, { "board", "edit", ID_B:sub(1, 8) }, {
        env = env_of(home, { ROOT = root }),
        input = WAITING .. "\n",
    })
    eq(out, QUEUED)
    eq(code, 0)
    local entries = document(queue_path(home))
    eq(#entries, 1)
    eq(entries[1].sub, "edit")
    eq(entries[1].args, { ID_B:sub(1, 8), WAITING })

    -- Bring Pomb back and replay the edit
    assert(fs.remove(root .. "/down"))
    out = pomb_dev(root, home, { "board", "sync" })
    eq(out, "synced edit bbbbbbbb\nsynced\n")
    ok(calls(root):find("/api/tasks/" .. ID_B .. "\n", 1, true), calls(root))
end)

test("a local board replaces a card's checks and then lets it enter Ready", function()
    -- Plan a card that has no checks row yet
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Bare",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))
    local file = root .. "/v1.md"
    assert(fs.write(file, PLANNED))
    assert(dev(root, home, { "board", "edit", a, "--file", file }))
    add_outcomes(root, home, a)

    -- Refuse the move into Ready
    local out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1)

    -- Set the checks and read them back
    out, code = dev(root, home, { "board", "checks", a, "dev lint", "dev test" })
    eq(code, 0, out)
    eq(out, "set checks " .. a .. ", 2 rows\n")
    eq(document(file_of(home)).cards[1].checks, { "dev lint", "dev test" })
    out = dev(root, home, { "board", "show", a })
    ok(out:find("\n\nchecks:\n- dev lint\n- dev test\n\n", 1, true), out)

    -- Enter Ready, then replace the rows
    out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "checks", a, "dev fmt" })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].checks, { "dev fmt" })

    -- Reject an empty list and keep the rows
    out, code = dev(root, home, { "board", "checks", a })
    eq(code, 2)
    eq(document(file_of(home)).cards[1].checks, { "dev fmt" })
end)

test("a local board keeps a single-quoted row byte for byte", function()
    -- Plan a card and write a row whose quoted word holds a space, a double quote and a backslash
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Quoted",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))
    local row = [[echo 'a "b" \c']]
    local out, code = dev(root, home, { "board", "checks", a, "dev lint", row })
    eq(code, 0, out)

    -- Read the row back from the stored card and from show
    eq(document(file_of(home)).cards[1].checks, { "dev lint", row })
    out = dev(root, home, { "board", "show", a })
    ok(out:find("\n- " .. row .. "\n", 1, true), out)
end)

test("a queued checks replaces the rows when Pomb answers again", function()
    -- Take Pomb down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))

    -- Queue a checks write
    local out, code = pomb_dev(root, home, { "board", "checks", ID_A:sub(1, 8), "dev lint" })
    eq(out, QUEUED)
    eq(code, 0)
    local entries = document(queue_path(home))
    eq(entries[1].sub, "checks")
    eq(entries[1].args, { ID_A:sub(1, 8), "dev lint" })

    -- Bring Pomb back and replay the rows
    assert(fs.remove(root .. "/down"))
    out = pomb_dev(root, home, { "board", "sync" })
    eq(out, "synced checks aaaaaaaa\nsynced\n")
    ok(sent_bodies(root):find('"runner.checks":[{"run":"dev lint"}]', 1, true))
end)

test("a local board stores a card's allow, tests and paths and shows them", function()
    -- Add a bare card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Bare",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))

    -- Store its allow list as the lead, tests and files
    local lead = { DEV_AGENT = "dotfiles/lead/1" }
    local out, code = dev(
        root,
        home,
        { "board", "allow", a, "ci-edits", "test-edits", "--reason", "tests only" },
        lead
    )
    eq(code, 0, out)
    eq(out, "set allow " .. a .. ", ci-edits test-edits\n")
    eq(document(file_of(home)).cards[1].allow, { "ci-edits", "test-edits" })
    out, code = dev(root, home, { "board", "tests", a, "one", "tests::two" })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].tests, "one\ntests::two")
    out, code = dev(root, home, { "board", "paths", a, "src/a.rs" })
    eq(code, 0, out)
    eq(document(file_of(home)).cards[1].files, "src/a.rs")

    -- Show them on the card
    out = dev(root, home, { "board", "show", a })
    ok(
        out:find(
            "allow:\n- ci-edits\n- test-edits\n\ntests:\n- one\n- tests::two\n\nfiles:\n- src/a.rs\n\n",
            1,
            true
        ),
        out
    )

    -- Clear the allow list and refuse a bad value
    out, code = dev(root, home, { "board", "allow", a, "none", "--reason", "spent" }, lead)
    eq(code, 0, out)
    eq(out, "cleared allow " .. a .. "\n")
    eq(document(file_of(home)).cards[1].allow, nil)
    out, code = dev(root, home, { "board", "allow", a, "everything", "--reason", "why" }, lead)
    eq(code, 2)
    eq(document(file_of(home)).cards[1].allow, nil)
end)

test("a lead sets allow with a reason note", function()
    -- Add a card and set its allow field as the lead
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Bare",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))
    local out, code = dev(
        root,
        home,
        { "board", "allow", a, "test-edits", "--reason", "the card edits tests" },
        { DEV_AGENT = "dotfiles/lead/1" }
    )
    eq(code, 0, out)

    -- Show the decision note that names the lead and the reason
    out = dev(root, home, { "board", "show", a })
    ok(
        out:find(
            "dotfiles/lead/1 sets this card's allow field to test-edits, "
                .. "reason: the card edits tests",
            1,
            true
        ),
        out
    )
    ok(out:find("decision", 1, true), out)
end)

test("allow without a reason is a usage error", function()
    -- Set the allow field once as the lead
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Bare",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))
    local lead = { DEV_AGENT = "dotfiles/lead/1" }
    local out, code =
        dev(root, home, { "board", "allow", a, "test-edits", "--reason", "first" }, lead)
    eq(code, 0, out)

    -- Leave the reason out for a set and for none
    out, code = dev(root, home, { "board", "allow", a, "ci-edits" }, lead)
    eq(code, 2, out)
    ok(out:find("--reason", 1, true), out)
    out, code = dev(root, home, { "board", "allow", a, "none" }, lead)
    eq(code, 2, out)
    ok(out:find("--reason", 1, true), out)

    -- Keep the field as it was
    eq(document(file_of(home)).cards[1].allow, { "test-edits" })
end)

test("queued allow, tests and paths replace the fields when Pomb answers again", function()
    -- Take Pomb down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))

    -- Queue an allow, a tests and a files write
    local id = ID_A:sub(1, 8)
    local lead = { DEV_AGENT = "dotfiles/lead/1" }
    local out, code =
        pomb_dev(root, home, { "board", "allow", id, "test-edits", "--reason", "why" }, lead)
    eq(out, QUEUED)
    eq(code, 0)
    out = pomb_dev(root, home, { "board", "tests", id, "one" }, lead)
    eq(out, QUEUED)
    out = pomb_dev(root, home, { "board", "paths", id, "src/a.rs" }, lead)
    eq(out, QUEUED)

    -- Read back the queue
    local entries = document(queue_path(home))
    eq(#entries, 3)
    eq(entries[1].sub, "allow")
    eq(entries[1].args, { id, "test-edits", "--reason", "why" })

    -- Bring Pomb back and replay the fields as the lead
    assert(fs.remove(root .. "/down"))
    out = pomb_dev(root, home, { "board", "sync" }, lead)
    eq(out, "synced allow aaaaaaaa\nsynced tests aaaaaaaa\nsynced paths aaaaaaaa\nsynced\n")
    local bodies = sent_bodies(root)
    ok(bodies:find('"runner.allow":["test-edits"]', 1, true), bodies)
    ok(
        bodies:find(
            "dotfiles/lead/1 sets this card's allow field to test-edits, reason: why",
            1,
            true
        ),
        bodies
    )
    ok(bodies:find('"runner.tests":"one"', 1, true), bodies)
    ok(bodies:find('"runner.files":"src/a.rs"', 1, true), bodies)
end)

test("a gateway error still queues an edit, which is safe to repeat", function()
    local root, home = pomb()
    assert(fs.write(root .. "/plan.md", "again\n"))
    assert(fs.write(root .. "/gateway", ""))
    local out, code =
        pomb_dev(root, home, { "board", "edit", ID_A:sub(1, 8), "--file", root .. "/plan.md" })
    eq(out, QUEUED)
    eq(code, 0)
end)

test("sync replays the queue in order and empties it", function()
    -- Queue a move, a note and an add while Pomb is down
    local root, home = pomb()
    assert(fs.write(root .. "/export.json", WORKING_EXPORT))
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    pomb_dev(root, home, { "board", "note", ID_B:sub(1, 8), "hello" })
    pomb_dev(root, home, {
        "board",
        "add",
        "Later",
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

    -- Bring Pomb back and sync the queue empty
    assert(fs.remove(root .. "/down"))
    local out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 0, out)
    eq(out, "synced move aaaaaaaa\nsynced note bbbbbbbb\nsynced add Later\nsynced\n")
    eq(fs.exists(queue_path(home)), false)

    -- Check the calls went out in queue order
    local log = calls(root)
    local move = assert(log:find("POST [^\n]*/move", 1))
    local note = assert(log:find("POST [^\n]*/comments", 1))
    local add = assert(log:find("POST [^\n]*/api/tasks\n", 1))
    ok(move < note and note < add, log)

    -- Sync again with nothing queued
    out = pomb_dev(root, home, { "board", "sync" })
    eq(out, "Nothing is queued.\n")
end)

test("a replay Pomb refuses is reported and dropped, the rest still go", function()
    -- Queue a move to a missing card and a good note
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "move", "deadbeef", Column.REVIEW })
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "still goes" })

    -- Bring Pomb back and sync
    assert(fs.remove(root .. "/down"))
    local out, code = pomb_dev(root, home, { "board", "sync" })

    -- Report the dropped move and replay the note
    eq(code, 0, out)
    ok(out:find("dropped move deadbeef: No card starts with deadbeef.", 1, true), out)
    ok(out:find("synced note aaaaaaaa", 1, true), out)
    eq(fs.exists(queue_path(home)), false)
end)

test("a sync that finds Pomb still down keeps every change queued", function()
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "second" })
    local out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 1)
    eq(out, "Pomb is still unreachable, move aaaaaaaa stays queued\nqueued: 2\n")
    eq(#document(queue_path(home)), 2)
end)

test("any pomb command syncs a waiting queue first", function()
    -- Queue a note while Pomb is down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })

    -- Bring Pomb back and list the board
    assert(fs.remove(root .. "/down"))
    local out, code = pomb_dev(root, home, { "board", "ls" })
    eq(code, 0, out)
    ok(out:find("synced note aaaaaaaa", 1, true), out)
    ok(out:find("First", 1, true), out)
    eq(fs.exists(queue_path(home)), false)

    -- Check the replay went out before the read
    local log = calls(root)
    ok(log:find("POST [^\n]*/comments\nGET [^\n]*/tasks%?limit=1000&column_id=col%-backlog\n"), log)
    eq(log:find("export-data", 1, true), nil)
end)

test("status syncs a waiting queue and reports what is left", function()
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })
    local out = pomb_dev(root, home, { "board", "status" })
    eq(
        out,
        `backend: pomb\nboard: dotfiles\npomb: {root}/bin/pomb\nPomb is still unreachable, note aaaaaaaa stays queued\nqueued: 1\nThe epics in flight could not be read: Board unavailable: Cannot reach http://127.0.0.1:1 (curl exit 7): 127.0.0.1: io: Connection refused (os error 111).\n`
    )
end)

test("status sends a waiting write to Pomb and prints no queued line once it is gone", function()
    -- Queue a note while Pomb is down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })

    -- Bring Pomb back and read the status
    assert(fs.remove(root .. "/down"))
    local out, code = pomb_dev(root, home, { "board", "status" })

    -- Expect the note sent, the queue emptied and no count left
    eq(code, 0, out)
    ok(out:find("synced note aaaaaaaa", 1, true), out)
    eq(out:find("queued:", 1, true), nil, out)
    ok(calls(root):find("POST [^\n]*/comments\n"), calls(root))
    eq(fs.exists(queue_path(home)), false)
end)

test("status with an empty queue and no --all only reads the board", function()
    -- Leave an empty queue file behind
    local root, home = pomb()
    assert(fs.mkdir(home .. "/state/dev/boards", { parents = true }))
    assert(fs.write(queue_path(home), "[]\n"))

    -- Read the status and expect reads of the board and no write
    local out, code = pomb_dev(root, home, { "board", "status" })
    eq(code, 0, out)
    eq(out, `backend: pomb\nboard: dotfiles\npomb: {root}/bin/pomb\n`)
    eq(
        calls(root),
        table.concat({
            "GET /api/boards",
            "GET /api/boards/board-1",
            "GET /api/boards/board-1/colors",
            "GET /api/boards/board-1/tasks?limit=1000&column_id=col-backlog",
            "GET /api/boards/board-1/tasks?limit=1000&column_id=col-ready",
            "GET /api/boards/board-1/tasks?limit=1000&column_id=col-progress",
            "GET /api/boards/board-1/tasks?limit=1000&column_id=col-review",
            "GET /api/boards/board-1/tasks?limit=1000&column_id=col-done",
            "",
        }, "\n")
    )
end)

local function bad_queue(text)
    local root, home = pomb()
    assert(fs.mkdir(home .. "/state/dev/boards", { parents = true }))
    assert(fs.write(queue_path(home), text))
    return root, home
end

test("sync on a malformed queue is an error that names the line and keeps the file", function()
    local root, home = bad_queue(table.concat({
        '[{"sub":"move",',
        '"args":["aaaaaaaa" "' .. Column.REVIEW .. '"]}]',
        "",
    }, "\n"))
    local out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 1)
    ok(out:find(queue_path(home) .. ":2: ", 1, true), out)
    ok(out:find("left in place", 1, true), out)
    ok(not out:find("Nothing is queued", 1, true), out)
    ok(assert(fs.read(queue_path(home))):find('"' .. Column.REVIEW .. '"]}]', 1, true))
    eq(calls(root), "")
end)

test("sync on an unreadable queue names the file and the system's reason", function()
    local root, home = pomb()
    assert(fs.mkdir(queue_path(home), { parents = true }))
    local out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 1)
    ok(out:find("Cannot read the queue at " .. queue_path(home) .. ". ", 1, true), out)
    ok(out:find("The queue is left in place.", 1, true), out)
end)

test("a queue that is not a list of commands is malformed", function()
    local root, home = bad_queue('{"sub":"move"}\n')
    local out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 1)
    ok(out:find(":1: not a list of queued commands", 1, true), out)
    root, home = bad_queue('[{"sub":"move","args":["a"]},"oops"]\n')
    out, code = pomb_dev(root, home, { "board", "sync" })
    eq(code, 1)
    ok(out:find("entry 2 is not a queued command", 1, true), out)
end)

test("a queued command dev no longer has is dropped with its name and card", function()
    -- Queue the old name of a renamed command
    local root, home = bad_queue('[{"sub":"files","args":["aaaaaaaa","src/a.rs"]}]\n')

    -- Sync and read the sentence that names the command and the card
    local out = pomb_dev(root, home, { "board", "sync" })
    ok(
        out:find(
            "dropped files aaaaaaaa: dev no longer has that command. Run it again by its new name.",
            1,
            true
        ),
        out
    )
    eq(fs.exists(queue_path(home)), false)
end)

test("another command warns about a malformed queue, runs and keeps the file", function()
    -- Start with a queue that is not JSON
    local root, home = bad_queue("not json")

    -- List the board and see the warning
    local out, code = pomb_dev(root, home, { "board", "ls" })
    eq(code, 0, out)
    ok(out:find(queue_path(home) .. ":1: ", 1, true), out)
    ok(out:find("First", 1, true), out)
    eq(assert(fs.read(queue_path(home))), "not json")

    -- Read the status and see the file left in place
    out, code = pomb_dev(root, home, { "board", "status" })
    eq(code, 0, out)
    ok(out:find("left in place", 1, true), out)
    eq(assert(fs.read(queue_path(home))), "not json")
end)

test("a write that cannot reach Pomb does not overwrite a malformed queue", function()
    local root, home = bad_queue("not json")
    assert(fs.write(root .. "/down", ""))
    local out, code = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })
    eq(code, 1, out)
    ok(out:find("could not be queued", 1, true), out)
    eq(assert(fs.read(queue_path(home))), "not json")
end)

test("a change that cannot be queued prints both sentences once", function()
    -- Take Pomb down over a malformed queue and write
    local root, home = bad_queue("not json")
    assert(fs.write(root .. "/down", ""))
    local out = pomb_dev(root, home, { "board", "move", ID_A:sub(1, 8), Column.REVIEW })

    -- Count each sentence once
    local _, queued = out:gsub("The change could not be queued%. ", "")
    eq(queued, 1, out)
    local _, backend = out:gsub("%(curl exit 7%): [^\n]*%. The change", "")
    eq(backend, 1, out)

    -- Check the file is named and the message ends cleanly
    ok(out:find(queue_path(home) .. ":1: ", 1, true), out)
    ok(not out:find(".. ", 1, true), out)
    ok(out:find("%.%s*$"), out)
end)

test("a malformed queue file hands drain and push the malformed reason", function()
    -- Write a queue file that is not JSON
    local queue = require("@dev/board/queue")
    local pending = queue.new("unit")
    pending.path = support.tempdir() .. "/unit.queue"
    assert(fs.write(pending.path, "not json"))

    -- Drain it and get the reason
    local drained, message, reason = pending:drain(function()
        return queue.Replay.DONE
    end)
    eq(drained, nil)
    ok(message:find(pending.path .. ":1: ", 1, true), message)
    eq(reason, queue.Reason.MALFORMED)

    -- Push onto it and get the same reason
    local pushed
    pushed, message, reason = pending:push("move", { "aaaaaaaa" })
    eq(pushed, nil)
    eq(reason, queue.Reason.MALFORMED)
end)

test("a local board never queues", function()
    local root, home = local_board()
    dev(root, home, {
        "board",
        "add",
        "One",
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
    eq(fs.exists(home .. "/state/dev/boards/mine.queue"), false)
end)

local PROBE = table.concat({
    'local command = require("@dev/command")',
    'local board = require("@dev/board")',
    "return command({",
    '    summary = "Read the board through the api",',
    '    args = { { name = "card" } },',
    "    run = function(_, args, ctx)",
    "        local found = assert(board.find({ root = ctx.root }))",
    "        if args.card then",
    "            print(`card {assert(found:find_card(args.card)).card.name}`)",
    "        end",
    "        local count, why = found:queued()",
    "        print(`queued {count} {why}`)",
    "        local who, reason, kind = found:whoami()",
    "        if who then",
    '            local boards = if type(who.boards) == "table"',
    '                then table.concat(who.boards, ",")',
    "                else who.boards",
    "            print(`who {who.kind} {boards} {who.expires}`)",
    "        else",
    "            print(`nowho {reason}`)",
    "            print(`kind {kind}`)",
    "        end",
    "        return 0",
    "    end,",
    "})",
    "",
}, "\n")

local WHO = '{"kind":"token","name":"dotfiles/implementer/x/1","scope":"write",'
    .. '"expires_at":4102444800,"role_name":"implementer","permissions":["cards.read"],'
    .. '"boards":[{"id":"board-1","name":"dotfiles"}]}'

---Read the board through a command that uses `@dev/board` and prints what it saw.
local function probe(root, home, card)
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    assert(fs.write(root .. "/.dev/commands/boardprobe.luau", PROBE))
    return pomb_dev(root, home, { "boardprobe", card })
end

test("a queued note stays queued and unsent after the api reads the board", function()
    -- Queue a note while Pomb is down, then bring it back
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })
    local before = assert(fs.read(queue_path(home)))
    assert(fs.remove(root .. "/down"))

    -- Read the card and the queue through @dev/board
    local out, code = probe(root, home, ID_A:sub(1, 8))
    eq(code, 0, out)
    ok(out:find("card First\n", 1, true), out)
    ok(out:find("queued 1 nil\n", 1, true), out)

    -- Check the queue is as it was and nothing was posted
    eq(assert(fs.read(queue_path(home))), before)
    eq(calls(root):find("POST", 1, true), nil, calls(root))
end)

test(
    "the api's whoami reads the credential and leaves the queue and Pomb's writes alone",
    function()
        -- Queue a note while Pomb is down, then bring it back with a credential to read
        local root, home = pomb()
        assert(fs.write(root .. "/down", ""))
        pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })
        local before = assert(fs.read(queue_path(home)))
        assert(fs.remove(root .. "/down"))
        assert(fs.write(root .. "/who.json", WHO))

        -- Ask who it is through @dev/board
        local out, code = probe(root, home, ID_A:sub(1, 8))
        eq(code, 0, out)
        ok(out:find("who token dotfiles 4102444800\n", 1, true), out)
        ok(not out:find(TOKEN, 1, true), "no token in the output")
        ok(calls(root):find("GET /api/v1/auth/whoami", 1, true), calls(root))

        -- Check the queue is as it was and nothing was posted
        eq(assert(fs.read(queue_path(home))), before)
        eq(calls(root):find("POST", 1, true), nil, calls(root))
    end
)

test("a local board answers queued 0 and no credential through the api", function()
    local root, home = local_board()
    local out, code = probe(root, home)
    eq(code, 0, out)
    ok(out:find("queued 0 nil\n", 1, true), out)
    ok(out:find("nowho This board holds no credential.\n", 1, true), out)
    ok(out:find("kind " .. board.WhoamiReason.NO_CREDENTIAL .. "\n", 1, true), out)
end)

test("a malformed queue answers nil and its sentence through the api and stays", function()
    local root, home = bad_queue("not json")
    local out, code = probe(root, home)
    eq(code, 0, out)
    ok(out:find("queued nil " .. queue_path(home) .. ":1: ", 1, true), out)
    eq(assert(fs.read(queue_path(home))), "not json")
    eq(calls(root):find("POST", 1, true), nil, calls(root))
end)

test("a local board stores checks on the card and show lists them", function()
    -- Add a card with two checks
    local root, home = local_board()
    local out, code = dev(root, home, {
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
        "--checks",
        "dev lint",
        "--checks",
        "dev test",
    })
    eq(code, 0, out)

    -- Read the checks off the stored card
    local a = prefix_of(out)
    eq(document(file_of(home)).cards[1].checks, { "dev lint", "dev test" })

    -- Show the card and see them listed
    out = dev(root, home, { "board", "show", a })
    ok(out:find("\n\nchecks:\n- dev lint\n- dev test\n\n", 1, true), out)
end)

test("a local board keeps a card with no checks row out of Ready", function()
    -- Plan a card that has no checks row
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Bare",
        "--column",
        Column.ICEBOX,
        "--problem",
        "x",
        "--size",
        "1",
    })))
    local file = root .. "/v1.md"
    assert(fs.write(file, PLANNED))
    assert(dev(root, home, { "board", "edit", a, "--file", file }))
    add_outcomes(root, home, a)

    -- Refuse the move into Ready
    local out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1)
    ok(out:find("has no checks row", 1, true), out)

    -- Refuse an add straight into Ready without checks
    out, code = dev(root, home, {
        "board",
        "add",
        "Direct",
        "--column",
        Column.READY,
        "--size",
        "1",
        "--description",
        PLANNED,
        "--done-when",
        CHECKED,
        "--done-when",
        CHECKED,
        "--done-when",
        JUDGED,
    })
    eq(code, 2)
    ok(out:find("--checks", 1, true), out)

    -- Keep the checks field out of the board's init text
    out = dev(root, home, { "board", "init" })
    eq(out:find("checks field", 1, true), nil)
end)

test("a board file that is not JSON returns the not_json reason", function()
    -- Write a board file that is not JSON
    local path = support.tempdir() .. "/board.json"
    assert(fs.write(path, "not json"))

    -- Read it through the store
    eq({ store.read(path) }, { nil, nil, board.FileReason.NOT_JSON, path })

    -- Add through a backend and get the sentence
    local backend = localboard.new({ name = "mine", path = path, private = true })
    eq(
        { backend:add("held", support.COLUMN_NAME.ICEBOX, {}) },
        { nil, path .. " is not valid JSON." }
    )
end)

test("a lock failure names the file in a sentence", function()
    -- Block the lock with a directory
    local path = support.tempdir() .. "/board.json"
    assert(fs.mkdir(path .. ".lock", { parents = true }))

    -- Take the lock through the store
    local locked, _, reason, detail = store.locked(path, { private = true }, function() end)
    eq({ locked, reason, detail }, { nil, board.FileReason.LOCK, path })

    -- Add through a backend and get the sentence
    local backend = localboard.new({ name = "mine", path = path, private = true })
    local card, message = backend:add("held", support.COLUMN_NAME.ICEBOX, {})
    eq(card, nil)
    eq(message:sub(1, #path + 14), "Cannot lock " .. path .. ": ")
end)

test("a release names the reason a missing card or an unheld claim is refused", function()
    -- Add a card that nobody holds
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))

    -- Release a card that does not exist
    local released, _, reason, detail = backend:release("no-such-card", 1)
    eq({ released, reason, detail }, { nil, board.ReleaseReason.NO_CARD, "no-such-card" })

    -- Release a card nobody holds
    released, _, reason, detail = backend:release(card.id, 1)
    eq({ released, reason, detail }, { nil, board.ReleaseReason.NOT_HELD, card.id })
end)

test("a release with an expected holder refuses another holder's claim", function()
    -- Add a card and claim it
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    local fence = assert(backend:claim(card.id, "r/third", {}))

    -- Release it as a holder that does not hold it
    local released, message = backend:release(card.id, fence, "r/old")
    eq(released, nil)
    ok(message:find("is held by r/third now, not by r/old", 1, true), message)

    -- Release it as the holder that does
    eq(backend:release(card.id, fence, "r/third"), true)
end)

test("release returns a reason and no message", function()
    -- Add a card that nobody holds
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))

    -- Refuse releases with a reason
    eq(
        { backend:release("no-such-card", 1) },
        { nil, nil, board.ReleaseReason.NO_CARD, "no-such-card" }
    )
    eq({ backend:release(card.id, 1) }, { nil, nil, board.ReleaseReason.NOT_HELD, card.id })

    -- Refuse moves with a reason
    eq({ backend:move(card.id, "No such column") }, { nil, nil, board.MoveReason.NO_COLUMN })
    eq(
        { backend:move(card.id, support.COLUMN_NAME.ICEBOX, { lane = "No such lane" }) },
        { nil, nil, board.MoveReason.NO_LANE }
    )
end)

test("an add with once returns the open card of that name and adds none", function()
    -- Open the board file as a backend
    local _, home = local_board()
    local icebox = support.COLUMN_NAME.ICEBOX
    local backend = localboard.new({
        name = "mine",
        path = file_of(home),
        private = true,
    })

    -- Add with once twice, which adds one card and then finds it
    local first, _, existed = assert(backend:add(board.TURN_NAME, icebox, { once = true }))
    eq(existed, nil)
    local again
    again, _, existed = assert(backend:add(board.TURN_NAME, icebox, { once = true }))
    eq(again.id, first.id)
    eq(existed, true)
    local function count()
        local found = 0
        for _, card in ipairs(document(file_of(home)).cards) do
            found = found + (card.name == board.TURN_NAME and 1 or 0)
        end
        return found
    end
    eq(count(), 1)

    -- A plain add still makes a second card
    local plain = assert(backend:add(board.TURN_NAME, icebox, {}))
    ok(plain.id ~= first.id)
    eq(count(), 2)
end)

test("the local add refuses a second run card of the same name", function()
    -- Open the board file as a backend
    local _, home = local_board()
    local icebox = support.COLUMN_NAME.ICEBOX
    local backend = localboard.new({
        name = "mine",
        path = file_of(home),
        private = true,
    })

    -- A second run card of the same name is refused
    local first = assert(backend:add("run session", icebox, { labels = { board.RUN } }))
    local second, message = backend:add("run session", icebox, { labels = { board.RUN } })
    eq(second, nil)
    ok(message:find("already has the run card", 1, true), message)
    ok(message:find(first.id:sub(1, board.MIN_PREFIX), 1, true), message)
    ok(message:find("session --end", 1, true), message)

    -- A run card of another name is accepted
    assert(backend:add("run other", icebox, { labels = { board.RUN } }))

    -- The name is free again once the first card is Done
    assert(backend:move(first.id, support.COLUMN_NAME.DONE))
    assert(backend:add("run session", icebox, { labels = { board.RUN } }))
end)

test("the local add takes two hand-labelled run cards with a name outside the prefix", function()
    local _, home = local_board()
    local icebox = support.COLUMN_NAME.ICEBOX
    local backend = localboard.new({
        name = "mine",
        path = file_of(home),
        private = true,
    })

    assert(backend:add("session", icebox, { labels = { board.RUN } }))
    assert(backend:add("session", icebox, { labels = { board.RUN } }))
end)

test("blocked leaves out the blocker it is told to except", function()
    -- Add a card and two cards that could block it
    local _, home = local_board()
    local ready = support.COLUMN_NAME.READY
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local blocked = assert(backend:add("blocked", ready, {}))
    local first = assert(backend:add("first", ready, {}))
    local second = assert(backend:add("second", ready, {}))

    -- Block it on the first and except that blocker
    assert(backend:link(blocked.id, "blocked_by", first.id))
    eq({ backend:blocked(blocked.id) }, { true, first.id })
    eq({ backend:blocked(blocked.id, first.id) }, { false })

    -- Block it on the second and see that one reported
    assert(backend:link(blocked.id, "blocked_by", second.id))
    eq({ backend:blocked(blocked.id, first.id) }, { true, second.id })
end)

test("wait on a local board answers at once that there is nothing to wait on", function()
    local backend = require("@dev/board/localboard").new({ name = "mine" })
    local got, message = backend:wait("1", { "task_added" }, 5)
    eq(got, nil)
    eq(message, "A local board has nothing to wait on.")
end)

test("a local board with renamed columns works through the project map", function()
    -- Create a board whose project map renames the columns
    local root, home = local_board(table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "",
        "[board.columns]",
        'backlog = "Inbox"',
        'ready = "Next"',
        'progress = "Doing"',
        'done = "Shipped"',
        "",
    }, "\n"))
    local doc = document(file_of(home))
    local names = {}
    for _, column in ipairs(doc.columns) do
        names[#names + 1] = column.name
    end
    eq(names, {
        support.COLUMN_NAME.ICEBOX,
        "Inbox",
        "Next",
        "Doing",
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        "Shipped",
    })
    eq(doc.columns[9].is_done, true)

    -- Add a card and see it land in the renamed Backlog
    local out = dev(root, home, {
        "board",
        "add",
        "One",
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
    ok(out:find(" Inbox\n", 1, true), out)
    local id = prefix_of(out)

    -- Finish it into the renamed done column and see it hidden
    tick_first(root, home, id)
    out = dev(root, home, { "board", "move", id, Column.DONE })
    eq(out, "moved " .. id .. " to Shipped\n")
    eq(dev(root, home, { "board", "ls" }), "No cards.\n")
    out = dev(root, home, { "board", "ls", "--column", "shipped" })
    ok(out:find("Shipped", 1, true), out)

    -- Move it back toward the renamed Ready
    out = dev(root, home, { "board", "move", id, Column.READY })
    ok(
        out:find(" to Next\n", 1, true)
            or out:find("cannot enter Next", 1, true)
            or out:find("cannot enter Ready", 1, true),
        out
    )
end)

test("a local board with two finished columns hides both and discards into the first", function()
    -- Add an Archive column that counts as finished
    local root, home = local_board()
    local doc = document(file_of(home))
    doc.columns[#doc.columns + 1] = { id = "col-archive", name = "Archive", is_done = true }
    assert(fs.write(file_of(home), json.encode(doc)))

    -- Add two cards
    local first = prefix_of(dev(root, home, {
        "board",
        "add",
        "One",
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
    }))
    local second = prefix_of(dev(root, home, {
        "board",
        "add",
        "Two",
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
    }))

    -- Finish one into each finished column and see both hidden
    tick_first(root, home, first)
    eq(dev(root, home, { "board", "move", first, Column.DONE }), "moved " .. first .. " to Done\n")
    eq(
        dev(root, home, { "board", "move", second, "archive" }),
        "moved " .. second .. " to Archive\n"
    )
    eq(dev(root, home, { "board", "ls" }), "No cards.\n")

    -- Discard a third card into the first finished column
    local third = prefix_of(dev(root, home, {
        "board",
        "add",
        "Three",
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
    }))
    local out = dev(root, home, { "board", "discard", third })
    eq(out, "discarded " .. third .. "\n")
    out = dev(root, home, { "board", "ls", "--column", Column.DONE })
    ok(out:find("Three", 1, true), out)
end)

test("a local board stores the sections --problem, --change and --out-of-scope compose", function()
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Sectioned",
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
    })
    eq(code, 0, out)
    eq(
        document(file_of(home)).cards[1].description,
        "## Problem\nIt breaks.\n\n## Change\n- fix it\n\n## Out of scope\nnothing\n"
    )
end)

test(
    "a local board refuses --description with a section flag and a Backlog add without Problem",
    function()
        -- Refuse a description beside a section flag
        local root, home = local_board()
        local out, code =
            dev(root, home, { "board", "add", "Both", "--description", "text", "--problem", "p" })
        eq(code, 2)
        ok(out:find("--description", 1, true), out)

        -- Refuse a Backlog add with no Problem
        out, code = dev(root, home, { "board", "add", "Bare" })
        eq(code, 2)
        ok(out:find("text under ## Problem", 1, true), out)

        -- Refuse an add with only a Change and leave the board empty
        out, code = dev(root, home, { "board", "add", "OnlyChange", "--change", "- do" })
        eq(code, 2)
        eq(#document(file_of(home)).cards, 0)
    end
)

test("a free-form Icebox card cannot enter Backlog until edit gives it a Problem", function()
    -- Add a free-form Icebox card
    local root, home = local_board()
    local a = prefix_of(
        (
            dev(
                root,
                home,
                { "board", "add", "Idea", "--column", Column.ICEBOX, "--description", "loose" }
            )
        )
    )
    eq(document(file_of(home)).cards[1].description, "loose")

    -- Refuse the move into Backlog for want of a Problem
    local out, code = dev(root, home, { "board", "move", a, Column.BACKLOG })
    eq(code, 1)
    ok(out:find("cannot enter Backlog", 1, true), out)
    ok(out:find("## Problem", 1, true), out)

    -- Give it a Problem through edit and see the next gaps named
    local file = root .. "/plan.md"
    assert(fs.write(
        file,
        table.concat({
            "## Problem",
            "why",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n")
    ))
    out, code = dev(root, home, { "board", "edit", a, "--file", file })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", a, Column.BACKLOG })
    eq(code, 1)
    ok(out:find("a size", 1, true) and out:find("Done when outcomes", 1, true), out)

    -- Fill the gaps and enter Backlog
    out, code = dev(root, home, { "board", "size", a, "1" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "outcome", a, "It works" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", a, Column.BACKLOG })
    eq(code, 0, out)
    eq(out, "moved " .. a .. " to Backlog\n")
end)

test("a local board refuses Ready for a card with an empty Change or Out of scope", function()
    -- Add a card whose Change and Out of scope are empty
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "Thin",
        "--column",
        Column.ICEBOX,
        "--problem",
        "why",
        "--size",
        "1",
        "--checks",
        "dev test",
        "--done-when",
        "a " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "b " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "c " .. board.JUDGEMENT,
    })))

    -- Refuse the move into Ready
    local out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 1)
    ok(out:find("text under ## Change", 1, true), out)
    ok(out:find("text under ## Out of scope", 1, true), out)

    -- Fill both sections through edit
    local file = root .. "/full.md"
    assert(fs.write(
        file,
        table.concat({
            "## Problem",
            "why",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n")
    ))
    out, code = dev(root, home, { "board", "edit", a, "--file", file })
    eq(code, 0, out)

    -- Enter Ready
    out, code = dev(root, home, { "board", "move", a, Column.READY })
    eq(code, 0, out)
end)

test("order puts the named cards first and keeps the rest below on a local board", function()
    -- Add four cards and keep their ids newest first
    local root, home = local_board()
    local ids = {}
    for _, name in ipairs({ "One", "Two", "Three", "Four" }) do
        local out, code = dev(root, home, {
            "board",
            "add",
            name,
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
        eq(code, 0, out)
        table.insert(ids, 1, (prefix_of(out)))
    end

    -- Read the card names out of a listing
    local function names(out)
        local found = {}
        for name in out:gmatch("(%a+)\n") do
            found[#found + 1] = name
        end
        return found
    end
    local out = dev(root, home, { "board", "ls" })
    eq(names(out), { "One", "Two", "Three", "Four" })

    -- Put the named cards first and see the rest keep their order
    local four, three, two, one = ids[1], ids[2], ids[3], ids[4]
    out = dev(root, home, { "board", "order", three, one })
    eq(names(out), { "Three", "One", "Two", "Four" })
    out = dev(root, home, { "board", "ls" })
    eq(names(out), { "Three", "One", "Two", "Four" })
    out = dev(root, home, { "board", "order", four })
    eq(names(out), { "Four", "Three", "One", "Two" })

    -- Refuse a card named twice and leave the order alone
    local code
    out, code = dev(root, home, { "board", "order", one, two, one })
    eq(code, 1, out)
    ok(out:find("twice", 1, true), out)
    out = dev(root, home, { "board", "ls" })
    eq(names(out), { "Four", "Three", "One", "Two" })
end)

test("order refuses cards of two columns before any move and frees a needs:human card", function()
    -- Add two cards and move the second to another column
    local root, home = local_board()
    local out = dev(root, home, {
        "board",
        "add",
        "One",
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
    local one = prefix_of(out)
    out = dev(root, home, {
        "board",
        "add",
        "Two",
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
    local two = prefix_of(out)
    dev(root, home, { "board", "move", two, Column.ICEBOX })

    -- Refuse an order across two columns and leave the listing as it was
    local before = dev(root, home, { "board", "ls" })
    local code
    out, code = dev(root, home, { "board", "order", one, two })
    eq(code, 1, out)
    ok(out:find("one column", 1, true), out)
    eq(dev(root, home, { "board", "ls" }), before)

    -- Hold the second card for the owner and see its ordering freed
    hold_for_owner(home, two)
    out, code = dev(root, home, { "board", "order", two })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", two, Column.ICEBOX })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", two, Column.BACKLOG })
    eq(code, 1, out)
    ok(out:find("needs:human", 1, true), out)
end)

test("a move into an empty column leaves ls ordered by column", function()
    -- Add two cards
    local root, home = local_board()
    dev(root, home, {
        "board",
        "add",
        "One",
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
    local two = prefix_of((dev(root, home, {
        "board",
        "add",
        "Two",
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
    })))

    -- Move the second card into the empty Icebox
    dev(root, home, { "board", "move", two, Column.ICEBOX })

    -- See the Icebox card listed first
    local out = dev(root, home, { "board", "ls" })
    ok(out:find("Two", 1, true) < out:find("One", 1, true), out)
end)

test("session starts a lint-clean run card, resumes it and ends it", function()
    -- Refuse a run with no orders
    local root, home = local_board()
    local agent = { DEV_AGENT = "dotfiles/one" }
    local out, code = dev(root, home, { "board", "session" }, agent)
    eq(code, 1, out)
    ok(out:find("dev board session --orders TEXT", 1, true), out)

    -- Start a run card from two lines of orders
    out, code = dev(root, home, {
        "board",
        "session",
        "--orders",
        table.concat({ "Clear the board", "then stop" }, "\n"),
    }, agent)
    eq(code, 0, out)
    ok(out:find("started ", 1, true), out)
    ok(out:find("run dotfiles/one", 1, true), out)
    ok(out:find("> Clear the board", 1, true), out)

    -- Refuse a second run card and see the board lint clean
    out, code = dev(root, home, { "board", "session", "--orders", "again" }, agent)
    eq(code, 1, out)
    ok(out:find("already has the run card", 1, true), out)
    out, code = dev(root, home, { "board", "lint" })
    eq(code, 0, out)
    eq(out, "No findings.\n")

    -- Resume the run and see nothing ready
    out, code = dev(root, home, { "board", "session" }, agent)
    eq(code, 0, out)
    ok(out:find("held by dotfiles/one:", 1, true), out)
    ok(out:find("no ready cards", 1, true), out)

    -- End the run and see it gone
    out, code = dev(root, home, { "board", "session", "--end" }, agent)
    eq(code, 0, out)
    ok(out:find("ended ", 1, true), out)
    out, code = dev(root, home, { "board", "session" }, agent)
    eq(code, 1, out)
    out, code = dev(root, home, { "board", "lint" })
    eq(code, 0, out)
end)

test("session gives each session its own card and next never returns one", function()
    -- Start a run card for each of two sessions
    local root, home = local_board()
    local one, two = { DEV_AGENT = "s/one" }, { DEV_AGENT = "s/two" }
    eq(select(2, dev(root, home, { "board", "session", "--orders", "a" }, one)), 0)
    eq(select(2, dev(root, home, { "board", "session", "--orders", "b" }, two)), 0)

    -- See both run cards listed
    local out, code = dev(root, home, { "board", "ls" })
    ok(out:find("run s/one", 1, true), out)
    ok(out:find("run s/two", 1, true), out)

    -- Resume the first session and see only its own card
    out = dev(root, home, { "board", "session" }, one)
    ok(not out:find("> b", 1, true), out)
    local id = assert(out:match("^(%x+)"), out)
    dev(root, home, { "board", "note", id, "built, tried, learned" }, one)
    out, code = dev(root, home, { "board", "move", id, Column.READY }, one)
    eq(code, 0, out)

    -- Add a plain card and see next skip the run cards
    dev(root, home, {
        "board",
        "add",
        "Plain",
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
    out = dev(root, home, { "board", "next" })
    ok(not out:find("run s/", 1, true), out)

    -- End one run and see next still skip them
    out, code = dev(root, home, { "board", "session", "--end" }, one)
    eq(code, 0, out)
    out = dev(root, home, { "board", "next" })
    ok(not out:find("run s/", 1, true), out)
end)

test("the old names run and files are refused as unknown subcommands", function()
    local root, home = local_board()
    for _, word in ipairs({ "run", "files" }) do
        local out, code = dev(root, home, { "board", word })
        eq(code, 2, out)
        ok(out:find("unknown subcommand " .. word, 1, true), out)
    end
end)

test("session refuses orders over the word limit and a flag mix", function()
    -- Refuse orders over the word limit
    local root, home = local_board()
    local long = string.rep("word ", 300)
    local out, code = dev(root, home, { "board", "session", "--orders", long })
    eq(code, 2, out)

    -- Refuse orders beside --end
    out, code = dev(root, home, { "board", "session", "--orders", "x", "--end" })
    eq(code, 2, out)

    -- Refuse orders given twice
    out, code = dev(root, home, { "board", "session", "--orders", "a", "--orders", "b" })
    eq(code, 2, out)
    ok(out:find("takes one value", 1, true), out)
end)

test("session on a private project with no board starts making one", function()
    local root, home = setup("")
    local out, code = dev(
        root,
        home,
        { "board", "session", "--orders", "x" },
        { DEV_AGENT = "dotfiles/lead" }
    )
    eq(code, 1, out)
    ok(out:find("This project is private and has no board.", 1, true), out)
    ok(out:find("lead_token", 1, true), out)
end)

test("session with orders over the limit makes no board", function()
    -- Refuse each bad orders flag without making a board
    local root, home = setup("")
    local agent = { DEV_AGENT = "dotfiles/one" }
    local long = string.rep("word ", 300)
    local refused = {
        { "--orders", long },
        { "--orders", "a", "--orders", "b" },
        { "--orders", "" },
    }
    for _, flags in ipairs(refused) do
        local args = { "board", "session", table.unpack(flags) }
        local out, code = dev(root, home, args, agent)
        eq(code, 2, out)
        ok(not out:find("Making", 1, true), out)
    end

    -- Refuse a holder name that is too long
    local out, code = dev(
        root,
        home,
        { "board", "session", "--orders", "x" },
        { DEV_AGENT = "dotfiles/" .. string.rep("x", 100) }
    )
    eq(code, 2, out)
    ok(out:find("too long", 1, true), out)
    ok(not out:find("Making", 1, true), out)

    -- Leave no board or backend setting behind
    eq(fs.exists(root .. "/.dev/board.json"), false)
    eq(fs.read(root .. "/.dev/config.toml"):find("backend", 1, true), nil)
end)

local function unboarded(origin, private)
    -- Make a project with no board
    local root, home = setup("")

    -- Point its origin at the given remote
    if origin then
        assert(dev_os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")
        assert(
            dev_os.run({ "git", "-C", root, "remote", "add", "origin", origin }) == 0,
            "git remote failed"
        )
    end

    -- Stub gh to answer whether the project is private
    assert(fs.write(
        root .. "/bin/gh",
        table.concat({
            "#!/bin/sh",
            "echo " .. tostring(private),
            "",
        }, "\n")
    ))
    assert(dev_os.run({ "chmod", "755", root .. "/bin/gh" }) == 0, "chmod failed")
    return root, home
end

test(
    "session makes a board for a private project and refuses a public or non-GitHub one",
    function()
        -- Offer to make a board for a private GitHub project
        local agent = { DEV_AGENT = "dotfiles/one" }
        local root, home = unboarded("https://github.com/o/r.git", true)
        local out, code = dev(root, home, { "board", "session", "--orders", "x" }, agent)
        eq(code, 1, out)
        ok(out:find("This project is private and has no board.", 1, true), out)

        -- Refuse a project that is not on GitHub
        root, home = unboarded("https://gitlab.example.com/o/r.git", true)
        out, code = dev(root, home, { "board", "session", "--orders", "x" }, agent)
        eq(code, 1, out)
        ok(out:find("public or not known to be private", 1, true), out)
        ok(not out:find("Making", 1, true), out)

        -- Refuse a public GitHub project
        root, home = unboarded("https://github.com/o/r.git", false)
        out, code = dev(root, home, { "board", "session", "--orders", "x" }, agent)
        eq(code, 1, out)
        ok(out:find("public or not known to be private", 1, true), out)
        ok(not out:find("Making", 1, true), out)
    end
)

test("session prints the cards the session holds and the ready card that is next", function()
    -- Define a helper that adds a Ready card
    local root, home = local_board()
    local agent = { DEV_AGENT = "dotfiles/one" }
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Add two Ready cards and take the first
    local held = add("Held card")
    add("Next card")
    local out, code = dev(root, home, { "board", "take", held }, agent)
    eq(code, 0, out)

    -- Start a run and print it
    out, code = dev(root, home, { "board", "session", "--orders", "Clear the board" }, agent)
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "session" }, agent)
    eq(code, 0, out)

    -- Split the print into the held part and the next part
    local from_held = out:find("held by dotfiles/one:", 1, true)
    local from_next = out:find("\nnext:\n", 1, true)
    ok(from_held and from_next and from_held < from_next, out)
    local holding = out:sub(from_held, from_next)
    ok(holding:find("Held card", 1, true) and not holding:find("Next card", 1, true), out)
    ok(out:sub(from_next):find("Next card", 1, true), out)
end)

local RUN_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
local RUN_AGENT = { DEV_AGENT = "dotfiles/one" }
local RUN_JUDGED = '[{"id":"r1","name":"a (reviewer judgement)","done":false},'
    .. '{"id":"r2","name":"b (reviewer judgement)","done":false},'
    .. '{"id":"r3","name":"c (reviewer judgement)","done":false}]'

---Build an export that holds a run card in front of the board's two Ready cards.
local function export_with_run(task)
    local run = support.pomb_export_task({
        id = RUN_ID,
        name = "run dotfiles/one",
        color_id = BLUE_ID,
        labels = { board.RUN },
        description = "## Problem\\nx\\n\\n## Change\\n- > orders\\n\\n## Out of scope\\nnone",
        subtasks = RUN_JUDGED,
        column_id = task.column_id,
        holder = task.holder,
        claim_fence = task.holder and 1 or 0,
        position = 0,
    })
    return (
        EXPORT:gsub('^{"tasks":%[', function(head: string)
            return head .. run .. ","
        end)
    )
end

test("session on a Pomb board starts, resumes and ends a run card", function()
    -- Serve the export a run card produces once it is posted
    local root, home = pomb()
    assert(fs.write(
        root .. "/after_post.json",
        export_with_run({
            column_id = support.column_id(Column.PROGRESS),
            holder = "dotfiles/one",
        })
    ))

    -- Start the run and see its card posted with the orders
    local env = { ROOT = root, DEV_AGENT = RUN_AGENT.DEV_AGENT }
    local out, code = dev(root, home, { "board", "session", "--orders", "Clear the board" }, env)
    eq(code, 0, out)
    ok(out:find("started cccccccc", 1, true), out)
    ok(out:find("run dotfiles/one", 1, true), out)
    ok(calls(root):find("/api/tasks/" .. RUN_ID .. "/owner", 1, true), calls(root))
    ok(sent_bodies(root):find("Clear the board", 1, true), "orders were not sent")

    -- Resume the run once the export holds its card
    assert(fs.write(root .. "/export.json", assert(fs.read(root .. "/after_post.json"))))
    out, code = dev(root, home, { "board", "session" }, env)
    eq(code, 0, out)
    ok(out:find("run dotfiles/one", 1, true), out)
    ok(out:find("held by dotfiles/one:\nnothing\nnext:\n", 1, true), out)
    ok(out:find("\nnext:\n%x+  Ready"), out)

    -- End the run and see its claim released
    out, code = dev(root, home, { "board", "session", "--end" }, env)
    eq(code, 0, out)
    ok(out:find("ended cccccccc", 1, true), out)
    ok(calls(root):find("/api/tasks/" .. RUN_ID .. "/owner/release", 1, true), calls(root))
end)

test("next on a Pomb board skips a run card", function()
    local root, home = pomb()
    assert(fs.write(root .. "/export.json", export_with_run({ column_id = READY_COLUMN })))
    local out, code = dev(root, home, { "board", "next" }, { ROOT = root, DEV_MAX_SIZE = "" })
    eq(code, 0, out)
    ok(out:find("bbbbbbbb", 1, true), out)
    ok(not out:find("cccccccc", 1, true) and not out:find("run dotfiles", 1, true), out)
end)

local function blocked_by(target)
    return '[{"id":"link-1","kind":"blocked_by","target_id":"' .. target .. '"}]'
end

local function blocked_export(blocker_column)
    return '{"tasks":['
        .. support.pomb_export_task({
            id = ID_B,
            name = "Second",
            column_id = READY_COLUMN,
            color_id = false,
        })
        .. ","
        .. support.pomb_export_task({
            id = ID_C,
            name = "Third",
            column_id = blocker_column,
            position = 2,
            color_id = false,
        })
        .. "]}"
end

test(
    "next on a Pomb board skips an open blocker and returns a card whose blocker is done",
    function()
        -- Block the second card on an open third card
        local root, home = pomb()
        local env = { ROOT = root, DEV_MAX_SIZE = "" }
        assert(fs.write(root .. "/links_b.json", blocked_by(ID_C)))
        assert(fs.write(root .. "/export.json", blocked_export(READY_COLUMN)))

        -- See next skip the blocked card
        local out, code = dev(root, home, { "board", "next" }, env)
        eq(code, 0, out)
        ok(out:find("cccccccc", 1, true), out)
        ok(not out:find("bbbbbbbb", 1, true), out)

        -- Finish the blocker and see next return the blocked card
        assert(
            fs.write(
                root .. "/detail.json",
                (
                    DETAIL:gsub(
                        '{"id":"col%-done","name":"' .. support.COLUMN_NAME.DONE .. '"}',
                        '{"id":"col-done","name":"'
                            .. support.COLUMN_NAME.DONE
                            .. '","is_done":true}'
                    )
                )
            )
        )
        assert(fs.write(root .. "/export.json", blocked_export(support.column_id(Column.DONE))))
        out, code = dev(root, home, { "board", "next" }, env)
        eq(code, 0, out)
        ok(out:find("bbbbbbbb", 1, true), out)
    end
)

test("next on a Pomb board skips a card whose blocker cannot be read", function()
    local root, home = pomb()
    local env = { ROOT = root, DEV_MAX_SIZE = "" }
    assert(fs.write(root .. "/links_b.json", blocked_by("dddddddd-1111-4ddd-8ddd-dddddddddddd")))
    assert(fs.write(root .. "/export.json", blocked_export(READY_COLUMN)))
    local out, code = dev(root, home, { "board", "next" }, env)
    eq(code, 0, out)
    ok(out:find("cccccccc", 1, true), out)
    ok(not out:find("bbbbbbbb", 1, true), out)
end)

test("blocked returns the open blocker id on a Pomb board", function()
    local root, home = pomb()
    local env = { ROOT = root, DEV_MAX_SIZE = "" }
    assert(fs.write(root .. "/links_b.json", blocked_by(ID_C)))
    assert(fs.write(root .. "/export.json", blocked_export(READY_COLUMN)))
    local out, code = dev(root, home, { "board", "move", "bbbbbbbb", Column.PROGRESS }, env)
    eq(code, 1, out)
    ok(out:find("is blocked by open card " .. ID_C, 1, true), out)
end)

test("blocked returns the open blocker id on a local board", function()
    -- Define a helper that adds a Ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Add a card and a blocker for it
    local blocked, blocker = add("Blocked"), add("Blocker")
    dev(root, home, { "board", "link", blocked, "blocked_by", blocker })

    -- Refuse to start the blocked card
    local out, code = dev(root, home, { "board", "move", blocked, Column.PROGRESS })
    eq(code, 1, out)
    ok(out:find("is blocked by open card " .. blocker, 1, true), out)
end)

test("add --id-only prints the full id alone and sends warnings to standard error", function()
    -- Add a card whose prose names a path
    local root, home = local_board()
    local out, code, errors = support.dev(root, {
        "board",
        "add",
        "Fresh",
        "--id-only",
        "--description",
        table.concat({
            "## Problem",
            "look in src/a.lua",
            "",
            "## Change",
            "x",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    }, { env = env_of(home), split = true })

    -- See the id alone on standard output and the warning on standard error
    eq(code, 0, out)
    ok(out:match("^%x+%-%x+%-%x+%-%x+%-%x+\n$"), out)
    eq(errors, "Card prose holds a path: src/a.lua. The write still went through.\n")

    -- Add a plain card and see the usual line
    local plain = dev(root, home, {
        "board",
        "add",
        "Plain",
        "--size",
        "1",
        "--problem",
        "why",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--done-when",
        "a",
    })
    ok(plain:find("^added %x+ Backlog\n$"), plain)
end)

test(
    "add links a card once when --blocked-by and --from name it and relates it for --from alone",
    function()
        -- Add a base card and two cards that name it by its prefix
        local root, home = local_board()
        local base = prefix_of((dev(root, home, {
            "board",
            "add",
            "Base",
            "--size",
            "1",
            "--problem",
            "why",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--done-when",
            "a",
        })))
        local both, code = dev(root, home, {
            "board",
            "add",
            "Both",
            "--size",
            "1",
            "--problem",
            "why",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--done-when",
            "a",
            "--blocked-by",
            base,
            "--from",
            base,
        })
        eq(code, 0, both)
        local plain
        plain, code = dev(root, home, {
            "board",
            "add",
            "Plain",
            "--size",
            "1",
            "--problem",
            "why",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--done-when",
            "a",
            "--from",
            base,
        })
        eq(code, 0, plain)

        -- Expect one blocked_by link on the first and one related link on the second
        local kinds = {}
        for _, card in ipairs(document(file_of(home)).cards) do
            kinds[card.name] = card.links
        end
        eq(#kinds.Both, 1)
        eq(kinds.Both[1].kind, "blocked_by")
        eq(#kinds.Plain, 1)
        eq(kinds.Plain[1].kind, "related")
    end
)

test("a failed add --id-only prints nothing on standard output and exits non-zero", function()
    local root, home = local_board()
    local out, code, errors = support.dev(root, {
        "board",
        "add",
        "Bad",
        "--id-only",
        "--column",
        "nowhere",
    }, { env = env_of(home), split = true })
    ok(code ~= 0, out)
    eq(out, "")
    ok(errors ~= "", errors)
end)

test("add --id-only is refused while Pomb is unreachable and never queued", function()
    -- Take Pomb down
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))

    -- Refuse a plain add
    local out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Later",
        "--id-only",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
    })
    ok(code ~= 0, out)
    eq(out:find(QUEUED, 1, true), nil)
    eq(fs.exists(queue_path(home)), false)

    -- Refuse an add that names a blocker
    out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Later",
        "--id-only",
        "--blocked-by",
        "deadbeef",
        "--problem",
        "x",
        "--size",
        "2",
        "--done-when",
        "a",
    })
    ok(code ~= 0, out)
    eq(out:find(QUEUED, 1, true), nil)
    eq(fs.exists(queue_path(home)), false)

    -- Refuse an add that names a lane and checks
    out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Later",
        "--id-only",
        "--lane",
        "side",
        "--checks",
        "dev test",
        "--problem",
        "x",
        "--size",
        "2",
        "--done-when",
        "a",
    })
    ok(code ~= 0, out)
    eq(out:find(QUEUED, 1, true), nil)
    eq(fs.exists(queue_path(home)), false)
end)

test("an add whose problem is --id-only is queued while Pomb is down", function()
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    local out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Later",
        "--problem",
        "--id-only",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
    })
    eq(code, 0, out)
    ok(out:find(QUEUED, 1, true), out)
    eq(fs.exists(queue_path(home)), true)
end)

test("add takes --id-only as a value when a flag is waiting for one", function()
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Odd",
        "--id-only",
        "--size",
        "1",
        "--problem",
        "--id-only",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--done-when",
        "a",
    })
    eq(code, 0, out)
    ok(out:find("^%x+%-%x+%-%x+%-%x+%-%x+\n$"), out)
end)

local function sized_board()
    local root, home = local_board()
    local function ready(name, size)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            size,
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end
    local big, small = ready("Big", "3"), ready("Small", "1")
    return root, home, big, small
end

test("next skips a card above the runner's size limit", function()
    -- See the big card first when no limit is set
    local root, home, big, small = sized_board()
    local out = dev(root, home, { "board", "next" }, { DEV_MAX_SIZE = "" })
    ok(out:find(big, 1, true), out)

    -- See the small card once a flag or the environment sets a limit
    out = dev(root, home, { "board", "next", "--max-size", "1" })
    ok(out:find(small, 1, true) and not out:find(big, 1, true), out)
    out = dev(root, home, { "board", "next" }, { DEV_MAX_SIZE = "2" })
    ok(out:find(small, 1, true) and not out:find(big, 1, true), out)

    -- Refuse a limit outside the sizes
    local code
    out, code = dev(root, home, { "board", "next", "--max-size", "9" })
    eq(code, 2, out)
end)

test("take and move into progress refuse a card above the runner's size limit", function()
    -- Refuse to take the big card
    local root, home, big, small = sized_board()
    local env = { DEV_MAX_SIZE = "2", DEV_AGENT = "r/one" }
    local out, code = dev(root, home, { "board", "take", big }, env)
    eq(code, 1, out)
    ok(out:find("above this runner's limit of 2 Pomodori", 1, true), out)

    -- Refuse to move it into progress and leave it unclaimed
    out, code = dev(root, home, { "board", "move", big, Column.PROGRESS }, env)
    eq(code, 1, out)
    ok(out:find("above this runner's limit", 1, true), out)
    eq(card_named(document(file_of(home)), "Big").claim, nil)

    -- Take the small card
    out, code = dev(root, home, { "board", "take", small }, env)
    eq(code, 0, out)
end)

test("with no size limit set next, take and move change nothing", function()
    -- See next return the big card
    local root, home, big = sized_board()
    local out, code = dev(root, home, { "board", "next" }, { DEV_MAX_SIZE = "" })
    eq(code, 0, out)
    ok(out:find(big, 1, true), out)

    -- Take it and move it into progress
    out, code = dev(
        root,
        home,
        { "board", "take", big },
        { DEV_AGENT = "r/one", DEV_MAX_SIZE = "" }
    )
    eq(code, 0, out)
    out, code = dev(
        root,
        home,
        { "board", "move", big, Column.PROGRESS },
        { DEV_AGENT = "r/one", DEV_MAX_SIZE = "" }
    )
    eq(code, 0, out)

    -- Note it and move it into review
    out, code = dev(root, home, { "board", "note", big, "built it" }, { DEV_AGENT = "r/one" })
    eq(code, 0, out)
    out, code = dev(
        root,
        home,
        { "board", "move", big, Column.REVIEW },
        { DEV_AGENT = "r/one", DEV_MAX_SIZE = "" }
    )
    eq(code, 0, out)
end)

test("next refuses an empty --max-size", function()
    local root, home = sized_board()
    local out, code = dev(root, home, { "board", "next", "--max-size", "" })
    eq(code, 2, out)
end)

test("a --max-size flag on take and move wins over DEV_MAX_SIZE", function()
    -- Refuse to take the big card under a lower flag
    local root, home, big, small = sized_board()
    local env = { DEV_MAX_SIZE = "3", DEV_AGENT = "r/one" }
    local out, code = dev(root, home, { "board", "take", big, "--max-size", "2" }, env)
    eq(code, 1, out)
    ok(out:find("above this runner's limit of 2 Pomodori", 1, true), out)

    -- Refuse to move it under a lower flag still
    out, code = dev(root, home, { "board", "move", big, Column.PROGRESS, "--max-size", "1" }, env)
    eq(code, 1, out)
    ok(out:find("above this runner's limit of 1 Pomodori", 1, true), out)

    -- Take both cards when the flag raises a low environment limit
    env.DEV_MAX_SIZE = "1"
    out, code = dev(root, home, { "board", "take", big, "--max-size", "3" }, env)
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "take", small, "--max-size", "1" }, env)
    eq(code, 0, out)
end)

test("take and move refuse a --max-size that is not 1, 2 or 3", function()
    local root, home, big = sized_board()
    local env = { DEV_MAX_SIZE = "", DEV_AGENT = "r/one" }
    for _, word in ipairs({ "9", "", "x" }) do
        local out, code = dev(root, home, { "board", "take", big, "--max-size", word }, env)
        eq(code, 2, out)
        out, code =
            dev(root, home, { "board", "move", big, Column.PROGRESS, "--max-size", word }, env)
        eq(code, 2, out)
    end
end)

test("move refuses a --max-size that is not 1, 2 or 3 into any column", function()
    local root, home, big = sized_board()
    local out, code = dev(root, home, { "board", "move", big, Column.BACKLOG, "--max-size", "9" })
    eq(code, 2, out)
end)

test("session resumes with a DEV_MAX_SIZE that is not 1, 2 or 3", function()
    -- Start a run with no limit
    local root, home = sized_board()
    local agent = { DEV_AGENT = "dotfiles/one", DEV_MAX_SIZE = "" }
    dev(root, home, { "board", "session", "--orders", "Clear the board" }, agent)

    -- Set a limit outside the sizes
    agent.DEV_MAX_SIZE = "9"

    -- Resume the run anyway
    local out, code = dev(root, home, { "board", "session" }, agent)
    eq(code, 0, out)
end)

test("session prints a next card within DEV_MAX_SIZE", function()
    -- Start a run with no limit
    local root, home, big, small = sized_board()
    local agent = { DEV_AGENT = "dotfiles/one", DEV_MAX_SIZE = "" }
    dev(root, home, { "board", "session", "--orders", "Clear the board" }, agent)

    -- See the big card printed as next
    local out = dev(root, home, { "board", "session" }, agent)
    ok(out:find(big, 1, true), out)

    -- Set a limit of one and see the small card printed instead
    agent.DEV_MAX_SIZE = "1"
    out = dev(root, home, { "board", "session" }, agent)
    ok(out:find(small, 1, true) and not out:find(big, 1, true), out)
end)

test("take and move refuse a DEV_MAX_SIZE that is not 1, 2 or 3", function()
    local root, home, big = sized_board()
    local env = { DEV_MAX_SIZE = "9", DEV_AGENT = "r/one" }
    local out, code = dev(root, home, { "board", "take", big }, env)
    eq(code, 2, out)
    out, code = dev(root, home, { "board", "move", big, Column.PROGRESS }, env)
    eq(code, 2, out)
end)

local function sized_pomb()
    -- Name a big and a small Ready card
    local root, home = pomb()
    local big = "cccccccc-2222-4ccc-8ccc-cccccccccccc"
    local small = "dddddddd-2222-4ddd-8ddd-dddddddddddd"

    -- Build a card's export body
    local function task(id, name, color_id)
        return '{"id":"'
            .. id
            .. '","name":"'
            .. name
            .. '","column_id":"'
            .. READY_COLUMN
            .. '","color_id":"'
            .. color_id
            .. '","labels":[]}'
    end

    -- Serve both cards
    assert(
        fs.write(
            root .. "/page.json",
            '{"items":[{"id":"' .. big .. '"},{"id":"' .. small .. '"}],"next_cursor":null}'
        )
    )
    assert(fs.write(root .. "/big.json", task(big, "Big", BLUE_ID)))
    assert(fs.write(root .. "/small.json", task(small, "Small", YELLOW_ID)))

    -- Hand back the board and the two prefixes
    return root, home, big:sub(1, 8), small:sub(1, 8)
end

test("next --max-size skips a size 3 card on a pomb board", function()
    -- See the big card first when no limit is set
    local root, home, big, small = sized_pomb()
    local out = dev(root, home, { "board", "next" }, { ROOT = root, DEV_MAX_SIZE = "" })
    ok(out:find(big, 1, true) and not out:find(small, 1, true), out)

    -- See the small card under the flag
    out = pomb_dev(root, home, { "board", "next", "--max-size", "1" })
    ok(out:find(small, 1, true) and not out:find(big, 1, true), out)

    -- See the small card under the environment
    out = dev(root, home, { "board", "next" }, { ROOT = root, DEV_MAX_SIZE = "1" })
    ok(out:find(small, 1, true) and not out:find(big, 1, true), out)
end)

test("next --for lead on a pomb board skips the planner and owner cards", function()
    -- Name the cards and the helpers that build and read them
    local root, home = pomb()
    local both = "eeeeeeee-3333-4eee-8eee-eeeeeeeeeeee"
    local planner = "ffffffff-3333-4fff-8fff-ffffffffffff"
    local lead = "99999999-3333-4999-8999-999999999999"
    local plain = "88888888-3333-4888-8888-888888888888"
    local blocked_id = support.column_id(Column.BLOCKED)
    local function task(id, name, position, labels)
        return support.pomb_export_task({
            id = id,
            name = name,
            column_id = blocked_id,
            position = position,
            color_id = false,
            labels = labels,
        })
    end
    local function only(out, id)
        for _, other in ipairs({ both, plain, planner, lead }) do
            if (other == id) ~= (out:find(other:sub(1, 8), 1, true) ~= nil) then
                return false
            end
        end
        return true
    end

    -- Seed a Blocked column whose first eligible card holds neither label
    assert(
        fs.write(
            root .. "/detail.json",
            (
                DETAIL:gsub(
                    '{"id":"col%-done"',
                    '{"id":"'
                        .. blocked_id
                        .. '","name":"'
                        .. support.COLUMN_NAME.BLOCKED
                        .. '"},%0'
                )
            )
        )
    )
    assert(
        fs.write(
            root .. "/export.json",
            '{"tasks":['
                .. task(both, "Both", 1, { "needs:lead", "needs:human" })
                .. ","
                .. task(plain, "Plain", 2, { "docs" })
                .. ","
                .. task(planner, "Planner", 3, { "needs:planner" })
                .. ","
                .. task(lead, "Lead", 4, { "needs:lead" })
                .. "]}"
        )
    )
    local env = { ROOT = root, DEV_MAX_SIZE = "" }

    -- Return only the needs:planner card for the planner
    local out, code =
        dev(root, home, { "board", "next", "--column", Column.BLOCKED, "--for", "planner" }, env)
    eq(code, 0, out)
    ok(only(out, planner), out)

    -- Return only the needs:lead card without needs:human for the lead
    out, code =
        dev(root, home, { "board", "next", "--column", Column.BLOCKED, "--for", "lead" }, env)
    eq(code, 0, out)
    ok(only(out, lead), out)
end)

test("a local epic moves through the columns", function()
    -- Define a helper that adds a card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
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
        })))
    end

    -- Make an epic with one child
    local epic, child = add("Epic"), add("Child")
    tick_first(root, home, epic)
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })

    -- Refuse the epic's move to Done while the child is open
    local out, code = dev(root, home, { "board", "move", epic, Column.DONE })
    eq(code, 1, out)
    ok(
        out:find(
            "is an epic and cannot enter " .. support.COLUMN_NAME.DONE .. ", a done column",
            1,
            true
        ),
        out
    )
    ok(out:find("1 of 1 children are open", 1, true), out)

    -- Finish the child and then the epic
    out, code = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, epic)
    eq(code, 0, out)
    tick_first(root, home, child)
    dev(root, home, { "board", "move", child, Column.DONE })
    out, code = dev(root, home, { "board", "move", epic, Column.DONE })
    eq(code, 0, out)

    -- Reopen both and see the epic count its child
    dev(root, home, { "board", "move", child, Column.BACKLOG })
    out, code = dev(root, home, { "board", "move", epic, Column.BACKLOG })
    eq(code, 0, out)
    out = dev(root, home, { "board", "ls" })
    ok(out:find("[epic 1 of 1 open] Epic", 1, true), out)
end)

test("next on a local board skips an epic with an open child", function()
    -- Define a helper that adds a Ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Make an epic with one open child
    local epic, child = add("Epic"), add("Child")
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })

    -- See the board count the open child
    local out = dev(root, home, { "board", "ls" })
    ok(out:find("[epic 1 of 1 open] Epic", 1, true), out)
    out = dev(root, home, { "board", "show", epic })
    ok(out:find("\nkind: epic, 1 open\n", 1, true), out)

    -- See next return the child and skip the epic
    out = dev(root, home, { "board", "next" })
    ok(out:find(child .. "  Ready", 1, true), out)
    out = dev(root, home, { "board", "next", "--column", Column.READY })
    local card_line = out:match("^[^\n]*")
    ok(card_line:find(child, 1, true) and not card_line:find(epic, 1, true), out)

    -- Finish the child and see the epic become next
    tick_all(root, home, child)
    out = dev(root, home, { "board", "move", child, Column.DONE })
    out = dev(root, home, { "board", "next" })
    ok(out:find(epic .. "  Ready", 1, true), out)

    -- Take the epic as a runner
    out = dev(root, home, { "board", "move", epic, Column.PROGRESS }, { DEV_AGENT = "r/one" })
    ok(out:find("r/one", 1, true), out)
    eq(card_named(document(file_of(home)), "Epic").claim.claimant, "r/one")
end)

test("next skips an epic whose child is in progress", function()
    -- Define a helper that adds a Ready card
    local root, home = local_board()
    local function add(name)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            PLANNED,
            "--done-when",
            CHECKED,
            "--done-when",
            CHECKED,
            "--done-when",
            JUDGED,
            "--checks",
            "dev test",
        })))
    end

    -- Make an epic with one child
    local epic, child = add("Epic"), add("Child")
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })

    -- Start the child as a runner
    local out, code = dev(
        root,
        home,
        { "board", "move", child, Column.PROGRESS },
        { DEV_AGENT = "r/one" }
    )
    eq(code, 0, out)

    -- See next skip both cards
    out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    ok(not out:find(epic, 1, true) and not out:find(child, 1, true), out)
end)

test("a local board has no blocked setting", function()
    local root, home =
        setup(table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n"))
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    eq(out:find("marked Blocked", 1, true), nil)
    for _, column in ipairs(document(file_of(home)).columns) do
        eq(column.is_blocked, nil)
    end
end)

test("local board keeps the epic kind and refuses a parent that is not an epic", function()
    -- Define a helper that adds a card with extra flags
    local root, home = local_board()
    local function add(name, ...)
        return prefix_of((dev(root, home, {
            "board",
            "add",
            name,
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
            ...,
        })))
    end

    -- Add an epic, a plain card and a child, and read their kinds
    local made, plain, child = add("Made", "--epic"), add("Plain"), add("Child")
    local doc = document(file_of(home))
    eq(card_named(doc, "Made").kind, "epic")
    eq(card_named(doc, "Plain").kind, "task")

    -- Refuse the plain card as a parent
    local out, code = dev(root, home, { "board", "link", child, "parent", plain })
    eq(code, 1, out)
    ok(out:find("Make it one with `dev board epic " .. plain, 1, true), out)

    -- Make the plain card an epic and refuse to do it twice
    out, code = dev(root, home, { "board", "epic", plain })
    eq(out, "made " .. plain .. " an epic\n")
    eq(code, 0)
    eq(card_named(document(file_of(home)), "Plain").kind, "epic")
    out, code = dev(root, home, { "board", "epic", plain })
    eq(code, 1, out)
    ok(out:find("already an epic", 1, true), out)

    -- Link the child to the epic and see both listed
    out, code = dev(root, home, { "board", "link", child, "parent", made })
    eq(code, 0, out)
    out = dev(root, home, { "board", "ls" })
    ok(out:find("[epic 1 of 1 open] Made", 1, true), out)
    ok(out:find("[epic] Plain", 1, true), out)
end)

test("add --epic creates an epic on Pomb with kind epic", function()
    local root, home = pomb()
    local out, code = pomb_dev(root, home, {
        "board",
        "add",
        "Big",
        "--epic",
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
    eq(code, 0, out)
    ok(sent_bodies(root):find('"kind":"epic"', 1, true), sent_bodies(root))
end)

test("epic turns a card into an epic on Pomb and prints Pomb's refusal", function()
    local root, home = pomb()
    local out, code = pomb_dev(root, home, { "board", "epic", ID_A:sub(1, 8) })
    eq(code, 0, out)
    eq(out, "made aaaaaaaa an epic\n")
    ok(
        calls(root):find("PATCH ", 1, true) and calls(root):find("/api/tasks/" .. ID_A, 1, true),
        calls(root)
    )
    eq(sent_bodies(root), '{"kind":"epic"}\n')
    assert(fs.write(root .. "/held", ""))
    out, code = pomb_dev(root, home, { "board", "epic", ID_A:sub(1, 8) })
    eq(code, 1, out)
    ok(out:find("409", 1, true) and out:find("the card holds a live claim", 1, true), out)
end)

test("a childless epic enters Ready with 1 to 3 outcomes like any epic", function()
    -- Refuse an epic with four outcomes
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Big",
        "--epic",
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
        "--done-when",
        "b",
        "--done-when",
        "c",
        "--done-when",
        "d",
    })
    eq(code, 2, out)
    ok(out:find("1 to 3 Done when outcomes for an epic, not 4", 1, true), out)

    -- Add an epic with two outcomes
    out, code = dev(root, home, {
        "board",
        "add",
        "Epic",
        "--epic",
        "--column",
        Column.READY,
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "none",
        "--size",
        "1",
        "--done-when",
        "a",
        "--done-when",
        "b",
        "--checks",
        "dev test",
    })
    eq(code, 0, out)

    -- Move it through Backlog into Ready
    local epic = prefix_of(out)
    out, code = dev(root, home, { "board", "move", epic, Column.BACKLOG })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 0, out)

    -- See the board lint clean
    out, code = dev(root, home, { "board", "lint" })
    eq(code, 0, out)
    eq(out:find("lacks 3 to 7", 1, true), nil, out)
end)

test("a childless epic with 4 outcomes is refused entering Ready", function()
    -- Add a card with four outcomes
    local root, home = local_board()
    local out, code = dev(root, home, {
        "board",
        "add",
        "Big",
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
        "--done-when",
        "b",
        "--done-when",
        "c",
        "--done-when",
        "d",
        "--checks",
        "dev test",
    })
    eq(code, 0, out)

    -- Make it an epic
    local epic = prefix_of(out)
    out, code = dev(root, home, { "board", "epic", epic })
    eq(code, 0, out)

    -- Refuse its move into Ready
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 1, out)
    ok(out:find("lacks 1 to 3 Done when outcomes for an epic, not 4", 1, true), out)
end)

test("every attachment verb refuses plainly on a local board", function()
    -- Add a card
    local root, home = local_board()
    local a = prefix_of((dev(root, home, {
        "board",
        "add",
        "A",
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
    })))

    -- Write a file to attach
    local file = support.tempdir() .. "/shot.png"
    assert(fs.write(file, "x"))

    -- Refuse each attachment subcommand
    for _, args in ipairs({
        { "board", "attach", a, file },
        { "board", "attachments", a },
        { "board", "detach", a, "abcd" },
        { "board", "download", a, "abcd" },
        { "board", "replace", a, "abcd", file },
    }) do
        local out, code = dev(root, home, args)
        eq(code, 1, out)
        ok(out:find("A local board holds no attachments.", 1, true), out)
    end
end)

test("questions refuses plainly on a local board", function()
    -- Ask a local board for its open questions
    local root, home = local_board()
    local out, code = dev(root, home, { "board", "questions" })

    -- Expect the refusal
    eq(code, 1, out)
    ok(out:find("A local board holds no addressed questions.", 1, true), out)
end)

local function laned_board()
    -- Add three cards
    local root, home = local_board()
    local ids = {}
    for _, name in ipairs({ "Alpha", "Bravo", "Charlie" }) do
        local out = dev(root, home, {
            "board",
            "add",
            name,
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
        ids[name] = prefix_of(out)
    end

    -- File the cards under two lanes
    local doc = document(file_of(home))
    doc.swimlanes = {
        { id = "lane-parity", name = "Parity" },
        { id = "lane-fixes", name = "Fixes" },
    }
    doc.cards[1].swimlane_id = "lane-fixes"
    doc.cards[2].swimlane_id = "lane-parity"
    doc.cards[3].swimlane_id = "lane-parity"
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Hand back the board and the card ids
    return root, home, ids
end

test("local orders cards by lane then position", function()
    -- List the Backlog of a two-lane board
    local root, home, ids = laned_board()
    local out = dev(root, home, { "board", "ls", "--column", Column.BACKLOG })

    -- Read each row's lane and name
    local rows = {}
    local pattern = support.COLUMN_NAME.BACKLOG .. "%s+(%S+)%s+%S+%s+%S+%s+%S+%s+%S+%s+(%S+)"
    for lane, name in out:gmatch(pattern) do
        rows[#rows + 1] = lane .. " " .. name
    end
    eq(rows, { "Parity Bravo", "Parity Charlie", "Fixes Alpha" })

    -- See next return the first card of the first lane
    out = dev(root, home, { "board", "next", "--column", Column.BACKLOG })
    local want = ids.Bravo .. "  " .. support.COLUMN_NAME.BACKLOG .. "  Parity  "
    ok(out:find(want, 1, true), out)
end)

test("local puts column order before lane order", function()
    -- Move the first card to the Icebox
    local root, home, ids = laned_board()
    local out, code = dev(root, home, { "board", "move", ids.Alpha, Column.ICEBOX })
    eq(code, 0, out)

    -- List the board
    out = dev(root, home, { "board", "ls" })

    -- Read the names in listing order
    local names = {}
    for line in out:gmatch("[^\n]+") do
        names[#names + 1] = line:match("(%S+)$")
    end
    eq(names, { "Alpha", "Bravo", "Charlie" })
end)

test("local sorts a card with no lane last with no lane name", function()
    -- Strip one card of its lane
    local root, home = laned_board()
    local doc = document(file_of(home))
    doc.cards[2].swimlane_id = nil
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- List the Backlog
    local out = dev(root, home, { "board", "ls", "--column", Column.BACKLOG })

    -- Read each row's lane and name
    local rows = {}
    local pattern = support.COLUMN_NAME.BACKLOG .. "%s+(%S+)%s+%S+%s+%S+%s+%S+%s+%S+%s+(%S+)"
    for lane, name in out:gmatch(pattern) do
        rows[#rows + 1] = lane .. " " .. name
    end
    eq(rows, { "Parity Charlie", "Fixes Alpha", "- Bravo" })
end)

test("local add with a lane puts the card in that lane", function()
    -- Build the arguments of an add
    local root, home = laned_board()
    local args = {
        "board",
        "add",
        "Delta",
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
    }

    -- Add a card without a lane
    local out, code = dev(root, home, args)
    eq(code, 0, out)

    -- Add another into the Fixes lane
    table.insert(args, "--lane")
    table.insert(args, "fixes")
    args[3] = "Echo"
    out, code = dev(root, home, args)
    eq(code, 0, out)

    -- Read both cards' lanes
    local cards = document(file_of(home)).cards
    eq(cards[4].swimlane_id, nil)
    eq(cards[5].swimlane_id, "lane-fixes")
end)

test("local move keeps the lane unless a lane is given", function()
    -- Define a reader of a card's lane
    local root, home, ids = laned_board()
    local function lane_of(name)
        for _, card in ipairs(document(file_of(home)).cards) do
            if card.name == name then
                return card.swimlane_id
            end
        end
    end

    -- Move a card and see its lane kept
    local out, code = dev(root, home, { "board", "move", ids.Alpha, Column.ICEBOX })
    eq(code, 0, out)
    eq(lane_of("Alpha"), "lane-fixes")

    -- Move it with a lane and see the lane change
    out, code = dev(root, home, { "board", "move", ids.Alpha, Column.ICEBOX, "--lane", "Parity" })
    eq(code, 0, out)
    eq(lane_of("Alpha"), "lane-parity")
end)

test("local ls and next with a lane list only that lane", function()
    local root, home, ids = laned_board()
    local out = dev(root, home, { "board", "ls", "--lane", "fixes" })
    ok(out:find("Alpha", 1, true), out)
    ok(not out:find("Bravo", 1, true) and not out:find("Charlie", 1, true), out)
    out = dev(root, home, { "board", "next", "--column", Column.BACKLOG, "--lane", "Fixes" })
    ok(out:find(ids.Alpha, 1, true), out)
end)

test("local a lane the board lacks is refused", function()
    local root, home, ids = laned_board()
    for _, args in ipairs({
        { "board", "ls", "--lane", "Features" },
        { "board", "next", "--lane", "Features" },
        { "board", "move", ids.Alpha, Column.ICEBOX, "--lane", "Features" },
        { "board", "add", "New", "--lane", "Features" },
    }) do
        local out, code = dev(root, home, args)
        eq(code, 2, out)
        ok(out:find("Unknown lane Features. The lanes are Parity, Fixes.", 1, true), out)
    end
end)

test("a local board with one lane prints no lane", function()
    -- Cut the board down to one lane
    local root, home, ids = laned_board()
    local doc = document(file_of(home))
    doc.swimlanes = { { id = "lane-parity", name = "Parity" } }
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Show a card without a lane
    local out = dev(root, home, { "board", "show", ids.Alpha })
    ok(not out:find("Parity", 1, true), out)

    -- List the Backlog without a lane
    out = dev(root, home, { "board", "ls", "--column", Column.BACKLOG })
    ok(not out:find("Parity", 1, true), out)
end)

test("local init creates the lanes the board config lists once", function()
    -- Set up a project whose config lists two lanes
    local root, home = setup(table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        'lanes = ["Parity", "Fixes"]',
        "",
    }, "\n"))

    -- Run init and see both lanes created
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    ok(out:find('created lane "Parity"\ncreated lane "Fixes"\n', 1, true), out)

    -- Read the lanes off the board file
    local doc = document(file_of(home))
    eq(#doc.swimlanes, 2)
    eq(doc.swimlanes[1].name, "Parity")
    eq(doc.swimlanes[2].name, "Fixes")

    -- Run init again and see nothing new
    out = dev(root, home, { "board", "init" })
    ok(out:find("already follows the standard", 1, true), out)
    eq(#document(file_of(home)).swimlanes, 2)
end)

test("local init says nothing about an unlisted first lane", function()
    -- Create the lanes the config lists
    local root, home = setup(table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        'lanes = ["Parity", "Fixes"]',
        "",
    }, "\n"))
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)

    -- Give the board a first lane the config does not list
    local doc = document(file_of(home))
    doc.swimlanes = { { id = "lane-default", name = "Default" } }
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Run init again over the unlisted first lane
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)

    -- Expect the new lane and no warning
    ok(out:find('created lane "Parity"', 1, true), out)
    ok(not out:find("first lane", 1, true), out)
end)

local function epic_with_child(root, home)
    -- Add a child card
    local child = prefix_of((dev(root, home, {
        "board",
        "add",
        "Child",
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
    })))

    -- Add the epic
    local epic = prefix_of((dev(root, home, {
        "board",
        "add",
        "Epic",
        "--column",
        Column.ICEBOX,
        "--size",
        "2",
        "--description",
        PLANNED,
    })))

    -- Make it an epic over the child
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })

    -- Hand back both ids
    return epic, child
end

test("an epic with children needs no outcomes to reach Ready", function()
    -- Move an epic with a child into Backlog
    local root, home = local_board()
    local epic, child = epic_with_child(root, home)
    local out, code = dev(root, home, { "board", "move", epic, Column.BACKLOG })
    eq(code, 0, out)

    -- Finish the child
    tick_first(root, home, child)
    dev(root, home, { "board", "move", child, Column.DONE })

    -- Move the epic into Ready
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 0, out)
end)

test("an epic closes while its outcomes are open", function()
    -- Give an epic with a child an open outcome and move it into Backlog
    local root, home = local_board()
    local epic, child = epic_with_child(root, home)
    dev(root, home, { "board", "outcome", epic, JUDGED })
    local out, code = dev(root, home, { "board", "move", epic, Column.BACKLOG })
    eq(code, 0, out)

    -- Finish the child and see the epic offered for closing
    tick_first(root, home, child)
    out, code = dev(root, home, { "board", "move", child, Column.DONE })
    eq(code, 0, out)
    ok(out:find("Epic " .. epic .. " has every child Done and can close now.", 1, true), out)

    -- Walk the epic through Ready and review into Done
    out, code = dev(root, home, { "board", "move", epic, Column.READY })
    eq(code, 0, out)
    out, code = support.to_review(function(args: { string })
        return dev(root, home, args)
    end, epic)
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "move", epic, Column.DONE })
    eq(code, 0, out)
end)

local SEAT_ROLE = review.SEAT_ROLE
local CODE_SEAT = review.seat(review.Kind.CODE)
local STYLE_SEAT = review.seat(review.Kind.STYLE)
local APPROVED = review.SeatVerdict.APPROVED
local CHANGES_NEEDED = review.SeatVerdict.CHANGES_NEEDED

local function open_seats(names)
    local seats = {}
    for _, name in ipairs(names) do
        seats[#seats + 1] = { name = name, role = SEAT_ROLE }
    end
    return seats
end

test("a claim on a local board adds the default seats open and a lease adds none", function()
    -- Add two cards and read the seats of the first before any claim
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    local leased = assert(backend:add("leased", support.COLUMN_NAME.ICEBOX, {}))
    eq(backend:seats(card.id), {})

    -- Claim one card and lease the other
    local fence = assert(backend:claim(card.id, "r/one", {}))
    assert(backend:claim(leased.id, "r/one", { lease = true, ttl = 60 }))

    -- Expect the default seats open on the claimed card, and none on the leased one
    eq(backend:seats(card.id), open_seats(review.SEATS))
    eq(backend:seats(leased.id), {})

    -- Renew the claim and expect no seat added twice
    assert(backend:claim(card.id, "r/one", { fence = fence }))
    eq(backend:seats(card.id), open_seats(review.SEATS))
end)

test("a claim keeps an answered seat and adds only the default seats the card lacks", function()
    -- Hand a card one answered seat in its board file
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    local doc = document(file_of(home))
    local answered = {
        name = CODE_SEAT,
        holder = "r/rev",
        role = SEAT_ROLE,
        verdict = APPROVED,
        revision = "aaa",
    }
    card_named(doc, "held").seats = { answered }
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Claim it and expect the answer first, then every other default seat open
    assert(backend:claim(card.id, "r/one", {}))
    local seats = assert(backend:seats(card.id))
    eq(seats[1], answered)
    eq(#seats, #review.SEATS)
    eq(seats[2], { name = review.SEATS[2], role = SEAT_ROLE })
end)

test("a board file with a malformed seat row is refused", function()
    -- Give a card a seat with no name
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    local doc = document(file_of(home))
    card_named(doc, "held").seats = { { name = 1 } }
    assert(fs.write(file_of(home), assert(json.encode(doc))))

    -- Expect the read to say it is not a board file
    local seats, why = backend:seats(card.id)
    eq(seats, nil)
    ok(why:find("is not a board file", 1, true), why)
end)

test("a board file whose card id is not a plain id is refused and a store id loads", function()
    -- Rewrite a card's id in the board file to each hostile shape
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    local plain = assert(backend:seats(card.id))
    local hostile = { "../x", "a/b", "a\nfence=1", "", "a.b", string.rep("a", 65), 7, true }
    local through = {}
    for _, id in ipairs(hostile) do
        local doc = document(file_of(home))
        card_named(doc, "held").id = id
        assert(fs.write(file_of(home), assert(json.encode(doc))))
        local seats, why = backend:seats(tostring(id))
        if seats == nil and why:find("is not a board file", 1, true) then
            continue
        end
        through[#through + 1] = tostring(id)
    end

    -- Expect every hostile id refused and the store id to have loaded
    eq(plain, {})
    eq(through, {})
end)

test("a seat answer on a local board is kept, replaced and reset open", function()
    -- Claim a card
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local card = assert(backend:add("held", support.COLUMN_NAME.ICEBOX, {}))
    assert(backend:claim(card.id, "r/one", {}))

    -- Answer the code seat, then answer it again at a new revision
    eq({ backend:seat_verdict(card.id, CODE_SEAT, "r/rev", CHANGES_NEEDED, "aaa") }, { true })
    eq({ backend:seat_verdict(card.id, CODE_SEAT, "r/rev", APPROVED, "bbb") }, { true })
    local seats = assert(backend:seats(card.id))
    eq(seats[1], {
        name = CODE_SEAT,
        holder = "r/rev",
        role = SEAT_ROLE,
        verdict = APPROVED,
        revision = "bbb",
    })
    eq(#seats, #review.SEATS)

    -- Answer a seat the card lacks and expect it added
    eq({ backend:seat_verdict(card.id, "extra", "r/rev", APPROVED, "bbb") }, { true })
    eq(assert(backend:seats(card.id))[#review.SEATS + 1].name, "extra")

    -- Reset the code seat and expect the previous one back and a seat open at the end
    local done, message, missing, previous = backend:reset_seat(card.id, CODE_SEAT)
    eq({ done, message, missing }, { true, nil, nil })
    eq(previous.verdict, APPROVED)
    local after = assert(backend:seats(card.id))
    eq(after[#after], { name = CODE_SEAT, role = SEAT_ROLE })

    -- Reset a seat the card lacks and expect no previous seat
    done, _, _, previous = backend:reset_seat(card.id, "nothing")
    eq({ done, previous }, { true, nil })
end)

test("the seat reads and writes refuse a card the board lacks and change nothing", function()
    -- Keep the board file as it is
    local _, home = local_board()
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local before = assert(fs.read(file_of(home)))

    -- Expect each seat call to name the missing card
    local none, why = backend:seats("no-such-card")
    eq(none, nil)
    ok(why:find("no card", 1, true), why)
    local done
    done, why = backend:seat_verdict("no-such-card", CODE_SEAT, "r/rev", APPROVED, "aaa")
    eq(done, nil)
    ok(why:find("no card", 1, true), why)
    done, why = backend:reset_seat("no-such-card", CODE_SEAT)
    eq(done, nil)
    ok(why:find("no card", 1, true), why)
    eq(assert(fs.read(file_of(home))), before)
end)

local SEAT_PROBE = table.concat({
    'local command = require("@dev/command")',
    'local board = require("@dev/board")',
    "return command({",
    '    summary = "Read the seats of a card the way a land check does",',
    '    args = { { name = "card", required = true } },',
    "    run = function(_, args, ctx)",
    "        local found = assert(board.find({ root = ctx.root }))",
    "        local card = assert(found:find_card(args.card))",
    "        for _, seat in ipairs(assert(found.backend:seats(card.card.id))) do",
    "            print(`seat {seat.name} {seat.holder} {seat.verdict} {seat.revision}`)",
    "        end",
    "        return 0",
    "    end,",
    "})",
    "",
}, "\n")

test("show prints the seats of a local card and board.find reads them", function()
    -- Claim a card and answer its code seat
    local root, home = local_board()
    local id = planned_in(root, home, "Alpha", Column.READY)
    local out, code = dev(root, home, { "board", "take", id, "--as", "r/one" })
    eq(code, 0, out)
    local backend = localboard.new({ name = "mine", path = file_of(home), private = true })
    local full = card_named(document(file_of(home)), "Alpha").id
    eq({ backend:seat_verdict(full, CODE_SEAT, "r/rev", APPROVED, "abc123") }, { true })

    -- Expect show to print the seats block
    out, code = dev(root, home, { "board", "show", id })
    eq(code, 0, out)
    ok(
        out:find(`seats:\n- {CODE_SEAT} r/rev {APPROVED} abc123\n- {STYLE_SEAT} - - -\n`, 1, true),
        out
    )

    -- Read the same seats through board.find and the backend
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    assert(fs.write(root .. "/.dev/commands/seatprobe.luau", SEAT_PROBE))
    out, code = dev(root, home, { "seatprobe", id })
    eq(code, 0, out)
    ok(
        out:find(
            `seat {CODE_SEAT} r/rev {APPROVED} abc123\nseat {STYLE_SEAT} nil nil nil\n`,
            1,
            true
        ),
        out
    )
end)
