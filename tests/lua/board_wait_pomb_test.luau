--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local box = require("@dev/cmd/box")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local MOVED_A = board_support.MOVED_A
local TRIMMED_NOTICE = board_support.TRIMMED_NOTICE
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local pomb_script = board_sandbox_support.pomb_script
local request_count = board_sandbox_support.request_count
local sandbox = board_sandbox_support.sandbox
local export_fetches = board_sandbox_support.export_fetches
local waited = board_sandbox_support.waited
local got = board_sandbox_support.got

local WAIT = {}

local function waiting(root, home, call, status)
    -- Stub the wait route and build the script
    override(
        root,
        { { path = "*/events/wait*", body = WAIT[root], status = tonumber(status) or 200 } }
    )
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local got, message, oldest, refused = b:wait(%s); "
            .. "print(json.encode({got = got, message = message, oldest = oldest, refused = refused}))",
        call
    )

    -- Run the script against the stubbed server
    local out, code = os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            WAIT_STATUS = status,
            DEV_PASS_LOCK = root .. "/pass.lock",
            PASSWORD_STORE_DIR = root .. "/store",
        },
        stderr = "stdout",
    })
    eq(code, 0, out)

    -- Decode the printed outcome
    return assert(require("@dev/json").decode(out), out)
end

local function wait_route(root, reply)
    WAIT[root] = reply
    override(root, { { path = "*/events/wait*", body = reply, status = 200 } })
end

test("a pomb wait drops the cached export so the next read fetches it again", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"9","events":[]}')

    -- Read the cards on either side of a wait
    local fetches = export_fetches(
        root,
        home,
        "assert(b:cards()); assert(b:wait('7', nil, 1)); assert(b:cards())"
    )

    -- Expect the second read to fetch the export again
    eq(fetches, 2)
end)

test("wait returns the events oldest first with column names and the cursor", function()
    -- Serve two events newest last
    local root, home = sandbox()
    wait_route(
        root,
        '{"cursor":"9","events":['
            .. '{"cursor":"8","kind":"task_added","task_id":"t1","column_id":"col-ready","at":"x","actor_kind":"user","extra":1},'
            .. '{"cursor":"9","kind":"task_moved","task_id":"t2","column_id":"col-progress","from_column_id":"col-blocked","at":"2026-11-08T10:00:00Z","token_name":null}]}'
    )

    -- Wait on both kinds from a known cursor
    local result = waiting(root, home, "'7', {'task_added', 'task_moved'}, 20")

    -- Expect the events decoded with column names and the cursor
    eq(result.got, {
        cursor = "9",
        events = {
            {
                kind = "task_added",
                task_id = "t1",
                column = support.COLUMN_NAME.READY,
                actor = "human",
            },
            {
                kind = "task_moved",
                task_id = "t2",
                column = support.COLUMN_NAME.PROGRESS,
                from_column = support.COLUMN_NAME.BLOCKED,
                at = assert(box.parse_time("2026-11-08T10:00:00Z")),
            },
        },
    })

    -- Expect the request to carry the timeout, cursor and kinds
    local calls = requests(root)
    ok(calls:find("/events/wait?timeout=20&after=7&kinds=task_added,task_moved", 1, true), calls)
end)

test("wait returns an empty list and the cursor to send again", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"7","events":[]}')

    -- Expect an empty list with the cursor to send again
    eq(waiting(root, home, "'7'").got, { cursor = "7", events = {} })

    -- Expect the default timeout on the request
    local calls = requests(root)
    ok(calls:find("/events/wait?timeout=50&after=7 body=", 1, true), calls)
end)

test("wait with no cursor sends none", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"3","events":[]}')

    -- Expect the cursor the server returns
    eq(waiting(root, home, "nil, nil, 0").got.cursor, "3")

    -- Expect no cursor on the request
    local calls = requests(root)
    ok(calls:find("/events/wait?timeout=0 body=", 1, true), calls)
end)

test("wait refuses a reply with no cursor as unreadable", function()
    -- Serve a wait reply that carries events but no cursor
    local root, home = sandbox()
    wait_route(root, '{"events":[]}')

    -- Expect no result and the unreadable refusal
    local result = waiting(root, home, "'7'")
    eq(result.got, nil)
    ok(result.message:find("Pomb sent an answer dev cannot read.", 1, true), result.message)
end)

test("wait refuses a reply that is no object as unreadable", function()
    -- Serve a wait reply that is a bare string
    local root, home = sandbox()
    wait_route(root, '"x"')

    -- Expect no result and the unreadable refusal
    local result = waiting(root, home, "'7'")
    eq(result.got, nil)
    ok(result.message:find("Pomb sent an answer dev cannot read.", 1, true), result.message)
end)

