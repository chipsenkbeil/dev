--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local box = require("@dev/cmd/box")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local fake = board_support.fake
local NOW = board_support.NOW
local aged = board_support.aged

testing.test("stale covers Backlog, Ready, In Progress, Review and Verify only", function()
    -- Age one card in every column past the limit
    local columns = {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    }
    local cards, times = aged(columns, { 5, 40, 40, 40, 40, 40, 40, 40, 40 })

    -- Read the column of each stale line
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    local lines = {}
    local first = result.output:match("^(.-)\n\n") or result.output
    for line in first:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%d+%s+(%a+[ %a]-)%s%s")
    end

    -- Expect only the columns stale covers
    testing.eq(lines, {
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
    })
end)

testing.test("stale skips release cards", function()
    local cards, times = aged(
        { support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.VERIFY },
        { 40, 40 }
    )
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "00000002  Verify  40d  unsized  Card 2"
    )
end)

testing.test("stale still lists a Release card the owner labelled needs:human", function()
    local cards, times = aged({ support.COLUMN_NAME.RELEASE }, { 40 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Release  40d  unsized  Card 1"
    )
end)

testing.test("stale lists a Release card when the owner commented last", function()
    -- Age two Release cards past the limit
    local cards, times = aged(
        { support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.RELEASE },
        { 40, 40 }
    )
    local backend = fake(cards, times)

    -- Give the first an owner comment and the second an agent comment
    local replies = {
        [cards[1].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } },
        [cards[2].id] = { { actor = "agent", at = "2026-01-01T00:00:00Z", body = "wait" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect only the first card listed
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.eq(
        output,
        table.concat({
            "No stale cards.",
            "",
            "newest comment is the owner's:",
            "00000001  Release  40d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test("stale marks a needs:human card whose newest comment is the owner's", function()
    -- Label two Blocked cards needs:human
    local human = { "needs:human" }
    local cards, times = aged(
        { support.COLUMN_NAME.READY, support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.BLOCKED },
        { 9, 20, 50 },
        { {}, human, human }
    )
    local backend = fake(cards, times)

    -- Give one an owner comment and the other an agent comment
    local replies = {
        [cards[2].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } },
        [cards[3].id] = { { actor = "agent", at = "2026-01-01T00:00:00Z", body = "wait" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect only the answered one marked
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(output:find(cards[2].name .. " (answered, waiting for your move)", 1, true), output)
    testing.ok(not output:find(cards[3].name .. " (answered", 1, true), output)

    -- Warn when the comments cannot be read
    function backend:comments()
        return nil, "pomb is down"
    end
    output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(
        output:find(
            "Could not read the comments of " .. cards[2].id .. " " .. cards[2].name .. ".",
            1,
            true
        ),
        output
    )
end)

testing.test("stale reads no comments of a card it already lists or of a Done card", function()
    -- Age a stale Ready card, a fresh one and a fresh Done card
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.DONE,
    }, { 9, 1, 1 })
    local backend = fake(cards, times)

    -- Record every comment read
    local reads = {}
    function backend:comments(id)
        reads[#reads + 1] = id
        return {}
    end

    -- Expect a read only for the fresh Ready card
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "00000001  Ready  9d  unsized  Card 1"
    )
    testing.eq(reads, { cards[2].id })
end)

local function across(column, blocked_in)
    local cards, times = aged({ column }, { 1 })
    local far = aged({ blocked_in }, { 1 })
    local backend = fake(cards, times)
    backend.sibling = fake(far, {})
    backend.held = { { kind = "blocked_by", id = far[1].id, board = "ci" } }
    return backend, cards
end

testing.test("stale lists a card whose cross-board blocker is in progress or review", function()
    for _, started in ipairs({ support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.REVIEW }) do
        for _, waiting in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
            local backend, cards = across(waiting, started)
            local output = cmd_board.run("stale", {}, backend, NOW).output
            local heading = "blocker started on another board:\n"
            testing.ok(output:find(heading, 1, true), output)
            testing.ok(
                output:find(
                    cards[1].name .. " (blocked by ci:00000001 in " .. started .. ")",
                    1,
                    true
                ),
                output
            )
        end
    end
end)

testing.test("stale leaves a card whose cross-board blocker has not started", function()
    for _, idle in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
        local backend = across(support.COLUMN_NAME.BACKLOG, idle)
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(not output:find("blocker started", 1, true), output)
    end
end)

local UMBRELLA_HEADING = "umbrella waiting in Backlog for its children:"

local function umbrella_board(umbrella_column, child_column)
    local cards, times = aged({ umbrella_column, child_column }, { 1, 1 })
    local backend = fake(cards, times)
    function backend:family(id)
        if id == cards[2].id then
            return { parent = { id = cards[1].id, name = cards[1].name } }
        end
        return {}
    end
    return backend, cards
end

testing.test(
    "stale lists a Backlog umbrella whose child is in progress, review or verify",
    function()
        for _, started in ipairs({
            support.COLUMN_NAME.PROGRESS,
            support.COLUMN_NAME.REVIEW,
            support.COLUMN_NAME.VERIFY,
        }) do
            local backend, cards = umbrella_board(support.COLUMN_NAME.BACKLOG, started)
            local output = cmd_board.run("stale", {}, backend, NOW).output
            testing.ok(output:find(UMBRELLA_HEADING .. "\n", 1, true), output)
            testing.ok(
                output:find(cards[1].name .. " (child 00000002 in " .. started .. ")", 1, true),
                output
            )
        end
    end
)

testing.test("stale lists a Backlog umbrella whose children are done", function()
    local backend, cards = umbrella_board(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.DONE)
    cards[1].epic = { done = 1, total = 2 }
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(output:find(UMBRELLA_HEADING .. "\n", 1, true), output)
    testing.ok(output:find(cards[1].name .. " (1 of 2 children done)", 1, true), output)
end)

testing.test("stale leaves an umbrella whose children have not started", function()
    for _, idle in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
        local backend = umbrella_board(support.COLUMN_NAME.BACKLOG, idle)
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(not output:find("umbrella", 1, true), output)
    end
end)

testing.test("stale leaves an umbrella that is already in progress", function()
    local backend = umbrella_board(support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.PROGRESS)
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(not output:find("umbrella", 1, true), output)
end)

testing.test("stale warns when the epic of a started card cannot be read", function()
    local backend, cards = umbrella_board(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.PROGRESS)
    function backend:family()
        return nil, "pomb is down"
    end
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(
        output:find(
            "Could not read the epic of "
                .. cards[2].id
                .. " "
                .. cards[2].name
                .. ": pomb is down.",
            1,
            true
        ),
        output
    )
end)

testing.test("stale warns when the other board cannot be read and still finishes", function()
    -- Point the blocker at a board that is gone
    local backend, cards = across(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.PROGRESS)
    backend.held = { { kind = "blocked_by", id = cards[1].id, board = "gone" } }

    -- Expect a warning and the normal finish
    local result = cmd_board.run("stale", {}, backend, NOW)
    testing.eq(result.code, nil)
    testing.ok(
        result.output:find("Could not read blocker gone:00000001 of " .. cards[1].id, 1, true),
        result.output
    )
    testing.ok(result.output:find("No stale cards.", 1, true), result.output)

    -- Warn the same way for a blocker the other board does not hold
    backend.held =
        { { kind = "blocked_by", id = "ffffffff-aaaa-4aaa-8aaa-aaaaaaaaaaaa", board = "ci" } }
    result = cmd_board.run("stale", {}, backend, NOW)
    testing.ok(result.output:find("Could not read blocker ci:ffffffff", 1, true), result.output)
    testing.ok(result.output:find("%.\n?$"), result.output)
end)

testing.test("stale lists every needs:human card apart at any age, and never as stale", function()
    -- Label four cards of every age needs:human
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.READY,
    }, { 9, 20, 50, 60, 1 }, { {}, human, human, human, human })
    cards[2].color = nil

    -- Expect them listed apart from the stale card
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "00000001  Ready  9d  unsized  Card 1",
            "",
            "for the owner (needs:human):",
            "00000003  Blocked  50d  unsized  Card 3",
            "",
            "moved by the owner, remove needs:human:",
            "00000004  Done     60d  unsized  Card 4",
            "00000002  Backlog  20d  unsized  Card 2",
            "00000005  Ready    1d   unsized  Card 5",
            "",
            "unsized outside Icebox:",
            "00000002  Backlog  Card 2",
        }, "\n")
    )

    -- Expect a stale needs:human card listed apart and not as stale
    cards, times = aged({ support.COLUMN_NAME.READY }, { 9 }, { human })
    result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Ready  9d  unsized  Card 1"
    )
end)

