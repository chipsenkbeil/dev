--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local ciclient = require("@dev/ciclient")
local support = require("./support")

local STUB = table.concat({
    "#!/bin/sh",
    'dir=$(dirname "$0")',
    'echo "$*" >>"$dir/calls"',
    "echo '{\"protocol\":150}'",
    "",
}, "\n")

local LISTING = '{"ok":true,"boxes":[]}\n'

test("a protocol 150 client speaks machine and an older client speaks box", function()
    -- Put a fake protocol 150 ci first on the path
    local saved = os.defaults.env
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

    -- Ask for the machine words and the forms that came earlier, and count one read
    eq(ciclient.MACHINE_PROTOCOL, 150)
    eq(ciclient.machine_words(), true)
    eq(ciclient.new_forms(), true)
    eq(ciclient.split_targets(), true)
    eq(fs.read(bin .. "/calls"), "--json --version\n")
    os.defaults.env = saved

    -- List the boxes through a client one protocol below, which calls ci box
    local root = support.sandbox({}, {})
    assert(fs.write(root .. "/ls.json", LISTING))
    support.fake_ci(root)
    local out, code = support.dev(
        root,
        { "machine", "ls", "--json" },
        { env = { USER = "tester", CI_PROTOCOL = "149" } }
    )
    eq(code, 0, out)
    eq(fs.read(root .. "/log"), "box ls --json\n")
    fs.remove(root, { recursive = true })
end)
