--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local hold = require("@dev/board/hold")
local localboard = require("@dev/board/localboard")
local store = require("@dev/board/store")
local support = require("./support")

local COMMIT = ("a"):rep(40)
local ONE_SECOND = 1
local MINUTE = 60
local FAILED = { code = 1 }
local PASSED = {}

local real_now = store.now
local real_state = dev_os.getenv("XDG_STATE_HOME")

local clock

local function advance(seconds)
    clock = clock + seconds
end

local function backend_at()
    -- Make a repo that names a local board and give it a home
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")
    local out, code = support.dev(root, { "board", "init" }, {
        env = { HOME = home, XDG_STATE_HOME = home .. "/state" },
    })
    assert(code == 0, out)
    support.drop_turn_card(support.board_file(home, "mine"))

    -- Open the board in this process under a clock the test moves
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

local function scenario(name, body)
    testing.test(name, function()
        local ok, err = pcall(body)
        store.now = real_now
        dev_os.setenv("XDG_STATE_HOME", real_state or "")
        assert(ok, err)
    end)
end

local function card_in(backend, name, column)
    local added = assert(backend:add(name, column, {}))
    return assert(backend:card(added.id))
end

local function holds(backend, card, who, run)
    return hold.during(backend, card, who or "dev/implementer/aaaa1111", COMMIT, run or function()
        return PASSED
    end)
end

local function winner(backend, skip)
    return hold.blocking(backend, skip or {})
end

scenario("a hold stands until two hours after it was posted and then lapses", function()
    -- Post a hold on a card in Review
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    holds(backend, card)

    -- Find it live one second before it lapses
    advance(hold.SECONDS - ONE_SECOND)
    local live = assert(winner(backend))
    testing.eq(live.holder, "dev/implementer/aaaa1111")
    testing.eq(live.commit, COMMIT)

    -- Find it gone once its time is up
    advance(ONE_SECOND)
    testing.eq(winner(backend), nil)
end)

scenario("a check that fails gives its hold back", function()
    -- Hold while the check fails
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    local result = holds(backend, card, nil, function()
        return FAILED
    end)

    -- Return the check's own result and keep no hold
    testing.eq(result, FAILED)
    testing.eq(winner(backend), nil)
end)

scenario("a check that passes keeps its hold", function()
    -- Hold while the check passes
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.verify)
    testing.eq(holds(backend, card), PASSED)

    -- Find the hold still standing
    testing.eq(assert(winner(backend)).id, card.id)
end)

scenario("a release note ends a hold and a later hold stands again", function()
    -- Hold, release and read nothing
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    holds(backend, card)
    assert(hold.release(backend, card))
    testing.eq(winner(backend), nil)

    -- Hold again a minute later
    advance(MINUTE)
    holds(backend, card)
    testing.eq(assert(winner(backend)).id, card.id)
end)

