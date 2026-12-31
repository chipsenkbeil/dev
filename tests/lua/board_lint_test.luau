--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local json = require("@dev/json")
local core = require("@dev/board/core")
local lint = require("@dev/board/lint")
local review = require("@dev/board/review")

---The stable rule names the lint tests assert
local R = lint.RULE
local support = require("./support")

---Board column names the lint tests use
local NAME = support.COLUMN_NAME
---The name of the column that holds the Waiting stage
local WAITING = "Waiting"
---The stage Pomb gives the Waiting column
local WAITING_STAGE = "waiting"
---The kind of link that blocks a card
local BLOCKED_BY = core.LinkKind.BLOCKED_BY
---Review record revision the lint tests share
local REV = { commit = "abc123", change = "xyz" }
local V2 = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
}, "\n")
local V1 = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
    "",
    "## Done when",
    "- [ ] done",
}, "\n")

local function outcomes(ticked)
    local list = {}
    for i = 1, 3 do
        local ending = if i == 1 then board.JUDGEMENT else board.CHECK_OPEN .. "dev)"
        list[i] = { id = "o" .. i, name = `outcome {i} {ending}`, done = i <= ticked }
    end
    return list
end

local function card(n, column, fields)
    -- Build a valid card for the column
    local made = {
        id = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", n),
        name = "Card " .. n,
        column = column,
        done = column == NAME.DONE,
        size = "2 Pomodori",
        color = "green",
        labels = {},
        description = V2,
        claimant = "someone",
        checks = { "dev test" },
        outcomes = outcomes(column == NAME.DONE and 3 or 0),
    }

    -- Override the fields the caller names
    for key, value in pairs(fields or {}) do
        made[key] = value or nil
    end

    -- Hand back the finished card
    return made
end

