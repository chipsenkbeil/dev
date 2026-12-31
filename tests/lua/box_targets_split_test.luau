--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local box = require("@dev/cmd/box")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local STUB = table.concat({
    "#!/bin/sh",
    'dir=$(dirname "$0")',
    'echo "$*" >>"$dir/calls"',
    'case "$*" in',
    "--json\\ --version) echo '{\"protocol\":147}' ;;",
    '"target ls --json") cat "$dir/target_ls" ;;',
    '*) cat "$dir/shapes" ;;',
    "esac",
    "",
}, "\n")

local ROWS = table.concat({
    '{"protocol":145,"commit":"0123456789ab","targets":[',
    '{"target":"linux-dev","aliases":["dev","ld"],"machine":"example-box","kind":"incus","arch":"x86_64","vm":true,"vm_pinned_only":false,"shapes":"small,medium*","image":"ok","reachable":null,"agent":"linux-x86_64 (nix, rev 0123456789ab)","attention":null,"drained":null,"held":null,"over_disk":null,"usable":true},',
    '{"target":"linux-rust","aliases":[],"machine":"example-box","kind":"incus","arch":"x86_64","vm":false,"vm_pinned_only":false,"shapes":"medium*","image":"ok","reachable":null,"agent":"no agent","attention":null,"drained":null,"held":null,"over_disk":null,"usable":false}]}',
}, "")

local SHAPES = table.concat({
    '{"ok":true,"default_shape":"medium","shapes":[',
    '{"name":"medium","cpu":8,"memory_gib":16,"default":true,"targets":[',
    '{"target":"linux-dev","below_min":false,"machines":[{"machine":"example-box","fits":"start","reason":null,"warning":null}]}]}],',
    '"cap":{},"machines":[]}',
}, "")

local function install()
    -- Put a fake ci that answers both calls first on the path
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    assert(fs.write(bin .. "/target_ls", ROWS .. "\n"))
    assert(fs.write(bin .. "/shapes", SHAPES .. "\n"))
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }
    return bin
end

local function calls(bin)
    -- The protocol is read once per process, so only the first test sees its call
    return (assert(fs.read(bin .. "/calls")):gsub("%-%-json %-%-version\n", "", 1))
end

test("a target named by an alias picks its rows and passes its own name to box targets", function()
    -- Ask for the target by an alias
    local saved = os.defaults.env
    local bin = install()
    local targets, shapes, raw = box.ci_targets("new", { target = "ld" })

    -- Keep only the aliased target's row and hand the target's name to ci
    eq(#targets.targets, 1)
    eq(targets.targets[1].target, "linux-dev")
    eq(targets.targets[1].machines, { "example-box" })
    eq(shapes.shapes[1].name, "medium")
    eq(calls(bin), "target ls --json\nbox targets --target linux-dev --json\n")
    eq(raw, ROWS .. "\n" .. SHAPES .. "\n")
    os.defaults.env = saved
end)

test("a target named by its own name picks its rows", function()
    -- Ask for the target by name
    local saved = os.defaults.env
    local bin = install()
    local targets = box.ci_targets("new", { target = "linux-dev" })

    -- Pass the name through and keep one target
    eq(#targets.targets, 1)
    eq(calls(bin), "target ls --json\nbox targets --target linux-dev --json\n")
    os.defaults.env = saved
end)

test("a target no row names goes to box targets as given and yields no target", function()
    -- Ask for a target that no row names
    local saved = os.defaults.env
    local bin = install()
    local targets = box.ci_targets("new", { target = "nope" })

    -- Let ci answer for it and keep none
    eq(#targets.targets, 0)
    eq(calls(bin), "target ls --json\nbox targets --target nope --json\n")
    os.defaults.env = saved
end)

test("a target with no shape entry makes no boxes and is left out", function()
    -- List every target
    local saved = os.defaults.env
    install()
    local targets = box.ci_targets("targets")

    -- Keep the one whose shapes name it, with its os from the agent
    eq(#targets.targets, 1)
    eq(targets.targets[1].target, "linux-dev")
    eq(targets.targets[1].os, "linux")
    eq(targets.targets[1].min_shape, "medium")
    eq(targets.targets[1].can_take_box_now, true)
    os.defaults.env = saved
end)
