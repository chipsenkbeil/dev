--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local core = require("@dev/board/core")
local board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local LEAD = board_support.LEAD
local as_agent = board_support.as_agent
local fake = board_support.fake
local sample = board_support.sample

local IMPLEMENTER = "dotfiles/implementer/1"
local REASON = "the release run failed"
local LABEL = core.TRUNK_BLOCKER
local DECISION = { kind = core.NoteKind.DECISION }
local NOTE = `{LEAD} sets the {LABEL} label on this card, reason: {REASON}`
local ICEBOX = support.Column.ICEBOX
local WHO_MAY = "a lead may set it by hand with --reason"

---Run a board subcommand under an agent name and return its result.
local function run_as(name, sub, argv, backend)
    local result
    as_agent(name, function()
        result = board.run(sub, argv, backend)
    end)
    return result
end

test("label refuses trunk-blocker from a name that is not a lead", function()
    -- Add the label as an implementer, with and without a reason
    for _, argv in ipairs({
        { "11111111-a", "+" .. LABEL },
        { "11111111-a", LABEL, "--reason", REASON },
    }) do
        local backend = fake(sample())
        local result = run_as(IMPLEMENTER, "label", argv, backend)

        -- Expect the refusal that says who may set it, and no write
        eq(result.code, 1)
        ok(result.message:find(WHO_MAY, 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add refuses the trunk-blocker label from a name that is not a lead", function()
    -- Add a card with the label as an implementer, with and without a reason
    for _, extra in ipairs({ {}, { "--reason", REASON } }) do
        local backend = fake(sample())
        local argv = { "X", "--column", ICEBOX, "--label", LABEL }
        table.move(extra, 1, #extra, #argv + 1, argv)
        local result = run_as(IMPLEMENTER, "add", argv, backend)

        -- Expect the refusal and no card
        eq(result.code, 1)
        ok(result.message:find(WHO_MAY, 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("a lead sets trunk-blocker only with a reason, and the reason is a decision note", function()
    -- Refuse the label from a lead who gives no reason, on label and on add
    local backend = fake(sample())
    local result = run_as(LEAD, "label", { "11111111-a", "+" .. LABEL }, backend)
    eq(result.code, 2)
    ok(result.message:find("--reason", 1, true), result.message)
    result = run_as(LEAD, "add", { "X", "--column", ICEBOX, "--label", LABEL }, backend)
    eq(result.code, 2)
    eq(#backend.calls, 0)

    -- Refuse a reason that goes with no such label
    result = run_as(LEAD, "label", { "11111111-a", "+docs", "--reason", REASON }, backend)
    eq(result.code, 2)
    result = run_as(LEAD, "add", { "X", "--column", ICEBOX, "--reason", REASON }, backend)
    eq(result.code, 2)
    eq(#backend.calls, 0)

    -- Set the label by label with a reason, and expect the labels and one decision note
    result = run_as(LEAD, "label", { "11111111-a", "+" .. LABEL, "--reason", REASON }, backend)
    eq(result.output, `labelled 11111111 docs,{LABEL}`)
    eq(#backend.calls, 2)
    eq(backend.calls[1], { "set_labels", ID_A, { "docs", LABEL }, nil })
    eq(backend.calls[2], { "note", ID_A, NOTE, DECISION })

    -- Add a card with the label and a reason, and expect the add then the same note
    local added = fake(sample())
    result = run_as(
        LEAD,
        "add",
        { "X", "--column", ICEBOX, "--label", LABEL, "--reason", REASON },
        added
    )
    ok(result.output:find("^added "), result.message or result.output)
    eq(#added.calls, 2)
    eq(added.calls[1][1], "add")
    eq(added.calls[1][6], { LABEL })
    eq(added.calls[2], { "note", ID_C, NOTE, DECISION })
end)

test("label takes the trunk-blocker label off again when its reason note fails", function()
    -- Refuse the note of a lead's label
    local backend = fake(sample())
    backend.note_refusal = "the board is read-only"
    local result =
        run_as(LEAD, "label", { "11111111-a", "+" .. LABEL, "--reason", REASON }, backend)

    -- Expect the failure, and the original labels put back after the note
    eq(result.code, 1)
    ok(result.message:find("The reason note of 11111111 was not posted.", 1, true), result.message)
    ok(result.message:find("the board is read-only", 1, true), result.message)
    eq(#backend.calls, 3)
    eq(backend.calls[1], { "set_labels", ID_A, { "docs", LABEL }, nil })
    eq(backend.calls[2], { "note", ID_A, NOTE, DECISION })
    eq(backend.calls[3], { "set_labels", ID_A, { "docs" }, nil })
end)

test("add names the card and the label when the reason note fails", function()
    -- Refuse the note of a lead's new card
    local backend = fake(sample())
    backend.note_refusal = "the board is read-only"
    local result = run_as(
        LEAD,
        "add",
        { "X", "--column", ICEBOX, "--label", LABEL, "--reason", REASON },
        backend
    )

    -- Expect the failure to say the card exists with the label but without its note
    eq(result.code, 1)
    ok(result.message:find("cccccccc was added to", 1, true), result.message)
    ok(
        result.message:find(`with the {LABEL} label but its reason note was not posted`, 1, true),
        result.message
    )
    ok(result.message:find("the board is read-only", 1, true), result.message)
end)

test("any name removes the trunk-blocker label", function()
    for _, name in ipairs({ IMPLEMENTER, LEAD, "dotfiles/runner" }) do
        -- Remove the label from a card that holds it
        local cards = sample()
        cards[1].labels = { "docs", LABEL }
        local backend = fake(cards)
        local result = run_as(name, "label", { "11111111-a", "--remove", LABEL }, backend)

        -- Expect the label gone with no reason and no note
        eq(result.output, "labelled 11111111 docs")
        eq(#backend.calls, 1)
        eq(backend.calls[1], { "set_labels", ID_A, { "docs" }, nil })
    end
end)
