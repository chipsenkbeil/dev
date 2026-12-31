--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local box = require("@dev/cmd/box")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local NOW = 1792000000

local function stamp(offset)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", NOW + offset)
end

local function executable(path, body)
    assert(fs.write(path, body))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox(listing, shown)
    -- Write the listing and the box ci answers with
    local root = support.sandbox({}, {})
    assert(fs.write(root .. "/ls.json", listing))
    assert(fs.write(root .. "/show.json", shown or listing))

    -- Stand in for ci with a script that logs its call and prints those files
    executable(
        root .. "/bin/ci",
        table.concat({
            "#!/bin/sh",
            'if [ "$*" = "--json --version" ]; then echo \'{"protocol":132}\'; exit 0; fi',
            'printf "ci %s\\n" "$*" >>"' .. root .. '/calls"',
            'if [ "$2" = show ]; then cat "'
                .. root
                .. '/show.json"; else cat "'
                .. root
                .. '/ls.json"; fi',
            "",
        }, "\n")
    )

    -- Stand in for et with a script that logs its call
    executable(
        root .. "/bin/et",
        table.concat({
            "#!/bin/sh",
            'printf "et %s\\n" "$*" >>"' .. root .. '/calls"',
            "",
        }, "\n")
    )
    return root
end

local function calls(root)
    return fs.read(root .. "/calls") or ""
end

test("left counts hours and minutes for a running box", function()
    local running = { state = "running", expires_at = stamp(3 * 3600 + 12 * 60 + 5) }
    eq(box.left(running, NOW), "3h12m left")
    eq(box.left({ state = "running", expires_at = stamp(90) }, NOW), "1m left")
    eq(box.left({ state = "running", expires_at = stamp(-5) }, NOW), "expired")
end)

test("left says kept for a running box that does not expire", function()
    eq(box.left({ state = "running" }, NOW), "kept")
end)

test("left counts days until a stopped box is deleted", function()
    local stopped = { state = "stopped", delete_after = stamp(6 * 86400 + 60) }
    eq(box.left(stopped, NOW), "deleted in 6d")
    eq(box.left({ state = "stopped", delete_after = stamp(-1) }, NOW), "deleted soon")
    eq(box.left({ state = "creating" }, NOW), "")
end)

test("left reads an offset and fractional seconds as UTC", function()
    local running = { state = "running", expires_at = "1970-01-01T05:30:00.250+02:00" }
    eq(box.left(running, 0), "3h30m left")
    eq(box.left({ state = "running", expires_at = "1969-12-31T22:00:00-05:00" }, 0), "3h0m left")
end)