testing.test("stale lists a needs:human card the owner moved to Done", function()
    local cards, times = aged({ support.COLUMN_NAME.DONE }, { 60 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Done  60d  unsized  Card 1"
    )
end)

testing.test("stale keeps a needs:human card in Blocked out of moved by the owner", function()
    local cards, times = aged({ support.COLUMN_NAME.BLOCKED }, { 50 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nfor the owner (needs:human):\n00000001  Blocked  50d  unsized  Card 1"
    )
end)

testing.test("stale lists an unlabelled open card whose newest comment is the owner's", function()
    -- Age five cards across the columns
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.READY,
    }, { 1, 0.5, 3, 4, 10 })
    local backend = fake(cards, times)

    -- Give each card a comment thread that ends in the owner or an agent
    local replies = {
        [cards[1].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "1" } },
        [cards[2].id] = {
            { actor = "human", at = "2026-01-01T00:00:00Z", body = "1" },
            { actor = "agent", at = "2026-01-02T00:00:00Z", body = "done" },
        },
        [cards[3].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "2" } },
        [cards[4].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "3" } },
        [cards[5].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "4" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect the open cards the owner answered last listed apart
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.eq(
        output,
        table.concat({
            "00000005  Ready  10d  unsized  Card 5",
            "",
            "asks nobody, add a needs label:",
            "00000003  Blocked  3d  unsized  Card 3",
            "",
            "newest comment is the owner's:",
            "00000003  Blocked  3d  unsized  Card 3",
            "00000001  Ready    1d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test(
    "stale lists the unsized cards outside Icebox at any age and leaves sized ones out",
    function()
        -- Leave four fresh cards unsized and one white
        local cards, times = aged({
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.DONE,
        }, { 0, 1, 2, 1, 1, 1 })
        cards[1].color = nil
        cards[3].color = "white"
        cards[4].color = nil
        cards[5].color = nil
        cards[6].color = nil

        -- Expect the unsized cards outside Icebox listed
        testing.eq(
            cmd_board.run("stale", {}, fake(cards, times), NOW).output,
            table.concat({
                "No stale cards.",
                "",
                "unsized outside Icebox:",
                "00000001  Backlog  Card 1",
                "00000003  Backlog  Card 3",
                "00000004  Ready    Card 4",
                "00000006  Done     Card 6",
            }, "\n")
        )

        -- Size them and expect none listed
        cards[1].color = "red"
        cards[3].color = "blue"
        cards[4].color = "green"
        cards[6].color = "green"
        testing.eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
    end
)

testing.test("stale lists a TODO file at the repo root", function()
    local root = support.sandbox({ ["TODO.md"] = "x\n", ["docs/TODO.md"] = "y\n" })
    local backend = fake({}, {})
    backend.root = root
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "No stale cards.\n\ntodo files, move their items onto cards:\nTODO.md\ndocs/TODO.md"
    )
end)

testing.test("stale prints no todo heading without a TODO file", function()
    local backend = fake({}, {})
    backend.root = support.sandbox({})
    testing.eq(cmd_board.run("stale", {}, backend, NOW).output, "No stale cards.")
    backend.root = nil
    testing.eq(cmd_board.run("stale", {}, backend, NOW).output, "No stale cards.")
end)

testing.test("stale names a card it could not date instead of skipping it", function()
    -- Build five cards and drop the entry time of three
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.READY,
    }, { 1, 1, 1, 1, 1 }, { {}, human, human, {}, {} })
    times[cards[1].id] = nil
    times[cards[2].id] = nil
    times[cards[3].id] = nil

    -- Expect each undated card named
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "No stale cards.\n\nCould not date "
            .. cards[1].id
            .. " Card 1.\nCould not date "
            .. cards[2].id
            .. " Card 2.\nCould not date "
            .. cards[3].id
            .. " Card 3."
    )
