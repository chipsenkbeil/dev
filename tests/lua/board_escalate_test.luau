--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local role_clock = require("@dev/board/clock")
local box = require("@dev/cmd/box")
local pomb = require("@dev/board/pomb")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_C = board_support.ID_C
local PROGRESS_NAME = board_support.PROGRESS_NAME
local fake = board_support.fake
local sample = board_support.sample
local colored = board_support.colored
local outcomes = board_support.outcomes
local as_agent = board_support.as_agent
local blocked_cards = board_support.blocked_cards
local NOW = board_support.NOW
local IMPLEMENTER = pomb.STANDARD_ROLE_KEYS[2]
local REVIEWER = pomb.STANDARD_ROLE_KEYS[3]
local aged = board_support.aged

testing.test("next --column blocked asks the backend for a needs:lead card", function()
    -- Ask for the Blocked column
    local backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:lead" })

    -- Ask with no column
    backend = fake(sample())
    cmd_board.run("next", {}, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.READY, nil })

    -- Refuse the Done column
    testing.eq(cmd_board.run("next", { "--column", support.Column.DONE }, fake(sample())).code, 2)
end)

testing.test("next --column blocked skips a needs:human card and a claimed one", function()
    -- Build Blocked lead cards, one of them needs:human and one claimed
    local lead = { "needs:lead" }
    local cards = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BLOCKED,
    }, { 0, 0, 0, 0, 0 }, { { "needs:lead", "needs:human" }, lead, lead, lead, lead })
    cards[2].claimant = "someone"

    -- Expect the first free lead card
    local result = cmd_board.run("next", { "--column", support.Column.BLOCKED }, fake(cards))
    testing.ok(result.output:find("00000003", 1, true), result.output)

    -- Claim it and strip the label of the last and expect none
    cards[3].claimant = "someone"
    cards[5].labels = {}
    testing.eq(
        cmd_board.run("next", { "--column", support.Column.BLOCKED }, fake(cards)).output,
        "No cards in Blocked."
    )
end)

testing.test("stale lists a needs:lead card with an owner comment once", function()
    -- Age a Blocked needs:lead card and let the owner comment last
    local cards, times = aged({ support.COLUMN_NAME.BLOCKED }, { 0 }, { { "needs:lead" } })
    times[cards[1].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 3 * box.SECONDS_PER_HOUR)
    local backend = fake(cards, times)
    function backend:comments()
        return { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } }
    end

    -- Expect the lead list alone and no owner-comment list
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "No stale cards.\n\nfor a lead (needs:lead):\n00000001  Blocked  3h  unsized  Card 1"
    )
end)

testing.test("stale lists a Blocked needs:planner card apart from the lead ones", function()
    -- Build planner, lead and needs:human cards
    local planner = { "needs:planner" }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
    }, { 0, 0, 0, 0 }, {
        planner,
        { "needs:lead" },
        { "needs:planner", "needs:human" },
        planner,
    })

    -- Date them several hours back
    for index, hours in ipairs({ 5, 3, 9, 9 }) do
        local at = NOW - hours * box.SECONDS_PER_HOUR
        times[cards[index].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", at)
    end

    -- Expect a lead list and a planner list apart
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.ok(
        result.output:find(
            "for a lead (needs:lead):\n00000002  Blocked  3h  unsized  Card 2",
            1,
            true
        ),
        result.output
    )
    testing.ok(
        result.output:find(
            "for a planner (needs:planner):\n00000001  Blocked  5h  unsized  Card 1",
            1,
            true
        ),
        result.output
    )
    testing.ok(not result.output:find("Card 4", 1, true), result.output)

    -- Raise the bound past the planner card's age
    result = cmd_board.run("stale", { "--lead-hours", "6" }, fake(cards, times), NOW)
    testing.ok(not result.output:find("for a planner", 1, true), result.output)
end)

testing.test("stale lists a Blocked card that asks nobody", function()
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
    }, { 2, 5, 1 }, { {}, {}, {} })
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "No stale cards.",
            "",
            "asks nobody, add a needs label:",
            "00000002  Blocked  5d  unsized  Card 2",
            "00000001  Blocked  2d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test("stale leaves a labelled Blocked card off the asks nobody list", function()
    local labels = { { "needs:human" }, { "needs:lead" }, { "needs:planner" } }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
    }, { 2, 2, 2 }, labels)
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.ok(not result.output:find("asks nobody", 1, true), result.output)
end)

