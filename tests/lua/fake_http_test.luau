--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local EXE = fs.dirname(runtime.exe) .. "/examples/fake_http"
local POLL_ATTEMPTS = 100
local POLL_NAP_SECS = 0.05
local CURL_EMPTY_REPLY = 52
local SILENT_HOLD_SECS = 20
local ANSWER_MAX_SECS = 10

---Start the fake on a free port with its standard error in a file.
---@param routes the text of the routes file
---@return `dir`, `port` and `pid` of the running fake
local function start(routes: string): { dir: string, port: number, pid: string }
    assert(fs.exists(EXE), EXE .. " is not built, run cargo build --examples")
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.write(dir .. "/routes.tsv", routes))
    local code = os.run({
        "sh",
        "-c",
        '"$1" "$2/routes.tsv" --log "$2/requests.log" >"$2/port" 2>"$2/err" & echo $! >"$2/pid"',
        "sh",
        EXE,
        dir,
    })
    assert(code == 0, "fake_http did not start")
    for _ = 1, POLL_ATTEMPTS do
        local port = tonumber((fs.read(dir .. "/port") or ""):match("^(%d+)"))
        if port then
            return { dir = dir, port = port, pid = assert(fs.read(dir .. "/pid")):gsub("%s+", "") }
        end
        os.nap(POLL_NAP_SECS)
    end
    error("fake_http printed no port")
end

local function stop(server)
    os.run({ "kill", server.pid }, { stderr = "null" })
    fs.remove(server.dir, { recursive = true })
end