end)

testing.test("stale --days moves the limit", function()
    -- Age two Ready cards to 2 and 3 days
    local cards, times = aged({ support.COLUMN_NAME.READY, support.COLUMN_NAME.READY }, { 2, 3 })

    -- Raise the limit to 3 days
    local result = cmd_board.run("stale", { "--days", "3" }, fake(cards, times), NOW)
    testing.eq(result.output, "00000002  Ready  3d  unsized  Card 2")

    -- Lower it to 1 day
    result = cmd_board.run("stale", { "--days", "1" }, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "00000002  Ready  3d  unsized  Card 2\n00000001  Ready  2d  unsized  Card 1"
    )
end)

local function lead_cards()
    local lead, human = { "needs:lead" }, { "needs:lead", "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
    }, { 0, 0, 0, 0, 0, 0 }, { lead, lead, human, lead, lead, {} })
    for index, hours in ipairs({ 3, 0.5, 5, 5, 7, 9 }) do
        local at = NOW - hours * box.SECONDS_PER_HOUR
        times[cards[index].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", at)
    end
    return cards, times
end

testing.test("stale lists a Blocked needs:lead card past an hour, oldest first", function()
    local cards, times = lead_cards()
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "No stale cards.",
            "",
            "for the owner (needs:human):",
            "00000003  Blocked  0d  unsized  Card 3",
            "",
            "for a lead (needs:lead):",
            "00000005  Blocked  7h  unsized  Card 5",
            "00000001  Blocked  3h  unsized  Card 1",
            "",
            "asks nobody, add a needs label:",
            "00000006  Blocked  0d  unsized  Card 6",
        }, "\n")
    )