test("wait returns the oldest cursor of a 410", function()
    -- Serve an expired-cursor refusal
    local root, home = sandbox()
    wait_route(root, '{"code":"cursor_expired","message":"too old","oldest_cursor":"41"}')

    -- Wait from a cursor the server has trimmed
    local result = waiting(root, home, "'1'", "410")

    -- Expect no events, the oldest cursor and the refusal text
    eq(result.got, nil)
    eq(result.oldest, "41")
    ok(result.message:find("Pomb answered 410: too old", 1, true), result.message)
end)

test("wait sends the cursor and the timeout as query parameters", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"7","events":[]}')

    -- Wait with a cursor and a timeout
    waiting(root, home, "'7', nil, 50")

    -- Expect the wait route to be called
    local calls = requests(root)
    ok(calls:find("/events/wait", 1, true), calls)
end)

test("wait surfaces too_many_waits as a 429 and keeps no cursor", function()
    -- Serve a too-many-waits refusal
    local root, home = sandbox()
    wait_route(root, '{"code":"too_many_waits","message":"end one"}')

    -- Wait and get the 429
    local result = waiting(root, home, "'7'", "429")

    -- Expect the refusal flagged with no events and no cursor
    eq(result.got, nil)
    eq(result.oldest, nil)
    ok(result.message:find("Pomb answered 429: end one", 1, true), result.message)
    eq(result.refused, true)
end)

test("wait does not flag a 429 with another code or another status as too many waits", function()
    -- Refuse with a 429 that carries another code
    local root, home = sandbox()
    wait_route(root, '{"code":"rate_limited","message":"slow down"}')
    local result = waiting(root, home, "'7'", "429")
    eq(result.refused, nil)

    -- Refuse with the too-many-waits code under another status
    wait_route(root, '{"code":"too_many_waits","message":"end one"}')
    result = waiting(root, home, "'7'", "503")
    eq(result.refused, nil)
end)

local function run_script(root, home, script)
    -- Run the script against the stubbed server
    local out, code = os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
            PASSWORD_STORE_DIR = root .. "/store",
        },
        stderr = "stdout",
    })
    eq(code, 0, out)

    -- Decode the outcome and keep the request count and log
    local result = assert(require("@dev/json").decode(out), out)
    result.calls = request_count(requests(root))
    result.log = requests(root)
    return result
end

