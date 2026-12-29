--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local land = require("@dev/board/land")
local os = require("@dev/os")
local support = require("./support")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok

local function jj(root, ...)
    local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
    local out, code = os.capture(argv, { env = support.JJ_IDENT, stderr = "null" })
    assert(code == 0, "jj failed: " .. table.concat({ ... }, " "))
    return out
end

local function write(root, path, text)
    assert(fs.mkdir(fs.dirname(root .. "/" .. path), { parents = true }), "mkdir failed")
    assert(fs.write(root .. "/" .. path, text), "write failed")
end

local function doc(line, text)
    local lines = {}
    for i = 1, 20 do
        lines[i] = "line " .. i
    end
    if line then
        lines[line] = text
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

local function names(list, field)
    local out = {}
    for _, item in ipairs(list) do
        out[#out + 1] = item[field]
    end
    return out
end

local function seeded_jj()
    local root = support.jj_project()
    write(root, "docs/boards.md", doc())
    write(root, "README.md", doc())
    jj(root, "commit", "-m", "docs")
    jj(root, "bookmark", "set", "master", "-r", "@-")
    jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
    return root
end

local function jj_card(root, files)
    jj(root, "new", "trunk()", "-m", "feat: card")
    for path, text in pairs(files) do
        write(root, path, text)
    end
    return jj(root, "log", "-r", "@", "--no-graph", "-T", "commit_id")
end

local function commit_of(root, rev)
    return jj(root, "log", "-r", rev, "--no-graph", "-T", "commit_id")
end

local function change_of(root, rev)
    return jj(root, "log", "-r", rev, "--no-graph", "-T", "change_id")
end

test("land.stack keeps the order and change ids", function()
    -- Build three cards on trunk that touch different files
    local root = seeded_jj()
    local a = jj_card(root, { ["a.txt"] = "a\n" })
    local b = jj_card(root, { ["b.txt"] = "b\n" })
    local c = jj_card(root, { ["c.txt"] = "c\n" })
    jj(root, "new", "trunk()")
    local changes = { c = change_of(root, c), b = change_of(root, b), a = change_of(root, a) }

    -- Give the last card a workspace of its own
    local work = assert(fs.realpath(support.tempdir())) .. "/card-a"
    jj(root, "workspace", "add", "--name", "card-a", work)
    jj(work, "edit", a)

    -- Give the middle card a workspace on a child of it
    local tail = assert(fs.realpath(support.tempdir())) .. "/tail"
    jj(root, "workspace", "add", "--name", "tail", "-r", b, tail)

    -- Stack the cards in an order that is not their creation order
    local stacked = land.stack(root, {
        { card = "c1", commit = c },
        { card = "b1", commit = b },
        { card = "a1", commit = a },
    })

    -- Expect every card kept in that order, on one line above trunk, with its change id
    eq(stacked.dropped, {})
    eq(names(stacked.kept, "card"), { "c1", "b1", "a1" })
    eq(names(stacked.kept, "verified"), { c, b, a })
    local kept = names(stacked.kept, "commit")
    eq(change_of(root, kept[1]), changes.c)
    eq(change_of(root, kept[2]), changes.b)
    eq(change_of(root, kept[3]), changes.a)
    eq(commit_of(root, kept[1] .. "-"), commit_of(root, "trunk()"))
    eq(commit_of(root, kept[2] .. "-"), kept[1])
    eq(commit_of(root, kept[3] .. "-"), kept[2])

    -- Expect the workspace that sat on the last card moved onto the stacked commit
    eq(commit_of(work, "@"), kept[3])
    eq(#stacked.notes, 2)
    local joined = table.concat(stacked.notes, "\n")
    ok(joined:find("Moved the workspace card-a", 1, true), joined)

    -- Expect the workspace on a child of the middle card to follow it, with the card's change
    eq(commit_of(tail, "@-"), kept[2])
    ok(joined:find("Moved the workspace tail", 1, true), joined)
    eq(fs.read(tail .. "/b.txt"), "b\n")
end)

test("land.stack drops a card that shares a source path but not a docs path", function()
    -- Build a card, a second one that edits the first one's source file and a third one that
    -- shares only docs and top-level doc files with the first
    local root = seeded_jj()
    local a = jj_card(root, {
        ["src/x.lua"] = "x\n",
        ["docs/boards.md"] = doc(1, "a"),
        ["README.md"] = doc(1, "a"),
        ["CLAUDE.md"] = "same\n",
        ["AGENTS.md"] = "same\n",
    })
    local b = jj_card(root, { ["src/x.lua"] = "y\n" })
    local c = jj_card(root, {
        ["docs/boards.md"] = doc(20, "c"),
        ["README.md"] = doc(20, "c"),
        ["CLAUDE.md"] = "same\n",
        ["AGENTS.md"] = "same\n",
    })
    jj(root, "new", "trunk()")

    -- Stack all three
    local stacked = land.stack(root, {
        { card = "a1", commit = a },
        { card = "b1", commit = b },
        { card = "c1", commit = c },
    })

    -- Expect the source clash dropped with both cards and the path named, and the docs kept
    eq(names(stacked.kept, "card"), { "a1", "c1" })
    eq(names(stacked.dropped, "card"), { "b1" })
    local reason = stacked.dropped[1].reason
    eq(stacked.dropped[1].kind, "overlap")
    ok(reason:find("b1", 1, true), reason)
    ok(reason:find("a1", 1, true), reason)
    ok(reason:find("src/x.lua", 1, true), reason)
    eq(commit_of(root, stacked.kept[2].commit .. "-"), stacked.kept[1].commit)
end)

test("land.stack drops a commit whose files cannot be read", function()
    -- Stack a commit id that jj does not hold ahead of a real card
    local root = seeded_jj()
    local a = jj_card(root, { ["a.txt"] = "a\n" })
    jj(root, "new", "trunk()")
    local stacked = land.stack(root, {
        { card = "gone", commit = ("f"):rep(40) },
        { card = "a1", commit = a },
    })

    -- Expect the unreadable one dropped with a reason and the real one stacked
    eq(names(stacked.dropped, "card"), { "gone" })
    ok(stacked.dropped[1].reason:find("could not be read", 1, true), stacked.dropped[1].reason)
    eq(stacked.dropped[1].kind, "unreadable")
    eq(names(stacked.kept, "card"), { "a1" })
end)

test("land.stack jj drops a card that conflicts", function()
    -- Build two cards that edit the same doc line, which no path check catches, and a third
    local root = seeded_jj()
    local a = jj_card(root, { ["a.txt"] = "a\n", ["docs/boards.md"] = doc(1, "a") })
    local b = jj_card(root, { ["b.txt"] = "b\n", ["docs/boards.md"] = doc(1, "b") })
    local c = jj_card(root, { ["c.txt"] = "c\n" })
    jj(root, "new", "trunk()")
    local b_change = change_of(root, b)

    -- Stack them
    local stacked = land.stack(root, {
        { card = "a1", commit = a },
        { card = "b1", commit = b },
        { card = "c1", commit = c },
    })

    -- Expect the conflicting card dropped and the later one stacked on the first
    eq(names(stacked.kept, "card"), { "a1", "c1" })
    eq(names(stacked.dropped, "card"), { "b1" })
    ok(stacked.dropped[1].reason:find("conflicts", 1, true), stacked.dropped[1].reason)
    eq(stacked.dropped[1].kind, "conflict")
    eq(commit_of(root, stacked.kept[2].commit .. "-"), stacked.kept[1].commit)

    -- Expect the repo restored: the dropped card keeps its commit and no commit holds a conflict
    eq(commit_of(root, b_change), b)
    eq(jj(root, "log", "-r", "conflicts()", "--no-graph", "-T", "commit_id"), "")
end)

local function git_seeded()
    local root = support.git_project()
    write(root, "docs/boards.md", doc())
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "docs")
    support.git(root, "push", "-q", "origin", "master")
    return root
end

local function git_card(root, name, files)
    support.git(root, "checkout", "-q", "-b", name, "master")
    for path, text in pairs(files) do
        write(root, path, text)
    end
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "feat: " .. name)
    local commit = support.rev(root, "HEAD")
    support.git(root, "checkout", "-q", "master")
    return commit
