--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local tokenfile = require("@dev/board/tokenfile")
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local pomb = require("@dev/board/pomb")
local review = require("@dev/board/review")
local support = require("./support")

local has_jj = os.which("jj") ~= nil
local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }

local function setup()
    -- Make a repo that names a local board
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    }, {})

    -- Give it a home with an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(home .. "/.config/dev/config.toml", ""))
    return root, home
end

local function dev(root, home, args, cwd, extra)
    local env = {
        HOME = home,
        XDG_STATE_HOME = home .. "/state",
        JJ_USER = "t",
        JJ_EMAIL = "t@example.com",
        DEV_AGENT = "",
    }
    for key, value in pairs(extra or {}) do
        env[key] = value
    end
    return support.dev(root, args, { env = env, cwd = cwd })
end

local function must(first, second)
    local code = type(first) == "number" and first or second
    assert(code == 0, tostring(first))
end

local function git_in(root, ...)
    must(os.run({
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
    }, { stdout = "null" }))
end

local function head_of(root)
    return (os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", ""))
end

local function card_in(root, home)
    -- Create the board and drop the turn card it starts with
    must(dev(root, home, { "board", "init" }))
    support.drop_turn_card(support.board_file(home, "mine"))

    -- Spell out a ready card with every outcome to finish
    local args = {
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
        "--checks",
        support.READY_CHECKS[1],
    }
    for _, outcome in ipairs(support.READY_OUTCOMES) do
        args[#args + 1] = "--done-when"
        args[#args + 1] = outcome.name
    end

    -- Add it and return its id
    local out = dev(root, home, args)
    return assert(out:match("added (%x+)"), out)
end

local function git_root()
    -- Run git in the repo under a fixed identity
    local root, home = setup()
    local function git(...)
        local argv =
            { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
        must(os.run(argv, { stdout = "null" }))
    end

    -- Commit the sandbox as the base
    must(os.run({ "git", "init", "-q", root }, { stdout = "null" }))
    git("add", "-A")
    git("commit", "-q", "-m", "base")

    -- Name the commit the reviews will point at
    local head = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    return root, home, head
end

local function comments(home)
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    return doc.cards[1].comments or {}
end

test("review records the kind, the name and the commit in git", function()
    -- Make a card in a git repo
    local root, home, head = git_root()
    local id = card_in(root, home)

    -- Review it by name at the head commit
    local out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "rev1",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })

    -- Say what was recorded and write the record on the card
    eq(code, 0, out)
    ok(
        out:find(
            "recorded code review by rev1 on " .. id .. " at commit " .. head:sub(1, 12),
            1,
            true
        ),
        out
    )
    eq(
        comments(home)[1].body,
        "dev-review: kind=code by=rev1 commit=" .. head .. " change=- verdict=clean"
    )
    eq(comments(home)[1].kind, "status")
end)

test("review on a local board answers the seat and a later review replaces it", function()
    -- Claim a card in a git repo
    local root, home, head = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "r/one" }))
    local CODE_SEAT = review.seat(review.Kind.CODE)
    local RECHECK_SEAT = review.seat(review.Kind.RECHECK, review.Kind.CODE)
    local function seat_named(name)
        local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
        for _, seat in ipairs(doc.cards[1].seats) do
            if seat.name == name then
                return seat
            end
        end
    end
    local function code_seat()
        return seat_named(CODE_SEAT)
    end
    eq(code_seat(), { name = CODE_SEAT, role = review.SEAT_ROLE })

    -- Ask for changes at the head commit
    local function record(rev, verdict, kind, of)
        local args = {
            "board",
            "review",
            id,
            "--kind",
            kind or review.Kind.CODE,
            "--by",
            "rev1",
            "--rev",
            rev,
            "--verdict",
            verdict,
        }
        if of then
            table.insert(args, "--of")
            table.insert(args, of)
        end
        return dev(root, home, args)
    end
    local out, code = record("HEAD", review.Verdict.MINOR)
    eq(code, 0, out)
    eq(code_seat(), {
        name = CODE_SEAT,
        holder = "rev1",
        role = review.SEAT_ROLE,
        verdict = review.SEAT_VERDICTS[review.Verdict.MINOR],
        revision = head,
    })

    -- Approve a new commit and expect the answer replaced
    must(os.run({
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "next",
    }, { stdout = "null" }))
    local newer = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    out, code = record("HEAD", review.Verdict.CLEAN)
    eq(code, 0, out)
    eq(code_seat(), {
        name = CODE_SEAT,
        holder = "rev1",
        role = review.SEAT_ROLE,
        verdict = review.SEAT_VERDICTS[review.Verdict.CLEAN],
        revision = newer,
    })

    -- Change the patch so the clean review no longer counts, and recheck the code seat
    assert(fs.write(root .. "/changed.txt", "changed\n"))
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "-m", "changed")
    local changed = head_of(root)
    out, code = record("HEAD", review.Verdict.NEEDS_WORK, review.Kind.RECHECK, review.Kind.CODE)
    eq(code, 0, out)
    eq(seat_named(RECHECK_SEAT), {
        name = RECHECK_SEAT,
        holder = "rev1",
        role = review.SEAT_ROLE,
        verdict = review.SEAT_VERDICTS[review.Verdict.NEEDS_WORK],
        revision = changed,
    })
    eq(code_seat().verdict, review.SEAT_VERDICTS[review.Verdict.CLEAN])
end)

test("review in git ignores an expect-fail check record from a jj change", function()
    -- Make a card in a git repo and review it once
    local root, home = git_root()
    local id = card_in(root, home)
    local function review()
        return dev(root, home, {
            "board",
            "review",
            id,
            "--kind",
            "code",
            "--by",
            "rev1",
            "--rev",
            "HEAD",
            "--verdict",
            "clean",
        })
    end
    local out, code = review()
    eq(code, 0, out)

    -- Append an expect-fail check record that carries a jj change id
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    local record = {}
    for key, value in pairs(doc.cards[1].comments[1]) do
        record[key] = value
    end
    record.body = string.format(
        table.concat({
            "dev-check: commit=%s change=abcdefgh mode=expect-fail rows=1 sum=ab5ba36a",
            "1 fail 28c702",
        }, "\n"),
        string.rep("a", 40)
    )
    table.insert(doc.cards[1].comments, record)
    assert(fs.write(file, assert(json.encode(doc))))

    -- Review again and expect git to ignore that record
    out, code = review()
    eq(code, 0, out)
    eq(#comments(home), 3)
end)

test("review in git accepts a run check record from a jj change", function()
    -- Make a repo with a card and a way to review it
    local root, home = git_root()
    local id = card_in(root, home)
    local function review()
        return dev(root, home, {
            "board",
            "review",
            id,
            "--kind",
            "code",
            "--by",
            "rev1",
            "--rev",
            "HEAD",
            "--verdict",
            "clean",
        })
    end

    -- Record a first review so the card holds a comment to copy
    local out, code = review()
    eq(code, 0, out)

    -- Append a run check record that carries a jj change id
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    local record = {}
    for key, value in pairs(doc.cards[1].comments[1]) do
        record[key] = value
    end
    record.body = string.format(
        table.concat({
            "dev-check: commit=%s change=abcdefgh mode=run rows=1 sum=ab5ba36a",
            "1 pass 28c702",
        }, "\n"),
        string.rep("a", 40)
    )
    table.insert(doc.cards[1].comments, record)
    assert(fs.write(file, assert(json.encode(doc))))

    -- Review again and expect git to accept the jj change id
    out, code = review()
    eq(code, 0, out)
    eq(#comments(home), 3)
end)

test("review verdict is required, must be known and is written on the record", function()
    -- Refuse a review that has no verdict
    local root, home, head = git_root()
    local id = card_in(root, home)
    local out, code =
        dev(root, home, { "board", "review", id, "--kind", "code", "--by", "r", "--rev", "HEAD" })
    eq(code, 2, out)

    -- Refuse an unknown verdict and name the known ones
    out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "r",
        "--rev",
        "HEAD",
        "--verdict",
        "bad",
    })
    eq(code, 2, out)
    ok(out:find("The verdicts are clean, minor, needs-work", 1, true), out)
    eq(#comments(home), 0)

    -- Write each known verdict on the record
    for i, verdict in ipairs({ "clean", "minor", "needs-work" }) do
        out, code = dev(root, home, {
            "board",
            "review",
            id,
            "--kind",
            "code",
            "--by",
            "r",
            "--rev",
            "HEAD",
            "--verdict",
            verdict,
        })
        eq(code, 0, out)
        eq(
            comments(home)[i].body,
            "dev-review: kind=code by=r commit=" .. head .. " change=- verdict=" .. verdict
        )
    end
end)

test("review refuses the claimant as the reviewer", function()
    -- Take the card as the builder
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))

    -- Refuse the builder as the reviewer
    local out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "style",
        "--by",
        "dotfiles/builder",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 1, out)
    ok(out:find("cannot review its own change", 1, true), out)
    eq(#comments(home), 1)

    -- Accept another reviewer
    out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "style",
        "--by",
        "dotfiles/other",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 0, out)
    eq(#comments(home), 2)
end)

test("review refuses a claimant whose claim lapsed, and a take writes one claim note", function()
    -- Take the card twice and expect one claim note
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))
    eq(#comments(home), 1)
    eq(comments(home)[1].body, "dev-claim: by=dotfiles/builder")

    -- Let the claim lapse
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    doc.cards[1].claim.expires_at = "2000-01-01T00:00:00Z"
    assert(fs.write(file, assert(json.encode(doc))))

    -- Refuse the lapsed claimant as the reviewer of every kind
    for _, kind in ipairs({ "code", "style", "test", "recheck" }) do
        local out, code = dev(
            root,
            home,
            support.with_of(kind, {
                "board",
                "review",
                id,
                "--kind",
                kind,
                "--by",
                "dotfiles/builder",
                "--rev",
                "HEAD",
                "--verdict",
                "clean",
            })
        )
        eq(code, 1, out)
        ok(
            out:find(
                "was claimed by dotfiles/builder. dotfiles/builder cannot review its own change",
                1,
                true
            ),
            out
        )
    end
    eq(#comments(home), 1)

    -- Accept another reviewer
    local out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "dotfiles/other",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 0, out)

    -- Refuse a note that forges a claim record
    out, code = dev(root, home, { "board", "note", id, "dev-claim: by=other" })
    eq(code, 1, out)
    ok(out:find("dev-claim:", 1, true), out)
end)

