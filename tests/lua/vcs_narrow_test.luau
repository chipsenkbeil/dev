--!strict
local testing = require("@dev/testing")
local fs = require("@dev/fs")
local support = require("./support")
local vcs = require("@dev/vcs")

local test, eq, ok = testing.test, testing.eq, testing.ok

local function git_base(root: string): { string }?
    local backend = vcs.require(root)
    if backend == vcs.GIT then
        return vcs.base(root, backend)
    end
    return nil
end

test("comparing a required backend with vcs.GIT narrows it for vcs.base", function()
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.git"))
    eq(git_base(root), { "git", "-C", root })
    fs.remove(root, { recursive = true })
end)

local function git_repo(): string
    local root = assert(fs.realpath(support.tempdir()))
    support.quietly({ "git", "init", "-q", "-b", "master", root })
    return root
end

test("vcs.change reads the files and the patch of HEAD in a git project", function()
    -- Commit two files, one of them named with a space, and leave a third untracked
    local root = git_repo()
    assert(fs.write(root .. "/a.txt", "first\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(fs.mkdir(root .. "/dir"))
    assert(fs.write(root .. "/a.txt", "second\n"))
    assert(fs.write(root .. "/dir/b c.txt", "new\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "change")
    assert(fs.write(root .. "/loose.txt", "loose\n"))

    -- Expect the paths of the last commit and its patch, and nothing of the loose file
    local read, why = vcs.change(root)
    eq(why, nil)
    local change = assert(read)
    eq(change.files, { "a.txt", "dir/b c.txt" })
    ok(change.diff:find("+second", 1, true), change.diff)
    ok(change.diff:find("+new", 1, true), change.diff)
    ok(not change.diff:find("loose", 1, true), change.diff)
    fs.remove(root, { recursive = true })
end)

test("vcs.change reads the first commit of a git project", function()
    local root = git_repo()
    assert(fs.write(root .. "/a.txt", "first\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    local change = assert(vcs.change(root))
    eq(change.files, { "a.txt" })
    fs.remove(root, { recursive = true })
end)

test("vcs.change reads a git merge commit against its first parent", function()
    -- Commit a base, then one file on master and another on a side branch
    local root = git_repo()
    assert(fs.write(root .. "/a.txt", "base\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    support.git(root, "checkout", "-q", "-b", "side")
    assert(fs.write(root .. "/side.txt", "side\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "side")
    support.git(root, "checkout", "-q", "master")
    assert(fs.write(root .. "/main.txt", "main\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "main")

    -- Expect the merge to show what it brought in from the side branch
    support.git(root, "merge", "-q", "--no-ff", "-m", "merge", "side")
    local change = assert(vcs.change(root))
    eq(change.files, { "side.txt" })
    fs.remove(root, { recursive = true })
end)

test("vcs.change gives the reason when a git project has no commit", function()
    local root = git_repo()
    local read, why = vcs.change(root)
    eq(read, nil)
    ok(type(why) == "string" and why ~= "", "the reason is empty")
    fs.remove(root, { recursive = true })
end)

test("vcs.change gives a reason for a folder with no checkout and for jj missing", function()
    -- Read a folder with neither backend
    local bare = assert(fs.realpath(support.tempdir()))
    local read, why = vcs.change(bare)
    eq(read, nil)
    eq(why, "the project has no history")
    fs.remove(bare, { recursive = true })

    -- Read a jj only folder while jj is missing
    local jj_only = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(jj_only .. "/.jj"))
    local missing, missing_why
    support.with_tools({ jj = false }, function()
        missing, missing_why = vcs.change(jj_only)
        return nil
    end)
    eq(missing, nil)
    eq(missing_why, "jj is not installed")
    fs.remove(jj_only, { recursive = true })
end)

test("vcs.change reads the files and the patch of the working copy in a jj project", function()
    -- Leave the case out where jj is missing
    if not support.has_tool("jj") then
        print("skip - jj is not installed")
        return
    end

    -- Edit the working copy of a fresh project without committing
    local root = assert(fs.realpath(support.tempdir()))
    support.quietly({ "jj", "git", "init", root }, support.JJ_IDENT)
    assert(fs.write(root .. "/a.txt", "alpha\n"))
    assert(fs.write(root .. "/b.txt", "beta\n"))

    -- Expect both files and their patch from the working-copy commit
    local read, why = vcs.change(root)
    eq(why, nil)
    local change = assert(read)
    eq(change.files, { "a.txt", "b.txt" })
    ok(change.diff:find("+alpha", 1, true), change.diff)

    -- Commit them and expect the next working copy to hold only its own edit
    support.quietly({ "jj", "-R", root, "commit", "-m", "base" }, support.JJ_IDENT)
    assert(fs.write(root .. "/b.txt", "gamma\n"))
    local next_change = assert(vcs.change(root))
    eq(next_change.files, { "b.txt" })
    ok(next_change.diff:find("+gamma", 1, true), next_change.diff)
    fs.remove(root, { recursive = true })
end)
