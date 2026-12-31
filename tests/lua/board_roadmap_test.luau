--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local support = require("./support")
local board_sandbox_support = require("./board_sandbox_support")
local dev = board_sandbox_support.dev
local COLUMN = support.COLUMN_NAME

local FAR = { PROGRESS = "Doing", REVIEW = "Checking", DONE = "Closed" }
local WAITING = "Waiting"
local ROADMAP_SETTING = table.concat({ "[board.roadmap]", 'board = "roadmap"', "" }, "\n")

local function epic_id(number)
    return string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", number)
end

-- Build an epic card of the roadmap board, listed in the column given
local function epic_card(number, name, column, done)
    return {
        id = epic_id(number),
        name = name,
        kind = core.Kind.EPIC,
        column = column or COLUMN.BACKLOG,
        done = done,
        labels = {},
    }
end

-- Name a card of a world by a number, apart from the ids of the epics
local function card_id(number)
    return string.format("%08d-cccc-4ccc-8ccc-cccccccccccc", number)
end

-- Build a card the reader of a board returns, open unless done is set
local function plain_card(number, column, done)
    return { id = card_id(number), name = "card", column = column, done = done, labels = {} }
end

-- Build a held child of an epic on the roadmap board
local function held_child(number)
    return { id = card_id(number), name = "held", column = COLUMN.BLOCKED, done = false }
end

-- Build a blocked_by link to a card, on the board given or on the card's own
local function blocked_by(number, board)
    return { kind = core.LinkKind.BLOCKED_BY, id = card_id(number), board = board }
end

-- Fake the reads of one board's cards and links, and count each one in reads
local function reading(name, side, reads)
    local function count(key)
        reads[key] = (reads[key] or 0) + 1
    end
    return {
        find = function()
            return true, nil
        end,
        card = function(_: any, id: string)
            count(`card {name} {id}`)
            local found = side and side.cards and side.cards[id]
            if found then
                return found, nil
            end
            return nil, `no card {id}`
        end,
        links = function(_: any, id: string)
            count(`links {name} {id}`)
            return side and side.links and side.links[id] or {}, nil
        end,
    }
end

-- Fake the board a project names as its roadmap board and count how often each other board opens
local function roadmap_world(parts)
    local opened = {}
    local reads = 0
    local card_reads = {}
    local broken = {
        done_columns = function()
            return nil, "stages gone"
        end,
    }
    local far = reading("ci", parts.world and parts.world.ci, card_reads)
    far.stages = core.stages(
        { progress = FAR.PROGRESS, review = FAR.REVIEW, done = FAR.DONE },
        { FAR.DONE },
        nil,
        nil
    )
    local road = reading("roadmap", parts.world and parts.world.roadmap, card_reads)
    road.stages = core.stages(nil, { COLUMN.DONE }, WAITING, nil)
    road.cards = function()
        reads += 1
        if parts.icebox_error and reads > 1 then
            return nil, parts.icebox_error
        end
        return parts.cards, parts.cards_error
    end
    road.family = function(_: any, id: string)
        if parts.family[id] then
            return parts.family[id]
        end
        return nil, `no family {id}`
    end
    road.other_board = function(_: any, name: string)
        opened[name] = (opened[name] or 0) + 1
        if name == "ci" then
            return far, nil
        end
        if name == "broken" then
            return broken, nil
        end
        return nil, `no board {name}`
    end
    local root = support.sandbox({ [".dev/config.toml"] = ROADMAP_SETTING }, {})
    local backend = {
        root = root,
        loaded = true,
        stages = core.stages(nil, { COLUMN.DONE }, WAITING, nil),
        other_board = function(_: any, name: string)
            if name == "roadmap" then
                return road, nil
            end
            return nil, `no board {name}`
        end,
    }
    return backend, opened, card_reads
end

-- Run the roadmap command against a fake with no user config
local function roadmap_of(backend)
    local result
    support.with_user_config("", function()
        result = board.run("roadmap", {}, backend)
    end)
    return result
end

