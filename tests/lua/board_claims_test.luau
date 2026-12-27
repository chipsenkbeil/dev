--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local claims = require("@dev/board/claims")
local board = require("@dev/board")
local clock = require("@dev/board/clock")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local CARD = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local POLLS = 50
local POLL_SECONDS = 0.1
local LAPSE_SECONDS = 3 * 60 * 60

local function spawn_loop()
    local out = dev_os.capture(
        { "sh", "-c", "sh -c 'sleep 30; :' __board keepalive >/dev/null 2>&1 & echo $!" },
        { stderr = "null" }
    )
    return assert(tonumber(out:match("%d+")), out)
end

local function running(pid)
    local out = dev_os.capture({ "ps", "-p", tostring(pid), "-o", "command=" }, { stderr = "null" })
    return out:find("__board keepalive", 1, true) ~= nil
end

local function ended(pid)
    for _ = 1, POLLS do
        if not running(pid) then
            return true
        end
        dev_os.nap(POLL_SECONDS)
    end
    return false
end

test("replace stops the old loop and records the new pid", function()
    -- Start two stub loops and record the old claim
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local old = spawn_loop()
    local new = spawn_loop()
    ok(running(old), "the stub loop did not start")
    assert(claims.write({ card = CARD, fence = 4, pid = old }))

    -- Replace the claim and capture what happened
    local replaced, message = claims.replace({ card = CARD, fence = 4, pid = new }, old)
    local old_ended = ended(old)
    local new_running = running(new)
    local state = claims.read(CARD)

    -- Stop the new loop and restore the environment
    dev_os.run({ "kill", tostring(new) }, { stderr = "null" })
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the old loop ended and the claim names the new one
    ok(replaced, message)
    ok(old_ended, "the old loop kept running")
    ok(new_running, "the new loop was stopped")
    eq(state.pid, new)
    eq(state.fence, 4)
end)

