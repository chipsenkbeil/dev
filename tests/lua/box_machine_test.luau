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
        boxes = NAMES,
        machines = NAMES,
    }) do
        assert(fs.write(root .. "/" .. name .. ".json", body .. "\n"))
    end

    -- Stand in for ci
    support.fake_ci(root)
    return root
end

local function env(root, protocol)
    return {
        env = {
            USER = "tester",
            DEV_AGENT = "",
            NO_COLOR = "1",
            FAKE_DEV = "1",
            FAKE_TTY = "1",
            PICK_LOG = root .. "/picks",
            CI_PROTOCOL = protocol,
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

local COMMANDS = {
    { "machine", "ls", "--json" },
    { "machine", "show", "run-a" },
    { "machine", "stop", "run-a" },
    { "machine", "resume", "run-a" },
    { "machine", "new", "--target", "linux-dev", "proj" },
    { "machine", "rm", "run-a", "-y" },
    { "machine", "tools", "install", "run-a" },
}

local function group_calls(group)
    return {
        group .. " ls --json",
        group .. " show run-a --json",
        group .. " stop run-a --json",
        group .. " resume run-a --json",
        group .. " new --target linux-dev --by human:tester --json -- proj",
        group .. " rm run-a --json",
        group .. " tools install run-a --json",
    }
end

test("dev machine calls ci machine at protocol 150 and ci box below it", function()
    -- Run each command through a protocol 150 client and the one below it
    for protocol, group in pairs({ ["150"] = "machine", ["149"] = "box" }) do
        local root = sandbox()
        for _, args in ipairs(COMMANDS) do
            local out, code = support.dev(root, args, env(root, protocol))
            eq(code, 0, out)
        end

        -- Ask ci for the group word that client knows, with the flags each call had
        eq(lines_of(root .. "/log"), group_calls(group))
        fs.remove(root, { recursive = true })
    end
end)

test("dev machine new passes size and reads machine sizes at protocol 150", function()
    -- Create a box and list the targets through a protocol 150 client
    local root = sandbox()
    local args = { "machine", "new", "--target", "linux-dev", "--shape", "medium", "proj" }
    local out, code = support.dev(root, args, env(root, "150"))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "targets", "--json" }, env(root, "150"))
    eq(code, 0, out)

    -- Pass --size and ask for the sizes
    eq(lines_of(root .. "/log"), {
        "machine new --target linux-dev --size medium --by human:tester --json -- proj",
        "target ls --json",
        "machine sizes --json",
    })
    fs.remove(root, { recursive = true })

    -- Pass --shape and ask for the box targets below it
    root = sandbox()
    out, code = support.dev(root, args, env(root, "149"))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "targets", "--json" }, env(root, "149"))
    eq(code, 0, out)
    eq(lines_of(root .. "/log"), {
        "box new --target linux-dev --shape medium --by human:tester --json -- proj",
        "target ls --json",
        "box targets --json",
    })
    fs.remove(root, { recursive = true })
end)

test("the shape picker asks machine sizes for the picked target at protocol 150", function()
    -- Create a box through the pickers of a protocol 150 client
    local root = sandbox()
    local picked = env(root, "150")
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
    -- Let a protocol 150 client's ci answer the sizes with a document that is not ok
    local root = sandbox()
    assert(fs.write(root .. "/shapes.json", '{"protocol":145}\n'))
    local out, code = support.dev(root, { "machine", "targets" }, env(root, "150"))

    -- Name the command that printed no ok document
    eq(code, 1, out)
    eq(out, "The command `ci machine sizes` printed no ok document.\n")
    fs.remove(root, { recursive = true })
end)

test("extend passes the lifetime as a word at protocol 150", function()
    -- Extend a box by hours and then keep it, through a protocol 150 client
    local root = sandbox()
    local out, code =
        support.dev(root, { "machine", "extend", "run-a", "--ttl", "8" }, env(root, "150"))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "extend", "run-a", "--keep" }, env(root, "150"))
    eq(code, 0, out)
    eq(lines_of(root .. "/log"), {
        "machine extend run-a 8h --json",
        "machine extend run-a keep --json",
    })
    fs.remove(root, { recursive = true })

    -- Pass --ttl and --keep to a client below it
    root = sandbox()
    out, code = support.dev(root, { "machine", "extend", "run-a", "--ttl", "8" }, env(root, "149"))
    eq(code, 0, out)
    out, code = support.dev(root, { "machine", "extend", "run-a", "--keep" }, env(root, "149"))
    eq(code, 0, out)
    eq(lines_of(root .. "/log"), {
        "box extend run-a --ttl 8h --json",
        "box extend run-a --keep --json",
    })
    fs.remove(root, { recursive = true })
