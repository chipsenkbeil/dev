--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local localboard = require("@dev/board/localboard")
local pomb = require("@dev/board/pomb")
local store = require("@dev/board/store")
local support = require("./support")
local turn = require("@dev/board/turn")

local LEASE_SECONDS = 3
local PAST_LEASE_SECONDS = 4
local PAST_HOLD_SECONDS = 2
local TURN_HOLD_SECONDS = 600
local OVER_CAP_TTL_SECONDS = turn.MAX_HOLD_SECONDS * 2
local ID_A = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local ICEBOX_ID = "col-icebox"
local BOARD_SEATS = "/api/boards/board-1/seats"
local WANTED_SEATS = { "code", "style", "recheck" }

local clock

local function advance(seconds)
    clock = clock + seconds
end

local function board_home()
    -- Make a repo that names a local board
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    }, {})

    -- Give it a home with an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")

    -- Create the board and drop the turn card it starts with
    local out, code = support.dev(root, { "board", "init" }, {
        env = { HOME = home, XDG_STATE_HOME = home .. "/state" },
    })
    assert(code == 0, out)
    support.drop_turn_card(support.board_file(home, "mine"))
    return home
end

local function backend_at(home)
    dev_os.setenv("XDG_STATE_HOME", home .. "/state")
    clock = os.time()
    store.now = function()
        return clock
    end
    local backend = localboard.new({
        name = "mine",
        path = support.board_file(home, "mine"),
        private = true,
    })
    backend.stages = board.stages(nil, {})
    return backend
end

local function lease(seconds)
    local previous = turn.LEASE_SECONDS
    turn.LEASE_SECONDS = seconds
    return function()
        turn.LEASE_SECONDS = previous
    end
end

test("the turn goes to one asker and names its holder and the time to the next", function()
    -- Let the first asker take the turn
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(first.holder, "alpha")

    -- Refuse a second asker with the holder and the time it took over
    local second, message = turn.take(backend, "beta", "bbbb2222")
    eq(second, nil)
    ok(message:find("held by alpha since 20", 1, true), message)

    -- Name the holder to anyone who looks
    local holder = assert(turn.holder(backend))
    eq(holder.name, "alpha")
    ok(holder.since:find("^20%d%d%-"), holder.since)
end)

test("a released turn goes to the next asker", function()
    -- Take the turn and give it back
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    turn.release(backend, first)
    eq(turn.holder(backend), nil)

    -- Hand the turn to the next asker
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    eq(second.holder, "beta")
end)

test("a holder that stops renewing loses the turn to the next asker", function()
    -- Take the turn under a short lease
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Keep a second asker out while the lease holds
    local early = turn.take(backend, "beta", "bbbb2222")
    eq(early, nil)

    -- Let the lease lapse and give the turn to the second asker
    advance(PAST_LEASE_SECONDS)
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    restore()
    eq(second.holder, "beta")
    eq(assert(turn.holder(backend)).name, "beta")
end)

test("a holder that returns after another took the turn is refused", function()
    -- Let another asker take the turn after the first lease lapses
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    advance(PAST_LEASE_SECONDS)
    assert(turn.take(backend, "beta", "bbbb2222"))

    -- Refuse the first holder's renewal with a message that ends cleanly
    local renewed, message, details = turn.renew(backend, first)
    restore()
    eq(renewed, nil)
    eq(details, { code = turn.RenewReason.LOST })
    ok(message:find("The landing turn was lost. ", 1, true), message)
    ok(message:find("[.!?]$") and not message:find("%.%.$"), message)

    -- Keep the turn with the new holder
    eq(assert(turn.holder(backend)).name, "beta")
end)

test("a holder that returns after its lease ran out must ask again", function()
    -- Take the turn and let its lease run out
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    advance(PAST_LEASE_SECONDS)

    -- Refuse the late renewal and say the lease ran out
    local renewed, message, details = turn.renew(backend, first)
    restore()
    eq(renewed, nil)
    eq(details, { code = turn.RenewReason.LOST })
    ok(message:find("ran out", 1, true), message)

    -- Leave the turn free for the next asker
    eq(turn.holder(backend), nil)
end)

test("a stretched turn outlasts its first lease", function()
    -- Take the turn under a short lease
    local backend = backend_at(board_home())
    local STRETCH_SECONDS = 10
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Stretch the turn and run past the first lease
    advance(PAST_HOLD_SECONDS)
    eq(turn.stretch(backend, first, STRETCH_SECONDS), true)
    advance(PAST_LEASE_SECONDS)
    restore()

    -- Keep every other asker out
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("a stretch restores the holder's own lease", function()
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(turn.stretch(backend, first, TURN_HOLD_SECONDS), true)
    restore()
    eq(first.lease, LEASE_SECONDS)
end)

test("a stretch keeps a hold's longer lease", function()
    -- Make a board and size the lease and the stretch
    local backend = backend_at(board_home())
    local LONG_HOLD_SECONDS = 6
    local SHORT_STRETCH_SECONDS = 3
    local PAST_SHORT_SECONDS = 5

    -- Take a hold with a long lease
    local held = assert(turn.take(backend, "alpha", "aaaa1111", {
        hold = true,
        seconds = LONG_HOLD_SECONDS,
    }))

    -- Stretch it by less than the lease it already has
    advance(PAST_HOLD_SECONDS)
    eq(turn.stretch(backend, held, SHORT_STRETCH_SECONDS), true)
    advance(PAST_SHORT_SECONDS)
    eq(held.lease, LONG_HOLD_SECONDS)

    -- Keep every other asker out
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("a holder that renews in time keeps the turn past its first lease", function()
    -- Make a board and size the lease
    local backend = backend_at(board_home())
    local LONG_LEASE_SECONDS = 4
    local HALF_LEASE_SECONDS = 2

    -- Take the turn under a lease and renew it halfway
    local restore = lease(LONG_LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    advance(HALF_LEASE_SECONDS)
    eq(turn.renew(backend, first), true)

    -- Run past the first lease and keep every other asker out
    advance(HALF_LEASE_SECONDS)
    restore()
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("a turn on an old board without the card creates it once", function()
    -- Start from a board with no turn card
    local backend = backend_at(board_home())
    eq(#assert(backend:cards()), 0)

    -- Let two askers come, one takes the turn
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(turn.take(backend, "beta", "bbbb2222"), nil)

    -- Count the open turn cards and name the holder
    local open = 0
    for _, card in ipairs(assert(backend:cards())) do
        open = open + (card.name == turn.NAME and not card.done and 1 or 0)
    end
    eq(open, 1)
    eq(assert(turn.holder(backend)).name, "alpha")
    eq(first.holder, "alpha")
end)

test("two turn cards made by a race leave one turn on the lowest id", function()
    local backend = backend_at(board_home())
    local first = assert(backend:add(turn.NAME, backend.stages.icebox, {}))
    local second = assert(backend:add(turn.NAME, backend.stages.icebox, {}))
    local lowest = first.id < second.id and first.id or second.id
    local held = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(held.card, lowest)
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
end)

test("holder and claimed read the lowest turn card, not the cached one", function()
    -- Take a hold on the card the board knows
    local backend = backend_at(board_home())
    local taken = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))

    -- Add turn cards until one sorts below the held card
    local lower
    repeat
        lower = assert(backend:add(turn.NAME, backend.stages.icebox, {}))
    until lower.id < taken.card

    -- Read the turn from the lowest card so the hold is gone
    eq(turn.holder(backend), nil)
    eq(turn.claimed(backend, "alpha", "aaaa1111"), nil)
end)

test("waiting cards get the turn in the order they asked", function()
    -- Queue two askers behind the holder and release the turn
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = 60 }))
    assert(turn.ask(backend, { name = "gamma", card = "cccc3333", seconds = 60 }))
    turn.release(backend, first)

    -- Refuse the later asker and a newcomer while the first in line waits
    local late, message = turn.take(backend, "gamma", "cccc3333")
    eq(late, nil)
    ok(message:find("next for beta", 1, true), message)
    local fresh = turn.take(backend, "delta", "dddd4444")
    eq(fresh, nil)

    -- Pass the turn down the line in the order they asked
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    turn.release(backend, second)
    eq(assert(turn.take(backend, "gamma", "cccc3333")).holder, "gamma")
end)