test("a box name with a quote and a command substitution is refused before ci runs", function()
    -- Show a box named with a quote and a command substitution
    local root = sandbox('{"ok":true,"boxes":[]}')
    local out, code = support.dev(root, { "machine", "show", "a'$(touch PWNED)" })

    -- Refuse the name
    eq(code, 2)
    eq(out:find("bad box name", 1, true) ~= nil, true)

    -- Run neither ci nor the substitution
    eq(calls(root), "")
    eq(fs.exists(root .. "/PWNED"), false)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a box name with a leading dash or a newline is refused", function()
    -- Stop a box named with a newline
    local root = sandbox('{"ok":true,"boxes":[]}')
    local _, code = support.dev(root, { "machine", "stop", "a\nb" })

    -- Refuse the name and run nothing
    eq(code, 2)
    eq(calls(root), "")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a project path with a quote is refused and nothing is run", function()
    -- List a box whose project path holds a quote
    local listing = '{"ok":true,"boxes":[{"name":"b1","state":"running","target":"t","projects":'
        .. '[{"name":"p","path":"/srv/projects/a\'b"}],"tailnet_name":"b1"}],'
        .. '"cap":{"running":1,"running_max":3,"memory_limits_gib":1,"memory_max_gib":2}}'
    local root = sandbox(listing)
    local out, code = support.dev(root, { "connect", "b1", "--ssh" })

    -- Refuse the path
    eq(code, 1)
    eq(out:find("Refusing the project path", 1, true) ~= nil, true)

    -- Run nothing past the listing
    eq(calls(root), "ci box ls --json\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("ls prints plain text with no escape bytes when piped", function()
    -- List one running box
    local listing = '{"ok":true,"boxes":[{"name":"b1","state":"running","target":"t","machine":"m",'
        .. '"shape":"s","created_by":"agent:x","tmux_sessions":[],"projects":[],"expires_at":null}],'
        .. '"cap":{"running":1,"running_max":3,"memory_limits_gib":1,"memory_max_gib":2},"machines":[]}'
    local root = sandbox(listing)
    local out, code = support.dev(root, { "machine", "ls" })
    eq(code, 0)

    -- Print no escape byte
    eq(out:find("\27", 1, true), nil)

    -- Print the room line and the box
    eq(out:find("Boxes   1 of 3 running · 2 more can start", 1, true) ~= nil, true)
    eq(out:find("● b1", 1, true) ~= nil, true)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

local LEAP_DAY = 1709164800

test("left crosses the leap day 2024-02-29 with a fixed now", function()
    eq(box.left({ state = "running", expires_at = "2024-02-29T12:00:00Z" }, LEAP_DAY), "12h0m left")
    eq(
        box.left({ state = "stopped", delete_after = "2024-03-01T00:00:00Z" }, LEAP_DAY),
        "deleted in 1d"
    )
    eq(
        box.left({ state = "stopped", delete_after = "2024-03-02T00:00:00Z" }, LEAP_DAY),
        "deleted in 2d"
    )
end)

test("left reads a +hh:mm offset as the same instant in UTC", function()
    local plus = { state = "running", expires_at = "2024-02-29T14:00:00+02:00" }
    eq(box.left(plus, LEAP_DAY), "12h0m left")
    local minus = { state = "running", expires_at = "2024-02-29T07:00:00-05:00" }
    eq(box.left(minus, LEAP_DAY), "12h0m left")
end)

test("left ignores fractional seconds", function()
    local at = { state = "running", expires_at = "2024-02-29T12:00:00.750Z" }
    eq(box.left(at, LEAP_DAY), "12h0m left")
end)

local function listing(user, host)
    local fields = '"name":"b1","state":"running","target":"t","projects":[],'
        .. '"tailnet_name":'
        .. host
        .. ',"ssh_user":'
        .. user
    return '{"ok":true,"box":{'
        .. fields
        .. '},"boxes":[{'
        .. fields
        .. "}],"
        .. '"cap":{"running":1,"running_max":3,"memory_limits_gib":1,"memory_max_gib":2}}'
end

local function refused(user, host, args)
    -- Run dev against a box with that user and host
    local root = sandbox(listing(user, host))
    local out, code = support.dev(root, args)

    -- Keep the calls the stubs logged
    local ran = calls(root)

    -- Remove the project
    fs.remove(root, { recursive = true })
    return out, code, ran
end

test("a plain user and host reach et", function()
    local _, code, ran = refused('"user"', '"b1.example.net"', { "connect", "b1" })
    eq(code, 0)
    eq(ran:find("et --ssh-option", 1, true) ~= nil, true)
end)

test("an ssh_user that starts with a dash is refused before et runs", function()
    local out, code, ran = refused('"-oProxyCommand=x"', '"b1"', { "connect", "b1" })
    eq(code, 6)
    eq(out:find("invalid ssh_user", 1, true) ~= nil, true)
    eq(ran:find("et ", 1, true), nil)
end)

test("a tailnet_name with a space or a semicolon is refused before any hand-off", function()
    for _, host in ipairs({ '"b1 x"', '"b1;touch PWNED"', '"-b1"' }) do
        local out, code, ran = refused('"user"', host, { "connect", "b1" })
        eq(code, 6)
        eq(out:find("invalid tailnet_name", 1, true) ~= nil, true)
        eq(ran, "ci box ls --json\n")
    end
    local _, code, ran = refused('"user"', '"a;b"', { "connect", "b1", "--ssh" })
    eq(code, 6)
    eq(ran, "ci box ls --json\n")
end)

test("an ssh_user that is too long is refused", function()
    local _, code = refused('"' .. string.rep("a", 33) .. '"', '"b1"', { "connect", "b1" })
    eq(code, 6)
end)

test("the box commands answer under dev machine", function()
    -- Ask for the help of each leaf under the machine group
    local root = sandbox('{"ok":true,"boxes":[]}')
    local leaves = {
        { "ls" },
        { "new" },
        { "show" },
        { "connect" },
        { "extend" },
        { "stop" },
        { "resume" },
        { "retag" },
        { "rm" },
        { "targets" },
        { "tools", "install" },
    }
    for _, leaf in ipairs(leaves) do
        local words = { "machine" }
        for _, word in ipairs(leaf) do
            words[#words + 1] = word
        end
        local args = table.clone(words)
        args[#args + 1] = "--help"
        local out, code = support.dev(root, args)

        -- Answer with the leaf's own help
        eq(code, 0)
        eq(out:find("dev " .. table.concat(words, " "), 1, true) ~= nil, true)
    end

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("dev box names no command and exits 2", function()
    -- Run the old group word and a leaf under it
    local root = sandbox('{"ok":true,"boxes":[]}')
    local out, code = support.dev(root, { "box", "ls" })

    -- Refuse both as an unknown command and run no ci
    eq(code, 2)
    eq(out:find("unknown command box", 1, true) ~= nil, true)
    eq(calls(root), "")
    _, code = support.dev(root, { "box" })
    eq(code, 2)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)
