--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")

local MEGABYTE = 1000000
local LINES_PER_WRITE = 10000
local HANG_SECS = 30
local BIG_LINE_BYTES = 1023
local BIG_LINES_PER_WRITE = 1000
local BIG_WRITES = 8

local function finish(code)
    os.stdout:flush()
    os.stderr:flush()
    os.exit(tonumber(code) or 0)
end

local modes = {}

function modes.emit(text, code)
    os.stdout:write(text)
    finish(code)
end

function modes.split(code)
    os.stdout:write("out\n"):flush()
    os.stderr:write("err\n"):flush()
    finish(code)
end

function modes.cat(code, tail)
    os.stdout:write(os.stdin:read("*a") or "", tail or "")
    finish(code)
end

function modes.env(name)
    os.stdout:write(os.getenv(name) or "gone")
    finish(0)
end

function modes.envout(name)
    os.stdout:write(os.getenv(name) or "gone"):flush()
    assert(fs.write("from", "x"))
    os.stderr:write("from\n")
    finish(0)
end

function modes.which(dir)
    os.setenv("PATH", dir)
    os.setenv("PATHEXT", nil)
    os.stdout:write(os.which("tool") or "none", "\n", os.which("script") or "none")
    finish(0)
end

function modes.touch(path)
    assert(fs.write(path, "x"))
    finish(0)
end

function modes.sink(path, code)
    assert(fs.write(path, os.stdin:read("*a") or ""))
    finish(code)
end

function modes.sinkenv(path, name)
    local input = os.stdin:read("*a") or ""
    local value = os.getenv(name) or "gone"
    assert(fs.write(path, `{input}:{value}`))
    os.stderr:write("to\n")
    finish(0)
end

function modes.slow()
    os.stdout:write("first\n"):flush()
    os.nap(1)
    os.stdout:write("second\n")
    finish(0)
end

function modes.late()
    os.nap(1)
    os.stdout:write("late\n")
    finish(0)
end

function modes.hang(text)
    os.stdout:write(text):flush()
    os.nap(HANG_SECS)
    finish(0)
end

function modes.big(marker)
    local line = ("z"):rep(BIG_LINE_BYTES) .. "\n"
    for _ = 1, BIG_WRITES do
        os.stdout:write(line:rep(BIG_LINES_PER_WRITE)):flush()
    end
    assert(fs.write(marker, "x"))
    finish(0)
end

function modes.gate(path, marker)
    os.stdin:read("*l")
    os.nap(1)
    assert(fs.write(path, if fs.is_file(marker) then "done" else "blocked"))
    os.stdin:read("*a")
    finish(0)
end

function modes.flood()
    os.stdout:write(("z"):rep(MEGABYTE)):flush()
    os.stderr:write(("z"):rep(MEGABYTE)):flush()
    finish(0)
end

function modes.lines(count)
    local first = 1
    while first <= tonumber(count) do
        local parts = {}
        for number = first, math.min(first + LINES_PER_WRITE - 1, tonumber(count)) do
            table.insert(parts, tostring(number))
        end
        table.insert(parts, "")
        os.stdout:write(table.concat(parts, "\n"))
        first += LINES_PER_WRITE
    end
    finish(0)
end

modes[arg[1]](table.unpack(arg, 2))
