--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local json = require("@dev/json")
local os = require("@dev/os")
local support = require("./support")

local OLD_FIRST = "20200101T000000Z"
local OLD_SECOND = "20200102T000000Z"
local EMPTY_MANIFEST = '{"repos":[]}'

local function jj(repo, ...)
    support.quietly({ "jj", "-R", repo, ... }, support.JJ_IDENT)
end

local function make_jj(roots, name)
    -- Make a colocated repo with a bookmark, a remote and a snapshotted working copy
    local repo = `{roots}/{name}`
    support.quietly({ "jj", "git", "init", "--colocate", repo }, support.JJ_IDENT)
    jj(repo, "git", "remote", "add", "origin", support.bare_remote())
    assert(fs.write(`{repo}/a.txt`, "one"))
    jj(repo, "commit", "-m", "one")
    jj(repo, "bookmark", "create", "main", "-r", "@-")
    assert(fs.write(`{repo}/b.txt`, "two"))
    jj(repo, "describe", "-m", "wip")
    return repo
end

local function make_git(roots, name)
    -- Make a repo with two branches, a remote and an untracked file
    local repo = `{roots}/{name}`
    support.quietly({ "git", "init", "-q", "-b", "main", repo })
    assert(fs.write(`{repo}/a.txt`, "one"))
    support.git(repo, "add", "-A")
    support.git(repo, "commit", "-q", "-m", "one")
    support.git(repo, "branch", "side")
    support.git(repo, "remote", "add", "origin", support.bare_remote())
    assert(fs.write(`{repo}/loose.txt`, "loose"))
    return repo
end

