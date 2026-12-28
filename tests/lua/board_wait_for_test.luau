--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local wait = require("@dev/board/wait")
local box = require("@dev/cmd/box")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local MOVED_A = board_support.MOVED_A
local TRIMMED_NOTICE = board_support.TRIMMED_NOTICE
local waiter = board_sandbox_support.waiter
local waited = board_sandbox_support.waited
local got = board_sandbox_support.got

local MOVED_B = "moved 11111111 out of " .. board.DEFAULT_NAMES.icebox

test("wait --for human ignores a human move older than the wait's start", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }

    -- Wait through a move before the start and a move after it
    local result = waited({
        got("1", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 99,
        }),
        got("2", {
            kind = "task_moved",
            task_id = ID_C,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 101,
        }),
        got("3"),
    }, { "--for", "human" }, { cards = cards, now = 100 })

    -- Expect only the later move to wake the wait
    eq(result.output, "moved cccccccc out of " .. board.DEFAULT_NAMES.blocked)
end)

test("wait --for human keeps waiting on a trimmed stream with no moved card", function()
    -- Hold a Blocked card and an Icebox card
    local cards = {
        { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false },
        { id = ID_B, column = board.DEFAULT_NAMES.icebox, labels = {}, done = false },
    }

    -- Wait through trims with a move of a card the board never held
    local result, seen, path = waited({
        { oldest = "9" },
        got("10", {
            kind = "task_moved",
            task_id = ID_C,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
        }),
        got("11"),
        { oldest = "20" },
        { message = "stop" },
    }, { "--for", "human" }, { cards = cards })

    -- Expect every trim to resume from its oldest cursor
    eq(result.message, "Stop.")
    eq(seen.afters, { "none", "9", "10", "11", "20" })
    eq(fs.read(path .. ".human.cursor"), "20\n")
end)

test("wait --for human names the card that left Blocked on a trimmed stream", function()
    -- Show the card in Blocked on the first read and in Ready after
    local before =
        { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }
    local after = { { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false } }
    local reads = 0
    local replies = { { oldest = "9" } }
    local backend, seen = waiter(replies)
    function backend:cards()
        reads = reads + 1
        return reads == 1 and before or after
    end

    -- Wait through a trimmed cursor
    local path = support.tempdir() .. "/wait"
    local result = cmd_board.wait(backend, { ["for"] = "human" }, {
        stem = path,
        nap = function() end,
        random = function()
            return 0
        end,
        now = function()
            return 0
        end,
        notice = function() end,
    })

    -- Expect the card named as moved and the trimmed cursor saved
    eq(result.output, MOVED_A .. TRIMMED_NOTICE)
    eq(seen.afters, { "none" })
    eq(fs.read(path .. ".human.cursor"), "9\n")
end)

local function trimmed_wait(before, after)
    local reads = 0
    local backend = waiter({ { oldest = "9" } })
    function backend:cards()
        reads = reads + 1
        return reads == 1 and before or after
    end
    return cmd_board.wait(backend, { ["for"] = "human" }, {
        stem = support.tempdir() .. "/wait",
        nap = function() end,
        random = function()
            return 0
        end,
        now = function()
            return 0
        end,
        notice = function() end,
    })
end

test("wait --for human counts a human move in the second the wait started", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }

    -- Wait through a move stamped at the start second
    local result = waited({
        got("1", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 100,
        }),
        got("2"),
    }, { "--for", "human" }, { cards = cards, now = 100 })

    -- Expect the move to count
    eq(result.output, MOVED_A)
end)

test("wait --for human reports a Blocked card that vanished on a trimmed stream", function()
    local sat = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }
    local result = trimmed_wait(sat, {})
    eq(result.output, MOVED_A .. TRIMMED_NOTICE)
end)

test("wait --for human reports an Icebox card that left on a trimmed stream", function()
    local before = { { id = ID_B, column = board.DEFAULT_NAMES.icebox, labels = {}, done = false } }
    local after = { { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false } }
    local result = trimmed_wait(before, after)
    eq(result.output, MOVED_B .. TRIMMED_NOTICE)
end)