test("time start keeps a running clock and time stop logs it and removes it", function()
    -- Point the state at a scratch home and fake the clock and the backend
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local now = clock.now
    local logged = {}
    local backend = {}
    function backend:log_time(id, minutes, role, note)
        logged[#logged + 1] = { id, minutes, role, note }
        return true
    end
    local card = { id = CARD, labels = {} }

    -- Start at one time, stop 25 minutes later
    clock.now = function()
        return 1000
    end
    local started = clock.start(card, support.ROLE.REVIEWER)
    local ticking = clock.read(CARD)
    clock.now = function()
        return 1000 + 25 * 60
    end
    local stopped = clock.stop(backend, card, "looked")
    local left = clock.read(CARD)

    -- Restore the environment
    clock.now = now
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the clock ran, logged under its role and is gone
    eq(started.output, "started the reviewer clock on 11111111")
    eq(ticking.role, support.ROLE.REVIEWER)
    eq(ticking.start, 1000)
    eq(logged, { { CARD, 25, support.ROLE.REVIEWER, "looked" } })
    eq(stopped.output, "logged 25 minutes as reviewer on 11111111")
    eq(left, nil)
end)

local function take_stub(card)
    local stub = { logged = {} }
    function stub:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function stub:cards()
        return { card }
    end
    function stub:card(id)
        return support.listed_card(self, id)
    end
    function stub:claim(_, _, opts)
        return (opts.fence or 0) + 1
    end
    function stub:comments()
        return {}
    end
    function stub:family()
        return {}
    end
    function stub:limits()
        return { columns = {}, units = {}, groups = {} }
    end
    function stub:note()
        return true
    end
    function stub:release()
        return true
    end
    function stub:keepalive()
        return 0
    end
    function stub:log_time(id, minutes, role)
        self.logged[#self.logged + 1] = { id, minutes, role }
        return true
    end
    return stub
end

test("a state write that cannot make its pending file returns the write reason", function()
    -- Block the claim's pending file in a scratch home
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local path = claims.path(CARD)
    assert(fs.mkdir(path .. ".new", { parents = true }))

    -- Write a claim into the blocked state
    local written, message, reason, detail = claims.write({ card = CARD, fence = 1, pid = 1 })

    -- Restore the environment
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the write reason and the blocked path come back
    eq({ written, message, reason, detail }, { nil, nil, board.FileReason.WRITE, path })
end)

test("a card id that is not plain never reaches a state file", function()
    -- Point the state at a scratch home and plant a sentinel where ../x lands
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    local home = support.tempdir()
    dev_os.setenv("XDG_STATE_HOME", home)
    local sentinel = claims.dir() .. "/../x"
    assert(fs.mkdir(claims.dir(), { parents = true }))
    assert(fs.write(sentinel, "keep"))
    local hostile = { "../x", "a/b", "a\nfence=1", "", "a.b", string.rep("a", 65) }

    -- Run path, write, stop and the clock path on each id
    local failures = {}
    for _, id in ipairs(hostile) do
        failures[#failures + 1] = {
            pcall(claims.path, id),
            pcall(claims.write, { card = id, fence = 1, pid = 1 }),
            pcall(claims.stop, id),
            (pcall(clock.path, id)),
        }
    end
    local kept = fs.read(sentinel)
    local listed = dev_os.capture({ "ls", "-A", claims.dir() })

    -- Restore the environment
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check every call refused and nothing was written or removed
    for _, row in ipairs(failures) do
        eq(row, { false, false, false, false })
    end
    eq(kept, "keep")
    eq(listed, "")
end)

test("a plain card id of 64 characters makes a state path", function()
    -- Build the path for the longest id and one with underscore and hyphen
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local longest = string.rep("a", 64)
    local path = claims.path(longest)
    local other = claims.path("A_b-9")
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the file name is the id itself
    eq(path:sub(-65), "/" .. longest)
    eq(other:sub(-6), "/A_b-9")
end)

test("a take that cannot write its claim state prints the write sentence once", function()
    -- Block the claim's pending file in a scratch home
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local path = claims.path(CARD)
    assert(fs.mkdir(path .. ".new", { parents = true }))

    -- Take a card into the blocked state
    local card = {
        id = CARD,
        name = "x",
        column = support.COLUMN_NAME.PROGRESS,
        size = "1 Pomodoro",
        labels = {},
        outcomes = {},
        checks = {},
    }
    local result = cmd_board.run(
        "take",
        { "11111111", "--as", "dotfiles/implementer/11111111" },
        take_stub(card)
    )

    -- Restore the environment
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the write sentence names the blocked path
    eq(result.message, "Cannot write " .. path .. ".")
end)

test("a take starts a clock under the role of the card's column", function()
    -- Point the state at a scratch home and pick the columns to take from
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local name = "dotfiles/implementer/11111111"
    local roles = {}
    local columns = {
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.BLOCKED,
    }

    -- Take a card from each column and note the role its clock counts for
    for _, column in ipairs(columns) do
        local card = {
            id = CARD,
            name = "x",
            column = column,
            size = "1 Pomodoro",
            labels = {},
            outcomes = {},
            checks = {},
        }
        local stub = take_stub(card)
        local result = cmd_board.run("take", { "11111111", "--as", name }, stub)
        local ticking = clock.read(CARD)
        roles[#roles + 1] = result.code == nil and ticking and ticking.role or result.message
        claims.stop(CARD)
        fs.remove(clock.path(CARD))
    end

    -- Restore the environment
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check each column counted for its own role
    eq(roles, { support.ROLE.IMPLEMENTER, support.ROLE.REVIEWER, support.ROLE.LEAD })
end)

test("column_role names every column's role and takes the claimant's for Ready", function()
    local stages = board.stages({}, { support.COLUMN_NAME.DONE })
    local who = "dotfiles/verifier/11111111"
    eq(clock.column_role(stages, stages.icebox, who), support.ROLE.SCOPER)
    eq(clock.column_role(stages, stages.backlog, who), support.ROLE.PLANNER)
    eq(clock.column_role(stages, stages.progress, who), support.ROLE.IMPLEMENTER)
    eq(clock.column_role(stages, stages.review, who), support.ROLE.REVIEWER)
    eq(clock.column_role(stages, stages.blocked, who), support.ROLE.LEAD)
    eq(clock.column_role(stages, stages.ready, who), support.ROLE.VERIFIER)
    eq(clock.column_role(stages, stages.verify, who), support.ROLE.VERIFIER)
    eq(clock.column_role(stages, support.COLUMN_NAME.DONE, who), nil)
end)

test("time stop refuses a card with no running clock", function()
    -- Point the state at a scratch home
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Stop a card that has no clock
    local result = clock.stop({}, { id = CARD }, nil)

    -- Restore the environment
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the stop was refused
    eq(result.code, 1)
end)

test("a stop whose claim of the clock file fails logs nothing", function()
    -- Point the state at a scratch home and fake the backend
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local logged = {}
    local backend = {}
    function backend:log_time(id, minutes)
        logged[#logged + 1] = { id, minutes }
        return true
    end

    -- Age a clock past two hours with its stopping file already taken
    local card = { id = CARD, labels = {} }
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 120)
    assert(fs.write(clock.stopping_path(CARD), "taken\n"))

    -- Stop the card and see what is left of its clock
    local result = clock.stop(backend, card, nil)
    local kept = clock.read(CARD)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the stop failed, logged nothing and kept the clock
    eq(result.code, 1)
    eq(logged, {})
    ok(kept, "the clock was lost")
end)

test("a start clears a stop's leftover file so the next stop logs", function()
    -- Point the state at a scratch home and fake the backend
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local logged = {}
    local backend = {}
    function backend:log_time(id, minutes)
        logged[#logged + 1] = { id, minutes }
        return true
    end

    -- Leave a stop's file behind, then start an aged clock over it
    local card = { id = CARD, labels = {} }
    assert(fs.mkdir(claims.dir(), { parents = true }))
    assert(fs.write(clock.stopping_path(CARD), "left behind\n"))
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 120)

    -- Stop the card
    local result = clock.stop(backend, card, nil)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the stop went through and logged once
    eq(result.code, nil)
    eq(#logged, 1)
end)

test("a stop called from inside the first stop's log logs once", function()
    -- Point the state at a scratch home and fake a backend that stops again while logging
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local logged = {}
    local nested
    local backend = {}
    local card = { id = CARD, labels = {} }
    function backend:log_time(id, minutes)
        logged[#logged + 1] = { id, minutes }
        nested = nested or clock.stop(backend, card, nil)
        return true
    end

    -- Age a clock past two hours and stop it
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 120)
    local first = clock.stop(backend, card, nil)
    local left = clock.read(CARD)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check only the outer stop logged and the clock is gone
    eq(#logged, 1)
    eq(nested.code, 1)
    eq(first.code, nil)
    eq(left, nil)
end)

test("a failed log puts the clock back so it keeps running", function()
    -- Point the state at a scratch home and fake a backend that fails to log
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local backend = {}
    function backend:log_time()
        return nil, "pomb is away"
    end

    -- Age a clock past two hours and stop it
    local card = { id = CARD, labels = {} }
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 120)
    local result = clock.stop(backend, card, nil)
    local kept = clock.read(CARD)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the stop failed and the clock is still there
    eq(result.code, 1)
    ok(kept, "the clock was lost")
end)

test("a failed log says another clock took the place when the put back finds one", function()
    -- Point the state at a scratch home and fake a backend that starts another clock while failing
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local backend = {}
    function backend:log_time()
        assert(fs.write(clock.path(CARD), "another\n"))
        return nil, "pomb is away."
    end

    -- Age a clock past two hours and stop it
    local card = { id = CARD, labels = {} }
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 120)
    local result = clock.stop(backend, card, nil)
    local kept = fs.read(clock.path(CARD))

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the stop named the other clock and left it alone
    eq(result.code, 1)
    eq(
        result.message,
        "Pomb is away. The clock could not be put back: "
            .. "Another clock was started for the card meanwhile."
    )
    eq(kept, "another\n")
end)

test("a stretch under a minute logs nothing and still clears the clock", function()
    -- Point the state at a scratch home and fake the backend
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local logged = {}
    local backend = {}
    function backend:log_time(id, minutes)
        logged[#logged + 1] = { id, minutes }
        return true
    end

    -- Age a clock to 59 seconds and stop it twice
    local card = { id = CARD, labels = {} }
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 59)
    local result = clock.stop(backend, card, nil)
    local left = clock.read(CARD)
    local again = clock.stop(backend, card, nil)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check nothing was logged and the clock is cleared
    eq(result.output, "logged nothing as reviewer on 11111111, under a minute")
    eq(logged, {})
    eq(left, nil)
    eq(again.code, 1)
end)

test("a stretch of exactly a minute still logs one minute", function()
    -- Point the state at a scratch home and fake the backend
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local logged = {}
    local backend = {}
    function backend:log_time(id, minutes)
        logged[#logged + 1] = { id, minutes }
        return true
    end

    -- Age a clock to exactly a minute and stop it
    local card = { id = CARD, labels = {} }
    local restore = support.start_aged(card, support.ROLE.REVIEWER, 60)
    local result = clock.stop(backend, card, nil)

    -- Restore the environment
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check one minute was logged
    eq(result.output, "logged 1 minute as reviewer on 11111111")
    eq(logged, { { CARD, 1 } })
end)

local function logging_backend()
    local backend = { logged = {}, stages = board.stages({}, { support.COLUMN_NAME.DONE }) }
    function backend:log_time(id, minutes, role)
        self.logged[#self.logged + 1] = { id, minutes, role }
        return true
    end
    return backend
end

test("a lapsed claim logs time only up to its last heartbeat", function()
    -- Point the state at a scratch home and freeze the clock
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local started = os.time()
    local original = clock.now
    clock.now = function()
        return started
    end

    -- Start a clock with a claim whose last heartbeat came ten minutes in
    local began = clock.start({ id = CARD, labels = {} }, support.ROLE.IMPLEMENTER)
    local saved = claims.write({ card = CARD, fence = 1, pid = 0 })
    local beat = fs.write(clock.beat_path(CARD), string.format("%d\n", started + 10 * 60))

    -- Sweep an hour later
    local backend = logging_backend()
    local card = { id = CARD, name = "x", size = "3 Pomodori", labels = {} }
    local ticking = clock.sweep(backend, { card }, started + 60 * 60)
    local left = clock.read(CARD)

    -- Restore the environment
    clock.now = original
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check only the minutes up to the heartbeat were logged
    eq(began.code, nil, began.message)
    eq(saved, true)
    eq(beat, true)
    eq(backend.logged, { { CARD, 10, support.ROLE.IMPLEMENTER } })
    eq(ticking, {})
    eq(left, nil)
end)

test("a clock with no claim stops at twice the card's size", function()
    -- Point the state at a scratch home and freeze the clock
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local started = os.time()
    local original = clock.now
    clock.now = function()
        return started
    end

    -- Start a clock on a one-Pomodoro card with no claim
    local began = clock.start({ id = CARD, labels = {} }, support.ROLE.REVIEWER)
    local backend = logging_backend()
    local card = { id = CARD, name = "x", size = "1 Pomodoro", labels = {} }

    -- Sweep before and after the clock reaches twice the card's size
    local early = clock.sweep(backend, { card }, started + 30 * 60)
    local late = clock.sweep(backend, { card }, started + LAPSE_SECONDS)

    -- Restore the environment
    clock.now = original
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the clock ran until the later sweep stopped it
    eq(began.code, nil, began.message)
    eq(#early, 1)
    eq(late, {})
    eq(backend.logged, { { CARD, 50, support.ROLE.REVIEWER } })
end)

test("a sweep that stops a clock within a minute logs nothing and clears it", function()
    -- Point the state at a scratch home and freeze the clock
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local original = clock.now
    clock.now = function()
        return support.CLOCK_START
    end

    -- Start a clock whose last heartbeat came thirty seconds in
    local began = clock.start({ id = CARD, labels = {} }, support.ROLE.REVIEWER)
    local beat = fs.write(clock.beat_path(CARD), string.format("%d\n", support.CLOCK_START + 30))

    -- Sweep once the lapse has passed
    local backend = logging_backend()
    local card = { id = CARD, name = "x", size = "1 Pomodoro", labels = {} }
    local ticking, warnings = clock.sweep(backend, { card }, support.CLOCK_START + LAPSE_SECONDS)
    local left = clock.read(CARD)

    -- Restore the environment
    clock.now = original
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the clock was cleared without logging
    eq(began.code, nil, began.message)
    eq(beat, true)
    eq(ticking, {})
    eq(warnings, {})
    eq(backend.logged, {})
    eq(left, nil)
end)

test("a clock on a card of another board stays and logs nothing", function()
    -- Point the state at a scratch home and freeze the clock
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local started = os.time()
    local original = clock.now
    clock.now = function()
        return started
    end

    -- Start a clock and sweep a board that lists no card for it
    local began = clock.start({ id = CARD, labels = {} }, support.ROLE.REVIEWER)
    local backend = logging_backend()
    local ticking, warnings = clock.sweep(backend, {}, started + LAPSE_SECONDS)
    local kept = clock.read(CARD)

    -- Restore the environment
    clock.now = original
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Check the clock stays and nothing was logged
    eq(began.code, nil, began.message)
    eq(ticking, {})
    eq(warnings, {})
    eq(backend.logged, {})
    eq(kept ~= nil, true)
end)

test("finish passes on the reason and the detail of a refused release", function()
    local backend = {
        release = function()
            return nil, nil, board.ReleaseReason.NOT_HELD, CARD
        end,
    }
    eq(
        { claims.finish(backend, CARD, { fence = 3 }) },
        { false, nil, board.ReleaseReason.NOT_HELD, CARD }
    )
end)
