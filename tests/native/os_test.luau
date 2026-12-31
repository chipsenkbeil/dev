--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local failures = 0

local EXIT_NOT_FOUND = 127
local EXIT_NOT_EXECUTABLE = 126
local EXIT_TIMEOUT = 124
local EXIT_TERM = 143
local EXIT_KILL = 137
local EXIT_INT = 130
local EXIT_HUP = 129
local EXIT_PIPE = 141
local POLLS = 100
local SHORT_POLLS = 20
local POLL_SECONDS = 0.1
local MEGABYTE = 1000000
local PIPE_STOP_SECONDS = 10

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
local SIGNALS = "it needs POSIX signals and the 128 plus signal exit status"
local GROUPS = "it needs sh, sleep, pgrep and POSIX process groups"
local STATUSES = "it needs the unix 126 status for a directory and its errno text"
local CLOSED = "it needs yes and the 141 status of a closed pipe"
local HEAD = "it needs a shell pipeline into head"

local CHILD = here .. "/fixtures/child.luau"

local function child(...)
    return { runtime.exe, "-l", CHILD, ... }
end

local function rooted(...)
    return { runtime.exe, "-l", assert(fs.realpath(CHILD)), ... }
end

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
    return assert(fs.mktemp({ dir = true }))
end

local function discard(dir)
    fs.remove(dir, { recursive = true })
end

local function wait_for(path, text)
    for _ = 1, POLLS do
        local content = fs.read(path) or ""
        if content:find(text, 1, true) then
            return content
        end
        os.nap(POLL_SECONDS)
    end
    error("timed out waiting for " .. text .. " in " .. path)
end

check("argv words with spaces and quotes reach the child unchanged", function()
    local hostile = "a b;$(id)'\"`\\ -x"
    local out, code = os.capture(child("emit", hostile, "0"))
    same(out, hostile)
    same(code, 0)
end)

check("capture keeps stdout and the status apart from stderr", function()
    local out, code = os.capture(child("split", "3"), { stderr = "null" })
    same(out, "out\n")
    same(code, 3)
    out = os.capture(child("split", "0"), { stderr = "stdout" })
    same(out, "out\nerr\n")
end)

check("capture_input sends the input through a pipe", function()
    local out, code = os.capture_input(child("cat", "0"), "secret\n")
    same(out, "secret\n")
    same(code, 0)
    same((pcall(os.capture_input, child("cat", "0"), "x", { stdout = "null" })), false)
end)

check("run returns the exit status", function()
    same(os.run(child("emit", "", "7")), 7)
end)

unix_only("run returns 128 plus the signal", SIGNALS, function()
    same(os.run({ "sh", "-c", "kill -TERM $$" }), EXIT_TERM)
end)

