--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local http = require("@dev/http")
local progress = require("@dev/progress")
local runtime = require("@dev/runtime")

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local FIXTURE = here .. "/fixtures/progress.luau"

local RUN_SECS = 60
local DROPPED_PATTERN =
    "^dropped: started\ndropped: ([%d.]+) ([KMG]?i?B) in %ds, mean [%d.]+ [KMG]?i?B/s\n141 5\n$"

local failed = false
local current = nil

local function start(label, opts)
    current = progress.start(label, opts)
    return current
end

local function check(name, fn)
    local ok, err = pcall(fn)
    if current then
        pcall(current.finish, current)
        current = nil
    end
    if not ok then
        failed = true
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end

local function run_with(opts, mode, flag, ...)
    local argv = { runtime.exe }
    if flag then
        table.insert(argv, flag)
    end
    table.insert(argv, "-l")
    table.insert(argv, FIXTURE)
    table.insert(argv, mode)
    for _, word in { ... } do
        table.insert(argv, word)
    end
    local out, code = dev_os.capture_timed(argv, RUN_SECS, opts)
    assert(code == 0, out)
    return out
end

local function run(mode, flag, ...)
    return run_with({ merge = true }, mode, flag, ...)
end

local function run_stdout(mode, flag)
    return run_with({ stderr = "null" }, mode, flag)
end

check("update, add and finish end a step and a start may follow", function()
    local step = start("one", { total = 4 })
    step:update(1)
    step:add(2)
    step:finish("ok")
    start("two"):finish()
end)

check("a handle used after finish raises from every method", function()
    local step = start("done")
    step:finish()
    local calls = {
        function()
            step:update(1)
        end,
        function()
            step:add(1)
        end,
        function()
            step:detail("late")
        end,
        function()
            step:finish()
        end,
        function()
            step:fail("late")
        end,
    }
    for _, call in calls do
        local ok, err = pcall(call)
        assert(not ok)
        assert(string.find(tostring(err), "after finish", 1, true), tostring(err))
    end
end)

check("a second step raises while one is live", function()
    start("first")
    local ok, err = pcall(progress.start, "second")
    assert(not ok)
    assert(string.find(tostring(err), "another progress step is live", 1, true), tostring(err))
end)

check("a collected handle that never finished frees the live step", function()
    do
        local step = start("dropped")
        current = nil
        step = nil
    end
    local deadline = os.clock() + 5
    local again = nil
    while os.clock() < deadline and not again do
        collectgarbage()
        local ok, handle = pcall(progress.start, "again")
        if ok then
            again = handle
        end
    end
    assert(again, "the live step was never freed")
    again:finish()
end)

check("a bad unit, count or detail raises", function()
    assert(not pcall(progress.start, "x", { unit = "bogus" }))
    local step = start("x")
    assert(not pcall(step.detail, step, {}))
    assert(not pcall(step.update, step, -1))
    assert(not pcall(step.add, step, "many"))
end)

check("download refuses a progress value that is neither a function nor a handle", function()
    local ok, err = pcall(http.download, {
        url = "file:///nowhere",
        path = "/nowhere",
        progress = {},
    })
    assert(not ok)
    assert(string.find(tostring(err), "progress handle", 1, true), tostring(err))
end)

check("off a terminal a step prints one line at its start and one at its end", function()
    local out = run("steps")
    assert(string.match(out, "^copy: started\ncopy: 3 in %ds, mean [%d.]+/s %- done\n$"), out)
    assert(not string.find(out, "[\r\27]"), out)
end)

check("a step with no count ends as done in its time with no count or rate", function()
    local out = run("details")
    assert(string.match(out, "^work: started\nwork: done in %ds %- ok\n$"), out)
end)

check("a line printed off a terminal during a step comes before the final line", function()
    local out = run("say")
    local pattern = "^copy: started\nhello\n" .. "copy: 3 B in %ds, mean [%d.]+ [KMG]?i?B/s\n$"
    assert(string.match(out, pattern), out)
end)