local function backend(cards, held)
    -- Start a fake that records its reads
    held = held or {}
    local calls = {}
    local fake = { calls = calls, listed = {}, read = {} }

    -- Answer each read from the cards and the held data
    function fake:done_columns()
        return { NAME.DONE }
    end
    function fake:cards(opts)
        fake.listed[#fake.listed + 1] = if opts and opts.summary then "summary" else "full"
        return cards
    end
    function fake:card(id)
        for _, held_card in ipairs(cards) do
            if held_card.id == id then
                fake.read[#fake.read + 1] = id
                return held_card
            end
        end
        return nil, "No such card."
    end
    function fake:columns()
        return held.columns or {}
    end
    function fake:comments(id)
        calls[#calls + 1] = "comments"
        return held.comments and held.comments[id] or {}
    end
    function fake:links(id)
        calls[#calls + 1] = "links"
        return held.links and held.links[id] or {}
    end
    function fake:family(id)
        calls[#calls + 1] = "family"
        local total = held.children and held.children[id]
        local parent = held.parents and held.parents[id]
        return {
            parent = parent and { id = parent, name = "Epic" } or nil,
            children = total and { done = 0, total = total } or nil,
        }
    end

    -- Hand back the fake
    return fake
end

local function findings(output)
    local lines = {}
    for line in output:gmatch("[^\n]+") do
        local plain = line:gsub("%s+", " "):gsub("%[[%a%-]+%] ", "", 1)
        lines[#lines + 1] = plain
    end
    return lines
end

local function rule_names(output)
    local names = {}
    for name in output:gmatch("%[([%a%-]+)%]") do
        names[#names + 1] = name
    end
    return names
end

test("lint reports one line per rule a card breaks and exits 1", function()
    -- Build one card per rule a card can break
    local words = string.rep(" word", 400)
    local no_change = table.concat({
        "## Problem",
        "why",
        "",
        "## Out of scope",
        "none",
    }, "\n")
    local cards = {
        card(1, NAME.BACKLOG, { color = false }),
        card(2, NAME.BACKLOG, { description = no_change }),
        card(3, NAME.BACKLOG),
        card(4, NAME.READY, { checks = {} }),
        card(5, NAME.READY, { color = "red" }),
        card(6, NAME.BACKLOG, { description = V2 .. "\n" .. words }),
        card(7, NAME.READY, { labels = { "needs:human" } }),
        card(8, NAME.BLOCKED),
        card(9, NAME.PROGRESS, { claimant = false }),
        card(10, NAME.DONE, { outcomes = outcomes(2) }),
        card(11, NAME.DONE, { outcomes_unreadable = true, outcomes = {} }),
        card(12, NAME.BACKLOG, { labels = { "discarded" }, outcomes = {} }),
    }
    cards[3].outcomes = {}

    -- Lint the whole board
    local result = cmd_board.run("lint", {}, backend(cards))

    -- Expect one finding line per broken rule and a failing exit
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Backlog lacks a size",
        "00000002 Backlog lacks ## Change",
        "00000003 Backlog lacks Done when outcomes",
        "00000004 Ready no checks row",
        "00000005 Ready red card in Ready",
        "00000006 Backlog over 400 words (412)",
        "00000007 Ready needs:human outside Blocked and Icebox",
        "00000007 Ready needs:human with no open question, ask with dev board ask",
        "00000008 Blocked blocked with no question or blocked note and no blocker",
        "00000009 In Progress in progress with no claimant",
        "00000011 Done outcomes unreadable",
        "00000012 Backlog lacks Done when outcomes",
    })

    -- Expect each finding to print the stable name of its rule
    eq(rule_names(result.output), {
        R.SIZE,
        R.PLAN,
        R.PLAN,
        R.CHECKS_ROW,
        R.RED_READY,
        R.WORDS,
        R.HUMAN_COLUMN,
        R.HUMAN_NO_QUESTION,
        R.BLOCKED_NO_REASON,
        R.NO_CLAIMANT,
        R.OUTCOMES_UNREADABLE,
        R.PLAN,
    })
end)

test("lint open skips done cards and a named card", function()
    -- Build an open card with no size and a Done card with an unticked outcome
    local cards = {
        card(1, NAME.BACKLOG, { color = false }),
        card(2, NAME.DONE, { outcomes = outcomes(2) }),
    }

    -- Leave the Done card out under --open
    eq(findings(cmd_board.run("lint", { "--open" }, backend(cards)).output), {
        "00000001 Backlog lacks a size",
    })

    -- Hold both cards under --strict
    eq(findings(cmd_board.run("lint", { "--strict" }, backend(cards)).output), {
        "00000001 Backlog lacks a size",
        "00000002 Done 1 of 3 outcomes unticked",
    })

    -- Lint the named Done card alone even under --open
    eq(
        findings(cmd_board.run("lint", { "--open", "--strict", "00000002" }, backend(cards)).output),
        { "00000002 Done 1 of 3 outcomes unticked" }
    )
end)

test("lint flags an empty Change or Out of scope and a Change: line under Problem", function()
    -- Write the descriptions that break the Change and Out of scope rules
    local empty_change = table.concat({
        "## Problem",
        "why",
        "",
        "## Change",
        "",
        "## Out of scope",
        "none",
    }, "\n")
    local line_in_problem = table.concat({
        "## Problem",
        "why",
        "Change: rewrite it",
        "",
        "## Change",
        "x",
        "",
        "## Out of scope",
        "n",
    }, "\n")
    local scope_in_problem = table.concat({
        "## Problem",
        "why",
        "Out of scope: docs",
        "",
        "## Change",
        "x",
        "",
        "## Out of scope",
        "n",
    }, "\n")

    -- Spread them over open cards and one Done card
    local cards = {
        card(1, NAME.BACKLOG, { description = empty_change, outcomes = outcomes(0) }),
        card(2, NAME.READY, { description = line_in_problem, outcomes = outcomes(0) }),
        card(3, NAME.ICEBOX, { description = empty_change, outcomes = {} }),
        card(4, NAME.BACKLOG, { description = scope_in_problem, outcomes = outcomes(0) }),
        card(5, NAME.DONE, { description = empty_change }),
    }

    -- Flag the open cards by default
    local result = cmd_board.run("lint", {}, backend(cards))
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Backlog lacks " .. board.TEXT_UNDER .. "Change",
        "00000002 Ready lacks " .. board.MISPLACED,
        "00000004 Backlog lacks " .. board.MISPLACED,
    })

    -- Flag the Done card only under --strict
    result = cmd_board.run("lint", { "--strict" }, backend({ cards[5] }))
    eq(findings(result.output), { "00000005 Done lacks " .. board.TEXT_UNDER .. "Change" })
end)

test("lint holds an epic to 1 to 3 outcomes and to its children", function()
    -- Build cards with too few and too many outcomes
    local cards = {
        card(1, NAME.BACKLOG, { outcomes = {} }),
        card(2, NAME.DONE, { outcomes = {} }),
        card(3, NAME.DONE, { outcomes = {} }),
        card(4, NAME.BACKLOG, { outcomes = {} }),
        card(5, NAME.BACKLOG, {
            outcomes = {
                { id = "o1", name = "a" },
                { id = "o2", name = "b" },
                { id = "o3", name = "c" },
                { id = "o4", name = "d" },
            },
        }),
        card(6, NAME.BACKLOG, { outcomes = outcomes(2) }),
    }

    -- Give most cards children and leave one child of the second card open
    local held = {
        children = {
            [cards[1].id] = 2,
            [cards[2].id] = 2,
            [cards[3].id] = 0,
            [cards[5].id] = 2,
            [cards[6].id] = 2,
        },
    }
    local fake = backend(cards, held)
    function fake:family(id)
        local total = held.children[id]
        if id == cards[2].id then
            return { children = { done = 1, total = total } }
        end
        return { children = total and total > 0 and { done = total, total = total } or nil }
    end

    -- Lint strictly and expect the epic findings
    local result = cmd_board.run("lint", { "--strict" }, fake)
    eq(findings(result.output), {
        "00000002 Done 1 of 2 children open",
        "00000003 Done lacks Done when outcomes",
        "00000004 Backlog lacks Done when outcomes",
        "00000005 Backlog lacks 1 to 3 Done when outcomes for an epic, not 4",
    })
end)

test("lint refuses a childless epic with 4 outcomes through a fake that sets epic", function()
    -- Build a card with four outcomes
    local cards = {
        card(1, NAME.BACKLOG, {
            outcomes = {
                { id = "o1", name = "a" },
                { id = "o2", name = "b" },
                { id = "o3", name = "c" },
                { id = "o4", name = "d" },
            },
        }),
    }

    -- Make the backend call the card an epic
    local fake = backend(cards)
    function fake:family()
        return { epic = true }
    end

    -- Expect the epic outcome limit to apply
    eq(findings(cmd_board.run("lint", {}, fake).output), {
        "00000001 Backlog lacks 1 to 3 Done when outcomes for an epic, not 4",
    })
end)

test("lint lets a Done epic with every child Done close without outcomes", function()
    -- Build a Done card with no outcomes and two children
    local cards = { card(1, NAME.DONE, { outcomes = {} }) }
    local held = { children = { [cards[1].id] = 2 } }

    -- Report every child as Done
    local fake = backend(cards, held)
    function fake:family(id)
        return { children = { done = 2, total = held.children[id] } }
    end

    -- Expect no findings
    local result = cmd_board.run("lint", {}, fake)
    eq(result.output, "No findings.")
end)

test("strict lint leaves an unsized Done epic with every child Done alone", function()
    -- Build an unsized, section-less Done epic whose children are all Done
    local cards = { card(1, NAME.DONE, { color = false, description = "loose", outcomes = {} }) }
    local fake = backend(cards, { children = { [cards[1].id] = 2 } })
    function fake:family()
        return { children = { done = 2, total = 2 } }
    end

    -- Expect no findings
    local result = cmd_board.run("lint", { "--strict" }, fake)
    eq(findings(result.output), { "No findings." })
end)

test("strict lint still reports an unsized Done epic with an open child", function()
    -- Build the same epic with one child still open
    local cards = { card(1, NAME.DONE, { color = false, description = "loose", outcomes = {} }) }
    local fake = backend(cards, { children = { [cards[1].id] = 2 } })
    function fake:family()
        return { children = { done = 1, total = 2 } }
    end

    -- Expect the missing size among the findings
    local result = cmd_board.run("lint", { "--strict" }, fake)
    local reported = findings(result.output)
    ok(table.concat(reported, "\n"):find("lacks a size", 1, true), result.output)
end)

test("lint leaves a Done epic with every child Done and four outcomes alone", function()
    -- Build a Done card with four ticked outcomes and two children
    local cards = {
        card(1, NAME.DONE, {
            outcomes = {
                { id = "o1", name = "a", done = true },
                { id = "o2", name = "b", done = true },
                { id = "o3", name = "c", done = true },
                { id = "o4", name = "d", done = true },
            },
        }),
    }
    local held = { children = { [cards[1].id] = 2 } }

    -- Report every child as Done
    local fake = backend(cards, held)
    function fake:family(id)
        return { children = { done = 2, total = held.children[id] } }
    end

    -- Expect no findings
    local result = cmd_board.run("lint", {}, fake)
    eq(findings(result.output), { "No findings." })
end)

test("lint gives an epic no claimant exemption", function()
    -- Build two unclaimed In Progress cards
    local cards = {
        card(1, NAME.PROGRESS, { claimant = false, outcomes = outcomes(2) }),
        card(2, NAME.PROGRESS, { claimant = false, outcomes = outcomes(3) }),
    }

    -- Give the first card children
    local fake = backend(cards, { children = { [cards[1].id] = 2 } })

    -- Expect both cards flagged
    eq(findings(cmd_board.run("lint", {}, fake).output), {
        "00000001 In Progress in progress with no claimant",
        "00000002 In Progress in progress with no claimant",
    })
end)

test("lint passes an In Progress run card with no claimant", function()
    local cards = {
        card(1, NAME.PROGRESS, { claimant = false, labels = { board.RUN } }),
        card(2, NAME.PROGRESS, { claimant = false }),
    }
    local result = cmd_board.run("lint", {}, backend(cards))
    eq(findings(result.output), { "00000002 In Progress in progress with no claimant" })
end)

test("lint asks a card without children for a checks row and an epic for none", function()
    -- Build two In Progress cards with no checks row
    local cards = {
        card(1, NAME.PROGRESS, { outcomes = outcomes(2), checks = {} }),
        card(2, NAME.PROGRESS, { outcomes = outcomes(3), checks = {} }),
    }

    -- Give the first card children
    local fake = backend(cards, { children = { [cards[1].id] = 2 } })

    -- Expect only the card without children flagged
    eq(findings(cmd_board.run("lint", {}, fake).output), { "00000002 In Progress no checks row" })
end)

test("lint asks a Verify card and a Release card for a checks row", function()
    -- Build Verify and Release cards with and without a checks row
    local cards = {
        card(1, NAME.VERIFY, { outcomes = outcomes(3), checks = {} }),
        card(2, NAME.RELEASE, { outcomes = outcomes(3), checks = {} }),
        card(3, NAME.VERIFY, { outcomes = outcomes(3) }),
    }
    local fake = backend(cards)

    -- Expect the two cards with no row flagged
    eq(
        findings(cmd_board.run("lint", {}, fake).output),
        { "00000001 Verify no checks row", "00000002 Release no checks row" }
    )
end)

local REQUIRED_CONFIG = table.concat({
    "[board.lint]",
    'required = ["dev --remote lint", "dev --remote test"]',
    "",
}, "\n")

local function required_board(cards, config)
    local fake = backend(cards, { children = { [cards[3].id] = 2 } })
    fake.root = support.sandbox({ [".dev/config.toml"] = config }, {})
    return fake
end

local function required_cards()
    return {
        card(1, NAME.READY, { outcomes = outcomes(3), checks = { "dev --remote lint" } }),
        card(2, NAME.PROGRESS, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" },
        }),
        card(3, NAME.REVIEW, { outcomes = outcomes(3), checks = { "dev --remote lint" } }),
        card(4, NAME.BACKLOG, { outcomes = outcomes(3), checks = {} }),
        card(5, NAME.REVIEW, { outcomes = outcomes(3), checks = { "dev test" } }),
    }
end

test("lint reports an open card missing a required row", function()
    local result = cmd_board.run("lint", {}, required_board(required_cards(), REQUIRED_CONFIG))
    eq(findings(result.output), {
        "00000001 Ready checks lack the required row: dev --remote test",
        "00000005 Review checks lack the required row: dev --remote lint",
        "00000005 Review checks lack the required row: dev --remote test",
    })
    eq(rule_names(result.output), { R.REQUIRED_ROWS, R.REQUIRED_ROWS, R.REQUIRED_ROWS })
    eq(result.code, 1)
end)

test("lint skips a no-change card and still flags an unlabelled one", function()
    -- Add a no-change card and an unlabelled twin to the required cards
    local cards = required_cards()
    cards[#cards + 1] = card(6, NAME.READY, {
        outcomes = outcomes(3),
        checks = { "dev --remote lint" },
        labels = { board.NO_CHANGE },
    })
    cards[#cards + 1] =
        card(7, NAME.READY, { outcomes = outcomes(3), checks = { "dev --remote lint" } })

    -- Lint under the required config
    local result = cmd_board.run("lint", {}, required_board(cards, REQUIRED_CONFIG))

    -- Expect the unlabelled card flagged and the no-change card passed
    eq(findings(result.output), {
        "00000001 Ready checks lack the required row: dev --remote test",
        "00000005 Review checks lack the required row: dev --remote lint",
        "00000005 Review checks lack the required row: dev --remote test",
        "00000007 Ready checks lack the required row: dev --remote test",
    })
end)

test("lint without a required list keeps today's findings", function()
    local result = cmd_board.run("lint", {}, required_board(required_cards(), ""))
    eq(result.output, "No findings.")
    eq(result.code, nil)
end)

test("lint refuses a required setting that is not a list of commands", function()
    -- Configure a required setting that is a string
    local config = table.concat({
        "[board.lint]",
        'required = "dev test"',
        "",
    }, "\n")
    local fake = required_board(required_cards(), config)

    -- Lint and expect a refusal
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)

    -- Name the setting in the message
    eq(result.message, "The `required` setting of `[board.lint]` must be a list of commands.")
end)

local BARE_CONFIG = table.concat({
    "[board.lint]",
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

local function bare_cards()
    return {
        card(1, NAME.READY, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" },
        }),
        card(2, NAME.PROGRESS, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint", "dev --remote test" },
        }),
        card(3, NAME.REVIEW, { outcomes = outcomes(3), checks = { "dev --remote lint" } }),
        card(4, NAME.BACKLOG, { outcomes = outcomes(3), checks = {} }),
        card(5, NAME.REVIEW, { outcomes = outcomes(3), checks = { "dev --remote lint" } }),
    }
end

test("lint reports an open card missing a bare row", function()
    local result = cmd_board.run("lint", {}, required_board(bare_cards(), BARE_CONFIG))
    eq(findings(result.output), {
        "00000001 Ready checks lack the bare row: dev --remote test",
        "00000005 Review checks lack the bare row: dev --remote test",
    })
    eq(result.code, 1)
end)

local PLANNING_CONFIG = table.concat({
    "[board.lint]",
    'required = ["dev --remote lint", "dev --remote test"]',
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

local function backlog_cards()
    return {
        card(1, NAME.BACKLOG, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" },
        }),
        card(2, NAME.BACKLOG, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint", "dev --remote test" },
        }),
        card(3, NAME.BACKLOG, { outcomes = outcomes(3), checks = {} }),
        card(4, NAME.BACKLOG, {
            outcomes = outcomes(3),
            checks = { "dev --remote lint" },
            labels = { board.NO_CHANGE },
        }),
        card(5, NAME.BACKLOG, { outcomes = outcomes(3), checks = { "dev --remote lint" } }),
    }
end

test("lint holds a Backlog card with checks to the bare and required rows", function()
    -- Lint a Backlog board under both settings
    local cards = backlog_cards()
    local fake = backend(cards)
    fake.root = support.sandbox({ [".dev/config.toml"] = PLANNING_CONFIG }, {})
    local result = cmd_board.run("lint", {}, fake)

    -- Expect a named test row to meet the required rows but not the bare row
    eq(findings(result.output), {
        "00000001 Backlog checks lack the bare row: dev --remote test",
        "00000004 Backlog checks lack the bare row: dev --remote test",
        "00000005 Backlog checks lack the required row: dev --remote test",
        "00000005 Backlog checks lack the bare row: dev --remote test",
    })
    eq(result.code, 1)
end)

local function bare_beside_other_rule()
    local cards = {
        card(1, NAME.READY, { outcomes = outcomes(3), checks = { "dev --remote test" } }),
        card(2, NAME.PROGRESS, {
            outcomes = outcomes(3),
            checks = { "dev --remote test" },
            claimant = false,
        }),
        card(3, NAME.READY, { outcomes = outcomes(3), checks = { "dev --remote test" } }),
    }
    return required_board(cards, BARE_CONFIG)
end

test("lint --rule passes a bare-rows run beside a card that breaks another rule", function()
    -- Run the whole board and see the other rule fail it
    local whole = cmd_board.run("lint", { "--open" }, bare_beside_other_rule())
    eq(whole.code, 1)
    eq(findings(whole.output), { "00000002 In Progress in progress with no claimant" })

    -- Filter to the bare-rows rule and expect a clean exit
    local filtered = { "--open", "--rule", R.BARE_ROWS }
    local result = cmd_board.run("lint", filtered, bare_beside_other_rule())
    eq(result.output, "No findings.")
    eq(result.code, nil)
end)

test("lint --rule keeps only the named rules and exits on them", function()
    -- Build a card that lacks the bare row beside one with no claimant
    local cards = bare_cards()
    cards[2].claimant = false
    local fake = required_board(cards, BARE_CONFIG)

    -- Name one rule and expect its findings alone
    local result = cmd_board.run("lint", { "--rule", R.BARE_ROWS }, fake)
    eq(result.code, 1)
    eq(rule_names(result.output), { R.BARE_ROWS, R.BARE_ROWS })

    -- Name two rules and expect both
    result = cmd_board.run("lint", { "--rule", R.NO_CLAIMANT, "--rule", R.BARE_ROWS }, fake)
    eq(result.code, 1)
    eq(rule_names(result.output), { R.BARE_ROWS, R.NO_CLAIMANT, R.BARE_ROWS })

    -- Combine a card with a rule and expect that card's findings of the rule
    result = cmd_board.run("lint", { "00000005", "--rule", R.BARE_ROWS }, fake)
    eq(findings(result.output), { "00000005 Review checks lack the bare row: dev --remote test" })
    result = cmd_board.run("lint", { "00000002", "--rule", R.BARE_ROWS }, fake)
    eq(result.output, "No findings.")
end)

test("lint --rule exits 0 when the named rule's only findings belong to the owner", function()
    -- Build a needs:human card whose missing section only the owner fixes
    local problem_only = table.concat({ "## Problem", "why" }, "\n")
    local cards = {
        card(1, NAME.BLOCKED, { labels = { "needs:human" }, description = problem_only }),
    }
    local held = { comments = { [cards[1].id] = { { kind = "question", body = "which?" } } } }

    -- Expect the finding listed with the owner mark and a clean exit
    local result = cmd_board.run("lint", { "--rule", R.PLAN }, backend(cards, held))
    eq(result.code, nil)
    eq(rule_names(result.output), { R.PLAN, R.PLAN })
end)

test("lint --rule refuses an unknown name and lists the rule names", function()
    local result = cmd_board.run("lint", { "--rule", R.BARE_ROWS, "--rule", "nope" }, backend({}))
    eq(result.code, 2)
    ok(result.message:find("No lint rule is named nope.", 1, true), result.message)
    for _, name in ipairs(lint.names()) do
        ok(result.message:find(name, 1, true), result.message)
    end
end)

test("lint without a bare_rows list keeps today's findings", function()
    local result = cmd_board.run("lint", {}, required_board(bare_cards(), ""))
    eq(result.output, "No findings.")
    eq(result.code, nil)
end)

test("lint refuses a bare_rows setting that is not a list of commands", function()
    -- Configure a bare_rows setting that is a string
    local config = table.concat({
        "[board.lint]",
        'bare_rows = "dev test"',
        "",
    }, "\n")
    local fake = required_board(bare_cards(), config)

    -- Lint and expect a refusal
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)

    -- Name the setting in the message
    eq(result.message, "The `bare_rows` setting of `[board.lint]` must be a list of commands.")
end)

