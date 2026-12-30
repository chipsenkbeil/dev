--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local json = require("@dev/json")
local support = require("./support")
local board_support = require("./board_support")
local ID_C = board_support.ID_C
local LEAD = board_support.LEAD
local fake = board_support.fake
local only_comment_reads = board_support.only_comment_reads
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local colored = board_support.colored
local outcomes = board_support.outcomes
local as_agent = board_support.as_agent
local PLANNER = board_support.PLANNER

test(
    "outcome --rename posts one decision note with the old text, the new text and the reason",
    function()
        -- Give a green card two outcomes
        local card = colored("green")
        card.outcomes = outcomes(2)
        local old = card.outcomes[2].name
        local backend = fake({ card })

        -- Rename one with a reason
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "2", "New words", "--reason", "it was vague" },
            backend
        )

        -- Expect one decision note that carries the old text, the new text and the reason
        eq(result.output, "outcome cccccccc 2 reworded")
        eq(#backend.calls, 2)
        eq(backend.calls[2], {
            "note",
            ID_C,
            "Renamed outcome 2 from: " .. old .. " to: New words Reason: it was vague",
            { kind = "decision" },
        })
    end
)

test("outcome refuses missing arguments, blank text and a missing card", function()
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    eq(cmd_board.run("outcome", { "cccccccc" }, backend).code, 2)
    eq(cmd_board.run("outcome", { "cccccccc", "--tick" }, backend).code, 2)
    eq(cmd_board.run("outcome", { "cccccccc", "--tick", "1", "2" }, backend).code, 2)
    eq(cmd_board.run("outcome", { "cccccccc", "--rename", "1" }, backend).code, 2)
    eq(cmd_board.run("outcome", { "cccccccc", "   " }, backend).code, 2)
    eq(cmd_board.run("outcome", { "deadbeef", "x" }, backend).code, 1)
    eq(#backend.calls, 0)
end)

test(
    "a claimant cannot tick its card's outcome, another name can, and untick stays open",
    function()
        -- Give a green card two outcomes and a claimant
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.claimant = "project-run/a"
        local backend = fake({ card })

        -- Refuse a tick by the claimant
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--as", "project-run/a" },
            backend
        )
        eq(result.code, 1)
        ok(result.message:find("claimed by project-run/a", 1, true), result.message)
        eq(#backend.calls, 0)

        -- Accept a tick by another name
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--as", "project-run/b" },
            backend
        )
        eq(result.output, "outcome cccccccc 1 ticked by project-run/b")
        eq(backend.calls[1], { "set_outcome", ID_C, "s1", { done = true }, nil })

        -- Leave untick open to anyone
        result = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
        eq(result.output, "outcome cccccccc 1 unticked")
    end
)

