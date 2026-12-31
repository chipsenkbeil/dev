--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

os.defaults.env = {
    GIT_CONFIG_GLOBAL = "/dev/null",
    GIT_CONFIG_NOSYSTEM = "1",
    JJ_CONFIG = "/dev/null",
}

local function git(root, ...)
    local out, code = os.capture(
        { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", ... },
        { stderr = "stdout" }
    )
    assert(code == 0, out)
    return (out:gsub("\n$", ""))
end

local function fixture()
    -- Make a bare remote and a repository that pushes to it
    local remote = assert(fs.realpath(support.tempdir()))
    git(remote, "init", "-q", "--bare")
    local root = assert(fs.realpath(support.tempdir()))
    git(root, "init", "-q")
    git(root, "remote", "add", "origin", remote)
    git(root, "commit", "-q", "--allow-empty", "-m", "one")
    return root, remote
end

local function cleanup(root, remote)
    fs.remove(root, { recursive = true })
    fs.remove(remote, { recursive = true })
end

test("tag rm deletes a tag on the remote after naming its commit", function()
    -- Publish two tags
    local root, remote = fixture()
    git(root, "tag", "archive-1")
    git(root, "tag", "keep-1")
    local pushed = support.dev(root, { "push", "--tag", "archive-1", "--tag", "keep-1" })
    eq(pushed:find("Pushed tags", 1, true) ~= nil, true, pushed)
    local head = git(root, "rev-parse", "HEAD")

    -- Delete one tag and see its commit named
    local out, code = support.dev(root, { "vcs", "tag", "rm", "archive-1" })
    eq(code, 0, out)
    eq(out:find(`Tag archive-1 on origin points at {head}`, 1, true) ~= nil, true, out)
    eq(out:find("Deleted tag archive-1 from origin.", 1, true) ~= nil, true, out)

    -- Check the remote lost it and kept the other tag
    eq(git(remote, "tag", "--list"), "keep-1")
    eq(git(root, "tag", "--list", "--sort=refname"), "archive-1\nkeep-1")
    cleanup(root, remote)
end)

local function gerrit_fixture(tag)
    -- Add a gerrit remote and put the tag on origin
    local root, origin = fixture()
    local gerrit = assert(fs.realpath(support.tempdir()))
    git(gerrit, "init", "-q", "--bare")
    git(root, "remote", "add", "gerrit", gerrit)
    git(root, "tag", tag)
    git(root, "push", "-q", "origin", `refs/tags/{tag}`)
    return root, origin, gerrit
end

test("tag rm names a remote without the tag and deletes on the other", function()
    -- Delete a tag only origin holds
    local root, origin, gerrit = gerrit_fixture("archive-1")
    local out, code = support.dev(root, { "vcs", "tag", "rm", "archive-1" })
    eq(code, 0, out)
    eq(out:find("Tag archive-1 is not on gerrit.", 1, true) ~= nil, true, out)
    eq(out:find("Deleted tag archive-1 from origin.", 1, true) ~= nil, true, out)
    eq(git(origin, "tag", "--list"), "")
    fs.remove(gerrit, { recursive = true })
    cleanup(root, origin)
end)

test("tag rm exits 1 naming a remote that denies the delete", function()
    -- Put the tag on gerrit too and make gerrit refuse every update
    local root, origin, gerrit = gerrit_fixture("archive-1")
    git(root, "push", "-q", "gerrit", "refs/tags/archive-1")
    local hook = `{gerrit}/hooks/pre-receive`
    assert(fs.write(hook, "#!/bin/sh\nexit 1\n"))
    assert(os.run({ "chmod", "755", hook }) == 0, "chmod failed")

    -- Delete the tag and see gerrit named as the failure
    local out, code = support.dev(root, { "vcs", "tag", "rm", "archive-1" })
    eq(code, 1, out)
    eq(out:find("The delete of tag archive-1 from gerrit failed.", 1, true) ~= nil, true, out)
    eq(out:find("Deleted tag archive-1 from origin.", 1, true) ~= nil, true, out)

    -- Check the denying remote kept the tag
    eq(git(gerrit, "tag", "--list"), "archive-1")
    eq(git(origin, "tag", "--list"), "")
    fs.remove(gerrit, { recursive = true })
    cleanup(root, origin)
end)

test("tag rm deletes nothing when a remote cannot be read", function()
    -- Point gerrit at a path that is no repository
    local root, origin, gerrit = gerrit_fixture("archive-1")
    git(root, "remote", "set-url", "gerrit", `{gerrit}/missing`)

    -- Delete the tag and see nothing deleted on origin
    local out, code = support.dev(root, { "vcs", "tag", "rm", "archive-1" })
    eq(code, 1, out)
    local want = "The tags of gerrit cannot be read. No tag was deleted."
    eq(out:find(want, 1, true) ~= nil, true, out)
    eq(git(origin, "tag", "--list"), "archive-1")
    fs.remove(gerrit, { recursive = true })
    cleanup(root, origin)
end)

test("tag rm names the commit of an annotated tag", function()
    -- Publish an annotated tag
    local root, remote = fixture()
    git(root, "tag", "-a", "-m", "note", "old-1")
    local _, pushed = support.dev(root, { "push", "--tag", "old-1" })
    eq(pushed, 0)
    local head = git(root, "rev-parse", "HEAD")

    -- Delete it and see the commit named, not the tag object
    local out, code = support.dev(root, { "vcs", "tag", "rm", "old-1" })
    eq(code, 0, out)
    eq(out:find(`points at {head}`, 1, true) ~= nil, true, out)
    eq(git(remote, "tag", "--list"), "")
    cleanup(root, remote)
end)

test("tag rm refuses a release tag and deletes nothing", function()
    -- Publish a v and a batch tag
    local root, remote = fixture()
    git(root, "tag", "v1")
    git(root, "tag", "batch-7")
    local _, pushed = support.dev(root, { "push", "--tag", "v1", "--tag", "batch-7" })
    eq(pushed, 0)

    -- Each release pattern is refused with its reason
    local out, code = support.dev(root, { "vcs", "tag", "rm", "v1" })
    eq(code, 1, out)
    eq(out:find("Tag v1 matches the release pattern v*.", 1, true) ~= nil, true, out)
    local batch, batch_code = support.dev(root, { "vcs", "tag", "rm", "batch-7" })
    eq(batch_code, 1, batch)
    eq(batch:find("Tag batch-7 matches the release pattern batch-*.", 1, true) ~= nil, true, batch)

    -- Check the remote kept both
    eq(git(remote, "tag", "--list", "--sort=refname"), "batch-7\nv1")
    cleanup(root, remote)
end)

test("tag rm refuses a tag no remote holds", function()
    -- Tag a commit that was never pushed
    local root, remote = fixture()
    git(root, "tag", "local-only")
    local out, code = support.dev(root, { "vcs", "tag", "rm", "local-only" })
    eq(code, 1, out)
    local want = "No remote holds tag local-only (checked origin). Nothing was deleted."
    eq(out:find(want, 1, true) ~= nil, true, out)
    eq(git(root, "tag", "--list"), "local-only")
    cleanup(root, remote)
end)

if os.which("jj") then
    test("tag rm works in a jj repo", function()
        -- Make a bare remote and a jj repository that pushes to it
        local remote = assert(fs.realpath(support.tempdir()))
        git(remote, "init", "-q", "--bare")
        local root = assert(fs.realpath(support.tempdir()))
        local function jj(...)
            local out, code = os.capture({ "jj", "--no-pager", "-R", root, ... }, {
                stderr = "stdout",
                env = { JJ_CONFIG = "/dev/null" },
            })
            assert(code == 0, out)
            return (out:gsub("\n$", ""))
        end
        local made = os.run({ "jj", "git", "init", root }, {
            stdout = "null",
            stderr = "null",
            env = { JJ_CONFIG = "/dev/null" },
        })
        eq(made, 0)
        jj("git", "remote", "add", "origin", remote)

        -- Commit a change, tag it through git and push the tag
        jj("--config", "user.name=t", "--config", "user.email=t@t", "commit", "-m", "one")
        local sha = jj("log", "--no-graph", "-r", "@-", "-T", "commit_id")
        local store = jj("git", "root")
        local _, tagged = os.capture({ "git", `--git-dir={store}`, "tag", "archive-1", sha })
        eq(tagged, 0)
        local _, pushed = support.dev(root, { "push", "--tag", "archive-1" })
        eq(pushed, 0)
        eq(git(remote, "tag", "--list"), "archive-1")

        -- Delete it
        local out, code = support.dev(root, { "vcs", "tag", "rm", "archive-1" })
        eq(code, 0, out)
        eq(out:find(`points at {sha}`, 1, true) ~= nil, true, out)
        eq(git(remote, "tag", "--list"), "")
        cleanup(root, remote)
    end)
end