test("lint flags an outcome that names no deciding check in Ready and In Progress", function()
    -- Write one outcome that names a check and one that does not
    local named = { { id = "o1", name = "x " .. board.CHECK_OPEN .. "test)", done = false } }
    local bare = { { id = "o1", name = "bare", done = false } }

    -- Spread them over Ready, In Progress and Backlog cards
    local cards = {
        card(1, NAME.READY, { outcomes = bare, claimant = false }),
        card(2, NAME.READY, { outcomes = named, claimant = false }),
        card(3, NAME.PROGRESS, { outcomes = bare }),
        card(4, NAME.BACKLOG, { outcomes = bare }),
    }

    -- Expect only the Ready and In Progress bare outcomes flagged
    local output = cmd_board.run("lint", {}, backend(cards)).output
    eq(findings(output), {
        "00000001 " .. NAME.READY .. " outcome names no deciding check: bare",
        "00000003 " .. NAME.PROGRESS .. " outcome names no deciding check: bare",
    })
    eq(rule_names(output), { R.OUTCOME_CHECK, R.OUTCOME_CHECK })
end)

local function judged(count)
    local list = {}
    for i = 1, count do
        list[i] = { id = "o" .. i, name = `judged {i} {board.JUDGEMENT}`, done = false }
    end
    return list
end

test("lint flags a Ready card with two judged outcomes", function()
    -- Put two judged outcomes on a Ready card
    local cards = { card(1, NAME.READY, { outcomes = judged(2), claimant = false }) }

    -- Expect one finding that counts and names both
    local output = cmd_board.run("lint", {}, backend(cards)).output
    local ending = board.JUDGEMENT
    eq(findings(output), {
        `00000001 {NAME.READY} 2 outcomes end in {ending}: judged 1 {ending}, judged 2 {ending}`,
    })
    eq(rule_names(output), { R.JUDGED_OUTCOMES })
end)

test("lint skips judged outcomes where the take refusal does not apply", function()
    -- Build an epic, a card with children, an unreadable card and cards in other columns
    local cards = {
        card(1, NAME.READY, { outcomes = judged(2), claimant = false, kind = "epic" }),
        card(2, NAME.READY, { outcomes = judged(2), claimant = false }),
        card(3, NAME.READY, { outcomes = judged(2), claimant = false, outcomes_unreadable = true }),
        card(4, NAME.REVIEW, { outcomes = judged(2) }),
        card(5, NAME.BACKLOG, { outcomes = judged(2) }),
    }
    local held = { children = { [cards[2].id] = 2 } }

    -- Expect no judged-outcomes finding
    local output = cmd_board.run("lint", {}, backend(cards, held)).output
    for _, name in ipairs(rule_names(output)) do
        ok(name ~= R.JUDGED_OUTCOMES, output)
    end
end)

