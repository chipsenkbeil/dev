--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local pomb = require("@dev/board/pomb")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local READY_COLUMN = board_support.READY_COLUMN
local LIVE_LEASE = board_support.LIVE_LEASE
local fake = board_support.fake
local sample = board_support.sample
local with_taste = board_support.with_taste
local export_with_first_card = board_sandbox_support.export_with_first_card
local EXPORT = board_sandbox_support.EXPORT
local PLANNED_TEXT = board_sandbox_support.PLANNED_TEXT
local READY_FIELDS = board_sandbox_support.READY_FIELDS
local SUBTASKS = board_sandbox_support.SUBTASKS
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local PLANNED_DONE_EXPORT = board_sandbox_support.PLANNED_DONE_EXPORT
local WORKING_EXPORT = board_sandbox_support.WORKING_EXPORT
local TASK = board_sandbox_support.TASK
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local curl_with = board_sandbox_support.curl_with
local queue_file = board_sandbox_support.queue_file
local make_sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local EPIC_TASK = board_sandbox_support.EPIC_TASK
local heartbeats = board_sandbox_support.heartbeats
local wait_until = board_sandbox_support.wait_until
local state_file = board_sandbox_support.state_file
local loop_pid = board_sandbox_support.loop_pid
local loop_gone = board_sandbox_support.loop_gone
local settle = board_sandbox_support.settle
local occurrences = board_sandbox_support.occurrences
local shell = board_sandbox_support.shell
local with_security = board_sandbox_support.with_security
local keepalive = board_sandbox_support.keepalive

local IDLE_LIMIT_SECONDS = 1800
local LONG_AGO_SECONDS = 3600

---Make a sandbox whose claim loops outlive the test, unless `opts.long_loop` is false.
local function sandbox(opts)
    opts = opts or {}
    if opts.long_loop == nil then
        opts.long_loop = true
    end
    return make_sandbox(opts)
end

local function refusing_moves(root)
    local REFUSED_MOVE =
        '*/move) body=\'{"message":"no room"}\'; status=409 ;;\n*/owner/release) body= ;;'
    curl_with(root, REFUSED_MOVE)
end

local function grab_then_refuse(root, holder)
    -- Build an export where the holder owns the card
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = holder,
        lease_expires_at = LIVE_LEASE,
    })

    -- Pick out the owned card's line
    local owned = support.export_task(export, ID_A)

    -- Refuse every move, and show the owned card once the grab lands
    local refusal = { path = "*/move", status = 409, body = '{"message":"no room"}' }
    override(root, {
        steps = {
            {
                prepend = { refusal },
                advance = function(route: support.Route)
                    return route.path == "*/owner"
                end,
            },
            {
                prepend = {
                    refusal,
                    { method = "GET", path = "/api/tasks/" .. ID_A, body = owned },
                },
            },
        },
    })
end

test("epic prints Pomb's already an epic refusal", function()
    -- Make Pomb refuse the epic label
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/label_fail", "1"))
    override(root, {
        {
            method = "PATCH",
            path = "*/api/tasks/" .. ID_A,
            status = 400,
            body = '{"message":"the card is already an epic"}',
        },
    })

    -- Make the card an epic and check Pomb's refusal is printed
    local out, code = dev(root, home, { "board", "epic", "11111111-a" })
    eq(code, 1, out)
    ok(out:find("the card is already an epic", 1, true), out)
end)

test("a move into progress that Pomb refuses releases the claim it just took", function()
    -- Make Pomb refuse the move after the grab
    local root, home = sandbox({ export = PLANNED_EXPORT })
    grab_then_refuse(root, "r/one")

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    eq(code, 1)
    ok(out:find("no room", 1, true), out)

    -- Check the grab and the move carried the fence
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true), calls)
    local moved = block_with(calls, "/move")
    ok(moved:find("If-Owner-Fence: 7", 1, true), moved)

    -- Check the claim was released and the state file is gone
    local released = block_with(calls, "/owner/release")
    ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), calls)
    ok(released:find("If-Owner-Fence: 7", 1, true), released)
    eq(fs.exists(state_file(home)), false)
end)

test("a move into progress of a card claimed elsewhere takes no claim", function()
    -- Seed a card held by another owner and refuse every move
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "dev@box:42",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })
    refusing_moves(root)

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    eq(code, 1)
    ok(out:find("no room", 1, true), out)

    -- Check no claim was taken
    local calls = requests(root)
    eq(calls:find("/owner", 1, true), nil)
    eq(fs.exists(state_file(home)), false)