test("a card that leaves the line passes the turn to the next one", function()
    -- Queue two askers and keep the second one waiting
    local backend = backend_at(board_home())
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = 60 }))
    assert(turn.ask(backend, { name = "gamma", card = "cccc3333", seconds = 60 }))
    eq(turn.take(backend, "gamma", "cccc3333"), nil)

    -- Let the first asker leave and pass the turn to the second
    turn.leave(backend, "beta", "bbbb2222")
    eq(assert(turn.take(backend, "gamma", "cccc3333")).holder, "gamma")
end)

test("a waiter that died stops holding the line after its wait", function()
    -- Queue an asker that will never come back
    local backend = backend_at(board_home())
    local WAIT_SECONDS = 3
    local grace = turn.ASK_GRACE_SECONDS
    turn.ASK_GRACE_SECONDS = 0
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = WAIT_SECONDS }))

    -- Keep another asker out while the wait lasts and then let it run out
    local early = turn.take(backend, "gamma", "cccc3333")
    advance(PAST_LEASE_SECONDS)
    turn.ASK_GRACE_SECONDS = grace
    eq(early, nil)

    -- Give the turn to the asker behind the dead one
    eq(assert(turn.take(backend, "gamma", "cccc3333")).holder, "gamma")
end)

test("only the holder's fence releases the turn", function()
    -- Let a second asker take the turn after the first lease lapses
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    advance(PAST_LEASE_SECONDS)
    assert(turn.take(backend, "beta", "bbbb2222"))
    restore()

    -- Ignore a release from the holder that lost the turn
    turn.release(backend, first)
    eq(assert(turn.holder(backend)).name, "beta")

    -- Refuse a release that carries the wrong fence and say which fence it lacked
    local stale = first.fence + 100
    local released, message =
        turn.release(backend, { card = first.card, fence = stale, holder = "gamma" })
    eq(released, nil)
    eq(
        message,
        string.format(
            "The landing turn could not be released. The claim on %s is not held with fence %d.",
            first.card,
            stale
        )
    )
    eq(assert(turn.holder(backend)).name, "beta")
end)

test("a note cannot forge a turn record", function()
    ok(require("@dev/board").reserved("dev-turn: ask holder=x card=y until=2099-01-01T00:00:00Z"))
end)

test(
    "a hold is found from the board, renews with its lease and ends when it is given back",
    function()
        -- Find no hold before one is taken
        local backend = backend_at(board_home())
        eq(turn.held(backend, "alpha", "aaaa1111"), nil)

        -- Take a hold and find it again from the board
        local first =
            assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))
        eq(first.lease, 600)
        local found = assert(turn.held(backend, "alpha", "aaaa1111"))
        eq(found.fence, first.fence)
        eq(found.lease, 600)

        -- Renew it, and see no hold for another card
        eq(turn.renew(backend, found), true)
        eq(turn.held(backend, "alpha", "bbbb2222"), nil)

        -- Give it back and leave the turn free
        turn.release(backend, found)
        eq(turn.held(backend, "alpha", "aaaa1111"), nil)
        eq(turn.holder(backend), nil)
    end
)

test("a hold that ran out is reported as lost, and a landing's own turn is no hold", function()
    -- Take a hold and let its lease run out
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = LEASE_SECONDS }))
    advance(PAST_LEASE_SECONDS)

    -- Report the hold as lost
    local found, message = turn.held(backend, "alpha", "aaaa1111")
    restore()
    eq(found, nil)
    ok(message:find("ran out or was taken", 1, true), message)

    -- See no hold in a plain landing turn
    local plain = assert(turn.take(backend, "beta", "bbbb2222"))
    eq(plain.hold, false)
    eq(turn.held(backend, "beta", "bbbb2222"), nil)
end)

test("a stale hold record for another claim is treated as lost", function()
    -- Take a hold, let it lapse, then take the turn again under the same name for another card
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = LEASE_SECONDS }))
    advance(PAST_LEASE_SECONDS)
    local second = assert(turn.take(backend, "alpha", "bbbb2222"))
    restore()
    eq(second.holder, "alpha")

    -- Check that the old record names an older fence than the live claim
    local found, message, lost = turn.held(backend, "alpha", "aaaa1111")
    eq(found, nil)
    ok(message:find("ran out or was taken", 1, true), message)
    ok(message:find("the claim fence is", 1, true), message)
    eq(lost, true)
end)

test("a hold survives the command that took it and a later process finds it", function()
    -- Take a hold, then drop the backend and open the same board again
    local home = board_home()
    local first = assert(turn.take(backend_at(home), "alpha", "aaaa1111", { hold = true }))
    local later = backend_at(home)

    -- Find the hold from the new backend and land under it
    local found = assert(turn.held(later, "alpha", "aaaa1111"))
    eq(found.fence, first.fence)
    eq(found.hold, true)
    eq(turn.renew(later, found), true)
    eq(turn.release(later, found), true)
    eq(turn.held(backend_at(home), "alpha", "aaaa1111"), nil)
end)

test("a lost hold names a missing claim and a claim of another name", function()
    -- Let the claim of a hold lapse and expect the missing claim named
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = LEASE_SECONDS }))
    advance(PAST_LEASE_SECONDS)
    local _, message, lost = turn.held(backend, "alpha", "aaaa1111")
    ok(message:find("The landing turn card has no live claim.", 1, true), message)
    eq(lost, true)

    -- Let another name take the turn and expect that name in the refusal
    assert(turn.take(backend, "beta", "bbbb2222"))
    restore()
    _, message, lost = turn.held(backend, "alpha", "aaaa1111")
    ok(message:find("The landing turn card is claimed by beta.", 1, true), message)
    eq(lost, true)
end)

