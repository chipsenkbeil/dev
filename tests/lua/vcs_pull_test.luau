--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")
local testing = require("@dev/testing")
local support = require("./support")
local test, eq, ok = testing.test, testing.eq, testing.ok

local CONFIG = table.concat({
    'user.name = "Test"',
    'user.email = "test@example.com"',
    'signing.behavior = "drop"',
    "",
    "[revset-aliases]",
    "'trunk()' = '''",
    "latest(",
    '  remote_bookmarks(exact:"main", exact:"gerrit") |',
    '  remote_bookmarks(exact:"master", exact:"gerrit") |',
    '  remote_bookmarks(exact:"trunk", exact:"gerrit") |',
    '  remote_bookmarks(exact:"main", exact:"origin") |',
    '  remote_bookmarks(exact:"master", exact:"origin") |',
    '  remote_bookmarks(exact:"trunk", exact:"origin") |',
    '  remote_bookmarks(exact:"main", exact:"upstream") |',
    '  remote_bookmarks(exact:"master", exact:"upstream") |',
    '  remote_bookmarks(exact:"trunk", exact:"upstream") |',
    "  root()",
    ")",
    "'''",
    "",
}, "\n")

local function jj(w, dir, ...)
    return os.capture(
        { "jj", "--no-pager", "--color", "never", "-R", dir, ... },
        { env = w.env, stderr = "null" }
    )
end

local function jj_ok(w, dir, ...)
    local _, code = jj(w, dir, ...)
    assert(code == 0, "jj failed: " .. table.concat({ ... }, " "))
end

local function dev_pull(w, dir, extra)
    local env = {}
    for name, value in pairs(w.env) do
        env[name] = value
    end
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return os.capture({ support.DEV, "vcs", "pull" }, { cwd = dir, env = env, stderr = "stdout" })
end

local function id_of(w, description)
    local out = jj(
        w,
        w.work,
        "log",
        "--no-graph",
        "-r",
        `description(exact:"{description}\\n")`,
        "-T",
        "commit_id"
    )
    return out
end

local function parent_of(w, description)
    local out = jj(
        w,
        w.work,
        "log",
        "--no-graph",
        "-r",
        `description(exact:"{description}\\n")-`,
        "-T",
        "commit_id"
    )
    return out
end

local function commit_on(bare, date)
    local clone = support.tempdir() .. "/clone"
    support.quietly({ "git", "clone", "-q", bare, clone })
    local env = {}
    for name, value in pairs(support.GIT_IDENT) do
        env[name] = value
    end
    env.GIT_COMMITTER_DATE = date
    support.quietly({
        "git",
        "-C",
        clone,
        "-c",
        "commit.gpgsign=false",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "chore: two",
    }, env)
    support.quietly({ "git", "-C", clone, "push", "-q", "origin", "HEAD:master" })
end

local function advance_origin(w)
    commit_on(w.origin, "2080-01-01 00:00:00 +0000")
end

local function origin_master(w)
    return support.rev(w.origin, "master")
end

local function start()
    local work = support.jj_project()
    local config = support.tempdir() .. "/jj.toml"
    assert(fs.write(config, CONFIG))
    local w = {
        work = work,
        config = config,
        env = { JJ_CONFIG = config, JJ_USER = "Test", JJ_EMAIL = "test@example.com" },
    }
    local remotes, code = jj(w, work, "git", "remote", "list")
    assert(code == 0, "jj remote list failed")
    w.origin = remotes:match("^origin (%S+)")
    jj(w, work, "bookmark", "track", "master", "--remote", "origin")
    return w
end

local function new_change(w, parent, description)
    jj_ok(w, w.work, "new", parent, "-m", description)
    assert(fs.write(w.work .. "/a.txt", "a"))
    jj_ok(w, w.work, "status")
end

local function add_other(w, revset)
    local other = support.tempdir() .. "/other"
    jj_ok(w, w.work, "workspace", "add", other, "-r", revset)
    jj_ok(w, other, "new", "-m", "feat: b")
    assert(fs.write(other .. "/b.txt", "b"))
    jj_ok(w, other, "status")
end

local function described(description)
    return `description(exact:"{description}\\n")`
end

