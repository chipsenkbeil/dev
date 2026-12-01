--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_C = board_support.ID_C
local V1 = board_support.V1
local fake = board_support.fake
local colored = board_support.colored
local outcomes = board_support.outcomes

testing.test("show lists the outcomes with their ticks, and ls adds a done column", function()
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
    testing.ok(result.output:find(block, 1, true), result.output)

    -- Add a done column to the listing
    result = cmd_board.run("ls", {}, fake({ card }))
    testing.eq(result.output, "cccccccc  Backlog  x  -  1/3  Card")

    -- Leave the column out for a card with no outcomes
    local plain = colored("green")
    plain.outcomes = {}
    testing.eq(cmd_board.run("ls", {}, fake({ plain })).output, "cccccccc  Backlog  x  -  Card")
end)

testing.test("show prints the done when block once and only when a card has outcomes", function()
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
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
    testing.eq(count(result.output, "[Dd]one when"), 1, result.output)
    testing.ok(result.output:find(ticked, 1, true), result.output)

    -- Print it once for a description that is only a checklist
    card.description = table.concat({
        "## Done when",
        "- [ ] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
    }, "\n")
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    local bare = table.concat({ "", "", "no description", "", "done when:", "" }, "\n")
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
    testing.ok(result.output:find(bare, 1, true), result.output)

    -- Leave the block out for a card with no outcomes
    card.description = checklist
    card.outcomes = {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    testing.eq(count(result.output, "done when:"), 0, result.output)
    testing.eq(count(result.output, "## Done when"), 1, result.output)
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
end)

testing.test("outcome appends, rewords, ticks and unticks by number", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Append a fourth outcome
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth works" }, backend)
    testing.eq(result.output, "outcome cccccccc 4 added")
    testing.eq(backend.calls[1], { "add_outcome", ID_C, "Fourth works", nil })

    -- Reword the second outcome with a reason
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[2], { "set_outcome", ID_C, "s2", { name = "New words" }, nil })

    -- Tick the second outcome
    result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(result.output, "outcome cccccccc 2 ticked")
    testing.eq(backend.calls[4], { "set_outcome", ID_C, "s2", { done = true }, nil })

    -- Untick the first outcome
    result = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
    testing.eq(result.output, "outcome cccccccc 1 unticked")
    testing.eq(backend.calls[5], { "set_outcome", ID_C, "s1", { done = false }, nil })
end)

