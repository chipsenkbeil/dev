--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local core = require("@dev/board/core")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_C = board_support.ID_C
local V1 = board_support.V1
local SCAFFOLD = board_support.SCAFFOLD
local COMPOSED = board_support.COMPOSED
local V2 = board_support.V2
local add_as_planner = board_support.add_as_planner
local fake = board_support.fake
local sample = board_support.sample
local planned = board_support.planned
local colored = board_support.colored
local outcomes = board_support.outcomes

---Card descriptions with an empty section or a misplaced line, each with the refusal text it draws
local SHAPE_CASES = {
    {
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.TEXT_UNDER .. "Change",
    },
    {
        table.concat({
            "## Problem",
            "x",
            "Change: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.MISPLACED,
    },
    {
        table.concat({
            "## Problem",
            "x",
            "Out of scope: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.MISPLACED,
    },
}

test("move into In Progress refuses an empty section or a misplaced line", function()
    for _, case in ipairs(SHAPE_CASES) do
        local card = colored("green")
        card.description = case[1]
        card.outcomes = { { id = "s1", name = "a " .. board.JUDGEMENT } }
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        eq(result.code, 1)
        ok(result.message:find(case[2], 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("add to Backlog refuses an empty section or a misplaced line", function()
    for _, case in ipairs({
        { { "--problem", "x", "--change", "c" }, board.TEXT_UNDER .. "Out of scope" },
        { { "--problem", "x", "--out-of-scope", "n" }, board.TEXT_UNDER .. "Change" },
        { { "--description", SHAPE_CASES[2][1] }, board.MISPLACED },
    }) do
        local args = { "X", "--column", support.Column.BACKLOG, "--size", "1", "--done-when", "a" }
        for _, word in ipairs(case[1]) do
            args[#args + 1] = word
        end
        local backend = fake(sample())
        local result = cmd_board.run("add", args, backend)
        eq(result.code, 2)
        ok(result.message:find(case[2], 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("discard drops a card with an empty section or a misplaced line", function()
    for _, case in ipairs(SHAPE_CASES) do
        local card = colored("green")
        card.description = case[1]
        local backend = fake({ card })
        local result = cmd_board.run("discard", { "cccccccc" }, backend)
        eq(result.message, nil)
        eq(result.output, "discarded cccccccc")
        eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.DONE })
    end
end)

test("move to Backlog refuses a card without a Problem and names what is missing", function()
    -- Refuse a loose idea and name the missing Problem
    local card = colored("green")
    card.description = "loose idea"
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
    eq(result.code, 1)
    ok(result.message:find("cannot enter Backlog", 1, true), result.message)
    ok(result.message:find("## Problem", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Refuse a scaffold whose Problem is empty
    card.description = SCAFFOLD:gsub("x\n", "")
    result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, fake({ card }))
    eq(result.code, 1)
    ok(result.message:find("text under ## Problem", 1, true), result.message)

    -- Accept a composed description
    card.description = COMPOSED
    card.outcomes = { { id = "s1", name = "a", done = false } }
    eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, fake({ card })).code, nil)
end)

test("add to Ready refuses a description without the headings or a Done when item", function()
    -- Refuse a Ready description without the headings
    local backend = fake(sample())
    local result = add_as_planner(
        { "X", "--column", support.Column.READY, "--size", "1", "--description", "why" },
        backend
    )
    eq(result.code, 2)
    ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)

    -- Refuse a Ready card with no description and send nothing
    result = add_as_planner({ "X", "--column", support.Column.READY, "--size", "1" }, backend)
    eq(result.code, 2)
    eq(#backend.calls, 0)
end)

test("add places a bare epic in Ready", function()
    local backend = fake(sample())
    local result = add_as_planner({
        "Big",
        "--epic",
        "--column",
        support.Column.READY,
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "y",
        "--out-of-scope",
        "z",
        "--done-when",
        "a bare outcome",
        "--checks",
        "dev test",
    }, backend)
    eq(result.code, nil, result.message)
    eq(backend.opts.epic, true)
    eq(backend.calls[1][3], support.COLUMN_NAME.READY)
end)

test("add --checks gives the card one row per command", function()
    -- Add a card with two checks flags
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
    }, backend)
    eq(result.output, "added cccccccc Backlog")

    -- Give the card one row per command
    eq(backend.opts.checks, { "dev lint", "dev test" })

    -- Refuse a blank command and a missing one
    result = cmd_board.run("add", { "X", "--problem", "x", "--checks", "  " }, backend)
    eq(result.code, 2)
    eq(cmd_board.run("add", { "X", "--checks" }, backend).code, 2)
end)

test("add to Ready without a checks row names the missing row, or the missing field", function()
    -- Build a Ready card with three outcomes and no checks
    local backend = fake(sample())
    local args = { "X", "--column", support.Column.READY, "--size", "1", "--description", V2 }
    for _, name in ipairs({ "a", "b", "c" }) do
        args[#args + 1] = "--done-when"
        args[#args + 1] = name .. " " .. board.JUDGEMENT
    end

    -- Name the missing row
    local result = add_as_planner(args, backend)
    eq(result.code, 2)
    ok(result.message:find("checks row", 1, true), result.message)
    ok(result.message:find("--checks", 1, true), result.message)

    -- Name the missing field on a board without one
    backend.nofield = true
    result = add_as_planner(args, backend)
    eq(result.code, 2)
    ok(result.message:find("no checks field", 1, true), result.message)
    ok(result.message:find("dev board init", 1, true), result.message)

    -- Refuse a Backlog card with checks on that board
    result = cmd_board.run("add", {
        "X",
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
        "dev test",
    }, backend)
    eq(result.code, 2)
    ok(result.message:find("no checks field", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Still add an Icebox card
    eq(cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend).code, nil)
end)

test("move to Ready counts a card with no checks row as missing them", function()
    -- Refuse a card with an empty checks list
    local card = colored("green")
    card.checks = {}
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.code, 1)
    ok(result.message:find("has no checks row", 1, true), result.message)

    -- Name the missing field on a board without one
    backend.nofield = true
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.code, 1)
    ok(result.message:find("no checks field", 1, true), result.message)
    ok(result.message:find("dev board init", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Still move the card to Icebox
    eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
end)

test(
    "move to Ready refuses a card with a human-only action but still closes or parks it",
    function()
        for _, action in ipairs(core.HUMAN_ACTIONS) do
            -- Refuse the move into Ready, naming the card and the action
            local card = colored("green")
            card.action = action
            local backend = fake({ card })
            local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
            eq(result.code, 1, action)
            ok(result.message:find("Card cccccccc", 1, true), result.message)
            ok(result.message:find(action, 1, true), result.message)
            ok(result.message:find("only a human can take", 1, true), result.message)
            eq(#backend.calls, 0)

            -- Still move the same card to Blocked, Icebox and Done
            for _, column in ipairs({
                support.Column.BLOCKED,
                support.Column.ICEBOX,
                support.Column.DONE,
            }) do
                local other = colored("green")
                other.action = action
                for _, outcome in ipairs(other.outcomes) do
                    outcome.done = true
                end
                local open = fake({ other })
                local moved = cmd_board.run("move", { "cccccccc", column }, open)
                eq(moved.code, nil, `{action} to {column}: {moved.message}`)
                eq(open.calls[#open.calls][1], "move", `{action} to {column}`)
            end
        end
    end
)

test("move to In Progress refuses a card with a human-only action", function()
    for _, action in ipairs(core.HUMAN_ACTIONS) do
        -- Refuse the move into In Progress the same way
        local card = colored("green")
        card.action = action
        card.column = support.COLUMN_NAME.READY
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        eq(result.code, 1, action)
        ok(result.message:find("Card cccccccc", 1, true), result.message)
        ok(result.message:find(action, 1, true), result.message)
        eq(#backend.calls, 0)
    end

    -- Let a card with no action or another value through
    for _, action in ipairs({ "", "other" }) do
        local card = colored("green")
        card.action = if action == "" then nil else action
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
        eq(result.code, nil, action)
    end
end)

test("answer with a Done choice posts to Pomb for a card with a human-only action", function()
    for _, action in ipairs(core.HUMAN_ACTIONS) do
        -- Seed a held card with a human-only action and a question whose choice 2 is Done
        local fields = support.ready_fields():gsub("}$", `,"runner.action":"{action}"}`)
        local export = board_sandbox_support.export_with_first_card({
            labels = { "docs", "needs:human" },
            description = support.READY_DESCRIPTION_JSON,
            subtasks = support.subtasks(support.READY_OUTCOMES),
            fields = fields,
        })
        local root, home = board_sandbox_support.sandbox({ export = export })
        local question = board_sandbox_support.QUESTION_COMMENT
            :format("null")
            :gsub('"column_id":"col%-icebox"', '"column_id":"col-done"')
        assert(fs.write(root .. "/comments.json", question))
        assert(fs.write(root .. "/history.json", support.UNCHANGED_HISTORY))
        local stored = question:gsub(
            '"answer":null',
            '"answer":{"choice":2,"quote":"close it","answered_by":"chip","answered_at":"2026-10-27T10:00:00Z"}'
        )
        board_sandbox_support.override(root, support.answer_plan(stored))

        -- Answer with the Done choice
        local out, code = board_sandbox_support.dev(root, home, {
            "board",
            "answer",
            "11111111-a",
            "--choice",
            "2",
            "--via",
            "typed",
            "--quote",
            "close it",
            "--unchanged",
            "stands",
        })

        -- Expect the answer posted
        eq(code, 0, out)
        ok(out:find("answered 11111111 with choice 2\n", 1, true) == 1, out)
        local calls = board_sandbox_support.requests(root)
        ok(calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true), calls)
        ok(calls:find('"choice":2', 1, true), calls)
    end
end)

test("the Pomb adapter reads the runner.action field into the card", function()
    -- Seed a planned Ready card whose runner.action field holds a human-only value
    local fields = support.ready_fields():gsub("}$", ',"runner.action":"verification"}')
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = board_support.ID_A,
            name = "First",
            column_id = board_support.READY_COLUMN,
            color_id = "yellow-id",
            description = support.READY_DESCRIPTION_JSON,
            subtasks = support.subtasks(support.READY_OUTCOMES),
            fields = fields,
        })
        .. "]}"
    local root, home = board_sandbox_support.sandbox({ export = export })

    -- Take it, which runs the Ready gate
    local out, code = board_sandbox_support.dev(root, home, { "board", "take", "11111111-a" })

    -- Expect the refusal to name the value the adapter read
    eq(code, 1, out)
    ok(out:find("verification", 1, true), out)
    ok(out:find("only a human can take", 1, true), out)
end)

local REQUIRED_CONFIG = table.concat({
    "[board.lint]",
    'required = ["dev --remote lint", "dev --remote test"]',
    "",
}, "\n")

local STRICT_CONFIG = table.concat({ "[board.lint]", "strict = true", "" }, "\n")

local function ready_with(config, checks)
    local card = colored("green")
    card.checks = checks
    local backend = fake({ card })
    backend.root = support.sandbox({
        [".dev/config.toml"] = config,
        ["tests/lua/board_test.lua"] = "x\n",
    }, {})
    return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend), backend
end

test("move to Ready refuses a card missing a required row", function()
    -- Refuse a card that lacks a required row
    local result, backend = ready_with(REQUIRED_CONFIG, { "dev --remote lint" })
    eq(result.code, 1)
    ok(
        result.message:find(
            "lacks the required row dev --remote test and cannot enter Ready.",
            1,
            true
        ),
        result.message
    )
    eq(#backend.calls, 0)

    -- Accept a card with every required row, bare or scoped to a file
    result = ready_with(REQUIRED_CONFIG, { "dev --remote lint", "dev --remote test" })
    eq(result.code, nil)
    result = ready_with(
        REQUIRED_CONFIG,
        { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" }
    )
    eq(result.code, nil)

    -- Refuse a row that only starts like the required one
    result = ready_with(REQUIRED_CONFIG, { "dev --remote lint", "dev --remote tests" })
    eq(result.code, 1)
end)

test("move to Ready accepts a no-change card without a required row", function()
    -- Move a card with the given labels to Ready under the required config
    local function ready_with_labels(labels)
        local card = colored("green")
        card.checks = { "dev --remote lint" }
        card.labels = labels
        local backend = fake({ card })
        backend.root = support.sandbox({ [".dev/config.toml"] = REQUIRED_CONFIG }, {})
        return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    end

    -- Accept a no-change card
    eq(ready_with_labels({ board.NO_CHANGE }).code, nil)

    -- Refuse a card without the label
    local result = ready_with_labels({})
    eq(result.code, 1)
    ok(result.message:find("lacks the required row dev --remote test", 1, true), result.message)
end)

test("a repo with no required list keeps today's behaviour", function()
    local result = ready_with(STRICT_CONFIG, support.READY_CHECKS)
    eq(result.code, nil)
    result = ready_with("", support.READY_CHECKS)
    eq(result.code, nil)
end)

test("a required setting that is not a list of commands is refused", function()
    -- Refuse a string and name the setting
    local as_string = table.concat({ "[board.lint]", 'required = "dev --remote test"', "" }, "\n")
    local result = ready_with(as_string, { "dev test" })
    eq(result.code, 1)
    eq(result.message, "The `required` setting of `[board.lint]` must be a list of commands.")

    -- Refuse a list of numbers
    local as_numbers = table.concat({ "[board.lint]", "required = [1]", "" }, "\n")
    result = ready_with(as_numbers, { "dev test" })
    eq(result.code, 1)

    -- Refuse a table
    local as_table = table.concat({ "[board.lint.required]", "lint = true", "" }, "\n")
    result = ready_with(as_table, { "dev test" })
    eq(result.code, 1)
end)

local BARE_CONFIG = table.concat({
    "[board.lint]",
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

test("move to Ready refuses a card with no bare row", function()
    -- Refuse a card with no bare row
    local result, backend = ready_with(BARE_CONFIG, { "dev --remote lint" })
    eq(result.code, 1)
    ok(result.message:find("lacks the bare row dev --remote test and", 1, true), result.message)
    ok(result.message:find("cannot enter Ready.", 1, true), result.message)
    eq(#backend.calls, 0)

    -- Refuse a scoped row where a bare one is required
    result = ready_with(
        BARE_CONFIG,
        { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" }
    )
    eq(result.code, 1)
    ok(result.message:find("does not count", 1, true), result.message)

    -- Accept a scoped row for a command that is only required
    local mixed = table.concat({
        "[board.lint]",
        'required = ["dev --remote test"]',
        'bare_rows = ["dev --remote lint"]',
        "",
    }, "\n")
    result =
        ready_with(mixed, { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" })
    eq(result.code, nil)

    -- Accept a card with the bare row
    result = ready_with(BARE_CONFIG, { "dev --remote lint", "dev --remote test" })
    eq(result.code, nil)
end)

test("an epic with open children is refused a move into Ready", function()
    -- Move an epic with the given children to Ready
    local function epic_to_ready(kids)
        local card = colored("green")
        card.epic = kids
        local backend = fake({ card })
        backend.kin = { children = kids }
        return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend), backend
    end

    -- Refuse an epic with open children and name how many
    local result, backend = epic_to_ready({ done = 1, total = 3 })
    eq(result.code, 1)
    eq(result.unqueued, true)
    eq(result.message, "Card cccccccc is an epic and cannot enter Ready. 2 of 3 children are open.")

    -- Send no move
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move", "the refused move was sent")
    end

    -- Accept an epic with no open children
    eq(epic_to_ready({ done = 0, total = 0 }).code, nil)
    eq(epic_to_ready({ done = 3, total = 3 }).code, nil)
end)

test("unchanged without bare rows, for an epic and for a card with children", function()
    -- Accept a card under a config with no bare rows
    local result = ready_with(STRICT_CONFIG, support.READY_CHECKS)
    eq(result.code, nil)

    -- Plan an epic whose children are all done
    local card = planned()
    card.checks = { "dev --remote lint" }
    card.epic = { done = 2, total = 2 }
    card.outcomes = { { id = "s1", name = "a", done = false } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }
    backend.root = support.sandbox({ [".dev/config.toml"] = BARE_CONFIG }, {})

    -- Accept the move without a bare row
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.code, nil)
end)

test("a bare_rows that is not a list is refused", function()
    -- Refuse a string and name the setting
    local want = "The `bare_rows` setting of `[board.lint]` must be a list of commands."
    local as_string = table.concat({ "[board.lint]", 'bare_rows = "dev --remote test"', "" }, "\n")
    local result = ready_with(as_string, { "dev test" })
    eq(result.code, 1)
    eq(result.message, want)

    -- Refuse a list of numbers
    local as_numbers = table.concat({ "[board.lint]", "bare_rows = [1]", "" }, "\n")
    result = ready_with(as_numbers, { "dev test" })
    eq(result.code, 1)

    -- Refuse a table
    local as_table = table.concat({ "[board.lint.bare_rows]", "lint = true", "" }, "\n")
    result = ready_with(as_table, { "dev test" })
    eq(result.code, 1)
end)

test("move to Ready refuses an outcome that names no deciding check", function()
    -- Plan a card whose outcomes name their checks in different ways
    local card = planned()
    card.checks = { "dev --remote test", "dev x y" }
    card.outcomes = {
        { id = "s1", name = "A is refused " .. board.CHECK_OPEN .. "remote test)", done = false },
        { id = "s2", name = "B reads well " .. board.JUDGEMENT, done = false },
        { id = "s3", name = "C works", done = false },
        { id = "s4", name = "D works " .. board.CHECK_OPEN .. "nothing)", done = false },
        { id = "s5", name = "E blank " .. board.CHECK_OPEN .. "  )", done = false },
        {
            id = "s6",
            name = "F parens (x) " .. board.CHECK_OPEN .. "dev x y)",
            done = false,
        },
    }

    -- Refuse the move and list the outcomes that name no deciding check
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    eq(result.code, 1)
    ok(result.message:find("names no deciding check", 1, true), result.message)
    ok(result.message:find("C works, D works", 1, true), result.message)
    ok(result.message:find("E blank " .. board.CHECK_OPEN .. "  )", 1, true), result.message)
    eq(result.message:find("A is refused", 1, true), nil)
    eq(result.message:find("F parens", 1, true), nil)

    -- Accept the move once only the deciding outcomes remain
    card.outcomes = { card.outcomes[1], card.outcomes[2], card.outcomes[6] }
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    eq(result.code, nil)
end)

test("move to Ready refuses two judgement outcomes and names them", function()
    -- Plan a card with two judgement outcomes and one check outcome
    local card = planned()
    card.checks = { "dev --remote test" }
    card.outcomes = {
        { id = "s1", name = "A works " .. board.CHECK_OPEN .. "remote test)", done = false },
        { id = "s2", name = "B reads well " .. board.JUDGEMENT, done = false },
        { id = "s3", name = "C reads well " .. board.JUDGEMENT .. ".", done = false },
    }

    -- Refuse the move and name both judged outcomes but not the checked one
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.code, 1)
    ok(result.message:find("2 outcomes that end in " .. board.JUDGEMENT, 1, true), result.message)
    ok(result.message:find("B reads well", 1, true), result.message)
    ok(result.message:find("C reads well", 1, true), result.message)
    eq(result.message:find("A works", 1, true), nil)
    eq(#backend.calls, 0)
end)

test("move to Ready accepts at most one judgement outcome", function()
    -- Accept a card whose outcomes all name a check
    local card = planned()
    card.checks = { "dev --remote test" }
    card.outcomes = {
        { id = "s1", name = "A works " .. board.CHECK_OPEN .. "remote test)", done = false },
        { id = "s2", name = "B works " .. board.CHECK_OPEN .. "remote test)", done = false },
        { id = "s3", name = "C works " .. board.CHECK_OPEN .. "remote test)", done = false },
    }
    eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)

    -- Accept a card with exactly one judgement outcome
    card.outcomes[3].name = "C reads well " .. board.JUDGEMENT
    eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
end)

test(
    "move to Ready exempts no-change and trunk-blocker and run cards from the judgement limit",
    function()
        -- Plan a card with three judgement outcomes
        local card = planned()
        card.checks = { "dev --remote test" }
        card.outcomes = {
            { id = "s1", name = "A reads well " .. board.JUDGEMENT, done = false },
            { id = "s2", name = "B reads well " .. board.JUDGEMENT, done = false },
            { id = "s3", name = "C reads well " .. board.JUDGEMENT, done = false },
        }
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, 1)

        -- Accept it with the no-change label and with the trunk-blocker label
        card.labels = { core.NO_CHANGE }
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
        card.labels = { core.TRUNK_BLOCKER }
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
        card.labels = { core.RUN }
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
    end
)

test("unnamed_checks accepts one period after an ending and reads the last check tag", function()
    -- Hold two checks rows
    local checks = { "dev --remote test", "dev --remote lint" }
    local open = board.CHECK_OPEN

    -- Accept one period after a check ending and after a judgement ending
    eq(core.unnamed_checks({ `A works {open}remote test).` }, checks), {})
    eq(core.unnamed_checks({ `B reads well {board.JUDGEMENT}.` }, checks), {})
    eq(core.unnamed_checks({ `C works {open}remote test).  ` }, checks), {})

    -- Take the row from the last tag when the text quotes the tag earlier
    local named = `D quotes {open}ROW) then {open}remote lint)`
    eq(core.unnamed_checks({ named }, checks), {})
    local quoted = `E quotes {open}remote test) then {open}nothing)`
    eq(core.unnamed_checks({ quoted }, checks), { quoted })

    -- Refuse a second period, other trailing punctuation and a blank row
    local twice = `F works {open}remote test)..`
    local semicolon = `G works {open}remote test);`
    local blank = `H blank {open}  ).`
    eq(core.unnamed_checks({ twice, semicolon, blank }, checks), { twice, semicolon, blank })
end)

test("move to Ready accepts an outcome that ends its check tag with a period", function()
    -- Plan a card whose outcomes end with a period after each kind of ending
    local card = planned()
    local open = board.CHECK_OPEN
    card.checks = { "dev --remote test" }
    card.outcomes = {
        { id = "s1", name = `A works {open}remote test).`, done = false },
        { id = "s2", name = `B reads well {board.JUDGEMENT}.`, done = false },
        { id = "s3", name = `C quotes {open}ROW) then {open}remote test).`, done = false },
    }

    -- Move the card to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    eq(result.code, nil)
end)

test("move to Ready lets a card with children in without a checks row", function()
    -- Plan a card with finished children and no checks row
    local card = planned()
    card.checks = {}
    card.epic = { done = 2, total = 2 }
    card.outcomes = { { id = "s1", name = "a", done = false } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move the card to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.output, "moved cccccccc to Ready")

    -- Send the move
    eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.READY })
end)

test("show prints the checks rows under the description", function()
    -- Show a card with two checks rows
    local card = colored("green")
    card.checks = { "dev lint", "dev test" }
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the rows as a block under the description
    local block = table.concat({ "", "", "checks:", "- dev lint", "- dev test", "", "" }, "\n")
    ok(result.output:find(block, 1, true), result.output)

    -- Leave the block out when there are no rows
    card.checks = {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    eq(result.output:find("checks:", 1, true), nil)
end)

test("show prints the allow, tests and files blocks when set", function()
    -- Show a card with checks, allow, tests and files set
    local card = colored("green")
    card.checks = { "dev lint" }
    card.allow = { "test-edits" }
    card.tests = { "one", "two" }
    card.files = { "src/a.rs" }
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the four blocks in order under the description
    local blocks = table.concat({
        "",
        "",
        "checks:",
        "- dev lint",
        "",
        "allow:",
        "- test-edits",
        "",
        "tests:",
        "- one",
        "- two",
        "",
        "files:",
        "- src/a.rs",
        "",
        "",
    }, "\n")
    ok(result.output:find(blocks, 1, true), result.output)

    -- Leave each block out when it is empty
    card.allow, card.tests, card.files = {}, {}, {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    eq(result.output:find("allow:", 1, true), nil)
    eq(result.output:find("tests:", 1, true), nil)
    eq(result.output:find("files:", 1, true), nil)
end)

test("move to Ready refuses a card missing a heading or a Done when item", function()
    -- List descriptions that lack a heading or a Done when item
    local cases = {
        { nil, "## Problem, ## Change, ## Out of scope, 3 to 7 Done when outcomes" },
        {
            table.concat({
                "## Problem",
                "x",
                "",
                "## Change",
                "y",
                "",
                "## Done when",
                "- [ ] z",
            }, "\n"),
            "## Out of scope",
        },
        {
            table.concat({
                "## Problem",
                "x",
                "",
                "## Change",
                "y",
                "",
                "## Out of scope",
                "n",
                "",
                "## Done when",
                "soon",
            }, "\n"),
            "3 to 7 Done when outcomes",
        },
        {
            table.concat({
                "## Problem",
                "- [ ] a",
                "",
                "## Change",
                "y",
                "",
                "## Out of scope",
                "n",
                "",
                "## Done when",
                "",
            }, "\n"),
            "3 to 7 Done when outcomes",
        },
    }

    -- Refuse each one and name what is missing
    for _, case in ipairs(cases) do
        local card = colored("green")
        card.description = case[1]
        card.outcomes = {}
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        eq(result.code, 1)
        ok(result.message:find(case[2], 1, true), result.message)
        eq(#backend.calls, 0)
    end

    -- Refuse a text whose only outcomes are ticked boxes in the description
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    eq(result.code, 1)
    ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
    eq(#backend.calls, 0)
end)

test("move to Ready counts 3 to 7 outcomes and refuses a card with none", function()
    for _, count in ipairs({ 3, 5, 7 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count, 0, " " .. board.CHECK_OPEN .. "dev --remote lint)")
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
    end
    for _, count in ipairs({ 0, 2, 8 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        eq(result.code, 1)
        ok(result.message:find("card format v4", 1, true), result.message)
        ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
        eq(#backend.calls, 0)
    end
end)

test("an epic with 1 to 3 outcomes enters Ready", function()
    for _, count in ipairs({ 1, 2, 3 }) do
        local card = colored("green")
        card.description = V2
        card.epic = { done = 2, total = 2 }
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, backend).code, nil, count)
        eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.READY })
    end
end)

test("an epic keeps several judgement outcomes when it enters Ready", function()
    -- Plan an epic whose three outcomes are all judged
    local card = colored("green")
    card.description = V2
    card.epic = { done = 2, total = 2 }
    card.outcomes = outcomes(3, 0, " " .. board.JUDGEMENT)

    -- Accept the move to Ready
    eq(cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code, nil)
end)

test("an epic with no outcomes or more than 3 is refused with the epic rule", function()
    for _, count in ipairs({ 0, 4, 7 }) do
        local card = colored("green")
        card.description = V2
        card.epic = { done = 2, total = 2 }
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        eq(result.code, 1)
        ok(result.message:find("1 to 3 Done when outcomes for an epic", 1, true), result.message)
        if count > 0 then
            ok(result.message:find("not " .. count, 1, true), result.message)
        end
        for _, call in ipairs(backend.calls) do
            ok(call[1] ~= "move", "the refused move was sent")
        end
    end
end)

test("a card without children is still held to 3 to 7 outcomes at Ready", function()
    for _, count in ipairs({ 1, 2, 8 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        eq(result.code, 1)
        ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
        eq(result.message:find("epic", 1, true), nil, result.message)
        eq(#backend.calls, 0)
    end
end)

test("add into ready refuses two judgement outcomes unless a label exempts the card", function()
    -- Add a Ready card whose three outcomes are all judged
    local args = {
        "X",
        "--column",
        support.Column.READY,
        "--size",
        "1",
        "--description",
        V2,
        "--checks",
        "dev test",
    }
    for _, name in ipairs({ "a", "b", "c" }) do
        args[#args + 1] = "--done-when"
        args[#args + 1] = name .. " " .. board.JUDGEMENT
    end
    local backend = fake(sample())
    local result = add_as_planner(args, backend)
    eq(result.code, 2)
    ok(result.message:find("3 outcomes that end in " .. board.JUDGEMENT, 1, true), result.message)
    eq(#backend.calls, 0)

    -- Accept the same card with the no-change, trunk-blocker and run labels
    for _, label in ipairs({ core.NO_CHANGE, core.TRUNK_BLOCKER, core.RUN }) do
        local labelled = table.clone(args)
        labelled[#labelled + 1] = "--label"
        labelled[#labelled + 1] = label
        local result = if label == core.TRUNK_BLOCKER
            then cmd_board.file_by_dev(fake(sample()), labelled)
            else add_as_planner(labelled, fake(sample()))
        eq(result.code, nil)
    end
end)

test("add --done-when hands the outcomes to the backend and checks them", function()
    -- Hand two outcomes to the backend
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
    }, backend)
    eq(result.output, "added cccccccc Backlog")
    eq(backend.opts.outcomes, { "A works", "B works" })

    -- Refuse a blank outcome, a missing one and eight of them
    eq(cmd_board.run("add", { "X", "--problem", "x", "--done-when", " " }, backend).code, 2)
    eq(cmd_board.run("add", { "X", "--done-when" }, backend).code, 2)
    local many = { "X", "--problem", "x" }
    for i = 1, 8 do
        many[#many + 1] = "--done-when"
        many[#many + 1] = "o" .. i
    end
    eq(cmd_board.run("add", many, backend).code, 2)

    -- Check a Ready card's outcomes for count and a deciding check
    local ready = {
        "X",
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
    }
    result = add_as_planner(ready, backend)
    eq(result.code, 2)
    ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
    ready[#ready + 1] = "--done-when"
    ready[#ready + 1] = "c"
    result = add_as_planner(ready, backend)
    eq(result.code, 2)
    ok(result.message:find("These outcomes lack one: c", 1, true), result.message)
    ready[#ready] = "c " .. board.CHECK_OPEN .. "dev test)"
    ready[table.find(ready, "a " .. board.JUDGEMENT)] = "a " .. board.CHECK_OPEN .. "dev test)"
    eq(add_as_planner(ready, backend).code, nil)

    -- Warn about a path in an outcome and still write
    result = cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "see src/a.lua",
    }, backend)
    eq(result.warnings, { "Card prose holds a path: src/a.lua. The write still went through." })
end)
