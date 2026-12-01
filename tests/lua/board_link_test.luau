--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local cmd_board = require("@dev/cmd/board")
local json = require("@dev/json")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample

testing.test("move to Ready with unreadable outcomes sends no move", function()
    -- Make a Backlog card whose outcomes cannot be read
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes_unreadable = true
    local backend = fake(cards)

    -- Try to move it to Ready
    cmd_board.run("move", { "11111111-a", support.Column.READY }, backend)

    -- Send no move
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Ready still counts outcomes dev can read", function()
    -- Make a Backlog card with one readable outcome
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes = { { id = "s1", name = "a", done = false } }

    -- Try to move it to Ready
    local result = cmd_board.run("move", { "11111111-a", support.Column.READY }, fake(cards))

    -- Refuse and count the outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("3 to 7 Done when outcomes, not 1", 1, true), result.message)
end)

testing.test("move to a working column does not demand outcomes dev cannot read", function()
    -- Make a Verify card whose outcomes cannot be read
    local cards = sample()
    cards[1].outcomes_unreadable = true
    cards[1].column = support.COLUMN_NAME.VERIFY
    local backend = fake(cards)

    -- Move it to Review
    local result = cmd_board.run("move", { "11111111-a", support.Column.REVIEW }, backend)

    -- Allow the move
    testing.eq(result.code, nil)
end)

testing.test("move to Done is never queued when the card cannot be read", function()
    -- Make the board unreachable
    local backend = fake(sample())
    local message = "Board unavailable: cannot reach pomb.example (curl exit 7)"
    backend.cards = function()
        return nil, message
    end

    -- Report the failure of a move to Done and keep it out of the queue
    local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)
    testing.eq(result.message, "Board unavailable: cannot reach pomb.example (curl exit 7).")
    testing.eq(result.unqueued, true)

    -- Report the failure of a move to Review and let it queue
    result = cmd_board.run("move", { "11111111-a", support.Column.REVIEW }, backend)
    testing.eq(result.message, "Board unavailable: cannot reach pomb.example (curl exit 7).")
    testing.eq(result.unqueued, nil)
end)

testing.test("discard closes a card with unticked outcomes", function()
    -- Leave a card's only outcome unticked
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = false } }
    local backend = fake(cards)

    -- Discard it
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Dropped" }, backend)

    -- Close it into Done
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("checks replaces the rows with one row per command", function()
    local backend = fake(sample())
    local result = cmd_board.run("checks", { "11111111-a", "dev lint", "dev test" }, backend)
    testing.eq(result.output, "set checks 11111111, 2 rows")
    testing.eq(backend.calls[1], { "set_checks", ID_A, { "dev lint", "dev test" }, nil })
    result = cmd_board.run("checks", { "11111111-a", "dev lint" }, fake(sample()))
    testing.eq(result.output, "set checks 11111111, 1 row")
end)

