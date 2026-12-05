--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample
local planned = board_support.planned

testing.test("show and move take a board-qualified card id", function()
    -- Give the board a sibling whose card has a ticked outcome
    local backend = fake(sample())
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = true } }
    local sibling = fake(cards)
    backend.sibling = sibling

    -- Show the sibling's card by its board-qualified id
    local shown = cmd_board.run("show", { "ci:11111111-a" }, backend)
    testing.eq(shown.code, nil)
    testing.ok(shown.output:find("11111111", 1, true), shown.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })

    -- Move the sibling's card the same way
    local moved = cmd_board.run("move", { "ci:11111111-a", support.Column.DONE }, backend)
    testing.eq(moved.output, "moved 11111111 to Done")
    testing.eq(sibling.calls[#sibling.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(#backend.calls, 2)
end)

testing.test(
    "show and move refuse a board-qualified card id for a board that is not there",
    function()
        local backend = fake(sample())
        for _, subcommand in ipairs({ "show", "move" }) do
            local words = { "nope:11111111-a" }
            if subcommand == "move" then
                words[2] = support.COLUMN_NAME.BACKLOG
            end
            local result = cmd_board.run(subcommand, words, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no board named nope", 1, true), result.message)
        end
    end
)

testing.test("move to Done refuses a card with unticked outcomes and names them", function()
    -- Leave two of a card's three outcomes unticked
    local cards = sample()
    cards[1].outcomes = {
        { id = "s1", name = "A works", done = true },
        { id = "s2", name = "B works", done = false },
        { id = "s3", name = "C works", done = false },
    }
    local backend = fake(cards)

    -- Try to move it to Done
    local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)

    -- Refuse, name the unticked outcomes and write nothing
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to Done. 2 of 3 outcomes are unticked (2. B works, 3. C works). "
            .. "The reviewer ticks them with `dev board outcome CARD --tick N --as NAME`, "
            .. "or `dev board discard CARD` drops it."
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Done takes a planned card whose outcomes are all ticked", function()
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = true } }
    local backend = fake(cards)
    testing.eq(
        cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend).output,
        "moved 11111111 to Done"
    )
    testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("move refuses a card with an open blocker and names it", function()
    -- Block a card on an open card
    local backend = fake(sample())
    backend.blockers = { [ID_A] = "bbbbbbbb" }

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "11111111-a", support.Column.PROGRESS }, backend)

    -- Refuse, name the blocker and write nothing
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move refuses an unsized card into every column but Icebox", function()
    for _, column in ipairs({
        support.Column.BACKLOG,
        support.Column.READY,
        support.Column.PROGRESS,
        support.Column.REVIEW,
        support.Column.BLOCKED,
        support.Column.DONE,
    }) do
        local backend = fake(sample())
        local result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("size", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
    end
    local backend = fake(sample())
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
    testing.eq(backend.calls, { { "move", ID_C, support.COLUMN_NAME.ICEBOX } })
end)

testing.test("an unsized umbrella refusal names the size and not outcomes", function()
    -- Make an unsized epic with open children
    local card = planned()
    card.color = nil
    card.size = "unsized"
    card.epic = { done = 0, total = 2 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)

    -- Refuse for the size alone
    testing.eq(result.code, 1)
    testing.ok(result.message:find("It lacks a size.", 1, true), result.message)
    testing.ok(not result.message:find("outcomes", 1, true), result.message)

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an unsized card with no children still names size and outcomes", function()
    -- Make an unsized card with no children
    local card = planned()
    card.color = nil
    card.size = "unsized"
    local backend = fake({ card })

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)

    -- Refuse for the size and the outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("It lacks a size, Done when outcomes.", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move refuses a sized card that lacks a section or outcomes outside Icebox", function()
    for _, column in ipairs({
        support.Column.BACKLOG,
        support.Column.PROGRESS,
        support.Column.REVIEW,
        support.Column.BLOCKED,
        support.Column.DONE,
    }) do
        local card = planned()
        card.description = "loose idea"
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("## Change", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
        card = planned()
        card.description = V2
        backend = fake({ card })
        result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("Done when outcomes", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
    end
end)

testing.test("an epic moves to Done once every child is Done and its outcome is ticked", function()
    -- Make an epic whose children are all Done and whose outcome is ticked
    local card = planned()
    card.epic = { done = 3, total = 3 }
    card.outcomes = { { id = "s1", name = "a", done = true } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

testing.test("an epic with open children is refused a move into Done", function()
    -- Make an epic with open children and a WIP-limited Review column
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 1, total = 3 }
    card.outcomes = { { id = "s1", name = "a", done = true } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }
    backend.limited = { support.COLUMN_NAME.REVIEW }

    -- Refuse a move into Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Done, a done column. 2 of 3 children are open."
    )

    -- Refuse a move into the WIP-limited column
    result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Review, a WIP-limited column. "
            .. "2 of 3 children are open."
    )

    -- Send no refused move and allow a move into Backlog
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)
end)

