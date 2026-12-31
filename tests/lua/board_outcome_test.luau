--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_C = board_support.ID_C
local V1 = board_support.V1
local fake = board_support.fake
local colored = board_support.colored
local outcomes = board_support.outcomes

test("show lists the outcomes with their ticks, and ls adds a done column", function()
    -- Show a card with one of three outcomes ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    local block = table.concat({
        "",
        "",
        "done when:",
        "- [x] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
        "",
        "",
    }, "\n")
    ok(result.output:find(block, 1, true), result.output)

    -- Add a done column to the listing
    result = cmd_board.run("ls", {}, fake({ card }))
    eq(result.output, "cccccccc  Backlog  x  -  1/3  Card")

    -- Leave the column out for a card with no outcomes
    local plain = colored("green")
    plain.outcomes = {}
    eq(cmd_board.run("ls", {}, fake({ plain })).output, "cccccccc  Backlog  x  -  Card")
end)

test("show prints the done when block once and only when a card has outcomes", function()
    -- Count the matches of a pattern in a text
    local function count(text, needle)
        local n = 0
        for _ in text:gmatch(needle) do
            n = n + 1
        end
        return n
    end

    -- Show a card whose description already holds a checklist
    local checklist = table.concat({
        "## Problem",
        "why",
        "",
        "## Done when",
        "- [ ] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
    }, "\n")
    local card = colored("green")
    card.description = checklist
    card.outcomes = outcomes(3, 1)
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the done when block once, ahead of the ticks
    local ticked = table.concat({ "## Problem", "why", "", "done when:", "- [x] Outcome 1" }, "\n")
    eq(count(result.output, "Outcome 1"), 1, result.output)
    eq(count(result.output, "[Dd]one when"), 1, result.output)
    ok(result.output:find(ticked, 1, true), result.output)

    -- Print it once for a description that is only a checklist
    card.description = table.concat({
        "## Done when",
        "- [ ] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
    }, "\n")
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    local bare = table.concat({ "", "", "no description", "", "done when:", "" }, "\n")
    eq(count(result.output, "Outcome 1"), 1, result.output)
    ok(result.output:find(bare, 1, true), result.output)

    -- Leave the block out for a card with no outcomes
    card.description = checklist
    card.outcomes = {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    eq(count(result.output, "done when:"), 0, result.output)
    eq(count(result.output, "## Done when"), 1, result.output)
    eq(count(result.output, "Outcome 1"), 1, result.output)
end)

test("outcome appends, rewords, ticks and unticks by number", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Append a fourth outcome
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth works" }, backend)
    eq(result.output, "outcome cccccccc 4 added")
    eq(backend.calls[1], { "add_outcome", ID_C, "Fourth works", nil })

    -- Reword the second outcome with a reason
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New words", "--reason", "it was vague" },
        backend
    )
    eq(result.output, "outcome cccccccc 2 reworded")
    eq(backend.calls[2], { "set_outcome", ID_C, "s2", { name = "New words" }, nil })

    -- Tick the second outcome
    result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    eq(result.output, "outcome cccccccc 2 ticked")
    eq(backend.calls[4], { "set_outcome", ID_C, "s2", { done = true }, nil })

    -- Untick the first outcome
    result = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
    eq(result.output, "outcome cccccccc 1 unticked")
    eq(backend.calls[5], { "set_outcome", ID_C, "s1", { done = false }, nil })
end)

test("outcome rename clears its tick", function()
    -- Give a card three outcomes with the first ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Reword the ticked outcome
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New words", "--reason", "it was vague" },
        backend
    )
    eq(result.output, "outcome cccccccc 1 reworded, tick cleared")
    eq(backend.calls[1], { "set_outcome", ID_C, "s1", { name = "New words", done = false }, nil })
    eq(backend.calls[2], {
        "note",
        ID_C,
        "Renamed outcome 1 from: "
            .. outcomes(3, 1)[1].name
            .. " to: New words"
            .. " Reason: it was vague The tick was cleared.",
        { kind = "decision" },
    })

    -- Reword an unticked outcome and leave its tick alone
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "Other words", "--reason", "it was vague" },
        backend
    )
    eq(result.output, "outcome cccccccc 2 reworded")
    eq(backend.calls[3], { "set_outcome", ID_C, "s2", { name = "Other words" }, nil })
