--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local check = require("@dev/board/check")
local board = require("@dev/cmd/board")
local conditions = require("@dev/board/conditions")
local core = require("@dev/board/core")
local fs = require("@dev/fs")
local json = require("@dev/json")
local os = require("@dev/os")
local support = require("./support")
local wiring = require("@dev/board/wiring")

local KIND = conditions.KIND
local COLUMN = support.COLUMN_NAME
local CARD_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local CARD_PREFIX = CARD_ID:sub(1, 8)
local LANDER = "dotfiles/lander"
local RUN_ID = "abc123"
local ORIGINAL_PATH = os.getenv("PATH")
local STUB = table.concat({
    "#!/bin/sh",
    '[ "$*" != "--json --version" ] || { echo \'{"protocol":132}\'; exit 0; }',
    'echo \'{"protocol":99,"runs":[]}\'',
    "",
}, "\n")

local function must(code, what)
    assert(code == 0, what .. " failed")
end

local function git(root, ...)
    local argv = { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
    must(os.run(argv, { stdout = "null" }), "git")
end

local function project()
    -- Make a git repo whose remote of record is a local bare repo
    local root = assert(fs.realpath(support.tempdir()))
    local bare = assert(fs.realpath(support.tempdir()))
    must(os.run({ "git", "init", "-q", "--bare", bare }, { stdout = "null" }), "git init bare")
    git(root, "init", "-q")
    git(root, "remote", "add", "origin", bare)

    -- Put a fake ci on the path that lists no run, and keep git away from the user's config
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    must(os.run({ "chmod", "755", bin .. "/ci" }), "chmod")
    local before = os.defaults.env
    os.defaults.env = {
        GIT_CONFIG_GLOBAL = "/dev/null",
        GIT_CONFIG_NOSYSTEM = "1",
        PATH = bin .. ":" .. ORIGINAL_PATH,
    }

    -- Commit one file, read the state land judges and restore the environment
    assert(fs.write(root .. "/file.txt", "x\n"))
    git(root, "add", "file.txt")
    git(root, "commit", "-q", "-m", "feat: x")
    local state = assert(check.state(root))
    os.defaults.env = before
    return root, state, bin
end

local function with_ci(bin, run)
    -- Run with the fake ci on the path and put the caller's environment back, even on an error
    local before = os.defaults.env
    os.defaults.env = {
        GIT_CONFIG_GLOBAL = "/dev/null",
        GIT_CONFIG_NOSYSTEM = "1",
        PATH = bin .. ":" .. ORIGINAL_PATH,
    }
    local passed, result = pcall(run)
    os.defaults.env = before
    assert(passed, result)
    return result
end

local function backend_at(root)
    local backend = { root = root, notes = {} }
    backend.stages = {
        verify = COLUMN.VERIFY,
        progress = COLUMN.PROGRESS,
        review = COLUMN.REVIEW,
        release = COLUMN.RELEASE,
        done_column = function()
            return COLUMN.DONE
        end,
    }
    return backend
end

local function card_in(column, extra)
    local card = {
        id = CARD_ID,
        name = "Card",
        column = column,
        labels = {},
        outcomes = { { id = "o1", name = "It works", done = true } },
        checks = { "true" },
    }
    for key, value in pairs(extra or {}) do
        card[key] = value
    end
    return card
end

local function passed(state)
    return {
        id = "k1",
        who = "t",
        at = "2026-12-30T10:00:00Z",
        body = string.format(
            "%s commit=%s change=%s mode=run rows=1 sum=%s\n1 pass %s",
            core.CHECK_PREFIX,
            state.commit,
            state.change,
            check.fingerprint({ "true" }),
            RUN_ID
        ),
    }
end

local function reviewed(state, kind)
    return {
        id = "r" .. kind,
        who = "t",
        at = "2026-12-30T10:00:00Z",
        body = string.format(
            "%s kind=%s by=r commit=%s change=%s verdict=clean",
            core.REVIEW_PREFIX,
            kind,
            state.commit,
            state.change
        ),
    }
end

local function approved(state)
    return { passed(state), reviewed(state, "code"), reviewed(state, "style") }
end

local function judge(bin, root, card, comments)
    return with_ci(bin, function()
        return wiring.land_conditions(backend_at(root), card, {
            name = LANDER,
            comments = comments or {},
            untaken = true,
            change_run_read = true,
        })
    end)
end

local function find(ledger, kind)
    for _, condition in ipairs(ledger.list) do
        if condition.kind == kind then
            return condition
        end
    end
    return nil
end

local function trunk_at(state, on_trunk)
    return { commit = state.commit, base = state.commit, on_trunk = on_trunk }
end

test("land dry run lists every condition with its state and the commit judged", function()
    -- Judge a verified card that holds a passing check and no review
    local root, state, bin = project()
    local found = judge(bin, root, card_in(COLUMN.VERIFY), { passed(state) })

    -- Check each condition is listed once at the judged commit
    for _, kind in ipairs({ KIND.COLUMN, KIND.CLAIMANT, KIND.OUTCOMES, KIND.REVIEWS, KIND.CHECK }) do
        local condition = find(found.ledger, kind)
        ok(condition, kind)
        eq(condition.commit, state.commit)
    end

    -- Check what holds is met and what lacks is not met
    eq(find(found.ledger, KIND.COLUMN).met, true)
    eq(find(found.ledger, KIND.CHECK).met, true)
    eq(find(found.ledger, KIND.REVIEWS).met, false)

    -- Check the printed report carries both states and the verdict
    local report = conditions.report(CARD_ID, found.ledger, state.commit, trunk_at(state, true))
    local text = conditions.render(report)
    ok(text:find("  met: column.", 1, true), text)
    ok(text:find("  not met: reviews.", 1, true), text)
    ok(text:find("Land would refuse the card.", 1, true), text)
    eq(report.lands, false)
end)

test(
    "land dry run lists a description that breaks the prose rules as an unmet condition",
    function()
        -- Judge a card whose commit text holds an attribution trailer
        local root, state, bin = project()
        local clean = judge(bin, root, card_in(COLUMN.VERIFY), approved(state))
        eq(find(clean.ledger, KIND.DESCRIPTION).met, true)
        git(
            root,
            "commit",
            "-q",
            "--amend",
            "-m",
            "feat: x",
            "-m",
            "Co-Authored-By: A <a@example.com>"
        )
        local found = judge(bin, root, card_in(COLUMN.VERIFY), approved(state))

        -- Check the condition blocks, names the rule and keeps the verdict from landing
        local description = find(found.ledger, KIND.DESCRIPTION)
        eq(description.met, false)
        eq(description.blocks, true)
        ok(
            description.text:find("The description fails the prose check at line 3", 1, true),
            description.text
        )
        ok(description.text:find("attribution", 1, true), description.text)
        ok(description.evidence.hits >= 2, "hits")
        local report = conditions.report(CARD_ID, found.ledger, state.commit, trunk_at(state, true))
        eq(report.lands, false)
    end
)

test("a dry run of a card with every condition met lands, and trunk decides provisional", function()
    -- Judge a verified card with a passing check, clean reviews and an unanswered comment
    local root, state, bin = project()
    local asked = { id = "c2", who = "h", at = "x", body = "Why?", actor = core.ACTOR.HUMAN }
    local comments = approved(state)
    comments[#comments + 1] = asked
    local found = judge(bin, root, card_in(COLUMN.VERIFY), comments)

    -- Check nothing blocks, and the advisory record is unmet without refusing
    eq(conditions.texts(found.ledger), {})
    local advisory = find(found.ledger, KIND.UNANSWERED)
    eq(advisory.met, false)
    eq(advisory.blocks, false)

    -- Check the card lands on trunk and lands provisionally when trunk moved
    local on = conditions.report(CARD_ID, found.ledger, state.commit, trunk_at(state, true))
    eq(on.lands, true)
    eq(on.provisional, false)
    ok(conditions.render(on):find("Land would take the card.", 1, true))
    local moved = conditions.report(CARD_ID, found.ledger, state.commit, trunk_at(state, false))
    eq(moved.lands, true)
    eq(moved.provisional, true)
end)

test("land dry run json holds the land evidence of ticks, rows and comments", function()
    -- Judge a card with a tick, an unanswered outside comment and a passing check
    local root, state, bin = project()
    local ticked = { id = "t1", who = "t", at = "x", body = core.tick_record("dev/verifier/x", 1) }
    local asked = {
        id = "c1c1c1c1-0000",
        who = "h",
        at = "x",
        body = "Why?",
        actor = core.ACTOR.HUMAN,
    }
    local found = judge(bin, root, card_in(COLUMN.VERIFY), { passed(state), ticked, asked })
    local tip = ("b"):rep(40)
    local report = conditions.report(
        CARD_ID,
        found.ledger,
        state.commit,
        { commit = tip, base = state.commit, on_trunk = false }
    )

    -- Decode the JSON the dry run prints
    local doc = json.decode(conditions.encode(report))
    eq(doc.commit, state.commit)
    eq(doc.trunk.commit, tip)
    eq(doc.trunk.base, state.commit)
    eq(doc.trunk.on_trunk, false)
    eq(doc.lands, false)
    eq(doc.provisional, false)

    -- Index the conditions by kind
    local by_kind = {}
    for _, condition in ipairs(doc.conditions) do
        by_kind[condition.kind] = condition
    end

    -- Check the rows, the tick and the unanswered comment are evidence
    eq(by_kind[KIND.CHECK].evidence.rows[1].result, "pass")
    eq(by_kind[KIND.CHECK].evidence.rows[1].run, RUN_ID)
    eq(by_kind[KIND.OUTCOMES].evidence.outcomes[1].by, "dev/verifier/x")
    eq(by_kind[KIND.UNANSWERED].evidence.comments, { "c1c1c1c1-0000" })
    eq(by_kind[KIND.UNANSWERED].blocks, false)
    eq(by_kind[KIND.UNANSWERED].met, false)
    eq(by_kind[KIND.CHECK_DEFINITION].blocks, false)
end)

local function fake_card_backend(root, card, comments)
    -- Serve the one card land reads, and keep every note it is asked to write
    local backend = backend_at(root)
    function backend:done_columns()
        return { COLUMN.DONE }
    end
    function backend:columns()
        return {}
    end
    function backend:cards()
        return { card }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return comments or {}
    end
    function backend:note(_, body)
        self.notes[#self.notes + 1] = body
        return true
    end
    return backend
end

local function land_as_lander(bin, backend, argv)
    -- Act as the lander and restore the caller's name, even when the run errors
    local previous = os.getenv("DEV_AGENT") or ""
    os.setenv("DEV_AGENT", LANDER)
    local result = with_ci(bin, function()
        local passed_run, ran = pcall(board.run, "land", argv, backend)
        os.setenv("DEV_AGENT", previous)
        assert(passed_run, ran)
        return ran
    end)
    return result
end

test("dry run and land agree on every condition for each refusing state", function()
    -- Describe cards in each refusing state with the kind each leaves unmet
    local root, state, bin = project()
    local open_outcome = { { id = "o1", name = "It works", done = false } }
    local states = {
        { card_in(COLUMN.PROGRESS), approved(state), KIND.COLUMN },
        { card_in(COLUMN.VERIFY, { claimant = "someone/else" }), approved(state), KIND.CLAIMANT },
        { card_in(COLUMN.VERIFY, { outcomes = open_outcome }), approved(state), KIND.OUTCOMES },
    }

    -- Check land refuses with the lines the dry run reports unmet, and the dry run exits 1
    for index, row in ipairs(states) do
        local card, comments, kind = row[1], row[2], row[3]
        local backend = fake_card_backend(root, card, comments)
        local refused = land_as_lander(bin, backend, { CARD_PREFIX })
        local dry = land_as_lander(bin, backend, { CARD_PREFIX, "--dry-run", "--json" })
        eq(refused.code, 1, tostring(index))
        eq(dry.code, 1, tostring(index))
        local doc = json.decode(dry.output)
        eq(doc.lands, false)
        local unmet = 0
        for _, condition in ipairs(doc.conditions) do
            if not condition.met and condition.blocks then
                unmet += 1
                eq(condition.kind, kind, tostring(index))
                ok(refused.message:find(condition.text, 1, true), refused.message)
            end
        end
        ok(unmet > 0, tostring(index))
        eq(backend.notes, {})
    end

    -- Check a card with a missing check and review is unmet in the dry run
    local found = judge(bin, root, card_in(COLUMN.VERIFY, { checks = {} }), {})
    eq(find(found.ledger, KIND.CHECK).met, false)
    eq(find(found.ledger, KIND.REVIEWS).met, false)
end)

test("a dry run at the command exits 0 for a card land would take and writes nothing", function()
    -- Serve a verified card with a passing check and clean reviews
    local root, state, bin = project()
    local backend = fake_card_backend(root, card_in(COLUMN.VERIFY), approved(state))

    -- Dry-run it and check the plain report, the exit code and the untouched board
    local dry = land_as_lander(bin, backend, { CARD_PREFIX, "--dry-run" })
    eq(dry.message, nil)
    eq(dry.code, nil)
    ok(dry.output:find("Dry run for card " .. CARD_PREFIX, 1, true), dry.output)
    eq(backend.notes, {})
end)

test("the json flag needs the dry run and the dry run takes one card", function()
    -- Build a card in In Progress to refuse
    local root, _, bin = project()
    local backend = fake_card_backend(root, card_in(COLUMN.PROGRESS))

    -- Refuse the JSON form without the dry run
    eq(land_as_lander(bin, backend, { CARD_PREFIX, "--json" }).code, 2)

    -- Refuse a dry run of several cards
    eq(land_as_lander(bin, backend, { CARD_PREFIX, "bbbbbbbb", "--dry-run" }).code, 2)

    -- Print JSON the caller can decode, with exit code 1 while a condition is unmet
    local result = land_as_lander(bin, backend, { CARD_PREFIX, "--dry-run", "--json" })
    eq(result.code, 1)
    eq(json.decode(result.output).lands, false)
end)
