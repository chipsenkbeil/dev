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

test(
    "a protocol 150 client takes the tree flag and an older client takes the local flag",
    function()
        -- Pick the words for each side of the protocol with no read
        eq(ciclient.TREE_PROTOCOL, 150)
        eq(ciclient.tree_words(149), { "--local" })
        eq(ciclient.tree_words(150), { "--tree", "local" })
        eq(ciclient.tree_words(151), { "--tree", "local" })

        -- Put a fake protocol 150 ci first on the path
        local saved = os.defaults.env
        local bin = assert(fs.realpath(support.tempdir()))
        assert(fs.write(bin .. "/ci", STUB))
        assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
        os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

        -- Ask twice for the local tree, expecting the tree flag and one read
        eq(ciclient.local_tree(), { "--tree", "local" })
        eq(ciclient.local_tree(), { "--tree", "local" })
        eq(fs.read(bin .. "/calls"), "--json --version\n")
        os.defaults.env = saved
    end
)