end

test("land.stack git drops a card that conflicts", function()
    -- Build two cards that edit the same doc line and a third
    local root = git_seeded()
    local a = git_card(root, "a1", { ["a.txt"] = "a\n", ["docs/boards.md"] = doc(1, "a") })
    local b = git_card(root, "b1", { ["b.txt"] = "b\n", ["docs/boards.md"] = doc(1, "b") })
    local c = git_card(root, "c1", { ["c.txt"] = "c\n" })

    -- Stack them
    local stacked
    support.with_vars(support.GIT_IDENT, function()
        stacked = land.stack(root, {
            { card = "a1", commit = a },
            { card = "b1", commit = b },
            { card = "c1", commit = c },
        })
    end)

    -- Expect the conflicting card dropped and the later one stacked on the first, on trunk
    eq(names(stacked.kept, "card"), { "a1", "c1" })
    eq(names(stacked.dropped, "card"), { "b1" })
    ok(stacked.dropped[1].reason:find("conflicts", 1, true), stacked.dropped[1].reason)
    eq(stacked.dropped[1].kind, "conflict")
    local first, second = stacked.kept[1].commit, stacked.kept[2].commit
    eq(support.rev(root, first .. "^"), support.rev(root, "origin/master"))
    eq(support.rev(root, second .. "^"), first)
    eq(stacked.kept[1].verified, a)

    -- Expect the stacked commits to hold their files and the temporary worktree gone
    local out = os.capture({ "git", "-C", root, "show", second .. ":c.txt" })
    eq(out, "c\n")
    local worktrees = os.capture({ "git", "-C", root, "worktree", "list", "--porcelain" })
    eq(select(2, worktrees:gsub("worktree ", "")), 1)
end)