test("roadmap prints the ranked epics top first", function()
    -- Seed two ranked epics, a closed one, a card that is no epic and one outside the Backlog
    local empty_counts = "   in flight 0, landed 0, ready 0, held 0, not planned 0"
    local plain = { id = epic_id(9), name = "plain", column = COLUMN.BACKLOG, labels = {} }
    local backend = roadmap_world({
        cards = {
            plain,
            epic_card(8, "closed", COLUMN.BACKLOG, true),
            epic_card(7, "seven", COLUMN.BACKLOG),
            epic_card(6, "ready", COLUMN.READY),
            epic_card(3, "three", COLUMN.BACKLOG),
        },
        family = {
            [epic_id(7)] = { epic = true, children = { done = 2, total = 5, items = {} } },
            [epic_id(3)] = { epic = true },
        },
    })

    -- Check the epics print in column order with rank, id, name and done of total
    local result = roadmap_of(backend)
    eq(result.code, nil, result.message)
    eq(
        result.output,
        table.concat({
            "1. 00000007 seven: 2 of 5 done",
            empty_counts,
            "2. 00000003 three: 0 of 0 done",
            empty_counts,
            "Icebox epics: 0",
        }, "\n")
    )
end)

test("roadmap counts each open child by the stage of its board", function()
    -- Seed one epic with a child in every stage, on its own board, on a far board and on none
    local items = {}
    local function child(column, board, done)
        items[#items + 1] =
            { id = `c{#items}`, name = "child", column = column, board = board, done = done }
    end
    child(COLUMN.PROGRESS)
    child(COLUMN.REVIEW)
    child(COLUMN.VERIFY)
    child(COLUMN.RELEASE)
    child(COLUMN.READY)
    child(COLUMN.BLOCKED)
    child(WAITING)
    child(COLUMN.BACKLOG)
    child(COLUMN.ICEBOX)
    child(nil)
    child(COLUMN.DONE, nil, true)
    child(FAR.PROGRESS, "ci")
    child(FAR.REVIEW, "ci")
    child(COLUMN.READY, "nowhere")
    child(COLUMN.READY, "nowhere")
    child(COLUMN.READY, "broken")
    local backend, opened = roadmap_world({
        cards = { epic_card(1, "wide", COLUMN.BACKLOG) },
        family = {
            [epic_id(1)] = { epic = true, children = { done = 1, total = #items, items = items } },
        },
    })

    -- Check every open child lands in one count and a board that cannot be opened is unread
    local result = roadmap_of(backend)
    eq(result.code, nil, result.message)
    eq(
        result.output,
        table.concat({
            "1. 00000001 wide: 1 of 16 done",
            "   in flight 5, landed 1, ready 1, held 2, not planned 3, unread 3",
            "Icebox epics: 0",
        }, "\n")
    )

    -- Check each other board opened once however many children it holds
    eq(opened, { ci = 1, nowhere = 1, broken = 1 })
end)

-- Run the roadmap on one epic whose held children and cards come from the world given
local function held_report(items, world)
    local backend, _, card_reads = roadmap_world({
        cards = { epic_card(1, "wide", COLUMN.BACKLOG) },
        family = {
            [epic_id(1)] = { epic = true, children = { done = 0, total = #items, items = items } },
        },
        world = world,
    })
    local result = roadmap_of(backend)
    eq(result.code, nil, result.message)
    return result.output, card_reads
end

test("roadmap names the head of a blocker chain", function()
    -- Hold one child by a card on another board that a second card of that board holds
    local out = held_report({ held_child(11) }, {
        roadmap = { links = { [card_id(11)] = { blocked_by(12, "ci") } } },
        ci = {
            cards = {
                [card_id(12)] = plain_card(12, FAR.REVIEW),
                [card_id(13)] = plain_card(13, FAR.PROGRESS),
            },
            links = { [card_id(12)] = { blocked_by(13) } },
        },
    })

    -- Check the head of the chain is named with its board, id, column and the children it holds up
    eq(
        out,
        table.concat({
            "1. 00000001 wide: 0 of 1 done",
            "   in flight 0, landed 0, ready 0, held 1, not planned 0",
            `   held by ci 00000013 {FAR.PROGRESS} holds 1`,
            "Icebox epics: 0",
        }, "\n")
    )
end)

test("roadmap follows a chain four links and skips a done blocker", function()
    -- Hold a child by a chain of five cards, one by two blockers of which the first is done, and
    -- one by a done blocker alone
    local out = held_report({ held_child(11), held_child(12), held_child(13) }, {
        roadmap = {
            cards = {
                [card_id(21)] = plain_card(21, COLUMN.READY),
                [card_id(22)] = plain_card(22, COLUMN.READY),
                [card_id(23)] = plain_card(23, COLUMN.READY),
                [card_id(24)] = plain_card(24, COLUMN.READY),
                [card_id(25)] = plain_card(25, COLUMN.READY),
                [card_id(30)] = plain_card(30, COLUMN.DONE, true),
                [card_id(31)] = plain_card(31, COLUMN.READY),
            },
            links = {
                [card_id(11)] = { blocked_by(21) },
                [card_id(21)] = { blocked_by(22) },
                [card_id(22)] = { blocked_by(23) },
                [card_id(23)] = { blocked_by(24) },
                [card_id(24)] = { blocked_by(25) },
                [card_id(12)] = { blocked_by(30), blocked_by(31) },
                [card_id(13)] = { blocked_by(30) },
            },
        },
    })

    -- Check the long chain ends at its fourth link and the child with only a done blocker has none
    local expect = `   held by roadmap 00000024 {COLUMN.READY} holds 1, `
        .. `roadmap 00000031 {COLUMN.READY} holds 1`
    eq(out:match("[^\n]*held by[^\n]*"), expect)
end)

test("roadmap ends a chain at a cycle and skips a blocker it cannot read", function()
    -- Hold one child by a chain that leads back to it, and one by an unknown card and a known one
    local out = held_report({ held_child(11), held_child(12) }, {
        roadmap = {
            cards = {
                [card_id(11)] = plain_card(11, COLUMN.READY),
                [card_id(21)] = plain_card(21, COLUMN.READY),
                [card_id(22)] = plain_card(22, COLUMN.READY),
                [card_id(23)] = plain_card(23, COLUMN.READY),
            },
            links = {
                [card_id(11)] = { blocked_by(21) },
                [card_id(21)] = { blocked_by(22) },
                [card_id(22)] = { blocked_by(11) },
                [card_id(12)] = { blocked_by(90), blocked_by(23) },
            },
        },
    })

    -- Check the cycle ends at the last card before it closes and the unknown card is passed over
    local expect = `   held by roadmap 00000022 {COLUMN.READY} holds 1, `
        .. `roadmap 00000023 {COLUMN.READY} holds 1`
    eq(out:match("[^\n]*held by[^\n]*"), expect)
end)

test("roadmap names a landed blocker as a head", function()
    -- Hold a child by a card in the Release stage that is held in turn by an open card
    local out, card_reads = held_report({ held_child(11) }, {
        roadmap = {
            cards = {
                [card_id(12)] = plain_card(12, COLUMN.RELEASE),
                [card_id(13)] = plain_card(13, COLUMN.READY),
            },
            links = {
                [card_id(11)] = { blocked_by(12) },
                [card_id(12)] = { blocked_by(13) },
            },
        },
    })

    -- Check the landed card is the head and the walk reads nothing past it
    eq(out:match("[^\n]*held by[^\n]*"), `   held by roadmap 00000012 {COLUMN.RELEASE} holds 1`)
    eq(card_reads[`links roadmap {card_id(12)}`], nil)
    eq(card_reads[`card roadmap {card_id(13)}`], nil)
end)

test("roadmap prints at most three heads", function()
    -- Hold seven children by four heads, the first met held by one child and the most by three
    local items = {}
    local links = {}
    local cards = {}
    local function hold(child, head)
        items[#items + 1] = held_child(child)
        links[card_id(child)] = { blocked_by(head) }
        cards[card_id(head)] = plain_card(head, COLUMN.READY)
    end
    hold(11, 51)
    hold(12, 52)
    hold(13, 54)
    hold(14, 53)
    hold(15, 52)
    hold(16, 53)
    hold(17, 53)
    local out = held_report(items, { roadmap = { cards = cards, links = links } })

    -- Check the heads come most held first, a tie in the order met, and the fourth is left out
    eq(
        out:match("[^\n]*held by[^\n]*"),
        table.concat({
            `   held by roadmap 00000053 {COLUMN.READY} holds 3`,
            `roadmap 00000052 {COLUMN.READY} holds 2`,
            `roadmap 00000051 {COLUMN.READY} holds 1`,
        }, ", ")
    )
end)

test("roadmap reads no card twice in one call", function()
    -- Hold three children of two epics by one card that another card holds
    local items = { held_child(11), held_child(12) }
    local backend, _, card_reads = roadmap_world({
        cards = { epic_card(1, "one", COLUMN.BACKLOG), epic_card(2, "two", COLUMN.BACKLOG) },
        family = {
            [epic_id(1)] = { epic = true, children = { done = 0, total = 2, items = items } },
            [epic_id(2)] = {
                epic = true,
                children = { done = 0, total = 1, items = { held_child(13) } },
            },
        },
        world = {
            roadmap = {
                cards = {
                    [card_id(21)] = plain_card(21, COLUMN.READY),
                    [card_id(22)] = plain_card(22, COLUMN.READY),
                },
                links = {
                    [card_id(11)] = { blocked_by(21) },
                    [card_id(12)] = { blocked_by(21) },
                    [card_id(13)] = { blocked_by(21) },
                    [card_id(21)] = { blocked_by(22) },
                },
            },
        },
    })

    -- Check both epics name the same head and every card and list of links was read once
    local result = roadmap_of(backend)
    eq(result.code, nil, result.message)
    local _, named = result.output:gsub(`held by roadmap 00000022 {COLUMN.READY} holds`, "")
    eq(named, 2)
    local seen = 0
    for key, count in pairs(card_reads) do
        eq(count, 1, key)
        seen += 1
    end
    eq(seen, 7)
end)

test("roadmap ends with the count of epics in the Icebox", function()
    -- Seed two epics in the Icebox, a closed one, a card that is no epic and a ranked epic
    local plain = { id = epic_id(9), name = "plain", column = COLUMN.ICEBOX, labels = {} }
    local backend = roadmap_world({
        cards = {
            epic_card(1, "ranked", COLUMN.BACKLOG),
            epic_card(2, "idea", COLUMN.ICEBOX),
            epic_card(3, "older idea", COLUMN.ICEBOX),
            epic_card(4, "closed idea", COLUMN.ICEBOX, true),
            plain,
        },
        family = { [epic_id(1)] = { epic = true } },
    })

    -- Check the last line counts only the open epics of the Icebox
    eq(roadmap_of(backend).output:match("[^\n]+$"), "Icebox epics: 2")
end)

test("roadmap fails when a read of the roadmap board fails", function()
    -- Fail the open cards read of the roadmap board
    local backend = roadmap_world({ cards_error = "Pomb answered 500: no message.", family = {} })

    -- Check the command exits 1 with the reason
    local result = roadmap_of(backend)
    eq(result.code, 1)
    ok(result.message:find("Pomb answered 500", 1, true), result.message)

    -- Fail the children read of a ranked epic
    backend = roadmap_world({ cards = { epic_card(1, "lost", COLUMN.BACKLOG) }, family = {} })
    result = roadmap_of(backend)
    eq(result.code, 1)
    ok(result.message:find("No family", 1, true), result.message)

    -- Fail the Icebox read that follows a good read of the ranked epics
    backend = roadmap_world({
        cards = { epic_card(1, "fine", COLUMN.BACKLOG) },
        family = { [epic_id(1)] = { epic = true } },
        icebox_error = "Pomb answered 503: later.",
    })
    result = roadmap_of(backend)
    eq(result.code, 1)
    ok(result.message:find("Pomb answered 503", 1, true), result.message)
end)

test("roadmap exits 1 with no roadmap board set", function()
    -- Set up a local board whose project names no roadmap board
    local root, home = board_sandbox_support.local_sandbox()

    -- Check the command exits 1 and names the setting
    local out, code = dev(root, home, { "board", "roadmap" })
    eq(code, 1, out)
    ok(out:find(epics.ROADMAP_KEY, 1, true), out)

    -- Name a roadmap board the local board cannot open and check it exits 1 and names the setting
    local project = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
    root, home = board_sandbox_support.sandbox({ project = project .. ROADMAP_SETTING })
    out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    out, code = dev(root, home, { "board", "roadmap" })
    eq(code, 1, out)
    ok(out:find(epics.ROADMAP_KEY, 1, true), out)
end)

test("roadmap takes no argument", function()
    -- Set up a local board
    local root, home = board_sandbox_support.local_sandbox()

    -- Check an extra word is a usage error
    local out, code = dev(root, home, { "board", "roadmap", "extra" })
    eq(code, 2, out)
end)