test("review does not renew the claimants claim", function()
    -- Take the card as the builder
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))

    -- Set the claim to expire far ahead
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    local expires_at = "2999-01-01T00:00:00Z"
    doc.cards[1].claim.expires_at = expires_at
    assert(fs.write(file, assert(json.encode(doc))))

    -- Review as another reviewer
    local out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "dotfiles/other",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 0, out)
    ok(not out:find("not renewed", 1, true), out)

    -- Leave the claim's expiry as it was
    doc = assert(json.decode(assert(fs.read(file))))
    eq(doc.cards[1].claim.expires_at, expires_at)
end)

test("note refuses a body that begins with the dev-tick prefix", function()
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = dev(root, home, { "board", "note", id, "dev-tick: by=other outcome=1" })
    eq(code, 1, out)
    ok(out:find("dev-tick:", 1, true), out)
    eq(#comments(home), 0)
end)

test("note refuses a body that begins with the dev-land-rows prefix", function()
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code =
        dev(root, home, { "board", "note", id, "dev-land-rows: commit=ab change=- rows=0" })
    eq(code, 1, out)
    ok(out:find("dev-land-rows:", 1, true), out)
    eq(#comments(home), 0)
end)

test("a tick writes a dev-tick record naming who ticked and the commit", function()
    local root, home, head = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "outcome", id, "--tick", "1", "--as", "dotfiles/verifier" }))
    eq(
        comments(home)[1].body,
        "dev-tick: by=dotfiles/verifier outcome=1 commit=" .. head .. " change=-"
    )
end)

test("a tick in a git tree with uncommitted changes names no commit", function()
    -- Dirty the tree so the commit cannot be named
    local root, home = git_root()
    local id = card_in(root, home)
    assert(fs.write(root .. "/dirty.txt", "x\n"))

    -- Tick and expect a record with no commit
    must(dev(root, home, { "board", "outcome", id, "--tick", "1", "--as", "dotfiles/verifier" }))
    eq(comments(home)[1].body, "dev-tick: by=dotfiles/verifier outcome=1")
end)

test("tickers names the ticker of a record with and without a commit", function()
    -- Load the module that reads the records
    local core = require("@dev/board/core")

    -- Read one old record and one that names a commit
    local names = core.tickers({
        { body = "dev-tick: by=r/builder/c outcome=1" },
        { body = "dev-tick: by=r/verifier/c outcome=2 commit=abc123 change=-" },
    })
    eq(names, { ["r/builder/c"] = true, ["r/verifier/c"] = true })
end)

test("parse_tick reads a record with and without a commit", function()
    -- Load the module that writes and reads the record
    local core = require("@dev/board/core")

    -- Read a record that names a commit and change
    local rev = { commit = "abc123", change = "xyz" }
    eq(
        core.parse_tick(core.tick_record("r/verifier/c", 3, rev)),
        { by = "r/verifier/c", outcome = 3, commit = "abc123", change = "xyz" }
    )

    -- Read a record from before the commit was named
    eq(core.parse_tick("dev-tick: by=r/v outcome=2"), { by = "r/v", outcome = 2 })

    -- Read nothing from another comment or a malformed record
    eq(core.parse_tick("dev-review: by=r outcome=2"), nil)
    eq(core.parse_tick("dev-tick: by=r outcome=2 commit=zz change=x"), nil)
end)

test("a take with DEV_AGENT unset claims nothing, so no claimant reviews itself", function()
    -- Make a card in a git repo
    local root, home = git_root()
    local id = card_in(root, home)

    -- Take it from a session with a session id but no agent name
    local out, code = support.dev(root, { "board", "take", id }, {
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            JJ_USER = "t",
            JJ_EMAIL = "t@example.com",
            DEV_AGENT = "",
            CLAUDE_SESSION_ID = "dotfiles/builder",
        },
    })

    -- Refuse the take and leave the card unclaimed
    eq(code, 2, out)
    ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    eq(#comments(home), 0)
end)

