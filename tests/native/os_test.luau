--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local failures = 0

local EXIT_NOT_FOUND = 127
local EXIT_NOT_EXECUTABLE = 126
local EXIT_TIMEOUT = 124
local EXIT_TERM = 143
local EXIT_INT = 130
local EXIT_HUP = 129
local EXIT_PIPE = 141
local POLLS = 100
local SHORT_POLLS = 20
local POLL_SECONDS = 0.1
local MEGABYTE = 1000000

local function check(name, body)
    local ok, err = pcall(body)
    if ok then
        print("ok   " .. name)
    else
        failures += 1
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end

local WINDOWS = os.name() == "Windows"
local SHELL = "it needs sh and the unix tools"

local function unix_only(name, reason, body)
    if WINDOWS then
        print("skip " .. name .. ": " .. reason)
        return
    end
    check(name, body)
end

local function same(actual, expected)
    if actual ~= expected then
        error(string.format("expected %s, got %s", tostring(expected), tostring(actual)), 2)
    end
end

local function holds(text, part)
    if not tostring(text):find(part, 1, true) then
        error(string.format("expected %q inside %q", part, tostring(text)), 2)
    end
end

local function scratch()
    local dir = os.capture({ "mktemp", "-d" })
    return (dir:gsub("\n$", ""))
end

local function wait_for(path, text)
    for _ = 1, POLLS do
        local content = os.capture({ "cat", path }, { stderr = "null" })
        if content:find(text, 1, true) then
            return content
        end
        os.nap(POLL_SECONDS)
    end
    error("timed out waiting for " .. text .. " in " .. path)
end

unix_only("argv words with spaces and quotes reach the child unchanged", SHELL, function()
    local hostile = "a b;$(id)'\"`\\ -x"
    local out, code = os.capture({ "printf", "%s", hostile })
    same(out, hostile)
    same(code, 0)
end)

unix_only("capture keeps stdout and the status apart from stderr", SHELL, function()
    local out, code = os.capture(
        { "sh", "-c", "echo out; echo err >&2; exit 3" },
        { stderr = "null" }
    )
    same(out, "out\n")
    same(code, 3)
    out = os.capture({ "sh", "-c", "echo out; echo err >&2" }, { stderr = "stdout" })
    same(out, "out\nerr\n")
end)

unix_only("capture_input sends the input through a pipe", SHELL, function()
    local out, code = os.capture_input({ "cat" }, "secret\n")
    same(out, "secret\n")
    same(code, 0)
    same((pcall(os.capture_input, { "cat" }, "x", { stdout = "null" })), false)
end)

unix_only("run returns the exit status and 128 plus the signal", SHELL, function()
    same(os.run({ "sh", "-c", "exit 7" }), 7)
    same(os.run({ "sh", "-c", "kill -TERM $$" }), EXIT_TERM)
end)

unix_only("env, unset and defaults reach the child", SHELL, function()
    os.defaults.env.DEV_TEST_DEFAULT = "low"
    local out = os.capture(
        { "sh", "-c", 'printf %s "$DEV_TEST_DEFAULT"' },
        { env = { DEV_TEST_DEFAULT = "high" } }
    )
    same(out, "high")
    out = os.capture(
        { "sh", "-c", 'printf %s "${DEV_TEST_DEFAULT-gone}"' },
        { unset = { "DEV_TEST_DEFAULT" } }
    )
    same(out, "gone")
    os.defaults.env.DEV_TEST_DEFAULT = nil
end)

check("run refuses an env name that is not a variable name", function()
    same((pcall(os.run, { runtime.exe }, { env = { ["BAD-NAME"] = "x" } })), false)
end)

check("run and capture the dev binary itself and return its status", function()
    local out, code = os.capture({ runtime.exe, "--version" })
    holds(out, "dev ")
    same(code, 0)
    same(os.run({ runtime.exe, "--version" }), 0)
end)

check("setenv sets and unsets for dev", function()
    os.setenv("DEV_TEST_SETENV", "a b")
    same(os.getenv("DEV_TEST_SETENV"), "a b")
    same(os.vars().DEV_TEST_SETENV, "a b")
    os.setenv("DEV_TEST_SETENV", nil)
    same(os.getenv("DEV_TEST_SETENV"), nil)
end)

unix_only("setenv reaches a child", SHELL, function()
    os.setenv("DEV_TEST_SETENV", "a b")
    same(os.capture({ "sh", "-c", 'printf %s "$DEV_TEST_SETENV"' }), "a b")
    os.setenv("DEV_TEST_SETENV", nil)
end)