test("a failed lease note after a renewal says so and does not fall through to a take", function()
    -- Take a hold
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))

    -- Fail every note from now on
    backend.note = function()
        return nil, "the board is down"
    end

    -- Renew the claim, fail the note and expect a stop
    local extended, message, details = turn.extend(backend, first, 1200)
    eq(extended, nil)
    eq(details, { code = turn.RenewReason.NOT_NOTED })
    ok(message:find("renewed but its lease could not be noted", 1, true), message)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("renewing a hold keeps the lease it was taken with", function()
    -- Take a hold whose lease outlasts the turn's default
    local backend = backend_at(board_home())
    local restore = lease(1)
    local HOLD_LEASE_SECONDS = 6
    local first = assert(
        turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = HOLD_LEASE_SECONDS })
    )

    -- Renew it partway through and run on to just before the renewed lease ends
    advance(HOLD_LEASE_SECONDS - 2)
    eq(turn.renew(backend, first), true)
    advance(HOLD_LEASE_SECONDS - 2)

    -- Keep another asker out
    local second = turn.take(backend, "beta", "bbbb2222")
    restore()
    eq(second, nil)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("a hold cannot be extended past the most it may be kept", function()
    -- Take a hold and run past a tiny cap on how long a hold may be kept
    local backend = backend_at(board_home())
    local previous = turn.MAX_HOLD_SECONDS
    turn.MAX_HOLD_SECONDS = 1
    local first = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))
    advance(PAST_HOLD_SECONDS)

    -- Try to extend and to renew the capped hold
    local extended, extend_message, extend_details = turn.extend(backend, first, 600)
    local renewed, renew_message, renew_details = turn.renew(backend, first)
    local stretched, stretch_message, stretch_details = turn.stretch(backend, first, 600)
    turn.MAX_HOLD_SECONDS = previous

    -- Refuse all three and say the cap is the reason
    eq(extended, nil)
    eq(extend_details, { code = turn.RenewReason.CAPPED })
    ok(extend_message:find("the most it may be kept", 1, true), extend_message)
    eq(renewed, nil)
    eq(renew_details, { code = turn.RenewReason.CAPPED })
    ok(renew_message:find("the most it may be kept", 1, true), renew_message)
    eq(stretched, nil)
    eq(stretch_details, { code = turn.RenewReason.CAPPED })
    ok(stretch_message:find("the most it may be kept", 1, true), stretch_message)
end)

test("extending a hold records the new lease for the next command", function()
    -- Take a hold and extend it later
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))
    advance(PAST_LEASE_SECONDS)
    eq(turn.extend(backend, first, 1800), true)

    -- Find the new lease from the board and keep the time the hold began
    local found = assert(turn.held(backend, "alpha", "aaaa1111"))
    eq(found.lease, 1800)
    eq(found.taken, first.taken)
    eq(assert(turn.holder(backend)).since, first.taken)
end)

test("a waiting poll reads the remembered card twice per call and never lists the cards", function()
    -- Queue a waiter behind a holder and remember its place
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))
    local _, _, first = turn.take(backend, "beta", "bbbb2222")

    -- Count every list and single read the board sees
    local listed, single = 0, 0
    local cards, card = backend.cards, backend.card
    function backend:cards()
        listed = listed + 1
        return cards(self)
    end
    function backend:card(id)
        single = single + 1
        return card(self, id)
    end

    -- Poll three times and see the same place each time
    for _ = 1, 3 do
        local taken, message, place = turn.take(backend, "beta", "bbbb2222")
        eq(taken, nil)
        ok(message:find("held by alpha", 1, true), message)
        eq(place, first)
    end

    -- Read the card twice per poll and never list the cards
    eq(listed, 0)
    eq(single, 6)
end)

