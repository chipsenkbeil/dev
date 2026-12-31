--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local diff = require("@dev/board/diff")
local fs = require("@dev/fs")
local os = require("@dev/os")
local support = require("./support")

local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }
local GIT_IDENT = { GIT_AUTHOR_NAME = "t", GIT_AUTHOR_EMAIL = "t@example.com" }
local has_jj = os.which("jj") ~= nil
local ODD = { 'we"ird.txt', "back\\slash.txt", "star*.txt", "starX.txt", "plain.txt" }

local function must(code, message)
    assert(code == 0, tostring(message))
end

local function dev(root, home, args, cwd)
    local env = {
        HOME = home,
        XDG_STATE_HOME = home .. "/state",
        JJ_USER = "t",
        JJ_EMAIL = "t@example.com",
    }
    return support.dev(root, args, { env = env, cwd = cwd, split = true })
end

local function project()
    local config = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
    local root = support.sandbox({ [".dev/config.toml"] = config }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(home .. "/.config/dev/config.toml", ""))
    return root, home
end

local function add_card(root, home)
    must(select(2, dev(root, home, { "board", "init" })))
    support.drop_turn_card(support.board_file(home, "mine"))
    local out, code = dev(root, home, {
        "board",
        "add",
        "Card",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    })
    must(code, out)
    return assert(out:match("added (%x+)"), out)
end

local function write_all(folder, names, text)
    for _, name in ipairs(names) do
        assert(fs.write(folder .. "/" .. name, text))
    end
end

local function named_folder(root, home)
    local named = home .. "/.local/share/workspaces/" .. fs.basename(root)
    assert(fs.mkdir(named, { parents = true }))
    return named
end