test("lint flags an In Progress card with two judged outcomes", function()
    -- Spread one and two judged outcomes over In Progress cards
    local cards = {
        card(1, NAME.PROGRESS, { outcomes = judged(2) }),
        card(2, NAME.PROGRESS, { outcomes = judged(1) }),
    }

    -- Expect only the card with two flagged
    local output = cmd_board.run("lint", {}, backend(cards)).output
    eq(rule_names(output), { R.JUDGED_OUTCOMES })
    eq(#findings(output), 1)
    ok(findings(output)[1]:find("00000001", 1, true), output)
end)

test("lint skips judged outcomes on an exempt card", function()
    -- Give each exempt label a card with two judged outcomes
    local cards = {
        card(
            1,
            NAME.READY,
            { outcomes = judged(2), claimant = false, labels = { board.NO_CHANGE } }
        ),
        card(
            2,
            NAME.READY,
            { outcomes = judged(2), claimant = false, labels = { board.TRUNK_BLOCKER } }
        ),
        card(3, NAME.PROGRESS, { outcomes = judged(2), labels = { board.RUN } }),
    }

    -- Expect no judged-outcomes finding
    local output = cmd_board.run("lint", {}, backend(cards)).output
    for _, name in ipairs(rule_names(output)) do
        ok(name ~= R.JUDGED_OUTCOMES, output)
    end
end)

test("lint reports judged outcomes for one card and by rule", function()
    -- Build a flagged card beside a clean one
    local cards = {
        card(1, NAME.READY, { outcomes = judged(3), claimant = false }),
        card(2, NAME.READY, { outcomes = judged(1), claimant = false }),
    }

    -- Name the flagged card and expect its finding
    local one = cmd_board.run("lint", { "00000001" }, backend(cards))
    eq(rule_names(one.output), { R.JUDGED_OUTCOMES })
    eq(one.code, 1)

    -- Name the clean card and expect none
    eq(cmd_board.run("lint", { "00000002" }, backend(cards)).output, "No findings.")

    -- Select the rule and expect the same finding with its exit
    local by_rule = cmd_board.run("lint", { "--rule", R.JUDGED_OUTCOMES }, backend(cards))
    eq(rule_names(by_rule.output), { R.JUDGED_OUTCOMES })
    eq(by_rule.code, 1)
end)

test("lint flags an outcome that requires the change on main", function()
    -- Write outcomes that wait for the change to reach main
    local on_main = { { id = "o1", name = "The change is on main", done = false } }
    local after = { { id = "o1", name = "It works after land", done = false } }

    -- Put each on a Backlog card
    local cards = {
        card(1, NAME.BACKLOG, { outcomes = on_main }),
        card(2, NAME.BACKLOG, { outcomes = after }),
    }

    -- Expect both flagged
    local output = cmd_board.run("lint", {}, backend(cards)).output
    eq(findings(output), {
        "00000001 "
            .. NAME.BACKLOG
            .. " outcome requires the change on main: The change is on main",
        "00000002 " .. NAME.BACKLOG .. " outcome requires the change on main: It works after land",
    })
    eq(rule_names(output), { R.OUTCOME_ON_MAIN, R.OUTCOME_ON_MAIN })
end)

test("lint passes an outcome that does not wait for land", function()
    -- Write a plain outcome and a ticked on-main outcome
    local plain = { { id = "o1", name = "The change is reviewed", done = false } }
    local ticked = { { id = "o1", name = "The change is on main", done = true } }

    -- Put them on open and Done cards
    local cards = {
        card(1, NAME.BACKLOG, { outcomes = plain }),
        card(2, NAME.BACKLOG, { outcomes = ticked }),
        card(3, NAME.DONE, { outcomes = ticked }),
    }

    -- Expect no findings
    eq(findings(cmd_board.run("lint", {}, backend(cards)).output), { "No findings." })
end)

test("lint reports a Done card with an unticked on-main outcome only as unticked", function()
    -- Build a Done card with an unticked on-main outcome
    local open = { { id = "o1", name = "The change is on main", done = false } }
    local cards = { card(1, NAME.DONE, { outcomes = open }) }

    -- Expect the unticked finding alone
    eq(
        findings(cmd_board.run("lint", { "--strict" }, backend(cards)).output),
        { "00000001 Done 1 of 1 outcomes unticked" }
    )
end)

test("lint flags a Done card with outcomes and an open child", function()
    local fake = backend({ card(1, NAME.DONE) })
    function fake:family()
        return { children = { done = 1, total = 2 } }
    end
    local output = cmd_board.run("lint", {}, fake).output
    eq(findings(output), { "00000001 Done 1 of 2 children open" })
    eq(rule_names(output), { R.CHILDREN_OPEN })
end)

test("lint fails when the children of a card cannot be read", function()
    -- Make the family read fail
    local fake = backend({ card(1, NAME.DONE) })
    function fake:family()
        return nil, "Pomb is down."
    end

    -- Lint and expect a failure
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)

    -- Name the card and the cause
    ok(
        result.message:find("Could not read the family of 00000001-", 1, true)
            and result.message:find("aaaaaaaaaaaa. Pomb is down.", 1, true),
        result.message
    )
end)

test("lint reports a card with a v1 checklist and no outcomes as lacking them", function()
    -- Build a card with a v1 checklist and no outcomes
    local cards = { card(1, NAME.BACKLOG, { description = V1, outcomes = {} }) }

    -- Lint it
    local result = cmd_board.run("lint", {}, backend(cards))

    -- Expect the missing outcomes flagged
    eq(result.code, 1)
    eq(findings(result.output), { "00000001 Backlog lacks Done when outcomes" })
end)

test("lint passes a clean board with exit 0 and no code", function()
    -- Build cards that look broken but are exempt
    local cards = {
        card(1, NAME.ICEBOX, { description = false, color = false, outcomes = {} }),
        card(2, NAME.DONE),
        card(3, NAME.DONE, { labels = { "discarded" }, outcomes = outcomes(0) }),
        card(4, NAME.DONE, { description = false, claimant = false }),
        card(5, NAME.BLOCKED, { labels = { "needs:human" } }),
        card(6, NAME.BLOCKED),
        card(7, NAME.PROGRESS),
        card(8, NAME.READY, { checks = { "dev test" } }),
        card(9, NAME.ICEBOX, { labels = { "needs:human" } }),
    }

    -- Hold the question, the blocker and the children that exempt them
    local held = {
        comments = {
            [cards[5].id] = { { kind = "question", body = "which?" } },
            [cards[9].id] = { { kind = "question", body = "which?" } },
        },
        links = { [cards[6].id] = { { kind = "blocked_by", id = cards[8].id } } },
        children = { [cards[7].id] = 2 },
    }

    -- Expect a clean exit with no message
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.output, "No findings.")
    eq(result.code, nil)
    eq(result.message, nil)
end)

test("lint reads links only for a Blocked card and writes nothing", function()
    -- Build one card per column that lint reads differently
    local cards = {
        card(1, NAME.READY),
        card(2, NAME.BLOCKED),
        card(3, NAME.PROGRESS, { claimant = false }),
        card(4, NAME.PROGRESS),
    }
    local fake = backend(cards, { children = {} })

    -- Lint the board
    cmd_board.run("lint", {}, fake)

    -- Expect each card's comments read once and links read for the Blocked card alone
    eq(fake.calls, {
        "family",
        "comments",
        "family",
        "comments",
        "links",
        "family",
        "comments",
        "family",
        "comments",
    })
end)

test("lint refuses a second card and an unknown flag", function()
    eq(cmd_board.run("lint", { "00000001", "00000002" }, backend({})).code, 2)
    eq(cmd_board.run("lint", { "--loud" }, backend({})).code, 2)
end)

test("lint with a card reports only that card", function()
    -- Build two cards with no checks row around a clean one
    local cards = {
        card(1, NAME.READY, { checks = {} }),
        card(2, NAME.READY),
        card(3, NAME.READY, { checks = {} }),
    }

    -- Lint the clean card and expect no findings
    local result = cmd_board.run("lint", { "00000002" }, backend(cards))
    eq(result.output, "No findings.")
    eq(result.code, nil)

    -- Lint a broken card and expect its finding alone
    result = cmd_board.run("lint", { "00000003", "--strict" }, backend(cards))
    eq(result.code, 1)
    eq(findings(result.output), { "00000003 " .. NAME.READY .. " no checks row" })
end)

test("lint with a card word reads no export", function()
    -- Build a Blocked card whose only blocker is a Done card
    local done = card(2, NAME.DONE)
    local cards = { card(1, NAME.BLOCKED), done, card(3, NAME.READY, { checks = {} }) }
    local held = {
        comments = { [cards[1].id] = { { kind = "blocked", body = "stuck" } } },
        links = { [cards[1].id] = { { kind = BLOCKED_BY, id = done.id } } },
    }
    local fake = backend(cards, held)

    -- Lint that card alone
    local result = cmd_board.run("lint", { "00000001" }, fake)

    -- Expect the blocker judged from its own read, and the full list never asked for
    eq(findings(result.output), {
        "00000001 Blocked blocked with no needs label and no open blocker",
    })
    eq(fake.listed, { "summary" })
    eq(fake.read, { cards[1].id, done.id })
end)