testing.test("an epic with every child Done closes without outcomes", function()
    -- Make an epic whose children are all Done and that has no outcomes
    local card = planned()
    card.epic = { done = 3, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

testing.test("an unsized epic with no sections closes once every child is Done", function()
    -- Make an unplanned epic whose children are all Done
    local card = planned()
    card.color = nil
    card.description = "loose"
    card.epic = { done = 3, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

testing.test("an unsized epic with an open child is refused a move into Done", function()
    -- Make an unplanned epic with an open child
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.color = nil
    card.description = "loose"
    card.epic = { done = 1, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Refuse the move for the open children and send nothing
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("2 of 3 children are open", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an unsized epic with no children is refused a move into Done", function()
    -- Make an unplanned epic with no children
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.color = nil
    card.description = "loose"
    card.epic = { done = 0, total = 0 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Refuse the move for the missing size and send nothing
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("a size", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an epic with no outcomes and an open child is refused", function()
    -- Make an epic with an open child and no outcomes
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 1, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Refuse a move into Done for the open children
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("2 of 3 children are open", 1, true), result.message)

    -- Refuse it again once an outcome is ticked
    card.outcomes = { { id = "s1", name = "a", done = true } }
    result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Done, a done column. 2 of 3 children are open."
    )

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an epic with no children needs outcomes to close", function()
    -- Make an epic with no children and no outcomes
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 0, total = 0 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Refuse for the missing outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("Done when outcomes", 1, true), result.message)

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

local function four_outcomes(done)
    return {
        { id = "s1", name = "a", done = done },
        { id = "s2", name = "b", done = done },
        { id = "s3", name = "c", done = done },
        { id = "s4", name = "d", done = done },
    }
end

testing.test("an epic with every child Done and four ticked outcomes closes", function()
    -- Make an epic whose children are all Done and whose four outcomes are ticked
    local card = planned()
    card.epic = { done = 3, total = 3 }
    card.outcomes = four_outcomes(true)
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
end)

testing.test("an epic with every child Done and four unticked outcomes closes", function()
    -- Make an epic whose children are all Done and whose four outcomes are unticked
    local card = planned()
    card.epic = { done = 3, total = 3 }
    card.outcomes = four_outcomes(false)
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
end)

testing.test("an epic with four outcomes hears about the children first", function()
    -- Make an epic with open children and four ticked outcomes
    local card = planned()
    card.epic = { done = 1, total = 3 }
    card.outcomes = four_outcomes(true)
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Refuse for the children and not for the outcome count
    testing.eq(result.code, 1)
    testing.ok(result.message:find("2 of 3 children are open.", 1, true), result.message)
    testing.eq(result.message:find("1 to 3 Done when outcomes", 1, true), nil)

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("a move to Backlog with four epic outcomes still names the count", function()
    -- Make an Icebox epic with open children and four ticked outcomes
    local card = planned()
    card.column = support.COLUMN_NAME.ICEBOX
    card.epic = { done = 1, total = 3 }
    card.outcomes = four_outcomes(true)
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it to Backlog
    local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)

    -- Refuse and name the outcome count an epic needs
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("1 to 3 Done when outcomes for an epic, not 4", 1, true),
        result.message
    )
end)

testing.test("discard closes an epic whose children are open", function()
    -- Give a card children that are all open
    local backend = fake({ planned() })
    backend.kin = { children = { done = 0, total = 2 } }

    -- Discard it
    local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)

    -- Close it without reading its children
    testing.eq(result.output, "discarded cccccccc")
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "family", "discard read the children")
    end
end)

testing.test(
    "an epic with children needs no outcome to enter a working column, unlike a card without children",
    function()
        -- Make an epic with open children and no outcomes
        local card = planned()
        card.epic = { done = 0, total = 2 }
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Move it to Backlog without outcomes
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)

        -- Move it to Backlog with an unticked outcome
        card.outcomes = { { id = "s1", name = "a", done = false } }
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)

        -- Move it from Verify to Review
        card.column = support.COLUMN_NAME.VERIFY
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend).code, nil)

        -- Refuse the same move for a card without children
        backend = fake({ planned() })
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend).code, 1)
    end
)