check("a step prints each detail once under v and only a failure under q", function()
    local out = run("details", "-v")
    assert(
        string.match(out, "^work: started\nwork: one\nwork: two\n" .. "work: done in %ds %- ok\n$"),
        out
    )
    assert(run("details", "-q") == "", "a finished step printed under -q")
    assert(run("failing", "--silent") == "", "a failed step printed under --silent")
    assert(run("details", "-qq") == "", "a finished step printed under -qq")
    local failed = run("failing", "-q")
    assert(string.match(failed, "^work: failed in %ds %- boom\n  d3\n"), failed)
end)

local function failed_text(start_line: string): string
    local lines = { start_line, "work: failed in %ds %- boom" }
    for number = 3, 12 do
        table.insert(lines, `  d{number}`)
    end
    table.insert(lines, "")
    return "^" .. table.concat(lines, "\n") .. "$"
end

check("a failed step prints its failed line and its newest details", function()
    local out = run("failing")
    assert(string.match(out, failed_text("work: started")), out)
    assert(not string.find(out, "[\r\27]"), out)
    local verbose = run("failing", "-v")
    assert(not string.find(verbose, "  d3", 1, true), verbose)
    assert(string.find(verbose, "work: d12\nwork: failed in", 1, true), verbose)
end)

check("a step leaves standard output the same at every level", function()
    for _, flag in { false, "-q", "-v" } do
        local with = run_stdout("out", flag)
        local without = run_stdout("outbare", flag)
        assert(with == "data\n" and without == with, `{flag}: {with} / {without}`)
    end
end)

check("a download feeds a handle that counts the bytes", function()
    local out = run("download")
    local pattern = "^fetch: started\n" .. "fetch: 2%.0 KiB in %ds, mean [%d.]+ [KMG]?i?B/s\n$"
    assert(string.match(out, pattern), out)
end)

check("a pipe feeds a handle the exact count of bytes it passed", function()
    local out = run("pipe", nil, "1000")
    local pattern = "^pipe: started\n" .. "pipe: 1000 B in %ds, mean [%d.]+ [KMG]?i?B/s\n0 0\n$"
    assert(string.match(out, pattern), out)
    out = run("pipe", nil, "300001", "items")
    assert(string.match(out, "^pipe: started\npipe: 300001 in %ds, mean [%d.]+/s\n0 0\n$"), out)
end)

check("a pipe whose to exits early still ends the handle with a last line", function()
    local out = run("early")
    local counted = string.match(out, "^early: started\nearly: %d+ in %ds, mean [%d.]+/s\n141 5\n$")
    local uncounted = string.match(out, "^early: started\nearly: done in %ds\n141 5\n$")
    assert(counted or uncounted, out)
end)

check("the dropped pipe always shows a count", function()
    local out = run("dropped")
    assert(string.match(out, DROPPED_PATTERN), out)
end)

check("a pipe leaves the bytes its to could not take out of the count", function()
    local bytes_per_unit = { B = 1, KiB = 1024, MiB = 1024 ^ 2, GiB = 1024 ^ 3 }
    local taken_bytes = 1048576
    local offered_bytes = 50000000
    local piece_bytes = 64 * 1024
    local display_slack_bytes = 1024
    local out = run("dropped")
    local number, unit = string.match(out, DROPPED_PATTERN)
    assert(number, out)
    local counted = tonumber(number) * bytes_per_unit[unit]
    assert(counted >= taken_bytes - piece_bytes - display_slack_bytes, out)
    assert(counted < offered_bytes, out)
end)

check("a pipe raises when its handle already finished", function()
    local step = start("pipe", { unit = "bytes" })
    step:finish()
    current = nil
    local ok, err = pcall(dev_os.pipe, { "true" }, { "true" }, { progress = step })
    assert(not ok)
    assert(string.find(tostring(err), "after finish", 1, true), tostring(err))
end)

if failed then
    dev_os.exit(1)
end
