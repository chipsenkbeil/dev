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
    'cat "$dir/answer"',
    "",
}, "\n")

local function install(answer)
    -- Put a fake ci that prints the answer first on the path
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    assert(fs.write(bin .. "/answer", answer))
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }
    return bin
end

test("duration puts seconds after a bare number and leaves any other value alone", function()
    eq(ciclient.duration("3600"), "3600s")
    eq(ciclient.duration("0"), "0s")
    eq(ciclient.duration("90m"), "90m")
    eq(ciclient.duration("1h30m"), "1h30m")
end)

test("dev reads the ci protocol once per process in the module", function()
    -- Ask for every form with a protocol 134 client
    local saved = os.defaults.env
    local bin = install('{"protocol":134}\n')
    eq(ciclient.new_forms(), true)
    eq(ciclient.run_list(), "ls")
    eq(ciclient.project_flag(), "--project")
    eq(ciclient.split_targets(), false)

    -- Hand a whole number of hours over with an h and any other duration as given
    eq({ ciclient.ttl("8") }, { "8h" })
    eq({ ciclient.ttl("24") }, { "24h" })
    eq({ ciclient.ttl("90m") }, { "90m" })
    eq({ ciclient.ttl("1h30m") }, { "1h30m" })

    -- Refuse what ci refuses, so zero, a sign, a fraction, an unknown unit and a word
    local refusal = "The `--ttl` value must be whole hours or terms such as 1h30m, not "
    for _, given in ipairs({ "0", "0m", "-3", "1.5h", "5x", "5x5", "soon" }) do
        eq({ ciclient.ttl(given) }, { nil, refusal .. given .. "." })
    end

    -- Count one read, whatever the number of questions
    eq(fs.read(bin .. "/calls"), "--json --version\n")
    os.defaults.env = saved
end)
