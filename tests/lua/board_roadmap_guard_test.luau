--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local core = require("@dev/board/core")
local board = require("@dev/cmd/board")
local os = require("@dev/os")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local as_agent = board_support.as_agent
local fake = board_support.fake
local new_card_args = board_support.new_card_args
local sample = board_support.sample

local IMPLEMENTER = "dev/implementer/8054cdd1"
local SETTING = table.concat({ "[board.roadmap]", 'board = "roadmap"', "" }, "\n")
local COLUMN = support.Column
local COLUMN_NAME = support.COLUMN_NAME
local SOURCE = "Chip, 2026-12-31: the roadmap epic goes first"
local DECISION = { kind = core.NoteKind.DECISION }
local NAMES_THE_BOARD = "The board roadmap is the roadmap board"
local NAMES_THE_FLAG = "only with --source TEXT and the words of the owner"

-- Give the sample cards a ticked outcome on the first, so it may enter Backlog and Done
local function planned_cards()
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = true } }
    return cards
end

-- Fake a project board and the roadmap board its setting names, each with one card of its own
local function world(road_cards)
    local root = support.sandbox({ [".dev/config.toml"] = SETTING }, {})
    local work = fake(planned_cards())
    local road = fake(road_cards or planned_cards())
    work.root = root
    road.root = root
    function work:describe()
        return "pomb work"
    end
    function road:describe()
        return "pomb roadmap"
    end
    function work:other_board(name)
        if name == "roadmap" then
            return road, nil
        end
        return nil, `no board {name}`
    end
    function road:other_board(name)
        if name == "roadmap" then
            return self, nil
        end
        return nil, `no board {name}`
    end
    function work:move_to_board(id, target, column)
        work.calls[#work.calls + 1] = { "move_to_board", id, target, column }
        return true
    end
    return work, road
end

-- Give the words of a planned card that goes in the column given
local function with_column(column)
    local args = new_card_args()
    table.insert(args, "--column")
    table.insert(args, column)
    return args
end

-- Make the project board of a world a board whose setting names no other board than itself
local function off_roadmap(work)
    function work:describe()
        return "pomb elsewhere"
    end
    function work:other_board()
        return nil, "no board"
    end
    return work
end

-- Run a board subcommand under an agent name, with no user config to override the setting
local function run_as(name, sub, argv, backend)
    local result
    support.with_user_config("", function()
        as_agent(name, function()
            result = board.run(sub, argv, backend)
        end)
    end)
    return result
end

-- Run a board subcommand as a person, whose name has no role and whose standard input is a terminal
local function run_as_person(sub, argv, backend)
    local real = os.isatty
    os.isatty = function()
        return true
    end
    local passed, result = pcall(run_as, "", sub, argv, backend)
    os.isatty = real
    assert(passed, result)
    return result
end

-- Expect the one sentence that names the board and the flag, and no write
local function expect_refused(result, backend, label)
    local seen = `{label or ""}: {result.message or result.output}`
    eq(result.code, 1, seen)
    ok(result.message:find(NAMES_THE_BOARD, 1, true), seen)
    ok(result.message:find(NAMES_THE_FLAG, 1, true), seen)
    eq(#backend.calls, 0)
end

test("add files into the roadmap Icebox under an agent name", function()
    for _, name in ipairs({ IMPLEMENTER, LEAD }) do
        -- Add to the roadmap board with no column
        local _, road = world()
        local result = run_as(name, "add", { "X" }, road)

        -- Expect the card in the Icebox
        ok(result.output:find("^added "), result.message or result.output)
        eq(road.calls[1][1], "add")
        eq(road.calls[1][3], COLUMN_NAME.ICEBOX)

        -- Add with a column other than the Icebox, and expect the refusal
        local _, strict = world()
        expect_refused(run_as(name, "add", { "X", "--column", COLUMN.BACKLOG }, strict), strict)
        expect_refused(run_as(name, "add", { "X", "--column", COLUMN.READY }, strict), strict)

        -- Add through --board from the project board, and expect the card in the roadmap Icebox
        local via, via_road = world()
        local through = run_as(name, "add", { "X", "--board", "roadmap" }, via)
        ok(through.output and through.output:find("^added "), through.message)
        eq(via_road.calls[1][1], "add")
        eq(via_road.calls[1][3], COLUMN_NAME.ICEBOX)
        eq(#via.calls, 0)

        -- Add through --board into the Backlog, and expect the refusal and no write
        local refused =
            run_as(name, "add", { "X", "--board", "roadmap", "--column", COLUMN.BACKLOG }, via)
        eq(refused.code, 1)
        ok(refused.message:find(NAMES_THE_BOARD, 1, true), refused.message)
        eq(#via_road.calls, 1)
    end
end)

test("add keeps Backlog as the default column on a board that is not the roadmap board", function()
    -- Add to a project board whose setting names another board
    local work = off_roadmap(world())
    local result = run_as(IMPLEMENTER, "add", new_card_args(), work)

    -- Expect the card in Backlog with no refusal
    ok(result.output:find("^added "), result.message or result.output)
    eq(work.calls[1][3], COLUMN_NAME.BACKLOG)
end)

test("move into the roadmap board is Icebox only under an agent name", function()
    -- Move a card of the project board into the Icebox of the roadmap board
    local work = world()
    local result =
        run_as(IMPLEMENTER, "move", { "11111111-a", COLUMN.ICEBOX, "--to-board", "roadmap" }, work)

    -- Expect the move across
    eq(result.output, "moved 11111111 to icebox on board roadmap")
    eq(work.calls[#work.calls], { "move_to_board", ID_A, "roadmap", COLUMN.ICEBOX })

    -- Move into any other column of the roadmap board, and expect the refusal and no write
    for _, column in ipairs({ COLUMN.BACKLOG, COLUMN.READY, COLUMN.DONE }) do
        local other, other_road = world()
        local refused =
            run_as(IMPLEMENTER, "move", { "11111111-a", column, "--to-board", "roadmap" }, other)
        expect_refused(refused, other, column)
        eq(#other_road.calls, 0)
    end
end)

test("a move or a discard on the roadmap board is refused under an agent name", function()
    -- Move and discard a card of the roadmap board, by flag and by card word
    local attempts = {
        { "move", { "11111111-a", COLUMN.ICEBOX }, "road" },
        { "move", { "11111111-a", COLUMN.BACKLOG, "--source", SOURCE }, "road" },
        { "move", { "roadmap:11111111-a", COLUMN.BACKLOG }, "work" },
        { "move", { "11111111-a", COLUMN.BACKLOG, "--board", "roadmap" }, "work" },
        { "move", { "11111111-a", COLUMN.ICEBOX, "--to-board", "other" }, "road" },
        { "discard", { "11111111-a", "--reason", "dropped" }, "road" },
        { "discard", { "roadmap:11111111-a" }, "work" },
        { "discard", { "11111111-a", "--board", "roadmap", "--source", SOURCE }, "work" },
    }
    for _, attempt in ipairs(attempts) do
        local work, road = world()
        local backend = if attempt[3] == "road" then road else work
        local result = run_as(IMPLEMENTER, attempt[1], attempt[2], backend)

        -- Expect the refusal, and no write on either board
        expect_refused(result, backend, attempt[1] .. " " .. table.concat(attempt[2], " "))
        eq(#road.calls, 0)
        eq(#work.calls, 0)
    end
end)

test("a lead moves a card into the roadmap Backlog with source", function()
    -- Move a card into the Backlog of the roadmap board with the owner's words
    local _, road = world()
    local result = run_as(LEAD, "move", { "11111111-a", COLUMN.BACKLOG, "--source", SOURCE }, road)

    -- Expect the move, then the words as a decision note
    eq(result.output, "moved 11111111 to Backlog")
    eq(road.calls[#road.calls - 1][1], "move")
    eq(road.calls[#road.calls - 1][3], COLUMN_NAME.BACKLOG)
    eq(road.calls[#road.calls], { "note", ID_A, SOURCE, DECISION })

    -- Move a card of the project board in with --to-board, and expect the note over there
    local work, other = world()
    result = run_as(
        LEAD,
        "move",
        { "11111111-a", COLUMN.BACKLOG, "--to-board", "roadmap", "--source", SOURCE },
        work
    )
    eq(result.output, "moved 11111111 to backlog on board roadmap")
    eq(other.calls[#other.calls], { "note", ID_A, SOURCE, DECISION })
end)

test("a lead move into the roadmap Backlog without source is refused", function()
    -- Move with no source, a blank one and one that goes to another column
    local attempts = {
        { "11111111-a", COLUMN.BACKLOG },
        { "11111111-a", COLUMN.BACKLOG, "--source", "  " },
        { "11111111-a", COLUMN.READY, "--source", SOURCE },
        { "11111111-a", COLUMN.ICEBOX, "--source", SOURCE },
    }
    for _, argv in ipairs(attempts) do
        local _, road = world()
        local result = run_as(LEAD, "move", argv, road)

        -- Expect the sentence that names the board and the flag, and no write
        expect_refused(result, road, table.concat(argv, " "))
    end

    -- Discard with no source and with a blank one, and expect the same refusal
    for _, argv in ipairs({ { "11111111-a" }, { "11111111-a", "--source", "  " } }) do
        local _, road = world()
        expect_refused(run_as(LEAD, "discard", argv, road), road, table.concat(argv, " "))
    end
end)

test("source on a board that is not the roadmap board is a usage error", function()
    -- Pass the flag to move and to discard on a board whose setting names another board
    for _, attempt in ipairs({
        { "move", { "11111111-a", COLUMN.BACKLOG, "--source", SOURCE } },
        { "discard", { "11111111-a", "--source", SOURCE } },
    }) do
        local work = off_roadmap(world())
        local result = run_as(LEAD, attempt[1], attempt[2], work)

        -- Expect exit 2 with the sentence that names the flag, and no write
        eq(result.code, 2, attempt[1])
        ok(result.message:find("The --source flag goes only with a move or a discard", 1, true))
        eq(#work.calls, 0)
    end
end)

test("a move that cannot post its source note still moves and warns", function()
    -- Refuse the note on the roadmap board
    local _, road = world()
    road.note_refusal = "the board is read-only"
    local result = run_as(LEAD, "move", { "11111111-a", COLUMN.BACKLOG, "--source", SOURCE }, road)

    -- Expect the move done, exit 0 and a warning that names the lost note
    eq(result.output, "moved 11111111 to Backlog")
    eq(result.code, nil)
    eq(#result.warnings, 1)
    ok(result.warnings[1]:find("Moved, but the source note was not posted.", 1, true))
    ok(result.warnings[1]:find("board is read-only", 1, true), result.warnings[1])
end)

test("a person at a terminal ranks a roadmap card", function()
    -- Add, move and discard on the roadmap board with no flag and no role
    local _, road = world()
    local added = run_as_person("add", with_column(COLUMN.BACKLOG), road)
    ok(added.output:find("^added "), added.message or added.output)
    eq(road.calls[1][3], COLUMN_NAME.BACKLOG)
    local default = run_as_person("add", new_card_args(), road)
    ok(default.output:find("^added "), default.message or default.output)
    eq(road.calls[2][3], COLUMN_NAME.BACKLOG)
    local moved = run_as_person("move", { "11111111-a", COLUMN.BACKLOG }, road)
    eq(moved.output, "moved 11111111 to Backlog")
    eq(run_as_person("discard", { "11111111-a" }, road).output, "discarded 11111111")

    -- Give the words and expect them posted as a note, as for a lead
    local _, other = world()
    local result =
        run_as_person("move", { "11111111-a", COLUMN.BACKLOG, "--source", SOURCE }, other)
    eq(result.output, "moved 11111111 to Backlog")
    eq(other.calls[#other.calls], { "note", ID_A, SOURCE, DECISION })
end)

test("a lead closes a roadmap card only with a source", function()
    -- Move a card to Done and discard it with no source, and expect the refusal
    local _, road = world()
    expect_refused(run_as(LEAD, "move", { "11111111-a", COLUMN.DONE }, road), road)
    expect_refused(run_as(LEAD, "discard", { "11111111-a" }, road), road)

    -- Move it to Done with the words, and expect the move then the note
    local result = run_as(LEAD, "move", { "11111111-a", COLUMN.DONE, "--source", SOURCE }, road)
    eq(result.output, "moved 11111111 to Done")
    eq(road.calls[#road.calls - 1], { "move", ID_A, COLUMN_NAME.DONE })
    eq(road.calls[#road.calls], { "note", ID_A, SOURCE, DECISION })

    -- Discard another card with the words, and expect the note as the last step
    local _, second = world()
    result = run_as(LEAD, "discard", { "11111111-a", "--source", SOURCE }, second)
    eq(result.output, "discarded 11111111")
    eq(
        second.calls[#second.calls],
        { "note", ID_A, SOURCE, { agent = true, kind = DECISION.kind } }
    )
end)
