--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local box = require("@dev/cmd/box")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local dev_os = require("@dev/os")
local json = require("@dev/json")
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local pomb = require("@dev/board/pomb")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local dev = board_sandbox_support.dev
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local FLYING_ID = "44444444-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local new_card_args = board_support.new_card_args
local NOW = board_support.NOW
local aged = board_support.aged
local LOCAL_PROJECT = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
local COLUMN = support.COLUMN_NAME
local CAP_THREE = table.concat({ "[board.epics]", "max_started = 3", "" }, "\n")
local CAP_ONE = table.concat({ "[board.epics]", "max_started = 1", "" }, "\n")

-- The stage columns of the other board in the fakes, none of which share a name with this board's
local FAR = { PROGRESS = "Doing", REVIEW = "Checking", DONE = "Closed" }
local WAITING = "Waiting"

-- What `next` and `session` print under a child of the epic in the seeded family
local EPIC_LINE = "epic 00000001 card1: 0 of 3 done, 2 Ready\n"
local IN_FLIGHT = "epics in flight:\n  00000001 card1: 0 of 3 done, 1 Progress, 2 Ready"

test("next shows the top card or says none", function()
    local result = cmd_board.run("next", {}, fake(sample()))
    eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs  0 comments, 0 the owner's")
    result = cmd_board.run("next", {}, fake({}))
    eq(result.output, "No ready cards.")
end)

test(
    "next prints the card and warns on stderr about a card in flight with a shared path",
    function()
        -- Seed a Ready card, a card in flight that holds its folder and a Ready card with its file
        local export = board_sandbox_support.export_with_files("src/a.rs", {
            { id = FLYING_ID, column = "progress", files = "src" },
            { id = ID_C, column = "ready", files = "src/a.rs" },
        })
        local root, home = board_sandbox_support.sandbox({ export = export })

        -- Ask for the next card
        local out, code, errors = dev(root, home, { "board", "next" }, { split = true })

        -- Check the card still prints and only the card in flight is warned about
        eq(code, 0, errors)
        ok(out:find("11111111  Ready", 1, true), out)
        eq(
            errors,
            "Warning: card 44444444 in In Progress lists src, which overlaps src/a.rs of this card.\n"
        )
    end
)

test("next warns about nothing when no card in flight shares a path", function()
    -- Seed a Ready card with a file and a card in flight with another
    local export = board_sandbox_support.export_with_files("src/a.rs", {
        { id = FLYING_ID, column = "progress", files = "lib/" },
    })
    local root, home = board_sandbox_support.sandbox({ export = export })

    -- Ask for the next card
    local out, code, errors = dev(root, home, { "board", "next" }, { split = true })

    -- Check the card prints with no warning
    eq(code, 0, errors)
    ok(out:find("11111111  Ready", 1, true), out)
    eq(errors, "")
end)

local function hosted(backend)
    function backend:card_url(id)
        return "https://pomb.example/t/" .. id
    end
    return backend
end

test("next prints the card link on a board with a host", function()
    local result = cmd_board.run("next", {}, hosted(fake(sample())))
    eq(
        result.output,
        table.concat({
            "11111111  "
                .. support.COLUMN_NAME.READY
                .. "  1 Pomodoro  docs  Write docs  0 comments, 0 the owner's",
            "link: https://pomb.example/t/" .. ID_A,
        }, "\n")
    )
end)

test("show prints the card link under the card line", function()
    local result = cmd_board.run("show", { "11111111-b" }, hosted(fake(sample())))
    eq(
        result.output,
        "11111111  "
            .. support.COLUMN_NAME.BACKLOG
            .. "  unsized  -  Fix lint\nlink: https://pomb.example/t/"
            .. ID_B
            .. "\n\nno description\n\nno comments"
    )
end)

test("add prints the new card link and --id-only prints the id alone", function()
    local args = new_card_args()
    local result = cmd_board.run("add", args, hosted(fake(sample())))
    eq(
        result.output,
        "added cccccccc "
            .. support.COLUMN_NAME.BACKLOG
            .. "\nlink: https://pomb.example/t/"
            .. ID_C
    )
    args[#args + 1] = "--id-only"
    result = cmd_board.run("add", args, hosted(fake(sample())))
    eq(result.output, ID_C)
end)

test("a board with no host prints no link", function()
    local backend = fake(sample())
    local added = "added cccccccc " .. support.COLUMN_NAME.BACKLOG
    eq(cmd_board.run("add", new_card_args(), backend).output, added)
    eq(cmd_board.run("next", {}, backend).output:find("link:", 1, true), nil)
end)

test("pomb blocked skips the excepted blocker and counts every other open one", function()
    -- Stub the board's detail, its tasks and its links
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    local links = {}
    function backend:__load()
        self.__detail = {
            id = "board-1",
            columns = {
                { id = "col-p", name = support.COLUMN_NAME.PROGRESS },
                { id = "col-r", name = support.COLUMN_NAME.REVIEW },
            },
            swimlanes = {},
        }
        self.__colors, self.__values = {}, {}
        return true
    end
    function backend:__request(_, path)
        if path == "/api/boards" then
            return { { id = "board-1", name = "dotfiles" } }
        elseif path:find("/links", 1, true) then
            return links
        end
        return {
            tasks = {
                { id = ID_A, name = "a", column_id = "col-p", labels = {} },
                { id = ID_B, name = "b", column_id = "col-r", labels = {} },
            },
        }
    end

    -- Skip the excepted blocker when it is the only one
    links = { { kind = "blocked_by", target_id = ID_A } }
    eq({ backend:blocked(ID_C) }, { true, ID_A })
    eq({ backend:blocked(ID_C, ID_A) }, { false })

    -- Count every other open blocker
    links = { { kind = "blocked_by", target_id = ID_A }, { kind = "blocked_by", target_id = ID_B } }
    eq({ backend:blocked(ID_C, ID_A) }, { true, ID_B })
    eq({ backend:blocked(ID_C, ID_D) }, { true, ID_A })
end)

test("pomb card url joins the host and the card id", function()
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    eq(backend:card_url(ID_A), "https://pomb.example/t/" .. ID_A)
end)

test("pomb new refuses a url that is not http or https with a reason", function()
    local backend, reason =
        pomb.new({ url = "ftp://pomb.example", token = "pass:x", name = "dotfiles" })
    eq(backend, nil)
    eq(reason, pomb.Reason.BAD_URL)
end)

test("next counts the comments of the card and how many are the owner's", function()
    -- Give the top card one agent comment and one owner comment
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            actor = "agent",
            at = "2026-10-27T09:30:12Z",
            body = "a",
        },
        { id = COMMENT_2, who = "me", actor = "human", at = "2026-10-27T10:00:00Z", body = "b" },
    }

    -- Count both comments and the owner's
    local result = cmd_board.run("next", {}, backend)
    eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs  2 comments, 1 the owner's")

    -- Count a single comment in the singular
    backend.listed = { backend.listed[2] }
    result = cmd_board.run("next", {}, backend)
    eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs  1 comment, 1 the owner's")

    -- Refuse when the comments cannot be read
    function backend:comments()
        return nil, "no comments for you"
    end
    result = cmd_board.run("next", {}, backend)
    eq(result.code, 1)
    eq(result.message, "No comments for you.")
end)

test("next --column takes Backlog or Icebox and refuses other columns", function()
    local backend = fake(sample())
    eq(cmd_board.run("next", { "--column", support.Column.BACKLOG }, backend).message, nil)
    eq(cmd_board.run("next", { "--column", support.Column.DONE }, backend).code, 2)
    eq(cmd_board.run("next", { "--column" }, backend).code, 2)
    eq(cmd_board.run("next", { "extra" }, backend).code, 2)
    eq(
        cmd_board.run("next", { "--column", support.Column.BACKLOG }, fake({})).output,
        "No cards in Backlog."
    )
end)

