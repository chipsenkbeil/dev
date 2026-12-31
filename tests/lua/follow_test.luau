--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local follow = require("@dev/cmd/follow")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local ENV = {
    GIT_CONFIG_GLOBAL = "/dev/null",
    GIT_CONFIG_NOSYSTEM = "1",
    JJ_CONFIG = "/dev/null",
    JJ_USER = "t",
    JJ_EMAIL = "t@example.com",
}
os.defaults.env = ENV

local function git(root, ...)
    local out, code = os.capture(
        { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", ... },
        { stderr = "stdout" }
    )
    assert(code == 0, out)
    return (out:gsub("\n$", ""))
end

local function jj(root, ...)
    local out, code = os.capture(
        { "jj", "--no-pager", "--color", "never", "-R", root, ... },
        { stderr = "stdout" }
    )
    assert(code == 0, out)
    return (out:gsub("\n$", ""))
end

local function dev_follow(root)
    return support.dev(root, { "vcs", "follow" }, { env = ENV })
end

local function dir()
    return assert(fs.realpath(support.tempdir()))
end

local function bare()
    local remote = dir()
    git(remote, "init", "-q", "--bare", "-b", "master")
    return remote
end

local function advance(remote)
    -- Clone the remote into a second checkout
    local parent = dir()
    local other = parent .. "/other"
    git(parent, "clone", "-q", remote, other)

    -- Commit a new file there and push it to trunk
    assert(fs.write(other .. "/next.txt", "next\n"))
    git(other, "add", "next.txt")
    git(other, "commit", "-q", "-m", "next")
    git(other, "push", "-q", "origin", "master")

    -- Report the new trunk commit
    return git(other, "rev-parse", "HEAD")
end

local function git_main()
    local remote = bare()
    local root = dir()
    git(root, "init", "-q", "-b", "master")
    git(root, "remote", "add", "origin", remote)
    assert(fs.write(root .. "/seed.txt", "seed\n"))
    git(root, "add", "seed.txt")
    git(root, "commit", "-q", "-m", "seed")
    git(root, "push", "-q", "origin", "master")
    return root, remote
end

local function jj_main()
    local remote = bare()
    local root = dir()
    local made = os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null" })
    assert(made == 0, "jj git init failed")
    jj(root, "git", "remote", "add", "origin", remote)
    assert(fs.write(root .. "/seed.txt", "seed\n"))
    jj(root, "commit", "-m", "base")
    jj(root, "bookmark", "create", "master", "-r", "@-")
    jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
    return root, remote
end

local function cleanup(...)
    for _, path in ipairs({ ... }) do
        fs.remove(path, { recursive = true })
    end
end

test("follow git moves a stale clean checkout onto trunk", function()
    local root, remote = git_main()
    git(root, "checkout", "-q", "-b", "side")
    local head = advance(remote)
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(git(root, "rev-parse", "--abbrev-ref", "HEAD"), "master")
    eq(git(root, "rev-parse", "HEAD"), head)
    eq(fs.exists(root .. "/next.txt"), true)
    cleanup(root, remote)
end)

test("follow git leaves a checkout with uncommitted edits alone", function()
    local root, remote = git_main()
    git(root, "checkout", "-q", "-b", "side")
    local before = git(root, "rev-parse", "HEAD")
    advance(remote)
    assert(fs.write(root .. "/seed.txt", "edited\n"))
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " was left alone: it has uncommitted changes.", 1, true), out)
    eq(git(root, "rev-parse", "--abbrev-ref", "HEAD"), "side")
    eq(git(root, "rev-parse", "HEAD"), before)
    eq(fs.read(root .. "/seed.txt"), "edited\n")
    cleanup(root, remote)
end)

