--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")
local sys = require("@dev/sys")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

check("os_name and os_version name the OS", function()
    local name = sys.os_name()
    assert(type(name) == "string" and name ~= "", tostring(name))
    local version = sys.os_version()
    assert(version == nil or (type(version) == "string" and version ~= ""), tostring(version))
end)

check("cpu_count is a whole number of at least one", function()
    local count = sys.cpu_count()
    assert(count >= 1 and count == math.floor(count), count)
end)

check("free_memory is positive and at most total_memory", function()
    local total, free = sys.total_memory(), sys.free_memory()
    assert(total > 0, total)
    assert(free > 0 and free <= total, `{free} of {total}`)
end)

check("hostname names the host", function()
    local name = sys.hostname()
    assert(type(name) == "string" and name ~= "", tostring(name))
end)

-- Windows has no sh and no sleep to start
check("processes_in finds a started process by its working folder", function()
    if os.name() == "Windows" then
        return
    end
    local dir = assert(fs.realpath(assert(fs.mktemp({ prefix = "sys-test", dir = true }))))
    local out, code = os.capture(
        { "sh", "-c", "sleep 30 </dev/null >/dev/null 2>&1 & echo $!" },
        { cwd = dir }
    )
    assert(code == 0, out)
    local pid = tonumber((string.gsub(out, "%s", "")))
    local found = {}
    for _ = 1, 50 do
        found = sys.processes_in(dir)
        if #found > 0 and found[1].command == "sleep" then
            break
        end
        os.nap(0.1)
    end
    os.run({ "kill", tostring(pid) })
    fs.remove(dir, { recursive = true })
    assert(#found == 1 and found[1].pid == pid and found[1].command == "sleep", #found)
end)

check("processes_in finds nothing in a folder no process uses", function()
    local dir = assert(fs.realpath(assert(fs.mktemp({ prefix = "sys-test", dir = true }))))
    local found = sys.processes_in(dir)
    fs.remove(dir, { recursive = true })
    assert(#found == 0, #found)
end)

if failed then
    os.exit(1)
end