test("next --column takes the Review, Verify and Release stage columns", function()
    for _, column in ipairs({
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
    }) do
        local backend = fake({})
        local result = cmd_board.run("next", { "--column", column:lower() }, backend)
        eq(result.output, "No cards in " .. column .. ".")
        eq(backend.calls[#backend.calls], { "next", column, nil })
    end
    eq(cmd_board.run("next", { "--column", support.Column.PROGRESS }, fake({})).code, 2)
end)

test("next on a board with a Waiting column asks for Ready and refuses Waiting", function()
    -- Give the board a Waiting column and take the top card
    local backend = fake({})
    function backend.waiting_column()
        return "Parked"
    end
    eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
    eq(backend.calls[#backend.calls], { "next", support.COLUMN_NAME.READY, nil })

    -- Refuse to take the Waiting column by name or by stage word
    local count = #backend.calls
    eq(cmd_board.run("next", { "--column", board.WAITING_STAGE }, backend).code, 2)
    eq(cmd_board.run("next", { "--column", "parked" }, backend).code, 2)
    eq(#backend.calls, count)
end)

local function staged_pomb(columns)
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    function backend:__request(_, path)
        if path == "/api/boards" then
            return { { id = "board-1", name = "dotfiles" } }
        elseif path == "/api/boards/board-1" then
            return { id = "board-1", columns = columns, swimlanes = {} }
        end
        return {}
    end
    return backend
end

test("pomb finds the waiting column by its stage and never by its name", function()
    -- Read a column called something else that holds the stage
    local backend = staged_pomb({
        { id = "col-w", name = "Parked", stage = board.WAITING_STAGE },
        { id = "col-r", name = support.COLUMN_NAME.READY, stage = "ready" },
    })
    backend:done_columns()
    eq(backend:waiting_column(), "Parked")

    -- Leave it nil for a column only named Waiting and for a board with no stages
    backend = staged_pomb({
        { id = "col-w", name = board.DEFAULT_NAMES.waiting },
        { id = "col-r", name = support.COLUMN_NAME.READY, stage = "ready" },
    })
    backend:done_columns()
    eq(backend:waiting_column(), nil)
end)

test("pomb reads no board for the waiting column when none is loaded", function()
    -- Fail every request, as an expired token does
    local requests = 0
    local backend = staged_pomb({})
    function backend:__request()
        requests += 1
        return nil, "expired"
    end
    backend:done_columns()
    local count = requests

    -- Expect no second read after the failed load
    eq(backend:waiting_column(), nil)
    eq(requests, count)
end)

test("a retargeted pomb board carries its waiting column into the stages", function()
    local backend = staged_pomb({
        { id = "col-w", name = "Parked", stage = board.WAITING_STAGE },
        { id = "col-d", name = support.COLUMN_NAME.DONE, is_done = true },
    })
    board.retarget(backend, nil, nil, backend:done_columns() or {})
    eq(backend.stages.waiting, "Parked")
end)

test("pomb finds the gate column by the gate_pending flag and never by its name", function()
    -- Read the flag Pomb sends on a column called something else
    local backend = staged_pomb({
        { id = "col-g", name = "Landed", gate_pending = true },
        { id = "col-r", name = support.COLUMN_NAME.RELEASE, gate_pending = false },
    })
    backend:done_columns()
    eq(backend:gate_column(), "Landed")

    -- Leave it nil for a board that flags none, and for a key Pomb does not send
    backend = staged_pomb({
        { id = "col-r", name = support.COLUMN_NAME.RELEASE, gate_pending = false },
        { id = "col-o", name = "Old" },
    })
    backend:done_columns()
    eq(backend:gate_column(), nil)
end)

test("pomb reads no board for the gate column when none is loaded", function()
    -- Fail every request, as an expired token does
    local requests = 0
    local backend = staged_pomb({})
    function backend:__request()
        requests += 1
        return nil, "expired"
    end
    backend:done_columns()
    local count = requests

    -- Expect no second read after the failed load
    eq(backend:gate_column(), nil)
    eq(requests, count)
end)

test("a retargeted pomb board takes its gate column as the release stage", function()
    local backend = staged_pomb({
        { id = "col-g", name = "Landed", gate_pending = true },
        { id = "col-d", name = support.COLUMN_NAME.DONE, is_done = true },
    })
    board.retarget(backend, nil, nil, backend:done_columns() or {})
    eq(backend.stages.gate, "Landed")
    eq(backend.stages.release, "Landed")
end)

test("a board opened through open.open carries its gate, waiting and finished columns", function()
    -- Open a Pomb board whose detail flags Landed as the gate and puts the waiting stage on Parked
    local root, home =
        board_sandbox_support.sandbox({ detail = board_sandbox_support.GATED_DETAIL })
    local script = "local open = require('@dev/board/open'); local json = require('@dev/json'); "
        .. "local b = assert(open.open({backend = 'pomb', name = 'dotfiles', root = '"
        .. root
        .. "', columns = {}})); "
        .. "print(json.encode({release = b.stages.release, waiting = b.stages.waiting, "
        .. "finished = b.stages.finished}))"
    local out, code =
        dev_os.capture(support.eval(board_sandbox_support.pomb_script(root, script)), {
            env = {
                PASSWORD_STORE_DIR = root .. "/store",
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
    eq(code, 0, out)

    -- Expect the stages to name those columns before any command reads the board again
    eq(json.decode(out), { release = "Landed", waiting = "Parked", finished = { "Shipped" } })
end)

test("a subcommand reads the board detail once when the read fails", function()
    -- Make the board detail unreadable
    local root, home = board_sandbox_support.sandbox()
    board_sandbox_support.override(root, {
        { path = "/api/boards/board-1", status = 500, body = '{"message":"down"}' },
    })

    -- Run a subcommand that reads nothing else of the board
    dev(root, home, { "board", "boards" })

    -- Expect one failed read of the detail, from the opener, and none from the runner
    local reads = 0
    for line in board_sandbox_support.requests(root):gmatch("[^\n]+") do
        if line:find("GET /api/boards/board-1 ", 1, true) then
            reads += 1
        end
    end
    eq(reads, 1)
end)

test("pomb columns carry the gate_pending flag of each column", function()
    local backend = staged_pomb({
        { id = "col-g", name = "Landed", gate_pending = true },
        { id = "col-r", name = support.COLUMN_NAME.READY },
    })
    local rows = assert(backend:columns())
    eq(rows[1].gate_pending, true)
    eq(rows[2].gate_pending, false)
end)

test("audit lists the cards labelled decided and no other", function()
    -- Label two of three cards, and give a fourth the retired label
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.READY,
    }, { 1, 2, 3, 4 }, { { "decided" }, {}, { "decided", "other" }, { "decided-by-agent" } })
    cards[3].size = "2 Pomodori"

    -- List the agent-decided cards
    local result = cmd_board.run("audit", {}, fake(cards, times), NOW)

    -- Expect only the labelled cards, in board order
    eq(result.output, "00000001  Ready  unsized     Card 1\n00000003  Ready  2 Pomodori  Card 3")
end)

test("audit says so when no card is labelled decided", function()
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 1 })
    eq(cmd_board.run("audit", {}, fake(cards, times), NOW).output, "No agent-decided cards.")
end)

local function tick_record(name, number, at)
    return { id = "c" .. at, who = "api", at = at, body = `dev-tick: by={name} outcome={number}` }
end

local function reason_note(name, number, at, reason)
    return {
        id = "n" .. at,
        who = "api",
        at = at,
        body = `{name} ticked outcome {number}. Reason: {reason}`,
        kind = "decision",
    }
end

local function ticked_board(listed)
    local cards, times = aged({ support.COLUMN_NAME.READY, support.COLUMN_NAME.DONE }, { 1, 1 })
    cards[1].action = "decision"
    local backend = fake(cards, times)
    function backend:comments(id)
        if listed == false then
            return nil, "Pomb refused"
        end
        return listed[id:sub(1, 8)] or {}
    end
    return backend
end

test("audit --ticks pairs a lead's tick on a decision card with its reason note", function()
    -- Seed a lead tick with its reason note on an unlabelled card whose action is decision
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 1, "2026-10-25T09:30:12Z"),
            reason_note("dev/lead", 1, "2026-10-25T09:30:13Z", "checked\nby hand"),
        },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect the card's prefix, column, number, ticker, UTC minute and the one-line reason
    eq(result.output, "00000001  Ready  1  dev/lead  2026-10-25 09:30  checked by hand")
end)

test("audit --ticks pairs a reason with the latest record of its outcome only", function()
    -- Seed a first tick of outcome 1 with no reason, then a second one with its note
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 1, "2026-10-25T09:00:00Z"),
            tick_record("dev/lead", 1, "2026-10-25T09:30:12Z"),
            reason_note("dev/lead", 1, "2026-10-25T09:30:13Z", "second time"),
        },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect the reason on the second row and none on the first
    eq(
        result.output,
        table.concat({
            "00000001  Ready  1  dev/lead  2026-10-25 09:00  no reason",
            "00000001  Ready  1  dev/lead  2026-10-25 09:30  second time",
        }, "\n")
    )
end)

