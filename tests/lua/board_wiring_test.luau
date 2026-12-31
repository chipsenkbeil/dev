--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local activity = require("@dev/board/activity")
local board = require("@dev/board")
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local core = require("@dev/board/core")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local localboard = require("@dev/board/localboard")
local runner = require("@dev/board/runner")
local store = require("@dev/board/store")
local support = require("./support")
local turn = require("@dev/board/turn")
local wiring = require("@dev/board/wiring")

local GATEWAY = "Pomb answered 502."
local WAIT_SECONDS = 20
local HOLD_SECONDS = 1000
local TOLERANCE_SECONDS = 0.001

local clock

local function board_home()
    -- A project whose board is local and named mine
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    }, {})

    -- A private home with an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")

    -- A board with no turn card, so the first asker makes its own
    local out, code = support.dev(root, { "board", "init" }, {
        env = { HOME = home, XDG_STATE_HOME = home .. "/state" },
    })
    assert(code == 0, out)
    support.drop_turn_card(support.board_file(home, "mine"))
    return home
end

local function backend_at(home)
    -- The state directory the board and the turn read
    dev_os.setenv("XDG_STATE_HOME", home .. "/state")

    -- A clock that only the naps move
    clock = os.time()
    store.now = function()
        return clock
    end

    -- The local board with the default stages
    local backend = localboard.new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })
    backend.stages = board.stages(nil, {})
    return backend
end