test(
    "the poll backs off while the place in line is unchanged and starts over when it moves",
    function()
        -- Make a poller with no jitter
        local poll = turn.poller({
            random = function()
                return 0
            end,
        })

        -- Wait eight times in the same place in line
        local slept = {}
        for _ = 1, 8 do
            slept[#slept + 1] = poll:pace("2:alpha")
        end

        -- Grow each sleep up to the cap
        eq(slept[1], turn.POLL_SECONDS)
        eq(slept[2], turn.POLL_SECONDS * turn.POLL_BACKOFF)
        ok(slept[3] > slept[2], "the third sleep did not grow")
        eq(slept[8], turn.POLL_MAX_SECONDS)

        -- Start over when the place moves
        eq(poll:pace("1:alpha"), turn.POLL_SECONDS)
        eq(poll:pace("1:alpha"), turn.POLL_SECONDS * turn.POLL_BACKOFF)
    end
)

test("jitter only shortens a sleep and never below its share", function()
    local MIN_JITTERED_SECONDS = 4
    local poll = turn.poller({
        random = function()
            return 0.999
        end,
    })
    local seconds = poll:pace("1:alpha")
    ok(seconds < turn.POLL_SECONDS, seconds)
    ok(seconds >= MIN_JITTERED_SECONDS, seconds)
end)

test("a lookup resolves a lower-id duplicate turn card created after the first read", function()
    -- Hold the turn on the first turn card
    local LOWER_ID = "00000000-0000-4000-8000-000000000000"
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Show a second turn card with a lower id on every listing
    local cards, comments = backend.cards, backend.comments
    function backend:cards()
        local listed, message = cards(self)
        if not listed then
            return nil, message
        end
        listed[#listed + 1] = { id = LOWER_ID, name = turn.NAME, claimant = "zed" }
        return listed
    end
    function backend:comments(id)
        if id == LOWER_ID then
            return {}
        end
        return comments(self, id)
    end

    -- Read the holder from the lower card
    local holder = turn.holder(backend)
    backend.cards, backend.comments = cards, comments
    eq(holder.name, "zed")
end)

test("a poll finds a new turn card once the cached one is done", function()
    -- Take the turn and give it back
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    turn.release(backend, first)

    -- Finish the turn card
    assert(backend:move(first.card, board.DEFAULT_NAMES.done))

    -- Take the turn again on a fresh card
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    ok(second.card ~= first.card, "the done turn card was reused")
end)

test("a claim lost after the turn card was read still names the holder", function()
    -- Hold the turn
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Drop the claim from the first read of the turn card
    local card = backend.card
    local reads = 0
    function backend:card(id)
        reads = reads + 1
        local read, message = card(self, id)
        if read and reads == 1 then
            read.claimant = nil
        end
        return read, message
    end

    -- Refuse a second asker and still name the holder
    local taken, message = turn.take(backend, "beta", "bbbb2222")
    backend.card = card
    eq(taken, nil)
    ok(message:find("held by alpha", 1, true), message)
end)

test("a failed holder note with no reason ends its sentence and adds nothing", function()
    -- Fail every note without giving a reason
    local backend = backend_at(board_home())
    backend.note = function()
        return nil, nil
    end

    -- Take the turn and expect the bare sentence
    local taken, message = turn.take(backend, "alpha", "aaaa1111")
    eq(taken, nil)
    eq(message, "The landing turn was taken but could not be noted.")
end)

test("a backend reason keeps a leading card id as written and capitalizes any other", function()
    -- Fail every note with a reason that starts with a card id
    local backend = backend_at(board_home())
    backend.note = function()
        return nil, "6df0e018 is not writable"
    end

    -- Take the turn and expect the id untouched
    local _, message = turn.take(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn was taken but could not be noted. 6df0e018 is not writable.")

    -- Fail with a plain lowercase reason and expect a capital
    backend.note = function()
        return nil, "the board is down"
    end
    _, message = turn.take(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn was taken but could not be noted. The board is down.")
end)

test("the turn card lookup failures and a take with no holder are full sentences", function()
    -- Fail the card listing and expect the read sentence
    local backend = backend_at(board_home())
    local cards = backend.cards
    backend.cards = function()
        return nil, "the board is down"
    end
    local _, message = turn.take(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn card could not be read. The board is down.")

    -- Fail adding the turn card and expect the add sentence
    backend.cards = cards
    backend.add = function()
        return nil, "the board is full"
    end
    _, message = turn.take(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn card could not be added. The board is full.")

    -- Fail the claim with no holder to name and expect the take sentence
    backend = backend_at(board_home())
    backend.claim = function()
        return nil, "the claim failed"
    end
    _, message = turn.take(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn could not be taken. The claim failed.")
end)

test("held, claimed and release failures are full sentences", function()
    -- Hold the turn so the card and its notes exist
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    local cards, card = backend.cards, backend.card
    local comments = backend.comments

    -- Fail the card reads and expect the read sentence from both
    backend.cards = function()
        return nil, "the board is down"
    end
    backend.card = backend.cards
    local _, message = turn.held(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn card could not be read. The board is down.")
    _, message = turn.claimed(backend, "alpha", "aaaa1111")
    eq(message, "The landing turn card could not be read. The board is down.")

    -- Fail the notes listing and expect the notes sentence from both
    backend.cards, backend.card = cards, card
    backend.comments = function()
        return nil, "the notes are gone"
    end
    _, message = turn.held(backend, "alpha", "aaaa1111")
    eq(message, "The notes of the landing turn card could not be read. The notes are gone.")
    _, message = turn.claimed(backend, "alpha", "aaaa1111")
    eq(message, "The notes of the landing turn card could not be read. The notes are gone.")

    -- Fail the release and expect the release sentence
    backend.comments = comments
    backend.release = function()
        return nil, "the claim is stuck"
    end
    _, message = turn.release(backend, first)
    eq(message, "The landing turn could not be released. The claim is stuck.")
end)

local function fill(backend, id)
    local notes = assert(backend:comments(id))
    for _ = #notes + 1, turn.MAX_NOTES do
        assert(backend:note(id, "filler"))
    end
end

local function open_turn_card(backend)
    local cards = assert(backend:cards())
    for _, card in ipairs(cards) do
        if card.name == turn.NAME and not card.done then
            return card
        end
    end
end

local function count_lists(backend)
    local lists = { n = 0 }
    local listed = backend.cards
    backend.cards = function(self: unknown, ...: board.CardsOpts?)
        lists.n = lists.n + 1
        return listed(self, ...)
    end
    return lists
end

test("turnpoll: a second take on one backend reads no board list", function()
    -- Hold the turn and start counting board lists
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))
    local lists = count_lists(backend)

    -- Poll twice as a waiter
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
    eq(turn.take(backend, "beta", "bbbb2222"), nil)

    -- Read no list
    eq(lists.n, 0)
end)

test("turnpoll: held right after a take reads no board list", function()
    -- Hold the turn and queue a waiter
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(turn.take(backend, "beta", "bbbb2222"), nil)

    -- Ask the waiter for its hold while counting board lists
    local lists = count_lists(backend)
    eq(turn.held(backend, "beta", "bbbb2222"), nil)

    -- Read no list
    eq(lists.n, 0)
end)

test("turnpoll: a rotated turn card is found again by the next take", function()
    -- Fill the released turn card so the next take rotates to a fresh one
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    turn.release(backend, first)
    fill(backend, first.card)
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    ok(second.card ~= first.card, "the full card was reused")

    -- Poll as another waiter and read no list
    local lists = count_lists(backend)
    eq(turn.take(backend, "gamma", "cccc3333"), nil)
    eq(lists.n, 0)
    eq(turn.holder(backend).name, "beta")

    -- Release and find the fresh card again
    turn.release(backend, second)
    eq(assert(turn.take(backend, "gamma", "cccc3333")).card, second.card)
end)

test("a full landing turn card rotates to a fresh one", function()
    -- Release the turn and fill its card
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    turn.release(backend, first)
    fill(backend, first.card)

    -- Take the turn again on a fresh card
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    ok(second.card ~= first.card, "the full card was reused")

    -- Leave the fresh card open and the full one done
    eq(open_turn_card(backend).id, second.card)
    eq(assert(backend:card(first.card)).done, true)

    -- Give the fresh card the turn description
    eq(assert(backend:card(second.card)).description, board.TURN_DESCRIPTION)
end)

test("a held landing turn card is not rotated", function()
    -- Fill the card of a held turn
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    fill(backend, first.card)

    -- Queue a waiter and keep the full card in place
    eq(turn.take(backend, "beta", "bbbb2222"), nil)
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = 60 }))
    eq(open_turn_card(backend).id, first.card)
    eq(turn.holder(backend).name, "alpha")

    -- Release the turn and rotate to a fresh card
    turn.release(backend, first)
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    ok(second.card ~= first.card, "the freed full card was reused")
end)

test("rotation keeps the line of askers", function()
    -- Queue three askers, one of which lets its wait lapse, and fill the old card
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = 60 }))
    assert(turn.ask(backend, { name = "gamma", card = "cccc3333", seconds = 60 }))
    assert(turn.ask(backend, { name = "late", card = "dddd4444", seconds = 1 }))
    turn.release(backend, first)
    fill(backend, first.card)
    advance(turn.ASK_GRACE_SECONDS + 2)

    -- Rotate to a fresh card that carries only the askers still waiting
    eq(turn.take(backend, "gamma", "cccc3333"), nil)
    local fresh = open_turn_card(backend)
    ok(fresh.id ~= first.card, "the full card was kept")
    local bodies = {}
    for _, comment in ipairs(assert(backend:comments(fresh.id))) do
        bodies[#bodies + 1] = comment.body
    end
    eq(#bodies, 2)
    ok(bodies[1]:find("holder=beta card=bbbb2222", 1, true), bodies[1])
    ok(bodies[2]:find("holder=gamma card=cccc3333", 1, true), bodies[2])

    -- Pass the turn down the kept line
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    eq(second.card, fresh.id)
    turn.release(backend, second)
    eq(assert(turn.take(backend, "gamma", "cccc3333")).holder, "gamma")
end)

test("a full card whose move is refused with limit reached stays", function()
    -- Release the turn and fill its card
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    turn.release(backend, first)
    fill(backend, first.card)

    -- Make the board refuse to move the card for being too big, and watch for a bin
    backend.move = function()
        return nil, "limit reached: at most 1048576 bytes in one task", true
    end
    local binned = false
    backend.bin = function()
        binned = true
        return true
    end

    -- Answer with the general sentence, no advice to rename, and leave the card as it was
    local refused, message = turn.take(backend, "beta", "bbbb2222")
    eq(refused, nil)
    ok(message:find("The full landing turn card could not be retired.", 1, true), message)
    ok(not message:lower():find("renam", 1, true), message)
    eq(binned, false)
    eq(open_turn_card(backend).id, first.card)
end)

local function as_agent(name, run)
    local previous = dev_os.getenv("DEV_AGENT") or ""
    dev_os.setenv("DEV_AGENT", name)
    local passed, err = pcall(run)
    dev_os.setenv("DEV_AGENT", previous)
    assert(passed, err)
end

local function landing_card(backend)
    local id = assert(backend:add("work", board.DEFAULT_NAMES.review, {})).id
    return id, id:sub(1, board.MIN_PREFIX)
end

test("a waiter whose card moves to Done leaves the queue within one retry", function()
    -- Hold the turn so a waiter has to nap
    local backend = backend_at(board_home())
    local id, short = landing_card(backend)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Finish the waiter's card during its first nap and refuse a second
    local naps = 0
    local result
    local nap = dev_os.nap
    dev_os.nap = function(seconds: number)
        naps = naps + 1
        assert(naps == 1, "the waiter kept polling after its card was done")
        advance(seconds)
        assert(backend:move(id, board.DEFAULT_NAMES.done))
    end

    -- Wait for the turn as the waiter and see it leave with the card named done
    local passed, err = pcall(as_agent, "beta", function()
        result = cmd_board.run("turn", { short, "--wait", "600" }, backend)
    end)
    dev_os.nap = nap
    assert(passed, err)
    eq(naps, 1)
    eq(result.code, 1)
    ok(result.message:find(short .. " is done", 1, true), result.message)

    -- Free the turn and see the ask leave the line
    turn.release(backend, first)
    ok(turn.take(backend, "gamma", "cccc3333"), "the done card's ask kept the line")
end)

test("a waiter whose card is done is not handed a turn that frees meanwhile", function()
    -- Hold the turn so a waiter has to nap
    local backend = backend_at(board_home())
    local id, short = landing_card(backend)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Free the turn and finish the waiter's card during its nap
    local nap = dev_os.nap
    dev_os.nap = function(seconds: number)
        advance(seconds)
        turn.release(backend, first)
        assert(backend:move(id, board.DEFAULT_NAMES.done))
    end

    -- Wait for the turn as the waiter and see it leave without the turn
    local result
    local passed, err = pcall(as_agent, "beta", function()
        result = cmd_board.run("turn", { short, "--wait", "600" }, backend)
    end)
    dev_os.nap = nap
    assert(passed, err)
    eq(result.code, 1)
    ok(result.message:find(short .. " is done", 1, true), result.message)
    eq(turn.holder(backend), nil)
end)

test("turn stops on a failed renewal that leaves the hold in place", function()
    -- Hold the turn, then fail the next claim once
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    assert(turn.take(backend, "alpha", short, { hold = true, seconds = 600 }))
    local claim = backend.claim
    local claims = 0
    backend.claim = function(self: unknown, ...: string | board.ClaimOpts)
        claims = claims + 1
        if claims == 1 then
            return nil, "the board is down"
        end
        return claim(self, ...)
    end

    -- Run the turn command and expect the renewal's message with no second take
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--wait", "600" }, backend)
    end)
    eq(result.code, 1)
    ok(result.message:find("The board is down.", 1, true), result.message)
    eq(claims, 1)
    eq(assert(turn.holder(backend)).name, "alpha")
    ok(turn.held(backend, "alpha", short), "the hold stayed the caller's")
end)

test("a failed renewal of a hold that is gone takes the turn again", function()
    -- Hold the turn, then let the next claim free it and fail
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    local first = assert(turn.take(backend, "alpha", short, { hold = true, seconds = 600 }))
    local claim = backend.claim
    local claims = 0
    backend.claim = function(self: unknown, ...: string | board.ClaimOpts)
        claims = claims + 1
        if claims == 1 then
            assert(backend:release(first.card, first.fence))
            return nil, "the claim is gone"
        end
        return claim(self, ...)
    end

    -- Run the turn command and expect a fresh hold with a new fence
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--wait", "60" }, backend)
    end)
    eq(result.code, nil)
    ok(result.output:find("Holding the landing turn for", 1, true) == 1, result.output)
    eq(assert(turn.holder(backend)).name, "alpha")
    local second = assert(turn.held(backend, "alpha", short))
    ok(second.fence ~= first.fence, "the new hold kept the first fence")
end)

