--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local landrows = require("@dev/board/landrows")
local landrun = require("@dev/board/landrun")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local board_support = require("./board_support")
local support = require("./support")
local core = require("@dev/board/core")
local trunk = require("@dev/board/trunk")
local wiring = require("@dev/board/wiring")
local vcs = require("@dev/vcs")

local function git(root, ...)
    local argv = {
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "-c",
        "commit.gpgsign=false",
        ...,
    }
    local code = os.run(argv, { stdout = "null", stderr = "null" })
    assert(code == 0, "git failed: " .. table.concat({ ... }, " "))
end

local function head(root)
    local out = os.capture({ "git", "-C", root, "rev-parse", "HEAD" })
    return (out:gsub("\n$", ""))
end

local function write(root, path, text)
    local dir = (root .. "/" .. path):match("^(.*)/[^/]+$")
    assert(fs.mkdir(dir, { parents = true }), "mkdir failed")
    assert(fs.write(root .. "/" .. path, text), "write failed")
end

local function repo(files)
    local root = assert(fs.realpath(support.tempdir()))
    local code = os.run({ "git", "init", "-q", "-b", "main", root }, { stdout = "null" })
    assert(code == 0, "git init failed")
    for path, text in pairs(files) do
        write(root, path, text)
    end
    write(root, "base.txt", "base\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "base")
    return root
end

local function review_of(kind, commit)
    return { body = "dev-review: kind=" .. kind .. " by=r commit=" .. commit .. " change=-" }
end

test("git state refuses an empty or undescribed commit", function()
    -- Refuse an empty commit
    local root = repo({})
    git(root, "commit", "-q", "--allow-empty", "-m", "empty one")
    local state, message = land.state(root)
    eq(state, nil)
    ok(message:find("is empty", 1, true), message)

    -- Refuse a commit with no description
    write(root, "f.txt", "f\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "--allow-empty-message", "-m", "")
    state, message = land.state(root)
    eq(state, nil)
    ok(message:find("no description", 1, true), message)

    -- Accept the commit once it has a description
    git(root, "commit", "-q", "--amend", "-m", "feat: f")
    state = assert(land.state(root))
    eq(state.commit, head(root))
end)

test("git added and touched list renames at the new path", function()
    -- Make a repo whose files are about to change
    local lines = table.concat({ "one", "two", "three", "four", "five", "six", "seven", "" }, "\n")
    local root = repo({ ["a.txt"] = "a\n", ["b.txt"] = lines, ["c.txt"] = "c\n" })

    -- Rename one file, delete one, edit one and add one in a single commit
    git(root, "mv", "b.txt", "d.txt")
    git(root, "rm", "-q", "c.txt")
    write(root, "a.txt", "a2\n")
    write(root, "e.txt", "e\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: change")

    -- Expect the rename to list at its new path
    local commit = head(root)
    eq(land.added(root, commit), { "d.txt", "e.txt" })
    eq(land.touched(root, commit), { "a.txt", "c.txt", "d.txt", "e.txt" })

    -- Merge a side branch and expect its file to count as touched
    git(root, "checkout", "-q", "-b", "side", "HEAD~1")
    write(root, "s.txt", "s\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "side")
    git(root, "checkout", "-q", "main")
    git(root, "merge", "-q", "--no-ff", "-m", "merge", "side")
    local merged = assert(land.touched(root, head(root)))
    eq(merged, { "a.txt", "c.txt", "d.txt", "e.txt", "s.txt" })
end)

test("git worktree guard refuses a worktree that is not the card", function()
    -- Accept the main checkout
    local root = repo({})
    eq(land.workspace_problem(root, "abc12345"), nil)

    -- Refuse a worktree on a branch other than the card's
    local base = assert(fs.realpath(support.tempdir()))
    git(root, "worktree", "add", "-q", "-b", "other", base .. "/other")
    local problem = land.workspace_problem(base .. "/other", "abc12345")
    ok(problem and problem:find("other", 1, true), tostring(problem))
    ok(problem:find("dev vcs ws new abc12345", 1, true), problem)

    -- Accept a worktree on the card's branch
    git(root, "worktree", "add", "-q", "-b", "abc12345", base .. "/card")
    eq(land.workspace_problem(base .. "/card", "abc12345"), nil)

    -- Accept a worktree on a prefixed branch and refuse one that only contains the id
    git(root, "worktree", "add", "-q", "-b", "r-abc12345", base .. "/prefixed")
    eq(land.workspace_problem(base .. "/prefixed", "abc12345"), nil)
    git(root, "worktree", "add", "-q", "-b", "xabc12345", base .. "/glued")
    problem = land.workspace_problem(base .. "/glued", "abc12345")
    ok(problem and problem:find("dev vcs ws new abc12345", 1, true), tostring(problem))
    git(root, "worktree", "add", "-q", "-b", "r-abc12345-x", base .. "/suffixed")
    problem = land.workspace_problem(base .. "/suffixed", "abc12345")
    ok(problem and problem:find("dev vcs ws new abc12345", 1, true), tostring(problem))

    -- Refuse a detached worktree
    git(root, "worktree", "add", "-q", "--detach", base .. "/loose")
    problem = land.workspace_problem(base .. "/loose", "abc12345")
    ok(problem and problem:find("detached", 1, true), tostring(problem))
end)

test("git reviews carry across an unchanged patch", function()
    -- Commit a numbered file to trunk
    local numbers = {}
    for i = 1, 30 do
        numbers[i] = "line " .. i
    end
    numbers[#numbers + 1] = ""
    local body = table.concat(numbers, "\n")
    local root = repo({ ["f.txt"] = body })

    -- Commit an edit to one line on a work branch
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", (body:gsub("line 15\n", "line fifteen\n")))
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: f")
    local first = head(root)

    -- Move trunk by adding lines on top, then replay the edit over it
    git(root, "checkout", "-q", "main")
    write(root, "f.txt", table.concat({ "top", "more", "lines", "" }, "\n") .. body)
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "trunk moves")
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", first)

    -- Expect the reviews of the original edit to carry
    local state = { commit = head(root), change = "-" }
    local comments = { review_of("code", first), review_of("style", first) }
    eq(land.missing_reviews(comments, state, root), {})
    eq(land.refused_reviews(comments, state, root), {})

    -- Change the patch and expect both reviews to go missing
    write(root, "f.txt", table.concat({ "top", "more", "lines", "changed", "" }, "\n"))
    git(root, "add", "-A")
    git(root, "commit", "-q", "--amend", "-m", "feat: f")
    state = { commit = head(root), change = "-" }
    eq(#land.missing_reviews(comments, state, root), 2)
end)

test(
    "git review at an earlier commit that differs by an executable bit asks for a recheck",
    function()
        -- Review a commit, then amend its description and expect the reviews to carry
        local root = repo({ ["f.txt"] = "one\n" })
        git(root, "checkout", "-q", "-b", "work")
        write(root, "f.txt", "two\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "feat: f")
        local first = head(root)
        local comments = { review_of("code", first), review_of("style", first) }
        git(root, "commit", "-q", "--amend", "-m", "feat: f again")
        local state = { commit = head(root), change = "-" }
        eq(land.missing_reviews(comments, state, root), {})

        -- Flip the executable bit and expect both reviews to go missing
        git(root, "update-index", "--chmod=+x", "f.txt")
        git(root, "commit", "-q", "--amend", "-m", "feat: f again")
        state = { commit = head(root), change = "-" }
        eq(#land.missing_reviews(comments, state, root), 2)
    end
)

test("git test review of an identical earlier patch meets a commit that edits a test", function()
    -- Edit a test on a work branch and replay it over a moved trunk
    local root = repo({ ["tests/a_test.lua"] = "one\n" })
    git(root, "checkout", "-q", "-b", "work")
    write(root, "tests/a_test.lua", "two\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "test: a")
    local first = head(root)
    git(root, "checkout", "-q", "main")
    write(root, "other.txt", "other\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "trunk moves")
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", first)
    local state = { commit = head(root), change = "-" }
    local touched = assert(land.touched(root, state.commit))

    -- Refuse with no test review, and meet it with the review of the earlier commit
    local opts = { root = root, touched = touched }
    local problem = land.missing_test_review({}, state, opts)
    ok(problem:find("tests/a_test.lua", 1, true), problem)
    ok(problem:find("--kind test", 1, true), problem)
    eq(land.missing_test_review({ review_of("test", first) }, state, opts), nil)

    -- Refuse again once the patch differs from the reviewed one
    write(root, "tests/a_test.lua", "three\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "--amend", "-m", "test: a")
    state = { commit = head(root), change = "-" }
    local changed = land.missing_test_review({ review_of("test", first) }, state, opts)
    ok(changed ~= nil, "a review of another patch met the rule")
end)

local function landing(root)
    local backend = {
        root = root,
        stages = {
            verify = support.COLUMN_NAME.VERIFY,
            release = support.COLUMN_NAME.RELEASE,
            done_column = function()
                return support.COLUMN_NAME.DONE
            end,
        },
    }
    local card = {
        id = "81f0e017-0000-4000-8000-000000000000",
        column = support.COLUMN_NAME.VERIFY,
        labels = {},
        outcomes = {},
        checks = {},
    }
    return function(comments: { board.Comment })
        local who = { name = "dev/implementer/x", comments = comments }
        return table.concat(wiring.land_problems(backend, card, who), "\n")
    end
end

test("land_problems refuses a commit that edits a test until a test review exists", function()
    -- Commit an edit to a test
    local root = repo({ ["tests/a_test.lua"] = "one\n" })
    write(root, "tests/a_test.lua", "two\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "test: a")
    local lines = landing(root)

    -- Refuse with no test review and name the kind
    local text = lines({})
    ok(text:find("no test review is recorded", 1, true), text)
    ok(text:find("`dev board review --kind test`", 1, true), text)

    -- Stop refusing once a test review is recorded
    text = lines({ review_of("test", head(root)) })
    eq(text:find("no test review is recorded", 1, true), nil)

    -- Ask for none when the commit touches no test
    local plain = repo({})
    write(plain, "plain.txt", "p\n")
    git(plain, "add", "-A")
    git(plain, "commit", "-q", "-m", "feat: plain")
    eq(landing(plain)({}):find("no test review is recorded", 1, true), nil)
end)

local function jj_record(kind, commit, extra)
    return {
        body = "dev-review: kind="
            .. kind
            .. " by=r commit="
            .. commit
            .. " change=jjid"
            .. (extra or "")
            .. " verdict=clean",
    }
end

test("git resolves the change of a jj record at an identical patch", function()
    -- Commit an edit on a work branch and replay it over moved trunk
    local lines = table.concat({ "one", "two", "three", "four", "five", "six", "seven", "" }, "\n")
    local root = repo({ ["f.txt"] = lines })
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", (lines:gsub("four\n", "FOUR\n")))
    git(root, "commit", "-q", "-a", "-m", "feat: f")
    local first = head(root)
    git(root, "checkout", "-q", "main")
    write(root, "g.txt", "g\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "trunk moves")
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", first)
    local state = { commit = head(root), change = "-" }

    -- Expect the change of a review at the earlier commit, and every kind met by a recheck
    local comments = {
        jj_record("code", first),
        jj_record("style", first),
        jj_record("recheck", first, " of=code"),
        jj_record("recheck", first, " of=style"),
    }
    local resolved = land.resolved(comments, state, root)
    eq(resolved, { commit = state.commit, change = "jjid", resolved = true })
    eq(land.missing_reviews(comments, resolved, root), {})

    -- Expect a jj test review at the earlier commit to meet the test review rule
    local opts = { root = root, touched = { "tests/a_test.lua" } }
    local with_test = { jj_record("test", first) }
    eq(land.missing_test_review(with_test, resolved, opts), nil)
    ok(land.missing_test_review(with_test, state, opts) ~= nil, "unresolved state met it")

    -- Expect a newer git review that asks for work to refuse, and git reviews to meet a jj review
    local mixed = {
        comments[1],
        comments[2],
        { body = review_of("code", state.commit).body .. " verdict=needs-work" },
    }
    eq(#land.refused_reviews(mixed, land.resolved(mixed, state, root), root), 1)
    local git_only =
        { review_of("code", state.commit), review_of("style", state.commit), comments[1] }
    eq(land.missing_reviews(git_only, land.resolved(git_only, state, root), root), {})

    -- Expect an unresolved state to match the resolved one, and a second resolve to agree
    eq(land.missing_reviews(comments, state, root), {})
    eq(land.refused_reviews(comments, state, root), {})
    eq(land.resolved(comments, resolved, root), resolved)

    -- Expect a jj needs-work review at the earlier commit to refuse an unresolved state
    local needs_body = jj_record("code", first).body:gsub("verdict=clean", "verdict=needs-work")
    local jj_needs = { body = needs_body }
    local refusing = { comments[2], jj_needs }
    eq(#land.refused_reviews(refusing, state, root), 1)
    eq(#land.refused_reviews(refusing, state), 0)

    -- Expect an unresolved state without a root to match nothing and name the commit
    local missing = land.missing_reviews(comments, state)
    eq(#missing, 2)
    ok(missing[1]:find("review of commit " .. land.short(state.commit), 1, true), missing[1])

    -- Expect a review at a commit whose patch differs to resolve nothing and stay refused
    write(root, "f.txt", "changed\n")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: f again")
    local changed = { commit = head(root), change = "-" }
    eq(land.resolved(comments, changed, root), changed)
    eq(#land.missing_reviews(comments, land.resolved(comments, changed, root), root), 2)

    -- Expect an expect-fail check record and a jj state to resolve nothing
    local expect_fail = {
        body = check.record(
            { commit = first, change = "other" },
            { { result = check.Result.PASS, run_id = "-", run = "dev lint" } },
            true
        ),
    }
    eq(land.resolved({ expect_fail }, state, root), state)
    local jj_state = { commit = state.commit, change = "mine" }
    eq(land.resolved(comments, jj_state, root), jj_state)
end)

test("git reviews do not carry across an edit moved to repeated text", function()
    -- Commit a file whose text repeats
    local half = table.concat({ "1", "2", "3", "4", "5", "6", "7", "" }, "\n")
    local edited = table.concat({ "1", "2", "3", "4", "5", "X", "6", "7", "" }, "\n")
    local root = repo({ ["f.txt"] = half .. half })

    -- Review an edit made in the first half
    git(root, "checkout", "-q", "-b", "first")
    write(root, "f.txt", edited .. half)
    git(root, "commit", "-q", "-a", "-m", "feat: first")
    local reviewed = head(root)

    -- Make the same edit in the second half on another branch
    git(root, "checkout", "-q", "main")
    git(root, "checkout", "-q", "-b", "second")
    write(root, "f.txt", half .. edited)
    git(root, "commit", "-q", "-a", "-m", "feat: second")

    -- Expect the reviews not to carry
    local state = { commit = head(root), change = "-" }
    local comments = { review_of("code", reviewed), review_of("style", reviewed) }
    eq(#land.missing_reviews(comments, state, root), 2)
end)

test("git reviews carry a root commit with the same patch", function()
    -- Commit a file on a first orphan root
    local root = repo({})
    git(root, "checkout", "-q", "--orphan", "first")
    git(root, "rm", "-rq", "--cached", ".")
    write(root, "f.txt", "same\n")
    git(root, "add", "f.txt")
    git(root, "commit", "-q", "-m", "feat: f")
    local reviewed = head(root)

    -- Commit the same file on a second orphan root
    git(root, "checkout", "-q", "--orphan", "second")
    git(root, "rm", "-rq", "--cached", ".")
    git(root, "add", "f.txt")
    git(root, "commit", "-q", "-m", "feat: f")

    -- Expect the reviews of the first root to carry
    local state = { commit = head(root), change = "-" }
    local comments = { review_of("code", reviewed), review_of("style", reviewed) }
    eq(land.missing_reviews(comments, state, root), {})
end)

test("git reviews do not carry across a conflicting trunk edit", function()
    -- Review an edit to one line on a work branch
    local body = table.concat({ "1", "2", "3", "4", "5", "" }, "\n")
    local root = repo({ ["f.txt"] = body })
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", table.concat({ "1", "2", "A", "4", "5", "" }, "\n"))
    git(root, "commit", "-q", "-a", "-m", "feat: f")
    local reviewed = head(root)

    -- Change the same line differently on trunk
    git(root, "checkout", "-q", "main")
    write(root, "f.txt", table.concat({ "1", "2", "B", "4", "5", "" }, "\n"))
    git(root, "commit", "-q", "-a", "-m", "trunk edits line three")

    -- Replay the reviewed edit over the conflicting trunk
    git(root, "checkout", "-q", "-b", "moved")
    write(root, "f.txt", table.concat({ "1", "2", "A", "4", "5", "" }, "\n"))
    git(root, "commit", "-q", "-a", "-m", "feat: f")

    -- Expect the reviews not to carry
    local state = { commit = head(root), change = "-" }
    local comments = { review_of("code", reviewed), review_of("style", reviewed) }
    eq(#land.missing_reviews(comments, state, root), 2)
end)

test("git template problem reads the template listing", function()
    -- Configure a template folder that syncs to other projects
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[update]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
    })

    -- Commit a Lua template that breaks the template rules
    write(root, "tpl/lint.lua", 'local fs = require("@dev/fs")\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect the problem to name the offending call
    local touched = assert(land.touched(root, head(root)))
    local problem = land.template_problem(root, touched)
    ok(problem and problem:find("calls dev.fs", 1, true), tostring(problem))
end)

test("git template problem ignores the old sync table", function()
    -- Configure the template folder under the old table name
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[sync]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
    })

    -- Commit a Lua template that would break the template rules
    write(root, "tpl/lint.lua", 'local fs = require("@dev/fs")\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect no problem, with the guard quiet
    local touched = assert(land.touched(root, head(root)))
    eq(land.template_problem(root, touched), nil)
end)

test("git template problem reads a Luau template", function()
    -- Configure a template folder and a baked list that lacks one call
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[update]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
        [".dev/baked.txt"] = "dev.fs\n",
    })

    -- Commit a Luau template that calls the unlisted function
    write(root, "tpl/lint.luau", 'local fs = require("@dev/fs")\nreturn fs.exists(1)\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect the problem to name the unlisted call
    local touched = assert(land.touched(root, head(root)))
    local problem = land.template_problem(root, touched)
    ok(problem and problem:find("calls dev.fs.exists", 1, true), tostring(problem))
end)

test("git template problem passes a Luau template whose calls are listed", function()
    -- Configure a template folder and a baked list that holds every call
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[update]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
        [".dev/baked.txt"] = "dev.fs\ndev.fs.exists\n",
    })

    -- Commit a Luau template that calls only listed functions
    write(root, "tpl/lint.luau", 'local fs = require("@dev/fs")\nreturn fs.exists(1)\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect no problem
    local touched = assert(land.touched(root, head(root)))
    eq(land.template_problem(root, touched), nil)
end)

test("git template problem refuses entries the landing commit adds", function()
    -- Configure a template folder and a baked list on trunk
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[update]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
        [".dev/baked.txt"] = "dev.fs\n",
    })

    -- Commit a template and the entry it calls together
    write(root, "tpl/lint.lua", 'local fs = require("@dev/fs")\nreturn fs.exists(1)\n')
    write(root, ".dev/baked.txt", "dev.fs\ndev.fs.exists\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect the problem to name the entry only the commit lists
    local touched = assert(land.touched(root, head(root)))
    local problem = land.template_problem(root, touched)
    ok(problem and problem:find("calls dev.fs.exists", 1, true), tostring(problem))
end)

local function rebuilt_config(rev)
    return table.concat({
        "[update]",
        'templates = ["tpl"]',
        'baked = ".dev/baked.txt"',
        'baked_rev = "' .. rev .. '"',
        "",
    }, "\n")
end

test("git template problem follows the update.baked_rev rebuild", function()
    -- Land the baked entries first
    local root = repo({})
    write(root, ".dev/baked.txt", "dev.fs\ndev.fs.exists\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: dev change")
    local rebuilt = head(root)

    -- Point the config at that rebuild rev and commit the template
    write(root, ".dev/config.toml", rebuilt_config(rebuilt))
    write(root, "tpl/lint.lua", 'local fs = require("@dev/fs")\nreturn fs.exists(1)\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: template")

    -- Expect no problem, and a problem for an unknown rev
    local touched = assert(land.touched(root, head(root)))
    eq(land.template_problem(root, touched), nil)
    write(root, ".dev/config.toml", rebuilt_config("nowhere"))
    local problem = land.template_problem(root, touched)
    ok(problem and problem:find("names is not a known commit", 1, true), tostring(problem))
end)

test("git template problem skips a synced file that is not Lua", function()
    -- Configure a template folder that syncs to other projects
    local root = repo({
        [".dev/config.toml"] = table.concat({
            "[update]",
            'templates = ["tpl"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"),
    })

    -- Commit a non-Lua template that holds Lua-looking text
    write(root, "tpl/README.md", 'local ui = require("@dev/ui")\n')
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "docs: template")

    -- Expect no problem for it
    local touched = assert(land.touched(root, head(root)))
    eq(land.template_problem(root, touched), nil)
end)

local NUMBERED = {}
for i = 1, 30 do
    NUMBERED[i] = "line " .. i
end
NUMBERED[#NUMBERED + 1] = ""
local BODY = table.concat(NUMBERED, "\n")

local function with_origin(files)
    -- Start from a repo holding the files
    local root = repo(files)

    -- Make a bare repo to act as origin
    local bare = assert(fs.realpath(support.tempdir()))
    local code = os.run({ "git", "init", "-q", "--bare", bare }, { stdout = "null" })
    assert(code == 0, "git init failed")

    -- Register it as origin and push trunk to it
    git(root, "remote", "add", "origin", bare)
    git(root, "push", "-q", "origin", "main")
    return root
end

local function checked_record(commit)
    local rows = { { result = check.Result.PASS, run_id = "-", run = "dev lint" } }
    return { body = check.record({ commit = commit, change = "-" }, rows, false) }
end

local function carry_opts(root, checked)
    return {
        root = root,
        comments = {
            checked_record(checked),
            review_of("code", checked),
            review_of("style", checked),
        },
        state = { commit = head(root), change = "-" },
        rows = { "dev lint" },
    }
end

local function checked_then_trunk_moves(other)
    -- Start from a repo with an origin
    local root = with_origin({ ["f.txt"] = BODY })

    -- Check in an edit to one line on a work branch
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", (BODY:gsub("line 15\n", "line fifteen\n")))
    git(root, "commit", "-q", "-a", "-m", "feat: f")
    local checked = head(root)

    -- Move trunk ahead of the work branch and push it
    git(root, "checkout", "-q", "main")
    if other then
        write(root, other, "other\n")
        git(root, "add", other)
    else
        write(root, "f.txt", "top\n" .. BODY)
    end
    git(root, "commit", "-q", "-a", "-m", "trunk moves")
    git(root, "push", "-q", "origin", "main")
    return root, checked
end

test("git trunk problem names a moved trunk", function()
    -- Commit on a work branch of a repo with an origin
    local root = with_origin({})
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", "f\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: f")

    -- Expect no problem while trunk stands still
    eq(land.trunk_problem(root), nil)

    -- Move trunk ahead and push it, then return to the work branch
    git(root, "checkout", "-q", "main")
    write(root, "g.txt", "g\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "trunk moves")
    git(root, "push", "-q", "origin", "main")
    git(root, "checkout", "-q", "work")

    -- Expect the problem to say trunk has moved
    local problem = land.trunk_problem(root)
    ok(problem and problem:find("has moved", 1, true), tostring(problem))
end)

test("git carry keeps a check across a rebase with an unchanged patch", function()
    -- Check in an edit, then move trunk beneath it through another file
    local root, checked = checked_then_trunk_moves("g.txt")

    -- Replay the checked edit onto the moved trunk unchanged
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)

    -- Expect the check to carry to the replayed commit
    local commit, problem = land.carry(carry_opts(root, checked))
    eq(commit, checked)
    eq(problem, nil)
end)

test("git carry keeps a check past a trunk edit of the same file", function()
    -- Check in an edit, then move trunk beneath it through the same file
    local root, checked = checked_then_trunk_moves()
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)

    -- Expect the check to carry to the replayed commit
    local commit, problem = land.carry(carry_opts(root, checked))
    eq(commit, checked)
    eq(problem, nil)
end)

test("git carry refuses a changed patch or a moved parent", function()
    -- Check in an edit, then move trunk beneath it
    local root, checked = checked_then_trunk_moves("g.txt")

    -- Replay the edit with an extra change to its patch
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)
    write(root, "f.txt", "top\n" .. BODY .. "extra\n")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: f")

    -- Expect the carry to refuse the changed patch
    local commit, problem = land.carry(carry_opts(root, checked))
    eq(commit, nil)
    ok(problem and problem:find("differs from the checked commit", 1, true), tostring(problem))

    -- Expect the carry to refuse a parent that has moved
    git(root, "checkout", "-q", "-b", "stale", checked)
    git(root, "commit", "-q", "--allow-empty", "-m", "feat: stale")
    commit, problem = land.carry(carry_opts(root, checked))
    eq(commit, nil)
    ok(problem and problem:find("has moved", 1, true), tostring(problem))
end)

test("git recheck skips rows on an unchanged patch", function()
    -- Check in an edit, then reword its commit
    local root = with_origin({})
    git(root, "checkout", "-q", "-b", "work")
    write(root, "f.txt", "f\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: f")
    local checked = head(root)
    git(root, "commit", "-q", "--amend", "-m", "feat: f again")

    -- Expect a shared parent to run no row
    local problem = land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = { "dev lint" },
        note = function()
            error("a shared parent runs no row")
        end,
    })
    eq(problem, nil)

    -- Expect an unchanged patch over a moved trunk to run no row
    local moved_root, first = checked_then_trunk_moves()
    git(moved_root, "checkout", "-q", "-b", "moved")
    git(moved_root, "cherry-pick", first)
    problem = land.recheck_problem({
        root = moved_root,
        commit = first,
        card = "abc12345",
        rows = { "false" },
        note = function()
            error("an unchanged patch over a moved trunk runs no row")
        end,
    })
    eq(problem, nil)

    -- Change the patch and expect the recheck row to run and fail
    write(moved_root, "f.txt", "top\n" .. BODY .. "extra\n")
    git(moved_root, "commit", "-q", "-a", "--amend", "-m", "feat: f")
    problem = land.recheck_problem({
        root = moved_root,
        commit = first,
        card = "abc12345",
        rows = { "false" },
        note = function() end,
    })
    ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
end)

test("git recheck skips a row that the record of this commit holds", function()
    -- Change the patch over a moved trunk, so the recheck row must run
    local root, first = checked_then_trunk_moves()
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", first)
    write(root, "f.txt", "top\n" .. BODY .. "extra\n")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: f")
    local landing = head(root)

    -- Run the row once and write the record of its pass
    local landed = {}
    local problem = land.recheck_problem({
        root = root,
        commit = first,
        card = "abc12345",
        rows = { "true" },
        note = function() end,
        landed = landed,
    })
    eq(problem, nil)
    eq(landed, { { name = "recheck", run = "true", run_id = "-" } })
    local body = landrows.rows_record({ commit = landing, change = "-" }, landed)
    eq(landrows.parse_rows(body).rows, landed)

    -- Expect a record of another commit to hold nothing, and only the newest record to count
    eq(landrows.earlier_rows({ { body = body } }, first), nil)
    local newer = landrows.rows_record({ commit = first, change = "-" }, landed)
    eq(landrows.earlier_rows({ { body = body }, { body = newer } }, landing), nil)
    eq(landrows.earlier_rows({ { body = newer }, { body = body } }, landing).commit, landing)

    -- Expect the record of this commit to skip the row, say why and hand the row back as held
    local notes, again, reported = {}, {}, {}
    problem = land.recheck_problem({
        root = root,
        commit = first,
        card = "abc12345",
        rows = { "true" },
        note = function(text: string)
            notes[#notes + 1] = text
        end,
        report = function(rerun: land.Rerun)
            reported[#reported + 1] = rerun
        end,
        earlier = landrows.earlier_rows({ { body = body } }, landing),
        landed = again,
    })
    eq(problem, nil)
    eq(notes, {
        "Skipping row 1 of 1 with `true`: it passed on commit "
            .. land.short(landing)
            .. " in an earlier land.",
    })
    eq(#reported, 1)
    eq(reported[1].skipped, true)
    eq(again[1].covered, true)

    -- Expect a row the record lacks to run beside the held one, and both to be handed back
    local mixed = {}
    problem = land.recheck_problem({
        root = root,
        commit = first,
        card = "abc12345",
        rows = { "true", "echo" },
        note = function() end,
        earlier = landrows.earlier_rows({ { body = body } }, landing),
        landed = mixed,
    })
    eq(problem, nil)
    eq(mixed, {
        { name = "recheck", run = "true", run_id = "-", covered = true },
        { name = "recheck", run = "echo", run_id = "-" },
    })
end)

test("git land rows record refuses a body that is not one", function()
    local good = "dev-land-rows: commit=ab12 change=- rows=1\n1 compile pass - dev --remote lint"
    ok(landrows.parse_rows(good) ~= nil)
    eq(landrows.parse_rows("dev-check: commit=ab12 change=- rows=1\n1 compile pass - x"), nil)
    eq(landrows.parse_rows("dev-land-rows: commit=ab12 change=- rows=2\n1 compile pass - x"), nil)
    eq(landrows.parse_rows("dev-land-rows: commit=ab12 change=- rows=1\n1 always pass - x"), nil)
    eq(landrows.parse_rows("dev-land-rows: commit=ab12 change=- rows=1\n2 compile pass - x"), nil)
    eq(landrows.parse_rows("dev-land-rows: commit=ab12 change=- rows=1\n1 compile pass zz x"), nil)
end)

test("git recheck reruns rows for an unchanged patch that edits lint", function()
    -- Check in an edit to the lint definition, then move trunk beneath it
    local root = with_origin({ ["f.txt"] = BODY })
    git(root, "checkout", "-q", "-b", "work")
    write(root, ".dev/project/lint.luau", "return 1\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: lint")
    local checked = head(root)
    git(root, "checkout", "-q", "main")
    write(root, "f.txt", "top\n" .. BODY)
    git(root, "commit", "-q", "-a", "-m", "trunk moves")
    git(root, "push", "-q", "origin", "main")

    -- Replay the edit unchanged onto the moved trunk
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)

    -- Expect the row to run once and fail
    local ran = 0
    local problem = land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = { "false" },
        note = function()
            ran = ran + 1
        end,
    })
    eq(ran, 1)
    ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
end)

test("git recheck reruns rows when a binary file changes", function()
    -- Check in a binary file
    local root = with_origin({})
    git(root, "checkout", "-q", "-b", "work")
    write(root, "blob.bin", "a\0one\0")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: blob")
    local checked = head(root)

    -- Change the binary file in an amend
    write(root, "blob.bin", "a\0two\0")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: blob")

    -- Recheck while counting the rows that run
    local ran = 0
    local problem = land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = { "false" },
        note = function()
            ran = ran + 1
        end,
    })

    -- Expect the row to run once and fail
    eq(ran, 1)
    ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
end)

test("git recheck narrows a plain remote test row to the suites the change covers", function()
    -- Make a repo holding a module and its test file
    local root = with_origin({
        ["a/lua/m.lua"] = "return 1\n",
        ["tests/lua/m_test.lua"] = 'require("m")\n',
    })

    -- Check in an edit to the module, then amend it
    git(root, "checkout", "-q", "-b", "work")
    write(root, "a/lua/m.lua", "return 2\n")
    git(root, "commit", "-q", "-a", "-m", "feat: m")
    local checked = head(root)
    write(root, "a/lua/m.lua", "return 3\n")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: m")

    -- Recheck with check.run recording the rows it is asked to run
    local ran = {}
    local original = check.run
    check.run = function(opts: check.RunOpts)
        ran[#ran + 1] = { run = opts.run, argv = opts.argv }
        return { result = check.Result.PASS, run_id = "-", run = opts.run, tail = "" }
    end
    local problem = land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = { "dev --remote lint", "dev --remote test" },
        note = function() end,
    })
    check.run = original

    -- Expect the test row to narrow to the suite that covers the module
    eq(problem, nil)
    eq(ran[1].argv, { "dev", "--remote", "lint" })
    eq(ran[2].run, "dev --remote test")
    eq(ran[2].argv, { "dev", "--remote", "test", "--", "tests/lua/m_test.lua" })
end)

local SUITE_FILES = {
    ["a/lua/m.lua"] = "return 1\n",
    ["a/lua/n.lua"] = "return 1\n",
    ["tests/lua/m_test.lua"] = 'require("m")\n',
    ["tests/lua/n_test.lua"] = 'require("n")\n',
}

local function with_files(extra)
    local files = {}
    for path, text in pairs(SUITE_FILES) do
        files[path] = text
    end
    for path, text in pairs(extra or {}) do
        files[path] = text
    end
    return files
end

local function edit_over_moved_trunk(files, card_edit, trunk_edit)
    -- Check in an edit to one file on a work branch
    local root = with_origin(files)
    git(root, "checkout", "-q", "-b", "work")
    write(root, card_edit, "return 2\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: card")
    local checked = head(root)

    -- Move trunk through another file and push it
    git(root, "checkout", "-q", "main")
    write(root, trunk_edit, "return 3\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: trunk")
    git(root, "push", "-q", "origin", "main")

    -- Replay the edit unchanged onto the moved trunk
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)
    return root, checked
end

local function compile_run(root, checked, rows)
    -- Run the compile rows with check.run recording the rows it is asked to run
    local ran, notes, reruns = {}, {}, {}
    local original = check.run
    check.run = function(opts: check.RunOpts)
        ran[#ran + 1] = { run = opts.run, argv = opts.argv }
        return { result = check.Result.PASS, run_id = "-", run = opts.run, tail = "" }
    end
    local problem = land.compile_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = rows,
        note = function(text: string)
            notes[#notes + 1] = text
        end,
        report = function(rerun: land.Rerun)
            reruns[#reruns + 1] = rerun
        end,
    })
    check.run = original
    return { problem = problem, ran = ran, notes = notes, reruns = reruns }
end

local LINT_AND_TEST = { "dev --remote lint", "dev --remote test" }

test("land compile narrows the test row to the suites both sets reach", function()
    -- Let one suite read both the card module and the trunk module
    local files = with_files({ ["tests/lua/both_test.lua"] = 'require("m")\nrequire("n")\n' })
    local root, checked = edit_over_moved_trunk(files, "a/lua/m.lua", "a/lua/n.lua")

    -- Expect the test row to name the common suite and the lint row to stay as it is
    local got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.problem, nil)
    eq(got.ran[1].argv, { "dev", "--remote", "lint" })
    eq(got.ran[2].argv, { "dev", "--remote", "test", "--", "tests/lua/both_test.lua" })
    eq(got.reruns[2].suites, 1)
end)

test("land compile runs the other sets suites when one set cannot be placed", function()
    -- Move trunk through a file the suite map cannot place
    local root, checked = edit_over_moved_trunk(with_files(), "a/lua/m.lua", "docs.txt")
    local got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.ran[2].argv, { "dev", "--remote", "test", "--", "tests/lua/m_test.lua" })

    -- Change a file the map cannot place in the card instead
    root, checked = edit_over_moved_trunk(with_files(), "docs.txt", "a/lua/n.lua")
    got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.ran[2].argv, { "dev", "--remote", "test", "--", "tests/lua/n_test.lua" })

    -- Expect the whole row when neither set can be placed
    root, checked = edit_over_moved_trunk(with_files(), "docs.txt", "other.txt")
    got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.ran[2].argv, { "dev", "--remote", "test" })
    eq(got.reruns[2].suites, 0)
end)

test("land compile runs the whole test row when the crossed files cannot be read", function()
    -- Check in an edit whose checked commit is one that git does not hold
    local root = edit_over_moved_trunk(with_files(), "a/lua/m.lua", "a/lua/n.lua")
    local unknown = "0123456789abcdef0123456789abcdef01234567"
    eq(land.crossed_files(root, unknown), nil)

    -- Expect the test row whole, never lint alone
    local got = compile_run(root, unknown, LINT_AND_TEST)
    eq(got.problem, nil)
    eq(got.ran[2].argv, { "dev", "--remote", "test" })
    eq(got.reruns[2].suites, 0)
end)

test("land compile runs the test row whole when narrowing is off", function()
    -- Turn narrowing off where narrowing would skip the row
    local root, checked = edit_over_moved_trunk(with_files(), "a/lua/m.lua", "a/lua/n.lua")
    write(root, ".dev/config.toml", "[board.check]\nnarrow = false\n")

    -- Expect the whole row, never a skip
    local got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.ran[2].argv, { "dev", "--remote", "test" })
    eq(got.reruns[2].skipped, false)
end)

test("land compile skips the test row when no suite reads both sets", function()
    -- Move trunk through a module that no suite shares with the card module
    local root, checked = edit_over_moved_trunk(with_files(), "a/lua/m.lua", "a/lua/n.lua")
    eq(land.crossed_files(root, checked), { "a/lua/n.lua" })

    -- Expect only the lint row to run, and a note and a record for the skip
    local got = compile_run(root, checked, LINT_AND_TEST)
    eq(got.problem, nil)
    eq(#got.ran, 1)
    eq(got.ran[1].argv, { "dev", "--remote", "lint" })
    ok(got.notes[2]:find("Skipping row 2 of 2 with `dev --remote test`", 1, true), got.notes[2])
    eq(got.reruns[2].skipped, true)
end)

test("land recheck narrows the test row by the card files alone", function()
    -- Amend the replayed commit so that its patch differs, over a trunk that moved another module
    local root, checked = edit_over_moved_trunk(with_files(), "a/lua/m.lua", "a/lua/n.lua")
    write(root, "a/lua/m.lua", "return 4\n")
    git(root, "commit", "-q", "-a", "--amend", "-m", "feat: card")

    -- Recheck while check.run records the rows it is asked to run
    local ran = {}
    local original = check.run
    check.run = function(opts: check.RunOpts)
        ran[#ran + 1] = opts.argv
        return { result = check.Result.PASS, run_id = "-", run = opts.run, tail = "" }
    end
    local reruns = {}
    local problem = land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = LINT_AND_TEST,
        note = function() end,
        report = function(rerun: land.Rerun)
            reruns[#reruns + 1] = rerun
        end,
    })
    check.run = original

    -- Expect the suites of the card module alone, with the reason the patch changed
    eq(problem, nil)
    eq(ran[2], { "dev", "--remote", "test", "--", "tests/lua/m_test.lua" })
    eq(reruns[2].why, "the patch changed")
end)

test("land done note names each rerun or skipped row with its scope and reason", function()
    -- Rerun a lint row and a test row narrowed, and skip a test row
    local files = with_files({ ["tests/lua/both_test.lua"] = 'require("m")\nrequire("n")\n' })
    local root, checked = edit_over_moved_trunk(files, "a/lua/m.lua", "a/lua/n.lua")
    local narrowed = compile_run(root, checked, LINT_AND_TEST)
    local skip =
        { row = "dev --remote test", skipped = true, suites = 0, why = "no suite reads both" }
    local whole = { row = "dev --remote lint", skipped = false, suites = 0, why = "trunk moved" }

    -- Expect each row, its scope and its reason in the sentences
    eq(
        land.reran_text(narrowed.reruns),
        "Land reran `dev --remote lint` (whole, because trunk moved since the check) and"
            .. " `dev --remote test` (narrowed to 1 suite, because trunk moved since the check,"
            .. " and these suites read both the card files and the files trunk changed) on the"
            .. " rebased commit, and the rest of the check carried over."
    )
    eq(
        land.reran_text({ skip }),
        "Land skipped `dev --remote test`: no suite reads both. The rest of the check carried over."
    )

    -- Expect the reran sentence first when a land reran one row and skipped another
    eq(
        land.reran_text({ skip, whole }),
        "Land reran `dev --remote lint` (whole, because trunk moved) on the rebased commit,"
            .. " and the rest of the check carried over. Land skipped `dev --remote test`:"
            .. " no suite reads both."
    )

    -- Expect no sentence when no row ran
    eq(land.reran_text({}), "")
    eq(land.suites_text(3), "narrowed to 3 suites")
end)

test("git recheck says a check definition edit is why its rows ran", function()
    -- Check in an edit to the lint definition, then replay it unchanged onto a moved trunk
    local root = with_origin({ ["f.txt"] = BODY })
    git(root, "checkout", "-q", "-b", "work")
    write(root, ".dev/project/lint.luau", "return 1\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: lint")
    local checked = head(root)
    git(root, "checkout", "-q", "main")
    write(root, "f.txt", "top\n" .. BODY)
    git(root, "commit", "-q", "-a", "-m", "trunk moves")
    git(root, "push", "-q", "origin", "main")
    git(root, "checkout", "-q", "-b", "moved")
    git(root, "cherry-pick", checked)

    -- Expect the reason to name the definition, not the patch
    local reruns = {}
    local original = check.run
    check.run = function(opts: check.RunOpts)
        return { result = check.Result.PASS, run_id = "-", run = opts.run, tail = "" }
    end
    land.recheck_problem({
        root = root,
        commit = checked,
        card = "abc12345",
        rows = { "dev --remote lint" },
        note = function() end,
        report = function(rerun: land.Rerun)
            reruns[#reruns + 1] = rerun
        end,
    })
    check.run = original
    eq(#reruns, 1)
    eq(reruns[1].why, "the change edits a check definition")
end)

test("git card_touched names both paths of a rename", function()
    -- Make a repo holding a module file
    local body = string.rep("line of the module\n", 20)
    local root = repo({ ["a/lua/old.lua"] = body, ["keep.txt"] = "k\n" })

    -- Rename the module in a commit
    git(root, "mv", "a/lua/old.lua", "a/lua/new.lua")
    git(root, "commit", "-q", "-m", "refactor: rename")

    -- Expect both the new and the old path
    eq(land.card_touched(root), { "a/lua/new.lua", "a/lua/old.lua" })
end)

test("a malformed recheck row prints its reason with one period", function()
    local cases = {
        { row = " ", reason = "A checks row is blank." },
        { row = "a | b", reason = "A row runs as a plain command." },
    }
    for _, case in ipairs(cases) do
        local problem = land.recheck_problem({
            root = "unused",
            commit = "unused",
            card = "abc12345",
            rows = { case.row },
            note = function() end,
        })
        ok(problem and problem:find(case.reason, 1, true), tostring(problem))
        ok(not problem:find("..", 1, true), tostring(problem))
    end
end)

local function landing_env(fn)
    -- Name the environment a landing needs
    local self = runtime.exe
    local set = {
        DEV_SELF = self,
        GIT_COMMITTER_NAME = "t",
        GIT_COMMITTER_EMAIL = "t@example.com",
        GIT_AUTHOR_NAME = "t",
        GIT_AUTHOR_EMAIL = "t@example.com",
    }

    -- Remember the old values and set the new ones
    local before = {}
    for name, value in pairs(set) do
        before[name] = os.getenv(name) or ""
        os.setenv(name, value)
    end

    -- Run the body, keeping its outcome for after the restore
    local passed, err = pcall(fn)

    -- Restore the old values, then rethrow a failure
    for name, value in pairs(before) do
        os.setenv(name, value)
    end
    assert(passed, err)
end

local function remote_main(root)
    local out = os.capture({ "git", "-C", root, "ls-remote", "origin", "refs/heads/main" })
    return out:match("^(%x+)")
end

local function work_behind_trunk()
    -- Commit work on a branch of a repo with an origin
    local root = with_origin({ ["f.txt"] = BODY })
    git(root, "checkout", "-q", "-b", "work")
    write(root, "w.txt", "w\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "feat: work")

    -- Move trunk ahead of the work and push it
    git(root, "checkout", "-q", "main")
    write(root, "g.txt", "g\n")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "trunk moves")
    git(root, "push", "-q", "origin", "main")

    -- Leave the work branch checked out, behind trunk
    git(root, "checkout", "-q", "work")
    return root
end

test("land.git.rebase moves a change onto fetched trunk and refuses the rest", function()
    landing_env(function()
        -- Rebase the change onto trunk, then find nothing left to move
        local root = work_behind_trunk()
        eq(land.rebase(root), true)
        eq(land.rebase(root), false)

        -- Expect the change to sit directly on remote trunk
        local parent = os.capture({ "git", "-C", root, "rev-parse", "HEAD~1" })
        eq(parent:match("^%x+"), remote_main(root))

        -- Stack another commit on the work branch
        write(root, "x.txt", "x\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "feat: stacked")

        -- Move trunk ahead again and return to the work branch
        git(root, "checkout", "-q", "main")
        write(root, "h.txt", "h\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "trunk moves again")
        git(root, "push", "-q", "origin", "main")
        git(root, "checkout", "-q", "work")

        -- Expect the rebase to refuse a stack with an unlanded parent
        local moved, why = land.rebase(root)
        eq(moved, nil)
        ok(why:find("unlanded parent", 1, true), tostring(why))
    end)
end)

test("land.git.rebase names a conflict and leaves the branch where it was", function()
    landing_env(function()
        -- Commit an edit to a file on a work branch
        local root = with_origin({ ["f.txt"] = "one\n" })
        git(root, "checkout", "-q", "-b", "work")
        write(root, "f.txt", "work\n")
        git(root, "commit", "-q", "-a", "-m", "feat: work")
        local before = head(root)

        -- Change the same file differently on trunk and push it
        git(root, "checkout", "-q", "main")
        write(root, "f.txt", "trunk\n")
        git(root, "commit", "-q", "-a", "-m", "trunk moves")
        git(root, "push", "-q", "origin", "main")
        git(root, "checkout", "-q", "work")

        -- Expect the rebase to name the conflict
        local moved, why = land.rebase(root)
        eq(moved, nil)
        ok(why:find("The rebase onto trunk failed", 1, true), tostring(why))

        -- Expect the branch and worktree to be left untouched
        eq(head(root), before)
        local status = os.capture({ "git", "-C", root, "status", "--porcelain" })
        eq(status, "")
    end)
end)

test("land.git.rebase names a failed fetch", function()
    landing_env(function()
        -- Start from a work branch behind trunk
        local root = work_behind_trunk()

        -- Point origin at a repository that does not exist
        git(root, "remote", "set-url", "origin", root .. "/missing")

        -- Expect the rebase to name the failed fetch
        local moved, why = land.rebase(root)
        eq(moved, nil)
        ok(why:find("The fetch from origin failed", 1, true), tostring(why))
    end)
end)

test("land.git.run pushes HEAD to trunk and refuses a rejected push", function()
    landing_env(function()
        -- Rebase a work branch onto trunk
        local root = work_behind_trunk()
        assert(land.rebase(root))
        local commit = head(root)

        -- Land it and expect trunk to hold the commit
        local landed, out = landrun.run(root)
        eq(landed, true, out)
        eq(remote_main(root), commit)
        eq(land.trunk_commit(root, "-"), commit)

        -- Commit on a branch that is behind trunk
        git(root, "checkout", "-q", "-b", "stale", "HEAD~1")
        write(root, "s.txt", "s\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "feat: stale")

        -- Expect the push to be rejected and trunk to stay where it was
        landed, out = landrun.run(root)
        eq(landed, false)
        ok(out:find("rejected", 1, true), out)
        eq(remote_main(root), commit)
        eq(land.trunk_commit(root, "-"), nil)
    end)
end)

test("land.git.run from a worktree on main leaves it on main", function()
    landing_env(function()
        -- Move the main checkout off main, so a worktree can hold it
        local root = with_origin({ ["f.txt"] = BODY })
        git(root, "checkout", "-q", "-b", "side")

        -- Check out main in a worktree and commit one change on it
        local worktree = assert(fs.realpath(support.tempdir())) .. "/wt"
        git(root, "worktree", "add", "-q", worktree, "main")
        write(worktree, "w.txt", "w\n")
        git(worktree, "add", "-A")
        git(worktree, "commit", "-q", "-m", "feat: work")
        local commit = head(worktree)

        -- Land from the worktree and expect trunk to hold the commit
        local landed, out, lines = landrun.run(worktree)
        eq(landed, true, out)
        eq(remote_main(root), commit)

        -- Expect no branch to be dropped, so the worktree stays on main
        eq(#lines, 0)

        -- Expect the worktree to stay on main at the landed commit
        local ref = os.capture({ "git", "-C", worktree, "symbolic-ref", "--short", "HEAD" })
        eq((ref:gsub("\n$", "")), "main")
        eq(head(worktree), commit)
    end)
end)

test("land.git.run names a bad forge kind in a sentence", function()
    landing_env(function()
        -- Start from a work branch behind trunk and remember the forge setting
        local root = work_behind_trunk()
        local before = os.getenv("JJ_FORGE") or ""

        -- Land with a bogus forge, restoring the setting afterwards
        os.setenv("JJ_FORGE", "bogus")
        local ran, landed, out = pcall(landrun.run, root)
        os.setenv("JJ_FORGE", before)
        assert(ran, landed)

        -- Expect one sentence that names what the forge must be
        eq(landed, false)
        ok(out:find("^Trunk cannot be pushed%. Forge must be gerrit"), out)
        ok(out:find("%.$"), out)
    end)
end)

test("trunk-config-forge-refusal reads as one sentence", function()
    landing_env(function()
        -- Start from a repo with an origin and remember the forge setting
        local root = with_origin({})
        local before = os.getenv("JJ_FORGE") or ""

        -- Read the trunk config with a bogus forge, restoring the setting afterwards
        os.setenv("JJ_FORGE", "bogus")
        local ran, text, problem = pcall(land.trunk_config, root)
        os.setenv("JJ_FORGE", before)
        assert(ran, text)

        -- Expect a refusal that reads as one sentence
        eq(text, nil)
        ok(problem:find("^Trunk cannot be read%. %u"), problem)
        ok(problem:find("%.$"), problem)
    end)
end)

test("trunk-config-ref-refusal names the remote without a trunk branch", function()
    landing_env(function()
        -- Start from a repo with no origin yet
        local root = repo({})

        -- Add an origin that holds no branches
        local bare = assert(fs.realpath(support.tempdir()))
        local code = os.run({ "git", "init", "-q", "--bare", bare }, { stdout = "null" })
        assert(code == 0, "git init failed")
        git(root, "remote", "add", "origin", bare)

        -- Expect the refusal to name the remote and the missing branches
        local text, problem = land.trunk_config(root)
        eq(text, nil)
        ok(
            problem:find(
                "^Trunk cannot be read%. The remote origin has no master or main branch%.$"
            ),
            problem
        )
    end)
end)

local FREEZE_ON = "[board.trunk]\nfreeze_on_red = true\n"

---Make a repo that sets the freeze and whose origin holds no trunk branch to read.
local function freeze_without_trunk()
    local root = repo({ [".dev/config.toml"] = FREEZE_ON })
    local bare = assert(fs.realpath(support.tempdir()))
    assert(os.run({ "git", "init", "-q", "--bare", bare }, { stdout = "null" }) == 0)
    git(root, "remote", "add", "origin", bare)
    return root
end

test("the freeze refuses naming the cause when trunk's config cannot be read", function()
    landing_env(function()
        local root = freeze_without_trunk()

        -- Expect the refusal to name the cause and the label that lands past it
        local problem = trunk.freeze_problem(root, "mine", {} :: any, nil)
        eq(
            problem,
            "The freeze could not be checked and `freeze_on_red` is set: Trunk cannot be read. "
                .. "The remote origin has no master or main branch. Land waits until it can be. "
                .. "Only a card labelled `trunk-blocker` lands past the freeze, and dev or a "
                .. "lead with a reason sets that label."
        )
    end)
end)

test("a trunk-blocker card meets no freeze when trunk's config cannot be read", function()
    landing_env(function()
        local root = freeze_without_trunk()
        eq(trunk.freeze_problem(root, "mine", {} :: any, { core.TRUNK_BLOCKER }), nil)
    end)
end)

---Make a repo whose trunk sets the freeze and whose origin is gone, so the fetch fails.
local function freeze_without_origin()
    local root = with_origin({ [".dev/config.toml"] = FREEZE_ON })
    local origin = os.capture({ "git", "-C", root, "remote", "get-url", "origin" }):gsub("\n$", "")
    assert(os.run({ "rm", "-rf", origin }) == 0, "rm failed")
    return root
end

test("the freeze refuses naming the cause when trunk cannot be fetched", function()
    landing_env(function()
        local root = freeze_without_origin()
        eq(
            trunk.freeze_problem(root, "mine", {} :: any, nil),
            "The freeze could not be checked and `freeze_on_red` is set: Trunk could not be "
                .. "fetched or read. Land waits until it can be. Only a card labelled "
                .. "`trunk-blocker` lands past the freeze, and dev or a lead with a reason sets "
                .. "that label."
        )
    end)
end)

test("a trunk-blocker card meets no freeze when trunk cannot be fetched", function()
    landing_env(function()
        local root = freeze_without_origin()
        eq(trunk.freeze_problem(root, "mine", {} :: any, { core.TRUNK_BLOCKER }), nil)
    end)
end)

test(
    "the freeze stays off when trunk has no config file, whatever the working copy sets",
    function()
        landing_env(function()
            -- Push a trunk with no config file, then set the freeze in the working copy alone
            local root = with_origin({})
            write(root, ".dev/config.toml", FREEZE_ON)

            -- Expect no refusal, since the landing change cannot set the freeze
            eq(trunk.freeze_problem(root, "mine", {} :: any, nil), nil)
        end)
    end
)

test("review_waiver reads the exempt row from trunk and never from the change", function()
    landing_env(function()
        -- Name the card's rows and the config that sets the key
        local rows = { "dev --remote lint", "dev bump check x" }
        local waiver_config = '[board.land]\nreview_exempt_check = "dev bump check"\n'

        -- Read the prefix that trunk holds
        local held = with_origin({ [".dev/config.toml"] = waiver_config })
        eq(land.review_waiver(held, rows), { prefix = "dev bump check", rows = rows })

        -- Ignore a key that only the working copy sets
        local own = with_origin({})
        write(own, ".dev/config.toml", waiver_config)
        eq(land.review_waiver(own, rows), nil)

        -- Ignore an empty value and a value that is not a string
        for _, value in ipairs({ '""', "3" }) do
            local text = "[board.land]\nreview_exempt_check = " .. value .. "\n"
            local odd = with_origin({ [".dev/config.toml"] = text })
            eq(land.review_waiver(odd, rows), nil)
        end

        -- Ignore the key when trunk cannot be read
        eq(land.review_waiver(repo({}), rows), nil)
    end)
end)

test("test_paths reads the list from trunk and falls back to tests/", function()
    landing_env(function()
        -- Read the list that trunk holds
        local list = table.concat({ "[board]", 'test_paths = ["spec/", "t/"]', "" }, "\n")
        local held = with_origin({ [".dev/config.toml"] = list })
        eq(land.test_paths(held), { "spec/", "t/" })

        -- Fall back to tests/ when trunk's config sets no list
        local unset = with_origin({ [".dev/config.toml"] = "[board]\n" })
        eq(land.test_paths(unset), { "tests/" })

        -- Ignore a list that only the working copy sets
        local own = with_origin({})
        write(own, ".dev/config.toml", list)
        eq(land.test_paths(own), { "tests/" })

        -- Fall back to tests/ when trunk cannot be read
        eq(land.test_paths(repo({})), { "tests/" })

        -- Refuse a value that is not a list of paths
        for _, value in ipairs({ "[]", '""', "3", '["a", 3]', '[" "]' }) do
            local text = table.concat({ "[board]", "test_paths = " .. value, "" }, "\n")
            local odd = with_origin({ [".dev/config.toml"] = text })
            local paths, problem = land.test_paths(odd)
            eq(paths, nil)
            ok(problem:find("board.test_paths", 1, true), problem)
        end
    end)
end)

local RUST_MODULE = table.concat({
    "fn a() {}",
    "",
    "#[cfg(test)]",
    "mod tests {",
    "    #[test]",
    "    fn t() {",
    "        assert!(true);",
    "    }",
    "}",
    "",
}, "\n")

test("land_problems wants a test review for a Rust test edit and a bad test_paths", function()
    landing_env(function()
        -- Edit inside the test module and expect a refusal that a test review meets
        local root = repo({ ["src/a.rs"] = RUST_MODULE })
        write(root, "src/a.rs", (RUST_MODULE:gsub("assert!%(true%)", "assert!(false)")))
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "fix: test")
        local lines = landing(root)
        local text = lines({})
        ok(text:find("The change edits src/a.rs, and no test review is recorded", 1, true), text)
        eq(lines({ review_of("test", head(root)) }):find("no test review", 1, true), nil)

        -- Edit above the test module and expect no refusal
        local above = repo({ ["src/a.rs"] = RUST_MODULE })
        write(above, "src/a.rs", (RUST_MODULE:gsub("fn a%(%) {}", "fn a() { 1; }")))
        git(above, "add", "-A")
        git(above, "commit", "-q", "-m", "fix: code")
        eq(landing(above)({}):find("no test review", 1, true), nil)

        -- Refuse a test_paths value that is not a list and name the key
        local bad = table.concat({ "[board]", "test_paths = 3", "" }, "\n")
        local odd = with_origin({ [".dev/config.toml"] = bad })
        write(odd, "x.txt", "x\n")
        git(odd, "add", "-A")
        git(odd, "commit", "-q", "-m", "fix: x")
        local refused = landing(odd)({})
        ok(refused:find("`board.test_paths` setting must be a list of paths", 1, true), refused)
    end)
end)

test("rust_tests names the Rust files whose test code a commit changes", function()
    landing_env(function()
        -- Hold a file with a test module, a file without one and a plain text file
        local module = RUST_MODULE
        local files = { ["src/a.rs"] = module, ["src/b.rs"] = "fn b() {}\n", ["n.txt"] = "n\n" }
        local root = repo(files)

        -- Expect an edit in the test module to name its file and an edit of other code not to
        local edited = module:gsub("assert!%(true%)", "assert!(false)")
        write(root, "src/a.rs", edited)
        write(root, "src/b.rs", "fn b() { 1; }\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "test: edit")
        eq(land.rust_tests(root, head(root), { "src/a.rs", "src/b.rs" }), { "src/a.rs" })

        -- Expect an edit above the test module not to count
        write(root, "src/a.rs", (edited:gsub("fn a%(%) {}", "fn a() { 1; }")))
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "fix: edit")
        eq(land.rust_tests(root, head(root), { "src/a.rs" }), {})

        -- Expect a new file with a test function to count
        write(root, "src/c.rs", table.concat({ "#[test]", "fn c() {}", "" }, "\n"))
        write(root, "n.txt", "#[test]")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "test: add")
        eq(land.rust_tests(root, head(root), { "n.txt", "src/c.rs" }), { "src/c.rs" })

        -- Read no diff when the commit touches no Rust file
        eq(land.rust_tests(root, head(root), { "n.txt" }), {})
    end)
end)

test("land.git.settled_commit names a checked commit only once trunk holds it", function()
    landing_env(function()
        -- Rebase a work branch onto trunk and record its commit
        local root = work_behind_trunk()
        assert(land.rebase(root))
        local record = { commit = head(root), change = "-" }

        -- Expect trunk not to hold the commit yet
        eq(land.settled_commit(root, record), nil)

        -- Land the commit and expect trunk to hold it
        local landed, out = landrun.run(root)
        eq(landed, true, out)
        eq(land.settled_commit(root, record), record.commit)
    end)
end)

local function done_move(root, parts)
    local card = board_support.colored("green")
    card.column = support.COLUMN_NAME.VERIFY
    card.labels = parts.labels or {}
    card.outcomes = board_support.outcomes(1, 1)
    local backend = board_support.fake({ card })
    backend.root = root
    backend.listed = parts.notes or {}
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.DONE }, {
        workspace_problem = function()
            return nil
        end,
        clean_up = function()
            return ""
        end,
    })
    return result, backend
end

test("a git card with no unlanded work is refused naming the no-change label", function()
    landing_env(function()
        -- Name the command the refusal must carry
        local NO_CHANGE_COMMAND = `dev board label cccccccc +{board.NO_CHANGE}`

        -- Sit on a trunk commit that holds files
        local root = with_origin({})
        local result, backend = done_move(root, {})
        eq(result.code, 1)
        ok(result.message:find("Its change is not on trunk.", 1, true), result.message)
        ok(result.message:find(NO_CHANGE_COMMAND, 1, true), result.message)
        eq(backend:cards()[1].column, support.COLUMN_NAME.VERIFY)

        -- Sit on an empty commit and read the same sentence once
        git(root, "commit", "-q", "--allow-empty", "-m", "chore: empty")
        result = done_move(root, {})
        eq(result.code, 1)
        ok(result.message:find("There is no change to land.", 1, true), result.message)
        local first, last = result.message:find(NO_CHANGE_COMMAND, 1, true)
        ok(first, result.message)
        eq(result.message:find(NO_CHANGE_COMMAND, last, true), nil, result.message)
    end)
end)

test("a git card labelled no-change moves to Done with no unlanded work", function()
    landing_env(function()
        local root = with_origin({})
        local result = done_move(root, { labels = { board.NO_CHANGE } })
        eq(result.code, nil, result.message)
        eq(result.output, "moved cccccccc to Done")
    end)
end)

test("a git card with a land note is refused without the no-change label sentence", function()
    landing_env(function()
        -- Note a landing that a side branch holds and the checked-out commit does not
        local root = with_origin({})
        git(root, "checkout", "-q", "-b", "side")
        write(root, "f.txt", "f\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "feat: f")
        local note = { body = `Landed commit {head(root):sub(1, 12)} on trunk.` }
        git(root, "checkout", "-q", "main")

        -- Refuse the move, naming dev board land and not the label
        local result = done_move(root, { notes = { note } })
        eq(result.code, 1)
        ok(result.message:find("Run `dev board land cccccccc` first.", 1, true), result.message)
        eq(result.message:find("+" .. board.NO_CHANGE, 1, true), nil, result.message)
    end)
end)

test("land.range reads the commits of a tip that a base lacks from a git repo", function()
    landing_env(function()
        -- Commit twice on top of the first commit
        local root = repo({ ["f.txt"] = "f\n" })
        local first = head(root)
        local second, third
        for i, name in ipairs({ "g.txt", "h.txt" }) do
            write(root, name, "x\n")
            git(root, "add", "-A")
            git(root, "commit", "-q", "-m", `feat: {name}`)
            if i == 1 then
                second = head(root)
            else
                third = head(root)
            end
        end

        -- Expect the two commits past the base, a shortened one matching its full id, and no more
        local commits = land.range(root, third, first)
        eq({ commits[second], commits[third], commits[first] }, { true, true, nil })
        eq(commits[second:sub(1, 12)], true)
        eq(commits[second:sub(1, 3)], nil)
        eq(commits[second:sub(1, 4)], true)

        -- Expect the whole history for a base the repo lacks and nothing for a tip it lacks
        eq(land.range(root, third, string.rep("e", 40))[first], true)
        eq(land.range(root, string.rep("e", 40), first), nil)
    end)
end)

if os.which("jj") then
    test("land.range reads the commits of a tip that a base lacks from a jj repo", function()
        -- Commit twice in a jj repo
        local root = assert(fs.realpath(support.tempdir()))
        local init = { stdout = "null", stderr = "null" }
        eq(os.run({ "jj", "git", "init", root }, init), 0)
        write(root, "f.txt", "f\n")
        eq(os.run({ "jj", "-R", root, "commit", "-m", "feat: f" }, init), 0)
        write(root, "g.txt", "g\n")
        eq(os.run({ "jj", "-R", root, "commit", "-m", "feat: g" }, init), 0)
        local function id(rev)
            local argv = { "jj", "-R", root, "log", "-r", rev, "--no-graph", "-T", "commit_id" }
            return (os.capture(argv))
        end
        local first, second = id("@--"), id("@-")

        -- Expect the commits past the base, a shortened one matching its full id, and no more
        local commits = land.range(root, "@-", first)
        eq({ commits[second], commits[first] }, { true, nil })
        eq(commits[second:sub(1, 12)], true)
        eq(commits[second:sub(1, 3)], nil)

        -- Expect the whole history for a base the repo lacks and nothing for a tip it lacks
        eq(land.range(root, "@-", string.rep("e", 40))[first], true)
        eq(land.range(root, string.rep("e", 40), first), nil)
    end)

    test("a git worktree of a colocated repo reads revisions as git", function()
        landing_env(function()
            -- Make a colocated jj and git repo with a pushed trunk
            local root = with_origin({ ["f.txt"] = BODY })
            local init = { stdout = "null", stderr = "null" }
            local code = os.run({ "jj", "git", "init", "--colocate", root }, init)
            eq(code, 0)
            local pushed = remote_main(root)

            -- Add a git worktree that holds one commit past trunk
            local worktree = assert(fs.realpath(support.tempdir())) .. "/wt"
            git(root, "worktree", "add", "-q", "-b", "wt", worktree)
            write(worktree, "w.txt", "w\n")
            git(worktree, "add", "-A")
            git(worktree, "commit", "-q", "-m", "feat: work")

            -- Expect the worktree root to read as git, not as the jj project
            eq(vcs.backend(root), vcs.JJ)
            eq(vcs.backend(worktree), vcs.GIT)

            -- Expect the pushed SHA to resolve and the ancestor check to answer from the worktree
            eq(land.fetched_commit(worktree, pushed), pushed)
            eq(land.holds(worktree, pushed, "HEAD"), true)
            eq(land.holds(worktree, head(worktree), pushed), false)
        end)
    end)

    test("rust_tests reads the diff of a jj commit", function()
        landing_env(function()
            -- Make a jj repo holding a Rust file with a test module
            local root = assert(fs.realpath(support.tempdir()))
            local init = { stdout = "null", stderr = "null" }
            eq(os.run({ "jj", "git", "init", root }, init), 0)
            eq(vcs.backend(root), vcs.JJ)
            write(root, "src/a.rs", RUST_MODULE)
            eq(land.rust_tests(root, "@", { "src/a.rs" }), { "src/a.rs" })

            -- Move to a child that edits code above the module and expect no test edit
            eq(os.run({ "jj", "-R", root, "new" }, init), 0)
            write(root, "src/a.rs", (RUST_MODULE:gsub("fn a%(%) {}", "fn a() { 1; }")))
            eq(land.rust_tests(root, "@", { "src/a.rs" }), {})

            -- Edit the module and expect the file named
            write(root, "src/a.rs", (RUST_MODULE:gsub("assert!%(true%)", "assert!(false)")))
            eq(land.rust_tests(root, "@", { "src/a.rs" }), { "src/a.rs" })
        end)
    end)
end
