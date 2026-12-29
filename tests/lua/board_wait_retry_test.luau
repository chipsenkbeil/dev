--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local waiter = board_sandbox_support.waiter
local waited = board_sandbox_support.waited
local got = board_sandbox_support.got

test("wait without --for matches every kind", function()
    local result, seen = waited({
        got("1", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, {})
    eq(result.output, "commented on 11111111")
    eq(seen.kinds[1], "task_added,task_moved,task_updated,comment_added")
end)

test("wait resumes from the stored cursor", function()
    -- Store a cursor for the ready stage
    local path = support.tempdir() .. "/wait"
    assert(fs.write(path .. ".ready.cursor", "41\n"))

    -- Wait for Ready from the stored cursor
    local result, seen = waited({
        got("42", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, {
        path = path,
        cards = { { id = ID_A, column = support.COLUMN_NAME.READY } },
    })

    -- Expect the wait to start at the stored cursor and save the next one
    eq(result.output, "added 11111111 to Ready")
    eq(seen.afters, { "41" })
    eq(fs.read(path .. ".ready.cursor"), "42\n")

    -- Wait for another stage on the same path
    local _, other = waited({
        got("9"),
        got("10", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = 100,
        }),
        got("11"),
    }, { "--for", "human" }, { path = path, cards = {} })

    -- Expect that stage to ignore the ready cursor
    eq(other.afters, { "none", "9", "10" })
end)

test("wait stores the oldest cursor of an expired one and says events were trimmed", function()
    local result, _, path = waited({
        { message = "Board refused: pomb answered 410: too old", oldest = "17" },
    }, { "--for", "lead" })
    eq(result.output, "Events were trimmed. Check the board.")
    eq(result.message, nil)
    eq(fs.read(path .. ".lead.cursor"), "17\n")
end)

test("wait retries Pomb being unreachable, then gives up after ten in a row", function()
    -- Wait through one unreachable read and expect a single nap
    local result, seen = waited({
        { message = "Board unavailable: cannot reach https://p (curl exit 7)" },
        got("5", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = { { id = ID_A, column = support.COLUMN_NAME.READY } } })
    eq(result.output, "added 11111111 to Ready")
    eq(seen.naps, { 30 })

    -- Queue ten unreachable reads in a row
    local down = {}
    for i = 1, 10 do
        down[i] = { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end

    -- Expect the wait to give up after nine naps
    result, seen = waited(down, {})
    ok(result.message:find("curl exit 6", 1, true), result.message)
    eq(#seen.naps, 9)
end)

test("wait.retry backs off by doubling to the bound and resets after a good read", function()
    -- Queue six unreachable reads and then a good one
    local down = { message = "Board unavailable: cannot reach https://p (curl exit 7)" }
    local replies = {}
    for i = 1, 6 do
        replies[i] = down
    end
    replies[7] = got("5", { kind = "task_updated", task_id = ID_A })

    -- Expect the pause to double up to the bound
    local result, seen = waited(replies, {})
    eq(result.output, "updated 11111111")
    eq(seen.naps, { 30, 60, 120, 240, 300, 300 })

    -- Queue a good read between unreachable ones
    replies = { down, down, got("5"), down, got("6", { kind = "task_updated", task_id = ID_A }) }

    -- Expect the pause to start over after the good read
    result, seen = waited(replies, {})
    eq(seen.naps, { 30, 60, 30 })
end)

local function limited()
    return { message = "Board refused: pomb answered 429: end one", refused = true }
end

test(
    "wait keeps waiting through too many open waits, with a pause that grows to 5 minutes",
    function()
        -- Queue fourteen refusals for too many open waits and then an add
        local replies = {}
        for i = 1, 14 do
            replies[i] = limited()
        end
        replies[15] =
            got("5", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY })

        -- Wait for Ready through all of them
        local result, seen = waited(replies, { "--for", "ready" }, {
            cards = { { id = ID_A, column = support.COLUMN_NAME.READY } },
        })

        -- Expect the add to wake the wait after pauses capped at five minutes
        eq(result.output, "added 11111111 to Ready")
        eq(seen.naps, { 30, 60, 120, 240, 300, 300, 300, 300, 300, 300, 300, 300, 300, 300 })
    end
)

test("wait spreads the pause with the random source and never passes the step", function()
    -- Refuse twice for too many open waits and draw random fractions of zero and one
    local backend =
        waiter({ limited(), limited(), got("5", { kind = "task_updated", task_id = ID_A }) })
    local naps = {}
    local fractions = { 0, 1 }

    -- Wait with the random source and the nap recorded
    board.wait(backend, {}, {
        stem = support.tempdir() .. "/wait",
        nap = function(seconds: number)
            naps[#naps + 1] = seconds
        end,
        random = function()
            return table.remove(fractions, 1)
        end,
        notice = function() end,
    })

    -- Expect each pause spread within its step
    eq(naps, { 30, 45 })
end)

test("wait reports too many open waits once", function()
    local result, seen = waited({
        limited(),
        limited(),
        got("5", { kind = "task_updated", task_id = ID_A }),
    }, {})
    eq(result.output, "updated 11111111")
    eq(#seen.notices, 1)
    ok(seen.notices[1]:find("too many open waits", 1, true), seen.notices[1])
    eq(seen.naps, { 30, 60 })
end)

test("wait does not count too many open waits toward the ten failures", function()
    -- Queue nine unreachable reads, one refusal, nine more and then a good read
    local replies = {}
    for _ = 1, 9 do
        replies[#replies + 1] =
            { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end
    replies[#replies + 1] = limited()
    for _ = 1, 9 do
        replies[#replies + 1] =
            { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end
    replies[#replies + 1] = got("5", { kind = "task_updated", task_id = ID_A })

    -- Wait through all of them
    local result = waited(replies, {})

    -- Expect the wait to survive both runs of failures
    eq(result.output, "updated 11111111")
end)

test("wait treats a 429 without the too_many_waits flag as a plain refusal", function()
    local result, seen = waited({
        { message = "Board refused: pomb answered 429: slow down" },
    }, {})
    eq(result.code, 1)
    eq(#seen.naps, 0)
end)

test("wait fails at once on a refusal", function()
    local result, seen = waited({
        { message = "Board refused: pomb answered 401: bad token" },
    }, {})
    eq(result.code, 1)
    eq(#seen.naps, 0)
end)

test("wait rejects an unknown --for value and a card", function()
    local result = waited({}, { "--for", "everyone" })
    eq(result.code, 2)
    ok(result.message:find("release, human, lead and planner", 1, true), result.message)
    local root, home = sandbox()
    local _, code = dev(root, home, { "board", "wait", "abc" })
    eq(code, 2)
end)
