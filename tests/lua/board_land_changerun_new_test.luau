--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local land = require("@dev/board/land")
local support = require("./support")

local COMMIT = ("a"):rep(40)
local STUB = table.concat({
    "#!/bin/sh",
    'dir=$(dirname "$0")',
    '[ "$*" != "--json --version" ] || { echo \'{"protocol":147}\'; exit 0; }',
    'echo "$*" >>"$dir/calls"',
    'cat "$dir/all.json"',
    "",
}, "\n")
local RUNS = '{"protocol":99,"runs":[{"run":"r1","repo":"dotfiles","source":"pushed@'
    .. COMMIT:sub(1, 12)
    .. '","status":"passed","created_at":5}]}'

test("dev picks the one ci form for every client below protocol 150 for the change run", function()
    -- Make a git repo with the remote that names the forge
    local root = assert(fs.realpath(support.tempdir()))
    assert(os.run({ "git", "-C", root, "init", "-q" }, { stdout = "null" }) == 0, "git init")
    local remote = "ssh://c@g:29418/dotfiles"
    assert(
        os.run({ "git", "-C", root, "remote", "add", "gerrit", remote }, { stdout = "null" }) == 0,
        "git remote add"
    )

    -- Put a fake protocol 147 ci on the path
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    assert(fs.write(bin .. "/all.json", RUNS))
    local saved = os.defaults.env
    os.defaults.env = {
        GIT_CONFIG_GLOBAL = "/dev/null",
        GIT_CONFIG_NOSYSTEM = "1",
        PATH = bin .. ":" .. os.getenv("PATH"),
    }

    -- Ask whether the commit may land
    local problem = land.change_run_problem(root, COMMIT)
    os.defaults.env = saved

    -- Expect the new project flag and no old one
    eq(problem, nil)
    local seen = fs.read(bin .. "/calls") or ""
    ok(seen:find("ps -a --project dotfiles -n 1000 --json", 1, true), seen)
    eq(seen:find("--repo", 1, true), nil, seen)
end)