testing.test("an unsized epic is refused and a red one is allowed", function()
    -- Make an unsized epic with open children
    local card = planned()
    card.color = nil
    card.epic = { done = 0, total = 2 }
    card.outcomes = { { id = "s1", name = "a", done = false } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Refuse a move to Backlog
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, 1)

    -- Allow it once the epic is red
    card.color = "red"
    backend = fake({ card })
    backend.kin = { children = card.epic }
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)
end)

testing.test(
    "discard refuses an unsized card or one without sections, and takes one without outcomes",
    function()
        -- Refuse an unsized card
        local card = planned()
        card.color = nil
        local backend = fake({ card })
        local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("a size", 1, true), result.message)

        -- Refuse an unsized card in Icebox
        card.column = support.COLUMN_NAME.ICEBOX
        result = cmd_board.run("discard", { "cccccccc" }, fake({ card }))
        testing.eq(result.code, 1)

        -- Refuse a sized card without sections
        card.color = "green"
        card.description = "loose"
        result = cmd_board.run("discard", { "cccccccc" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("## Change", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Take a planned card that has no outcomes
        card.description = V2
        testing.eq(cmd_board.run("discard", { "cccccccc" }, backend).output, "discarded cccccccc")
    end
)

testing.test("discard with a reason drops an unplanned Icebox card", function()
    -- Make an unplanned card in Icebox
    local card = planned()
    card.color = nil
    card.description = "loose"
    card.outcomes = {}
    card.column = support.COLUMN_NAME.ICEBOX
    local backend = fake({ card })

    -- Refuse to discard it without a reason
    testing.eq(cmd_board.run("discard", { "cccccccc" }, backend).code, 1)
    testing.eq(#backend.calls, 0)

    -- Discard it with a reason and move it to Done
    local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)
    testing.eq(result.output, "discarded cccccccc")
    testing.eq(backend.calls[#backend.calls][1], "move")
    testing.eq(backend.calls[#backend.calls][3], support.COLUMN_NAME.DONE)
end)

testing.test("move to Done refuses outcomes dev cannot read", function()
    -- Make a card whose outcomes cannot be read
    local cards = sample()
    cards[1].outcomes_unreadable = true
    local backend = fake(cards)

    -- Try to move it to Done
    local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)

    -- Refuse and write nothing
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to Done. Its outcomes cannot be read from Pomb. They cannot be checked."
    )
    testing.eq(#backend.calls, 0)
end)

local SHIPPED = "Shipped"

local function shipped_backend(card)
    local backend = fake({ card }, nil, { SHIPPED })
    backend.column_map = { done = SHIPPED }
    return backend
end

testing.test("move to Done names a renamed Done column for unreadable outcomes", function()
    -- Make a card whose outcomes cannot be read on a board that renamed Done
    local card = sample()[1]
    card.outcomes_unreadable = true
    local backend = shipped_backend(card)

    -- Try to move it to the renamed column
    local result = cmd_board.run("move", { "11111111-a", SHIPPED }, backend)

    -- Refuse, name the renamed column and write nothing
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to "
            .. SHIPPED
            .. ". Its outcomes cannot be read from Pomb. They cannot be checked."
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Done names a renamed Done column for unticked outcomes", function()
    -- Make a card with an unticked outcome on a board that renamed Done
    local card = sample()[1]
    card.outcomes = { { id = "s1", name = "A works", done = false } }
    local backend = shipped_backend(card)

    -- Try to move it to the renamed column
    local result = cmd_board.run("move", { "11111111-a", SHIPPED }, backend)

    -- Refuse, name the renamed column and write nothing
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cannot move to " .. SHIPPED .. ". 1 of 1 outcomes", 1, true),
        result.message
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Ready refuses outcomes dev cannot read", function()
    -- Make a Backlog card whose outcomes cannot be read
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes_unreadable = true

    -- Try to move it to Ready
    local result = cmd_board.run("move", { "11111111-a", support.Column.READY }, fake(cards))

    -- Refuse and name the unreadable outcomes
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to Ready. Its outcomes cannot be read from Pomb. They cannot be checked."
    )
end)
