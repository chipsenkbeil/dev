--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, ok = testing.test, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local LUA_ROOT = REPO .. "/luau/dev/"
local BOARD_SOURCE = LUA_ROOT .. "cmd/board.luau"
local MOVED_SOURCES = {
    LUA_ROOT .. "board/cli/claim.luau",
    LUA_ROOT .. "board/cli/common.luau",
    LUA_ROOT .. "board/cli/cycle.luau",
    LUA_ROOT .. "board/cli/edit.luau",
    LUA_ROOT .. "board/cli/gates.luau",
    LUA_ROOT .. "board/cli/move.luau",
    LUA_ROOT .. "board/cli/read.luau",
    LUA_ROOT .. "board/cli/session.luau",
    LUA_ROOT .. "board/cli/setup.luau",
    LUA_ROOT .. "board/cli/write.luau",
    LUA_ROOT .. "board/clock.luau",
    LUA_ROOT .. "board/guards.luau",
    LUA_ROOT .. "board/ship.luau",
    LUA_ROOT .. "board/runcard.luau",
    LUA_ROOT .. "board/setup.luau",
    LUA_ROOT .. "board/stale.luau",
    LUA_ROOT .. "board/wait.luau",
}

local function source_lines()
    local lines = {}
    for _, path in ipairs({ BOARD_SOURCE, table.unpack(MOVED_SOURCES) }) do
        local text = assert(fs.read(path))
        for line in (text .. "\n"):gmatch("([^\n]*)\n") do
            lines[#lines + 1] = line
        end
    end
    return lines
end

local function literals(text)
    local found = {}
    for piece in text:gmatch('"([^"]*)"') do
        found[#found + 1] = piece
    end
    return found
end

test("every literal board usage message is a capitalised sentence with a period", function()
    local checked = 0
    for number, line in ipairs(source_lines()) do
        local rest = line:match('[^%w_]usage%((".*)$')
        if rest then
            local pieces = literals(rest)
            local first = pieces[1]
            if first then
                local where = BOARD_SOURCE .. ":" .. number .. ": " .. line
                ok(first:find("^%u"), where)
                ok(pieces[#pieces]:find("%.$"), where)
                checked = checked + 1
            end
        end
    end
    ok(checked >= 40, "only " .. checked .. " usage messages checked")
end)

test("no board usage refusal opens with a flag, a variable or a lowercase word", function()
    -- Gather the files that call usage
    local sources = {
        BOARD_SOURCE,
        LUA_ROOT .. "board/wiring.luau",
        LUA_ROOT .. "board/runner.luau",
        table.unpack(MOVED_SOURCES),
    }

    -- Check how each call opens
    local checked = 0
    for _, path in ipairs(sources) do
        local text = assert(fs.read(path))
        local from = 1
        while true do
            local _, stop = text:find("[^%w_]usage%(", from)
            if not stop then
                break
            end
            from = stop + 1
            local before = text:sub(1, stop)
            if
                before:find("\nlocal function usage%($") or before:find("\nfunction M%.usage%($")
            then
                continue
            end
            local rest = text:sub(stop + 1):match("^%s*(.*)$"):gsub("^string%.format%(%s*", "")
            local line = select(2, text:sub(1, stop):gsub("\n", "")) + 1
            local where = path .. ":" .. line .. ": " .. rest:sub(1, 60)
            ok(rest:find('^["`]%u') or rest:find("^[%w_%.]+%)"), where)
            checked = checked + 1
        end
    end

    -- Insist that enough calls were found
    ok(checked >= 60, "only " .. checked .. " usage calls checked")
end)

test("no board message joins a lead to a list with a comma and the word are", function()
    for number, line in ipairs(source_lines()) do
        for _, piece in ipairs(literals(line)) do
            ok(not piece:find(", the %a+ are "), BOARD_SOURCE .. ":" .. number .. ": " .. piece)
        end
    end
end)