local function writes(backend)
    local calls = {}
    for _, call in ipairs(backend.calls) do
        if call[1] ~= "comments" then
            calls[#calls + 1] = call
        end
    end
    return calls
end

test("size unsized is refused on a needs:human card for an agent", function()
    local cards = sample()
    cards[3].column = support.COLUMN_NAME.ICEBOX
    cards[3].labels = { board.NEEDS_HUMAN }
    local backend = fake(cards)
    as_agent("dotfiles/implementer/95f0e009", function()
        local result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
        eq(result.code, 1)
        ok(result.message:find(board.NEEDS_HUMAN, 1, true), result.message)
        eq(#backend.calls, 0)
    end)
end)

test("size 2 succeeds on a needs:human card in Blocked and Icebox", function()
    for _, column in ipairs({ support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.ICEBOX }) do
        local cards = sample()
        cards[3].column = column
        cards[3].labels = { board.NEEDS_HUMAN }
        local backend = fake(cards)
        as_agent("dotfiles/implementer/95f0e009", function()
            local result = cmd_board.run("size", { "cccccccc", "2" }, backend)
            eq(result.output, "sized cccccccc 2")
            eq(backend.calls[#backend.calls], { "set_size", ID_C, "green", nil })
        end)
    end
end)

test("outcome delete refuses a name that is not a lead", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Try the delete as names that are not leads
    for _, name in ipairs({ "dotfiles/implementer/95f0e009/1", "project-run/a" }) do
        as_agent(name, function()
            local result =
                cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason", "x" }, backend)
            eq(result.code, 1)
            ok(result.message:find("Only the lead deletes an outcome", 1, true), result.message)
            ok(result.message:find(name, 1, true), result.message)
        end)
    end

    -- Expect no write to reach the board
    eq(#backend.calls, 0)
end)

test("outcome delete by a lead notes the reason and the text", function()
    for _, column in ipairs({
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.ICEBOX,
    }) do
        -- Give a card in an open column three outcomes
        local card = colored("green")
        card.column = column
        card.outcomes = outcomes(3)
        local backend = fake({ card })

        -- Delete the middle outcome as a lead
        as_agent(LEAD, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--delete", "2", "--reason", "never", "achievable" },
                backend
            )
            eq(result.output, "outcome cccccccc 2 deleted")
        end)

        -- Expect the delete and a decision note with the reason and the old text
        local calls = writes(backend)
        eq(calls[1], { "delete_outcome", ID_C, "s2", nil })
        eq(
            calls[2][3],
            "Deleted outcome 2: " .. card.outcomes[2].name .. " Reason: never achievable"
        )
        eq(calls[2][4], { kind = "decision" })
    end
end)

test("outcome --delete names the deleted text and the reason when the note fails", function()
    local card = colored("green")
    card.column = support.COLUMN_NAME.BACKLOG
    card.outcomes = outcomes(2)
    local deleted = card.outcomes[2].name
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--delete", "2", "--reason", "never achievable" },
            backend
        )
        eq(result.code, 1)
        eq(result.unqueued, true)
        ok(result.message:find("was deleted, but the note failed", 1, true), result.message)
        ok(result.message:find(deleted, 1, true), result.message)
        ok(result.message:find("never achievable", 1, true), result.message)
    end)
end)

local function delete_in(backend, id)
    local result
    as_agent(LEAD, function()
        result = cmd_board.run(
            "outcome",
            { id, "--delete", "1", "--reason", "never", "achievable" },
            backend
        )
    end)
    return result
end

local function card_in(column)
    local card = colored("green")
    card.column = column
    card.outcomes = outcomes(2)
    return card
end

local LOCKED_COLUMNS = {
    support.COLUMN_NAME.READY,
    support.COLUMN_NAME.PROGRESS,
    support.COLUMN_NAME.REVIEW,
    support.COLUMN_NAME.VERIFY,
    support.COLUMN_NAME.RELEASE,
}

local function locked_fake(column, locked)
    local backend = fake({ card_in(column) })
    backend.locked = locked or LOCKED_COLUMNS
    return backend
end

local function outcome_run(backend, args)
    local result
    as_agent(LEAD, function()
        result = cmd_board.run("outcome", args, backend)
    end)
    return result
end

local function refused_in_locked(result, column)
    eq(result.code, 1)
    ok(result.message:find(column, 1, true), result.message)
    ok(result.message:find("locks outcomes", 1, true), result.message)
    ok(result.message:find("Move the card to Backlog first", 1, true), result.message)
    eq(result.unqueued, true)
end

test("an outcome add in a locked column is refused with the column named", function()
    for _, column in ipairs(LOCKED_COLUMNS) do
        local backend = locked_fake(column)
        refused_in_locked(outcome_run(backend, { "cccccccc", "A new outcome" }), column)
        eq(#writes(backend), 0)
        backend = locked_fake(column)
        refused_in_locked(outcome_run(backend, { "cccccccc", "--convert" }), column)
        eq(#writes(backend), 0)
    end
end)

test("outcome rename and delete in a locked column are refused", function()
    for _, column in ipairs(LOCKED_COLUMNS) do
        -- Lock the column
        local backend = locked_fake(column)

        -- Refuse a rename
        local renamed =
            outcome_run(backend, { "cccccccc", "--rename", "1", "New", "--reason", "why" })
        refused_in_locked(renamed, column)
        ok(renamed.message:find("rename is refused", 1, true), renamed.message)

        -- Refuse a delete and expect no write
        refused_in_locked(delete_in(backend, "cccccccc"), column)
        eq(#writes(backend), 0)
    end
end)

test("outcome add rename and delete work in an unlocked column", function()
    for _, column in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.BLOCKED,
        "QA",
    }) do
        -- Put the card in an unlocked column
        local backend = locked_fake(column)

        -- Add an outcome
        eq(outcome_run(backend, { "cccccccc", "A new outcome" }).output, "outcome cccccccc 3 added")

        -- Rename an outcome
        eq(
            outcome_run(backend, { "cccccccc", "--rename", "1", "New", "--reason", "why" }).output,
            "outcome cccccccc 1 reworded"
        )

        -- Delete an outcome
        eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
    end
end)

test("outcome tick and untick work in every column", function()
    for _, column in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
    }) do
        -- Put the card in the column
        local backend = locked_fake(column)

        -- Tick an outcome
        local ticked = cmd_board.run("outcome", { "cccccccc", "--tick", "1" }, backend)
        eq(ticked.output, "outcome cccccccc 1 ticked", column)

        -- Untick it again
        local unticked = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
        eq(unticked.output, "outcome cccccccc 1 unticked", column)
    end
end)

test("outcome change reads the board's lock on its own column names", function()
    -- Name the columns the board locks
    local custom = "Next"
    local cased = "Parked"

    -- Refuse a delete in each locked column, whatever its case
    for _, column in ipairs({ custom, cased:lower(), "QA" }) do
        local backend = locked_fake(column, { custom, cased, "QA" })
        refused_in_locked(delete_in(backend, "cccccccc"), column)
        eq(#writes(backend), 0)
    end

    -- Allow a delete in a column the board does not lock
    local backend = locked_fake(support.COLUMN_NAME.READY, { custom })
    eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
end)

test("outcome change refuses when the board's columns cannot be read", function()
    -- Give a Backlog card a board whose columns cannot be read
    local backend = locked_fake(support.COLUMN_NAME.BACKLOG)
    function backend:columns()
        return nil, "pomb is down"
    end

    -- Add an outcome and expect the refusal to carry the board's message
    local result = outcome_run(backend, { "cccccccc", "A new outcome" })
    eq(result.code, 1)
    ok(result.message:find("pomb is down", 1, true), result.message)

    -- Expect no write
    eq(#writes(backend), 0)
end)

test("outcome delete is allowed in Blocked and Backlog", function()
    for _, column in ipairs({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.ICEBOX,
    }) do
        local backend = fake({ card_in(column) })
        eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
        local calls = writes(backend)
        eq(calls[1], { "delete_outcome", ID_C, "s1", nil })
        eq(calls[2][4], { kind = "decision" })
    end
end)

test("outcome delete by a lead needs a reason", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a lead's delete that has no usable reason
    as_agent(LEAD, function()
        eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1" }, backend).code, 2)
        eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason" }, backend).code, 2)
        eq(
            cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason", "  " }, backend).code,
            2
        )
    end)

    -- Refuse the same delete from a name that is not a lead
    as_agent("dotfiles/implementer/95f0e009/1", function()
        eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1" }, backend).code, 2)
    end)

    -- Expect no write
    eq(#backend.calls, 0)
end)

test("outcome --delete by a lead needs a number, and a bad number deletes nothing", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a delete with no number, a stray word or a number past the last outcome
    as_agent(LEAD, function()
        eq(cmd_board.run("outcome", { "cccccccc", "--delete" }, backend).code, 2)
        eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1", "why" }, backend).code, 2)
        eq(
            cmd_board.run("outcome", { "cccccccc", "--delete", "3", "--reason", "x" }, backend).code,
            1
        )
    end)

    -- Expect nothing deleted
    eq(#writes(backend), 0)
end)

test("the claimant cannot delete an outcome under any name it is given", function()
    -- Give a green card two outcomes and a claimant
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Refuse a delete under the claimant's name and accept it under another
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--delete", "1", "--reason", "x", "--as", "project-run/a" },
            backend
        )
        eq(result.code, 1)
        ok(result.message:find("claimed by project-run/a", 1, true), result.message)
        ok(result.message:find("Pass the change back", 1, true), result.message)
        only_comment_reads(backend)

        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--delete", "1", "--reason", "x", "--as", "project-run/b" },
            backend
        )
        eq(result.output, "outcome cccccccc 1 deleted")
    end)
end)

local function claimed_card()
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.claimant = "dotfiles/implementer/a"
    return card
end

test("planner edit on a claimed card is refused", function()
    local backend = fake({ claimed_card() })
    as_agent(PLANNER, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "1", "New", "--reason", "x" },
            backend
        )
        eq(result.code, 1)
        ok(result.message:find("claimed by dotfiles/implementer/a", 1, true), result.message)
        ok(result.message:find("Move the card to Backlog", 1, true), result.message)
        only_comment_reads(backend)
    end)
end)