test("lint with a card that matches none fails", function()
    local result = cmd_board.run("lint", { "00000009" }, backend({ card(1, NAME.READY) }))
    eq(result.code, 1)
    ok(result.message:find("No card starts with", 1, true), result.message)
end)

test("lint fails when a card's comments cannot be read", function()
    -- Make the comments read fail
    local fake = backend({ card(1, NAME.BLOCKED) })
    function fake:comments()
        return nil, "Pomb is down."
    end

    -- Lint and expect a failure
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)

    -- Name the card and the cause
    ok(
        result.message:find("Could not read the comments of 00000001-", 1, true)
            and result.message:find("aaaaaaaaaaaa. Pomb is down.", 1, true),
        result.message
    )
end)

test("lint fails when the comments of a Done card cannot be read", function()
    -- Make the comments read fail
    local fake = backend({ card(1, NAME.DONE) })
    function fake:comments()
        return nil, "Pomb is down."
    end

    -- Lint and expect a failure
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)

    -- Name the card and the cause
    ok(
        result.message:find("Could not read the comments of 00000001-", 1, true)
            and result.message:find("aaaaaaaaaaaa. Pomb is down.", 1, true),
        result.message
    )
end)

local function local_board(config)
    -- Make a sandbox repo and a home for its board
    local root = support.sandbox({ [".dev/config.toml"] = config }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    local env = { HOME = home, XDG_STATE_HOME = home .. "/state", CLAUDE_SESSION_ID = "one" }
    local function dev(args)
        return support.dev(root, args, { env = env })
    end

    -- Create the board without its turn card
    local out, code = dev({ "board", "init" })
    eq(code, 0, out)
    support.drop_turn_card(support.board_file(home, "mine"))

    -- Hand back the runner and the board file
    return dev, support.board_file(home, "mine")
end

local LOCAL = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
}, "\n")

local function bare_done_card(dev, path)
    -- Add a card
    local out, code = dev({
        "board",
        "add",
        "Card",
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
    })
    eq(code, 0, out)

    -- Discard it into Done
    local id = assert(out:match("added (%x+)"), out)
    out, code = dev({ "board", "discard", id })
    eq(code, 0, out)

    -- Strip its description in the board file
    local doc = assert(json.decode(assert(fs.read(path))))
    doc.cards[1].description = ""
    assert(fs.write(path, assert(json.encode(doc))))
end

test("dev board lint exits 1 on a bad local board and 0 on a clean one", function()
    -- Lint a fresh board
    local dev = local_board(LOCAL)
    local out, code = dev({ "board", "lint" })
    eq(code, 0, out)
    eq(out, "No findings.\n")

    -- Add a card with an overlong problem
    out, code = dev({
        "board",
        "add",
        "Long",
        "--column",
        "backlog",
        "--size",
        "1",
        "--problem",
        string.rep("word ", 401),
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--done-when",
        "ok",
    })
    eq(code, 0, out)

    -- Expect the lint to fail on the long card
    out, code = dev({ "board", "lint" })
    eq(code, 1, out)
    ok(out:find("Backlog +%[words%] +over 400 words"), out)
end)

test("strict holds a Done card to the v3 sections, by flag and by the config", function()
    -- Pass a bare Done card by default
    local dev, path = local_board(LOCAL)
    bare_done_card(dev, path)
    local out, code = dev({ "board", "lint" })
    eq(code, 0, out)

    -- Fail it under the --strict flag
    out, code = dev({ "board", "lint", "--strict" })
    eq(code, 1, out)
    ok(out:find("Done +%[plan%] +lacks ## Problem"), out)

    -- Fail it under the strict config alone
    local strict = table.concat({
        "",
        "[board.lint]",
        "strict = true",
        "",
    }, "\n")
    dev, path = local_board(LOCAL .. strict)
    bare_done_card(dev, path)
    out, code = dev({ "board", "lint" })
    eq(code, 1, out)
    ok(out:find("Done +%[plan%] +lacks ## Change"), out)
end)

test("lint holds a Done card to its outcomes only under strict", function()
    -- Build Done cards with unticked, missing and discarded outcomes
    local cards = {
        card(1, NAME.DONE, { outcomes = outcomes(1) }),
        card(2, NAME.DONE, { outcomes = {} }),
        card(3, NAME.DONE, { labels = { "discarded" }, outcomes = outcomes(0) }),
    }

    -- Pass them all by default
    local result = cmd_board.run("lint", {}, backend(cards))
    eq(result.output, "No findings.")
    eq(result.code, nil)

    -- Flag the first two under --strict
    result = cmd_board.run("lint", { "--strict" }, backend(cards))
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Done 2 of 3 outcomes unticked",
        "00000002 Done lacks Done when outcomes",
    })
    eq(rule_names(result.output), { R.OUTCOMES_UNTICKED, R.PLAN })
end)

test("a strict setting that is not a boolean is refused", function()
    -- Configure a strict setting that is a string
    local strict = table.concat({
        "",
        "[board.lint]",
        'strict = "yes"',
        "",
    }, "\n")
    local dev = local_board(LOCAL .. strict)

    -- Lint and expect a refusal
    local out, code = dev({ "board", "lint" })
    eq(code, 1, out)

    -- Name the setting in the message
    ok(out:find("The `strict` setting of `[board.lint]` must be true or false.", 1, true), out)
end)

test("strict adds the sections to a Done card and a discarded one, and nothing else", function()
    -- Build Done, discarded and Icebox cards with no description
    local cards = {
        card(1, NAME.DONE, { description = false }),
        card(2, NAME.DONE, { description = false, labels = { "discarded" }, outcomes = {} }),
        card(3, NAME.ICEBOX, { description = false }),
    }

    -- Pass them all by default
    eq(cmd_board.run("lint", {}, backend(cards)).output, "No findings.")

    -- Flag the Done and discarded cards under --strict
    local result = cmd_board.run("lint", { "--strict" }, backend(cards))
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Done lacks ## Problem",
        "00000001 Done lacks ## Change",
        "00000001 Done lacks ## Out of scope",
        "00000002 Done lacks ## Problem",
        "00000002 Done lacks ## Change",
        "00000002 Done lacks ## Out of scope",
    })
end)

test("lint marks a finding only the owner can fix and exits 0 when only those are left", function()
    -- Build owner cards, one asked about and one missing sections
    local problem_only = table.concat({
        "## Problem",
        "why",
    }, "\n")
    local cards = {
        card(1, NAME.BLOCKED, { labels = { "needs:human" }, description = problem_only }),
        card(2, NAME.ICEBOX, { labels = { "needs:human" } }),
        card(3, NAME.BACKLOG),
    }
    local ask = { { kind = "question", body = "which?" } }
    local held = { comments = { [cards[1].id] = ask, [cards[2].id] = ask } }

    -- Mark the owner findings and keep the exit clean
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, nil)
    eq(findings(result.output), {
        "00000001 Blocked lacks ## Change (owner)",
        "00000001 Blocked lacks ## Out of scope (owner)",
    })

    -- Keep the exit clean under --strict
    result = cmd_board.run("lint", { "--strict" }, backend(cards, held))
    eq(result.code, nil)
end)

test("lint exits 1 for a missing size or a misplaced label on a needs:human card", function()
    -- Build an unsized Blocked card and a Ready card that carries the label
    local sizeless = card(1, NAME.BLOCKED, { labels = { "needs:human" }, color = false })
    local misplaced = card(2, NAME.READY, { labels = { "needs:human" } })
    local held = { comments = { [sizeless.id] = { { kind = "question", body = "which?" } } } }

    -- Fail on the missing size
    local result = cmd_board.run("lint", {}, backend({ sizeless }, held))
    eq(result.code, 1)
    eq(findings(result.output), { "00000001 Blocked lacks a size" })

    -- Fail on the misplaced label
    local asked = { comments = { [misplaced.id] = { { kind = "question", body = "which?" } } } }
    result = cmd_board.run("lint", {}, backend({ misplaced }, asked))
    eq(result.code, 1)
    eq(findings(result.output), { "00000002 Ready needs:human outside Blocked and Icebox" })
end)

test("lint lists an agent-asked needs:human card that is unsized or outside Blocked", function()
    -- Build three needs:human cards that break the size and column rules
    local asked = { kind = "question", actor = "agent", question = { text = "which?" } }
    local sizeless = card(1, NAME.BLOCKED, { labels = { "needs:human" }, color = false })
    local misplaced = card(2, NAME.READY, { labels = { "needs:human" } })
    local both = card(3, NAME.ICEBOX, { labels = { "needs:human" }, color = false })

    -- Let the agent ask on each of them
    local held = {
        comments = {
            [sizeless.id] = { asked },
            [misplaced.id] = { asked },
            [both.id] = { asked },
        },
    }

    -- Expect each broken rule listed
    local result = cmd_board.run("lint", {}, backend({ sizeless, misplaced, both }, held))
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Blocked lacks a size",
        "00000001 Blocked agent question on an unsized card",
        "00000002 Ready needs:human outside Blocked and Icebox",
        "00000002 Ready agent question outside Blocked",
        "00000003 Icebox agent question on an unsized card",
        "00000003 Icebox agent question outside Blocked",
    })
    eq(rule_names(result.output), {
        R.SIZE,
        R.AGENT_QUESTION_UNSIZED,
        R.HUMAN_COLUMN,
        R.AGENT_QUESTION_COLUMN,
        R.AGENT_QUESTION_UNSIZED,
        R.AGENT_QUESTION_COLUMN,
    })