end)

test("move into progress grabs the owner and leaving it ends the lease", function()
    -- Move the card into progress
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    eq(code, 0, out)

    -- Check the owner was grabbed under the agent name and the loop renews
    local calls = requests(root)
    ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true), calls)
    local grabbed = block_with(calls, "/owner body=")
    ok(grabbed:find('"name":"r/one"', 1, true), grabbed)
    ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Move the card out of progress
    local pid = loop_pid(home)
    assert(fs.write(root .. "/export.json", WORKING_EXPORT))
    out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW }, {
        agent = "r/one",
    })
    eq(code, 0, out)

    -- Check the lease ended and the loop stopped
    local released = block_with(requests(root), "/owner/release")
    ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    ok(released:find("If-Owner-Fence: 7", 1, true), released)
    eq(fs.exists(state_file(home)), false)
    ok(loop_gone(pid))
end)

test("a release with no claim file sends the owner fence pomb reports", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })
    assert(fs.write(root .. "/owner_name", "r/old"))

    -- Take the card from that owner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "r/old" },
        { agent = "r/one" }
    )
    ok(code == 0, out)

    -- Check the release carried the fence Pomb reports
    local released = block_with(requests(root), "/owner/release")
    ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    ok(released:find("If-Owner-Fence: 7", 1, true), released)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "r/one" })
end)

test("a release of an owner with no claim sends the owner fence", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })

    -- Report that owner with fence 9
    local task = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"agent","name":"r/old"},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":9}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", task))

    -- Take the card from that owner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "r/old" },
        { agent = "r/one" }
    )
    ok(code == 0, out)

    -- Check the release carried the reported fence
    local released = block_with(requests(root), "/owner/release")
    ok(released:find("If-Owner-Fence: 9", 1, true), released)

    -- Restore the card and release the claim
    assert(fs.write(root .. "/task.json", TASK))
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "r/one" })
end)

test("take --from refuses when the holder changed before the release", function()
    -- Seed a card whose holder changes before the release
    local cards = sample()
    cards[1].claimant = "r/old"
    local backend = fake(cards)
    local released = {}
    function backend:release(id, _, expected)
        released[#released + 1] = { id, expected }
        local held = "r/third"
        if expected and expected ~= held then
            return nil,
                "Card " .. id .. " is held by " .. held .. " now, not by " .. expected .. "."
        end
        cards[1].claimant = nil
        return true
    end

    -- Take the card from the old holder
    local result = board.run("take", { "11111111-a", "--from", "r/old", "--as", "r/one" }, backend)

    -- Check the take was refused and left the holder alone
    eq(result.code, 1, result.message)
    ok(result.message:find("is held by r/third now, not by r/old", 1, true), result.message)
    eq(released, { { ID_A, "r/old" } })
    eq(cards[1].claimant, "r/old")
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "claim" and call[1] ~= "note", "the refused take went on: " .. call[1])
    end
end)

test("pomb release sends no owner release when the holder changed", function()
    -- Fake a backend whose card is held by a third owner
    local backend = assert(pomb.new({
        url = "https://pomb.example",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    local sent = {}
    function backend:__request(method, path)
        sent[#sent + 1] = method .. " " .. path
        return {
            owner = {
                holder = { kind = "agent", name = "r/third" },
                lease_expires_at = "2999-01-01T00:00:00Z",
                live = true,
                fence = 9,
            },
        }
    end

    -- Release as the old holder and check only the lookup was sent
    local released, message = backend:release(ID_A, 9, "r/old")
    eq(released, nil)
    ok(message:find("is held by r/third now, not by r/old", 1, true), message)
    eq(sent, { "GET /api/tasks/" .. ID_A })

    -- Release as the real holder and check the release was sent
    eq({ backend:release(ID_A, 9, "r/third") }, { true })
    eq(sent[#sent], "POST /api/tasks/" .. ID_A .. "/owner/release")
end)

test("take --from prints the sentence for a card a person holds", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })

    -- Report a person as the holder
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Take the card from the person
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "member 7" },
        { agent = "r/one" }
    )
    assert(fs.write(root .. "/task.json", TASK))

    -- Check the refusal names the member
    eq(code, 1, out)
    ok(
        out:find("The card is held by member 7. Only that member can release it in Pomb.", 1, true),
        out
    )
end)

test("a refused move into progress frees the owner", function()
    -- Make Pomb refuse the move after the grab
    local root, home = sandbox({ export = PLANNED_EXPORT })
    grab_then_refuse(root, "r/one")

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    eq(code, 1, out)
    ok(out:find("no room", 1, true), out)

    -- Check the grab, the refused move and the release came in order
    local calls = requests(root)
    local grab = calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true)
    local refused = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    local freed = calls:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true)
    ok(grab and refused and freed and grab < refused and refused < freed, calls)
    local released = block_with(calls, "/owner/release")
    ok(released:find("If-Owner-Fence: 7", 1, true), released)
    eq(fs.exists(state_file(home)), false)

    -- Check the loop stopped renewing
    local stopped = heartbeats(root)
    dev_os.run({ "sleep", "0.6" })
    eq(heartbeats(root), stopped)
end)

