--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local vcs = require("@dev/vcs")

local function project(...)
    local root = assert(fs.realpath(support.tempdir()))
    for _, name in ipairs({ ... }) do
        assert(fs.mkdir(root .. "/" .. name))
    end
    return root
end

local function with_jj(opts, body)
    local which = os.which
    os.which = function(tool)
        if tool == "jj" then
            return opts.installed and "/bin/jj" or nil
        end
        return which(tool)
    end
    local ok, err = pcall(body)
    os.which = which
    assert(ok, err)
end

test("vcs.backend.returns.a.reason.for.a.folder.with.neither", function()
    local root = project()
    local backend, err = vcs.backend(root)
    eq(backend, nil)
    eq(err, vcs.Reason.NO_CHECKOUT)
    fs.remove(root, { recursive = true })
end)

test("a colocated repo without jj uses git", function()
    local root = project(".jj", ".git")
    with_jj({ installed = false }, function()
        eq(vcs.backend(root), vcs.GIT)
        eq(vcs.require(root), vcs.GIT)
    end)
    fs.remove(root, { recursive = true })
end)

test("a colocated repo with jj uses jj", function()
    local root = project(".jj", ".git")
    with_jj({ installed = true }, function()
        eq(vcs.backend(root), vcs.JJ)
        eq(vcs.require(root), vcs.JJ)
    end)
    fs.remove(root, { recursive = true })
end)

test("a jj only repo without jj needs jj", function()
    local root = project(".jj")
    with_jj({ installed = false }, function()
        local backend, err = vcs.require(root)
        eq(backend, nil)
        eq(err, vcs.Reason.NO_JJ)
    end)
    fs.remove(root, { recursive = true })
end)

local function run(argv)
    assert(os.run(argv, { stdout = "null", stderr = "null" }) == 0, argv[1] .. " failed")
end

local function git_repo()
    local root = assert(fs.realpath(support.tempdir()))
    run({ "git", "-C", root, "init", "-q", "-b", "master" })
    assert(fs.write(root .. "/a.txt", "a\n"))
    run({ "git", "-C", root, "add", "a.txt" })
    run({
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "commit",
        "-q",
        "-m",
        "base",
    })
    return root
end

test("vcs.files lists a plain git repo", function()
    local root = git_repo()
    eq(vcs.files(root, vcs.GIT), "a.txt\0")
    fs.remove(root, { recursive = true })
end)

test("vcs.files lists a git worktree", function()
    local root = git_repo()
    local tree = assert(fs.realpath(support.tempdir())) .. "/tree"
    run({ "git", "-C", root, "worktree", "add", "-q", "-b", "card", tree })
    eq(vcs.backend(tree), vcs.GIT)
    eq(vcs.files(tree, vcs.GIT), "a.txt\0")
    fs.remove(root, { recursive = true })
    fs.remove(fs.dirname(tree), { recursive = true })
end)

test("vcs.files lists a colocated repo with git when jj is absent", function()
    local root = git_repo()
    assert(fs.mkdir(root .. "/.jj"))
    with_jj({ installed = false }, function()
        local backend = vcs.require(root)
        eq(backend, vcs.GIT)
        eq(vcs.files(root, backend), "a.txt\0")
    end)
    fs.remove(root, { recursive = true })
end)

test("vcs.files lists a jj repo with jj installed", function()
    if not os.which("jj") then
        print("skip - jj is not installed")
        return
    end
    local root = assert(fs.realpath(support.tempdir()))
    run({ "jj", "git", "init", root })
    assert(fs.write(root .. "/a.txt", "a\n"))
    eq(vcs.require(root), vcs.JJ)
    eq(vcs.files(root, vcs.JJ), "a.txt\0")
    fs.remove(root, { recursive = true })
end)