testing.test("next --column blocked --for planner asks for a needs:planner card", function()
    -- Ask for a planner card
    local backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "planner" }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:planner" })

    -- Ask for a lead card
    backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "lead" }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:lead" })

    -- Refuse the flag without the Blocked column and an unknown role
    testing.eq(cmd_board.run("next", { "--for", "planner" }, fake(sample())).code, 2)
    testing.eq(
        cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "x" }, fake(sample())).code,
        2
    )
end)

testing.test("time logs the minutes, role and note on the card", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "time",
        { "11111111-a", "25", "--as", "planner", "--note", "scoped it" },
        backend
    )
    testing.eq(result.output, "logged 25 minutes as planner on 11111111")
    testing.eq(backend.calls, { { "log_time", ID_A, 25, "planner", "scoped it" } })
end)

testing.test("time refuses bad minutes and a missing role with a usage error", function()
    local backend = fake(sample())
    for _, words in ipairs({
        { "11111111-a", "0", "--as", "planner" },
        { "11111111-a", "1441", "--as", "planner" },
        { "11111111-a", "2.5", "--as", "planner" },
        { "11111111-a", "0x19", "--as", "planner" },
        { "11111111-a", "1e1", "--as", "planner" },
        { "11111111-a", "-5", "--as", "planner" },
        { "11111111-a", "soon", "--as", "planner" },
        { "11111111-a", "25" },
        { "11111111-a", "25", "--as", "  " },
        { "11111111-a", "--as", "planner" },
    }) do
        testing.eq(cmd_board.run("time", words, backend).code, 2, table.concat(words, " "))
    end
    testing.eq(#backend.calls, 0)
end)

testing.test("time --day prints the total, the counts by length and the counts by role", function()
    -- Hold entries across the three lengths, two roles and one with no role
    local backend = fake(sample())
    backend.time_rows = {
        { minutes = 1, role = REVIEWER },
        { minutes = 1, role = IMPLEMENTER },
        { minutes = 1, role = REVIEWER },
        { minutes = 2, role = IMPLEMENTER },
        { minutes = 9, role = REVIEWER },
        { minutes = 10, role = IMPLEMENTER },
        { minutes = 90 },
    }

    -- Count the day
    local result = cmd_board.run("time", { "--day", "2026-11-24" }, backend)
    testing.eq(backend.calls, { { "time_entries", "2026-11-24" } })
    testing.eq(
        result.output,
        table.concat({
            "2026-11-24: 7 entries",
            "by length:",
            "  1 minute or less: 3",
            "  2 to 9 minutes: 2",
            "  10 minutes or more: 2",
            "by role:",
            "  " .. IMPLEMENTER .. ": 3",
            "  " .. REVIEWER .. ": 3",
            "  none: 1",
        }, "\n")
    )
end)

testing.test("time --day prints zero counts for a day with no entries", function()
    -- Count a day on a board that holds no entries
    local result = cmd_board.run("time", { "--day", "2026-11-24" }, fake(sample()))
    testing.eq(
        result.output,
        table.concat({
            "2026-11-24: 0 entries",
            "by length:",
            "  1 minute or less: 0",
            "  2 to 9 minutes: 0",
            "  10 minutes or more: 0",
            "by role:",
        }, "\n")
    )
end)

testing.test("time --day refuses a bad day or a card and prints the board's refusal", function()
    -- Refuse a day that does not exist, a malformed one and words that belong to a log
    local backend = fake(sample())
    for _, words in ipairs({
        { "--day", "2026-02-30" },
        { "--day", "yesterday" },
        { "--day", "2026-11-24", "11111111-a" },
        { "--day", "2026-11-24", "--as", "planner" },
        { "--day", "2026-11-24", "--note", "x" },
    }) do
        testing.eq(cmd_board.run("time", words, backend).code, 2, table.concat(words, " "))
    end
    testing.eq(#backend.calls, 0)

    -- Print the refusal of a board that cannot list entries
    backend.refusal = "Pomb said no"
    local result = cmd_board.run("time", { "--day", "2026-11-24" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("Pomb said no", 1, true), result.message)
end)

testing.test("time start refuses a needs:human card and a second clock on one card", function()
    -- Point the clock state at a fresh directory and label the second card needs:human
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local cards = sample()
    cards[2].labels = { "needs:human" }
    local backend = fake(cards)

    -- Start clocks, then stop one twice
    local first = cmd_board.run("time", { "start", "11111111-a", "--as", "planner" }, backend)
    local second = cmd_board.run("time", { "start", "11111111-a", "--as", "reviewer" }, backend)
    local human = cmd_board.run("time", { "start", "11111111-b", "--as", "planner" }, backend)
    local bare = cmd_board.run("time", { "start", "11111111-a" }, backend)
    local stopped = cmd_board.run("time", { "stop", "11111111-a" }, backend)
    local again = cmd_board.run("time", { "stop", "11111111-a" }, backend)
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect one clock per card, none on a needs:human card and a refusal to stop twice
    testing.eq(first.output, "started the planner clock on 11111111")
    testing.eq(second.code, 1)
    testing.eq(human.code, 1)
    testing.eq(bare.code, 2)
    testing.eq(stopped.output, "logged nothing as planner on 11111111, under a minute")
    testing.eq(again.code, 1)
end)

testing.test(
    "a move from In Progress to Review logs the implementer and starts a reviewer",
    function()
        -- Point the clock state at a fresh directory and claim an In Progress card
        local previous = dev_os.getenv("XDG_STATE_HOME") or ""
        dev_os.setenv("XDG_STATE_HOME", support.tempdir())
        local name = "dotfiles/implementer/11111111"
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.column = PROGRESS_NAME
        card.claimant = name
        local backend = fake({ card })

        -- Age the implementer clock to 40 minutes
        local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 40 * 60)

        -- Move the card to Review as its claimant and read the clock that runs after
        local result
        as_agent(name, function()
            result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
        end)
        local ticking = role_clock.read(ID_C)
        restore()
        dev_os.setenv("XDG_STATE_HOME", previous)

        -- Expect the implementer's time logged and a reviewer clock started
        testing.eq(started.code, nil, started.message)
        testing.eq(result.message, nil)
        testing.eq(backend.calls[#backend.calls], { "log_time", ID_C, 40, "implementer", nil })
        testing.eq(ticking.role, support.ROLE.REVIEWER)
        testing.eq(ticking.start, support.CLOCK_START + 40 * 60)
    end
)

testing.test("time prints the refusal of the backend", function()
    local backend = fake(sample())
    backend.refusal = "A local board holds no time entries."
    local result = cmd_board.run("time", { "11111111-a", "5", "--as", "lead" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "A local board holds no time entries.")
end)

testing.test("escalate posts the tier and reason to the endpoint", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner", "docs" }
    local backend = fake(cards)
    local result =
        cmd_board.run("escalate", { "11111111-a", "outcome", "2", "is", "bogus" }, backend)
    testing.eq(result.output, "escalated 11111111 to needs:lead")
    testing.eq(backend.calls, { { "escalate", ID_A, "lead", "outcome 2 is bogus", nil } })
end)

testing.test("escalate refuses a card without needs:planner and an empty reason", function()
    local backend = fake(blocked_cards())
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not needs:planner", 1, true), result.message)
    testing.eq(cmd_board.run("escalate", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("escalate", { "11111111-a", "  " }, backend).code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses outside Blocked for a needs:planner card", function()
    local cards = sample()
    cards[1].labels = { "needs:planner" }
    cards[1].column = support.COLUMN_NAME.BACKLOG
    local backend = fake(cards)
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("waits in Blocked", 1, true), result.message)
    testing.ok(result.message:find(support.COLUMN_NAME.BACKLOG, 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses lead on a Blocked card that already carries needs:lead", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:lead" }
    local backend = fake(cards)
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not needs:planner", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses the ask flags and points to dev board ask", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner" }
    local backend = fake(cards)
    for _, flag in ipairs({ "--question", "--choice", "--recommend", "--why" }) do
        local result = cmd_board.run("escalate", { "11111111-a", flag, "x" }, backend)
        testing.eq(result.code, 2, flag)
        testing.ok(result.message:find(flag, 1, true), result.message)
        testing.ok(result.message:find("dev board ask", 1, true), result.message)
    end
    testing.eq(cmd_board.run("escalate", { "11111111-a", "--why=x" }, backend).code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate prints the refusal and writes nothing", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner" }
    local backend = fake(cards)
    backend.refusal = "pomb answered 403: card_locked"
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 403: card_locked.")
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "escalate")
end)

testing.test("stale refuses a bad --days with a usage error", function()
    for _, word in ipairs({ "0", "-1", "x", "1.5", "" }) do
        local result = cmd_board.run("stale", { "--days", word }, fake({}), NOW)
        testing.eq(result.code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--days" }, fake({}), NOW).code, 2)
    testing.eq(cmd_board.run("stale", { "extra" }, fake({}), NOW).code, 2)
end)

testing.test("stale lists untouched Icebox cards", function()
    -- Age five Icebox cards, one of them needs:human
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.READY,
    }, { 45, 31, 29, 90, 60, 1 }, { {}, {}, {}, {}, human, {} })
    local backend = fake(cards, times)

    -- Touch two of them with a recent comment and an old one
    function backend:comments(id)
        if id == cards[2].id then
            return { { at = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 2 * box.SECONDS_PER_DAY) } }
        end
        if id == cards[4].id then
            return { { at = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 40 * box.SECONDS_PER_DAY) } }
        end
        return {}
    end

    -- Expect the untouched cards past the default window
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        table.concat({
            "No stale cards.",
            "",
            "for the owner (needs:human):",
            "00000005  Icebox  60d  unsized  Card 5",
            "",
            "icebox, untouched for 30 days:",
            "00000001  Icebox  45d  unsized  Card 1",
            "00000004  Icebox  40d  unsized  Card 4",
        }, "\n")
    )

    -- Expect a narrower window to list more
    testing.eq(
        cmd_board.run("stale", { "--icebox-days", "10" }, backend, NOW).output,
        table.concat({
            "No stale cards.",
            "",
            "for the owner (needs:human):",
            "00000005  Icebox  60d  unsized  Card 5",
            "",
            "icebox, untouched for 10 days:",
            "00000001  Icebox  45d  unsized  Card 1",
            "00000004  Icebox  40d  unsized  Card 4",
            "00000003  Icebox  29d  unsized  Card 3",
        }, "\n")
    )
end)

testing.test(
    "stale keeps its output when an Icebox card cannot be dated or its comments read",
    function()
        -- Leave one Icebox card undated
        local cards, times = aged({
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.ICEBOX,
        }, { 9, 50, 50, 50 })
        times[cards[2].id] = nil
        local backend = fake(cards, times)

        -- Fail the comment read of the next one and give the last an undated comment
        function backend:comments(id)
            if id == cards[3].id then
                return nil, "boom"
            end
            return { { at = "later" } }
        end

        -- Expect the stale card listed and the other three named
        testing.eq(
            cmd_board.run("stale", {}, backend, NOW).output,
            "00000001  Ready  9d  unsized  Card 1\n\nCould not date "
                .. cards[2].id
                .. " Card 2.\nCould not read the comments of "
                .. cards[3].id
                .. " Card 3.\nCould not read the comments of "
                .. cards[4].id
                .. " Card 4."
        )
    end
)

testing.test("stale never lists the landing turn card", function()
    local cards, times = aged(
        { support.COLUMN_NAME.ICEBOX, support.COLUMN_NAME.ICEBOX },
        { 60, 60 }
    )
    cards[1].name = "landing turn"
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nicebox, untouched for 30 days:\n00000002  Icebox  60d  unsized  Card 2"
    )
end)

testing.test("stale counts an Icebox card exactly at the limit as untouched", function()
    local cards, times = aged(
        { support.COLUMN_NAME.ICEBOX, support.COLUMN_NAME.ICEBOX },
        { 30, 29 }
    )
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nicebox, untouched for 30 days:\n00000001  Icebox  30d  unsized  Card 1"
    )
end)

testing.test("stale refuses a bad --icebox-days with a usage error", function()
    for _, word in ipairs({ "0", "-1", "x", "1.5", "" }) do
        testing.eq(cmd_board.run("stale", { "--icebox-days", word }, fake({}), NOW).code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--icebox-days" }, fake({}), NOW).code, 2)
end)

testing.test("stale says so when nothing is stale", function()
    testing.eq(cmd_board.run("stale", {}, fake({}), NOW).output, "No stale cards.")
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 1 })
    testing.eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
end)

testing.test("stale fails on a column time it cannot read", function()
    local cards = aged({ support.COLUMN_NAME.READY }, { 9 })
    local result = cmd_board.run("stale", {}, fake(cards, { [cards[1].id] = "yesterday" }), NOW)
    testing.eq(result.code, 1)
end)