test("ask ends the owner lease and a plain move to blocked keeps it", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    local pid = loop_pid(home)

    -- Ask the question
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
            "--why",
            "Only he can choose",
        })
    )
    eq(code, 0, out)
    eq(out, "asked 11111111\n")

    -- Check the lease ended after the question and the loop stopped
    local calls = requests(root)
    local asked = calls:find('"kind":"question"', 1, true)
    local freed = calls:find("/owner/release", 1, true)
    ok(asked and freed and asked < freed, calls)
    local released = block_with(calls, "/owner/release")
    ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    ok(released:find("If-Owner-Fence: 7", 1, true), released)
    eq(fs.exists(state_file(home)), false)
    ok(loop_gone(pid))

    -- Claim a second card and wait for the loop to renew
    local kept_root, kept_home = sandbox({ export = PLANNED_EXPORT })
    dev(kept_root, kept_home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(kept_root) >= 1
    end))
    local before = heartbeats(kept_root)

    -- Move it to Blocked and check the claim was kept
    out, code = dev(kept_root, kept_home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    eq(code, 0, out)
    eq(read(kept_root, "calls"):find("/owner/release", 1, true), nil)
    eq(fs.exists(state_file(kept_home)), true)
    ok(wait_until(function()
        return heartbeats(kept_root) > before
    end))
    dev(kept_root, kept_home, { "board", "release", "11111111-a" })
end)

test("ask keeps the owner lease when Pomb refuses the question", function()
    -- Claim the card and make Pomb refuse the question
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    assert(fs.write(root .. "/ask_refusal", '{"message":"question.why is required"}'))

    -- Ask the question
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        })
    )
    eq(code, 1, out)
    ok(out:find("question.why is required", 1, true), out)

    -- Check the lease was kept
    local calls = requests(root)
    ok(calls:find('"kind":"question"', 1, true), calls)
    eq(calls:find("/owner/release", 1, true), nil)
    eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

local ROLE = "reviewer"

local OWNER_QUESTION = with_taste({
    "board",
    "ask",
    "11111111-a",
    "--question",
    "Which way?",
    "--choice",
    support.COLUMN_NAME.READY .. "=Ship it",
    "--choice",
    support.COLUMN_NAME.ICEBOX .. "=Park it",
    "--recommend",
    "1",
    "--why",
    "Only he can choose",
})

test(
    "ask pins the Pomb contract: a claim Pomb already released draws no refusal and no release",
    function()
        -- Claim the card, then drop the owner as a Pomb question write does
        local root, home = sandbox({ export = PLANNED_EXPORT })
        dev(root, home, { "board", "take", "11111111-a" })
        assert(fs.remove(root .. "/owner_name"))

        -- Ask the owner question
        local out, code = dev(root, home, OWNER_QUESTION)

        -- Check it exits 0 with no refusal, sent no release and dropped the claim state
        eq(code, 0, out)
        eq(out, "asked 11111111\n")
        local calls = requests(root)
        ok(calls:find('"kind":"question"', 1, true), calls)
        eq(calls:find("/owner/release", 1, true), nil)
        eq(fs.exists(state_file(home)), false)
    end
)