end)

testing.test("stale --lead-hours moves the bound and refuses a bad value", function()
    -- Age several Blocked needs:lead cards
    local cards, times = lead_cards()

    -- Raise the bound to 4 hours and expect only the older cards
    local result = cmd_board.run("stale", { "--lead-hours", "4" }, fake(cards, times), NOW)
    testing.ok(
        result.output:find(
            "for a lead (needs:lead):\n00000005  Blocked  7h  unsized  Card 5",
            1,
            true
        )
    )
    testing.ok(not result.output:find("Card 1", 1, true), result.output)

    -- Refuse a bad or missing value
    for _, word in ipairs({ "0", "x", "1.5", "" }) do
        testing.eq(cmd_board.run("stale", { "--lead-hours", word }, fake({}), NOW).code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--lead-hours" }, fake({}), NOW).code, 2)
end)

local FLIGHT_HEAD = "in flight, no claim and quiet for "

local function flight_cards()
    local columns = {
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.READY,
    }
    return aged(columns, { 2, 0.5, 3, 3 })
end

testing.test("stale lists an unclaimed in-flight card quiet for a day", function()
    local cards, times = flight_cards()
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "No stale cards.",
            "",
            FLIGHT_HEAD .. "24 hours:",
            "00000003  Verify       72h  unsized  Card 3",
            "00000001  In Progress  48h  unsized  Card 1",
        }, "\n")
    )
end)

testing.test("stale lists a stale in-flight card once", function()
    local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 10 })
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(result.output, "00000001  In Progress  10d  unsized  Card 1")
    testing.ok(not result.output:find(FLIGHT_HEAD, 1, true), result.output)
end)