test("wait --for human ignores the landing turn card leaving Icebox on a trimmed stream", function()
    local name = board.TURN_NAME
    local before = {
        { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false },
        {
            id = ID_B,
            name = name,
            column = board.DEFAULT_NAMES.icebox,
            labels = {},
            done = false,
        },
    }
    local after = {
        { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        {
            id = ID_B,
            name = name,
            column = support.COLUMN_NAME.READY,
            labels = {},
            done = false,
        },
    }
    local result = trimmed_wait(before, after)
    eq(result.output, MOVED_A .. TRIMMED_NOTICE)
end)

test("wait --for lead wakes once on a needs:lead card in Blocked", function()
    -- Hold lead cards that are wanted, owned, claimed or not in Blocked
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } },
        {
            id = ID_B,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:lead", "needs:human" },
        },
        { id = ID_C, column = support.COLUMN_NAME.READY, labels = { "needs:lead" } },
        {
            id = ID_D,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:lead" },
            claimant = "x",
        },
    }

    -- Wait for the lead through events on those cards
    local result, seen, path = waited({
        got("1"),
        got(
            "2",
            { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_updated", task_id = ID_D, column = support.COLUMN_NAME.BLOCKED }
        ),
        got(
            "3",
            { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }
        ),
    }, { "--for", "lead" }, { cards = cards })

    -- Expect the one wanted card named once
    eq(result.output, "11111111 is labelled needs:lead in Blocked")
    eq(seen.kinds[1], "task_added,task_moved,task_updated,comment_added")
    eq(fs.read(path .. ".lead.cursor"), "3\n")
end)

test("wait --for lead skips a run card and a card an open card blocks", function()
    -- Hold a run card and two lead cards
    local cards = {
        {
            id = ID_A,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { board.NEEDS_LEAD, board.RUN },
        },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
        { id = ID_C, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
    }

    -- Wait for the lead while an open card blocks one of them
    local result = waited({
        got("1"),
        got(
            "2",
            { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED }
        ),
        got("3", { kind = "task_added", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards = cards, blockers = { [ID_B] = true } })

    -- Expect only the unblocked lead card named
    eq(result.output, "cccccccc is labelled needs:lead in Blocked")
end)

local function held_card(label)
    return { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { label } }
end

local function done_event(id)
    return { kind = "task_moved", task_id = id, column = support.COLUMN_NAME.DONE }
end

local function blocked_event(id)
    return { kind = "task_added", task_id = id, column = support.COLUMN_NAME.BLOCKED }
end

local function lead_card(id)
    return { id = id, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } }
end

test("wait --for lead announces a card once its last blocker is Done", function()
    -- Hold a card behind one open blocker
    local blockers = { [ID_A] = true }

    -- Wait for the lead, clearing the blocker before the Done event
    local result, _, path = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "lead" }, {
        cards = { held_card(board.NEEDS_LEAD) },
        blockers = blockers,
        before = {
            [3] = function()
                blockers[ID_A] = nil
            end,
        },
    })

    -- Expect the card named once its last blocker is done
    eq(result.output, "11111111 is labelled needs:lead in Blocked")
    eq(fs.read(path .. ".lead.cursor"), "3\n")
end)

test("wait --for lead keeps quiet while another open blocker holds the card", function()
    local result, seen = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
        got("4", blocked_event(ID_C)),
    }, { "--for", "lead" }, {
        cards = { lead_card(ID_A), lead_card(ID_C) },
        blockers = { [ID_A] = true },
    })
    eq(result.output, "cccccccc is labelled needs:lead in Blocked")
    eq(#seen.afters, 4)
end)

test("wait --for planner announces a held card once its last open child closes", function()
    -- Hold an epic with one child still open
    local epic = held_card(board.NEEDS_PLANNER)
    epic.epic = { done = 1, total = 2 }

    -- Wait for the planner, closing the last child before the Done event
    local result = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "planner" }, {
        cards = { epic },
        before = {
            [3] = function()
                epic.epic.done = 2
            end,
        },
    })

    -- Expect the epic named once its last child closes
    eq(result.output, "11111111 is labelled needs:planner in Blocked")
end)

test("wait --for lead announces a card once when its own event arrives with Done", function()
    -- Hold a card behind one open blocker
    local blockers = { [ID_A] = true }

    -- Wait for the lead with the card event and the Done event in one reply
    local result = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", blocked_event(ID_A), done_event(ID_B)),
    }, { "--for", "lead" }, {
        cards = { lead_card(ID_A) },
        blockers = blockers,
        before = {
            [3] = function()
                blockers[ID_A] = nil
            end,
        },
    })

    -- Expect the card named once
    eq(result.output, "11111111 is labelled needs:lead in Blocked")
end)

