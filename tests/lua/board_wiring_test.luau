--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local localboard = require("@dev/board/localboard")
local runner = require("@dev/board/runner")
local store = require("@dev/board/store")
local support = require("./support")
local turn = require("@dev/board/turn")
local wiring = require("@dev/board/wiring")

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
    dev_os.nap = function(seconds)
        naps[#naps + 1] = seconds
        clock = clock + seconds
    end

    -- The run, with both patches undone before a failure surfaces
    local ok, err = pcall(run)
    dev_os.nap = nap
    turn.LEASE_SECONDS = lease
    assert(ok, err)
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

testing.test("await_turn sleeps no longer than its wait and looks once at the deadline", function()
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
    testing.eq(hold, nil)
    testing.ok(message:find("held by alpha", 1, true), message)
    testing.ok(math.abs(total(naps) - WAIT_SECONDS) < TOLERANCE_SECONDS, total(naps))
    testing.eq(looks, #naps + 1)
end)

testing.test("await_turn leaves the queue when its wait ends", function()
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
    testing.ok(third, "the waiter that gave up kept its place in the line")
end)

testing.test("await_turn with a wait of 0 asks once and never sleeps", function()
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
    testing.eq(hold, nil)
    testing.ok(message:find("held by alpha", 1, true), message)
    testing.eq(naps, {})

    -- It joined no line, so the next asker takes the freed turn
    turn.release(backend, first)
    testing.ok(turn.take(backend, "gamma", "cccc3333"), "a wait of 0 joined the line")
end)

testing.test("a renewal keeps the loop for the longer of the cap and the row's seconds", function()
    -- A card claimed by the caller on a local board
    local home = board_home()
    backend_at(home)
    local card = { id = "cccc3333", size = "2 Pomodori", claimant = "dotfiles/a" }

    -- A backend that records the tick count each keepalive starts with
    local ticks
    local stub = {
        claim = function(_, _, _, opts)
            return opts.fence
        end,
        keepalive = function(_, _, _, count)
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
        testing.eq(runner.renew_claim(stub, card, "dotfiles/a", case.seconds), nil)
        testing.eq(ticks, case.ticks, tostring(case.seconds))
    end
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

testing.test("take keeps a renewed claim when the comments cannot be read", function()
    -- A card whose claim is already held with a fence
    backend_at(board_home())
    local card = { id = "cccc3333", size = "1 Pomodoro", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))

    -- Claim it again through a backend whose comments cannot be read
    local stub = claim_stub("comments")
    local result, fence = runner.claim_card(stub, card, "dotfiles/a")

    -- Check the claim is kept, not released, and the output says why
    testing.eq(result.code, nil)
    testing.eq(fence, 3)
    testing.eq(stub.released, 0)
    testing.ok(
        result.output:find(
            "The claim is kept. Its comments could not be read. Pomb is down.",
            1,
            true
        ),
        result.output
    )
end)

testing.test("single_plan.records the one row of a one-row card", function()
    local plan = check.single_plan(
        { "dev --remote test -- tests/a_test.lua" },
        { { "dev", "--remote", "test", "--", "tests/a_test.lua" } }
    )
    testing.eq(plan, {
        rows = { { index = 1, job = "test", run = "dev --remote test -- tests/a_test.lua" } },
        args = { "tests/a_test.lua" },
    })
end)

testing.test("single_plan.refuses several rows and a row that is no ci job", function()
    local lint = { "dev", "--remote", "lint" }
    local test = { "dev", "--remote", "test" }
    testing.eq(check.single_plan({ "dev --remote lint", "dev --remote test" }, { lint, test }), nil)
    testing.eq(check.single_plan({ "true" }, { { "true" } }), nil)
    testing.eq(check.single_plan({ "! dev --remote lint" }, { lint }), nil)
end)

testing.test("row_plan.picks one row of a card of several rows", function()
    local lint = { "dev", "--remote", "lint" }
    local test = { "dev", "--remote", "test", "--", "tests/a_test.lua" }
    local commands = { "dev --remote lint", "dev --remote test -- tests/a_test.lua", "true" }
    local argvs = { lint, test, { "true" } }
    testing.eq(check.row_plan(commands, argvs, 2), {
        rows = { { index = 2, job = "test", run = commands[2] } },
        args = { "tests/a_test.lua" },
    })
    local plan, why = check.row_plan(commands, argvs, 3)
    testing.eq(plan, nil)
    testing.eq(why, check.Refusal.NOT_JOB)
    plan, why = check.row_plan(commands, argvs, 4)
    testing.eq(plan, nil)
    testing.eq(why, check.Refusal.NO_ROW)
    plan, why = check.row_plan({ "! dev --remote lint" }, { lint }, 1)
    testing.eq(plan, nil)
    testing.eq(why, check.Refusal.NEGATED)
end)

testing.test("earlier_rows refuses a record made for other checks rows", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local made = { "dev --remote lint", "dev --remote test" }
    local body = check.record(state, {
        { run = made[1], run_id = "8cb600", result = "pass" },
        { run = made[2], run_id = "8cb600", result = "timeout" },
    }, check.Mode.RUN)
    local rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 2)
    testing.eq(why, nil)
    testing.eq(rows[1].result, "pass")
    testing.eq(rows[2], nil)
    rows, why = check.earlier_rows(
        { { body = body } },
        state.commit,
        { "dev --remote lint", "true" },
        2
    )
    testing.eq(rows, nil)
    testing.eq(why, check.Refusal.OTHER_ROWS)
    rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 1)
    testing.eq(rows, nil)
    testing.eq(why, check.Refusal.NOT_TIMEOUT)
end)

testing.test(
    "earlier_rows reads a partial prefix and gives no rows when no record exists",
    function()
        local state = { commit = string.rep("a", 40), change = "-" }
        local made = { "dev --remote lint", "dev --remote test", "true" }
        local body = check.record(state, {
            { run = made[1], run_id = "8cb600", result = "pass" },
            { run = made[2], run_id = "-", result = "not-run" },
        }, check.Mode.PARTIAL)
        local rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 2)
        testing.eq(why, nil)
        testing.eq(rows[1].result, "pass")
        testing.eq(rows[2], nil)
        rows, why = check.earlier_rows({ { body = body } }, state.commit, made, 3)
        testing.eq(why, nil)
        testing.eq(rows[2].result, "not-run")
        rows, why = check.earlier_rows({}, state.commit, made, 2)
        testing.eq(why, nil)
        testing.eq(rows, {})
    end
)

