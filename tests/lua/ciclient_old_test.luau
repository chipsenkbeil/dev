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
    "echo '{\"protocol\":132}'",
    "",
}, "\n")

test("dev picks every ci form by the client protocol for the module at 132", function()
    -- Put a fake protocol 132 ci first on the path
    local saved = os.defaults.env
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

    -- Ask for every form
    eq(ciclient.new_forms(), false)
    eq(ciclient.run_list(), "--list")
    eq(ciclient.project_flag(), "--repo")
    eq(ciclient.local_tree(), { "--local" })

    -- Hand whole hours over bare and a duration as its hours, rounded up
    eq({ ciclient.ttl("8") }, { "8" })
    eq({ ciclient.ttl("90m") }, { "2" })
    eq({ ciclient.ttl("1h30m") }, { "2" })
    eq({ ciclient.ttl("2h") }, { "2" })
    eq({ ciclient.ttl("1d") }, { "24" })
    eq({ ciclient.ttl("30s") }, { "1" })

    -- Refuse zero, a fraction, an unknown unit and a word
    local refusal = "The `--ttl` value must be whole hours or terms such as 1h30m, not "
    for _, given in ipairs({ "0", "0m", "1.5h", "5x", "soon" }) do
        eq({ ciclient.ttl(given) }, { nil, refusal .. given .. "." })
    end

    -- Count one read
    eq(fs.read(bin .. "/calls"), "--json --version\n")
    os.defaults.env = saved
end)