test("move and turn refuse a bad wait with the same message", function()
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    local expected = "The --wait flag needs a whole number of seconds"
    for _, bad in ipairs({ "abc", "86401" }) do
        local moved =
            cmd_board.run("move", { short, board.DEFAULT_NAMES.done, "--wait", bad }, backend)
        eq(moved.code, 2)
        ok(moved.message:find(expected, 1, true), moved.message)
        local turned
        as_agent("beta", function()
            turned = cmd_board.run("turn", { short, "--wait", bad }, backend)
        end)
        eq(turned.code, 2)
        eq(turned.message, moved.message)
    end
end)

test("release drops the queued ask of a caller that holds no turn", function()
    -- Hold the turn and queue an ask for a landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    assert(turn.ask(backend, { name = "beta", card = short, seconds = 600 }))

    -- Release as the waiter, which holds no turn
    local result
    as_agent("beta", function()
        result = cmd_board.run("turn", { short, "--release" }, backend)
    end)
    eq(result.code, 1)

    -- Free the turn and see the dropped ask leave the line
    turn.release(backend, first)
    ok(turn.take(backend, "gamma", "cccc3333"), "the released ask kept the line")
end)

test("a failed claim release keeps the hold found until a retry gives it back", function()
    -- Hold the turn and find its card
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))
    local found = assert(turn.held(backend, "alpha", "aaaa1111"))

    -- Count the left notes the holder wrote
    local function lefts()
        local count = 0
        for _, comment in ipairs(assert(backend:comments(found.card))) do
            if comment.body:find("left holder=alpha", 1, true) then
                count = count + 1
            end
        end
        return count
    end

    -- Fail the claim release and expect the hold still found with no left note
    local release = backend.release
    backend.release = function()
        return nil, "the claim is stuck"
    end
    local released, message = turn.release(backend, found)
    eq(released, nil)
    eq(message, "The landing turn could not be released. The claim is stuck.")
    eq(lefts(), 0)
    local again = assert(turn.held(backend, "alpha", "aaaa1111"))
    eq(again.fence, found.fence)

    -- Let the release pass and expect the retry to give the hold back
    backend.release = release
    eq(turn.release(backend, again), true)
    eq(turn.held(backend, "alpha", "aaaa1111"), nil)
    eq(lefts(), 1)
end)

test("a leave keeps a live hold", function()
    -- Take a hold and leave the line
    local backend = backend_at(board_home())
    local first = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = 600 }))
    turn.leave(backend, "alpha", "aaaa1111")

    -- Find the hold still live under the same fence
    local found = assert(turn.held(backend, "alpha", "aaaa1111"))
    eq(found.fence, first.fence)

    -- Give it back and find none
    turn.release(backend, found)
    eq(turn.held(backend, "alpha", "aaaa1111"), nil)
end)

local function reclaimed(backend, name, short)
    -- Take a hold on a short lease and let the lease lapse
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, name, short, { hold = true, seconds = LEASE_SECONDS }))
    advance(PAST_LEASE_SECONDS)
    restore()

    -- Claim the card again under the same name and drop the hold note
    local card = assert(open_turn_card(backend))
    local fence = assert(backend:claim(card.id, name, { ttl = TURN_HOLD_SECONDS, lease = true }))
    turn.leave(backend, name, short)
    return card, fence, first
end

local function over_cap_claim(backend, short)
    -- Reclaim the card and keep its claim alive past the hold cap
    local card, fence = reclaimed(backend, "alpha", short)
    local opts = { ttl = OVER_CAP_TTL_SECONDS, fence = fence, lease = true }
    assert(backend:claim(card.id, "alpha", opts))
    return card
end

test("a holder whose live claim outran its hold note takes the turn again", function()
    -- Open a board and find its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)

    -- Reclaim the card and queue another asker
    local card, fence, first = reclaimed(backend, "alpha", short)
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = TURN_HOLD_SECONDS }))

    -- Find the live claim for its own card only, with no hold note
    eq(turn.held(backend, "alpha", short), nil)
    eq(assert(turn.claimed(backend, "alpha", short)).fence, fence)
    eq(turn.claimed(backend, "beta", "bbbb2222"), nil)
    eq(turn.claimed(backend, "alpha", "bbbb2222"), nil)

    -- Take the turn again under the live fence ahead of the queue
    local again = assert(turn.take(backend, "alpha", short))
    eq(again.card, card.id)
    eq(again.fence, fence)
    eq(again.hold, true)
    eq(again.lease, first.lease)
    eq(again.taken, first.taken)
end)

test("a holder whose live claim outran its hold note keeps the lease it asks for", function()
    -- Open a board and reclaim its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    reclaimed(backend, "alpha", short)

    -- Take it again with a hold and expect the lease it asked for
    local opts = { hold = true, seconds = TURN_HOLD_SECONDS }
    local again = assert(turn.take(backend, "alpha", short, opts))
    eq(again.lease, TURN_HOLD_SECONDS)
end)