end)

test("lint names a needs:human card that has no open question", function()
    -- Build a card with no comment, one with an answered question and one with an open question
    local answered = { actor = "agent", question = { text = "which?", answer = { choice = 1 } } }
    local cards = {
        card(1, NAME.ICEBOX, { labels = { "needs:human" } }),
        card(2, NAME.ICEBOX, { labels = { "needs:human" } }),
        card(3, NAME.BLOCKED, { labels = { "needs:human" } }),
    }
    local held = {
        comments = {
            [cards[2].id] = { answered },
            [cards[3].id] = { { kind = "question", body = "which?" } },
        },
    }

    -- Expect a finding for the first two cards only
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, 1)
    eq(findings(result.output), {
        "00000001 Icebox needs:human with no open question, ask with dev board ask",
        "00000002 Icebox needs:human with no open question, ask with dev board ask",
    })
end)

test("lint leaves an owner idea, an answered question and a planned ask alone", function()
    -- Write an owner idea, an answered question and a planned ask
    local owner = { actor = "human", question = { text = "which?" } }
    local answered = { actor = "agent", question = { text = "which?", answer = { choice = 1 } } }
    local asked = { kind = "question", actor = "agent", question = { text = "which?" } }

    -- Hang each on a needs:human card
    local cards = {
        card(1, NAME.ICEBOX, { labels = { "needs:human" }, color = false, description = false }),
        card(2, NAME.BLOCKED, { labels = { "needs:human" } }),
        card(3, NAME.BLOCKED, { labels = { "needs:human" } }),
    }
    local held = {
        comments = {
            [cards[1].id] = { owner },
            [cards[2].id] = { answered, asked },
            [cards[3].id] = { asked },
        },
    }

    -- Expect no findings
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.output, "No findings.")
end)

test("lint exits 1 when an owner finding sits beside an agent finding", function()
    -- Build an owner card missing sections beside an agent card missing checks
    local problem_only = table.concat({
        "## Problem",
        "why",
    }, "\n")
    local cards = {
        card(1, NAME.BLOCKED, { labels = { "needs:human" }, description = problem_only }),
        card(2, NAME.READY, { checks = {} }),
    }
    local held = { comments = { [cards[1].id] = { { kind = "question", body = "which?" } } } }

    -- Lint and expect a failing exit
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, 1)

    -- List both kinds of finding
    eq(findings(result.output), {
        "00000001 Blocked lacks ## Change (owner)",
        "00000001 Blocked lacks ## Out of scope (owner)",
        "00000002 Ready no checks row",
    })
end)

