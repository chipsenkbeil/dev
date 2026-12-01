--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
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

testing.test("the token is not in the environment pass is started with", function()
    local root, home = sandbox()
    dev(root, home, { "board", "ls" })
    testing.eq(read(root, "env"):find(TOKEN, 1, true), nil)
end)

testing.test("a locked store fails at once and no request is sent", function()
    local root, home = sandbox({ locked = true })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable: Pass is locked", 1, true), out)
    testing.eq(requests(root), "")
end)

local function pass_stub(root, lock)
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            'echo "start $$ held=$(flock -n "'
                .. lock
                .. '" true && echo 0 || echo 1)" >>"$ROOT/events"',
            "sleep 1",
            'echo "end $$" >>"$ROOT/events"',
            'echo "' .. TOKEN .. '"',
            "",
        }, "\n")
    )
end

testing.test("concurrent pass reads queue on one lock and none times out", function()
    -- Stub a slow pass that logs when it starts and ends
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Start three readers at once
    local cmd = BOARD .. "passlock Agents/x"
    local out = shell(root, lock, "(" .. cmd .. ") & (" .. cmd .. ") & (" .. cmd .. ") & wait")
    testing.eq(select(2, out:gsub(TOKEN, "")), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    testing.eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    testing.eq(occurrences(read(root, "events"), "held=1"), 3)
end)

local HOLD_THEN_KILL = "( flock 9; exec /bin/sleep 20 ) 9>%s & holder=$!; /bin/sleep 0.5; "
    .. "kill $holder; wait $holder 2>/dev/null; "

testing.test("readers queued after a killed holder never overlap", function()
    -- Stub a slow pass that logs when it starts and ends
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
    testing.eq(occurrences(out, TOKEN), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    testing.eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    testing.eq(occurrences(read(root, "events"), "held=1"), 3)
end)

testing.test("a lock held by a live process times out with 124", function()
    -- Stub a slow pass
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
    testing.ok(out:find("code=124", 1, true), out)
    testing.eq(out:find(TOKEN, 1, true), nil)
end)

testing.test("a process reads each pass entry once", function()
    -- Write a script that reads the same token twice
    local root, home = sandbox()
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local a = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "local b = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "print(a == b and a ~= nil)"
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

    -- Expect one pass call
    testing.eq(code, 0, out)
    testing.eq(out, "true\n")
    testing.eq(select(2, read(root, "calls"):gsub("pass show", "")), 1)
end)

local function passlock_once(root, entry)
    return shell(
        root,
        root .. "/pass.lock",
        BOARD .. "passlock " .. (entry or "Agents/x") .. "; echo code=$?"
    )
end

testing.test("a pass read is stored in the Keychain and the next read skips pass", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read once and expect the token stored
    local out = passlock_once(root)
    testing.eq(out, TOKEN .. "\ncode=0\n")
    testing.eq(read(root, "kc"), TOKEN .. "\n")

    -- Read again and expect the Keychain to answer without pass
    out = passlock_once(root)
    testing.eq(out, TOKEN .. "\nkeychain\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("the token is in no argument list handed to security", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read the token twice
    passlock_once(root)
    passlock_once(root)

    -- Expect the calls to security to hold no token
    local seen = read(root, "seccalls")
    testing.ok(seen:find("security -i", 1, true), seen)
    testing.eq(seen:find(TOKEN, 1, true), nil)
end)

testing.test("each pass entry has its own Keychain item", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read one entry, empty the Keychain and read another
    passlock_once(root, "Agents/x")
    assert(fs.remove(root .. "/kc"))
    passlock_once(root, "Agents/y")

    -- Expect an item put under each entry's own name
    local seen = read(root, "seccalls")
    testing.ok(seen:find("put dev-pomb-token:Agents/x\n", 1, true), seen)
    testing.ok(seen:find("put dev-pomb-token:Agents/y\n", 1, true), seen)
    testing.ok(seen:find(" -s dev-pomb-token:Agents/y -w\n", 1, true), seen)
end)

testing.test("a failing Keychain falls back to pass and never fails the read", function()
    local root = sandbox()
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            "exit 1",
            "",
        }, "\n")
    )
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 2)
end)

