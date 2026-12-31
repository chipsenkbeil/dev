--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local os = require("@dev/os")
local support = require("./support")

local ONE =
    [[{"ok":true,"box":{"name":"run-a","state":"running","target":"linux-dev","machine":"example-box","shape":"medium","projects":[],"tailnet_name":"run-a","expires_at":null,"delete_after":null,"tmux_sessions":[]}}]]

local DELETED =
    [[{"ok":true,"box":{"name":"run-a","state":"deleted","archive":{"path":"/var/x.tar.gz"}}}]]

local RETAGGED = [[{"ok":true,"retagged":[{"name":"run-a","skipped":false,"error":null}]}]]

local TARGET_LS =
    [[{"protocol":145,"commit":"0123456789ab","targets":[{"target":"linux-dev","aliases":[],"machine":"example-box","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"medium*","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true}]}]]

local SHAPES = table.concat({
    '{"ok":true,"default_shape":"medium","shapes":[',
    '{"name":"medium","cpu":8,"memory_gib":16,"default":true,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]}]}],',
    '"cap":{"running":1,"running_max":3,"memory_limits_gib":16,"memory_max_gib":32},',
    '"machines":[{"name":"example-box","running":1,"memory_limits_gib":16,"new_box_room_gib":8,"reachable":true}]}',
}, "")

local NAMES = "run-a\tmedium\n"

local function sandbox()
    -- Write the answer of each ci command
    local root = support.sandbox({}, {})
    for name, body in pairs({
        ls = '{"ok":true,"boxes":[]}',
        show = ONE,
        stop = ONE,
        resume = ONE,
        extend = ONE,
        create = ONE,
        delete = DELETED,
        retag = RETAGGED,
        tools = '{"ok":true,"installed":[]}',
        target_ls = TARGET_LS,
        shapes = SHAPES,
        machines = NAMES,
    }) do
        assert(fs.write(root .. "/" .. name .. ".json", body .. "\n"))
    end

    -- Stand in for ci
    support.fake_ci(root)
    return root
end

local function env(root)
    return {
        env = {
            USER = "tester",
            DEV_AGENT = "",
            NO_COLOR = "1",
            FAKE_DEV = "1",
            FAKE_TTY = "1",
            PICK_LOG = root .. "/picks",
        },
    }
end

local function lines_of(path)
    local lines = {}
    for line in (fs.read(path) or ""):gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

---The commands the tests run through dev.
local COMMANDS = {
    { "machine", "ls", "--json" },
    { "machine", "show", "run-a" },
    { "machine", "stop", "run-a" },
    { "machine", "resume", "run-a" },
    { "machine", "new", "--target", "linux-dev", "proj" },
    { "machine", "rm", "run-a", "-y" },
    { "machine", "tools", "install", "run-a" },
}

---The ci calls each command makes, in order.
local CALLS = {
    "machine ls --json",
    "machine show run-a --json",
    "machine stop run-a --json",
    "machine resume run-a --json",
    "machine new --target linux-dev --by human:tester --json -- proj",
    "machine rm run-a --json",
    "machine tools install run-a --json",
}

test("dev machine calls ci machine for every subcommand", function()
    -- Run each command through the client
    local root = sandbox()
    for _, args in ipairs(COMMANDS) do
        local out, code = support.dev(root, args, env(root))
        eq(code, 0, out)
    end

    -- Ask ci for the machine group, with the flags each call had
    eq(lines_of(root .. "/log"), CALLS)
    fs.remove(root, { recursive = true })
end)

test("dev machine new passes size and reads machine sizes", function()
    -- Create a box and list the targets
    local root = sandbox()
    local args = { "machine", "new", "--target", "linux-dev", "--shape", "medium", "proj" }
    local out, code = support.dev(root, args, env(root))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "targets", "--json" }, env(root))
    eq(code, 0, out)

    -- Pass --size and ask for the sizes
    eq(lines_of(root .. "/log"), {
        "machine new --target linux-dev --size medium --by human:tester --json -- proj",
        "target ls --json",
        "machine sizes --json",
    })
    fs.remove(root, { recursive = true })
end)

