--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")

local ENV = { env = { USER = "tester", NO_COLOR = "1", CI_PROTOCOL = "134" } }
local SPLIT_ENV = { env = { USER = "tester", NO_COLOR = "1", CI_PROTOCOL = "143" } }

local TARGET_LS = table.concat({
    '{"protocol":145,"commit":"0123456789ab","targets":[',
    '{"target":"linux-dev","aliases":["dev"],"machine":"example-box","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"small,medium*","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true},',
    '{"target":"linux-dev","aliases":["dev"],"machine":"lab","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"-","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true},',
    '{"target":"linux-rust","aliases":[],"machine":"example-box","kind":"incus","arch":"x86_64","vm":false,"vm_pinned_only":false,"shapes":"medium*,large","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true},',
    '{"target":"mac-dev","aliases":["mac"],"machine":"mac1","kind":"tart","arch":"aarch64","vm":true,"vm_pinned_only":false,"shapes":"large","image":"ok","reachable":true,"agent":"macos-aarch64 (fleet, built 3d ago, rev 89abcdef0123)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true},',
    '{"target":"freebsd-dev","aliases":[],"machine":"example-box","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"-","image":"ok","reachable":null,"agent":"freebsd-x86_64 (fleet, built 3d ago, rev 89abcdef0123)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true}]}',
}, "\n")

local SPLIT_SHAPES = table.concat({
    '{"ok":true,"default_shape":"medium","shapes":[',
    '{"name":"small","cpu":4,"memory_gib":8,"default":false,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]},',
    '{"target":"linux-rust","below_min":true,"machines":[{"machine":"example-box","fits":"never","reason":"below the minimum","warning":null}]},',
    '{"target":"mac-dev","below_min":true,"machines":[{"machine":"mac1","fits":"never","reason":"below the minimum","warning":null}]}]},',
    '{"name":"medium","cpu":8,"memory_gib":16,"default":true,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]},',
    '{"target":"linux-rust","below_min":false,"machines":[{"machine":"example-box","fits":"wait","reason":"needs 8 GiB more","warning":null}]},',
    '{"target":"mac-dev","below_min":true,"machines":[{"machine":"mac1","fits":"never","reason":"below the minimum","warning":null}]}]},',
    '{"name":"large","cpu":12,"memory_gib":32,"default":false,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"never","reason":"needs 8 GiB more","warning":null}]},',
    '{"target":"linux-rust","below_min":false,"machines":[{"machine":"example-box","fits":"never","reason":"needs 8 GiB more","warning":null}]},',
    '{"target":"mac-dev","below_min":false,"machines":[{"machine":"mac1","fits":"start","reason":null,"warning":null}]}]}],',
    '"cap":{"running":1,"running_max":3,"memory_limits_gib":16,"memory_max_gib":32},',
    '"machines":[{"name":"example-box","running":1,"memory_limits_gib":16,"new_box_room_gib":8,"reachable":true},{"name":"mac1","running":0,"memory_limits_gib":0,"new_box_room_gib":20,"reachable":true}]}',
}, "\n")

local TARGETS = table.concat({
    '{"ok":true,"targets":[',
    '{"target":"linux-dev","os":"linux","machines":["example-box"],"image":"devbox","min_shape":null,"can_take_box_now":true,"reason":null},',
    '{"target":"linux-rust","os":"linux","machines":["example-box"],"image":"linux-rust","min_shape":"medium","can_take_box_now":false,"reason":"needs 8 GiB more"},',
    '{"target":"mac-dev","os":"macos","machines":["mac1"],"image":"macos-box","min_shape":"large","can_take_box_now":true,"reason":null}]}',
}, "\n")

local SHAPES = table.concat({
    '{"ok":true,"default_shape":"medium","shapes":[',
    '{"name":"medium","cpu":8,"memory_gib":16,"default":true,"targets":[]},',
    '{"name":"small","cpu":4,"memory_gib":8,"default":false,"targets":[]},',
    '{"name":"large","cpu":12,"memory_gib":32,"default":false,"targets":[]}],',
    '"cap":{"running":1,"running_max":3,"memory_limits_gib":16,"memory_max_gib":32},',
    '"machines":[{"name":"example-box","running":1,"memory_limits_gib":16,"new_box_room_gib":8,"reachable":true},{"name":"mac1","running":0,"memory_limits_gib":0,"new_box_room_gib":20,"reachable":true}]}',
}, "\n")

local function sandbox(files)
    -- Make an empty project
    local root = support.sandbox({}, {})

    -- Write each answer on one line
    for name, body in pairs(files) do
        assert(fs.write(root .. "/" .. name .. ".json", (body:gsub("\n", "")) .. "\n"))
    end

    -- Stand in for ci
    support.fake_ci(root)
    return root
end

