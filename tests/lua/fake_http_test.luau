--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local EXE = fs.dirname(runtime.exe) .. "/examples/fake_http"
local POLL_ATTEMPTS = 100
local POLL_NAP_SECS = 0.05
local CURL_EMPTY_REPLY = 52

---Start the fake on a free port with its standard error in a file.
---@param routes the text of the routes file
---@return `dir`, `port` and `pid` of the running fake
local function start(routes: string): { dir: string, port: number, pid: string }
    assert(fs.exists(EXE), EXE .. " is not built, run cargo build --examples")
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.write(dir .. "/routes.tsv", routes))
    local code = dev_os.run({
        "sh",
        "-c",
        '"$1" "$2/routes.tsv" >"$2/port" 2>"$2/err" & echo $! >"$2/pid"',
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
        dev_os.nap(POLL_NAP_SECS)
    end
    error("fake_http printed no port")
end

local function stop(server)
    dev_os.run({ "kill", server.pid }, { stderr = "null" })
    fs.remove(server.dir, { recursive = true })
end

---Wait until the fake's standard error holds `count` lines.
local function stderr_lines(server, count)
    local lines = {}
    for _ = 1, POLL_ATTEMPTS do
        lines = {}
        for line in (fs.read(server.dir .. "/err") or ""):gmatch("[^\n]+") do
            lines[#lines + 1] = line
        end
        if #lines >= count then
            break
        end
        dev_os.nap(POLL_NAP_SECS)
    end
    return lines
end

---Send `text` to the fake on a connection and hang up without reading an answer.
---@return the exit code of the sender
local function hang_up_after(server, text)
    return dev_os.run({
        "bash",
        "-c",
        'exec 3<>/dev/tcp/127.0.0.1/"$0"; printf "$1" >&3; exec 3>&-',
        tostring(server.port),
        text,
    })
end

---Fetch `path` from the fake with curl and return curl's exit code.
local function fetch(server, path)
    return dev_os.run({ "curl", "-s", "-o", "/dev/null", `http://127.0.0.1:{server.port}{path}` })
end

---Send `text`, then check that the fake printed one line holding `want`.
local function expect_line(text, want)
    local server = start("")
    local code = hang_up_after(server, text)
    local lines = stderr_lines(server, 1)
    stop(server)
    testing.eq(code, 0)
    testing.eq(#lines, 1, table.concat(lines, "\n"))
    testing.ok(lines[1]:find(want, 1, true), lines[1])
end

testing.test(
    "a connection that hangs up mid-body prints one line naming the request and step",
    function()
        expect_line(
            "POST /partial?x=1 HTTP/1.1\\r\\nContent-Length: 10\\r\\n\\r\\nab",
            "closed without an answer: POST /partial?x=1, body:"
        )
    end
)

testing.test(
    "a connection that hangs up before a request line prints one line without a request",
    function()
        expect_line("", "closed without an answer: - -, request line:")
    end
)

testing.test("a request line with one word prints one line without a request", function()
    expect_line("GET\\r\\n\\r\\n", "closed without an answer: - -, request line:")
end)

testing.test("a bad content length prints one line naming the request and step", function()
    expect_line(
        "POST /bad HTTP/1.1\\r\\nContent-Length: abc\\r\\n\\r\\n",
        "closed without an answer: POST /bad, content-length:"
    )
end)

testing.test("a route with status 0 prints one line naming the method and target", function()
    local server = start("GET\t/gone*\t0\t-\t-\n")
    local code = fetch(server, "/gone?y=2")
    local lines = stderr_lines(server, 1)
    stop(server)
    testing.eq(code, CURL_EMPTY_REPLY)
    testing.eq(#lines, 1, table.concat(lines, "\n"))
    testing.ok(
        lines[1]:find("closed without an answer: GET /gone?y=2, route status 0", 1, true),
        lines[1]
    )
end)

testing.test("an answered request prints nothing on standard error", function()
    local server = start("GET\t/ok\t200\t-\t-\nGET\t/gone\t0\t-\t-\n")
    local answered = fetch(server, "/ok")
    local closed = fetch(server, "/gone")
    local lines = stderr_lines(server, 1)
    stop(server)
    testing.eq({ answered, closed }, { 0, CURL_EMPTY_REPLY })
    testing.eq(#lines, 1, table.concat(lines, "\n"))
    testing.ok(lines[1]:find("GET /gone, route status 0", 1, true), lines[1])
end)