test("the shape picker asks machine sizes for the picked target", function()
    -- Create a box through the pickers
    local root = sandbox()
    local picked = env(root)
    picked.env.FAKE_PICK = "linux-dev medium"
    local out, code = support.dev(root, { "machine", "new", "proj" }, picked)
    eq(code, 0, out)

    -- Ask for the sizes of every target and then of the picked one
    local log = fs.read(root .. "/log") or ""
    ok(log:find("machine sizes --target linux-dev --json", 1, true), log)
    ok(not log:find("box ", 1, true), log)
    fs.remove(root, { recursive = true })
end)

test("a machine sizes answer with no ok document names the word in use", function()
    -- Let ci answer the sizes with a document that is not ok
    local root = sandbox()
    assert(fs.write(root .. "/shapes.json", '{"protocol":145}\n'))
    local out, code = support.dev(root, { "machine", "targets" }, env(root))

    -- Name the command that printed no ok document
    eq(code, 1, out)
    eq(out, "The command `ci machine sizes` printed no ok document.\n")
    fs.remove(root, { recursive = true })
end)

test("extend passes the lifetime as a word", function()
    -- Extend a box by hours and then keep it
    local root = sandbox()
    local out, code = support.dev(root, { "machine", "extend", "run-a", "--ttl", "8" }, env(root))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "extend", "run-a", "--keep" }, env(root))
    eq(code, 0, out)
    eq(lines_of(root .. "/log"), {
        "machine extend run-a 8h --json",
        "machine extend run-a keep --json",
    })
    fs.remove(root, { recursive = true })
end)

test("retag moves the box with the move word and prints the same line", function()
    -- Move a box
    local root = sandbox()
    local args = { "machine", "retag", "run-a", "--target", "linux-dev" }
    local out, code = support.dev(root, args, env(root))
    eq(code, 0, out)
    eq(out, "retagged run-a to linux-dev\n")
    eq(lines_of(root .. "/log"), { "machine move run-a linux-dev --json" })

    -- Name the word in use when ci answers with no retagged box
    assert(fs.write(root .. "/retag.json", '{"ok":true}\n'))
    out, code = support.dev(root, args, env(root))
    ok(code ~= 0, out)
    ok(out:find("The command `ci machine move` printed no box.", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("completion asks ci for the machines", function()
    -- Complete a box name
    local root = sandbox()
    local out, code = support.dev(root, { "__complete", "--", "machine", "show", "" }, env(root))
    eq(code, 0, out)

    -- Offer the names ci printed, after asking for the machines kind
    ok(out:find("run-a\tmedium", 1, true), out)
    eq(lines_of(root .. "/log"), { "__complete machines" })
    fs.remove(root, { recursive = true })
end)

test("the fake ci refuses the forms below protocol 150 with 2", function()
    -- Call each form the client does not speak
    local root = sandbox()
    local refused = {
        { "box", "ls", "--json" },
        { "box", "targets", "--json" },
        { "box", "retag", "run-a", "--target", "linux-dev", "--json" },
        { "box", "extend", "run-a", "8h", "--json" },
        { "machine", "move", "run-a", "--target", "linux-dev", "--json" },
        { "machine", "extend", "run-a", "--ttl", "8h", "--json" },
        { "machine", "extend", "run-a", "--keep", "--json" },
        { "machine", "new", "--shape", "medium", "--json" },
        { "machine", "create", "proj", "--json" },
        { "machine", "delete", "run-a", "--json" },
        { "machine", "new", "--ttl", "8", "--json" },
        { "machine", "new", "--wait", "30", "--json" },
    }
    for _, case in ipairs(refused) do
        local _, code = os.capture(
            { root .. "/bin/ci", table.unpack(case) },
            { env = { PATH = os.getenv("PATH") }, stderr = "null" }
        )
        eq(code, 2, table.concat(case, " "))
    end

    -- Take the form of the client
    local _, code = os.capture(
        { root .. "/bin/ci", "machine", "extend", "run-a", "8h", "--json" },
        { env = { PATH = os.getenv("PATH") }, stderr = "null" }
    )
    eq(code, 0)
    fs.remove(root, { recursive = true })
end)