local function rate_limited(limited, hint, body)
    -- Queue the rate limit refusals ahead of one good reply
    local root, home = sandbox()
    local steps = {}
    for _ = 1, limited do
        steps[#steps + 1] = {
            prepend = {
                {
                    path = "*",
                    status = 429,
                    headers = { "retry-after: " .. hint },
                    body = body or '{"code":"rate_limited","message":"slow down"}',
                    advance = true,
                },
            },
        }
    end
    steps[#steps + 1] = { prepend = { { path = "*", body = '{"name":"x"}' } } }
    override(root, { steps = steps })

    -- Build a script that records each nap and prints the outcome
    local script = string.format(
        "local os = require('@dev/os'); local naps = {}; "
            .. "os.nap = function(seconds) naps[#naps + 1] = seconds end; "
            .. "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local got, message = b:whoami(); "
            .. "print(json.encode({name = got and got.name, message = message, naps = naps}))"
    )

    -- Run it and read the outcome
    return run_script(root, home, script)
end

test("a 429 followed by success completes the call after the hinted wait", function()
    local result = rate_limited(1, "2")
    eq(result.name, "x")
    eq(result.naps, { 2 })
    eq(result.calls, 2)
end)

test("a 429 past the retry cap fails with the rate limit message", function()
    local result = rate_limited(9, "1")
    eq(result.name, nil)
    eq(result.message, "Board refused: Pomb answered 429: slow down.")
    eq(result.naps, { 1, 1, 1 })
    eq(result.calls, 4)
end)

test("a 429 wait follows the Retry-After hint, then the body hint, then one second", function()
    eq(rate_limited(1, "3").naps, { 3 })
    eq(rate_limited(1, "", '{"code":"rate_limited","retry_after":2}').naps, { 2 })
    eq(rate_limited(1, "").naps, { 1 })
end)

test("a 429 wait is capped for each try and in total", function()
    local result = rate_limited(9, "99")
    eq(result.naps, { 5, 5 })
    eq(result.calls, 3)
end)

test("a 429 for too many waits is never retried", function()
    local result = rate_limited(9, "1", '{"code":"too_many_waits","message":"end one"}')
    eq(result.naps, {})
    eq(result.calls, 1)
end)

local DOWN = '{"message":"down"}'
local PAGE = "<html>bad gateway</html>"
local WHOAMI = "local got, message = b:whoami(); "
    .. "out[#out + 1] = {name = got and got.name, message = message}; "

local function answered(plan, calls)
    -- Serve the plan: staged answers when it is a list of statuses, plain routes otherwise
    local root, home = sandbox()
    local routes = plan
    if plan[1] and plan[1].status and not plan[1].path then
        local steps = {}
        for at, answer in ipairs(plan) do
            local route = {
                path = "*",
                status = answer.status,
                body = answer.body or '{"name":"x"}',
                advance = at < #plan or nil,
            }
            steps[at] = { prepend = { route } }
        end
        routes = { steps = steps }
    end
    override(root, routes)

    -- Build a script that records each nap and the calls it makes
    local script = "local os = require('@dev/os'); local naps = {}; "
        .. "os.nap = function(seconds) naps[#naps + 1] = seconds end; "
        .. "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
        .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
        .. "local out = {}; "
        .. calls
        .. "print(json.encode({out = out, naps = naps}))"

    -- Run it and read the outcome
    return run_script(root, home, script)
end

test(
    "a GET answered with a gateway status twice and then well is sent again after 2 and 4 seconds",
    function()
        for _, status in ipairs({ 502, 503, 504 }) do
            -- Answer one gateway status and then a good reply
            local once = answered({ { status = status, body = DOWN }, { status = 200 } }, WHOAMI)
            eq(once.out[1].name, "x", status)
            eq(once.naps, { 2 }, status)
            eq(once.calls, 2, status)

            -- Answer two gateway statuses and then a good reply
            local twice = answered({
                { status = status, body = DOWN },
                { status = status, body = DOWN },
                { status = 200 },
            }, WHOAMI)
            eq(twice.out[1].name, "x", status)
            eq(twice.naps, { 2, 4 }, status)
            eq(twice.calls, 3, status)
        end
    end
)

test("a GET answered with a gateway status on all three tries fails naming the status", function()
    for _, status in ipairs({ 502, 503, 504 }) do
        local result = answered({ { status = status, body = DOWN } }, WHOAMI)
        eq(result.out[1].name, nil, status)
        eq(result.out[1].message, `Board unavailable: Pomb answered {status}: down.`, status)
        eq(result.naps, { 2, 4 }, status)
        eq(result.calls, 3, status)
    end
end)

test("a GET answered with a gateway page counts it as no message and sends it again", function()
    local result = answered({ { status = 502, body = PAGE } }, WHOAMI)
    eq(result.out[1].message, "Board unavailable: Pomb answered 502: no message.")
    eq(result.naps, { 2, 4 })
    eq(result.calls, 3)

    -- Recover on the second try from a page
    local healed = answered({ { status = 504, body = PAGE }, { status = 200 } }, WHOAMI)
    eq(healed.out[1].name, "x")
    eq(healed.naps, { 2 })
end)

test(
    "a GET after a spent budget fails at its first gateway answer until another answer comes",
    function()
        -- Spend the budget, fail the next GET at once, take a good answer, then retry once more
        local result = answered({
            { status = 502, body = DOWN },
            { status = 502, body = DOWN },
            { status = 502, body = DOWN },
            { status = 502, body = DOWN },
            { status = 200 },
            { status = 502, body = DOWN },
            { status = 200 },
        }, WHOAMI .. WHOAMI .. WHOAMI .. WHOAMI)
        eq(result.out[1].name, nil)
        eq(result.out[2].name, nil)
        eq(result.out[2].message, "Board unavailable: Pomb answered 502: down.")
        eq(result.out[3].name, "x")
        eq(result.out[4].name, "x")
        eq(result.naps, { 2, 4, 2 })
        eq(result.calls, 7)
    end
)

test("a write answered with 502 is sent once and a GET answered with 500 is sent once", function()
    -- Answer every POST with a 502
    local write = answered(
        { { method = "POST", path = "*", status = 502, body = DOWN } },
        string.format(
            "local made, message = b:note(%q, 'hello'); out[1] = {message = message}; ",
            ID_A
        )
    )
    eq(write.out[1].message, "Board unavailable: Pomb answered 502: down.")
    eq(write.naps, {})
    eq(select(2, write.log:gsub("POST ", "")), 1)

    -- Answer a GET with a 500
    local read = answered({ { status = 500, body = DOWN } }, WHOAMI)
    eq(read.out[1].message, "Board unavailable: Pomb answered 500: down.")
    eq(read.naps, {})
    eq(read.calls, 1)
end)

test(
    "wait --for ready prints the card added to or moved into Ready and ignores the rest",
    function()
        local result, seen, path = waited({
            got("1"),
            got(
                "2",
                { kind = "task_moved", task_id = ID_A, column = support.COLUMN_NAME.PROGRESS }
            ),
            got(
                "3",
                { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.READY },
                { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.READY },
                {
                    kind = "task_moved",
                    task_id = ID_C,
                    column = support.COLUMN_NAME.READY,
                    from_column = support.COLUMN_NAME.BACKLOG,
                }
            ),
        }, { "--for", "ready" }, {
            cards = {
                { id = ID_B, column = support.COLUMN_NAME.READY },
                { id = ID_C, column = support.COLUMN_NAME.READY },
            },
        })
        eq(result.output, "added 11111111 to Ready\nmoved cccccccc to Ready")
        eq(seen.afters, { "none", "1", "2" })
        eq(seen.kinds[1], "task_added,task_moved")
        eq(fs.read(path .. ".ready.cursor"), "3\n")
    end
)

test("wait --for ready skips a move into Ready of a card in another column", function()
    -- Hold a done card, a claimed card and a free card
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.DONE },
        { id = ID_B, column = support.COLUMN_NAME.READY, claimant = "x" },
        { id = ID_C, column = support.COLUMN_NAME.READY },
    }

    -- Wait for Ready through moves and adds of those cards
    local result, seen = waited({
        got("1"),
        got(
            "2",
            { kind = "task_moved", task_id = ID_A, column = support.COLUMN_NAME.READY },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.READY }
        ),
        got("3", { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = cards })

    -- Expect only the free card to wake the wait
    eq(result.output, "moved cccccccc to Ready")
    eq(seen.afters, { "none", "1", "2" })
end)