test("review refuses an older default-named claimant when DEV_AGENT is unset", function()
    -- Make a card and a way to run dev as a named session
    local root, home = git_root()
    local id = card_in(root, home)
    local function run(session, args)
        return support.dev(root, args, {
            env = {
                HOME = home,
                XDG_STATE_HOME = home .. "/state",
                JJ_USER = "t",
                JJ_EMAIL = "t@example.com",
                DEV_AGENT = "",
                CLAUDE_SESSION_ID = session,
            },
        })
    end

    -- Take the card as the builder
    must(support.dev(root, { "board", "take", id }, {
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            JJ_USER = "t",
            JJ_EMAIL = "t@example.com",
            DEV_AGENT = "dotfiles/builder",
        },
    }))

    -- Rewrite the claimant to the older default name
    local host = os.capture({ "hostname", "-s" }):gsub("%s+$", "")
    local old = "dev@" .. host .. ":builder"
    local path = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(path))))
    doc.cards[1].claim.claimant = old
    doc.cards[1].comments[1].body = "dev-claim: by=" .. old
    assert(fs.write(path, assert(json.encode(doc))))

    -- Refuse the builder's session as the reviewer of every kind
    for _, kind in ipairs({ "code", "style", "test", "recheck" }) do
        local out, code = run(
            "builder",
            support.with_of(kind, {
                "board",
                "review",
                id,
                "--kind",
                kind,
                "--by",
                "dotfiles/other",
                "--rev",
                "HEAD",
                "--verdict",
                "clean",
            })
        )
        eq(code, 1, out)
        ok(out:find("cannot review its own change", 1, true), out)
    end

    -- Accept another session as the reviewer
    local out, code = run("reviewer", {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "dotfiles/other",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 0, out)
    eq(#comments(home), 2)
end)

test("review recheck needs of code, style or test, and of goes with no other kind", function()
    -- Make a card and a way to spell a review with or without --of
    local root, home = git_root()
    local id = card_in(root, home)
    local function review_args(kind, of, verdict)
        local args = {
            "board",
            "review",
            id,
            "--kind",
            kind,
            "--by",
            "r",
            "--rev",
            "HEAD",
            "--verdict",
            verdict or "clean",
        }
        if of then
            args[#args + 1] = "--of"
            args[#args + 1] = of
        end
        return args
    end

    -- Refuse a recheck that names no kind or the wrong one to recheck
    local out, code = dev(root, home, review_args("recheck"))
    eq(code, 2, out)
    ok(out:find("A recheck needs --of code|style|test", 1, true), out)
    out, code = dev(root, home, review_args("recheck", "recheck"))
    eq(code, 2, out)

    -- Refuse --of on any other kind
    out, code = dev(root, home, review_args("code", "code"))
    eq(code, 2, out)
    ok(out:find("The --of flag goes only with --kind recheck", 1, true), out)
    eq(#comments(home), 0)

    -- Accept a recheck of style
    out, code = dev(root, home, review_args("recheck", "style"))
    eq(code, 0, out)
    eq(#comments(home), 1)

    -- Accept a test review and a recheck of test, and record each as its own kind
    out, code = dev(root, home, review_args("test", nil, "minor"))
    eq(code, 0, out)
    out, code = dev(root, home, review_args("recheck", "test"))
    eq(code, 0, out)
    local bodies = comments(home)
    eq(#bodies, 3)
    ok(bodies[2].body:find("kind=test by=r", 1, true), bodies[2].body)
    ok(bodies[3].body:find("kind=recheck by=r", 1, true), bodies[3].body)
    ok(bodies[3].body:find("of=test", 1, true), bodies[3].body)
end)

test("the test kind takes the test seat and a test recheck its own seat", function()
    -- Name the seat of each review a test reviewer records
    eq(review.seat("test"), "test")
    eq(review.seat("recheck", "test"), "recheck-test")

    -- Hold both seats on every card beside the code and style ones
    eq(review.SEATS, {
        "code",
        "style",
        "test",
        "recheck-code",
        "recheck-style",
        "recheck-test",
    })
end)

test("review recheck record carries of and parse reads it back", function()
    -- Write a recheck record that names what it rechecks
    local review = require("@dev/board/review")
    local rev = { commit = "abc123", change = "chg" }
    local body = review.record("recheck", "r", rev, review.Verdict.CLEAN, "style")
    eq(body, "dev-review: kind=recheck by=r commit=abc123 change=chg of=style verdict=clean")

    -- Read the record back
    local record = review.parse(body)
    eq(record.of, "style")
    eq(record.kind, "recheck")
    eq(record.verdict, review.Verdict.CLEAN)

    -- Read no target from a record that has none
    eq(review.parse(review.record("code", "r", rev, "clean")).of, nil)
end)

local function commit_ids(root, head, count)
    -- Add empty commits on top of the base and name each one
    local ids = { head }
    for index = 2, count do
        must(os.run({
            "git",
            "-C",
            root,
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@example.com",
            "commit",
            "-q",
            "--allow-empty",
            "-m",
            `c{index}`,
        }, { stdout = "null" }))
        ids[index] = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    end
    return ids
end

local function review_commit(root, home, id, commit, kind, of, verdict)
    -- Record one review by a reviewer at a commit, with a finding unless told otherwise
    local args = { "board", "review", id, "--kind", kind, "--by", "rev1", "--rev", commit }
    args[#args + 1] = "--verdict"
    args[#args + 1] = verdict or "needs-work"
    if of then
        args[#args + 1] = "--of"
        args[#args + 1] = of
    end
    return dev(root, home, args)
end

test("review refuses a fourth new commit after three rounds with findings", function()
    -- Review three commits of one card, each with a finding
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 4)
    for index = 1, 3 do
        local out, code = review_commit(root, home, id, ids[index], "code")
        eq(code, 0, out)
    end

    -- Refuse the fourth, name the card and the handoff, and record nothing
    local out, code = review_commit(root, home, id, ids[4], "code")
    eq(code, 1, out)
    ok(out:find(`Card {id:sub(1, 8)} is past its review round cap of 3`, 1, true), out)
    ok(
        out:find("The claimant hands it to a lead with the needs:lead label in Blocked", 1, true),
        out
    )
    ok(
        out:find(
            `the lead lifts the cap with \`dev board lift {id:sub(1, 8)} --reason TEXT\``,
            1,
            true
        ),
        out
    )
    eq(#comments(home), 3)
end)

test("review takes a fourth new commit after three rounds with only style findings", function()
    -- Review three commits with a style review finding, then a style recheck finding
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 4)
    for index = 1, 2 do
        local out, code = review_commit(root, home, id, ids[index], "style")
        eq(code, 0, out)
    end
    local out, code = review_commit(root, home, id, ids[3], "code", nil, "clean")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[3], "recheck", "style", "minor")
    eq(code, 0, out)

    -- Record the fourth commit, since no round holds a code or test finding
    out, code = review_commit(root, home, id, ids[4], "code")
    eq(code, 0, out)
    eq(#comments(home), 5)
end)

test("review refuses a fourth commit after three rounds with a code or test finding", function()
    -- Review three commits with a minor test, a test recheck and a code recheck finding
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 4)
    local out, code = review_commit(root, home, id, ids[1], "test", nil, "minor")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[2], "test", nil, "minor")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[2], "recheck", "test", "minor")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[3], "style", nil, "clean")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[3], "recheck", "code", "needs-work")
    eq(code, 0, out)

    -- Refuse the fourth and record nothing
    out, code = review_commit(root, home, id, ids[4], "code")
    eq(code, 1, out)
    ok(out:find("findings in 3 review rounds", 1, true), out)
    eq(#comments(home), 5)
end)

test("review takes a round cap of 5 from the project config", function()
    -- Raise the cap to 5 and review five commits
    local root, home, head = git_root()
    local id = card_in(root, home)
    assert(fs.write(
        root .. "/.dev/config.toml",
        table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "[board.review]",
            "round_cap = 5",
            "",
        }, "\n")
    ))
    local ids = commit_ids(root, head, 6)
    for index = 1, 5 do
        local out, code = review_commit(root, home, id, ids[index], "code")
        eq(code, 0, out)
    end

    -- Refuse the sixth commit
    local out, code = review_commit(root, home, id, ids[6], "code")
    eq(code, 1, out)
    ok(out:find("past its review round cap of 5", 1, true), out)
    eq(#comments(home), 5)
end)

test("review refuses a second commit at a cap of 1 once one round holds a finding", function()
    -- Set a cap of 1 and review one commit with a finding
    local root, home, head = git_root()
    local id = card_in(root, home)
    assert(fs.write(
        root .. "/.dev/config.toml",
        table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "[board.review]",
            "round_cap = 1",
            "",
        }, "\n")
    ))
    local ids = commit_ids(root, head, 2)
    local out, code = review_commit(root, home, id, ids[1], "code")
    eq(code, 0, out)

    -- Refuse the next commit
    out, code = review_commit(root, home, id, ids[2], "code")
    eq(code, 1, out)
    ok(out:find("past its review round cap of 1", 1, true), out)
end)

local KIND, VERDICT = review.Kind, review.Verdict

local function need(root, home, id, ...)
    return dev(root, home, { "board", "seat", "need", id, ... })
end

local function comment_list(home)
    local list = {}
    for _, comment in ipairs(comments(home)) do
        list[#list + 1] = { body = comment.body }
    end
    return list
end

test("seat need prints each seat and whether its review counts", function()
    -- Record a clean code review at the commit
    local root, home, head = git_root()
    local id = card_in(root, home)
    local out, code = review_commit(root, home, id, head, KIND.CODE, nil, VERDICT.CLEAN)
    eq(code, 0, out)

    -- Print the seat with its verdict, its commit and that it counts
    out, code = need(root, home, id)
    eq(code, 0, out)
    local short = land.short(head)
    ok(
        out:find(
            `code: required, review: clean at {short}, counts, dispatch: The code review`,
            1,
            true
        ),
        out
    )
    ok(out:find("style: required, review: none, dispatch: allowed", 1, true), out)

    -- Answer for one seat by exit code
    out, code = need(root, home, id, "--seat", KIND.CODE)
    eq(code, 3, out)
    ok(out:find("is clean at commit", 1, true), out)
    out, code = need(root, home, id, "--seat", KIND.STYLE)
    eq(code, 0, out)
    out, code = need(root, home, id, "--seat", "docs")
    eq(code, 2, out)
end)

test("seat need and land agree on when a review counts", function()
    -- Review the commit, then change only its description
    local root, home, head = git_root()
    local id = card_in(root, home)
    for _, kind in ipairs({ KIND.CODE, KIND.STYLE }) do
        local out, code = review_commit(root, home, id, head, kind, nil, VERDICT.CLEAN)
        eq(code, 0, out)
    end
    git_in(root, "commit", "-q", "--amend", "-m", "base again")
    local state = assert(land.state(root))
    ok(state.commit ~= head)

    -- Expect land to miss nothing and the command to count both reviews
    eq(land.missing_reviews(comment_list(home), state, root), {})
    local out, code = need(root, home, id)
    eq(code, 0, out)
    ok(
        out:find("code: required, review: clean at " .. land.short(head) .. ", counts", 1, true),
        out
    )
    ok(
        out:find("style: required, review: clean at " .. land.short(head) .. ", counts", 1, true),
        out
    )
end)

test("seat need and land refuse a lone recheck with no first round review", function()
    -- Record a clean recheck of code and no review of code
    local root, home, head = git_root()
    local id = card_in(root, home)
    local out, code = review_commit(root, home, id, head, KIND.RECHECK, KIND.CODE, VERDICT.CLEAN)
    eq(code, 0, out)

    -- Expect land to miss the code review by name and the command to name the same gap
    local state = assert(land.state(root))
    local missing = land.missing_reviews(comment_list(home), state, root)
    ok(missing[1] and missing[1]:find("No code review of", 1, true), missing[1])
    out, code = need(root, home, id)
    eq(code, 0, out)
    ok(
        out:find(
            "code: required, review: clean at "
                .. land.short(head)
                .. ", does not count, no first-round review of the change, dispatch: allowed",
            1,
            true
        ),
        out
    )
    out, code = need(root, home, id, "--seat", KIND.CODE)
    eq(code, 0, out)
end)

test("seat need and land count a recheck on top of an earlier first round review", function()
    -- Review the commit, then change a file so the review no longer covers it
    local root, home, head = git_root()
    local id = card_in(root, home)
    local out, code = review_commit(root, home, id, head, KIND.CODE, nil, VERDICT.CLEAN)
    eq(code, 0, out)
    local config = assert(fs.read(root .. "/.dev/config.toml"))
    assert(fs.write(root .. "/.dev/config.toml", config .. "\n"))
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "--amend", "-m", "base again")
    local moved = head_of(root)

    -- Recheck code at the new commit
    out, code = review_commit(root, home, id, moved, KIND.RECHECK, KIND.CODE, VERDICT.CLEAN)
    eq(code, 0, out)

    -- Expect land to miss no code review and the command to count the recheck
    local state = assert(land.state(root))
    local missing = land.missing_reviews(comment_list(home), state, root)
    eq(#missing, 1)
    ok(missing[1]:find("No style review of", 1, true), missing[1])
    out, code = need(root, home, id)
    eq(code, 0, out)
    ok(
        out:find("code: required, review: clean at " .. land.short(moved) .. ", counts", 1, true),
        out
    )
    out, code = need(root, home, id, "--seat", KIND.CODE)
    eq(code, 3, out)
end)

test("seat need and land both count a lone test recheck", function()
    -- Edit a test and record only a clean recheck of the test seat
    local root, home = git_root()
    local id = card_in(root, home)
    assert(fs.mkdir(root .. "/tests", { parents = true }))
    assert(fs.write(root .. "/tests/a_test.lua", "one\n"))
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "--amend", "-m", "test: a")
    local head = head_of(root)
    local out, code = review_commit(root, home, id, head, KIND.RECHECK, KIND.TEST, VERDICT.CLEAN)
    eq(code, 0, out)

    -- Expect land to ask for no test review and the command to count the recheck
    local state = assert(land.state(root))
    local opts = { root = root, touched = { "tests/a_test.lua" } }
    eq(land.missing_test_review(comment_list(home), state, opts), nil)
    out, code = need(root, home, id, "--seat", KIND.TEST)
    eq(code, 3, out)
end)

test("any non empty interdiff still needs every seat", function()
    -- Review the commit, then change only whitespace in a file
    local root, home, head = git_root()
    local id = card_in(root, home)
    for _, kind in ipairs({ KIND.CODE, KIND.STYLE }) do
        local out, code = review_commit(root, home, id, head, kind, nil, VERDICT.CLEAN)
        eq(code, 0, out)
    end
    local config = assert(fs.read(root .. "/.dev/config.toml"))
    assert(fs.write(root .. "/.dev/config.toml", config .. "\n"))
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "--amend", "-m", "base again")
    local state = assert(land.state(root))

    -- Expect land to miss both reviews and the command to count neither
    eq(#land.missing_reviews(comment_list(home), state, root), 2)
    local out, code = need(root, home, id)
    eq(code, 0, out)
    ok(
        out:find(
            "code: required, review: clean at " .. land.short(head) .. ", does not count",
            1,
            true
        ),
        out
    )
    ok(
        out:find(
            "style: required, review: clean at " .. land.short(head) .. ", does not count",
            1,
            true
        ),
        out
    )
    out, code = need(root, home, id, "--seat", KIND.CODE)
    eq(code, 0, out)
end)

test("seat need names required seats rounds and lint state", function()
    -- Edit a test in the commit and record a finding on it
    local root, home = git_root()
    local id = card_in(root, home)
    assert(fs.mkdir(root .. "/tests", { parents = true }))
    assert(fs.write(root .. "/tests/a_test.lua", "one\n"))
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "--amend", "-m", "test: a")
    local head = head_of(root)
    local out, code = review_commit(root, home, id, head, KIND.CODE, nil, VERDICT.NEEDS_WORK)
    eq(code, 0, out)

    -- Expect the test seat required, one round of three and no lint pass
    out, code = need(root, home, id)
    eq(code, 0, out)
    ok(out:find("test: required, review: none", 1, true), out)
    ok(out:find("rounds: 1 of 3, dispatch: allowed", 1, true), out)
    ok(out:find("lint: not passed at commit " .. land.short(head), 1, true), out)

    -- Append a passing check record for the card's lint row and expect the lint line to pass
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    local record = {}
    for key, value in pairs(doc.cards[1].comments[1]) do
        record[key] = value
    end
    record.body = check.record(
        { commit = head, change = "-" },
        { { run = support.READY_CHECKS[1], result = check.Result.PASS, run_id = "abc123" } }
    )
    table.insert(doc.cards[1].comments, record)
    assert(fs.write(file, assert(json.encode(doc))))
    out, code = need(root, home, id)
    eq(code, 0, out)
    ok(out:find("lint: passed at commit " .. land.short(head), 1, true), out)

    -- Drop the code and style seats under a waiver and keep the test seat for a test edit
    eq(land.seat_required(review.Kind.CODE, true, { "tests/a_test.lua" }), false)
    eq(land.seat_required(review.Kind.STYLE, true, {}), false)
    eq(land.seat_required(review.Kind.TEST, true, { "tests/a_test.lua" }), true)
    eq(land.seat_required(review.Kind.TEST, false, {}), false)
end)

test("seat need marks the test seat not required for a commit with no test", function()
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = need(root, home, id)
    eq(code, 0, out)
    ok(out:find("test: not required, review: none", 1, true), out)
end)

test("seat need refuses a dispatch past the round cap", function()
    -- Set a cap of 1, record a finding and move to a commit with another patch
    local root, home, head = git_root()
    local id = card_in(root, home)
    assert(fs.write(
        root .. "/.dev/config.toml",
        table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "[board.review]",
            "round_cap = 1",
            "",
        }, "\n")
    ))
    local out, code = review_commit(root, home, id, head, KIND.CODE, nil, VERDICT.NEEDS_WORK)
    eq(code, 0, out)
    git_in(root, "add", "-A")
    git_in(root, "commit", "-q", "--amend", "-m", "base again")

    -- Expect the exit code of a refusal with the cap in the reason
    out, code = need(root, home, id, "--seat", review.Kind.STYLE)
    eq(code, 3, out)
    ok(out:find("past its review round cap of 1", 1, true), out)

    -- Print the refusal on the rounds line and on every seat line
    out, code = need(root, home, id)
    eq(code, 0, out)
    ok(out:find("rounds: 1 of 1, dispatch: Card", 1, true), out)
    ok(out:find("style: required, review: none, dispatch: Card", 1, true), out)