end)

test("outcome refuses more than one text argument", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Refuse an append of two words
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth", "works" }, backend)
    eq(result.code, 2)
    ok(result.message:find("run outcome once per outcome", 1, true), result.message)

    -- Refuse a rename of two words
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New", "words", "--reason", "it was vague" },
        backend
    )
    eq(result.code, 2)
    ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)

    -- Send nothing
    eq(#backend.calls, 0)
end)

test("a plain move from Review to Verify is refused", function()
    -- Give a Review card an open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move and name the verifier's tick
    eq(result.code, 1)
    ok(result.message:find("cannot move to Verify from Review", 1, true), result.message)
    ok(result.message:find("verifier's tick of its last open outcome", 1, true), result.message)
    eq(#backend.calls, 0)
end)

test("move from Review to Verify is allowed when every outcome is ticked", function()
    -- Give a Review card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 2)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Send the move
    eq(result.message, nil)
    eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

test("move to Verify is refused when a card has no outcomes", function()
    -- Give a Review card no outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = {}
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move
    eq(result.code, 1)
    ok(result.message:find("lacks Done when outcomes", 1, true), result.message)
end)

test("ticking the last open outcome moves the card to Verify", function()
    -- Give a Review card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Tick the open outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    eq(
        result.output,
        table.concat({ "outcome cccccccc 2 ticked", "moved cccccccc to Verify" }, "\n")
    )

    -- Send the tick and then the move
    eq(backend.calls[1], { "set_outcome", ID_C, "s2", { done = true }, nil })
    eq(backend.calls[2], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

test("moving an all-ticked card to Review carries it on to Verify", function()
    -- Give an In Progress card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 2)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print both moves and send both
    eq(result.message, nil)
    eq(
        result.output,
        table.concat({ "moved cccccccc to Review", "moved cccccccc to Verify" }, "\n")
    )
    eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.REVIEW })
    eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

test("moving a card with an open outcome to Review leaves it in Review", function()
    -- Give an In Progress card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 1)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print one move and send one
    eq(result.message, nil)
    eq(result.output, "moved cccccccc to Review")
    eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

test("a refused carry to Verify names the move and leaves the card in Review", function()
    -- Give an In Progress card every outcome ticked and a backend that refuses Verify
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 2)
    card.claimant = "project-run/a"
    local backend = fake({ card })
    local move = backend.move
    function backend:move(id, column, opts)
        if column == support.COLUMN_NAME.VERIFY then
            return false, "The board has no Verify column."
        end
        return move(self, id, column, opts)
    end

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Refuse with the second move named
    eq(result.code, 1)
    ok(
        result.message:find("Moved cccccccc to Review, but the move to Verify failed.", 1, true),
        result.message
    )
    eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

test("a refused move to Verify writes the missing column from its reason", function()
    -- Give a Review card one open outcome and a board with no Verify column
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })
    function backend:move()
        return nil, nil, board.MoveReason.NO_COLUMN
    end

    -- Tick the open outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)

    -- Name the missing column in the message
    eq(
        result.message,
        "Outcome cccccccc 2 ticked, but the move to Verify failed. "
            .. "The board has no Verify column. Run `dev board init`."
    )
end)