test("a holder whose live claim outran its hold note is refused past the hold cap", function()
    -- Open a board and find its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)

    -- Reclaim the card and keep its claim alive past the hold cap
    over_cap_claim(backend, short)
    advance(turn.MAX_HOLD_SECONDS + 1)

    -- Take it again and expect a refusal that says it was given back
    local take_opts = { hold = true, seconds = TURN_HOLD_SECONDS }
    local again, message = turn.take(backend, "alpha", short, take_opts)
    eq(again, nil)
    ok(message:find("the most it may be kept", 1, true), message)
    ok(message:find("given back", 1, true), message)
end)

test("a refusal past the hold cap ends with the release sentence when giving back fails", function()
    -- Open a board and find its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)

    -- Reclaim the card past the hold cap and fail the release
    over_cap_claim(backend, short)
    advance(turn.MAX_HOLD_SECONDS + 1)
    backend.release = function()
        return nil, "the claim is stuck"
    end

    -- Take it again and expect the release sentence as the ending
    local take_opts = { hold = true, seconds = TURN_HOLD_SECONDS }
    local _, message = turn.take(backend, "alpha", short, take_opts)
    local taken = message:match("held since (%S+),")
    eq(
        message,
        string.format(
            "The landing turn has been held since %s, the most it may be kept "
                .. "(%d seconds). The landing turn could not be released. The claim is stuck.",
            taken,
            turn.MAX_HOLD_SECONDS
        )
    )
end)

test("a capped own-claim take frees the turn and notes it left", function()
    -- Open a board and find its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)

    -- Reclaim the card and keep its claim alive past the hold cap
    local card = over_cap_claim(backend, short)

    -- Count the left notes the holder wrote
    local function lefts()
        local count = 0
        for _, comment in ipairs(assert(backend:comments(card.id))) do
            if comment.body == "dev-turn: left holder=alpha card=" .. short then
                count = count + 1
            end
        end
        return count
    end
    local before = lefts()

    -- Take it again past the cap and expect the turn freed with one more left note
    advance(turn.MAX_HOLD_SECONDS + 1)
    eq(turn.take(backend, "alpha", short, { hold = true, seconds = TURN_HOLD_SECONDS }), nil)
    eq(turn.holder(backend), nil)
    eq(lefts(), before + 1)
    eq(assert(turn.take(backend, "beta", "bbbb2222")).holder, "beta")
end)

test("a release leaves the plain claim of a landing alone", function()
    -- Open a board and take the plain claim of its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    assert(turn.take(backend, "alpha", short))

    -- Release as the holder and expect the claim to stay
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--release" }, backend)
    end)
    eq(result.code, 1)
    eq(assert(turn.holder(backend)).name, "alpha")
end)

test("a holder whose live claim outran its hold note releases the claim", function()
    -- Open a board and reclaim its landing card
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    reclaimed(backend, "alpha", short)

    -- Release it as its holder and expect the claim freed
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--release" }, backend)
    end)
    eq(result.code, nil)
    ok(result.output:find("Gave back the landing turn", 1, true), result.output)
    eq(turn.holder(backend), nil)
    eq(turn.claimed(backend, "alpha", short), nil)
end)

test("a failed release through the turn command prints one sentence", function()
    -- Open a board, reclaim its landing card and fail the release
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    reclaimed(backend, "alpha", short)
    backend.release = function()
        return nil, "the claim is stuck"
    end

    -- Release as the holder and expect the release sentence alone
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--release" }, backend)
    end)
    eq(result.code, 1)
    eq(result.message, "The landing turn could not be released. The claim is stuck.")
end)

test("a turn hold over 3600 is refused", function()
    -- Check the default and the most a hold may last
    local backend = backend_at(board_home())
    local _, short = landing_card(backend)
    eq(turn.HOLD_SECONDS, 1800)
    eq(turn.MAX_HOLD_SECONDS, 3600)

    -- Ask for a hold one second over the most
    local result
    as_agent("alpha", function()
        result = cmd_board.run("turn", { short, "--hold", "3601" }, backend)
    end)

    -- Refuse it and name the limit
    eq(result.code, 2)
    ok(result.message:find("up to 3600", 1, true), result.message)
    eq(turn.holder(backend), nil)
end)

test("turn covers rebase and land only", function()
    -- Start with a free turn
    local backend = backend_at(board_home())
    eq(turn.holder(backend), nil)

    -- Take and release a landing's turn, which is no hold
    local landing = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(landing.hold, false)
    assert(turn.release(backend, landing))

    -- Do the same for the next landing and leave the turn free
    local next_landing = assert(turn.take(backend, "beta", "bbbb2222"))
    eq(next_landing.hold, false)
    assert(turn.release(backend, next_landing))
    eq(turn.holder(backend), nil)
end)

test("turn take grabs the owner with the turn lease", function()
    -- Take the turn under the turn lease and let it lapse
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    local first = assert(turn.take(backend, "alpha", "aaaa1111"))
    eq(first.lease, LEASE_SECONDS)
    advance(PAST_LEASE_SECONDS)
    restore()
    eq(turn.holder(backend), nil)

    -- Take a hold and renew it partway through its lease
    local RENEWED_AT_SECONDS = 500
    local held =
        assert(turn.take(backend, "beta", "bbbb2222", { hold = true, seconds = TURN_HOLD_SECONDS }))
    eq(held.lease, TURN_HOLD_SECONDS)
    advance(RENEWED_AT_SECONDS)
    eq(turn.renew(backend, held), true)

    -- Keep every other asker out until the renewed lease ends
    advance(TURN_HOLD_SECONDS - RENEWED_AT_SECONDS)
    eq(turn.take(backend, "gamma", "cccc3333"), nil)
    eq(assert(turn.holder(backend)).name, "beta")
end)

test("turn release ends the owner lease", function()
    -- Take a hold and renew it
    local backend = backend_at(board_home())
    local first = assert(
        turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = TURN_HOLD_SECONDS })
    )
    eq(first.lease, TURN_HOLD_SECONDS)
    eq(turn.renew(backend, first), true)

    -- Release it and free the turn
    eq(turn.release(backend, first), true)
    eq(turn.holder(backend), nil)

    -- Hand the turn on and refuse a second release of the old hold
    local second = assert(turn.take(backend, "beta", "bbbb2222"))
    eq(second.holder, "beta")
    eq(turn.release(backend, first), nil)
    eq(assert(turn.holder(backend)).name, "beta")
end)

test("turn names the live owner as its holder", function()
    -- Take the turn under a short lease
    local backend = backend_at(board_home())
    local restore = lease(LEASE_SECONDS)
    assert(turn.take(backend, "alpha", "aaaa1111"))

    -- Refuse a second asker and name the live owner
    local refused, message = turn.take(backend, "beta", "bbbb2222")
    eq(refused, nil)
    ok(message:find("The landing turn is held by alpha since 20", 1, true), message)
    eq(assert(turn.holder(backend)).name, "alpha")

    -- Let the lease lapse and see the turn free
    advance(PAST_LEASE_SECONDS)
    restore()
    eq(turn.holder(backend), nil)
    eq(assert(turn.take(backend, "beta", "bbbb2222")).holder, "beta")
end)