test("board diff wraps each path so a quote, a backslash and a glob stay literal", function()
    -- Wrap a path with a quote, a backslash and a glob for jj and for git
    local jj_words = diff.path_words("jj", { 'we"ird.txt', "back\\slash.txt", "star*.txt" })
    eq(jj_words, { 'root:"we\\"ird.txt"', 'root:"back\\\\slash.txt"', 'root:"star*.txt"' })
    eq(diff.path_words("git", { "star*.txt" }), { ":(top,literal)star*.txt" })

    -- Put the git paths after a double dash
    local argv = diff.argv("/w", "git", { stat = true, paths = { "a" } })
    eq(argv[#argv - 1], "--")
    eq(argv[#argv], ":(top,literal)a")

    -- Name the interdiff and the workspace in the jj command
    argv = diff.argv("/w", "jj", { from = "abc", stat = false, paths = { "a" } })
    eq(
        table.concat(argv, " "),
        'jj --no-pager --color never -R /w interdiff --from abc --to @ root:"a"'
    )
end)

if has_jj then
    local function jj(root, ...)
        local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
        local out, code = os.capture(argv, { stderr = "null", env = IDENT })
        assert(code == 0, out)
        return out
    end

    local function workspace()
        local root, home = project()
        local init = { stdout = "null", stderr = "null", env = IDENT }
        must(os.run({ "jj", "git", "init", root }, init))
        jj(root, "commit", "-m", "base")
        local id = add_card(root, home)
        local ws = named_folder(root, home) .. "/" .. id
        jj(root, "workspace", "add", "--name", id, "-r", "@-", ws)
        return root, home, id, ws
    end

    test("board diff prints the card change from any folder and reads paths literally", function()
        -- Change five files in the workspace and one in the primary checkout
        local root, home, id, ws = workspace()
        write_all(ws, ODD, "work\n")
        assert(fs.write(root .. "/primary-only.txt", "primary\n"))

        -- Print the diff from the primary checkout and from the workspace
        local from_root, code = dev(root, home, { "board", "diff", id }, root)
        eq(code, 0, from_root)
        local from_ws = dev(root, home, { "board", "diff", id }, ws)
        eq(from_ws, from_root)
        ok(from_root:find("plain.txt", 1, true), from_root)
        ok(not from_root:find("primary-only", 1, true), from_root)

        -- Limit it to a path with a glob character and see only that file
        local starred = dev(root, home, { "board", "diff", id, "star*.txt" }, root)
        ok(starred:find("star*.txt", 1, true), starred)
        ok(not starred:find("starX.txt", 1, true), starred)

        -- Limit it to a quote and to a backslash
        local quoted = dev(root, home, { "board", "diff", id, 'we"ird.txt' }, root)
        ok(quoted:find('we"ird.txt', 1, true), quoted)
        ok(not quoted:find("plain.txt", 1, true), quoted)
        local slashed = dev(root, home, { "board", "diff", id, "back\\slash.txt" }, root)
        ok(slashed:find("back\\slash.txt", 1, true), slashed)
        ok(not slashed:find("plain.txt", 1, true), slashed)

        -- Print the file list alone
        local stat = dev(root, home, { "board", "diff", id, "--stat" }, root)
        ok(stat:find("5 files changed", 1, true), stat)
    end)

    test("board diff from prints the interdiff of one change", function()
        -- Change two files, remember the commit, then change one again and add a third
        local root, home, id, ws = workspace()
        assert(fs.write(ws .. "/a.txt", "one\n"))
        assert(fs.write(ws .. "/c.txt", "early\n"))
        jj(ws, "describe", "-m", "work")
        local first = jj(ws, "log", "-r", "@", "--no-graph", "-T", "commit_id"):gsub("%s+$", "")
        assert(fs.write(ws .. "/a.txt", "two\n"))
        assert(fs.write(ws .. "/b.txt", "new\n"))

        -- Print the interdiff and see it holds the second round only
        local out, code, err = dev(root, home, { "board", "diff", id, "--from", first }, root)
        eq(code, 0, err)
        ok(out:find("b.txt", 1, true), out)
        ok(out:find("one", 1, true) and out:find("two", 1, true), out)
        ok(not out:find("c.txt", 1, true), out)

        -- Print it for one path
        out = dev(root, home, { "board", "diff", id, "--from", first, "b.txt" }, root)
        ok(out:find("b.txt", 1, true) and not out:find("a.txt", 1, true), out)

        -- Refuse the base commit, which belongs to another change
        local base = jj(ws, "log", "-r", "@-", "--no-graph", "-T", "commit_id"):gsub("%s+$", "")
        out, code, err = dev(root, home, { "board", "diff", id, "--from", base }, root)
        eq(code, 1, out)
        ok(err:find("another change", 1, true), err)
    end)
end

local function git(folder, ...)
    local argv = { "git", "-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
    local out, code = os.capture(argv, { stderr = "null", env = GIT_IDENT })
    assert(code == 0, out)
    return out
end

local function git_project()
    local root, home = project()
    must(os.run({ "git", "init", "-q", "-b", "main", root }, { stdout = "null" }))
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "base")
    return root, home
end

test("board diff reads the card workspace and never the primary", function()
    -- Refuse a card that has no workspace and name the command that makes one
    local root, home = git_project()
    local id = add_card(root, home)
    assert(fs.write(root .. "/primary-only.txt", "primary\n"))
    local out, code, err = dev(root, home, { "board", "diff", id }, root)
    eq(code, 1, out)
    ok(err:find("dev vcs ws new " .. id, 1, true), err)
    ok(not out:find("primary-only", 1, true), out)

    -- Refuse a card no board holds
    out, code = dev(root, home, { "board", "diff", "deadbeef" }, root)
    eq(code, 1, out)
end)

test("board diff from in git takes any commit and says it does not check the change", function()
    -- Make a worktree named for the card
    local root, home = git_project()
    local id = add_card(root, home)
    local ws = named_folder(root, home) .. "/" .. id
    git(root, "worktree", "add", "-q", "-b", "card", ws)

    -- Commit three times in the worktree
    assert(fs.write(ws .. "/a.txt", "one\n"))
    git(ws, "add", "-A")
    git(ws, "commit", "-q", "-m", "first")
    local first = git(ws, "rev-parse", "HEAD"):gsub("%s+$", "")
    assert(fs.write(ws .. "/b.txt", "two\n"))
    git(ws, "add", "-A")
    git(ws, "commit", "-q", "-m", "second")
    assert(fs.write(ws .. "/c.txt", "three\n"))
    git(ws, "add", "-A")
    git(ws, "commit", "-q", "-m", "third")

    -- Print the change and see it holds the last commit only
    local out, code, err = dev(root, home, { "board", "diff", id }, root)
    eq(code, 0, err)
    ok(out:find("c.txt", 1, true) and not out:find("b.txt", 1, true), out)

    -- Print the file list from the first commit and see the two commits after it
    out, code, err = dev(root, home, { "board", "diff", id, "--from", first, "--stat" }, root)
    eq(code, 0, err)
    ok(out:find("b.txt", 1, true) and out:find("c.txt", 1, true), out)
    ok(not out:find("a.txt", 1, true), out)
    ok(err:find("does not check", 1, true), err)

    -- Refuse a word that git would read as an option
    out, code, err = dev(root, home, { "board", "diff", id, "--from=--output=x" }, root)
    eq(code, 1, out)
end)
