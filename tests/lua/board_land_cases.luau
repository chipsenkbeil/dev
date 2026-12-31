--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board_land_slice = require("./board_land_slice")
local test, eq, ok, raises =
    board_land_slice.gate(testing.test), testing.eq, testing.ok, testing.raises

local board = require("@dev/board")
local board_support = require("./board_support")
local check = require("@dev/board/check")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local land = require("@dev/board/land")
local landrows = require("@dev/board/landrows")
local localboard = require("@dev/board/localboard")
local prose = require("@dev/prose")
local review = require("@dev/board/review")
local store = require("@dev/board/store")
local support = require("./support")
local toml = require("@dev/toml")
local turn = require("@dev/board/turn")
local vcs = require("@dev/vcs")
local wiring = require("@dev/board/wiring")
local ws = require("@dev/cmd/ws")

local with_standing_token = board_support.with_standing_token
local has_jj = dev_os.which("jj") ~= nil
local walked_cases = {}
local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }
local LEAD = "dev/lead/1"
local LAND_STUB = table.concat({
    "#!/bin/sh",
    'for word in "$@"; do',
    '    if [ -n "$LOG_FAIL_AT" ] && [ "$word" = "$LOG_FAIL_AT" ]; then',
    "        exit 1",
    "    fi",
    '    case "$word" in',
    "    *bare*)",
    '        if [ -n "$SHAPE_FAIL" ]; then',
    "            exit 1",
    "        fi",
    "        ;;",
    "    interdiff)",
    '        if [ -n "$INTERDIFF_FAIL" ]; then',
    "            exit 1",
    "        fi",
    '        if [ -n "$INTERDIFF_FAIL_AT" ]; then',
    '            case "$*" in',
    '            *"$INTERDIFF_FAIL_AT"*) exit 1 ;;',
    "            esac",
    "        fi",
    "        ;;",
    '    "heads((::"*"& ::@-")',
    '        if [ -n "$ANCESTOR_FAIL_AT" ]; then',
    '            case "$word" in',
    '            "heads((::$ANCESTOR_FAIL_AT-)"*) exit 1 ;;',
    "            esac",
    "        fi",
    "        ;;",
    '    "heads((::"*)',
    '        if [ -n "$PARENT_FAIL_AT" ]; then',
    '            case "$word" in',
    '            "heads((::$PARENT_FAIL_AT-)"*) exit 1 ;;',
    "            esac",
    "        fi",
    "        ;;",
    "    fetch)",
    '        if [ -n "$FETCH_LOG" ]; then',
    '            echo fetch >>"$FETCH_LOG"',
    "        fi",
    '        if [ -n "$FETCH_SKIP" ]; then',
    "            exit 0",
    "        fi",
    '        if [ -n "$FETCH_ADVANCE" ] && [ -e "$FETCH_ARMED" ] && [ ! -e "$FETCH_ARMED.done" ]; then',
    '            : >"$FETCH_ARMED.done"',
    '            git -C "$FETCH_ADVANCE" push -q origin HEAD:refs/heads/master',
    "        fi",
    '        if [ -n "$FETCH_REFUSALS" ] && { [ -z "$FETCH_ARMED" ] || [ -e "$FETCH_ARMED" ]; }; then',
    '            count=$(cat "$FETCH_COUNT" 2>/dev/null || echo 0)',
    '            if [ "$count" -lt "$FETCH_REFUSALS" ]; then',
    '                echo $((count + 1)) >"$FETCH_COUNT"',
    '                echo "agent refused operation"',
    "                exit 1",
    "            fi",
    "        fi",
    '        if [ -n "$FETCH_HANG" ]; then',
    "            exec sleep 30",
    "        fi",
    '        if [ -n "$FETCH_FAIL" ] && [ -s "$LAND_LOG" ]; then',
    '            echo "fetch refused"',
    "            exit 1",
    "        fi",
    "        ;;",
    "    esac",
    '    if [ "$word" = land ]; then',
    '        echo "$* DEV_BOARD_LAND=${DEV_BOARD_LAND:-unset}" >>"$LAND_LOG"',
    '        if [ -n "$BREAK_BOARD" ]; then',
    "            printf '{' >\"$BREAK_BOARD\"",
    "        fi",
    '        if [ "$LAND_TRUNK" = rewrite ]; then',
    '            "$REAL_JJ" describe -m "feat: work, rewritten" >/dev/null 2>&1',
    "        fi",
    '        if [ -n "$LAND_TRUNK" ]; then',
    '            "$REAL_JJ" bookmark set master -r @ >/dev/null 2>&1',
    '            "$REAL_JJ" git push --remote origin --bookmark master >/dev/null 2>&1',
    "        fi",
    '        if [ -n "$LAND_NEW" ]; then',
    '            "$REAL_JJ" new >/dev/null 2>&1',
    "        fi",
    '        if [ -n "$LAND_STRAY" ]; then',
    '            echo stray >"$LAND_STRAY"',
    "        fi",
    '        echo "$LAND_MSG"',
    '        exit "${LAND_CODE:-0}"',
    "    fi",
    "done",
    'exec "$REAL_JJ" "$@"',
    "",
}, "\n")
local LAND_TRUNK_KEEP = "keep"
local LAND_TRUNK_REWRITE = "rewrite"
local MARK_ROW = 'recheck = ["bin/mark"]'
local KIND_DONE = "done"
local HOLD_NOTE = board.HOLD_PREFIX
local COMMIT = ("a"):rep(40)
local OTHER = ("b"):rep(40)
local SHORT_CLAIM_SECONDS = 60
local ASK_TIMEOUT_SECONDS = 30
local ASK_POLL_SECONDS = 0.2
local LOST_HOLD_SECONDS = "1"
local SHORT_WAIT_SECONDS = "1"
local LONG_WAIT_SECONDS = "60"
local HELD_LEASE_SECONDS = 600
local TURN_CAP_SECONDS = 1
local PAST_CAP_SECONDS = 2
local CHECK_WAIT_SECONDS = 60
local CHECK_STOP_SECONDS = 300
local SHARED = table.concat({ "a", "b", "c", "d", "e", "f", "g", "" }, "\n")
local FIRST_EDIT = table.concat({ "A", "b", "c", "d", "e", "f", "g", "" }, "\n")
local LAST_EDIT = table.concat({ "a", "b", "c", "d", "e", "f", "G", "" }, "\n")
local LAST_OTHER = table.concat({ "a", "b", "c", "d", "e", "f", "H", "" }, "\n")
local LAST_CLASH = table.concat({ "a", "b", "c", "d", "e", "f", "X", "" }, "\n")
local LAST_ODD = table.concat({ "a", "b", "c", "d", "e", "f", "Z", "" }, "\n")
local DEPLOYS_CONFIG = table.concat({ "", "[board.land]", "deploys = true", "" }, "\n")
local NARROWED = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
    "[board.land]",
    "recheck = []",
    "",
}, "\n")

local function setup(extra)
    -- Build a sandbox whose board is a local one
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n") .. (extra or ""),
    }, {})

    -- Give the run a home with an empty user config folder
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")

    -- Hand back the paths a test works with
    return { root = root, home = home, log = support.tempdir() .. "/land.log" }
end

local function must(first, second)
    local code = type(first) == "number" and first or second
    assert(code == 0, tostring(first))
end

local function checked(commit, mode, rows)
    -- Split each row into its numbered line and its command
    local lines, commands = {}, {}
    for i, row in ipairs(rows) do
        local result, run_id, command = row:match("^([%a-]+) (%S+) (.+)$")
        lines[i] = i .. " " .. result .. " " .. run_id
        commands[i] = command
    end

    -- Fingerprint the commands into the record head
    local head = string.format(
        "dev-check: commit=%s change=chg mode=%s rows=%d sum=%s",
        commit,
        mode,
        #rows,
        check.fingerprint(commands)
    )

    -- Join the head and the rows into one comment body
    return { body = head .. "\n" .. table.concat(lines, "\n") }
end

local function reviewed(kind, commit, of)
    return {
        body = "dev-review: kind="
            .. kind
            .. " by=r commit="
            .. commit
            .. " change=chg"
            .. (of and (" of=" .. of) or ""),
    }
end

local STATE = { commit = COMMIT, change = "chg" }

test("check.parse reads what check.record wrote and nothing else", function()
    -- Write a record and parse it back
    local rows = {
        { run_id = "8cb600", run = "dev lint", result = "pass", code = 0, tail = "" },
        { run_id = "-", run = "dev test", result = "fail", code = 1, tail = "" },
    }
    local record = check.parse(check.record(STATE, rows, true))

    -- Read every field of the record back
    eq(record.commit, COMMIT)
    eq(record.change, "chg")
    eq(record.mode, check.Mode.EXPECT_FAIL)
    eq(record.rows, {
        { run_id = "8cb600", result = "pass" },
        { run_id = "-", result = "fail" },
    })
    eq(record.sum, check.fingerprint({ "dev lint", "dev test" }))

    -- Refuse text that is not a well-formed record
    local head = "dev-check: commit=aa change=c mode=run rows="
    eq(check.parse("a note"), nil)
    eq(check.parse("dev-check: commit=zz change=c mode=run rows=0 sum=ab"), nil)
    eq(check.parse(table.concat({ head .. "1 sum=ab", "2 pass x" }, "\n")), nil)
    eq(check.parse(table.concat({ head .. "1 sum=ab", "1 pass dev lint" }, "\n")), nil)
    eq(check.parse(table.concat({ head .. "2 sum=ab", "1 pass 8cb600" }, "\n")), nil)
end)

test("check.parse reads tree= and reused= and land counts a record that carries them", function()
    -- Write rows that carry the fields beside ran=, and read them back
    local tree = string.rep("c", 40)
    local rows = {
        {
            run_id = "8cb600",
            run = "dev lint",
            result = "pass",
            code = 0,
            tail = "",
            ran = { "a_test.lua" },
            tree = tree,
            reused = "5ea111",
        },
        { run_id = "8cb600", run = "dev test", result = "pass", code = 0, tail = "", tree = tree },
    }
    local body = check.record(STATE, rows, false)
    ok(body:find("1 pass 8cb600 ran=a_test.lua tree=" .. tree .. " reused=5ea111", 1, true), body)
    eq(check.parse(body).rows, {
        {
            run_id = "8cb600",
            result = "pass",
            ran = { "a_test.lua" },
            tree = tree,
            reused = "5ea111",
        },
        { run_id = "8cb600", result = "pass", tree = tree },
    })
    eq(land.checks_problem({ { body = body } }, STATE, { "dev lint", "dev test" }), nil)

    -- Refuse a field that is unknown, repeated or not hex
    local head = "dev-check: commit=aa change=c mode=run rows=1 sum=ab\n"
    eq(check.parse(head .. "1 pass 8cb600 tree=zz"), nil)
    eq(check.parse(head .. "1 pass 8cb600 tree=ab tree=cd"), nil)
    eq(check.parse(head .. "1 pass 8cb600 other=ab"), nil)
    eq(check.parse(head .. "1 pass 8cb600 tree=ab junk"), nil)
end)

test("land reads a short check record and refuses rows that changed", function()
    -- Accept a record whose rows match the configured ones
    local rows = { "dev lint", "dev test" }
    local pass = checked(COMMIT, check.Mode.RUN, { "pass 8cb600 dev lint", "pass 1f2e3d dev test" })
    eq(land.checks_problem({ pass }, STATE, rows), nil)

    -- Refuse a record once a row's command changed
    local problem = land.checks_problem({ pass }, STATE, { "dev lint", "dev other" })
    ok(problem:find("checks rows changed", 1, true), problem)
    ok(problem:find("Run `dev board check` again", 1, true), problem)

    -- Refuse a record once the rows swap order
    local swapped = land.checks_problem({ pass }, STATE, { "dev test", "dev lint" })
    ok(swapped:find("checks rows changed", 1, true), swapped)
end)

test("land accepts a not-run row and still refuses a failed one", function()
    local rows = { "dev lint", "dev test" }
    local skipped =
        checked(COMMIT, check.Mode.RUN, { "pass 8cb600 dev lint", "not-run - dev test" })
    eq(land.checks_problem({ skipped }, STATE, rows), nil)
    local failed = checked(COMMIT, check.Mode.RUN, { "not-run - dev lint", "fail 1f2e3d dev test" })
    local problem = land.checks_problem({ failed }, STATE, rows)
    ok(problem:find("Row 2, `dev test`, ended with fail.", 1, true), problem)
end)

test("reviews_waived matches a row that equals the prefix or continues it after a space", function()
    -- Waive the reviews for a row equal to the prefix and for one that continues it
    local function waived(row, result)
        local rows = { "dev lint", row }
        local record = checked(COMMIT, check.Mode.RUN, {
            "pass 8cb600 dev lint",
            `{result} 1f2e3d {row}`,
        })
        return land.reviews_waived({ record }, STATE, { prefix = "dev bump check", rows = rows })
    end
    eq(waived("dev bump check", "pass"), true)
    eq(waived("dev bump check --all", "pass"), true)

    -- Leave the reviews required for a near miss, which the prefix does not name
    eq(waived("dev bump checkout", "pass"), false)
    eq(waived("dev bump check-x", "pass"), false)

    -- Leave the reviews required when a row that matches failed
    eq(waived("dev bump check", "fail"), false)
    eq(waived("dev bump check --all", "fail"), false)
end)

test("an old check record is refused with a rerun sentence", function()
    local old = {
        body = table.concat({
            "dev-check: commit=" .. COMMIT .. " change=chg mode=run",
            "1 pass 8cb600 dev lint",
        }, "\n"),
    }
    local problem = land.checks_problem({ old }, STATE, { "dev lint" })
    ok(problem:find("could not be read", 1, true), problem)
    ok(problem:find("Run `dev board check` again.", 1, true), problem)
end)

test("carry reads a short check record as the commit's own and does not carry", function()
    -- Record a passing check at the commit
    local pass = checked(COMMIT, check.Mode.RUN, { "pass 8cb600 dev lint" })

    -- Gather the comments carry reads, with both reviews present
    local opts = {
        root = "/nonexistent",
        comments = { pass, reviewed("code", COMMIT), reviewed("style", COMMIT) },
        state = STATE,
        rows = { "dev lint" },
    }

    -- Read the record as the commit's own and carry nothing
    eq(check.parse(pass.body).commit, COMMIT)
    eq({ land.carry(opts) }, {})
end)

test("review.parse reads what review.record wrote and nothing else", function()
    -- Write a review with a verdict and parse it back
    local text = review.record("style", "rev1", { commit = COMMIT, change = "chg" }, "minor")
    eq(review.parse(text), {
        kind = "style",
        by = "rev1",
        commit = COMMIT,
        change = "chg",
        verdict = review.Verdict.MINOR,
    })

    -- Read a review that carries no verdict
    eq(
        review.parse("dev-review: kind=code by=r commit=" .. COMMIT .. " change=chg"),
        { kind = "code", by = "r", commit = COMMIT, change = "chg" }
    )

    -- Refuse text that is not a whole review
    eq(review.parse("dev-review: kind=style"), nil)
    eq(review.parse("a note"), nil)
end)

test("missing_reviews wants a code and a style review of the change", function()
    -- Want nothing once both reviews are in
    eq(land.missing_reviews({ reviewed("code", COMMIT), reviewed("style", COMMIT) }, STATE), {})

    -- Name the one review that is missing
    local missing = land.missing_reviews({ reviewed("code", COMMIT) }, STATE)
    eq(#missing, 1)
    ok(missing[1]:find("No style review", 1, true), missing[1])

    -- Want both reviews when none exist
    eq(#land.missing_reviews({}, STATE), 2)

    -- Want both reviews again when they belong to another change
    eq(
        #land.missing_reviews(
            { reviewed("code", COMMIT), reviewed("style", COMMIT) },
            { commit = COMMIT, change = "other" }
        ),
        2
    )
end)

local EXEMPT_ROWS = { "dev --remote lint", "dev bump check foo", "dev --remote test" }
local EXEMPT = { prefix = "dev bump check", rows = EXEMPT_ROWS }

local function exempt_check(commit, mode, bump)
    return checked(commit, mode or check.Mode.RUN, {
        "pass 8cb600 dev --remote lint",
        (bump or "pass 1f2e3d") .. " dev bump check foo",
        "pass 2a3b4c dev --remote test",
    })
end

test("a passed exempt row waives the code and style reviews and nothing else", function()
    -- Waive both required reviews when the row passed at the commit
    eq(land.missing_reviews({ exempt_check(COMMIT) }, STATE, nil, EXEMPT), {})

    -- Keep the test kind required once a test review sits at another commit
    local old_test = reviewed(review.Kind.TEST, OTHER)
    local missing = land.missing_reviews({ exempt_check(COMMIT), old_test }, STATE, nil, EXEMPT)
    eq(#missing, 1)
    ok(missing[1]:find("test review is of an earlier commit", 1, true), missing[1])

    -- Keep the test review rule for a change that edits a test
    local edits = { touched = { "tests/lua/x_test.luau" } }
    local problem = land.missing_test_review({ exempt_check(COMMIT) }, STATE, edits)
    ok(problem:find("no test review is recorded", 1, true), problem)

    -- Keep refusing a recorded non-clean review, which refused_reviews names
    local minor = {
        body = review.record(review.Kind.CODE, "t1", STATE, review.Verdict.MINOR),
    }
    eq(#land.refused_reviews({ exempt_check(COMMIT), minor }, STATE), 1)
end)

test("a union check's per-card record waives the reviews like a single check", function()
    -- Write the record a union check leaves on a card that owns two of the rows
    local own = { "dev bump check foo", "dev --remote test" }
    local record = checked(COMMIT, check.Mode.RUN, {
        "pass 1f2e3d dev bump check foo",
        "pass 2a3b4c dev --remote test",
    })
    eq(land.missing_reviews({ record }, STATE, nil, { prefix = "dev bump check", rows = own }), {})
end)

test("the exempt row never waives a review unless its record proves it", function()
    -- Count the reviews a waiver leaves missing
    local function lacking(comments, waiver)
        return #land.missing_reviews(comments, STATE, nil, waiver)
    end

    -- Refuse when the key is unset
    eq(lacking({ exempt_check(COMMIT) }, nil), 2)

    -- Refuse when no check is recorded
    eq(lacking({}, EXEMPT), 2)

    -- Refuse when the card has no row that starts with the prefix
    local other = { prefix = "dev other", rows = EXEMPT_ROWS }
    eq(lacking({ exempt_check(COMMIT) }, other), 2)

    -- Refuse a row that failed, timed out or never ran
    for _, result in ipairs({ "fail 1f2e3d", "timeout 1f2e3d", "not-run -" }) do
        local record = exempt_check(COMMIT, nil, result)
        eq(lacking({ record }, EXEMPT), 2, result)
    end

    -- Refuse when any row that starts with the prefix failed
    local two = { "dev bump check a", "dev bump check b" }
    local half = checked(COMMIT, check.Mode.RUN, {
        "pass 1f2e3d dev bump check a",
        "fail 2a3b4c dev bump check b",
    })
    eq(lacking({ half }, { prefix = "dev bump check", rows = two }), 2)

    -- Refuse a check at another commit
    eq(lacking({ exempt_check(OTHER) }, EXEMPT), 2)

    -- Refuse a record made with --expect-fail
    eq(lacking({ exempt_check(COMMIT, check.Mode.EXPECT_FAIL) }, EXEMPT), 2)

    -- Refuse a record made before the card's rows changed
    local fewer = { "dev --remote lint", "dev bump check foo" }
    eq(lacking({ exempt_check(COMMIT) }, { prefix = "dev bump check", rows = fewer }), 2)

    -- Refuse a record made for other commands when the row count is the same
    local renamed = { "dev --remote lint", "dev bump check bar", "dev --remote test" }
    eq(lacking({ exempt_check(COMMIT) }, { prefix = "dev bump check", rows = renamed }), 2)

    -- Keep the waiver when a newer expect-fail record or its unreadable head sits over a pass
    local trial = exempt_check(COMMIT, check.Mode.EXPECT_FAIL, "fail 1f2e3d")
    eq(lacking({ exempt_check(COMMIT), trial }, EXEMPT), 0)
    local trial_head = { body = `dev-check: commit={COMMIT} change=chg mode=expect-fail` }
    eq(lacking({ exempt_check(COMMIT), trial_head }, EXEMPT), 0)

    -- Refuse once a newer record fails the row after an older one passed it
    local failed = exempt_check(COMMIT, nil, "fail 1f2e3d")
    eq(lacking({ exempt_check(COMMIT), failed }, EXEMPT), 2)

    -- Refuse when the newest record at the commit cannot be read
    local broken = { body = "dev-check: commit=" .. COMMIT .. " change=chg mode=run" }
    eq(lacking({ exempt_check(COMMIT), broken }, EXEMPT), 2)

    -- Refuse a row that only contains the prefix and does not start with it
    local inside = { prefix = "bump check", rows = EXEMPT_ROWS }
    eq(lacking({ exempt_check(COMMIT) }, inside), 2)

    -- Refuse an empty prefix
    eq(lacking({ exempt_check(COMMIT) }, { prefix = "", rows = EXEMPT_ROWS }), 2)
end)

test("missing_test_review wants a test review only of a change that edits a test", function()
    -- Describe a change that edits both source and a test
    local edits = { touched = { "luau/dev/x.luau", "tests/lua/x_test.luau" } }

    -- Name the kind when a test is edited and no test review exists
    local problem = land.missing_test_review({}, STATE, edits)
    ok(problem:find("tests/lua/x_test.luau", 1, true), problem)
    ok(problem:find("`dev board review --kind test`", 1, true), problem)

    -- Count only a test review or a test recheck of this change
    ok(land.missing_test_review({ reviewed("code", COMMIT) }, STATE, edits) ~= nil)
    ok(land.missing_test_review({ reviewed("recheck", COMMIT, "code") }, STATE, edits) ~= nil)
    ok(
        land.missing_test_review(
            { reviewed("test", COMMIT) },
            { commit = COMMIT, change = "other" },
            edits
        ) ~= nil
    )
    eq(land.missing_test_review({ reviewed("test", COMMIT) }, STATE, edits), nil)
    eq(land.missing_test_review({ reviewed("recheck", COMMIT, "test") }, STATE, edits), nil)

    -- Count a test review at the carried commit
    local earlier = { reviewed("test", OTHER) }
    ok(land.missing_test_review(earlier, STATE, edits) ~= nil)
    eq(land.missing_test_review(earlier, STATE, { touched = edits.touched, carried = OTHER }), nil)

    -- Leave a needs-work test review to refused_reviews
    local needs = {
        body = review.record("test", "r", { commit = COMMIT, change = "chg" }, "needs-work"),
    }
    eq(land.missing_test_review({ needs }, STATE, edits), nil)
    eq(#land.refused_reviews({ needs }, STATE), 1)

    -- Count the other test files in the line
    local many = { touched = { "tests/a_test.sh", "tests/b_test.sh", "tests/c_test.sh" } }
    local line = land.missing_test_review({}, STATE, many)
    ok(line:find("tests/a_test.sh and 2 more test files", 1, true), line)

    -- Ask for nothing when no test is touched
    eq(land.missing_test_review({}, STATE, { touched = { "luau/dev/x.luau" } }), nil)
    eq(land.missing_test_review({}, STATE, { touched = {} }), nil)
end)

test("missing_test_review counts the project's test paths and Rust test files", function()
    -- Count a path under a listed test path and no longer count tests/
    local spec = { touched = { "spec/a.lua", "src/x.rs" }, test_paths = { "spec/" } }
    local problem = land.missing_test_review({}, STATE, spec)
    ok(problem:find("spec/a.lua", 1, true), problem)
    local plain = { touched = { "tests/a.lua" }, test_paths = { "spec/" } }
    eq(land.missing_test_review({}, STATE, plain), nil)

    -- Keep tests/ as the default
    ok(land.missing_test_review({}, STATE, { touched = { "tests/a.lua" } }) ~= nil)

    -- Count a Rust file that changes a test, once when its path is a test path too
    local rust = land.missing_test_review({}, STATE, { touched = {}, rust_tests = { "src/x.rs" } })
    ok(rust:find("src/x.rs", 1, true), rust)
    local both = { touched = { "tests/a.rs" }, rust_tests = { "tests/a.rs" } }
    local line = land.missing_test_review({}, STATE, both)
    ok(line:find("tests/a.rs, and no test review", 1, true), line)

    -- Meet the rule with a test review
    eq(land.missing_test_review({ reviewed("test", COMMIT) }, STATE, both), nil)
end)

test("rust_test_files names the files whose test code a patch changes", function()
    -- Build a patch from per-file diffs with the whole file as context
    local function patch(path, lines)
        return table.concat({
            "diff --git a/" .. path .. " b/" .. path,
            "index 1..2 100644",
            "--- a/" .. path,
            "+++ b/" .. path,
            "@@ -1,9 +1,9 @@",
            table.concat(lines, "\n"),
            "",
        }, "\n")
    end
    local module = { " fn a() {}", " #[cfg(test)]", " mod tests {", "-    one", "+    two", " }" }
    local before = { "-fn a() {}", "+fn a() { 1; }", " #[cfg(test)]", " mod tests {", " }" }
    local attribute = { " fn a() {}", "+#[test]", "+fn t() {}" }
    local marker = { " fn a() {}", "+#[cfg(test)]", "+mod tests {}" }
    local text = { "+#[test]" }

    -- Count a change after the marker, the marker itself and a test attribute
    eq(land.rust_test_files(patch("src/a.rs", module)), { "src/a.rs" })
    eq(land.rust_test_files(patch("src/a.rs", attribute)), { "src/a.rs" })
    eq(land.rust_test_files(patch("src/a.rs", marker)), { "src/a.rs" })

    -- Skip a change before the marker, a file that is not Rust and an empty patch
    eq(land.rust_test_files(patch("src/a.rs", before)), {})
    eq(land.rust_test_files(patch("notes.txt", text)), {})
    eq(land.rust_test_files(""), {})

    -- Keep each file's marker to itself and sort the result
    local both = patch("src/z.rs", module) .. patch("src/b.rs", before) .. patch("src/c.rs", module)
    eq(land.rust_test_files(both), { "src/c.rs", "src/z.rs" })
end)

local function judged(kind, commit, opts)
    return {
        body = review.record(
            kind,
            opts.by,
            { commit = commit, change = "chg" },
            opts.verdict,
            opts.of
        ),
    }
end

test("refused_reviews names the reviewer whose latest verdict is minor or needs-work", function()
    -- Refuse nothing for a clean or verdictless review
    local clean = judged("code", COMMIT, { by = "r1", verdict = review.Verdict.CLEAN })
    eq(land.refused_reviews({ clean }, STATE), {})
    eq(land.refused_reviews({ reviewed("code", COMMIT) }, STATE), {})

    -- Name the kind and the verdict of a minor review
    local minor = judged("style", COMMIT, { by = "r2", verdict = review.Verdict.MINOR })
    local minor_refused = land.refused_reviews({ minor }, STATE)
    eq(#minor_refused, 1)
    ok(minor_refused[1]:find("style review by r2", 1, true), minor_refused[1])
    ok(minor_refused[1]:find("says minor", 1, true), minor_refused[1])

    -- Name the kind a minor recheck covers, and accept a clean recheck after it
    local minor_recheck =
        judged("recheck", COMMIT, { by = "r5", verdict = review.Verdict.MINOR, of = "style" })
    local recheck_refused = land.refused_reviews({ minor_recheck }, STATE)
    eq(#recheck_refused, 1)
    ok(recheck_refused[1]:find("recheck review of style by r5", 1, true))
    ok(recheck_refused[1]:find("says minor", 1, true), recheck_refused[1])
    local lifted =
        judged("recheck", COMMIT, { by = "r5", verdict = review.Verdict.CLEAN, of = "style" })
    eq(land.refused_reviews({ minor_recheck, lifted }, STATE), {})

    -- Name the reviewer of a style review that needs work
    local style_needs = judged("style", COMMIT, { by = "r2", verdict = review.Verdict.NEEDS_WORK })
    local refused = land.refused_reviews({ style_needs }, STATE)
    eq(#refused, 1)
    ok(refused[1]:find("style review by r2", 1, true), refused[1])
    ok(refused[1]:find("needs-work", 1, true), refused[1])

    -- Name the reviewer of a recheck that needs work
    local recheck =
        judged("recheck", COMMIT, { by = "r3", verdict = review.Verdict.NEEDS_WORK, of = "code" })
    refused = land.refused_reviews({ recheck }, STATE)
    ok(refused[1]:find("recheck review of code by r3", 1, true), refused[1])

    -- Let a later clean review lift an earlier refusal
    local code_needs = judged("code", COMMIT, { by = "r1", verdict = review.Verdict.NEEDS_WORK })
    local code_clean = judged("code", COMMIT, { by = "r4", verdict = review.Verdict.CLEAN })
    eq(land.refused_reviews({ code_needs, code_clean }, STATE), {})

    -- Ignore a refusal recorded at another commit
    local other = judged("code", OTHER, { by = "r1", verdict = review.Verdict.NEEDS_WORK })
    eq(land.refused_reviews({ other }, STATE), {})
end)

test("a card with no test review asks nothing of the test kind", function()
    local both = { reviewed("code", COMMIT), reviewed("style", COMMIT) }
    eq(land.missing_reviews(both, STATE), {})
    eq(land.refused_reviews(both, STATE), {})
end)

test("a minor test review refuses land and names the kind", function()
    local minor = judged("test", COMMIT, { by = "t1", verdict = review.Verdict.MINOR })
    local refused = land.refused_reviews({ minor }, STATE)
    eq(#refused, 1)
    ok(refused[1]:find("test review by t1", 1, true), refused[1])
    ok(refused[1]:find("says minor", 1, true), refused[1])
end)

test("a clean test recheck lifts a minor test recheck", function()
    local recheck =
        judged("recheck", COMMIT, { by = "t2", verdict = review.Verdict.MINOR, of = "test" })
    local refused = land.refused_reviews({ recheck }, STATE)
    eq(#refused, 1)
    ok(refused[1]:find("recheck review of test by t2", 1, true), refused[1])
    local lifted =
        judged("recheck", COMMIT, { by = "t2", verdict = review.Verdict.CLEAN, of = "test" })
    eq(land.refused_reviews({ recheck, lifted }, STATE), {})
end)

test("a test review of an earlier commit needs a test recheck", function()
    local old = {
        reviewed("code", COMMIT),
        reviewed("style", COMMIT),
        reviewed("test", OTHER),
    }
    local missing = land.missing_reviews(old, STATE)
    eq(#missing, 1)
    ok(missing[1]:find("The test review is of an earlier commit", 1, true), missing[1])
    ok(missing[1]:find("--kind recheck --of test", 1, true), missing[1])
    old[#old + 1] = reviewed("recheck", COMMIT, "test")
    eq(land.missing_reviews(old, STATE), {})
end)

test("the project recheck rule asks for the code and style kinds only", function()
    local missing = land.required_rechecks({}, STATE)
    eq(#missing, 2)
    ok(missing[1]:find("--of code", 1, true), missing[1])
    ok(missing[2]:find("--of style", 1, true), missing[2])
    for _, line in ipairs(missing) do
        ok(not line:find("--of test", 1, true), line)
    end
end)

test("a review of an earlier commit needs a recheck at the landing commit", function()
    -- Want a recheck for reviews of an earlier commit
    local old = { reviewed("code", OTHER), reviewed("style", OTHER) }
    local missing = land.missing_reviews(old, STATE)
    eq(#missing, 2)
    ok(missing[1]:find("earlier commit", 1, true), missing[1])

    -- Ignore a recheck made at that earlier commit
    old[#old + 1] = reviewed("recheck", OTHER, "code")
    eq(#land.missing_reviews(old, STATE), 2)

    -- Accept rechecks made at the landing commit
    old[#old + 1] = reviewed("recheck", COMMIT, "code")
    old[#old + 1] = reviewed("recheck", COMMIT, "style")
    eq(land.missing_reviews(old, STATE), {})
end)

test("missing_reviews counts a recheck only for the kind it names", function()
    -- Count a recheck for the kind it names and still want the other
    local old = { reviewed("code", OTHER), reviewed("style", OTHER) }
    old[#old + 1] = reviewed("recheck", COMMIT, "code")
    local missing = land.missing_reviews(old, STATE)
    eq(#missing, 1)
    ok(missing[1]:find("The style review is of an earlier commit", 1, true), missing[1])
    ok(missing[1]:find("--kind recheck --of style", 1, true), missing[1])

    -- Count a recheck without a kind toward neither
    local bare = { reviewed("code", OTHER), reviewed("style", OTHER), reviewed("recheck", COMMIT) }
    eq(#land.missing_reviews(bare, STATE), 2)

    -- Refuse on a recheck of one kind that needs work
    local lifted = {
        judged("recheck", COMMIT, { by = "r", verdict = review.Verdict.NEEDS_WORK, of = "style" }),
    }
    lifted[#lifted + 1] =
        judged("recheck", COMMIT, { by = "r", verdict = review.Verdict.CLEAN, of = "code" })
    local refused = land.refused_reviews(lifted, STATE)
    eq(#refused, 1)
    ok(refused[1]:find("recheck review of style by r", 1, true), refused[1])
end)

local function on_credential(who, comment)
    comment.who = who
    return comment
end

local function claimed_by(who, name)
    return { who = who, body = "dev-claim: by=" .. name }
end

local function with_reviewer_token(set, run)
    with_standing_token("reviewer_token", set, run)
end

local function ticked(by, outcome)
    return { body = "dev-tick: by=" .. by .. " outcome=" .. outcome }
end

test("land refuses a review recorded on the claimant's credential", function()
    -- Record a claim and a review on the claimant's own credential
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("code", COMMIT)),
    }

    -- Find the review that shares the claimant's credential
    eq(
        land.shared_credentials(comments, STATE),
        { { kind = "code", by = "r", claimant = "dotfiles/implementer/c1" } }
    )

    -- Turn the shared review into a landing problem once a reviewer token is set
    with_reviewer_token(true, function()
        local problems = wiring.credential_problems(comments, STATE)
        eq(#problems, 1)
        eq(
            problems[1],
            "The code review by r was recorded on the credential of dotfiles/implementer/c1, "
                .. "which claimed the card. Record a new code review from a reviewer credential, "
                .. "which a reviewer holds only when its agent name has the form "
                .. string.format(
                    "PROJECT/SEAT-reviewer/CARD (for example PROJECT/%s-reviewer/CARD).",
                    "code"
                )
        )
    end)
end)

test("the credential refusal names the kind to record again", function()
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("style", COMMIT)),
    }
    with_reviewer_token(true, function()
        local problems = wiring.credential_problems(comments, STATE)
        eq(#problems, 1)
        ok(problems[1]:find("Record a new style review", 1, true), problems[1])
        ok(problems[1]:find("for example PROJECT/style-", 1, true), problems[1])
    end)
end)

test("land accepts a review recorded on another credential", function()
    -- Record a claim and a review on a credential other than the claimant's
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("reviewer-token", reviewed("code", COMMIT)),
        reviewed("style", COMMIT),
    }

    -- Find no review that shares the claimant's credential
    eq(land.shared_credentials(comments, STATE), {})

    -- Raise no landing problem once a reviewer token is set
    with_reviewer_token(true, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("an older shared review clears once a fresh review lands on another credential", function()
    -- Record a shared review and then a fresh one on another credential
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("code", COMMIT)),
        on_credential("reviewer-token", reviewed("code", COMMIT)),
        reviewed("style", COMMIT),
    }

    -- Find no review that still shares the claimant's credential
    eq(land.shared_credentials(comments, STATE), {})

    -- Raise no landing problem once a reviewer token is set
    with_reviewer_token(true, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("a newer review under another name clears a shared one", function()
    -- Record a shared review and a newer one under another name and credential
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential(
            "runner-token",
            judged("code", COMMIT, { by = "old", verdict = review.Verdict.CLEAN })
        ),
        on_credential(
            "reviewer-token",
            judged("code", COMMIT, { by = "new", verdict = review.Verdict.CLEAN })
        ),
        reviewed("style", COMMIT),
    }

    -- Find no review that still shares the claimant's credential
    eq(land.shared_credentials(comments, STATE), {})

    -- Raise no landing problem once a reviewer token is set
    with_reviewer_token(true, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("land refuses when the newest review shares the claimant credential", function()
    -- Record an own-credential review newer than the other credential's one
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("reviewer-token", reviewed("code", COMMIT)),
        on_credential("runner-token", reviewed("code", COMMIT)),
        reviewed("style", COMMIT),
    }

    -- Find the newest review sharing the claimant's credential
    eq(
        land.shared_credentials(comments, STATE),
        { { kind = "code", by = "r", claimant = "dotfiles/implementer/c1" } }
    )

    -- Turn it into a landing problem once a reviewer token is set
    with_reviewer_token(true, function()
        eq(#wiring.credential_problems(comments, STATE), 1)
    end)
end)

test("a fresh recheck of one kind does not clear a shared recheck of the other", function()
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("recheck", COMMIT, "style")),
        on_credential("reviewer-token", reviewed("recheck", COMMIT, "code")),
    }
    eq(
        land.shared_credentials(comments, STATE),
        { { kind = "recheck", by = "r", claimant = "dotfiles/implementer/c1" } }
    )
end)

test("land refuses a review on the claimant's token renamed after the claim", function()
    -- Post the claim and the review from one token id under two names
    local claim = claimed_by("old-name", "dotfiles/implementer/c1")
    claim.token_id = "tok-runner"
    local posted = on_credential("new-name", reviewed("code", COMMIT))
    posted.token_id = "tok-runner"

    -- Find the review on the claimant's token despite the new name
    eq(
        land.shared_credentials({ claim, posted }, STATE),
        { { kind = "code", by = "r", claimant = "dotfiles/implementer/c1" } }
    )
end)

test("land accepts a review on another token that took the claimant's old name", function()
    -- Post the review under the claimant's old name from a different token id
    local claim = claimed_by("old-name", "dotfiles/implementer/c1")
    claim.token_id = "tok-runner"
    local posted = on_credential("old-name", reviewed("code", COMMIT))
    posted.token_id = "tok-reviewer"

    -- Find no review on the claimant's token
    eq(land.shared_credentials({ claim, posted }, STATE), {})
end)

test("land matches a shared credential by token alone, never by agent name", function()
    -- Post the review from another token that carries the claimant's agent name
    local claim = claimed_by("old-name", "dotfiles/implementer/c1")
    claim.token_id = "tok-runner"
    claim.agent = "dotfiles/implementer/c1"
    local posted = on_credential("new-name", reviewed("code", COMMIT))
    posted.token_id = "tok-reviewer"
    posted.agent = "dotfiles/implementer/c1"

    -- Find no review on the claimant's token
    eq(land.shared_credentials({ claim, posted }, STATE), {})
end)

test("land skips the credential check when no reviewer token is set", function()
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("code", COMMIT)),
    }
    with_reviewer_token(false, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("land refuses a tick recorded on the claimant's credential", function()
    -- Record a claim and a tick on the claimant's own credential
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", ticked("dotfiles/verifier/c1", 1)),
    }

    -- Find the tick that shares the claimant's credential
    eq(land.shared_credentials(comments, STATE), {
        {
            kind = land.TICK_KIND,
            by = "dotfiles/verifier/c1",
            claimant = "dotfiles/implementer/c1",
            outcome = "1",
        },
    })

    -- Turn it into a landing problem once only a verifier token is set
    with_standing_token("verifier_token", true, function()
        local problems = wiring.credential_problems(comments, STATE)
        eq(#problems, 1)
        ok(problems[1]:find("The tick of outcome 1 by dotfiles/verifier/c1", 1, true), problems[1])
        ok(problems[1]:find("credential of dotfiles/implementer/c1", 1, true), problems[1])
        ok(problems[1]:find("Tick the outcome again from a verifier", 1, true), problems[1])
    end)

    -- Skip the check with neither standing token set
    with_standing_token("verifier_token", false, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("a tick on another credential passes", function()
    -- Record a tick on a credential other than the claimant's
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("verifier-token", ticked("dotfiles/verifier/c1", 1)),
    }

    -- Find no tick that shares the claimant's credential
    eq(land.shared_credentials(comments, STATE), {})
    with_standing_token("verifier_token", true, function()
        eq(wiring.credential_problems(comments, STATE), {})
    end)
end)

test("a tick on another credential clears an older tick of the same outcome", function()
    -- Tick outcomes 1 and 2 on the claimant's token, then outcome 1 again on a verifier token
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", ticked("old-ticker", 1)),
        on_credential("runner-token", ticked("kept-ticker", 2)),
        on_credential("verifier-token", ticked("new-ticker", 1)),
    }

    -- Find only the tick of outcome 2
    eq(land.shared_credentials(comments, STATE), {
        {
            kind = land.TICK_KIND,
            by = "kept-ticker",
            claimant = "dotfiles/implementer/c1",
            outcome = "2",
        },
    })
end)

test("a review on the claimant credential is still refused beside a clean tick", function()
    local comments = {
        claimed_by("runner-token", "dotfiles/implementer/c1"),
        on_credential("runner-token", reviewed("code", COMMIT)),
        on_credential("verifier-token", ticked("dotfiles/verifier/c1", 1)),
    }
    with_reviewer_token(true, function()
        local problems = wiring.credential_problems(comments, STATE)
        eq(#problems, 1)
        ok(problems[1]:find("The code review by r", 1, true), problems[1])
    end)
end)

local RECHECK_CODE = review.seat(review.Kind.RECHECK, review.Kind.CODE)
local RECHECK_STYLE = review.seat(review.Kind.RECHECK, review.Kind.STYLE)
local RECHECK_TEST = review.seat(review.Kind.RECHECK, review.Kind.TEST)

local function seat(name, verdict, revision, holder)
    return {
        name = name,
        role = "reviewer",
        verdict = verdict,
        revision = revision,
        holder = holder,
    }
end

local function with_seats(seats)
    return {
        seats = function()
            return seats
        end,
    }
end

local function seat_opts(carried, comments)
    return { carried = carried, comments = comments or {} }
end

test("a waived card skips the code and style seats and keeps the test seats", function()
    local seats = {
        seat(review.Kind.CODE, nil, nil, "r"),
        seat(review.Kind.STYLE, nil, nil, "r"),
        seat(review.Kind.RECHECK, nil, nil, "r"),
        seat(RECHECK_CODE, nil, nil, "r"),
        seat(RECHECK_STYLE, nil, nil, "r"),
        seat(review.Kind.TEST, nil, nil, "r"),
        seat(RECHECK_TEST, nil, nil, "r"),
    }
    local opts = { comments = {}, waived = true }
    eq(land.seats_problem(seats, COMMIT, opts), {
        "The reviewer seat test has not answered.",
        "The reviewer seat recheck-test has not answered.",
    })
    eq(#land.seats_problem(seats, COMMIT, seat_opts()), 7)
end)

local function not_approved(name, revision)
    return "The reviewer seat "
        .. name
        .. " approved commit "
        .. land.short(revision)
        .. ", not the commit "
        .. land.short(COMMIT)
        .. " that would land."
end

test("a held recheck-test seat passes on a waived card whose test seat approved", function()
    local function with_test(revision)
        return {
            seat(review.Kind.CODE, nil, nil, "r"),
            seat(review.Kind.STYLE, review.SeatVerdict.CHANGES_NEEDED, OTHER, "r"),
            seat(RECHECK_CODE, nil, nil, "r"),
            seat(review.Kind.TEST, review.SeatVerdict.APPROVED, revision),
            seat(RECHECK_TEST, nil, nil, "r"),
        }
    end

    -- Pass when the test seat approved the landing commit or the carried one
    eq(land.seats_problem(with_test(COMMIT), COMMIT, { comments = {}, waived = true }), {})
    eq(
        land.seats_problem(
            with_test(OTHER),
            COMMIT,
            { comments = {}, waived = true, carried = OTHER }
        ),
        {}
    )
end)

test("a held recheck-test seat still refuses on a waived card without a test approval", function()
    -- Waive the code and style seats and name the refusal every case expects
    local waived = { comments = {}, waived = true }
    local not_answered = "The reviewer seat recheck-test has not answered."

    -- Refuse when the test seat is absent or open
    eq(land.seats_problem({ seat(RECHECK_TEST, nil, nil, "r") }, COMMIT, waived), { not_answered })
    eq(
        land.seats_problem(
            { seat(review.Kind.TEST), seat(RECHECK_TEST, nil, nil, "r") },
            COMMIT,
            waived
        ),
        { not_answered }
    )

    -- Refuse when the test seat holds no verdict
    eq(
        land.seats_problem(
            { seat(review.Kind.TEST, nil, nil, "r"), seat(RECHECK_TEST, nil, nil, "r") },
            COMMIT,
            waived
        ),
        { "The reviewer seat test has not answered.", not_answered }
    )

    -- Refuse when the test seat asks for changes
    local asks = seat(review.Kind.TEST, review.SeatVerdict.CHANGES_NEEDED, COMMIT, "r")
    eq(land.seats_problem({ asks, seat(RECHECK_TEST, nil, nil, "r") }, COMMIT, waived), {
        "The reviewer seat test asks for changes.",
        not_answered,
    })

    -- Refuse when the test seat approved another commit
    local other = seat(review.Kind.TEST, review.SeatVerdict.APPROVED, OTHER)
    eq(land.seats_problem({ other, seat(RECHECK_TEST, nil, nil, "r") }, COMMIT, waived), {
        not_approved(review.Kind.TEST, OTHER),
        not_answered,
    })
end)

test("a recheck-test seat that asks for changes refuses on a waived card", function()
    local seats = {
        seat(review.Kind.TEST, review.SeatVerdict.APPROVED, COMMIT),
        seat(RECHECK_TEST, review.SeatVerdict.CHANGES_NEEDED, COMMIT, "r"),
    }
    eq(land.seats_problem(seats, COMMIT, { comments = {}, waived = true }), {
        "The reviewer seat recheck-test asks for changes.",
    })
end)

test("a held recheck-test seat refuses without a waiver while code or style is open", function()
    -- Approve the test, code and style seats and hold the recheck-test seat
    local not_answered = "The reviewer seat recheck-test has not answered."
    local approved = seat(review.Kind.TEST, review.SeatVerdict.APPROVED, COMMIT)
    local held = seat(RECHECK_TEST, nil, nil, "r")
    local style = seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, COMMIT)
    local code = seat(review.Kind.CODE, review.SeatVerdict.APPROVED, COMMIT)

    -- Refuse while the code seat is open
    eq(land.seats_problem({ seat(review.Kind.CODE), style, approved, held }, COMMIT, seat_opts()), {
        not_answered,
    })

    -- Refuse while the style seat is held with no verdict
    local waiting = seat(review.Kind.STYLE, nil, nil, "r")
    eq(land.seats_problem({ code, waiting, approved, held }, COMMIT, seat_opts()), {
        "The reviewer seat style has not answered.",
        not_answered,
    })
end)

test("a seat that is still waiting refuses land", function()
    local problems = land.seats_problem({ seat("code", nil, nil, "r") }, COMMIT, seat_opts())
    eq(problems, { "The reviewer seat code has not answered." })
    local style = with_seats({ seat("style", nil, nil, "r") })
    eq(wiring.seat_problems(style, { id = "c" }, STATE, seat_opts()), {
        "The reviewer seat style has not answered.",
    })
end)

test("an open seat asks nothing", function()
    local open = with_seats({ seat("code") })
    eq(land.seats_problem({ seat("code") }, COMMIT, seat_opts()), {})
    eq(wiring.seat_problems(open, { id = "c" }, STATE, seat_opts()), {})
end)

test("a working seat has not answered", function()
    local problems = land.seats_problem({ seat("code", nil, nil, "r") }, COMMIT, seat_opts())
    eq(problems, { "The reviewer seat code has not answered." })
end)

test("a reasked seat has not answered", function()
    local reasked = seat("code", nil, OTHER, "r")
    eq(
        land.seats_problem({ reasked }, COMMIT, seat_opts(OTHER)),
        { "The reviewer seat code has not answered." }
    )
    eq(
        wiring.seat_problems(with_seats({ reasked }), { id = "c" }, STATE, seat_opts(OTHER)),
        { "The reviewer seat code has not answered." }
    )
end)

test("a seat that asks for changes refuses land", function()
    local problems = land.seats_problem(
        { seat("code", review.SeatVerdict.CHANGES_NEEDED, COMMIT) },
        COMMIT,
        seat_opts()
    )
    eq(problems, { "The reviewer seat code asks for changes." })
end)

test("land refuses an approval of an older revision", function()
    local problems = land.seats_problem(
        { seat("code", review.SeatVerdict.APPROVED, OTHER) },
        COMMIT,
        seat_opts()
    )
    eq(problems, {
        "The reviewer seat code approved commit "
            .. land.short(OTHER)
            .. ", not the commit "
            .. land.short(COMMIT)
            .. " that would land.",
    })
    eq(#land.seats_problem({ seat("code", review.SeatVerdict.APPROVED) }, COMMIT, seat_opts()), 1)
end)

test("land lands when every seat approved the revision", function()
    -- Seat a reviewer that approved the commit and one that approved the carried one
    local seats = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", review.SeatVerdict.APPROVED, OTHER),
        seat(RECHECK_CODE),
        seat(RECHECK_STYLE),
    }

    -- Find no problem when the land module reads the seats
    eq(land.seats_problem(seats, COMMIT, seat_opts(OTHER)), {})

    -- Find no problem when the wiring reads the seats
    eq(wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts(OTHER)), {})
end)

test("land lands a held recheck seat that has nothing to recheck", function()
    -- Hold every recheck seat with no verdict while code and style approved the commit
    local seats = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", review.SeatVerdict.APPROVED, OTHER),
        seat(review.Kind.RECHECK, nil, nil, "r"),
        seat(RECHECK_CODE, nil, nil, "r"),
        seat(RECHECK_STYLE, nil, nil, "r"),
    }
    eq(land.seats_problem(seats, COMMIT, seat_opts(OTHER)), {})

    -- Keep a held recheck seat of a kind whose own seat approved nothing
    local test_seats = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", review.SeatVerdict.APPROVED, COMMIT),
        seat(RECHECK_TEST, nil, nil, "r"),
    }
    eq(land.seats_problem(test_seats, COMMIT, seat_opts()), {
        "The reviewer seat recheck-test has not answered.",
    })
end)

test("a held recheck seat still refuses while a code or style seat is not approved", function()
    -- Refuse when the style seat approved another commit and the card was not carried
    local stale = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", review.SeatVerdict.APPROVED, OTHER),
        seat(RECHECK_STYLE, nil, nil, "r"),
    }
    eq(land.seats_problem(stale, COMMIT, seat_opts()), {
        "The reviewer seat style approved commit "
            .. land.short(OTHER)
            .. ", not the commit "
            .. land.short(COMMIT)
            .. " that would land.",
        "The reviewer seat recheck-style has not answered.",
    })

    -- Refuse when the style seat is still waiting
    local waiting = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", nil, nil, "r"),
        seat(RECHECK_CODE, nil, nil, "r"),
    }
    eq(land.seats_problem(waiting, COMMIT, seat_opts()), {
        "The reviewer seat style has not answered.",
        "The reviewer seat recheck-code has not answered.",
    })
end)

test("a recheck seat that asks for changes refuses land beside approved seats", function()
    local seats = {
        seat("code", review.SeatVerdict.APPROVED, COMMIT),
        seat("style", review.SeatVerdict.APPROVED, COMMIT),
        seat(RECHECK_CODE, review.SeatVerdict.CHANGES_NEEDED, COMMIT, "r"),
    }
    eq(land.seats_problem(seats, COMMIT, seat_opts()), {
        "The reviewer seat recheck-code asks for changes.",
    })
    eq(wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts()), {
        "The reviewer seat recheck-code asks for changes.",
    })
end)

test("land asks nothing of a card without seats", function()
    eq(land.seats_problem({}, COMMIT, seat_opts()), {})
    eq(wiring.seat_problems(with_seats({}), { id = "c" }, STATE, seat_opts()), {})
    eq(wiring.seat_problems({}, { id = "c" }, STATE, seat_opts()), {})
end)

test("land names a failed seat read", function()
    local backend = {
        seats = function()
            return nil, "pomb answered 500"
        end,
    }
    eq(wiring.seat_problems(backend, { id = "c" }, STATE, seat_opts()), {
        "The card's seats could not be read: pomb answered 500",
    })
end)

local function rechecked_as(of, commit, verdict)
    return {
        body = review.record(
            review.Kind.RECHECK,
            "r",
            { commit = commit, change = "chg" },
            verdict,
            of
        ),
    }
end

test("required_rechecks wants a clean recheck of each kind at the commit", function()
    -- Name both kinds and the command when no recheck exists
    local none =
        land.required_rechecks({ reviewed("code", COMMIT), reviewed("style", COMMIT) }, STATE)
    eq(#none, 2)
    ok(none[1]:find("--kind recheck --of code --rev @", 1, true), none[1])
    ok(none[2]:find("--kind recheck --of style --rev @", 1, true), none[2])

    -- Want nothing once each kind has a clean recheck here
    eq(
        land.required_rechecks({
            rechecked_as("code", COMMIT, review.Verdict.CLEAN),
            rechecked_as("style", COMMIT, review.Verdict.CLEAN),
        }, STATE),
        {}
    )

    -- Name the kind whose newest recheck is minor, and let a later clean one lift it
    local minor = {
        rechecked_as("code", COMMIT, review.Verdict.CLEAN),
        rechecked_as("style", COMMIT, review.Verdict.MINOR),
    }
    local minor_missing = land.required_rechecks(minor, STATE)
    eq(#minor_missing, 1)
    ok(minor_missing[1]:find("--of style", 1, true), minor_missing[1])
    minor[#minor + 1] = rechecked_as("style", COMMIT, review.Verdict.CLEAN)
    eq(land.required_rechecks(minor, STATE), {})

    -- Name the kind whose recheck needs work
    local partial = land.required_rechecks({
        rechecked_as("code", COMMIT, review.Verdict.CLEAN),
        rechecked_as("style", COMMIT, "needs-work"),
    }, STATE)
    eq(#partial, 1)
    ok(partial[1]:find("--of style", 1, true), partial[1])

    -- Ignore a recheck at another commit when no root can prove the patch matches
    eq(#land.required_rechecks({ rechecked_as("code", OTHER, "clean") }, STATE), 2)
end)

test("a recheck of each kind covers the seats that answered an older commit", function()
    -- Seat reviewers that answered at an older commit
    local seats = {
        seat(review.Kind.CODE, review.SeatVerdict.APPROVED, OTHER),
        seat(review.Kind.STYLE, review.SeatVerdict.CHANGES_NEEDED, OTHER),
    }

    -- Recheck both kinds at the landing commit
    local comments = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN),
    }

    -- Find the rechecks cover both seats
    eq(land.seats_problem(seats, COMMIT, seat_opts(nil, comments)), {})
end)

test("a clean test recheck covers a stale test seat and a stale recheck-test seat", function()
    local stale = {
        seat(review.Kind.TEST, review.SeatVerdict.APPROVED, OTHER),
        seat(
            review.seat(review.Kind.RECHECK, review.Kind.TEST),
            review.SeatVerdict.APPROVED,
            OTHER
        ),
    }
    local problems = land.seats_problem(stale, COMMIT, seat_opts())
    eq(#problems, 2)
    ok(problems[1]:find("reviewer seat test approved commit", 1, true), problems[1])
    ok(problems[2]:find("reviewer seat recheck-test approved commit", 1, true), problems[2])
    local comments = { rechecked_as(review.Kind.TEST, COMMIT, review.Verdict.CLEAN) }
    eq(land.seats_problem(stale, COMMIT, seat_opts(nil, comments)), {})
end)

test("land takes the newest recheck of a kind", function()
    -- Seat a reviewer that answered at an older commit
    local seats = { seat(review.Kind.CODE, review.SeatVerdict.APPROVED, OTHER) }

    -- Recheck the kind clean and then needing work
    local comments = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.NEEDS_WORK),
    }

    -- Find the seat stale because the newest recheck wins
    eq(land.seats_problem(seats, COMMIT, seat_opts(nil, comments)), {
        "The reviewer seat code approved commit "
            .. land.short(OTHER)
            .. ", not the commit "
            .. land.short(COMMIT)
            .. " that would land.",
    })
end)

test("a recheck meets a seat only when it is clean, of its kind and at the commit", function()
    -- Seat an approval at an older commit and word the stale problem
    local approved = seat(review.Kind.CODE, review.SeatVerdict.APPROVED, OTHER)
    local stale = "The reviewer seat code approved commit "
        .. land.short(OTHER)
        .. ", not the commit "
        .. land.short(COMMIT)
        .. " that would land."

    -- Refuse a recheck that needs work
    eq(
        land.seats_problem(
            { approved },
            COMMIT,
            seat_opts(nil, { rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.NEEDS_WORK) })
        ),
        { stale }
    )

    -- Refuse a recheck of another kind
    eq(
        land.seats_problem(
            { approved },
            COMMIT,
            seat_opts(nil, { rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN) })
        ),
        { stale }
    )

    -- Refuse a recheck made at the older commit
    eq(
        land.seats_problem(
            { approved },
            COMMIT,
            seat_opts(nil, { rechecked_as(review.Kind.CODE, OTHER, review.Verdict.CLEAN) })
        ),
        { stale }
    )

    -- Meet a changes-requested seat at the commit by a clean recheck of its kind
    eq(
        land.seats_problem(
            { seat(review.Kind.CODE, review.SeatVerdict.CHANGES_NEEDED, COMMIT) },
            COMMIT,
            seat_opts(nil, { rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN) })
        ),
        {}
    )
end)

test("land lands on a recheck of a stale seat", function()
    -- Seat approvals at an older commit beside an idle recheck seat
    local seats = {
        seat(review.Kind.CODE, review.SeatVerdict.APPROVED, OTHER),
        seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, OTHER),
        seat(RECHECK_CODE),
        seat(RECHECK_STYLE),
    }

    -- Recheck both kinds clean at the landing commit
    local comments = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN),
    }

    -- Land on the rechecks
    eq(wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts(nil, comments)), {})

    -- Refuse both stale seats without them
    eq(#wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts()), 2)
end)

test("a clean recheck of a kind meets that kind's stale recheck seat", function()
    -- Seat stale recheck reviewers of each kind and the rechecks that may meet them
    local stale = seat(RECHECK_CODE, review.SeatVerdict.APPROVED, OTHER)
    local changes = seat(RECHECK_CODE, review.SeatVerdict.CHANGES_NEEDED, OTHER)
    local clean = { rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN) }
    local minor = { rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.MINOR) }

    -- Accept a clean recheck of the kind at the landing commit and refuse a minor one
    eq(land.seats_problem({ stale }, COMMIT, seat_opts(nil, clean)), {})
    local minor_problems = land.seats_problem({ stale }, COMMIT, seat_opts(nil, minor))
    eq(#minor_problems, 1)
    ok(minor_problems[1]:find("seat recheck-code", 1, true), minor_problems[1])

    -- Let a later clean recheck of the kind lift the minor one
    local lifted = { minor[1], clean[1] }
    eq(land.seats_problem({ stale }, COMMIT, seat_opts(nil, lifted)), {})
    eq(land.seats_problem({ changes }, COMMIT, seat_opts(nil, clean)), {})

    -- Meet each kind's seat from its own recheck
    local both = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN),
    }
    local seats = { stale, seat(RECHECK_STYLE, review.SeatVerdict.APPROVED, OTHER) }
    eq(land.seats_problem(seats, COMMIT, seat_opts(nil, both)), {})

    -- Keep a met code seat when the style recheck needs work
    local style_refused = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.NEEDS_WORK),
    }
    eq(#land.seats_problem(seats, COMMIT, seat_opts(nil, style_refused)), 1)

    -- Refuse a seat whose own kind has no recheck, or a recheck of the other kind only
    local only_style = { rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN) }
    eq(#land.seats_problem({ stale }, COMMIT, seat_opts(nil, only_style)), 1)
    eq(#land.seats_problem(seats, COMMIT, seat_opts(nil, clean)), 1)

    -- Refuse a recheck that needs work and a missing recheck
    local refused = { rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.NEEDS_WORK) }
    eq(#land.seats_problem({ stale }, COMMIT, seat_opts(nil, refused)), 1)
    eq(#land.seats_problem({ stale }, COMMIT, seat_opts(nil, {})), 1)

    -- Refuse a recheck made at the older commit
    local older = { rechecked_as(review.Kind.CODE, OTHER, review.Verdict.CLEAN) }
    eq(#land.seats_problem({ stale }, COMMIT, seat_opts(nil, older)), 1)
end)

test("a legacy recheck seat is met by clean rechecks of every kind", function()
    -- Seat the single recheck seat a board made before the per-kind seats copies
    local legacy = { seat(review.Kind.RECHECK, review.SeatVerdict.APPROVED, OTHER) }
    local both = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN),
    }

    -- Land on a clean recheck of each kind
    eq(land.seats_problem(legacy, COMMIT, seat_opts(nil, both)), {})

    -- Refuse a minor recheck, a needs-work recheck, a missing kind and no recheck
    local minor = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.MINOR),
    }
    local legacy_minor = land.seats_problem(legacy, COMMIT, seat_opts(nil, minor))
    eq(#legacy_minor, 1)
    ok(legacy_minor[1]:find("seat recheck", 1, true), legacy_minor[1])
    local refused = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.NEEDS_WORK),
    }
    eq(#land.seats_problem(legacy, COMMIT, seat_opts(nil, refused)), 1)
    eq(#land.seats_problem(legacy, COMMIT, seat_opts(nil, { both[1] })), 1)
    eq(#land.seats_problem(legacy, COMMIT, seat_opts(nil, {})), 1)
end)

test("a clean recheck at the landing commit meets a stale changes requested seat", function()
    -- Seat stale reviewers, one of which asked for changes
    local seats = {
        seat(review.Kind.CODE, review.SeatVerdict.APPROVED, OTHER),
        seat(review.Kind.STYLE, review.SeatVerdict.CHANGES_NEEDED, OTHER),
        seat(RECHECK_CODE, review.SeatVerdict.APPROVED, OTHER),
    }

    -- Accept clean rechecks of both kinds at the landing commit
    local comments = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.CLEAN),
    }
    eq(wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts(nil, comments)), {})

    -- Refuse the seats when one recheck needs work
    local bad = {
        rechecked_as(review.Kind.CODE, COMMIT, review.Verdict.CLEAN),
        rechecked_as(review.Kind.STYLE, COMMIT, review.Verdict.NEEDS_WORK),
    }
    eq(#wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts(nil, bad)), 1)
end)

test("a recheck reviewer recheck meets a seat the code reviewer held", function()
    -- Seat a recheck reviewer that approved an older commit
    local seats = {
        seat(review.Kind.CODE, review.SeatVerdict.APPROVED, COMMIT),
        seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, COMMIT),
        seat(RECHECK_CODE, review.SeatVerdict.APPROVED, OTHER),
    }

    -- Recheck the code kind clean at the landing commit
    local comments = {
        {
            body = review.record(
                review.Kind.RECHECK,
                "dotfiles/recheck-examiner/c1",
                { commit = COMMIT, change = "chg" },
                review.Verdict.CLEAN,
                review.Kind.CODE
            ),
            who = "reviewer-token",
        },
    }

    -- Accept the seat with the recheck
    eq(wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts(nil, comments)), {})

    -- Refuse the seat without it
    eq(#wiring.seat_problems(with_seats(seats), { id = "c" }, STATE, seat_opts()), 1)
end)

test("checks_problem counts only the newest passing run at the commit", function()
    -- Accept a passing run of every row
    local rows = { "dev lint", "dev test" }
    local pass = checked(COMMIT, check.Mode.RUN, { "pass - dev lint", "pass - dev test" })
    eq(land.checks_problem({ pass }, STATE, rows), nil)

    -- Refuse a card without rows or without a run at this commit
    ok(land.checks_problem({ pass }, STATE, {}):find("The card has no checks rows", 1, true))
    ok(land.checks_problem({}, STATE, rows):find("No run of `dev board check`", 1, true))
    ok(
        land.checks_problem(
            { checked(OTHER, check.Mode.RUN, { "pass - a", "pass - b" }) },
            STATE,
            rows
        )
            :find("No run of `dev board check`", 1, true)
    )

    -- Refuse a run that expected failure
    local expect = checked(COMMIT, check.Mode.EXPECT_FAIL, { "fail - dev lint", "fail - dev test" })
    ok(land.checks_problem({ expect }, STATE, rows):find("expect-fail", 1, true))

    -- Count only the newest run, so a later failure refuses and a later pass accepts
    local failed = checked(COMMIT, check.Mode.RUN, { "pass - dev lint", "fail - dev test" })
    ok(
        land.checks_problem({ pass, failed }, STATE, rows)
            :find("Row 2, `dev test`, ended with fail.", 1, true)
    )
    eq(land.checks_problem({ failed, pass }, STATE, rows), nil)

    -- Refuse a run whose rows differ in count or command
    ok(land.checks_problem({ pass }, STATE, { "dev lint" }):find("has 2 rows", 1, true))
    ok(
        land.checks_problem({ pass }, STATE, { "dev lint", "dev x" })
            :find("checks rows changed", 1, true)
    )

    -- Refuse a run whose row timed out
    ok(
        land.checks_problem(
            { checked(COMMIT, check.Mode.RUN, { "timeout - dev lint" }) },
            STATE,
            { "dev lint" }
        )
    )
end)

test("checks_problem says a record it cannot read is unreadable, not missing", function()
    -- Name the commit of a record that cannot be read
    local rows = { "dev lint", "dev test" }
    local unreadable =
        { body = checked(COMMIT, check.Mode.RUN, { "pass dev lint", "pass dev test" }).body }
    local problem = land.checks_problem({ unreadable }, STATE, rows)
    ok(problem:find("could not be read", 1, true), problem)
    ok(problem:find(land.short(COMMIT), 1, true), problem)
    ok(problem:find("Run `dev board check` again.", 1, true), problem)
    eq(check.unreadable(unreadable.body), COMMIT)

    -- Call a record of another commit missing rather than unreadable
    local other = checked(OTHER, check.Mode.RUN, { "pass dev lint", "pass dev test" })
    ok(land.checks_problem({ other }, STATE, rows):find("No run of `dev board check`", 1, true))

    -- Let a newer readable run override an older unreadable one only
    local pass = checked(COMMIT, check.Mode.RUN, { "pass - dev lint", "pass - dev test" })
    eq(land.checks_problem({ unreadable, pass }, STATE, rows), nil)
    ok(land.checks_problem({ pass, unreadable }, STATE, rows):find("could not be read", 1, true))

    -- Call readable records and plain notes not unreadable
    eq(check.unreadable(pass.body), nil)
    eq(check.unreadable("a note"), nil)
end)

test("an unreadable expect-fail record never refuses a landing", function()
    -- Record a pass and an unreadable expect-fail run
    local rows = { "dev lint", "dev test" }
    local pass = checked(COMMIT, check.Mode.RUN, { "pass - dev lint", "pass - dev test" })
    local skipped = checked(COMMIT, check.Mode.EXPECT_FAIL, { "fail dev lint", "fail dev test" })
    eq(check.unreadable(skipped.body), COMMIT)
    eq(select(2, check.unreadable(skipped.body)), check.Mode.EXPECT_FAIL)

    -- Land whichever order the pass and the expect-fail record come in
    eq(land.checks_problem({ pass, skipped }, STATE, rows), nil)
    eq(land.checks_problem({ skipped, pass }, STATE, rows), nil)

    -- Still refuse an unreadable run of the ordinary mode
    local unreadable = checked(COMMIT, check.Mode.RUN, { "pass dev lint", "pass dev test" })
    ok(land.checks_problem({ pass, unreadable }, STATE, rows):find("could not be read", 1, true))

    -- Call an expect-fail record alone no run at all
    ok(land.checks_problem({ skipped }, STATE, rows):find("No run of `dev board check`", 1, true))
end)

local function at_root(project, root)
    return { root = root, home = project.home, log = project.log, bare = project.bare }
end

local function carried_note(body, from, lead)
    local short = from:sub(1, 12)
    ok(body:find((lead or "") .. "carried over from commit " .. short, 1, true), body)
end

local function dev(project, args, extra)
    -- Give the run the identity, state and stub paths it needs
    local env = {
        HOME = project.home,
        XDG_STATE_HOME = project.home .. "/state",
        JJ_USER = "t",
        JJ_EMAIL = "t@example.com",
        DEV_AGENT = "dotfiles/lander",
        LAND_LOG = project.log,
        LAND_MSG = "stub land",
        REAL_JJ = dev_os.which("jj"),
    }

    -- Let the caller override variables and pick the working directory
    local cwd
    for name, value in pairs(extra or {}) do
        if name == "cwd" then
            cwd = value
        else
            env[name] = value
        end
    end

    -- Run dev in the project
    return support.dev(project.root, args, { env = env, cwd = cwd })
end

local function board_card(doc, id)
    for _, card in ipairs(doc.cards) do
        if id then
            if card.id:sub(1, #id) == id then
                return card
            end
        elseif card.name ~= turn.NAME then
            return card
        end
    end
    if id then
        error("no card starts with " .. id, 2)
    end
end

local function board_doc(home)
    local text = assert(fs.read(support.board_file(home, "mine")), "read failed")
    return assert(json.decode(text), "decode failed")
end

local function read_card(home, id)
    local doc = board_doc(home)
    return doc, board_card(doc, id)
end

local function comments(home, id)
    local _, card = read_card(home, id)
    return card.comments or {}
end

local function claim_of(home, id)
    local _, card = read_card(home, id)
    return card.claim
end

local function lapse_hold(project)
    -- Read the board as it stands
    local doc = board_doc(project.home)

    -- Age the hold's claim past its lease
    for _, card in ipairs(doc.cards) do
        if card.name == turn.NAME then
            card.claim.expires_at = store.stamp(store.now() - SHORT_CLAIM_SECONDS)
        end
    end

    -- Write the board back
    local path = support.board_file(project.home, "mine")
    assert(fs.write(path, json.encode(doc)), "write failed")
end

local function landed_calls(log)
    return fs.read(log) or ""
end

local function column_of(home, id)
    local doc, card = read_card(home, id)
    for _, column in ipairs(doc.columns) do
        if column.id == card.column_id then
            return column.name
        end
    end
    return "?"
end

local function rename_workspace(root, name)
    local argv = { "jj", "-R", root, "workspace", "rename", name }
    must(dev_os.run(argv, { stdout = "null", stderr = "null", env = IDENT }))
end

local function add_outcomes(args)
    for index, outcome in ipairs(support.READY_OUTCOMES) do
        local ending = if index == 1 then board.JUDGEMENT else board.CHECK_OPEN .. "true)"
        args[#args + 1] = "--done-when"
        args[#args + 1] = (outcome.name:gsub("%(check: .*%)$", ending))
    end
end

local function add_card(project)
    -- Initialise the board
    must(dev(project, { "board", "init" }))

    -- Spell out the fields a card needs, outcomes included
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
    }
    add_outcomes(args)

    -- Add the card and read back its id
    local out = dev(project, args)
    local id = assert(out:match("added (%x+)"), out)

    -- Give it a passing check and a workspace of its own
    must(dev(project, { "board", "checks", id, "true" }))
    if fs.is_dir(project.root .. "/.jj") then
        rename_workspace(project.root, id)
    end
    return id
end

local function set_row(project, id, row)
    -- Replace the checks row
    must(dev(project, { "board", "checks", id, row }))

    -- Point the two checked outcomes at the new row, which a claimed card keeps as it is
    for number, letter in ipairs({ "b", "c" }) do
        dev(project, {
            "board",
            "outcome",
            id,
            "--rename",
            tostring(number + 1),
            letter .. " works " .. board.CHECK_OPEN .. row .. ")",
            "--reason",
            "follows the row",
        })
    end
end

local function record_review(project, id, opts)
    -- Default the kind and the reviewer
    opts = opts or {}
    local kind = opts.kind or "code"
    local by = opts.by or "rev"

    -- Spell out the review command
    local args = {
        "board",
        "review",
        id,
        "--kind",
        kind,
        "--by",
        by,
        "--rev",
        opts.rev or "@",
        "--verdict",
        opts.verdict or "clean",
    }

    -- Say which kind a recheck is of
    if opts.of then
        args[#args + 1] = "--of"
        args[#args + 1] = opts.of
    else
        support.with_of(kind, args)
    end

    -- Run it as the reviewer
    return (opts.run or dev)(project, args, { DEV_AGENT = opts.env or by })
end

local function approve_reviews(project, id)
    for _, kind in ipairs({ "code", "style" }) do
        must(record_review(project, id, { kind = kind }))
    end
end

local function to_review(project, id, extra)
    local env = { DEV_AGENT = "dotfiles/builder" }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    must(support.to_review(function(args: { string })
        return dev(project, args, env)
    end, id))
end

local function tick_all(project, id, opts)
    opts = opts or {}
    for number = 1, 3 do
        local args = { "board", "outcome", id, "--tick", tostring(number), "--as", "verifier" }
        must((opts.run or dev)(project, args, opts.extra))
    end
end

local function untick_all(project, id, extra)
    for number = 1, 3 do
        must(dev(project, { "board", "outcome", id, "--untick", tostring(number) }, extra))
    end
end

local function to_verify(project, id, extra)
    to_review(project, id, extra)
    tick_all(project, id, { extra = extra })
    untick_all(project, id, extra)
end

local function approve(project, id)
    approve_reviews(project, id)
    must(dev(project, { "board", "check", id }))
    tick_all(project, id)
end

local function listing(dir, whole, parts, skip)
    local names = fs.list(dir) or {}
    table.sort(names)
    for _, name in ipairs(names) do
        local path = dir .. "/" .. name
        if not skip[path] then
            if fs.is_dir(path) then
                listing(path, whole, parts, skip)
            elseif whole then
                parts[#parts + 1] = path .. "=" .. (fs.read(path) or "")
            else
                parts[#parts + 1] = path .. "=" .. ((fs.stat(path) or {}).size or 0)
            end
        end
    end
end

local function fingerprint(project)
    -- Read the files, the jj operation and the board, and the size of each file in trunk
    local parts = {}
    local skip = { [project.root .. "/.git"] = true, [project.root .. "/.jj"] = true }
    listing(project.root, true, parts, skip)
    listing(project.root .. "/.jj/repo/op_heads", false, parts, {})
    listing(project.home, true, parts, {})
    listing(project.bare, false, parts, {})
    return table.concat(parts, "\n")
end

local function holds_claim(project)
    for _, card in ipairs(board_doc(project.home).cards) do
        if card.claim then
            return true
        end
    end
    return false
end

local function duplicate(source, opts)
    -- Copy the project, its home and its remote into new folders
    local copy = { root = assert(fs.realpath(support.tempdir(opts))) }
    copy.home = support.tempdir(opts)
    copy.bare = support.tempdir(opts)
    for _, field in ipairs({ "root", "home", "bare" }) do
        must(dev_os.run({ "cp", "-a", source[field] .. "/.", copy[field] }))
    end

    -- Point the copy's origin at the copied remote
    must(
        dev_os.run(
            { "jj", "-R", copy.root, "git", "remote", "set-url", "origin", copy.bare },
            { stdout = "null", stderr = "null", env = IDENT }
        )
    )
    return copy
end

local function cloned(project, key, walk)
    -- Walk a project that has changed since its setup
    if project.stamp == nil or fingerprint(project) ~= project.stamp then
        return walk()
    end
    project.stamp = nil
    key = table.concat({ key, project.config, dev_os.getenv("PATH") or "" }, "\0")

    -- Take over a copy of the same walk, made in an earlier case
    local walked = walked_cases[key]
    if walked then
        local copy = duplicate(walked.copy)
        project.root, project.home, project.bare = copy.root, copy.home, copy.bare
        return table.unpack(walked.results)
    end

    -- Walk this one, and keep a copy of it when no claim is live
    local results = { walk() }
    if not holds_claim(project) then
        walked_cases[key] = { copy = duplicate(project, { suite = true }), results = results }
    end
    return table.unpack(results)
end

local function new_card(project)
    return cloned(project, "card", function()
        return add_card(project)
    end)
end

local function reviewed_card(project, row)
    return cloned(project, `reviewed {row or ""}`, function()
        local id = add_card(project)
        if row then
            set_row(project, id, row)
        end
        to_verify(project, id)
        return id
    end)
end

local function verified_card(project)
    return cloned(project, "verified", function()
        local id = reviewed_card(project)
        approve(project, id)
        return id
    end)
end

local function refused(project, id, wanted, opts)
    -- Run land and expect it to refuse
    local out, code = dev(project, { "board", "land", id }, opts)
    eq(code, 1, out)

    -- Find every wanted sentence in the refusal
    for _, text in ipairs(wanted) do
        ok(out:find(text, 1, true), text .. "\n" .. out)
    end

    -- Check nothing landed and the card stayed put
    eq(landed_calls(project.log), "")
    eq(out:find("landed " .. id, 1, true), nil)
    ok(column_of(project.home) ~= support.COLUMN_NAME.DONE, column_of(project.home))
    return out
end

test("land refuses a caller with no name", function()
    -- Add a card to land
    local project = setup()
    local id = new_card(project)

    -- Refuse a caller whose name is empty
    local out, code = dev(project, { "board", "land", id }, { DEV_AGENT = "" })
    eq(code, 2, out)
    ok(out:find("Needs DEV_AGENT", 1, true), out)

    -- Refuse a land that names no card when the workspace is no card either
    out, code = dev(project, { "board", "land" })
    eq(code, 1, out)
    ok(out:find("Cannot land the workspace", 1, true), out)
end)

test("land refuses an agent name that is not one word", function()
    -- Add a card to land
    local project = setup()
    local id = new_card(project)

    -- Land it as an agent whose name is two words
    local out, code = dev(project, { "board", "land", id }, { DEV_AGENT = "two words" })

    -- Refuse the name and land nothing
    eq(code, 2, out)
    ok(out:find("An agent name is one word of letters, digits and . - _ /", 1, true), out)
    eq(landed_calls(project.log), "")
end)

local CARD_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local CARD_PREFIX = CARD_ID:sub(1, 8)

local function fake_backend(root, card)
    -- Start a backend that records the notes it is given
    local backend = { root = root, column_map = {}, notes = {} }
    if root and fs.is_dir(root .. "/.jj") then
        rename_workspace(root, CARD_PREFIX)
    end

    -- Build the one card it serves, with the caller's overrides
    card = card or {}
    local view = {
        id = CARD_ID,
        name = "Card",
        column = support.COLUMN_NAME.VERIFY,
        labels = {},
        outcomes = { { id = "o1", name = "It works", done = true } },
        checks = { "true" },
    }
    for key, value in pairs(card) do
        view[key] = value
    end

    -- Answer the reads land makes
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:columns()
        return backend.rows or {}
    end
    function backend:cards()
        return { view }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end

    -- Keep every note it is asked to write
    function backend:note(_, text)
        self.notes[#self.notes + 1] = text
        return true
    end
    return backend
end

local function land_word(backend, word)
    -- Act as the lander
    local previous = dev_os.getenv("DEV_AGENT") or ""
    dev_os.setenv("DEV_AGENT", "dotfiles/lander")

    -- Run land without letting an error skip the restore
    local passed, result = pcall(cmd_board.run, "land", { word }, backend)

    -- Put the caller's name back and surface any error
    dev_os.setenv("DEV_AGENT", previous)
    assert(passed, result)
    return result
end

local function land_as_lander(backend)
    return land_word(backend, CARD_PREFIX)
end

test("land refuses a card id that is too short or not hex", function()
    -- Serve a card from a backend with no project root
    local backend = fake_backend(nil)

    -- Refuse a word that is too short and one that is not hex
    for _, word in ipairs({ "aaa", "zzzzzzzz" }) do
        local result = land_word(backend, word)
        eq(result.code, 1)
        eq(
            result.message,
            "A card id needs at least " .. board.MIN_PREFIX .. " hex characters: " .. word .. "."
        )
    end

    -- Write no note
    eq(backend.notes, {})
end)

test("land refuses a card id that no card starts with", function()
    -- Serve a card from a backend with no project root
    local backend = fake_backend(nil)

    -- Land a prefix no card starts with
    local result = land_word(backend, "bbbbbbbb")
    eq(result.code, 1)
    eq(result.message, "No card starts with bbbbbbbb.")

    -- Write no note
    eq(backend.notes, {})
end)

test("land refuses a card id that more than one card starts with", function()
    -- Serve two cards that share a prefix
    local backend = fake_backend(nil)
    function backend:cards()
        return {
            { id = "cccccccc-1111-4ccc-8ccc-cccccccccccc", name = "One" },
            { id = "cccccccc-2222-4ccc-8ccc-cccccccccccc", name = "Two" },
        }
    end

    -- Land the shared prefix
    local result = land_word(backend, "cccccccc")
    eq(result.code, 1)
    eq(result.message, "More than one card starts with cccccccc. Give more characters.")

    -- Write no note
    eq(backend.notes, {})
end)

test("land on a board with In Review and no Verify names dev board init", function()
    -- Serve a board whose columns lack Verify
    local backend = fake_backend("/nonexistent")
    backend.rows = {
        { name = support.COLUMN_NAME.IN_REVIEW, is_done = false },
        { name = support.COLUMN_NAME.DONE, is_done = true },
    }

    -- Land the card and point at dev board init
    local result = land_as_lander(backend)
    eq(result.code, 1)
    ok(
        result.message:find("Run `dev board init` to move the board to the stage columns.", 1, true),
        result.message
    )

    -- Write no note
    eq(backend.notes, {})
end)

test("land refuses a board with no project root", function()
    -- Serve a card from a backend with no project root
    local backend = fake_backend(nil)

    -- Land the card and name the missing root
    local result = land_as_lander(backend)
    eq(result.code, 1)
    eq(result.message, "`dev board land` needs the project's root.")

    -- Write no note
    eq(backend.notes, {})
end)

local CARRY_SCRIPT = table.concat({
    'local command = require("@dev/command")',
    "return command({",
    '    summary = "A test command",',
    '    args = { { name = "card", required = true } },',
    "    run = function(_, args, ctx)",
    "        ctx = { root = ctx.root, args = { args.card } }",
    'local board = require("@dev/board")',
    'local scm = require("@dev/scm")',
    "",
    "local found = assert(board.find(scm.workspace(ctx.root)))",
    "local card = assert(found:find_card(ctx.args[1]))",
    "local ok, why = card:carry_proof()",
    'print("carry: " .. tostring(ok) .. " " .. tostring(why))',
    "        return 0",
    "    end,",
    "})",
    "",
}, "\n")

if has_jj then
    local function jj(root, ...)
        local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
        local out, code = dev_os.capture(argv, { stderr = "null", env = IDENT })
        assert(code == 0, out)
        return out
    end

    local function push_trunk(project, files)
        -- Clone trunk from the bare remote
        local other = support.tempdir() .. "/clone"
        must(
            dev_os.run(
                { "git", "clone", "-q", "--branch", "master", project.bare, other },
                { stdout = "null", stderr = "null" }
            )
        )

        -- Stage the files that trunk gains
        for path, body in pairs(files or {}) do
            assert(fs.mkdir(fs.dirname(other .. "/" .. path), { parents = true }), "mkdir failed")
            assert(fs.write(other .. "/" .. path, body), "write failed")
            support.git(other, "add", path)
        end

        -- Commit them and push to trunk
        support.git(other, "commit", "-q", "--allow-empty", "-m", "moved")
        support.git(other, "push", "-q", "origin", "HEAD:refs/heads/master")
    end

    local function trunk_moves(project, files)
        push_trunk(project, files)
        jj(project.root, "git", "fetch", "--remote", "origin")
    end

    local function jj_project(extra)
        -- Put the jj stub on the project's path
        local project = setup(extra)
        assert(fs.write(project.root .. "/bin/jj", LAND_STUB), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/jj" }))

        -- Make the bare remote that plays trunk
        local bare = support.tempdir()
        project.bare = bare
        must(
            dev_os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, { stdout = "null" })
        )

        -- Start jj in the project and point it at that remote
        must(
            dev_os.run(
                { "jj", "git", "init", project.root },
                { stdout = "null", stderr = "null", env = IDENT }
            )
        )
        jj(project.root, "git", "remote", "add", "origin", bare)

        -- Seed trunk with a base commit
        assert(fs.mkdir(project.root .. "/lib", { parents = true }), "mkdir failed")
        assert(fs.write(project.root .. "/lib/seed.txt", "seed\n"), "write failed")
        jj(project.root, "commit", "-m", "base")
        jj(project.root, "bookmark", "create", "master", "-r", "@-")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Start the card's work on top of trunk
        assert(fs.write(project.root .. "/work.txt", "one\n"), "write failed")
        jj(project.root, "describe", "-m", "feat: work")

        -- Record the state a walk may copy later
        project.config = extra or ""
        project.stamp = fingerprint(project)
        return project
    end

    local function head(root)
        return jj(root, "log", "-r", "@", "--no-graph", "-T", "commit_id")
    end

    local function board_at(home)
        -- Point the state home at the sandbox
        local previous = dev_os.getenv("XDG_STATE_HOME") or ""
        dev_os.setenv("XDG_STATE_HOME", home .. "/state")

        -- Open the local board there
        local backend = localboard.new({
            name = "mine",
            path = support.board_file(home, "mine"),
            private = true,
        })
        backend.stages = { icebox = support.COLUMN_NAME.ICEBOX }

        -- Hand back the board with a way to undo the redirect
        return backend, function()
            dev_os.setenv("XDG_STATE_HOME", previous)
        end
    end

    local function hold_turn(home, name, card)
        local backend, restore = board_at(home)
        local held = assert(turn.take(backend, name, card))
        restore()
        return held
    end

    local function release_turn(home, held)
        local backend, restore = board_at(home)
        turn.release(backend, held)
        restore()
    end

    local function turn_holder(home)
        local backend, restore = board_at(home)
        local holder = turn.holder(backend)
        restore()
        return holder
    end

    test("land refuses outside the workspace named for the card", function()
        -- Verify a card in its own project
        local project = jj_project()
        local id = verified_card(project)

        -- Rename the workspace away from the card's name
        jj(project.root, "workspace", "rename", "elsewhere")

        -- Refuse and say how to get a workspace for the card
        refused(project, id, { "elsewhere", "dev vcs ws new " .. id })
    end)

    test("land accepts a workspace named r- and the card id", function()
        -- Verify a card and name its workspace with a prefix
        local project = jj_project()
        local id = verified_card(project)
        jj(project.root, "workspace", "rename", "r-" .. id)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })

        -- Expect the card in Done
        eq(code, 0, out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land refuses a workspace that only ends in the card id", function()
        -- Verify a card and name its workspace with the id glued to other text
        local project = jj_project()
        local id = verified_card(project)
        jj(project.root, "workspace", "rename", "r" .. id)

        -- Refuse and say how to get a workspace for the card
        refused(project, id, { "r" .. id, "dev vcs ws new " .. id })
    end)

    test("land refuses when jj cannot read the workspace list", function()
        -- Verify a card and count its comments
        local project = jj_project()
        local id = verified_card(project)
        local before = #comments(project.home, id)

        -- Fail the stub's workspace read and refuse
        refused(
            project,
            id,
            { "The `jj` command could not read the workspace of" },
            { LOG_FAIL_AT = "workspace" }
        )

        -- Leave the card in Verify with no new comment
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
        eq(#comments(project.home, id), before)
    end)

    test("workspace check passes when another workspace shares the working-copy commit", function()
        -- Name the card's workspace and add another beside it
        local project = jj_project()
        local id = new_card(project)
        jj(project.root, "workspace", "rename", id)
        local base = assert(fs.realpath(support.tempdir()))
        local path = base .. "/other"
        jj(project.root, "workspace", "add", "--name", "other", path)

        -- Share the working-copy commit between the two
        local work = head(project.root)
        jj(path, "edit", work)
        eq(head(path), work)

        -- Take and release the turn despite the shared commit
        must(dev(project, { "board", "turn", id }))
        local out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
    end)

    test("turn accepts a workspace named r- and the card id", function()
        -- Name the card's workspace with a prefix
        local project = jj_project()
        local id = new_card(project)
        jj(project.root, "workspace", "rename", "r-" .. id)

        -- Take and release the turn from it
        local out, code = dev(project, { "board", "turn", id })
        eq(code, 0, out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
        out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
    end)

    test("turn refuses outside the workspace named for the card", function()
        -- Hold the turn for a new card
        local project = jj_project()
        local id = new_card(project)
        must(dev(project, { "board", "turn", id }))

        -- Rename the workspace away from the card's name
        jj(project.root, "workspace", "rename", "elsewhere")

        -- Refuse a second take and keep the first holder
        local out, code = dev(project, { "board", "turn", id })
        eq(code, 1, out)
        ok(out:find("elsewhere", 1, true), out)
        ok(out:find("dev vcs ws new " .. id, 1, true), out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")

        -- Release the turn from the misnamed workspace
        out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
        ok(out:find("Gave back the landing turn held for " .. id .. ".", 1, true), out)
        eq(turn_holder(project.home), nil)
    end)

    local REQUIRE_RECHECK = table.concat({ "", "[board.land]", "require_recheck = true", "" }, "\n")

    test("with require_recheck, land refuses a card with no recheck at the commit", function()
        -- Verify a card whose reviews are current but never rechecked
        local project = jj_project(REQUIRE_RECHECK)
        local id = verified_card(project)

        -- Refuse and name the recheck command of each kind
        refused(project, id, {
            "`dev board review --kind recheck --of code --rev @`",
            "`dev board review --kind recheck --of style --rev @`",
        })
    end)

    test("with require_recheck, land goes ahead once each kind is rechecked", function()
        -- Verify a card, then recheck both kinds at its commit
        local project = jj_project(REQUIRE_RECHECK)
        local id = verified_card(project)
        for _, of in ipairs({ "code", "style" }) do
            must(record_review(project, id, { kind = "recheck", of = of, by = "rc-" .. of }))
        end

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("landed " .. id, 1, true), out)
    end)

    test("a card that meets every condition lands, gets a done note and reaches Done", function()
        -- Verify a card and note the commit it lands
        local project = jj_project()
        local id = verified_card(project)
        local commit = head(project.root)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })

        -- Report the landing and run the confirmed jj land
        eq(code, 0, out)
        ok(
            out:find(
                "landed " .. id .. " at commit " .. commit:sub(1, 12) .. " and moved it to Done",
                1,
                true
            ),
            out
        )
        ok(landed_calls(project.log):find("land --yes", 1, true), landed_calls(project.log))

        -- Leave a done note and move the card to Done
        local list = comments(project.home)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        ok(last.body:find("Landed commit " .. commit:sub(1, 12), 1, true), last.body)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    local CI_STUB = table.concat({
        "#!/bin/sh",
        'dir=$(dirname "$0")',
        'case "$*" in',
        '"--json --version") echo \'{"protocol":132}\' ;;',
        '*"ps -a"*) cat "$dir/runs.json" ;;',
        '*) echo \'{"jobs":[{"job":"test:windows:1","state":"failed"}]}\' ;;',
        "esac",
        "",
    }, "\n")

    local REQUIRE_RUN = table.concat({ "", "[board.land]", "require_change_run = true", "" }, "\n")

    local function gerrit_project(extra, status)
        -- Verify a card in a project that has a gerrit remote
        local project = jj_project(extra)
        jj(project.root, "git", "remote", "add", "gerrit", "ssh://c@g:29418/dotfiles")
        local id = verified_card(project)
        local commit = head(project.root)

        -- Stub ci so it reports the commit's change run
        local stubs = support.tempdir()
        assert(fs.write(stubs .. "/ci", CI_STUB), "write failed")
        must(dev_os.run({ "chmod", "755", stubs .. "/ci" }))
        assert(
            fs.write(
                stubs .. "/runs.json",
                '{"runs":[{"run":"r9","source":"pushed@'
                    .. commit:sub(1, 12)
                    .. '","status":"'
                    .. (status or "failed")
                    .. '","created_at":5}]}'
            ),
            "write failed"
        )

        -- Put the stubs ahead of the real tools on the run's path
        project.env = {
            FETCH_SKIP = "1",
            PATH = stubs .. ":" .. project.root .. "/bin:" .. dev_os.getenv("PATH"),
        }
        return project, id, commit
    end

    test("with the opt-in, land refuses a rebased commit with no change run", function()
        -- Verify a card whose only change run passed
        local project, id = gerrit_project(REQUIRE_RUN, "passed")

        -- Move trunk so the card's commit would rebase
        trunk_moves(project, { ["moved.txt"] = "moved\n" })

        -- Refuse for want of a change run of the rebased commit
        refused(
            project,
            id,
            { "no change run of the rebased commit", "`jj submit`", "--ignore-change-run REASON" },
            project.env
        )
    end)

    test("with the opt-in, land refuses a change run still going", function()
        local project, id, commit = gerrit_project(REQUIRE_RUN, "running")
        refused(
            project,
            id,
            { "The change run r9 of commit " .. commit:sub(1, 12) .. " is still going" },
            project.env
        )
    end)

    test("land refuses a card whose gerrit change run failed and names the run", function()
        -- Verify a card whose change run failed, then move trunk
        local project, id, commit = gerrit_project()
        trunk_moves(project, { ["moved.txt"] = "moved\n" })

        -- Word the refusal that names the failed run
        local wanted = {
            "The change run r9 of commit " .. commit:sub(1, 12) .. " failed in test:windows:1",
            "--ignore-change-run REASON",
        }

        -- Refuse, keeping the commit where it was
        refused(project, id, wanted, project.env)
        eq(head(project.root), commit)

        -- Refuse again the same way
        refused(project, id, wanted, project.env)
        eq(head(project.root), commit)
    end)

    local LOCAL_RUN = '{"run":"r9","source":"local@%s","commit":null,"status":"%s","created_at":%d}'

    local function local_run_project(fails)
        -- Give the project a recheck row, a gerrit remote and an edit to a check definition
        local project =
            jj_project(table.concat({ "", "[board.land]", 'recheck = ["bin/mark"]', "" }, "\n"))
        jj(project.root, "git", "remote", "add", "gerrit", "ssh://c@g:29418/dotfiles")
        assert(fs.write(project.root .. "/.luaurc", "{}\n"), "write failed")

        -- Write the row, which marks its run and prints a run id when it fails
        local body = { "#!/bin/sh", 'echo ran >>"$MARK"' }
        if fails then
            body[#body + 1] = "echo ci run r20 failed"
            body[#body + 1] = "exit 1"
        end
        body[#body + 1] = ""
        assert(fs.write(project.root .. "/bin/mark", table.concat(body, "\n")), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/mark" }))

        -- Verify the card, then stub ci with a failed local run of its commit
        local id = verified_card(project)
        local commit = head(project.root)
        local stubs = support.tempdir()
        assert(fs.write(stubs .. "/ci", CI_STUB), "write failed")
        must(dev_os.run({ "chmod", "755", stubs .. "/ci" }))
        local failed = LOCAL_RUN:format(commit:sub(1, 12), "failed", 5)
        assert(fs.write(stubs .. "/runs.json", '{"runs":[' .. failed .. "]}"), "write failed")

        -- Put the stubs ahead of the real tools and name the file the row marks
        project.env = {
            FETCH_SKIP = "1",
            LAND_TRUNK = LAND_TRUNK_KEEP,
            MARK = support.tempdir() .. "/ran",
            PATH = stubs .. ":" .. project.root .. "/bin:" .. dev_os.getenv("PATH"),
        }
        return project, id, commit
    end

    local function commit_of(project, revision)
        return jj(project.root, "log", "-r", revision, "--no-graph", "-T", "commit_id")
    end

    test(
        "land rebases past a failed local run once trunk moved and lands the rebased commit",
        function()
            -- Fail a local run of the card's commit, then move trunk past it
            local project, id, commit = local_run_project(false)
            local before = commit_of(project, "@-")
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            local trunk = commit_of(project, "master")

            -- Land it and expect the line that names the run, its commit and both bases
            local out, code = dev(project, { "board", "land", id }, project.env)
            eq(code, 0, out)
            ok(out:find(`failed local run r9 of commit {commit:sub(1, 12)}`, 1, true), out)
            ok(out:find("the base " .. before:sub(1, 12), 1, true), out)
            ok(out:find("onto " .. trunk:sub(1, 12), 1, true), out)

            -- Expect the recheck row to run once on the rebased commit and the card in Done
            eq(fs.read(project.env.MARK), "ran\n")
            ok(head(project.root) ~= commit, "the rebase must rewrite the commit")
            eq(column_of(project.home), support.COLUMN_NAME.DONE)
        end
    )

    test("land refuses and pushes nothing when the row fails on the commit it rebased", function()
        -- Fail a local run of the card's commit, move trunk past it and fail the recheck row
        local project, id, commit = local_run_project(true)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })

        -- Land it and expect the refusal to name the row and its new run
        local out = refused(
            project,
            id,
            { "recheck row failed. Nothing was pushed.", "fail - bin/mark", "ci run r20 failed" },
            project.env
        )
        ok(out:find(`failed local run r9 of commit {commit:sub(1, 12)}`, 1, true), out)

        -- Expect the row to have run once
        eq(fs.read(project.env.MARK), "ran\n")
    end)

    test("land refuses a failed local run of a commit that already sits on trunk", function()
        -- Fail a local run of the card's commit and leave trunk where it was
        local project, id, commit = local_run_project(false)

        -- Land it and expect the refusal before any row runs
        local out = refused(project, id, {
            `The local run r9 of commit {commit:sub(1, 12)} failed in test:windows:1`,
            "It is a local run and trunk has not moved since",
            "--ignore-change-run REASON",
        }, project.env)
        eq(out:lower():find("upload", 1, true), nil, out)
        eq(fs.read(project.env.MARK), nil)
        eq(head(project.root), commit)
    end)

    test(
        "land refuses a failed change run before the rebase past a newer passed local run",
        function()
            -- Serve a failed change run and a newer passed local run of the commit
            local project, id, commit = gerrit_project()
            local stubs = project.env.PATH:match("^([^:]+)")
            local failed = '{"run":"r9","source":"pushed@'
                .. commit:sub(1, 12)
                .. '","status":"failed"'
            local passed = LOCAL_RUN:format(commit:sub(1, 12), "passed", 9)
            assert(
                fs.write(
                    stubs .. "/runs.json",
                    '{"runs":[' .. failed .. ',"created_at":5},' .. passed .. "]}"
                ),
                "write failed"
            )
            trunk_moves(project, { ["moved.txt"] = "moved\n" })

            -- Refuse on the change run and keep the commit where it was
            refused(project, id, {
                `The change run r9 of commit {commit:sub(1, 12)} failed in test:windows:1`,
            }, project.env)
            eq(head(project.root), commit)
        end
    )

    test("land lands past a failed local run with ignore-change-run and says why", function()
        -- Fail a local run of the card's commit and leave trunk where it was
        local project, id = local_run_project(false)

        -- Land it with a reason, which skips the local run refusal
        local words = { "board", "land", id, "--ignore-change-run", "the hub was down" }
        local out, code = dev(project, words, project.env)
        eq(code, 0, out)

        -- Find the reason in the done note and the card in Done
        local list = comments(project.home)
        ok(
            list[#list].body:find("The change run check was skipped: the hub was down.", 1, true),
            list[#list].body
        )
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    local function lands_with_reason(argv)
        -- Verify a card whose change run failed
        local project, id = gerrit_project()

        -- Build the command and add a reason to skip the change run
        local words = {}
        for _, word in ipairs(argv(id)) do
            words[#words + 1] = word
        end
        words[#words + 1] = "--ignore-change-run"
        words[#words + 1] = "windows runner is down"

        -- Land the card
        local out, code = dev(
            project,
            words,
            { LAND_TRUNK = LAND_TRUNK_KEEP, FETCH_SKIP = "1", PATH = project.env.PATH }
        )
        eq(code, 0, out)

        -- Find the reason in the done note and the card in Done
        local list = comments(project.home)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        ok(
            last.body:find("The change run check was skipped: windows runner is down.", 1, true),
            last.body
        )
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end

    test(
        "board land with --ignore-change-run lands and puts the reason in the done note",
        function()
            lands_with_reason(function(id: string)
                return { "board", "land", id }
            end)
        end
    )

    local function land_without_run(extra)
        -- Verify a card and leave its stub with no runs
        local project, id = gerrit_project(extra)
        local stubs = project.env.PATH:match("^([^:]+)")
        assert(fs.write(stubs .. "/runs.json", '{"runs":[]}'), "write failed")

        -- Land it through dev board land
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, FETCH_SKIP = "1", PATH = project.env.PATH }
        )
        eq(code, 0, out)
        return out
    end

    test("board land prints no change run line when the project does not require one", function()
        eq(land_without_run():find("No change run of commit", 1, true), nil)
    end)

    test("board land prints the no change run line once when the project requires one", function()
        local out = land_without_run(REQUIRE_RUN)

        -- Print the no-change-run line once
        local line = "No change run of commit"
        local first = out:find(line, 1, true)
        ok(first, out)
        eq(out:find(line, first + 1, true), nil, out)
    end)

    local TRIGGER_CI = table.concat({
        "#!/bin/sh",
        'dir=$(dirname "$0")',
        'case "$*" in',
        '"--json --version") echo \'{"protocol":132}\' ;;',
        '*"run --list"*) : >"$dir/listed"; [ ! -e "$dir/down" ] || exit 1; cat "$dir/pipelines.json" ;;',
        '*"--pipeline platforms"*) cat "$dir/runs.json" ;;',
        '*"ps r7 --json"*) cat "$dir/run.json" || exit 1 ;;',
        '*"ps -a"*) echo \'{"runs":[]}\' ;;',
        "esac",
        "",
    }, "\n")

    local TRIGGER_PIPELINES = table.concat({
        '{"name":"jobs","pipeline":"/p/.ci/jobs.lua","on":{"change":true,"trunk":true}}',
        '{"name":"platforms","pipeline":"/p/.ci/platforms.lua",'
            .. '"on":{"change":false,"nightly":true,"trunk":true}}',
        "",
    }, "\n")

    local TRIGGER_ROW = "ci run platforms --local -- v1"
    local FREEZE_SETTING = "\n[board.trunk]\nfreeze_on_red = true\n"
    local TRUNK_CONFIG_FILESET = 'root:".dev/config.toml"'

    local function trigger_runs(status)
        return '{"runs":[{"run":"r7","commit":"' .. COMMIT .. '","status":"' .. status .. '"}]}'
    end

    local function set_runs(stubs, project, status)
        -- Give the platforms pipeline one run at the commit trunk holds
        local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
        local run = '{"run":"r7","commit":"' .. trunk .. '","status":"' .. status .. '"}'
        assert(fs.write(stubs .. "/runs.json", '{"runs":[' .. run .. "]}"), "write failed")
        return trunk
    end

    local function with_trigger_ci(runs, body)
        -- Stand a ci that lists one change pipeline and one trigger-only pipeline
        local stubs = support.tempdir()
        assert(fs.write(stubs .. "/ci", TRIGGER_CI), "write failed")
        must(dev_os.run({ "chmod", "755", stubs .. "/ci" }))
        assert(fs.write(stubs .. "/pipelines.json", TRIGGER_PIPELINES), "write failed")
        assert(fs.write(stubs .. "/runs.json", runs or '{"runs":[]}'), "write failed")

        -- Put it ahead of the real tools for the body, then restore the path
        local original = dev_os.getenv("PATH")
        dev_os.setenv("PATH", stubs .. ":" .. original)
        local ran, why = pcall(body, stubs)
        dev_os.setenv("PATH", original)
        assert(ran, why)
    end

    local function row_card(project, row)
        -- Give a card the row, bring it to Verify and approve it
        local id = reviewed_card(project, row)
        approve(project, id)
        return id
    end

    test("land refuses a card whose row runs a trigger-only pipeline", function()
        with_trigger_ci(trigger_runs("passed"), function()
            local project = jj_project()
            local id = row_card(project, TRIGGER_ROW)

            -- Refuse naming the row and the pipeline
            refused(project, id, {
                "The check row `" .. TRIGGER_ROW .. "` runs the platforms pipeline",
                "platform-only label",
            })
        end)
    end)

    test("land refuses a row that names a trigger-only pipeline by path or after a flag", function()
        for _, row in ipairs({
            "ci run .ci/platforms.lua",
            "ci run ./.ci/platforms.lua --local",
            "ci run --job test platforms",
            "ci run 'platforms'",
            "ci run --job 'test' 'platforms' --local",
        }) do
            with_trigger_ci(trigger_runs("passed"), function()
                local project = jj_project()
                local id = row_card(project, row)
                refused(
                    project,
                    id,
                    { "The check row `" .. row .. "` runs the platforms pipeline" }
                )
            end)
        end
    end)

    test("land lands past a trigger-only row when ci cannot list the pipelines", function()
        with_trigger_ci(trigger_runs("passed"), function(stubs: string)
            local project = jj_project()
            local id = row_card(project, TRIGGER_ROW)
            assert(fs.write(stubs .. "/down", ""), "write failed")
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test("land lands a platform-only card whose row runs a trigger-only pipeline", function()
        with_trigger_ci(trigger_runs("passed"), function()
            local project = jj_project()
            local id = new_card(project)
            must(dev(project, { "board", "label", id, "+platform-only" }))
            set_row(project, id, TRIGGER_ROW)
            to_verify(project, id)
            approve(project, id)

            -- Land it into Done
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
            eq(column_of(project.home), board.DEFAULT_NAMES.done)
        end)
    end)

    test("land lands a card whose row runs a pipeline that also runs on change", function()
        with_trigger_ci(trigger_runs("passed"), function()
            local project = jj_project()
            local id = row_card(project, "ci run jobs")
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test("with freeze_on_red, land refuses while the newest trigger run is red", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Verify a card under the freeze and fail the run at trunk
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk = set_runs(stubs, project, "failed")

            -- File the red card the trunk verdict would have filed
            local args = {
                "board",
                "add",
                "platforms run r7 failed at " .. trunk:sub(1, 8),
                "--problem",
                "x",
                "--change",
                "x",
                "--out-of-scope",
                "y",
                "--size",
                "1",
            }
            add_outcomes(args)
            local red = assert(dev(project, args):match("added (%x+)"), "no red card")

            -- Refuse naming the pipeline, the run, the short commit and the red card
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8) .. ", card " .. red,
                "waits until a newer run of it passes. Only a card labelled `"
                    .. board.TRUNK_BLOCKER
                    .. "` lands past the freeze.",
            })
        end)
    end)

    local REFUSED_JOB = support.CI_JOB.REFUSED
    local FAILED_JOB = support.CI_JOB.FAILED

    local function set_jobs(stubs, jobs)
        local record = `\{"run":"r7","status":"failed","jobs":[{jobs}]}`
        assert(fs.write(stubs .. "/run.json", record), "write failed")
    end

    test("with freeze_on_red, land skips a run that failed at placement and says so", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Refuse the newest run at placement
            local project = jj_project(FREEZE_SETTING)
            set_runs(stubs, project, "failed")
            set_jobs(stubs, REFUSED_JOB)
            local id = verified_card(project)

            -- Expect the land to go on and the output to name the skipped run and its cause
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
            ok(
                out:find(
                    "platforms: run r7 skipped, no failed job started (cannot_run), "
                        .. "so it reads unknown",
                    1,
                    true
                ),
                out
            )
        end)
    end)

    test("with freeze_on_red, land refuses a run with a real failure beside a refusal", function()
        with_trigger_ci(nil, function(stubs: string)
            local project = jj_project(FREEZE_SETTING)
            set_runs(stubs, project, "failed")
            set_jobs(stubs, REFUSED_JOB .. "," .. FAILED_JOB)
            local id = verified_card(project)
            refused(project, id, { "Trunk is red and `freeze_on_red` is set" })
        end)
    end)

    ---Label a new card `trunk-blocker` as a lead does, verify it and approve it.
    local function blocker_card(project)
        local id = new_card(project)
        must(dev(project, {
            "board",
            "label",
            id,
            "+" .. board.TRUNK_BLOCKER,
            "--reason",
            "trunk is red",
        }, { DEV_AGENT = LEAD }))
        to_verify(project, id)
        approve(project, id)
        return id
    end

    local UNCHECKED = "The freeze could not be checked and `freeze_on_red` is set: "
    local BLOCKER_HINT = "Only a card labelled `trunk-blocker` lands past the freeze"
    local FETCH_CAUSE = "Trunk could not be fetched or read."
    local CI_CAUSE = "Trigger runs could not be read from ci."
    local CONFIG_CAUSE = "The `jj` command could not list .dev/config.toml at trunk."

    test("with freeze_on_red, land lands a trunk-blocker card past a red run", function()
        with_trigger_ci(nil, function(stubs: string)
            local project = jj_project(FREEZE_SETTING)
            set_runs(stubs, project, "failed")
            local id = blocker_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test(
        "with freeze_on_red, land refuses naming the cause when ci cannot list pipelines",
        function()
            with_trigger_ci(nil, function(stubs: string)
                -- Take ci down under a red run
                local project = jj_project(FREEZE_SETTING)
                set_runs(stubs, project, "failed")
                local id = verified_card(project)
                assert(fs.write(stubs .. "/down", ""), "write failed")

                -- Refuse naming the ci cause and the label that lands past it
                refused(project, id, { UNCHECKED .. CI_CAUSE, BLOCKER_HINT }, {
                    LAND_TRUNK = LAND_TRUNK_KEEP,
                })
            end)
        end
    )

    test(
        "with freeze_on_red, land lands a trunk-blocker card when ci cannot list pipelines",
        function()
            with_trigger_ci(nil, function(stubs: string)
                local project = jj_project(FREEZE_SETTING)
                set_runs(stubs, project, "failed")
                local id = blocker_card(project)
                assert(fs.write(stubs .. "/down", ""), "write failed")
                local out, code = dev(
                    project,
                    { "board", "land", id },
                    { LAND_TRUNK = LAND_TRUNK_KEEP }
                )
                eq(code, 0, out)
            end)
        end
    )

    ---Refuse the freeze's own fetch twice, once ci has listed its pipelines.
    local function fetch_env(stubs)
        return {
            LAND_TRUNK = LAND_TRUNK_KEEP,
            FETCH_REFUSALS = "2",
            FETCH_COUNT = support.tempdir() .. "/count.log",
            FETCH_ARMED = stubs .. "/listed",
        }
    end

    test(
        "with freeze_on_red, land refuses naming the cause when trunk cannot be fetched",
        function()
            with_trigger_ci(nil, function(stubs: string)
                local project = jj_project(FREEZE_SETTING)
                set_runs(stubs, project, "failed")
                local id = verified_card(project)

                -- Refuse naming the fetch cause and the label that lands past it
                refused(project, id, { UNCHECKED .. FETCH_CAUSE, BLOCKER_HINT }, fetch_env(stubs))
            end)
        end
    )

    test(
        "with freeze_on_red, land refuses naming the cause when trunk's config is unreadable",
        function()
            with_trigger_ci(nil, function(stubs: string)
                -- Fail every jj call that names the config file
                local project = jj_project(FREEZE_SETTING)
                set_runs(stubs, project, "failed")
                local id = verified_card(project)

                -- Refuse naming the config cause and the label that lands past it
                refused(project, id, { UNCHECKED .. CONFIG_CAUSE, BLOCKER_HINT }, {
                    LAND_TRUNK = LAND_TRUNK_KEEP,
                    LOG_FAIL_AT = TRUNK_CONFIG_FILESET,
                })
            end)
        end
    )

    test(
        "with freeze_on_red, a trunk-blocker card meets no freeze when the config is unreadable",
        function()
            with_trigger_ci(nil, function(stubs: string)
                -- Fail every jj call that names the config file
                local project = jj_project(FREEZE_SETTING)
                set_runs(stubs, project, "failed")
                local id = blocker_card(project)

                -- Expect only the land's own trunk-read refusal, with no freeze sentence
                local out = refused(project, id, { CONFIG_CAUSE }, {
                    LAND_TRUNK = LAND_TRUNK_KEEP,
                    LOG_FAIL_AT = TRUNK_CONFIG_FILESET,
                })
                eq(out:find("could not be checked", 1, true), nil, out)
            end)
        end
    )

    test("with freeze_on_red, land goes on when the working copy lacks trunk's tip", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Verify a card and fail the run at the trunk commit the working copy holds
            local project = jj_project(FREEZE_SETTING)
            set_runs(stubs, project, "failed")
            local id = verified_card(project)

            -- Stage a trunk commit that lands on the remote as the freeze fetches
            local side = support.tempdir() .. "/side"
            must(
                dev_os.run(
                    { "git", "clone", "-q", "--branch", "master", project.bare, side },
                    { stdout = "null", stderr = "null" }
                )
            )
            support.git(side, "commit", "-q", "--allow-empty", "-m", "ahead")
            local out = dev(project, { "board", "land", id }, {
                LAND_TRUNK = LAND_TRUNK_KEEP,
                FETCH_ARMED = stubs .. "/listed",
                FETCH_ADVANCE = side,
            })

            -- Expect no unchecked refusal and no line from the pass that saw the stale copy
            eq(out:find("could not be checked", 1, true), nil, out)
            eq(out:find("was not checked", 1, true), nil, out)
            eq(out:find("does not hold trunk", 1, true), nil, out)

            -- Expect the pass after the rebase, which holds the tip, to refuse for the red run
            ok(out:find("Trunk is red and `freeze_on_red` is set", 1, true), out)
            eq(landed_calls(project.log), "")
        end)
    end)

    test("without freeze_on_red, an unreadable trunk config refuses with no freeze line", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Fail every jj call that names the config file, with the key unset
            local project = jj_project()
            set_runs(stubs, project, "failed")
            local id = verified_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP, LOG_FAIL_AT = TRUNK_CONFIG_FILESET }
            )

            -- Expect the trunk-read refusal and no freeze line
            eq(code, 1, out)
            ok(out:find("could not list .dev/config.toml at trunk", 1, true), out)
            eq(out:find("could not be checked", 1, true), nil, out)
        end)
    end)

    local EARLY_JOB = "test:linux:1"
    local LATE_JOB = "test:freebsd:2"
    local RUNNING = "running"
    local PASSED = "passed"
    local FAILED = "failed"
    local QUEUED = "queued"

    local function set_run_list(stubs, project, runs)
        -- List the runs newest first, each at the commit trunk holds
        local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
        local listed = {}
        for i, run in ipairs(runs) do
            listed[i] = `\{"run":"{run[1]}","commit":"{trunk}","status":"{run[2]}"}`
        end
        assert(
            fs.write(stubs .. "/runs.json", `\{"runs":[{table.concat(listed, ",")}]}`),
            "write failed"
        )
        return trunk
    end

    test("with freeze_on_red, a newer running run does not lift a failed one's stop", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Put a running run above a failed one
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk = set_run_list(stubs, project, { { "r8", RUNNING }, { "r7", FAILED } })

            -- Refuse naming the failed run, not the running one
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8),
            })
        end)
    end)

    test("with freeze_on_red, a newer passed run lifts the stop of a failed one", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Put a passed run above a failed one and expect the land to go on
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            set_run_list(stubs, project, { { "r8", PASSED }, { "r7", FAILED } })
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    local SETUP_FAILED = "setup_failed"
    local RERUN = "rerun"
    local BISECT = "bisect"
    local FAILED_STEP = '{"step":1,"state":"failed","exit_code":100}'
    local ENDINGS = {
        setup = `"cause":"{SETUP_FAILED}","steps":[]`,
        step = `"cause":null,"steps":[{FAILED_STEP}]`,
        cause_and_step = `"cause":"{SETUP_FAILED}","steps":[{FAILED_STEP}]`,
        no_cause_no_step = '"cause":null,"steps":[]',
    }

    ---Write the record `ci ps r7 --json` prints, with one failed job ending the given way.
    local function set_failure(stubs, how)
        local ended = ENDINGS[how]
        local failed = `\{"job":"{LATE_JOB}","state":"failed",{ended},"started_at":1}`
        local passed = `\{"job":"{EARLY_JOB}","state":"passed","cause":null,"started_at":1}`
        local record = `\{"run":"r7","status":"failed","jobs":[{passed},{failed}]}`
        assert(fs.write(stubs .. "/run.json", record), "write failed")
    end

    ---Write one listed run with its follow link and the state of each job it holds.
    local function listed_run(id, commit, status, follow, jobs)
        local states = {}
        for i, job in ipairs(jobs) do
            states[i] = `\{"job":"{job[1]}","state":"{job[2]}"}`
        end
        return `\{"run":"{id}","commit":"{commit}","status":"{status}","follow":{follow},`
            .. `"jobs":[{table.concat(states, ",")}]}`
    end

    ---Put the listed runs in the pipeline's run list, newest first.
    local function set_listed(stubs, runs)
        assert(fs.write(stubs .. "/runs.json", `\{"runs":[{table.concat(runs, ",")}]}`))
    end

    ---Make the failed run r7 at trunk, with one passed and one failed job.
    local function red_run(project)
        local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
        local failed = listed_run("r7", trunk, FAILED, "null", {
            { EARLY_JOB, "passed" },
            { LATE_JOB, "failed" },
        })
        return trunk, failed
    end

    test("with freeze_on_red, a same-commit rerun of the failed jobs lifts the stop", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Rerun the failed job at the same commit and pass it
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk, failed = red_run(project)
            local rerun = `\{"run":"r7","kind":"{RERUN}","cause":"a setup failure"}`
            set_listed(
                stubs,
                { listed_run("r8", trunk, PASSED, rerun, { { LATE_JOB, "passed" } }), failed }
            )
            set_failure(stubs, "setup")

            -- Expect the land to go on
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    ---Pass the failed job in a same-commit rerun and refuse the land, naming the red run.
    ---
    ---The record of r7 ends its failed job the given way, and none is written for nil.
    local function refuses_after_rerun(how, failed_states)
        with_trigger_ci(nil, function(stubs: string)
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
            local failed = listed_run("r7", trunk, FAILED, "null", failed_states)
            local rerun = `\{"run":"r7","kind":"{RERUN}","cause":"a setup failure"}`
            local passes = { { EARLY_JOB, "passed" }, { LATE_JOB, "passed" } }
            set_listed(stubs, { listed_run("r8", trunk, PASSED, rerun, passes), failed })
            if how then
                set_failure(stubs, how)
            end
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8),
            })
        end)
    end

    local ONE_FAILED = { { EARLY_JOB, "passed" }, { LATE_JOB, "failed" } }

    test(
        "with freeze_on_red, a rerun that passes a job that failed in a step keeps the stop",
        function()
            refuses_after_rerun("step", ONE_FAILED)
        end
    )

    test(
        "with freeze_on_red, a rerun keeps the stop unless the cause is set and no step ran",
        function()
            refuses_after_rerun("cause_and_step", ONE_FAILED)
            refuses_after_rerun("no_cause_no_step", ONE_FAILED)
        end
    )

    test("with freeze_on_red, a rerun keeps the stop when ci cannot read the failed run", function()
        refuses_after_rerun(nil, ONE_FAILED)
    end)

    test("with freeze_on_red, a rerun keeps the stop for a run with an interrupted job", function()
        refuses_after_rerun("setup", { { EARLY_JOB, "interrupted" }, { LATE_JOB, "failed" } })
    end)

    test("with freeze_on_red, a rerun of a rerun lifts the stop once every job passed", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Fail both jobs, pass one in the first rerun and the other in the second
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
            local failed = listed_run("r7", trunk, FAILED, "null", {
                { EARLY_JOB, "failed" },
                { LATE_JOB, "failed" },
            })
            local first = listed_run("r8", trunk, FAILED, `\{"run":"r7","kind":"{RERUN}"}`, {
                { EARLY_JOB, "passed" },
                { LATE_JOB, "failed" },
            })
            local second = listed_run("r9", trunk, PASSED, `\{"run":"r8","kind":"{RERUN}"}`, {
                { LATE_JOB, "passed" },
            })
            set_listed(stubs, { second, first, failed })
            local setup = ENDINGS.setup .. ',"started_at":1'
            local record = `\{"run":"r7","status":"failed","jobs":[`
                .. `\{"job":"{EARLY_JOB}","state":"failed",{setup}},`
                .. `\{"job":"{LATE_JOB}","state":"failed",{setup}}]}`
            assert(fs.write(stubs .. "/run.json", record), "write failed")
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test("with freeze_on_red, a rerun that passes only some failed jobs keeps the stop", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Fail both jobs and pass only one of them in the rerun
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
            local failed = listed_run("r7", trunk, FAILED, "null", {
                { EARLY_JOB, "failed" },
                { LATE_JOB, "failed" },
            })
            local rerun = `\{"run":"r7","kind":"{RERUN}"}`
            local partial = listed_run("r8", trunk, FAILED, rerun, {
                { EARLY_JOB, "passed" },
                { LATE_JOB, "failed" },
            })
            set_listed(stubs, { partial, failed })

            -- Refuse naming the red run
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8),
            })
        end)
    end)

    test("with freeze_on_red, a bisect probe that passes the failed job keeps the stop", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Pass the failed job in a bisect probe at the same commit
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk, failed = red_run(project)
            local probe = `\{"run":"r7","kind":"{BISECT}","cause":null}`
            set_listed(
                stubs,
                { listed_run("r8", trunk, PASSED, probe, { { LATE_JOB, "passed" } }), failed }
            )
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8),
            })
        end)
    end)

    test("with freeze_on_red, a rerun at another commit keeps the stop", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Pass the failed job in a rerun that tested the commit before trunk
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local trunk, failed = red_run(project)
            local older = string.rep("a", #trunk)
            local rerun = `\{"run":"r7","kind":"{RERUN}","cause":"a setup failure"}`
            set_listed(
                stubs,
                { listed_run("r8", older, PASSED, rerun, { { LATE_JOB, "passed" } }), failed }
            )
            refused(project, id, {
                "Trunk is red and `freeze_on_red` is set",
                "platforms pipeline's run r7 failed at " .. trunk:sub(1, 8),
            })
        end)
    end)

    test("with freeze_on_red, land lands when only a queued run exists", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Leave the pipeline with one queued run and no finished one
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            set_run_list(stubs, project, { { "r8", QUEUED } })
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )

            -- Expect the land to go on with no freeze line
            eq(code, 0, out)
            eq(out:find("could not be checked", 1, true), nil, out)
        end)
    end)

    test("with freeze_on_red, land lands once the newest trigger run is green", function()
        with_trigger_ci(nil, function(stubs: string)
            local project = jj_project(FREEZE_SETTING)
            set_runs(stubs, project, "passed")
            local id = verified_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test("with freeze_on_red, land ignores a red run of a commit trunk does not hold", function()
        with_trigger_ci(trigger_runs("failed"), function()
            local project = jj_project(FREEZE_SETTING)
            local id = verified_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    test("without freeze_on_red, land lands past a red trigger run", function()
        with_trigger_ci(nil, function(stubs: string)
            local project = jj_project()
            set_runs(stubs, project, "failed")
            local id = verified_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    local function list_platforms(stubs, on)
        assert(
            fs.write(
                stubs .. "/pipelines.json",
                '{"name":"platforms","pipeline":"/p/.ci/platforms.lua","on":' .. on .. "}\n"
            ),
            "write failed"
        )
    end

    test(
        "with freeze_on_red, the freeze passes a red pipeline that only the nightly trigger starts",
        function()
            with_trigger_ci(nil, function(stubs: string)
                -- List the platforms pipeline as nightly only and fail its run at trunk
                local project = jj_project(FREEZE_SETTING)
                list_platforms(stubs, '{"change":false,"nightly":true,"trunk":false}')
                set_runs(stubs, project, "failed")
                local id = verified_card(project)

                -- Expect the land to go on with no freeze line
                local out, code = dev(
                    project,
                    { "board", "land", id },
                    { LAND_TRUNK = LAND_TRUNK_KEEP }
                )
                eq(code, 0, out)
                eq(out:find("freeze_on_red", 1, true), nil, out)
            end)
        end
    )

    test(
        "with freeze_on_red, the freeze still holds on a red pipeline the trunk trigger starts",
        function()
            for _, on in ipairs({
                '{"change":false,"nightly":false,"trunk":true}',
                '{"change":false,"nightly":true,"trunk":true}',
            }) do
                with_trigger_ci(nil, function(stubs: string)
                    -- Fail the run of a pipeline the trunk trigger starts, alone or with nightly
                    local project = jj_project(FREEZE_SETTING)
                    list_platforms(stubs, on)
                    set_runs(stubs, project, "failed")
                    local id = verified_card(project)
                    refused(project, id, { "Trunk is red and `freeze_on_red` is set" })
                end)
            end
        end
    )

    test("land ignores a freeze_on_red that only the change sets", function()
        with_trigger_ci(nil, function(stubs: string)
            -- Leave trunk without the key and add it in the card's own working copy
            local project = jj_project()
            set_runs(stubs, project, "failed")
            local path = project.root .. "/.dev/config.toml"
            local text = assert(fs.read(path), "read failed")
            assert(fs.write(path, text .. FREEZE_SETTING), "write failed")
            local id = verified_card(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
        end)
    end)

    local function second_card(project)
        -- Spell out the fields a card needs, outcomes included
        local args = {
            "board",
            "add",
            "Second",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            "1",
        }
        add_outcomes(args)

        -- Add the card and read back its id
        local out = dev(project, args)
        local id = assert(out:match("added (%x+)"), out)

        -- Give it a passing check
        must(dev(project, { "board", "checks", id, "true" }))
        return id
    end

    test("land with two cards on one change moves both to Done with a note", function()
        -- Verify a first card
        local project = jj_project()
        local first = verified_card(project)

        -- Verify a second card from a workspace of its own
        local second = second_card(project)
        to_verify(project, second)
        jj(project.root, "workspace", "rename", second)
        approve(project, second)

        -- Land both cards in one call
        jj(project.root, "workspace", "rename", first)
        local commit = head(project.root)
        local out, code = dev(
            project,
            { "board", "land", first, second },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(code, 0, out)

        -- Find each card done with a landing note
        for _, id in ipairs({ first, second }) do
            local list = comments(project.home, id)
            eq(list[#list].kind, KIND_DONE)
            ok(list[#list].body:find("Landed commit " .. commit:sub(1, 12), 1, true))
            eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        end
    end)

    local function union_pair(project, row)
        -- Add two cards, the second with a row of its own
        local first = new_card(project)
        local second = second_card(project)
        set_row(project, second, row)

        -- Bring both to Verify with their reviews and a claim by the builder
        for _, id in ipairs({ first, second }) do
            to_verify(project, id)
            approve_reviews(project, id)
            must(dev(project, { "board", "take", id, "--as", "dotfiles/builder" }))
        end

        -- Check both in one call as their claimant, then tick every outcome
        local out, code = dev(
            project,
            { "board", "check", first, second },
            { DEV_AGENT = "dotfiles/builder" }
        )
        for _, id in ipairs({ first, second }) do
            tick_all(project, id)
        end
        return first, second, out, code
    end

    ---Environment of a builder who lands
    local BUILDER_LANDS = { DEV_AGENT = "dotfiles/builder", LAND_TRUNK = LAND_TRUNK_KEEP }

    test("land accepts the first card of a pair checked together", function()
        -- Check two cards together and find the union check passed
        local project = jj_project()
        local first, second, out, code = union_pair(project, "echo two")
        eq(code, 0, out)
        local commit = head(project.root)

        -- Land the first card
        out, code = dev(project, { "board", "land", first }, BUILDER_LANDS)
        eq(code, 0, out)

        -- Find it done with a landing note and the second card still in Verify
        local list = comments(project.home, first)
        eq(list[#list].kind, KIND_DONE)
        ok(list[#list].body:find(`Landed commit {commit:sub(1, 12)}`, 1, true), list[#list].body)
        eq(column_of(project.home, first), support.COLUMN_NAME.DONE)
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)
    end)

    test("land accepts the second card of a pair checked together", function()
        -- Check two cards together and find the union check passed
        local project = jj_project()
        local first, second, out, code = union_pair(project, "echo two")
        eq(code, 0, out)
        local commit = head(project.root)

        -- Land the second card from the workspace named for it
        jj(project.root, "workspace", "rename", second)
        out, code = dev(project, { "board", "land", second }, BUILDER_LANDS)
        eq(code, 0, out)

        -- Find it done with a landing note and the first card still in Verify
        local list = comments(project.home, second)
        eq(list[#list].kind, KIND_DONE)
        ok(list[#list].body:find(`Landed commit {commit:sub(1, 12)}`, 1, true), list[#list].body)
        eq(column_of(project.home, second), support.COLUMN_NAME.DONE)
        eq(column_of(project.home, first), board.DEFAULT_NAMES.verify)
    end)

    test("land refuses a union-checked card whose own row failed and lands the other", function()
        -- Check two cards together with a failing row on the second
        local project = jj_project()
        local first, second, out, code = union_pair(project, "false")
        eq(code, 1, out)

        -- Refuse the second card and name its failed row
        jj(project.root, "workspace", "rename", second)
        refused(project, second, {
            `Card {second} cannot land for these reasons.`,
            "did not pass every row. Row 1, `false`, ended with fail.",
        }, BUILDER_LANDS)
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)

        -- Land the first card, whose own row passed
        jj(project.root, "workspace", "rename", first)
        out, code = dev(project, { "board", "land", first }, BUILDER_LANDS)
        eq(code, 0, out)
        eq(column_of(project.home, first), support.COLUMN_NAME.DONE)
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)
    end)

    test("land with a second card that fails its rules lands nothing", function()
        -- Verify one card
        local project = jj_project()
        local first = verified_card(project)

        -- Bring a second card to Verify without its reviews
        local second = second_card(project)
        to_verify(project, second)

        -- Land both in one call and refuse the pair
        local out, code = dev(
            project,
            { "board", "land", first, second },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(code, 1, out)
        ok(out:find("cannot land", 1, true), out)

        -- Leave both cards in Verify with nothing landed
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, first), board.DEFAULT_NAMES.verify)
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)
    end)

    test("land names the same card twice and lands nothing", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Land it while naming it twice
        local out, code = dev(project, { "board", "land", id, id })
        eq(code, 2, out)
        ok(out:find("twice", 1, true), out)

        -- Leave the card in Verify with nothing landed
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
    end)

    local function holding_pair(project, row)
        -- Hold the next landing for a card in Review while its check runs
        local first = new_card(project)
        if row then
            set_row(project, first, row)
        end
        to_review(project, first)
        local out, code = dev(project, { "board", "check", first, "--hold" })

        -- Bring a second card to Verify in its own workspace
        local second = second_card(project)
        to_verify(project, second)
        jj(project.root, "workspace", "rename", second)
        approve(project, second)
        return first, second, out, code
    end

    local function hold_notes(project, id)
        local found = {}
        for _, comment in ipairs(comments(project.home, id)) do
            if comment.body:find(HOLD_NOTE, 1, true) == 1 then
                found[#found + 1] = comment
            end
        end
        return found
    end

    test("land refuses while another card holds the next landing", function()
        -- Let a first card hold the landing and a second card come to land
        local project = jj_project()
        local first, second, out, code = holding_pair(project)
        eq(code, 0, out)

        -- Refuse the second card with a sentence naming the holder
        local landed, landed_code = dev(project, { "board", "land", second })
        eq(landed_code, 1, landed)
        ok(landed:find(`Card {second} cannot land.`, 1, true), landed)
        ok(landed:find(`Card {first} holds the next landing`, 1, true), landed)

        -- Push nothing and leave the card in Verify
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)
    end)

    test("land goes through once the hold on another card has lapsed", function()
        -- Let a first card hold the landing
        local project = jj_project()
        local first, second = holding_pair(project)

        -- Move the hold's expiry into the past
        local doc = board_doc(project.home)
        for _, card in ipairs(doc.cards) do
            for _, comment in ipairs(card.comments or {}) do
                if comment.body:find(`{HOLD_NOTE} holder=`, 1, true) == 1 then
                    local past = store.stamp(store.now() - SHORT_CLAIM_SECONDS)
                    comment.body = comment.body:gsub("expires=%S+", `expires={past}`)
                end
            end
        end
        assert(fs.write(support.board_file(project.home, "mine"), json.encode(doc)), "write failed")
        eq(#hold_notes(project, first), 1)

        -- Land the second card past the lapsed hold
        local out, code = dev(
            project,
            { "board", "land", second },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(code, 0, out)
        eq(column_of(project.home, second), support.COLUMN_NAME.DONE)
    end)

    test("a failed check gives the hold back so another card lands", function()
        -- Hold the landing for a card whose check fails
        local project = jj_project()
        local first, second, out, code = holding_pair(project, "false")
        eq(code, 1, out)

        -- Find the release note after the hold
        local notes = hold_notes(project, first)
        eq(#notes, 2)
        ok(notes[2].body:find(`{HOLD_NOTE} released`, 1, true) == 1, notes[2].body)

        -- Land the second card
        local landed, landed_code = dev(
            project,
            { "board", "land", second },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(landed_code, 0, landed)
    end)

    test("a card that lands gives its own hold back", function()
        -- Hold the landing for a card that is ready to land
        local project = jj_project()
        local id = verified_card(project)
        must(dev(project, { "board", "check", id, "--hold" }))
        eq(#hold_notes(project, id), 1)

        -- Land it past its own hold and find the release written
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        local notes = hold_notes(project, id)
        eq(#notes, 2)
        ok(notes[2].body:find(`{HOLD_NOTE} released`, 1, true) == 1, notes[2].body)
    end)

    test("a card that lands with the holder is not refused by its hold", function()
        -- Hold the landing for a first card and bring a second card to Verify
        local project = jj_project()
        local first = verified_card(project)
        must(dev(project, { "board", "check", first, "--hold" }))
        local second = second_card(project)
        to_verify(project, second)
        jj(project.root, "workspace", "rename", second)
        approve(project, second)

        -- Land both in one call past the hold
        jj(project.root, "workspace", "rename", first)
        local out, code = dev(
            project,
            { "board", "land", first, second },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(code, 0, out)
        eq(column_of(project.home, second), support.COLUMN_NAME.DONE)
    end)

    test("check refuses hold on a card that is not in Review or Verify", function()
        -- Ask a card still in Ready to hold
        local project = jj_project()
        local id = new_card(project)
        local out, code = dev(project, { "board", "check", id, "--hold" })

        -- Refuse it and post no hold
        eq(code, 1, out)
        ok(out:find("A hold counts only in", 1, true), out)
        eq(#hold_notes(project, id), 0)
    end)

    test("a land refused by a hold keeps the turn a caller took with turn", function()
        -- Hold the landing for a first card and take the turn for the second
        local project = jj_project()
        local first, second = holding_pair(project)
        must(dev(project, { "board", "turn", second }))

        -- Refuse the second card and say the turn stays held
        local out, code = dev(project, { "board", "land", second })
        eq(code, 1, out)
        ok(out:find(`Card {first} holds the next landing`, 1, true), out)
        ok(out:find("stays held", 1, true), out)

        -- Find the turn still held to give back
        out, code = dev(project, { "board", "turn", second, "--release" })
        eq(code, 0, out)
        ok(out:find("Gave back the landing turn", 1, true), out)
    end)

    test("a later check without hold that fails gives the hold back", function()
        -- Give the card a row that passes while a marker file exists
        local project = jj_project()
        local id = new_card(project)
        local marker = support.tempdir() .. "/marker"
        assert(fs.write(marker, "x"), "write failed")
        set_row(project, id, "test -f " .. marker)
        to_review(project, id)

        -- Hold the landing through a passing check
        must(dev(project, { "board", "check", id, "--hold" }))
        eq(#hold_notes(project, id), 1)

        -- Fail a plain check at a new commit once the marker is gone and find the hold given back
        must(dev_os.run({ "rm", marker }))
        assert(fs.write(project.root .. "/later.txt", "later\n"), "write failed")
        local out, code = dev(project, { "board", "check", id })
        eq(code, 1, out)
        local notes = hold_notes(project, id)
        eq(#notes, 2)
        ok(notes[2].body:find(`{HOLD_NOTE} released`, 1, true) == 1, notes[2].body)
    end)

    test("check refuses hold without DEV_AGENT", function()
        -- Ask for a hold with no caller name
        local project = jj_project()
        local id = new_card(project)
        to_review(project, id)
        local out, code = dev(project, { "board", "check", id, "--hold" }, { DEV_AGENT = "" })

        -- Refuse it as a usage error and post no hold
        eq(code, 2, out)
        ok(out:find("DEV_AGENT", 1, true), out)
        eq(#hold_notes(project, id), 0)
    end)

    test("check refuses hold with run", function()
        -- Ask for a hold on a recording of an earlier run
        local project = jj_project()
        local id = new_card(project)
        local out, code = dev(project, { "board", "check", id, "--hold", "--run", "abc123" })

        -- Refuse it as a usage error and post no hold
        eq(code, 2, out)
        ok(out:find("--hold", 1, true), out)
        eq(#hold_notes(project, id), 0)
    end)

    test("check refuses hold with expect-fail", function()
        -- Ask for a hold on a baseline run
        local project = jj_project()
        local id = new_card(project)
        local out, code = dev(project, { "board", "check", id, "--hold", "--expect-fail" })

        -- Refuse it as a usage error and post no hold
        eq(code, 2, out)
        ok(out:find("--hold", 1, true), out)
        eq(#hold_notes(project, id), 0)
    end)

    test("land runs jj land with DEV_BOARD_LAND=1 so the jj guard lets it through", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Find the guard variable on the confirmed jj land
        ok(landed_calls(project.log):find("land --yes", 1, true), landed_calls(project.log))
        ok(landed_calls(project.log):find("DEV_BOARD_LAND=1", 1, true), landed_calls(project.log))
    end)

    test("an old-shape claimant still checks and lands its claimed card", function()
        -- Verify a card and claim it under an old-shape name
        local project = jj_project()
        local id = verified_card(project)
        local old = "dotfiles/implementer/38f0e013/1"
        local backend, restore = board_at(project.home)
        local cards = assert(backend:cards())
        for _, card in ipairs(cards) do
            if card.id:sub(1, #id) == id then
                assert(backend:claim(card.id, old, { ttl = 3600, lease = true }))
            end
        end
        restore()

        -- Check the card as that claimant
        local as_old = { DEV_AGENT = old, LAND_TRUNK = LAND_TRUNK_KEEP }
        local out, code = dev(project, { "board", "check", id }, as_old)
        eq(code, 0, out)

        -- Land it as that claimant
        out, code = dev(project, { "board", "land", id }, as_old)
        eq(code, 0, out)
        ok(out:find("landed " .. id, 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("land refuses a card in Review and names Verify", function()
        -- Bring a card to Review with its reviews and a check
        local project = jj_project()
        local id = new_card(project)
        to_review(project, id)
        for number = 1, 2 do
            local args = { "board", "outcome", id, "--tick", tostring(number), "--as", "verifier" }
            must(dev(project, args))
        end
        approve_reviews(project, id)
        must(dev(project, { "board", "check", id }))

        -- Refuse to land it and name the Verify stage
        refused(project, id, { "It is in Review, and only a card in Verify lands." })

        -- Leave the card in Review
        eq(column_of(project.home, id), support.COLUMN_NAME.REVIEW)
    end)

    test("land refuses a card in In Progress and names the move to Review", function()
        -- Put a card in In Progress
        local project = jj_project()
        local id = new_card(project)
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }))

        -- Refuse to land it and name the move to Review for that card
        local move = `Move it to Review with \`dev board move {id:sub(1, 8)} review\`.`
        local out = refused(
            project,
            id,
            { "It is in In Progress, and only a card in Verify lands. " .. move }
        )

        -- Keep the other reasons beside it
        ok(out:find("3 of 3 outcomes are unticked", 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.PROGRESS)
    end)

    test("land refuses a repo that names its own land command and pushes nothing", function()
        -- Verify a card in a repo that names its own land command
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            'command = "dev release land"',
            "",
        }, "\n"))
        local id = verified_card(project)

        -- Refuse to land it and name that command
        local out = refused(project, id, { "`dev release land`", "refuses to land card" })

        -- Leave the card in Verify and point at the command
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
        eq(out:find("Run `dev release land` instead.", 1, true) ~= nil, true)
    end)

    test("land still lands a repo whose land command is empty", function()
        -- Verify a card in a repo whose land command is empty
        local project = jj_project(table.concat({ "", "[board.land]", 'command = ""', "" }, "\n"))
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Move the card to Done
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("land moves a verified card to Release when the project deploys", function()
        -- Verify a card in a project that deploys
        local project = jj_project(table.concat({ "", "[board.land]", "deploys = true", "" }, "\n"))
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("and moved it to Release", 1, true), out)

        -- Leave a done note that waits for the deploy
        local list = comments(project.home, id)
        eq(list[#list].kind, KIND_DONE)
        ok(list[#list].body:find("waits in Release for the deploy", 1, true), list[#list].body)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land moves a card into the gate column when the project does not deploy", function()
        -- Verify a card on a board that flags Release gate pending, in a project that never deploys
        local project = jj_project()
        local id = verified_card(project)
        support.flag_gate(support.board_file(project.home, "mine"), support.COLUMN_NAME.RELEASE)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("and moved it to Release", 1, true), out)

        -- Leave a done note that waits for the trunk runs and not for a deploy
        local list = comments(project.home, id)
        eq(list[#list].kind, KIND_DONE)
        ok(list[#list].body:find("waits in Release for its trunk runs.", 1, true), list[#list].body)
        eq(list[#list].body:find("deploy", 1, true), nil)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land moves a card touching only unlisted paths into the gate pending column", function()
        -- Verify a card in a project that deploys only some paths, on a board with a gate column
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            "deploys = true",
            'deployed = ["lib/**"]',
            "",
        }, "\n"))
        local id = verified_card(project)
        support.flag_gate(support.board_file(project.home, "mine"), support.COLUMN_NAME.RELEASE)

        -- Land it through the stub, which no deploy path touches
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Expect the gate column and a note that names no deploy
        local list = comments(project.home, id)
        ok(list[#list].body:find("waits in Release for its trunk runs.", 1, true), list[#list].body)
        eq(list[#list].body:find("deploy", 1, true), nil)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land names the trunk runs and the deploy when the gate column deploys", function()
        -- Verify a card in a project that deploys, on a board with a gate column
        local project = jj_project(DEPLOYS_CONFIG)
        local id = verified_card(project)
        support.flag_gate(support.board_file(project.home, "mine"), support.COLUMN_NAME.RELEASE)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Expect the note to name both waits
        local list = comments(project.home, id)
        ok(list[#list].body:find("for its trunk runs and the deploy.", 1, true), list[#list].body)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land moves a card touching only unlisted paths to Done when it deploys", function()
        -- Verify a card in a project that deploys only some paths
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            "deploys = true",
            'deployed = ["lib/**", "bin/*"]',
            "",
        }, "\n"))
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("and moved it to Done", 1, true), out)

        -- Leave no note about waiting for a deploy
        local list = comments(project.home, id)
        eq(list[#list].body:find("waits in Release", 1, true), nil)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("land moves a card touching a listed path to Release", function()
        -- Verify a card in a project that deploys text files
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            "deploys = true",
            'deployed = ["lib/**", "*.txt"]',
            "",
        }, "\n"))
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("and moved it to Release", 1, true), out)

        -- Move the card to Release
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land moves a verified card to Done when the project does not deploy", function()
        -- Verify a card in a project that does not deploy
        local project = jj_project()
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("and moved it to Done", 1, true), out)

        -- Move the card to Done
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("a card in Release moves to Done once every outcome is ticked", function()
        -- Place a verified card in Release with one outcome unticked
        local project = jj_project()
        local id = verified_card(project)
        support.place(support.board_file(project.home, "mine"), id, support.COLUMN_NAME.RELEASE)
        must(dev(project, { "board", "outcome", id, "--untick", "1" }))

        -- Refuse to move it to Done while an outcome is unticked
        local out, code = dev(project, { "board", "move", id, support.Column.DONE })
        eq(code, 1, out)
        ok(out:find("1 of 3 outcomes are unticked", 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)

        -- Move it to Done once every outcome is ticked
        tick_all(project, id)
        must(dev(project, { "board", "move", id, support.Column.DONE }))
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("a land that rewrites the commit notes the commit on trunk", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = verified_card(project)
        local before = head(project.root)

        -- Land it through a stub that rewrites the commit
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_REWRITE })
        eq(code, 0, out)

        -- Report the commit on trunk, not the old one
        local after =
            jj(project.root, "log", "-r", "master@origin", "--no-graph", "-T", "commit_id")
        ok(before ~= after, "the stub must rewrite the commit")
        ok(out:find("at commit " .. after:sub(1, 12) .. " and moved", 1, true), out)
        eq(out:find(before:sub(1, 12), 1, true), nil, out)

        -- Put the commit on trunk in the done note
        local list = comments(project.home)
        local last = list[#list]
        ok(last.body:find("Landed commit " .. after:sub(1, 12), 1, true), last.body)
        eq(last.body:find(before:sub(1, 12), 1, true), nil, last.body)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test(
        "a land whose trunk cannot be read notes the earlier commit and still reaches Done",
        function()
            -- Verify a card and note its commit
            local project = jj_project()
            local id = verified_card(project)
            local commit = head(project.root)

            -- Land it with no stub to move trunk
            local out, code = dev(project, { "board", "land", id })
            eq(code, 0, out)
            ok(out:find("at commit " .. commit:sub(1, 12), 1, true), out)
            ok(out:find("trunk could not be read", 1, true), out)

            -- Put the earlier commit in the done note and reach Done
            local list = comments(project.home)
            local last = list[#list]
            eq(last.kind, KIND_DONE)
            ok(last.body:find(commit:sub(1, 12), 1, true), last.body)
            ok(last.body:find("may differ", 1, true), last.body)
            eq(column_of(project.home), support.COLUMN_NAME.DONE)
        end
    )

    test(
        "land verdict refuses needs-work and minor, names the reviewer, and accepts clean",
        function()
            -- Verify a card and a way to record reviews on it
            local project = jj_project()
            local id = verified_card(project)
            local function judge(by, verdict)
                must(record_review(project, id, { by = by, verdict = verdict }))
            end

            -- Refuse once a reviewer says needs-work, naming them
            judge("picky", "needs-work")
            refused(project, id, { "code review by picky", "needs-work" })

            -- Refuse a later review that says minor, naming the verdict
            judge("kind", "minor")
            refused(project, id, { "code review by kind", "says minor" })

            -- Land once a later review says clean
            judge("fine", "clean")
            local out, code = dev(project, { "board", "land", id })
            eq(code, 0, out)
            eq(column_of(project.home), support.COLUMN_NAME.DONE)
        end
    )

    test(
        "land accepts a minor test review once a clean test recheck follows at its commit",
        function()
            -- Record a minor test review at the commit that would land
            local project = jj_project()
            local id = verified_card(project)
            must(
                record_review(project, id, { kind = "test", by = "test-picky", verdict = "minor" })
            )
            refused(project, id, { "test review by test-picky", "says minor" })

            -- Land with no fresh test review once the test recheck is clean
            must(record_review(project, id, { kind = "recheck", of = "test", by = "test-again" }))
            local out, code = dev(project, { "board", "land", id })
            eq(code, 0, out)
            eq(column_of(project.home), support.COLUMN_NAME.DONE)
        end
    )

    test("land refuses a needs-work or minor style review and recheck of either kind", function()
        local cases = {
            { kind = "style", by = "style-picky", label = "style review" },
            {
                kind = "recheck",
                of = "code",
                by = "code-recheck-picky",
                label = "recheck review of code",
            },
            {
                kind = "recheck",
                of = "style",
                by = "style-recheck-picky",
                label = "recheck review of style",
            },
        }
        for _, verdict in ipairs({ review.Verdict.NEEDS_WORK, review.Verdict.MINOR }) do
            for _, case in ipairs(cases) do
                local project = jj_project(REQUIRE_RECHECK)
                local id = verified_card(project)
                must(
                    record_review(
                        project,
                        id,
                        { kind = case.kind, of = case.of, by = case.by, verdict = verdict }
                    )
                )
                refused(project, id, { case.label .. " by " .. case.by, "says " .. verdict })
            end
        end
    end)

    test("a failed jj land leaves the card in Verify and exits non-zero", function()
        -- Verify a card and count its comments
        local project = jj_project()
        local id = verified_card(project)
        local before = #comments(project.home)

        -- Land it through a stub whose jj land fails
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_CODE = "1", LAND_MSG = "boom" }
        )

        -- Report the failure and that land was attempted
        eq(code, 1, out)
        ok(out:find("stays in Verify", 1, true) and out:find("boom", 1, true), out)
        ok(landed_calls(project.log):find("land", 1, true))

        -- Add no comment and leave the card in Verify
        eq(#comments(project.home), before)
        eq(column_of(project.home), support.COLUMN_NAME.VERIFY)
    end)

    test("land names every missing condition and runs nothing", function()
        local project = jj_project()
        local id = new_card(project)
        refused(project, id, {
            "It is in Backlog, and only a card in Verify lands.",
            "3 of 3 outcomes are unticked",
            "No code review of change",
            "No style review of change",
            "No run of `dev board check`",
        })
    end)

    test("land refuses another claimant's card", function()
        -- Add a card and claim it as the builder
        local project = jj_project()
        local id = new_card(project)
        must(dev(project, { "board", "take", id, "--as", "dotfiles/builder" }))

        -- Refuse to land it as the lander
        refused(project, id, { "claimed by dotfiles/builder", "not dotfiles/lander" })

        -- Give the claim back
        must(dev(project, { "board", "release", id }))
    end)

    test("land succeeds after a take --from handoff", function()
        -- Verify a card and claim it as the builder
        local project = jj_project()
        local id = verified_card(project)
        must(dev(project, { "board", "take", id, "--as", "dotfiles/builder" }))

        -- Refuse to land it as the lander
        refused(project, id, { "claimed by dotfiles/builder", "not dotfiles/lander" })

        -- Take the claim over from the builder
        must(dev(project, { "board", "take", id, "--from", "dotfiles/builder" }))
        eq(claim_of(project.home, id).claimant, "dotfiles/lander")

        -- Land the card
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("landed " .. id, 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("a claimed card's review comes from another name, never its claimant", function()
        -- Claim a card as the builder and count its comments
        local project = jj_project()
        local id = new_card(project)
        must(dev(project, { "board", "take", id, "--as", "dotfiles/builder" }))
        local before = #comments(project.home, id)

        -- Refuse every kind of review that the claimant names itself as the reviewer of
        for _, kind in ipairs({ "code", "style", "recheck" }) do
            local out, code = record_review(project, id, { kind = kind, by = "dotfiles/builder" })
            eq(code, 1, out)
            ok(out:find("A reviewer other than dotfiles/builder must record it", 1, true), out)
        end

        -- Refuse every kind that the claimant records under another name
        for _, kind in ipairs({ "code", "style", "recheck" }) do
            local out, code = record_review(project, id, { kind = kind, env = "dotfiles/builder" })
            eq(code, 1, out)
            ok(out:find("dotfiles/builder cannot record a review by rev", 1, true), out)
        end

        -- Leave the card's comments as they were
        eq(#comments(project.home, id), before)

        -- Accept a review from another name
        must(record_review(project, id))
        local list = comments(project.home, id)
        eq(#list, before + 1)
        ok(list[#list].body:find("dev-review: kind=code by=rev", 1, true), list[#list].body)
    end)

    test("land refuses a working copy that is empty or undescribed", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Refuse a working copy with no description
        jj(project.root, "describe", "-m", "")
        refused(project, id, { "has no description" })

        -- Refuse an empty working copy
        jj(project.root, "describe", "-m", "feat: work")
        jj(project.root, "new", "-m", "next")
        refused(project, id, { "is empty" })
    end)

    test("land refuses a description that fails the prose check", function()
        -- Verify a card whose check ran at a clean description
        local project = jj_project()
        local id = verified_card(project)

        -- Reword it to hold a semicolon and a foreign trailer, which keeps the check
        jj(
            project.root,
            "describe",
            "-m",
            "feat: work again\n\nRun it; stop.\n\nSigned-off-by: X <a@b.c>\n"
        )

        -- Refuse it and name each hit with the advice
        local out = refused(project, id, {
            "The description fails the prose check at line 3: semicolon",
            "The description fails the prose check at line 5: foreign trailer",
            "land refuses it",
            "End the sentence",
        })
        eq(out:find("No run of `dev board check`", 1, true), nil, out)

        -- Land it once the description follows the rules
        jj(project.root, "describe", "-m", "feat: work again\n\nRun it and stop.\n")
        local landed, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, landed)
    end)

    test("land refuses a commit whose description cannot be read", function()
        -- Verify a card and make the description read fail
        local project = jj_project()
        local id = verified_card(project)

        -- Refuse it and name the unreadable description
        refused(project, id, { "The description of the commit could not be read" }, {
            LOG_FAIL_AT = "description",
        })
    end)

    test("land does not refuse on the advice only rules", function()
        -- Verify a card and reword it to hold a gate word, an as reason and a vague recency
        local project = jj_project()
        local id = verified_card(project)
        jj(
            project.root,
            "describe",
            "-m",
            "feat: work again\n\nThe gate runs first, as it was recently slow.\n"
        )

        -- Check it and see each hit print as advice
        local checked_out, checked_code = dev(project, { "board", "check", id })
        eq(checked_code, 0, checked_out)
        local Rule = prose.Rule
        for _, rule in ipairs({ Rule.GATE_WORD, Rule.AS_REASON, Rule.VAGUE_RECENCY }) do
            ok(checked_out:find(rule, 1, true), checked_out)
        end
        ok(checked_out:find("and land refuses 0", 1, true), checked_out)
        eq(checked_out:find("land refuses it", 1, true), nil, checked_out)

        -- Land it
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("a check run at an older commit or with a failing row does not count", function()
        -- Verify a card and change its work after the check
        local project = jj_project()
        local id = verified_card(project)
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")

        -- Refuse for want of a run at the new commit
        refused(project, id, { "No run of `dev board check` is recorded at commit" })

        -- Record a run whose row fails
        set_row(project, id, "false")
        local _, code = dev(project, { "board", "check", id })
        eq(code, 1)

        -- Refuse for the earlier commit and the failing row
        refused(project, id, {
            "earlier commit than",
            "did not pass every row. Row 1, `false`, ended with fail.",
        })
    end)

    test("a stack note prints when the parent is off trunk", function()
        -- Bring a card to Verify with its reviews
        local project = jj_project()
        local id = reviewed_card(project)
        approve_reviews(project, id)

        -- Check from trunk's child and see no note and no fetch
        local reads = support.tempdir() .. "/fetch.log"
        local clean = dev(project, { "board", "check", id }, { FETCH_LOG = reads })
        eq(clean:find("squash the commits", 1, true), nil, clean)
        eq(fs.read(reads), nil)

        -- Stack a second commit on the first
        jj(project.root, "new", "-m", "second")
        assert(fs.write(project.root .. "/more.txt", "two\n"), "write failed")

        -- Check again and see the stack note after one fetch
        local out, code = dev(project, { "board", "check", id }, { FETCH_LOG = reads })
        eq(code, 0, out)
        ok(out:find("squash the commits into one change", 1, true), out)
        eq(fs.read(reads), "fetch\n")
    end)

    test("no stack note prints when the parent landed after the workspace was made", function()
        -- Bring a card to Verify with its reviews
        local project = jj_project()
        local id = reviewed_card(project)
        approve_reviews(project, id)

        -- Stack a second commit on the first
        jj(project.root, "new", "-m", "second")
        assert(fs.write(project.root .. "/more.txt", "two\n"), "write failed")

        -- Land the parent on trunk
        local parent = jj(project.root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
        must(dev_os.run({
            "git",
            "--git-dir=" .. project.root .. "/.git",
            "push",
            "-q",
            project.bare,
            parent .. ":refs/heads/master",
        }, { stdout = "null", stderr = "null" }))

        -- Check and see no stack note
        local out, code = dev(project, { "board", "check", id })
        eq(code, 0, out)
        eq(out:find("squash the commits", 1, true), nil, out)
    end)

    test("an expect-fail record never counts as a passing check", function()
        -- Bring a card whose check fails to Verify with its reviews
        local project = jj_project()
        local id = reviewed_card(project, "false")
        approve_reviews(project, id)

        -- Record the check as expected to fail
        must(dev(project, { "board", "check", id, "--expect-fail" }))
        tick_all(project, id)

        -- Refuse for want of a passing run
        refused(project, id, { "No run of `dev board check` is recorded", "expect-fail" })
    end)

    test("a change after the reviews needs a recheck at the landing commit", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Change its work, record a fresh check and tick again
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        must(dev(project, { "board", "check", id }))
        tick_all(project, id)

        -- Refuse for want of a recheck at the landing commit
        refused(project, id, { "earlier commit than", "dev board review --kind recheck" })

        -- Land only once both kinds are rechecked
        for _, of in ipairs({ "code", "style" }) do
            must(record_review(project, id, { kind = "recheck", of = of }))
            local out, code = dev(project, { "board", "land", id })
            eq(code == 0, of == "style", out)
        end
    end)

    test("land refuses a tick made at another patch until the outcomes are ticked again", function()
        -- Verify a card, change its work and cover the change with a check and rechecks
        local project = jj_project()
        local id = verified_card(project)
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        must(dev(project, { "board", "check", id }))
        for _, of in ipairs({ "code", "style" }) do
            must(record_review(project, id, { kind = "recheck", of = of }))
        end

        -- Refuse for the ticks, naming the outcome, the commit and the command
        refused(project, id, {
            "Outcome 1 was ticked at commit",
            "which holds another patch than commit " .. head(project.root):sub(1, 12),
            "dev board outcome " .. id .. " --tick 1 --as verifier",
        })

        -- Tick again at the landing commit and land
        tick_all(project, id)
        local landed, code = dev(project, { "board", "land", id })
        eq(code, 0, landed)
    end)

    test("land counts a tick made at an earlier commit with an identical patch", function()
        -- Verify a card, then rewrite its commit with the same patch
        local project = jj_project()
        local id = verified_card(project)
        local ticked_at = head(project.root)
        jj(project.root, "describe", "-m", "feat: work, reworded")
        ok(head(project.root) ~= ticked_at, "the describe must rewrite the commit")

        -- Land it with no new tick
        local out, code = dev(project, { "board", "land", id })
        eq(code, 0, out)
    end)

    test("a move to Done refuses a tick made at another patch", function()
        -- Verify a card, change its work and cover the change with a check and rechecks
        local project = jj_project()
        local id = verified_card(project)
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        must(dev(project, { "board", "check", id }))
        for _, of in ipairs({ "code", "style" }) do
            must(record_review(project, id, { kind = "recheck", of = of }))
        end

        -- Refuse the move to Done for the ticks, naming the command
        local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
        eq(code, 1, out)
        ok(out:find("Outcome 1 was ticked at commit", 1, true), out)
        ok(
            out:find("dev board outcome " .. id:sub(1, 8) .. " --tick 1 --as verifier", 1, true),
            out
        )
        ok(column_of(project.home, id) ~= support.COLUMN_NAME.DONE)
    end)

    test("land rebases onto trunk under the turn when trunk has moved", function()
        -- Verify a card and move trunk under it
        local project = jj_project()
        local id = verified_card(project)
        push_trunk(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(out:find("Trunk has moved", 1, true), nil, out)

        -- Move the card to Done and give the turn back
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("land names the holder and since when while another card holds the turn", function()
        -- Verify a card while another card holds the turn
        local project = jj_project()
        local id = verified_card(project)
        local held = hold_turn(project.home, "other", "cccc3333")

        -- Refuse without waiting and name the holder
        local out, code = dev(project, { "board", "land", id, "--wait", "0" })
        eq(code, 1, out)
        ok(out:find("held by other since 20", 1, true), out)
        eq(column_of(project.home), support.COLUMN_NAME.VERIFY)

        -- Refuse a wait that is not a number or is too long
        _, code = dev(project, { "board", "land", id, "--wait", "x" })
        eq(code, 2)
        _, code = dev(project, { "board", "land", id, "--wait", "999999999" })
        eq(code, 2)

        -- Land once the holder lets go
        release_turn(project.home, held)
        out, code = dev(
            project,
            { "board", "land", id, "--wait", "0" },
            { LAND_TRUNK = LAND_TRUNK_KEEP }
        )
        eq(code, 0, out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("land leaves a change on an unlanded parent where it is", function()
        -- Put the change on top of an unlanded parent
        local project = jj_project()
        jj(project.root, "new", "-m", "feat: child")
        assert(fs.write(project.root .. "/child.txt", "two\n"), "write failed")

        -- Verify the card and move trunk
        local id = verified_card(project)
        push_trunk(project)
        local before = head(project.root)

        -- Refuse and leave the change where it was
        refused(project, id, { "sits on an unlanded parent" })
        eq(head(project.root), before)
        eq(turn_holder(project.home), nil)
    end)

    local function stack_on_parent(project, parent)
        -- Start the parent on trunk
        jj(project.root, "new", "master", table.unpack(parent.args))

        -- Give it content when the spec has a body
        if parent.body then
            assert(fs.write(project.root .. "/mid.txt", parent.body), "write failed")
        end

        -- Stack the child with a file of its own
        jj(project.root, "new", "-m", "feat: child")
        assert(fs.write(project.root .. "/child.txt", "two\n"), "write failed")
    end

    ---The parent spec for an empty undescribed commit
    local EMPTY_PARENT = { args = {} }

    test("land accepts a change whose parent is an empty undescribed commit on trunk", function()
        -- Verify a change whose parent is empty and undescribed
        local project = jj_project()
        stack_on_parent(project, EMPTY_PARENT)
        local id = verified_card(project)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Move the card to Done and give the turn back
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("land carries a check across the rebase past an empty undescribed parent", function()
        -- Verify a change whose parent is empty and undescribed
        local project = jj_project()
        stack_on_parent(project, EMPTY_PARENT)
        local id = verified_card(project)
        local before = head(project.root)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Note in the done comment that the check was carried
        local list = comments(project.home)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        carried_note(last.body, before)
    end)

    test("land abandons the empty undescribed parent it rebases past", function()
        -- Verify a change whose parent is empty and undescribed
        local project = jj_project()
        stack_on_parent(project, EMPTY_PARENT)
        local id = verified_card(project)

        -- See the parent still visible before landing
        local parent = jj(project.root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
        local alive = "::visible_heads() & " .. parent
        eq(jj(project.root, "log", "-r", alive, "--no-graph", "-T", "commit_id"), parent)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- See the parent abandoned
        eq(jj(project.root, "log", "-r", alive, "--no-graph", "-T", "commit_id"), "")
    end)

    test("land refuses a change whose parent is an empty commit with a description", function()
        -- Verify a change whose parent is an empty described commit
        local project = jj_project()
        stack_on_parent(project, { args = { "-m", "docs: keep this" } })
        local id = verified_card(project)
        local before = head(project.root)

        -- Refuse and leave the change where it was
        refused(project, id, { "sits on an unlanded parent" })
        eq(head(project.root), before)
        eq(turn_holder(project.home), nil)
    end)

    test("land refuses a change whose parent is a non-empty undescribed commit", function()
        -- Verify a change whose parent is a non-empty undescribed commit
        local project = jj_project()
        stack_on_parent(project, { args = {}, body = "mid\n" })
        local id = verified_card(project)
        local before = head(project.root)

        -- Refuse and leave the change where it was
        refused(project, id, { "sits on an unlanded parent" })
        eq(head(project.root), before)
        eq(turn_holder(project.home), nil)
    end)

    test("land waits up to the wait and then names the holder", function()
        -- Verify a card while another card holds the turn
        local project = jj_project()
        local id = verified_card(project)
        local held = hold_turn(project.home, "other", "cccc3333")
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Run on a fake clock whose naps advance it
        local nap, now = dev_os.nap, store.now
        local clock = now()
        local naps = {}
        store.now = function()
            return clock
        end
        dev_os.nap = function(secs: number)
            naps[#naps + 1] = secs
            clock = clock + math.ceil(secs)
        end

        -- Land as the lander with a one-second wait, then undo every override
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id, "--wait", "1" }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        dev_os.nap = nap
        store.now = now
        restore()
        assert(passed, result)

        -- Refuse after waiting no longer than the deadline
        eq(result.code, 1, result.message)
        ok(result.message:find("held by other since", 1, true), result.message)
        ok(#naps > 0, "the wait never slept")
        for _, secs in ipairs(naps) do
            ok(secs <= 1, "the wait slept past its deadline: " .. secs)
        end
        eq(assert(turn_holder(project.home)).name, "other")
        release_turn(project.home, held)
    end)

    test("land with no wait refuses at once and names the holder", function()
        -- Verify a card while another card holds the turn
        local project = jj_project()
        local id = verified_card(project)
        local held = hold_turn(project.home, "other", "cccc3333")
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Count the naps instead of sleeping
        local nap = dev_os.nap
        local naps = 0
        dev_os.nap = function()
            naps = naps + 1
        end

        -- Land as the lander with no wait, then undo every override
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        dev_os.nap = nap
        restore()
        assert(passed, result)

        -- Refuse at once, with no nap, and leave the holder in place
        eq(result.code, 1, result.message)
        ok(result.message:find("held by other since", 1, true), result.message)
        eq(naps, 0)
        eq(assert(turn_holder(project.home)).name, "other")
        release_turn(project.home, held)
    end)

    test("land asks for no turn when it refuses", function()
        -- Bring a card to Verify with its outcomes ticked but no reviews
        local project = jj_project()
        local id = reviewed_card(project)
        tick_all(project, id)

        -- Refuse to land it
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("No code review", 1, true), out)

        -- Leave no turn held or recorded
        ok(
            not fs.read(support.board_file(project.home, "mine"))
                :find("dev-turn: holder=dotfiles/lander", 1, true)
        )
        eq(turn_holder(project.home), nil)
    end)

    local function rebase_onto_trunk(root)
        jj(root, "rebase", "-r", "@", "-d", "master")
    end

    local function review_ready(project, row)
        local key = `review {project.edits_definition} {row or ""}`
        return cloned(project, key, function()
            -- Rebase the work onto a trunk that holds a shared file
            trunk_moves(project, { ["shared.txt"] = SHARED })
            rebase_onto_trunk(project.root)

            -- Edit a check definition when the project asks for a recheck
            if project.edits_definition then
                assert(fs.write(project.root .. "/.luaurc", "{}\n"), "write failed")
            end

            -- Change the shared file's last line
            assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")

            -- Add a card, with the check row when given, and bring it to Verify approved
            local id = new_card(project)
            if row then
                set_row(project, id, row)
            end
            to_verify(project, id)
            approve(project, id)
            return id
        end)
    end

    local function standalone_ready(project)
        return cloned(project, "standalone", function()
            assert(fs.mkdir(project.root .. "/.dev/standalone", { parents = true }), "mkdir failed")
            assert(fs.write(project.root .. "/.dev/standalone/x.sh", "#!/bin/sh\n"), "write failed")
            local id = new_card(project)
            to_verify(project, id)
            return id
        end)
    end

    test("land refuses a commit that adds a standalone file without standalone-ok", function()
        local project = jj_project()
        local id = standalone_ready(project)
        approve(project, id)
        refused(project, id, {
            "adds .dev/standalone/x.sh, which needs the standalone-ok label",
        })
    end)

    test("land refuses a commit that moves a file into .dev/standalone", function()
        -- Put a plain script on trunk
        local project = jj_project()
        jj(project.root, "describe", "-m", "base2")
        assert(fs.write(project.root .. "/x.sh", "#!/bin/sh\n"), "write failed")
        jj(project.root, "commit", "-m", "base2")
        jj(project.root, "bookmark", "set", "master", "-r", "@-")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Move the script into .dev/standalone in the card's change
        jj(project.root, "describe", "-m", "feat: move")
        assert(fs.mkdir(project.root .. "/.dev/standalone", { parents = true }), "mkdir failed")
        must(dev_os.run({ "mv", project.root .. "/x.sh", project.root .. "/.dev/standalone/x.sh" }))

        -- Verify the card and refuse it
        local id = verified_card(project)
        refused(project, id, { "adds .dev/standalone/x.sh" })
    end)

    test(
        "land lands a commit that adds a standalone file when the card has standalone-ok",
        function()
            -- Add a card whose change adds a standalone file
            local project = jj_project()
            local id = standalone_ready(project)

            -- Allow it with the standalone-ok label and approve it
            must(dev(project, { "board", "label", id, "+standalone-ok" }, { DEV_AGENT = "" }))
            approve(project, id)

            -- Land it into Done
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
            eq(column_of(project.home), board.DEFAULT_NAMES.done)
        end
    )

    local TEMPLATE_DIR = "dotfiles/claude/.claude/skills/style/lint/lua"

    local function template_ready(project, opts)
        -- Write the template the card changes
        assert(fs.mkdir(project.root .. "/" .. TEMPLATE_DIR, { parents = true }), "mkdir failed")
        assert(
            fs.write(project.root .. "/" .. TEMPLATE_DIR .. "/lint.lua", opts.template),
            "write failed"
        )

        -- Write the baked list when the test gives one
        assert(fs.mkdir(project.root .. "/.dev", { parents = true }), "mkdir failed")
        if opts.baked then
            assert(fs.write(project.root .. "/.dev/baked.txt", opts.baked), "write failed")
        end

        -- Verify the card
        return verified_card(project)
    end

    local CALLS_EXISTS = table.concat({
        'local fs = require("@dev/fs")',
        'return fs.exists("x")',
        "",
    }, "\n")

    local function template_project()
        return jj_project(table.concat({
            "",
            "[update]",
            'templates = ["' .. TEMPLATE_DIR .. '"]',
            'baked = ".dev/baked.txt"',
            "",
        }, "\n"))
    end

    local function rebuilt_project(rev)
        return jj_project(table.concat({
            "",
            "[update]",
            'templates = ["' .. TEMPLATE_DIR .. '"]',
            'baked = ".dev/baked.txt"',
            'baked_rev = "' .. rev .. '"',
            "",
        }, "\n"))
    end

    test("land refuses a template change that calls a dev function the baked list lacks", function()
        local project = template_project()
        local id = template_ready(project, { template = CALLS_EXISTS, baked = "dev.fs\n" })
        refused(project, id, {
            "The lint-set template calls dev.fs, dev.fs.exists, which .dev/baked.txt",
            "rebuild the ci images, set update.baked_rev",
        })
    end)

    test("land refuses a template change whose commit adds the baked entries", function()
        -- Add the template and the entries it calls in one commit
        local project = template_project()
        local id = template_ready(project, {
            template = CALLS_EXISTS,
            baked = table.concat({ "dev.fs", "dev.fs.exists", "" }, "\n"),
        })

        -- Expect the refusal to name both entries
        refused(project, id, { "The lint-set template calls dev.fs, dev.fs.exists," })
    end)

    test("land refuses entries added since the update.baked_rev rebuild", function()
        -- Name the rebuild rev, which holds no entries yet
        local project = rebuilt_project("master@origin-")
        local id = template_ready(project, { template = CALLS_EXISTS })

        -- Put the entries on trunk after that rebuild
        trunk_moves(project, { [".dev/baked.txt"] = "dev.fs\ndev.fs.exists\n" })
        refused(project, id, { "The lint-set template calls dev.fs, dev.fs.exists," })
    end)

    test("land lands a template change once the update.baked_rev rev holds the entries", function()
        -- Rebuild after the entries reached trunk
        local project = rebuilt_project("master@origin")
        trunk_moves(project, { [".dev/baked.txt"] = "dev.fs\ndev.fs.exists\n" })
        local id = template_ready(project, { template = CALLS_EXISTS })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home), board.DEFAULT_NAMES.done)
    end)

    test("land refuses a template change when update.baked_rev names no commit", function()
        local project = rebuilt_project("nowhere")
        local id = template_ready(project, { template = CALLS_EXISTS, baked = "dev.fs\n" })
        refused(
            project,
            id,
            { "The rev nowhere that update.baked_rev names is not a known commit." }
        )
    end)

    test("land refuses a template change from a subdirectory", function()
        local project = template_project()
        local id = template_ready(project, { template = CALLS_EXISTS, baked = "dev.fs\n" })
        local subdirectory = project.root .. "/" .. TEMPLATE_DIR
        refused(project, id, {
            "The lint-set template calls dev.fs, dev.fs.exists, which .dev/baked.txt",
            "rebuild the ci images, set update.baked_rev",
        }, { cwd = subdirectory })
    end)

    test("land refuses a template change when the dev change is already on trunk", function()
        -- Open a project that guards its templates
        local project = template_project()

        -- Put the dev function and its baked list on trunk
        trunk_moves(project, {
            ["lua/dev/fs.lua"] = "return {}\n",
            [".dev/baked.txt"] = "dev.fs\n",
        })

        -- Change the template and refuse the landing
        local id = template_ready(project, { template = CALLS_EXISTS })
        refused(project, id, { "The lint-set template calls dev.fs.exists," })
    end)

    test("land refuses a template change that requires a module the baked list lacks", function()
        local project = template_project()
        local id = template_ready(project, { template = CALLS_EXISTS })
        refused(project, id, { "The lint-set template calls dev.fs, dev.fs.exists," })
    end)

    test("land lands a template change whose dev calls the baked list holds", function()
        -- Put the baked list on trunk before the template change
        local project = template_project()
        trunk_moves(project, { [".dev/baked.txt"] = "dev.fs\ndev.fs.exists\n" })
        local id = template_ready(project, { template = CALLS_EXISTS })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Reach Done
        eq(column_of(project.home), board.DEFAULT_NAMES.done)
    end)

    test("land lands a template change that calls no dev function", function()
        -- Add a template change that calls no dev function
        local project = template_project()
        local id = template_ready(project, { template = "return 1\n" })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Reach Done
        eq(column_of(project.home), board.DEFAULT_NAMES.done)
    end)

    test("the template guard stays quiet without update.templates", function()
        -- Add a template change in a project with no template guard
        local project = jj_project()
        local id = template_ready(project, { template = CALLS_EXISTS })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Reach Done
        eq(column_of(project.home), board.DEFAULT_NAMES.done)
    end)

    test("dev_calls lists the modules and functions a template takes from dev", function()
        local text = table.concat({
            'local fs = require("@dev/fs")',
            'local dev_os = require("@dev/os")',
            'local standalone = require("@dev/standalone")',
            'local x = require("@dev/command").say',
            "return fs.exists(a) and dev_os.run(b) and self.fs.read(c) and other.run(d)",
            "",
        }, "\n")
        eq(land.dev_calls(text), {
            "dev.command",
            "dev.command.say",
            "dev.fs",
            "dev.fs.exists",
            "dev.os",
            "dev.os.run",
            "dev.standalone",
        })
    end)

    test("dev_calls ignores a call named only in a comment", function()
        local text = table.concat({
            'local ui = require("@dev/ui")',
            "-- see ui.confirm",
            "    --- also ui.ask",
            "",
        }, "\n")
        eq(land.dev_calls(text), { "dev.ui" })
    end)

    test("dev_calls lists nothing for a file that requires no dev module", function()
        local text = table.concat({ 'local fs = require("lfs")', "return fs.exists(a)", "" }, "\n")
        eq(land.dev_calls(text), {})
    end)

    test("land after another lander's turn ends rebases without a trunk-moved refusal", function()
        -- Verify a card while another card holds the turn
        local project = jj_project()
        local id = review_ready(project)
        local held = hold_turn(project.home, "other", "cccc3333")

        -- Refuse without waiting and name the holder
        local first, first_code = dev(project, { "board", "land", id, "--wait", "0" })
        eq(first_code, 1, first)
        ok(first:find("held by other since", 1, true), first)

        -- Move trunk and free the turn
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        release_turn(project.home, held)

        -- Land and rebase with no trunk-moved refusal
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(not out:find("Trunk has moved", 1, true), out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("land carries the check and reviews over a rebase past unrelated commits", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Move trunk and rebase the card onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry in the done comment and reach Done
        local list = comments(project.home)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        carried_note(last.body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries the check past a trunk commit that touched the change's file", function()
        -- Verify a card that edits the shared file's last line
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Move trunk with an edit to the shared file's first line, and rebase onto it
        trunk_moves(project, { ["shared.txt"] = FIRST_EDIT })
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Land it and note the carry in the done comment
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries past two rebases the check and reviews", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Rebase the card past a first trunk move
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local middle = head(project.root)
        ok(middle ~= before, "the first rebase must rewrite the commit")

        -- Rebase it past a second trunk move
        trunk_moves(project, { ["notes.txt"] = "notes\n" })
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= middle, "the second rebase must rewrite the commit")

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry in the done comment and reach Done
        local list = comments(project.home)
        carried_note(list[#list].body, before, "The check and reviews were ")
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries across a trunk merge commit", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Push a merge commit to trunk through a second clone
        local other = support.tempdir() .. "/clone"
        must(
            dev_os.run(
                { "git", "clone", "-q", "--branch", "master", project.bare, other },
                { stdout = "null", stderr = "null" }
            )
        )
        support.git(other, "checkout", "-q", "-b", "side")
        assert(fs.write(other .. "/side.txt", "side\n"), "write failed")
        support.git(other, "add", "side.txt")
        support.git(other, "commit", "-q", "-m", "side")
        support.git(other, "checkout", "-q", "master")
        assert(fs.write(other .. "/main.txt", "main\n"), "write failed")
        support.git(other, "add", "main.txt")
        support.git(other, "commit", "-q", "-m", "main")
        support.git(other, "merge", "-q", "--no-ff", "-m", "merge side", "side")
        support.git(other, "push", "-q", "origin", "HEAD:refs/heads/master")

        -- Rebase the reviewed change onto the merged trunk
        jj(project.root, "git", "fetch", "--remote", "origin")
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Land it and check the carried note
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        local list = comments(project.home)
        carried_note(list[#list].body, before, "The check and reviews were ")
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries after a refusal between two rebases", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Rebase once, then hold the turn so the first land refuses
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local held = hold_turn(project.home, "other", "cccc3333")
        local first, first_code = dev(project, { "board", "land", id, "--wait", "0" })
        eq(first_code, 1, first)
        ok(first:find("held by other since", 1, true), first)

        -- Rebase again after the refusal
        local middle = head(project.root)
        trunk_moves(project, { ["notes.txt"] = "notes\n" })
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= middle, "the second rebase must rewrite the commit")

        -- Release the turn and land
        release_turn(project.home, held)
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        local list = comments(project.home)
        carried_note(list[#list].body, before, "The check and reviews were ")
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries past three rebases through nested directories", function()
        -- Verify a card whose check reads the shared file
        local project = jj_project()
        local id = review_ready(project, "rg -n G shared.txt")
        local before = head(project.root)

        -- Rebase it past three trunk moves in nested directories
        local moves = {
            { ["lib/deep/one.txt"] = "one\n" },
            { ["docs/two.txt"] = "two\n", ["lib/three.txt"] = "three\n" },
            { ["four/five/six.txt"] = "six\n" },
        }
        for _, files in ipairs(moves) do
            trunk_moves(project, files)
            rebase_onto_trunk(project.root)
        end

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry in the done comment
        local list = comments(project.home)
        carried_note(list[#list].body, before, "The check and reviews were ")
    end)

    test("land refuses a carry past two rebases when the checks rows changed", function()
        -- Verify a card whose check reads the shared file
        local project = jj_project()
        local id = review_ready(project, "rg -n G shared.txt")

        -- Rebase it past two trunk moves
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        trunk_moves(project, { ["notes.txt"] = "notes\n" })
        rebase_onto_trunk(project.root)

        -- Change the checks rows and refuse the carry
        must(dev(project, { "board", "checks", id, "rg -n a shared.txt" }, { DEV_AGENT = "" }))
        refused(project, id, { "checks rows changed" }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end)

    test("a recheck keeps its of kind across a rebase carry-over", function()
        -- Build a card rechecked for the given kinds and then rebased
        local function rechecked(ofs)
            local project = jj_project()
            local id = verified_card(project)
            assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
            must(dev(project, { "board", "check", id }))
            tick_all(project, id)
            for _, of in ipairs(ofs) do
                must(record_review(project, id, { kind = "recheck", of = of }))
            end
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)
            return project, id
        end

        -- Land a card rechecked for both kinds
        local project, id = rechecked({ "code", "style" })
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)

        -- Refuse a card rechecked for the code kind alone
        project, id = rechecked({ "code" })
        refused(project, id, { "--kind recheck --of style" }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end)

    test("land carries over a rebase with no interdiff that targets the working copy", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Move trunk and rebase the card onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it with the interdiff to the working copy failing
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, INTERDIFF_FAIL_AT = "--to @" }
        )
        eq(code, 0, out)

        -- Note the carry in the done comment and reach Done
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries the check and reviews over the rebase it makes itself", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Move trunk and leave the rebase to land
        trunk_moves(project, { ["docs.txt"] = "docs\n" })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry in the done comment and reach Done
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land refuses when the recheck stretch loses the turn", function()
        -- Verify a card and rebase it past a trunk move
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Take the turn and open the board under the card
        must(dev(project, { "board", "turn", id }))
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Make the recheck stretch report the turn lost
        local stretch = turn.stretch
        turn.stretch = function()
            return nil, "The turn was lost.", { code = turn.RenewReason.LOST }
        end

        -- Land as the lander, then undo every override
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        turn.stretch = stretch
        restore()
        assert(passed, result)

        -- Refuse with the turn's message, landing nothing
        eq(result.code, 1, result.message)
        ok(result.message:find("cannot land. The turn was lost.", 1, true), result.message)
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
        eq(turn_holder(project.home), nil)
    end)

    test("land refuses when the renewal before the push loses the turn", function()
        -- Verify a card, take the turn and open the board under the card
        local project = jj_project()
        local id = review_ready(project)
        must(dev(project, { "board", "turn", id }))
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Make the renewal before the push report the turn lost
        local stretch, renew = turn.stretch, turn.renew
        turn.stretch = function()
            return true, nil, nil
        end
        turn.renew = function()
            return nil, "The landing turn was lost.", { code = turn.RenewReason.LOST }
        end

        -- Land as the lander, then undo every override
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        turn.stretch = stretch
        turn.renew = renew
        restore()
        assert(passed, result)

        -- Refuse with the turn's message, landing nothing
        eq(result.code, 1, result.message)
        ok(result.message:find("cannot land. The landing turn was lost.", 1, true), result.message)
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    local function carry_project()
        local project = jj_project()
        assert(fs.mkdir(project.root .. "/.dev/commands", { parents = true }))
        assert(fs.write(project.root .. "/.dev/commands/carry.luau", CARRY_SCRIPT), "write failed")
        return project
    end

    local function move_to_release(project, id)
        return dev(project, { "board", "move", id, support.COLUMN_NAME.RELEASE })
    end

    test("carry_proof writes the records a rebased commit lacks", function()
        -- Verify a card and note its commit
        local project = carry_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Rebase it past a trunk move
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Refuse the move to Release for want of records at the new commit
        local out, code = move_to_release(project, id)
        eq(code, 1, out)
        ok(out:find("No run of `dev board check`", 1, true), out)

        -- Carry the records over
        out = dev(project, { "carry", id })
        ok(out:find("carry: true", 1, true), out)

        -- Count the records written at the new commit
        local records = 0
        for _, comment in ipairs(comments(project.home, id)) do
            if comment.body:find(head(project.root), 1, true) then
                records = records + 1
            end
        end
        eq(records, 3)
    end)

    test("a carried card's move to Release names only its change not on trunk", function()
        -- Verify a card and rebase it past a trunk move
        local project = carry_project()
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Carry the records and count them
        local out = dev(project, { "carry", id })
        ok(out:find("carry: true", 1, true), out)
        local written = #comments(project.home, id)

        -- Carry again and write nothing new
        out = dev(project, { "carry", id })
        ok(out:find("carry: true", 1, true), out)
        eq(#comments(project.home, id), written)

        -- Refuse the move to Release, naming the change not on trunk
        local moved, code = move_to_release(project, id)
        eq(code, 1, moved)
        eq(moved:find("No run of `dev board check`", 1, true), nil, moved)
        ok(moved:find("not on trunk", 1, true), moved)
        ok(column_of(project.home, id) ~= support.COLUMN_NAME.RELEASE)
    end)

    test("a move to Done of a proven card not on trunk names dev board land", function()
        -- Verify a card whose change is not on trunk
        local project = jj_project()
        local id = verified_card(project)

        -- Try to move it to Done by hand and see the refusal
        local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
        eq(code, 1, out)
        ok(out:find("Its change is not on trunk.", 1, true), out)
        ok(out:find("Run `dev board land " .. id:sub(1, 8) .. "` first.", 1, true), out)

        -- Name no no-change route, since a check record ties the card to a commit
        eq(out:find(`+{board.NO_CHANGE}`, 1, true), nil, out)

        -- Leave the card out of Done
        ok(column_of(project.home, id) ~= support.COLUMN_NAME.DONE)
    end)

    local function no_change_sentence(id)
        return `To close a card that lands nothing, run \`dev board label {id:sub(1, 8)} +{board.NO_CHANGE}\`, then move it to Done.`
    end

    local function landed_with_sentence(id)
        return `then move it to Done. To close a card whose change landed in the commit of another card, run \`dev board move {id:sub(
            1,
            8
        )} {support.COLUMN_NAME.DONE} --landed-with OTHER\`.`
    end

    local function no_change_flag()
        return `+{board.NO_CHANGE}`
    end

    test("a move to Done of a card tied to no commit names the no-change route", function()
        -- Bring a card to Verify with no check record and no land note
        local project = jj_project()
        local id = reviewed_card(project)
        tick_all(project, id)

        -- Refuse the move, naming dev board land and then the no-change route
        local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
        eq(code, 1, out)
        ok(out:find("Run `dev board land " .. id:sub(1, 8) .. "` first.", 1, true), out)
        ok(out:find(no_change_sentence(id), 1, true), out)
        ok(out:find(landed_with_sentence(id), 1, true), out)
        ok(column_of(project.home, id) ~= support.COLUMN_NAME.DONE)
    end)

    test("a move to Done of a card with only an expect-fail record names the route", function()
        -- Record the only check of a card as expected to fail
        local project = jj_project()
        local id = reviewed_card(project, "false")
        must(dev(project, { "board", "check", id, "--expect-fail" }))
        tick_all(project, id)

        -- Refuse the move, since that record ties the card to no commit
        local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
        eq(code, 1, out)
        ok(out:find("Run `dev board land " .. id:sub(1, 8) .. "` first.", 1, true), out)
        ok(out:find(no_change_sentence(id), 1, true), out)
    end)

    test("a move to Done of a card with a land note leaves out the no-change route", function()
        -- Note a landing that trunk does not hold
        local project = jj_project()
        local id = reviewed_card(project)
        local note = "Landed commit " .. head(project.root):sub(1, 12) .. " on trunk."
        must(dev(project, { "board", "note", id, note }))
        tick_all(project, id)

        -- Refuse the move, naming dev board land and not the no-change route
        local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
        eq(code, 1, out)
        ok(out:find("Run `dev board land " .. id:sub(1, 8) .. "` first.", 1, true), out)
        eq(out:find(no_change_flag(), 1, true), nil, out)
    end)

    for _, label in ipairs({ board.NO_CHANGE, board.TRUNK_BLOCKER }) do
        test("a " .. label .. " card moves to Done though its change is not on trunk", function()
            -- Verify a card whose change is not on trunk
            local project = jj_project()
            local id = verified_card(project)

            -- Give it the label that excuses that
            local words = { "board", "label", id, "+" .. label }
            local agent = ""
            if label == board.TRUNK_BLOCKER then
                table.move({ "--reason", "no change to land" }, 1, 2, #words + 1, words)
                agent = LEAD
            end
            must(dev(project, words, { DEV_AGENT = agent }))

            -- Move it to Done by hand and see it through
            local out, code = dev(project, { "board", "move", id, support.COLUMN_NAME.DONE })
            eq(out:find("is not on trunk", 1, true), nil, out)
            eq(code, 0, out)
            eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        end)
    end

    test("carry_proof writes nothing for a commit whose patch differs", function()
        -- Verify a card, then change its work so its patch differs
        local project = carry_project()
        local id = review_ready(project)
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")

        -- Rebase it past a trunk move and count its comments
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local before = #comments(project.home, id)

        -- Carry and write nothing
        local out = dev(project, { "carry", id })
        ok(out:find("carry: nil", 1, true), out)
        eq(#comments(project.home, id), before)

        -- Refuse the move to Release
        local moved, code = move_to_release(project, id)
        eq(code, 1, moved)
        ok(column_of(project.home, id) ~= support.COLUMN_NAME.RELEASE)
    end)

    local function squashed_parent(project)
        -- Stack the change on a described parent with content
        stack_on_parent(project, { args = { "-m", "test: parent" }, body = "mid\n" })

        -- Verify the card and note its commit
        local id = verified_card(project)
        local checked_at = head(project.root)

        -- Squash the parent into the change
        jj(project.root, "squash", "--from", "@-", "--into", "@", "--use-destination-message")
        ok(head(project.root) ~= checked_at, "the squash must rewrite the commit")
        return id, checked_at
    end

    test("land carries the check across a squash that leaves the tree identical", function()
        -- Squash the parent into a verified card
        local project = jj_project()
        local id, checked_at = squashed_parent(project)

        -- Refuse for the reviews while the check carries over
        local out = refused(project, id, {
            "The check at commit " .. checked_at:sub(1, 12) .. " carries over",
            "The code review is of an earlier commit",
            "The style review is of an earlier commit",
        })
        eq(out:find("No run of `dev board check`", 1, true), nil, out)

        -- Review it afresh and land it
        approve_reviews(project, id)
        tick_all(project, id)
        local landed, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, landed)

        -- Note the carried check and reach Done
        local list = comments(project.home)
        carried_note(list[#list].body, checked_at, "The check was ")
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land keeps the check stale after a squash that changes the tree", function()
        -- Squash the parent into a verified card
        local project = jj_project()
        local id = squashed_parent(project)

        -- Change the tree after the squash
        assert(fs.write(project.root .. "/extra.txt", "extra\n"), "write failed")

        -- Refuse for want of a check run and say nothing carries over
        local out = refused(project, id, { "No run of `dev board check`" })
        eq(out:find("carries over", 1, true), nil, out)
    end)

    test("land keeps the reviews stale after a squash and says so", function()
        local project = jj_project()
        local id = squashed_parent(project)
        refused(project, id, {
            "Its reviews do not carry over.",
            "The code review is of an earlier commit",
            "The style review is of an earlier commit",
        })
    end)

    test("land reads trunk before and under the turn, and after the land", function()
        -- Move trunk over an unrelated file and rebase the reviewed change onto it
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it with a log of every trunk read
        local reads = support.tempdir() .. "/fetch.log"
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, FETCH_LOG = reads }
        )
        eq(code, 0, out)

        -- Check the carried check note and the five reads
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(fs.read(reads), table.concat({ "fetch", "fetch", "fetch", "fetch", "fetch", "" }, "\n"))
    end)

    local function recheck_project(row, plain)
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            'recheck = ["' .. row .. '"]',
            "",
        }, "\n"))
        project.edits_definition = not plain
        return project
    end

    test("land reruns the recheck rows when the change edits a check definition", function()
        -- Set up a recheck row that leaves a marker
        local marker = support.tempdir() .. "/rechecked"
        local project = recheck_project("touch " .. marker)

        -- Move trunk through an unrelated file and rebase onto it
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and look for the marker
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(fs.is_file(marker), "the recheck row never ran")
    end)

    test("land reruns the recheck rows when a binary file changes", function()
        -- Check a commit that holds a binary file, then change the file's bytes
        local project = jj_project()
        assert(fs.write(project.root .. "/blob.bin", "a\0one\0"), "write failed")
        local before = head(project.root)
        assert(fs.write(project.root .. "/blob.bin", "a\0two\0"), "write failed")
        ok(head(project.root) ~= before, "the commit did not change")

        -- Recheck the new commit and expect the row to run and fail
        local ran = 0
        local problem = land.recheck_problem({
            root = project.root,
            commit = before,
            card = "abc12345",
            rows = { "false" },
            note = function()
                ran = ran + 1
            end,
        })
        eq(ran, 1)
        ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
    end)

    local function recheck_after_reword(path, opts)
        -- Check in a file, or its removal, then reword the commit so its patch stays the same
        local project = jj_project()
        assert(fs.mkdir((project.root .. "/" .. path):match("^(.*)/[^/]+$"), { parents = true }))
        assert(fs.write(project.root .. "/" .. path, "one\n"), "write failed")
        if opts and opts.remove then
            jj(project.root, "commit", "-m", "feat: add")
            assert(fs.remove(project.root .. "/" .. path))
        end
        local before = head(project.root)
        jj(project.root, "describe", "-m", "feat: reworded")
        ok(head(project.root) ~= before, "the commit did not change")

        -- Recheck while counting the rows that run
        local ran = 0
        local problem = land.recheck_problem({
            root = project.root,
            commit = before,
            card = "abc12345",
            rows = { "false" },
            note = function()
                ran = ran + 1
            end,
        })
        return ran, problem
    end

    test("land reruns the recheck rows for an unchanged patch that edits lint", function()
        local ran, problem = recheck_after_reword(".dev/project/lint.luau")
        eq(ran, 1)
        ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
    end)

    test("land runs no recheck row for an unchanged patch that edits no definition", function()
        local ran, problem = recheck_after_reword("docs/notes.txt")
        eq(ran, 0)
        eq(problem, nil)
    end)

    test("land reruns the recheck rows for an unchanged patch that removes lint", function()
        local ran, problem = recheck_after_reword(".dev/project/lint.luau", { remove = true })
        eq(ran, 1)
        ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
    end)

    test("land renews the claims before each recheck row with the row limit", function()
        -- Recheck two rows after a reword that edits lint, recording each renewal
        local project = jj_project()
        assert(fs.mkdir(project.root .. "/.dev/project", { parents = true }))
        assert(fs.write(project.root .. "/.dev/project/lint.luau", "one\n"), "write failed")
        local before = head(project.root)
        jj(project.root, "describe", "-m", "feat: reworded")
        local events: { string } = {}
        local problem = land.recheck_problem({
            root = project.root,
            commit = before,
            card = "abc12345",
            rows = { "true", "true" },
            note = function()
                events[#events + 1] = "row"
            end,
            renew = function(seconds: number)
                events[#events + 1] = `renew {seconds}`
            end,
        })

        -- Each row got its renewal first, for the limit the row runs under
        local limit = `renew {check.row_seconds(project.root)}`
        eq(problem, nil)
        eq(events, { "row", limit, "row", limit })
    end)

    test("land refuses a recheck setting given as a keyed table", function()
        -- Recheck with a table that has no list part and expect the setting named
        local project = jj_project()
        local ran = 0
        local problem = land.recheck_problem({
            root = project.root,
            commit = head(project.root),
            card = "abc12345",
            rows = { a = 1 },
            note = function()
                ran = ran + 1
            end,
        })
        eq(ran, 0)
        eq(problem, "The `recheck` setting of `[board.land]` must be a list of commands.")
    end)

    test("land runs no recheck row and refuses nothing for an empty recheck list", function()
        -- Recheck with an empty list and expect no refusal and no run
        local project = jj_project()
        local ran = 0
        local problem, passed = land.recheck_problem({
            root = project.root,
            commit = head(project.root),
            card = "abc12345",
            rows = {},
            note = function()
                ran = ran + 1
            end,
        })
        eq(ran, 0)
        eq(problem, nil)
        eq(passed, nil)
    end)

    test("land reruns the recheck rows when the touched files cannot be read", function()
        local card_touched = land.card_touched
        land.card_touched = function()
            return nil
        end
        local passed, ran, problem = pcall(recheck_after_reword, "docs/notes.txt")
        land.card_touched = card_touched
        assert(passed, ran)
        eq(ran, 1)
        ok(problem and problem:find("recheck row failed", 1, true), tostring(problem))
    end)

    test("land counts every check definition path as a definition", function()
        for _, glob in ipairs(land.CHECK_DEFINITIONS) do
            local path = glob:gsub("%*%*", "x/y")
            ok(land.edits_check_definition({ "docs/a.md", path }), path)
        end
        ok(land.edits_check_definition({ "luau/dev/lintset/init.luau" }))
        ok(land.edits_check_definition({ "luau/dev/lintset/rust.luau" }))
        ok(not land.edits_check_definition({ "luau/dev/lintsets.luau", "luau/dev/lintset" }))
        ok(not land.edits_check_definition({ "docs/a.md", "luau/dev/board/land.luau" }))
        ok(not land.edits_check_definition({ ".dev/projects/x.luau", "crates/deny.toml" }))
        ok(
            not land.edits_check_definition({ ".dev/commands/fmt.luau", ".dev/commands/tests.luau" })
        )
        ok(not land.edits_check_definition({ "crates/.luaurc", ".luaurc.json" }))
        ok(land.edits_check_definition(nil))
    end)

    test("land takes no turn while the recheck rows run", function()
        -- Set up a recheck row that copies the board while it runs
        local snapshot = support.tempdir() .. "/board.json"
        local project = recheck_project("bin/snap")
        local script = table.concat({
            "#!/bin/sh",
            'cp "' .. support.board_file(project.home, "mine") .. '" "$SNAPSHOT"',
            "",
        }, "\n")
        assert(fs.write(project.root .. "/bin/snap", script), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/snap" }))

        -- Move trunk through an unrelated file and land onto it
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, SNAPSHOT = snapshot }
        )
        eq(code, 0, out)

        -- Check that the board copy shows the turn free and nobody holds it now
        local doc = assert(json.decode(assert(fs.read(snapshot))), "decode failed")
        for _, card in ipairs(doc.cards) do
            if card.name == turn.NAME then
                ok(card.claim == nil or card.claim == json.null, "the turn was held")
            end
        end
        eq(turn_holder(project.home), nil)
    end)

    test("land runs the recheck rows with DEV_CI_PRIORITY set to 1", function()
        -- Set up a recheck row that writes its priority variable to a file
        local mark = support.tempdir() .. "/priority"
        local project = recheck_project("bin/prio")
        local body = table.concat({
            "#!/bin/sh",
            'printf %s "$DEV_CI_PRIORITY" >"$MARK"',
            "",
        }, "\n")
        assert(fs.write(project.root .. "/bin/prio", body), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/prio" }))

        -- Move trunk through an unrelated file and land onto it
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)

        -- Check the row saw priority 1
        eq(fs.read(mark), "1")
    end)

    local function compile_project(setting)
        return jj_project(table.concat({ "", "[board.land]", setting, "" }, "\n"))
    end

    local function stub_dev(project)
        local body = table.concat(
            { "#!/bin/sh", 'printf %s "$*" >"$MARK"', 'exit "${STUB_EXIT:-0}"', "" },
            "\n"
        )
        assert(fs.write(project.root .. "/bin/dev", body), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/dev" }))
    end

    test("land refuses when a compile row fails past a moved trunk", function()
        -- Move trunk through an unrelated file, so the patch stays equal
        local project = compile_project('compile = ["false"]')
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse the land naming the compile row and its failure
        refused(project, id, {
            "Rerunning row 1 of 1 with `false`",
            "The compile row failed. Nothing was pushed.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end)

    local function repo_land_rows()
        -- Turn the land rows of this repo's own config into project config lines
        local repo = dev_os.capture({ "pwd" }):gsub("\n$", "")
        local text = assert(fs.read(repo .. "/.dev/config.toml"), "read failed")
        local land_rows = assert(toml.parse(text)).board.land
        local lines = { "", "[board.land]" }
        for _, key in ipairs({ "recheck", "compile" }) do
            local quoted = {}
            for i, row in ipairs(land_rows[key] or {}) do
                quoted[i] = `"{row}"`
            end
            table.insert(lines, `{key} = [{table.concat(quoted, ", ")}]`)
        end
        table.insert(lines, "")
        return table.concat(lines, "\n"), land_rows.compile
    end

    test(
        "land lints and tests a patch-equal change past a moved trunk with this repo's rows",
        function()
            -- Set the land rows of this repo and a dev stub that records its arguments
            local mark = support.tempdir() .. "/args"
            local config, compile = repo_land_rows()
            eq(#compile, 2)
            local project = jj_project(config)
            stub_dev(project)
            local id = review_ready(project)
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)

            -- Refuse the land when the stub fails the lint row
            refused(project, id, {
                `Rerunning row 1 of 2 with \`{compile[1]}\`.`,
                "The compile row failed. Nothing was pushed.",
            }, { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark, STUB_EXIT = "1" })
            eq(fs.read(mark), "--remote lint")

            -- Land it once the stub passes and expect the test row to rerun after the lint row
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
            )
            eq(code, 0, out)
            ok(out:find(`Rerunning row 2 of 2 with \`{compile[2]}\`.`, 1, true), out)
            eq(fs.read(mark), "--remote test")

            -- Name both rows in the output and the done note
            local why = "(whole, because trunk moved since the check)"
            local ran = `Land reran \`{compile[1]}\` {why} and \`{compile[2]}\` {why}`
            ok(out:find(ran, 1, true), out)
            local list = comments(project.home)
            ok(list[#list].body:find(ran, 1, true), list[#list].body)
        end
    )

    test("land reruns the compile rows past a moved trunk and says the rest carried", function()
        -- Set up two compile rows that leave markers
        local marks = support.tempdir()
        local project =
            compile_project('compile = ["touch ' .. marks .. '/one", "touch ' .. marks .. '/two"]')
        local id = review_ready(project)
        local before = head(project.root)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and look for both markers
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(fs.is_file(marks .. "/one") and fs.is_file(marks .. "/two"), out)

        -- Name the rows and the carry in the output and the done note
        local because = " (whole, because trunk moved since the check)"
        local rows = "`touch " .. marks .. "/one`" .. because .. " and `touch " .. marks .. "/two`"
        ok(out:find("Land reran " .. rows .. because, 1, true), out)
        ok(out:find("the rest of the check carried over", 1, true), out)
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        ok(list[#list].body:find("Land reran `touch", 1, true), list[#list].body)
    end)

    test("land narrows the compile test row by the crossed trunk files and says so", function()
        -- Set a lint row and a test row, and a dev stub that records its arguments
        local mark = support.tempdir() .. "/args"
        local project = compile_project('compile = ["dev --remote lint", "dev --remote test"]')
        stub_dev(project)
        local id = review_ready(project)

        -- Move trunk through a module with a suite, which the card files do not touch
        trunk_moves(project, {
            ["a/lua/n.lua"] = "return 1\n",
            ["tests/lua/n_test.lua"] = 'require("n")\n',
        })
        rebase_onto_trunk(project.root)

        -- Land it and expect the test row to run the suite of the crossed module
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        eq(fs.read(mark), "--remote test -- tests/lua/n_test.lua")

        -- Name both rows with their scope and reason in the output and the done note
        local note = "Land reran `dev --remote lint` (whole, because trunk moved since the check)"
            .. " and `dev --remote test` (narrowed to 1 suite, because trunk moved since the"
            .. " check, and these suites read both the card files and the files trunk changed)"
        ok(out:find(note, 1, true), out)
        local list = comments(project.home)
        ok(list[#list].body:find(note, 1, true), list[#list].body)
    end)

    local EXEMPT_SETTING = 'review_exempt_check = "true"'

    local function checked_card(project)
        -- Bring a card to Verify with a recorded check and its outcomes ticked, and no review
        local id = reviewed_card(project)
        must(dev(project, { "board", "check", id }))
        tick_all(project, id)
        return id
    end

    test("land accepts an exempt card with no code or style review", function()
        -- Set the key on trunk and check a card whose row starts with it
        local project = compile_project(EXEMPT_SETTING)
        local id = checked_card(project)

        -- Land it with no review recorded
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
    end)

    test("land accepts an exempt card past require_recheck", function()
        -- Require a recheck of every kind and land an exempt card that has none
        local project = compile_project(EXEMPT_SETTING .. "\nrequire_recheck = true")
        local id = checked_card(project)
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
    end)

    test("land accepts an exempt card after a reword that keeps the patch", function()
        -- Reword the checked commit so the check carries to a new commit id
        local project = compile_project(EXEMPT_SETTING)
        local id = checked_card(project)
        jj(project.root, "describe", "-m", "feat: reworded")
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
    end)

    test("land still wants the reviews when review_exempt_check is unset", function()
        -- Check a card under a project that sets no key and expect both reviews wanted
        local project = jj_project()
        local id = checked_card(project)
        refused(project, id, { "No code review", "No style review" })
    end)

    test("land ignores a review_exempt_check that only the change sets", function()
        -- Leave trunk without the key and add it in the card's own working copy
        local project = jj_project()
        local path = project.root .. "/.dev/config.toml"
        local text = assert(fs.read(path), "read failed")
        assert(fs.write(path, `{text}\n[board.land]\n{EXEMPT_SETTING}\n`), "write failed")
        local id = checked_card(project)
        refused(project, id, { "No code review", "No style review" })
    end)

    test("land wants a test review of an exempt card that edits a test", function()
        -- Edit a test file in the card's change under the exemption
        local project = compile_project(EXEMPT_SETTING)
        assert(fs.mkdir(project.root .. "/tests/lua", { parents = true }), "mkdir failed")
        assert(fs.write(project.root .. "/tests/lua/x_test.luau", "return 1\n"), "write failed")
        local id = checked_card(project)
        local out = refused(project, id, { "no test review is recorded" })
        eq(out:find("No code review", 1, true), nil, out)
    end)

    test("land runs no compile row when the trunk base did not move", function()
        -- Reword the checked commit over the same base, so the check carries
        local marker = support.tempdir() .. "/compiled"
        local project = compile_project('compile = ["touch ' .. marker .. '"]')
        local id = review_ready(project)
        jj(project.root, "describe", "-m", "feat: reworded")

        -- Land it and expect no marker and no rerun line
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(not fs.is_file(marker), "the compile row ran")
        eq(out:find("Land reran", 1, true), nil, out)
    end)

    local function compile_ran(project, checked)
        -- Run the compile rows for the checked commit while counting the rows that run
        local ran = 0
        local problem = land.compile_problem({
            root = project.root,
            commit = checked,
            card = "abc12345",
            rows = { "false" },
            note = function()
                ran = ran + 1
            end,
        })
        return ran, problem
    end

    local function squashed_checked(project)
        -- Check a change on an unlanded parent, then squash the parent into it
        stack_on_parent(project, { args = { "-m", "test: parent" }, body = "mid\n" })
        local checked = head(project.root)
        jj(project.root, "squash", "--from", "@-", "--into", "@", "--use-destination-message")
        ok(head(project.root) ~= checked, "the squash must rewrite the commit")
        return checked
    end

    test("land runs no compile row for a squashed change on an unmoved trunk", function()
        local project = jj_project()
        local ran, problem = compile_ran(project, squashed_checked(project))
        eq(ran, 0)
        eq(problem, nil)
    end)

    test("land runs the compile rows once for a squashed change past a moved trunk", function()
        -- Move trunk through an unrelated file and rebase the squashed change onto it
        local project = jj_project()
        local checked = squashed_checked(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Expect the first row to run and fail the land
        local ran, problem = compile_ran(project, checked)
        eq(ran, 1)
        ok(problem and problem:find("compile row failed", 1, true), tostring(problem))
    end)

    test("land runs no compile row when the parent landed as a rewrite onto trunk", function()
        -- Check a change on an unlanded parent, then land the parent as a rewrite
        local project = jj_project()
        stack_on_parent(project, { args = { "-m", "test: parent" }, body = "mid\n" })
        local checked = head(project.root)
        jj(project.root, "describe", "-r", "@-", "-m", "test: parent reworded")
        jj(project.root, "bookmark", "set", "master", "-r", "@-")

        -- Expect trunk to count as unmoved
        local ran, problem = compile_ran(project, checked)
        eq(ran, 0)
        eq(problem, nil)
    end)

    test("land runs the compile rows when the checked commit's base cannot be read", function()
        local project = jj_project()
        local ran, problem = compile_ran(project, "0123456789abcdef0123456789abcdef01234567")
        eq(ran, 1)
        ok(problem and problem:find("compile row failed", 1, true), tostring(problem))
    end)

    test("land reruns no compile row when compile is unset", function()
        -- Leave the setting unset and stand a dev stub that records its arguments
        local mark = support.tempdir() .. "/args"
        local project = jj_project()
        assert(fs.write(project.home .. "/.config/dev/config.toml", ""), "write failed")
        stub_dev(project)
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and expect the stub never ran
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        ok(not fs.is_file(mark), "a default row ran")
        eq(out:find("Land reran", 1, true), nil, out)
    end)

    test("land reruns no compile row when compile is an explicit empty list", function()
        -- Set the list empty in the project, a row in the user config, and stand a dev stub
        local mark = support.tempdir() .. "/args"
        local project = compile_project("compile = []")
        local user = table.concat({ "[board.land]", 'compile = ["dev --remote lint"]', "" }, "\n")
        assert(fs.write(project.home .. "/.config/dev/config.toml", user), "write failed")
        stub_dev(project)
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and expect the stub never ran
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        ok(not fs.is_file(mark), "the user config row ran")
        eq(out:find("Land reran", 1, true), nil, out)
    end)

    test("land runs the compile rows only when the recheck rows did not run", function()
        -- Set a recheck row and a compile row that each leave a marker
        local marks = support.tempdir()
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            'recheck = ["touch ' .. marks .. '/recheck"]',
            'compile = ["touch ' .. marks .. '/compile"]',
            "",
        }, "\n"))
        project.edits_definition = true
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and expect only the recheck marker
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(fs.is_file(marks .. "/recheck"), "the recheck row never ran")
        ok(not fs.is_file(marks .. "/compile"), "the compile row ran")

        -- Name the recheck row and why it ran in the output and the done note
        local note = "Land reran `touch "
            .. marks
            .. "/recheck` (whole, because the change edits"
            .. " a check definition)"
        ok(out:find(note, 1, true), out)
        local list = comments(project.home)
        ok(list[#list].body:find(note, 1, true), list[#list].body)
    end)

    test("land refuses a compile value that is not a list of commands", function()
        local cases = {
            { 'compile = "dev --remote lint"', "The `board.land.compile` setting must be a list" },
            {
                'compile = { lint = "dev --remote lint" }',
                "The `board.land.compile` setting must be a list",
            },
            {
                "compile = [1]",
                "The `board.land.compile` setting has a row 1 that is not a string.",
            },
            {
                'compile = [""]',
                "The `board.land.compile` setting has a row 1 that cannot be run.",
            },
        }
        for _, case in ipairs(cases) do
            local project = compile_project(case[1])
            local id = review_ready(project)
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)
            refused(project, id, { case[2] }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        end
    end)

    test("land runs an always row on an unmoved trunk and an unchanged patch", function()
        -- Set an always row that leaves a marker and land the checked commit as it is
        local marker = support.tempdir() .. "/always"
        local project = compile_project(`always = ["touch {marker}"]`)
        local id = review_ready(project)
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })

        -- Expect the marker and the row named in the output and the done note
        eq(code, 0, out)
        ok(fs.is_file(marker), "the always row never ran")
        local named = `Land ran the always rows \`touch {marker}\``
        ok(out:find(named, 1, true), out)
        local list = comments(project.home)
        ok(list[#list].body:find(named, 1, true), list[#list].body)
    end)

    test("land refuses when an always row fails", function()
        -- Set a failing always row on an unmoved trunk
        local project = compile_project('always = ["false"]')
        local id = review_ready(project)

        -- Refuse the land naming the always row and its failure
        refused(project, id, {
            "Running row 1 of 1 with `false`",
            "The always row failed. Nothing was pushed.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end)

    local function dropped_always_land(moved)
        -- Hold a failing always row in trunk and drop it from the working project config
        local project = compile_project('always = ["false"]')
        local dropped = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
        assert(fs.write(project.root .. "/.dev/config.toml", dropped), "write failed")
        local id = review_ready(project)
        if moved then
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)
        end

        -- Refuse the land on trunk's row
        refused(project, id, {
            "Running row 1 of 1 with `false`",
            "The always row failed. Nothing was pushed.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end

    test(
        "land runs trunk's always row when the landing change drops it, nothing carried",
        function()
            dropped_always_land(false)
        end
    )

    test(
        "land runs trunk's always row when the landing change drops it, a commit carried",
        function()
            dropped_always_land(true)
        end
    )

    local function unreadable_trunk_land(moved)
        -- Fail every jj call that names the config file
        local project = compile_project('always = ["true"]')
        local id = review_ready(project)
        if moved then
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)
        end

        -- Refuse with the trunk-read reason
        refused(project, id, {
            `Card {id:sub(1, 8)} cannot land.`,
            "The `jj` command could not list .dev/config.toml at trunk.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP, LOG_FAIL_AT = TRUNK_CONFIG_FILESET })
    end

    test("land refuses when trunk's config cannot be read and nothing carried", function()
        unreadable_trunk_land(false)
    end)

    test("land refuses when trunk's config cannot be read and a commit carried", function()
        unreadable_trunk_land(true)
    end)

    test("land runs the user config always row when trunk sets none", function()
        -- Leave always unset in trunk and set a row in the user config
        local marker = support.tempdir() .. "/user-always"
        local project = compile_project("")
        local user = table.concat({ "[board.land]", `always = ["touch {marker}"]`, "" }, "\n")
        assert(fs.write(project.home .. "/.config/dev/config.toml", user), "write failed")
        local id = review_ready(project)

        -- Land it and expect the user row to have run
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(fs.is_file(marker), "the user config always row never ran")
    end)

    test("land runs trunk's failing always row ahead of a passing user config row", function()
        -- Hold a failing always row in trunk and a passing one in the user config
        local project = compile_project('always = ["false"]')
        local user = table.concat({ "[board.land]", 'always = ["true"]', "" }, "\n")
        assert(fs.write(project.home .. "/.config/dev/config.toml", user), "write failed")
        local id = review_ready(project)

        -- Refuse the land on trunk's row
        refused(project, id, {
            "Running row 1 of 1 with `false`",
            "The always row failed. Nothing was pushed.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
    end)

    local function logging_row(runs)
        -- Write a script that logs each run and name it as a row
        local script = support.tempdir() .. "/log.sh"
        local body = table.concat({ "#!/bin/sh", `echo run >>{runs}`, "" }, "\n")
        assert(fs.write(script, body), "write failed")
        return "sh " .. script
    end

    test("land runs an always row once when a compile row names it too", function()
        -- Set the same command as a compile row and an always row, each logging a run
        local runs = support.tempdir() .. "/runs"
        local row = logging_row(runs)
        local project =
            compile_project(table.concat({ `compile = ["{row}"]`, `always = ["{row}"]` }, "\n"))
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land past the moved trunk and count one run, with no always sentence
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), "run\n")
        eq(out:find("always rows", 1, true), nil, out)
    end)

    test("land runs an always row once when a recheck row names it too", function()
        -- Set the same command as a recheck row and an always row, each logging a run
        local runs = support.tempdir() .. "/runs"
        local row = logging_row(runs)
        local project = jj_project(table.concat({
            "",
            "[board.land]",
            `recheck = ["{row}"]`,
            `always = ["{row}"]`,
            "",
        }, "\n"))
        project.edits_definition = true
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and count one run
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), "run\n")
        eq(out:find("always rows", 1, true), nil, out)
    end)

    test("land runs no always row when always is unset or an empty list", function()
        -- Land the checked commit with the setting unset and then empty
        for _, setting in ipairs({ "", "always = []" }) do
            local project = compile_project(setting)
            local id = review_ready(project)
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )

            -- Expect no always sentence in the output or the done note
            eq(code, 0, out)
            eq(out:find("always rows", 1, true), nil, out)
            local list = comments(project.home)
            eq(list[#list].body:find("always rows", 1, true), nil, list[#list].body)
        end
    end)

    test("land refuses an always value that is not a list of commands", function()
        local cases = {
            { 'always = "dev sync --check"', "The `board.land.always` setting must be a list" },
            {
                'always = { sync = "dev sync --check" }',
                "The `board.land.always` setting must be a list",
            },
            { "always = [1]", "The `board.land.always` setting has a row 1 that is not a string." },
            {
                'always = [""]',
                "The `board.land.always` setting has a row 1 that cannot be run.",
            },
        }
        for _, case in ipairs(cases) do
            local project = compile_project(case[1])
            local id = review_ready(project)
            refused(project, id, { case[2] }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        end
    end)

    local function counting_project(runs, moves, setting)
        -- Start a row script that logs each run, set as a recheck row unless told otherwise
        local script = support.tempdir() .. "/rows.sh"
        local project
        if setting == "always" then
            project = compile_project(`always = ["sh {script}"]`)
        else
            project = recheck_project("sh " .. script)
        end
        local lines = { "#!/bin/sh", "echo run >>" .. runs }

        -- Make the script move trunk when asked to
        if moves then
            local marker = support.tempdir() .. "/moved"
            if moves == "once" then
                lines[#lines + 1] = "[ -e " .. marker .. " ] && exit 0"
                lines[#lines + 1] = "touch " .. marker
            end
            lines[#lines + 1] = "d=$(mktemp -d)"
            lines[#lines + 1] = "git clone -q --branch master " .. project.bare .. ' "$d/c"'
            lines[#lines + 1] = 'cd "$d/c" && echo "$d" >moved.txt && git add moved.txt'
            lines[#lines + 1] = "git -c user.name=t -c user.email=t@example.com commit -q -m moved"
            lines[#lines + 1] = "git push -q origin HEAD:refs/heads/master"
            lines[#lines + 1] = ""
        end

        -- Write the script and hand back the project
        assert(fs.write(script, table.concat(lines, "\n")), "write failed")
        return project
    end

    test("land keeps a held turn and stretches it for the recheck", function()
        -- Set up a recheck row that copies the board while it runs
        local snapshot = support.tempdir() .. "/board.json"
        local project = recheck_project("bin/snap")
        local script = table.concat({
            "#!/bin/sh",
            'cp "' .. support.board_file(project.home, "mine") .. '" "$SNAPSHOT"',
            "",
        }, "\n")
        assert(fs.write(project.root .. "/bin/snap", script), "write failed")
        must(dev_os.run({ "chmod", "755", project.root .. "/bin/snap" }))

        -- Hold the turn, then land onto a moved trunk
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        must(dev(project, { "board", "turn", id }))
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, SNAPSHOT = snapshot }
        )
        eq(code, 0, out)

        -- Check the board copy still shows a hold stretched past the lease
        local doc = assert(json.decode(assert(fs.read(snapshot))), "decode failed")
        local claim
        for _, card in ipairs(doc.cards) do
            if card.name == turn.NAME then
                claim = card.claim
            end
        end
        ok(type(claim) == "table", "the hold was not kept while the row ran")
        ok(claim.expires_at > store.stamp(os.time() + turn.LEASE_SECONDS + 60), claim.expires_at)
    end)

    test("land runs the always rows again after trunk moves during them", function()
        -- Set up an always row that logs each run and moves trunk on its first run only
        local runs = support.tempdir() .. "/runs"
        local project = counting_project(runs, "once", "always")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect two runs and the change on trunk
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), table.concat({ "run", "run", "" }, "\n"))
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land refuses after trunk moves in every recheck", function()
        -- Set up a row that moves trunk on every run
        local runs = support.tempdir() .. "/runs"
        local project = counting_project(runs, "always")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect the refusal
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 1, out)

        -- Check five runs, no push and no turn left held
        ok(out:find("Trunk moved during each of 5 rechecks", 1, true), out)
        eq(fs.read(runs), string.rep("run\n", 5))
        eq(fs.read(project.log), nil)
        eq(turn_holder(project.home), nil)
    end)

    local function held_row_project(opts)
        -- Write a row that logs each run and copies the board under the run's number
        local runs = support.tempdir() .. "/runs"
        local snaps = support.tempdir()
        local script = support.tempdir() .. "/rows.sh"
        local row = `sh {script}`
        local project = recheck_project(if opts.twice then `{row}", "{row}` else row)
        local lines = {
            "#!/bin/sh",
            `echo run >>{runs}`,
            `n=$(wc -l <{runs} | tr -d " ")`,
            `cp "{support.board_file(project.home, "mine")}" "{snaps}/$n"`,
        }

        -- Move trunk on the first run or on every run when asked to
        if opts.moves then
            lines[#lines + 1] = if opts.moves == "always"
                then "if true; then"
                else 'if [ "$n" = 1 ]; then'
            lines[#lines + 1] = "d=$(mktemp -d)"
            lines[#lines + 1] = `git clone -q --branch master {project.bare} "$d/c"`
            lines[#lines + 1] = 'cd "$d/c" && echo "$d" >moved.txt && git add moved.txt'
            lines[#lines + 1] = "git -c user.name=t -c user.email=t@example.com commit -q -m moved"
            lines[#lines + 1] = "git push -q origin HEAD:refs/heads/master"
            lines[#lines + 1] = "fi"
        end

        -- Wait a second in each run when asked to, then fail on the numbered run
        if opts.pause then
            lines[#lines + 1] = "sleep 1"
        end
        if opts.fail_on then
            lines[#lines + 1] = `if [ "$n" = {opts.fail_on} ]; then exit 1; fi`
        end
        lines[#lines + 1] = "exit 0"
        lines[#lines + 1] = ""
        assert(fs.write(script, table.concat(lines, "\n")), "write failed")
        return project, runs, snaps
    end

    local function claim_during(snaps, run)
        local doc = assert(json.decode(assert(fs.read(`{snaps}/{run}`))), "decode failed")
        for _, card in ipairs(doc.cards) do
            if card.name == turn.NAME and type(card.claim) == "table" then
                return card.claim
            end
        end
        return nil
    end

    test("land's next pass takes the landing turn after a pass lost to a moved trunk", function()
        -- Set up a row that moves trunk on its first run only
        local project, runs, snaps = held_row_project({ moves = "once" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect two passes and the hold announced
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), "run\nrun\n")
        ok(out:find("Holding the landing turn for card", 1, true), out)

        -- Check the first pass held no turn and the second held it stretched past the lease
        eq(claim_during(snaps, 1), nil)
        local claim = claim_during(snaps, 2)
        ok(claim ~= nil, "the second pass held no turn")
        ok(claim.expires_at > store.stamp(os.time() + turn.LEASE_SECONDS + 60), claim.expires_at)

        -- Check the landing gave the turn back
        eq(turn_holder(project.home), nil)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land leaves no turn held after five passes lost to a moved trunk", function()
        -- Set up a row that moves trunk on every run
        local project, runs, snaps = held_row_project({ moves = "always" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect the cap refusal with nothing pushed
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 1, out)
        ok(out:find("Trunk moved during each of 5 rechecks", 1, true), out)
        eq(fs.read(runs), string.rep("run\n", 5))
        eq(fs.read(project.log), nil)

        -- Check only the first pass ran without the turn, and no turn is held now
        eq(claim_during(snaps, 1), nil)
        for run = 2, 5 do
            ok(claim_during(snaps, run) ~= nil, `pass {run} held no turn`)
        end
        eq(turn_holder(project.home), nil)
    end)

    test("land leaves no turn held when a row fails on the held pass", function()
        -- Set up a row that moves trunk on its first run and fails on its second
        local project, runs, snaps = held_row_project({ moves = "once", fail_on = 2 })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect the row's refusal on the held pass
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 1, out)
        ok(out:find("recheck row failed. Nothing was pushed.", 1, true), out)
        eq(fs.read(runs), "run\nrun\n")
        ok(claim_during(snaps, 2) ~= nil, "the second pass held no turn")

        -- Check nothing was pushed and no turn is held now
        eq(fs.read(project.log), nil)
        eq(turn_holder(project.home), nil)
        eq(column_of(project.home), board.DEFAULT_NAMES.verify)
    end)

    test("land leaves no turn held when the hold outlives the cap", function()
        -- Set up a row that moves trunk on its first run, then open the board under the card
        local project, runs = held_row_project({ moves = "once" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Make every hold count as kept past the cap, land as the lander and undo every override
        local cap = turn.MAX_HOLD_SECONDS
        turn.MAX_HOLD_SECONDS = 0
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        turn.MAX_HOLD_SECONDS = cap
        restore()
        assert(passed, result)

        -- Refuse on the held pass before its rows run, and leave no turn held
        eq(result.code, 1, result.message)
        ok(result.message:find("the most it may be kept", 1, true), result.message)
        eq(fs.read(runs), "run\n")
        eq(turn_holder(project.home), nil)
    end)

    test("land renews the held turn before each row of the held pass", function()
        -- Set up two rows that each wait a second, the first run moving trunk
        local project, runs, snaps =
            held_row_project({ moves = "once", twice = true, pause = true })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect four runs, two on each pass
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), string.rep("run\n", 4))

        -- Check the second row of the held pass saw a later expiry than the first
        local first, second = claim_during(snaps, 3), claim_during(snaps, 4)
        ok(first ~= nil and second ~= nil, "a row of the held pass saw no turn")
        ok(second.expires_at > first.expires_at, `{first.expires_at} {second.expires_at}`)
    end)

    test("land refuses and holds nothing when the turn stays taken on the held pass", function()
        -- Set up a row that moves trunk on its first run, then open the board under the card
        local project, runs = held_row_project({ moves = "once" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Turn the held pass's ask away as if another lander held the turn
        local await = wiring.await_turn
        local asked
        wiring.await_turn = function(await_opts: any)
            if not await_opts.take then
                return await(await_opts)
            end
            asked = await_opts
            return nil, "The landing turn is held by dotfiles/other."
        end
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        wiring.await_turn = await
        restore()
        assert(passed, result)

        -- Expect a held ask of the recheck lease, a wait of ten minutes and the holder named
        eq(asked.take.hold, true)
        eq(asked.take.seconds, turn.RECHECK_LEASE_SECONDS)
        eq(asked.wait, 600)
        eq(result.code, 1, result.message)
        ok(result.message:find("cannot land. The landing turn is held by dotfiles/other.", 1, true))
        eq(fs.read(runs), "run\n")
        eq(turn_holder(project.home), nil)
    end)

    test("land takes no second hold when the caller holds the turn already", function()
        -- Hold the turn, then land past a row that moves trunk on its first run
        local project, runs, snaps = held_row_project({ moves = "once" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        must(dev(project, { "board", "turn", id }))
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Expect two passes under the one hold and no announcement of a new one
        eq(fs.read(runs), "run\nrun\n")
        ok(claim_during(snaps, 1) ~= nil and claim_during(snaps, 2) ~= nil, "a pass held no turn")
        eq(out:find("Holding the landing turn", 1, true), nil, out)
        eq(turn_holder(project.home), nil)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land rechecks again when trunk moves during the recheck", function()
        -- Set up a row that moves trunk on its first run only
        local runs = support.tempdir() .. "/runs"
        local project = counting_project(runs, "once")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect two runs
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), table.concat({ "run", "run", "" }, "\n"))

        -- Check that both the moved trunk and the change landed
        local log = dev_os.capture({ "git", "-C", project.bare, "log", "master", "--format=%s" })
        ok(log:find("moved", 1, true), log)
        ok(log:find("feat: work", 1, true), log)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land pushes after one recheck when trunk stays put", function()
        -- Set up a row that leaves trunk alone
        local runs = support.tempdir() .. "/runs"
        local project = counting_project(runs, false)
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect one run
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(fs.read(runs), "run\n")

        -- Check the card is Done
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("a failed recheck row refuses the land and leaves trunk alone", function()
        -- Set up a recheck row that fails and move trunk through an unrelated file
        local project = recheck_project("false")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land and expect the refusal naming the row
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("recheck row failed. Nothing was pushed.", 1, true), out)
        ok(out:find("fail - false", 1, true), out)

        -- Check nothing was pushed and the card stays in Verify
        eq(fs.read(project.log), nil)
        eq(column_of(project.home), board.DEFAULT_NAMES.verify)
    end)

    local NAMED_ROW = "dev --remote test -- tests/y_test.lua"

    local function named_recheck(log_line)
        -- Set a named recheck row whose fake ci run prints the given test log
        local project = recheck_project(NAMED_ROW)
        local stubs = support.tempdir()
        local fakes = {
            dev = { "#!/bin/sh", "echo run 075b00", "" },
            ci = {
                "#!/bin/sh",
                'case "$*" in',
                [[--json\ --version) echo '{"protocol":132}' ;;]],
                `*logs*) echo "{log_line}" ;;`,
                [[*ps*) echo '{"status":"passed","jobs":[{"name":"test","state":"passed"}]}' ;;]],
                "*) exit 1 ;;",
                "esac",
                "",
            },
        }
        for name, lines in pairs(fakes) do
            assert(fs.write(`{stubs}/{name}`, table.concat(lines, "\n")), "write failed")
            must(dev_os.run({ "chmod", "755", `{stubs}/{name}` }))
        end

        -- Move trunk so the recheck rows run, then land
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        local path = `{stubs}:{project.root}/bin:{dev_os.getenv("PATH")}`
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, PATH = path }
        )
        return out, code, project
    end

    test("a recheck row that names a test its own run log lacks refuses the land", function()
        local out, code, project = named_recheck("PASS tests/x_test.lua")
        eq(code, 1, out)
        ok(out:find("recheck row failed. Nothing was pushed.", 1, true), out)
        ok(out:find("no result line names tests/y_test.lua", 1, true), out)
        eq(fs.read(project.log), nil)
        eq(column_of(project.home), board.DEFAULT_NAMES.verify)
    end)

    test("a recheck row that names a test its own run log holds lands", function()
        local out, code, project = named_recheck("PASS tests/y_test.lua")
        eq(code, 0, out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("a failed recheck puts a hold back to its own lease", function()
        -- Hold the turn, then land onto a moved trunk with a failing recheck row
        local project = recheck_project("false")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        must(dev(project, { "board", "turn", id }))
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)

        -- Check the kept hold expires within its own lease plus a minute
        local doc = assert(
            json.decode(assert(fs.read(support.board_file(project.home, "mine")))),
            "decode failed"
        )
        local claim
        for _, card in ipairs(doc.cards) do
            if card.name == turn.NAME then
                claim = card.claim
            end
        end
        ok(type(claim) == "table", "the hold was not kept")
        ok(claim.expires_at <= store.stamp(os.time() + turn.HOLD_SECONDS + 60), claim.expires_at)
    end)

    test("land skips the recheck rows over unrelated trunk files", function()
        -- Set up a recheck row that leaves a marker and move trunk far from the patch
        local marker = support.tempdir() .. "/rechecked"
        local project = recheck_project("touch " .. marker, true)
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Check the row never ran and the card is Done
        ok(not fs.is_file(marker), "the recheck row ran")
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land skips the recheck when the check sits on the current trunk", function()
        -- Set up a recheck row that leaves a marker and review the change on current trunk
        local marker = support.tempdir() .. "/rechecked"
        local project = recheck_project("touch " .. marker)
        local id = review_ready(project)

        -- Land it with trunk unmoved
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Check the row never ran
        ok(not fs.is_file(marker), "the recheck row ran")
    end)

    test("land reruns trunk's recheck rows when the change empties its own", function()
        -- Set up a recheck row on trunk and a change that empties it
        local marker = support.tempdir() .. "/rechecked"
        local project = recheck_project("touch " .. marker)
        assert(fs.write(project.root .. "/.dev/config.toml", NARROWED), "write failed")

        -- Move trunk through an unrelated file and rebase onto it
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and look for the marker
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(fs.is_file(marker), "trunk's recheck row never ran")
    end)

    test("land ignores a recheck row the change adds to its own config", function()
        -- Give the change a config that adds a failing recheck row
        local project = jj_project()
        local config = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
            "[board.land]",
            'recheck = ["false"]',
            "",
        }, "\n")
        assert(fs.write(project.root .. "/.dev/config.toml", config), "write failed")

        -- Move trunk over an unrelated file and rebase onto it
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it and check the row never failed the land
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(not out:find("recheck row failed", 1, true), out)
    end)

    test("land stays put when the push after a carry is rejected", function()
        -- Verify a card and rebase it past a trunk move
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it through a stub whose push is rejected
        local out, code = dev(project, { "board", "land", id }, {
            LAND_CODE = "1",
            LAND_MSG = "push rejected: trunk moved",
        })

        -- Report the failed jj land and leave the card in Verify
        eq(code, 1, out)
        ok(out:find("`jj land` failed with this output.", 1, true), out)
        ok(out:find("push rejected: trunk moved", 1, true), out)
        eq(column_of(project.home), support.COLUMN_NAME.VERIFY)
    end)

    local function script(project, name, lines)
        local body = { "#!/bin/sh" }
        for _, line in ipairs(lines) do
            body[#body + 1] = line
        end
        body[#body + 1] = ""
        local path = `{project.root}/bin/{name}`
        assert(fs.write(path, table.concat(body, "\n")), "write failed")
        must(dev_os.run({ "chmod", "755", path }))
    end

    local function rows_project(setting)
        -- Set a recheck row that logs each run, and the row's own config
        local project = jj_project(table.concat({ "", "[board.land]", setting, "" }, "\n"))
        project.edits_definition = true
        script(project, "mark", { 'echo ran >>"$MARK"' })
        script(project, "always", { 'echo always >>"$ALWAYS"' })
        return project
    end

    local function land_notes(project)
        local held = {}
        for _, comment in ipairs(comments(project.home)) do
            if comment.body:find("^dev%-land%-rows:") then
                held[#held + 1] = comment
            end
        end
        return held
    end

    local function stopped_land(project, id, env)
        -- Move trunk so the recheck row runs, then land through a stub whose push is rejected
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        env.LAND_CODE, env.LAND_MSG = "1", "push rejected: trunk moved"
        local out, code = dev(project, { "board", "land", id }, env)
        eq(code, 1, out)
        ok(out:find("push rejected: trunk moved", 1, true), out)
        eq(column_of(project.home), support.COLUMN_NAME.VERIFY)
    end

    test("land run again after a rejected push runs no recheck row that passed", function()
        -- Stop a land at its push after the recheck row passed
        local mark = support.tempdir() .. "/ran"
        local project = rows_project(MARK_ROW)
        local id = review_ready(project)
        stopped_land(project, id, { MARK = mark })
        eq(fs.read(mark), "ran\n")

        -- Expect the record to name the commit, the row and its result
        local commit = head(project.root)
        local record = assert(landrows.earlier_rows(comments(project.home), commit))
        eq(record.commit, commit)
        eq(record.rows, { { name = "recheck", run = "bin/mark", run_id = "-" } })

        -- Land it again and expect the row to stay unrun, named in the output and the done note
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        eq(fs.read(mark), "ran\n")
        eq(#land_notes(project), 1)
        local why = `it passed on commit {land.short(commit)} in an earlier land`
        ok(out:find(`Skipping row 1 of 1 with \`bin/mark\`: {why}.`, 1, true), out)
        local list = comments(project.home)
        ok(list[#list].body:find(`Land skipped \`bin/mark\`: {why}.`, 1, true), list[#list].body)
    end)

    test("land run again after a rejected push runs no compile row that passed", function()
        -- Stop a land at its push after the compile row passed past a moved trunk
        local mark = support.tempdir() .. "/ran"
        local project = rows_project('compile = ["bin/mark"]')
        local id = review_ready(project)
        stopped_land(project, id, { MARK = mark })
        eq(fs.read(mark), "ran\n")

        -- Land it again and expect the compile row to stay unrun
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        eq(fs.read(mark), "ran\n")
        ok(out:find("Skipping row 1 of 1 with `bin/mark`: it passed on commit", 1, true), out)
    end)

    test(
        "land runs the recheck rows again for a reworded commit its record does not name",
        function()
            -- Stop a land after its row passed, then reword the commit
            local mark = support.tempdir() .. "/ran"
            local project = rows_project(MARK_ROW)
            local id = review_ready(project)
            stopped_land(project, id, { MARK = mark })
            jj(project.root, "describe", "-m", "feat: work, reworded")

            -- Expect the row to run again
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
            )
            eq(code, 0, out)
            eq(fs.read(mark), "ran\nran\n")
            eq(out:find("Skipping row", 1, true), nil, out)
        end
    )

    test("land runs the recheck rows again past a trunk that moved after its record", function()
        -- Stop a land after its row passed, then move trunk and rebase onto it
        local mark = support.tempdir() .. "/ran"
        local project = rows_project(MARK_ROW)
        local id = review_ready(project)
        stopped_land(project, id, { MARK = mark })
        trunk_moves(project, { ["more.txt"] = "more\n" })
        rebase_onto_trunk(project.root)

        -- Expect the row to run again
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark }
        )
        eq(code, 0, out)
        eq(fs.read(mark), "ran\nran\n")
        eq(out:find("Skipping row", 1, true), nil, out)
    end)

    test("land runs the always rows again for a commit its record covers", function()
        -- Stop a land after its recheck and always rows passed
        local mark, always = support.tempdir() .. "/ran", support.tempdir() .. "/always"
        local project = rows_project(MARK_ROW .. '\nalways = ["bin/always"]')
        local id = review_ready(project)
        stopped_land(project, id, { MARK = mark, ALWAYS = always })
        eq(fs.read(always), "always\n")

        -- Land it again and expect the recheck row skipped and the always row run again
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, MARK = mark, ALWAYS = always }
        )
        eq(code, 0, out)
        eq(fs.read(mark), "ran\n")
        eq(fs.read(always), "always\nalways\n")
    end)

    test("land writes no record when a recheck row fails", function()
        -- Fail the recheck row past a moved trunk
        local project = recheck_project("false")
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        refused(project, id, { "recheck row failed" }, { LAND_TRUNK = LAND_TRUNK_KEEP })

        -- Expect no record on the card
        eq(landrows.earlier_rows(comments(project.home), head(project.root)), nil)
    end)

    test("land names the ci hub that refused a recheck row with exit 12", function()
        -- Give the recheck row a ci stub that the closed hub refuses
        local closed = "error: the hub is closed since 1m ago by agent:ops: protocol 67 deploy; "
            .. "open it with `ci hub open`"
        local project = recheck_project("bin/hub")
        script(project, "hub", { `echo '{closed}' >&2`, "exit 12" })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Expect the row, the hub's line, the push and the way on in the refusal
        local out = refused(project, id, {
            "The ci hub refused land row 1 of 1 (bin/hub). Nothing was pushed.",
            "The hub said: error: the hub is closed since 1m ago by agent:ops",
            `Run \`dev board land {id:sub(1, 8)}\` again once the hub takes work.`,
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(out:find("recheck row failed", 1, true), nil, out)
        eq(landrows.earlier_rows(comments(project.home), head(project.root)), nil)
    end)

    test("land names the ci hub that refused a compile row with exit 12", function()
        -- Give the compile row a stub that exits 12 with a reason
        local project = rows_project('compile = ["bin/cap"]')
        script(project, "cap", {
            "echo 'error: the hub stays shut.' >&2",
            "exit 12",
        })
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Expect the refusal to name the row and the hub's line
        local out = refused(project, id, {
            "The ci hub refused land row 1 of 1 (bin/cap). Nothing was pushed.",
            "The hub said: error: the hub stays shut.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(out:find("compile row failed", 1, true), nil, out)
    end)

    test("land names the ci hub that refused an always row", function()
        -- Give the always row a stub that exits 12 with a reason
        local project = rows_project('always = ["bin/cap"]')
        script(project, "cap", {
            "echo 'error: the hub stays shut.' >&2",
            "exit 12",
        })
        local id = review_ready(project)

        -- Expect the refusal to name the row and the hub's line
        local out = refused(project, id, {
            "The ci hub refused land row 1 of 1 (bin/cap). Nothing was pushed.",
            "The hub said: error: the hub stays shut.",
        }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(out:find("always row failed", 1, true), nil, out)
    end)

    test("land does not carry a pass over a failed run at the rebased commit", function()
        -- Verify a card whose check fails once trunk adds the file, and rebase it
        local project = jj_project()
        local id = review_ready(project, "! test -e docs.txt")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Run the check at the rebased commit and see it fail
        local out, code = dev(project, { "board", "check", id })
        ok(code ~= 0, out)

        -- Refuse the land for the failed row
        refused(project, id, { "did not pass every row" })
    end)

    test("land does not carry over an expect-fail record at the rebased commit", function()
        -- Verify a card and rebase it past a trunk move
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Record an expect-fail check at the rebased commit
        dev(project, { "board", "check", id, "--expect-fail" })

        -- Refuse the land for want of a passing run
        refused(project, id, { "No run of `dev board check` is recorded" })
    end)

    test("land does not carry over an unreadable record at the rebased commit", function()
        -- Verify a card and rebase it past a trunk move
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Note an unreadable check record at the rebased commit
        local record = table.concat({
            "dev-check: commit=" .. head(project.root) .. " change=chg mode=run",
            "1 pass dev lint",
        }, "\n")
        local backend, restore = board_at(project.home)
        for _, card in ipairs(assert(backend:cards())) do
            if card.id:sub(1, #id) == id then
                assert(backend:note(card.id, record))
            end
        end
        restore()

        -- Refuse the land and ask for a fresh check
        refused(project, id, { "could not be read", "Run `dev board check` again." })
    end)

    local function child_workspace(project, name, files)
        local dir = assert(fs.realpath(support.tempdir())) .. "/" .. name
        jj(project.root, "workspace", "add", dir, "--name", name, "-r", "@")
        for path, body in pairs(files or {}) do
            assert(fs.write(dir .. "/" .. path, body), "write failed")
        end
        return dir
    end

    test("land moves a child workspace onto the rebased commit and names it", function()
        local project = jj_project()
        local id = review_ready(project)
        local dir = child_workspace(project, "my kid", { ["kid.txt"] = "kid\n" })
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        ok(out:find("Moved the workspace my kid at " .. dir, 1, true), out)
        local parent = jj(dir, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
        local trunk = jj(dir, "log", "-r", "master", "--no-graph", "-T", "commit_id")
        eq(parent, trunk)
        eq(fs.read(dir .. "/kid.txt"), "kid\n")
    end)

    test("land leaves a child workspace with conflicts alone and names it", function()
        -- Verify a card and give a child workspace a clashing file
        local project = jj_project()
        local id = review_ready(project)
        local dir = child_workspace(project, "kid", { ["docs.txt"] = "child docs\n" })
        trunk_moves(project, { ["docs.txt"] = "docs\n" })

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Name the workspace it left alone
        local left = "Left the workspace kid at " .. dir .. " alone: its commit has conflicts"
        ok(out:find(left, 1, true), out)
        eq(out:find("Moved the workspace kid", 1, true), nil, out)
    end)

    test("a rebase that leaves a conflict does not carry the check", function()
        -- Verify a card
        local project = jj_project()
        local id = review_ready(project)

        -- Rebase it onto a trunk edit that clashes with its own
        trunk_moves(project, { ["shared.txt"] = LAST_CLASH })
        rebase_onto_trunk(project.root)

        -- Refuse because the commit holds conflicts
        refused(project, id, {
            "The working-copy commit has conflicts",
            "run `dev board check` again",
        })
    end)

    test("land names only the unticked outcome after a rebase that the carry accepts", function()
        -- Put the shared file on trunk and rebase onto it
        local project = jj_project()
        trunk_moves(project, { ["shared.txt"] = SHARED })
        rebase_onto_trunk(project.root)

        -- Change the file and bring a card to Verify with its reviews and check
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")
        local id = reviewed_card(project)
        approve_reviews(project, id)
        must(dev(project, { "board", "check", id }))

        -- Move trunk and rebase again
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse for the unticked outcomes alone
        local out = refused(project, id, { "3 of 3 outcomes are unticked" })
        eq(out:find("review of", 1, true), nil, out)
        eq(out:find("No run of `dev board check`", 1, true), nil, out)
    end)

    test("land names the column beside the carry after an accepted rebase", function()
        -- Verify a card and move it back to In Progress
        local project = jj_project()
        local id = review_ready(project)
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }))

        -- Move trunk and rebase onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse naming the column, not the carry
        local out = refused(project, id, { "only a card in" })
        eq(out:find("earlier commit", 1, true), nil, out)
        eq(out:find("No run of `dev board check`", 1, true), nil, out)
    end)

    test("land carries over a rebase past a changed former shared path", function()
        -- Verify a card and move trunk over a path it shares
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["lib/core.txt"] = "core\n" })
        rebase_onto_trunk(project.root)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Reach Done
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land refuses the carry when jj cannot compare the checked commit", function()
        -- Verify a card
        local project = jj_project()
        local id = review_ready(project)

        -- Move trunk and rebase onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse when the interdiff fails
        refused(
            project,
            id,
            { "The `jj` command could not compare the checked commit" },
            { INTERDIFF_FAIL = "1" }
        )
    end)

    test("land carries a child's check after its checked parent landed rewritten", function()
        -- Verify a change over a described parent and note its commit
        local project = jj_project()
        stack_on_parent(project, { args = { "-m", "feat: parent" }, body = "mid\n" })
        local id = verified_card(project)
        local before = head(project.root)

        -- Land the parent on trunk rewritten
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        jj(project.root, "rebase", "-s", "@-", "-d", "master")
        jj(project.root, "bookmark", "set", "master", "-r", "@-")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")
        ok(head(project.root) ~= before, "the rebase must rewrite the child")

        -- Land the child through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry in the done comment and reach Done
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land carries a child's check past a trunk commit that its parent landed over", function()
        -- Put the shared file on trunk and verify a child that edits it over a parent
        local project = jj_project()
        trunk_moves(project, { ["shared.txt"] = SHARED })
        stack_on_parent(project, { args = { "-m", "feat: parent" }, body = "mid\n" })
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")
        local id = verified_card(project)
        local before = head(project.root)

        -- Land the parent on a trunk that edited the shared file's first line
        trunk_moves(project, { ["shared.txt"] = FIRST_EDIT })
        jj(project.root, "rebase", "-s", "@-", "-d", "master")
        jj(project.root, "bookmark", "set", "master", "-r", "@-")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Land the child and note the carry in the done comment
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        local list = comments(project.home)
        carried_note(list[#list].body, before)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("land refuses a rebase that changes the patch and names the checked commit", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Change the patch, then rebase onto a trunk edit
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")
        trunk_moves(project, { ["shared.txt"] = FIRST_EDIT })
        rebase_onto_trunk(project.root)

        -- Refuse, naming the checked commit
        refused(project, id, {
            "This commit differs from the checked commit " .. before:sub(1, 12),
        })
    end)

    test("land refuses the carry when the checked commit sat off trunk's ancestry", function()
        -- Put the shared file on trunk and start a side commit off it
        local project = jj_project()
        trunk_moves(project, { ["shared.txt"] = SHARED })
        jj(project.root, "new", "master", "-m", "side")
        assert(fs.write(project.root .. "/side.txt", "side\n"), "write failed")

        -- Start the work on the side commit and change the shared file
        jj(project.root, "new", "-m", "feat: work")
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")

        -- Verify the card, move trunk and rebase onto it
        local id = verified_card(project)
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse, since the checked commit is off trunk's ancestry
        refused(project, id, { "does not sit on a single ancestor of trunk" })
    end)

    test("land refuses a carry from a checked commit of another change", function()
        -- Bring a card to Verify with its outcomes ticked
        local project = jj_project()
        local id = reviewed_card(project)
        tick_all(project, id)

        -- Build records at the trunk commit, which is of another change
        local trunk = jj(project.root, "log", "-r", "@-", "--no-graph", "-T", "commit_id")
        local change = jj(project.root, "log", "-r", "@", "--no-graph", "-T", "change_id")
        local at = { commit = trunk, change = change }
        local records = {
            check.record(at, { { result = check.Result.PASS, run_id = "-", run = "true" } }, false),
            review.record(review.Kind.CODE, "rev", at, review.Verdict.CLEAN),
            review.record(review.Kind.STYLE, "rev", at, review.Verdict.CLEAN),
        }

        -- Note them on the card
        local backend, restore = board_at(project.home)
        for _, card in ipairs(assert(backend:cards())) do
            if card.id:sub(1, #id) == id then
                for _, body in ipairs(records) do
                    assert(backend:note(card.id, body))
                end
            end
        end
        restore()

        -- Refuse and leave the card as it was
        local before = #comments(project.home, id)
        refused(project, id, {
            "The checked commit " .. trunk:sub(1, 12) .. " is not of change",
        })
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
        eq(#comments(project.home, id), before)
    end)

    local function reviewed_and_checked(opts)
        local project, id = opts.project, opts.id
        approve_reviews(project, id)
        must(dev(project, { "board", "check", id }))
        return head(project.root)
    end

    local function two_checked_commits(opts)
        -- Put the shared file on trunk and rebase onto it
        local project = opts.project
        trunk_moves(project, { ["shared.txt"] = SHARED })
        rebase_onto_trunk(project.root)

        -- Add a card with its outcomes ticked
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")
        local id = reviewed_card(project)
        tick_all(project, id)

        -- Review and check a first commit
        local older = reviewed_and_checked({ project = project, id = id })

        -- Change the file and check a second commit
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")
        local newer = reviewed_and_checked({ project = project, id = id })

        -- Make the final edit and rebase past a trunk move
        assert(fs.write(project.root .. "/shared.txt", opts.final_shared), "write failed")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Tick the outcomes again at the commit that lands
        tick_all(project, id)

        -- Answer the seats at the first commit when its patch is the one that lands
        if opts.final_shared == LAST_EDIT then
            for _, kind in ipairs(review.REQUIRED_KINDS) do
                must(record_review(project, id, { kind = kind, rev = older }))
            end
        end
        return id, older, newer
    end

    local function carry_commits(final_shared)
        local project = jj_project()
        local id, older, newer = two_checked_commits({
            project = project,
            final_shared = final_shared,
        })
        return project, id, older, newer
    end

    test("land carries from an older checked commit when the newest one differs", function()
        -- Build a card checked at two commits and rebased past a trunk move
        local project, id, older = carry_commits(LAST_EDIT)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry from the older checked commit
        local list = comments(project.home)
        carried_note(list[#list].body, older)
    end)

    test("a commit with two passing runs still carries", function()
        -- Put the shared file on trunk and rebase onto it
        local project = jj_project()
        trunk_moves(project, { ["shared.txt"] = SHARED })
        rebase_onto_trunk(project.root)

        -- Add a card with its outcomes ticked
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")
        local id = reviewed_card(project)
        tick_all(project, id)

        -- Check the first commit twice
        local older = reviewed_and_checked({ project = project, id = id })
        must(dev(project, { "board", "check", id }))

        -- Change the file and check a second commit
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")
        reviewed_and_checked({ project = project, id = id })

        -- Restore the first patch, move trunk and rebase onto it
        assert(fs.write(project.root .. "/shared.txt", LAST_EDIT), "write failed")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Review the commit that lands, since a seat holds only its newest answer
        approve_reviews(project, id)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry from the first commit
        local list = comments(project.home)
        carried_note(list[#list].body, older)
    end)

    test("land carries a checked commit whose reviews sit at an earlier identical patch", function()
        -- Bring a card to Verify with its reviews
        local project = jj_project()
        local id = reviewed_card(project)
        tick_all(project, id)
        approve_reviews(project, id)

        -- Re-describe the commit and check it afresh
        jj(project.root, "describe", "-m", "feat: work again")
        must(dev(project, { "board", "check", id }))
        local at_check = head(project.root)

        -- Move trunk and rebase onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Note the carry from the checked commit
        local list = comments(project.home)
        carried_note(list[#list].body, at_check)
    end)

    local function seats_at(commit)
        return {
            seat(review.Kind.CODE, review.SeatVerdict.APPROVED, commit),
            seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, commit),
            seat(RECHECK_CODE, review.SeatVerdict.APPROVED, commit),
            seat(RECHECK_STYLE, review.SeatVerdict.APPROVED, commit),
        }
    end

    local function stale_line(name, answered, landing)
        return "The reviewer seat "
            .. name
            .. " approved commit "
            .. land.short(answered)
            .. ", not the commit "
            .. land.short(landing)
            .. " that would land."
    end

    test("a seat that answered an earlier commit with an empty interdiff is met", function()
        local project = jj_project()
        local answered = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local seats = seats_at(answered)
        eq(land.seats_problem(seats, landing, seat_opts()), {
            stale_line(review.Kind.CODE, answered, landing),
            stale_line(review.Kind.STYLE, answered, landing),
            stale_line(RECHECK_CODE, answered, landing),
            stale_line(RECHECK_STYLE, answered, landing),
        })
        local opts = { comments = {}, root = project.root }
        eq(land.seats_problem(seats, landing, opts), {})
        local changes = seat(review.Kind.CODE, review.SeatVerdict.CHANGES_NEEDED, answered)
        eq(land.seats_problem({ changes }, landing, opts), {
            "The reviewer seat " .. review.Kind.CODE .. " asks for changes.",
        })
    end)

    test(
        "a jj review at an earlier commit that differs by an executable bit asks for a recheck",
        function()
            -- Review one commit, then rewrite it with the same patch and a changed file mode
            local project = jj_project()
            local first = head(project.root)
            local reviews = {}
            for _, kind in ipairs({ review.Kind.CODE, review.Kind.STYLE }) do
                reviews[#reviews + 1] = {
                    body = `dev-review: kind={kind} by=r commit={first} change=-`,
                }
            end
            jj(project.root, "describe", "-m", "feat: work again")
            local state = { commit = head(project.root), change = "-" }
            eq(land.missing_reviews(reviews, state, project.root), {})

            -- Flip the executable bit and expect both reviews to go missing
            must(dev_os.run({ "chmod", "755", project.root .. "/work.txt" }))
            state = { commit = head(project.root), change = "-" }
            eq(#land.missing_reviews(reviews, state, project.root), 2)
        end
    )

    test("a held recheck seat passes beside seats at an identical earlier commit", function()
        -- Approve one commit, then land its identical rewording with the recheck seats held
        local project = jj_project()
        local answered = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local seats = {
            seat(review.Kind.CODE, review.SeatVerdict.APPROVED, answered),
            seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, answered),
            seat(RECHECK_CODE, nil, nil, "r"),
            seat(RECHECK_STYLE, nil, nil, "r"),
        }

        -- Refuse the held seats while the identical patch goes unread
        eq(#land.seats_problem(seats, landing, seat_opts()), 4)

        -- Pass them once the identical earlier commit counts
        eq(land.seats_problem(seats, landing, { comments = {}, root = project.root }), {})
    end)

    test("a seat at an earlier commit with a changed patch is refused", function()
        local project = jj_project()
        local answered = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local landing = head(project.root)
        ok(landing ~= answered)
        local opts = { comments = {}, root = project.root }
        eq(land.seats_problem(seats_at(answered), landing, opts), {
            stale_line(review.Kind.CODE, answered, landing),
            stale_line(review.Kind.STYLE, answered, landing),
            stale_line(RECHECK_CODE, answered, landing),
            stale_line(RECHECK_STYLE, answered, landing),
        })
    end)

    local function recheck_both(commit, verdict)
        return {
            rechecked_as(review.Kind.CODE, commit, verdict),
            rechecked_as(review.Kind.STYLE, commit, verdict),
        }
    end

    test("a recheck on an identical earlier commit covers a stale seat", function()
        -- Review one commit, recheck a wording fix, then land a trunk-only rebase of it
        local project = jj_project()
        local reviewed = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local rechecked = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local seats = {
            seat(review.Kind.CODE, review.SeatVerdict.APPROVED, reviewed),
            seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, reviewed),
        }
        local opts = {
            comments = recheck_both(rechecked, review.Verdict.CLEAN),
            root = project.root,
        }

        -- Cover the seats through the identical earlier recheck
        eq(land.seats_problem(seats, landing, opts), {})

        -- Leave the seats stale when no root lets the patch compare
        opts.root = nil
        eq(#land.seats_problem(seats, landing, opts), 2)
    end)

    test("required_rechecks counts a recheck on an identical earlier commit", function()
        -- Recheck both kinds, then reword the commit
        local project = jj_project()
        local rechecked = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local comments = recheck_both(rechecked, review.Verdict.CLEAN)
        local state = { commit = landing, change = "chg" }

        -- Count the earlier recheck when the root lets the patch compare
        eq(land.required_rechecks(comments, state, project.root), {})

        -- Skip a kind whose command an earlier line already names
        eq(#land.required_rechecks({}, state, project.root), 2)
        local reported =
            { "Record a recheck with `dev board review --kind recheck --of code --rev @`." }
        eq(#land.required_rechecks({}, state, project.root, reported), 1)
    end)

    test("a recheck on a commit with a different patch does not cover a seat", function()
        local project = jj_project()
        local reviewed = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local rechecked = head(project.root)
        assert(fs.write(project.root .. "/again.txt", "again\n"), "write failed")
        local landing = head(project.root)
        local opts = {
            comments = recheck_both(rechecked, review.Verdict.CLEAN),
            root = project.root,
        }
        local seats = { seat(review.Kind.CODE, review.SeatVerdict.APPROVED, reviewed) }
        eq(land.seats_problem(seats, landing, opts), {
            stale_line(review.Kind.CODE, reviewed, landing),
        })
    end)

    test("a clean recheck at the carried commit covers a stale seat", function()
        -- Approve one commit, recheck a changed one, then land a third carried from the second
        local project = jj_project()
        local reviewed = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local rechecked = head(project.root)
        assert(fs.write(project.root .. "/again.txt", "again\n"), "write failed")
        local landing = head(project.root)
        local seats = {
            seat(review.Kind.CODE, review.SeatVerdict.APPROVED, reviewed),
            seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, reviewed),
        }
        local comments = recheck_both(rechecked, review.Verdict.CLEAN)

        -- Accept the seats once the carried commit is named
        local carried = { comments = comments, root = project.root, carried = rechecked }
        eq(land.seats_problem(seats, landing, carried), {})

        -- Refuse them while the recheck sits at a commit that is not carried
        local opts = { comments = comments, root = project.root }
        eq(land.seats_problem(seats, landing, opts), {
            stale_line(review.Kind.CODE, reviewed, landing),
            stale_line(review.Kind.STYLE, reviewed, landing),
        })
    end)

    test("a needs-work recheck at the carried commit still refuses", function()
        -- Recheck clean at the carried commit, then a newer recheck of the code kind needs work
        local project = jj_project()
        local reviewed = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local rechecked = head(project.root)
        assert(fs.write(project.root .. "/again.txt", "again\n"), "write failed")
        local landing = head(project.root)
        local seats = {
            seat(review.Kind.CODE, review.SeatVerdict.APPROVED, reviewed),
            seat(review.Kind.STYLE, review.SeatVerdict.APPROVED, reviewed),
        }
        local comments = recheck_both(rechecked, review.Verdict.CLEAN)
        comments[#comments + 1] =
            rechecked_as(review.Kind.CODE, rechecked, review.Verdict.NEEDS_WORK)
        local opts = { comments = comments, root = project.root, carried = rechecked }

        -- Refuse the code seat and keep the style seat met
        eq(land.seats_problem(seats, landing, opts), {
            stale_line(review.Kind.CODE, reviewed, landing),
        })

        -- Refuse both seats when each kind needs work at the carried commit
        local both = recheck_both(rechecked, review.Verdict.NEEDS_WORK)
        local refused = { comments = both, root = project.root, carried = rechecked }
        eq(#land.seats_problem(seats, landing, refused), 2)
    end)

    test("a minor seat cleared by a recheck stays cleared across a carried rebase", function()
        -- Ask for changes at one commit, recheck it clean, then reword it as a rebase does
        local project = jj_project()
        local reviewed = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local seats = { seat(review.Kind.STYLE, review.SeatVerdict.CHANGES_NEEDED, reviewed) }

        -- Accept the clean recheck made before the rebase
        local before =
            { comments = recheck_both(reviewed, review.Verdict.CLEAN), root = project.root }
        eq(land.seats_problem(seats, landing, before), {})

        -- Accept the clean recheck made at the post-rebase commit
        local after =
            { comments = recheck_both(landing, review.Verdict.CLEAN), root = project.root }
        eq(land.seats_problem(seats, landing, after), {})

        -- Carry the same answer when the checked commit is named
        local carried = { comments = before.comments, root = project.root, carried = reviewed }
        eq(land.seats_problem(seats, landing, carried), {})
    end)

    test("a clean recheck supersedes an older first-round minor of its kind", function()
        -- Record a minor test review and a clean recheck, then reword the commit
        local project = jj_project()
        local reviewed_at = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local state = { commit = landing, change = "chg" }
        local function judge(kind, commit, verdict, of)
            return judged(kind, commit, { by = "r", verdict = verdict, of = of })
        end
        local minor = judge(review.Kind.TEST, reviewed_at, review.Verdict.MINOR)
        local clean =
            judge(review.Kind.RECHECK, reviewed_at, review.Verdict.CLEAN, review.Kind.TEST)

        -- Accept the cleared minor before and after a recheck at the landing commit
        eq(land.refused_reviews({ minor, clean }, state, project.root), {})
        local after = judge(review.Kind.RECHECK, landing, review.Verdict.CLEAN, review.Kind.TEST)
        eq(land.refused_reviews({ minor, after }, state, project.root), {})

        -- Refuse a minor with no recheck and name its kind and verdict
        local alone = land.refused_reviews({ minor }, state, project.root)
        eq(#alone, 1)
        ok(alone[1]:find("test review by r", 1, true), alone[1])
        ok(alone[1]:find("says minor", 1, true), alone[1])

        -- Refuse a minor beside a recheck of another kind
        local other = judge(review.Kind.RECHECK, landing, review.Verdict.CLEAN, review.Kind.CODE)
        local other_refused = land.refused_reviews({ minor, other }, state, project.root)
        eq(#other_refused, 1)
        ok(other_refused[1]:find("test review by r", 1, true), other_refused[1])

        -- Refuse a minor recorded after the clean recheck
        local later = land.refused_reviews({ clean, minor }, state, project.root)
        eq(#later, 1)
        ok(later[1]:find("says minor", 1, true), later[1])

        -- Refuse a minor test review recorded before a minor recheck of the same kind
        local second = judge(review.Kind.RECHECK, landing, review.Verdict.MINOR, review.Kind.TEST)
        local second_refused = land.refused_reviews({ minor, clean, second }, state, project.root)
        eq(#second_refused, 2)
        ok(second_refused[2]:find("recheck review of test by r", 1, true), second_refused[2])
    end)

    test("a clean recheck supersedes a first-round review at the landing commit", function()
        local project = jj_project()
        local landing = head(project.root)
        local state = { commit = landing, change = "chg" }
        local function judge(kind, verdict, of)
            return judged(kind, landing, { by = "r", verdict = verdict, of = of })
        end

        -- Accept a minor or needs-work review of each kind once its clean recheck follows
        for _, kind in ipairs({ review.Kind.CODE, review.Kind.STYLE, review.Kind.TEST }) do
            local clean = judge(review.Kind.RECHECK, review.Verdict.CLEAN, kind)
            for _, verdict in ipairs({ review.Verdict.MINOR, review.Verdict.NEEDS_WORK }) do
                local asks = judge(kind, verdict)
                eq(land.refused_reviews({ asks, clean }, state, project.root), {})

                -- Refuse the review recorded after the clean recheck
                local later = land.refused_reviews({ clean, asks }, state, project.root)
                eq(#later, 1)
                ok(later[1]:find(kind .. " review by r", 1, true), later[1])

                -- Refuse it beside a clean recheck of another kind only
                local other = kind == review.Kind.CODE and review.Kind.STYLE or review.Kind.CODE
                local beside = judge(review.Kind.RECHECK, review.Verdict.CLEAN, other)
                eq(#land.refused_reviews({ asks, beside }, state, project.root), 1)
            end

            -- Refuse a newest recheck of the kind that is minor or needs work
            local minor = judge(kind, review.Verdict.MINOR)
            for _, verdict in ipairs({ review.Verdict.MINOR, review.Verdict.NEEDS_WORK }) do
                local again = judge(review.Kind.RECHECK, verdict, kind)
                local refused = land.refused_reviews({ minor, clean, again }, state, project.root)
                eq(#refused, 2)
                ok(refused[1]:find(kind .. " review by r", 1, true), refused[1])
                ok(refused[2]:find("recheck review of " .. kind, 1, true), refused[2])
            end
        end
    end)

    test("a recheck covers a changes seat of its own kind only", function()
        -- Reword a reviewed commit and recheck both kinds clean at the landing commit
        local project = jj_project()
        local reviewed = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local opts = {
            comments = recheck_both(landing, review.Verdict.CLEAN),
            root = project.root,
        }
        local changes = review.SeatVerdict.CHANGES_NEEDED

        -- Meet the per-kind and legacy recheck seats from the earlier commit
        local seats = {
            seat(RECHECK_STYLE, changes, reviewed),
            seat(review.Kind.RECHECK, changes, reviewed),
        }
        eq(land.seats_problem(seats, landing, opts), {})

        -- Meet a changes seat at the landing commit itself from its own kind's recheck
        local here = { seat(review.Kind.STYLE, changes, landing) }
        eq(land.seats_problem(here, landing, opts), {})

        -- Refuse it when only the other kind holds a clean recheck
        local code_only = { rechecked_as(review.Kind.CODE, landing, review.Verdict.CLEAN) }
        eq(land.seats_problem(here, landing, { comments = code_only, root = project.root }), {
            "The reviewer seat style asks for changes.",
        })
    end)

    test("a changes seat at the landing commit is met by each kind's clean recheck", function()
        local project = jj_project()
        local landing = head(project.root)
        local changes = review.SeatVerdict.CHANGES_NEEDED
        for _, kind in ipairs({ review.Kind.CODE, review.Kind.STYLE, review.Kind.TEST }) do
            local seats = { seat(kind, changes, landing) }
            local clean = { rechecked_as(kind, landing, review.Verdict.CLEAN) }
            eq(land.seats_problem(seats, landing, { comments = clean, root = project.root }), {})

            -- Refuse it again once a later recheck of the kind needs work
            local worse = { clean[1], rechecked_as(kind, landing, review.Verdict.NEEDS_WORK) }
            eq(land.seats_problem(seats, landing, { comments = worse, root = project.root }), {
                `The reviewer seat {kind} asks for changes.`,
            })
        end
    end)

    test("a minor seat with no clean recheck still refuses after a rebase", function()
        -- Ask for changes at one commit and reword it with no clean recheck anywhere
        local project = jj_project()
        local reviewed = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local seats = { seat(review.Kind.STYLE, review.SeatVerdict.CHANGES_NEEDED, reviewed) }
        local refusal = { "The reviewer seat style asks for changes." }

        -- Refuse with no recheck and with a recheck that needs work
        eq(land.seats_problem(seats, landing, { comments = {}, root = project.root }), refusal)
        local refused = recheck_both(landing, review.Verdict.NEEDS_WORK)
        eq(land.seats_problem(seats, landing, { comments = refused, root = project.root }), refusal)

        -- Refuse with a clean recheck of the other kind only
        local other = { rechecked_as(review.Kind.CODE, landing, review.Verdict.CLEAN) }
        eq(land.seats_problem(seats, landing, { comments = other, root = project.root }), refusal)
    end)

    test("a newer needs-work recheck on an identical commit still refuses", function()
        local project = jj_project()
        local reviewed = head(project.root)
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        local rechecked = head(project.root)
        jj(project.root, "describe", "-m", "feat: work again")
        local landing = head(project.root)
        local comments = recheck_both(rechecked, review.Verdict.CLEAN)
        comments[#comments + 1] = rechecked_as(review.Kind.CODE, landing, review.Verdict.NEEDS_WORK)
        local seats = { seat(review.Kind.CODE, review.SeatVerdict.APPROVED, reviewed) }
        local opts = { comments = comments, root = project.root }
        eq(land.seats_problem(seats, landing, opts), {
            stale_line(review.Kind.CODE, reviewed, landing),
        })
    end)

    local function checked_past_reviews(project)
        -- Bring a card to Verify with its reviews
        local id = reviewed_card(project)
        tick_all(project, id)
        approve_reviews(project, id)

        -- Change a file, check the new commit and tick the outcomes there
        assert(fs.write(project.root .. "/other.txt", "other\n"), "write failed")
        must(dev(project, { "board", "check", id }))
        tick_all(project, id)

        -- Hand back the card and the commit checked
        return id, head(project.root)
    end

    test(
        "land carries only the check of a commit whose reviews sit at a different patch",
        function()
            -- Check a commit past its reviews
            local project = jj_project()
            local id, at_check = checked_past_reviews(project)

            -- Move trunk and rebase onto it
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)

            -- Refuse for the reviews while the check carries
            local out = refused(project, id, {
                "The check at commit " .. at_check:sub(1, 12) .. " carries over",
                "The code review is of an earlier commit",
            })
            eq(out:find("No run of `dev board check`", 1, true), nil, out)
        end
    )

    test("land carries a check from a commit with no reviews", function()
        -- Check a commit past its reviews
        local project = jj_project()
        local id, at_check = checked_past_reviews(project)

        -- Move trunk and rebase onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Recheck both kinds
        for _, of in ipairs({ "code", "style" }) do
            must(record_review(project, id, { kind = "recheck", of = of, by = "re-" .. of }))
        end

        -- Land it and note the carry from the checked commit
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        ok(code == 0, out)
        local list = comments(project.home)
        carried_note(list[#list].body, at_check)
    end)

    test("land refuses a seat that approved another patch until a recheck covers it", function()
        -- Review a commit, then check a later commit with another patch
        local project = jj_project()
        local id = reviewed_card(project)
        tick_all(project, id)
        approve_reviews(project, id)
        local reviewed_at = head(project.root)
        assert(fs.write(project.root .. "/other.txt", "other\n"), "write failed")
        must(dev(project, { "board", "check", id }))

        -- Move trunk and rebase onto it
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)
        tick_all(project, id)

        -- Refuse for the seat that approved the earlier commit
        local short = reviewed_at:sub(1, 12)
        local refusals = {}
        for _, kind in ipairs(review.REQUIRED_KINDS) do
            local seat = review.seat(kind)
            refusals[#refusals + 1] =
                `The reviewer seat {seat} approved commit {short}, not the commit`
        end
        refused(project, id, refusals)

        -- Recheck both kinds at the landing commit and land
        for _, of in ipairs(review.REQUIRED_KINDS) do
            must(
                record_review(
                    project,
                    id,
                    { kind = review.Kind.RECHECK, of = of, by = "re-" .. of }
                )
            )
        end
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
    end)

    test("land refuses a check with no reviews across a changed patch", function()
        -- Check a commit past its reviews
        local project = jj_project()
        local id = checked_past_reviews(project)

        -- Change the patch, move trunk and rebase onto it
        assert(fs.write(project.root .. "/more.txt", "more\n"), "write failed")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse for want of a run, with nothing carried over
        local out = refused(project, id, { "No run of `dev board check`" })
        eq(out:find("carried over", 1, true), nil, out)
    end)

    test("land names the newest checked commit when no candidate carries", function()
        local project, id, older, newer = carry_commits(LAST_ODD)
        local out = refused(project, id, { "differs from the checked commit " .. newer:sub(1, 12) })
        eq(out:find(older:sub(1, 12), 1, true), nil, out)
    end)

    test("land refuses at once when jj cannot read the newest checked commit", function()
        local project, id, older, newer = carry_commits(LAST_EDIT)
        local out = refused(
            project,
            id,
            { "The `jj` command could not compare the checked commit " .. newer:sub(1, 12) },
            { INTERDIFF_FAIL_AT = newer }
        )
        eq(out:find(older:sub(1, 12), 1, true), nil, out)
    end)

    test("land refuses at once when jj cannot read the newest checked commit's change", function()
        local project, id, older, newer = carry_commits(LAST_EDIT)
        local out = refused(
            project,
            id,
            { "The `jj` command could not read the checked commit " .. newer:sub(1, 12) },
            { LOG_FAIL_AT = newer }
        )
        eq(out:find(older:sub(1, 12), 1, true), nil, out)
    end)

    local failed_reads = {
        {
            name = "parent",
            switch = "PARENT_FAIL_AT",
            message = "The `jj` command could not read the parent of the checked commit ",
        },
        {
            name = "ancestor",
            switch = "ANCESTOR_FAIL_AT",
            message = "The `jj` command could not read the ancestor of the checked commit ",
        },
    }
    for _, case in ipairs(failed_reads) do
        test("land refuses at once when jj cannot read the older " .. case.name, function()
            local project, id, older, newer = carry_commits(LAST_EDIT)
            local out = refused(project, id, { case.message }, { [case.switch] = older })
            eq(out:find("carried over", 1, true), nil, out)
            eq(out:find(newer:sub(1, 12), 1, true), nil, out)
        end)
    end

    test("land names the older candidate when its interdiff read fails", function()
        local project, id, older = carry_commits(LAST_ODD)
        refused(
            project,
            id,
            { "The `jj` command could not compare the checked commit " .. older:sub(1, 12) },
            { INTERDIFF_FAIL_AT = older }
        )
    end)

    test("land refuses a rebase of a commit that differs from the checked one", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)

        -- Change the patch, move trunk and rebase onto it
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse, naming the checked commit
        refused(project, id, { "differs from the checked commit " .. before:sub(1, 12) })
    end)

    test("land refuses a duplicate of the checked change under another change id", function()
        -- Verify a card
        local project = jj_project()
        local id = review_ready(project)

        -- Duplicate the change and edit the copy
        jj(project.root, "duplicate", "@")
        local copy =
            jj(project.root, "log", "-r", "children(@-) ~ @", "--no-graph", "-T", "change_id")
        jj(project.root, "edit", copy)

        -- Refuse since the copy has no reviews
        local out = refused(project, id, { "No code review of change" })
        eq(out:find("carried over", 1, true), nil, out)
    end)

    test(
        "land carries only the check when a review was never recorded at the checked commit",
        function()
            -- Put the shared file on trunk and rebase onto it
            local project = jj_project()
            trunk_moves(project, { ["shared.txt"] = SHARED })
            rebase_onto_trunk(project.root)

            -- Record one review and a check, leaving the style review out
            local id = new_card(project)
            to_verify(project, id)
            must(record_review(project, id))
            must(dev(project, { "board", "check", id }))
            local at_check = head(project.root)
            tick_all(project, id)

            -- Move trunk and rebase again
            trunk_moves(project, { ["docs.txt"] = "docs\n" })
            rebase_onto_trunk(project.root)

            -- Refuse once for the style review, with the check carried
            local out = refused(project, id, { "No style review of change" })
            ok(
                out:find("The check at commit " .. at_check:sub(1, 12) .. " carries over", 1, true),
                out
            )
            local _, repeats = out:gsub("No style review of change", "")
            eq(repeats, 1, out)
        end
    )

    test("land names the changed patch beside the missing review in its first refusal", function()
        -- Check a commit that has no review
        local project = jj_project()
        local id = reviewed_card(project)
        must(dev(project, { "board", "check", id }))
        local at_check = head(project.root)
        tick_all(project, id)

        -- Change the patch, move trunk and rebase onto it
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")
        trunk_moves(project, { ["docs.txt"] = "docs\n" })
        rebase_onto_trunk(project.root)

        -- Refuse once, naming the missing review and the changed patch
        local out = refused(project, id, {
            "No code review of change",
            "differs from the checked commit " .. at_check:sub(1, 12),
        })
        local _, repeats = out:gsub("The check at commit", "")
        eq(repeats, 1, out)
    end)

    test("land refuses a working copy that holds conflicts", function()
        -- Bring a card to Verify and note its change
        local project = jj_project()
        local id = reviewed_card(project)
        local first = jj(project.root, "log", "-r", "@", "--no-graph", "-T", "change_id")

        -- Rebase a clashing change onto it
        jj(project.root, "new", "master", "-m", "feat: other")
        assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        jj(project.root, "rebase", "-r", "@", "-d", first)

        -- Refuse for the conflicts
        refused(project, id, {
            "The working-copy commit has conflicts",
            "run `dev board check` again",
        })
    end)

    test("land refuses a card labelled needs:human", function()
        -- Move a card to Blocked
        local project = jj_project()
        local id = new_card(project)
        must(dev(project, { "board", "move", id, support.Column.BLOCKED }))

        -- Label it needs:human on the board
        local doc = board_doc(project.home)
        for _, card in ipairs(doc.cards) do
            if card.id:sub(1, #id) == id then
                card.labels = { board.NEEDS_HUMAN }
            end
        end
        assert(fs.write(support.board_file(project.home, "mine"), assert(json.encode(doc))))

        -- Refuse, naming the owner
        refused(project, id, { "is labelled needs:human", "waits on the owner" })
    end)

    test("land refuses when the fetch from the remote of record fails", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Point the remote of record at nothing
        jj(project.root, "git", "remote", "set-url", "origin", project.root .. "/missing-remote")

        -- Refuse for the failed fetch
        refused(project, id, { "Trunk cannot be compared", "The fetch from origin failed" })
    end)

    test("land retries a refused ssh signature once", function()
        -- Verify a card and name a file that counts refusals
        local project = jj_project()
        local id = review_ready(project)
        local count = support.tempdir() .. "/count.log"

        -- Land it through a stub that refuses the first fetch
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, FETCH_REFUSALS = "1", FETCH_COUNT = count }
        )
        eq(code, 0, out)

        -- See one refusal and a landing after the retry
        eq(fs.read(count), "1\n")
        ok(out:find("landed " .. id, 1, true), out)
    end)

    test("land names the hardware key after a second refusal", function()
        -- Verify a card and name a file that counts refusals
        local project = jj_project()
        local id = review_ready(project)
        local count = support.tempdir() .. "/count.log"

        -- Refuse for the hardware key once a stub refuses every fetch
        refused(project, id, {
            "The fetch from origin failed",
            "Touch the hardware key",
            "run `dev board land` again.",
        }, { FETCH_REFUSALS = "5", FETCH_COUNT = count })

        -- See exactly two attempts
        eq(fs.read(count), "2\n")
    end)

    test("land ends a hung fetch at a timeout", function()
        local project = jj_project()
        local id = review_ready(project)
        refused(project, id, {
            "The fetch from origin failed",
            "The fetch ran past 1 seconds",
            "Touch it and run `dev board land` again.",
        }, { FETCH_HANG = "1", DEV_LAND_FETCH_SECONDS = "1" })
    end)

    test("land refuses when the card's comments cannot be read", function()
        -- Make a project to land in
        local project = jj_project()

        -- Serve a card whose comments time out
        local backend = fake_backend(project.root)
        function backend:comments()
            return nil, "Board unavailable: comments timed out"
        end

        -- Land the card and name the outage
        local result = land_as_lander(backend)
        eq(result.code, 1)
        eq(result.message, "Board unavailable: comments timed out.")

        -- Write no note
        eq(backend.notes, {})
    end)

    test("land refuses when the board's cards cannot be read", function()
        -- Make a project to land in
        local project = jj_project()

        -- Serve a board whose cards time out
        local backend = fake_backend(project.root)
        function backend:cards()
            return nil, "Board unavailable: cards timed out"
        end

        -- Land the card and name the outage
        local result = land_as_lander(backend)
        eq(result.code, 1)
        eq(result.message, "Board unavailable: cards timed out.")

        -- Write no note
        eq(backend.notes, {})
    end)

    test("land names outcomes that cannot be read and does not land", function()
        -- Make a project to land in
        local project = jj_project()

        -- Serve a card whose outcomes cannot be read
        local backend = fake_backend(project.root, { outcomes_unreadable = true })

        -- Land the card and name the reasons
        local result = land_as_lander(backend)
        eq(result.code, 1)
        ok(
            result.message:find(
                "Card " .. CARD_PREFIX .. " cannot land for these reasons.",
                1,
                true
            ),
            result.message
        )
        ok(
            result.message:find(
                "Its outcomes cannot be read from Pomb. They cannot be checked.",
                1,
                true
            ),
            result.message
        )

        -- Write no note
        eq(backend.notes, {})
    end)

    test("land names a renamed Done column for unreadable outcomes", function()
        -- Serve a card with unreadable outcomes and a renamed Done column
        local project = jj_project()
        local backend = fake_backend(project.root, { outcomes_unreadable = true })
        backend.column_map = { done = "Shipped" }

        -- Land the card and name the renamed column
        local result = land_as_lander(backend)
        eq(result.code, 1)
        ok(result.message:find("cannot move to Shipped. Its outcomes", 1, true), result.message)
    end)

    test("land names a renamed Done column for unticked outcomes", function()
        -- Serve a card with an unticked outcome and a renamed Done column
        local project = jj_project()
        local backend = fake_backend(project.root, {
            outcomes = { { id = "o1", name = "It works", done = false } },
        })
        backend.column_map = { done = "Shipped" }

        -- Land the card and name the renamed column
        local result = land_as_lander(backend)
        eq(result.code, 1)
        ok(result.message:find("cannot move to Shipped. 1 of 1 outcomes", 1, true), result.message)
    end)

    test("land refuses a working copy that jj cannot read", function()
        local project = jj_project()
        local id = verified_card(project)
        local out = refused(
            project,
            id,
            { "The `jj` command could not read the working-copy commit of" },
            {
                SHAPE_FAIL = "1",
            }
        )
        ok(out:find(project.root, 1, true), out)
    end)

    test("land refuses when the rebase onto trunk fails", function()
        -- Verify a card and push trunk
        local project = jj_project()
        local id = verified_card(project)
        push_trunk(project)

        -- Refuse once the stub fails the rebase
        local FAIL_AT = { REBASE = "rebase" }
        refused(project, id, { "The rebase onto trunk failed" }, { LOG_FAIL_AT = FAIL_AT.REBASE })

        -- Leave the card in Verify and free the turn
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
        eq(turn_holder(project.home), nil)
    end)

    test("land refuses a rebase of its own that leaves conflicts and frees the turn", function()
        -- Verify a card and move trunk over a line its patch changes
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["shared.txt"] = LAST_CLASH })

        -- Refuse for the conflicts
        refused(project, id, { "The working-copy commit has conflicts" })

        -- Leave the card in Verify and free the turn
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
        eq(turn_holder(project.home), nil)
    end)

    test("land refuses a remote of record that is not a remote of the project", function()
        local project = jj_project()
        local id = verified_card(project)
        refused(project, id, {
            "Trunk cannot be compared. The remote of record gerrit is not a remote of this project",
        }, { JJ_FORGE = "gerrit" })
    end)

    test("land refuses a forge value that is not gerrit, github or plain", function()
        local project = jj_project()
        local id = verified_card(project)
        refused(project, id, {
            "Trunk cannot be compared. Forge must be gerrit, github or plain "
                .. "(got: bogus, from JJ_FORGE=bogus).",
        }, { JJ_FORGE = "bogus" })
    end)

    test("land refuses when jj cannot name the working-copy commit", function()
        local project = jj_project()
        local id = verified_card(project)
        local out = refused(
            project,
            id,
            { "The `jj` command could not name the working-copy commit of" },
            { LOG_FAIL_AT = "log" }
        )
        ok(out:find(project.root, 1, true), out)
    end)

    test("land refuses a jj project when jj is not on PATH", function()
        -- Serve a card and leave only sh on the path
        local project = jj_project()
        local backend = fake_backend(project.root)
        local original = dev_os.getenv("PATH")
        local bare = support.tempdir()
        must(dev_os.run({ "ln", "-s", assert(dev_os.which("sh")), bare .. "/sh" }))
        dev_os.setenv("PATH", bare)

        -- Land the card and restore the path
        local passed, result = pcall(land_as_lander, backend)
        dev_os.setenv("PATH", original)
        assert(passed, result)

        -- Refuse naming the worktree and write no note
        eq(result.code, 1)
        ok(
            result.message:find("could not read the worktree of " .. project.root, 1, true),
            result.message
        )
        eq(backend.notes, {})
    end)

    local function land_through_stub(project, id, wrap, opts)
        -- Wrap the backend and build the environment of a lander
        opts = opts or {}
        local backend, restore = board_at(project.home)
        backend.root = project.root
        wrap(backend)
        local set = {
            PATH = project.root .. "/bin:" .. dev_os.getenv("PATH"),
            LAND_LOG = project.log,
            LAND_MSG = "stub land",
            REAL_JJ = dev_os.which("jj"),
            DEV_AGENT = "dotfiles/lander",
            JJ_USER = IDENT.JJ_USER,
            JJ_EMAIL = IDENT.JJ_EMAIL,
        }
        if opts.env then
            for name, value in pairs(opts.env) do
                set[name] = value
            end
        end

        -- Set the environment, remembering what it held
        local saved = {}
        for name, value in pairs(set) do
            saved[name] = dev_os.getenv(name) or ""
            dev_os.setenv(name, value)
        end

        -- Land the cards, from the project root when asked
        local ids = type(id) == "table" and id or { id }
        local passed, result = pcall(function()
            if not opts.in_root then
                return cmd_board.run("land", ids, backend)
            end
            local origin = assert(fs.realpath("."))
            assert(dev_os.chdir(project.root), "chdir failed")
            local landed, outcome = pcall(cmd_board.run, "land", ids, backend)
            dev_os.chdir(origin)
            assert(landed, outcome)
            return outcome
        end)

        -- Restore the environment and the board
        for name, value in pairs(saved) do
            dev_os.setenv(name, value)
        end
        restore()
        assert(passed, result)
        return result
    end

    local function has_landed(project)
        return landed_calls(project.log) ~= ""
    end

    test("a landed card that is no longer planned is named when its move to Done fails", function()
        -- Verify a card
        local project = jj_project()
        local id = verified_card(project)

        -- Land it with a board that drops the color of a landed card
        local result = land_through_stub(project, id, function(backend: board.Backend)
            local cards = backend.cards
            function backend:cards()
                local list, message = cards(self)
                if not list or not has_landed(project) then
                    return list, message
                end
                for _, card in ipairs(list) do
                    card.color = nil
                end
                return list
            end
            local single = backend.card
            function backend:card(...)
                local found, message = single(self, ...)
                if found and has_landed(project) then
                    found.color = nil
                end
                return found, message
            end
        end)

        -- Name the failed move and its causes
        eq(result.code, 1, result.message)
        ok(result.message:find("The move to Done failed.", 1, true), result.message)
        ok(
            result.message:find(
                "is not planned and cannot enter " .. support.COLUMN_NAME.DONE,
                1,
                true
            ),
            result.message
        )
        ok(result.message:find("It lacks a size.", 1, true), result.message)
    end)

    test(
        "a landed epic whose family cannot be read is named when its move to Done fails",
        function()
            -- Make an epic and approve it in Verify
            local project = jj_project()
            local id = new_card(project)
            must(dev(project, { "board", "epic", id }))
            to_verify(project, id)
            approve(project, id)

            -- Land it with a board that cannot read the family afterwards
            local result = land_through_stub(project, id, function(backend: board.Backend)
                local family = backend.family
                function backend:family(...)
                    if has_landed(project) then
                        return nil, "Board unavailable: family timed out"
                    end
                    return family(self, ...)
                end
            end)

            -- Name the failed move and the outage
            eq(result.code, 1, result.message)
            ok(result.message:find("The move to Done failed.", 1, true), result.message)
            ok(result.message:find("Board unavailable: family timed out.", 1, true), result.message)
        end
    )

    local function two_cards(project)
        -- Verify the first card
        local first = verified_card(project)

        -- Bring the second card to Verify under its own workspace
        local second = second_card(project)
        to_verify(project, second)
        jj(project.root, "workspace", "rename", second)
        approve(project, second)

        -- Name the first card's workspace again
        jj(project.root, "workspace", "rename", first)
        return first, second
    end

    test("land exits 1 and names the stop when the landing stopped without a word", function()
        -- Verify a card and make the landing stop without output
        local project = jj_project()
        local id = verified_card(project)
        local held = wiring.land_held
        wiring.land_held = function()
            return { output = "" }
        end

        -- Land it and restore the wiring
        local passed, result = pcall(land_through_stub, project, id, function() end)
        wiring.land_held = held
        assert(passed, result)

        -- Name the stop and the card
        eq(result.code, 1, result.output)
        ok(result.message:find("landing stopped", 1, true), result.message)
        ok(result.message:find(id:sub(1, board.MIN_PREFIX), 1, true), result.message)
    end)

    test("land retries after trunk moved and closes both cards", function()
        -- Verify two cards and move trunk during the first attempt
        local project = jj_project("\n[board.land]\ncompile = []\n")
        local first, second = two_cards(project)
        local held = wiring.land_held
        local attempts = 0
        wiring.land_held = function(opts: wiring.LandHeldOpts)
            attempts = attempts + 1
            if attempts == 1 then
                trunk_moves(project, { ["docs.txt"] = "docs\n" })
            end
            return held(opts)
        end

        -- Land both cards and restore the wiring
        local passed, result = pcall(
            land_through_stub,
            project,
            { first, second },
            function() end,
            {
                env = { LAND_TRUNK = LAND_TRUNK_KEEP },
                in_root = true,
            }
        )
        wiring.land_held = held
        assert(passed, result)
        ok(result.code == nil, result.message)
        eq(attempts, 2)

        -- Settle each card in Done with its landed note
        for _, id in ipairs({ first, second }) do
            local list = comments(project.home, id)
            eq(list[#list].kind, KIND_DONE)
            ok(list[#list].body:find("Landed commit", 1, true), list[#list].body)
            eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        end
    end)

    test("land reports a companion whose done note fails and the push stands", function()
        -- Verify two cards
        local project = jj_project()
        local first, second = two_cards(project)

        -- Land both with a board that fails the second note
        local result = land_through_stub(
            project,
            { first, second },
            function(backend: board.Backend)
                local note = backend.note
                function backend:note(id, ...)
                    if has_landed(project) and id:sub(1, #second) == second then
                        return nil, "board unavailable: note timed out"
                    end
                    return note(self, id, ...)
                end
            end,
            { env = { LAND_TRUNK = LAND_TRUNK_KEEP } }
        )

        -- Name the missing note
        eq(result.code, 1, result.message)
        ok(
            result.message:find(
                "The done note was NOT written on card " .. second:sub(1, board.MIN_PREFIX),
                1,
                true
            ),
            result.message
        )
        ok(result.message:find("Board unavailable: note timed out.", 1, true), result.message)

        -- Let the push stand and move only the first card
        ok(has_landed(project), "the land never ran")
        eq(column_of(project.home, first), support.COLUMN_NAME.DONE)
        eq(column_of(project.home, second), board.DEFAULT_NAMES.verify)
    end)

    test("a landed commit whose done note was not written is named and exits non-zero", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = verified_card(project)
        local commit = head(project.root)

        -- Land it with a board file that breaks
        local out, code = dev(project, { "board", "land", id }, {
            LAND_TRUNK = LAND_TRUNK_KEEP,
            BREAK_BOARD = support.board_file(project.home, "mine"),
        })
        eq(code, 1, out)

        -- Name the landed commit and the missing note
        ok(landed_calls(project.log):find("land --yes", 1, true), landed_calls(project.log))
        ok(
            out:find(
                "Landed commit " .. commit:sub(1, 12) .. ". The done note was NOT written",
                1,
                true
            ),
            out
        )
        ok(out:find("and the card was not moved.", 1, true), out)
    end)

    local function reached_trunk(project)
        jj(project.root, "bookmark", "set", "master", "-r", "@")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")
        jj(project.root, "new")
    end

    local function trunk_commit(project)
        return jj(project.root, "log", "-r", "master@origin", "--no-graph", "-T", "commit_id")
    end

    test("a rerun of land finishes a card whose change already reached trunk", function()
        -- Verify a card and push its change to trunk
        local project = jj_project()
        local id = verified_card(project)
        local commit = head(project.root)
        reached_trunk(project)

        -- Rerun land and settle without landing again
        local out, code = dev(project, { "board", "land", id })
        eq(code, 0, out)
        ok(out:find("settled " .. id, 1, true), out)
        ok(out:find("at commit " .. commit:sub(1, 12), 1, true), out)
        eq(landed_calls(project.log), "")
        eq(trunk_commit(project), commit)

        -- Note the landing on the card and move it to Done
        local list = comments(project.home, id)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        ok(last.body:find("Landed commit " .. commit:sub(1, 12), 1, true), last.body)
        ok(last.body:find("after the first land's board call failed.", 1, true), last.body)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    local function pushed_copy(project, edit)
        -- Move trunk and note the operation where the working copy still holds the old copy
        trunk_moves(project, { ["lib/other.txt"] = "other\n" })
        local old = head(project.root)

        -- Rebase the change onto trunk, edit it when asked and push that copy
        jj(project.root, "rebase", "-r", "@", "-d", "master@origin")
        if edit then
            assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        end
        jj(project.root, "bookmark", "set", "master", "-r", "@")
        jj(project.root, "git", "push", "--remote", "origin", "--bookmark", "master")
        local pushed = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")

        -- Bring the old copy back as the working copy
        jj(project.root, "edit", old)
        return pushed
    end

    test("a rerun of land finishes a card whose pushed copy sits on a newer trunk", function()
        -- Verify a card and push a rebased copy of its change, leaving the old copy in the
        -- workspace
        local project = jj_project()
        local id = verified_card(project)
        local old = head(project.root)
        local change = jj(project.root, "log", "-r", "@", "--no-graph", "-T", "change_id")
        local pushed = pushed_copy(project)
        ok(pushed ~= old, "the copy was not rewritten")
        eq(support.rev(project.bare, "refs/heads/master"), pushed)

        -- Rerun land and settle with no second push
        local out, code = dev(project, { "board", "land", id })
        eq(code, 0, out)
        ok(out:find(`settled {id}`, 1, true), out)
        ok(out:find(`at commit {pushed:sub(1, 12)}`, 1, true), out)
        ok(out:find(`Abandoned commit {old:sub(1, 12)}`, 1, true), out)
        eq(landed_calls(project.log), "")
        eq(support.rev(project.bare, "refs/heads/master"), pushed)

        -- Leave the trunk commit as the only visible copy of the change
        local copies = jj(
            project.root,
            "log",
            "-r",
            `change_id({change})`,
            "--no-graph",
            "-T",
            'commit_id ++ "\\n"'
        )
        eq(copies, pushed .. "\n")

        -- Note the trunk commit on the card and move it to Done
        local list = comments(project.home, id)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        ok(last.body:find(`Landed commit {pushed:sub(1, 12)}`, 1, true), last.body)
        ok(last.body:find("after the first land stopped following its push.", 1, true), last.body)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    local function rerun_with_stale_trunk(fetched)
        -- Push a rebased copy, then leave local trunk on the old copy while the remote moves on
        local project = jj_project()
        local id = verified_card(project)
        local old = head(project.root)
        local pushed = pushed_copy(project)
        jj(project.root, "bookmark", "set", "master", "--allow-backwards", "-r", old)
        push_trunk(project, { ["lib/later.txt"] = "later\n" })
        if fetched then
            jj(project.root, "git", "fetch", "--remote", "origin")
            local before =
                jj(project.root, "bookmark", "list", "--conflicted", "-T", 'name ++ "\\n"')
            ok(before:find("master", 1, true), before)
        end

        -- Rerun land and find local trunk at the remote trunk with no conflict
        local out, code = dev(project, { "board", "land", id })
        eq(code, 0, out)
        ok(out:find("Pointed master at master@origin", 1, true), out)
        local after = jj(project.root, "bookmark", "list", "--conflicted", "-T", 'name ++ "\\n"')
        eq(after, "")
        local local_trunk = jj(project.root, "log", "-r", "master", "--no-graph", "-T", "commit_id")
        local remote_trunk =
            jj(project.root, "log", "-r", "master@origin", "--no-graph", "-T", "commit_id")
        eq(local_trunk, remote_trunk)
        ok(local_trunk ~= pushed, "the remote did not move past the pushed copy")
    end

    test("a rerun of land points a conflicted local trunk at the remote trunk", function()
        rerun_with_stale_trunk(true)
    end)

    test("a rerun of land fetches before it points a stale local trunk", function()
        rerun_with_stale_trunk(false)
    end)

    test("a change id on trunk with another patch is not a pushed copy", function()
        -- Push a rebased copy of the change with an edit the workspace lacks
        local project = jj_project()
        verified_card(project)
        local pushed = pushed_copy(project, true)

        -- Find no pushed copy for the old working copy
        local state = assert(land.state(project.root))
        eq(land.pushed_commit(project.root, state), nil)
        eq(support.rev(project.bare, "refs/heads/master"), pushed)
    end)

    test("a pushed copy is found for the working copy that holds the same patch", function()
        -- Push a rebased copy and keep the old one in the workspace
        local project = jj_project()
        verified_card(project)
        local pushed = pushed_copy(project)

        -- Find the trunk commit for the old working copy
        local state = assert(land.state(project.root))
        eq(land.pushed_commit(project.root, state), pushed)
    end)

    test("a rerun of land names a check that did not pass at the landed commit", function()
        -- Bring a card to Verify with a check that fails
        local project = jj_project()
        local id = reviewed_card(project, "false")
        approve_reviews(project, id)
        local _, failed = dev(project, { "board", "check", id })
        ok(failed ~= 0, "the check must fail")
        tick_all(project, id)

        -- Push its change to trunk and rerun land
        reached_trunk(project)
        local out, code = dev(project, { "board", "land", id })

        -- Name the failing check and keep the card in Verify
        eq(code, 1, out)
        ok(out:find("its board half cannot finish", 1, true), out)
        ok(out:find("did not pass every row", 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("a rerun of land names the reviews a landed change lacks", function()
        -- Check a card in Verify without reviews and push its change to trunk
        local project = jj_project()
        local id = reviewed_card(project)
        must(dev(project, { "board", "check", id }))
        tick_all(project, id)
        reached_trunk(project)

        -- Rerun land and name the missing reviews
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("its board half cannot finish", 1, true), out)
        ok(out:find("review", 1, true), out)

        -- Land nothing and keep the card in Verify
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("a rerun of land names a missing check run on a card in Verify", function()
        -- Review a card in Verify without a check and push its change to trunk
        local project = jj_project()
        local id = reviewed_card(project)
        approve_reviews(project, id)
        tick_all(project, id)
        reached_trunk(project)

        -- Rerun land and name the missing run
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("No run of `dev board check` is recorded on the card", 1, true), out)

        -- Land nothing and keep the card in Verify
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("land names trunk when a settle finds the checked change missing there", function()
        -- Verify a card and move the working copy off its change
        local project = jj_project()
        local id = verified_card(project)
        jj(project.root, "new")

        -- Rerun land and name trunk as the place the change is missing
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("The working-copy commit is empty", 1, true), out)
        ok(out:find("Trunk does not hold the change checked at commit", 1, true), out)

        -- Land nothing
        eq(landed_calls(project.log), "")
    end)

    test("a rerun of land leaves a card whose change is not on trunk in Verify", function()
        -- Verify a card and move the working copy off its change
        local project = jj_project()
        local id = verified_card(project)
        jj(project.root, "new")

        -- Rerun land and name the empty working copy
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("The working-copy commit is empty", 1, true), out)

        -- Land nothing and keep the card in Verify
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("a fetch that fails after the land falls back to the commit from before it", function()
        -- Verify a card and note its commit
        local project = jj_project()
        local id = verified_card(project)
        local before = head(project.root)

        -- Land it through a stub that rewrites the commit and fails the fetch
        local out, code = dev(project, { "board", "land", id }, {
            LAND_TRUNK = LAND_TRUNK_REWRITE,
            FETCH_FAIL = "1",
        })
        eq(code, 0, out)
        local after =
            jj(project.root, "log", "-r", "master@origin", "--no-graph", "-T", "commit_id")
        ok(before ~= after, "the stub must rewrite the commit")

        -- Name the commit from before the land
        ok(out:find("at commit " .. before:sub(1, 12), 1, true), out)
        ok(out:find("trunk could not be read", 1, true), out)
        eq(out:find(after:sub(1, 12), 1, true), nil, out)

        -- Note it as possibly different and reach Done
        local list = comments(project.home)
        local last = list[#list]
        eq(last.kind, KIND_DONE)
        ok(last.body:find(before:sub(1, 12), 1, true), last.body)
        ok(last.body:find("may differ", 1, true), last.body)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("a landed card whose move to Done fails is named and exits non-zero", function()
        -- Add a child card under an epic
        local project = jj_project()
        local id = new_card(project)
        local out = dev(project, {
            "board",
            "add",
            "Child",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            "1",
            "--done-when",
            "x",
        })
        local child = assert(out:match("added (%x+)"), out)
        must(dev(project, { "board", "epic", id }))
        must(dev(project, { "board", "link", child, "parent", id }))

        -- Approve the epic in Verify and take the turn
        to_verify(project, id)
        approve(project, id)
        must(dev(project, { "board", "turn", id }))
        local commit = head(project.root)

        -- Land it with the child still open
        local code
        out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(turn_holder(project.home), nil)
        eq(code, 1, out)
        ok(landed_calls(project.log):find("land --yes", 1, true), landed_calls(project.log))
        ok(
            out:find(
                "Landed commit " .. commit:sub(1, 12) .. " and noted it on card " .. id,
                1,
                true
            ),
            out
        )
        ok(out:find("The move to Done failed.", 1, true), out)
        ok(out:find("1 of 1 children are open.", 1, true), out)

        -- Note the landing yet leave the card in Verify
        local list = comments(project.home, id)
        eq(list[#list].kind, KIND_DONE)
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    local function in_verify(project)
        return cloned(project, "verify", function()
            local id = new_card(project)
            to_verify(project, id)
            return id
        end)
    end

    test("a check gives back the landing turn the card holds", function()
        -- Take the landing turn for a card in Verify
        local project = jj_project()
        local id = in_verify(project)
        local out, code = dev(project, { "board", "turn", id })
        eq(code, 0, out)
        ok(out:find("Holding the landing turn for " .. id, 1, true), out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")

        -- Check the card and see the turn given back
        approve_reviews(project, id)
        out, code = dev(project, { "board", "check", id })
        eq(code, 0, out)
        ok(
            out:find(
                "A check never holds the landing turn. It was given back, and dev board land takes it again.",
                1,
                true
            ),
            out
        )
        eq(turn_holder(project.home), nil)

        -- Land the card, which takes the turn again
        tick_all(project, id)
        out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("a check with no hold on the card prints nothing about the turn", function()
        local project = jj_project()
        local id = in_verify(project)
        approve_reviews(project, id)
        local out, code = dev(project, { "board", "check", id })
        eq(code, 0, out)
        eq(out:find("landing turn", 1, true), nil)
    end)

    test("a second runner is told who holds the turn and since when", function()
        -- Take the turn for a card in Verify
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id }))

        -- Ask for it as another runner and name the holder
        local out, code = dev(
            project,
            { "board", "turn", id, "--wait", "0" },
            { DEV_AGENT = "dotfiles/other" }
        )
        eq(code, 1, out)
        ok(out:find(`held by dotfiles/lander for card {id:sub(1, 8)} since 20`, 1, true), out)
        ok(out:find(", which is rechecking.", 1, true), out)

        -- Renew the hold as the holder
        out, code = dev(project, { "board", "turn", id, "--hold", "120" })
        eq(code, 0, out)
        ok(
            out:find(
                "Renewed the landing turn held for " .. id .. " for 120 more seconds.",
                1,
                true
            ),
            out
        )
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
    end)

    test("a turn wait that times out exits nonzero and names the holder", function()
        -- Let another runner take the turn
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id }, { DEV_AGENT = "dotfiles/other" }))

        -- Wait for the turn until the wait runs out
        local out, code = dev(project, { "board", "turn", id, "--wait", "1" })
        eq(code, 1, out)

        -- Name the other holder and leave the turn with it
        ok(out:find("cannot take the landing turn", 1, true), out)
        ok(out:find(`held by dotfiles/other for card {id:sub(1, 8)} since`, 1, true), out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/other")
    end)

    test("land lands under a live claim whose hold note is stale", function()
        -- Hold the turn on an approved card and let the hold note lapse
        local project = jj_project()
        local id = in_verify(project)
        approve(project, id)
        must(dev(project, { "board", "turn", id, "--hold", "1" }))
        lapse_hold(project)

        -- Renew the claim on the turn card
        local backend, restore = board_at(project.home)
        local cards = assert(backend:cards())
        for _, card in ipairs(cards) do
            if card.name == turn.NAME then
                assert(backend:claim(card.id, "dotfiles/lander", { ttl = 600, lease = true }))
            end
        end
        restore()

        -- Land the card under the live claim
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("land refuses a hold that ran out and lands nothing", function()
        -- Hold the turn on an approved card and let the hold lapse
        local project = jj_project()
        local id = in_verify(project)
        approve(project, id)
        must(dev(project, { "board", "turn", id, "--hold", "1" }))
        lapse_hold(project)

        -- Refuse the land
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 1, out)
        ok(out:find("ran out or was taken by another", 1, true), out)

        -- Land nothing and keep the card in Verify
        eq(landed_calls(project.log), "")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("land refuses a hold another runner took after it ran out", function()
        -- Hold the turn on an approved card and let the hold lapse
        local project = jj_project()
        local id = in_verify(project)
        approve(project, id)
        must(dev(project, { "board", "turn", id, "--hold", "1" }))
        lapse_hold(project)

        -- Let another runner take the turn
        must(dev(project, { "board", "turn", id }, { DEV_AGENT = "dotfiles/other" }))

        -- Refuse the land and leave the turn with the other runner
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 1, out)
        ok(out:find("ran out or was taken by another", 1, true), out)
        eq(landed_calls(project.log), "")
        eq(assert(turn_holder(project.home)).name, "dotfiles/other")
    end)

    local function lost_hold_taken_by_other(project, id)
        must(dev(project, { "board", "turn", id, "--hold", LOST_HOLD_SECONDS }))
        lapse_hold(project)
        must(dev(project, { "board", "turn", id }, { DEV_AGENT = "dotfiles/other" }))
    end

    local function land_waiting(project, id, seconds)
        -- Act as the lander on the board
        local backend, restore = board_at(project.home)
        backend.root = project.root
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")

        -- Land with a wait
        local passed, result = pcall(cmd_board.run, "land", { id, "--wait", seconds }, backend)

        -- Restore the agent and the board
        dev_os.setenv("DEV_AGENT", previous)
        restore()
        assert(passed, result)
        return result
    end

    test("land --wait waits out another holder after its own hold ran out", function()
        -- Lose the hold to another runner
        local project = jj_project()
        local id = verified_card(project)
        lost_hold_taken_by_other(project, id)

        -- Fake the clock so each nap advances it
        local nap, now = dev_os.nap, store.now
        local clock = now()
        local naps = 0
        store.now = function()
            return clock
        end
        dev_os.nap = function(secs: number)
            naps = naps + 1
            clock = clock + math.ceil(secs)
        end

        -- Land with a short wait and restore the clock
        local result = land_waiting(project, id, SHORT_WAIT_SECONDS)
        dev_os.nap = nap
        store.now = now

        -- Name the other holder after the wait ran out
        eq(result.code, 1, result.message)
        ok(result.message:find("held by dotfiles/other for card", 1, true), result.message)
        ok(result.message:find(", which is rechecking.", 1, true), result.message)
        eq(result.message:find("ran out or was taken", 1, true), nil)
        ok(naps > 0, "the wait never slept")
        eq(assert(turn_holder(project.home)).name, "dotfiles/other")
    end)

    test("land --wait takes the turn once the other holder lets go", function()
        -- Lose the hold to another runner
        local project = jj_project()
        local id = verified_card(project)
        lost_hold_taken_by_other(project, id)

        -- Release it and block the card during the first nap
        local nap = dev_os.nap
        dev_os.nap = function()
            dev_os.nap = nap
            local other = { DEV_AGENT = "dotfiles/other" }
            must(dev(project, { "board", "turn", id, "--release" }, other))
            must(dev(project, { "board", "move", id, support.Column.BLOCKED }))
        end

        -- Land with a long wait
        local result = land_waiting(project, id, LONG_WAIT_SECONDS)
        dev_os.nap = nap

        -- Refuse the blocked card after taking and freeing the turn
        eq(result.code, 1, result.message)
        ok(result.message:find("cannot land", 1, true), result.message)
        eq(result.message:find("ran out or was taken", 1, true), nil)
        eq(turn_holder(project.home), nil)
    end)

    local function shortened_claim(project, id)
        local doc = board_doc(project.home)
        local short = store.stamp(store.now() + SHORT_CLAIM_SECONDS)
        board_card(doc, id).claim.expires_at = short
        local path = support.board_file(project.home, "mine")
        assert(fs.write(path, json.encode(doc)), "write failed")
        return short
    end

    test("a check by the claimant renews its claim", function()
        -- Claim a card as the builder and shorten the claim
        local project = jj_project()
        local id = new_card(project)
        local builder = { DEV_AGENT = "dotfiles/builder" }
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }, builder))
        local short = shortened_claim(project, id)
        local fence = claim_of(project.home, id).fence

        -- Check the card as the builder
        local out, code = dev(project, { "board", "check", id }, builder)
        eq(code, 0, out)
        eq(out:find("not renewed", 1, true), nil, out)

        -- Keep the fence and push the expiry out
        local claim = claim_of(project.home, id)
        eq(claim.fence, fence)
        ok(claim.expires_at > short, claim.expires_at)
    end)

    test("a check by another name renews no claim", function()
        -- Claim a card as the builder and shorten the claim
        local project = jj_project()
        local id = new_card(project)
        local builder = { DEV_AGENT = "dotfiles/builder" }
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }, builder))
        local short = shortened_claim(project, id)

        -- Check the card as another runner
        local out, code = dev(project, { "board", "check", id }, { DEV_AGENT = "dotfiles/other" })
        eq(code, 0, out)

        -- Leave the expiry as it was
        eq(claim_of(project.home, id).expires_at, short)
    end)

    test("a check on a card with no claim takes none", function()
        local project = jj_project()
        local id = new_card(project)
        local out, code = dev(project, { "board", "check", id }, { DEV_AGENT = "dotfiles/builder" })
        eq(code, 0, out)
        eq(claim_of(project.home, id), nil)
    end)

    test("a land by the claimant renews its claim", function()
        -- Take a verified card and shorten the claim
        local project = jj_project()
        local id = verified_card(project)
        must(dev(project, { "board", "take", id }))
        local short = shortened_claim(project, id)

        -- Land it through a stub that fails
        local out, code = dev(project, { "board", "land", id }, { LAND_CODE = "1" })
        eq(code, 1, out)
        eq(out:find("not renewed", 1, true), nil, out)

        -- Push the expiry out
        ok(claim_of(project.home, id).expires_at > short, out)
    end)

    test("a review record leaves the claimant's claim as it was", function()
        -- Claim a card as the builder and shorten the claim
        local project = jj_project()
        local id = new_card(project)
        local builder = { DEV_AGENT = "dotfiles/builder" }
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }, builder))
        local short = shortened_claim(project, id)
        local fence = claim_of(project.home, id).fence

        -- Record a review by another name
        local out, code = record_review(project, id, { by = "dotfiles/code-examiner/x" })
        eq(code, 0, out)

        -- Leave the claim untouched
        local claim = claim_of(project.home, id)
        eq(claim.fence, fence)
        eq(claim.expires_at, short)
    end)

    test("a move by the claimant renews its claim", function()
        -- Claim a card as the builder, note it and shorten the claim
        local project = jj_project()
        local id = new_card(project)
        local builder = { DEV_AGENT = "dotfiles/builder" }
        must(dev(project, { "board", "move", id, support.Column.PROGRESS }, builder))
        must(dev(project, { "board", "note", id, "built and tried" }, builder))
        local short = shortened_claim(project, id)
        local fence = claim_of(project.home, id).fence

        -- Move the card as the builder
        local out, code = dev(project, { "board", "move", id, support.Column.BLOCKED }, builder)
        eq(code, 0, out)

        -- Keep the fence and push the expiry out
        local claim = claim_of(project.home, id)
        eq(claim.fence, fence)
        ok(claim.expires_at > short, claim.expires_at)
    end)

    local function lander_asked(home)
        -- Poll the turn card for the lander's ask
        local backend, restore = board_at(home)
        local found = false
        for _ = 1, ASK_TIMEOUT_SECONDS / ASK_POLL_SECONDS do
            for _, card in ipairs(assert(backend:cards())) do
                if card.name == turn.NAME then
                    for _, note in ipairs(assert(backend:comments(card.id))) do
                        found = found or note.body:find("ask holder=dotfiles/lander", 1, true)
                    end
                end
            end
            if found then
                break
            end
            dev_os.nap(ASK_POLL_SECONDS)
        end

        -- Hand back the board and the answer
        restore()
        return found
    end

    test("land --wait lands once the other holder gives the turn back", function()
        -- Lose the hold to another runner and start a land that waits
        local project = jj_project()
        local id = verified_card(project)
        lost_hold_taken_by_other(project, id)
        local argv = { "board", "land", id, "--wait", LONG_WAIT_SECONDS }
        local running = support.dev_async(project.root, argv, {
            env = {
                HOME = project.home,
                XDG_STATE_HOME = project.home .. "/state",
                JJ_USER = "t",
                JJ_EMAIL = "t@example.com",
                DEV_AGENT = "dotfiles/lander",
                LAND_LOG = project.log,
                LAND_MSG = "stub land",
                LAND_TRUNK = LAND_TRUNK_KEEP,
                REAL_JJ = dev_os.which("jj"),
            },
        })

        -- See the land queue behind the holder
        ok(lander_asked(project.home), "the land never joined the line")
        eq(running.finished(), false)

        -- Release the turn and see the land finish
        must(dev(project, { "board", "turn", id, "--release" }, { DEV_AGENT = "dotfiles/other" }))
        local output, status = running.wait()
        eq(status, 0, output)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
        eq(turn_holder(project.home), nil)
    end)

    test("a refused landing keeps the hold until it is released", function()
        -- Take the turn on a card without reviews
        local project = jj_project()
        local id = in_verify(project)
        tick_all(project, id)
        must(dev(project, { "board", "turn", id }))

        -- Refuse the land and keep the hold
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)
        ok(out:find("No code review", 1, true), out)
        ok(out:find("turn you hold for " .. id .. " stays held", 1, true), out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")

        -- Release the hold, then fail to release it again
        out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
        eq(turn_holder(project.home), nil)
        _, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 1)
    end)

    test("land leaves no owner on the landed card", function()
        for _, deploys in ipairs({ "", DEPLOYS_CONFIG }) do
            -- Verify a card and claim it as the lander
            local project = jj_project(deploys)
            local id = verified_card(project)
            local backend, restore = board_at(project.home)
            for _, card in ipairs(assert(backend:cards())) do
                if card.id:sub(1, #id) == id then
                    assert(backend:claim(card.id, "dotfiles/lander", { ttl = 3600, lease = true }))
                end
            end
            restore()
            ok(claim_of(project.home, id), "the card must be claimed before the land")

            -- Land it and see the claim gone
            local out, code = dev(
                project,
                { "board", "land", id },
                { LAND_TRUNK = LAND_TRUNK_KEEP }
            )
            eq(code, 0, out)
            eq(claim_of(project.home, id), nil)
        end
    end)

    test("land refused before the move keeps its hold", function()
        -- Take the turn on a card without reviews
        local project = jj_project()
        local id = in_verify(project)
        tick_all(project, id)
        must(dev(project, { "board", "turn", id }))

        -- Refuse the land
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)

        -- Keep the hold and the card in Verify
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
        eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
    end)

    test("a landing refused before the turn is read says the hold is kept", function()
        -- Take the turn on a card in Verify
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id }))

        -- Refuse the land before the turn is read
        local out, code = dev(project, { "board", "land", id })
        eq(code, 1, out)

        -- Say the hold is kept
        ok(out:find("turn you hold for " .. id .. " stays held", 1, true), out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
    end)

    test("turn refuses a hold outside 1 to 3600 seconds", function()
        local project = jj_project()
        local id = in_verify(project)
        for _, bad in ipairs({ "0", "3601", "x" }) do
            local out, code = dev(project, { "board", "turn", id, "--hold", bad })
            eq(code, 2, out)
        end
        local _, code = dev(project, { "board", "turn", id, "--hold", "3600" })
        eq(code, 0)
    end)

    test("release clears a hold that ran out, and land then asks for a fresh turn", function()
        -- Hold the turn on an approved card and let the hold lapse
        local project = jj_project()
        local id = in_verify(project)
        approve(project, id)
        must(dev(project, { "board", "turn", id, "--hold", "1" }))
        lapse_hold(project)

        -- Release the lapsed hold
        local out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
        ok(out:find("was already gone", 1, true), out)

        -- Land the card with a fresh turn
        out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("turn refuses a card that is already in Done", function()
        -- Land an approved card
        local project = jj_project()
        local id = in_verify(project)
        approve(project, id)
        must(dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP }))

        -- Refuse a turn on the card in Done
        local out, code = dev(project, { "board", "turn", id })
        eq(code, 1, out)
        ok(out:find("is done", 1, true), out)
        eq(turn_holder(project.home), nil)
    end)

    local function lander_ready(project)
        local id = verified_card(project)
        return id
    end

    test("a land that waited keeps a hold taken meanwhile", function()
        -- Let another runner hold the turn on a verified card
        local project = jj_project()
        local id = lander_ready(project)
        local held = hold_turn(project.home, "other", "cccc3333")
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Release it and take it for the card during the first nap
        local nap = dev_os.nap
        dev_os.nap = function()
            dev_os.nap = nap
            release_turn(project.home, held)
            must(dev(project, { "board", "turn", id, "--hold", "60" }))
            must(dev(project, { "board", "move", id, support.Column.BLOCKED }))
        end

        -- Land with a wait as the lander, then restore the fakes
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "land", { id, "--wait", "30" }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        dev_os.nap = nap
        restore()
        assert(passed, result)

        -- Refuse the blocked card and keep the hold
        eq(result.code, 1)
        ok(result.message:find("cannot land", 1, true), result.message)
        ok(result.message:find("stays held", 1, true), result.message)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")

        -- Release the hold
        local out, code = dev(project, { "board", "turn", id, "--release" })
        eq(code, 0, out)
        eq(turn_holder(project.home), nil)
    end)

    test("turn refuses a hold kept past its cap and frees the turn", function()
        -- Hold the turn on a verified card
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id, "--hold", tostring(HELD_LEASE_SECONDS) }))

        -- Fake a clock past the cap and shorten the cap
        local backend, restore = board_at(project.home)
        backend.root = project.root
        local now, cap = store.now, turn.MAX_HOLD_SECONDS
        local later = now() + PAST_CAP_SECONDS
        store.now = function()
            return later
        end
        turn.MAX_HOLD_SECONDS = TURN_CAP_SECONDS

        -- Request the turn as the lander, then restore the fakes
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result =
            pcall(cmd_board.run, "turn", { id, "--hold", tostring(TURN_CAP_SECONDS) }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        turn.MAX_HOLD_SECONDS = cap
        store.now = now
        restore()

        -- Refuse the request and free the turn
        assert(passed, result)
        eq(result.code, 1)
        ok(result.message:find("the most it may be kept", 1, true), result.message)
        eq(turn_holder(project.home), nil)

        -- Let another agent take the freed turn
        local out, code = dev(project, { "board", "turn", id }, { DEV_AGENT = "dotfiles/other" })
        eq(code, 0, out)
        eq(assert(turn_holder(project.home)).name, "dotfiles/other")
    end)

    test("turn refuses a lease it could not note and takes no new turn", function()
        -- Hold the turn on a verified card
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id, "--hold", tostring(HELD_LEASE_SECONDS) }))

        -- Fail every note while the holder renews
        local backend, restore = board_at(project.home)
        backend.root = project.root
        backend.note = function()
            return nil, "the board is down"
        end
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "turn", { id, "--hold", "120" }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        restore()
        assert(passed, result)

        -- Refuse with the note failure and keep the hold with its holder
        eq(result.code, 1, result.message)
        ok(
            result.message:find(
                "The hold was renewed but its lease could not be noted. The board is down.",
                1,
                true
            ),
            result.message
        )
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
    end)

    test("turn asks for the turn again when the hold is lost during the renewal", function()
        -- Hold the turn on a verified card
        local project = jj_project()
        local id = in_verify(project)
        must(dev(project, { "board", "turn", id, "--hold", tostring(HELD_LEASE_SECONDS) }))
        local backend, restore = board_at(project.home)
        backend.root = project.root

        -- Free the claim right after the hold is found, so the renewal loses it
        local held = turn.held
        turn.held = function(on: any, name: string, card: string)
            turn.held = held
            local found, message, lost = held(on, name, card)
            if found then
                backend:release(found.card, found.fence)
            end
            return found, message, lost
        end
        local previous = dev_os.getenv("DEV_AGENT") or ""
        dev_os.setenv("DEV_AGENT", "dotfiles/lander")
        local passed, result = pcall(cmd_board.run, "turn", { id, "--hold", "120" }, backend)
        dev_os.setenv("DEV_AGENT", previous)
        turn.held = held
        restore()
        assert(passed, result)

        -- Take a new hold in place of the lost one
        eq(result.output ~= nil, true, result.message)
        ok(result.output:find("Holding the landing turn for " .. id, 1, true), result.output)
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
    end)

    test("a failed jj land under a hold keeps the hold with the kept line", function()
        -- Take the turn on a verified card
        local project = jj_project()
        local id = verified_card(project)
        must(dev(project, { "board", "turn", id }))

        -- Land it through a stub that fails
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_CODE = "1", LAND_MSG = "boom" }
        )
        eq(code, 1, out)
        ok(out:find("boom", 1, true), out)
        ok(out:find("turn you hold for " .. id .. " stays held", 1, true), out)

        -- Keep the hold and the card in Verify
        eq(assert(turn_holder(project.home)).name, "dotfiles/lander")
        eq(column_of(project.home, id), support.COLUMN_NAME.VERIFY)
    end)

    test("another check does not block a land", function()
        -- Add a second card
        local project = jj_project()
        local landing = lander_ready(project)
        local out = dev(project, {
            "board",
            "add",
            "Other",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            "1",
            "--done-when",
            "It works",
        })
        local other = assert(out:match("added (%x+)"), out)

        -- Give it a check that runs until told to stop
        local scripts = support.tempdir()
        local started, stop = scripts .. "/started", scripts .. "/stop"
        local slow = scripts .. "/slow.sh"
        assert(
            fs.write(
                slow,
                table.concat({
                    "touch " .. started,
                    "n=0",
                    "while [ ! -e "
                        .. stop
                        .. " ] && [ $n -lt "
                        .. CHECK_STOP_SECONDS * 10
                        .. " ]; do",
                    "    sleep 0.1",
                    "    n=$((n + 1))",
                    "done",
                    "",
                }, "\n")
            ),
            "write failed"
        )
        must(dev(project, { "board", "checks", other, "sh " .. slow }))

        -- Start that check in another workspace and wait for it to begin
        local elsewhere = support.tempdir() .. "/other"
        jj(project.root, "workspace", "add", "--name", other, elsewhere)
        assert(fs.write(elsewhere .. "/edited", "x"), "write failed")
        local running = support.dev_async(elsewhere, { "board", "check", other }, {
            env = {
                HOME = project.home,
                XDG_STATE_HOME = project.home .. "/state",
                JJ_USER = "t",
                JJ_EMAIL = "t@example.com",
                DEV_AGENT = "dotfiles/lander",
                LAND_LOG = project.log,
                REAL_JJ = dev_os.which("jj"),
            },
        })
        local deadline = os.time() + CHECK_WAIT_SECONDS
        while not fs.exists(started) and os.time() < deadline do
            dev_os.nap(0.1)
        end
        ok(fs.exists(started), "the other card's check must be running")

        -- Land the first card while that check still runs
        local landed, code = dev(project, { "board", "land", landing, "--wait", "0" }, {
            LAND_TRUNK = LAND_TRUNK_KEEP,
        })
        eq(code, 0, landed)
        eq(column_of(project.home, landing), support.COLUMN_NAME.DONE)
        eq(running.finished(), false)

        -- Stop the check and see it finish
        assert(fs.write(stop, ""), "write failed")
        local output, status = running.wait()
        eq(status, 0, output)
    end)

    local function rebased_and_checked(project, id)
        rebase_onto_trunk(project.root)
        must(dev(project, { "board", "check", id }))
    end

    test("a clean rebase keeps its reviews", function()
        -- Verify a card and rebase it onto a trunk move
        local project = jj_project()
        local id = review_ready(project)
        local before = head(project.root)
        trunk_moves(project, { ["lib/extra.txt"] = "extra\n" })
        rebased_and_checked(project, id)
        ok(head(project.root) ~= before, "the rebase must rewrite the commit")

        -- Land it through the stub
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)

        -- Carry nothing over and reach Done
        local list = comments(project.home)
        eq(list[#list].kind, KIND_DONE)
        eq(list[#list].body:find("carried over", 1, true), nil, list[#list].body)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("a rebase over edits to the same file keeps its reviews", function()
        -- Verify a card and rebase it onto an edit of the shared file
        local project = jj_project()
        local id = review_ready(project)
        trunk_moves(project, { ["shared.txt"] = FIRST_EDIT })
        rebased_and_checked(project, id)

        -- Land it and reach Done
        local out, code = dev(project, { "board", "land", id }, { LAND_TRUNK = LAND_TRUNK_KEEP })
        eq(code, 0, out)
        eq(column_of(project.home), support.COLUMN_NAME.DONE)
    end)

    test("a changed patch still needs a recheck", function()
        -- Verify a card and change its patch
        local project = jj_project()
        local id = review_ready(project)
        assert(fs.write(project.root .. "/shared.txt", LAST_OTHER), "write failed")

        -- Rebase it onto a trunk move
        trunk_moves(project, { ["lib/extra.txt"] = "extra\n" })
        rebased_and_checked(project, id)

        -- Refuse for the reviews of an earlier commit
        refused(project, id, {
            "The code review is of an earlier commit",
            "The style review is of an earlier commit",
        })
    end)

    test("a needs-work review of the same patch still refuses", function()
        -- Verify a card and add a needs-work review
        local project = jj_project()
        local id = review_ready(project)
        must(record_review(project, id, { by = "rev2", verdict = review.Verdict.NEEDS_WORK }))

        -- Rebase it onto a trunk move
        trunk_moves(project, { ["lib/extra.txt"] = "extra\n" })
        rebased_and_checked(project, id)

        -- Refuse for that review
        refused(project, id, { "The code review by rev2", "says needs-work" })
    end)

    local function rerun_after(project, id, change)
        -- Review a commit, then check a rewritten one and push it to trunk
        tick_all(project, id)
        approve_reviews(project, id)
        change(project)
        must(dev(project, { "board", "check", id }))
        reached_trunk(project)
    end

    test("a rerun of land counts reviews at an earlier commit with an empty interdiff", function()
        -- Check a re-described commit that trunk holds
        local project = jj_project()
        local id = reviewed_card(project)
        rerun_after(project, id, function()
            jj(project.root, "describe", "-m", "feat: work again")
        end)

        -- Settle with no recheck
        local out, code = dev(project, { "board", "land", id })
        eq(code, 0, out)
        ok(out:find("settled " .. id, 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.DONE)
    end)

    test("a rerun of land asks for a recheck when the interdiff is not empty", function()
        -- Check an edited commit that trunk holds
        local project = jj_project()
        local id = reviewed_card(project)
        rerun_after(project, id, function()
            assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
        end)

        -- Refuse for the reviews of an earlier commit
        refused(project, id, {
            "The code review is of an earlier commit",
            "The style review is of an earlier commit",
        })
    end)

    test("a rerun of land refuses a needs-work review at an identical earlier commit", function()
        -- Add a needs-work review, then check a re-described commit that trunk holds
        local project = jj_project()
        local id = reviewed_card(project)
        rerun_after(project, id, function()
            must(record_review(project, id, { by = "rev2", verdict = review.Verdict.NEEDS_WORK }))
            jj(project.root, "describe", "-m", "feat: work again")
        end)

        -- Refuse for that review
        refused(project, id, { "The code review by rev2", "says needs-work" })
    end)

    local function central_project(extra)
        -- Add a card and rename the default workspace away
        local project = jj_project(extra)
        local id = new_card(project)
        jj(project.root, "workspace", "rename", "default")

        -- Give the card a central workspace with a described change and a bookmark
        local base = assert(fs.realpath(support.tempdir()))
        local path = base .. "/proj/" .. id
        assert(fs.mkdir(base .. "/proj", { parents = true }), "mkdir failed")
        jj(project.root, "workspace", "add", "--name", id, "-r", "master", path)
        assert(fs.write(path .. "/work.txt", "two\n"), "write failed")
        jj(path, "describe", "-m", "feat: work")
        jj(path, "bookmark", "create", id, "-r", "@")

        -- Bring the card to Verify from inside it
        local inside = at_root(project, path)
        to_verify(inside, id, { DEV_WS_ROOT = base })
        approve(inside, id)
        return project, id, path, base, inside
    end

    test("land removes the workspace and bookmark in a jj project", function()
        -- Verify a card in its central workspace
        local project, id, path, base, inside = central_project()

        -- Land it from inside
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)
        ok(out:find("Deleted bookmark " .. id, 1, true), out)
        ok(out:find("Moved " .. path, 1, true), out)

        -- Remove the workspace and the bookmark
        eq(fs.exists(path), false)
        eq(jj(project.root, "bookmark", "list", "-T", 'name ++ "\\n"'):find(id, 1, true), nil)
        eq(jj(project.root, "workspace", "list"):find(id .. ":", 1, true), nil)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    test("no-change move to Done removes a real jj workspace", function()
        -- Add a card and give it a central workspace with a bookmark
        local project = jj_project()
        local id = new_card(project)
        jj(project.root, "workspace", "rename", "default")
        local base = assert(fs.realpath(support.tempdir()))
        local path = base .. "/proj/" .. id
        assert(fs.mkdir(base .. "/proj", { parents = true }), "mkdir failed")
        jj(project.root, "workspace", "add", "--name", id, "-r", "master", path)
        jj(path, "bookmark", "create", id, "-r", "@")

        -- Bring it to Review with its outcomes ticked and label it no-change
        local inside = at_root(project, path)
        to_review(inside, id, { DEV_WS_ROOT = base })
        tick_all(inside, id, { extra = { DEV_WS_ROOT = base } })
        must(dev(inside, { "board", "label", id, "+" .. board.NO_CHANGE }, { DEV_AGENT = "" }))

        -- Move it to Done from inside
        local out, code = dev(
            inside,
            { "board", "move", id, support.COLUMN_NAME.DONE },
            { DEV_WS_ROOT = base }
        )
        eq(code, 0, out)
        ok(out:find("Moved " .. path, 1, true), out)

        -- Remove the workspace and the bookmark
        eq(fs.exists(path), false)
        eq(jj(project.root, "bookmark", "list", "-T", 'name ++ "\\n"'):find(id, 1, true), nil)
        eq(jj(project.root, "workspace", "list"):find(id .. ":", 1, true), nil)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    local function follow_script(project)
        local script = project.root .. "/.dev/commands/vcs/follow.sh"
        assert(fs.mkdir(fs.dirname(script), { parents = true }))
        local text = table.concat({ "#!/bin/sh", 'echo "followed $PWD"', "" }, "\n")
        assert(fs.write(script, text), "write failed")
        must(dev_os.run({ "chmod", "755", script }))
    end

    test("land runs the project follow script on a board with no release column", function()
        -- Verify a card in its central workspace and add a follow script
        local project, id, _, base, inside = central_project()
        follow_script(project)

        -- Land it from inside
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)

        -- See the script run in the main checkout
        ok(out:find("followed " .. project.root, 1, true), out)
    end)

    test("land by a workspace role leaves the main checkout for the lead", function()
        -- Verify a card in its central workspace and add a follow script
        local project, id, _, base, inside = central_project()
        follow_script(project)

        -- Land it from inside as an implementer
        local out, code = dev(inside, { "board", "land", id }, {
            DEV_AGENT = "dev/implementer/" .. id:sub(1, 8),
            LAND_TRUNK = LAND_TRUNK_KEEP,
            LAND_NEW = "1",
            DEV_WS_ROOT = base,
        })
        eq(code, 0, out)

        -- See no refusal and no script run, and the commit named for the lead
        local commit = out:match(" at commit (%x+)")
        ok(commit, out)
        local left = "The primary checkout "
            .. project.root
            .. " was left for the lead to follow onto "
            .. commit:sub(1, 12)
            .. "."
        ok(out:find(left, 1, true), out)
        eq(out:find("followed", 1, true), nil, out)
        eq(out:find("never runs it", 1, true), nil, out)
    end)

    test("land by the lead still follows the main checkout", function()
        -- Verify a card in its central workspace and add a follow script
        local project, id, _, base, inside = central_project()
        follow_script(project)

        -- Land it from inside as the lead
        local out, code = dev(inside, { "board", "land", id }, {
            DEV_AGENT = "dev/lead/main",
            LAND_TRUNK = LAND_TRUNK_KEEP,
            LAND_NEW = "1",
            DEV_WS_ROOT = base,
        })
        eq(code, 0, out)

        -- See the script run in the main checkout
        ok(out:find("followed " .. project.root, 1, true), out)
        eq(out:find("was left for the lead", 1, true), nil, out)
    end)

    test("land leaves a main checkout with edits alone and says why", function()
        -- Verify a card in its central workspace
        local project, id, _, base, inside = central_project()

        -- Land it from inside while the main checkout has edits
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)

        -- Say why the checkout was left alone and reach Done
        ok(out:find(project.root .. " was left alone: it has uncommitted changes.", 1, true), out)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    test("land skips follow on a board with a release column", function()
        -- Verify a card on a board with a release column and add a follow script
        local project, id, _, base, inside = central_project(DEPLOYS_CONFIG)
        follow_script(project)

        -- Land it from inside
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)

        -- Run no script, name the checkout left for the lead and move the card to Release
        eq(out:find("followed", 1, true), nil, out)
        local commit = out:match(" at commit (%x+)")
        ok(commit, out)
        local left = "The primary checkout "
            .. project.root
            .. " was left for the lead to follow onto "
            .. commit:sub(1, 12)
            .. "."
        ok(out:find(left, 1, true), out)
        eq(column_of(project.home, id), support.COLUMN_NAME.RELEASE)
    end)

    test("land moves the workspace off the landed change and removes it", function()
        -- Verify a card in its central workspace
        local project, id, path, base, inside = central_project()

        -- Land it from inside
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, DEV_WS_ROOT = base }
        )
        eq(code, 0, out)
        ok(out:find("Moved " .. path, 1, true), out)
        ok(out:find("Run the next command from another folder.", 1, true), out)

        -- Remove the workspace and reach Done
        eq(fs.exists(path), false)
        eq(jj(project.root, "workspace", "list"):find(id .. ":", 1, true), nil)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    test("clean up refreshes a stale jj workspace and removes it with its bookmark", function()
        -- Land the workspace's change on trunk and rewrite it elsewhere
        local project, id, path, base = central_project()
        jj(path, "bookmark", "set", "master", "-r", "@")
        jj(path, "git", "push", "--remote", "origin", "--bookmark", "master")
        jj(path, "new")
        jj(project.root, "--ignore-working-copy", "rebase", "-r", id .. "@", "-d", "root()")

        -- Confirm the workspace is stale
        local _, status = dev_os.capture(
            { "jj", "--no-pager", "-R", path, "status" },
            { stderr = "null", env = IDENT }
        )
        ok(status ~= 0, "the workspace is not stale")

        -- Clean it up under the workspace root
        dev_os.setenv("DEV_WS_ROOT", base)
        local lines = cmd_board.clean_up(path, id)
        dev_os.setenv("DEV_WS_ROOT", "")

        -- Delete the bookmark and the workspace without keeping any
        ok(lines:find("Deleted bookmark " .. id, 1, true), lines)
        ok(not lines:find("Kept", 1, true), lines)
        eq(fs.exists(path), false)
        eq(jj(project.root, "bookmark", "list", "-T", 'name ++ "\\n"'):find(id, 1, true), nil)
    end)

    test("clean up names the workspace path and the jj message when it keeps it", function()
        -- Put a jj on the path that refuses to forget a workspace
        local _, id, path, base = central_project()
        local bin = support.tempdir()
        local script = table.concat({
            "#!/bin/sh",
            'for word in "$@"; do',
            '    if [ "$word" = forget ]; then',
            '        echo "forget refused" >&2',
            "        exit 1",
            "    fi",
            "done",
            "exec " .. assert(dev_os.which("jj")) .. ' "$@"',
            "",
        }, "\n")
        assert(fs.write(bin .. "/jj", script), "write failed")
        must(dev_os.run({ "chmod", "755", bin .. "/jj" }))

        -- Land the workspace's change on trunk
        jj(path, "bookmark", "set", "master", "-r", "@")
        jj(path, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Clean it up under the doctored path, then restore the environment
        local original = dev_os.getenv("PATH")
        dev_os.setenv("DEV_WS_ROOT", base)
        dev_os.setenv("PATH", bin .. ":" .. original)
        local lines = cmd_board.clean_up(path, id)
        dev_os.setenv("PATH", original)
        dev_os.setenv("DEV_WS_ROOT", "")

        -- Name the path and the jj message of the kept workspace
        ok(
            lines:find(
                "Kept the workspace. The jj command exited 1: forget refused. The workspace is at "
                    .. path
                    .. ".",
                1,
                true
            ),
            lines
        )
        eq(fs.exists(path), true)
    end)

    test("land keeps a workspace with uncommitted changes", function()
        -- Verify a card in its central workspace
        local project, id, path, base, inside = central_project()

        -- Land it through a stub that leaves a stray file behind
        local out, code = dev(inside, { "board", "land", id }, {
            LAND_TRUNK = LAND_TRUNK_KEEP,
            LAND_NEW = "1",
            LAND_STRAY = "stray.txt",
            DEV_WS_ROOT = base,
        })
        eq(code, 0, out)

        -- Keep the workspace with its file
        ok(out:find("Kept the workspace. " .. path .. " holds changes", 1, true), out)
        eq(out:find("Run the next command", 1, true), nil, out)
        eq(fs.exists(path .. "/stray.txt"), true)
        ok(
            jj(project.root, "workspace", "list"):find(id .. ":", 1, true),
            "the workspace is forgotten"
        )
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    test("land removes the workspace it runs in", function()
        -- Verify a card in its central workspace
        local project, id, path, base, inside = central_project()

        -- Land it from inside
        local out, code = dev(
            inside,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)
        ok(out:find("Run the next command from another folder.", 1, true), out)

        -- Note the landing, reach Done and remove the workspace
        local list = comments(project.home, id)
        eq(list[#list].kind, board.NoteKind.DONE)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
        eq(fs.exists(path), false)
    end)

    test("land keeps a workspace outside the central root and says why", function()
        -- Verify a card and name a workspace root it does not sit in
        local project = jj_project()
        local id = verified_card(project)
        local base = assert(fs.realpath(support.tempdir()))

        -- Land it
        local out, code = dev(
            project,
            { "board", "land", id },
            { LAND_TRUNK = LAND_TRUNK_KEEP, LAND_NEW = "1", DEV_WS_ROOT = base }
        )
        eq(code, 0, out)

        -- Keep the workspace and say why
        ok(out:find("Kept the workspace. " .. project.root .. " is outside " .. base, 1, true), out)
        eq(fs.exists(project.root), true)
        eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    end)

    test("a walked card copied into a new project keeps its state and its own remote", function()
        -- Walk a card in one project and take over a copy of the walk in another
        local first = jj_project()
        local id = verified_card(first)
        local second = jj_project()
        eq(verified_card(second), id)

        -- Keep the state of the walk, apart from where it sits
        ok(second.root ~= first.root and second.home ~= first.home and second.bare ~= first.bare)
        eq(column_of(second.home, id), support.COLUMN_NAME.VERIFY)
        eq(claim_of(second.home, id), nil)

        -- Point the copy's origin at its own remote
        local remotes = jj(second.root, "git", "remote", "list")
        ok(remotes:find(second.bare, 1, true), remotes)
        eq(remotes:find(first.bare, 1, true), nil)
    end)

    test("a project changed after setup walks its card afresh", function()
        -- Walk once so a copy exists, then change a second project before it walks
        local first = jj_project()
        local id = verified_card(first)
        local second = jj_project()
        assert(fs.write(second.root .. "/extra.txt", "x"), "write failed")
        local walked = verified_card(second)

        -- Keep the change and the project's own card
        ok(walked ~= id, walked)
        ok(fs.is_file(second.root .. "/extra.txt"))
        eq(column_of(second.home, walked), support.COLUMN_NAME.VERIFY)
    end)
end

test("land removes the worktree and branch in a git project", function()
    -- Make a repo with a card worktree under the workspace root
    local base = assert(fs.realpath(support.tempdir()))
    local root = assert(fs.realpath(support.tempdir()))
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "commit", "-q", "--allow-empty", "-m", "base")
    local path = base .. "/" .. fs.basename(root) .. "/card"
    assert(fs.mkdir(base .. "/" .. fs.basename(root), { parents = true }), "mkdir failed")
    support.git(root, "worktree", "add", "-q", "-b", "card", path)
    dev_os.setenv("DEV_WS_ROOT", base)

    -- Refuse to delete a branch that a worktree still holds
    local deleted, why = vcs.delete_branch(root, vcs.GIT, "card")
    eq(deleted, nil)
    ok(why:find("card", 1, true), why)

    -- Remove the worktree to the trash, then delete its branch once
    local result = ws.remove(root, "card", { inside = true })
    eq(result.ok, true, result.message)
    local trash = base .. "/.trash/" .. fs.basename(root) .. "/card-"
    ok(result.message:find("Moved " .. path .. " to " .. trash, 1, true), result.message)
    eq(fs.exists(path), false)
    eq(vcs.delete_branch(root, vcs.GIT, "card"), true)
    eq(vcs.delete_branch(root, vcs.GIT, "card"), false)

    -- Clean up a fresh worktree of the same card in one step
    assert(fs.remove(base .. "/.trash", { recursive = true }))
    support.git(root, "worktree", "add", "-q", "-b", "card", path)
    local lines = cmd_board.clean_up(path, "card")
    ok(lines:find("Moved " .. path, 1, true), lines)
    ok(lines:find("Deleted branch card", 1, true), lines)
    eq(fs.exists(path), false)
    dev_os.setenv("DEV_WS_ROOT", "")
end)

test("land cleanup leaves a stray file named like the card in place", function()
    -- Make a repo with a stray file where the card worktree would sit
    local base = assert(fs.realpath(support.tempdir()))
    local root = assert(fs.realpath(support.tempdir()))
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "commit", "-q", "--allow-empty", "-m", "base")
    local folder = base .. "/" .. fs.basename(root)
    assert(fs.mkdir(folder, { parents = true }), "mkdir failed")
    local stray = folder .. "/card"
    assert(fs.write(stray, "x"), "write failed")

    -- Clean up the card under the workspace root
    dev_os.setenv("DEV_WS_ROOT", base)
    local lines = cmd_board.clean_up(root, "card")
    dev_os.setenv("DEV_WS_ROOT", "")

    -- Check the cleanup kept the file and said so
    ok(lines:find("Kept the workspace.", 1, true), lines)
    eq(fs.exists(stray), true)
end)

local function git_dev(project, args, extra)
    -- Start from the fixed git identity
    local env = {}
    for name, value in pairs(support.GIT_IDENT) do
        env[name] = value
    end

    -- Let the caller's variables win
    for name, value in pairs(extra or {}) do
        env[name] = value
    end

    -- Run dev under that environment
    return dev(project, args, env)
end

local function git_project(extra)
    -- Make a project whose origin is a bare repo
    local project = setup(extra)
    local root = project.root
    project.bare = support.tempdir()
    must(
        dev_os.run(
            { "git", "init", "--bare", "-q", "-b", "master", project.bare },
            { stdout = "null" }
        )
    )
    must(dev_os.run({ "git", "init", "-q", "-b", "master", root }, { stdout = "null" }))
    support.git(root, "remote", "add", "origin", project.bare)

    -- Push a base commit that holds a card
    project.id = new_card(project)
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    support.git(root, "push", "-q", "origin", "master")

    -- Commit the card's work on a branch
    support.git(root, "checkout", "-q", "-b", "work")
    assert(fs.write(root .. "/work.txt", "one\n"), "write failed")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "feat: work")
    return project
end

local function git_approve(project)
    -- Send the card to review as its builder
    local id = project.id
    local builder = { DEV_AGENT = "dotfiles/builder" }
    must(support.to_review(function(args: { string })
        return git_dev(project, args, builder)
    end, id))
    tick_all(project, id, { run = git_dev })

    -- Record the reviews the card needs
    for _, kind in ipairs({ "code", "style" }) do
        must(record_review(project, id, { kind = kind, rev = "HEAD", run = git_dev }))
    end

    -- Run the checks and let the card advance to verify
    must(git_dev(project, { "board", "check", id }))
    tick_all(project, id, { run = git_dev })
end

local function git_trunk_moves(project, name, text)
    -- Clone the remote
    local clone = assert(fs.realpath(support.tempdir())) .. "/clone"
    must(dev_os.run({ "git", "clone", "-q", project.bare, clone }, { stdout = "null" }))

    -- Commit a file to the clone
    assert(fs.write(clone .. "/" .. name, text), "write failed")
    support.git(clone, "add", "-A")
    support.git(clone, "commit", "-q", "-m", "trunk moves")

    -- Push it to trunk
    support.git(clone, "push", "-q", "origin", "master")
end

local function git_rev(dir, rev)
    local out = dev_os.capture({ "git", "-C", dir, "rev-parse", rev })
    return out:match("^(%x+)")
end

local function git_remote_master(project)
    return git_rev(project.bare, "refs/heads/master")
end

test("land.git.a rerun of land finishes a card whose commit already reached trunk", function()
    -- Approve a card whose commit already reached trunk
    local project = git_project()
    local id = project.id
    git_approve(project)
    local landed = git_rev(project.root, "HEAD")
    support.git(project.root, "push", "-q", "origin", "HEAD:master")

    -- Land it again
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    ok(out:find("settled " .. id, 1, true), out)
    eq(git_remote_master(project), landed)

    -- Check the card is done with a note naming the commit
    local list = comments(project.home, id)
    local note = list[#list]
    eq(note.kind, board.NoteKind.DONE)
    ok(note.body:find("Landed commit " .. landed:sub(1, 12), 1, true), note.body)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("land.git.lands rebases a card onto fetched trunk and pushes it", function()
    -- Approve a card, then move trunk past its base
    local project = git_project()
    local id = project.id
    git_approve(project)
    git_trunk_moves(project, "other.txt", "other\n")
    local trunk = git_remote_master(project)

    -- Land it and check it sits on the new trunk
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    ok(out:find("landed " .. id, 1, true), out)
    local landed = git_rev(project.root, "HEAD")
    eq(git_remote_master(project), landed)
    eq(git_rev(project.root, "HEAD~1"), trunk)

    -- Check the card is done with a note naming the commit
    local list = comments(project.home, id)
    local note = list[#list]
    eq(note.kind, board.NoteKind.DONE)
    ok(note.body:find("Landed commit " .. landed:sub(1, 12), 1, true), note.body)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("land.git.refuses a description that fails the prose check", function()
    -- Approve a card, then reword its commit to hold a semicolon
    local project = git_project()
    local id = project.id
    git_approve(project)
    support.git(project.root, "commit", "-q", "--amend", "-m", "feat: work\n\nRun it; stop.")

    -- Refuse it, name the hit and leave trunk alone
    local trunk = git_remote_master(project)
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    ok(out:find("The description fails the prose check at line 3: semicolon", 1, true), out)
    eq(git_remote_master(project), trunk)
    ok(column_of(project.home, id) ~= board.DEFAULT_NAMES.done, column_of(project.home, id))
end)

test("land.git.recheck reruns trunk's rows when the change empties its own", function()
    -- Narrow the change's own config so it empties the recheck rows
    local marker = support.tempdir() .. "/rechecked"
    local project = git_project(table.concat({
        "",
        "[board.land]",
        'recheck = ["touch ' .. marker .. '"]',
        "",
    }, "\n"))
    local id = project.id
    assert(fs.write(project.root .. "/.dev/config.toml", NARROWED), "write failed")
    assert(fs.write(project.root .. "/.luaurc", "{}\n"), "write failed")
    support.git(project.root, "add", "-A")
    support.git(project.root, "commit", "-q", "--amend", "--no-edit")
    git_approve(project)

    -- Move trunk through a file the change leaves alone
    git_trunk_moves(project, "docs.txt", "docs\n")

    -- Land and check trunk's row ran
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    ok(fs.is_file(marker), "trunk's recheck row never ran")
end)

test("land.git.recheck skips the rows when the patch is unchanged", function()
    -- Approve a card in a project with a recheck row, then move trunk
    local marker = support.tempdir() .. "/rechecked"
    local project = git_project(table.concat({
        "",
        "[board.land]",
        'recheck = ["touch ' .. marker .. '"]',
        "",
    }, "\n"))
    local id = project.id
    git_approve(project)
    git_trunk_moves(project, "other.txt", "other\n")

    -- Land it and check the row never ran
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    ok(not fs.is_file(marker), "the recheck row ran")
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("land.git.refused names a failed fetch or rebase and keeps the card", function()
    -- Approve a card, then move trunk to clash with its file
    local project = git_project()
    local id = project.id
    git_approve(project)
    local before = git_rev(project.root, "HEAD")
    git_trunk_moves(project, "work.txt", "other\n")
    local trunk = git_remote_master(project)

    -- Check a failed rebase refuses and leaves card and trunk alone
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    ok(out:find("The rebase onto trunk failed", 1, true), out)
    eq(git_rev(project.root, "HEAD"), before)
    eq(git_remote_master(project), trunk)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)

    -- Check a failed fetch refuses and leaves card and trunk alone
    support.git(project.root, "remote", "set-url", "origin", project.bare .. "/missing")
    out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    ok(out:find("The fetch from origin failed", 1, true), out)
    eq(git_remote_master(project), trunk)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.verify)
end)

local function linked_worktree(prepare)
    -- Free the work branch in the main checkout
    local project = git_project()
    local id = project.id
    local main = project.root
    support.git(main, "checkout", "-q", "master")

    -- Put the card in a linked worktree, and let the caller adjust it
    local base = assert(fs.realpath(support.tempdir()))
    local folder = base .. "/" .. fs.basename(main)
    local path = folder .. "/" .. id
    assert(fs.mkdir(folder, { parents = true }), "mkdir failed")
    support.git(main, "worktree", "add", "-q", "-b", id, path, "work")
    if prepare then
        prepare(main, folder, path)
    end

    -- Approve the card from inside the worktree
    local tree = at_root(project, path)
    tree.id = id
    git_approve(tree)
    return project, tree, base, path
end

test("land.git.worktree lands a linked worktree and removes it", function()
    -- Approve a card that lives in a linked worktree
    local project, tree, base, path = linked_worktree()
    local id = project.id
    local landed = git_rev(path, "HEAD")

    -- Land it from inside the worktree
    local out, code = git_dev(tree, { "board", "land", id }, { DEV_WS_ROOT = base })
    eq(code, 0, out)

    -- Check the worktree and branch are gone and trunk holds the commit
    ok(out:find("Moved " .. path, 1, true), out)
    ok(out:find("Deleted branch " .. id, 1, true), out)
    eq(fs.exists(path), false)
    eq(git_remote_master(project), landed)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("no-change move to Done removes a real git worktree", function()
    -- Put a card with no change in a linked worktree
    local project = git_project()
    local id = project.id
    local main = project.root
    support.git(main, "checkout", "-q", "master")
    local base = assert(fs.realpath(support.tempdir()))
    local folder = base .. "/" .. fs.basename(main)
    local path = folder .. "/" .. id
    assert(fs.mkdir(folder, { parents = true }), "mkdir failed")
    support.git(main, "worktree", "add", "-q", "-b", id, path, "master")
    local tree = at_root(project, path)

    -- Send the card to review and label it as needing no change
    must(support.to_review(function(args: { string })
        return git_dev(tree, args, { DEV_AGENT = "dotfiles/builder", DEV_WS_ROOT = base })
    end, id))
    tick_all(tree, id, { run = git_dev, extra = { DEV_WS_ROOT = base } })
    must(git_dev(tree, { "board", "label", id, "+" .. board.NO_CHANGE }, { DEV_AGENT = "" }))

    -- Move it to Done
    local out, code = git_dev(
        tree,
        { "board", "move", id, support.COLUMN_NAME.DONE },
        { DEV_WS_ROOT = base }
    )

    -- Check the worktree and branch are gone
    eq(code, 0, out)
    ok(out:find("Moved " .. path, 1, true), out)
    eq(fs.exists(path), false)
    local branches = dev_os.capture({ "git", "-C", main, "branch", "--list", id })
    eq(branches:find(id, 1, true), nil, branches)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

local function land_kept_worktree(prepare)
    -- Approve a card in a prepared linked worktree
    local project, tree, base, path = linked_worktree(prepare)
    local id = project.id
    local landed = git_rev(path, "HEAD")

    -- Land it from inside the worktree
    local out, code = git_dev(tree, { "board", "land", id }, { DEV_WS_ROOT = base })

    -- Check the card landed and the worktree stayed
    eq(code, 0, out)
    eq(fs.exists(path), true)
    eq(out:find("The workspace is gone", 1, true), nil, out)
    eq(git_remote_master(project), landed)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
    return out, path
end

test("land git worktree keeps a locked worktree and says why", function()
    local out, path = land_kept_worktree(function(main: string, _: string, tree: string)
        support.git(main, "worktree", "lock", tree)
    end)
    local reason = path .. " is a locked git worktree. Run git worktree unlock first."
    ok(out:find("Kept the workspace. " .. reason, 1, true), out)
end)

test("land test card lookup fails naming an id that matches no card", function()
    local doc = { cards = { { id = "abc123", name = "Card" } } }
    eq(board_card(doc, "abc").id, "abc123")
    raises(function()
        board_card(doc, "zzz999")
    end, "no card starts with zzz999")
end)

test("land git worktree keeps one beside a prunable sibling and says why", function()
    -- Land a card beside a sibling worktree whose folder is gone
    local sibling
    local out = land_kept_worktree(function(main: string, folder: string)
        sibling = folder .. "/sibling"
        support.git(main, "worktree", "add", "-q", "-b", "sibling", sibling, "work")
        assert(fs.remove(sibling, { recursive = true }))
    end)

    -- Check the output says why the workspace was kept
    local reason = "Git worktree prune would also drop the record of "
        .. sibling
        .. ", which git marks prunable. Run git worktree prune first."
    ok(out:find("Kept the workspace. " .. reason, 1, true), out)
end)

test("land.template.drift names drift the commit does not touch", function()
    -- Report drift in two template files and one the commit touches
    local output = table.concat({
        "lint failed",
        "differs: .dev/lint.lua",
        "  missing: .dev/lintset.lua",
        "differs: mine.lua",
        "",
    }, "\n")

    -- Ask for advice on the drift
    local advice = land.template_drift(output, { "mine.lua" })

    -- Check the advice names the two untouched files and the sync command
    ok(advice:find(".dev/lint.lua, .dev/lintset.lua", 1, true), advice)
    ok(advice:find("run `dev sync`", 1, true), advice)
    eq(advice:find("mine.lua", 1, true), nil, advice)
end)

test("land.template.drift says nothing when the commit caused the drift", function()
    eq(land.template_drift("differs: a.lua\n", { "a.lua" }), nil)
    eq(land.template_drift("push rejected\n", {}), nil)
end)

test("land.template.drift matches the path before a sync line's suffix", function()
    -- Check a touched path with a suffix raises no advice
    local readme = 'differs: .dev/README.md above "marker"\n'
    eq(land.template_drift(readme, { ".dev/README.md" }), nil)

    -- Add a second drifting line the commit does not touch
    local advice = land.template_drift(readme .. "differs: [workspace.lints] block in x\n", {})

    -- Check the advice names both paths without the suffix
    ok(advice:find(".dev/README.md, [workspace.lints]", 1, true), advice)
    eq(advice:find("above", 1, true), nil, advice)
end)

local function as_jj_records(project)
    local doc = board_doc(project.home)
    for _, card in ipairs(doc.cards) do
        for _, comment in ipairs(card.comments or {}) do
            comment.body = comment.body:gsub("^(dev%-%a+: [^\n]*) change=%-", "%1 change=jjchange")
        end
    end
    assert(fs.write(support.board_file(project.home, "mine"), json.encode(doc)), "write failed")
end

test("land.git.counts a tick made at an earlier commit with an identical patch", function()
    -- Approve a card, then reword its commit with the same patch
    local project = git_project()
    local id = project.id
    git_approve(project)
    local ticked_at = git_rev(project.root, "HEAD")
    support.git(project.root, "commit", "-q", "--amend", "-m", "feat: work, reworded")
    ok(git_rev(project.root, "HEAD") ~= ticked_at, "the amend must rewrite the commit")

    -- Land it with no new tick
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("land.git.refuses a tick made at another patch, naming the outcome and the command", function()
    -- Approve a card, then change its patch
    local project = git_project()
    local id = project.id
    git_approve(project)
    local ticked_at = git_rev(project.root, "HEAD"):sub(1, 12)
    assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
    support.git(project.root, "commit", "-q", "-a", "--amend", "--no-edit")

    -- Land it and see the refusal name both commits and the command
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    ok(out:find("Outcome 1 was ticked at commit " .. ticked_at, 1, true), out)
    ok(out:find("than commit " .. git_rev(project.root, "HEAD"):sub(1, 12), 1, true), out)
    ok(out:find("dev board outcome " .. id:sub(1, 8) .. " --tick 1 --as verifier", 1, true), out)
    ok(column_of(project.home, id) ~= board.DEFAULT_NAMES.done)
end)

test("land.git.refuses a rerun that settles a card whose tick names no commit", function()
    -- Approve a card, strip the commit from its tick records and push its commit to trunk
    local project = git_project()
    local id = project.id
    git_approve(project)
    local doc = board_doc(project.home)
    for _, card in ipairs(doc.cards) do
        for _, comment in ipairs(card.comments or {}) do
            comment.body = comment.body:gsub("^(dev%-tick: [^\n]-) commit=%x+ change=%S+$", "%1")
        end
    end
    assert(fs.write(support.board_file(project.home, "mine"), json.encode(doc)), "write failed")
    support.git(project.root, "push", "-q", "origin", "HEAD:master")

    -- Rerun land and see the refusal
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    ok(out:find("in a record that names no commit", 1, true), out)
    ok(column_of(project.home, id) ~= board.DEFAULT_NAMES.done)
end)

test("land.git.lands a card whose records name a jj change at an identical patch", function()
    -- Approve a card, rewrite its records as a jj workspace wrote them and move trunk
    local project = git_project()
    local id = project.id
    git_approve(project)
    as_jj_records(project)
    git_trunk_moves(project, "other.txt", "other\n")

    -- Land it and see it done
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 0, out)
    eq(git_remote_master(project), git_rev(project.root, "HEAD"))
    eq(column_of(project.home, id), board.DEFAULT_NAMES.done)
end)

test("land.git.refuses jj records of a commit whose patch differs, naming the commit", function()
    -- Approve a card, rewrite its records as a jj workspace wrote them and change the patch
    local project = git_project()
    local id = project.id
    git_approve(project)
    as_jj_records(project)
    assert(fs.write(project.root .. "/work.txt", "two\n"), "write failed")
    support.git(project.root, "commit", "-q", "-a", "--amend", "--no-edit")

    -- Land it and see the refusal name the commit
    local out, code = git_dev(project, { "board", "land", id })
    eq(code, 1, out)
    local commit = git_rev(project.root, "HEAD"):sub(1, 12)
    ok(out:find("No code review of commit " .. commit, 1, true), out)
    eq(out:find("change -", 1, true), nil, out)
    ok(column_of(project.home, id) ~= board.DEFAULT_NAMES.done)
end)

test("carry_proof.git carries jj records into a rebased commit", function()
    -- Approve a card in a project with a carry command, rewrite its records and rebase it
    local project = git_project()
    local id = project.id
    assert(fs.mkdir(project.root .. "/.dev/commands", { parents = true }))
    assert(fs.write(project.root .. "/.dev/commands/carry.luau", CARRY_SCRIPT), "write failed")
    assert(fs.write(project.root .. "/.git/info/exclude", ".dev/commands/carry.luau\n"))
    git_approve(project)
    as_jj_records(project)
    git_trunk_moves(project, "other.txt", "other\n")
    support.git(project.root, "fetch", "-q", "origin")
    support.git(project.root, "rebase", "-q", "origin/master")
    local before = #comments(project.home, id)

    -- Carry the records and see them written at the new commit
    local out = git_dev(project, { "carry", id })
    ok(out:find("carry: true", 1, true), out)
    local records = 0
    for index = before + 1, #comments(project.home, id) do
        local body = comments(project.home, id)[index].body
        if
            body:find(git_rev(project.root, "HEAD"), 1, true)
            and body:find("change=jjchange", 1, true)
        then
            records = records + 1
        end
    end
    eq(records, 3)
end)

test("tick_problems judges the newest record of each ticked outcome", function()
    -- Build a state and two done outcomes
    local state = { commit = "bbbbbbbbbbbbbbbb", change = "wwww" }
    local opts = { short = "c1", carried = nil }
    local both = { { name = "a", done = true }, { name = "b", done = true } }

    -- Name a record with no commit and a record of another change
    local problems = land.tick_problems({
        { body = "dev-tick: by=v outcome=1" },
        { body = "dev-tick: by=w outcome=2 commit=aaaaaaaaaaaaaaaa change=zzzz" },
    }, both, state, opts)
    eq(#problems, 2)
    ok(problems[1]:find("Outcome 1 was ticked by v in a record that names no commit", 1, true))
    ok(problems[2]:find("Outcome 2 was ticked at commit aaaaaaaaaaaa", 1, true))
    ok(problems[2]:find("`dev board outcome c1 --tick 2 --as w`", 1, true), problems[2])

    -- Judge nothing for an owner's tick or an outcome that is not ticked
    eq(land.tick_problems({}, both, state, opts), {})
    eq(
        land.tick_problems(
            { { body = "dev-tick: by=v outcome=1" } },
            { { name = "a", done = false } },
            state,
            opts
        ),
        {}
    )

    -- Count the newest record, which names the carried commit
    eq(
        land.tick_problems({
            { body = "dev-tick: by=v outcome=1" },
            { body = "dev-tick: by=v outcome=1 commit=cccccccccccccccc change=wwww" },
        }, { both[1] }, state, { short = "c1", carried = "cccccccccccccccc" }),
        {}
    )
end)

return {}
