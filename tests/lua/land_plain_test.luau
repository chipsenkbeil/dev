--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local IDENT = support.GIT_IDENT
local git = support.git
local rev = support.rev

local BOARD = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
local COMMAND = table.concat({ BOARD, "[board.land]", 'command = "make land-it"', "" }, "\n")
local GUARD = "This repo has a board, so land a card with `dev board land CARD`."

local function project(config)
    -- Make a bare remote and a project that pushes to it
    local root = support.sandbox({ [".dev/config.toml"] = config or "" }, {})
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

local function with_env(extra)
    local env = {}
    for name, value in pairs(IDENT) do
        env[name] = value
    end
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return { env = env }
end

test("dev vcs land lands the change of a repo with no board", function()
    -- Move trunk past the base of the work branch
    local root, bare = project()
    git(root, "checkout", "-q", "master")
    assert(fs.write(root .. "/trunk.txt", "two\n"), "write failed")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: trunk")
    git(root, "push", "-q", "origin", "master")
    local trunk = rev(bare, "refs/heads/master")
    git(root, "checkout", "-q", "work")

    -- Expect the change rebased onto the new trunk and landed
    local out, code = support.dev(root, { "vcs", "land" }, with_env())
    eq(code, 0, out)
    eq(rev(bare, "refs/heads/master"), rev(root, "HEAD"))
    eq(rev(root, "HEAD~1"), trunk)
end)

test("dev vcs land refuses a change that conflicts with trunk and lands nothing", function()
    -- Move trunk with a commit that edits the file the change edits
    local root, bare = project()
    git(root, "checkout", "-q", "master")
    assert(fs.write(root .. "/work.txt", "two\n"), "write failed")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: trunk")
    git(root, "push", "-q", "origin", "master")
    local trunk = rev(bare, "refs/heads/master")
    git(root, "checkout", "-q", "work")
    local work = rev(root, "HEAD")

    -- Expect the refusal, trunk unmoved and the change left as it was
    local out, code = support.dev(root, { "vcs", "land" }, with_env())
    eq(code, 1, out)
    ok(out:find("The rebase onto trunk failed.", 1, true), out)
    eq(rev(bare, "refs/heads/master"), trunk)
    eq(rev(root, "HEAD"), work)
    eq(fs.exists(root .. "/.git/rebase-merge"), false)
end)

test("dev vcs land takes no card flag", function()
    local root, bare = project()
    local trunk = rev(bare, "refs/heads/master")
    local out, code = support.dev(root, { "vcs", "land", "--card", "abcdef12" }, with_env())
    eq(code, 2, out)
    eq(rev(bare, "refs/heads/master"), trunk)
end)

test("dev vcs land in a repo with a board names dev board land", function()
    -- Land in a repo with a board and no land command
    local root, bare = project(BOARD)
    local trunk = rev(bare, "refs/heads/master")
    local out, code = support.dev(root, { "vcs", "land" }, with_env())

    -- Expect the refusal and nothing landed
    eq(code, 1, out)
    ok(out:find(GUARD, 1, true), out)
    eq(rev(bare, "refs/heads/master"), trunk)
end)

test("vcs land passes the board guard for the env dry run and undo", function()
    -- Land with the env that dev board land sets
    local root, bare = project(BOARD)
    local out, code = support.dev(root, { "vcs", "land" }, with_env({ DEV_BOARD_LAND = "1" }))
    eq(code, 0, out)
    eq(rev(bare, "refs/heads/master"), rev(root, "HEAD"))

    -- Pass the guard with each flag and stop at git, which has no jj land to run
    local other, other_bare = project(BOARD)
    local before = rev(other_bare, "refs/heads/master")
    for _, flag in ipairs({ "--dry-run", "--undo" }) do
        out, code = support.dev(other, { "vcs", "land", flag }, with_env())
        eq(code, 2, out)
        ok(out:find("need a jj repo", 1, true), out)
        eq(out:find(GUARD, 1, true), nil, out)
        eq(rev(other_bare, "refs/heads/master"), before)
    end
end)

if os.which("jj") then
    local LAND_STUB = table.concat({
        "#!/bin/sh",
        'for word in "$@"; do',
        '    if [ "$word" = land ]; then',
        '        echo "stub jj $*"',
        "        exit 3",
        "    fi",
        "done",
        'exec "$REAL_JJ" "$@"',
        "",
    }, "\n")

    test("dev vcs land passes a dry run and an undo to jj land in a jj repo", function()
        -- Make a jj repo with a board and a jj first on PATH that answers land itself
        local root = support.jj_project()
        assert(fs.mkdir(root .. "/.dev", { parents = true }), "mkdir failed")
        assert(fs.write(root .. "/.dev/config.toml", BOARD), "write failed")
        assert(fs.mkdir(root .. "/bin", { parents = true }), "mkdir failed")
        assert(fs.write(root .. "/bin/jj", LAND_STUB), "write failed")
        assert(os.run({ "chmod", "755", root .. "/bin/jj" }) == 0, "chmod failed")

        -- Expect each flag to reach jj land as its own word, with jj's exit code
        for _, pair in ipairs({ { "--dry-run", "--undo" }, { "--undo", "--dry-run" } }) do
            local flag, other = pair[1], pair[2]
            local out, code =
                support.dev(root, { "vcs", "land", flag }, with_env({ REAL_JJ = os.which("jj") }))
            eq(code, 3, out)
            ok(out:find(`land {flag}`, 1, true), out)
            eq(out:find(other, 1, true), nil, out)
            eq(out:find(GUARD, 1, true), nil, out)
        end
    end)
end

test("vcs land names the repo land command", function()
    -- Land in a repo whose board names its own land command
    local root, bare = project(COMMAND)
    local trunk = rev(bare, "refs/heads/master")

    -- Expect no exception for the env, the dry run or the undo
    local calls = {
        { args = { "vcs", "land" }, extra = nil },
        { args = { "vcs", "land" }, extra = { DEV_BOARD_LAND = "1" } },
        { args = { "vcs", "land", "--dry-run" }, extra = nil },
        { args = { "vcs", "land", "--undo" }, extra = nil },
    }
    for _, call in ipairs(calls) do
        local out, code = support.dev(root, call.args, with_env(call.extra))
        eq(code, 1, out)
        ok(
            out:find(
                "This repo lands cards with `make land-it`, so `dev vcs land` refuses.",
                1,
                true
            ),
            out
        )
        ok(out:find("Run `make land-it` instead.", 1, true), out)
        eq(rev(bare, "refs/heads/master"), trunk)
    end
end)