test("planner checks on a claimed card is refused", function()
    local backend = fake({ claimed_card() })
    as_agent(PLANNER, function()
        local result = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
        eq(result.code, 1)
        ok(result.message:find("claimed by dotfiles/implementer/a", 1, true), result.message)
        only_comment_reads(backend)
    end)
end)

---The tests and files edits, each a subcommand with its card and one argument.
local GUARD_EDITS = {
    { "tests", { "cccccccc", "one_test" } },
    { "paths", { "cccccccc", "src/a.rs" } },
}

test("a claimed card refuses tests and paths from its claimant", function()
    for _, edit in ipairs(GUARD_EDITS) do
        local backend = fake({ claimed_card() })
        as_agent("dotfiles/implementer/a", function()
            local result = cmd_board.run(edit[1], edit[2], backend)
            eq(result.code, 1)
            ok(result.message:find("claimed by dotfiles/implementer/a", 1, true), result.message)
            only_comment_reads(backend)
        end)
    end
end)

test("paths --add lets the claimant append new paths and notes the reason", function()
    -- Give the claimed card a file list that holds one path
    local card = claimed_card()
    card.files = { "src/a.rs" }
    local backend = fake({ card })

    -- Append one old and two new paths, one of them twice
    as_agent("dotfiles/implementer/a", function()
        local result = cmd_board.run("paths", {
            "cccccccc",
            "--add",
            "src/a.rs",
            "src/b.rs",
            "tests/b_test.luau",
            "src/b.rs",
            "--reason",
            "the plan missed a test",
        }, backend)

        -- Write the grown list and one note that names the added paths
        eq(result.code, nil, result.message)
        eq(result.output, "added files cccccccc, 2 names")
        eq(backend.calls[#backend.calls - 1], {
            "set_field",
            ID_C,
            "files",
            "src/a.rs\nsrc/b.rs\ntests/b_test.luau",
            nil,
        })
        eq(backend.calls[#backend.calls], {
            "note",
            ID_C,
            "Added files: src/b.rs, tests/b_test.luau. Reason: the plan missed a test",
            { kind = "status" },
        })
    end)
end)

