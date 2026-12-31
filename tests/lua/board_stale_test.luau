--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local board = require("@dev/cmd/board")
local core = require("@dev/board/core")
local support = require("./support")
local board_support = require("./board_support")

local Column = support.Column
local NAME = support.COLUMN_NAME
local HEADING = "started epic with no child in flight:"

local PLANNED = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
}, "\n")

local function dev(root, home, args)
    return support.dev(root, args, {
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            CLAUDE_SESSION_ID = "one",
            DEV_PASS_LOCK = home .. "/pass.lock",
        },
    })
end

local function local_board()
    -- Make a project on a local board and a home
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))

    -- Start the board with no turn card
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)
    local tracked = root .. "/.dev/board.json"
    support.drop_turn_card(fs.exists(tracked) and tracked or support.board_file(home, "mine"))

    -- Hand back the project and the home
    return root, home
end

local function added(out)
    return assert(out:match("added (%x+)"), out)
end

test("stale lists an epic whose children are all done", function()
    -- Add a child and an epic
    local root, home = local_board()
    local child = added((dev(root, home, {
        "board",
        "add",
        "Child",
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
    })))
    local epic = added((dev(root, home, {
        "board",
        "add",
        "Epic",
        "--column",
        Column.ICEBOX,
        "--size",
        "2",
        "--description",
        PLANNED,
    })))

    -- Make the child belong to the epic and leave it open
    dev(root, home, { "board", "epic", epic })
    dev(root, home, { "board", "link", child, "parent", epic })
    local out = dev(root, home, { "board", "stale" })
    ok(not out:find("ready to close", 1, true), out)

    -- Finish the child
    dev(root, home, { "board", "outcome", child, "--tick", "1", "--as", "r/reviewer" })
    dev(root, home, { "board", "move", child, Column.DONE })

    -- List the epic as ready to close
    out = dev(root, home, { "board", "stale" })
    ok(out:find("epic with every child Done, ready to close:\n", 1, true), out)
    ok(out:find(epic, 1, true), out)
end)

-- Build a board of one epic and the children the board lists, each in its own column
local function epic_board(epic_column, children)
    local columns = { epic_column }
    for _, child in ipairs(children) do
        columns[#columns + 1] = child.column
    end
    local days = {}
    for i = 1, #columns do
        days[i] = 1
    end
    local cards, times = board_support.aged(columns, days)
    cards[1].kind = core.Kind.EPIC
    local backend = board_support.fake(cards, times)
    local items = {}
    for i, child in ipairs(children) do
        items[i] = {
            id = cards[i + 1].id,
            name = cards[i + 1].name,
            column = child.column,
            board = child.board,
            done = cards[i + 1].done,
        }
    end
    function backend:family(id)
        if id == cards[1].id then
            return { epic = true, children = { done = 0, total = #items, items = items } }
        end
        return {}
    end
    return backend, cards
end

local function stalled(backend)
    return board.run("stale", {}, backend, board_support.NOW).output
end

local function blocked_by(id, board_name)
    return { kind = core.LinkKind.BLOCKED_BY, id = id, board = board_name }
end

-- Make a board answer the links of each card id from a table
local function link_cards(backend, by_id)
    function backend:links(id)
        return by_id[id] or {}
    end
end

-- Build the far board of a head blocker walk, one card in each column
local function far_board(columns)
    local cards = board_support.aged(columns, { 1, 1, 1 })
    return board_support.fake(cards, {}), cards
end

test("stale lists a started epic with no child in flight", function()
    -- Start the epic with a Done child and leave the other child waiting
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY } })

    -- Name the first open child as the head when none is blocked
    eq(
        stalled(backend),
        table.concat({
            "No stale cards.",
            "",
            HEADING,
            `00000001  {NAME.BACKLOG}  1d  unsized  {cards[1].name} (head blocker fake:00000003)`,
        }, "\n")
    )
end)

test("stale names the head blocker on another board", function()
    -- Block the waiting child on a Done card and then a Ready card of another board
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY } })
    local sibling, far = far_board({ NAME.DONE, NAME.READY })
    backend.sibling = sibling
    link_cards(backend, {
        [cards[3].id] = { blocked_by(far[1].id, "ci"), blocked_by(far[2].id, "ci") },
    })

    -- Name the open blocker of the other board, and stop at it
    local out = stalled(backend)
    ok(out:find(`{cards[1].name} (head blocker ci:00000002)`, 1, true), out)
end)