local function done_card_with(builder, reviewer, opts)
    -- Default the optional fields
    local merged = { column = NAME.DONE, labels = {}, records = {} }
    for key, value in pairs(opts or {}) do
        merged[key] = value
    end
    opts = merged

    -- Add a card with one outcome
    local dev, path = local_board(LOCAL)
    local out, code = dev({
        "board",
        "add",
        "Card",
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "y",
        "--out-of-scope",
        "z",
        "--done-when",
        "a " .. board.JUDGEMENT,
    })
    eq(code, 0, out)

    -- Move the card to its column and tick its outcome when that column is Done
    local doc = assert(json.decode(assert(fs.read(path))))
    local target = doc.cards[1]
    for _, column in ipairs(doc.columns) do
        if column.name == opts.column then
            target.column_id = column.id
            target.outcomes[1].done = column.is_done
        end
    end
    target.checks = { "dev test" }
    target.labels = opts.labels

    -- Write the claim and review records, then lint
    local at = "2026-11-14T00:00:00Z"
    target.comments = {
        { id = "c1", who = "agent", at = at, body = board.claim_record(builder) },
        {
            id = "c2",
            who = "agent",
            at = at,
            body = review.record(review.Kind.CODE, reviewer, REV, review.Verdict.CLEAN),
        },
    }
    for _, body in ipairs(opts.records) do
        target.comments[#target.comments + 1] =
            { id = "c" .. (#target.comments + 1), who = "agent", at = at, body = body }
    end
    assert(fs.write(path, assert(json.encode(doc))))
    return dev({ "board", "lint" })
end

test("lint lists each name that built and reviewed a Done card once, sorted", function()
    local out, code = done_card_with("project-run/zzzz", "project-run/zzzz", {
        records = {
            board.claim_record("project-run/aaaa"),
            review.record(review.Kind.CODE, "project-run/aaaa", REV, review.Verdict.CLEAN),
            review.record(review.Kind.CODE, "project-run/zzzz", REV, review.Verdict.MINOR),
        },
    })
    eq(code, 1, out)
    ok(out:find("same name: project%-run/aaaa, project%-run/zzzz\n"), out)
end)

test("lint flags a Done card whose builder also reviewed it", function()
    local out, code = done_card_with("project-run/aaaa", "project-run/aaaa")
    eq(code, 1, out)
    ok(out:find("built and reviewed by the same name: project%-run/aaaa"), out)
    eq(rule_names(out), { R.BUILT_AND_REVIEWED })
end)

test("lint flags a Done card whose builder also ticked an outcome", function()
    local out, code = done_card_with("project-run/aaaa", "project-run/rrrr", {
        records = { board.tick_record("project-run/aaaa", 1) },
    })
    eq(code, 1, out)
    ok(out:find("built and verified by the same name: project%-run/aaaa"), out)
    eq(rule_names(out), { R.BUILT_AND_VERIFIED })
end)

test("lint stays clean for a verifier who never built the Done card", function()
    local out, code = done_card_with("project-run/aaaa", "project-run/rrrr", {
        records = { board.tick_record("project-run/vvvv", 1) },
    })
    eq(code, 0, out)
    eq(out, "No findings.\n")
end)

test("lint leaves a card still in Review with the same builder and reviewer", function()
    local out, code =
        done_card_with("project-run/aaaa", "project-run/aaaa", { column = NAME.REVIEW })
    eq(code, 0, out)
    eq(out, "No findings.\n")
end)

test("lint leaves a discarded Done card with the same builder and reviewer", function()
    local out, code =
        done_card_with("project-run/aaaa", "project-run/aaaa", { labels = { board.DISCARDED } })
    eq(code, 0, out)
    eq(out, "No findings.\n")
end)

test("lint passes a Done card whose builder and reviewers differ", function()
    local out, code = done_card_with("project-run/aaaa", "dotfiles/code-examiner/aaaa")
    eq(code, 0, out)
    eq(out, "No findings.\n")
end)

test("lint leaves the landing turn card with no findings", function()
    -- Build the turn card with every field bare
    local cards = {
        card(1, NAME.DONE, {
            name = board.TURN_NAME,
            color = false,
            description = false,
            claimant = false,
            outcomes = {},
        }),
    }

    -- Expect no findings
    local result = cmd_board.run("lint", {}, backend(cards))
    eq(result.output, "No findings.")
    eq(result.code, nil)
end)

test("lint skips the size of a discarded Done card and keeps it for another", function()
    -- Pass a discarded Done card with no size
    local discarded = {
        card(1, NAME.DONE, { labels = { board.DISCARDED }, color = false, outcomes = {} }),
    }
    local result = cmd_board.run("lint", {}, backend(discarded))
    eq(result.output, "No findings.")
    eq(result.code, nil)

    -- Flag a kept Done card with no size
    local kept = { card(2, NAME.DONE, { color = false }) }
    result = cmd_board.run("lint", {}, backend(kept))
    eq(result.code, 1)
    eq(findings(result.output), { "00000002 Done lacks a size" })
end)

local function blocked_by(other)
    return { { kind = BLOCKED_BY, id = other.id } }
end

local function waiting_board(cards, held)
    held.columns = { { name = WAITING, stage = WAITING_STAGE, is_done = false } }
    return backend(cards, held)
end

test("lint reports a Blocked card with no needs label and no open blocker", function()
    -- Build four Blocked cards that each carry a blocked note, beside an open and a Done card
    local note = { { kind = "blocked", body = "stuck" } }
    local open = card(5, NAME.READY)
    local done = card(6, NAME.DONE)
    local cards = {
        card(1, NAME.BLOCKED),
        card(2, NAME.BLOCKED),
        card(3, NAME.BLOCKED, { labels = { core.NEEDS_PLANNER } }),
        card(4, NAME.BLOCKED),
        open,
        done,
    }
    local held = {
        comments = {
            [cards[1].id] = note,
            [cards[2].id] = note,
            [cards[3].id] = note,
            [cards[4].id] = note,
        },
        links = { [cards[2].id] = blocked_by(done), [cards[4].id] = blocked_by(open) },
    }

    -- Expect the card with no link and the card blocked only by a Done card
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, 1)
    eq(rule_names(result.output), { R.BLOCKED_UNCLASSIFIED, R.BLOCKED_UNCLASSIFIED })
    eq(findings(result.output), {
        "00000001 Blocked blocked with no needs label and no open blocker",
        "00000002 Blocked blocked with no needs label and no open blocker",
    })
end)

test("lint keeps blocked-unclassified silent for a blocker on another board", function()
    -- Build a Blocked card whose only blocker lives on another board
    local cards = { card(1, NAME.BLOCKED) }
    local held = {
        comments = { [cards[1].id] = { { kind = "blocked", body = "stuck" } } },
        links = { [cards[1].id] = { { kind = BLOCKED_BY, id = "other", board = "pomb" } } },
    }

    -- Expect no finding
    eq(cmd_board.run("lint", {}, backend(cards, held)).output, "No findings.")
end)

test("lint reports an open owner question on a card without needs:human", function()
    -- Build one card per comment shape beside a labelled card that holds the same question
    local owner = { kind = "question", actor = "agent", question = { text = "which?" } }
    local routed = {
        kind = "question",
        actor = "agent",
        question = { text = "which?", addressee = "lead" },
    }
    local answered = { actor = "agent", question = { text = "which?", answer = { choice = 1 } } }
    local cards = {
        card(1, NAME.READY),
        card(2, NAME.READY),
        card(3, NAME.READY),
        card(4, NAME.READY),
        card(5, NAME.READY),
        card(6, NAME.BLOCKED, { labels = { "needs:human" } }),
        card(7, NAME.BACKLOG),
    }
    local held = {
        comments = {
            [cards[1].id] = { owner },
            [cards[2].id] = { routed },
            [cards[3].id] = { { kind = "blocked", body = "stuck" } },
            [cards[4].id] = { { kind = "question", body = "which?" } },
            [cards[5].id] = { answered },
            [cards[6].id] = { owner },
            [cards[7].id] = { owner },
        },
    }

    -- Expect the two unlabelled cards that hold an owner question
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, 1)
    eq(rule_names(result.output), { R.OWNER_QUESTION_UNLABELLED, R.OWNER_QUESTION_UNLABELLED })
    eq(findings(result.output), {
        "00000001 Ready open owner question without needs:human",
        "00000007 Backlog open owner question without needs:human",
    })
end)

test("lint reports a link-blocked Ready card and the Waiting cards that sit wrong", function()
    -- Build a Done, an open and an in-flight blocker, Ready cards on them and four Waiting cards
    local done = card(1, NAME.DONE)
    local open = card(2, NAME.READY)
    local flying = card(9, NAME.PROGRESS)
    local released = card(11, NAME.RELEASE)
    local cards = {
        done,
        open,
        card(3, NAME.READY),
        card(4, NAME.READY),
        card(5, WAITING),
        card(6, WAITING),
        card(7, WAITING),
        card(8, WAITING),
        flying,
        card(10, NAME.READY),
        released,
        card(12, NAME.READY),
        card(13, WAITING),
    }
    local held = {
        links = {
            [cards[12].id] = blocked_by(released),
            [cards[13].id] = blocked_by(released),
            [cards[10].id] = blocked_by(flying),
            [cards[3].id] = blocked_by(open),
            [cards[4].id] = blocked_by(done),
            [cards[5].id] = blocked_by(done),
            [cards[7].id] = blocked_by(open),
            [cards[8].id] = blocked_by(done),
        },
    }
    held.links[cards[8].id][2] = { kind = BLOCKED_BY, id = open.id }

    -- Expect three warnings and none for a blocker in flight or in Release
    local result = cmd_board.run("lint", {}, waiting_board(cards, held))
    eq(result.code, nil)
    eq(
        rule_names(result.output),
        { R.READY_LINK_BLOCKED, R.WAITING_PROMOTABLE, R.WAITING_MISPLACED }
    )
    eq(findings(result.output), {
        "00000003 Ready blocked by an open card, belongs in Waiting (warning)",
        "00000005 Waiting every blocker is Done, ready to move out (warning)",
        "00000006 Waiting in Waiting with no blocked_by link (warning)",
    })
end)

test("lint keeps the Waiting rules silent on a board with no Waiting column", function()
    -- Build a Ready card with an open blocker and a card in a column the board does not name
    local open = card(1, NAME.READY)
    local cards = { open, card(2, NAME.READY), card(3, WAITING) }
    local held = { links = { [cards[2].id] = blocked_by(open) } }

    -- Expect no finding
    eq(cmd_board.run("lint", {}, backend(cards, held)).output, "No findings.")
end)

test("lint keeps the Waiting rules silent for a blocker on another board", function()
    -- Build a Waiting card whose only blocker lives on another board
    local cards = { card(1, WAITING) }
    local held = { links = { [cards[1].id] = { { kind = BLOCKED_BY, id = "x", board = "pomb" } } } }

    -- Expect no finding
    eq(cmd_board.run("lint", {}, waiting_board(cards, held)).output, "No findings.")
end)

test("lint exits 0 on warnings alone and 1 beside a blocked-unclassified card", function()
    -- Build a board whose only findings are warnings
    local open = card(1, NAME.READY)
    local cards = { open, card(2, NAME.READY), card(3, WAITING) }
    local held = { links = { [cards[2].id] = blocked_by(open) } }
    local fake = waiting_board(cards, held)

    -- Expect the warnings to print and the exit to stay clean, with no write called
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, nil)
    eq(rule_names(result.output), { R.READY_LINK_BLOCKED, R.WAITING_MISPLACED })
    for _, call in ipairs(fake.calls) do
        ok(call == "comments" or call == "links" or call == "family", call)
    end

    -- Add a Blocked card with no needs label and expect the exit to fail
    cards[#cards + 1] = card(4, NAME.BLOCKED)
    held.comments = { [cards[4].id] = { { kind = "blocked", body = "stuck" } } }
    result = cmd_board.run("lint", {}, waiting_board(cards, held))
    eq(result.code, 1)
    eq(
        rule_names(result.output),
        { R.READY_LINK_BLOCKED, R.WAITING_MISPLACED, R.BLOCKED_UNCLASSIFIED }
    )
end)

test("lint warns on a Ready card only for a blocker outside the flight columns", function()
    -- Build one blocker per column and a Ready card stacked on each
    local blockers = {
        card(1, NAME.ICEBOX),
        card(2, NAME.BACKLOG),
        card(3, NAME.BLOCKED),
        card(4, WAITING),
        card(5, NAME.REVIEW),
        card(6, NAME.VERIFY),
    }
    local cards = {}
    local links = {}
    for i, blocker in ipairs(blockers) do
        local stacked = card(10 + i, NAME.READY)
        cards[#cards + 1] = blocker
        cards[#cards + 1] = stacked
        links[stacked.id] = blocked_by(blocker)
    end

    -- Expect a warning for the first four and none for Review and Verify
    local args = { "--rule", R.READY_LINK_BLOCKED }
    local result = cmd_board.run("lint", args, waiting_board(cards, { links = links }))
    eq(result.code, nil)
    eq(findings(result.output), {
        "00000011 Ready blocked by an open card, belongs in Waiting (warning)",
        "00000012 Ready blocked by an open card, belongs in Waiting (warning)",
        "00000013 Ready blocked by an open card, belongs in Waiting (warning)",
        "00000014 Ready blocked by an open card, belongs in Waiting (warning)",
    })
end)

test("lint marks a Waiting finding on a needs:human card as a warning only", function()
    -- Build a needs:human Waiting card with no blocked_by link
    local cards = { card(1, WAITING, { labels = { core.NEEDS_HUMAN } }) }

    -- Expect the warning mark alone
    local args = { "--rule", R.WAITING_MISPLACED }
    local result = cmd_board.run("lint", args, waiting_board(cards, {}))
    eq(result.code, nil)
    eq(findings(result.output), { "00000001 Waiting in Waiting with no blocked_by link (warning)" })
end)

local function siblings_held(cards, links, parent)
    local held = { links = {}, parents = {} }
    for _, member in ipairs(cards) do
        held.parents[member.id] = parent
    end
    for _, pair in ipairs(links) do
        held.links[pair[1].id] = blocked_by(pair[2])
    end
    return held
end

test("lint flags a sibling link with no shared path", function()
    -- Build two children of one epic with different source files, the first blocked by the second
    local cards = {
        card(1, NAME.READY, { files = { "luau/dev/a.luau", "tests/lua/a_test.luau" } }),
        card(2, NAME.READY, { files = { "luau/dev/b.luau" } }),
    }
    local held = siblings_held(cards, { { cards[1], cards[2] } }, "epic")

    -- Expect one warning on the blocked card that names the sibling
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(rule_names(result.output), { R.SIBLING_LINK })
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
    })
end)

test("lint ignores generated and doc paths and takes a folder as its files", function()
    -- Build pairs that share only an uncounted path, a path, and a folder with a file inside it
    local shared = { "luau/dev/a.luau", "docs/boards.md", "generated/p.md" }
    local cards = {
        card(1, NAME.READY, { files = { "docs/boards.md", "generated/p.md", "README.md" } }),
        card(2, NAME.READY, { files = { "docs/boards.md", "generated/p.md", "README.md" } }),
        card(3, NAME.READY, { files = { "tests/dev/fixtures/help-snapshots/x.txt", "luau/x" } }),
        card(4, NAME.READY, { files = { "tests/dev/fixtures/help-snapshots/x.txt", "luau/y" } }),
        card(5, NAME.READY, { files = shared }),
        card(6, NAME.READY, { files = { "luau/dev/a.luau" } }),
        card(7, NAME.READY, { files = { "luau/dev/" } }),
        card(8, NAME.READY, { files = { "luau/dev/board/lint.luau" } }),
        card(9, NAME.READY, { files = { "CLAUDE.md", "AGENTS.md" } }),
        card(10, NAME.READY, { files = { "docs/snapshots/x.md" } }),
    }
    local links = {
        { cards[1], cards[2] },
        { cards[3], cards[4] },
        { cards[5], cards[6] },
        { cards[7], cards[8] },
        { cards[9], cards[10] },
    }

    -- Expect a warning for each pair that shares nothing countable and none for the other two
    local result = cmd_board.run("lint", {}, backend(cards, siblings_held(cards, links, "epic")))
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
        "00000003 Ready blocked_by 00000004 shares no source or test path (warning)",
        "00000009 Ready blocked_by 00000010 shares no source or test path (warning)",
    })