test("audit --ticks gives a second note of one outcome its own row", function()
    -- Seed one record with two reason notes for the same outcome
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 1, "2026-10-25T09:30:12Z"),
            reason_note("dev/lead", 1, "2026-10-25T09:30:13Z", "first"),
            reason_note("dev/lead", 1, "2026-10-26T10:00:00Z", "second"),
        },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect the first note on the record and the second on a row of its own
    eq(
        result.output,
        table.concat({
            "00000001  Ready  1  dev/lead  2026-10-25 09:30  first",
            "00000001  Ready  1  dev/lead  2026-10-26 10:00  second",
        }, "\n")
    )
end)

test("audit --ticks reads the owner's instruction of a local-action tick as its reason", function()
    -- Seed a lead tick followed by the note that quotes the owner
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 3, "2026-10-25T09:30:12Z"),
            {
                id = "n1",
                who = "api",
                at = "2026-10-25T09:30:13Z",
                body = "dev/lead ticked outcome 3. Owner's instruction: do it\nnow",
                kind = "decision",
            },
        },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect the quoted words as the reason
    eq(result.output, "00000001  Ready  3  dev/lead  2026-10-25 09:30  do it now")
end)

test("audit --ticks lists a DEV_AGENT tick on an unclaimed card once, from its record", function()
    -- Seed the record and the reason note a tick by DEV_AGENT alone writes
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 2, "2026-10-26T07:15:40Z"),
            reason_note("dev/lead", 2, "2026-10-26T07:15:41Z", "owner agreed"),
        },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect one row at the record's time, not a second one at the note's time
    eq(result.output, "00000001  Ready  2  dev/lead  2026-10-26 07:15  owner agreed")
end)

test("audit --ticks lists a lead's reason note that has no tick record", function()
    -- Seed a reason note with no tick record on an unclaimed decision card
    local backend = ticked_board({
        ["00000001"] = { reason_note("dev/lead", 2, "2026-10-26T07:15:40Z", "owner agreed") },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect one row at the note's time with its reason
    eq(result.output, "00000001  Ready  2  dev/lead  2026-10-26 07:15  owner agreed")
end)

test("audit --ticks prints no reason, skips a verifier and reads only its own note", function()
    -- Seed a lead tick, a verifier's note for the same outcome and a verifier tick
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 4, "2026-10-25T09:30:12Z"),
            reason_note("dev/verifier/x", 4, "2026-10-25T09:30:13Z", "for four"),
            tick_record("dev/verifier/x", 2, "2026-10-25T10:00:00Z"),
        },
        ["00000002"] = { tick_record("dev/lead/run", 3, "2026-10-26T18:05:00Z") },
    })

    -- List the ticks
    local result = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect two lead rows, oldest first, with no reason and no verifier row
    eq(
        result.output,
        table.concat({
            "00000001  Ready  4  dev/lead      2026-10-25 09:30  no reason",
            "00000002  Done   3  dev/lead/run  2026-10-26 18:05  no reason",
        }, "\n")
    )
end)

test("audit --ticks --since leaves out ticks older than the days", function()
    -- Seed a tick 26 days old, one exactly 7 days old and one 2 days old
    local backend = ticked_board({
        ["00000001"] = {
            tick_record("dev/lead", 1, "2026-10-01T08:00:00Z"),
            tick_record("dev/lead", 3, "2026-10-20T12:00:00Z"),
            tick_record("dev/lead", 2, "2026-10-25T09:30:12Z"),
        },
    })

    -- List the ticks of the last 7 days, then of every day
    local week = cmd_board.run("audit", { "--ticks", "--since", "7" }, backend, NOW)
    local all = cmd_board.run("audit", { "--ticks" }, backend, NOW)

    -- Expect the 7-day tick kept and the 26-day tick only in the unbounded list
    eq(
        week.output,
        table.concat({
            "00000001  Ready  3  dev/lead  2026-10-20 12:00  no reason",
            "00000001  Ready  2  dev/lead  2026-10-25 09:30  no reason",
        }, "\n")
    )
    eq(
        all.output,
        table.concat({
            "00000001  Ready  1  dev/lead  2026-10-01 08:00  no reason",
            "00000001  Ready  3  dev/lead  2026-10-20 12:00  no reason",
            "00000001  Ready  2  dev/lead  2026-10-25 09:30  no reason",
        }, "\n")
    )
    eq(cmd_board.run("audit", { "--ticks", "--since", "1" }, backend, NOW).output, "No lead ticks.")
end)

test("audit refuses --since without --ticks, a bad day count and an unreadable card", function()
    -- Run the three bad forms
    local backend = ticked_board({})
    local alone = cmd_board.run("audit", { "--since", "7" }, backend, NOW)
    local zero = cmd_board.run("audit", { "--ticks", "--since", "0" }, backend, NOW)
    local word = cmd_board.run("audit", { "--ticks", "--since", "abc" }, backend, NOW)
    local unread = cmd_board.run("audit", { "--ticks" }, ticked_board(false), NOW)

    -- Expect the usage exit for the first two and a failure for the read
    eq(alone.code, 2)
    ok(alone.message:find("needs --ticks", 1, true), alone.message)
    eq(zero.code, 2)
    ok(zero.message:find("whole number of days", 1, true), zero.message)
    eq(word.code, 2)
    ok(word.message:find("whole number of days", 1, true), word.message)
    eq(unread.code, 1)
    ok(unread.message:find("Pomb refused", 1, true), unread.message)
end)

test("stale counts whole days, so 6 days is fresh and 7 is stale", function()
    -- Age three Ready cards to 6, 7 and 30 days
    local cards, times = aged(
        { support.COLUMN_NAME.READY, support.COLUMN_NAME.READY, support.COLUMN_NAME.READY },
        { 6, 7, 30 }
    )
    cards[2].size = "2 Pomodori"

    -- List the stale cards
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)

    -- Expect only the cards of 7 days and more, oldest first
    eq(
        result.output,
        "00000003  Ready  30d  unsized     Card 3\n00000002  Ready  7d   2 Pomodori  Card 2"
    )
end)

test("stale counts a card entered just under the limit as fresh", function()
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 7 })
    times[cards[1].id] = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 7 * box.SECONDS_PER_DAY + 1)
    eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
end)

test("next files one Ready card for a failed trunk run and never a second", function()
    -- Fail the newest trunk run on ci
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)

    -- Run next twice
    local first, code = dev(root, home, { "board", "next" })
    eq(code, 0, first)
    local second = dev(root, home, { "board", "next" })

    -- Expect the same card named both times, and the second answer to offer it from Ready
    local id = first:match("card (%x+)\n$")
    ok(id, first)
    local line = `trunk: run f52f00 failed at bfc52869, card {id}\n`
    eq(first, `No ready cards.\n{line}`)
    ok(second:find(`^{id}  Ready`), second)
    eq(second:sub(-#line), line)
    eq(select(2, second:gsub("\n", "")), 2, second)

    -- Expect one card on the board
    local listed = dev(root, home, { "board", "ls" })
    eq(select(2, listed:gsub("trunk run", "")), 1, listed)
end)

test("next prints nothing for a passed trunk run and one line when ci is down", function()
    -- Pass the newest trunk run
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.PASSED)
    eq(dev(root, home, { "board", "next" }), "No ready cards.\n")

    -- Make ci fail and expect the command to carry on
    assert(fs.write(root .. "/ci_down", ""))
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    eq(out, "No ready cards.\ntrunk: verdict unknown, ci could not be read\n")
end)

test("next prints its card before the trunk line", function()
    -- Fail the newest trunk run on a board whose Icebox holds a card
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)

    -- Take the top Icebox card and expect it first
    local added, added_code =
        dev(root, home, { "board", "add", "An idea", "--column", support.Column.ICEBOX })
    eq(added_code, 0, added)
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.ICEBOX })
    eq(code, 0, out)
    ok(out:find("^%x+  " .. support.COLUMN_NAME.ICEBOX), out)
    ok(out:find("\ntrunk: run f52f00 failed at bfc52869, card %x+\n$"), out)
end)

test("next reads no trunk verdict when its own read of the board failed", function()
    -- Fail the newest trunk run and take the board server down
    local root, home = board_sandbox_support.sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    board_sandbox_support.refuse_connections(root)

    -- Expect the refusal and no call to ci
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 1, out)
    eq(out:find("trunk:", 1, true), nil)
    eq(board_sandbox_support.read(root, "ci_calls"), "")
end)

local function tier_id(number)
    return string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", number)
end