testing.test("outcome rename clears its tick", function()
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
    testing.eq(result.output, "outcome cccccccc 1 reworded, tick cleared")
    testing.eq(
        backend.calls[1],
        { "set_outcome", ID_C, "s1", { name = "New words", done = false }, nil }
    )
    testing.eq(backend.calls[2], {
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
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[3], { "set_outcome", ID_C, "s2", { name = "Other words" }, nil })
end)

testing.test("outcome refuses more than one text argument", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Refuse an append of two words
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth", "works" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("run outcome once per outcome", 1, true), result.message)

    -- Refuse a rename of two words
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New", "words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("a plain move from Review to Verify is refused", function()
    -- Give a Review card an open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move and name the verifier's tick
    testing.eq(result.code, 1)
    testing.ok(result.message:find("cannot move to Verify from Review", 1, true), result.message)
    testing.ok(
        result.message:find("verifier's tick of its last open outcome", 1, true),
        result.message
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move from Review to Verify is allowed when every outcome is ticked", function()
    -- Give a Review card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 2)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Send the move
    testing.eq(result.message, nil)
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("move to Verify is refused when a card has no outcomes", function()
    -- Give a Review card no outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = {}
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move
    testing.eq(result.code, 1)
    testing.ok(result.message:find("lacks Done when outcomes", 1, true), result.message)
end)

testing.test("ticking the last open outcome moves the card to Verify", function()
    -- Give a Review card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Tick the open outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(
        result.output,
        table.concat({ "outcome cccccccc 2 ticked", "moved cccccccc to Verify" }, "\n")
    )

    -- Send the tick and then the move
    testing.eq(backend.calls[1], { "set_outcome", ID_C, "s2", { done = true }, nil })
    testing.eq(backend.calls[2], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("moving an all-ticked card to Review carries it on to Verify", function()
    -- Give an In Progress card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 2)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print both moves and send both
    testing.eq(result.message, nil)
    testing.eq(
        result.output,
        table.concat({ "moved cccccccc to Review", "moved cccccccc to Verify" }, "\n")
    )
    testing.eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.REVIEW })
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("moving a card with an open outcome to Review leaves it in Review", function()
    -- Give an In Progress card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 1)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print one move and send one
    testing.eq(result.message, nil)
    testing.eq(result.output, "moved cccccccc to Review")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("a refused carry to Verify names the move and leaves the card in Review", function()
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
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("Moved cccccccc to Review, but the move to Verify failed.", 1, true),
        result.message
    )
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("a refused move to Verify writes the missing column from its reason", function()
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
    testing.eq(
        result.message,
        "Outcome cccccccc 2 ticked, but the move to Verify failed. "
            .. "The board has no Verify column. Run `dev board init`."
    )
end)

testing.test("a tick that leaves an outcome open keeps the card in Review", function()
    -- Give a Review card two open outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Tick one of them
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(result.output, "outcome cccccccc 2 ticked")

    -- Send only the tick
    testing.eq(#backend.calls, 1)
end)

testing.test(
    "outcome refuses text that holds a flag or is only a number, and accepts a sentence",
    function()
        -- Give a card three open outcomes
        local card = colored("green")
        card.outcomes = outcomes(3)
        local backend = fake({ card })

        -- Refuse text that holds a flag
        local result = cmd_board.run("outcome", { "cccccccc", "1", "--tick" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--tick", 1, true), result.message)
        testing.eq(cmd_board.run("outcome", { "cccccccc", "2", "--untick" }, backend).code, 2)
        testing.eq(cmd_board.run("outcome", { "cccccccc", "Fix", "--convert" }, backend).code, 2)

        -- Refuse text that is only a number and name the tick flag
        result = cmd_board.run("outcome", { "cccccccc", "2" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--tick 2", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Append a sentence that mentions a flag
        result =
            cmd_board.run("outcome", { "cccccccc", "Use --tick 2 to mark an outcome." }, backend)
        testing.eq(result.output, "outcome cccccccc 4 added")
        testing.eq(
            backend.calls[1],
            { "add_outcome", ID_C, "Use --tick 2 to mark an outcome.", nil }
        )
    end
)

testing.test("the outcome hints are full sentences", function()
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })
    for _, args in ipairs({
        { "cccccccc", "1", "--tick" },
        { "cccccccc", "Fix", "--convert" },
        { "cccccccc", "2" },
    }) do
        local message = cmd_board.run("outcome", args, backend).message
        testing.ok(message:find("^%u"), message)
        testing.ok(message:find("%.$"), message)
        testing.eq(message:find(";", 1, true), nil)
    end
end)

testing.test("outcome refuses an append whose first word starts with --", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text that starts with a flag
    local result = cmd_board.run("outcome", { "cccccccc", "--as", "dotfiles/verifier/x" }, backend)

    -- Refuse it and send nothing
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome appends text that holds -- after its first word", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text with -- after its first word
    local result = cmd_board.run("outcome", { "cccccccc", "Pass -- as a word" }, backend)

    -- Keep the whole text
    testing.eq(result.output, "outcome cccccccc 4 added")
    testing.eq(backend.calls[1], { "add_outcome", ID_C, "Pass -- as a word", nil })
end)

testing.test("outcome refuses an N past the last outcome and a bad N", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse an N past the last outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "3" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("The card has 2 outcomes. There is no outcome 3.", 1, true))
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "9", "x", "--reason", "y" }, backend).code,
        1
    )

    -- Refuse an N that is not a positive whole number
    for _, word in ipairs({ "0", "-1", "x", "1.5" }) do
        testing.eq(cmd_board.run("outcome", { "cccccccc", "--tick", word }, backend).code, 2)
    end

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename without --reason is refused and changes nothing", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a rename with no reason and name the flag
    local result = cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New" }, backend)
    testing.eq(result.code, 2)
    testing.ok(
        result.message:find("The --rename flag needs --reason TEXT.", 1, true),
        result.message
    )

    -- Refuse a reason with no text and a rename with no new words
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason" }, backend).code,
        2
    )
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "--reason", "why" }, backend).code,
        2
    )

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename names --reason when its reason is not quoted", function()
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
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--reason flag each take one argument", 1, true), result.message)
    testing.ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename ends the new text at the first --reason", function()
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
    testing.eq(result.output, "outcome cccccccc 1 reworded")
    testing.eq(backend.calls[1], { "set_outcome", ID_C, "s1", { name = "New" }, nil })
    testing.ok(backend.calls[2][3]:find("Reason: use --reason flag", 1, true), backend.calls[2][3])
end)

testing.test("outcome --tick with a name writes the dev-tick record as a status note", function()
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
    testing.eq(result.code, nil)
    testing.eq(backend.calls[2], {
        "note",
        ID_C,
        "dev-tick: by=dotfiles/verifier outcome=2",
        { kind = "status" },
    })
end)

testing.test("outcome --tick says the outcome was ticked when its record fails", function()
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
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.ok(
        result.message:find("was ticked, but its tick record failed", 1, true),
        result.message
    )

    -- Fail the note with a different error and expect the same refusal
    function backend:note()
        return nil, "Pomb answered 500."
    end
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
end)

testing.test("a failed tick record prints the board message once", function()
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
    testing.eq(
        result.message,
        "Outcome "
            .. card.id:sub(1, board.MIN_PREFIX)
            .. " 2 was ticked, but its tick record failed. Board unavailable: cannot reach pomb."
    )
end)

testing.test("outcome --convert writes a dev-tick record for each outcome it ticks", function()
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
    testing.eq(result.code, nil, result.message)

    -- Collect the notes the conversion wrote and expect one tick record
    local notes = {}
    for _, call in ipairs(backend.calls) do
        if call[1] == "note" then
            notes[#notes + 1] = call[3]
        end
    end
    testing.eq(notes, { "dev-tick: by=dotfiles/verifier outcome=1" })
end)

testing.test("outcome --rename names the old text and the reason when the note fails", function()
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
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.ok(result.message:find("was renamed, but the note failed", 1, true), result.message)
    testing.ok(
        result.message:find(old, 1, true) and result.message:find("why", 1, true),
        result.message
    )

    -- Refuse a rename whose reason is blank
    result =
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason", " " }, backend)
    testing.eq(result.code, 2)
end)