test("wait --for lead announces a card once and not on a later Done event", function()
    -- Hold two lead cards with one of them behind an open blocker
    local blockers = { [ID_A] = true }
    local cards = { lead_card(ID_A), lead_card(ID_C) }

    -- Wait for the lead, clearing the blocker before the Done event
    local first, _, path = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "lead" }, {
        cards = cards,
        blockers = blockers,
        before = {
            [3] = function()
                blockers[ID_A] = nil
            end,
        },
    })

    -- Expect the first card named
    eq(first.output, "11111111 is labelled needs:lead in Blocked")

    -- Wait again from the saved cursor through a later Done event
    local later = waited({
        got("4", done_event(ID_B)),
        got("5", blocked_event(ID_C)),
    }, { "--for", "lead" }, { cards = cards, blockers = blockers, path = path })

    -- Expect only the next card named
    eq(later.output, "cccccccc is labelled needs:lead in Blocked")
end)

test("wait --for lead fails and keeps the cursor on unreadable blockers", function()
    -- Hold one lead card
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
    }

    -- Wait for the lead while the blocker read fails
    local result, _, path = waited({
        got("1"),
        got("2", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards = cards, blocked_error = "bad links" })

    -- Expect a failure with the cursor left where it was
    eq(result.code, 1)
    eq(fs.read(path .. ".lead.cursor"), "1\n")
end)