end)

test("review refuses a recheck for a seat that already counts", function()
    -- Record a clean code review
    local root, home, head = git_root()
    local id = card_in(root, home)
    local out, code = review_commit(root, home, id, head, KIND.CODE, nil, VERDICT.CLEAN)
    eq(code, 0, out)

    -- Refuse the recheck at the same commit and record nothing
    out, code = review_commit(root, home, id, head, KIND.RECHECK, KIND.CODE, VERDICT.CLEAN)
    eq(code, 1, out)
    ok(out:find("The code review by rev1 is clean at commit", 1, true), out)
    ok(out:find("nothing to cover", 1, true), out)
    eq(#comments(home), 1)

    -- Refuse it after a description-only change too
    git_in(root, "commit", "-q", "--amend", "-m", "base again")
    local moved = head_of(root)
    out, code = review_commit(root, home, id, moved, KIND.RECHECK, KIND.CODE, VERDICT.CLEAN)
    eq(code, 1, out)
    eq(#comments(home), 1)

    -- Take a recheck of a seat with no review, and a full review of the seat that counts
    out, code = review_commit(root, home, id, moved, KIND.RECHECK, KIND.STYLE, VERDICT.CLEAN)
    eq(code, 0, out)
    out, code = review_commit(root, home, id, moved, KIND.CODE, nil, VERDICT.CLEAN)
    eq(code, 0, out)
end)

test("a recheck seat holding a verdict of another patch keeps a recheck allowed", function()
    -- Record a clean code review at the commit
    local state = { commit = "c2c2c2c2c2c2", change = "-" }
    local body = review.record(KIND.CODE, "r", state, VERDICT.CLEAN)
    local comments_of = { { body = body } }

    -- Refuse a recheck for a seat that no recheck seat holds a stale verdict on
    ok(land.seat_settled(comments_of, state, nil, KIND.CODE, {}), "settled")
    local fresh = { { name = "recheck-code", verdict = "approved", revision = state.commit } }
    ok(land.seat_settled(comments_of, state, nil, KIND.CODE, fresh), "settled")

    -- Allow it when the recheck seat answered another patch. Only a recheck clears that seat
    local stale =
        { { name = "recheck-code", verdict = "changes_needed", revision = "b1b1b1b1b1b1" } }
    eq(land.seat_settled(comments_of, state, nil, KIND.CODE, stale), nil)

    -- Tell `seat need` the same through its refusal
    ok(land.seat_refusal(comments_of, state, nil, KIND.CODE, "abc", 3, fresh), "refused")
    eq(land.seat_refusal(comments_of, state, nil, KIND.CODE, "abc", 3, stale), nil)
end)

local function lift(root, home, id, agent, reason, extra)
    local args = { "board", "lift", id }
    if agent then
        table.insert(args, 1, agent)
        table.insert(args, 1, "--agent")
    end
    if reason then
        args[#args + 1] = "--reason"
        args[#args + 1] = reason
    end
    return dev(root, home, args, nil, extra)
end

local function lift_bodies(home)
    local found = {}
    for _, comment in ipairs(comments(home)) do
        if comment.body:find("^dev%-lift:") then
            found[#found + 1] = comment.body
        end
    end
    return found
end

test("a lift by a lead lets a review past the cap and the record is read back", function()
    -- Fill the cap with three rounds that hold findings
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 4)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))
    for index = 1, 3 do
        local out, code = review_commit(root, home, id, ids[index], "code")
        eq(code, 0, out)
    end
    local out, code = review_commit(root, home, id, ids[4], "code")
    eq(code, 1, out)
    ok(out:find("dev board lift", 1, true), out)

    -- Lift the cap as a lead and record the fourth round
    out, code = lift(root, home, id, "dotfiles/lead", "one LOW docs finding is left")
    eq(code, 0, out)
    ok(out:find(`lifted the review round cap of {id:sub(1, 8)} for dotfiles/lead`, 1, true), out)
    out, code = review_commit(root, home, id, ids[4], "code", nil, "clean")
    eq(code, 0, out)

    -- Keep the lift as a comment that names the lead and the reason
    local bodies = lift_bodies(home)
    eq(#bodies, 1)
    eq(bodies[1], "dev-lift: by=dotfiles/lead reason=one LOW docs finding is left")
    local lifted = review.parse_lift(bodies[1])
    eq(lifted.by, "dotfiles/lead")
    eq(lifted.reason, "one LOW docs finding is left")

    -- Read the four rounds, the clean one among them, from the same comments
    local past = {}
    for _, comment in ipairs(comments(home)) do
        past[#past + 1] = { body = comment.body }
    end
    local counted, joined = review.standing(past, ids[4])
    eq(counted, 3)
    eq(joined, true)
    eq(review.lifted(past).by, "dotfiles/lead")
end)

test("a lift is refused for a name that is not a lead", function()
    -- Take the card as the builder
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/builder" }))

    -- Refuse a reviewer, another card's runner and the builder with exit 1
    for _, name in ipairs({
        "dotfiles/reviewer/e157e800",
        "dotfiles/implementer/aaaaaaaa",
        "dotfiles/builder",
    }) do
        local out, code = lift(root, home, id, name, "I want more rounds")
        eq(code, 1, out)
        ok(out:find(`{name} cannot lift the review round cap`, 1, true), out)
        ok(out:find("Only a lead lifts it. Ask the lead.", 1, true), out)
        for _, rule in ipairs({ "role", "slash", "terminal", "lead name" }) do
            eq(out:find(rule, 1, true), nil, out)
        end
    end
    eq(#lift_bodies(home), 0)
end)

local function terminal(tty)
    return { FAKE_DEV = "1", FAKE_TTY = tty, CLAUDE_SESSION_ID = "sess1" }
end

test("a lift by a slashless --agent name at a terminal is recorded under that name", function()
    -- Lift the cap under a name with no role, with a terminal behind it
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = lift(root, home, id, "project-lead", "one LOW finding", terminal("1"))

    -- Expect one lift record by that name
    eq(code, 0, out)
    ok(out:find(`lifted the review round cap of {id:sub(1, 8)} for project-lead`, 1, true), out)
    local bodies = lift_bodies(home)
    eq(#bodies, 1)
    eq(bodies[1], "dev-lift: by=project-lead reason=one LOW finding")
end)

test("a lift with no agent name at a terminal is recorded under the host and session", function()
    -- Lift the cap with no --agent and an empty DEV_AGENT, with a terminal behind it
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = lift(root, home, id, nil, "one LOW finding", terminal("1"))

    -- Expect one lift record under the dev@HOST:SESSION name the output names
    eq(code, 0, out)
    local name = out:match("for (dev@%S+:sess1)")
    ok(name, out)
    ok(not name:find("/", 1, true), name)
    local bodies = lift_bodies(home)
    eq(#bodies, 1)
    eq(bodies[1], `dev-lift: by={name} reason=one LOW finding`)
end)

test("a lift by a roleless name is refused when stdin is no terminal", function()
    -- Make a card with no terminal behind any caller
    local root, home = git_root()
    local id = card_in(root, home)

    -- Refuse a slashless --agent name with exit 1
    local out, code = lift(root, home, id, "project-lead", "one LOW finding", terminal("0"))
    eq(code, 1, out)
    ok(out:find("project-lead cannot lift the review round cap", 1, true), out)
    ok(out:find("Only a lead lifts it", 1, true), out)

    -- Refuse the unnamed caller, whose name the output gives
    out, code = lift(root, home, id, nil, "one LOW finding", terminal("0"))
    eq(code, 1, out)
    local name = out:match("(dev@%S+:sess1) cannot lift the review round cap")
    ok(name, out)
    ok(out:find("Only a lead lifts it", 1, true), out)

    -- Write no record for either
    eq(#lift_bodies(home), 0)
end)

test("a lift is refused for the claimant and for a missing reason", function()
    -- Take the card as the lead
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/lead" }))

    -- Refuse the claimant with exit 1 and write nothing
    local out, code = lift(root, home, id, "dotfiles/lead", "I want more rounds")
    eq(code, 1, out)
    ok(out:find("dotfiles/lead cannot lift the review round cap of its own card", 1, true), out)
    eq(#lift_bodies(home), 0)

    -- Refuse a lift with no reason, or a blank one, with exit 2
    out, code = lift(root, home, id, "dotfiles/lead", nil)
    eq(code, 2, out)
    out, code = lift(root, home, id, "dotfiles/lead", "   ")
    eq(code, 2, out)
    eq(#lift_bodies(home), 0)
end)

test("a lift is refused for a claimant whose claim lapsed", function()
    -- Take the card as the lead and let the claim lapse
    local root, home = git_root()
    local id = card_in(root, home)
    must(dev(root, home, { "board", "take", id, "--as", "dotfiles/lead" }))
    local file = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(file))))
    doc.cards[1].claim.expires_at = "2000-01-01T00:00:00Z"
    assert(fs.write(file, assert(json.encode(doc))))

    -- Refuse the earlier claimant and write nothing
    local out, code = lift(root, home, id, "dotfiles/lead", "I want more rounds")
    eq(code, 1, out)
    ok(out:find("was claimed by dotfiles/lead", 1, true), out)
    eq(#lift_bodies(home), 0)
end)

test("a lift keeps the reason on one line", function()
    -- Lift with a reason that spans lines and runs of spaces
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = lift(root, home, id, "dotfiles/lead", "  one   LOW\nfinding  ")
    eq(code, 0, out)

    -- Store it as one normalized line
    local bodies = lift_bodies(home)
    eq(#bodies, 1)
    eq(bodies[1], "dev-lift: by=dotfiles/lead reason=one LOW finding")
end)

test("note refuses a body that begins with the dev-lift prefix", function()
    -- Refuse a note that forges the record
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = dev(root, home, { "board", "note", id, "  DEV-LIFT: by=x reason=y" })
    eq(code, 1, out)
    ok(out:find("`dev board lift` writes", 1, true), out)
    eq(#lift_bodies(home), 0)
end)

test("a lift that cannot be written is never reported as recorded", function()
    -- Fake a backend whose note write fails
    local root = git_root()
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = {},
        outcomes = {},
    }
    local backend = { root = root }
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:cards()
        return { card }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end
    function backend:note()
        return nil, "Curl exit 28."
    end

    -- Lift against that backend as a lead
    local result
    support.with_env("DEV_AGENT", "dotfiles/lead", function()
        result = require("@dev/cmd/board").run(
            "lift",
            { "11111111", "--reason", "one LOW finding" },
            backend
        )
    end)

    -- Report the failure with no sign of a recorded lift
    eq(result.output, nil)
    eq(result.code, 1)
    ok(result.message:find("was NOT recorded", 1, true), result.message)
    ok(result.message:find("Curl exit 28", 1, true), result.message)
end)

test("review records a style review and a recheck at a commit already in a round", function()
    -- Fill the cap with three commits that hold findings
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 3)
    for index = 1, 3 do
        local out, code = review_commit(root, home, id, ids[index], "code")
        eq(code, 0, out)
    end

    -- Join a round with a style review and a recheck at its commit
    local out, code = review_commit(root, home, id, ids[1], "style")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[2], "recheck", "code")
    eq(code, 0, out)
    eq(#comments(home), 5)
end)

test("review never counts a round where every review is clean", function()
    -- Review four commits clean, such as a re-review after each rebase
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 5)
    for index = 1, 4 do
        local out, code = review_commit(root, home, id, ids[index], "code", nil, "clean")
        eq(code, 0, out)
    end

    -- Record a fifth, which no clean round holds back
    local out, code = review_commit(root, home, id, ids[5], "code", nil, "clean")
    eq(code, 0, out)
    eq(#comments(home), 5)
end)

test("review counts only the rounds with a finding in a mix with clean rounds", function()
    -- Review two commits with findings and two clean
    local root, home, head = git_root()
    local id = card_in(root, home)
    local ids = commit_ids(root, head, 6)
    local verdicts = { "needs-work", "clean", "minor", "clean" }
    for index, verdict in ipairs(verdicts) do
        local out, code = review_commit(root, home, id, ids[index], "code", nil, verdict)
        eq(code, 0, out)
    end

    -- Accept a fifth commit, since two rounds count, and a third finding fills the cap
    local out, code = review_commit(root, home, id, ids[5], "code")
    eq(code, 0, out)
    out, code = review_commit(root, home, id, ids[6], "code")
    eq(code, 1, out)
    ok(out:find("findings in 3 review rounds", 1, true), out)
    eq(#comments(home), 5)
end)

test("review refuses a round cap that is not a whole number from 1", function()
    for _, value in ipairs({ "0", "2.5", '"x"' }) do
        -- Set the bad cap and review once
        local root, home, head = git_root()
        local id = card_in(root, home)
        assert(fs.write(
            root .. "/.dev/config.toml",
            table.concat({
                "[board]",
                'backend = "local"',
                'name = "mine"',
                "[board.review]",
                `round_cap = {value}`,
                "",
            }, "\n")
        ))

        -- Stop with exit 1 and name the setting
        local out, code = review_commit(root, home, id, head, "code")
        eq(code, 1, out)
        ok(out:find("`round_cap` setting of `[board.review]`", 1, true), out)
        eq(#comments(home), 0)
    end
end)

test("standing counts a round once, by any finding, and a recheck joins its commit", function()
    -- Read records at three commits and a note that is no record
    local function body(kind, commit, verdict, of)
        return review.record(kind, "r", { commit = commit, change = "-" }, verdict, of)
    end
    local past = {
        { body = body("code", "aa", "clean") },
        { body = "not a review" },
        { body = body("recheck", "aa", "minor", "code") },
        { body = body("style", "aa", "needs-work") },
        { body = body("style", "bb", "clean") },
        { body = body("code", "cc", "needs-work") },
    }

    -- Count the two rounds with a finding and place the commit
    local counted, joined = review.standing(past, "bb")
    eq(counted, 2)
    eq(joined, true)
    counted, joined = review.standing(past, "dd")
    eq(joined, false)

    -- Refuse only a new commit, and only at the cap
    eq(review.cap_refusal("abc", past, "dd", 3), nil)
    ok(review.cap_refusal("abc", past, "dd", 2) ~= nil)
    eq(review.cap_refusal("abc", past, "bb", 2), nil)
end)

test("review refuses an unknown kind, a missing flag and a rev that is not a commit", function()
    -- Refuse an unknown kind and name the known ones
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "lint",
        "--by",
        "r",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 2, out)
    ok(out:find("The kinds are code, style, test, recheck", 1, true), out)

    -- Refuse a missing flag and a reviewer name with a space
    out, code = dev(root, home, { "board", "review", id, "--kind", "code", "--by", "r" })
    eq(code, 2, out)
    out, code = dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "a b",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    })
    eq(code, 2, out)

    -- Refuse a rev that is not a commit and write nothing
    for _, rev in ipairs({ "nosuchrev", "--all", "", "HEAD^{tree}" }) do
        out, code = dev(root, home, {
            "board",
            "review",
            id,
            "--kind",
            "code",
            "--by",
            "r",
            "--rev",
            rev,
            "--verdict",
            "clean",
        })
        eq(code, 1, out)
    end
    eq(#comments(home), 0)
end)

test("note cannot write, edit or delete the review prefix", function()
    -- Refuse a note that writes the review prefix
    local root, home = git_root()
    local id = card_in(root, home)
    local out, code = dev(root, home, { "board", "note", id, "  DEV-REVIEW: kind=code" })
    eq(code, 1, out)
    ok(out:find("`dev board review` writes", 1, true), out)

    -- Record a review and refuse to edit or delete its note
    must(dev(root, home, {
        "board",
        "review",
        id,
        "--kind",
        "code",
        "--by",
        "r",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    }))
    local listing = dev(root, home, { "board", "notes", id })
    local first = assert(listing:match("^(%x+)"), listing)
    out, code = dev(root, home, { "board", "note", id, "--edit", first, "fine" })
    eq(code, 1, out)
    out, code = dev(root, home, { "board", "note", id, "--delete", first })
    eq(code, 1, out)

    -- Refuse to edit a plain note into a review record
    must(dev(root, home, { "board", "note", id, "plain" }))
    listing = dev(root, home, { "board", "notes", id })
    local second = assert(listing:match("\n(%x+)"), listing)
    out, code = dev(root, home, { "board", "note", id, "--edit", second, "dev-review: forged" })
    eq(code, 1, out)
    eq(#comments(home), 2)
end)

test("a review that cannot be written is never reported as recorded", function()
    -- Fake a backend whose note write fails
    local root = git_root()
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = {},
        outcomes = {},
    }
    local backend = { root = root }
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:cards()
        return { card }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end
    function backend:note()
        return nil, "Curl exit 28."
    end

    -- Review the card against that backend
    local result = require("@dev/cmd/board").run(
        "review",
        { "11111111", "--kind", "code", "--by", "r", "--rev", "HEAD", "--verdict", "clean" },
        backend
    )

    -- Report the failure with no sign of a recorded review
    eq(result.output, nil)
    eq(result.code, 1)
    ok(result.message:find("was NOT recorded", 1, true), result.message)
    ok(result.message:find("Curl exit 28", 1, true), result.message)
end)

local function seat_backend(root, refusal, reason)
    -- Describe one card in progress
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = {},
        outcomes = {},
    }

    -- Serve that card from a backend that remembers every seat verdict and note
    local backend = { root = root, seats = {}, notes = {} }
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:cards()
        return { card }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end
    function backend:seat_verdict(id, seat, name, verdict, revision)
        self.seats[#self.seats + 1] =
            { id = id, seat = seat, name = name, verdict = verdict, revision = revision }
        if refusal then
            return nil, refusal, reason
        end
        return true
    end
    function backend:note(_, body)
        self.notes[#self.notes + 1] = body
        return true
    end
    return backend
end

local function review_as(backend, kind, verdict, by)
    return require("@dev/cmd/board").run(
        "review",
        { "11111111", "--kind", kind, "--by", by or "r", "--rev", "HEAD", "--verdict", verdict },
        backend
    )
end

test("a clean review sets the seat approved and a minor one changes needed", function()
    local root, _, head = git_root()
    local seat_for = {
        [review.Verdict.CLEAN] = review.SeatVerdict.APPROVED,
        [review.Verdict.MINOR] = review.SeatVerdict.CHANGES_NEEDED,
    }
    for _, verdict in ipairs({ review.Verdict.CLEAN, review.Verdict.MINOR }) do
        local backend = seat_backend(root)
        local result = review_as(backend, "style", verdict)
        eq(result.code, nil, result.message)
        eq(#backend.seats, 1)
        eq(backend.seats[1].seat, "style")
        eq(backend.seats[1].name, "r")
        eq(backend.seats[1].verdict, seat_for[verdict])
        eq(backend.seats[1].revision, head)
    end
end)

test("a needs-work review sets the seat to changes needed", function()
    -- Fake a backend that accepts every seat verdict
    local root = git_root()
    local backend = seat_backend(root)

    -- Review the code as needing work
    local result = review_as(backend, "code", "needs-work")

    -- Set the seat to changes needed
    eq(result.code, nil, result.message)
    eq(backend.seats[1].seat, "code")
    eq(backend.seats[1].verdict, review.SeatVerdict.CHANGES_NEEDED)
end)

test("a review reports a seat that Pomb refused", function()
    -- Fake a backend that refuses the seat as the owner's
    local root = git_root()
    local backend = seat_backend(
        root,
        "pomb answered 409: the task's owner cannot take a seat on it (owner_seat)"
    )

    -- Review the code against it
    local result = review_as(backend, "code", "clean")

    -- Record the review, warn once and write the note
    eq(result.code, nil)
    ok(result.output:find("recorded code review by r", 1, true), result.output)
    eq(#result.warnings, 1)
    ok(result.warnings[1]:find("owner_seat", 1, true), result.warnings[1])
    ok(result.warnings[1]:find("seat of card", 1, true), result.warnings[1])
    eq(#backend.notes, 1)
end)

local OWNER_SEAT = "pomb answered 409: the task's owner cannot take a seat on it (owner_seat)"
local MINT_HINT = "dev board token mint --role reviewer --as r"

local function owner_seat_warning(with_token, by)
    -- Point the token store at an empty state directory
    local previous_state = os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = os.getenv("XDG_RUNTIME_DIR") or ""
    os.setenv("XDG_RUNTIME_DIR", "")
    os.setenv("XDG_STATE_HOME", support.tempdir())
    local written = true
    if with_token then
        written = tokenfile.write(by or "r", "pomb_token0123456789", 0)
    end

    -- Review against a backend that refuses the seat as the owner's
    local root = git_root()
    local backend = seat_backend(root, OWNER_SEAT)
    local ran, result = pcall(review_as, backend, "code", "clean", by)
    os.setenv("XDG_STATE_HOME", previous_state)
    os.setenv("XDG_RUNTIME_DIR", previous_runtime)

    -- Hand back the single warning the review printed
    assert(written, "token file was not written")
    assert(ran, result)
    eq(result.code, nil, result.message)
    eq(#backend.notes, 1)
    eq(#result.warnings, 1)
    return result.warnings[1]
end

test("review names the missing reviewer token on an owner_seat refusal", function()
    local warning = owner_seat_warning(false)
    ok(warning:find("No minted reviewer token file was found for r.", 1, true), warning)
    ok(warning:find(MINT_HINT, 1, true), warning)
    ok(warning:find("reviewer_token", 1, true), warning)
end)

test("review names verifier_token in the missing token sentence for a verifier", function()
    local name = "dotfiles/verifier/bff0e010"
    local warning = owner_seat_warning(false, name)
    ok(warning:find("No minted reviewer token file was found for " .. name, 1, true), warning)
    ok(warning:find("`verifier_token`", 1, true), warning)
    eq(warning:find("`reviewer_token`", 1, true), nil, warning)
end)

test("review with a live token file adds no missing token sentence", function()
    local warning = owner_seat_warning(true)
    ok(warning:find("owner_seat", 1, true), warning)
    eq(warning:find("No minted reviewer token", 1, true), nil)
    eq(warning:find(MINT_HINT, 1, true), nil)
end)

local function recheck_of(backend, of)
    return require("@dev/cmd/board").run("review", {
        "11111111",
        "--kind",
        "recheck",
        "--of",
        of,
        "--by",
        "r",
        "--rev",
        "HEAD",
        "--verdict",
        "clean",
    }, backend)
end

test("a code and a style recheck each take their own seat", function()
    -- Take a seat per review kind
    local root = git_root()
    local backend = seat_backend(root)
    eq(recheck_of(backend, "code").code, nil)
    eq(recheck_of(backend, "style").code, nil)

    -- Each recheck holds its own seat, never a shared one
    eq(#backend.seats, 2)
    eq(backend.seats[1].seat, review.seat(review.Kind.RECHECK, review.Kind.CODE))
    eq(backend.seats[2].seat, review.seat(review.Kind.RECHECK, review.Kind.STYLE))
end)

test("a refused recheck with the seat held prints no warning", function()
    for _, of in ipairs(review.OF_KINDS) do
        -- Fake a backend that refuses the seat as held
        local root = git_root()
        local backend = seat_backend(root, "pomb answered 409: the seat is taken (seat_held)")

        -- Recheck the kind against it
        local result = recheck_of(backend, of)

        -- Print no warning and name the seat of that kind
        eq(result.code, nil, result.message)
        eq(result.warnings, nil)
        local seat = review.seat(review.Kind.RECHECK, of)
        ok(
            result.output:find(
                "The " .. seat .. " seat is already held, so only the card records this review.",
                1,
                true
            ),
            result.output
        )
        eq(#backend.notes, 1)
    end
end)

test("a code review refused with the seat held warns", function()
    -- Fake a backend that refuses the seat as held
    local root = git_root()
    local backend = seat_backend(root, "pomb answered 409: the seat is taken (seat_held)")

    -- Review the code against it
    local result = review_as(backend, "code", "clean")

    -- Warn with the reset command and leave out the recheck sentence
    eq(result.code, nil)
    eq(#result.warnings, 1)
    ok(result.warnings[1]:find("seat_held", 1, true), result.warnings[1])
    ok(result.warnings[1]:find("dev board seat reset", 1, true), result.warnings[1])
    eq(result.output:find("already held", 1, true), nil)
end)

test("a refused recheck with the owner seat still warns", function()
    -- Fake a backend that refuses the seat as the owner's
    local root = git_root()
    local backend = seat_backend(
        root,
        "pomb answered 409: the task's owner cannot take a seat on it (owner_seat)"
    )

    -- Recheck code against it
    local result = recheck_of(backend, "code")

    -- Warn once with the refusal's code
    eq(result.code, nil, result.message)
    eq(#result.warnings, 1)
    ok(result.warnings[1]:find("owner_seat", 1, true), result.warnings[1])
end)

test("a review writes the missing seat warning from its reason", function()
    -- Fake a backend that cannot add the missing seat
    local root = git_root()
    local backend = seat_backend(root, "add refused", board.SeatReason.NO_SEAT)

    -- Review the code against it
    local result = review_as(backend, "code", "clean")

    -- Warn that the card has no seat and say how to take one
    eq(result.code, nil)
    eq(#result.warnings, 1)
    ok(
        result.warnings[1]:find(
            "The card has no code seat and this token cannot add one (add refused).",
            1,
            true
        ),
        result.warnings[1]
    )
    ok(result.warnings[1]:find("dev board take first.", 1, true), result.warnings[1])
end)

test("a review still writes the dev-review comment", function()
    -- Fake a backend that accepts every seat verdict
    local root, _, head = git_root()
    local backend = seat_backend(root)

    -- Review the code against it
    local result = review_as(backend, "code", "clean")

    -- Write the review record as a note all the same
    eq(result.code, nil, result.message)
    eq(backend.notes, {
        "dev-review: kind=code by=r commit=" .. head .. " change=- verdict=clean",
    })
end)

local function pomb_seats(answers)
    local backend = assert(require("@dev/board/pomb").new({
        url = "https://pomb.example",
        token = "pass:x",
        name = "mine",
    }))
    backend.calls = {}
    function backend:__load()
        return true
    end
    function backend:__request(method, path, body)
        self.calls[#self.calls + 1] = { method, path, body }
        local answer = table.remove(answers, 1) or { true }
        return answer[1], answer[2], answer[3], answer[4]
    end
    return backend
end

local NO_SEAT = { nil, "pomb answered 404", 404, { message = "the task has no such seat" } }

test("seat_verdict takes the seat then posts the verdict and revision", function()
    local backend = pomb_seats({})
    eq(backend:seat_verdict("t1", "code", "r", review.SeatVerdict.APPROVED, "abc"), true)
    eq(backend.calls, {
        { "POST", "/api/tasks/t1/seats/take", { seat = "code", name = "r" } },
        {
            "POST",
            "/api/tasks/t1/seats/verdict",
            {
                seat = "code",
                name = "r",
                verdict = review.SeatVerdict.APPROVED,
                revision = "abc",
            },
        },
    })
end)

test("seat_verdict adds a missing seat and takes it again", function()
    local backend = pomb_seats({ NO_SEAT })
    eq(backend:seat_verdict("t1", "style", "r", review.SeatVerdict.CHANGES_NEEDED, "abc"), true)
    eq(#backend.calls, 4)
    eq(backend.calls[2], {
        "POST",
        "/api/tasks/t1/seats",
        { name = "style", role = "reviewer" },
    })
    eq(backend.calls[3][2], "/api/tasks/t1/seats/take")
    eq(backend.calls[4][3].verdict, review.SeatVerdict.CHANGES_NEEDED)
end)

test("seat_verdict adds no seat for another 404 and stops at each refusal", function()
    -- Add no seat when a 404 says the task is missing
    local other = { nil, "pomb answered 404", 404, { message = "task not found" } }
    local backend = pomb_seats({ other })
    local approved = review.SeatVerdict.APPROVED
    local seated, message = backend:seat_verdict("t1", "code", "r", approved, "abc")
    eq(seated, nil)
    eq(message, "pomb answered 404")
    eq(#backend.calls, 1)

    -- Stop at a refusal and name its code
    backend = pomb_seats({ { nil, "pomb answered 409", 409, { code = "owner_seat" } } })
    seated, message = backend:seat_verdict("t1", "code", "r", approved, "abc")
    eq({ seated, message, #backend.calls }, { nil, "pomb answered 409 (owner_seat)", 1 })

    -- Stop when adding the missing seat fails
    backend = pomb_seats({ NO_SEAT, { nil, "add refused" } })
    local reason
    seated, message, reason = backend:seat_verdict("t1", "code", "r", approved, "abc")
    eq(
        { seated, message, reason, #backend.calls },
        { nil, "add refused", board.SeatReason.NO_SEAT, 2 }
    )

    -- Stop when the verdict post fails
    backend = pomb_seats({ { true }, { nil, "verdict refused" } })
    seated, message = backend:seat_verdict("t1", "code", "r", approved, "abc")
    eq({ seated, message, #backend.calls }, { nil, "verdict refused", 2 })
end)

if has_jj then
    local function jj(root, ...)
        local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
        local out, code = os.capture(argv, { stderr = "null", env = IDENT })
        assert(code == 0, out)
        return out
    end

    test(
        "in jj review stores the change id and one commit, and refuses a revset of many",
        function()
            -- Make a jj repo with a base commit and a card
            local root, home = setup()
            must(
                os.run(
                    { "jj", "git", "init", root },
                    { stdout = "null", stderr = "null", env = IDENT }
                )
            )
            jj(root, "commit", "-m", "base")
            local id = card_in(root, home)

            -- Look up the commit and change id of the base
            local want =
                jj(root, "log", "-r", "@-", "--no-graph", "-T", "commit_id ++ ' ' ++ change_id")
            local commit, change = want:match("^(%x+) (%a+)")

            -- Review the base and expect the change id on the record
            local out, code = dev(root, home, {
                "board",
                "review",
                id,
                "--kind",
                "recheck",
                "--of",
                "code",
                "--by",
                "r",
                "--rev",
                "@-",
                "--verdict",
                "clean",
            })
            eq(code, 0, out)
            eq(
                comments(home)[1].body,
                "dev-review: kind=recheck by=r commit="
                    .. commit
                    .. " change="
                    .. change
                    .. " of=code verdict=clean"
            )

            -- Refuse a revset of many commits and write nothing more
            out, code = dev(root, home, {
                "board",
                "review",
                id,
                "--kind",
                "code",
                "--by",
                "r",
                "--rev",
                "all()",
                "--verdict",
                "clean",
            })
            eq(code, 1, out)
            eq(#comments(home), 1)
        end
    )

    test("in jj review refuses another change than the recorded one", function()
        -- Make two changes and record a first review of the older one
        local root, home = setup()
        must(
            os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null", env = IDENT })
        )
        jj(root, "commit", "-m", "base")
        local id = card_in(root, home)
        local function change_of(rev)
            local out = jj(root, "log", "-r", rev, "--no-graph", "-T", "change_id")
            return out:match("^(%a+)")
        end
        local function review(rev)
            return dev(root, home, {
                "board",
                "review",
                id,
                "--kind",
                "code",
                "--by",
                "r",
                "--rev",
                rev,
                "--verdict",
                "clean",
            })
        end
        local out, code = review("@-")
        eq(code, 0, out)

        -- Review the other change and expect a refusal that names both
        out, code = review("@")
        eq(code, 1, out)
        ok(out:find(change_of("@-"), 1, true), out)
        ok(out:find(change_of("@"), 1, true), out)
        ok(out:find("from the change's workspace", 1, true), out)
        eq(#comments(home), 1)

        -- Review the recorded change again and expect it to record
        out, code = review("@-")
        eq(code, 0, out)
        eq(#comments(home), 2)

        -- Add a newer check record for the other change and expect it to rule
        local file = support.board_file(home, "mine")
        local doc = assert(json.decode(assert(fs.read(file))))
        local record = {}
        for key, value in pairs(doc.cards[1].comments[1]) do
            record[key] = value
        end
        record.body = string.format(
            table.concat({
                "dev-check: commit=%s change=%s mode=run rows=1 sum=ab5ba36a",
                "1 pass 28c702",
            }, "\n"),
            string.rep("a", 40),
            change_of("@")
        )
        table.insert(doc.cards[1].comments, record)
        assert(fs.write(file, assert(json.encode(doc))))
        out, code = review("@-")
        eq(code, 1, out)
        ok(out:find("is change " .. change_of("@-"), 1, true), out)
        out, code = review("@")
        eq(code, 0, out)
    end)

    test("review names dev board check when the card holds another change", function()
        -- Make a jj repo with a base commit, a card and a way to review a rev
        local root, home = setup()
        must(
            os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null", env = IDENT })
        )
        jj(root, "commit", "-m", "base")
        local id = card_in(root, home)
        local function review(rev)
            return dev(root, home, {
                "board",
                "review",
                id,
                "--kind",
                "code",
                "--by",
                "r",
                "--rev",
                rev,
                "--verdict",
                "clean",
            })
        end

        -- Record a review of the base
        local out, code = review("@-")
        eq(code, 0, out)

        -- Review the working change and expect a pointer to dev board check
        out, code = review("@")
        eq(code, 1, out)
        ok(out:find("`dev board check` at this commit", 1, true), out)
    end)

    local function card_workspace(work)
        -- Make a jj repo whose trunk is a pushed master bookmark
        local root, home = setup()
        local bare = support.tempdir()
        must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, { stdout = "null" }))
        must(
            os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null", env = IDENT })
        )
        jj(root, "git", "remote", "add", "origin", bare)
        jj(root, "commit", "-m", "base")
        jj(root, "bookmark", "create", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")
        local id = card_in(root, home)
        local function commit_of(rev, at)
            return jj(at or root, "log", "-r", rev, "--no-graph", "-T", "commit_id")
        end
        local function change_of(rev, at)
            return jj(at or root, "log", "-r", rev, "--no-graph", "-T", "change_id")
        end

        -- Give a record or a workspace to the card, as the case asks
        local state = { id = id, home = home, root = root, trunk = commit_of("master") }
        state.commit_of = commit_of
        state.change_of = change_of
        function state.review(rev)
            return dev(root, home, {
                "board",
                "review",
                id,
                "--kind",
                "code",
                "--by",
                "r",
                "--rev",
                rev,
                "--verdict",
                "clean",
            })
        end
        function state.add_workspace(prefix)
            local name = if prefix then prefix .. "-" .. id else id
            local path = assert(fs.realpath(support.tempdir())) .. "/" .. name
            jj(root, "workspace", "add", "--name", name, "-r", "master", path)
            if work then
                assert(fs.write(path .. "/work.txt", "two\n"), "write failed")
                jj(path, "describe", "-m", "feat: work")
            end
            state.path = path
        end
        return state
    end

    test(
        "review at trunk or another change is refused when the workspace holds the card",
        function()
            -- Give the card a workspace with a described change
            local card = card_workspace(true)
            card.add_workspace()
            local held = card.commit_of("@", card.path)
            local change = card.change_of("@", card.path)

            -- Refuse a trunk commit and name the change and commit of the workspace
            local out, code = card.review(card.trunk)
            eq(code, 1, out)
            ok(out:find("is on trunk", 1, true), out)
            ok(out:find(change, 1, true), out)
            ok(out:find(held, 1, true), out)
            eq(#comments(card.home), 0)

            -- Refuse a commit of another change, naming the same commit
            jj(card.root, "new", "master", "-m", "other")
            out, code = card.review(card.commit_of("@"))
            eq(code, 1, out)
            ok(out:find("another change", 1, true), out)
            ok(out:find(held, 1, true), out)
            eq(#comments(card.home), 0)
        end
    )

    test("review at an earlier commit of the workspace change is recorded", function()
        -- Rewrite the change of the workspace so its first commit is a predecessor
        local card = card_workspace(true)
        card.add_workspace()
        local earlier = card.commit_of("@", card.path)
        jj(card.path, "describe", "-m", "feat: work again")
        local current = card.commit_of("@", card.path)
        ok(earlier ~= current, "describe kept the commit")

        -- Record a review at the predecessor and at the current commit
        local out, code = card.review(earlier)
        eq(code, 0, out)
        out, code = card.review(current)
        eq(code, 0, out)
        eq(#comments(card.home), 2)
    end)

    test("review says the work moved when the records name an abandoned change", function()
        -- Record a review of a change, then give the card a workspace with a new one
        local card = card_workspace(true)
        jj(card.root, "new", "master", "-m", "old work")
        local old = card.commit_of("@")
        local out, code = card.review(old)
        eq(code, 0, out)
        card.add_workspace()
        local held = card.commit_of("@", card.path)

        -- Refuse the old change as moved and name the workspace commit
        out, code = card.review(old)
        eq(code, 1, out)
        ok(out:find("moved to a new change", 1, true), out)
        ok(out:find(held, 1, true), out)
        eq(#comments(card.home), 1)

        -- Record the workspace change although the newest record names another
        out, code = card.review(held)
        eq(code, 0, out)
        eq(#comments(card.home), 2)
    end)

    test("review falls back to the records when the workspace holds no work", function()
        -- Give the card a workspace whose working-copy commit is empty
        local card = card_workspace(false)
        card.add_workspace()

        -- Record a first review at a trunk commit and refuse another change after it
        local out, code = card.review(card.trunk)
        eq(code, 0, out)
        jj(card.root, "new", "master", "-m", "other")
        out, code = card.review(card.commit_of("@"))
        eq(code, 1, out)
        ok(out:find("`dev board check` at this commit", 1, true), out)
    end)

    test("review falls back to the records when two workspaces name the card", function()
        -- Give the card two workspaces that both hold work
        local card = card_workspace(true)
        card.add_workspace()
        card.add_workspace("r")

        -- Record a first review at trunk and refuse another change by the records
        local out, code = card.review(card.trunk)
        eq(code, 0, out)
        jj(card.root, "new", "master", "-m", "other")
        out, code = card.review(card.commit_of("@"))
        eq(code, 1, out)
        ok(out:find("`dev board check` at this commit", 1, true), out)
    end)

    test("review finds the workspace of a name with text and a dash before the card", function()
        -- Name the only workspace r-CARD
        local card = card_workspace(true)
        card.add_workspace("r")

        -- Refuse a trunk commit by the workspace rule
        local out, code = card.review(card.trunk)
        eq(code, 1, out)
        ok(out:find("is on trunk", 1, true), out)
        eq(#comments(card.home), 0)
    end)
end

local SEATS_ID = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local SEATS_FAR_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

local SERVERS = {}

local function seats_root()
    local root = support.sandbox({
        ["boards.json"] = '[{"id":"board-1","name":"dotfiles","archived":false}]',
        ["detail.json"] = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":'
            .. '[{"id":"col-icebox","name":"'
            .. support.COLUMN_NAME.ICEBOX
            .. '"}]}',
        ["colors.json"] = "[]",
        ["export.json"] = '{"tasks":[' .. support.pomb_export_task({
            id = SEATS_ID,
            name = "seat card",
            column_id = "col-icebox",
        }) .. "]}",
        ["comments.json"] = "[]",
    }, {})
    SERVERS[root] =
        support.pomb_server(root, SEATS_ID, "22222222-bbbb-4bbb-8bbb-bbbbbbbbbbbb", SEATS_ID)
    return root
end

local SEAT_TOKEN = "pomb_SECRETtoken0123456789"

local function on_seats(root, run)
    -- Remember the token variables to restore
    local names = { "DEV_BOARD_TOKEN" }
    local previous = {}
    for _, name in ipairs(names) do
        previous[name] = os.getenv(name) or ""
    end

    -- Sync the server and run against a backend that holds a token
    support.pomb_sync(root)
    os.setenv("DEV_BOARD_TOKEN", SEAT_TOKEN)
    local passed, err = pcall(function()
        run(assert(pomb.new({
            url = SERVERS[root].url,
            token = "pass:secrets/worker/token/pomb",
            name = "dotfiles",
        })))
    end)

    -- Put the token variables back and surface any failure
    for _, name in ipairs(names) do
        os.setenv(name, previous[name])
    end
    assert(passed, err)
end

test("seats returns the verdict and revision of each seat", function()
    -- Serve one decided seat and one idle seat
    local root = seats_root()
    assert(
        fs.write(
            root .. "/task.seats.json",
            '[{"name":"code","role":"reviewer","holder":{"kind":"agent","name":"r"},"idle":false,'
                .. '"verdict":"approved","revision":"abc123"},'
                .. '{"name":"style","role":"reviewer","holder":null,"idle":true,'
                .. '"verdict":null,"revision":null}]'
        )
    )

    -- Read both seats and see each one's verdict and revision
    on_seats(root, function(backend: pomb.Backend)
        local seats = assert(backend:seats(SEATS_ID))
        eq(#seats, 2)
        eq(seats[1].name, "code")
        eq(seats[1].role, "reviewer")
        eq(seats[1].verdict, review.SeatVerdict.APPROVED)
        eq(seats[1].revision, "abc123")
        eq(seats[1].holder, "r")
        eq(seats[2].name, "style")
        eq(seats[2].verdict, nil)
        eq(seats[2].revision, nil)
        eq(seats[2].holder, nil)
    end)
end)

test("seats returns an empty list for a task with no seats key", function()
    on_seats(seats_root(), function(backend: pomb.Backend)
        local seats = assert(backend:seats(SEATS_ID))
        eq(#seats, 0)
    end)
end)

test("seats returns the reason when the read fails", function()
    local root = seats_root()
    assert(fs.write(root .. "/far.json", '{"message":"gone"}'))
    assert(fs.write(root .. "/far_gone", ""))
    on_seats(root, function(backend: pomb.Backend)
        local seats, message = backend:seats(SEATS_FAR_ID)
        eq(seats, nil)
        ok(message and message:find("gone", 1, true), tostring(message))
    end)
end)

local HELD_CODE_SEAT = '[{"name":"code","role":"reviewer",'
    .. '"holder":{"kind":"agent","name":"r"},"idle":false,'
    .. '"verdict":"changes_needed","revision":"abc123"}]'
local HELD_BY_MEMBER_SEAT = '[{"name":"code","role":"reviewer",'
    .. '"holder":{"kind":"human","id":"u-7"},"idle":false,'
    .. '"verdict":"approved","revision":"abc123"}]'

test("seats names a member holder", function()
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_BY_MEMBER_SEAT))

    on_seats(root, function(backend: pomb.Backend)
        local seats = assert(backend:seats(SEATS_ID))
        eq(seats[1].holder, "member u-7")
    end)
end)

test("seats drops a holder that is not an actor and a verdict that is not text", function()
    local root = seats_root()
    assert(
        fs.write(
            root .. "/task.seats.json",
            '[{"name":"code","role":"reviewer","holder":"r","idle":false,'
                .. '"verdict":7,"revision":"abc123"}]'
        )
    )

    on_seats(root, function(backend: pomb.Backend)
        local seats = assert(backend:seats(SEATS_ID))
        eq(seats[1].holder, nil)
        eq(seats[1].verdict, nil)
    end)
end)

local function calls_of(root)
    local lines = {}
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        lines[#lines + 1] = entry.target
    end
    return lines
end

local function first_index(lines, matches)
    for index, line in ipairs(lines) do
        if matches(line) then
            return index
        end
    end
    return nil
end

local function posted_to_seats(line)
    return line:sub(-#"/seats") == "/seats"
end

test("a lead resets a held seat", function()
    -- Serve a held seat that asks for changes
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))

    -- Reset the seat, report who held it, and let another reviewer take it
    on_seats(root, function(backend: pomb.Backend)
        local done, message, missing, previous = backend:reset_seat(SEATS_ID, "code")
        eq({ done, message, missing }, { true, nil, nil })
        eq(previous.holder, "r")
        eq(previous.verdict, review.SeatVerdict.CHANGES_NEEDED)
        local approved = review.SeatVerdict.APPROVED
        local took, why = backend:seat_verdict(SEATS_ID, "code", "r2", approved, "def456")
        eq(took, true, tostring(why))
    end)

    -- Check the calls dropped the seat, added it again and then took it
    local lines = calls_of(root)
    local dropped = first_index(lines, function(line: string)
        return line:sub(-#"/seats?name=code") == "/seats?name=code"
    end)
    local added = first_index(lines, posted_to_seats)
    local taken = first_index(lines, function(line: string)
        return line:sub(-#"/seats/take") == "/seats/take"
    end)
    ok(dropped and added and taken and dropped < added and added < taken, table.concat(lines, "\n"))

    -- Check the drop went out as a DELETE
    local deleted = false
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        deleted = deleted or entry.method == "DELETE"
    end
    ok(deleted)
end)

test("a reset without seats.manage is refused", function()
    -- Serve a held seat and refuse every drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    assert(fs.write(root .. "/seat_drop_refused", ""))

    -- Reset the seat and see the missing permission named
    on_seats(root, function(backend: pomb.Backend)
        local done, message, missing = backend:reset_seat(SEATS_ID, "code")
        eq(done, nil)
        ok(message ~= nil)
        eq(missing, "seats.manage")
    end)

    -- Add no seat after the refused drop
    eq(first_index(calls_of(root), posted_to_seats), nil)
end)

local SEAT_LEAD_TOKEN = "pomb_LEADtoken9876543210"

local function seat_reset_cli(
    root: string,
    args: { string },
    opts: { agent: string?, lead_token: boolean? }?
): (string, number?)
    -- Use the lead unless the caller names an agent
    local agent = opts and opts.agent or "dev/lead"
    local with_lead = not opts or opts.lead_token ~= false

    -- Point a project and a home at the fake Pomb with a stubbed gpg
    assert(
        fs.write(
            root .. "/.dev/config.toml",
            table.concat({ "[board]", 'backend = "pomb"', 'name = "dotfiles"', "" }, "\n")
        )
    )
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            `url = "{SERVERS[root].url}"`,
            'token = "pass:secrets/worker/token/pomb"',
            with_lead and 'lead_token = "pass:secrets/lead/token/pomb"' or "",
            "",
        }, "\n")
    ))
    support.gpg_stub(
        root,
        table.concat({
            'case "$*" in',
            `  *lead*) echo "{SEAT_LEAD_TOKEN}" ;;`,
            `  *) echo "{SEAT_TOKEN}" ;;`,
            "esac",
        }, "\n")
    )
    assert(fs.write(root .. "/bin/security", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n")))
    assert(os.run({ "chmod", "755", root .. "/bin/security" }) == 0, "chmod failed")

    -- Run the command as an agent with no leftover token state
    support.pomb_sync(root)
    return support.dev(root, args, {
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            XDG_RUNTIME_DIR = "",
            CI = "",
            DEV_AGENT = agent,
            DEV_PASS_LOCK = root .. "/pass.lock",
            PASSWORD_STORE_DIR = root .. "/store",
        },
    })
end

local function seat_reset_requests(root: string): string
    local lines = {}
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        lines[#lines + 1] = entry.text
    end
    return table.concat(lines, "\n")
end

test("seat reset sends the lead token and never the worker token", function()
    -- Give the card a held seat for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect only the lead token on the wire
    eq(code, 0, out)
    local sent = seat_reset_requests(root)
    ok(sent:find("Bearer " .. SEAT_LEAD_TOKEN, 1, true), sent)
    eq(sent:find(SEAT_TOKEN, 1, true), nil)
end)

test("seat reset refuses an agent that is not a lead before any request", function()
    -- Give the card a held seat for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    local out, code = seat_reset_cli(
        root,
        { "board", "seat", "reset", "11111111", "code" },
        { agent = "dev/implementer/11111111" }
    )

    -- Expect a refusal of the non-lead agent with no request sent
    eq(code, 1, out)
    ok(out:find("Only the lead resets a seat.", 1, true), out)
    eq(seat_reset_requests(root), "")
end)

test("seat reset names seats.manage when lead_token is not set", function()
    -- Give the card a held seat for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    local out, code = seat_reset_cli(
        root,
        { "board", "seat", "reset", "11111111", "code" },
        { lead_token = false }
    )

    -- Expect a message that names the missing setting and permission
    eq(code, 1, out)
    ok(out:find("The `lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    ok(out:find("`seats.manage` permission needs the lead token", 1, true), out)
    eq(seat_reset_requests(root), "")
end)

test("seat reset says who held the seat and that it is open again", function()
    -- Give the card a held seat for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect the holder and the open seat in the message
    eq(code, 0, out)
    ok(
        out:find(
            "Reset seat code on card 11111111. It was held by r with verdict changes_needed, "
                .. "and is open again.",
            1,
            true
        ),
        out
    )
end)

test("seat reset names a member who held the seat", function()
    -- Give the card a seat held by a member for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_BY_MEMBER_SEAT))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect the member named as the holder
    eq(code, 0, out)
    ok(
        out:find(
            "Reset seat code on card 11111111. It was held by member u-7 with verdict approved, "
                .. "and is open again.",
            1,
            true
        ),
        out
    )
end)

test("seat reset writes a decision note with the old holder and verdict", function()
    -- Give the card a held seat for the reset to drop
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect one comment posted with the seat, holder and verdict
    eq(code, 0, out)
    local posted = {}
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.method == "POST" and entry.target:find("/comments", 1, true) then
            posted[#posted + 1] = entry.text
        end
    end
    eq(#posted, 1)
    ok(
        posted[1]:find(
            "The lead reset seat code. It was held by r with verdict changes_needed.",
            1,
            true
        ),
        posted[1]
    )
    ok(posted[1]:find("decision", 1, true), posted[1])
end)

test("seat reset names the seat, holder and verdict when the note fails", function()
    -- Have Pomb lock the card so the note is refused after the reset
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    assert(fs.write(root .. "/locked", ""))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect a failure that keeps all three facts
    eq(code, 1, out)
    ok(out:find("Seat code on card 11111111 was reset, but its decision note failed", 1, true), out)
    ok(out:find("It was held by r with verdict changes_needed.", 1, true), out)

    -- Expect the seat dropped and added back before the note was tried
    local methods = {}
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.target:find("/seats", 1, true) then
            methods[#methods + 1] = entry.method
        end
    end
    ok(table.find(methods, "DELETE") ~= nil, table.concat(methods, " "))
    ok(table.find(methods, "POST") ~= nil, table.concat(methods, " "))
end)

test("seat reset writes no note for a seat the card lacked", function()
    local root = seats_root()
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect no comment posted
    eq(code, 0, out)
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        local is_note = entry.method == "POST" and entry.target:find("/comments", 1, true) ~= nil
        eq(is_note, false)
    end
end)

test("seat reset adds a seat the card lacks", function()
    local root = seats_root()
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect the seat added open
    eq(code, 0, out)
    ok(out:find("Added seat code to card 11111111, open.", 1, true), out)
end)

test("seat reset names the seats.manage permission when Pomb refuses", function()
    -- Have Pomb refuse the drop so the permission error surfaces
    local root = seats_root()
    assert(fs.write(root .. "/task.seats.json", HELD_CODE_SEAT))
    assert(fs.write(root .. "/seat_drop_refused", ""))
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "code" })

    -- Expect a failure that names the permission
    ok(code ~= 0, out)
    ok(out:find("needs the seats.manage permission", 1, true), out)
end)

test("seat reset refuses a seat name outside the pattern with a usage error", function()
    local root = seats_root()
    local out, code = seat_reset_cli(root, { "board", "seat", "reset", "11111111", "bad seat" })

    -- Expect a usage error that shows the name pattern
    eq(code, 2, out)
    ok(out:find("SEAT is a seat name such as code, style, test or recheck-code", 1, true), out)
end)

test("seat reset refuses a local board", function()
    local root, home = setup()
    local out, code = dev(root, home, { "board", "seat", "reset", "11111111", "code" })

    -- Expect a refusal that says a local board has no seats
    ok(code ~= 0, out)
    ok(out:find("A local board has no seats to reset.", 1, true), out)
end)