local function columns(line)
    local cells, rest = {}, (line:gsub("^%s+", ""))
    while true do
        local at, stop = rest:find("  +")
        if not at then
            cells[#cells + 1] = rest
            return cells
        end
        cells[#cells + 1] = rest:sub(1, at - 1)
        rest = rest:sub(stop + 1)
    end
end

local function split(out)
    local lines = {}
    for line in out:gmatch("[^\n]*\n") do
        lines[#lines + 1] = line:sub(1, -2)
    end
    return lines
end

test("targets groups by machine and shows each NOW state", function()
    -- List the targets
    local root = sandbox({ targets = TARGETS, shapes = SHAPES })
    local out, code = support.dev(root, { "machine", "targets" }, ENV)
    eq(code, 0)
    local lines = split(out)

    -- Group the first machine's targets under its room
    eq(columns(lines[1]), { "example-box", "8 GiB free · 2 more boxes" })
    eq(columns(lines[2]), { "TARGET", "OS", "IMAGE", "MIN SHAPE", "NOW" })
    eq(columns(lines[3]), { "linux-dev", "Linux", "devbox", "small", "✓ fits" })
    eq(columns(lines[4]), { "linux-rust", "Linux", "linux-rust", "medium", "needs 8 GiB more" })

    -- Group the second machine's targets under its room
    eq(lines[5], "")
    eq(columns(lines[6]), { "mac1", "20 GiB free · 2 more boxes" })
    eq(columns(lines[8]), { "mac-dev", "macOS", "macos-box", "large", "✓ fits" })
    eq(#lines, 8)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets reads the structured list and --json prints ci's document", function()
    -- List the targets as JSON
    local root = sandbox({ targets = TARGETS, shapes = SHAPES })
    local out, code = support.dev(root, { "machine", "targets", "--json" }, ENV)
    eq(code, 0)

    -- Print ci's document
    eq(out, (TARGETS:gsub("\n", "")) .. "\n")

    -- Ask ci for the targets alone
    local log = assert(fs.read(root .. "/log"))
    eq(log, "box targets --json\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test(
    "a client from 134 to 142 gets the one box targets call and the version is read once",
    function()
        -- Ask protocol 134 and 142 clients for box targets
        for _, protocol in ipairs({ "134", "142" }) do
            local root = sandbox({ targets = TARGETS, shapes = SHAPES })
            local out, code = support.dev(
                root,
                { "machine", "targets", "--json" },
                { env = { CI_PROTOCOL = protocol } }
            )
            eq(code, 0, out)
            eq(out, (TARGETS:gsub("\n", "")) .. "\n")
            eq(assert(fs.read(root .. "/log")), "box targets --json\n")
            eq(assert(fs.read(root .. "/log.version")), "version\n")
            fs.remove(root, { recursive = true })
        end
    end
)

test("at protocol 143 targets reads target ls and box targets and prints the same table", function()
    -- List the targets
    local root = sandbox({ target_ls = TARGET_LS, shapes = SPLIT_SHAPES })
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)
    eq(code, 0, out)
    local lines = split(out)

    -- Group each machine's targets under its room, leave out the targets that make no boxes
    eq(columns(lines[1]), { "example-box", "8 GiB free · 2 more boxes" })
    eq(columns(lines[2]), { "TARGET", "OS", "IMAGE", "MIN SHAPE", "NOW" })
    eq(columns(lines[3]), { "linux-dev", "Linux", "ok", "small", "✓ fits" })
    eq(columns(lines[4]), { "linux-rust", "Linux", "ok", "medium", "needs 8 GiB more" })
    eq(lines[5], "")
    eq(columns(lines[6]), { "mac1", "20 GiB free · 2 more boxes" })
    eq(columns(lines[8]), { "mac-dev", "macOS", "ok", "large", "✓ fits" })
    eq(#lines, 8)

    -- Ask for the rows and then the shapes
    eq(assert(fs.read(root .. "/log")), "target ls --json\nbox targets --json\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 --json prints the target ls document", function()
    -- List the targets as JSON
    local root = sandbox({ target_ls = TARGET_LS, shapes = SPLIT_SHAPES })
    local out, code = support.dev(root, { "machine", "targets", "--json" }, SPLIT_ENV)
    eq(code, 0, out)

    -- Print the rows' document alone
    eq(out, (TARGET_LS:gsub("\n", "")) .. "\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 a barred machine and a drained target cannot take a box now", function()
    -- Drain one target and hold the machine of another
    local rows = TARGET_LS
        :gsub('("target":"linux%-dev".-"drained":)null', '%1"since 5m ago: image swap"', 1)
        :gsub('("target":"mac%-dev".-"held":)null', '%1"since 1h ago: no Mac jobs"', 1)
    local root = sandbox({ target_ls = rows, shapes = SPLIT_SHAPES })
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)
    eq(code, 0, out)
    local lines = split(out)

    -- Say why each cannot take a box
    eq(columns(lines[3]), { "linux-dev", "Linux", "ok", "small", "since 5m ago: image swap" })
    eq(columns(lines[8]), { "mac-dev", "macOS", "ok", "large", "since 1h ago: no Mac jobs" })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 a failed target ls exits with ci's code and prints its message", function()
    -- Make ci fail the rows
    local root = sandbox({
        target_ls = '{"ok":false,"error":{"message":"the targets are unavailable"}}',
        shapes = SPLIT_SHAPES,
    })
    assert(fs.write(root .. "/rc", "4"))

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)

    -- Exit with ci's code and print its message
    eq(code, 4)
    eq(out, "dev machine targets: the targets are unavailable\n")
    eq(assert(fs.read(root .. "/log")), "target ls --json\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 a failed box targets exits with ci's code and prints its message", function()
    -- Let the rows through and fail the shapes alone
    local root = sandbox({
        target_ls = TARGET_LS,
        shapes = '{"ok":false,"error":{"message":"the shapes are unavailable"}}',
    })
    assert(fs.write(root .. "/rc_shapes", "3"))

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)

    -- Exit with ci's code and print its message
    eq(code, 3)
    eq(out, "dev machine targets: the shapes are unavailable\n")
    eq(assert(fs.read(root .. "/log")), "target ls --json\nbox targets --json\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 a box targets with no ok document ends the run", function()
    -- Let ci answer the shapes with a document that is not ok
    local root = sandbox({ target_ls = TARGET_LS, shapes = '{"protocol":145}' })

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)

    -- Name the command that printed no ok document
    eq(code, 1)
    eq(out, "The command `ci box targets` printed no ok document.\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 a target that is not usable cannot take a box now", function()
    -- Mark the linux-dev row unusable though its shape would start
    local rows = TARGET_LS:gsub('("target":"linux%-dev".-"usable":)true', "%1false", 1)
    local root = sandbox({ target_ls = rows, shapes = SPLIT_SHAPES })
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)
    eq(code, 0, out)

    -- Say it is not usable
    eq(columns(split(out)[3]), { "linux-dev", "Linux", "ok", "small", "not usable" })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("the target ls rows of the fakes carry the fields ci documents", function()
    -- Decode each row of the fixture
    local rows = json.decode((TARGET_LS:gsub("\n", ""))).targets

    -- List the fields that ci documents for a target row, in sorted order
    local documented = {
        "agent",
        "aliases",
        "arch",
        "attention",
        "drained",
        "held",
        "image",
        "kind",
        "machine",
        "over_disk",
        "reachable",
        "shapes",
        "target",
        "usable",
        "vm",
        "vm_pinned_only",
    }

    -- Hold every row to exactly those fields
    for _, row in ipairs(rows) do
        local names = {}
        for name in pairs(row) do
            names[#names + 1] = name
        end
        table.sort(names)
        eq(names, documented)
    end
end)

test("at protocol 143 a target ls with no targets list ends the run", function()
    -- Let ci answer with a document that holds no targets
    local root =
        sandbox({ target_ls = '{"protocol":145,"commit":"0123456789ab"}', shapes = SPLIT_SHAPES })

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, SPLIT_ENV)

    -- Name the command that printed no document
    eq(code, 1)
    eq(out, "The command `ci target ls --json` printed no targets document.\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets says when ci lists none", function()
    -- List the targets of a ci with none
    local root = sandbox({ targets = '{"ok":true,"targets":[]}', shapes = SHAPES })
    local out, code = support.dev(root, { "machine", "targets" }, ENV)
    eq(code, 0)

    -- Say there are no targets
    eq(out, "no targets\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets refuses an argument", function()
    -- List the targets with an extra word
    local root = sandbox({ targets = TARGETS, shapes = SHAPES })
    local _, code = support.dev(root, { "machine", "targets", "extra" }, ENV)

    -- Refuse the word
    eq(code, 2)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets after a shapes-only failure exits with ci's code and prints its message", function()
    -- Make ci fail the shapes request
    local root = sandbox({
        targets = TARGETS,
        shapes = '{"ok":false,"error":{"message":"the shapes are unavailable"}}',
    })
    assert(fs.write(root .. "/rc", "3"))

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, ENV)

    -- Exit with ci's code and print its message
    eq(code, 3)
    eq(out, "dev machine targets: the shapes are unavailable\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets after both requests failed prints both messages and ci's code", function()
    -- Make ci fail both requests
    local root = sandbox({
        targets = '{"ok":false,"error":{"message":"the targets are unavailable"}}',
        shapes = '{"ok":false,"error":{"message":"the shapes are unavailable"}}',
    })
    assert(fs.write(root .. "/rc", "4"))

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, ENV)

    -- Exit with ci's code and print both messages
    eq(code, 4)
    eq(
        out,
        table.concat({
            "dev machine targets: the targets are unavailable",
            "dev machine targets: the shapes are unavailable",
            "",
        }, "\n")
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("targets after empty output with a non-zero exit prints nothing and ci's code", function()
    -- Make ci print nothing and fail
    local root = sandbox({ targets = "", shapes = "" })
    assert(fs.write(root .. "/rc", "5"))

    -- List the targets
    local out, code = support.dev(root, { "machine", "targets" }, ENV)

    -- Exit with ci's code and print nothing
    eq(code, 5)
    eq(out, "")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)
