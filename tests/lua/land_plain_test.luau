--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local IDENT = support.GIT_IDENT
local git = support.git
local rev = support.rev

local function project()
    -- Make a bare remote and a project that pushes to it
    local root = support.sandbox({ [".dev/config.toml"] = "" }, {})
    local bare = support.tempdir()
    local bare_code = os.run(
        { "git", "init", "--bare", "-q", "-b", "master", bare },
        { stdout = "null" }
    )
    assert(bare_code == 0, "git init --bare failed")
    local root_code = os.run({ "git", "init", "-q", "-b", "master", root }, { stdout = "null" })
    assert(root_code == 0, "git init failed")
    git(root, "remote", "add", "origin", bare)

    -- Publish a base commit
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "base")
    git(root, "push", "-q", "origin", "master")

    -- Commit a change on a work branch
    git(root, "checkout", "-q", "-b", "work")
    assert(fs.write(root .. "/work.txt", "one\n"), "write failed")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: work")
    return root, bare
end

test("land.plain.lands a change in a project with no board", function()
    local root, bare = project()
    local out, code = support.dev(root, { "land" }, { env = IDENT })
    eq(code, 0, out)
    eq(rev(bare, "refs/heads/master"), rev(root, "HEAD"))
end)

test("land.plain.refuses a card flag when there is no board", function()
    local root, bare = project()
    local trunk = rev(bare, "refs/heads/master")
    local out, code = support.dev(root, { "land", "--card", "abcdef12" }, { env = IDENT })
    eq(code, 2, out)
    eq(rev(bare, "refs/heads/master"), trunk)
end)
