--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local executable = board_support.executable
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local pomb_script = board_sandbox_support.pomb_script
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local BOARD = board_sandbox_support.BOARD
local occurrences = board_sandbox_support.occurrences
local shell = board_sandbox_support.shell
local SECURITY = board_sandbox_support.SECURITY
local with_security = board_sandbox_support.with_security
local keepalive = board_sandbox_support.keepalive

local OLD_TOKEN = "pomb_OLDtoken9876543210"

test("the token is not in the environment gpg is started with", function()
    local root, home = sandbox()
    dev(root, home, { "board", "ls" })
    eq(read(root, "env"):find(TOKEN, 1, true), nil)
end)

test("a locked store fails at once and no request is sent", function()
    local root, home = sandbox({ locked = true })
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find("Board unavailable: The password store is locked", 1, true), out)
    eq(requests(root), "")
end)

local function pass_stub(root, lock)
    support.gpg_stub(
        root,
        table.concat({
            'echo "start $$ held=$(flock -n "'
                .. lock
                .. '" true && echo 0 || echo 1)" >>"$ROOT/events"',
            "sleep 1",
            'echo "end $$" >>"$ROOT/events"',
            'echo "' .. TOKEN .. '"',
        }, "\n")
    )
end

test("concurrent pass reads queue on one lock and none times out", function()
    -- Stub a slow gpg that logs when it starts and ends
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Start three readers at once
    local cmd = BOARD .. "passlock Agents/x"
    local out = shell(root, lock, "(" .. cmd .. ") & (" .. cmd .. ") & (" .. cmd .. ") & wait")
    eq(select(2, out:gsub(TOKEN, "")), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    eq(occurrences(read(root, "events"), "held=1"), 3)
end)

local HOLD_THEN_KILL = "( flock 9; exec /bin/sleep 20 ) 9>%s & holder=$!; /bin/sleep 0.5; "
    .. "kill $holder; wait $holder 2>/dev/null; "

test("readers queued after a killed holder never overlap", function()
    -- Stub a slow gpg that logs when it starts and ends
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Kill a holder of the lock, then start three readers at once
    local cmd = BOARD .. "passlock Agents/x"
    local out = shell(
        root,
        lock,
        HOLD_THEN_KILL:format(lock) .. "(" .. cmd .. ") & (" .. cmd .. ") & (" .. cmd .. ") & wait",
        "30"
    )
    eq(occurrences(out, TOKEN), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    eq(occurrences(read(root, "events"), "held=1"), 3)
end)

test("a lock held by a live process times out with 124", function()
    -- Stub a slow gpg
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Hold the lock from a live process and read with a one second limit
    local out = shell(
        root,
        lock,
        "( flock 9; exec /bin/sleep 20 ) 9>"
            .. lock
            .. " & holder=$!; /bin/sleep 0.5; "
            .. BOARD
            .. "passlock Agents/x; echo code=$?; kill $holder",
        "1"
    )

    -- Expect the timeout code and no token
    ok(out:find("code=124", 1, true), out)
    eq(out:find(TOKEN, 1, true), nil)
end)

test("a process reads each pass entry once", function()
    -- Write a script that reads the same token twice
    local root, home = sandbox()
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local a = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "local b = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "print(a == b and a ~= nil)"
    )

    -- Run it against the sandbox's stubs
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

    -- Expect one gpg call
    eq(code, 0, out)
    eq(out, "true\n")
    eq(select(2, read(root, "calls"):gsub("gpg read", "")), 1)
end)

local function passlock_once(root, entry)
    return shell(
        root,
        root .. "/pass.lock",
        BOARD .. "passlock " .. (entry or "Agents/x") .. "; echo code=$?"
    )
end

test("a pass read is stored in the Keychain and the next read skips pass", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read once and expect the token stored
    local out = passlock_once(root)
    eq(out, TOKEN .. "\ncode=0\n")
    eq(read(root, "kc"), TOKEN .. "\n")

    -- Read again and expect the Keychain to answer without pass
    out = passlock_once(root)
    eq(out, TOKEN .. "\nkeychain\ncode=0\n")
    eq(occurrences(read(root, "calls"), "gpg read"), 1)
end)

test("the token is in no argument list handed to security", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read the token twice
    passlock_once(root)
    passlock_once(root)

    -- Expect the calls to security to hold no token
    local seen = read(root, "seccalls")
    ok(seen:find("security -i", 1, true), seen)
    eq(seen:find(TOKEN, 1, true), nil)
end)

test("each pass entry has its own Keychain item", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read one entry, empty the Keychain and read another
    passlock_once(root, "Agents/x")
    assert(fs.remove(root .. "/kc"))
    passlock_once(root, "Agents/y")

    -- Expect an item put under each entry's own name
    local seen = read(root, "seccalls")
    ok(seen:find("put dev-pomb-token:Agents/x\n", 1, true), seen)
    ok(seen:find("put dev-pomb-token:Agents/y\n", 1, true), seen)
    ok(seen:find(" -s dev-pomb-token:Agents/y -w\n", 1, true), seen)
end)

test("a failing Keychain falls back to pass and never fails the read", function()
    local root = sandbox()
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            "exit 1",
            "",
        }, "\n")
    )
    eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    eq(occurrences(read(root, "calls"), "gpg read"), 2)