test("a tick that leaves an outcome open keeps the card in Review", function()
    -- Give a Review card two open outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Tick one of them
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    eq(result.output, "outcome cccccccc 2 ticked")

    -- Send only the tick
    eq(#backend.calls, 1)
end)

test(
    "outcome refuses text that holds a flag or is only a number, and accepts a sentence",
    function()
        -- Give a card three open outcomes
        local card = colored("green")
        card.outcomes = outcomes(3)
        local backend = fake({ card })

        -- Refuse text that holds a flag
        local result = cmd_board.run("outcome", { "cccccccc", "1", "--tick" }, backend)
        eq(result.code, 2)
        ok(result.message:find("--tick", 1, true), result.message)
        eq(cmd_board.run("outcome", { "cccccccc", "2", "--untick" }, backend).code, 2)
        eq(cmd_board.run("outcome", { "cccccccc", "Fix", "--convert" }, backend).code, 2)

        -- Refuse text that is only a number and name the tick flag
        result = cmd_board.run("outcome", { "cccccccc", "2" }, backend)
        eq(result.code, 2)
        ok(result.message:find("--tick 2", 1, true), result.message)
        eq(#backend.calls, 0)

        -- Append a sentence that mentions a flag
        result =
            cmd_board.run("outcome", { "cccccccc", "Use --tick 2 to mark an outcome." }, backend)
        eq(result.output, "outcome cccccccc 4 added")
        eq(backend.calls[1], { "add_outcome", ID_C, "Use --tick 2 to mark an outcome.", nil })
    end
)

test("the outcome hints are full sentences", function()
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })
    for _, args in ipairs({
        { "cccccccc", "1", "--tick" },
        { "cccccccc", "Fix", "--convert" },
        { "cccccccc", "2" },
    }) do
        local message = cmd_board.run("outcome", args, backend).message
        ok(message:find("^%u"), message)
        ok(message:find("%.$"), message)
        eq(message:find(";", 1, true), nil)
    end
end)

test("outcome refuses an append whose first word starts with --", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text that starts with a flag
    local result = cmd_board.run("outcome", { "cccccccc", "--as", "dotfiles/verifier/x" }, backend)

    -- Refuse it and send nothing
    eq(result.code, 2)
    eq(#backend.calls, 0)
end)

test("outcome appends text that holds -- after its first word", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text with -- after its first word
    local result = cmd_board.run("outcome", { "cccccccc", "Pass -- as a word" }, backend)

    -- Keep the whole text
    eq(result.output, "outcome cccccccc 4 added")
    eq(backend.calls[1], { "add_outcome", ID_C, "Pass -- as a word", nil })
end)

test("outcome refuses an N past the last outcome and a bad N", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse an N past the last outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "3" }, backend)
    eq(result.code, 1)
    ok(result.message:find("The card has 2 outcomes. There is no outcome 3.", 1, true))
    eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "9", "x", "--reason", "y" }, backend).code,
        1
    )

    -- Refuse an N that is not a positive whole number
    for _, word in ipairs({ "0", "-1", "x", "1.5" }) do
        eq(cmd_board.run("outcome", { "cccccccc", "--tick", word }, backend).code, 2)
    end

    -- Send nothing
    eq(#backend.calls, 0)
end)

test("outcome --rename without --reason is refused and changes nothing", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a rename with no reason and name the flag
    local result = cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New" }, backend)
    eq(result.code, 2)
    ok(result.message:find("The --rename flag needs --reason TEXT.", 1, true), result.message)

    -- Refuse a reason with no text and a rename with no new words
    eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason" }, backend).code,
        2
    )
    eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "--reason", "why" }, backend).code,
        2
    )

    -- Send nothing
    eq(#backend.calls, 0)
end)

test("outcome --rename names --reason when its reason is not quoted", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Rename one with a reason of two unquoted words
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New", "--reason", "too", "vague" },
        backend
    )

    -- Refuse it, name the flag and send nothing
    eq(result.code, 2)
    ok(result.message:find("--reason flag each take one argument", 1, true), result.message)
    ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)
    eq(#backend.calls, 0)
end)

test("outcome --rename ends the new text at the first --reason", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Rename one with a reason that quotes the flag
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New", "--reason", "use --reason flag" },
        backend
    )

    -- Expect the new text to stop at the flag and the reason to keep it
    eq(result.output, "outcome cccccccc 1 reworded")
    eq(backend.calls[1], { "set_outcome", ID_C, "s1", { name = "New" }, nil })
    ok(backend.calls[2][3]:find("Reason: use --reason flag", 1, true), backend.calls[2][3])
end)

