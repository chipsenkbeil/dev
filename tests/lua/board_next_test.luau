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
