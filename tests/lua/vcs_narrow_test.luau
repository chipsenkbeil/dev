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

local function history(): string
    -- Commit a base, then a second commit that changes one file, adds one and deletes one
    local root = git_repo()
    assert(fs.write(root .. "/a.txt", "one\n"))
    assert(fs.write(root .. "/gone.txt", "gone\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(fs.write(root .. "/a.txt", "two\n"))
    assert(fs.write(root .. "/new.txt", "new\n"))
    assert(fs.remove(root .. "/gone.txt"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "second")
    return root
end

test("vcs.change_at reads a git commit and names its deleted files and its commit", function()
    local root = history()
    local read, why = vcs.change_at(root, "HEAD")
    eq(why, nil)
    local change = assert(read)
    eq(change.files, { "a.txt", "gone.txt", "new.txt" })
    eq(change.deleted, { "gone.txt" })
    eq(vcs.present(change), { "a.txt", "new.txt" })
    ok(change.diff:find("+two", 1, true), change.diff)
    eq(#(change.at or ""), 40)
    fs.remove(root, { recursive = true })
end)

test("vcs.change_at reads a git range up to its tip", function()
    local root = history()
    support.git(root, "checkout", "-q", "-b", "tip")
    assert(fs.write(root .. "/a.txt", "three\n"))
    support.git(root, "commit", "-q", "-a", "-m", "third")
    local change = assert(vcs.change_at(root, "HEAD~2..HEAD"))
    eq(change.files, { "a.txt", "gone.txt", "new.txt" })
    eq(vcs.file_at(root, assert(change.at), "a.txt"), "three\n")
    fs.remove(root, { recursive = true })
end)

test("vcs.change_at gives a reason for a revision git cannot read", function()
    local root = history()
    for _, rev in ipairs({ "nosuchrev", "nosuchrev..HEAD", "HEAD..nosuchrev" }) do
        local read, why = vcs.change_at(root, rev)
        eq(read, nil)
        ok(type(why) == "string" and why:find("revision", 1, true), `{rev}: {why}`)
    end
    fs.remove(root, { recursive = true })
end)

test("vcs.change_at reads a git range from the merge base of its two sides", function()
    -- Diverge a side branch from the base, leaving master one commit ahead
    local root = history()
    support.git(root, "checkout", "-q", "-b", "side", "HEAD~1")
    assert(fs.write(root .. "/side.txt", "side\n"))
    support.git(root, "add", "side.txt")
    support.git(root, "commit", "-q", "-m", "side")

    -- Expect the side commit alone, not the difference of the two trees
    local change = assert(vcs.change_at(root, "master..side"))
    eq(change.files, { "side.txt" })
    local triple = assert(vcs.change_at(root, "master...side"))
    eq(triple.files, { "side.txt" })
    fs.remove(root, { recursive = true })
end)

test("vcs.file_at reads a file as a commit holds it and nil for one it lacks", function()
    local root = history()
    local change = assert(vcs.change_at(root, "HEAD~1"))
    eq(vcs.file_at(root, assert(change.at), "a.txt"), "one\n")
    eq(vcs.file_at(root, assert(change.at), "new.txt"), nil)
    fs.remove(root, { recursive = true })
end)

test("vcs.drift lists the files the tree holds other than the commit does", function()
    -- Expect no drift while the tree matches the commit
    local root = history()
    local change = assert(vcs.change_at(root, "HEAD"))
    eq(vcs.drift(root, change), {})

    -- Edit one file, delete another and bring back a deleted one
    assert(fs.write(root .. "/a.txt", "edited\n"))
    assert(fs.remove(root .. "/new.txt"))
    assert(fs.write(root .. "/gone.txt", "back\n"))
    eq(vcs.drift(root, change), { "a.txt", "gone.txt", "new.txt" })
    fs.remove(root, { recursive = true })
end)

test("vcs.change_at reads a jj revset and refuses one with two heads", function()
    -- Leave the case out where jj is missing
    if not support.has_tool("jj") then
        print("skip - jj is not installed")
        return
    end

    -- Make two commits on top of a base, leaving the working copy with a third edit
    local root = assert(fs.realpath(support.tempdir()))
    support.quietly({ "jj", "git", "init", root }, support.JJ_IDENT)
    assert(fs.write(root .. "/a.txt", "one\n"))
    support.quietly({ "jj", "-R", root, "commit", "-m", "base" }, support.JJ_IDENT)
    assert(fs.write(root .. "/a.txt", "two\n"))
    assert(fs.write(root .. "/b.txt", "bee\n"))
    support.quietly({ "jj", "-R", root, "commit", "-m", "second" }, support.JJ_IDENT)
    assert(fs.write(root .. "/a.txt", "three\n"))

    -- Expect the second commit alone, read as the commit holds it, not as the tree does
    local change, why = vcs.change_at(root, "@-")
    eq(why, nil)
    eq(assert(change).files, { "a.txt", "b.txt" })
    eq(vcs.file_at(root, assert(change.at), "a.txt"), "two\n")
    eq(vcs.drift(root, change), { "a.txt" })

    -- Expect a range of both commits, and a refusal for a set with two heads and for a bad revset
    local range = assert(vcs.change_at(root, "@--::@-"))
    eq(range.files, { "a.txt", "b.txt" })
    support.quietly(
        { "jj", "-R", root, "bookmark", "create", "second", "-r", "@-" },
        support.JJ_IDENT
    )
    support.quietly({ "jj", "-R", root, "new", "root()" }, support.JJ_IDENT)
    local two, two_why = vcs.change_at(root, "second | @")
    eq(two, nil)
    ok(two_why and two_why:find("more than one head", 1, true), tostring(two_why))
    local bad, bad_why = vcs.change_at(root, "nosuchbookmark")
    eq(bad, nil)
    ok(bad_why and bad_why:find("nosuchbookmark", 1, true), tostring(bad_why))
    fs.remove(root, { recursive = true })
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