test("follow git moves the main checkout from a worktree", function()
    local root, remote = git_main()
    local worktree = dir() .. "/card"
    git(root, "worktree", "add", "-q", "-b", "card", worktree)
    local head = advance(remote)
    local out, code = dev_follow(worktree)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(git(root, "rev-parse", "HEAD"), head)
    eq(git(worktree, "rev-parse", "--abbrev-ref", "HEAD"), "card")
    cleanup(root, remote, worktree)
end)

test("follow git leaves a detached head that no branch holds alone", function()
    local root, remote = git_main()
    git(root, "checkout", "-q", "--detach")
    git(root, "commit", "-q", "--allow-empty", "-m", "loose")
    local loose = git(root, "rev-parse", "HEAD")
    advance(remote)
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " was left alone: its detached HEAD holds commits", 1, true), out)
    eq(git(root, "rev-parse", "HEAD"), loose)
    cleanup(root, remote)
end)

test("follow jj moves a stale clean checkout onto trunk", function()
    local root, remote = jj_main()
    local head = advance(remote)
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    eq(jj(root, "log", "-r", "@", "--no-graph", "-T", "empty"), "true")
    eq(fs.exists(root .. "/next.txt"), true)
    cleanup(root, remote)
end)

test("follow jj moves onto the commit in DEV_FOLLOW_REV not trunk", function()
    local root, remote = jj_main()
    local base = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    advance(remote)
    local out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = base } })
    eq(code, 0, out)
    ok(out:find(root .. " is on " .. base:sub(1, 12), 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), base)
    eq(fs.exists(root .. "/next.txt"), false)
    cleanup(root, remote)
end)

test("follow git moves onto the commit in DEV_FOLLOW_REV not trunk", function()
    local root, remote = git_main()
    local base = git(root, "rev-parse", "HEAD")
    advance(remote)
    local out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = base } })
    eq(code, 0, out)
    ok(out:find(root .. " is on " .. base:sub(1, 12), 1, true), out)
    eq(git(root, "rev-parse", "HEAD"), base)
    eq(fs.exists(root .. "/next.txt"), false)
    cleanup(root, remote)
end)

test("follow git moves onto a DEV_FOLLOW_REV ahead of the checkout", function()
    local root, remote = git_main()
    local head = advance(remote)
    local out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = head } })
    eq(code, 0, out)
    ok(out:find(root .. " is on " .. head:sub(1, 12), 1, true), out)
    eq(git(root, "rev-parse", "HEAD"), head)
    cleanup(root, remote)
end)

test("follow git leaves a checkout on a newer commit", function()
    -- Move trunk ahead of a checkout
    local root, remote = git_main()
    local old = git(root, "rev-parse", "HEAD")
    local head = advance(remote)

    -- Follow trunk and expect the checkout to advance
    local out, code = dev_follow(root)
    eq(code, 0, out)
    eq(git(root, "rev-parse", "HEAD"), head)

    -- Follow the older commit and expect the checkout to stay on the newer one
    out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = old } })
    eq(code, 0, out)
    ok(out:find(root .. " stays on the newer commit " .. head:sub(1, 12) .. ".", 1, true), out)
    eq(git(root, "rev-parse", "HEAD"), head)
    cleanup(root, remote)
end)

test("follow jj moves onto a DEV_FOLLOW_REV ahead of the checkout", function()
    local root, remote = jj_main()
    local head = advance(remote)
    local out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = head } })
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    cleanup(root, remote)
end)

test("follow jj leaves a checkout on a newer commit", function()
    -- Move trunk ahead of a checkout
    local root, remote = jj_main()
    local old = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    local head = advance(remote)

    -- Follow trunk and expect the checkout to advance
    local out, code = dev_follow(root)
    eq(code, 0, out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)

    -- Follow the older commit and expect the checkout to stay on the newer one
    out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = old } })
    eq(code, 0, out)
    ok(out:find(root .. " stays on the newer commit " .. head:sub(1, 12) .. ".", 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    cleanup(root, remote)
end)

test("follow refuses a DEV_FOLLOW_REV that is not a commit id", function()
    local root, remote = git_main()
    local out, code = support.dev(
        root,
        { "vcs", "follow" },
        { env = { DEV_FOLLOW_REV = "master" } }
    )
    eq(code, 2, out)
    cleanup(root, remote)
end)

test("follow jj leaves a checkout with uncommitted edits alone", function()
    local root, remote = jj_main()
    local before = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    advance(remote)
    assert(fs.write(root .. "/seed.txt", "edited\n"))
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " was left alone: it has uncommitted changes.", 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), before)
    eq(fs.read(root .. "/seed.txt"), "edited\n")
    cleanup(root, remote)