test("outcome --tick with a name writes the dev-tick record as a status note", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Tick the second outcome as a named verifier
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )

    -- Expect a status note that names the verifier and the outcome
    eq(result.code, nil)
    eq(backend.calls[2], {
        "note",
        ID_C,
        "dev-tick: by=dotfiles/verifier outcome=2",
        { kind = "status" },
    })
end)

test("outcome --tick says the outcome was ticked when its record fails", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Tick an outcome and expect the failure to say it was ticked
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    eq(result.code, 1)
    eq(result.unqueued, true)
    ok(result.message:find("was ticked, but its tick record failed", 1, true), result.message)

    -- Fail the note with a different error and expect the same refusal
    function backend:note()
        return nil, "Pomb answered 500."
    end
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    eq(result.code, 1)
    eq(result.unqueued, true)
end)

test("a failed tick record prints the board message once", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Tick an outcome so its record fails
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )

    -- Expect the board message to appear once in the refusal
    eq(
        result.message,
        "Outcome "
            .. card.id:sub(1, board.MIN_PREFIX)
            .. " 2 was ticked, but its tick record failed. Board unavailable: cannot reach pomb."
    )
end)

test("outcome --tick by an agent on a needs:human card exits 1 and ticks nothing", function()
    -- Give a green card two outcomes and the needs:human label
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.labels = { board.NEEDS_HUMAN }
    local backend = fake({ card })

    -- Tick as an agent, with a reason that does not help
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier", "--reason", "looked fine" },
        backend
    )

    -- Expect a refusal that names the card and the label, and no write
    eq(result.code, 1)
    ok(result.message:find("Card cccccccc", 1, true), result.message)
    ok(result.message:find(board.NEEDS_HUMAN, 1, true), result.message)
    eq(#backend.calls, 0)

    -- Refuse the same tick when the agent is named by DEV_AGENT
    board_support.as_agent("dotfiles/verifier", function()
        result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    end)
    eq(result.code, 1)
    eq(#backend.calls, 0)

    -- Let a tick with no agent name through, as the owner at a terminal
    result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    eq(result.code, nil)
    eq(backend.calls[1][1], "set_outcome")
end)

test("outcome --tick by an agent on a local-action card exits 1 without a quote", function()
    -- Give a green card two outcomes and the local-action value
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.action = board.HUMAN_ACTIONS[2]
    local backend = fake({ card })

    -- Tick as an agent with a reason only, with no quote, and with a blank quote
    local forms = {
        { "--reason", "checked it" },
        {},
        { "--quote", "  " },
        { "--reason", "checked it", "--quote", "" },
    }
    for _, extra in ipairs(forms) do
        local args = { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" }
        table.move(extra, 1, #extra, #args + 1, args)
        local result = cmd_board.run("outcome", args, backend)

        -- Expect a refusal that names the value and --quote, and no write
        eq(result.code, 1, table.concat(extra, " "))
        ok(result.message:find(card.action, 1, true), result.message)
        ok(result.message:find("--quote", 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("outcome --tick by an agent on a local-action card with a quote ticks and notes it", function()
    -- Give a green card two outcomes and the local-action value
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.action = board.HUMAN_ACTIONS[2]
    local backend = fake({ card })

    -- Tick with the owner's quote and expect the tick, its record and the decision note
    local result = cmd_board.run("outcome", {
        "cccccccc",
        "--tick",
        "2",
        "--as",
        "dotfiles/verifier",
        "--quote",
        "close it, Chip",
    }, backend)
    eq(result.code, nil)
    eq(backend.calls[1][1], "set_outcome")
    eq(backend.calls[2][3], "dev-tick: by=dotfiles/verifier outcome=2")
    eq(backend.calls[3], {
        "note",
        ID_C,
        "dotfiles/verifier ticked outcome 2. Owner's instruction: close it, Chip",
        { kind = board.NoteKind.DECISION },
    })

    -- Take the quote when DEV_AGENT names the agent
    backend = fake({ card })
    board_support.as_agent("dotfiles/verifier", function()
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--quote", "close it, Chip" },
            backend
        )
    end)
    eq(result.code, nil)
    eq(
        backend.calls[#backend.calls][3],
        "dotfiles/verifier ticked outcome 1. Owner's instruction: close it, Chip"
    )

    -- Put the quote and not the reason in the note when both are given
    backend = fake({ card })
    result = cmd_board.run("outcome", {
        "cccccccc",
        "--tick",
        "2",
        "--as",
        "dotfiles/verifier",
        "--reason",
        "looked fine",
        "--quote",
        "close it, Chip",
    }, backend)
    eq(result.code, nil)
    eq(
        backend.calls[3][3],
        "dotfiles/verifier ticked outcome 2. Owner's instruction: close it, Chip"
    )

    -- Let the owner tick at a terminal with a quote and write no note
    backend = fake({ card })
    result = cmd_board.run("outcome", { "cccccccc", "--tick", "2", "--quote", "close it" }, backend)
    eq(result.code, nil)
    eq(#backend.calls, 1)
    eq(backend.calls[1][1], "set_outcome")

    -- Say the tick went through when the decision note fails
    backend = fake({ card })
    function backend:note(_id, text)
        if text:find("Owner's instruction", 1, true) then
            return nil, "Pomb answered 500."
        end
        return true
    end
    result = cmd_board.run("outcome", {
        "cccccccc",
        "--tick",
        "2",
        "--as",
        "dotfiles/verifier",
        "--quote",
        "close it, Chip",
    }, backend)
    eq(result.code, 1)
    ok(result.message:find("was ticked, but its note failed", 1, true), result.message)
    ok(result.message:find("Owner's instruction: close it, Chip", 1, true), result.message)

    -- Keep refusing a needs:human card even with a quote
    card.labels = { board.NEEDS_HUMAN }
    backend = fake({ card })
    result = cmd_board.run("outcome", {
        "cccccccc",
        "--tick",
        "2",
        "--as",
        "dotfiles/verifier",
        "--quote",
        "close it, Chip",
    }, backend)
    eq(result.code, 1)
    eq(#backend.calls, 0)
end)

test("outcome --tick on a decision or verification card needs a reason from an agent", function()
    for _, action in ipairs({ board.HUMAN_ACTIONS[1], board.HUMAN_ACTIONS[3] }) do
        -- Give a green card two outcomes and the action
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.action = action
        local backend = fake({ card })

        -- Refuse an agent's tick with no reason, and a blank one
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
            backend
        )
        eq(result.code, 2, action)
        ok(result.message:find("--reason", 1, true), result.message)
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier", "--reason", "  " },
            backend
        )
        eq(result.code, 2, action)
        eq(#backend.calls, 0)

        -- Refuse a quote that stands in for the reason
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier", "--quote", "Chip agreed" },
            backend
        )
        eq(result.code, 2, action)
        eq(#backend.calls, 0)

        -- Tick with a reason and expect the tick, its record and the decision note
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier", "--reason", "Chip agreed" },
            backend
        )
        eq(result.code, nil, action)
        eq(backend.calls[1][1], "set_outcome")
        eq(backend.calls[2][3], "dev-tick: by=dotfiles/verifier outcome=2")
        eq(backend.calls[3], {
            "note",
            ID_C,
            "dotfiles/verifier ticked outcome 2. Reason: Chip agreed",
            { kind = board.NoteKind.DECISION },
        })

        -- Demand the reason when DEV_AGENT names the agent, and take it when given
        backend = fake({ card })
        board_support.as_agent("dotfiles/verifier", function()
            result = cmd_board.run("outcome", { "cccccccc", "--tick", "1" }, backend)
            eq(result.code, 2, action)
            eq(#backend.calls, 0)
            result = cmd_board.run(
                "outcome",
                { "cccccccc", "--tick", "1", "--reason", "Chip agreed" },
                backend
            )
        end)
        eq(result.code, nil, action)
        eq(
            backend.calls[#backend.calls][3],
            "dotfiles/verifier ticked outcome 1. Reason: Chip agreed"
        )

        -- Let a tick with no agent name through with no reason and no decision note
        backend = fake({ card })
        result = cmd_board.run("outcome", { "cccccccc", "--tick", "1" }, backend)
        eq(result.code, nil, action)
        eq(#backend.calls, 1)
        eq(backend.calls[1][1], "set_outcome")
    end
end)

test("outcome --tick by an agent on a card with no human action records a given reason", function()
    -- Give a green card two outcomes, with no action and with another action value
    for _, action in ipairs({ false, "build" }) do
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.action = action or nil
        local backend = fake({ card })

        -- Tick with a reason and expect the tick, its record and the decision note
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/lead", "--reason", "tests green" },
            backend
        )
        eq(result.code, nil, tostring(action))
        eq(backend.calls[1][1], "set_outcome")
        eq(backend.calls[2][3], "dev-tick: by=dotfiles/lead outcome=2")
        eq(backend.calls[3], {
            "note",
            ID_C,
            "dotfiles/lead ticked outcome 2. Reason: tests green",
            { kind = board.NoteKind.DECISION },
        })

        -- Write no decision note when the tick has no reason or a blank one
        for _, extra in ipairs({ {}, { "--reason", "  " } }) do
            backend = fake({ card })
            local args = { "cccccccc", "--tick", "1", "--as", "dotfiles/lead" }
            table.move(extra, 1, #extra, #args + 1, args)
            result = cmd_board.run("outcome", args, backend)
            eq(result.code, nil, tostring(action))
            eq(#backend.calls, 2)
            eq(backend.calls[2][3], "dev-tick: by=dotfiles/lead outcome=1")
        end

        -- Write no note for the owner at a terminal, even with a reason
        backend = fake({ card })
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--reason", "tests green" },
            backend
        )
        eq(result.code, nil, tostring(action))
        eq(#backend.calls, 1)
    end
end)

test("outcome --tick by DEV_AGENT alone on an unclaimed card writes its dev-tick record", function()
    -- Give an unclaimed green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Tick with a reason, naming the agent by DEV_AGENT and no --as
    local result
    board_support.as_agent("dotfiles/lead", function()
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--reason", "tests green" },
            backend
        )
    end)

    -- Expect the tick, the record naming the agent and then the reason note
    eq(result.code, nil)
    eq(backend.calls[1][1], "set_outcome")
    eq(backend.calls[2][3], "dev-tick: by=dotfiles/lead outcome=2")
    eq(backend.calls[3][3], "dotfiles/lead ticked outcome 2. Reason: tests green")
    eq(result.output, "outcome cccccccc 2 ticked by dotfiles/lead")
end)

---The backend calls that write an outcome, its note or its description
local WRITES = { add_outcome = true, set_outcome = true, note = true, set_description = true }

test("outcome --convert by an agent on a card only a human can act on is refused", function()
    -- Give a green card a ticked checklist and no outcomes yet, for each gate
    local gates = {
        { labels = { board.NEEDS_HUMAN }, action = nil, code = 1 },
        { labels = {}, action = board.HUMAN_ACTIONS[2], code = 1 },
        { labels = {}, action = board.HUMAN_ACTIONS[1], code = 2 },
        { labels = {}, action = board.HUMAN_ACTIONS[3], code = 2 },
    }
    for _, gate in ipairs(gates) do
        local card = colored("green")
        card.description = V1:gsub("%[ %]", "[x]")
        card.outcomes = {}
        card.labels = gate.labels
        card.action = gate.action
        local backend = fake({ card })

        -- Convert as a named agent and expect the refusal with nothing written
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--convert", "--as", "dotfiles/verifier" },
            backend
        )
        eq(result.code, gate.code, tostring(gate.action))
        for _, call in ipairs(backend.calls) do
            ok(not WRITES[call[1]], call[1])
        end
    end
end)

test("outcome --tick on a card with no action writes a decision note only with a reason", function()
    -- Give a green card two outcomes and no action
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Tick as an agent without a reason and expect only the tick and its record
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    eq(result.code, nil)
    eq(#backend.calls, 2)

    -- Tick with a reason and expect a third write, the decision note
    backend = fake({ card })
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "1", "--as", "dotfiles/verifier", "--reason", "fine" },
        backend
    )
    eq(result.code, nil)
    eq(#backend.calls, 3)
    eq(backend.calls[2][4], { kind = board.NoteKind.STATUS })
    eq(backend.calls[3][3], "dotfiles/verifier ticked outcome 1. Reason: fine")

    -- Tick with an action value no human gate knows and expect the same
    card.action = "other"
    backend = fake({ card })
    eq(
        cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
            backend
        ).code,
        nil
    )
    eq(#backend.calls, 2)
end)

test("outcome --convert writes a dev-tick record for each outcome it ticks", function()
    -- Give a green card a ticked description and a backend that records added outcomes
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    local backend = fake({ card })
    local add = backend.add_outcome
    function backend:add_outcome(id, text, fence)
        card.outcomes[#card.outcomes + 1] = { id = "s" .. (#card.outcomes + 1), name = text }
        return add(self, id, text, fence)
    end

    -- Convert the description into outcomes as a named verifier
    local result =
        cmd_board.run("outcome", { "cccccccc", "--convert", "--as", "dotfiles/verifier" }, backend)
    eq(result.code, nil, result.message)

    -- Collect the notes the conversion wrote and expect one tick record
    local notes = {}
    for _, call in ipairs(backend.calls) do
        if call[1] == "note" then
            notes[#notes + 1] = call[3]
        end
    end
    eq(notes, { "dev-tick: by=dotfiles/verifier outcome=1" })
end)

test("outcome --convert by DEV_AGENT alone on an unclaimed card writes its tick records", function()
    -- Give an unclaimed green card a ticked description and a backend that records outcomes
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    local backend = fake({ card })
    local add = backend.add_outcome
    function backend:add_outcome(id, text, fence)
        card.outcomes[#card.outcomes + 1] = { id = "s" .. (#card.outcomes + 1), name = text }
        return add(self, id, text, fence)
    end

    -- Convert as the agent named by DEV_AGENT, with no --as
    local result
    board_support.as_agent("dotfiles/verifier", function()
        result = cmd_board.run("outcome", { "cccccccc", "--convert" }, backend)
    end)
    eq(result.code, nil, result.message)

    -- Expect one tick record naming the agent
    local notes = {}
    for _, call in ipairs(backend.calls) do
        if call[1] == "note" then
            notes[#notes + 1] = call[3]
        end
    end
    eq(notes, { "dev-tick: by=dotfiles/verifier outcome=1" })
end)

test("outcome --tick ignores a DEV_AGENT that is not one word on an unclaimed card", function()
    -- Give an unclaimed green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Tick under a name with a space
    local result
    board_support.as_agent("two words", function()
        result = cmd_board.run("outcome", { "cccccccc", "--tick", "1" }, backend)
    end)

    -- Expect the tick to go through with no record and no note
    eq(result.code, nil, result.message)
    eq(#backend.calls, 1)
    eq(backend.calls[1][1], "set_outcome")
end)

test("outcome --rename names the old text and the reason when the note fails", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local old = card.outcomes[2].name
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Rename an outcome and expect the failure to name the old text and the reason
    local result =
        cmd_board.run("outcome", { "cccccccc", "--rename", "2", "New", "--reason", "why" }, backend)
    eq(result.code, 1)
    eq(result.unqueued, true)
    ok(result.message:find("was renamed, but the note failed", 1, true), result.message)
    ok(result.message:find(old, 1, true) and result.message:find("why", 1, true), result.message)

    -- Refuse a rename whose reason is blank
    result =
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason", " " }, backend)
    eq(result.code, 2)
end)

local function claimed_card(listed, name)
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 0)
    card.claimant = "dotfiles/implementer/c1"
    local backend = fake({ card })
    backend.listed = listed
    if name then
        function backend:whoami()
            return { name = name }
        end
    end
    return backend
end

local function tick_as_verifier(backend)
    return cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "1", "--as", "dotfiles/verifier/c1" },
        backend
    )
end

local function sets_outcome(backend)
    for _, call in ipairs(backend.calls) do
        if call[1] == "set_outcome" then
            return true
        end
    end
    return false
end

local RUNNER_CLAIM = { who = "runner-token", body = "dev-claim: by=dotfiles/implementer/c1" }

test("a tick on the claimant token is refused at tick time with land's message", function()
    board_support.with_standing_token("verifier_token", true, function()
        -- Tick from the token that wrote the claim comment
        local backend = claimed_card({ RUNNER_CLAIM }, "runner-token")
        local result = tick_as_verifier(backend)

        -- Refuse it with the text land prints, naming the verifier agent form, and write nothing
        eq(result.code, 1)
        ok(
            result.message:find("The tick of outcome 1 by dotfiles/verifier/c1", 1, true),
            result.message
        )
        ok(result.message:find("credential of dotfiles/implementer/c1", 1, true), result.message)
        ok(result.message:find("PROJECT/verifier/CARD", 1, true), result.message)
        eq(sets_outcome(backend), false)
    end)

    -- Refuse the same tick with only a reviewer token set
    board_support.with_standing_token("reviewer_token", true, function()
        eq(tick_as_verifier(claimed_card({ RUNNER_CLAIM }, "runner-token")).code, 1)
    end)
end)

test("a tick on another token or a local board is not refused", function()
    -- Build each backend that holds no shared credential, or none that can be read
    local function failing_whoami()
        local backend = claimed_card({ RUNNER_CLAIM }, "runner-token")
        function backend:whoami()
            return nil, "Board unavailable."
        end
        return backend
    end
    local function failing_comments()
        local backend = claimed_card({ RUNNER_CLAIM }, "runner-token")
        backend.listed_error = "Board unavailable."
        return backend
    end
    local cases = {
        { name = "another token", backend = claimed_card({ RUNNER_CLAIM }, "verifier-token") },
        { name = "no claim comment", backend = claimed_card({}, "runner-token") },
        { name = "a local board", backend = claimed_card({ RUNNER_CLAIM }, nil) },
        { name = "a nameless credential", backend = claimed_card({ RUNNER_CLAIM }, "?") },
        { name = "a failed whoami read", backend = failing_whoami() },
        { name = "a failed comment read", backend = failing_comments() },
    }

    -- Tick on each backend with a standing token set and expect the tick to go through
    board_support.with_standing_token("verifier_token", true, function()
        for _, case in ipairs(cases) do
            eq(tick_as_verifier(case.backend).code, nil, case.name)
            eq(sets_outcome(case.backend), true, case.name)
        end
    end)

    -- Tick on the claimant token when neither standing token is set
    board_support.with_standing_token("verifier_token", false, function()
        local backend = claimed_card({ RUNNER_CLAIM }, "runner-token")
        eq(tick_as_verifier(backend).code, nil)
        eq(sets_outcome(backend), true)
    end)
end)

test("outcome --convert refuses a ticked item on the claimant token and writes nothing", function()
    -- Give a card a ticked description and the claimant's token as the caller
    local function ticked_card(name)
        local card = colored("green")
        card.description = V1:gsub("%[ %]", "[x]")
        card.outcomes = {}
        local backend = fake({ card })
        backend.listed = { RUNNER_CLAIM }
        local add = backend.add_outcome
        function backend:add_outcome(id, text, fence)
            card.outcomes[#card.outcomes + 1] = { id = "s" .. (#card.outcomes + 1), name = text }
            return add(self, id, text, fence)
        end
        function backend:whoami()
            return { name = name }
        end
        return backend
    end
    local function convert(backend)
        return cmd_board.run(
            "outcome",
            { "cccccccc", "--convert", "--as", "dotfiles/verifier/c1" },
            backend
        )
    end

    -- Refuse the conversion on the claimant token and expect no outcome added
    board_support.with_standing_token("verifier_token", true, function()
        local backend = ticked_card("runner-token")
        local result = convert(backend)
        eq(result.code, 1)
        ok(
            result.message:find("The tick of outcome 1 by dotfiles/verifier/c1", 1, true),
            result.message
        )
        for _, call in ipairs(backend.calls) do
            ok(call[1] ~= "add_outcome" and call[1] ~= "note", call[1])
        end

        -- Convert on another token
        eq(convert(ticked_card("verifier-token")).code, nil)
    end)
end)