test("wait --for ready keeps waiting on a trim and wakes for an unclaimed card", function()
    -- Hold one unclaimed Ready card
    local cards = { { id = ID_A, column = support.COLUMN_NAME.READY } }

    -- Wait through a trimmed cursor and then an add of that card
    local result, seen, path = waited({
        { message = "Board refused: pomb answered 410: too old", oldest = "17" },
        got("18", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = cards })

    -- Expect the add to wake the wait from the trimmed cursor
    eq(result.output, "added 11111111 to Ready")
    eq(seen.afters, { "none", "17" })
    eq(fs.read(path .. ".ready.cursor"), "18\n")
end)

test(
    "wait --for human wakes on the owner's move out of Blocked, not an agent's move or comment",
    function()
        local result, seen = waited({
            got("1"),
            got(
                "2",
                { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
                {
                    kind = "task_moved",
                    task_id = ID_B,
                    column = support.COLUMN_NAME.PROGRESS,
                    from_column = support.COLUMN_NAME.READY,
                },
                {
                    kind = "task_moved",
                    task_id = ID_D,
                    column = support.COLUMN_NAME.READY,
                    from_column = support.COLUMN_NAME.BLOCKED,
                    actor = "agent",
                }
            ),
            got("3", {
                kind = "task_moved",
                task_id = ID_C,
                column = support.COLUMN_NAME.READY,
                from_column = support.COLUMN_NAME.BLOCKED,
                actor = "human",
                at = 100,
            }),
            got("4"),
        }, { "--for", "human" }, {
            cards = {
                { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
            },
            comments = {
                [ID_A] = { { actor = "agent", at = "2026-11-02T10:00:00Z", body = "wait" } },
            },
        })
        eq(result.output, "moved cccccccc out of Blocked")
        eq(seen.kinds[1], "task_moved,comment_added")
    end
)

test("wait --for human wakes on the owner's comment newer than its start", function()
    -- Hold four cards with comments from before and after the start
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_C, column = support.COLUMN_NAME.REVIEW, labels = {}, done = false },
        { id = ID_D, column = support.COLUMN_NAME.DONE, labels = {}, done = true },
    }
    local replies = {
        [ID_A] = { { actor = "human", at = "2026-11-02T08:00:00Z", body = "old" } },
        [ID_B] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } },
        [ID_C] = {
            { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" },
            { actor = "agent", at = "2026-11-02T10:05:00Z", body = "ok" },
        },
        [ID_D] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "3" } },
    }

    -- Wait for the owner through comment events on those cards
    local result, seen = waited({
        got("1"),
        got(
            "2",
            { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY },
            { kind = "comment_added", task_id = ID_C, column = support.COLUMN_NAME.REVIEW },
            { kind = "comment_added", task_id = ID_D, column = support.COLUMN_NAME.DONE }
        ),
        got("3", { kind = "comment_added", task_id = ID_B, column = support.COLUMN_NAME.READY }),
        got("4"),
    }, { "--for", "human" }, {
        cards = cards,
        comments = replies,
        now = started,
    })

    -- Expect only the fresh owner comment to wake the wait
    eq(result.output, "the owner commented on 11111111")
    eq(seen.kinds[1], "task_moved,comment_added")
    eq(seen.afters, { "none", "1", "2", "3" })
