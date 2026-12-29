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
        local number = 0
        for line in (text .. "\n"):gmatch("([^\n]*)\n") do
            number += 1
            lines[#lines + 1] = { path = path, number = number, text = line }
        end
    end
    return lines
end

local function literals(text)
    local found = {}
    local from = 1
    while true do
        local start = text:find('["`]', from)
        if not start then
            break
        end
        local quote = text:sub(start, start)
        local stop = start + 1
        while stop <= #text and text:sub(stop, stop) ~= quote do
            stop += text:sub(stop, stop) == "\\" and 2 or 1
        end
        found[#found + 1] = text:sub(start + 1, stop - 1)
        from = stop + 1
    end
    return found
end

local function usage_failures(lines)
    local failures = {}
    local checked = 0
    for _, entry in ipairs(lines) do
        local rest = entry.text:match('[^%w_]usage%(([`"].*)$')
        local pieces = rest and literals(rest)
        if pieces and pieces[1] then
            local where = `{entry.path}:{entry.number}: {entry.text}`
            if not (pieces[1]:find("^%u") and pieces[#pieces]:find("%.$")) then
                failures[#failures + 1] = where
            end
            checked += 1
        end
    end
    return failures, checked
end

local function are_join_failures(lines)
    local failures = {}
    for _, entry in ipairs(lines) do
        for _, piece in ipairs(literals(entry.text)) do
            if piece:find(", the %a+ are ") then
                failures[#failures + 1] = `{entry.path}:{entry.number}: {piece}`
            end
        end
    end
    return failures
end

local function fixture(...)
    local lines = {}
    for number, text in ipairs({ ... }) do
        lines[number] = { path = "fixture.luau", number = number, text = text }
    end
    return lines
end

test("every literal board usage message is a capitalised sentence with a period", function()
    local failures, checked = usage_failures(source_lines())
    ok(#failures == 0, table.concat(failures, "\n"))
    ok(checked >= 40, `only {checked} usage messages checked`)
end)

test("the usage scan reads a string of either kind whole", function()
    -- Lines the scan must accept, each counted toward the floor
    local failures, checked = usage_failures(
        fixture(
            "return usage(`Run the card first.`)",
            'return usage("Run `dev board ls` first.")',
            'return usage(`Name the {flag or "card"} first.`)',
            'return usage("Needs " .. flag .. ".")',
            'return usage("Say \\"hi\\".")'
        )
    )
    ok(#failures == 0, table.concat(failures, "\n"))
    ok(checked == 5, `counted {checked} of 5 messages`)

    -- Lines the scan must flag, each naming its fixture line
    local lowercase = usage_failures(fixture("return usage(`run the card first.`)"))
    ok(#lowercase == 1 and lowercase[1]:find("^fixture.luau:1:"), "lowercase backtick message")
    local unended = usage_failures(fixture("ok()", "return usage(`Run the card first`)"))
    ok(#unended == 1 and unended[1]:find("^fixture.luau:2:"), "backtick message without period")
end)

test("the are-join scan flags a backtick string as it flags a double-quoted one", function()
    local failures = are_join_failures(
        fixture(
            "return usage(`Cards, the cards are {list}.`)",
            'return usage("Cards, the cards are listed.")',
            'return usage("Run `dev board ls`, then the cards.")',
            'return usage(`Name {a or "b"}, then the cards.`)',
            'return usage(`Pick {a or "b"}, the cards are {list}.`)'
        )
    )
    ok(#failures == 3, `flagged {#failures} of 3 lines`)
    ok(failures[3]:find("^fixture.luau:5:"), failures[3])
    ok(failures[1]:find("^fixture.luau:1:"), failures[1])
    ok(failures[2]:find("^fixture.luau:2:"), failures[2])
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
    local failures = are_join_failures(source_lines())
    ok(#failures == 0, table.concat(failures, "\n"))
end)