test("a turn held for a recheck names its holder, its card and the recheck", function()
    -- Take a hold for a recheck
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = TURN_HOLD_SECONDS }))

    -- Refuse a second asker with the holder, the card and the recheck
    local refused, message = turn.take(backend, "beta", "bbbb2222")
    eq(refused, nil)
    ok(message:find("held by alpha for card aaaa1111 since 20", 1, true), message)
    ok(message:find(", which is rechecking.", 1, true), message)

    -- Name the card and the hold to anyone who looks
    local holder = assert(turn.holder(backend))
    eq(holder.card, "aaaa1111")
    eq(holder.hold, true)
end)

test("a turn held for a recheck says so in the queue message too", function()
    -- Hold the turn and line a second card up behind it
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111", { hold = true, seconds = TURN_HOLD_SECONDS }))
    assert(turn.ask(backend, { name = "beta", card = "bbbb2222", seconds = TURN_HOLD_SECONDS }))

    -- Turn a third asker away with the holder, the recheck and who is next
    local refused, message = turn.take(backend, "gamma", "cccc3333")
    eq(refused, nil)
    ok(message:find("held by alpha for card aaaa1111 since 20", 1, true), message)
    ok(message:find(", which is rechecking. It is next for beta.", 1, true), message)
end)

test("a turn without a hold names no card and no recheck", function()
    -- Take the turn plainly and read the refusal
    local backend = backend_at(board_home())
    assert(turn.take(backend, "alpha", "aaaa1111"))
    local refused, message = turn.take(backend, "beta", "bbbb2222")
    eq(refused, nil)

    -- Expect the old sentence, with no recheck in it
    ok(message:find("The landing turn is held by alpha since 20", 1, true), message)
    eq(message:find("rechecking", 1, true), nil, message)
    eq(assert(turn.holder(backend)).hold, false)
end)

test("describe leaves a holder with no note as the plain sentence", function()
    eq(turn.describe({ name = "alpha", hold = false }), "The landing turn is held by alpha.")
end)

local function turn_card(fence)
    return support.pomb_export_task({
        id = ID_A,
        name = "landing turn",
        column_id = ICEBOX_ID,
        holder = fence and "alpha" or nil,
        claim_fence = fence,
    })
end

local function hold_record(fence)
    return '[{"id":"c1","body":"dev-turn: holder=alpha card=aaaa1111 '
        .. "taken=2099-01-01T00:00:00Z fence="
        .. fence
        .. ' lease=600 hold=1","kind":"status"}]'
end

local SERVERS = {}

local function pomb_root()
    -- Describe a board with an icebox and a done column
    local ID_B = "11111111-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    local ID_C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    local boards = '[{"id":"board-1","name":"dotfiles","archived":false}]'
    local detail = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
        .. '{"id":"'
        .. ICEBOX_ID
        .. '","name":"'
        .. support.COLUMN_NAME.ICEBOX
        .. '"},'
        .. '{"id":"col-done","name":"'
        .. support.COLUMN_NAME.DONE
        .. '","is_done":true}]}'

    -- Put the turn card in the sandbox files
    local card = turn_card()
    local root = support.sandbox({
        ["boards.json"] = boards,
        ["detail.json"] = detail,
        ["colors.json"] = "[]",
        ["export.json"] = '{"tasks":[' .. card .. "]}",
        ["task.json"] = '{"id":"'
            .. ID_A
            .. '","name":"landing turn","column_id":"'
            .. ICEBOX_ID
            .. '","position":1,"labels":[]}',
        ["comments.json"] = "[]",
    }, {})

    -- Serve the files over a fake Pomb
    SERVERS[root] = support.pomb_server(root, ID_A, ID_B, ID_C)
    return root
end

local function on_pomb(root, run)
    -- Remember the token variables to restore
    local names = { "DEV_BOARD_TOKEN" }
    local previous = {}
    for _, name in ipairs(names) do
        previous[name] = dev_os.getenv(name) or ""
    end

    -- Sync the server and run against a backend that holds a token
    support.pomb_sync(root)
    dev_os.setenv("DEV_BOARD_TOKEN", "pomb_SECRETtoken0123456789")
    local passed, err = pcall(function()
        run(assert(pomb.new({
            url = SERVERS[root].url,
            token = "pass:secrets/worker/token/pomb",
            name = "dotfiles",
        })))
    end)

    -- Put the token variables back and surface any failure
    for _, name in ipairs(names) do
        dev_os.setenv(name, previous[name])
    end
    assert(passed, err)
end