test("paths --add with no new path writes nothing", function()
    local card = claimed_card()
    card.files = { "src/a.rs" }
    local backend = fake({ card })
    as_agent("dotfiles/implementer/a", function()
        local result = cmd_board.run(
            "paths",
            { "cccccccc", "--add", "src/a.rs", "--reason", "again" },
            backend
        )
        eq(result.code, nil, result.message)
        eq(result.output, "files cccccccc already hold those names")
        eq(#backend.calls, 0)
    end)
end)

test(
    "paths --add without a reason, and a reason without --add, exit 2 and write nothing",
    function()
        local backend = fake({ claimed_card() })
        as_agent("dotfiles/implementer/a", function()
            local result = cmd_board.run("paths", { "cccccccc", "--add", "src/a.rs" }, backend)
            eq(result.code, 2)
            ok(result.message:find("--reason", 1, true), result.message)
            result = cmd_board.run(
                "paths",
                { "cccccccc", "--add", "src/a.rs", "--reason", " " },
                backend
            )
            eq(result.code, 2)
            result = cmd_board.run("paths", { "cccccccc", "src/a.rs", "--reason", "why" }, backend)
            eq(result.code, 2)
            result = cmd_board.run("paths", { "cccccccc", "--add", "--reason", "why" }, backend)
            eq(result.code, 2)
            eq(#backend.calls, 0)
        end)
    end
)

test("paths --add on an unknown card exits 1 and writes nothing", function()
    local backend = fake({ claimed_card() })
    as_agent("dotfiles/implementer/a", function()
        local result =
            cmd_board.run("paths", { "deadbeef", "--add", "src/a.rs", "--reason", "why" }, backend)
        eq(result.code, 1)
        eq(#backend.calls, 0)
    end)
end)

test("paths --add names the added paths when the note fails after the write", function()
    -- Make the note fail once the field is written
    local backend = fake({ claimed_card() })
    function backend:note()
        return false, "Board unavailable."
    end

    -- Fail with the message that says the files were added
    as_agent("dotfiles/implementer/a", function()
        local result =
            cmd_board.run("paths", { "cccccccc", "--add", "src/a.rs", "--reason", "why" }, backend)
        eq(result.code, 1)
        ok(
            result.message:find("The files were added, but the note failed.", 1, true),
            result.message
        )
        ok(result.message:find("Added files: src/a.rs. Reason: why", 1, true), result.message)
        eq(backend.calls[#backend.calls][1], "set_field")
    end)
end)

test("a claimed card refuses tests and paths from a non-lead name", function()
    for _, edit in ipairs(GUARD_EDITS) do
        local backend = fake({ claimed_card() })
        as_agent(PLANNER, function()
            local result = cmd_board.run(edit[1], edit[2], backend)
            eq(result.code, 1)
            ok(result.message:find("Only the lead may", 1, true), result.message)
            only_comment_reads(backend)
        end)
    end
end)

test("an unclaimed card still takes tests and paths edits", function()
    for _, edit in ipairs(GUARD_EDITS) do
        local backend = fake({ colored("green") })
        as_agent(PLANNER, function()
            local result = cmd_board.run(edit[1], edit[2], backend)
            eq(result.code, nil, result.message)
            eq(backend.calls[#backend.calls][1], "set_field")
        end)
    end
end)

test("allow is refused to an unclaimed runner", function()
    -- Name a runner that never worked the card
    local backend = fake({ colored("green") })
    as_agent("dotfiles/implementer/z", function()
        local result =
            cmd_board.run("allow", { "cccccccc", "test-edits", "--reason", "why" }, backend)

        -- Refuse it with the lead-only reason and touch nothing
        eq(result.code, 1)
        ok(result.message:find("Only the lead sets a card's allow field.", 1, true), result.message)
        ok(
            result.message:find("DEV_AGENT dotfiles/implementer/z is refused", 1, true),
            result.message
        )
        eq(#backend.calls, 0)
    end)
end)

test("allow is refused to the claimant and a planner", function()
    for _, name in ipairs({ "dotfiles/implementer/a", PLANNER }) do
        -- Try to set the allow field of a claimed card
        local backend = fake({ claimed_card() })
        as_agent(name, function()
            local result =
                cmd_board.run("allow", { "cccccccc", "test-edits", "--reason", "why" }, backend)

            -- Refuse it with the lead-only reason and touch nothing
            eq(result.code, 1)
            ok(
                result.message:find("Only the lead sets a card's allow field.", 1, true),
                result.message
            )
            ok(result.message:find("DEV_AGENT " .. name .. " is refused", 1, true), result.message)
            eq(#backend.calls, 0)
        end)
    end
end)

test("allow is refused with no agent name", function()
    -- Send no agent name and no terminal
    local backend = fake({ colored("green") })
    as_agent("", function()
        local result =
            cmd_board.run("allow", { "cccccccc", "test-edits", "--reason", "why" }, backend)

        -- Refuse it and touch nothing
        eq(result.code, 1)
        ok(result.message:find("Only the lead sets a card's allow field.", 1, true), result.message)
        eq(#backend.calls, 0)
    end)
end)

test("a lead sets allow on a claimed card with a reason note", function()
    -- Set the field as the lead
    local backend = fake({ claimed_card() })
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "allow",
            { "cccccccc", "ci-edits", "test-edits", "--reason", "a test-only card" },
            backend
        )
        eq(result.code, nil, result.message)

        -- Write the field and then the note that names the lead and the reason
        eq(backend.calls[#backend.calls - 1], {
            "set_field",
            ID_C,
            "allow",
            { "ci-edits", "test-edits" },
            nil,
        })
        eq(backend.calls[#backend.calls], {
            "note",
            ID_C,
            "dotfiles/lead/1 sets this card's allow field to ci-edits, test-edits, "
                .. "reason: a test-only card",
            { kind = "decision" },
        })
    end)
end)

test("allow says so when the note fails and the old field cannot be put back", function()
    -- Fail the note and then the write that restores the field
    local card = claimed_card()
    card.allow = { "ci-edits" }
    local backend = fake({ card })
    function backend:note()
        return false, "Note refused."
    end
    local writes = 0
    function backend:set_field()
        writes = writes + 1
        return writes == 1, "Write refused."
    end

    -- Name both failures and keep the result out of the queue
    as_agent(LEAD, function()
        local result = cmd_board.run("allow", { "cccccccc", "none", "--reason", "spent" }, backend)
        eq(result.code, 1)
        ok(result.message:find("Note refused.", 1, true), result.message)
        ok(result.message:find("could not be put back. Write refused.", 1, true), result.message)
        eq(result.unqueued, true)
    end)
end)

test("allow clears the field again when the note fails on a card with no allow words", function()
    -- Fail the note on a card whose allow field was empty
    local card = claimed_card()
    card.allow = {}
    local backend = fake({ card })
    function backend:note()
        return false, "Board unavailable."
    end

    -- Write null back as the old field
    as_agent(LEAD, function()
        local result =
            cmd_board.run("allow", { "cccccccc", "test-edits", "--reason", "why" }, backend)
        eq(result.code, 1)
        eq(backend.calls[#backend.calls], { "set_field", ID_C, "allow", json.null, nil })
    end)
end)

test("allow refuses a non-lead before it reads the reason", function()
    -- Leave the reason out as a runner
    local backend = fake({ colored("green") })
    as_agent("dotfiles/implementer/z", function()
        local result = cmd_board.run("allow", { "cccccccc", "test-edits" }, backend)

        -- Refuse it as a non-lead, not as a usage error
        eq(result.code, 1)
        ok(result.message:find("Only the lead sets a card's allow field.", 1, true), result.message)
    end)
end)

test("allow puts the old field back when the note fails", function()
    -- Make the note fail after the field is written
    local card = claimed_card()
    card.allow = { "ci-edits" }
    local backend = fake({ card })
    function backend:note()
        return false, "Board unavailable."
    end

    -- Fail with the note's error and write the old words back
    as_agent(LEAD, function()
        local result = cmd_board.run("allow", { "cccccccc", "none", "--reason", "spent" }, backend)
        eq(result.code, 1)
        eq(result.message, "Board unavailable.")
        eq(result.unqueued, true)
        eq(backend.calls[#backend.calls - 1], { "set_field", ID_C, "allow", json.null, nil })
        eq(backend.calls[#backend.calls], { "set_field", ID_C, "allow", { "ci-edits" }, nil })
    end)
end)

test("allow without a reason is a usage error", function()
    -- Leave the reason out, then blank it, for a set and for none
    local backend = fake({ colored("green") })
    as_agent(LEAD, function()
        for _, words in ipairs({
            { "cccccccc", "test-edits" },
            { "cccccccc", "none" },
            { "cccccccc", "test-edits", "--reason", " " },
            { "cccccccc", "none", "--reason", " " },
        }) do
            local result = cmd_board.run("allow", words, backend)
            eq(result.code, 2)
            ok(result.message:find("--reason", 1, true), result.message)
        end

        -- Write nothing
        eq(#backend.calls, 0)
    end)
end)

test("lead edits a claimed card", function()
    local backend = fake({ claimed_card() })
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "1", "New", "--reason", "x" },
            backend
        )
        eq(result.code, nil)
        eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
    end)
end)

local function backend_with_released_claim(name, claimant)
    local card = colored("green")
    card.claimant = claimant
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    backend.listed = {
        { id = COMMENT_1, who = "human", body = board.claim_record(name) },
        { id = COMMENT_2, who = "human", body = "Built the change." },
    }
    return backend
end

test("a claim released with no work does not make a past claimant", function()
    local backend = backend_with_released_claim("project-run/main")
    backend.listed[2] = nil
    as_agent("project-run/main", function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "1", "New", "--reason", "x" },
            backend
        )
        eq(result.code, nil)
        eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
    end)
end)

test("a later claimant's note does not make an idle claim a past claimant", function()
    local backend = backend_with_released_claim("project-run/main")
    local other = board.claim_record("project-run/a")
    backend.listed[2] = { id = COMMENT_2, who = "human", body = other }
    backend.listed[3] = { id = COMMENT_1, who = "human", body = "Built the change." }
    as_agent("project-run/main", function()
        eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
    end)
end)

test("a name that released the card cannot reclaim the finish line", function()
    -- Release a card's claim after work was done
    local released = "project-run/a"
    local backend = backend_with_released_claim(released)

    -- Try every finish-line edit as the name that released it
    as_agent(released, function()
        local runs = {
            { "outcome", { "cccccccc", "A new outcome" } },
            { "outcome", { "cccccccc", "--rename", "1", "New", "--reason", "x" } },
            { "checks", { "cccccccc", "dev test" } },
            { "outcome", { "cccccccc", "--convert" } },
        }
        for _, run in ipairs(runs) do
            local result = cmd_board.run(run[1], run[2], backend)
            eq(result.code, 1, run[2][2])
            ok(result.message:find("was claimed by " .. released, 1, true), result.message)
        end
    end)

    -- Expect no write
    only_comment_reads(backend)
end)

test("a former lead or planner claimant may still change the finish line", function()
    for _, former in ipairs({ LEAD, PLANNER }) do
        local backend = backend_with_released_claim(former)
        as_agent(former, function()
            local renamed = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            eq(renamed.code, nil, renamed.message)
            local set = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
            eq(set.code, nil, set.message)
        end)
    end
end)

test("an --as name of a former claimant cannot reclaim the finish line", function()
    -- Release a card's claim after work was done
    local released = "project-run/a"
    local backend = backend_with_released_claim(released)

    -- Convert under the released name from another caller
    as_agent("project-run/b", function()
        local result =
            cmd_board.run("outcome", { "cccccccc", "--convert", "--as", released }, backend)
        eq(result.code, 1)
        ok(result.message:find("was claimed by " .. released, 1, true), result.message)
    end)

    -- Expect no write
    only_comment_reads(backend)
end)

test("a failed comments read refuses the reclaim check with its message", function()
    -- Give a released card a board whose comments cannot be read
    local backend = backend_with_released_claim("project-run/a")
    backend.listed_error = "comments are unavailable"

    -- Set checks and expect the refusal to carry the board's message
    as_agent("project-run/b", function()
        local result = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
        eq(result.code, 1)
        eq(result.message, "Comments are unavailable.")
    end)

    -- Expect no write
    only_comment_reads(backend)
end)

test("a failed comments read refuses a move out of Blocked with its message", function()
    -- Give a Blocked card a board whose comments cannot be read
    local card = colored("green")
    card.column = support.COLUMN_NAME.BLOCKED
    local backend = fake({ card })
    backend.listed_error = "comments are unavailable"

    -- Move it out of Blocked and expect the refusal to carry the board's message
    as_agent("project-run/b", function()
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        eq(result.code, 1)
        eq(result.message, "Comments are unavailable.")
    end)

    -- Expect no write and the card unmoved and unclaimed
    only_comment_reads(backend)
    eq(card.column, support.COLUMN_NAME.BLOCKED)
    eq(card.claimant, nil)
end)

test("a name that never claimed the card and the lead can still change it", function()
    -- Let a name that never claimed the card set checks
    local backend = backend_with_released_claim("project-run/a")
    as_agent("project-run/b", function()
        eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
    end)

    -- Let the lead name rename an outcome
    as_agent("lead", function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "1", "New", "--reason", "x" },
            backend
        )
        eq(result.code, nil)
    end)

    -- Let the lead rename an outcome on a card it had claimed
    backend = backend_with_released_claim("lead", "lead")
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "1", "New", "--reason", "x" },
            backend
        )
        eq(result.code, nil)
    end)
end)

test("review refuses the claimant for every kind and says a reviewer must record it", function()
    -- Give a green card a claimant
    local card = colored("green")
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Review it as the claimant for every kind and expect the refusal to name a reviewer
    as_agent("", function()
        for _, kind in ipairs({ "code", "style", "recheck" }) do
            local result = cmd_board.run(
                "review",
                support.with_of(kind, {
                    "cccccccc",
                    "--kind",
                    kind,
                    "--by",
                    "project-run/a",
                    "--rev",
                    "@",
                    "--verdict",
                    "clean",
                }),
                backend
            )
            eq(result.code, 1)
            ok(
                result.message:find(
                    "is claimed by project-run/a. project-run/a cannot review its own change",
                    1,
                    true
                ),
                result.message
            )
            ok(
                result.message:find(" A reviewer other than project-run/a must record it", 1, true),
                result.message
            )
        end
    end)

    -- Expect no write
    only_comment_reads(backend)
end)

local function review_by(backend, by)
    return cmd_board.run("review", {
        "cccccccc",
        "--kind",
        "code",
        "--by",
        by,
        "--rev",
        "@",
        "--verdict",
        "clean",
    }, backend)
end

test("review refuses a --by that is not the caller's name", function()
    local backend = fake({ colored("green") })
    as_agent("dotfiles/reviewer", function()
        local result = review_by(backend, "dotfiles/other")
        eq(result.code, 1)
        ok(result.message:find("cannot record a review by dotfiles/other", 1, true))
    end)
    eq(#backend.calls, 0)
end)

test("review records under the caller's own name, or any name with none set", function()
    -- Give a green card a plain backend
    local backend = fake({ colored("green") })

    -- Record a review under the caller's own name
    as_agent("dotfiles/reviewer", function()
        local result = review_by(backend, "dotfiles/reviewer")
        ok(not result.message:find("cannot record a review", 1, true), result.message)
    end)

    -- Record a review under another name when the caller sets none
    as_agent("", function()
        local result = review_by(backend, "dotfiles/other")
        ok(not result.message:find("cannot record a review", 1, true), result.message)
    end)
end)