check("env, unset and defaults reach the child", function()
    os.defaults.env.DEV_TEST_DEFAULT = "low"
    local out = os.capture(child("env", "DEV_TEST_DEFAULT"), {
        env = { DEV_TEST_DEFAULT = "high" },
    })
    same(out, "high")
    out = os.capture(child("env", "DEV_TEST_DEFAULT"), { unset = { "DEV_TEST_DEFAULT" } })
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

check("setenv reaches a child", function()
    os.setenv("DEV_TEST_SETENV", "a b")
    same(os.capture(child("env", "DEV_TEST_SETENV")), "a b")
    os.setenv("DEV_TEST_SETENV", nil)
end)

check("cwd and stdout paths resolve in the folder the child runs in", function()
    local dir = scratch()
    local log = dir .. "/log"
    same(os.run(rooted("emit", "more\n", "0"), { cwd = dir, stdout = log }), 0)
    same(os.run(rooted("emit", "again\n", "0"), { cwd = dir, stdout = log }), 0)
    same(fs.read(log), "more\nagain\n")
    same(os.run(rooted("touch", "here"), { cwd = dir }), 0)
    same(fs.is_file(dir .. "/here"), true)
    discard(dir)
end)

check("a missing binary gives 127", function()
    same(os.run({ "no-such-program-anywhere" }), EXIT_NOT_FOUND)
    local out, code = os.capture({ "no-such-program-anywhere" })
    same(out, "")
    same(code, EXIT_NOT_FOUND)
    local proc, reason = os.spawn({ "no-such-program-anywhere" })
    same(proc, nil)
    holds(reason, "no-such-program-anywhere")
end)

unix_only("a directory gives 126 and exec says no such file", STATUSES, function()
    same(os.run({ "/" }), EXIT_NOT_EXECUTABLE)
    local ok, message = os.exec({ "/no/such/program" })
    same(ok, nil)
    holds(message, "No such file")
end)

check("capture_timed collects output, input and the status", function()
    local out, code = os.capture_timed(child("cat", "3", "out\n"), 10, { input = "in\n" })
    same(out, "in\nout\n")
    same(code, 3)
    out = os.capture_timed(child("split", "0"), 10, { merge = true })
    same(out, "out\nerr\n")
end)

check("capture_timed hands output to on_text as it arrives", function()
    local chunks = {}
    local out = os.capture_timed(child("slow"), 30, {
        on_text = function(text: string)
            table.insert(chunks, text)
        end,
    })
    same(table.concat(chunks), out)
    same(out, "first\nsecond\n")
    same(#chunks >= 2, true)
end)

check("a timed run returns 124 when the child outlives the limit", function()
    local out, code = os.capture_timed(child("hang", "before\n"), 3, { merge = true })
    same(code, EXIT_TIMEOUT)
    same(out, "before\n")
end)

unix_only("a timed run kills a grandchild and returns 124", GROUPS, function()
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

check("capture_timed and capture hide or redirect stderr", function()
    local out = os.capture_timed(child("split", "0"), 10, { stderr = "null" })
    same(out, "out\n")
    out = os.capture(child("split", "0"), { stderr = "inherit" })
    same(out, "out\n")
end)

unix_only("reap kills what a finished command left running", GROUPS, function()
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

check("a timed run with no limit completes", function()
    local out, code = os.capture_timed(child("late"), 0)
    same(out, "late\n")
    same(code, 0)
end)

unix_only("a signal death of a timed run reports 124", SIGNALS, function()
    local _, killed = os.capture_timed({ "sh", "-c", "exec kill -TERM $$" }, 10)
    same(killed, EXIT_TIMEOUT)
end)

check("spawn waits, kills and reports status", function()
    local proc = assert(os.spawn(child("hang", ""), { stdout = "null" }))
    same(type(proc.pid), "number")
    same(proc:wait(0.2), nil)
    same(proc:kill("TERM"), true)
    same(type(proc:wait(5)), "number")
    local quick = assert(os.spawn(child("emit", "", "4"), { stdout = "null" }))
    same(quick:wait(5), 4)
end)

unix_only("a spawned command killed by TERM exits 128 plus the signal", SIGNALS, function()
    local proc = assert(os.spawn(child("hang", ""), { stdout = "null" }))
    same(proc:kill("TERM"), true)
    same(proc:wait(5), EXIT_TERM)
end)

unix_only("a command killed by a signal runs its cleanup, exits 128 plus it", SIGNALS, function()
    local dir = scratch()
    for _, case in ipairs({ { "TERM", EXIT_TERM }, { "INT", EXIT_INT }, { "HUP", EXIT_HUP } }) do
        local log = dir .. "/" .. case[1]
        local proc = assert(
            os.spawn({ runtime.exe, "-l", here .. "/fixtures/wait.luau" }, { stdout = log })
        )
        wait_for(log, "ready")
        proc:kill(case[1])
        same(proc:wait(10), case[2])
        same(fs.read(log), "ready\ncleanup\n")
    end
    discard(dir)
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
        local code = proc:wait(10)
        local seen = fs.read(log)
        if code ~= EXIT_INT or seen ~= "ready\nint 1\ncount 1\n" then
            proc:kill("KILL")
            local when = if at_spawn then "at the spawn" else "after it"
            local log_text = string.format("%q", tostring(seen))
            error(`SIGINT {when}: expected {EXIT_INT}, got {code}, child log {log_text}`)
        end
        discard(dir)
    end
end)

check("capture keeps a megabyte on stdout and on stderr when they merge", function()
    local out, code = os.capture(child("flood"), { stderr = "stdout" })
    same(#out, 2 * MEGABYTE)
    same(code, 0)
end)

check("capture_input passes a large input through to a large output", function()
    local input = ("x"):rep(MEGABYTE)
    local out, code = os.capture_input(child("cat", "0"), input)
    same(#out, MEGABYTE)
    same(code, 0)
end)

check("capture_timed and spawn see the environment overlay", function()
    os.setenv("DEV_TEST_OVERLAY", "seen")
    same(os.capture_timed(child("env", "DEV_TEST_OVERLAY"), 10), "seen")
    local dir = scratch()
    local proc = assert(os.spawn(child("env", "DEV_TEST_OVERLAY"), { stdout = dir .. "/out" }))
    same(proc:wait(5), 0)
    same(fs.read(dir .. "/out"), "seen")
    discard(dir)
    os.setenv("DEV_TEST_OVERLAY", nil)
end)

unix_only("a signal during capture_timed raises the interrupt, ends the group", GROUPS, function()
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
    same(fs.read(log), "ready\n")
    local left = "x"
    for _ = 1, SHORT_POLLS do
        left = os.capture({ "pgrep", "-f", pattern }, { stderr = "null" })
        if left == "" then
            break
        end
        os.nap(POLL_SECONDS)
    end
    same(left, "")
    discard(dir)
end)

unix_only("a closed pipe ends dev quietly", HEAD, function()
    local line = ("%q -l %q | head -n 1"):format(runtime.exe, here .. "/fixtures/flood.luau")
    local out, code = os.capture({ "sh", "-c", line }, { stderr = "stdout" })
    same(out, "1\n")
    same(code, 0)
end)

check("pipe feeds from's stdout into to's stdin, returns both exit codes", function()
    local dir = scratch()
    local from_code, to_code =
        os.pipe(child("emit", "hello", "4"), child("sink", dir .. "/got", "3"))
    same(from_code, 4)
    same(to_code, 3)
    same(fs.read(dir .. "/got"), "hello")
    discard(dir)
end)

check("pipe moves more bytes than one chunk across unchanged and in order", function()
    local dir = scratch()
    local count = 60000
    local from_code, to_code =
        os.pipe(child("lines", tostring(count)), child("sink", dir .. "/got", "0"))
    same(from_code, 0)
    same(to_code, 0)
    local parts = {}
    for number = 1, count do
        table.insert(parts, tostring(number))
    end
    table.insert(parts, "")
    local want = table.concat(parts, "\n")
    local got = fs.read(dir .. "/got")
    same(#got, 348894)
    same(got == want, true)
    discard(dir)
end)

unix_only("pipe closes the pipe when to exits early and waits for both", CLOSED, function()
    local from_code, to_code = os.pipe({ "yes" }, { "sh", "-c", "exit 5" })
    same(from_code, EXIT_PIPE)
    same(to_code, 5)
end)

check("pipe applies env, cwd and stderr to both commands", function()
    local dir = scratch()
    local from_code, to_code = os.pipe(
        rooted("envout", "DEV_TEST_PIPE"),
        rooted("sinkenv", "got", "DEV_TEST_PIPE"),
        { env = { DEV_TEST_PIPE = "set" }, cwd = dir, stderr = dir .. "/err" }
    )
    same(from_code, 0)
    same(to_code, 0)
    same(fs.read(dir .. "/got"), "set:set")
    same(fs.is_file(dir .. "/from"), true)
    local err = fs.read(dir .. "/err")
    holds(err, "from\n")
    holds(err, "to\n")
    discard(dir)
end)

check("pipe runs the other command when one cannot start", function()
    local dir = scratch()
    local from_code, to_code =
        os.pipe({ "no-such-program-anywhere" }, child("sink", dir .. "/got", "0"))
    same(from_code, EXIT_NOT_FOUND)
    same(to_code, 0)
    same(fs.read(dir .. "/got"), "")
    from_code, to_code = os.pipe(child("emit", "", "0"), { "no-such-program-anywhere" })
    same(from_code, 0)
    same(to_code, EXIT_NOT_FOUND)
    discard(dir)
end)

check("pipe stops a napping from when to cannot start", function()
    local started = os.monotonic()
    local from_code, to_code = os.pipe(child("hang", ""), { "no-such-program-anywhere" })
    same(os.monotonic() - started < PIPE_STOP_SECONDS, true)
    same(to_code, EXIT_NOT_FOUND)
    if not WINDOWS then
        same(from_code, EXIT_TERM)
    end
end)

check("pipe stops a napping from when to exits at once", function()
    local started = os.monotonic()
    local from_code, to_code = os.pipe(child("hang", "x"), child("emit", "", "5"))
    same(os.monotonic() - started < PIPE_STOP_SECONDS, true)
    same(to_code, 5)
    if not WINDOWS then
        same(from_code, EXIT_TERM)
    end
end)

unix_only("pipe stops from when a background sleep holds the pipe open", GROUPS, function()
    local unique = 3000000 + os.getpid()
    local started = os.monotonic()
    local from_code, to_code = os.pipe(
        { "sh", "-c", ("echo x; sleep %d & wait"):format(unique) },
        child("emit", "", "5")
    )
    local elapsed = os.monotonic() - started
    same(os.run({ "pkill", "-f", ("^sleep %d$"):format(unique) }), 0)
    same(elapsed < PIPE_STOP_SECONDS, true)
    same(from_code, EXIT_TERM)
    same(to_code, 5)
end)

unix_only("pipe kills a from that ignores TERM", SIGNALS, function()
    local started = os.monotonic()
    local from_code, to_code = os.pipe(
        { "sh", "-c", "trap '' TERM; echo x; while :; do sleep 1; done" },
        child("emit", "", "5")
    )
    same(os.monotonic() - started < PIPE_STOP_SECONDS, true)
    same(from_code, EXIT_KILL)
    same(to_code, 5)
end)

check("pipe holds a fast from back behind a slow to", function()
    local dir = scratch()
    local from_code, to_code =
        os.pipe(child("big", dir .. "/marker"), child("gate", dir .. "/seen", dir .. "/marker"))
    same(from_code, 0)
    same(to_code, 0)
    same(fs.read(dir .. "/seen"), "blocked")
    discard(dir)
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

unix_only("which finds sh by an absolute path", "it needs sh at an absolute unix path", function()
    same(os.which("sh"):sub(1, 1), "/")
end)

local EXECUTABLE = 493

local function windows_only(name, body)
    if not WINDOWS then
        print("skip " .. name .. ": it needs PATHEXT, which only Windows reads")
        return
    end
    check(name, body)
end

local function program_in(dir, file)
    assert(fs.write(fs.join(dir, file), "", { mode = EXECUTABLE }))
    return fs.join(dir, file)
end

local function which_under(path, pathext, name)
    local old_path, old_pathext = os.getenv("PATH"), os.getenv("PATHEXT")
    os.setenv("PATH", path)
    os.setenv("PATHEXT", pathext)
    local found = os.which(name)
    os.setenv("PATH", old_path)
    os.setenv("PATHEXT", old_pathext)
    return found
end

check("which finds a program in a folder only the overlay PATH names", function()
    local dir = scratch()
    local program = program_in(dir, "dev-which-tool.exe")
    local found = which_under(dir, nil, "dev-which-tool.exe")
    discard(dir)
    same(fs.realpath(found), fs.realpath(program))
end)

unix_only("which finds no bare name once the overlay removes PATH", SHELL, function()
    same(os.which("sh") ~= nil, true)
    same(which_under(nil, nil, "sh"), nil)
end)

unix_only("which tries no extension off Windows, whatever PATHEXT holds", SHELL, function()
    local dir = scratch()
    program_in(dir, "tool.foo")
    local found = which_under(dir, ".FOO", "tool")
    discard(dir)
    same(found, nil)
end)

windows_only("which tries the extensions of the overlay PATHEXT on Windows", function()
    local dir = scratch()
    local program = program_in(dir, "tool.foo")
    local found = which_under(dir, ".FOO", "tool")
    discard(dir)
    same(fs.realpath(found), fs.realpath(program))
end)

windows_only("which uses the default extensions once the overlay removes PATHEXT", function()
    local dir = scratch()
    local program = program_in(dir, "tool.exe")
    program_in(dir, "script.js")
    local out, code = os.capture(child("which", dir), { env = { PATHEXT = ".JS" } })
    discard(dir)
    same(code, 0)
    local found, missed = out:match("^(.-)\n(.*)$")
    same(fs.realpath(found), fs.realpath(program))
    same(missed, "none")
end)

if failures > 0 then
    print(failures .. " failed")
    os.exit(1)
end
