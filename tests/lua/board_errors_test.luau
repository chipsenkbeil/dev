--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local dev_os = require("@dev/os")
local json = require("@dev/json")
local pomb = require("@dev/board/pomb")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local refuse_connections = board_sandbox_support.refuse_connections
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local base_url = board_sandbox_support.base_url
local pomb_script = board_sandbox_support.pomb_script
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local SUBTASKS_EXPORT = board_sandbox_support.SUBTASKS_EXPORT

testing.test("an http error reports the server's message", function()
    local root, home = sandbox()
    override(root, { { path = "*", status = 403, body = '{"code":"x","message":"nope"}' } })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("Board refused: Pomb answered 403: nope", 1, true), out)
end)

testing.test("an unreachable server reports the curl exit", function()
    local root, home = sandbox()
    refuse_connections(root)
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(
        out:find("Board unavailable: Cannot reach " .. base_url(root) .. " (curl exit 7)", 1, true),
        out
    )
end)

testing.test("pomb refusals are full sentences", function()
    -- Refuse connections to the fake server
    local root, home = sandbox()
    refuse_connections(root)

    -- Write a script that prints the message of a failed whoami
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local b = assert(pomb.new({url = '%s', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local _, message = b:whoami(); print(message)",
        base_url(root)
    )

    -- Run it against the sandbox's stubs
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })

    -- Expect a full sentence that names the curl exit
    testing.eq(code, 0, out)
    testing.eq(out, "Board unavailable: Cannot reach " .. base_url(root) .. " (curl exit 7).\n")
end)

testing.test("unreachable classifies each recorded reason", function()
    local Reason = board.TransportReason
    local function curl(code)
        return { reason = Reason.UNREACHABLE, detail = { url = "https://p", code = code } }
    end
    local function answered(status)
        return { reason = Reason.REFUSED, detail = { status = status, message = "down." } }
    end
    local always = {
        curl(5),
        curl(6),
        curl(7),
        { reason = Reason.PASS_TIMEOUT, detail = {} },
        { reason = Reason.PASS_ENTRY, detail = { entry = "secrets/worker" } },
    }
    local only_idempotent = {
        curl(28),
        answered(502),
        answered(503),
        answered(504),
        { reason = Reason.UNREADABLE, detail = {} },
    }
    local never = {
        curl(35),
        answered(403),
        answered(500),
        answered(429),
        { reason = Reason.DENIED, detail = { status = 403 } },
        { reason = Reason.EXPIRED, detail = { status = 401 } },
        { reason = Reason.PASS_EMPTY, detail = {} },
    }
    for _, failure in ipairs(always) do
        testing.eq(pomb.unreachable(failure, false), true, failure.reason)
        testing.eq(pomb.unreachable(failure, true), true, failure.reason)
    end
    for _, failure in ipairs(only_idempotent) do
        testing.eq(pomb.unreachable(failure, false), false, failure.reason)
        testing.eq(pomb.unreachable(failure, true), true, failure.reason)
    end
    for _, failure in ipairs(never) do
        testing.eq(pomb.unreachable(failure, true), false, failure.reason)
    end
    testing.eq(pomb.unreachable(nil, true), false)
end)

testing.test("a pomb backend records why its latest request failed", function()
    local Reason = board.TransportReason
    local function failed(mode, call, asked, after)
        -- Make the server fail the way the mode says
        local root, home = sandbox()
        if mode == "refuse" then
            refuse_connections(root)
        elseif mode then
            override(root, { { path = "*", status = mode, body = '{"message":"down"}' } })
        end

        -- Write a script that prints the failure the backend recorded
        local script = string.format(
            "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
                .. "local b = assert(pomb.new({url = '%s', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
                .. "local _, m = %s; %s; local f = b:failure(%s); "
                .. "print(json.encode({reason = f and f.reason or false, code = f and f.detail.code, status = f and f.detail.status}))",
            base_url(root),
            call,
            after or "local unused = 0",
            asked or "m"
        )

        -- Run it against the sandbox's stubs
        local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
            env = {
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
        testing.eq(code, 0, out)

        -- Return what it printed
        return assert(json.decode(out), out)
    end
    testing.eq(failed(502, "b:whoami()"), { reason = Reason.REFUSED, status = 502 })
    testing.eq(failed(nil, "b:cards()"), { reason = false })
    testing.eq(
        failed("refuse", "b:whoami()", "'Board unavailable: The board has no Nope column.'"),
        { reason = false }
    )
    testing.eq(
        failed("refuse", "b:whoami()", "'Card was added but outcome 1 was not: ' .. m"),
        { reason = false }
    )
end)

testing.test("outcome posts a subtask and patches the Nth by its id", function()
    -- Add an outcome to a card with two
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    local out, code = dev(root, home, { "board", "outcome", "11111111", "C works" })
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 3 added\n")

    -- Tick the first
    out, code = dev(root, home, { "board", "outcome", "11111111", "--tick", "1" })
    testing.eq(out, "outcome 11111111 1 ticked by dotfiles/one\n")

    -- Reword the second
    out = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--rename", "2", "B holds", "--reason", "clearer" }
    )
    testing.eq(out, "outcome 11111111 2 reworded, tick cleared\n")

    -- Untick it
    out = dev(root, home, { "board", "outcome", "11111111", "--untick", "2" })
    testing.eq(out, "outcome 11111111 2 unticked\n")

    -- Expect one POST and a PATCH of the matching subtask for each change
    local calls = requests(root)
    testing.ok(
        calls:find("POST /", 1, true) and calls:find("/api/tasks/" .. ID_A .. "/subtasks", 1, true),
        calls
    )
    testing.ok(calls:find('body={"name":"C works"}', 1, true), calls)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-a", 1, true), calls)
    testing.ok(calls:find('body={"done":true}', 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-b", 1, true), calls)
    testing.ok(calls:find('"name":"B holds"', 1, true), calls)
    testing.ok(calls:find('body={"done":false}', 1, true), calls)
end)