---Wait until the fake's standard error holds `count` lines.
local function stderr_lines(server, count)
    local lines = {}
    for _ = 1, POLL_ATTEMPTS do
        lines = {}
        for line in (fs.read(server.dir .. "/err") or ""):gmatch("([^\n]*)\n") do
            lines[#lines + 1] = line
        end
        if #lines >= count then
            break
        end
        os.nap(POLL_NAP_SECS)
    end
    return lines
end

---Send `text` to the fake on a connection and hang up without reading an answer.
---@return the exit code of the sender
local function hang_up_after(server, text)
    return os.run({
        "bash",
        "-c",
        'exec 3<>/dev/tcp/127.0.0.1/"$0"; printf "$1" >&3; exec 3>&-',
        tostring(server.port),
        text,
    })
end

---Fetch `path` from the fake with curl and return curl's exit code.
local function fetch(server, path)
    return os.run({ "curl", "-s", "-o", "/dev/null", `http://127.0.0.1:{server.port}{path}` })
end

---Send `text`, then check that the fake printed one line holding `want`.
local function expect_line(text, want)
    local server = start("")
    local code = hang_up_after(server, text)
    local lines = stderr_lines(server, 1)
    stop(server)
    eq(code, 0)
    eq(#lines, 1, table.concat(lines, "\n"))
    ok(lines[1]:find(want, 1, true), lines[1])
end

test("a connection that hangs up mid-body prints one line naming the request and step", function()
    expect_line(
        "POST /partial?x=1 HTTP/1.1\\r\\nContent-Length: 10\\r\\n\\r\\nab",
        "closed without an answer: POST /partial?x=1, body:"
    )
end)

test(
    "a connection that hangs up before a request line prints one line without a request",
    function()
        expect_line("", "closed without an answer: - -, request line:")
    end
)

test("a request line with one word prints one line without a request", function()
    expect_line("GET\\r\\n\\r\\n", "closed without an answer: - -, request line:")
end)

test("a bad content length prints one line naming the request and step", function()
    expect_line(
        "POST /bad HTTP/1.1\\r\\nContent-Length: abc\\r\\n\\r\\n",
        "closed without an answer: POST /bad, content-length:"
    )
end)

test("a route with status 0 prints one line naming the method and target", function()
    local server = start("GET\t/gone*\t0\t-\t-\n")
    local code = fetch(server, "/gone?y=2")
    local lines = stderr_lines(server, 1)
    stop(server)
    eq(code, CURL_EMPTY_REPLY)
    eq(#lines, 1, table.concat(lines, "\n"))
    ok(lines[1]:find("closed without an answer: GET /gone?y=2, route status 0", 1, true), lines[1])
end)

---Wait until the events file at `path` holds `count` lines.
---@param path the events file
---@param count the number of lines to wait for
---@return the lines read, fewer when the wait ran out
local function event_lines(path: string, count: number): { string }
    local lines: { string } = {}
    for _ = 1, POLL_ATTEMPTS do
        lines = {}
        for line in (fs.read(path) or ""):gmatch("([^\n]*)\n") do
            lines[#lines + 1] = line
        end
        if #lines >= count then
            break
        end
        os.nap(POLL_NAP_SECS)
    end
    return lines
end

---Wait until the process `pid` is gone.
local function wait_gone(pid: string)
    for _ = 1, POLL_ATTEMPTS do
        if os.run({ "kill", "-0", pid }, { stderr = "null" }) ~= 0 then
            return
        end
        os.nap(POLL_NAP_SECS)
    end
    error("process " .. pid .. " is still running")
end

test("a connection the fake accepts is logged in the events file", function()
    local server = start("GET\t/ok\t200\t-\t-\n")
    local code = fetch(server, "/ok")
    local events = event_lines(server.dir .. "/requests.log.events", 1)
    local requests = assert(fs.read(server.dir .. "/requests.log"))
    stop(server)
    eq(code, 0)
    eq(events, { "accepted" })
    ok(requests:find("GET /ok body=", 1, true), requests)
    ok(not requests:find("accepted", 1, true), requests)
end)

test("a fake that gets SIGTERM logs the signal", function()
    local server = start("")
    os.run({ "kill", "-TERM", server.pid })
    local events = event_lines(server.dir .. "/requests.log.events", 1)
    wait_gone(server.pid)
    stop(server)
    eq(events, { "signal SIGTERM" })
end)

test("a fake that gets SIGHUP logs the signal", function()
    local server = start("")
    os.run({ "kill", "-HUP", server.pid })
    local events = event_lines(server.dir .. "/requests.log.events", 1)
    wait_gone(server.pid)
    stop(server)
    eq(events, { "signal SIGHUP" })
end)

test("a stop route logs an exit", function()
    local server = start("GET\t/stop\t-1\t-\t-\n")
    fetch(server, "/stop")
    local events = event_lines(server.dir .. "/requests.log.events", 2)
    wait_gone(server.pid)
    stop(server)
    eq(events, { "accepted", "exit" })
end)

test("an answered request prints nothing on standard error", function()
    local server = start("GET\t/ok\t200\t-\t-\nGET\t/gone\t0\t-\t-\n")
    local answered = fetch(server, "/ok")
    local closed = fetch(server, "/gone")
    local lines = stderr_lines(server, 1)
    stop(server)
    eq({ answered, closed }, { 0, CURL_EMPTY_REPLY })
    eq(#lines, 1, table.concat(lines, "\n"))
    ok(lines[1]:find("GET /gone, route status 0", 1, true), lines[1])
end)

test("a silent connection does not block the next request", function()
    -- A fake with one answered route
    local server = start("GET\t/ok\t200\t-\t-\n")

    -- A client connects, sends nothing and stays open past the read timeout
    local code = os.run({
        "sh",
        "-c",
        'bash -c "$1" "$2" >/dev/null 2>&1 & echo $! >"$3/silent.pid"',
        "sh",
        `exec 3<>/dev/tcp/127.0.0.1/"$0"; exec sleep {SILENT_HOLD_SECS}`,
        tostring(server.port),
        server.dir,
    })
    eq(code, 0)
    event_lines(server.dir .. "/requests.log.events", 1)

    -- The next request is answered once the silent one is dropped, well before the hold ends
    local answered = os.run({
        "curl",
        "-s",
        "-o",
        "/dev/null",
        "--max-time",
        tostring(ANSWER_MAX_SECS),
        `http://127.0.0.1:{server.port}/ok`,
    })
    local lines = stderr_lines(server, 1)
    local events = event_lines(server.dir .. "/requests.log.events", 2)
    os.run({ "kill", (assert(fs.read(server.dir .. "/silent.pid")):gsub("%s+", "")) })
    stop(server)
    eq(answered, 0)
    eq(#lines, 1, table.concat(lines, "\n"))
    ok(lines[1]:find("closed without an answer: - -, request line:", 1, true), lines[1])
    eq(events, { "accepted", "accepted" })
end)

test("a killed fake is reported as vanished and a live one is not", function()
    -- A live fake is not reported
    local live = support.fake_http({})
    eq(live:vanished(), nil)

    -- A fake that stopped on its own route logged an exit and is not reported
    local stopped = support.fake_http({ { path = "/stop", status = -1 } })
    fetch(stopped, "/stop")
    event_lines(stopped.log .. ".events", 2)
    wait_gone(stopped.pid)
    eq(stopped:vanished(), nil)

    -- A fake that was killed with no exit line names its pid and its events file
    local killed = support.fake_http({})
    os.run({ "kill", "-KILL", killed.pid })
    wait_gone(killed.pid)
    local sentence = killed:vanished()
    ok(sentence, "a killed fake was not reported")
    ok(sentence:find("pid " .. killed.pid .. " ", 1, true), sentence)
    ok(sentence:find(killed.log .. ".events", 1, true), sentence)

    -- A fake that the suite halted on purpose is not reported
    killed:halt()
    eq(killed:vanished(), nil)
    live:stop()
    stopped:stop()
    killed:stop()
end)
