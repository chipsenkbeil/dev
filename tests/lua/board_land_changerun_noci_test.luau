--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local land = require("@dev/board/land")
local support = require("./support")

local COMMIT = ("a"):rep(40)

test("a ci client that gives no protocol lands, and a line says nothing was looked up", function()
    -- Make a git repo with the remote that names the forge
    local root = assert(fs.realpath(support.tempdir()))
    assert(os.run({ "git", "-C", root, "init", "-q" }, { stdout = "null" }) == 0, "git init")
    local remote = "ssh://c@g:29418/dotfiles"
    assert(
        os.run({ "git", "-C", root, "remote", "add", "gerrit", remote }, { stdout = "null" }) == 0,
        "git remote add"
    )

    -- Put a ci on the path that fails every call
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", "#!/bin/sh\nexit 127\n"))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    local saved = os.defaults.env
    os.defaults.env = {
        GIT_CONFIG_GLOBAL = "/dev/null",
        GIT_CONFIG_NOSYSTEM = "1",
        PATH = bin .. ":" .. os.getenv("PATH"),
    }

    -- Ask whether the commit may land
    local problem, seen, found = land.change_run_problem(root, COMMIT)
    os.defaults.env = saved

    -- Check nothing refuses and the line says no lookup happened
    eq(problem, nil)
    ok(seen:find("No change run was looked up", 1, true), seen)
    eq(found, nil)
end)