end)

test("lint flags sibling links whose only shared paths are generated files", function()
    -- Build siblings that overlap only on a generated page and a help snapshot
    local cards = {
        card(1, NAME.READY, {
            files = {
                "luau/dev/a.luau",
                "generated/commands/board.md",
                "tests/dev/fixtures/help-snapshots/board.txt",
            },
        }),
        card(2, NAME.READY, {
            files = {
                "luau/dev/b.luau",
                "generated/commands/board.md",
                "tests/dev/fixtures/help-snapshots/board.txt",
            },
        }),
    }
    local held = siblings_held(cards, { { cards[1], cards[2] } }, "epic")

    -- Expect the link flagged, since generated output is no reason to serialize
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
    })
end)

test("lint warns on a sibling link and skips the links it does not judge", function()
    -- Build a flagged link, then links with an empty field, a Done sibling, a cousin and a board
    local cards = {
        card(1, NAME.READY, { files = { "a" } }),
        card(2, NAME.READY, { files = { "b" } }),
        card(3, NAME.READY, { files = {} }),
        card(4, NAME.READY, { files = { "c" } }),
        card(5, NAME.DONE, { files = { "d" } }),
        card(6, NAME.READY, { files = { "e" } }),
        card(7, NAME.READY, { files = { "f" } }),
        card(8, NAME.READY, { files = { "g" } }),
        card(9, NAME.READY, { files = { "h" } }),
    }
    local held = siblings_held(cards, {
        { cards[1], cards[2] },
        { cards[3], cards[4] },
        { cards[9], cards[3] },
        { cards[4], cards[5] },
        { cards[6], cards[7] },
    }, "epic")
    held.parents[cards[7].id] = "other-epic"
    held.links[cards[8].id] = { { kind = BLOCKED_BY, id = "x", board = "pomb" } }

    -- Expect the one warning, the exit left clean, and no other rule broken
    local result = cmd_board.run("lint", {}, backend(cards, held))
    eq(result.code, nil)
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
    })
end)

test("lint takes the sibling-link rule as a warning and through the --rule filter", function()
    -- Build one flagged link
    local cards = {
        card(1, NAME.READY, { files = { "a" } }),
        card(2, NAME.READY, { files = { "b" } }),
    }
    local held = siblings_held(cards, { { cards[1], cards[2] } }, "epic")

    -- Expect the rule among the warnings and the filter to keep its finding
    ok(lint.WARNING[R.SIBLING_LINK])
    local named = cmd_board.run("lint", { "--rule", R.SIBLING_LINK }, backend(cards, held))
    eq(rule_names(named.output), { R.SIBLING_LINK })
    eq(named.code, nil)
end)

test("lint drops a nested README and a snapshot folder but counts a lookalike folder", function()
    -- Build pairs that share one path each
    local pairs_of = {
        { "luau/README.md", "luau/README.md" },
        { "src/snapshots/x.txt", "src/snapshots/x.txt" },
        { "docs-extra/x", "docs-extra/x" },
        { "generated2/x", "generated2/x" },
    }
    local cards = {}
    local links = {}
    for i, files in ipairs(pairs_of) do
        local first = card(2 * i - 1, NAME.READY, { files = { files[1] } })
        local second = card(2 * i, NAME.READY, { files = { files[2] } })
        cards[#cards + 1] = first
        cards[#cards + 1] = second
        links[#links + 1] = { first, second }
    end

    -- Expect a warning for the README and snapshot pairs and none for the lookalike folders
    local result = cmd_board.run("lint", {}, backend(cards, siblings_held(cards, links, "epic")))
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
        "00000003 Ready blocked_by 00000004 shares no source or test path (warning)",
    })
end)

test("lint leaves a parentless card, an Icebox card and a related link alone", function()
    -- Build a link with no epic, an Icebox card, and a related link between siblings
    local cards = {
        card(1, NAME.READY, { files = { "a" } }),
        card(2, NAME.READY, { files = { "b" } }),
        card(3, NAME.ICEBOX, { files = { "c" }, description = false, color = false }),
        card(4, NAME.READY, { files = { "d" } }),
        card(5, NAME.READY, { files = { "e" } }),
    }
    local held = siblings_held(cards, { { cards[3], cards[4] } }, "epic")
    held.parents[cards[1].id] = nil
    held.links[cards[1].id] = blocked_by(cards[2])
    held.links[cards[5].id] = { { kind = core.LinkKind.RELATED, id = cards[4].id } }

    -- Expect no finding
    eq(cmd_board.run("lint", {}, backend(cards, held)).output, "No findings.")
end)

test("lint reads the sibling of one named card and fails when its links cannot be read", function()
    -- Build a flagged link and lint the first card alone
    local cards = {
        card(1, NAME.READY, { files = { "a" } }),
        card(2, NAME.READY, { files = { "b" } }),
    }
    local held = siblings_held(cards, { { cards[1], cards[2] } }, "epic")

    -- Expect the sibling to be read by id and flagged
    local result = cmd_board.run("lint", { "00000001" }, backend(cards, held))
    eq(findings(result.output), {
        "00000001 Ready blocked_by 00000002 shares no source or test path (warning)",
    })

    -- Make the links read fail and expect a failure naming the card
    local fake = backend(cards, held)
    function fake:links()
        return nil, "Pomb is down."
    end
    result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)
    ok(result.message:find("Could not read the links of 00000001-", 1, true), result.message)
end)

test("lint reports a Ready card whose action only a human can take", function()
    -- Build a Ready card per human-only value beside cards that should pass
    local cards = {}
    local expected_findings = {}
    local expected_rules = {}
    for i, action in ipairs(core.HUMAN_ACTIONS) do
        cards[i] = card(i, NAME.READY, { action = action })
        expected_findings[i] = `0000000{i} Ready action {action} only a human can take`
        expected_rules[i] = R.HUMAN_ACTION_READY
    end
    local rest = #cards
    cards[rest + 1] = card(rest + 1, NAME.READY)
    cards[rest + 2] = card(rest + 2, NAME.READY, { action = "other" })
    local parked = card(rest + 3, NAME.BLOCKED, {
        action = core.HUMAN_ACTIONS[1],
        labels = { core.NEEDS_PLANNER },
    })
    cards[rest + 3] = parked
    local held = { comments = { [parked.id] = { { kind = "blocked", body = "stuck" } } } }
    local fake = backend(cards, held)

    -- Expect one agent finding for each human-only value and no board write
    local args = { "--rule", R.HUMAN_ACTION_READY }
    local result = cmd_board.run("lint", args, fake)
    eq(result.code, 1)
    eq(findings(result.output), expected_findings)
    eq(rule_names(result.output), expected_rules)
    for _, call in ipairs(fake.calls) do
        ok(call == "comments" or call == "links" or call == "family", call)
    end
end)

test("lint fails when the columns or the links of a card cannot be read", function()
    -- Make the columns read fail
    local fake = backend({ card(1, NAME.READY) })
    function fake:columns()
        return nil, "Pomb is down."
    end

    -- Expect a failure that carries the cause
    local result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)
    ok(result.message:find("Pomb is down.", 1, true), result.message)

    -- Make the links read fail on a board with a Waiting column
    fake = waiting_board({ card(2, NAME.READY) }, {})
    function fake:links()
        return nil, "Pomb is down."
    end

    -- Expect a failure that names the card and the cause
    result = cmd_board.run("lint", {}, fake)
    eq(result.code, 1)
    ok(
        result.message:find("Could not read the links of 00000002-", 1, true)
            and result.message:find("Pomb is down.", 1, true),
        result.message
    )
end)
