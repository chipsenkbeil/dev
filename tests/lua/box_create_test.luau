--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local TARGETS = table.concat({
    '{"ok":true,"targets":[',
    '{"target":"linux-dev","os":"linux","machines":["example-box"],"image":"devbox","min_shape":null,"can_take_box_now":true,"reason":null},',
    '{"target":"linux-rust","os":"linux","machines":["example-box"],"image":"linux-rust","min_shape":"medium","can_take_box_now":false,"reason":"needs 8 GiB more"},',
    '{"target":"linux-mid","os":"linux","machines":["example-box"],"image":"mid","min_shape":"medium","can_take_box_now":true,"reason":null}]}',
}, "\n")

local SHAPES = table.concat({
    '{"ok":true,"default_shape":"medium","shapes":[',
    '{"name":"small","cpu":4,"memory_gib":8,"default":false,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":"last running slot"}]},',
    '{"target":"linux-mid","below_min":true,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]}]},',
    '{"name":"medium","cpu":8,"memory_gib":16,"default":true,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"wait","reason":"need 16GiB","warning":null}]},',
    '{"target":"linux-mid","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]}]},',
    '{"name":"large","cpu":12,"memory_gib":32,"default":false,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"never","reason":"needs 8 GiB more","warning":null}]},',
    '{"target":"linux-mid","below_min":false,"machines":[{"machine":"example-box","fits":"never","reason":"needs 8 GiB more","warning":null}]}]}],',
    '"cap":{"running":1,"running_max":3,"memory_limits_gib":16,"memory_max_gib":32},',
    '"machines":[{"name":"example-box","running":1,"memory_limits_gib":16,"new_box_room_gib":8,"reachable":true}]}',
}, "\n")

local CREATED =
    [[{"ok":true,"box":{"name":"proj-x1","state":"running","target":"linux-dev","machine":"example-box","shape":"medium","expires_at":null,"delete_after":null,"projects":[{"name":"proj","path":"/srv/projects/proj"}]}}]]