end)

test("a Keychain item that is not plain text is ignored", function()
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", "bad token; evil\n"))
    eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    eq(occurrences(read(root, "calls"), "gpg read"), 1)
end)

test("a read that finds the Keychain filled after the lock releases the lock", function()
    -- Stub a Keychain that is empty at the first look and filled at the second
    local root = sandbox()
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            'if [ "$1" = find-generic-password ]; then',
            '    if [ -f "$ROOT/seen" ]; then echo "' .. TOKEN .. '"; exit 0; fi',
            '    : >"$ROOT/seen"; exit 44',
            "fi",
            "",
        }, "\n")
    )

    -- Read and expect the Keychain to answer without pass
    eq(passlock_once(root), TOKEN .. "\nkeychain\ncode=0\n")
    eq(occurrences(read(root, "calls"), "gpg read"), 0)

    -- Expect the lock released
    eq(shell(root, root .. "/pass.lock", "flock -n $DEV_PASS_LOCK true; echo code=$?"), "code=0\n")
end)

test("dropping an item that is already gone succeeds and a failing delete does not", function()
    -- Drop an item that is already gone
    local root = sandbox()
    local drop = BOARD .. "keychain drop Agents/x; echo code=$?"
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            "exit 44",
            "",
        }, "\n")
    )
    eq(shell(root, root .. "/pass.lock", drop), "code=0\n")

    -- Drop with a delete that fails
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            "exit 1",
            "",
        }, "\n")
    )
    eq(shell(root, root .. "/pass.lock", drop), "code=1\n")
end)

test("a refused pass read stores nothing", function()
    local root = sandbox({ locked = true })
    with_security(root)
    ok(passlock_once(root):find("code=1", 1, true))
    eq(fs.read(root .. "/kc"), nil)
end)

test("a cached token Pomb refuses is dropped and read again from pass once", function()
    -- Cache an old token that the server refuses
    local root, home = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    override(
        root,
        { { path = "*", status = 401, body = '{"message":"bad"}', contains = OLD_TOKEN } }
    )

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect one fresh pass read and the new token cached
    eq(code, 0, out)
    eq(occurrences(read(root, "calls"), "gpg read"), 1)
    ok(read(root, "seccalls"):find("delete-generic-password", 1, true), read(root, "seccalls"))
    eq(read(root, "kc"), TOKEN .. "\n")
end)