local function user_home(roots, dir, keep)
    -- Make a home whose user config lists the roots
    local home = support.tempdir()
    assert(fs.mkdir(`{home}/.config/dev`, { parents = true }))
    local quoted = {}
    for _, root in ipairs(type(roots) == "table" and roots or { roots }) do
        quoted[#quoted + 1] = `"{root}"`
    end
    local config = string.format(
        '[backup]\nroots = [%s]\ndir = "%s"\nkeep = %d\n',
        table.concat(quoted, ", "),
        dir,
        keep
    )
    assert(fs.write(`{home}/.config/dev/config.toml`, config))
    return home
end

local function backup(home, args, project)
    -- Run dev vcs backup with the temporary home and keep standard error apart
    local words = { "vcs", "backup" }
    for _, word in ipairs(args) do
        words[#words + 1] = word
    end
    local env = { HOME = home, JJ_USER = "t", JJ_EMAIL = "t@example.com" }
    return support.dev(project or support.sandbox({}, {}), words, { env = env, split = true })
end

local function finished(dir)
    local stamps = {}
    for _, name in ipairs(fs.list(dir) or {}) do
        if name:match("^%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ$") then
            stamps[#stamps + 1] = name
        end
    end
    table.sort(stamps)
    return stamps
end

local function manifest_of(path)
    return json.decode(assert(fs.read(`{path}/manifest.json`)))
end

local function entry_named(manifest, name)
    for _, entry in ipairs(manifest.repos) do
        if entry.name == name then
            return entry
        end
    end
    error(`no entry {name}`)
end

local function names_in(manifest)
    local names = {}
    for _, entry in ipairs(manifest.repos) do
        names[#names + 1] = entry.name
    end
    table.sort(names)
    return names
end

local function op_ids(repo)
    local out = os.capture({
        "jj",
        "--ignore-working-copy",
        "-R",
        repo,
        "op",
        "log",
        "--no-graph",
        "-T",
        'id ++ "\\n"',
    })
    return out
end

local function refs_of(gitdir, pattern)
    local argv = { "git", "--git-dir", gitdir, "for-each-ref", "--format=%(refname)", pattern }
    return os.capture(argv)
end

local function bookmarks_of(repo)
    return os.capture({
        "jj",
        "--ignore-working-copy",
        "-R",
        repo,
        "bookmark",
        "list",
        "-T",
        'name ++ "\\n"',
    })
end

local function working_copy(repo)
    local out = os.capture({
        "jj",
        "--ignore-working-copy",
        "-R",
        repo,
        "log",
        "-r",
        "@",
        "--no-graph",
        "-T",
        "commit_id",
    })
    return out
end

local function sandbox_dirs()
    local roots = support.tempdir()
    local dir = `{support.tempdir()}/backups`
    return roots, dir
end

test("new copies a jj and a git repo as mirrors with a manifest and no new jj operation", function()
    -- Make a jj repo and a git repo under one root
    local roots, dir = sandbox_dirs()
    local alpha = make_jj(roots, "alpha")
    local beta = make_git(roots, "beta")
    local home = user_home(roots, dir, 7)
    local before = op_ids(alpha)

    -- Run the backup
    local out, code, err = backup(home, { "new" })

    -- Expect one finished copy and no partial folder
    eq(code, 0, err)
    local stamps = finished(dir)
    eq(#stamps, 1)
    eq(out, `{dir}/{stamps[1]}\n`)
    eq(fs.exists(`{dir}/{stamps[1]}.partial`), false)

    -- Expect every ref of the jj store in its mirror, refs/jj/keep included, and the recorded state
    local path = `{dir}/{stamps[1]}`
    local manifest = manifest_of(path)
    local jj_entry = entry_named(manifest, "alpha")
    eq(refs_of(`{path}/alpha.git`), refs_of(`{alpha}/.git`))
    eq(jj_entry.refs_mirror, jj_entry.refs_source)
    ok(refs_of(`{path}/alpha.git`, "refs/jj/keep"):find("refs/jj/keep", 1, true))
    eq(jj_entry.operation, before:match("^(%x+)"))
    eq(jj_entry.workspaces[1].commit, working_copy(alpha))
    eq(jj_entry.remotes[1].name, "origin")

    -- Expect the jj op log to have the same length after the run
    eq(op_ids(alpha), before)

    -- Expect the git mirror to hold every ref and the entry to record HEAD and the changes
    local git_entry = entry_named(manifest, "beta")
    eq(refs_of(`{path}/beta.git`), refs_of(`{beta}/.git`))
    eq(git_entry.worktrees[1].branch, "refs/heads/main")
    eq(git_entry.worktrees[1].dirty, true)
end)

test("new copies only a main checkout and refuses two repos with one name", function()
    -- Make a jj repo with a second workspace, a git repo with a worktree and a second root
    local roots, dir = sandbox_dirs()
    local alpha = make_jj(roots, "alpha")
    local beta = make_git(roots, "beta")
    jj(alpha, "workspace", "add", `{roots}/alpha-two`)
    support.git(beta, "worktree", "add", "-q", `{roots}/beta-two`, "-b", "two")
    local home = user_home(roots, dir, 7)

    -- Run the backup
    local _, code, err = backup(home, { "new" })

    -- Expect the secondary workspace and the worktree left out
    eq(code, 0, err)
    local stamps = finished(dir)
    eq(names_in(manifest_of(`{dir}/{stamps[1]}`)), { "alpha", "beta" })

    -- Expect a second repo of the same name to be refused before anything is written
    local other = support.tempdir()
    make_git(other, "alpha")
    local clash = user_home({ roots, other }, dir, 7)
    local _, clash_code, clash_err = backup(clash, { "new" })
    eq(clash_code, 1)
    ok(clash_err:find("Two repositories are named alpha", 1, true), clash_err)
    eq(finished(dir), stamps)
end)

test("new fails naming a repo whose clone fails and leaves the older copies in place", function()
    -- Make a good repo, a git repo with a missing blob and an older finished copy
    local roots, dir = sandbox_dirs()
    make_git(roots, "good")
    local broken = make_git(roots, "broken")
    local blob = support.rev(broken, "HEAD:a.txt")
    assert(fs.remove(`{broken}/.git/objects/{blob:sub(1, 2)}/{blob:sub(3)}`))
    assert(fs.mkdir(`{dir}/{OLD_FIRST}`, { parents = true }))
    assert(fs.write(`{dir}/{OLD_FIRST}/manifest.json`, EMPTY_MANIFEST))
    local home = user_home(roots, dir, 1)

    -- Run the backup
    local out, code, err = backup(home, { "new" })

    -- Expect exit 1 naming the repo, no new copy, no partial folder and the old copy kept
    eq(code, 1)
    ok(err:find("broken", 1, true), err)
    eq(out, "")
    eq(finished(dir), { OLD_FIRST })
    eq(fs.list(dir), { OLD_FIRST })
end)

test("restore rebuilds a jj repo and a git repo and refuses a folder that exists", function()
    -- Make and copy both kinds of repo
    local roots, dir = sandbox_dirs()
    local alpha = make_jj(roots, "alpha")
    local beta = make_git(roots, "beta")
    local home = user_home(roots, dir, 7)
    local _, copied, copy_err = backup(home, { "new" })
    eq(copied, 0, copy_err)
    local restored = support.tempdir()

    -- Expect the jj repo back with its bookmark, remote and working copy on the recorded commit
    local jj_dest = `{restored}/alpha`
    local _, jj_code, jj_err = backup(home, { "restore", "alpha", jj_dest })
    eq(jj_code, 0, jj_err)
    eq(working_copy(jj_dest), working_copy(alpha))
    eq(fs.read(`{jj_dest}/b.txt`), "two")
    eq(bookmarks_of(jj_dest), bookmarks_of(alpha))
    local remotes =
        os.capture({ "jj", "--ignore-working-copy", "-R", jj_dest, "git", "remote", "list" })
    eq(remotes, os.capture({ "jj", "--ignore-working-copy", "-R", alpha, "git", "remote", "list" }))

    -- Expect the git repo back with its branches, remote and HEAD checked out
    local git_dest = `{restored}/beta`
    local _, git_code, git_err = backup(home, { "restore", "beta", git_dest })
    eq(git_code, 0, git_err)
    eq(refs_of(`{git_dest}/.git`, "refs/heads"), refs_of(`{beta}/.git`, "refs/heads"))
    eq(fs.read(`{git_dest}/a.txt`), "one")
    eq(fs.exists(`{git_dest}/loose.txt`), false)
    eq(os.capture({ "git", "-C", git_dest, "symbolic-ref", "HEAD" }), "refs/heads/main\n")
    eq(
        os.capture({ "git", "-C", git_dest, "remote", "get-url", "origin" }),
        os.capture({ "git", "-C", beta, "remote", "get-url", "origin" })
    )

    -- Expect a folder that exists to be refused and left alone
    local _, refused, why = backup(home, { "restore", "beta", git_dest })
    eq(refused, 1)
    ok(why:find("already exists", 1, true), why)
    eq(fs.read(`{git_dest}/a.txt`), "one")
end)

test("restore takes the copy named by from and refuses a repo the copy lacks", function()
    -- Make one copy that holds a repo and an older finished copy that holds none
    local roots, dir = sandbox_dirs()
    make_git(roots, "beta")
    local home = user_home(roots, dir, 7)
    local _, first, first_err = backup(home, { "new" })
    eq(first, 0, first_err)
    local holder = finished(dir)[1]
    assert(fs.mkdir(`{dir}/{OLD_SECOND}`))
    assert(fs.write(`{dir}/{OLD_SECOND}/manifest.json`, EMPTY_MANIFEST))
    local restored = support.tempdir()

    -- Expect from to pick the named copy and an unknown repo to be refused with no folder made
    local _, named, named_err =
        backup(home, { "restore", "beta", `{restored}/one`, "--from", holder })
    eq(named, 0, named_err)
    eq(fs.read(`{restored}/one/a.txt`), "one")
    local _, from_empty, empty_err =
        backup(home, { "restore", "beta", `{restored}/two`, "--from", OLD_SECOND })
    eq(from_empty, 1)
    ok(empty_err:find("holds no beta", 1, true), empty_err)
    local _, unknown, unknown_err = backup(home, { "restore", "nothing", `{restored}/three` })
    eq(unknown, 1)
    ok(unknown_err:find("nothing", 1, true), unknown_err)
    eq(fs.exists(`{restored}/two`), false)
    eq(fs.exists(`{restored}/three`), false)
end)

test("restore removes the new folder when a step fails", function()
    -- Make a copy, then break its mirror
    local roots, dir = sandbox_dirs()
    make_git(roots, "beta")
    local home = user_home(roots, dir, 7)
    local _, copied, copy_err = backup(home, { "new" })
    eq(copied, 0, copy_err)
    assert(fs.remove(`{dir}/{finished(dir)[1]}/beta.git`, { recursive = true }))
    local dest = `{support.tempdir()}/beta`

    -- Restore it and expect exit 1 with no folder left behind
    local _, code, err = backup(home, { "restore", "beta", dest })
    eq(code, 1)
    ok(err:find("Restoring beta failed", 1, true), err)
    eq(fs.exists(dest), false)
end)

test("new removes the oldest copy beyond keep and leaves partial and unfinished folders", function()
    -- Make two older finished copies, a partial folder and a folder with no manifest
    local roots, dir = sandbox_dirs()
    make_git(roots, "beta")
    for _, stamp in ipairs({ OLD_FIRST, OLD_SECOND }) do
        assert(fs.mkdir(`{dir}/{stamp}`, { parents = true }))
        assert(fs.write(`{dir}/{stamp}/manifest.json`, EMPTY_MANIFEST))
    end
    assert(fs.mkdir(`{dir}/20200103T000000Z.partial`))
    assert(fs.mkdir(`{dir}/20200104T000000Z`))
    local home = user_home(roots, dir, 2)

    -- Run the backup with keep 2
    local out, code, err = backup(home, { "new" })

    -- Expect the oldest copy gone and every other folder in place
    eq(code, 0, err)
    local made = out:match("/(%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ)\n$")
    eq(fs.exists(`{dir}/{OLD_FIRST}`), false)
    eq(fs.exists(`{dir}/{OLD_SECOND}`), true)
    eq(fs.exists(`{dir}/20200103T000000Z.partial`), true)
    eq(fs.exists(`{dir}/20200104T000000Z`), true)

    -- Expect ls to list the two kept copies, newest first
    local listed, ls_code = backup(home, { "ls" })
    eq(ls_code, 0)
    eq(listed, `{made}\tbeta\n{OLD_SECOND}\t\n`)
end)

test("ls prints nothing when no copy exists", function()
    -- Point the config at a folder that holds no copy
    local roots, dir = sandbox_dirs()
    make_git(roots, "beta")
    local home = user_home(roots, dir, 7)

    -- Expect an empty list and exit 0
    local out, code = backup(home, { "ls" })
    eq(code, 0)
    eq(out, "")
end)

test("new refuses roots written as a string and says it must be a list", function()
    -- Make a home whose roots setting is one string, not a list
    local home = support.tempdir()
    assert(fs.mkdir(`{home}/.config/dev`, { parents = true }))
    assert(fs.write(`{home}/.config/dev/config.toml`, '[backup]\nroots = "/tmp"\n'))

    -- Expect exit 1 and a sentence that asks for a list of folders
    local out, code, err = backup(home, { "new" })
    eq(code, 1)
    eq(out, "")
    ok(err:find("must be a list of folders", 1, true), err)
end)

test("new exits 1 naming a root it cannot read and leaves no folder behind", function()
    -- Make a root that no one can list, then point the config at it
    local roots, dir = sandbox_dirs()
    make_git(roots, "beta")
    local home = user_home(roots, dir, 7)
    assert(os.run({ "chmod", "000", roots }) == 0, "chmod failed")

    -- Run the backup and put the mode back for the cleanup
    local out, code, err = backup(home, { "new" })
    assert(os.run({ "chmod", "755", roots }) == 0, "chmod failed")

    -- Expect the root named with its reason, and no copy and no partial folder
    eq(code, 1)
    eq(out, "")
    ok(err:find(`The backup root {roots} cannot be read`, 1, true), err)
    eq(fs.exists(dir), false)
end)

test("new without roots exits 1 naming the key and ignores a project config", function()
    -- Make a home with no backup table and a project that sets one
    local home = support.tempdir()
    assert(fs.mkdir(`{home}/.config/dev`, { parents = true }))
    assert(fs.write(`{home}/.config/dev/config.toml`, ""))
    local roots = support.tempdir()
    make_git(roots, "beta")
    local project_dir = `{support.tempdir()}/project-backups`
    local project = support.sandbox({
        [".dev/config.toml"] = string.format(
            '[backup]\nroots = ["%s"]\ndir = "%s"\n',
            roots,
            project_dir
        ),
    }, {})

    -- Run the backup in the project and expect the refusal to name the key
    local out, code, err = backup(home, { "new" }, project)
    eq(code, 1)
    eq(out, "")
    ok(err:find("[backup] roots", 1, true), err)
    eq(fs.exists(project_dir), false)

    -- Run it again with user roots and expect the project roots, dir and keep to count for nothing
    local user_roots, user_dir = sandbox_dirs()
    make_git(user_roots, "alpha")
    local set = user_home(user_roots, user_dir, 7)
    local _, set_code, set_err = backup(set, { "new" }, project)
    eq(set_code, 0, set_err)
    local stamps = finished(user_dir)
    eq(#stamps, 1)
    eq(names_in(manifest_of(`{user_dir}/{stamps[1]}`)), { "alpha" })
    eq(fs.exists(project_dir), false)
end)