testing.test("check_options reads the row flag and needs a run with it", function()
    local root = support.sandbox({}, {})
    local opts = wiring.check_options(root, { run = "8cb600", row = "2" }, "abc")
    testing.eq(opts.row, 2)
    for _, given in ipairs({
        { run = "8cb600", row = "0" },
        { run = "8cb600", row = "x" },
        { row = "2" },
        { run = "8cb600", row = "2", expect_fail = true },
    }) do
        local refused, err = wiring.check_options(root, given, "abc")
        testing.eq(refused, nil)
        testing.eq(err.code, 2)
    end
end)

testing.test("a land with a claim left elsewhere sends no release", function()
    backend_at(board_home())
    local stub = claim_stub()
    testing.eq(claims.finish(stub, "dddd4444", nil), nil)
    testing.eq(stub.released, 0)
end)

testing.test("a land with a local claim sends the release with its fence", function()
    backend_at(board_home())
    local stub = claim_stub()
    testing.eq(claims.finish(stub, "dddd4444", { card = "dddd4444", fence = 3 }), true)
    testing.eq(stub.released, 1)
end)

testing.test("a land whose release is refused with a reason prints the sentence", function()
    -- A backend that refuses the release with a reason
    local dev_command = require("@dev/command")
    local stub = {
        release = function()
            return nil, nil, board.ReleaseReason.NOT_HELD, "dddd4444"
        end,
    }

    -- A note that records its text instead of printing
    local notes = {}
    local original = dev_command.note
    dev_command.note = function(text)
        notes[#notes + 1] = text
    end

    -- Land the card, then restore the note
    wiring.release_landed(stub, { id = "dddd4444" }, { card = "dddd4444", fence = 3 })
    dev_command.note = original

    -- Check the note prints the sentence with the card and fence
    testing.eq(notes, {
        "Landed, but the claim was not released. "
            .. "The claim on dddd4444 is not held with fence 3.",
    })
end)

testing.test("a dropped first claim names the card in its own sentence", function()
    backend_at(board_home())
    for _, case in ipairs({ { "note", "Note refused." }, { "comments", "Pomb is down." } }) do
        local fails, why = case[1], case[2]
        local stub = claim_stub(fails)
        local result =
            runner.claim_card(stub, { id = "cccc3333", size = "1 Pomodoro" }, "dotfiles/a")
        testing.eq(result.message, "The claim on cccc3333 was dropped. " .. why)
    end
end)

testing.test("take releases a first claim when the note or the comments fail", function()
    backend_at(board_home())
    for _, fails in ipairs({ "note", "comments" }) do
        -- Claim a card through a backend whose note or comments fail
        local card = { id = "cccc3333", size = "1 Pomodoro" }
        local stub = claim_stub(fails)
        local result, fence = runner.claim_card(stub, card, "dotfiles/a")

        -- Check the claim is dropped and released
        testing.eq(result.code, 1)
        testing.eq(fence, nil)
        testing.eq(stub.released, 1)
        testing.ok(result.message:find("was dropped", 1, true), result.message)
    end
end)

testing.test("take releases the claim when the keepalive cannot start", function()
    -- A card to claim on a local board
    backend_at(board_home())
    local card = { id = "cccc3333", size = "1 Pomodoro" }

    -- Claim it through a backend whose keepalive refuses
    local stub = claim_stub("keepalive")
    local result, fence = runner.claim_card(stub, card, "dotfiles/a")

    -- Check the claim fails with the reason and is released
    testing.eq(result.code, 1)
    testing.eq(result.message, "Keepalive refused.")
    testing.eq(fence, nil)
    testing.eq(stub.released, 1)
end)