testing.test("a Keychain item that is not plain text is ignored", function()
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", "bad token; evil\n"))
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("a read that finds the Keychain filled after the lock releases the lock", function()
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
    testing.eq(passlock_once(root), TOKEN .. "\nkeychain\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 0)

    -- Expect the lock released
    testing.eq(
        shell(root, root .. "/pass.lock", "flock -n $DEV_PASS_LOCK true; echo code=$?"),
        "code=0\n"
    )
end)

testing.test(
    "dropping an item that is already gone succeeds and a failing delete does not",
    function()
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
        testing.eq(shell(root, root .. "/pass.lock", drop), "code=0\n")

        -- Drop with a delete that fails
        with_security(
            root,
            table.concat({
                "#!/bin/sh",
                "exit 1",
                "",
            }, "\n")
        )
        testing.eq(shell(root, root .. "/pass.lock", drop), "code=1\n")
    end
)

testing.test("a refused pass read stores nothing", function()
    local root = sandbox({ locked = true })
    with_security(root)
    testing.ok(passlock_once(root):find("code=1", 1, true))
    testing.eq(fs.read(root .. "/kc"), nil)
end)

testing.test("a cached token Pomb refuses is dropped and read again from pass once", function()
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
    testing.eq(code, 0, out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
    testing.ok(
        read(root, "seccalls"):find("delete-generic-password", 1, true),
        read(root, "seccalls")
    )
    testing.eq(read(root, "kc"), TOKEN .. "\n")
end)

testing.test("a cached token Pomb refuses stays reported when the delete fails", function()
    -- Cache an old token that the server refuses and make the delete fail
    local root, home = sandbox()
    with_security(root, SECURITY:gsub('rm %-f "%$ROOT/kc"', "exit 1", 1))
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and no pass read
    testing.eq(code, 1)
    testing.ok(out:find("Pomb answered 401", 1, true), out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
end)

testing.test("a token read fresh from pass that Pomb refuses is not retried", function()
    -- Make the server refuse every token
    local root, home = sandbox()
    with_security(root)
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and one pass read
    testing.eq(code, 1)
    testing.ok(out:find("Pomb answered 401", 1, true), out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("the keep-alive loop drops a refused cached token", function()
    -- Cache an old token that the server refuses
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    assert(fs.write(root .. "/state", "fence=7\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run the loop for three ticks
    shell(root, root .. "/pass.lock", keepalive(root, 3, 0), "600")

    -- Expect the cached token dropped and one fresh pass read
    testing.ok(
        read(root, "seccalls"):find("delete-generic-password", 1, true),
        read(root, "seccalls")
    )
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("the keep-alive loop leaves no sleep running after a TERM", function()
    -- Stub a sleep that records its pid and runs long
    local root = sandbox()
    executable(
        root .. "/bin/sleep",
        table.concat({
            "#!/bin/sh",
            'echo $$ >"$ROOT/sleeper"',
            "exec " .. dev_os.which("sleep") .. " 30",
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
            .. dev_os.which("sleep")
            .. " 0.1; done; "
            .. "kill $loop; wait $loop 2>/dev/null; "
            .. dev_os.which("sleep")
            .. ' 0.5; sleeper=$(cat "$ROOT/sleeper"); '
            .. 'if kill -0 "$sleeper" 2>/dev/null; then echo SLEEP_ALIVE; kill "$sleeper"; fi'
    )

    -- Expect the sleep gone
    testing.ok(not out:find("SLEEP_ALIVE", 1, true), out)
    testing.ok(fs.exists(root .. "/sleeper"), "the loop never started its sleep")
end)

testing.test("the keep-alive loop reads the token under the same lock", function()
    -- Stub a slow pass and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for one tick
    local out = shell(root, lock, keepalive(root, 1, 0), "600")

    -- Expect the read to hold the lock
    testing.ok(read(root, "events"):find("held=1", 1, true), out .. read(root, "events"))
end)

testing.test("the keep-alive loop ends after its ticks and removes its state", function()
    -- Stub a slow pass and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for three ticks
    shell(root, lock, keepalive(root, 3, 0), "600")

    -- Expect the state removed and three renewals
    testing.eq(fs.exists(root .. "/state"), false)
    testing.eq(occurrences(requests(root), "/owner/renew"), 3)
end)

testing.test("a token that is not plain text is refused without echoing it", function()
    -- Stub a pass that prints a token with a quote and a semicolon
    local root, home = sandbox()
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            [[echo 'bad token"; evil']],
            "",
        }, "\n")
    )

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect a refusal that does not echo the token
    testing.eq(code, 1)
    testing.ok(out:find("empty or not plain text", 1, true), out)
    testing.eq(out:find("evil", 1, true), nil)
end)

testing.test("a project config cannot choose the server or the token", function()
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
    testing.eq(calls:find("evil", 1, true), nil)
    testing.eq(calls:find("Other/entry", 1, true), nil)
    testing.ok(requests(root):find("GET /api/boards", 1, true), requests(root))
end)

testing.test("a missing user url or token reference is a plain error", function()
    -- Refuse an empty user config
    local root, home = sandbox({ user = "" })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("`[board.pomb]`", 1, true), out)

    -- Refuse a token that is not a pass reference
    root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "$(pass x)"',
            "",
        }, "\n"),
    })
    out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("pass:<entry>", 1, true), out)

    -- Expect no pass call and no request
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)