local function waiting(run)
    -- A lease long enough that the holder never loses the turn to the fake clock
    local lease = turn.LEASE_SECONDS
    local nap = dev_os.nap
    local naps = {}
    turn.LEASE_SECONDS = HOLD_SECONDS

    -- A nap that records its length and moves the clock instead of sleeping
    dev_os.nap = function(seconds: number)
        naps[#naps + 1] = seconds
        clock = clock + seconds
    end

    -- The run, with both patches undone before a failure surfaces
    local passed, err = pcall(run)
    dev_os.nap = nap
    turn.LEASE_SECONDS = lease
    assert(passed, err)
    return naps
end

local function total(naps)
    local sum = 0
    for _, seconds in ipairs(naps) do
        sum = sum + seconds
    end
    return sum
end

local function waiter(backend, seconds)
    local id = assert(backend:add("work", board.DEFAULT_NAMES.review, {})).id
    return {
        backend = backend,
        name = "beta",
        id = id,
        short = id:sub(1, board.MIN_PREFIX),
        wait = seconds,
    }
end

test("await_turn sleeps no longer than its wait and looks once at the deadline", function()
    -- A waiter whose card reads are counted
    local backend = backend_at(board_home())
    local opts = waiter(backend, WAIT_SECONDS)
    local looks = 0
    local card = backend.card
    function backend:card(id)
        if id == opts.id then
            looks = looks + 1
        end
        return card(self, id)
    end

    -- A wait on a turn that another agent holds the whole time
    local hold, message
    local naps = waiting(function()
        assert(turn.take(backend, "alpha", "aaaa1111"))
        hold, message = wiring.await_turn(opts)
    end)

    -- The naps fill the wait and no more, with one look per nap and one at the deadline
    eq(hold, nil)
    ok(message:find("held by alpha", 1, true), message)
    ok(math.abs(total(naps) - WAIT_SECONDS) < TOLERANCE_SECONDS, total(naps))
    eq(looks, #naps + 1)
end)

test("await_turn leaves the queue when its wait ends", function()
    -- A waiter that gives up on a held turn
    local backend = backend_at(board_home())
    local opts = waiter(backend, WAIT_SECONDS)
    local first
    waiting(function()
        first = assert(turn.take(backend, "alpha", "aaaa1111"))
        wiring.await_turn(opts)
    end)

    -- The next asker takes the freed turn, so the waiter left the line
    turn.release(backend, first)
    local third = turn.take(backend, "gamma", "cccc3333")
    ok(third, "the waiter that gave up kept its place in the line")
end)

test("await_turn with a wait of 0 asks once and never sleeps", function()
    -- A waiter that asks for no wait on a held turn
    local backend = backend_at(board_home())
    local opts = waiter(backend, 0)
    local hold, message
    local first
    local naps = waiting(function()
        first = assert(turn.take(backend, "alpha", "aaaa1111"))
        hold, message = wiring.await_turn(opts)
    end)

    -- It is refused at once and sleeps never
    eq(hold, nil)
    ok(message:find("held by alpha", 1, true), message)
    eq(naps, {})

    -- It joined no line, so the next asker takes the freed turn
    turn.release(backend, first)
    ok(turn.take(backend, "gamma", "cccc3333"), "a wait of 0 joined the line")
end)

test("a renewal keeps the loop for the longer of the cap and the row's seconds", function()
    -- A card claimed by the caller on a local board
    local home = board_home()
    backend_at(home)
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }

    -- A backend that records the tick count each keepalive starts with
    local ticks
    local stub = {
        claim = function(_: core.Backend, _: string, _: string, opts: core.ClaimOpts)
            return opts.fence
        end,
        keepalive = function(_: core.Backend, _: string, _: number, count: number)
            ticks = count
            return 0
        end,
    }

    -- The row lengths and the tick counts they should give
    local cases = {
        { seconds = nil, ticks = 20 },
        { seconds = 600, ticks = 20 },
        { seconds = 7200, ticks = 24 },
        { seconds = 7201, ticks = 25 },
    }

    -- Renew the claim for each row length and check the ticks
    for _, case in ipairs(cases) do
        assert(claims.write({ card = card.id, fence = 3 }))
        eq(runner.renew_claim(stub, card, "dotfiles/a", case.seconds), nil)
        eq(ticks, case.ticks, tostring(case.seconds))
    end
end)

local function row_stub(answers)
    -- A backend that answers each claim call in turn and records what it was asked
    local stub = { asked = {}, started = {} }
    function stub:claim(_, _, opts)
        self.asked[#self.asked + 1] = opts.fence or "none"
        local answer = table.remove(answers, 1)
        if answer == 502 then
            return nil, GATEWAY
        end
        return answer
    end
    function stub:failure(message)
        if message == GATEWAY then
            return { reason = core.TransportReason.REFUSED, detail = { status = 502 } }
        end
        return nil
    end
    function stub:keepalive(_, fence)
        self.started[#self.started + 1] = fence
        return 0
    end
    return stub
end

test("a claim call answered 502 and then 200 at a row start renews the claim", function()
    -- A claimed card with a state file and a backend that answers 502 first
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local stub = row_stub({ 502, 4 })

    -- Renew at a row start
    local why
    local naps = waiting(function()
        why = runner.renew_claim(stub, card, "dotfiles/a", nil, true)
    end)

    -- The call was sent again after a pause, and the loop restarted on the new fence
    eq(why, nil)
    eq(stub.asked, { 3, 3 })
    eq(naps, { 2 })
    eq(stub.started, { 4 })
    eq(claims.read(card.id).fence, 4)
end)

test("a claim call answered 502 three times gives up with its message", function()
    -- A backend that answers 502 every time
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local stub = row_stub({ 502, 502, 502, 5 })

    -- Renew at a row start
    local why
    local naps = waiting(function()
        why = runner.renew_claim(stub, card, "dotfiles/a", nil, true)
    end)

    -- Three calls were sent with a pause between them, and the loop was left alone
    eq(why, GATEWAY)
    eq(#stub.asked, 3)
    eq(naps, { 2, 4 })
    eq(stub.started, {})
    eq(claims.read(card.id).fence, 3)
end)

test("a row start of a check renews the claim of the card and of each member", function()
    -- Two cards the board names for the caller, each with a lapsed claim state
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    local member = { id = "dddd4444", size = "2 Pomodori", claimant = "dotfiles/a" }
    local stub = row_stub({ 6, 7 })

    -- Start a row for both
    wiring.renew_check_claims({
        name = "dotfiles/a",
        backend = stub,
        card = card,
        members = { { card = card }, { card = member } },
    }, nil)

    -- Each card took its claim again with its own loop
    eq(stub.asked, { "none", "none" })
    eq(stub.started, { 6, 7 })
    eq(claims.read(card.id).fence, 6)
    eq(claims.read(member.id).fence, 7)
end)

test("a queue wait window renews the claim of the claimant with the window's seconds", function()
    -- A claimed card with a state file and a backend that records the tick count
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local ticks
    local stub = row_stub({ 4 })
    function stub:keepalive(_, fence, count)
        self.started[#self.started + 1] = fence
        ticks = count
        return 0
    end

    -- Renew for a window that outlasts the size's cap
    wiring.queue_renewer({ name = "dotfiles/a", backend = stub, card = card })(7201)

    -- The claim was renewed and its loop restarted for the longer window
    eq(stub.started, { 4 })
    eq(ticks, 25)
end)

test("a queue wait window renews the claim of each member of the check", function()
    -- Two cards the caller holds, each with a claim state
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    local member = { id = "dddd4444", size = "2 Pomodori", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    assert(claims.write({ card = member.id, fence = 5 }))
    local stub = row_stub({ 4, 6 })

    -- Renew for one window
    wiring.queue_renewer({
        name = "dotfiles/a",
        backend = stub,
        card = card,
        members = { { card = card }, { card = member } },
    })(600)

    -- Each card renewed on its own fence
    eq(stub.asked, { 3, 5 })
    eq(stub.started, { 4, 6 })
end)

test("a land row renews the claim of the card and of each other landing card", function()
    -- Two cards the caller holds, each with a claim state
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    local other = { id = "dddd4444", size = "2 Pomodori", claimant = "dotfiles/a" }
    local stranger = { id = "eeee5555", size = "2 Pomodori", claimant = "dotfiles/b" }
    assert(claims.write({ card = card.id, fence = 3 }))
    assert(claims.write({ card = other.id, fence = 5 }))
    local stub = row_stub({ 4, 6 })

    -- Renew for one row, with a third card that another agent holds
    wiring.land_renewer(stub, card, { other, stranger }, "dotfiles/a")(600)

    -- The caller's two cards renewed and the stranger's card asked nothing
    eq(stub.asked, { 3, 5 })
    eq(stub.started, { 4, 6 })
end)

test("a queue wait window of a caller that is not the claimant renews nothing", function()
    -- A card that another agent holds
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/b" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local stub = row_stub({ 4 })

    -- Renew for a window as a caller that is not the claimant
    wiring.queue_renewer({ name = "dotfiles/a", backend = stub, card = card })(7200)

    -- No claim was asked for and no loop started
    eq(stub.asked, {})
    eq(stub.started, {})
end)

test("a renewal for a card with no claimant or another caller's claim asks nothing", function()
    -- A card nobody holds and a card the caller does not hold
    backend_at(board_home())
    local unheld = { id = "cccc3333", size = "2 Pomodori" }
    local other = { id = "dddd4444", size = "2 Pomodori", claimant = "dotfiles/b" }
    local stub = row_stub({ 6 })

    -- Renew them as other commands do, with no row start
    eq(runner.renew_claim(stub, unheld, "dotfiles/a", nil, true), nil)
    eq(runner.renew_claim(stub, other, "dotfiles/a"), nil)

    -- Nothing was asked and nothing started
    eq(stub.asked, {})
    eq(stub.started, {})
end)

test("a row start after the keepalive loop ended takes the claim again", function()
    -- A card the board names for the caller, with no claim state left
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    eq(claims.read(card.id), nil)
    local stub = row_stub({ 6 })

    -- Renew at a row start
    eq(runner.renew_claim(stub, card, "dotfiles/a", nil, true), nil)

    -- The claim was asked for with no old fence, and the loop and its state are back
    eq(stub.asked, { "none" })
    eq(stub.started, { 6 })
    eq(claims.read(card.id).fence, 6)
end)

test("a renewal without a row start leaves a lapsed claim alone", function()
    -- A card the board names for the caller, with no claim state left
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    local stub = row_stub({ 6 })

    -- Renew as the other commands do
    eq(runner.renew_claim(stub, card, "dotfiles/a"), nil)

    -- Nothing was asked and nothing started
    eq(stub.asked, {})
    eq(stub.started, {})
    eq(claims.read(card.id), nil)
end)

test("a row start while another agent holds the card names it and takes no claim", function()
    -- A card that the board names for another agent
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/b" }
    local stub = row_stub({ 7 })

    -- Renew at a row start
    local why = runner.renew_claim(stub, card, "dotfiles/a", nil, true)

    -- The message names the holder, and no claim was asked for or started
    ok(why:find("dotfiles/b", 1, true), why)
    eq(stub.asked, {})
    eq(stub.started, {})
    eq(claims.read(card.id), nil)
end)

local function claim_stub(fails)
    local stub = { released = 0 }
    function stub:claim(_, _, opts)
        return opts.fence or 1
    end
    function stub:comments()
        if fails == "comments" then
            return nil, "Pomb is down."
        end
        return {}
    end
    function stub:note()
        if fails == "note" then
            return nil, "Note refused."
        end
        return true
    end
    function stub:release()
        self.released = self.released + 1
        return true
    end
    function stub:keepalive()
        if fails == "keepalive" then
            return nil, "keepalive refused"
        end
        return 0
    end
    return stub
end

test("take keeps a renewed claim when the comments cannot be read", function()
    -- A card whose claim is already held with a fence
    backend_at(board_home())
    local card = { id = "cccc3333", size = "1 Pomodoro", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))

    -- Claim it again through a backend whose comments cannot be read
    local stub = claim_stub("comments")
    local result, fence = runner.claim_card(stub, card, "dotfiles/a")

    -- Check the claim is kept, not released, and the output says why
    eq(result.code, nil)
    eq(fence, 3)
    eq(stub.released, 0)
    ok(
        result.output:find(
            "The claim is kept. Its comments could not be read. Pomb is down.",
            1,
            true
        ),
        result.output
    )
end)

test("single_plan.records the one row of a one-row card", function()
    local plan = check.single_plan(
        { "dev --remote test -- tests/a_test.lua" },
        { { "dev", "--remote", "test", "--", "tests/a_test.lua" } }
    )
    eq(plan, {
        rows = { { index = 1, job = "test", run = "dev --remote test -- tests/a_test.lua" } },
        args = { "tests/a_test.lua" },
    })
end)

test("single_plan.refuses several rows and a row that is no ci job", function()
    local lint = { "dev", "--remote", "lint" }
    local test_argv = { "dev", "--remote", "test" }
    eq(check.single_plan({ "dev --remote lint", "dev --remote test" }, { lint, test_argv }), nil)
    eq(check.single_plan({ "true" }, { { "true" } }), nil)
    eq(check.single_plan({ "! dev --remote lint" }, { lint }), nil)
end)

test("row_plan.picks one row of a card of several rows", function()
    local lint = { "dev", "--remote", "lint" }
    local test_argv = { "dev", "--remote", "test", "--", "tests/a_test.lua" }
    local commands = { "dev --remote lint", "dev --remote test -- tests/a_test.lua", "true" }
    local argvs = { lint, test_argv, { "true" } }
    eq(check.row_plan(commands, argvs, 2), {
        rows = { { index = 2, job = "test", run = commands[2] } },
        args = { "tests/a_test.lua" },
    })
    local plan, why = check.row_plan(commands, argvs, 3)
    eq(plan, nil)
    eq(why, check.Refusal.NOT_JOB)
    plan, why = check.row_plan(commands, argvs, 4)
    eq(plan, nil)
    eq(why, check.Refusal.NO_ROW)
    plan, why = check.row_plan({ "! dev --remote lint" }, { lint }, 1)
    eq(plan, nil)
    eq(why, check.Refusal.NEGATED)
end)

local function own_spec(fields)
    return table.concat({
        'local c = require("@dev/command")',
        'return c({ summary = "Run it.", ' .. fields .. "run = function() end })",
        "",
    }, "\n")
end

test("runs_own is true for a runs_local, fetch or patch command with no job of its name", function()
    local root = support.sandbox({
        [".dev/commands/local_one.luau"] = own_spec("runs_local = true, "),
        [".dev/commands/fetch_one.luau"] = own_spec('fetch = { job = "client", file = "ci" }, '),
        [".dev/commands/patch_one.luau"] = own_spec('patch = { job = "client", file = "p" }, '),
        [".dev/commands/plain_one.luau"] = own_spec(""),
    }, {})
    local own = check.runs_own(root, function()
        return { "lint", "test" }
    end)
    eq(own("local_one"), true)
    eq(own("fetch_one"), true)
    eq(own("patch_one"), true)
    eq(own("plain_one"), false)
    eq(own("no_such_one"), false)
    eq(own("lint"), false)
end)

test("runs_own is false for a runs_local command that shares its name with a job", function()
    local root = support.sandbox({
        [".dev/commands/test.luau"] = own_spec("runs_local = true, "),
    }, {})
    local own = check.runs_own(root, function()
        return { "lint", "test" }
    end)
    eq(own("test"), false)
end)

---The words of a row of a command that starts its own run
local OWN_ARGV = { "dev", "--remote", "platformtest" }
local OWN_TEXT = "dev --remote platformtest"

local function own_name(name)
    return name == "platformtest"
end

test("row_plan takes a row of a command that starts its own run as a row with no job", function()
    eq(check.row_plan({ OWN_TEXT }, { OWN_ARGV }, 1, own_name), {
        rows = { { index = 1, run = OWN_TEXT } },
        args = {},
    })
end)

test("single_plan takes the one row of a command that starts its own run", function()
    eq(check.single_plan({ OWN_TEXT }, { OWN_ARGV }, own_name), {
        rows = { { index = 1, run = OWN_TEXT } },
        args = {},
    })
end)

test("job_row leaves a command that starts its own run and keeps every other name", function()
    eq(check.job_row(OWN_ARGV, own_name), nil)
    eq(check.job_row({ "dev", "--remote", "lint" }, own_name), "lint")
    eq(check.job_row(OWN_ARGV), "platformtest")
end)

test("job_row takes a hyphen inside a job name and refuses one that leads it", function()
    eq(check.job_row({ "dev", "--remote", "test-macos" }), "test-macos")
    eq(check.job_row({ "dev", "--remote", "test_macos" }), "test_macos")
    eq(check.job_row({ "dev", "--remote", "-macos" }), nil)
    eq(check.job_row({ "dev", "--remote", "--list" }), nil)
end)

test("row_plan and single_plan plan a hyphenated job row like an underscored one", function()
    local argv = { "dev", "--remote", "test-macos", "--", "tests/a_test.lua" }
    local command = "dev --remote test-macos -- tests/a_test.lua"
    local plan = {
        rows = { { index = 1, job = "test-macos", run = command } },
        args = { "tests/a_test.lua" },
    }
    eq(check.row_plan({ command }, { argv }, 1), plan)
    eq(check.single_plan({ command }, { argv }), plan)
    local refused, why = check.row_plan({ "dev --remote -x" }, { { "dev", "--remote", "-x" } }, 1)
    eq(refused, nil)
    eq(why, check.Refusal.NOT_JOB)
end)

test("detachable refuses a row of a command that starts its own run", function()
    eq(check.detachable(OWN_TEXT, OWN_ARGV, own_name), false)
    eq(check.detachable(OWN_TEXT, OWN_ARGV), true)
end)

---The rows of a shared run plus one that starts its own run
local OWN_COMMANDS = { "dev --remote lint", "dev --remote test", OWN_TEXT }

---The words of each row in `OWN_COMMANDS`
local OWN_ARGVS = { { "dev", "--remote", "lint" }, { "dev", "--remote", "test" }, OWN_ARGV }

test("plan leaves a command that starts its own run out of the shared run", function()
    local plan = check.plan(OWN_COMMANDS, OWN_ARGVS, function()
        return { "lint", "test" }
    end, own_name)
    eq(#plan.rows, 2)
    eq(plan.rows[1].job, "lint")
    eq(plan.rows[2].job, "test")
end)

test("baseline keeps a command that starts its own run beside the standard rows", function()
    eq(check.baseline(OWN_COMMANDS, OWN_ARGVS, own_name).commands, { OWN_TEXT })
end)

test("fold leaves a command that starts its own run out of the test guests", function()
    local fold = check.fold({
        "dev --remote test",
        "dev --remote test -- tests/a_test.lua",
        OWN_TEXT,
    }, {
        { "dev", "--remote", "test" },
        { "dev", "--remote", "test", "--", "tests/a_test.lua" },
        OWN_ARGV,
    }, nil, own_name)
    eq(fold.host, 1)
    eq(fold.guests, { 2 })
end)

test("earlier_rows refuses a record made for other checks rows", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local made = { "dev --remote lint", "dev --remote test" }
    local body = check.record(state, {
        { run = made[1], run_id = "8cb600", result = "pass" },
        { run = made[2], run_id = "8cb600", result = "timeout" },
    }, check.Mode.RUN)
    local rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 2)
    eq(why, nil)
    eq(rows[1].result, "pass")
    eq(rows[2], nil)
    rows, why = check.earlier_rows(
        { { body = body } },
        state.commit,
        { "dev --remote lint", "true" },
        2
    )
    eq(rows, nil)
    eq(why, check.Refusal.OTHER_ROWS)
    rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 1)
    eq(rows, nil)
    eq(why, check.Refusal.NOT_TIMEOUT)
end)

test("earlier_rows reads a partial prefix and gives no rows when no record exists", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local made = { "dev --remote lint", "dev --remote test", "true" }
    local body = check.record(state, {
        { run = made[1], run_id = "8cb600", result = "pass" },
        { run = made[2], run_id = "-", result = "not-run" },
    }, check.Mode.PARTIAL)
    local rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 2)
    eq(why, nil)
    eq(rows[1].result, "pass")
    eq(rows[2], nil)
    rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 3)
    eq(why, nil)
    eq(rows[2].result, "not-run")
    rows, why = check.earlier_rows({}, state.commit, made, 2)
    eq(why, nil)
    eq(rows, {})
end)

test("check_options reads the row flag and needs a run with it", function()
    local root = support.sandbox({}, {})
    local opts = wiring.check_options(root, { run = "8cb600", row = "2" }, "abc")
    eq(opts.row, 2)
    for _, given in ipairs({
        { run = "8cb600", row = "0" },
        { run = "8cb600", row = "x" },
        { row = "2" },
        { run = "8cb600", row = "2", expect_fail = true },
    }) do
        local refused, err = wiring.check_options(root, given, "abc")
        eq(refused, nil)
        eq(err.code, 2)
    end
end)

test("check_options reads the rows flag in order and refuses what it cannot join", function()
    local root = support.sandbox({}, {})
    local opts = wiring.check_options(root, { rows = "3,1" }, "abc")
    eq(opts.rows, { 1, 3 })
    for _, given in ipairs({
        { rows = "0" },
        { rows = "x" },
        { rows = "1,,2" },
        { rows = "2,2" },
        { rows = "1", run = "8cb600" },
        { rows = "1", run = "8cb600", row = "1" },
        { rows = "1", expect_fail = true },
    }) do
        local refused, err = wiring.check_options(root, given, "abc")
        eq(refused, nil)
        eq(err.code, 2)
    end
end)

test("a land with a claim left elsewhere sends no release", function()
    backend_at(board_home())
    local stub = claim_stub()
    eq(claims.finish(stub, "dddd4444", nil), nil)
    eq(stub.released, 0)
end)

test("a land with a local claim sends the release with its fence", function()
    backend_at(board_home())
    local stub = claim_stub()
    eq(claims.finish(stub, "dddd4444", { card = "dddd4444", fence = 3 }), true)
    eq(stub.released, 1)
end)

test("a land whose release is refused with a reason prints the sentence", function()
    -- A backend that refuses the release with a reason
    local command = require("@dev/command")
    local stub = {
        release = function()
            return nil, nil, board.ReleaseReason.NOT_HELD, "dddd4444"
        end,
    }

    -- A note that records its text instead of printing
    local notes = {}
    local original = command.note
    command.note = function(text: string)
        notes[#notes + 1] = text
    end

    -- Land the card, then restore the note
    wiring.release_landed(stub, { id = "dddd4444" }, { card = "dddd4444", fence = 3 })
    command.note = original

    -- Check the note prints the sentence with the card and fence
    eq(notes, {
        "Landed, but the claim was not released. "
            .. "The claim on dddd4444 is not held with fence 3.",
    })
end)

test("a dropped first claim names the card in its own sentence", function()
    backend_at(board_home())
    for _, case in ipairs({ { "note", "Note refused." }, { "comments", "Pomb is down." } }) do
        local fails, why = case[1], case[2]
        local stub = claim_stub(fails)
        local result =
            runner.claim_card(stub, { id = "cccc3333", size = "1 Pomodoro" }, "dotfiles/a")
        eq(result.message, "The claim on cccc3333 was dropped. " .. why)
    end
end)

test("take releases a first claim when the note or the comments fail", function()
    backend_at(board_home())
    for _, fails in ipairs({ "note", "comments" }) do
        -- Claim a card through a backend whose note or comments fail
        local card = { id = "cccc3333", size = "1 Pomodoro" }
        local stub = claim_stub(fails)
        local result, fence = runner.claim_card(stub, card, "dotfiles/a")

        -- Check the claim is dropped and released
        eq(result.code, 1)
        eq(fence, nil)
        eq(stub.released, 1)
        ok(result.message:find("was dropped", 1, true), result.message)
    end
end)

test("take releases the claim when the keepalive cannot start", function()
    -- A card to claim on a local board
    backend_at(board_home())
    local card = { id = "cccc3333", size = "1 Pomodoro" }

    -- Claim it through a backend whose keepalive refuses
    local stub = claim_stub("keepalive")
    local result, fence = runner.claim_card(stub, card, "dotfiles/a")

    -- Check the claim fails with the reason and is released
    eq(result.code, 1)
    eq(result.message, "Keepalive refused.")
    eq(fence, nil)
    eq(stub.released, 1)
end)

test(
    "a land refusal for a card claimed by another name shows the lease end and last activity",
    function()
        -- A card in Verify that dotfiles/builder holds, and a stamp for it from this machine
        local backend = backend_at(board_home())
        local card = {
            id = "cccc3333",
            column = backend.stages.verify,
            claimant = "dotfiles/builder",
            lease_ends = "2026-12-29T20:28:00Z",
            outcomes = {},
            labels = {},
        }
        activity.touch("dotfiles/builder")
        local stamp = activity.read(activity.path("dotfiles/builder"))
        local ran = os.date("!%Y-%m-%d %H:%M", stamp.at)

        -- The builder's comments among the lander's
        local comments = {
            { agent = "dotfiles/builder", at = "2026-12-29T19:02:11Z", body = "" },
            { agent = "dotfiles/builder", at = "2026-12-29T20:13:09Z", body = "" },
            { agent = "dotfiles/lander", at = "2026-12-29T20:20:00Z", body = "" },
        }

        -- The refusal names the claimant and the three moments
        local problems = wiring.card_problems(backend, card, {
            name = "dotfiles/lander",
            comments = comments,
        })
        eq(#problems, 1)
        eq(
            problems[1],
            "It is claimed by dotfiles/builder, and only that claimant lands it, not "
                .. "dotfiles/lander. Its lease ends 2026-12-29 20:28 UTC. Its newest comment is "
                .. "from 2026-12-29 20:13. It last ran a dev command on this machine at "
                .. ran
                .. " UTC."
        )
    end
)

test("a land refusal for a claim with no trace names only the claimant", function()
    -- A claimed card whose holder left no trace on this machine
    local backend = backend_at(board_home())
    local card = {
        id = "cccc3333",
        column = backend.stages.verify,
        claimant = "dotfiles/builder",
        outcomes = {},
        labels = {},
    }

    -- Only the sentence that names the claimant comes back
    local problems = wiring.card_problems(backend, card, {
        name = "dotfiles/lander",
        comments = { { agent = "dotfiles/lander", at = "2026-12-29T20:20:00Z", body = "" } },
    })
    eq(problems, {
        "It is claimed by dotfiles/builder, and only that claimant lands it, "
            .. "not dotfiles/lander.",
    })
end)

test("a renewal under a name with no card id stamps the card", function()
    -- A claimed card and a backend that accepts the renewal
    backend_at(board_home())
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local stub = {
        claim = function(_: core.Backend, _: string, _: string, opts: core.ClaimOpts)
            return opts.fence
        end,
        keepalive = function()
            return 0
        end,
    }

    -- Renew as a name that holds no card id
    eq(runner.renew_claim(stub, card, "dotfiles/a"), nil)

    -- Expect the card's stamp
    ok(activity.read(activity.card_path(card.id)))
end)