scenario("releasing a card that holds nothing writes no note", function()
    -- Release a card with no hold
    local backend = backend_at()
    local card = card_in(backend, "plain", backend.stages.review)
    testing.ok(hold.release(backend, card))
    testing.eq(#assert(backend:comments(card.id)), 0)
end)

scenario("the hold notes begin with a prefix a note may not use", function()
    -- Post and release a hold
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    holds(backend, card)
    assert(hold.release(backend, card))

    -- Find both notes reserved
    local notes = assert(backend:comments(card.id))
    testing.eq(#notes, 2)
    for _, note in ipairs(notes) do
        testing.ok(board.reserved(note.body), note.body)
    end
end)

scenario("a card outside Review and Verify cannot hold", function()
    -- Ask a card in Progress to hold
    local backend = backend_at()
    local card = card_in(backend, "working", backend.stages.progress)
    local ran = false
    local result = holds(backend, card, nil, function()
        ran = true
        return PASSED
    end)

    -- Refuse before the check runs and post nothing
    testing.ok(result.code, "expected a refusal")
    testing.ok(result.message:find("A hold counts only in", 1, true), result.message)
    testing.eq(ran, false)
    testing.eq(#assert(backend:comments(card.id)), 0)
end)

scenario("the oldest live hold in Review or Verify refuses a land of another card", function()
    -- Post holds on a Verify card, a Review card and a card in Progress
    local backend = backend_at()
    local working = card_in(backend, "working", backend.stages.progress)
    local older = card_in(backend, "older", backend.stages.verify)
    local newer = card_in(backend, "newer", backend.stages.review)
    local caller = card_in(backend, "caller", backend.stages.verify)
    advance(MINUTE)
    holds(backend, working)
    advance(MINUTE)
    holds(backend, older)
    advance(MINUTE)
    holds(backend, newer)
    advance(MINUTE)
    holds(backend, caller)

    -- Name the oldest hold in the two stages to the caller
    local found = assert(winner(backend, { caller.id }))
    testing.eq(found.id, older.id)
    testing.eq(found.card, older.id:sub(1, board.MIN_PREFIX))
end)

scenario("a card whose hold is the oldest is not refused by a younger hold", function()
    -- Post the caller's hold before another card's
    local backend = backend_at()
    local caller = card_in(backend, "caller", backend.stages.review)
    local other = card_in(backend, "other", backend.stages.review)
    holds(backend, caller)
    advance(MINUTE)
    holds(backend, other)

    -- Let the caller land and refuse the other card until the caller is gone
    testing.eq(winner(backend, { caller.id }), nil)
    testing.eq(assert(winner(backend, { other.id })).id, caller.id)
end)

scenario("a card that lands together with the holder is not refused", function()
    -- Hold for one card and land it with a second
    local backend = backend_at()
    local holder = card_in(backend, "holder", backend.stages.review)
    local companion = card_in(backend, "companion", backend.stages.review)
    holds(backend, holder)

    -- Find no refusal for the pair
    testing.eq(winner(backend, { companion.id, holder.id }), nil)
end)

scenario("holds that cannot be read come back as a message and no hold", function()
    -- Fail the read of a card's comments
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    holds(backend, card)
    backend.comments = function()
        return nil, "the board is gone"
    end

    -- Pass the message on
    local found, message = winner(backend)
    testing.eq(found, nil)
    testing.eq(message, "the board is gone")
end)

scenario("a hold that cannot be posted refuses and runs no check", function()
    -- Fail the board's note write
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    backend.note = function()
        return nil, "the board refused"
    end
    local ran = false
    local result = holds(backend, card, nil, function()
        ran = true
        return PASSED
    end)

    -- Refuse with the reason and run nothing
    testing.ok(result.code, "expected a refusal")
    testing.ok(result.message:find("NOT posted", 1, true), result.message)
    testing.ok(result.message:find("board refused", 1, true), result.message)
    testing.eq(ran, false)
end)

scenario(
    "a check that fails still returns its result when the release cannot be written",
    function()
        -- Post the hold, then fail the write of the release
        local backend = backend_at()
        local card = card_in(backend, "holder", backend.stages.review)
        local result = holds(backend, card, nil, function()
            backend.note = function()
                return nil, "the board refused"
            end
            return FAILED
        end)

        -- Return the check's own result and leave the hold to lapse
        testing.eq(result, FAILED)
        testing.ok(winner(backend), "the hold should stand until it lapses")
    end
)

scenario("two holds posted at the same second go to the smaller card id", function()
    -- Post two holds under one clock reading
    local backend = backend_at()
    local first = card_in(backend, "first", backend.stages.review)
    local second = card_in(backend, "second", backend.stages.review)
    holds(backend, first)
    holds(backend, second)

    -- Find the card with the smaller id
    local smaller = first.id < second.id and first or second
    testing.eq(assert(winner(backend)).id, smaller.id)
end)

scenario("a lapsed hold keeps no land out while a younger one does", function()
    -- Lapse the older hold under a live younger one
    local backend = backend_at()
    local lapsing = card_in(backend, "lapsing", backend.stages.review)
    local young = card_in(backend, "young", backend.stages.verify)
    holds(backend, lapsing)
    advance(MINUTE)
    holds(backend, young)
    advance(hold.SECONDS - ONE_SECOND)

    -- Find only the younger one
    testing.eq(assert(winner(backend)).id, young.id)
end)

scenario("the refusal names the holder card, its commit and when the hold lapses", function()
    -- Read the sentence for a live hold
    local backend = backend_at()
    local card = card_in(backend, "holder", backend.stages.review)
    holds(backend, card)
    local live = assert(winner(backend))
    local text = hold.refusal(live, "ffff6666")

    -- Name the caller, the holder card, the commit and the expiry
    testing.ok(text:find("Card ffff6666 cannot land.", 1, true), text)
    testing.ok(text:find(`Card {live.card} holds the next landing`, 1, true), text)
    testing.ok(text:find(COMMIT:sub(1, 12), 1, true), text)
    testing.ok(text:find(store.stamp(clock + hold.SECONDS), 1, true), text)
end)