end)

test("follow jj leaves an empty checkout on unlanded changes alone", function()
    local root, remote = jj_main()
    assert(fs.write(root .. "/local.txt", "local\n"))
    jj(root, "commit", "-m", "local")
    local before = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    advance(remote)
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " was left alone: it sits on changes that are not on trunk.", 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), before)
    eq(fs.exists(root .. "/next.txt"), false)
    cleanup(root, remote)
end)

test("follow jj leaves an unlanded checkout alone under DEV_FOLLOW_REV", function()
    local root, remote = jj_main()
    local base = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    assert(fs.write(root .. "/local.txt", "local\n"))
    jj(root, "commit", "-m", "local")
    local before = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    local out, code = support.dev(root, { "vcs", "follow" }, { env = { DEV_FOLLOW_REV = base } })
    eq(code, 0, out)
    ok(out:find("it sits on changes that are not on trunk.", 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), before)
    cleanup(root, remote)
end)

test("follow jj moves an empty checkout on an older trunk commit", function()
    local root, remote = jj_main()
    local old = jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
    local head = advance(remote)
    local out, code = dev_follow(root)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    ok(old ~= head, old)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    cleanup(root, remote)
end)

test("follow jj moves the main checkout from a workspace", function()
    local root, remote = jj_main()
    local workspace = dir() .. "/card"
    jj(root, "workspace", "add", "--name", "card", workspace)
    local head = advance(remote)
    local out, code = dev_follow(workspace)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    cleanup(root, remote, workspace)
end)

local function fetch_stub(fails: number, message: string): (string, { [string]: string })
    local real = os.capture({ "sh", "-c", "command -v jj" }, { stderr = "null" })
    real = real:gsub("\n$", "")
    local stubs = dir()
    local count = stubs .. "/count"
    assert(fs.write(
        stubs .. "/jj",
        table.concat({
            "#!/bin/sh",
            'case " $* " in *" fetch "*)',
            '  n=$(cat "' .. count .. '" 2>/dev/null || echo 0)',
            "  n=$((n + 1))",
            '  echo "$n" > "' .. count .. '"',
            '  if [ "$n" -le ' .. fails .. " ]; then",
            "    echo '" .. message .. "' >&2",
            "    exit 1",
            "  fi",
            "  ;;",
            "esac",
            'exec "' .. real .. '" "$@"',
            "",
        }, "\n")
    ))
    assert(os.run({ "chmod", "755", stubs .. "/jj" }) == 0, "chmod failed")
    local env = { PATH = stubs .. ":" .. os.getenv("PATH") }
    for key, value in pairs(ENV) do
        env[key] = value
    end
    return stubs, env
end

local function fetches(stubs: string): number
    return tonumber((fs.read(stubs .. "/count") or "0"):match("%d+"))
end

local function follow_napping(root: string, env: { [string]: string })
    local naps = {}
    os.defaults.env = env
    local out, code = follow.follow(root, nil, {
        nap = function(seconds: number)
            table.insert(naps, seconds)
        end,
    })
    os.defaults.env = ENV
    return out, code, naps
end