test("ask --to keeps the claim and sends no release", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Ask a role instead of the owner
    local args = table.move(OWNER_QUESTION, 1, #OWNER_QUESTION, 1, {})
    args[#args + 1] = "--to"
    args[#args + 1] = ROLE
    local out, code = dev(root, home, args)

    -- Check the claim state and the owner stayed
    eq(code, 0, out)
    eq(requests(root):find("/owner/release", 1, true), nil)
    eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

test("a move out of blocked ends the owner lease", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    local pid = loop_pid(home)

    -- Move the card to Blocked and check the lease was kept
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    eq(code, 0, out)
    eq(requests(root):find("/owner/release", 1, true), nil)
    eq(fs.exists(state_file(home)), true)
    local before = heartbeats(root)
    ok(wait_until(function()
        return heartbeats(root) > before
    end))
    eq(fs.exists(state_file(home)), true, "the keepalive loop lapsed before the second move")

    -- Move the card out of Blocked
    out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BACKLOG })
    eq(code, 0, out)

    -- Check the lease ended and the loop stopped
    local released = block_with(requests(root), "/owner/release")
    ok(released, "no owner release in calls")
    ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    ok(released:find("If-Owner-Fence: 7", 1, true), released)
    eq(fs.exists(state_file(home)), false)
    ok(loop_gone(pid))
    local after = settle(root)
    eq(heartbeats(root), after)
end)

test("take of a card a live owner holds names the owner and the lease end", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    eq(out, "moved 11111111 to Blocked\n")
    eq(code, 0)
    assert(fs.write(root .. "/hb_status", "409"))
    assert(fs.write(root .. "/owner_held", ""))
    out, code = dev(root, home, { "board", "take", "11111111-a" })
    eq(code, 1, out)
    ok(out:find("owned by dotfiles/other", 1, true), out)
    ok(out:find("until 2999-01-01T00:00:00Z", 1, true), out)
end)

test("move to ready takes an epic like any card", function()
    -- Seed a planned epic
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
    })
    local root, home = sandbox({
        export = export,
        task = EPIC_TASK:format(3),
    })

    -- Move the epic to Ready and check the move was sent
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.READY })
    eq(code, 0, out)
    ok(requests(root):find("/move", 1, true), requests(root))
end)

test("a queued change that hits the needs:human refusal is dropped with its reason", function()
    -- Seed a needs:human card and a queued move of it
    local export = EXPORT:gsub('"labels":%["docs"%]', '"labels":["needs:human"]', 1)
    local root, home = sandbox({ export = export })
    local queue = queue_file(home)
    assert(fs.mkdir(home .. "/state/dev/boards", { parents = true }))
    assert(
        fs.write(
            queue,
            '[{"sub":"move","args":["11111111-a","review"],"at":"2026-10-30T00:00:00Z"}]\n'
        )
    )

    -- List the board and check the queued change was dropped with its reason
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 0, out)
    ok(out:find("dropped move 11111111-a: 11111111 is labelled needs:human", 1, true), out)
    eq(fs.exists(queue), false)
    eq(requests(root):find("/move", 1, true), nil)
end)

test("a release the server refuses after a move warns and the move succeeds", function()
    -- Claim the card and make the server refuse the release
    local root, home = sandbox({ export = PLANNED_DONE_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    curl_with(root, "*/owner/release) body=; status=503 ;;")

    -- Move the card to Done
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.DONE })

    -- Check the move succeeded with a warning and dropped the state
    eq(code, 0)
    ok(out:find("moved 11111111 to Done", 1, true), out)
    ok(out:find("the claim was not released", 1, true), out)
    eq(fs.exists(state_file(home)), false)
end)

test("a release refused for a card a person holds is written from its reason", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_DONE_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Report a person as the holder
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Move the card to Done and check the warning gives the reason
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.DONE })
    eq(code, 0, out)
    ok(
        out:find(
            "Moved, but the claim was not released. The card is held by member 7. "
                .. "Only that member can release it in Pomb.",
            1,
            true
        ),
        out
    )
end)

test("move into progress keeps the loop and the state", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Move the card into progress and check the state was kept
    dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    eq(fs.exists(state_file(home)), true)

    -- Check the loop keeps renewing
    local seen = heartbeats(root)
    ok(wait_until(function()
        return heartbeats(root) > seen
    end))
    dev(root, home, { "board", "release", "11111111-a" })
end)

test("the loop ends by itself after twice the card's size", function()
    local root, home = sandbox({ export = PLANNED_EXPORT, long_loop = false })
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return not fs.exists(state_file(home))
    end))
    eq(settle(root), 10)
end)