testing.test("stale keeps an undated in-flight card off the flight list", function()
    local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 2 })
    times[cards[1].id] = nil
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(result.output, "No stale cards.\n\nCould not date " .. cards[1].id .. " Card 1.")
    testing.ok(not result.output:find(FLIGHT_HEAD, 1, true), result.output)
end)

testing.test("stale keeps a claimed or recently commented card off the flight list", function()
    local cards, times = flight_cards()
    cards[1].claimant = "dotfiles/implementer/a"
    local backend = fake(cards, times)
    backend.listed = { { actor = "agent", at = "2026-10-27T10:00:00Z", body = "status" } }
    local result = cmd_board.run("stale", {}, backend, NOW)
    testing.eq(result.output, "No stale cards.")
end)

testing.test("stale --flight-hours moves the bound and refuses a bad value", function()
    -- Age the in-flight cards
    local cards, times = flight_cards()

    -- Raise the bound to 60 hours and expect only the older cards
    local result = cmd_board.run("stale", { "--flight-hours", "60" }, fake(cards, times), NOW)
    testing.ok(result.output:find(FLIGHT_HEAD .. "60 hours:", 1, true), result.output)
    testing.ok(result.output:find("Card 3", 1, true), result.output)
    testing.ok(not result.output:find("Card 1", 1, true), result.output)

    -- Refuse a bad or missing value
    for _, word in ipairs({ "0", "x", "1.5", "" }) do
        testing.eq(cmd_board.run("stale", { "--flight-hours", word }, fake({}), NOW).code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--flight-hours" }, fake({}), NOW).code, 2)
end)

local function held_leads()
    -- Build four Blocked lead cards, one of them a run card
    local lead = { board.NEEDS_LEAD }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
    }, { 0, 0, 0, 0 }, { lead, { board.NEEDS_LEAD, board.RUN }, lead, lead })

    -- Date every card five hours back
    for _, card in ipairs(cards) do
        times[card.id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 5 * box.SECONDS_PER_HOUR)
    end

    -- Claim one card and let open cards block two
    cards[4].claimant = "someone"
    local backend = fake(cards, times)
    backend.blockers = { [cards[3].id] = true, [cards[4].id] = true }
    return backend
end

testing.test("stale lead rows leave out a run card", function()
    local result = cmd_board.run("stale", {}, held_leads(), NOW)
    testing.ok(not result.output:find("Card 2", 1, true), result.output)
    testing.ok(result.output:find("Card 1", 1, true), result.output)
end)

testing.test("stale lead rows leave out a card an open card blocks", function()
    local result = cmd_board.run("stale", {}, held_leads(), NOW)
    testing.ok(not result.output:find("Card 3", 1, true), result.output)
end)

testing.test("stale lead rows keep a claimed card that is blocked", function()
    local result = cmd_board.run("stale", {}, held_leads(), NOW)
    testing.ok(result.output:find("Card 4", 1, true), result.output)
end)

testing.test("stale lead rows leave out an epic with an open child", function()
    local backend = held_leads()
    local card = backend:cards()[1]
    card.epic = { done = 0, total = 1 }
    local result = cmd_board.run("stale", {}, backend, NOW)
    testing.ok(not result.output:find("Card 1", 1, true), result.output)
end)

testing.test("stale planner rows leave out a run card and keep a free one", function()
    -- Build a free planner card and a run planner card
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
    }, { 0, 0 }, { { board.NEEDS_PLANNER }, { board.NEEDS_PLANNER, board.RUN } })

    -- Date both five hours back
    for _, card in ipairs(cards) do
        times[card.id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 5 * box.SECONDS_PER_HOUR)
    end

    -- Expect only the free card listed
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.ok(result.output:find("Card 1", 1, true), result.output)
    testing.ok(not result.output:find("Card 2", 1, true), result.output)
end)

testing.test("stale refuses when the blockers of a lead card cannot be read", function()
    local backend = held_leads()
    backend.blocked_error = "pomb is down"
    local result = cmd_board.run("stale", {}, backend, NOW)
    testing.eq(result.code, 1)
end)