-- Collect what a tier function warns of
local function warnings_of(into: { string }): (reason: string) -> ()
    return function(reason: string)
        into[#into + 1] = reason
    end
end

-- Build a card row: a name, its column and, when it has one, its epic, its blocker and its labels
local function tier_card(number, column, fields)
    local links = {}
    if fields and fields.epic then
        links[#links + 1] = { kind = core.LinkKind.PARENT, target_id = tier_id(fields.epic) }
    end
    if fields and fields.blocked_by then
        links[#links + 1] =
            { kind = core.LinkKind.BLOCKED_BY, target_id = tier_id(fields.blocked_by) }
    end
    return {
        id = tier_id(number),
        name = `card{number}`,
        column = column,
        kind = fields and fields.kind,
        labels = fields and fields.labels or {},
        links = links,
    }
end

local function tier_epic(number)
    return tier_card(number, COLUMN.BACKLOG, { kind = core.Kind.EPIC })
end

-- Seed a local board with the cards in order, and the extra project settings after [board]
local function tier_board(cards, settings)
    local root, home = board_support.setup(LOCAL_PROJECT .. (settings or ""))
    local out, code = board_support.dev(root, home, { "board", "init" })
    eq(code, 0, out)
    local tracked = root .. "/.dev/board.json"
    local path = if fs.exists(tracked) then tracked else support.board_file(home, "mine")
    support.drop_turn_card(path)
    local doc = assert(json.decode(assert(fs.read(path))))
    local columns = {}
    for _, column in ipairs(doc.columns) do
        columns[column.name] = column.id
    end
    for _, card in ipairs(cards) do
        doc.cards[#doc.cards + 1] = {
            id = card.id,
            name = card.name,
            column_id = columns[card.column],
            kind = card.kind,
            labels = card.labels,
            links = card.links,
            outcomes = {},
            checks = {},
            comments = {},
        }
    end
    assert(fs.write(path, assert(json.encode(doc))))
    return root, home
end

local function next_name(cards, settings)
    local root, home = tier_board(cards, settings)
    local out, code = board_support.dev(root, home, { "board", "next" })
    eq(code, 0, out)
    return out:match("card%d+") or out
end

test("next offers a trunk blocker before a started epic child", function()
    -- Seed an epic with a child in progress, a Ready child of it and a later trunk-blocker
    local cards = {
        tier_epic(1),
        tier_card(2, COLUMN.PROGRESS, { epic = 1 }),
        tier_card(3, COLUMN.READY, { epic = 1 }),
        tier_card(4, COLUMN.READY, { labels = { core.TRUNK_BLOCKER } }),
    }

    -- Check the trunk-blocker comes first, and the child once it is gone
    eq(next_name(cards), "card4")
    table.remove(cards)
    eq(next_name(cards), "card3")
end)

test("next offers started epic work before the rest, the top epic first", function()
    -- Seed a plain Ready card ahead of a child of the second epic and a child of the first
    local cards = {
        tier_card(1, COLUMN.READY),
        tier_epic(2),
        tier_epic(3),
        tier_card(4, COLUMN.PROGRESS, { epic = 3 }),
        tier_card(5, COLUMN.REVIEW, { epic = 2 }),
        tier_card(6, COLUMN.READY, { epic = 3 }),
        tier_card(7, COLUMN.READY, { epic = 2 }),
    }

    -- Check the child of the epic listed first wins over the plain card and the other epic
    eq(next_name(cards), "card7")

    -- Seed a Backlog child of a started epic, held by a later Ready card
    cards = {
        tier_card(1, COLUMN.READY),
        tier_epic(2),
        tier_card(3, COLUMN.PROGRESS, { epic = 2 }),
        tier_card(4, COLUMN.BACKLOG, { epic = 2, blocked_by = 5 }),
        tier_card(5, COLUMN.READY),
    }

    -- Check the card that holds the child up comes before the plain card
    eq(next_name(cards), "card5")
end)

test("next keeps board position inside a tier", function()
    -- Seed two plain cards, then two children of a started epic
    local cards = {
        tier_card(1, COLUMN.READY),
        tier_card(2, COLUMN.READY),
        tier_epic(3),
        tier_card(4, COLUMN.PROGRESS, { epic = 3 }),
        tier_card(5, COLUMN.READY, { epic = 3 }),
        tier_card(6, COLUMN.READY, { epic = 3 }),
    }

    -- Check the first child wins the tier, and the first plain card once the epic is not started
    eq(next_name(cards), "card5")
    cards[4] = tier_card(4, COLUMN.BACKLOG, { epic = 3 })
    eq(next_name(cards), "card1")
end)

test("next skips a child of an unstarted epic at the cap", function()
    -- Seed an unstarted epic whose child leads Ready, and a plain card behind it
    local function board(started)
        local cards = { tier_card(1, COLUMN.READY, { epic = 2 }), tier_card(9, COLUMN.READY) }
        cards[#cards + 1] = tier_epic(2)
        for epic = 3, 2 + started do
            cards[#cards + 1] = tier_epic(epic + 10)
            cards[#cards + 1] = tier_card(epic + 20, COLUMN.PROGRESS, { epic = epic + 10 })
        end
        return cards
    end

    -- Check one started epic leaves the child offered, and two skip it by default
    eq(next_name(board(1)), "card1")
    eq(next_name(board(2)), "card9")

    -- Check a cap of 3 offers the child again
    eq(next_name(board(2), CAP_THREE), "card1")

    -- Check a cap of 1 skips the child with one epic started
    eq(next_name(board(1), CAP_ONE), "card9")
end)

test("max_started must be a whole number from 1 up", function()
    -- Set each bad value and ask for the next card
    for _, value in ipairs({ "0", "1.5", '"two"', "-1", "true" }) do
        local settings = table.concat({ "[board.epics]", `max_started = {value}`, "" }, "\n")
        local root, home = tier_board({ tier_card(1, COLUMN.READY) }, settings)
        local out, code = board_support.dev(root, home, { "board", "next" })

        -- Check next fails and names the setting
        eq(code, 1, `{value}: {out}`)
        ok(out:find(epics.MAX_STARTED_KEY, 1, true), out)
    end
end)

test("the project max_started wins over the user one", function()
    -- Set a cap of 1 in the user file and a cap of 3 in the project file
    local cards = {
        tier_card(1, COLUMN.READY, { epic = 2 }),
        tier_card(9, COLUMN.READY),
        tier_epic(2),
        tier_epic(13),
        tier_card(23, COLUMN.PROGRESS, { epic = 13 }),
    }
    local root, home = tier_board(cards, CAP_THREE)
    local user = `{home}/.config/dev/config.toml`
    assert(fs.write(user, `{assert(fs.read(user))}\n{CAP_ONE}`))

    -- Check the project cap leaves the child of the unstarted epic offered
    local out, code = board_support.dev(root, home, { "board", "next" })
    eq(code, 0, out)
    eq(out:match("card%d+"), "card1")
end)

test("show lists each child of a local epic with its column", function()
    -- Seed an epic with one child in progress
    local root, home = tier_board({
        tier_epic(1),
        tier_card(2, COLUMN.PROGRESS, { epic = 1 }),
    })

    -- Check the epic's show line names the child and its column
    local out, code = board_support.dev(root, home, { "board", "show", "00000001" })
    eq(code, 0, out)
    ok(out:find(`- 00000002 card2 ({COLUMN.PROGRESS})`, 1, true), out)
end)

-- Fake a board whose cards, families, links and card reads are given, next to the board "ci" whose
-- stage columns differ from this board's
local function other_board_fake(parts)
    local far_stages = core.stages(
        { progress = FAR.PROGRESS, review = FAR.REVIEW, done = FAR.DONE },
        { FAR.DONE },
        nil,
        nil
    )
    local reads = parts.reads or { cards = {}, links = {} }
    local fake_home = {
        stages = far_stages,
        find = function()
            return true, nil
        end,
        card = function(_: any, id: string)
            reads.cards[`ci:{id}`] = (reads.cards[`ci:{id}`] or 0) + 1
            if parts.far_cards and parts.far_cards[id] then
                return parts.far_cards[id]
            end
            return nil, `no far card {id}`
        end,
        links = function(_: any, id: string)
            reads.links[`ci:{id}`] = (reads.links[`ci:{id}`] or 0) + 1
            return parts.far_links and parts.far_links[id] or {}
        end,
    }
    local road = parts.roadmap
    local road_home = road
        and {
            stages = core.stages(nil, { COLUMN.DONE }, nil, nil),
            find = function()
                if road.find_error then
                    return nil, road.find_error
                end
                return road.found ~= false, nil
            end,
            cards = function()
                return road.cards, road.cards_error
            end,
        }
    local backend = {
        root = parts.root,
        stages = core.stages(nil, { COLUMN.DONE }, WAITING, nil),
        cards = function()
            return parts.cards, parts.cards_error
        end,
        family = function(_: any, id: string)
            if parts.family[id] then
                return parts.family[id]
            end
            return nil, `no family {id}`
        end,
        links = function(_: any, id: string)
            reads.links[id] = (reads.links[id] or 0) + 1
            return parts.links and parts.links[id] or {}
        end,
        card = function(_: any, id: string)
            reads.cards[id] = (reads.cards[id] or 0) + 1
            if parts.cards_by_id and parts.cards_by_id[id] then
                return parts.cards_by_id[id]
            end
            return nil, `no card {id}`
        end,
        other_board = function(_: any, name: string)
            if name == "ci" then
                return fake_home
            end
            if name == "roadmap" and road_home then
                return road_home
            end
            if name == "gone" then
                return {
                    find = function()
                        return false, nil
                    end,
                }
            end
            return nil, `no board {name}`
        end,
    }
    return backend
end

test("next ranks with no epic started and warns when the open columns cannot be read", function()
    -- Fail the open read on a board whose epic has a child in progress
    local told = {}
    local epic = tier_id(9)
    local backend = other_board_fake({
        cards_error = "Pomb answered 500: no message.",
        family = {
            [epic] = {
                epic = true,
                children = {
                    done = 0,
                    total = 1,
                    items = { { id = "c1", name = "child", column = COLUMN.PROGRESS } },
                },
            },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of(told))

    -- Check a plain card and the epic's child rank alike and one warning carries the reason
    eq(rank({ id = tier_id(1), labels = {} }), { tier = core.TIER_REST, epic = 0 })
    eq(rank({ id = tier_id(2), parent = epic, labels = {} }), { tier = core.TIER_REST, epic = 0 })
    eq(told, { "Pomb answered 500: no message." })
end)

test(
    "an epic starts when a child sits past Ready, and a Blocked or Waiting child does not",
    function()
        -- Seed one epic per child, each child in the column and on the board named
        local cards, family = {}, {}
        local children = {
            { column = COLUMN.PROGRESS },
            { column = COLUMN.REVIEW },
            { column = COLUMN.VERIFY },
            { column = COLUMN.RELEASE },
            { column = COLUMN.BACKLOG },
            { column = COLUMN.READY },
            { column = COLUMN.BLOCKED },
            { column = COLUMN.ICEBOX },
            { column = WAITING },
            { column = COLUMN.DONE, done = true },
            { column = FAR.REVIEW, board = "ci" },
            { column = COLUMN.REVIEW, board = "ci" },
        }
        for index, child in ipairs(children) do
            local id = tier_id(index)
            cards[index] = { id = id, kind = core.Kind.EPIC, labels = {} }
            child.id, child.name = `c{index}`, "child"
            family[id] = { epic = true, children = { done = 0, total = 1, items = { child } } }
        end

        -- Survey the board and check the columns of each child's own board alone decide
        local survey = assert(epics.survey(other_board_fake({ cards = cards, family = family })))
        local started = {}
        for _, epic in ipairs(survey.epics) do
            started[#started + 1] = epic.started
        end
        eq(
            started,
            { true, true, true, true, false, false, false, false, false, true, true, false }
        )
        eq(survey.started, 6)
    end
)

test("next offers a card that blocks a child on another board before a plain card", function()
    -- Seed a started epic with a Ready child held by a card of this board and by one of another
    local epic_id, blocker, plain = tier_id(1), tier_id(2), tier_id(3)
    local backend = other_board_fake({
        cards = { { id = epic_id, kind = core.Kind.EPIC, labels = {} } },
        family = {
            [epic_id] = {
                epic = true,
                children = {
                    done = 0,
                    total = 2,
                    items = {
                        { id = "far1", name = "a", board = "ci", column = FAR.PROGRESS },
                        { id = "far2", name = "b", board = "ci", column = COLUMN.READY },
                    },
                },
            },
        },
        links = {
            far2 = {
                { kind = core.LinkKind.BLOCKED_BY, id = blocker },
                { kind = core.LinkKind.BLOCKED_BY, id = "elsewhere", board = "ci" },
            },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check the blocker is tier 2 on epic 1 and a plain card is tier 3
    eq(rank({ id = blocker, labels = {} }), { tier = core.TIER_STARTED_EPIC, epic = 1 })
    eq(rank({ id = plain, labels = {} }), { tier = core.TIER_REST, epic = 0 })
end)

test("next offers a card that blocks a child of a started epic on another board", function()
    -- Seed an open child of a started epic of another board that this card blocks
    local blocker, plain = tier_id(2), tier_id(3)
    local started = {
        epic = true,
        children = {
            done = 0,
            total = 1,
            items = { { id = "x", name = "x", board = "ci", column = FAR.PROGRESS } },
        },
    }
    local backend = other_board_fake({
        cards = {},
        family = { far = started },
        links = { [blocker] = { { kind = core.LinkKind.BLOCKS, id = "held" } } },
        cards_by_id = { held = { id = "held", parent = "far", labels = {} } },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check the blocker is tier 2, after every epic of this board, and a plain card is tier 3
    eq(rank({ id = blocker, labels = {} }), { tier = core.TIER_STARTED_EPIC, epic = 1 })
    eq(rank({ id = plain, labels = {} }), { tier = core.TIER_REST, epic = 0 })
end)

test(
    "next ranks a child of an epic that is not on this board by that epic's own children",
    function()
        -- Seed one epic outside the board with a child in progress and one with none
        local backend = other_board_fake({
            cards = {},
            family = {
                far = {
                    epic = true,
                    children = {
                        done = 0,
                        total = 1,
                        items = { { id = "x", name = "x", board = "ci", column = FAR.PROGRESS } },
                    },
                },
                idle = { epic = true, children = { done = 0, total = 1, items = {} } },
            },
        })
        local rank = epics.tier_of(backend, 2, warnings_of({}))

        -- Check the child of the started epic is tier 2 after every epic of this board
        eq(
            rank({ id = tier_id(1), parent = "far", labels = {} }),
            { tier = core.TIER_STARTED_EPIC, epic = 1 }
        )
        eq(
            rank({ id = tier_id(2), parent = "idle", labels = {} }),
            { tier = core.TIER_REST, epic = 0 }
        )
    end
)

test("next offers a child of a started epic on another board before an unrelated card", function()
    -- Seed a started epic on this board, and two started epics that sit on another board
    local started = {
        epic = true,
        children = {
            done = 0,
            total = 1,
            items = { { id = "x", name = "x", board = "ci", column = FAR.REVIEW } },
        },
    }
    local backend = other_board_fake({
        cards = { { id = tier_id(1), kind = core.Kind.EPIC, labels = {} } },
        family = { [tier_id(1)] = started, far_a = started, far_b = started },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check both foreign children are tier 2 and tie after the epic of this board
    eq(
        rank({ id = tier_id(2), parent = "far_a", labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 2 }
    )
    eq(
        rank({ id = tier_id(3), parent = "far_b", labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 2 }
    )

    -- Check an unrelated card stays in tier 3
    eq(rank({ id = tier_id(4), labels = {} }), { tier = core.TIER_REST, epic = 0 })
end)

local ROADMAP_SETTING = table.concat({ "[board.roadmap]", 'board = "roadmap"', "" }, "\n")

-- Fake a board whose project sets the roadmap board, which lists the given cards in its columns
local function roadmap_fake(parts)
    parts.root = support.sandbox({ [".dev/config.toml"] = parts.setting or ROADMAP_SETTING }, {})
    parts.roadmap = parts.roadmap or {}
    if not parts.roadmap.cards_error then
        parts.roadmap.cards = parts.roadmap.cards or {}
    end
    if not parts.cards_error then
        parts.cards = parts.cards or {}
    end
    parts.family = parts.family or {}
    return other_board_fake(parts)
end

local function roadmap_epic(number, column)
    return {
        id = tier_id(number),
        kind = core.Kind.EPIC,
        column = column or COLUMN.BACKLOG,
        labels = {},
    }
end

local STARTED_FAMILY = {
    epic = true,
    children = {
        done = 0,
        total = 1,
        items = { { id = "x", name = "x", column = COLUMN.PROGRESS } },
    },
}

test("next ranks as before with no roadmap board set", function()
    -- Seed a plain card ahead of the children of two started epics
    local cards = {
        tier_card(1, COLUMN.READY),
        tier_epic(2),
        tier_epic(3),
        tier_card(4, COLUMN.PROGRESS, { epic = 3 }),
        tier_card(5, COLUMN.PROGRESS, { epic = 2 }),
        tier_card(6, COLUMN.READY, { epic = 3 }),
        tier_card(7, COLUMN.READY, { epic = 2 }),
    }

    -- Check the epic listed first wins, and a project file with no key opens no roadmap
    eq(next_name(cards), "card7")
    local root = support.sandbox({ [".dev/config.toml"] = LOCAL_PROJECT }, {})
    support.with_user_config("", function()
        local roadmap, why =
            epics.roadmap(other_board_fake({ root = root, cards = {}, family = {} }))
        eq(roadmap, nil)
        eq(why, nil)
    end)
end)

test("next offers the child of the higher ranked epic first", function()
    -- Seed a plain card and a done epic ahead of two epics in the Backlog of the roadmap board
    local plain = { id = tier_id(9), column = COLUMN.BACKLOG, labels = {} }
    local closed = roadmap_epic(8)
    closed.done = true
    local backend = roadmap_fake({
        roadmap = { cards = { plain, closed, roadmap_epic(7), roadmap_epic(3) } },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check the child of the epic listed first ranks ahead of the child of the second
    eq(
        rank({ id = tier_id(11), parent = tier_id(7), labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 1 }
    )
    eq(
        rank({ id = tier_id(12), parent = tier_id(3), labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 2 }
    )
    local roadmap = assert(epics.roadmap(backend))
    eq(roadmap.ranks, { [tier_id(7)] = 1, [tier_id(3)] = 2 })
end)

test("next offers a child of an unstarted ranked epic before the rest, at the cap too", function()
    -- Seed an unstarted ranked epic, one started epic of the board and an unstarted one
    local started, idle = tier_id(21), tier_id(22)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        cards = {
            { id = started, kind = core.Kind.EPIC, labels = {} },
            { id = idle, kind = core.Kind.EPIC, labels = {} },
        },
        family = {
            [started] = STARTED_FAMILY,
            [idle] = { epic = true, children = { done = 0, total = 1, items = {} } },
        },
    })
    local rank = epics.tier_of(backend, 1, warnings_of({}))

    -- Check the ranked child is offered at the cap, and the cap still skips a child of the board
    eq(
        rank({ id = tier_id(11), parent = tier_id(1), labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 1 }
    )
    eq(rank({ id = tier_id(12), parent = idle, labels = {} }), nil)
    eq(rank({ id = tier_id(13), labels = {} }), { tier = core.TIER_REST, epic = 0 })
end)

test("a board epic ranks after every ranked epic", function()
    -- Seed two ranked epics and a started epic of the board
    local started = tier_id(21)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1), roadmap_epic(2) } },
        cards = { { id = started, kind = core.Kind.EPIC, labels = {} } },
        family = { [started] = STARTED_FAMILY },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check its child ranks third, after the child of the second ranked epic
    eq(
        rank({ id = tier_id(11), parent = started, labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 3 }
    )
    eq(
        rank({ id = tier_id(12), parent = tier_id(2), labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 2 }
    )
end)

test("an epic outside the roadmap Backlog ranks as an epic of another board", function()
    -- Seed an epic of the roadmap board in Ready, started, and another that has not started
    local doing, idle = tier_id(5), tier_id(6)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1), roadmap_epic(5, COLUMN.READY) } },
        cards = { { id = tier_id(21), kind = core.Kind.EPIC, labels = {} } },
        family = {
            [tier_id(21)] = { epic = true, children = { done = 0, total = 1, items = {} } },
            [doing] = STARTED_FAMILY,
            [idle] = { epic = true, children = { done = 0, total = 1, items = {} } },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check the started one ranks after the ranked and board epics, the other with the rest
    eq(
        rank({ id = tier_id(11), parent = doing, labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 3 }
    )
    eq(rank({ id = tier_id(12), parent = idle, labels = {} }), { tier = core.TIER_REST, epic = 0 })
end)

test("a roadmap board that cannot be opened stops next", function()
    -- Name a roadmap board that a local board cannot open
    local root, home = tier_board({ tier_card(1, COLUMN.READY) }, ROADMAP_SETTING)

    -- Check next exits 1 and names the setting
    local out, code = board_support.dev(root, home, { "board", "next" })
    eq(code, 1, out)
    ok(out:find(epics.ROADMAP_KEY, 1, true), out)

    -- Check a board the token finds no match for stops next the same way
    local backend = roadmap_fake({ roadmap = { found = false } })
    local roadmap, why = epics.roadmap(backend)
    eq(roadmap, nil)
    ok(why and why:find(epics.ROADMAP_KEY, 1, true), why)
    local rank = epics.tier_of(backend, 2, warnings_of({}))
    local ranked, reason = rank({ id = tier_id(1), labels = {} })
    eq(ranked, nil)
    ok(reason and reason:find(epics.ROADMAP_KEY, 1, true), reason)
end)

test("a roadmap setting that is no board name stops next", function()
    -- Set each value that is no name and ask for the roadmap
    for _, value in ipairs({ '""', "5", "true" }) do
        local backend = roadmap_fake({
            setting = table.concat({ "[board.roadmap]", `board = {value}`, "" }, "\n"),
        })
        local roadmap, why = epics.roadmap(backend)

        -- Check it names the setting
        eq(roadmap, nil, value)
        ok(why and why:find(epics.ROADMAP_KEY, 1, true), `{value}: {why}`)
    end
end)

test("a roadmap board whose lookup fails ranks every card but a trunk-blocker in tier 3", function()
    -- Fail the lookup of the roadmap board while a ranked-looking child asks for its rank
    local told = {}
    local backend = roadmap_fake({ roadmap = { find_error = "Pomb answered 500: no message." } })
    local rank = epics.tier_of(backend, 2, warnings_of(told))

    -- Check the child ranks with the rest and one warning carries the reason
    eq(
        rank({ id = tier_id(11), parent = tier_id(1), labels = {} }),
        { tier = core.TIER_REST, epic = 0 }
    )
    eq(told, { "the roadmap board: Pomb answered 500: no message." })
end)

test("a roadmap list that cannot be read ranks every card but a trunk-blocker in tier 3", function()
    -- Fail the open read of the roadmap board while a board epic has a child in progress
    local told = {}
    local started = tier_id(21)
    local backend = roadmap_fake({
        roadmap = { cards = nil, cards_error = "Pomb answered 500: no message." },
        cards = { { id = started, kind = core.Kind.EPIC, labels = {} } },
        family = { [started] = STARTED_FAMILY },
    })
    local rank = epics.tier_of(backend, 2, warnings_of(told))

    -- Check a board epic's child ranks with the rest, a trunk-blocker still leads, one warning told
    eq(
        rank({ id = tier_id(11), parent = started, labels = {} }),
        { tier = core.TIER_REST, epic = 0 }
    )
    eq(
        rank({ id = tier_id(12), labels = { core.TRUNK_BLOCKER } }),
        { tier = core.TIER_TRUNK_BLOCKER, epic = 0 }
    )
    eq(told, { "the roadmap board: Pomb answered 500: no message." })

    -- Fail the open read of the board itself while the roadmap holds a ranked epic
    told = {}
    backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        cards_error = "Pomb answered 500: no message.",
    })
    rank = epics.tier_of(backend, 2, warnings_of(told))
    eq(
        rank({ id = tier_id(13), parent = tier_id(1), labels = {} }),
        { tier = core.TIER_REST, epic = 0 }
    )
    eq(told, { "Pomb answered 500: no message." })
end)

-- Seed `count` links on this board, each card blocking the next, the last card a child of `parent`
local function chained(count, parent)
    local ids, links, cards = {}, {}, {}
    for index = 1, count + 1 do
        ids[index] = tier_id(30 + index)
    end
    for index = 1, count do
        links[ids[index]] = { { kind = core.LinkKind.BLOCKS, id = ids[index + 1] } }
        local last = index == count
        cards[ids[index + 1]] =
            { id = ids[index + 1], labels = {}, parent = if last then parent else nil }
    end
    return ids, links, cards
end

local CHAIN_RANKED = { tier = core.TIER_STARTED_EPIC, epic = 1 }
local CHAIN_REST = { tier = core.TIER_REST, epic = 0 }

test("next ranks a blocker by the epic it holds up", function()
    -- Seed a ranked epic with a child that a Ready card blocks, and a started epic of the board
    local started = tier_id(21)
    local ids, links, cards = chained(1, tier_id(1))
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        cards = { { id = started, kind = core.Kind.EPIC, labels = {} } },
        family = { [started] = STARTED_FAMILY },
        links = links,
        cards_by_id = cards,
    })
    local rank = epics.tier_of(backend, 1, warnings_of({}))

    -- Check the blocker takes the roadmap rank of the epic
    eq(rank({ id = ids[1], labels = {} }), CHAIN_RANKED)

    -- Check a card that blocks a child of a started epic of the board takes that epic's rank
    local held, held_links, held_cards = chained(2, started)
    local through = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        cards = { { id = started, kind = core.Kind.EPIC, labels = {} } },
        family = { [started] = STARTED_FAMILY },
        links = held_links,
        cards_by_id = held_cards,
    })
    eq(
        epics.tier_of(through, 2, warnings_of({}))({ id = held[1], labels = {} }),
        { tier = core.TIER_STARTED_EPIC, epic = 2 }
    )
end)

test("next offers a card two links from epic work before a card outside any epic", function()
    -- Seed a card that blocks a card of the board "ci", which blocks a child of a ranked epic
    local start, plain = tier_id(31), tier_id(32)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        links = { [start] = { { kind = core.LinkKind.BLOCKS, id = "mid", board = "ci" } } },
        far_links = { mid = { { kind = core.LinkKind.BLOCKS, id = "child" } } },
        far_cards = {
            mid = { id = "mid", labels = {} },
            child = { id = "child", labels = {}, parent = tier_id(1) },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check the card ranks at the epic and comes before a card that holds up no epic work
    local first = rank({ id = start, labels = {} })
    eq(first, CHAIN_RANKED)
    local rest = rank({ id = plain, labels = {} })
    eq(rest, CHAIN_REST)
    ok(core.ranks_first(first, rest))
end)

test("a card five links away gets no rank", function()
    -- Seed a chain whose child is 4 links from its head and one whose child is 5 links away
    local ranked = {}
    for count = 4, 5 do
        local ids, links, cards = chained(count, tier_id(1))
        local backend = roadmap_fake({
            roadmap = { cards = { roadmap_epic(1) } },
            links = links,
            cards_by_id = cards,
        })
        ranked[count] = epics.tier_of(backend, 2, warnings_of({}))({ id = ids[1], labels = {} })
    end

    -- Check the child 4 links away ranks its head and the child 5 links away does not
    eq(ranked[4], CHAIN_RANKED)
    eq(ranked[5], CHAIN_REST)
end)

test("a loop of links ends the walk", function()
    -- Seed two cards that block each other and one that blocks the first
    local head, one, two = tier_id(31), tier_id(32), tier_id(33)
    local reads = { cards = {}, links = {} }
    local backend = roadmap_fake({
        reads = reads,
        roadmap = { cards = { roadmap_epic(1) } },
        links = {
            [head] = { { kind = core.LinkKind.BLOCKS, id = one } },
            [one] = { { kind = core.LinkKind.BLOCKS, id = two } },
            [two] = {
                { kind = core.LinkKind.BLOCKS, id = one },
                { kind = core.LinkKind.BLOCKS, id = head },
            },
        },
        cards_by_id = {
            [one] = { id = one, labels = {} },
            [two] = { id = two, labels = {} },
            [head] = { id = head, labels = {} },
        },
    })

    -- Check the walk ranks nothing and reads each card once
    eq(epics.tier_of(backend, 2, warnings_of({}))({ id = head, labels = {} }), CHAIN_REST)
    eq(reads.cards, { [one] = 1, [two] = 1 })
end)

test("a done card in the chain ends the walk", function()
    -- Seed a chain whose middle card is done, then the same chain with it open
    local ids, links, cards = chained(3, tier_id(1))
    cards[ids[2]].done = true
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        links = links,
        cards_by_id = cards,
    })

    -- Check the done card hides the child behind it
    eq(epics.tier_of(backend, 2, warnings_of({}))({ id = ids[1], labels = {} }), CHAIN_REST)

    -- Check the open card lets the walk through
    cards[ids[2]].done = nil
    eq(epics.tier_of(backend, 2, warnings_of({}))({ id = ids[1], labels = {} }), CHAIN_RANKED)
end)

test("a board that cannot be opened or read ends its branch", function()
    -- Seed cards that block a card on a board that is gone and on a board with no such card
    local gone, missing, plain = tier_id(31), tier_id(32), tier_id(33)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        links = {
            [gone] = { { kind = core.LinkKind.BLOCKS, id = "x", board = "gone" } },
            [missing] = { { kind = core.LinkKind.BLOCKS, id = "y", board = "ci" } },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check next ranks each with the rest and fails on none
    eq(rank({ id = gone, labels = {} }), CHAIN_REST)
    eq(rank({ id = missing, labels = {} }), CHAIN_REST)
    eq(rank({ id = plain, labels = {} }), CHAIN_REST)
end)

test("an unreadable branch leaves a card that is read free to rank", function()
    -- Seed a head whose first links lead to a gone board, an unknown board and a missing card
    local head, child = tier_id(31), tier_id(32)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        links = {
            [head] = {
                { kind = core.LinkKind.BLOCKS, id = "x", board = "gone" },
                { kind = core.LinkKind.BLOCKS, id = "y", board = "nowhere" },
                { kind = core.LinkKind.BLOCKS, id = "z", board = "ci" },
                { kind = core.LinkKind.BLOCKS, id = child },
            },
        },
        cards_by_id = { [child] = { id = child, labels = {}, parent = tier_id(1) } },
    })

    -- Check the last link still ranks the head
    eq(epics.tier_of(backend, 2, warnings_of({}))({ id = head, labels = {} }), CHAIN_RANKED)
end)

test("a child that has started or an epic that has not gives no rank", function()
    -- Seed a ranked epic and an epic of the board with no child started
    local head, idle = tier_id(31), tier_id(32)
    local function ranked_by(parts, links)
        parts.roadmap = { cards = { roadmap_epic(1) } }
        parts.links = { [head] = links }
        local backend = roadmap_fake(parts)
        return epics.tier_of(backend, 2, warnings_of({}))({ id = head, labels = {} })
    end
    local near = { { kind = core.LinkKind.BLOCKS, id = "child" } }
    local far = { { kind = core.LinkKind.BLOCKS, id = "child", board = "ci" } }
    local function child_of(column)
        return { id = "child", name = "child", labels = {}, parent = tier_id(1), column = column }
    end

    -- Check a child in progress on this board and one on the board "ci" give no rank
    eq(ranked_by({ cards_by_id = { child = child_of(COLUMN.PROGRESS) } }, near), CHAIN_REST)
    eq(ranked_by({ far_cards = { child = child_of(FAR.PROGRESS) } }, far), CHAIN_REST)

    -- Check a child in Ready ranks on either board
    eq(ranked_by({ cards_by_id = { child = child_of(COLUMN.READY) } }, near), CHAIN_RANKED)
    eq(ranked_by({ far_cards = { child = child_of(COLUMN.READY) } }, far), CHAIN_RANKED)

    -- Check a child of an epic of this board that has not started gives no rank
    local parts = {
        cards = { { id = idle, kind = core.Kind.EPIC, labels = {} } },
        family = { [idle] = { epic = true, children = { done = 0, total = 1, items = {} } } },
        cards_by_id = { child = { id = "child", labels = {}, parent = idle } },
    }
    eq(ranked_by(parts, near), CHAIN_REST)
end)

test("a card that holds up two epics takes the better rank", function()
    -- Seed a head that blocks a child of the second ranked epic, then one of the first
    local head, first, second = tier_id(31), tier_id(32), tier_id(33)
    local backend = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1), roadmap_epic(2) } },
        links = {
            [head] = {
                { kind = core.LinkKind.BLOCKS, id = second },
                { kind = core.LinkKind.BLOCKS, id = first },
            },
        },
        cards_by_id = {
            [first] = { id = first, labels = {}, parent = tier_id(1) },
            [second] = { id = second, labels = {}, parent = tier_id(2) },
        },
    })

    -- Check the head takes the first epic's rank
    eq(epics.tier_of(backend, 2, warnings_of({}))({ id = head, labels = {} }), CHAIN_RANKED)

    -- Seed a started epic of the board whose waiting child the head is blocked by as well
    local started = tier_id(21)
    local waiting = {
        epic = true,
        children = {
            done = 0,
            total = 2,
            items = {
                { id = "x", name = "x", column = COLUMN.PROGRESS },
                { id = "kid", name = "kid", column = COLUMN.READY },
            },
        },
    }
    local mixed = roadmap_fake({
        roadmap = { cards = { roadmap_epic(1) } },
        cards = { { id = started, kind = core.Kind.EPIC, labels = {} } },
        family = { [started] = waiting },
        links = {
            kid = { { kind = core.LinkKind.BLOCKED_BY, id = head } },
            [head] = { { kind = core.LinkKind.BLOCKS, id = first } },
        },
        cards_by_id = { [first] = { id = first, labels = {}, parent = tier_id(1) } },
    })

    -- Check the walk's better rank beats the board epic's rank that blockers_of gives
    eq(epics.tier_of(mixed, 2, warnings_of({}))({ id = head, labels = {} }), CHAIN_RANKED)
end)

test("next reads no card twice in one call", function()
    -- Seed two Ready cards that reach one card through two paths, which blocks a ranked child
    local one, two, left, right, join =
        tier_id(31), tier_id(32), tier_id(33), tier_id(34), tier_id(35)
    local reads = { cards = {}, links = {} }
    local backend = roadmap_fake({
        reads = reads,
        roadmap = { cards = { roadmap_epic(1) } },
        links = {
            [one] = {
                { kind = core.LinkKind.BLOCKS, id = left },
                { kind = core.LinkKind.BLOCKS, id = right },
            },
            [two] = { { kind = core.LinkKind.BLOCKS, id = left } },
            [left] = { { kind = core.LinkKind.BLOCKS, id = join } },
            [right] = { { kind = core.LinkKind.BLOCKS, id = join } },
            [join] = { { kind = core.LinkKind.BLOCKS, id = tier_id(36) } },
        },
        cards_by_id = {
            [left] = { id = left, labels = {} },
            [right] = { id = right, labels = {} },
            [join] = { id = join, labels = {} },
            [tier_id(36)] = { id = tier_id(36), labels = {}, parent = tier_id(1) },
        },
    })
    local rank = epics.tier_of(backend, 2, warnings_of({}))

    -- Check both cards rank, and no card and no list of links was read a second time
    eq(rank({ id = one, labels = {} }), CHAIN_RANKED)
    eq(rank({ id = two, labels = {} }), CHAIN_RANKED)
    for key, count in pairs(reads.cards) do
        eq(count, 1, `card {key}`)
    end
    for key, count in pairs(reads.links) do
        eq(count, 1, `links {key}`)
    end
    eq(reads.cards[join], 1)
end)

test("pomb next offers a started epic child from a later lane before a plain card", function()
    -- Stub a board of two lanes: a plain card leads lane One and the epic's child sits in Two
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    function backend:__load()
        self.__detail = {
            id = "board-1",
            columns = {
                { id = "col-ready", name = COLUMN.READY },
                { id = "col-backlog", name = COLUMN.BACKLOG },
                { id = "col-progress", name = COLUMN.PROGRESS },
                { id = "col-done", name = COLUMN.DONE, is_done = true },
            },
            swimlanes = { { id = "lane-1", name = "One" }, { id = "lane-2", name = "Two" } },
        }
        self.__colors, self.__values = {}, {}
        return true
    end
    backend.stages = core.stages(nil, { COLUMN.DONE }, nil, nil)
    backend.__id = "board-1"
    local epic_row = {
        id = ID_C,
        name = "Epic",
        kind = core.Kind.EPIC,
        column_id = "col-backlog",
        children_total = 1,
        children_done = 0,
        labels = {},
    }
    local tasks = {
        [ID_A] = { id = ID_A, name = "plain", column_id = "col-ready", labels = {} },
        [ID_B] = {
            id = ID_B,
            name = "child",
            column_id = "col-ready",
            labels = {},
            parent = { id = ID_C, name = "Epic" },
        },
        [ID_C] = {
            id = ID_C,
            name = "Epic",
            kind = core.Kind.EPIC,
            column_id = "col-backlog",
            children_total = 1,
            children_done = 0,
            labels = {},
            children = {
                { id = ID_D, name = "started", column_name = COLUMN.PROGRESS, done = false },
            },
        },
    }
    function backend:__request(_, path)
        if path == "/api/boards" then
            return { { id = "board-1", name = "dotfiles" } }
        elseif path:find("/links", 1, true) or path:find("/comments", 1, true) then
            return {}
        elseif path:find("column_id=col-ready", 1, true) then
            local items = {}
            if path:find("swimlane_id=lane-1", 1, true) then
                items = { { id = ID_A } }
            elseif path:find("swimlane_id=lane-2", 1, true) then
                items = { { id = ID_B } }
            end
            return { items = items }
        elseif path:find("column_id=col-backlog", 1, true) then
            return { items = { epic_row } }
        elseif path:find("/tasks?limit=", 1, true) then
            return { items = {} }
        end
        return tasks[path:match("/api/tasks/([^/]+)$")] or {}
    end

    -- Ask for the first card with no ranking, which is the plain card of lane One
    local card = assert(backend:next(COLUMN.READY, {}))
    eq(card.id, ID_A)

    -- Ask with the ranking, which reads the epic of the card of lane Two from its task read
    card = assert(backend:next(COLUMN.READY, { tier = epics.tier_of(backend, 2, warnings_of({})) }))
    eq(card.id, ID_B)
    eq(card.parent, ID_C)
end)

-- Seed a started epic with one child in progress and two Ready, then a plain Ready card
local function epic_family_cards()
    return {
        tier_epic(1),
        tier_card(2, COLUMN.PROGRESS, { epic = 1 }),
        tier_card(3, COLUMN.READY, { epic = 1 }),
        tier_card(4, COLUMN.READY, { epic = 1 }),
        tier_card(5, COLUMN.READY),
    }
end

test("next prints the epic line under a child card and then the epics in flight block", function()
    -- Take the child of the started epic that heads Ready
    local root, home = tier_board(epic_family_cards())
    local out, code = board_support.dev(root, home, { "board", "next" })

    -- Expect the card line, then the epic line, then the block
    eq(code, 0, out)
    ok(out:find("card3", 1, true), out)
    eq(out:match("^[^\n]*\n(.*)$"), EPIC_LINE .. IN_FLIGHT .. "\n")
end)

test("next prints no epic line for a card with no epic and keeps the block", function()
    -- Leave only the plain Ready card and the started epic's progress child
    local cards = { epic_family_cards()[1], epic_family_cards()[2], epic_family_cards()[5] }
    local root, home = tier_board(cards)
    local out, code = board_support.dev(root, home, { "board", "next" })

    -- Expect the block alone under the card line
    eq(code, 0, out)
    eq(out:match("^[^\n]*\n(.*)$"), "epics in flight:\n  00000001 card1: 0 of 1 done, 1 Progress\n")
end)

test("next prints the epic line and no block when no epic is started", function()
    -- Seed an epic whose only child waits in Ready
    local root, home = tier_board({
        tier_epic(1),
        tier_card(2, COLUMN.READY, { epic = 1 }),
    })
    local out, code = board_support.dev(root, home, { "board", "next" })

    -- Expect the card line and the epic line and no block
    eq(code, 0, out)
    eq(out:match("^[^\n]*\n(.*)$"), "epic 00000001 card1: 0 of 1 done, 1 Ready\n")
end)

test("session prints the epic line and the block under its next card", function()
    -- Start a run on a board whose top Ready card is a child of a started epic
    local root, home = tier_board(epic_family_cards())
    local agent = { DEV_AGENT = "mine/one" }
    local out, code = board_support.dev(root, home, { "board", "session", "--orders", "x" }, agent)
    eq(code, 0, out)

    -- Resume it and expect the next card, its epic line and the block at the end
    out, code = board_support.dev(root, home, { "board", "session" }, agent)
    eq(code, 0, out)
    local tail = out:match("\nnext:\n[^\n]*\n(.*)$")
    eq(tail, EPIC_LINE .. IN_FLIGHT .. "\n")
end)

test("epic line warns when the family is unreadable and the rest stays", function()
    -- Read a child whose own family cannot be read, on a board that lists no epic
    local epic, child = tier_id(9), { id = tier_id(1), name = "kid", labels = {} }
    local backend = other_board_fake({ cards = {}, family = {} })
    local under, warnings = epics.under(backend, child)

    -- Expect no line and one warning that names the card and the reason
    eq(under, "")
    eq(#warnings, 1)
    ok(warnings[1]:find("could not be read: no family 00000001-", 1, true), warnings[1])

    -- Read a child whose epic is readable on a board whose open cards are not
    backend = other_board_fake({
        cards_error = "Pomb answered 500: no message.",
        family = {
            [child.id] = { epic = false, parent = { id = epic, name = "big" } },
            [epic] = {
                epic = true,
                children = {
                    done = 0,
                    total = 1,
                    items = { { id = child.id, name = "kid", column = COLUMN.READY } },
                },
            },
        },
    })
    under, warnings = epics.under(backend, child)

    -- Expect the epic line to print and one warning for the block
    eq(under, `epic {epic:sub(1, 8)} big: 0 of 1 done, 1 Ready`)
    eq(warnings, { "The epics in flight could not be read: Pomb answered 500: no message." })
end)