test("a renewal the server refuses ends the loop", function()
    local root, home = sandbox({ export = PLANNED_EXPORT, long_loop = false })
    assert(fs.write(root .. "/hb_status", "409"))
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return not fs.exists(state_file(home))
    end))
    eq(settle(root), 1)
end)

test("a renewal that cannot reach the server keeps trying", function()
    -- Make every renewal fail with a server error
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/hb_status", "503"))

    -- Claim the card and wait for several renewals
    dev(root, home, { "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(root) >= 3
    end))

    -- Check the loop is still alive
    eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

test("a second take renews with the stored fence", function()
    -- Take the same card twice
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Check the renewal carried the stored fence
    ok(
        block_with(requests(root), "/api/tasks/" .. ID_A .. "/owner/renew")
            and block_with(requests(root), "/api/tasks/" .. ID_A .. "/owner/renew"):find(
                "If-Owner-Fence: 7",
                1,
                true
            ),
        requests(root)
    )

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

test("take and release want exactly one card", function()
    local root, home = sandbox()
    for _, sub in ipairs({ "take", "release" }) do
        local _, code = dev(root, home, { "board", sub })
        eq(code, 2)
        _, code = dev(root, home, { "board", sub, "11111111-a", "extra" })
        eq(code, 2)
    end
end)

test("the token never reaches argv, the environment, the state or the output", function()
    -- Claim the card verbosely and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out = dev(root, home, { "-vv", "board", "take", "11111111-a" })
    ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Capture the process list, then release the claim verbosely
    local ps = dev_os.capture({ "ps", "-ax", "-o", "command=" })
    out = out .. dev(root, home, { "-vv", "board", "release", "11111111-a" })

    -- Check the token shows up nowhere
    eq(out:find(TOKEN, 1, true), nil)
    eq(ps:find(TOKEN, 1, true), nil)
    eq(read(home, "state/dev/board/" .. ID_A):find(TOKEN, 1, true), nil)
end)

test("a lapsed owner lease counts as unowned in ls", function()
    -- Seed one card with a live lease and one with a lapsed lease
    local root, home = sandbox()
    assert(fs.write(root .. "/export.json", '{"tasks":[' .. support.pomb_export_task({
        id = ID_A,
        name = "First",
        column_id = READY_COLUMN,
        color_id = false,
        holder = "dev@box:42",
        lease_expires_at = LIVE_LEASE,
    }) .. "," .. support.pomb_export_task({
        id = ID_B,
        name = "Second",
        column_id = READY_COLUMN,
        position = 2,
        color_id = false,
        holder = "dev@old:1",
        lease_expires_at = "2001-01-01T00:00:00Z",
    }) .. "]}"))

    -- List the board and check only the live lease names an owner
    local out = dev(root, home, { "board", "ls" })
    eq(
        out,
        table.concat({
            "11111111  Ready  unsized  -  dev@box:42  First",
            "11111111  Ready  unsized  -  -           Second",
            "",
        }, "\n")
    )
end)

test("next skips live owned cards and takes lapsed ones", function()
    -- Build a card owned until a given stamp
    local function owned(until_stamp)
        return (
            TASK:gsub(
                '"labels":%["docs"%]',
                '"labels":["docs"],"owner":{"holder":{"kind":"agent","name":"dev@box:42"},'
                    .. '"lease_expires_at":"'
                    .. until_stamp
                    .. '","live":true,"fence":3}',
                1
            )
        )
    end

    -- Check a live owner hides the card
    local root, home = sandbox({ task = owned("2999-01-01T00:00:00Z") })
    local out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    eq(out, "No ready cards.\n")

    -- Check a lapsed owner offers the card
    root, home = sandbox({ task = owned("2001-01-01T00:00:00Z") })
    out, code = dev(root, home, { "board", "next" })
    eq(code, 0, out)
    ok(out:find("^11111111  Ready  1 Pomodoro  docs  First"), out)
end)

---Run two ticks of the loop beside the activity stamps `stamps` describes, and count its renewals.
---@param stamps the `claimant` and `card` stamps as `{ age, pid }`, nil for a missing file
---@return root the sandbox root
---@return renewals how many renewals the loop sent
local function stamped_loop(stamps)
    -- A claim state file and the stamps the test asks for
    local root = make_sandbox({})
    with_security(root)
    assert(fs.write(root .. "/state", "fence=7\n"))
    local files = { claimant = root .. "/name.seen", card = root .. "/card.cardseen" }
    for key, stamp in pairs(stamps) do
        assert(fs.write(files[key], `at={os.time() - stamp.age}\npid={stamp.pid or 0}\n`))
    end

    -- Run the loop and count what it sent
    local line = keepalive(root, 2, 0, nil, nil, {
        limit = IDLE_LIMIT_SECONDS,
        seen = files.claimant,
        card_seen = files.card,
    })
    shell(root, root .. "/pass.lock", line, "600")
    return root, occurrences(requests(root), "/owner/renew")
end

test("a keep-alive loop ends when its claimant has been idle past the limit", function()
    -- Run the loop with both stamps older than the limit
    local root, renewals = stamped_loop({
        claimant = { age = LONG_AGO_SECONDS },
        card = { age = LONG_AGO_SECONDS },
    })

    -- Expect no renewal and no state file
    eq(renewals, 0)
    eq(fs.exists(root .. "/state"), false)
end)

test("a keep-alive loop ends when the process that stamped it has exited", function()
    -- A process id that ran and was reaped
    local child = assert(dev_os.spawn({ "true" }))
    child:wait()

    -- Both stamps are old and name that process
    local _, renewals = stamped_loop({
        claimant = { age = LONG_AGO_SECONDS, pid = child.pid },
        card = { age = LONG_AGO_SECONDS, pid = child.pid },
    })
    eq(renewals, 0)
end)

test("a keep-alive loop goes on while its claimant is active", function()
    -- A claimant that ran a command a moment ago
    local _, renewals = stamped_loop({
        claimant = { age = 1 },
        card = { age = LONG_AGO_SECONDS },
    })
    eq(renewals, 2)

    -- A claimant whose old stamp names a dev process that still runs
    _, renewals = stamped_loop({
        claimant = { age = LONG_AGO_SECONDS, pid = dev_os.getpid() },
        card = { age = LONG_AGO_SECONDS },
    })
    eq(renewals, 2)

    -- No stamp yet, since the loop has not run for the limit
    _, renewals = stamped_loop({})
    eq(renewals, 2)

    -- One old stamp and one missing file, with the limit not yet passed since the start
    _, renewals = stamped_loop({ claimant = { age = LONG_AGO_SECONDS } })
    eq(renewals, 2)
end)

test("a keep-alive loop goes on while another agent of the same card is active", function()
    -- The claimant is quiet and a reviewer of its card ran a command a moment ago
    local _, renewals = stamped_loop({
        claimant = { age = LONG_AGO_SECONDS },
        card = { age = 1 },
    })
    eq(renewals, 2)
end)

test("a dev command under an agent name stamps that name as active", function()
    -- Run a command as a helper whose name ends in a card id
    local root, home = make_sandbox({})
    dev(root, home, { "board", "ls" }, { agent = "dotfiles/helper/ffd319f0" })

    -- Expect both the name and the card stamped with the epoch second and a pid
    local stamp = read(home, "state/dev/board/dotfiles@helper@ffd319f0.seen")
    ok(stamp:find("^at=%d+\npid=%d+\n$"), stamp)
    stamp = read(home, "state/dev/board/ffd319f0.cardseen")
    ok(stamp:find("^at=%d+\npid=%d+\n$"), stamp)

    -- A name with no card id stamps only its own file
    dev(root, home, { "board", "ls" }, { agent = "dotfiles/lander" })
    ok(fs.exists(home .. "/state/dev/board/dotfiles@lander.seen"))
end)

test("a take under an agent name starts the claim with fresh stamps", function()
    -- Take the card as a lander
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" }, { agent = "dotfiles/lander" })

    -- Expect the name and the card stamped
    ok(read(home, "state/dev/board/dotfiles@lander.seen"):find("^at=%d+\n"))
    ok(read(home, "state/dev/board/11111111.cardseen"):find("^at=%d+\n"))
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "dotfiles/lander" })
end)

test("the keep-alive loop stamps nobody as active", function()
    -- Run the loop for one tick under an agent name
    local root = make_sandbox({})
    with_security(root)
    assert(fs.write(root .. "/state", "fence=7\n"))
    shell(root, root .. "/pass.lock", keepalive(root, 1, 0), "600", {
        DEV_AGENT = "dotfiles/loop",
        XDG_STATE_HOME = root .. "/xdg",
    })

    -- Expect no stamp for the loop's name
    eq(fs.exists(root .. "/xdg/dev/board/dotfiles@loop.seen"), false)
end)