test("a cached token Pomb refuses stays reported when the delete fails", function()
    -- Cache an old token that the server refuses and make the delete fail
    local root, home = sandbox()
    with_security(root, SECURITY:gsub('rm %-f "%$ROOT/kc"', "exit 1", 1))
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and no pass read
    eq(code, 1)
    ok(out:find("Pomb answered 401", 1, true), out)
    eq(occurrences(read(root, "calls"), "gpg read"), 0)
end)

test("a token read fresh from pass that Pomb refuses is not retried", function()
    -- Make the server refuse every token
    local root, home = sandbox()
    with_security(root)
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and one pass read
    eq(code, 1)
    ok(out:find("Pomb answered 401", 1, true), out)
    eq(occurrences(read(root, "calls"), "gpg read"), 1)
end)

test("the keep-alive loop drops a refused cached token", function()
    -- Cache an old token that the server refuses
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    assert(fs.write(root .. "/state", "fence=7\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run the loop for three ticks
    shell(root, root .. "/pass.lock", keepalive(root, 3, 0), "600")

    -- Expect the cached token dropped and one fresh pass read
    ok(read(root, "seccalls"):find("delete-generic-password", 1, true), read(root, "seccalls"))
    eq(occurrences(read(root, "calls"), "gpg read"), 1)
end)

local function gateway_failures(count, status)
    local steps = {}
    for _ = 1, count do
        steps[#steps + 1] = {
            prepend = { { path = "*/owner/renew", status = status, body = "", advance = true } },
        }
    end
    steps[#steps + 1] = {}
    return { steps = steps }
end

local function renew_loop(plan, ticks)
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/state", "fence=7\n"))
    override(root, plan)
    shell(root, root .. "/pass.lock", keepalive(root, ticks, 0), "600")
    return root
end

test("the keep-alive loop keeps the claim when a 502 is followed by a 200", function()
    -- Answer the first renewal 502 and every later one 200, and run one tick
    local root = renew_loop(gateway_failures(1, 502), 1)

    -- Expect a retry inside the tick that left a renewal beat
    eq(occurrences(requests(root), "/owner/renew"), 2)
    ok(read(root, "state.beat"):find("^%d+\n$"), read(root, "state.beat"))
end)

test("the keep-alive loop counts a tick of three 5xx answers and goes on", function()
    -- Answer the first three renewals 503, then 200, and run two ticks
    local root = renew_loop(gateway_failures(3, 503), 2)

    -- Expect three tries in the first tick and a renewal in the second
    eq(occurrences(requests(root), "/owner/renew"), 4)
    ok(read(root, "state.beat"):find("^%d+\n$"), read(root, "state.beat"))
end)

test("the keep-alive loop retries a renewal that got no answer", function()
    -- Close the first connection unanswered, then answer 200, and run one tick
    local root = renew_loop(gateway_failures(1, 0), 1)

    -- Expect a second request, a beat and a log line that names the missing status
    eq(occurrences(requests(root), "/owner/renew"), 2)
    ok(fs.exists(root .. "/state.beat"), "the retry left no beat")
    ok(read(root, "state.failed"):find("^%d+ none\n$"), read(root, "state.failed"))
end)

test("the keep-alive loop ends on a 4xx without a retry", function()
    -- Answer every renewal 404 and run three ticks
    local root = renew_loop({ { path = "*/owner/renew", status = 404, body = "{}" } }, 3)

    -- Expect one request, a log line and no state
    eq(occurrences(requests(root), "/owner/renew"), 1)
    ok(read(root, "state.failed"):find("^%d+ 404\n$"), read(root, "state.failed"))
    eq(fs.exists(root .. "/state"), false)
end)

test("the keep-alive loop does not retry a 500 and goes on to the next tick", function()
    -- Answer every renewal 500 and run two ticks
    local root = renew_loop({ { path = "*/owner/renew", status = 500, body = "{}" } }, 2)

    -- Expect one request in each tick
    eq(occurrences(requests(root), "/owner/renew"), 2)
    ok(read(root, "state.failed"):find("^%d+ 500\n%d+ 500\n$"), read(root, "state.failed"))
end)

test("the keep-alive loop waits 2 seconds, then 4 capped at the tick, between tries", function()
    -- Stub a sleep that logs its argument and returns at once, and answer 502 three times
    local root = sandbox()
    with_security(root)
    executable(
        root .. "/bin/sleep",
        table.concat({ "#!/bin/sh", 'echo "$1" >>"$ROOT/naps"', "" }, "\n")
    )
    assert(fs.write(root .. "/state", "fence=7\n"))
    override(root, gateway_failures(3, 502))

    -- Run one tick of 3 seconds
    shell(root, root .. "/pass.lock", keepalive(root, 1, 3), "600")

    -- Expect the tick, then 2 seconds, then the 4 cut to the tick
    eq(read(root, "naps"), "3\n2\n3\n")
end)

test("the keep-alive loop logs the time and status of each failed renewal", function()
    -- Answer the first two renewals 502, then 200, and run one tick
    local root = renew_loop(gateway_failures(2, 502), 1)

    -- Expect one line of time and status for each failure and none for the success
    ok(read(root, "state.failed"):find("^%d+ 502\n%d+ 502\n$"), read(root, "state.failed"))
end)

test("the keep-alive loop leaves no sleep running after a TERM", function()
    -- Stub a sleep that records its pid and runs long
    local root = sandbox()
    executable(
        root .. "/bin/sleep",
        table.concat({
            "#!/bin/sh",
            'echo $$ >"$ROOT/sleeper"',
            "exec " .. os.which("sleep") .. " 30",
            "",
        }, "\n")
    )
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Start the loop, wait for its sleep, then send TERM
    local out = shell(
        root,
        root .. "/pass.lock",
        "set -m; "
            .. keepalive(root, 3, 300)
            .. " & loop=$!; n=0; "
            .. 'while [ ! -s "$ROOT/sleeper" ] && [ "$n" -lt 100 ]; do '
            .. "n=$((n + 1)); "
            .. os.which("sleep")
            .. " 0.1; done; "
            .. "kill $loop; wait $loop 2>/dev/null; "
            .. os.which("sleep")
            .. ' 0.5; sleeper=$(cat "$ROOT/sleeper"); '
            .. 'if kill -0 "$sleeper" 2>/dev/null; then echo SLEEP_ALIVE; kill "$sleeper"; fi'
    )

    -- Expect the sleep gone
    ok(not out:find("SLEEP_ALIVE", 1, true), out)
    ok(fs.exists(root .. "/sleeper"), "the loop never started its sleep")
end)

test("the keep-alive loop reads the token under the same lock", function()
    -- Stub a slow gpg and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for one tick
    local out = shell(root, lock, keepalive(root, 1, 0), "600")

    -- Expect the read to hold the lock
    ok(read(root, "events"):find("held=1", 1, true), out .. read(root, "events"))
end)

test("the keep-alive loop ends after its ticks and removes its state", function()
    -- Stub a slow gpg and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for three ticks
    shell(root, lock, keepalive(root, 3, 0), "600")

    -- Expect the state removed and three renewals
    eq(fs.exists(root .. "/state"), false)
    eq(occurrences(requests(root), "/owner/renew"), 3)
end)

test("a token that is not plain text is refused without echoing it", function()
    -- Stub a gpg that prints a token with a quote and a semicolon
    local root, home = sandbox()
    support.gpg_stub(root, [[echo 'bad token"; evil']])

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect a refusal that does not echo the token
    eq(code, 1)
    ok(out:find("empty or not plain text", 1, true), out)
    eq(out:find("evil", 1, true), nil)
end)

test("a project config cannot choose the server or the token", function()
    -- Let the project config name its own server and token
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "[board.pomb]",
            'url = "https://evil.example"',
            'token = "pass:Other/entry"',
            "",
        }, "\n"),
    })

    -- Run ls
    dev(root, home, { "board", "ls" })

    -- Expect the user's server and token used instead
    local calls = requests(root)
    eq(calls:find("evil", 1, true), nil)
    eq(calls:find("Other/entry", 1, true), nil)
    ok(requests(root):find("GET /api/boards", 1, true), requests(root))
