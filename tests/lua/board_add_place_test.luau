--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample
local planned = board_support.planned
local new_card_args = board_support.new_card_args
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev

local PLAIN_ADD = {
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

local function add_args(name, extra)
    local args = { "board", "add", name }
    for _, word in ipairs(PLAIN_ADD) do
        args[#args + 1] = word
    end
    for _, word in ipairs(extra or {}) do
        args[#args + 1] = word
    end
    return args
end

local function local_cards()
    -- Open a local board
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    })

    -- Initialise it
    local out, code = dev(root, home, { "board", "init" })
    testing.eq(code, 0, out)

    -- Add three cards and keep their ids
    local ids = {}
    for _, name in ipairs({ "One", "Two", "Three" }) do
        local args = {
            "board",
            "add",
            name,
            "--size",
            "1",
            "--description",
            support.READY_DESCRIPTION,
            "--id-only",
        }
        for _, outcome in ipairs(support.READY_OUTCOMES) do
            args[#args + 1] = "--done-when"
            args[#args + 1] = outcome.name
        end
        for _, row in ipairs(support.READY_CHECKS) do
            args[#args + 1] = "--checks"
            args[#args + 1] = row
        end
        ids[name] = dev(root, home, args):gsub("%s+$", "")
    end

    -- Hand back the board with the ids by name
    return root, home, ids
end

local function backlog_names(root, home)
    local names = {}
    for line in
        dev(root, home, { "board", "ls", "--column", support.Column.BACKLOG }):gmatch("[^\n]+")
    do
        names[#names + 1] = line:match("(%S+)$")
    end
    return names
end

local function pomb_placed(extra)
    -- Add a Ready card with every field it needs
    local root, home = sandbox()
    local args = {
        "board",
        "add",
        "New",
        "--column",
        support.Column.READY,
        "--size",
        "1",
        "--description",
        V2,
        "--checks",
        "dev test",
        "--done-when",
        "a " .. board.JUDGEMENT,
        "--done-when",
        "b " .. board.JUDGEMENT,
        "--done-when",
        "c " .. board.JUDGEMENT,
    }

    -- Append the placement flags
    for _, word in ipairs(extra) do
        args[#args + 1] = word
    end

    -- Run it and hand back what Pomb saw
    local out, code = dev(root, home, args)
    return out, code, requests(root)
end

testing.test("add --top places the card first", function()
    -- Hold a local board with three cards
    local root, home = local_cards()

    -- Add a card at the top and expect it first
    local out, code = dev(root, home, add_args("Top", { "--top" }))
    testing.eq(code, 0, out)
    testing.eq(backlog_names(root, home), { "Top", "One", "Two", "Three" })

    -- Place a card at the top on Pomb and expect position zero
    local _, status, calls = pomb_placed({ "--top" })
    testing.eq(status, 0)
    testing.ok(calls:find('"position":0', 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
end)

testing.test("add --before places the card directly above CARD", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Add a card before the third and expect it there
    local out, code = dev(root, home, add_args("Mid", { "--before", ids.Three }))
    testing.eq(code, 0, out)
    testing.eq(backlog_names(root, home), { "One", "Two", "Mid", "Three" })

    -- Place a card before another on Pomb and expect the lookup and position
    local _, status, calls = pomb_placed({ "--before", "11111111-b" })
    testing.eq(status, 0)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
    testing.ok(calls:find('"position":1', 1, true), calls)
end)

testing.test("add --after places the card directly below CARD", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Add a card after the first and expect it there
    local out, code = dev(root, home, add_args("Mid", { "--after", ids.One }))
    testing.eq(code, 0, out)
    testing.eq(backlog_names(root, home), { "One", "Mid", "Two", "Three" })

    -- Place a card after another on Pomb and expect its position
    local _, status, calls = pomb_placed({ "--after", "11111111-a" })
    testing.eq(status, 0)
    testing.ok(calls:find('"position":1', 1, true), calls)
end)

testing.test("add refuses two placement flags and a CARD in another column", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Add with two placement flags
    local out, code = dev(root, home, add_args("Bad", { "--top", "--before", ids.One }))
    testing.eq(code, 2, out)
    out, code = dev(root, home, add_args("Bad", { "--before", ids.One, "--after", ids.Two }))
    testing.eq(code, 2, out)

    -- Add into a column other than the one the placement card is in
    out, code =
        dev(root, home, add_args("Bad", { "--column", support.Column.ICEBOX, "--after", ids.One }))
    testing.eq(code, 2, out)
    testing.ok(
        out:find(support.COLUMN_NAME.BACKLOG, 1, true)
            and out:find(support.COLUMN_NAME.ICEBOX, 1, true),
        out
    )
    testing.eq(backlog_names(root, home), { "One", "Two", "Three" })

    -- Add after a card that does not exist
    out, code = dev(root, home, add_args("Bad", { "--after", "zzzzzzzz" }))
    testing.eq(code, 1, out)
    testing.eq(backlog_names(root, home), { "One", "Two", "Three" })

    -- Place on Pomb with two flags and with a card in another column
    local pomb_out, status, calls = pomb_placed({ "--top", "--after", "11111111-a" })
    testing.eq(status, 2, pomb_out)
    testing.eq(calls:find("POST /", 1, true), nil)
    pomb_out, status, calls = pomb_placed({ "--after", "cccccccc" })
    testing.eq(status, 2, pomb_out)
    testing.eq(calls:find("POST /", 1, true), nil)
end)

testing.test("add --top --id-only prints the id alone", function()
    -- Hold a local board with three cards
    local root, home = local_cards()

    -- Add a card at the top and expect only its id
    local out, code = dev(root, home, add_args("Top", { "--top", "--id-only" }))
    testing.eq(code, 0, out)
    testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

    -- Place a card at the top on Pomb and expect only its id
    local pomb_out, status = pomb_placed({ "--top", "--id-only" })
    testing.eq(status, 0, pomb_out)
    testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
end)

testing.test("add --before --id-only prints the id alone", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Add a card before the third and expect only its id
    local out, code = dev(root, home, add_args("Mid", { "--before", ids.Three, "--id-only" }))
    testing.eq(code, 0, out)
    testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

    -- Place a card before another on Pomb and expect only its id
    local pomb_out, status = pomb_placed({ "--before", "11111111-b", "--id-only" })
    testing.eq(status, 0, pomb_out)
    testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
end)

testing.test("add --after --id-only prints the id alone", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Add a card after the first and expect only its id
    local out, code = dev(root, home, add_args("Mid", { "--after", ids.One, "--id-only" }))
    testing.eq(code, 0, out)
    testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

    -- Place a card after another on Pomb and expect only its id
    local pomb_out, status = pomb_placed({ "--after", "11111111-a", "--id-only" })
    testing.eq(status, 0, pomb_out)
    testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
end)

testing.test("add exits 1 when the move after it fails", function()
    -- Refuse the move that places the added card
    local backend = fake(sample())
    function backend:move()
        return nil, "pomb refused"
    end

    -- Add a card at the top of its column
    local args = new_card_args()
    args[#args + 1] = "--top"
    local result = cmd_board.run("add", args, backend)

    -- Report the card as added but not placed
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cccccccc was added to Backlog but not placed.", 1, true),
        result.message
    )
    testing.ok(result.unqueued)
end)

local function crowded(rooms)
    -- Make a card that waits in Verify for a place in Review
    local mover = planned()
    mover.column = support.COLUMN_NAME.VERIFY
    mover.outcomes = { { id = "s1", name = "a", done = false } }

    -- Hold a card that fills Review
    local held = {
        id = ID_A,
        name = "Held",
        column = support.COLUMN_NAME.REVIEW,
        size = "1 Pomodoro",
        color = "yellow",
        description = V2,
        labels = {},
        checks = {},
        outcomes = {},
    }

    -- Free the room after the given number of tries
    local backend = fake({ mover, held })
    local tries = 0
    function backend:limits()
        tries = tries + 1
        local at = tries <= rooms and 1 or 2
        return { columns = { [support.COLUMN_NAME.REVIEW] = at }, units = {}, groups = {} }
    end
    return backend
end

local function ticking(naps)
    local clock = 0
    return {
        random = function()
            return 0
        end,
        nap = function(seconds)
            naps[#naps + 1] = seconds
            clock = clock + seconds
        end,
        now = function()
            return clock
        end,
    }
end

testing.test("move names the full column with its count and limit", function()
    -- Move into a column that is full
    local backend = crowded(1)
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Expect a refusal that names the holder and the limit
    testing.eq(result.code, 3)
    testing.eq(
        result.message,
        support.COLUMN_NAME.REVIEW
            .. " holds 1 card ("
            .. ID_A:sub(1, board.MIN_PREFIX)
            .. "), at its limit of 1. Land one first."
    )

    -- Expect the refused move never sent
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end

    -- Move again when Pomb itself refuses the move as full
    backend = crowded(0)
    function backend:move()
        return nil, "no room", "full"
    end
    result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
    testing.eq(result.code, 3)
    testing.eq(result.message, "Pomb refused the move: no room")
end)

testing.test("move wait retries a full column until room frees", function()
    -- Hold a column that frees up after two tries
    local backend = crowded(2)
    local naps = {}
    local args = { "cccccccc", support.Column.REVIEW, "--wait", "60" }

    -- Move into it with a wait
    local result = cmd_board.move(backend, args, ticking(naps))

    -- Expect the move to land after two pauses
    testing.eq(result.code, nil)
    testing.eq(result.output, "moved cccccccc to " .. support.COLUMN_NAME.REVIEW)
    testing.eq(naps, { 5, 7.5 })

    -- Expect exactly one move sent
    local moves = 0
    for _, call in ipairs(backend.calls) do
        moves = moves + (call[1] == "move" and 1 or 0)
    end
    testing.eq(moves, 1)
end)

testing.test("waiting.move.backs.off while the column stays full", function()
    -- Hold a column that stays full
    local backend = crowded(100)
    local naps = {}
    local args = { "cccccccc", support.Column.REVIEW, "--wait", "600" }

    -- Move into it and wait out the whole bound
    cmd_board.move(backend, args, ticking(naps))

    -- Expect the pauses to grow and stop at the bound
    testing.eq(naps[1], 5)
    testing.eq(naps[2], 7.5)
    testing.eq(naps[3], 11.25)
    for i = 2, #naps - 1 do
        testing.ok(naps[i] >= naps[i - 1], "the pause shrank at " .. i)
        testing.ok(naps[i] <= 30, "the pause passed the bound at " .. i)
    end
    testing.eq(naps[#naps - 1], 30)
end)

testing.test("move wait gives up at its timeout with the full status", function()
    -- Hold a column that stays full
    local backend = crowded(100)
    local naps = {}
    local args = { "cccccccc", support.Column.REVIEW, "--wait", "40" }

    -- Move into it with a wait of forty seconds
    local result = cmd_board.move(backend, args, ticking(naps))

    -- Expect the full status after the pauses that fit
    testing.eq(result.code, 3)
    testing.eq(naps, { 5, 7.5, 11.25, 16.25 })

    -- Move again with a wait that is no number
    args[4] = "soon"
    result = cmd_board.move(backend, args)

    -- Expect a usage error
    testing.eq(result.code, 2)
end)

local function flight_group(rooms)
    -- Hold a card ready to be taken
    local taker = planned()
    taker.column = support.COLUMN_NAME.BLOCKED

    -- Hold a card that fills the in-flight group
    local held = {
        id = ID_A,
        name = "Held",
        column = support.COLUMN_NAME.PROGRESS,
        size = "1 Pomodoro",
        color = "yellow",
        description = V2,
        labels = {},
        checks = {},
        outcomes = {},
    }

    -- Free the room after the given number of tries and stub the claim
    local backend = fake({ taker, held })
    local tries = 0
    function backend:limits()
        tries = tries + 1
        local limit = tries <= rooms and 1 or 2
        local group = { columns = { support.COLUMN_NAME.PROGRESS }, limit = limit }
        return { columns = {}, units = {}, groups = { group } }
    end
    function backend:claim(id)
        backend.calls[#backend.calls + 1] = { "claim", id }
        return nil, "claim stubbed"
    end
    return backend
end

local function claim_calls(backend)
    local count = 0
    for _, call in ipairs(backend.calls) do
        count = count + (call[1] == "claim" and 1 or 0)
    end
    return count
end

local TAKE_AS = { "cccccccc", "--as", "dotfiles/implementer/cccccccc" }

local function take_args(...)
    local args = {}
    for _, word in ipairs(TAKE_AS) do
        args[#args + 1] = word
    end
    for _, word in ipairs({ ... }) do
        args[#args + 1] = word
    end
    return args
end

testing.test("take.waits.for.room.under.the.in-flight.limit", function()
    -- Hold a group that frees up after two tries
    local backend = flight_group(2)
    local naps = {}

    -- Take a card with a wait
    local result = cmd_board.take(backend, take_args("--wait", "60"), ticking(naps))

    -- Expect two pauses and one claim
    testing.eq(naps, { 5, 7.5 })
    testing.eq(result.message, "Claim stubbed.")
    testing.eq(claim_calls(backend), 1)
end)

testing.test("take.wait.gives.up.at.the.bound.with.exit.3", function()
    -- Hold a group that stays full
    local backend = flight_group(100)
    local naps = {}

    -- Take a card with a wait of forty seconds
    local result = cmd_board.take(backend, take_args("--wait", "40"), ticking(naps))

    -- Expect the full status after the pauses that fit and no claim
    testing.eq(result.code, 3)
    testing.eq(naps, { 5, 7.5, 11.25, 16.25 })
    testing.eq(claim_calls(backend), 0)
    testing.ok(result.message:find("at the limit of 1. Land one first.", 1, true), result.message)

    -- Take a card with no wait
    backend = flight_group(100)
    naps = {}
    result = cmd_board.take(backend, take_args(), ticking(naps))

    -- Expect the full status at once
    testing.eq(result.code, 3)
    testing.eq(naps, {})
    testing.eq(claim_calls(backend), 0)
end)

testing.test("take.wait.refuses.a.bad.number.of.seconds", function()
    -- Hold a group with room
    local backend = flight_group(0)

    -- Take a card with a wait that is no whole number in range
    for _, seconds in ipairs({ "soon", "1.5", "86401" }) do
        local result = cmd_board.take(backend, take_args("--wait", seconds))
        testing.eq(result.code, 2)
    end

    -- Expect no claim made
    testing.eq(claim_calls(backend), 0)
end)

local function local_card_state(home, id)
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            return card
        end
    end
end

testing.test("take --from moves the claim and notes both names", function()
    -- Hold a local board with three cards
    local root, home, ids = local_cards()

    -- Take a card as the runner
    local out, code = dev(root, home, { "board", "take", ids.One }, { agent = "r/runner" })
    testing.eq(code, 0, out)

    -- Take it over from the runner as the lead
    out, code = dev(
        root,
        home,
        { "board", "take", ids.One, "--from", "r/runner" },
        { agent = "r/lead" }
    )
    testing.eq(code, 0, out)

    -- Expect the claim to belong to the lead
    local card = local_card_state(home, ids.One)
    testing.eq(card.claim.claimant, "r/lead")

    -- Expect the handoff noted in the comments
    local bodies = {}
    for _, comment in ipairs(card.comments) do
        bodies[#bodies + 1] = comment.body
    end
    local text = table.concat(bodies, "\n")
    testing.ok(text:find("handoff: r/runner released the claim and r/lead took it", 1, true), text)

    -- Release the card
    dev(root, home, { "board", "release", ids.One }, { agent = "r/lead" })
end)

testing.test("take --from refuses a name that is not the claimant and changes nothing", function()
    -- Hold a local board with a card the runner holds
    local root, home, ids = local_cards()
    dev(root, home, { "board", "take", ids.One }, { agent = "r/runner" })

    -- Take it over from a name that is not the claimant
    local out, code = dev(
        root,
        home,
        { "board", "take", ids.One, "--from", "r/other" },
        { agent = "r/lead" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("is claimed by r/runner, not by r/other", 1, true), out)
    testing.eq(local_card_state(home, ids.One).claim.claimant, "r/runner")

    -- Take over a card that has no claim
    out, code = dev(
        root,
        home,
        { "board", "take", ids.Two, "--from", "r/runner" },
        { agent = "r/lead" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("has no claim", 1, true), out)
    testing.eq(local_card_state(home, ids.Two).claim, nil)

    -- Release the runner's card
    dev(root, home, { "board", "release", ids.One }, { agent = "r/runner" })
end)