end)

test("move replaces retag at protocol 150 and prints the same line", function()
    -- Move a box through a protocol 150 client
    local root = sandbox()
    local args = { "machine", "retag", "run-a", "--target", "linux-dev" }
    local out, code = support.dev(root, args, env(root, "150"))
    eq(code, 0, out)
    eq(out, "retagged run-a to linux-dev\n")
    eq(lines_of(root .. "/log"), { "machine move run-a linux-dev --json" })

    -- Name the word in use when ci answers with no retagged box
    assert(fs.write(root .. "/retag.json", '{"ok":true}\n'))
    out, code = support.dev(root, args, env(root, "150"))
    ok(code ~= 0, out)
    ok(out:find("The command `ci machine move` printed no box.", 1, true), out)
    fs.remove(root, { recursive = true })

    -- Retag through a client below it
    root = sandbox()
    out, code = support.dev(root, args, env(root, "149"))
    eq(code, 0, out)
    eq(out, "retagged run-a to linux-dev\n")
    eq(lines_of(root .. "/log"), { "box retag run-a --target linux-dev --json" })
    assert(fs.write(root .. "/retag.json", '{"ok":true}\n'))
    out, code = support.dev(root, args, env(root, "149"))
    ok(code ~= 0, out)
    ok(out:find("The command `ci box retag` printed no box.", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("completion asks ci for machines at protocol 150 and boxes below it", function()
    -- Complete a box name through a protocol 150 client and the one below it
    for protocol, kind in pairs({ ["150"] = "machines", ["149"] = "boxes" }) do
        local root = sandbox()
        local out, code =
            support.dev(root, { "__complete", "--", "machine", "show", "" }, env(root, protocol))
        eq(code, 0, out)

        -- Offer the names ci printed, after asking for the kind that client knows
        ok(out:find("run-a\tmedium", 1, true), out)
        eq(lines_of(root .. "/log"), { "__complete " .. kind })
        fs.remove(root, { recursive = true })
    end
end)

test("the fake ci refuses the other protocol's words with 2", function()
    -- Call each form through a client that does not speak it
    local root = sandbox()
    local refused = {
        { "149", { "machine", "ls", "--json" } },
        { "149", { "machine", "sizes", "--json" } },
        { "149", { "machine", "move", "run-a", "linux-dev", "--json" } },
        { "150", { "box", "ls", "--json" } },
        { "150", { "box", "targets", "--json" } },
        { "150", { "box", "retag", "run-a", "--target", "linux-dev", "--json" } },
        { "150", { "box", "extend", "run-a", "8h", "--json" } },
        { "150", { "machine", "move", "run-a", "--target", "linux-dev", "--json" } },
        { "150", { "machine", "extend", "run-a", "--ttl", "8h", "--json" } },
        { "150", { "machine", "extend", "run-a", "--keep", "--json" } },
        { "150", { "machine", "new", "--shape", "medium", "--json" } },
        { "149", { "box", "new", "--size", "medium", "--json" } },
        { "149", { "box", "extend", "run-a", "8h", "--json" } },
    }
    for _, case in ipairs(refused) do
        local _, code = os.capture(
            { root .. "/bin/ci", table.unpack(case[2]) },
            { env = { PATH = os.getenv("PATH"), CI_PROTOCOL = case[1] }, stderr = "null" }
        )
        eq(code, 2, `{case[1]} {table.concat(case[2], " ")}`)
    end

    -- Take the forms of the matching protocol
    local _, code = os.capture(
        { root .. "/bin/ci", "machine", "extend", "run-a", "8h", "--json" },
        { env = { PATH = os.getenv("PATH"), CI_PROTOCOL = "150" }, stderr = "null" }
    )
    eq(code, 0)
    fs.remove(root, { recursive = true })
end)