test("stale follows the blockers of a child across hops on its own board", function()
    -- Chain three waiting children, each blocked by the next
    local backend, cards = epic_board(NAME.BACKLOG, {
        { column = NAME.DONE },
        { column = NAME.READY },
        { column = NAME.READY },
        { column = NAME.READY },
    })
    link_cards(backend, {
        [cards[3].id] = { blocked_by(cards[4].id) },
        [cards[4].id] = { blocked_by(cards[5].id) },
    })

    -- Name the end of the chain
    local out = stalled(backend)
    ok(out:find(`{cards[1].name} (head blocker fake:00000005)`, 1, true), out)
end)

test("stale stops the head blocker at a blocker in flight", function()
    -- Block the child on a card of another board that is in progress and has a blocker itself
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY } })
    local sibling, far = far_board({ NAME.READY, NAME.PROGRESS, NAME.READY })
    backend.sibling = sibling
    link_cards(backend, { [cards[3].id] = { blocked_by(far[2].id, "ci") } })
    link_cards(sibling, { [far[2].id] = { blocked_by(far[3].id, "ci") } })

    -- Name the card in flight and none behind it
    local out = stalled(backend)
    ok(out:find(`{cards[1].name} (head blocker ci:00000002)`, 1, true), out)
end)

test("stale ends the head blocker walk at a cycle of blockers", function()
    -- Block each waiting child on the other
    local backend, cards = epic_board(
        NAME.BACKLOG,
        { { column = NAME.DONE }, { column = NAME.READY }, { column = NAME.READY } }
    )
    link_cards(backend, {
        [cards[3].id] = { blocked_by(cards[4].id) },
        [cards[4].id] = { blocked_by(cards[3].id) },
    })

    -- Name the second child, whose blocker the walk has seen
    local out = stalled(backend)
    ok(out:find(`{cards[1].name} (head blocker fake:00000004)`, 1, true), out)
end)

test("stale does not count a blocker in Release as open", function()
    -- Block the child on a card of another board that sits in Release
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY } })
    local sibling, far = far_board({ NAME.RELEASE })
    backend.sibling = sibling
    link_cards(backend, { [cards[3].id] = { blocked_by(far[1].id, "ci") } })

    -- Name the child itself
    local out = stalled(backend)
    ok(out:find(`{cards[1].name} (head blocker fake:00000003)`, 1, true), out)
end)

test("stale warns when the head blocker of a started epic cannot be read", function()
    -- Block the child on a card of a board that does not exist
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY } })
    local sibling, far = far_board({ NAME.READY })
    backend.sibling = sibling
    link_cards(backend, { [cards[3].id] = { blocked_by(far[1].id, "nowhere") } })
    local out = stalled(backend)
    ok(not out:find(HEADING, 1, true), out)
    local reason = "pomb has no board named nowhere"
    ok(
        out:find(
            `Could not read the head blocker of {cards[1].id} {cards[1].name}: {reason}.`,
            1,
            true
        ),
        out
    )

    -- Warn when the token cannot open the board
    link_cards(backend, { [cards[3].id] = { blocked_by(far[1].id, "ci") } })
    function sibling:find()
        return false
    end
    out = stalled(backend)
    ok(out:find("the token cannot open the board ci.", 1, true), out)
end)

test("stale warns when the board of a child of a started epic cannot be opened", function()
    -- List a child on another board that the token cannot open
    local backend, cards =
        epic_board(NAME.BACKLOG, { { column = NAME.DONE }, { column = NAME.READY, board = "ci" } })
    backend.sibling = far_board({ NAME.READY })
    function backend.sibling:find()
        return false
    end

    -- Warn and list no epic
    local out = stalled(backend)
    ok(not out:find(HEADING, 1, true), out)
    local who = `{cards[1].id} {cards[1].name}`
    ok(
        out:find(
            `Could not read the board of a child of {who}: the token cannot open the board ci.`,
            1,
            true
        ),
        out
    )
end)

test("stale skips an epic with a child in flight", function()
    -- Leave out an epic with a child in progress, review or verify
    for _, flying in ipairs({ NAME.PROGRESS, NAME.REVIEW, NAME.VERIFY }) do
        local backend = epic_board(NAME.BACKLOG, { { column = NAME.READY }, { column = flying } })
        local out = stalled(backend)
        ok(not out:find(HEADING, 1, true), out)
    end

    -- Leave out a Done epic
    local backend = epic_board(NAME.DONE, { { column = NAME.DONE }, { column = NAME.READY } })
    local out = stalled(backend)
    ok(not out:find(HEADING, 1, true), out)

    -- Leave out an epic that is not started
    backend = epic_board(NAME.BACKLOG, { { column = NAME.READY }, { column = NAME.BACKLOG } })
    out = stalled(backend)
    ok(not out:find(HEADING, 1, true), out)
end)