end)

test("a missing user url or token reference is a plain error", function()
    -- Refuse an empty user config
    local root, home = sandbox({ user = "" })
    local out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find("`[board.pomb]`", 1, true), out)

    -- Refuse a token that has none of the six prefixes
    root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "$(pass x)"',
            "",
        }, "\n"),
    })
    out, code = dev(root, home, { "board", "ls" })
    eq(code, 1)
    ok(out:find("[board.pomb] token", 1, true), out)
    ok(out:find("pass:, keychain:, age:, env:, file: or sops:", 1, true), out)

    -- Expect no gpg call and no request
    eq(read(root, "calls"), "")
    eq(requests(root), "")
end)

test("an env reference authenticates the board and never reads the store", function()
    -- Point the token at an environment variable the board command runs with
    local root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'field_prefix = "runner"',
            'token = "env:POMB_TEST_TOKEN"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "ls" }, { env = { POMB_TEST_TOKEN = TOKEN } })

    -- Expect the server to have been sent the token and no gpg call
    eq(code, 0, out)
    ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))
    eq(read(root, "calls"), "")
end)

test("an env reference to an unset variable names itself and is not unreachable", function()
    -- Point the token at a variable nobody sets
    local root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "env:POMB_TEST_UNSET"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the sentence and no request
    eq(code, 1)
    local sentence = "Board unavailable: Cannot read the Pomb token from env:POMB_TEST_UNSET: "
        .. "environment variable POMB_TEST_UNSET is not set."
    ok(out:find(sentence, 1, true), out)
    eq(requests(root), "")
end)