if os.which("jj") and os.which("git") then
    -- A jj sync alias that would leave a marker never runs, and the pull still rebases
    test("dev vcs pull syncs a jj repo without the sync alias", function()
        local w = start()
        local marker = support.tempdir() .. "/alias-ran"
        local config = CONFIG .. `\n[aliases]\nsync = ["util", "exec", "--", "touch", "{marker}"]\n`
        assert(fs.write(w.config, config))
        new_change(w, "master", "feat: a")
        advance_origin(w)
        local out, code = dev_pull(w, w.work)
        eq(code, 0, out)
        eq(parent_of(w, "feat: a"), origin_master(w))
        ok(not fs.exists(marker), "the sync alias ran")
    end)

    -- Another workspace on a sibling that shares a non-trunk parent blocks the rebase
    test("dev vcs pull refuses to move another workspace on a shared parent", function()
        local w = start()
        new_change(w, "master", "feat: p")
        jj_ok(w, w.work, "new", "-m", "feat: a")
        add_other(w, described("feat: p"))
        advance_origin(w)
        local before = id_of(w, "feat: b")
        local out, code = dev_pull(w, w.work)
        eq(code, 1, out)
        ok(out:find("workspace other", 1, true), out)
        eq(id_of(w, "feat: b"), before)
    end)

    -- A workspace that holds a descendant of a change in the range blocks the rebase
    test("dev vcs pull refuses to move another workspace on a descendant", function()
        local w = start()
        new_change(w, "master", "feat: a")
        add_other(w, described("feat: a"))
        advance_origin(w)
        local before = id_of(w, "feat: b")
        local out, code = dev_pull(w, w.work)
        eq(code, 1, out)
        ok(out:find("workspace other", 1, true), out)
        eq(id_of(w, "feat: b"), before)
    end)

    -- A merge root of trunk and a parent still counts as a root the rebase would move
    test("dev vcs pull refuses to move another workspace under a merge root", function()
        local w = start()
        advance_origin(w)
        jj_ok(w, w.work, "git", "fetch")
        jj_ok(w, w.work, "new", "master", described("base"), "-m", "feat: m")
        jj_ok(w, w.work, "new", "-m", "feat: a")
        assert(fs.write(w.work .. "/a.txt", "a"))
        jj_ok(w, w.work, "status")
        add_other(w, described("feat: m"))
        local before = id_of(w, "feat: b")
        local out, code = dev_pull(w, w.work)
        eq(code, 1, out)
        ok(out:find("workspace other", 1, true), out)
        eq(id_of(w, "feat: b"), before)
    end)

    -- A workspace outside the range stays put while this one rebases onto the new trunk
    test("dev vcs pull with no other workspace in the set rebases onto the new trunk", function()
        local w = start()
        new_change(w, "master", "feat: a")
        add_other(w, "master")
        advance_origin(w)
        local before = id_of(w, "feat: a")
        local other = id_of(w, "feat: b")
        local out, code = dev_pull(w, w.work)
        eq(code, 0, out)
        ok(id_of(w, "feat: a") ~= before, out)
        eq(id_of(w, "feat: b"), other)
        eq(parent_of(w, "feat: a"), origin_master(w))
    end)

    -- A commit that exists only on a second remote becomes the trunk the rebase targets
    test("dev vcs pull fetches every remote, so trunk follows a second remote", function()
        local w = start()
        local gerrit = support.tempdir() .. "/gerrit.git"
        support.quietly({ "git", "clone", "-q", "--bare", w.origin, gerrit })
        jj_ok(w, w.work, "git", "remote", "add", "gerrit", gerrit)
        commit_on(gerrit, "2090-01-01 00:00:00 +0000")
        new_change(w, "master", "feat: a")
        local out, code = dev_pull(w, w.work)
        eq(code, 0, out)
        eq(parent_of(w, "feat: a"), support.rev(gerrit, "master"))
    end)

    -- A dead remote fails the all-remotes fetch, so pull warns and fetches the default remote
    test(
        "dev vcs pull with an unreachable remote warns and rebases onto the default remote trunk",
        function()
            local w = start()
            jj_ok(w, w.work, "git", "remote", "add", "dead", support.tempdir() .. "/missing.git")
            new_change(w, "master", "feat: a")
            advance_origin(w)
            local out, code = dev_pull(w, w.work)
            eq(code, 0, out)
            ok(out:find("fetches only the default remote", 1, true), out)
            eq(parent_of(w, "feat: a"), origin_master(w))
        end
    )

    -- A jj that refuses the bookmark move makes pull warn and go on to the rebase
    test("dev vcs pull warns when the trunk bookmark cannot move and still rebases", function()
        local w = start()
        new_change(w, "master", "feat: a")
        advance_origin(w)
        local bin = support.tempdir()
        assert(fs.write(
            bin .. "/jj",
            table.concat({
                "#!/bin/sh",
                'for word in "$@"; do',
                '  if [ "$word" = bookmark ]; then exit 1; fi',
                "done",
                `exec {os.which("jj")} "$@"`,
                "",
            }, "\n")
        ))
        assert(os.run({ "chmod", "755", bin .. "/jj" }) == 0, "chmod failed")
        local path = `{bin}:{os.getenv("PATH")}`
        local out, code = dev_pull(w, w.work, { PATH = path })
        eq(code, 0, out)
        ok(out:find("Could not move master to master@origin.", 1, true), out)
        eq(parent_of(w, "feat: a"), origin_master(w))
    end)

    -- A held change that already sits on trunk is no reason to refuse
    test(
        "dev vcs pull does not refuse for a descendant held elsewhere when the range sits on trunk",
        function()
            local w = start()
            new_change(w, "master", "feat: a")
            add_other(w, described("feat: a"))
            local before = id_of(w, "feat: a")
            local other = id_of(w, "feat: b")
            local out, code = dev_pull(w, w.work)
            eq(code, 0, out)
            ok(not out:find("workspace other", 1, true), out)
            eq(id_of(w, "feat: a"), before)
            eq(id_of(w, "feat: b"), other)
        end
    )

    -- jj -R sets JJ_WORKSPACE_ROOT for an alias, so pull acts there whatever the directory
    test("dev vcs pull syncs the workspace JJ_WORKSPACE_ROOT names", function()
        local w = start()
        new_change(w, "master", "feat: a")
        advance_origin(w)
        local elsewhere = support.tempdir()
        local out, code = dev_pull(w, elsewhere, { JJ_WORKSPACE_ROOT = w.work })
        eq(code, 0, out)
        eq(parent_of(w, "feat: a"), origin_master(w))
    end)

    -- The pull lost the --new mode of jj sync, so the flag is refused and nothing moves
    test("dev vcs pull refuses the old --new flag and leaves the change in place", function()
        local w = start()
        new_change(w, "master", "feat: a")
        local before = parent_of(w, "feat: a")
        advance_origin(w)
        local out, code = os.capture(
            { support.DEV, "vcs", "pull", "--new" },
            { cwd = w.work, env = w.env, stderr = "stdout" }
        )
        eq(code, 2, out)
        ok(out:find("--new", 1, true), out)
        eq(parent_of(w, "feat: a"), before)
    end)

    -- The jj group lost its sync verb, so the old word is no command
    test("the old jj sync word names no command and exits 2", function()
        local w = start()
        local out, code = os.capture(
            { support.DEV, "jj", "sync" },
            { cwd = w.work, env = w.env, stderr = "stdout" }
        )
        eq(code, 2, out)
    end)
end

if os.which("git") then
    -- A plain git repo pulls with git alone and never creates a .jj folder
    test("the git pull of a plain repo is unchanged by the jj steps", function()
        local root = support.git_project()
        local remote = os.capture({ "git", "-C", root, "remote", "get-url", "origin" })
            :gsub("\n$", "")
        commit_on(remote, "2080-01-01 00:00:00 +0000")
        local out, code = os.capture(
            { support.DEV, "vcs", "pull" },
            { cwd = root, env = support.GIT_IDENT, stderr = "stdout" }
        )
        eq(code, 0, out)
        eq(os.capture({ "git", "-C", root, "log", "-1", "--format=%s" }), "chore: two\n")
        ok(not fs.exists(root .. "/.jj"), "pull made a .jj folder")
    end)
end