unix_only("cwd and stdout paths resolve as the old shell line did", SHELL, function()
    local dir = scratch()
    local log = dir .. "/log"
    os.run({ "sh", "-c", "pwd; echo more" }, { cwd = dir, stdout = log })
    os.run({ "sh", "-c", "echo again" }, { cwd = dir, stdout = log })
    local content = os.capture({ "cat", log })
    holds(content, "more\nagain\n")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("a missing binary gives 127 and a directory gives 126", SHELL, function()
    same(os.run({ "/no/such/program" }), EXIT_NOT_FOUND)
    same(os.run({ "/" }), EXIT_NOT_EXECUTABLE)
    local out, code = os.capture({ "no-such-program-anywhere" })
    same(out, "")
    same(code, EXIT_NOT_FOUND)
    local proc, reason = os.spawn({ "/no/such/program" })
    same(proc, nil)
    holds(reason, "/no/such/program")
    local ok, message = os.exec({ "/no/such/program" })
    same(ok, nil)
    holds(message, "No such file")
end)

unix_only("capture_timed collects output, input and the status", SHELL, function()
    local out, code = os.capture_timed(
        { "sh", "-c", "cat; echo out; exit 3" },
        10,
        { input = "in\n" }
    )
    same(out, "in\nout\n")
    same(code, 3)
    out = os.capture_timed({ "sh", "-c", "echo out; echo err >&2" }, 10, { merge = true })
    same(out, "out\nerr\n")
end)

unix_only("capture_timed hands output to on_text as it arrives", SHELL, function()
    local chunks = {}
    local out = os.capture_timed({ "sh", "-c", "echo first; sleep 1; echo second" }, 30, {
        on_text = function(text)
            table.insert(chunks, text)
        end,
    })
    same(table.concat(chunks), out)
    same(out, "first\nsecond\n")
    same(#chunks >= 2, true)
end)

unix_only("a timed run kills a grandchild and returns 124", SHELL, function()
    local unique = 1000000 + os.getpid()
    local out, code = os.capture_timed({
        "sh",
        "-c",
        ("echo before; sleep %d >/dev/null 2>&1 & sleep %d >/dev/null 2>&1; wait"):format(
            unique,
            unique + 1
        ),
    }, 1, { merge = true })
    same(code, EXIT_TIMEOUT)
    same(out, "before\n")
    local left = ""
    for _ = 1, SHORT_POLLS do
        left = os.capture(
            { "pgrep", "-f", ("^sleep (%d|%d)$"):format(unique, unique + 1) },
            { stderr = "null" }
        )
        if left == "" then
            break
        end
        os.nap(POLL_SECONDS)
    end
    same(left, "")
end)

unix_only("capture_timed and capture hide or redirect stderr", SHELL, function()
    local out = os.capture_timed(
        { "sh", "-c", "echo out; echo err >&2" },
        10,
        { stderr = "null" }
    )
    same(out, "out\n")
    out = os.capture({ "sh", "-c", "echo out; echo err >&2" }, { stderr = "inherit" })
    same(out, "out\n")
end)

unix_only("reap kills what a finished command left running", SHELL, function()
    local unique = 2000000 + os.getpid()
    local out, code = os.capture_timed(
        { "sh", "-c", ("sleep %d >/dev/null 2>&1 & echo done"):format(unique) },
        10,
        { reap = true }
    )
    same(code, 0)
    same(out, "done\n")
    local left = ""
    for _ = 1, SHORT_POLLS do
        left = os.capture({ "pgrep", "-f", ("^sleep %d$"):format(unique) }, { stderr = "null" })
        if left == "" then
            break
        end
        os.nap(POLL_SECONDS)
    end
    same(left, "")
end)

unix_only("a timed run with no limit completes, and a signal death reports 124", SHELL, function()
    local out, code = os.capture_timed({ "sh", "-c", "sleep 1; echo late" }, 0)
    same(out, "late\n")
    same(code, 0)
    local _, killed = os.capture_timed({ "sh", "-c", "exec kill -TERM $$" }, 10)
    same(killed, EXIT_TIMEOUT)
end)

unix_only("spawn waits, kills the group and reports status", SHELL, function()
    local proc = assert(os.spawn({ "sh", "-c", "sleep 30" }))
    same(type(proc.pid), "number")
    same(proc:wait(0.2), nil)
    same(proc:kill("TERM"), true)
    same(proc:wait(5), EXIT_TERM)
    local quick = assert(os.spawn({ "sh", "-c", "exit 4" }, { stdout = "null" }))
    same(quick:wait(5), 4)
end)

unix_only("a command killed by a signal runs its cleanup, exits 128 plus it", SHELL, function()
    local dir = scratch()
    for _, case in ipairs({ { "TERM", EXIT_TERM }, { "INT", EXIT_INT }, { "HUP", EXIT_HUP } }) do
        local log = dir .. "/" .. case[1]
        local proc = assert(
            os.spawn({ runtime.exe, "-l", here .. "/fixtures/wait.luau" }, { stdout = log })
        )
        wait_for(log, "ready")
        proc:kill(case[1])
        same(proc:wait(10), case[2])
        same(os.capture({ "cat", log }), "ready\ncleanup\n")
    end
    os.run({ "rm", "-rf", "--", dir })
end)

-- The child signals dev as it starts, so its SIGINT lands before or after dev makes the child
-- the foreground, and either way the child sees it once
unix_only("a SIGINT at the spawn and one after it each reach the child once", SHELL, function()
    for _, at_spawn in ipairs({ true, false }) do
        local dir = scratch()
        local log = dir .. "/log"
        local env = { DEV_TEST_LOG = log }
        if at_spawn then
            env.DEV_TEST_SELF = "1"
        end
        local proc = assert(
            os.spawn(
                { runtime.exe, "-l", here .. "/fixtures/count.luau" },
                { stdout = "null", env = env }
            )
        )
        wait_for(log, "ready")
        if not at_spawn then
            same(os.run({ "kill", "-INT", tostring(proc.pid) }), 0)
        end
        same(proc:wait(10), EXIT_INT)
        same(os.capture({ "cat", log }), "ready\nint 1\ncount 1\n")
        os.run({ "rm", "-rf", "--", dir })
    end
end)

unix_only("capture keeps a megabyte on stdout and on stderr when they merge", SHELL, function()
    local out, code = os.capture({
        "sh",
        "-c",
        ("head -c %d /dev/zero; head -c %d /dev/zero >&2"):format(MEGABYTE, MEGABYTE),
    }, { stderr = "stdout" })
    same(#out, 2 * MEGABYTE)
    same(code, 0)
end)

unix_only("capture_input passes a large input through to a large output", SHELL, function()
    local input = ("x"):rep(MEGABYTE)
    local out, code = os.capture_input({ "cat" }, input)
    same(#out, MEGABYTE)
    same(code, 0)
end)

unix_only("capture_timed and spawn see the environment overlay", SHELL, function()
    os.setenv("DEV_TEST_OVERLAY", "seen")
    same(os.capture_timed({ "sh", "-c", "echo $DEV_TEST_OVERLAY" }, 10), "seen\n")
    local dir = scratch()
    local proc =
        assert(os.spawn({ "sh", "-c", "echo $DEV_TEST_OVERLAY" }, { stdout = dir .. "/out" }))
    same(proc:wait(5), 0)
    same(os.capture({ "cat", dir .. "/out" }), "seen\n")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("a signal during capture_timed raises the interrupt, ends the group", SHELL, function()
    local dir = scratch()
    local unique = 3000000 + os.getpid()
    local log = dir .. "/log"
    local proc = assert(os.spawn({ runtime.exe, "-l", here .. "/fixtures/timed.luau" }, {
        stdout = log,
        env = { DEV_TEST_UNIQUE = tostring(unique) },
    }))
    wait_for(log, "ready")
    local pattern = ("^sleep (%d|%d)$"):format(unique, unique + 1)
    for _ = 1, POLLS do
        if os.capture({ "pgrep", "-f", pattern }, { stderr = "null" }) ~= "" then
            break
        end
        os.nap(POLL_SECONDS)
    end
    proc:kill("TERM")
    same(proc:wait(10), EXIT_TERM)
    same(os.capture({ "cat", log }), "ready\n")
    local left = "x"
    for _ = 1, SHORT_POLLS do
        left = os.capture({ "pgrep", "-f", pattern }, { stderr = "null" })
        if left == "" then
            break
        end
        os.nap(POLL_SECONDS)
    end
    same(left, "")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("a closed pipe ends dev quietly", SHELL, function()
    local line = ("%q -l %q | head -n 1"):format(runtime.exe, here .. "/fixtures/flood.luau")
    local out, code = os.capture({ "sh", "-c", line }, { stderr = "stdout" })
    same(out, "1\n")
    same(code, 0)
end)

unix_only("pipe feeds from's stdout into to's stdin, returns both exit codes", SHELL, function()
    local dir = scratch()
    local from_code, to_code = os.pipe(
        { "sh", "-c", "printf hello; exit 4" },
        { "sh", "-c", 'cat > "$1"; exit 3', "sh", dir .. "/got" }
    )
    same(from_code, 4)
    same(to_code, 3)
    same(os.capture({ "cat", dir .. "/got" }), "hello")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("pipe moves more bytes than one chunk across unchanged and in order", SHELL, function()
    local dir = scratch()
    local from_code, to_code = os.pipe(
        { "seq", "1", "60000" },
        { "sh", "-c", 'cat > "$1"', "sh", dir .. "/got" }
    )
    same(from_code, 0)
    same(to_code, 0)
    local want = os.capture({ "sh", "-c", "seq 1 60000 | cksum" }):match("^(%d+ %d+)")
    local got = os.capture({ "cksum", dir .. "/got" }):match("^(%d+ %d+)")
    same(got, want)
    same(want:match(" (%d+)$"), "348894")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("pipe closes the pipe when to exits early and waits for both", SHELL, function()
    local from_code, to_code = os.pipe({ "yes" }, { "sh", "-c", "exit 5" })
    same(from_code, EXIT_PIPE)
    same(to_code, 5)
end)

unix_only("pipe applies env, cwd and stderr to both commands", SHELL, function()
    local dir = scratch()
    local from_code, to_code = os.pipe(
        { "sh", "-c", 'printf "%s:%s" "$DEV_TEST_PIPE" "$(pwd -P)"; echo from >&2' },
        {
            "sh",
            "-c",
            'cat > "$1/got"; printf "%s:%s" "$DEV_TEST_PIPE" "$(pwd -P)" > "$1/env"; echo to >&2',
            "sh",
            dir,
        },
        { env = { DEV_TEST_PIPE = "set" }, cwd = "/", stderr = dir .. "/err" }
    )
    same(from_code, 0)
    same(to_code, 0)
    same(os.capture({ "cat", dir .. "/got" }), "set:/")
    same(os.capture({ "cat", dir .. "/env" }), "set:/")
    local err = os.capture({ "cat", dir .. "/err" })
    holds(err, "from\n")
    holds(err, "to\n")
    os.run({ "rm", "-rf", "--", dir })
end)

unix_only("pipe runs the other command when one cannot start", SHELL, function()
    local dir = scratch()
    local from_code, to_code = os.pipe(
        { "no-such-program-anywhere" },
        { "sh", "-c", 'cat > "$1"', "sh", dir .. "/got" }
    )
    same(from_code, EXIT_NOT_FOUND)
    same(to_code, 0)
    same(os.capture({ "cat", dir .. "/got" }), "")
    from_code, to_code = os.pipe({ "true" }, { "no-such-program-anywhere" })
    same(from_code, 0)
    same(to_code, EXIT_NOT_FOUND)
    os.run({ "rm", "-rf", "--", dir })
end)

check("pipe refuses a bad option or word and says why", function()
    local function refuses(part, from, to, opts)
        local ok, err = pcall(os.pipe, from, to, opts)
        same(ok, false)
        holds(err, part)
    end
    refuses("neither stdin nor stdout", { "true" }, { "true" }, { stdout = "null" })
    refuses("neither stdin nor stdout", { "true" }, { "true" }, { stdin = "null" })
    refuses("progress handle", { "true" }, { "true" }, { progress = {} })
    refuses("only stderr can merge", { "true" }, { "true" }, { stderr = "stderr" })
    refuses("non-empty argv", {}, { "true" })
    refuses("NUL byte", { "true" }, { "a\0b" })
end)

check("quote and command stay pure helpers", function()
    same(os.quote("it's"), "'it'\\''s'")
    same(os.command({ "a b", "c" }), "'a b' 'c'")
    same((pcall(os.quote, "a\0b")), false)
    same((pcall(os.command, {})), false)
end)

check("kind_of, name, arch, which, isatty and random_bytes", function()
    same(os.kind_of(0x81A4), "file")
    same(os.kind_of(0x41ED), "dir")
    same(os.kind_of(0xA1FF), "link")
    same(os.kind_of(0x1000), "other")
    local name = os.name()
    same(name == "Darwin" or name == "Linux" or name == "Windows" or name == "freebsd", true)
    same(type(os.arch()), "string")
    same(os.which("no-such-program-anywhere"), nil)
    same(os.isatty(7), false)
    same(#assert(os.random_bytes(16)), 16)
    same(os.monotonic() >= 0, true)
end)

unix_only("which finds sh by an absolute path", SHELL, function()
    same(os.which("sh"):sub(1, 1), "/")
end)

if failures > 0 then
    print(failures .. " failed")
    os.exit(1)
end