testing.test("checks refuses the rows add --checks refuses and writes nothing", function()
    for _, row in ipairs({ "rg 'a' f", "rg a.*b f", "dev.--remote.lint", "rg a|b" }) do
        local backend = fake(sample())
        local result = cmd_board.run("checks", { "11111111-a", "dev lint", row }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
    local backend = fake(sample())
    testing.eq(
        cmd_board.run("checks", { "11111111-a", "! rg -q a f" }, backend).output,
        "set checks 11111111, 1 row"
    )
end)

testing.test(
    "checks refuses no command, a blank command, an unknown card and a board without the field",
    function()
        -- Refuse no command, a blank command and an unknown card
        local backend = fake(sample())
        testing.eq(cmd_board.run("checks", { "11111111-a" }, backend).code, 2)
        testing.eq(cmd_board.run("checks", {}, backend).code, 2)
        testing.eq(cmd_board.run("checks", { "11111111-a", "dev lint", " " }, backend).code, 2)
        testing.eq(cmd_board.run("checks", { "deadbeef", "dev lint" }, backend).code, 1)

        -- Refuse a board without the checks field and point at the init
        backend.nofield = true
        local result = cmd_board.run("checks", { "11111111-a", "dev lint" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("no checks field", 1, true), result.message)
        testing.ok(result.message:find("dev board init", 1, true), result.message)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("allow replaces the field with the words once each, and none sends null", function()
    local backend = fake(sample())
    local result =
        cmd_board.run("allow", { "11111111-a", "ci-edits", "test-edits", "ci-edits" }, backend)
    testing.eq(result.output, "set allow 11111111, ci-edits test-edits")
    testing.eq(backend.calls[1], { "set_field", ID_A, "allow", { "ci-edits", "test-edits" }, nil })
    result = cmd_board.run("allow", { "11111111-a", "none" }, backend)
    testing.eq(result.output, "cleared allow 11111111")
    testing.eq(backend.calls[2], { "set_field", ID_A, "allow", json.null, nil })
end)

testing.test(
    "allow refuses no word, another word, none beside a word, an unknown card and a board without the field",
    function()
        -- Refuse no word, another word, none beside a word and an unknown card
        local backend = fake(sample())
        testing.eq(cmd_board.run("allow", { "11111111-a" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", {}, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "11111111-a", "everything" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "11111111-a", "test-edits", "none" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "deadbeef", "none" }, backend).code, 1)

        -- Name the prefixed field on a board without it
        backend.nofield = true
        local prefixed = table.concat({
            "[board.pomb]",
            'field_prefix = "runner"',
            "",
        }, "\n")
        support.with_user_config(prefixed, function()
            local result = cmd_board.run("allow", { "11111111-a", "test-edits" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no runner.allow field", 1, true), result.message)
        end)

        -- Name the default field when no prefix is configured
        support.with_user_config("", function()
            local result = cmd_board.run("allow", { "11111111-a", "test-edits" }, backend)
            testing.ok(result.message:find("no dev.allow field", 1, true), result.message)
        end)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("tests and files replace the field with one name per line", function()
    local backend = fake(sample())
    local result =
        cmd_board.run("tests", { "11111111-a", "one_should_be_one", "tests::two" }, backend)
    testing.eq(result.output, "set tests 11111111, 2 names")
    testing.eq(
        backend.calls[1],
        { "set_field", ID_A, "tests", "one_should_be_one\ntests::two", nil }
    )
    result = cmd_board.run("files", { "11111111-a", "src/a.rs" }, backend)
    testing.eq(result.output, "set files 11111111, 1 name")
    testing.eq(backend.calls[2], { "set_field", ID_A, "files", "src/a.rs", nil })
end)

testing.test(
    "tests and files refuse no name, a blank name, a line break, an unknown card and a board without the field",
    function()
        -- Refuse no name, a blank name, a line break and an unknown card
        local backend = fake(sample())
        for _, sub in ipairs({ "tests", "files" }) do
            testing.eq(cmd_board.run(sub, { "11111111-a" }, backend).code, 2)
            testing.eq(cmd_board.run(sub, {}, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "11111111-a", "a", " " }, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "11111111-a", "a\nb" }, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "deadbeef", "a" }, backend).code, 1)
        end

        -- Name the missing field on a board without it
        backend.nofield = true
        support.with_user_config("", function()
            local result = cmd_board.run("files", { "11111111-a", "a" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no dev.files field", 1, true), result.message)
            result = cmd_board.run("tests", { "11111111-a", "a" }, backend)
            testing.ok(result.message:find("no dev.tests field", 1, true), result.message)
        end)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("edit refuses a missing text, an extra word and an unknown card", function()
    local backend = fake(sample())
    testing.eq(cmd_board.run("edit", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("edit", { "11111111-a", "x", "y" }, backend).code, 2)
    testing.eq(cmd_board.run("edit", { "deadbeef", "x" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("link sends the full ids of the card and the other card", function()
    -- Link a card as blocked by another
    local backend = fake(sample())
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "cccccccc" }, backend)
    testing.eq(result.output, "linked 11111111 blocked_by cccccccc")
    testing.eq(backend.calls[1], { "link", ID_A, "blocked_by", ID_C })

    -- Link a card as blocking another
    result = cmd_board.run("link", { "cccccccc", "blocks", "11111111-b" }, backend)
    testing.eq(result.output, "linked cccccccc blocks 11111111")
    testing.eq(backend.calls[2], { "link", ID_C, "blocks", ID_B })

    -- Link two cards as related
    result = cmd_board.run("link", { "cccccccc", "related", "11111111-a" }, backend)
    testing.eq(backend.calls[3], { "link", ID_C, "related", ID_A })
end)

testing.test("link to BOARD:CARD resolves the card on the other board", function()
    -- Give the board a sibling that holds a far card
    local backend = fake(sample())
    local far_card = {
        id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        name = "Far",
        column = support.COLUMN_NAME.READY,
        size = "unsized",
        labels = {},
        checks = {},
    }
    local elsewhere = {
        cards = function()
            return { far_card }
        end,
        card = function(_, id)
            if id == far_card.id then
                return far_card
            end
            return nil, "The board has no card " .. id .. "."
        end,
    }
    backend.sibling = elsewhere

    -- Link to a card on the sibling
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "ci:dddddddd" }, backend)
    testing.eq(result.output, "linked 11111111 blocked_by ci:dddddddd")
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(
        backend.calls[2],
        { "link", ID_A, "blocked_by", "dddddddd-dddd-4ddd-8ddd-dddddddddddd" }
    )

    -- Refuse a parent link to a card that is not an epic
    result = cmd_board.run("link", { "11111111-a", "parent", "ci:dddddddd" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card ci:dddddddd is not an epic. Make it one with `dev board epic dddddddd` from the project that owns that board."
    )

    -- Refuse a board that is not there
    result = cmd_board.run("link", { "11111111-a", "related", "nope:dddddddd" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a card the sibling lacks and send no further call
    result = cmd_board.run("link", { "11111111-a", "related", "ci:eeeeeeee" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "No card starts with eeeeeeee.")
    testing.eq(#backend.calls, 5)
end)

testing.test("link names the BOARD:PREFIX form when a bare prefix matches no card", function()
    local backend = fake(sample())
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "eeeeeeee" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "No card starts with eeeeeeee. For a card on another board, give BOARD:PREFIX."
    )
end)

testing.test("links lists each link with the kind, the id prefix and the board", function()
    -- Hold three links, one of them on another board
    local backend = fake(sample())
    backend.held = {
        { kind = "blocked_by", id = ID_C },
        { kind = "blocks", id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd", board = "ci" },
        { kind = "related", id = ID_B },
    }

    -- List each link with its kind, id prefix, board and column
    local result = cmd_board.run("links", { "11111111-a" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "blocked_by  cccccccc  -   Done",
            "blocks      dddddddd  ci  -",
            "related     11111111  -   Backlog",
        }, "\n")
    )
    testing.eq(backend.calls[1], { "links", ID_A })

    -- Say so when a card holds no links
    testing.eq(cmd_board.run("links", { "11111111-b" }, fake(sample())).output, "No links.")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("links", {}, backend).code, 2)
    testing.eq(cmd_board.run("links", { "deadbeef" }, backend).code, 1)
end)

testing.test(
    "links prints the column on another board and a dash for an unreadable card",
    function()
        -- Give the board a sibling that holds one of the linked cards
        local backend = fake(sample())
        local sibling = fake({
            { id = ID_D, name = "Ci card", column = "Release", size = "unsized", labels = {} },
        })
        backend.sibling = sibling
        backend.held = {
            { kind = "blocked_by", id = ID_D, board = "ci" },
            { kind = "blocked_by", id = ID_C, board = "ci" },
            { kind = "related", id = ID_B },
            { kind = "related", id = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee" },
        }

        -- Print the column of a card on the sibling and a dash for an unreadable card
        local result = cmd_board.run("links", { "11111111-a" }, backend)
        testing.eq(
            result.output,
            table.concat({
                "blocked_by  dddddddd  ci  Release",
                "blocked_by  cccccccc  ci  -",
                "related     11111111  -   Backlog",
                "related     eeeeeeee  -   -",
            }, "\n")
        )

        -- Print a dash for the sibling's card once the sibling is gone
        backend.sibling = nil
        result = cmd_board.run("links", { "11111111-a" }, backend)
        testing.eq(
            result.output,
            table.concat({
                "blocked_by  dddddddd  ci  -",
                "blocked_by  cccccccc  ci  -",
                "related     11111111  -   Backlog",
                "related     eeeeeeee  -   -",
            }, "\n")
        )
    end
)

testing.test(
    "unlink removes the held link of that kind and target, and refuses one it lacks",
    function()
        -- Hold two links
        local backend = fake(sample())
        backend.held = { { kind = "blocked_by", id = ID_C }, { kind = "related", id = ID_B } }

        -- Remove a held link
        local result = cmd_board.run("unlink", { "11111111-a", "blocked_by", "cccccccc" }, backend)
        testing.eq(result.output, "unlinked 11111111 blocked_by cccccccc")
        testing.eq(backend.calls[2], { "unlink", ID_A, "blocked_by", ID_C })

        -- Refuse a link of a kind the card lacks and list the links it holds
        result = cmd_board.run("unlink", { "11111111-a", "blocks", "cccccccc" }, backend)
        testing.eq(result.code, 1)
        testing.eq(
            result.message,
            table.concat({
                "The card holds no blocks link to cccccccc. Its links are listed below.",
                "blocked_by  cccccccc  -",
                "related     11111111  -",
            }, "\n")
        )
        testing.eq(backend.calls[3], { "links", ID_A })

        -- Say that the card holds no links when it holds none
        backend.held = {}
        result = cmd_board.run("unlink", { "11111111-a", "related", "cccccccc" }, backend)
        testing.eq(result.message, "The card holds no related link to cccccccc. It holds no links.")

        -- Refuse a missing target, an unknown kind and an unknown card
        testing.eq(cmd_board.run("unlink", { "11111111-a", "blocked_by" }, backend).code, 2)
        testing.eq(
            cmd_board.run("unlink", { "11111111-a", "depends", "cccccccc" }, backend).code,
            2
        )
        testing.eq(
            cmd_board.run("unlink", { "deadbeef", "blocked_by", "cccccccc" }, backend).code,
            1
        )
        testing.eq(
            cmd_board.run("unlink", { "11111111-a", "blocked_by", "deadbeef" }, backend).code,
            1
        )
    end
)

testing.test("responsible shows, sets and clears the session and refuses a bad call", function()
    -- Give one card a responsible session
    local cards = sample()
    cards[2].responsible = "dotfiles/lead"
    local backend = fake(cards)

    -- Show the session of each card
    testing.eq(
        cmd_board.run("responsible", { "11111111-b" }, backend).output,
        "11111111 dotfiles/lead"
    )
    testing.eq(cmd_board.run("responsible", { "11111111-a" }, backend).output, "11111111 none")

    -- Set the session
    local result = cmd_board.run("responsible", { "11111111-a", "dotfiles/lead" }, backend)
    testing.eq(result.output, "set 11111111 responsible dotfiles/lead")
    testing.eq(backend.calls[#backend.calls], { "set_responsible", ID_A, "dotfiles/lead", nil })

    -- Clear the session
    result = cmd_board.run("responsible", { "11111111-a", "--clear" }, backend)
    testing.eq(result.output, "cleared 11111111 responsible")
    testing.eq(backend.calls[#backend.calls], { "set_responsible", ID_A, nil, nil })

    -- Refuse a missing card and a session given with --clear
    testing.eq(cmd_board.run("responsible", {}, backend).code, 2)
    testing.eq(cmd_board.run("responsible", { "11111111-a", "x", "--clear" }, backend).code, 2)

    -- Report a refusal from the board
    backend.refusal = "pomb answered 403: no"
    result = cmd_board.run("responsible", { "11111111-a", "x" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 403: no.")
end)

local function with_epic()
    local cards = sample()
    cards[1].kind = "epic"
    return fake(cards)
end

testing.test("link refuses a parent that is not an epic before any request", function()
    local backend = fake(sample())
    local result = cmd_board.run("link", { "cccccccc", "parent", "11111111-a" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card 11111111 is not an epic. Make it one with `dev board epic 11111111`."
    )
    testing.eq(backend.calls[1], nil)
    result = cmd_board.run("link", { "cccccccc", "related", "11111111-a" }, backend)
    testing.eq(result.output, "linked cccccccc related 11111111")
end)

testing.test("epic turns a card into an epic and prints the refusal as given", function()
    -- Make a card an epic
    local backend = fake(sample())
    local result = cmd_board.run("epic", { "11111111-b" }, backend)
    testing.eq(result.output, "made 11111111 an epic")
    testing.eq(backend.calls[1], { "make_epic", ID_B, nil })

    -- Print the board's refusal as given
    backend.refusal = "pomb answered 409: the card holds a live claim"
    result = cmd_board.run("epic", { "11111111-b" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 409: the card holds a live claim.")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("epic", {}, backend).code, 2)
    testing.eq(cmd_board.run("epic", { "deadbeef" }, backend).code, 1)
end)

testing.test("add --epic creates an epic through the backend", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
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
    }, backend)
    testing.eq(result.code, nil, result.message)
    testing.eq(backend.opts.epic, true)
    cmd_board.run("add", {
        "Small",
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
    }, backend)
    testing.eq(backend.opts.epic, nil)
end)

testing.test("link takes parent, and show prints the epic and the children", function()
    -- Link a card to an epic as its parent
    local backend = with_epic()
    local result = cmd_board.run("link", { "cccccccc", "parent", "11111111-a" }, backend)
    testing.eq(result.output, "linked cccccccc parent 11111111")
    testing.eq(backend.calls[1], { "link", ID_C, "parent", ID_A })

    -- Show a child with its parent epic
    backend.kin = { parent = { id = ID_A, name = "Epic" } }
    result = cmd_board.run("show", { "11111111-b" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "parent: 11111111 Epic",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )

    -- Show an epic with the progress of its children
    backend.kin = { children = { done = 1, total = 3 } }
    result = cmd_board.run("show", { "11111111-b" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "children: 1 of 3 done",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )
end)

testing.test("link refuses a bad kind, a missing word and an unknown card", function()
    -- Refuse a kind the board does not know
    local backend = fake(sample())
    testing.eq(cmd_board.run("link", { "11111111-a", "depends", "cccccccc" }, backend).code, 2)

    -- Refuse a missing or surplus word
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks" }, backend).code, 2)
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks", "cccccccc", "x" }, backend).code, 2)

    -- Refuse an unknown card on either side and send nothing
    testing.eq(cmd_board.run("link", { "deadbeef", "blocks", "cccccccc" }, backend).code, 1)
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks", "deadbeef" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("note and move resolve the card by prefix", function()
    -- Plan a Verify card with an unticked outcome
    local cards = sample()
    cards[3].color = "green"
    cards[3].description = V2
    cards[3].outcomes = { { id = "s1", name = "a", done = false } }
    cards[3].column = support.COLUMN_NAME.VERIFY
    local backend = fake(cards)

    -- Note the card by its prefix
    local result = cmd_board.run("note", { "cccccccc", "landed", "as", "abc" }, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(backend.calls[1], { "note", ID_C, "landed as abc", {} })

    -- Move the card to Blocked by its prefix
    result = cmd_board.run("move", { "cccccccc", support.Column.BLOCKED }, backend)
    testing.eq(result.output, "moved cccccccc to Blocked")
    testing.eq(backend.calls[2], { "move", ID_C, support.COLUMN_NAME.BLOCKED })

    -- Move the card to Review by its prefix
    result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
    testing.eq(backend.calls[3], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("note refuses a body that is mostly ids and paths", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "note",
        { "cccccccc", "see", "a/b.lua", "2af0e003", "0ef0e008", "and", "c/d.md" },
        backend
    )
    testing.eq(result.code, 2)
    testing.ok(result.message:find("two or three sentences for a person", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)