local LISTING = table.concat({
    '{"ok":true,"boxes":[',
    '{"name":"b1","state":"running","target":"linux-dev","machine":"example-box"},',
    '{"name":"b2","state":"stopped","target":"linux-dev","machine":"example-box"}]}',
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

local function env(root, extra)
    -- Set the defaults of a terminal session
    local set = {
        USER = "tester",
        NO_COLOR = "1",
        FAKE_DEV = "1",
        FAKE_TTY = "1",
        DEV_AGENT = "",
        PICK_LOG = root .. "/picks",
    }

    -- Overlay the caller's values
    for name, value in pairs(extra or {}) do
        set[name] = value
    end

    -- Hand back the options
    return { env = set }
end

local function lines_of(path)
    local lines = {}
    local text = fs.read(path) or ""
    for line in text:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

test("create asks for the target, then the shape, then creates", function()
    -- Offer targets and shapes and answer both pickers
    local root = sandbox({ targets = TARGETS, shapes = SHAPES, create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "--keep", "proj" },
        env(root, { FAKE_PICK = "linux-dev medium", CI_PROTOCOL = "134" })
    )

    -- Report the created box
    eq(code, 0)
    eq(out, "Created proj-x1 · linux-dev @ example-box · medium · kept · dev connect proj-x1\n")

    -- Ask ci for the targets, the shapes and then the box
    eq(lines_of(root .. "/log"), {
        "box targets --json",
        "box targets --target linux-dev --json",
        "box new --target linux-dev --shape medium --by human:tester --keep --json -- proj",
    })

    -- Show both pickers their rows
    eq(lines_of(root .. "/picks"), {
        "picker title=What should the proj box run? auto=nil note=example-box 8 GiB free",
        "linux-dev\tlinux-dev\tLinux · devbox\tfrom small\t@ example-box",
        "linux-rust\tlinux-rust\tLinux · linux-rust\tfrom medium\t@ example-box\t!needs 8 GiB more",
        "linux-mid\tlinux-mid\tLinux · mid\tfrom medium\t@ example-box",
        "picker title=Pick a shape for linux-dev on example-box auto=nil note=example-box 8 GiB free initial=medium",
        "small\tsmall\t4 CPU\t8 GiB\tlast running slot",
        "medium\tmedium\t8 CPU\t16 GiB\twaits for room",
        "large\tlarge\t12 CPU\t32 GiB\t\t!needs 8 GiB more",
    })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("at protocol 143 create reads the rows of target ls and the shapes of box targets", function()
    -- Offer the rows of two targets and the shapes and answer both pickers
    local row =
        '{"target":"%s","aliases":[],"machine":"example-box","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"small,medium*","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true}'
    local rows = '{"protocol":145,"commit":"0123456789ab","targets":['
        .. row:format("linux-dev")
        .. ","
        .. row:format("linux-mid")
        .. "]}"
    local root = sandbox({ target_ls = rows, shapes = SHAPES, create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "--keep", "proj" },
        env(root, { FAKE_PICK = "linux-dev medium", CI_PROTOCOL = "143" })
    )

    -- Report the created box
    eq(code, 0, out)
    eq(out, "Created proj-x1 · linux-dev @ example-box · medium · kept · dev connect proj-x1\n")

    -- Ask ci for the rows and shapes of every target, then of the picked one, then for the box
    eq(lines_of(root .. "/log"), {
        "target ls --json",
        "box targets --json",
        "target ls --json",
        "box targets --target linux-dev --json",
        "box new --target linux-dev --shape medium --by human:tester --keep --json -- proj",
    })

    -- Show both pickers their rows, with the os from the agent and the image verdict
    local picks = lines_of(root .. "/picks")
    eq(picks[2], "linux-dev\tlinux-dev\tLinux · ok\tfrom small\t@ example-box")
    eq(picks[3], "linux-mid\tlinux-mid\tLinux · ok\tfrom medium\t@ example-box")
    eq(picks[5], "small\tsmall\t4 CPU\t8 GiB\tlast running slot")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a shape below the target's minimum is greyed", function()
    -- Pick a target whose minimum is above the small shape
    local root = sandbox({ targets = TARGETS, shapes = SHAPES, create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "proj" },
        env(root, { FAKE_PICK = "linux-mid medium", CI_PROTOCOL = "134" })
    )
    eq(code, 0)

    -- Grey the small shape
    local picks = lines_of(root .. "/picks")
    eq(picks[6], "small\tsmall\t4 CPU\t8 GiB\t\t!below linux-mid's minimum")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--target skips both pickers and takes ci's default shape", function()
    -- Create a box with the target given
    local root = sandbox({ create = CREATED })
    local _, code =
        support.dev(root, { "machine", "new", "--target", "linux-dev", "proj" }, env(root))
    eq(code, 0)

    -- Pass no shape to ci and show no picker
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester --json -- proj" }
    )
    eq(lines_of(root .. "/picks"), {})

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--shape skips the second picker only", function()
    -- Create a box with the shape given and answer the target picker
    local root = sandbox({ targets = TARGETS, shapes = SHAPES, create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "--shape", "large", "proj" },
        env(root, { FAKE_PICK = "linux-dev", CI_PROTOCOL = "134" })
    )
    eq(code, 0)

    -- Ask ci for the targets once and create with the shape
    local log = lines_of(root .. "/log")
    eq(log[#log], "box new --target linux-dev --shape large --by human:tester --json -- proj")
    eq(#log, 2)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--arch passes the architecture to ci box create", function()
    -- Create a box with an architecture
    local root = sandbox({ create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "--arch", "aarch64", "--target", "linux-dev", "proj" },
        env(root)
    )
    eq(code, 0)

    -- Pass the architecture to ci
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --arch aarch64 --by human:tester --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--priority passes the flag to ci box create", function()
    -- Create a box with priority
    local root = sandbox({ create = CREATED })
    local _, code = support.dev(root, {
        "machine",
        "new",
        "--wait",
        "30m",
        "--priority",
        "--keep",
        "--target",
        "linux-dev",
        "proj",
    }, env(root))
    eq(code, 0)

    -- Pass the flag to ci after --keep and before --wait
    eq(lines_of(root .. "/log"), {
        "box create --target linux-dev --by human:tester --keep --priority --wait 30m --json -- proj",
    })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("without --priority ci gets no --priority flag", function()
    -- Create a box with no priority
    local root = sandbox({ create = CREATED })
    local _, code =
        support.dev(root, { "machine", "new", "--target", "linux-dev", "proj" }, env(root))
    eq(code, 0)

    -- Pass no priority to ci
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("machine new completes --priority", function()
    -- Complete the flags of machine new
    local root = sandbox({})
    local out = os.capture(
        { runtime.exe, "__complete", "--", "machine", "new", "--" },
        { cwd = root, stderr = "null" }
    )

    -- Offer --priority
    ok(out:find("--priority", 1, true))

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("without --arch ci gets no --arch flag", function()
    -- Create a box with no architecture
    local root = sandbox({ create = CREATED })
    local _, code =
        support.dev(root, { "machine", "new", "--target", "linux-dev", "proj" }, env(root))
    eq(code, 0)

    -- Pass no architecture to ci
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("create at a terminal falls back to LOGNAME when USER is unset", function()
    -- Create a box with USER unset and LOGNAME set
    local root = sandbox({ create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "proj" },
        env(root, { FAKE_TTY = "1", USER = "", DEV_AGENT = "", LOGNAME = "tester2" })
    )
    eq(code, 0)

    -- Label the box with LOGNAME
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester2 --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("without a terminal there are no pickers and ci applies its defaults", function()
    -- Create a box with no terminal
    local root = sandbox({ create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "proj" },
        env(root, { FAKE_TTY = "0", DEV_AGENT = "dotfiles/runner/x" })
    )
    eq(code, 0)

    -- Report the created box
    eq(out, "Created proj-x1 · linux-dev @ example-box · medium · kept · dev connect proj-x1\n")

    -- Leave the target and shape to ci
    eq(lines_of(root .. "/log"), { "box create --by dotfiles/runner/x --json -- proj" })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("create labels the box with DEV_AGENT when --by is missing", function()
    -- Create a box as an agent with no --by
    local root = sandbox({ create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "proj" },
        env(root, { DEV_AGENT = "dotfiles/runner/x" })
    )
    eq(code, 0)

    -- Label the box with the agent
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by dotfiles/runner/x --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--by wins over DEV_AGENT", function()
    -- Create a box as an agent with a --by
    local root = sandbox({ create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--by", "agent:y", "proj" },
        env(root, { DEV_AGENT = "dotfiles/runner/x" })
    )
    eq(code, 0)

    -- Label the box with the --by
    eq(lines_of(root .. "/log"), { "box create --target linux-dev --by agent:y --json -- proj" })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("create without a terminal or DEV_AGENT refuses and names --by human:$USER", function()
    -- Create a box with no terminal and no agent
    local root = sandbox({ create = CREATED })
    local out, code = support.dev(root, { "machine", "new", "proj" }, env(root, { FAKE_TTY = "0" }))

    -- Refuse and name the flag to pass
    eq(code, 1)
    eq(out:find("--by human:$USER", 1, true) ~= nil, true)

    -- Ask ci for nothing
    eq(lines_of(root .. "/log"), {})

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("cancelling a picker exits 1 and creates nothing", function()
    -- Cancel the first picker
    local root = sandbox({ targets = TARGETS, shapes = SHAPES, create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "proj" },
        env(root, { FAKE_PICK = "CANCEL", CI_PROTOCOL = "134" })
    )
    eq(code, 1)

    -- Leave out any create call
    for _, line in ipairs(lines_of(root .. "/log")) do
        eq(line:find("box new", 1, true), nil)
    end

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a target that waits for room can be picked and says why", function()
    -- Rename a target and add a shape row that waits for room
    local waiting = TARGETS:gsub('"linux%-rust"', '"linux-wait"')
    local shapes = SHAPES:gsub(
        '"linux%-mid","below_min":false,"machines":%[{"machine":"example%-box","fits":"start"',
        '"linux-wait","below_min":false,"machines":[{"machine":"example-box","fits":"wait","reason":"need 16GiB","warning":null}]},\n{"target":"linux-mid","below_min":false,"machines":[{"machine":"example-box","fits":"start"',
        1
    )

    -- Pick the waiting target
    local root = sandbox({ targets = waiting, shapes = shapes, create = CREATED })
    local _, code = support.dev(
        root,
        { "machine", "new", "proj" },
        env(root, { FAKE_PICK = "linux-wait medium", CI_PROTOCOL = "134" })
    )
    eq(code, 0)

    -- Say why the target waits
    local picks = lines_of(root .. "/picks")
    eq(
        picks[3],
        "linux-wait\tlinux-wait\tLinux · linux-wait\tfrom medium\t@ example-box\twaits for room · needs 8 GiB more"
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("when no target fits, dev names the running box to stop", function()
    -- Offer one target that cannot take a box now
    local only = table.concat({
        '{"ok":true,"targets":[',
        '{"target":"linux-rust","os":"linux","machines":["example-box"],"image":"linux-rust","min_shape":"medium","can_take_box_now":false,"reason":"needs 8 GiB more"}]}',
    }, "\n")

    -- Create a box when no target fits
    local root = sandbox({ targets = only, shapes = SHAPES, ls = LISTING, create = CREATED })
    local out, code =
        support.dev(root, { "machine", "new", "proj" }, env(root, { CI_PROTOCOL = "134" }))

    -- Refuse and name the running box to stop
    eq(code, 1)
    eq(out, "No target fits now. Stop a running box to make room: b1.\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a machine ci could not ask makes every shape unpickable", function()
    -- Make every shape unknown to fit
    local down = SHAPES:gsub('"fits":"start"', '"fits":null'):gsub('"fits":"wait"', '"fits":null')
    local root = sandbox({ targets = TARGETS, shapes = down, ls = LISTING, create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "proj" },
        env(root, { FAKE_PICK = "linux-dev", CI_PROTOCOL = "134" })
    )

    -- Refuse and name the running box to stop
    eq(code, 1)
    eq(out, "No shape of linux-dev fits now. Stop a running box to make room: b1.\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("dev picks every ci form by the client protocol for box new", function()
    -- Create a box through a protocol 134 client
    local root = sandbox({ targets = TARGETS, shapes = SHAPES, create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "proj" },
        env(root, { CI_PROTOCOL = "134" })
    )
    eq(code, 0, out)

    -- Ask ci the new way, with the protocol read once
    eq(lines_of(root .. "/log"), { "box new --target linux-dev --by human:tester --json -- proj" })
    eq(lines_of(root .. "/log.version"), { "version" })

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("dev passes every ci time flag a duration with a unit for a box lifetime", function()
    -- Hand the old form whole hours bare
    local root = sandbox({ create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "8", "--wait", "30", "proj" },
        env(root)
    )
    eq(code, 0, out)
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester --ttl 8 --wait 30s --json -- proj" }
    )

    -- Hand the old form a duration as its hours
    fs.remove(root, { recursive = true })
    root = sandbox({ create = CREATED })
    out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "90m", "proj" },
        env(root)
    )
    eq(code, 0, out)
    eq(
        lines_of(root .. "/log"),
        { "box create --target linux-dev --by human:tester --ttl 2 --json -- proj" }
    )

    -- Hand the new form hours with an h and a wait with its unit
    fs.remove(root, { recursive = true })
    root = sandbox({ create = CREATED })
    out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "8", "--wait", "30", "proj" },
        env(root, { CI_PROTOCOL = "134" })
    )
    eq(code, 0, out)
    eq(
        lines_of(root .. "/log"),
        { "box new --target linux-dev --by human:tester --ttl 8h --wait 30s --json -- proj" }
    )

    -- Hand the new form a duration as given
    fs.remove(root, { recursive = true })
    root = sandbox({ create = CREATED })
    out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "1h30m", "proj" },
        env(root, { CI_PROTOCOL = "134" })
    )
    eq(code, 0, out)
    eq(
        lines_of(root .. "/log"),
        { "box new --target linux-dev --by human:tester --ttl 1h30m --json -- proj" }
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a box lifetime the ci client cannot take is a usage error before ci runs", function()
    -- Refuse a word on the old form and name the value
    local root = sandbox({ create = CREATED })
    local out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "soon", "proj" },
        env(root)
    )
    eq(code, 2)
    local refusal = "The `--ttl` value must be whole hours or terms such as 1h30m, not soon."
    ok(out:find(refusal, 1, true), out)

    -- Refuse zero and a word on the new form too
    for _, given in ipairs({ "0", "soon" }) do
        out, code = support.dev(
            root,
            { "machine", "new", "--target", "linux-dev", "--ttl", given, "proj" },
            env(root, { CI_PROTOCOL = "134" })
        )
        eq(code, 2, out)
    end

    -- Run no create
    eq(lines_of(root .. "/log"), {})

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("--ttl with --keep is a usage error even when ci gives no protocol", function()
    -- Put a ci on the path that fails every call, the protocol read included
    local root = sandbox({ create = CREATED })
    assert(fs.write(root .. "/bin/ci", "#!/bin/sh\nexit 127\n"))
    assert(os.run({ "chmod", "755", root .. "/bin/ci" }) == 0, "chmod failed")

    -- Ask for both flags
    local out, code = support.dev(
        root,
        { "machine", "new", "--target", "linux-dev", "--ttl", "8", "--keep", "proj" },
        env(root)
    )

    -- Expect the usage error and no word about the protocol
    eq(code, 2, out)
    ok(out:find("--ttl and --keep cannot be combined", 1, true), out)
    eq(out:find("protocol", 1, true), nil, out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)