end)

test("wait --for human settles for 60 seconds and prints one line per card", function()
    -- Hold a Ready card with an owner comment and two Blocked cards
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local at = "2026-11-02T10:00:00Z"
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
        { id = ID_C, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
    }
    local replies = {
        [ID_A] = { { actor = "human", at = at, body = "1" } },
        [ID_C] = { { actor = "agent", at = at, body = "q" } },
    }

    -- Wait through a comment and a later move inside the settle window
    local result, seen = waited({
        got("1"),
        got("2", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
        got("3", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }, {
            kind = "task_moved",
            task_id = ID_B,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = started + 7200,
        }, { kind = "comment_added", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }),
        got("4"),
    }, { "--for", "human" }, { cards = cards, comments = replies, now = started })

    -- Expect one line per card after a 60 second settle
    eq(result.output, "the owner commented on 11111111\nmoved 11111111 out of Blocked")
    eq(seen.afters, { "none", "1", "2", "3" })
    eq(seen.timeouts, { "default", "default", 60, 60 })
end)

test("wait --for human prints the lines it holds when the cursor is trimmed", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false } }

    -- Wait through the owner's move and then a trimmed cursor
    local result = waited({
        got("1"),
        got("2", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = 100,
        }),
        { oldest = "9" },
    }, { "--for", "human" }, { cards = cards })

    -- Expect the held line with the trimmed notice
    eq(result.output, MOVED_A .. TRIMMED_NOTICE)
end)

local function held_move()
    return got("2", {
        kind = "task_moved",
        task_id = ID_A,
        column = support.COLUMN_NAME.READY,
        from_column = support.COLUMN_NAME.BLOCKED,
        actor = "human",
        at = 100,
    })
end

local function blocked_a()
    return { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false } }
end

test("wait --for human prints its held lines before a Pomb failure", function()
    local result = waited(
        { got("1"), held_move(), { message = "stop" } },
        { "--for", "human" },
        { cards = blocked_a() }
    )
    eq(result.message, MOVED_A .. "\nStop.")
end)

test("wait --for human prints its held lines before a reply with no cursor", function()
    local result = waited(
        { got("1"), held_move(), { got = { events = {} } } },
        { "--for", "human" },
        { cards = blocked_a() }
    )
    eq(result.message, MOVED_A .. "\nPomb answered without a cursor.")
end)

test("wait --for human reports a failed cursor save after its held lines", function()
    -- Put a file where the cursor directory should be
    local root = support.tempdir()
    assert(fs.write(root .. "/file", ""))

    -- Wait through a held move with a cursor path that cannot be written
    local result = waited(
        { got("1"), held_move(), got("3") },
        { "--for", "human" },
        { cards = blocked_a(), path = root .. "/file/wait" }
    )

    -- Expect the held line first and then the save failure
    ok(result.message:find(MOVED_A .. "\n", 1, true) == 1)
    ok(result.code ~= nil)
end)

test("wait --for human prints held lines again after a kill in the window", function()
    -- Kill the wait while it holds a line in the window
    local path = support.tempdir() .. "/wait"
    local killed = pcall(waited, { got("1"), held_move() }, { "--for", "human" }, {
        cards = blocked_a(),
        path = path,
    })

    -- Expect no cursor saved by the killed run
    eq(killed, false)
    eq((fs.read(path .. ".human.cursor")), nil)

    -- Wait again from the same cursor path
    local result, seen = waited({ got("1"), held_move(), got("3") }, { "--for", "human" }, {
        cards = blocked_a(),
        path = path,
    })

    -- Expect the held line printed again and the cursor saved
    eq(result.output, MOVED_A)
    eq(seen.afters[1], "none")
    eq(fs.read(path .. ".human.cursor"), "3\n")
end)
