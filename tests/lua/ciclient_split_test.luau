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
    "echo '{\"protocol\":143}'",
    "",
}, "\n")

test("dev splits the box targets read at protocol 143 and reads the protocol once", function()
    -- Put a fake protocol 143 ci first on the path
    local saved = os.defaults.env
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

    -- Ask for the split read and a form that came earlier
    eq(ciclient.split_targets(), true)
    eq(ciclient.new_forms(), true)
    eq(ciclient.SPLIT_TARGETS_PROTOCOL, 143)

    -- Count one read
    eq(fs.read(bin .. "/calls"), "--json --version\n")
    os.defaults.env = saved
end)