local function call_to(root, route)
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.target:sub(-#route) == route then
            return entry.text:lower()
        end
    end
    return ""
end

test("a Pomb hold is found by the claim fence and lost when the fence differs", function()
    -- Give the turn card a live owner with fence 7 and a hold record of fence 7
    local root = pomb_root()
    assert(fs.write(root .. "/export.json", '{"tasks":[' .. turn_card(7) .. "]}"))

    -- Accept a record of the same fence as the live hold
    assert(fs.write(root .. "/comments.json", hold_record(7)))
    on_pomb(root, function(backend: pomb.Backend)
        eq(assert(turn.held(backend, "alpha", "aaaa1111")).fence, 7)
    end)

    -- Treat a record of an older fence as lost
    assert(fs.write(root .. "/comments.json", hold_record(6)))
    on_pomb(root, function(backend: pomb.Backend)
        local found, _, lost = turn.held(backend, "alpha", "aaaa1111")
        eq(found, nil)
        eq(lost, true)
    end)
end)

test("a Pomb turn taken with a hold is found as held from the remembered card", function()
    local root = pomb_root()
    on_pomb(root, function(backend: pomb.Backend)
        -- Take a hold
        local taken = assert(turn.take(backend, "alpha", "aaaa1111", { hold = true }))

        -- Show the server a live owner and a hold record for the new fence
        assert(
            fs.write(
                root .. "/task.json",
                '{"id":"'
                    .. ID_A
                    .. '","name":"landing turn","column_id":"'
                    .. ICEBOX_ID
                    .. '","position":1,"labels":[],"owner":{"holder":{"kind":"agent",'
                    .. '"name":"alpha"},"lease_expires_at":null,"live":true,"fence":'
                    .. taken.fence
                    .. "}}"
            )
        )
        assert(fs.write(root .. "/comments.json", hold_record(taken.fence)))

        -- Find the hold from the remembered card
        support.pomb_sync(root)
        local found, message = turn.held(backend, "alpha", "aaaa1111")
        eq(message, nil)
        eq(assert(found).fence, taken.fence)
    end)
end)

test("taking the turn on Pomb grabs the owner with the turn lease", function()
    local root = pomb_root()
    on_pomb(root, function(backend: pomb.Backend)
        assert(turn.take(backend, "alpha", "aaaa1111"))
    end)
    local owner = call_to(root, "/api/tasks/" .. ID_A .. "/owner")
    ok(owner:find('"ttl_seconds":900', 1, true), owner)
    ok(owner:find('"name":"alpha"', 1, true), owner)
end)

local function seat_calls(root)
    local seats = {}
    local route = "/api/tasks/" .. ID_A .. "/seats"
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.target:sub(-#route) == route then
            seats[#seats + 1] = entry.text
        end
    end
    return seats
end

test(
    "a fresh claim on a Pomb card adds its code, style, test and per-kind recheck seats",
    function()
        local root = pomb_root()
        on_pomb(root, function(backend: pomb.Backend)
            eq(backend:claim(ID_A, "alpha", { ttl = 900 }), 7)
        end)
        local seats = seat_calls(root)
        eq(#seats, 6)
        for index, name in ipairs({
            "code",
            "style",
            "test",
            "recheck-code",
            "recheck-style",
            "recheck-test",
        }) do
            ok(seats[index]:find('"name":"' .. name .. '"', 1, true), seats[index])
            ok(seats[index]:find('"role":"reviewer"', 1, true), seats[index])
        end
    end
)

test("a renewed claim and a turn lease add no seat", function()
    local root = pomb_root()
    on_pomb(root, function(backend: pomb.Backend)
        eq(backend:claim(ID_A, "alpha", { ttl = 900, fence = 7 }), 7)
        eq(backend:claim(ID_A, "alpha", { ttl = 900, lease = true }), 7)
    end)
    eq(#seat_calls(root), 0)
end)

test("a claim still succeeds when Pomb refuses a seat", function()
    local root = pomb_root()
    assert(fs.write(root .. "/seat_refused", "1"))
    on_pomb(root, function(backend: pomb.Backend)
        eq(backend:claim(ID_A, "alpha", { ttl = 900 }), 7)
    end)
end)

test("a review names the seat the card lacks when Pomb refuses to add it", function()
    local root = pomb_root()
    assert(fs.write(root .. "/no_seat", "1"))
    assert(fs.write(root .. "/seat_refused", "1"))
    on_pomb(root, function(backend: pomb.Backend)
        local seated, _, reason = backend:seat_verdict(ID_A, "style", "r", "approved", "abc")
        eq(seated, nil)
        eq(reason, board.SeatReason.NO_SEAT)
    end)
end)

local function seat_writes(root)
    local writes = {}
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.method == "PUT" and entry.target:sub(-#BOARD_SEATS) == BOARD_SEATS then
            writes[#writes + 1] = entry.text
        end
    end
    return writes
end

test("the default seats are PUT as the union of the stored seats and the wanted ones", function()
    -- Store two seats, one of which differs from a wanted seat only in case
    local root = pomb_root()
    assert(
        fs.write(
            root .. "/board_seats.json",
            '{"seats":[{"name":"Code","role":"reviewer"},' .. '{"name":"qa","role":"verifier"}]}'
        )
    )

    -- Add the wanted seats and see only the missing ones added
    on_pomb(root, function(backend: pomb.Backend)
        eq(backend:add_seats(WANTED_SEATS), { "style", "recheck" })
    end)

    -- Send one PUT that holds the stored seats and the new ones
    local writes = seat_writes(root)
    eq(#writes, 1)
    ok(writes[1]:find('{"name":"Code","role":"reviewer"}', 1, true), writes[1])
    ok(writes[1]:find('{"name":"qa","role":"verifier"}', 1, true), writes[1])
    ok(writes[1]:find('{"name":"style","role":"reviewer"}', 1, true), writes[1])
    ok(writes[1]:find('{"name":"recheck","role":"reviewer"}', 1, true), writes[1])
    eq(writes[1]:find('"name":"code"', 1, true), nil)
end)

test("no seats PUT goes out when every wanted seat is held", function()
    local root = pomb_root()
    assert(
        fs.write(
            root .. "/board_seats.json",
            '{"seats":[{"name":"code","role":"reviewer"},'
                .. '{"name":"style","role":"reviewer"},{"name":"recheck","role":"reviewer"}]}'
        )
    )
    on_pomb(root, function(backend: pomb.Backend)
        eq(backend:add_seats(WANTED_SEATS), {})
    end)
    eq(#seat_writes(root), 0)
end)

test("a 403 on the seats PUT names seats.manage", function()
    local root = pomb_root()
    assert(fs.write(root .. "/board_seats_status", "403"))
    on_pomb(root, function(backend: pomb.Backend)
        local added, message, missing = backend:add_seats(WANTED_SEATS)
        eq(added, nil)
        ok(message ~= nil)
        eq(missing, "seats.manage")
    end)
end)

test("any other refusal of the seats PUT names no permission", function()
    local root = pomb_root()
    assert(fs.write(root .. "/board_seats_status", "500"))
    on_pomb(root, function(backend: pomb.Backend)
        local added, message, missing = backend:add_seats(WANTED_SEATS)
        eq(added, nil)
        ok(message ~= nil)
        eq(missing, nil)
    end)
end)

test("the local board has no default seats to add", function()
    eq(backend_at(board_home()):add_seats(WANTED_SEATS), {})
end)

test("renewing the Pomb turn sends its fence as If-Owner-Fence", function()
    -- Make a Pomb board
    local root = pomb_root()

    -- Take the turn and renew it
    on_pomb(root, function(backend: pomb.Backend)
        local held = assert(turn.take(backend, "alpha", "aaaa1111"))
        eq(turn.renew(backend, held), true)
    end)

    -- Find the fence in the renew call
    local renewed = call_to(root, "/api/tasks/" .. ID_A .. "/owner/renew")
    ok(renewed:find("if-owner-fence: 7", 1, true), renewed)
end)

test("ending the Pomb turn releases its owner with the fence", function()
    -- Make a Pomb board
    local root = pomb_root()

    -- Take the turn, show the server its owner and release it
    on_pomb(root, function(backend: pomb.Backend)
        local held = assert(turn.take(backend, "alpha", "aaaa1111"))
        assert(fs.write(root .. "/owner_name", "alpha"))
        support.pomb_sync(root)
        eq(turn.release(backend, held), true)
    end)

    -- Find the fence and the owner in the release call
    local released = call_to(root, "/api/tasks/" .. ID_A .. "/owner/release")
    ok(released:find("if-owner-fence: 7", 1, true), released)
    ok(released:find('"name":"alpha"', 1, true), released)
end)

test("a Pomb turn card is listed from the task list, never the export", function()
    local root = pomb_root()
    on_pomb(root, function(backend: pomb.Backend)
        eq(turn.holder(backend), nil)
    end)
    local calls = SERVERS[root]:requests()
    ok(calls:find("/tasks?limit=1000", 1, true), calls)
    eq(calls:find("export-data", 1, true), nil)
end)

test("a summary row with an owner fence gives the turn card's claim fence", function()
    -- Give the exported turn card a live owner at fence 7 and a hold record for it
    local root = pomb_root()
    assert(
        fs.write(
            root .. "/export.json",
            '{"tasks":[{"id":"'
                .. ID_A
                .. '","name":"landing turn","column_id":"'
                .. ICEBOX_ID
                .. '","position":1,"labels":[],"owner":{"holder":{"kind":"agent","name":"alpha"},'
                .. '"lease_expires_at":null,"live":true,"fence":7}}]}'
        )
    )
    assert(fs.write(root .. "/comments.json", hold_record(7)))

    -- Read the claim from the summary row and find the hold under its fence
    on_pomb(root, function(backend: pomb.Backend)
        local cards = assert(backend:cards({ summary = true }))
        eq(cards[1].claimant, "alpha")
        eq(cards[1].claim_fence, 7)
        eq(assert(turn.held(backend, "alpha", "aaaa1111")).fence, 7)
    end)
end)

test("a summary row with child counts gives the card its epic counts", function()
    local root = pomb_root()
    assert(
        fs.write(
            root .. "/export.json",
            '{"tasks":[{"id":"'
                .. ID_A
                .. '","name":"parent","column_id":"'
                .. ICEBOX_ID
                .. '","position":1,"labels":[],"kind":"epic","children_total":2,'
                .. '"children_done":1}]}'
        )
    )
    on_pomb(root, function(backend: pomb.Backend)
        local cards = assert(backend:cards({ summary = true }))
        eq(cards[1].epic, { done = 1, total = 2 })
    end)
end)
