--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local lock = require("@dev/lock")
local dev_os = require("@dev/os")
local runtime = require("@dev/runtime")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end

local function fresh()
    local dir = assert(fs.mktemp({ prefix = "lock-test", dir = true }))
    return dir, dir .. "/l.lock"
end

check("try_lock takes a free lock and release frees it", function()
    -- Take the lock and see a second try refused
    local dir, path = fresh()
    local handle = assert(lock.try_lock(path))
    local second, reason = lock.try_lock(path)
    assert(second == nil)
    assert(string.find(reason, "held", 1, true))

    -- Release it and take it again
    handle:release()
    local third = assert(lock.try_lock(path))
    third:release()
    fs.remove(dir, { recursive = true })
end)

check("a collected handle releases the lock", function()
    -- Take the lock and drop the handle
    local dir, path = fresh()
    do
        local handle = assert(lock.try_lock(path))
        handle = nil
    end

    -- Collect until the lock frees
    local deadline = os.clock() + 5
    local again
    while os.clock() < deadline do
        collectgarbage()
        again = lock.try_lock(path)
        if again then
            break
        end
    end
    assert(again, "lock still held after collection")
    again:release()
    fs.remove(dir, { recursive = true })
end)

check("shared locks coexist and block an exclusive one", function()
    local dir, path = fresh()
    local a = assert(lock.try_lock(path, { shared = true }))
    local b = assert(lock.try_lock(path, { shared = true }))
    assert(lock.try_lock(path) == nil)
    a:release()
    b:release()
    fs.remove(dir, { recursive = true })
end)

check("lock gives up at its timeout", function()
    -- Hold the lock
    local dir, path = fresh()
    local held = assert(lock.try_lock(path))

    -- Wait on it with a short timeout
    local started = os.clock()
    local second, reason = lock.lock(path, { timeout = 0.2 })
    assert(second == nil)
    assert(string.find(reason, "timed out", 1, true))
    assert(os.clock() - started < 5)

    -- Release it
    held:release()
    fs.remove(dir, { recursive = true })
end)

check("lock acquires a free lock without waiting", function()
    local dir, path = fresh()
    local handle = assert(lock.lock(path, { timeout = 1 }))
    handle:release()
    fs.remove(dir, { recursive = true })
end)

check("the lock file is created with the given mode", function()
    local dir, path = fresh()
    local handle = assert(lock.try_lock(path, { mode = 384 }))
    local info = assert(fs.stat(path))
    assert(info.mode % 512 == 384, "mode " .. tostring(info.mode))
    handle:release()
    fs.remove(dir, { recursive = true })
end)

check("a lock in a missing folder returns a reason", function()
    local handle, reason = lock.try_lock("/nonexistent/dev-lock-test/l.lock")
    assert(handle == nil)
    assert(string.find(reason, "No such file or directory", 1, true))
end)

check("a negative timeout raises", function()
    local dir, path = fresh()
    local ok = pcall(lock.lock, path, { timeout = -1 })
    assert(not ok)
    fs.remove(dir, { recursive = true })
end)

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local POLLS = 100
local POLL_SECONDS = 0.1
local SHORT_LOCK_TIMEOUT_SECS = 0.3
local TIMEOUT_BOUND_SECS = 5
local HOLDER_EXIT_WAIT_SECS = 10
local RELEASED_LOCK_TIMEOUT_SECS = 5
local READY = "LOCK-READY"

local function wait_for(path, text)
    for _ = 1, POLLS do
        local content = fs.read(path) or ""
        if string.find(content, text, 1, true) then
            return
        end
        dev_os.nap(POLL_SECONDS)
    end
    error(`timed out waiting for {text} in {path}`)
end

-- Runs body(path, holder, log) with a second dev process holding the lock, and always stops it
local function with_holder(body)
    local dir, path = fresh()
    local log = dir .. "/holder.log"
    local holder = assert(
        dev_os.spawn({ runtime.exe, "-l", here .. "/fixtures/lock_holder.luau", path }, {
            stdout = log,
        })
    )
    local ok, err = pcall(function()
        wait_for(log, READY)
        body(path, holder, log)
    end)
    holder:kill("KILL")
    holder:wait(HOLDER_EXIT_WAIT_SECS)
    fs.remove(dir, { recursive = true })
    if not ok then
        error(err, 0)
    end
end

check("a lock another dev process holds refuses try_lock and times out", function()
    with_holder(function(path: string)
        -- Try the lock once
        local try, try_reason = lock.try_lock(path)
        assert(try == nil)
        assert(string.find(try_reason, "held", 1, true), try_reason)

        -- Wait on it with a short timeout
        local started = os.clock()
        local timed, timed_reason = lock.lock(path, { timeout = SHORT_LOCK_TIMEOUT_SECS })
        assert(timed == nil)
        assert(string.find(timed_reason, "timed out", 1, true), timed_reason)
        assert(os.clock() - started < TIMEOUT_BOUND_SECS)
    end)
end)

check("a killed holder releases the lock for another process", function()
    with_holder(function(path: string, holder: dev_os.Process)
        -- Kill the holder without a clean exit
        assert(lock.try_lock(path) == nil)
        holder:kill("KILL")
        assert(holder:wait(HOLDER_EXIT_WAIT_SECS) ~= nil)

        -- Take the lock the dead process held
        local handle = assert(lock.lock(path, { timeout = RELEASED_LOCK_TIMEOUT_SECS }))
        handle:release()
    end)
end)

if dev_os.name() ~= "Windows" then
    check("a holder that runs its cleanup on TERM releases the lock", function()
        with_holder(function(path: string, holder: dev_os.Process, log: string)
            -- End the holder with a signal it handles
            holder:kill("TERM")
            assert(holder:wait(HOLDER_EXIT_WAIT_SECS) ~= nil)
            assert(string.find(fs.read(log), "cleanup", 1, true), "holder ran no cleanup")

            -- Take the lock the exited process held
            local handle = assert(lock.lock(path, { timeout = RELEASED_LOCK_TIMEOUT_SECS }))
            handle:release()
        end)
    end)
else
    print("skip a holder that runs its cleanup on TERM: it needs POSIX signals")
end

if failed then
    dev_os.exit(1)
end