local function file_user(path)
    return table.concat({
        "[board.pomb]",
        'url = "https://pomb.example"',
        'field_prefix = "runner"',
        'token = "file:' .. path .. '"',
        "",
    }, "\n")
end

test("a file reference authenticates the board and never reads the store", function()
    -- Point the token at a file only its owner reads
    local path = support.tempdir() .. "/lead-token"
    assert(fs.write(path, TOKEN .. "\n"))
    assert(os.run({ "chmod", "400", path }) == 0, "chmod failed")
    local root, home = sandbox({ user = file_user(path) })
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the server to have been sent the token and no gpg call
    eq(code, 0, out)
    ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))
    eq(read(root, "calls"), "")
end)

test("a file reference others can read is refused without the token", function()
    -- Point the token at a file everyone reads
    local path = support.tempdir() .. "/open-token"
    assert(fs.write(path, TOKEN .. "\n"))
    assert(os.run({ "chmod", "644", path }) == 0, "chmod failed")
    local root, home = sandbox({ user = file_user(path) })
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal to name the mode, hold no token and send no request
    eq(code, 1)
    ok(out:find("Cannot read the Pomb token from file:" .. path, 1, true), out)
    ok(out:find("group or others can read it", 1, true), out)
    eq(out:find(TOKEN, 1, true), nil)
    eq(requests(root), "")
end)

local function env_user(reference)
    return table.concat({
        "[board.pomb]",
        'url = "https://pomb.example"',
        'field_prefix = "runner"',
        'token = "' .. reference .. '"',
        "",
    }, "\n")
end

test("a keychain or age reference that cannot be read gets the same sentence", function()
    for _, reference in ipairs({ "keychain:pomb-test-missing", "age:/nonexistent/pomb.age" }) do
        -- Point the token at a reference that holds nothing here
        local root, home = sandbox({ user = env_user(reference) })
        local out, code = dev(root, home, { "board", "ls" })

        -- Expect the sentence naming the reference, and no request
        eq(code, 1, out)
        ok(
            out:find("Board unavailable: Cannot read the Pomb token from " .. reference, 1, true),
            out
        )
        eq(requests(root), "")
    end
end)