-- Fail the first fetch and expect one nap before the retry moves the checkout
test("follow retries a jj fetch that fails to update refs", function()
    local root, remote = jj_main()
    local head = advance(remote)
    local stubs, env = fetch_stub(1, "Error: Failed to update refs: refs/remotes/origin/master")
    local out, code, naps = follow_napping(root, env)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(fetches(stubs), 2)
    eq(naps, { 1 })
    eq(jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id"), head)
    cleanup(root, remote, stubs)
end)

-- Fail both fetches and expect one nap and the second failure reported
test("follow reports the second fetch when the retry fails too", function()
    local root, remote = jj_main()
    local stubs, env = fetch_stub(2, "Error: Failed to update refs: refs/remotes/origin/master")
    local out, code, naps = follow_napping(root, env)
    eq(code, 1, out)
    ok(out:find("The jj git fetch command failed in " .. root, 1, true), out)
    ok(out:find("Failed to update refs", 1, true), out)
    eq(fetches(stubs), 2)
    eq(naps, { 1 })
    cleanup(root, remote, stubs)
end)

-- Fail a fetch another way and expect the failure at once with no nap
test("follow reports another fetch failure at once", function()
    local root, remote = jj_main()
    local stubs, env = fetch_stub(1, "Error: remote hung up")
    local out, code, naps = follow_napping(root, env)
    eq(code, 1, out)
    ok(out:find("remote hung up", 1, true), out)
    eq(fetches(stubs), 1)
    eq(naps, {})
    cleanup(root, remote, stubs)
end)

-- Let the first fetch succeed and expect no nap
test("follow does not nap when the jj fetch succeeds", function()
    local root, remote = jj_main()
    local head = advance(remote)
    local stubs, env = fetch_stub(0, "unused")
    local out, code, naps = follow_napping(root, env)
    eq(code, 0, out)
    ok(out:find(root .. " is on trunk " .. head:sub(1, 12), 1, true), out)
    eq(fetches(stubs), 1)
    eq(naps, {})
    cleanup(root, remote, stubs)
end)

test("follow names a jj repo with no default workspace", function()
    local root, remote = jj_main()
    jj(root, "workspace", "rename", "other")
    local out, code = dev_follow(root)
    eq(code, 1, out)
    ok(
        out:find("The jj repository at " .. root .. " has no workspace named default.", 1, true),
        out
    )
    cleanup(root, remote)
end)

test("follow names a git checkout with no main folder", function()
    local root = dir()
    local store = dir()
    git(root, "init", "-q", "--separate-git-dir", store .. "/store", root)
    local out, code = dev_follow(root)
    eq(code, 1, out)
    ok(out:find("The git repository at " .. root .. " has no main checkout.", 1, true), out)
    cleanup(root, store)
end)

test("follow project script replaces the built-in", function()
    local root = support.sandbox({
        [".dev/commands/vcs/follow.sh"] = table.concat({ "#!/bin/sh", "echo mine", "" }, "\n"),
    }, {})
    assert(os.run({ "chmod", "755", root .. "/.dev/commands/vcs/follow.sh" }) == 0, "chmod failed")
    local out, code = dev_follow(root)
    eq(code, 0, out)
    eq(out, "mine\n")
    cleanup(root)
end)

test("the follow that ship and land launch runs the vcs follow of the project", function()
    -- Override only vcs follow in a project and launch through the dev launcher
    local root = support.sandbox({
        [".dev/commands/vcs/follow.sh"] = table.concat({ "#!/bin/sh", "echo mine", "" }, "\n"),
    }, {})
    assert(os.run({ "chmod", "755", root .. "/.dev/commands/vcs/follow.sh" }) == 0, "chmod failed")

    -- Launch with the dev binary as the launcher
    local before = os.getenv("DEV_SELF") or ""
    os.setenv("DEV_SELF", runtime.exe)
    local launched, line = pcall(follow.launch, root, nil, nil)
    os.setenv("DEV_SELF", before)

    -- Expect the override's line, which the bare word follow no longer reaches
    assert(launched, line)
    eq(line, "mine")
    cleanup(root)
end)
