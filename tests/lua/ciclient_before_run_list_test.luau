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
    "echo '{\"protocol\":144}'",
    "",
}, "\n")

test("a protocol 144 client still lists runs with ls", function()
    -- Put a fake protocol 144 ci first on the path
    local saved = os.defaults.env
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

    -- Ask for the forms, expecting ls for runs just below the new protocol
    eq(ciclient.new_forms(), true)
    eq(ciclient.run_list(), "ls")
    eq(ciclient.project_flag(), "--project")
    os.defaults.env = saved
end)