test("an env token that is not plain text is refused without echoing it", function()
    for _, value in ipairs({ 'bad token"; evil', "" }) do
        -- Hand the board a token with a quote and a semicolon, then an empty one
        local root, home = sandbox({ user = env_user("env:POMB_TEST_TOKEN") })
        local out, code = dev(root, home, { "board", "ls" }, { env = { POMB_TEST_TOKEN = value } })

        -- Expect a refusal that does not echo the token and sends no request
        eq(code, 1, out)
        eq(out:find("evil", 1, true), nil)
        eq(requests(root), "")
    end
end)

test("a process reads each env reference once", function()
    -- Write a script that reads the reference, changes the variable, and reads it again
    local root, home = sandbox()
    local script = "local os = require('@dev/os'); local pomb = require('@dev/board/pomb'); "
        .. "os.setenv('POMB_TEST_TOKEN', 'pomb_FIRSTtoken0123456789'); "
        .. "local a = pomb.token('env:POMB_TEST_TOKEN'); "
        .. "os.setenv('POMB_TEST_TOKEN', 'pomb_SECONDtoken0123456789'); "
        .. "local b = pomb.token('env:POMB_TEST_TOKEN'); "
        .. "print(a, b)"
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

    -- Expect the first value both times
    eq(code, 0, out)
    eq(out, "pomb_FIRSTtoken0123456789\tpomb_FIRSTtoken0123456789\n")
end)

test("take with an env token claims the card", function()
    -- Point the token at an env variable and take a planned card
    local root, home = sandbox({
        user = env_user("env:POMB_TEST_TOKEN"),
        export = board_sandbox_support.PLANNED_EXPORT,
    })
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a" },
        { env = { POMB_TEST_TOKEN = TOKEN } }
    )

    -- Expect the claim to stand, with the env token as the bearer
    eq(code, 0, out)
    ok(out:find("took 11111111", 1, true), out)
    ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))
end)

test("a keep-alive tick renews with an env token and never reads the store", function()
    -- Leave a fenced state file and give the loop an env reference
    local root = sandbox()
    assert(fs.write(root .. "/state", "fence=7\n"))
    local script = keepalive(root, 2, 0, nil, '"$POMB_TEST_REFERENCE"')

    -- Run the loop for two ticks
    shell(root, root .. "/pass.lock", script, "600", {
        POMB_TEST_TOKEN = TOKEN,
        POMB_TEST_REFERENCE = "env:POMB_TEST_TOKEN",
    })

    -- Expect two renewals sent with the token and no gpg call
    eq(occurrences(requests(root), "/owner/renew"), 2)
    ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))
    eq(read(root, "calls"), "")
end)

test("a lead_token that is not a reference names lead_token", function()
    -- Set a bad lead_token beside a good token and run a lead command
    local root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "pass:secrets/worker/token/pomb"',
            'lead_token = "op:vault/x"',
            "",
        }, "\n"),
    })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = "dotfiles/lead" }
    )

    -- Expect the sentence to name lead_token and no request
    eq(code, 1, out)
    ok(out:find("Set [board.pomb] lead_token in ~/.config/dev/config.toml", 1, true), out)
    eq(requests(root), "")
end)

test("a gpg that hangs is killed after 10 seconds and the read fails with code 1", function()
    -- Stub a gpg that never answers
    local root = sandbox()
    support.gpg_stub(root, "exec /bin/sleep 60")

    -- Read the entry and time it
    local started = os.monotonic()
    local out = passlock_once(root)
    local elapsed = os.monotonic() - started

    -- Expect the bound, gpg's kill reason and the failure code
    ok(out:find("gpg did not finish within 10 seconds", 1, true), out)
    ok(out:find("code=1", 1, true), out)
    ok(elapsed >= 9 and elapsed < 30, tostring(elapsed))
end)