test("wait --for planner wakes once on a needs:planner card in Blocked", function()
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:planner" } },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } },
        {
            id = ID_C,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:planner", "needs:human" },
        },
    }
    local result, seen, path = waited({
        got("1"),
        got(
            "2",
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_updated", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }
        ),
        got("3", { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "planner" }, { cards = cards })

    -- Expect the one wanted card named once
    eq(result.output, "11111111 is labelled needs:planner in Blocked")
    eq(seen.kinds[1], "task_added,task_moved,task_updated,comment_added")
    eq(fs.read(path .. ".planner.cursor"), "3\n")
end)

local ASKED_AT = "2026-11-02T10:00:00Z"
local EARLIER_AT = "2026-11-02T08:00:00Z"

local function asking(addressee, at, answer)
    return {
        actor = "agent",
        at = at or ASKED_AT,
        body = "A question",
        question = { text = "Which?", choices = {}, addressee = addressee, answer = answer },
    }
end

local function asked_board()
    return {
        { id = ID_A, name = "A", column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_B, name = "B", column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_C, name = "C", column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_D, name = "D", column = support.COLUMN_NAME.READY, labels = {}, done = false },
    }
end

local function commented_on(cursor, id)
    return got(cursor, { kind = "comment_added", task_id = id, column = support.COLUMN_NAME.READY })
end

test("wait for lead wakes on a question asked to the lead", function()
    -- Ask the lead in a comment written after the wait began
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

    -- Wait for the lead through that comment
    local result, _, path = waited({ got("1"), commented_on("2", ID_A) }, { "--for", "lead" }, {
        cards = asked_board(),
        comments = { [ID_A] = { asking("Lead") } },
        now = started,
    })

    -- Expect the card named as asking the lead
    eq(result.output, "11111111 has a question for lead")
    eq(fs.read(path .. ".lead.cursor"), "2\n")
end)

test("wait for lead ignores a plain note and an answered question", function()
    -- Hold a plain note, an answered question, a question to a member and an older question
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local comments = {
        [ID_A] = { { actor = "agent", at = ASKED_AT, body = "A note" } },
        [ID_B] = { asking("lead", ASKED_AT, { choice = 1, answered_by = "chip" }) },
        [ID_C] = { asking("compass-c1") },
        [ID_D] = { asking("lead", EARLIER_AT) },
    }

    -- Label the first card for the lead
    local cards = asked_board()
    cards[1].column = support.COLUMN_NAME.BLOCKED
    cards[1].labels = { board.NEEDS_LEAD }

    -- Wait for the lead through a comment on each card, then a label event on the first
    local result, seen = waited({
        got("1"),
        commented_on("2", ID_A),
        commented_on("3", ID_B),
        commented_on("4", ID_C),
        commented_on("5", ID_D),
        got("6", { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards = cards, comments = comments, now = started })

    -- Expect the wait to hold through the four comments and wake only on the label
    eq(result.output, "11111111 is labelled needs:lead in Blocked")
    eq(#seen.afters, 6)
end)

test("wait for planner wakes on a question asked to the planner", function()
    -- Ask the planner in a comment written after the wait began
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

    -- Wait for the planner through that comment, with a lead question on another card
    local result = waited({
        got("1"),
        commented_on("2", ID_B),
        commented_on("3", ID_A),
    }, { "--for", "planner" }, {
        cards = asked_board(),
        comments = { [ID_A] = { asking("Planner") }, [ID_B] = { asking("lead") } },
        now = started,
    })

    -- Expect the planner's card named
    eq(result.output, "11111111 has a question for planner")
end)

test("wait for lead ignores a question that a later note followed", function()
    -- Hold a question to the lead that a newer plain note follows, and a labelled card
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local cards = asked_board()
    cards[4].column = support.COLUMN_NAME.BLOCKED
    cards[4].labels = { board.NEEDS_LEAD }
    local note = { actor = "agent", at = "2026-11-02T10:05:00Z", body = "Handled" }

    -- Wait for the lead through a comment on the stale card, then a label event
    local result = waited({
        got("1"),
        commented_on("2", ID_A),
        got("3", { kind = "task_updated", task_id = ID_D, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, {
        cards = cards,
        comments = { [ID_A] = { asking("lead"), note } },
        now = started,
    })

    -- Expect the stale question to wake nothing
    eq(result.output, "dddddddd is labelled needs:lead in Blocked")
end)

test("wait for lead names a card with two comment events once", function()
    -- Ask the lead in a comment written after the wait began
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local event = { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }

    -- Wait for the lead through two comment events on the same card
    local result = waited({ got("1"), got("2", event, event) }, { "--for", "lead" }, {
        cards = asked_board(),
        comments = { [ID_A] = { asking("lead") } },
        now = started,
    })

    -- Expect one line for the card
    eq(result.output, "11111111 has a question for lead")
end)

test("wait for lead retries an unreadable comment read", function()
    -- Ask the lead in a comment written after the wait began
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

    -- Wait for the lead while the first comment read fails
    local result, seen = waited({
        got("1"),
        commented_on("2", ID_A),
        commented_on("2", ID_A),
        got("3"),
    }, { "--for", "lead" }, {
        cards = asked_board(),
        comments_errors = { true },
        comments = { [ID_A] = { asking("lead") } },
        now = started,
    })

    -- Expect the question after one nap
    eq(result.output, "11111111 has a question for lead")
    eq(seen.naps, { 30 })
end)

for _, stage in ipairs({
    support.COLUMN_NAME.REVIEW,
    support.COLUMN_NAME.VERIFY,
    support.COLUMN_NAME.RELEASE,
}) do
    test(
        "wait --for " .. stage:lower() .. " prints the unclaimed card that reached " .. stage,
        function()
            -- Hold a free card and a claimed card in the stage and one in Ready
            local cards = {
                { id = ID_A, column = stage },
                { id = ID_B, column = stage, claimant = "x" },
                { id = ID_C, column = support.COLUMN_NAME.READY },
            }

            -- Wait for the stage through moves of those cards
            local result, seen, path = waited({
                got("1"),
                got(
                    "2",
                    { kind = "task_moved", task_id = ID_B, column = stage },
                    { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY }
                ),
                got("3", { kind = "task_moved", task_id = ID_A, column = stage }),
            }, { "--for", stage:lower() }, { cards = cards })

            -- Expect the free card named once
            eq(result.output, "moved 11111111 to " .. stage)
            eq(seen.kinds[1], "task_added,task_moved")
            eq(fs.read(path .. "." .. stage:lower() .. ".cursor"), "3\n")
        end
    )
end

test("wait refuses a --for that names no stage", function()
    local result = waited({}, { "--for", "verifier" })
    eq(result.code, 2)
end)

test("wait --for lead leaves the cursor alone when the board cannot be read", function()
    local result, _, path = waited({
        got("1"),
        got("2", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards_error = "pomb is down" })
    eq(result.code, 1)
    eq(fs.read(path .. ".lead.cursor"), "1\n")
end)

local DOWN = "Board unavailable: cannot reach https://p (curl exit 7)"

local function lead_added()
    return got("2", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED })
end

local function lead_board()
    return { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } } }
end

test("wait --for lead retries an unreachable board read", function()
    local result, seen = waited(
        { got("1"), lead_added(), lead_added() },
        { "--for", "lead" },
        { cards = lead_board(), cards_errors = { DOWN } }
    )
    eq(result.output, "11111111 is labelled needs:lead in Blocked")
    eq(seen.naps, { 30 })
end)

test("wait --for lead asks again from the same cursor after an unreachable board read", function()
    local result, seen, path = waited(
        { got("1"), lead_added(), lead_added() },
        { "--for", "lead" },
        { cards = lead_board(), cards_errors = { DOWN } }
    )
    eq(result.code, nil)
    eq(seen.afters, { "none", "1", "1" })
    eq(fs.read(path .. ".lead.cursor"), "2\n")
end)

test("wait --for lead gives up after ten unreachable board reads and keeps the cursor", function()
    -- Queue ten board reads that fail
    local replies = { got("1") }
    local errors = {}
    for i = 1, 10 do
        replies[#replies + 1] = lead_added()
        errors[i] = DOWN
    end

    -- Wait for the lead until it gives up
    local result, seen, path = waited(replies, { "--for", "lead" }, { cards_errors = errors })

    -- Expect a failure, nine naps and the cursor left in place
    eq(result.code, 1)
    ok(result.message:find("curl exit 7", 1, true), result.message)
    eq(#seen.naps, 9)
    eq(fs.read(path .. ".lead.cursor"), "1\n")
end)

local function comment_added()
    return got("2", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY })
end

local function human_board()
    return {
        {
            id = ID_A,
            name = "Card A",
            column = support.COLUMN_NAME.READY,
            labels = {},
            done = false,
        },
    }
end

test("wait --for human retries an unreachable comment read", function()
    -- Start the wait before the owner's comment
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

    -- Wait for the owner while the second card read is unreachable
    local result, seen = waited({
        got("1"),
        comment_added(),
        comment_added(),
        got("3"),
    }, { "--for", "human" }, {
        cards = human_board(),
        cards_errors = { false, DOWN },
        comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
        now = started,
    })

    -- Expect the owner's comment after one nap
    eq(result.output, "the owner commented on 11111111")
    eq(seen.naps, { 30 })
    eq(seen.afters, { "none", "1", "1", "2" })
end)

test("wait --for human retries a failed comment read", function()
    -- Start the wait before the owner's comment
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

    -- Wait for the owner while the first comment read fails
    local result, seen = waited({
        got("1"),
        comment_added(),
        comment_added(),
        got("3"),
    }, { "--for", "human" }, {
        cards = human_board(),
        comments_errors = { true },
        comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
        now = started,
    })

    -- Expect the owner's comment after one nap
    eq(result.output, "the owner commented on 11111111")
    eq(seen.naps, { 30 })
    eq(seen.afters, { "none", "1", "1", "2" })
end)

test("wait --for human gives up after ten failed comment reads", function()
    -- Queue ten comment reads that fail
    local replies = { got("1") }
    local errors = {}
    for _ = 1, 10 do
        replies[#replies + 1] = comment_added()
        errors[#errors + 1] = true
    end

    -- Wait for the owner until it gives up
    local result, seen = waited(replies, { "--for", "human" }, {
        cards = human_board(),
        comments_errors = errors,
        comments = {},
    })

    -- Expect a failure naming the card and nine naps
    eq(result.code, 1)
    ok(result.message:find("Could not read the comments of " .. ID_A, 1, true), result.message)
    eq(#seen.naps, 9)
end)

test("a card whose comments answer 404 is not an owner comment", function()
    -- Read a card whose comments answer 404
    local card = { id = ID_A, name = "Gone", done = false }
    local gone = {
        comments = function()
            return nil, "Board refused: Pomb answered 404: not found."
        end,
    }
    eq(wait.commented(gone, card), false)

    -- Read a card whose comments answer 502
    local down = {
        comments = function()
            return nil, "Board unavailable: Pomb answered 502: bad gateway."
        end,
    }
    local found, why = wait.commented(down, card)
    eq(found, nil)
    eq(why, "Could not read the comments of " .. ID_A .. " Gone.")

    -- Wait for the owner across a card that vanished and one that stayed
    local result = waited({
        got("1"),
        got(
            "2",
            { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY },
            { kind = "comment_added", task_id = ID_B, column = support.COLUMN_NAME.READY }
        ),
        got("3"),
    }, { "--for", "human" }, {
        cards = {
            { id = ID_A, name = "Gone", column = support.COLUMN_NAME.READY, labels = {} },
            { id = ID_B, name = "Here", column = support.COLUMN_NAME.READY, labels = {} },
        },
        now = assert(box.parse_time("2026-11-02T09:00:00Z")),
        comments_gone = { [ID_A] = true },
        comments = {
            [ID_B] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } },
        },
    })

    -- Expect only the card that stayed to count
    eq(result.output, "the owner commented on " .. ID_B:sub(1, 8))
end)

local function window_board()
    local at = "2026-11-02T10:00:00Z"
    return {
        cards = {
            { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
            { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false },
            { id = ID_C, column = support.COLUMN_NAME.REVIEW, labels = {}, done = false },
        },
        comments = {
            [ID_A] = { { actor = "human", at = at, body = "1" } },
            [ID_B] = { { actor = "human", at = at, body = "2" } },
            [ID_C] = { { actor = "agent", at = at, body = "3" } },
        },
    }
end

local function comment_on(cursor, id, column)
    return got(cursor, { kind = "comment_added", task_id = id, column = column })
end

test("wait --for human restarts the settle window on each new owner event", function()
    -- Step the clock so each owner event lands inside the window
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local opts = window_board()
    local offsets = { 0, 0, 0, 50, 100, 100 }
    function opts.now(count)
        return started + offsets[count + 1]
    end

    -- Wait for the owner through three comments and a quiet reply
    local result, seen = waited({
        got("1"),
        comment_on("2", ID_A, support.COLUMN_NAME.READY),
        comment_on("3", ID_B, support.COLUMN_NAME.READY),
        comment_on("4", ID_C, support.COLUMN_NAME.REVIEW),
        got("5"),
    }, { "--for", "human" }, opts)

    -- Expect both owner comments in one report after five waits
    eq(result.output, "the owner commented on 11111111\nthe owner commented on " .. ID_B:sub(1, 8))
    eq(#seen.afters, 5)
end)

test("wait --for human closes the window once a non-matching event is late", function()
    -- Step the clock so a late event lands past the window
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local opts = window_board()
    local offsets = { 0, 0, 0, 61, 61 }
    function opts.now(count)
        return started + offsets[count + 1]
    end

    -- Wait for the owner through a comment, an agent event and a late comment
    local result, seen = waited({
        got("1"),
        comment_on("2", ID_A, support.COLUMN_NAME.READY),
        comment_on("3", ID_C, support.COLUMN_NAME.REVIEW),
        comment_on("4", ID_B, support.COLUMN_NAME.READY),
    }, { "--for", "human" }, opts)

    -- Expect the window closed on the first comment alone
    eq(result.output, "the owner commented on 11111111")
    eq(#seen.afters, 3)
end)

test("wait --for human skips a comment whose time it cannot read", function()
    -- Give the first card a comment with an unreadable time
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local opts = window_board()
    opts.now = started
    opts.comments[ID_A] = { { actor = "human", at = "not a time", body = "1" } }

    -- Wait for the owner through comments on both cards
    local result = waited({
        got("1"),
        comment_on("2", ID_A, support.COLUMN_NAME.READY),
        comment_on("3", ID_B, support.COLUMN_NAME.READY),
        got("4"),
    }, { "--for", "human" }, opts)

    -- Expect only the readable comment to count
    eq(result.output, "the owner commented on " .. ID_B:sub(1, 8))
end)

test("wait --for human reads no comments of a card it already reported", function()
    -- Record every comment read
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local reads = {}

    -- Wait for the owner through two comment events on one card
    local result = waited({
        got("1"),
        comment_added(),
        comment_added(),
        got("4"),
    }, { "--for", "human" }, {
        cards = human_board(),
        reads = reads,
        comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
        now = started,
    })

    -- Expect the card reported once and its comments read once
    eq(result.output, "the owner commented on 11111111")
    eq(reads, { ID_A })
end)

test("wait --for human gives up after ten unreachable comment reads and saves no cursor", function()
    -- Queue ten card reads that are unreachable
    local replies = { got("1") }
    local errors = { false }
    for _ = 1, 10 do
        replies[#replies + 1] = comment_added()
        errors[#errors + 1] = DOWN
    end

    -- Wait for the owner until it gives up
    local result, seen, path = waited(replies, { "--for", "human" }, {
        cards = human_board(),
        cards_errors = errors,
    })

    -- Expect a failure, nine naps and no cursor saved
    eq(result.code, 1)
    ok(result.message:find("curl exit 7", 1, true), result.message)
    eq(#seen.naps, 9)
    eq((fs.read(path .. ".human.cursor")), nil)
end)
