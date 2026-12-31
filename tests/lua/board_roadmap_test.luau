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

-- Fake the board a project names as its roadmap board and count how often each other board opens
local function roadmap_world(parts)
    local opened = {}
    local reads = 0
    local broken = {
        done_columns = function()
            return nil, "stages gone"
        end,
    }
    local far = {
        stages = core.stages(
            { progress = FAR.PROGRESS, review = FAR.REVIEW, done = FAR.DONE },
            { FAR.DONE },
            nil,
            nil
        ),
    }
    local road = {
        stages = core.stages(nil, { COLUMN.DONE }, WAITING, nil),
        find = function()
            return true, nil
        end,
        cards = function()
            reads += 1
            if parts.icebox_error and reads > 1 then
                return nil, parts.icebox_error
            end
            return parts.cards, parts.cards_error
        end,
        family = function(_: any, id: string)
            if parts.family[id] then
                return parts.family[id]
            end
            return nil, `no family {id}`
        end,
        other_board = function(_: any, name: string)
            opened[name] = (opened[name] or 0) + 1
            if name == "ci" then
                return far, nil
            end
            if name == "broken" then
                return broken, nil
            end
            return nil, `no board {name}`
        end,
    }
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
    return backend, opened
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
