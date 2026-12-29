--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local http = require("@dev/http")
local progress = require("@dev/progress")
local runtime = require("@dev/runtime")

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local FIXTURE = here .. "/fixtures/progress.luau"

local RUN_SECS = 60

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

local function run(mode, flag, ...)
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
    local out, code = dev_os.capture_timed(argv, RUN_SECS, { merge = true })
    assert(code == 0, out)
    return out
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
            step:finish()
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

check("a bad unit or count raises", function()
    assert(not pcall(progress.start, "x", { unit = "bogus" }))
    local step = start("x")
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

check("off a terminal a step prints one plain final line with no control codes", function()
    local out = run("steps")
    assert(string.match(out, "^copy: 3 in %ds, mean [%d.]+/s %- done\n$"), out)
    assert(not string.find(out, "[\r\27]"), out)
end)

check("a line printed off a terminal during a step comes before the final line", function()
    local out = run("say")
    assert(string.match(out, "^hello\ncopy: 3 B in %ds, mean [%d.]+ [KMG]?i?B/s\n$"), out)
end)

check("-q still shows the final line", function()
    local out = run("steps", "-q")
    assert(string.match(out, "^copy: 3 in %ds, mean [%d.]+/s %- done\n$"), out)
end)

check("a download feeds a handle that counts the bytes", function()
    local out = run("download")
    assert(string.match(out, "^fetch: 2%.0 KiB in %ds, mean [%d.]+ [KMG]?i?B/s\n$"), out)
end)

check("a pipe feeds a handle the exact count of bytes it passed", function()
    local out = run("pipe", nil, "1000")
    assert(string.match(out, "^pipe: 1000 B in %ds, mean [%d.]+ [KMG]?i?B/s\n0 0\n$"), out)
    out = run("pipe", nil, "300001", "items")
    assert(string.match(out, "^pipe: 300001 in %ds, mean [%d.]+/s\n0 0\n$"), out)
end)

check("a pipe whose to exits early still ends the handle with a last line", function()
    local out = run("early")
    assert(string.match(out, "^early: %d+ in %ds, mean [%d.]+/s\n141 5\n$"), out)
end)

check("a pipe leaves the bytes its to could not take out of the count", function()
    local out = run("dropped")
    assert(string.match(out, "^dropped: [%d.]+ K?i?B in %ds, mean [%d.]+ [KMG]?i?B/s\n141 5\n$"), out)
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
