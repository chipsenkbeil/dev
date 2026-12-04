--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local check = require("@dev/board/check")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local land = require("@dev/board/land")
local support = require("./support")

local has_jj = dev_os.which("jj") ~= nil
local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }

local function setup(files)
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "",
    }, "\n")
    local all = { [".dev/config.toml"] = config }
    for name, text in pairs(files or {}) do
        all[name] = text
    end
    local root = support.sandbox(all, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(home .. "/.config/dev/config.toml", ""))
    return root, home
end

local passing_ci_bin

local function passing_ci_path()
    if not passing_ci_bin then
        passing_ci_bin = support.tempdir() .. "/bin"
        assert(fs.mkdir(passing_ci_bin, { parents = true }), "mkdir failed")
        local script = table.concat({
            "#!/bin/sh",
            [[echo '{"status":"passed"}']],
            "",
        }, "\n")
        assert(fs.write(passing_ci_bin .. "/ci", script), "write failed")
        assert(dev_os.run({ "chmod", "755", passing_ci_bin .. "/ci" }) == 0, "chmod failed")
    end
    return passing_ci_bin .. ":" .. dev_os.getenv("PATH")
end

local function with_passing_ci(body)
    local saved = dev_os.defaults.env.PATH
    dev_os.defaults.env.PATH = passing_ci_path()
    local ok, err = pcall(body)
    dev_os.defaults.env.PATH = saved
    assert(ok, err)
end

local function dev(root, home, args, cwd, extra)
    local env = {
        HOME = home,
        XDG_STATE_HOME = home .. "/state",
        JJ_USER = "t",
        JJ_EMAIL = "t@example.com",
        PATH = passing_ci_path(),
    }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return support.dev(root, args, { env = env, cwd = cwd })
end

local function must(first, second)
    local code = type(first) == "number" and first or second
    assert(code == 0, tostring(first))
end

local function outcome_args(args, ready)
    if not ready then
        args[#args + 1] = "--done-when"
        args[#args + 1] = "a"
        return args
    end
    for _, outcome in ipairs(support.READY_OUTCOMES) do
        args[#args + 1] = "--done-when"
        args[#args + 1] = (outcome.name:gsub("%(check: .*%)$", board.JUDGEMENT))
    end
    return args
end

local function card_with(root, home, rows, ready)
    -- Start an empty board without the turn card
    must(dev(root, home, { "board", "init" }))
    support.drop_turn_card(support.board_file(home, "mine"))

    -- Add a one-Pomodoro card
    local out = dev(
        root,
        home,
        outcome_args({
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
        }, ready)
    )
    local id = assert(out:match("added (%x+)"), out)

    -- Give the card its checks rows
    local args = { "board", "checks", id }
    for _, row in ipairs(rows) do
        args[#args + 1] = row
    end
    must(dev(root, home, args))
    return id
end

local function git_root(files)
    -- Make the sandbox and a runner for git commands in it
    local root, home = setup(files)
    local function git(...)
        local argv =
            { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
        must(dev_os.run(argv, { stdout = "null" }))
    end

    -- Commit the whole sandbox as the base
    must(dev_os.run({ "git", "init", "-q", root }, { stdout = "null" }))
    git("add", "-A")
    git("commit", "-q", "-m", "base")

    -- Read the commit the checks run at
    local head = dev_os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    return root, home, head
end

local START_NOTE = "Check started at commit "

local function raw_comments(home)
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    return doc.cards[1].comments or {}
end

local function split_comments(home)
    local started, rest = {}, {}
    for _, comment in ipairs(raw_comments(home)) do
        local into = comment.body:sub(1, #START_NOTE) == START_NOTE and started or rest
        into[#into + 1] = comment
    end
    return started, rest
end

local function all_comments(home)
    local _, rest = split_comments(home)
    return rest
end

local function start_notes(home)
    local started = split_comments(home)
    return started
end

local function comments(home)
    local kept = {}
    for _, comment in ipairs(all_comments(home)) do
        if not comment.body:find(" mode=" .. check.Mode.PARTIAL .. " ", 1, true) then
            kept[#kept + 1] = comment
        end
    end
    return kept
end

local function expected_head(commit, change, mode, commands)
    return string.format(
        "dev-check: commit=%s change=%s mode=%s rows=%d sum=%s",
        commit,
        change,
        mode,
        #commands,
        check.fingerprint(commands)
    )
end

testing.test("a row is split into words and a shell character is refused", function()
    -- Split a row into words
    testing.eq(check.argv("dev --remote  lint"), { "dev", "--remote", "lint" })

    -- Refuse every row that only a shell reads
    for _, row in ipairs({
        "a; b",
        "a | b",
        "a && b",
        "echo $(x)",
        "echo `x`",
        "a > f",
        "a 'b'",
        "a\nb",
    }) do
        local argv, why = check.argv(row)
        testing.eq(argv, nil, row)
        testing.ok(why:find("only a shell reads", 1, true), why)
    end

    -- Refuse a blank row
    testing.eq(check.argv("  "), nil)
end)

testing.test("checks refuses a row with a shell character", function()
    for _, char in ipairs({
        "|",
        "&",
        ";",
        "<",
        ">",
        "(",
        ")",
        "$",
        "`",
        "\\",
        '"',
        "'",
        "*",
        "?",
        "!",
        "\n",
    }) do
        local row = "rg a" .. char .. "b"
        testing.ok(check.refusal(row):find("only a shell reads", 1, true), row)
        testing.eq(check.argv(row), nil, row)
    end
    testing.eq(check.refusal("! rg -q a b"), nil)
    testing.eq(check.argv("! rg -q a b"), { "rg", "-q", "a", "b" })
    testing.ok(check.refusal("! rg a|b"), "a negated row keeps the refusal")
end)

testing.test("checks refuses a dotted first word", function()
    local why = check.refusal("dev.--remote.lint")
    testing.ok(why:find("dev.--remote.lint", 1, true), why)
    testing.ok(check.refusal("! dev.--remote.lint"))
    testing.eq(check.argv("dev.--remote.lint"), nil)
    testing.eq(check.refusal("tests/a.b.sh x"), nil)
    testing.eq(check.refusal("rg a.b.c file"), nil)
    testing.eq(check.refusal("dev --remote lint"), nil)
end)

testing.test("checks refuses a bare test name", function()
    local why = check.refusal("dev --remote test parse")
    testing.ok(why:find("dev --remote test -- parse", 1, true), why)
    testing.ok(check.refusal("! dev --remote test parse"))
    testing.ok(check.refusal("dev test --remote parse"))
    testing.eq(check.refusal("dev --remote lint -v"), nil)
    testing.eq(check.refusal("dev --remote lint -vvv"), nil)
    testing.eq(check.refusal("dev --remote lint --verbose"), nil)
    testing.eq(check.refusal("dev --remote lint -C sub"), nil)
    testing.ok(check.refusal("dev -C sub --remote test parse"))
    testing.ok(check.refusal("dev test parse --remote"))
    testing.eq(check.refusal("dev test parse"), nil)
    testing.eq(check.refusal("dev --remote test"), nil)
    testing.eq(check.refusal("dev --remote test -- parse"), nil)
    testing.eq(check.refusal("dev --remote lint"), nil)
    testing.eq(check.refusal("rg -q parse tests/lua/a_test.lua"), nil)
end)

testing.test("a negated row passes on no match, fails on a match and fails as an error", function()
    -- Make a directory with one file that matches and one that does not
    local root = support.tempdir()
    assert(fs.write(root .. "/hit.txt", "needle\n"))
    assert(fs.write(root .. "/miss.txt", "hay\n"))
    local function ran(row)
        local argv = assert(check.argv(row))
        return check.run({ root = root, run = row, argv = argv, seconds = 30 })
    end

    -- Pass a negated row when nothing matches
    local row = ran("! grep -q needle miss.txt")
    testing.eq(row.result, "pass")
    testing.eq(row.code, 1)

    -- Fail it when something matches
    row = ran("! grep -q needle hit.txt")
    testing.eq(row.result, "fail")
    testing.ok(row.tail:find("A match was found.", 1, true), row.tail)

    -- Fail it as an error when the file is absent
    row = ran("! grep -q needle absent.txt")
    testing.eq(row.result, "fail")
    testing.eq(row.code, 2)
    testing.ok(row.tail:find("is an error", 1, true), row.tail)

    -- Drop the bang from the argv and refuse it anywhere but first
    testing.eq(check.argv("! grep -q needle miss.txt"), { "grep", "-q", "needle", "miss.txt" })
    for _, bad in ipairs({ "grep ! needle miss.txt", "! grep -q ! miss.txt", "!grep x y" }) do
        local argv, why = check.argv(bad)
        testing.eq(argv, nil, bad)
        testing.ok(why:find("only a shell reads", 1, true), why)
    end
    testing.eq(check.argv("!"), nil)
end)

testing.test("a row naming a command off PATH is unrunnable", function()
    local root = support.tempdir()
    local why = check.unrunnable("no-such-tool-xyz --flag", root)
    testing.ok(why:find("not on PATH", 1, true), why)
    testing.ok(check.unrunnable("! no-such-tool-xyz", root))
    testing.eq(check.unrunnable("true", root), nil)
end)

testing.test("an rg row with a word that is no path is unrunnable", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/a.txt", "x\n"))
    local why = check.unrunnable("rg -n two words a.txt", root)
    testing.ok(why:find('"words"', 1, true), why)
    testing.eq(check.unrunnable("rg -n word a.txt", root), nil)
    testing.eq(check.unrunnable("! rg -n word a.txt", root), nil)
    testing.eq(check.unrunnable("rg -g a.txt word a.txt", root), nil)
    testing.eq(check.unrunnable("rg -e word a.txt", root), nil)
    testing.eq(check.unrunnable("rg -n -- word a.txt", root), nil)
    testing.eq(check.unrunnable("rg --color never word a.txt", root), nil)
    testing.ok(check.unrunnable("rg -- word missing.txt", root))
    testing.ok(check.unrunnable("rg word missing.txt", root))
end)

testing.test("a row holding a glob character is refused with a reason naming rg -g", function()
    local root = support.tempdir()
    local star = check.refusal("rg -n word src/*.lua")
    testing.ok(star:find("rg -g", 1, true), star)
    local brace = check.unrunnable("rg -n word src/{a,b}.lua", root)
    testing.ok(brace:find("rg -g", 1, true), brace)
    local plain = check.unrunnable("rg -n word missing.txt", root)
    testing.ok(not plain:find("rg -g", 1, true), plain)
end)

testing.test("a row whose rg exits 2 is an error with rg's stderr", function()
    -- Make an empty directory
    local root = support.tempdir()

    -- Run an rg row on a file that is absent
    local row = check.run({
        root = root,
        run = "rg word absent.txt",
        argv = { "rg", "word", "absent.txt" },
        seconds = 30,
    })

    -- Check the row is an error carrying rg's stderr
    testing.eq(row.result, "error")
    testing.eq(row.code, 2)
    testing.ok(row.tail:find("absent.txt", 1, true), row.tail)
end)

testing.test("board check prints the row error and rg's stderr for an rg exit 2", function()
    -- Give a card an rg row with a bad pattern
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = card_with(root, home, { "rg [ a.txt" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })

    -- Check the run failed with the row error, rg's stderr and an error record
    testing.ok(code ~= 0, out)
    testing.ok(out:find("rg exited 2", 1, true), out)
    testing.ok(out:find("regex parse error", 1, true), out)
    testing.eq(check.parse(comments(home)[1].body).rows[1].result, "error")
end)

testing.test("board checks refuses an unrunnable row and keeps the old rows", function()
    -- Give a card one runnable row
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = card_with(root, home, { "true" })

    -- Refuse a row naming a command off PATH
    local out, code = dev(root, home, { "board", "checks", id, "no-such-tool-xyz" })
    testing.ok(code ~= 0, out)
    testing.ok(out:find("not on PATH", 1, true), out)

    -- Refuse an rg row with a word that is no path
    out, code = dev(root, home, { "board", "checks", id, "rg two words a.txt" })
    testing.ok(code ~= 0, out)
    testing.ok(out:find('"words"', 1, true), out)
end)

testing.test("a dev test row naming a missing suite is unrunnable", function()
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/tests/lua", { parents = true }))
    assert(fs.write(root .. "/tests/lua/a_test.lua", "x\n"))
    local why = check.unrunnable("dev --remote test -- tests/lua/b_test.lua", root)
    testing.ok(why:find('"tests/lua/b_test.lua"', 1, true), why)
    testing.ok(why:find("names no suite in the workspace", 1, true), why)
    testing.ok(check.unrunnable("dev test -- tests/lua/a_test.lua tests/nope", root))
    testing.ok(check.unrunnable("! dev --local test -- ./missing/", root))
    testing.eq(check.unrunnable("dev --remote test -- tests/lua/a_test.lua", root), nil)
    testing.eq(check.unrunnable("dev --remote test -- ./tests/lua/", root), nil)
    testing.eq(check.unrunnable("dev --remote test", root), nil)
    testing.eq(check.unrunnable("dev --remote lint -- missing", root), nil)
end)

testing.test("a dev test row naming a bare test name is runnable", function()
    local root = support.tempdir()
    local row = "dev --remote test -- ui_layout_should_equal_the_love2d_golden"
    testing.eq(check.unrunnable(row, root), nil)
end)

testing.test("a dev test row naming a missing path is still refused", function()
    local root = support.tempdir()
    local why = check.unrunnable("dev --remote test -- tests/lua/x_test.lua", root)
    testing.ok(why:find('"tests/lua/x_test.lua"', 1, true), why)
end)

local function ready_candidate(root, home, row)
    must(dev(root, home, { "board", "init" }))
    support.drop_turn_card(support.board_file(home, "mine"))
    local out = dev(root, home, {
        "board",
        "add",
        "Card",
        "--description",
        support.READY_DESCRIPTION,
        "--size",
        "2",
        "--done-when",
        "a (reviewer judgement)",
        "--done-when",
        "b (reviewer judgement)",
        "--done-when",
        "c (reviewer judgement)",
        "--checks",
        row,
    })
    return assert(out:match("added (%x+)"), out)
end

testing.test("move ready refuses a card whose rg row names a missing path", function()
    -- Make a Ready candidate whose rg row names a file
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = ready_candidate(root, home, "rg -n x a.txt")

    -- Delete that file
    assert(fs.remove(root .. "/a.txt"))

    -- Try to move the card to Ready
    local out, code = dev(root, home, { "board", "move", id, "ready" })

    -- Check the move was refused and names the missing path
    testing.eq(code, 1, out)
    testing.ok(out:find("has a checks row that cannot run and cannot enter Ready.", 1, true), out)
    testing.ok(out:find('gives rg the word "a.txt"', 1, true), out)
end)

testing.test("move ready refuses a card whose dev test row names a missing suite", function()
    -- Make a Ready candidate whose dev test row names a suite
    local root, home = git_root({ ["tests/a_test.lua"] = "x\n" })
    local id = ready_candidate(root, home, "dev --remote test -- tests/a_test.lua")

    -- Delete that suite
    assert(fs.remove(root .. "/tests/a_test.lua"))

    -- Try to move the card to Ready
    local out, code = dev(root, home, { "board", "move", id, "ready" })

    -- Check the move was refused and names the missing suite
    testing.eq(code, 1, out)
    testing.ok(out:find("has a checks row that cannot run and cannot enter Ready.", 1, true), out)
    testing.ok(out:find("names no suite in the workspace", 1, true), out)
end)

testing.test("the reserved prefix is found whatever its case and leading space", function()
    testing.ok(board.reserved("dev-check: commit=x"))
    testing.ok(board.reserved("  DEV-CHECK: x"))
    testing.eq(board.reserved("Tests pass, dev-check: fine"), false)
end)

local BARE_CONFIG = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "[board.lint]",
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

testing.test("check refuses a card with no bare row before it runs any row", function()
    -- Give a card rows when the config demands a bare one
    local root, home =
        git_root({ [".dev/config.toml"] = BARE_CONFIG, ["tests/a_test.lua"] = "x\n" })
    local id = card_with(root, home, { "true", "dev --remote test -- tests/a_test.lua" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })

    -- Check it was refused before any row ran
    testing.eq(code, 1, out)
    testing.ok(
        out:find("lacks the bare row dev --remote test and cannot be checked.", 1, true),
        out
    )
    testing.ok(not out:find("1 pass", 1, true), out)
    testing.eq(#comments(home), 0)
end)

testing.test("check refuses a bare_rows that is not a list of commands", function()
    -- Give a card a row when the config sets bare_rows to a string
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "[board.lint]",
        'bare_rows = "x"',
        "",
    }, "\n")
    local root, home = git_root({ [".dev/config.toml"] = config })
    local id = card_with(root, home, { "true" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })

    -- Check the setting was refused
    testing.eq(code, 1, out)
    testing.ok(out:find("`bare_rows` setting of `[board.lint]` must be a list", 1, true), out)
end)

testing.test("check records each row and the commit, and the run is clean in git", function()
    -- Give a card one passing and one failing row
    local root, home, head = git_root()
    local id = card_with(root, home, { "true", "false" })

    -- Check the card and read what it printed
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)
    testing.ok(out:find("1 pass - true", 1, true) and out:find("2 fail - false", 1, true), out)
    testing.ok(out:find("recorded on " .. id .. " at commit " .. head:sub(1, 12), 1, true), out)

    -- Check the recorded comment
    local body = comments(home)[1].body
    testing.eq(
        body,
        table.concat({
            expected_head(head, "-", "run", { "true", "false" }),
            "1 pass -",
            "2 fail -",
        }, "\n")
    )
    testing.eq(comments(home)[1].kind, "status")

    -- Fix the rows and check again
    must(dev(root, home, { "board", "checks", id, "true" }))
    out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)
    testing.eq(#comments(home), 2)
end)

testing.test("check records the ci run id each row printed", function()
    -- Give a card two rows that print ci run ids
    local root, home, head = git_root()
    local id = card_with(root, home, { "echo run 8cb600", "echo run 1f2e3d" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)
    testing.ok(out:find("1 pass 8cb600 echo run 8cb600", 1, true), out)
    testing.ok(out:find("2 pass 1f2e3d echo run 1f2e3d", 1, true), out)

    -- Check the record keeps each run id
    local record = check.parse(comments(home)[1].body)
    testing.eq(record.commit, head)
    testing.eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "1f2e3d" },
    })
end)

testing.test("check records each passed row as a partial record before the next row", function()
    -- Make a repo to hold the card
    local root, home, head = git_root()

    -- Give a card two passing rows and a failing one
    local rows = { "true", "echo run 8cb600", "false" }
    local id = card_with(root, home, rows)

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check a partial record followed each pass and the run record closed the list
    local held = all_comments(home)
    testing.eq(#held, 3)
    testing.eq(held[1].body, expected_head(head, "-", "partial", { rows[1] }) .. "\n1 pass -")
    testing.eq(
        held[2].body,
        table.concat({
            expected_head(head, "-", "partial", { rows[1], rows[2] }),
            "1 pass -",
            "2 pass 8cb600",
        }, "\n")
    )
    testing.eq(
        held[3].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass -",
            "2 pass 8cb600",
            "3 fail -",
        }, "\n")
    )
end)

testing.test("a rerun at the same commit skips passed rows and names them", function()
    -- Give a card two ci rows and a row behind a gate
    local root, home, head = git_root()
    local rows = { "echo run 8cb600", "echo run 1f2e3d", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Rerun with the gate open
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Row 1 of 3 passed in ci run 8cb600 at this commit", 1, true), out)
    testing.ok(out:find("Row 2 of 3 passed in ci run 1f2e3d at this commit", 1, true), out)
    testing.ok(not out:find("running 1 of 3", 1, true), out)
    testing.ok(not out:find("running 2 of 3", 1, true), out)
    testing.ok(out:find("running 3 of 3", 1, true), out)

    -- Check the record keeps the earlier run ids
    local held = comments(home)
    testing.eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass 8cb600",
            "2 pass 1f2e3d",
            "3 pass -",
        }, "\n")
    )
end)

testing.test("a rerun at a new commit runs every row", function()
    -- Give a card two ci rows and a row behind a gate
    local root, home = git_root()
    local rows = { "echo run 8cb600", "echo run 1f2e3d", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Move the head with an empty commit
    must(dev_os.run({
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

    -- Rerun with the gate open and check every row ran again
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    testing.eq(code, 0, out)
    testing.ok(out:find("running 1 of 3", 1, true), out)
    testing.ok(out:find("running 2 of 3", 1, true), out)
    testing.ok(out:find("running 3 of 3", 1, true), out)
    testing.ok(not out:find("so it is skipped", 1, true), out)
end)

testing.test("a rerun skips no row once the card's rows changed", function()
    -- Give a card a passing and a failing row
    local root, home = git_root()
    local id = card_with(root, home, { "true", "false" })

    -- Fail the first run
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Replace the rows
    must(dev(root, home, { "board", "checks", id, "echo run 8cb600", "true" }))

    -- Rerun and check no row was skipped
    local out
    out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)
    testing.ok(not out:find("so it is skipped", 1, true), out)
end)

testing.test("resume keeps rows of one shared ci run all or none", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "true", "dev --remote lint", "dev --remote test" }
    local partial = {
        body = check.record(state, {
            { run = commands[1], run_id = "-", result = "pass" },
            { run = commands[2], run_id = "8cb600", result = "pass" },
        }, check.Mode.PARTIAL),
    }
    testing.eq(#check.resume({ partial }, state.commit, commands, {}), 2)
    testing.eq(#check.resume({ partial }, state.commit, commands, { 2, 3 }), 1)
    testing.eq(#check.resume({ partial }, string.rep("b", 40), commands, {}), 0)
end)

testing.test("resume keeps a passed row after a failed one", function()
    -- Record a failed row ahead of two passed rows
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "false", "true", "echo run 8cb600" }
    local run = {
        body = check.record(state, {
            { run = commands[1], run_id = "-", result = "fail" },
            { run = commands[2], run_id = "-", result = "pass" },
            { run = commands[3], run_id = "8cb600", result = "pass" },
        }, check.Mode.RUN),
    }

    -- Resume from that record
    local kept = check.resume({ run }, state.commit, commands, {})

    -- Check only the failed row is dropped
    testing.eq(kept[1], nil)
    testing.eq(kept[2].result, "pass")
    testing.eq(kept[3].run_id, "8cb600")
end)

testing.test("resume drops every passed row of a run that did not end passed", function()
    -- Record two rows on a run and one row on another
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "echo run 8cb600", "echo run 8cb600 again", "echo run 9dd700" }
    local run = {
        body = check.record(state, {
            { run = commands[1], run_id = "8cb600", result = "pass" },
            { run = commands[2], run_id = "8cb600", result = "pass" },
            { run = commands[3], run_id = "9dd700", result = "pass" },
        }, check.Mode.RUN),
    }

    -- Resume asking whether each run passed
    local asked = {}
    local kept = check.resume({ run }, state.commit, commands, {}, function(run_id)
        asked[#asked + 1] = run_id
        return run_id == "9dd700"
    end)

    -- Check the failed run's rows are dropped and each run was asked once
    testing.eq(kept[1], nil)
    testing.eq(kept[2], nil)
    testing.eq(kept[3].run_id, "9dd700")
    testing.eq(asked, { "8cb600", "9dd700" })
end)

testing.test("resume trusts a passed row that holds a ci run when no check is given", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "echo run 8cb600" }
    local run = {
        body = check.record(
            state,
            { { run = commands[1], run_id = "8cb600", result = "pass" } },
            check.Mode.RUN
        ),
    }
    local kept = check.resume({ run }, state.commit, commands, {})
    testing.eq(kept[1].run_id, "8cb600")
    testing.eq(kept[1].result, "pass")
end)

testing.test("resume keeps a passed row that holds no ci run without asking", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "true" }
    local run = {
        body = check.record(
            state,
            { { run = commands[1], run_id = "-", result = "pass" } },
            check.Mode.RUN
        ),
    }
    local kept = check.resume({ run }, state.commit, commands, {}, function()
        error("asked about a row with no run")
    end)
    testing.eq(kept[1].result, "pass")
end)

testing.test("resume keeps a row past an unrun row", function()
    -- Record a partial run with an unrun row between two passed rows
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "true", "false", "echo run 8cb600" }
    local partial = {
        body = check.record(state, {
            { run = commands[1], run_id = "-", result = "pass" },
            check.not_run(commands[2]),
            { run = commands[3], run_id = "8cb600", result = "pass" },
        }, check.Mode.PARTIAL),
    }

    -- Resume from that record
    local kept = check.resume({ partial }, state.commit, commands, {})

    -- Check both passed rows are kept and the unrun row is not
    testing.eq(kept[1].result, "pass")
    testing.eq(kept[2], nil)
    testing.eq(kept[3].run_id, "8cb600")
end)

testing.test("a partial record marks unrun rows as not run", function()
    -- Give a card a row that fails between two that pass
    local root, home, head = git_root()
    local rows = { "true", "false", "echo run 8cb600", "false" }
    local id = card_with(root, home, rows)

    -- Check the card
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Check the second record marks the failed row as not run
    local held = all_comments(home)
    testing.eq(#held, 3)
    testing.eq(
        held[2].body,
        table.concat({
            expected_head(head, "-", "partial", { rows[1], rows[2], rows[3] }),
            "1 pass -",
            "2 not-run -",
            "3 pass 8cb600",
        }, "\n")
    )
end)

testing.test("a cut-off rerun keeps a kept row beyond the leading run", function()
    -- Give a card a gated row and a failing row among its passing rows
    local root, home, head = git_root()
    local rows = { "true", "printenv GATE_OPEN", "echo run 8cb600", "false", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)
    local before = #all_comments(home)

    -- Rerun with the gate open and fail on the other row
    _, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    testing.eq(code, 1)

    -- Check the new partial record keeps the row beyond the failure
    local held = all_comments(home)
    testing.eq(
        held[before + 1].body,
        table.concat({
            expected_head(head, "-", "partial", rows),
            "1 pass -",
            "2 pass -",
            "3 pass 8cb600",
            "4 not-run -",
            "5 pass 1f2e3d",
        }, "\n")
    )
end)

testing.test("a partial is not rewritten when no new row passed", function()
    -- Give a card five rows with two failures
    local root, home = git_root()
    local rows = { "true", "false", "echo run 8cb600", "false", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)
    local before = #all_comments(home)

    -- Fail the same run again
    _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Check only the run record was added
    local held = all_comments(home)
    testing.eq(#held, before + 1)
    testing.ok(not held[#held].body:find(" mode=partial ", 1, true), held[#held].body)
end)

testing.test("resume drops shared rows unless all passed", function()
    -- Build a record from a list of results over two shared rows
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "true", "dev --remote lint", "dev --remote test", "true" }
    local function newest(results)
        local rows = {}
        for i, result in ipairs(results) do
            rows[i] = { run = commands[i], run_id = i == 1 and "-" or "8cb600", result = result }
        end
        return { body = check.record(state, rows, check.Mode.RUN) }
    end

    -- Drop both shared rows when one of them failed
    local failed = check.resume(
        { newest({ "pass", "pass", "fail", "pass" }) },
        state.commit,
        commands,
        { 2, 3 }
    )
    testing.eq(failed[1].result, "pass")
    testing.eq(failed[2], nil)
    testing.eq(failed[3], nil)
    testing.eq(failed[4].result, "pass")

    -- Keep both shared rows when an unshared row failed
    local whole = check.resume(
        { newest({ "fail", "pass", "pass", "pass" }) },
        state.commit,
        commands,
        { 2, 3 }
    )
    testing.eq(whole[1], nil)
    testing.eq(whole[2].result, "pass")
    testing.eq(whole[3].result, "pass")
end)

testing.test("a rerun skips every passed row not only leading ones", function()
    -- Give a card a gated row ahead of two ci rows
    local root, home, head = git_root()
    local rows = { "printenv GATE_OPEN", "echo run 8cb600", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1)

    -- Rerun with the gate open
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    testing.eq(code, 0, out)
    testing.ok(out:find("Row 2 of 3 passed in ci run 8cb600 at this commit", 1, true), out)
    testing.ok(out:find("Row 3 of 3 passed in ci run 1f2e3d at this commit", 1, true), out)
    testing.ok(out:find("running 1 of 3", 1, true), out)
    testing.ok(not out:find("running 2 of 3", 1, true), out)
    testing.ok(not out:find("running 3 of 3", 1, true), out)

    -- Check the record keeps the earlier run ids
    local held = comments(home)
    testing.eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass -",
            "2 pass 8cb600",
            "3 pass 1f2e3d",
        }, "\n")
    )
end)

testing.test("record keeps the suites of a narrowed row", function()
    -- Record one row that ran a narrowed list of suites
    local state = { commit = string.rep("a", 40), change = "-" }
    local narrowed = { "a_test.lua", "b_test.lua" }
    local body = check.record(state, {
        { run = "dev --remote test", run_id = "8cb600", result = "pass", ran = narrowed },
        { run = "dev --remote lint", run_id = "8cb600", result = "pass" },
    }, check.Mode.RUN)

    -- Check the body names the suites
    testing.ok(body:find("1 pass 8cb600 ran=a_test.lua,b_test.lua", 1, true), body)

    -- Check parsing gives the suites back to that row only
    local record = check.parse(body)
    testing.eq(record.rows[1].ran, narrowed)
    testing.eq(record.rows[2].ran, nil)
end)

testing.test("a partial record never lets a card land or blocks a carry", function()
    -- Record a partial run of the first row
    local state = { commit = string.rep("a", 40), change = "chg" }
    local rows = { "true", "false" }
    local first = { run = rows[1], run_id = "-", result = check.Result.PASS }
    local partial = { body = check.record(state, { first }, check.Mode.PARTIAL) }

    -- Check the partial record gives the land check no run to stand on
    testing.ok(land.checks_problem({ partial }, state, rows):find("No run", 1, true))
    local done = { body = check.record(state, { first, first }, check.Mode.RUN) }
    testing.eq(land.checks_problem({ done, partial }, state, { "true", "true" }), nil)

    -- Check the carry runs again for the partial record alone and not once a run follows it
    local opts = { root = "/nonexistent", comments = { partial }, state = state, rows = rows }
    testing.ok(select("#", land.carry(opts)) > 1)
    opts.comments = { partial, done }
    testing.eq(select("#", land.carry(opts)), 1)
end)

testing.test("a 147 row check record stays under the pomb comment cap", function()
    -- Name the cap and the short record size
    local COMMENT_CAP_BYTES = 5000
    local SHORT_RECORD_BYTES = 3000

    -- Fill 147 failing rows with long commands and reasons
    local state = { commit = string.rep("a", 40), change = string.rep("k", 32) }
    local rows, commands = {}, {}
    for i = 1, 147 do
        commands[i] = "rg -n " .. string.rep("x", 250) .. i
        rows[i] = {
            result = "fail",
            run_id = "-",
            run = commands[i],
            reason = string.rep("a long reason ", 30),
        }
    end

    -- Check the record fits the cap and parses back whole
    local body = check.record(state, rows, false)
    testing.ok(#body < COMMENT_CAP_BYTES, #body)
    local record = check.parse(body)
    testing.eq(#record.rows, 147)
    testing.eq(record.sum, check.fingerprint(commands))

    -- Check passing rows with run ids and no reasons make a short record
    for i = 1, 147 do
        rows[i].reason = nil
        rows[i].run_id = "007201"
        rows[i].result = "pass"
    end
    testing.ok(#check.record(state, rows, false) < SHORT_RECORD_BYTES)
end)

testing.test("show names each check row command", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)

    -- Show the card and check the row names its command
    out, code = dev(root, home, { "board", "show", id })
    testing.eq(code, 0, out)
    testing.ok(out:find("2 pass 8cb600 echo run 8cb600", 1, true), out)

    -- Change the second row and check the stale record drops the command
    must(dev(root, home, { "board", "checks", id, "true", "echo run 8cb601" }))
    out, code = dev(root, home, { "board", "show", id })
    testing.eq(code, 0, out)
    testing.ok(out:find("2 pass 8cb600", 1, true), out)
    testing.eq(out:find("2 pass 8cb600 echo", 1, true), nil, out)
end)

testing.test("show lists a short check record", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)

    -- Show the card and check the record is listed in short form
    out, code = dev(root, home, { "board", "show", id })
    testing.eq(code, 0, out)
    testing.ok(out:find("rows=2 sum=", 1, true), out)
    testing.ok(out:find("2 pass 8cb600", 1, true), out)
end)

testing.test("check prints each row ci run id before the row finishes", function()
    -- Give a card two rows that print ci run ids
    local root, home = git_root()
    local id = card_with(root, home, { "echo run 8cb600", "echo run 1f2e3d" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)

    -- Find where each run id line sits in the output
    local first = out:find("row 1 run 8cb600", 1, true)
    local second = out:find("row 2 run 1f2e3d", 1, true)
    testing.ok(first and second, out)

    -- Check each run id came before its result line
    testing.ok(first < out:find("1 pass 8cb600", 1, true), out)
    testing.ok(second < out:find("2 pass 1f2e3d", 1, true), out)
end)

testing.test("check.run hands each ci run id to on_run_id before the row ends", function()
    -- Make a directory and a list of the run ids seen
    local dir = support.tempdir()
    local seen = {}
    local row

    -- Run a row that waits until its first run id was handed over
    with_passing_ci(function()
        row = check.run({
            root = dir,
            run = "row",
            argv = {
                "sh",
                "-c",
                "echo run 8cb600; echo run ffffff; while [ ! -e seen ]; do sleep 0.1; done",
            },
            seconds = 30,
            on_run_id = function(run_id)
                seen[#seen + 1] = run_id
                assert(fs.write(dir .. "/seen", "x"))
            end,
        })
    end)

    -- Check the row passed with only the first run id seen
    testing.eq(row.result, "pass")
    testing.eq(seen, { "8cb600" })
    testing.eq(row.run_id, "8cb600")
end)

testing.test("check.reads.the.failing.case.names", function()
    -- Build a script that prints a failing suite and its cases twice over
    local script = table.concat({
        "echo '> tests/lua/a_test.lua'",
        "echo 'ok - fine'",
        "echo 'not ok - first case'",
        "echo '    detail'",
        "echo 'not ok - second case'",
        "echo 'FAIL tests/lua/a_test.lua'",
        "echo '> tests/lua/b_test.lua'",
        "echo 'FAIL tests/lua/b_test.lua'",
        "exit 1",
    }, "; ")

    -- Run it as a row
    local row = check.run({
        root = support.tempdir(),
        run = "row",
        argv = { "sh", "-c", script },
        seconds = 30,
    })

    -- Check the row reads off the failed suites and case names
    testing.eq(row.failed, { "tests/lua/a_test.lua", "tests/lua/b_test.lua" })
    testing.eq(row.cases, { "first case", "second case", "tests/lua/b_test.lua" })
end)

testing.test("check records why a row failed without a run", function()
    -- Give a card a row that cannot start a run
    local root, home, head = git_root()
    local id = card_with(root, home, { "ls dev-board-check-missing-path", "false" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the record names the reason and no run id
    local record = check.parse(comments(home)[1].body)
    testing.eq(record.commit, head)
    testing.ok(record.rows[1].reason:find("dev-board-check-missing-path", 1, true), out)
    testing.eq(record.rows[1].run_id, "-")
    testing.eq(record.rows[2].reason, nil)
end)

local REFUSED_STUB = table.concat({
    "echo 'error: the hub is draining since 1m ago by agent:ops: protocol 67 deploy; running jobs finish and nothing new starts until `ci fleet drain off`' >&2",
    "exit 1",
}, "\n")
local TARGET_STUB = table.concat({
    "echo 'error: Target linux is draining since 1m ago by agent:ops. Running jobs finish and nothing new starts on it until `ci fleet drain off linux`.' >&2",
    "exit 1",
}, "\n")
local FAILED_STUB = table.concat({
    "echo 'error: Failed to run the pipeline' >&2",
    "exit 1",
}, "\n")
local REFUSAL =
    "the hub is draining since 1m ago by agent:ops: protocol 67 deploy; running jobs finish and nothing new starts until `ci fleet drain off`"

testing.test("check records no row for a run the hub refused", function()
    -- Give a card a row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "true", "sh stub-ci.sh", "false" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check no record was written
    testing.eq(comments(home)[1], nil)
end)

testing.test("check prints the refusal reason of a refused run and exits 1", function()
    -- Give a card a row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the output carries the hub's reason and no pass
    testing.ok(out:find("The ci hub refused row 1 (sh stub-ci.sh).", 1, true), out)
    testing.ok(out:find("The hub said: " .. REFUSAL, 1, true), out)
    testing.eq(out:find("passed", 1, true), nil, out)
end)

testing.test("check records no row for a run a draining target refused", function()
    -- Give a card a row that calls a ci stub whose target is draining
    local root, home = git_root({ ["stub-ci.sh"] = TARGET_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check no record was written
    testing.eq(comments(home)[1], nil)
end)

testing.test("check records no row for a negated run the hub refused", function()
    -- Give a card a negated row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "! sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check no record was written
    testing.eq(comments(home)[1], nil)
end)

testing.test("check run fails a negated row the hub refused", function()
    -- Make a sandbox holding a ci stub the hub refuses
    local root = setup({ ["stub-ci.sh"] = REFUSED_STUB })

    -- Run a negated row on the stub
    local row = check.run({
        root = root,
        run = "! sh stub-ci.sh",
        argv = { "sh", "stub-ci.sh" },
        seconds = 60,
    })

    -- Check the row failed with the refusal
    testing.eq(row.result, "fail")
    testing.eq(row.refused, REFUSAL)
end)

testing.test("check tells a refused run from a failed one", function()
    -- Give a card a row that calls a ci stub which fails
    local root, home = git_root({ ["stub-ci.sh"] = FAILED_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card and see the hub is not blamed
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)
    testing.eq(out:find("The ci hub refused", 1, true), nil, out)

    -- Check the record names the failure
    local record = check.parse(comments(home)[1].body)
    testing.eq(record.rows[1].result, "fail")
    testing.eq(record.rows[1].reason, "error: Failed to run the pipeline")
end)

local CAP_LINE =
    "The drain did not lift within 60 minutes. The hub is draining since 1h ago by agent:ops: protocol 67 deploy."
local CAP_STUB = table.concat({
    "echo 'error: " .. CAP_LINE .. "' >&2",
    "exit 12",
}, "\n")
local EXIT_12_STUB = table.concat({
    "echo 'error: something else' >&2",
    "exit 12",
}, "\n")
local RUN_THEN_12_STUB = table.concat({
    "echo 'run 8cb600'",
    "echo 'error: late' >&2",
    "exit 12",
}, "\n")

testing.test("a row that exits 12 with no run id is refused", function()
    -- Give a card a row that calls a ci stub exiting 12 with no run id
    local root, home = git_root({ ["stub-ci.sh"] = EXIT_12_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the hub's message is printed and no record was written
    testing.ok(out:find("The ci hub refused row 1 (sh stub-ci.sh).", 1, true), out)
    testing.ok(out:find("The hub said: error: something else", 1, true), out)
    testing.eq(comments(home)[1], nil)
end)

testing.test("a row that exits 12 after its run id is not refused", function()
    -- Make a sandbox holding a ci stub that exits 12 after its run id
    local root = setup({ ["stub-ci.sh"] = RUN_THEN_12_STUB })

    -- Run a row on the stub
    local row = check.run({
        root = root,
        run = "sh stub-ci.sh",
        argv = { "sh", "stub-ci.sh" },
        seconds = 60,
    })

    -- Check the row failed with its run id and no refusal
    testing.eq(row.result, "fail")
    testing.eq(row.refused, nil)
    testing.eq(row.run_id, "8cb600")
end)

testing.test("check prints the drain cap message of a refused run", function()
    -- Give a card a row that calls a ci stub reporting the drain cap
    local root, home = git_root({ ["stub-ci.sh"] = CAP_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the cap message is printed and no record was written
    testing.ok(out:find("The hub said: " .. CAP_LINE, 1, true), out)
    testing.eq(comments(home)[1], nil)
end)

testing.test("check records no reason for a row with a run id", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)

    -- Check the record has no reason line under the row
    local body = comments(home)[1].body
    testing.ok(body:find("\n1 pass 8cb600", 1, true), body)
    testing.eq(check.parse(body).rows[1].reason, nil)
    testing.eq(body:find("\n%s", 1), nil)
end)

testing.test("check parse reads the reason of a row", function()
    -- Record a failed row with a reason ahead of a passed row
    local state = { commit = "abc123", change = "-" }
    local rows = {
        {
            result = "fail",
            run_id = "-",
            run = "dev --remote test",
            reason = "the hub is draining",
        },
        { result = "pass", run_id = "8cb600", run = "dev --remote lint" },
    }
    local body = check.record(state, rows, false)

    -- Check the reason sits indented under its row and parses back
    local reason_lines = table.concat({
        "",
        "1 fail -",
        "  the hub is draining",
        "2 pass",
    }, "\n")
    testing.ok(body:find(reason_lines, 1, true), body)
    testing.eq(check.parse(body).rows, {
        { result = "fail", run_id = "-", reason = "the hub is draining" },
        { result = "pass", run_id = "8cb600" },
    })

    -- Check a second reason line and an orphan reason line are refused
    testing.eq(check.parse((body:gsub("draining\n", "draining\n  again\n"))), nil)
    local head = "dev-check: commit=abc123 change=- mode=run rows=0 sum=ab"
    testing.eq(check.parse(head .. "\n  orphan"), nil)
end)

testing.test("check labels the ci run of a row as repo/check/card", function()
    local root, home = git_root()
    local script = home .. "/print_labels.sh"
    local body = table.concat({
        "#!/bin/sh",
        "printenv DEV_CI_COMMAND",
        "printenv DEV_CI_CARD",
        "",
    }, "\n")
    assert(fs.write(script, body))
    assert(dev_os.run({ "chmod", "755", script }) == 0, "chmod failed")
    local id = card_with(root, home, { "! " .. script })
    local out = dev(root, home, { "board", "check", id })
    testing.ok(out:find("    check\n    " .. id, 1, true), out)
end)

testing.test("check refuses a dirty git tree and records nothing", function()
    -- Give a card a row and dirty the tree with a stray file
    local root, home = git_root()
    local id = card_with(root, home, { "true" })
    assert(fs.write(root .. "/stray", "x"))

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the refusal names the dirty tree and nothing was recorded
    testing.ok(out:find("working copy is dirty", 1, true), out)
    testing.eq(#comments(home), 0)
end)

testing.test("check refuses a tree that changed while the rows ran", function()
    -- Give a card a row that dirties the tree
    local root, home = git_root()
    local id = card_with(root, home, { "touch moved" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the run was not recorded
    testing.ok(
        out:find("NOT recorded", 1, true) and out:find("changed while the checks ran", 1, true),
        out
    )
    testing.eq(#comments(home), 0)
end)

testing.test("check runs a row as a plain command and never through a shell", function()
    -- Give a card a row only a shell could run, written past the checks command
    local root, home = git_root()
    local id = card_with(root, home, { "true" })
    local path = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(path))))
    doc.cards[1].checks = { "touch marker; true" }
    assert(fs.write(path, json.encode(doc)))

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the row was refused, never run and not recorded
    testing.ok(out:find("only a shell reads", 1, true), out)
    testing.eq(fs.exists(root .. "/marker"), false)
    testing.eq(#comments(home), 0)
end)

testing.test("check ends a row at the time limit and records a timeout", function()
    -- Give a card a row that outlasts the limit
    local root, home = git_root()
    local id = card_with(root, home, { "sleep 30" })

    -- Check the card with a one second limit and see the timeout recorded
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "1" })
    testing.eq(code, 1, out)
    testing.eq(comments(home)[1].body:match("\n(.*)$"), "1 timeout -")

    -- Refuse a limit of zero
    out, code = dev(root, home, { "board", "check", id, "--timeout", "0" })
    testing.eq(code, 2, out)
end)

local CONFIG = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
    "[board.check]",
    "seconds = ",
}, "\n")

testing.test("check setting sets the default wait", function()
    -- Give a card a row that outlasts a one second default wait
    local root, home = git_root({ [".dev/config.toml"] = CONFIG .. "1\n" })
    local id = card_with(root, home, { "sleep 3" })

    -- Check the card and see the default wait recorded as a timeout
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)
    testing.eq(comments(home)[1].body:match("\n(.*)$"), "1 timeout -")

    -- Check again with a longer wait of its own
    out, code = dev(root, home, { "board", "check", id, "--timeout", "30" })
    testing.eq(code, 0, out)
end)

testing.test("check setting refuses a bad value", function()
    -- Give a card a row under a valid wait setting
    local root, home = git_root({ [".dev/config.toml"] = CONFIG .. "1\n" })
    local id = card_with(root, home, { "true" })

    -- Refuse each bad value of the setting
    for _, value in ipairs({ "0", "86401", '"60"', "true" }) do
        assert(fs.write(root .. "/.dev/config.toml", CONFIG .. value .. "\n"))
        local out, code = dev(root, home, { "board", "check", id })
        testing.eq(code, 1, out)
        testing.ok(out:find("board.check.seconds", 1, true), out)
    end

    -- Commit the bad setting
    must(dev_os.run({
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "commit",
        "-qam",
        "bad setting",
    }, { stdout = "null" }))

    -- Check with the setting committed and a wait of its own
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "30" })
    testing.eq(code, 0, out)
end)

local MAC_FILE = "tests/lua/mac_test.lua"
local MAC_ROW = "dev --remote test -- " .. MAC_FILE

local function mac_root(setting)
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "",
        "[board.check]",
        setting,
    }, "\n")
    return git_root({ [".dev/config.toml"] = config, [MAC_FILE] = "x\n" })
end

testing.test("NOT_RUN row for a listed mac-only file is recorded and never started", function()
    -- Give a card a mac-only row under a config that lists its file
    local root, home, head = mac_root('mac_only = ["' .. MAC_FILE .. '"]\n')
    local id = card_with(root, home, { "true", MAC_ROW })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 0, out)
    testing.ok(out:find("2 not-run - " .. MAC_ROW, 1, true), out)
    testing.ok(not out:find("row 2 run", 1, true), out)

    -- Check the record marks the row as not run
    local body = comments(home)[1].body
    testing.eq(
        body,
        table.concat({
            expected_head(head, "-", "run", { "true", MAC_ROW }),
            "1 pass -",
            "2 not-run -",
        }, "\n")
    )
end)

testing.test("a mac_only setting that is no list of paths is refused", function()
    -- Give a card a mac-only row under a config that sets a string
    local root, home = mac_root('mac_only = "' .. MAC_FILE .. '"\n')
    local id = card_with(root, home, { MAC_ROW })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    testing.eq(code, 1, out)

    -- Check the setting was refused
    testing.ok(out:find("board.check.mac_only", 1, true), out)
end)

testing.test("not.run.parse reads a not-run row back", function()
    -- Record a passed row and a not-run row
    local commands = { "true", MAC_ROW }
    local state = { commit = "abc123", change = "-" }
    local rows = { { run = "true", result = "pass", run_id = "-" }, check.not_run(MAC_ROW) }

    -- Parse the record
    local record = check.parse(check.record(state, rows, false))

    -- Check the rows, the fingerprint and the printed line
    testing.eq(record.rows, {
        { result = "pass", run_id = "-" },
        { result = "not-run", run_id = "-" },
    })
    testing.eq(record.sum, check.fingerprint(commands))
    testing.eq(check.line(2, rows[2]), "2 not-run - " .. MAC_ROW)
end)

testing.test("summarize counts a not-run row as neither passed nor an error", function()
    local not_run = check.not_run(MAC_ROW)
    local pass = { run = "true", run_id = "-", result = "pass", code = 0, tail = "" }
    local fail = { run = "false", run_id = "-", result = "fail", code = 1, tail = "" }
    local summary = check.summarize({ pass, not_run }, false)
    testing.eq({ summary.passed, summary.not_run, summary.errors, summary.good }, { 1, 1, 0, true })
    testing.eq(check.summarize({ not_run }, false).good, true)
    testing.eq(check.summarize({ pass, not_run, fail }, false).good, false)
    local lint = { run = "dev --remote lint", run_id = "-", result = "pass", code = 0, tail = "" }
    testing.eq(check.summarize({ lint, not_run }, true).good, false)
end)

testing.test("mac_only names a dev test row with a listed file after the double dash", function()
    local listed = { [MAC_FILE] = true }
    testing.eq(check.mac_only({ "dev", "--remote", "test", "--", MAC_FILE }, listed), true)
    testing.eq(
        check.mac_only({ "dev", "--remote", "test", "--", MAC_FILE, MAC_FILE }, listed),
        true
    )
    testing.eq(check.mac_only({ "dev", "--remote", "test", "--", "a", MAC_FILE }, listed), false)
    testing.eq(check.mac_only({ "dev", "--remote", "test" }, listed), false)
    testing.eq(check.mac_only({ "dev", "--remote", "test", "--", "tests/a.lua" }, listed), false)
    testing.eq(check.mac_only({ "dev", "--remote", "lint", "--", MAC_FILE }, listed), false)
    testing.eq(check.mac_only({ "rg", "-n", "x", MAC_FILE }, listed), false)
end)

local function fake_ci(body)
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local script = table.concat({
        "#!/bin/sh",
        body,
        "",
    }, "\n")
    assert(fs.write(bin .. "/ci", script), "write failed")
    must(dev_os.run({ "chmod", "755", bin .. "/ci" }))
    return { PATH = bin .. ":" .. dev_os.getenv("PATH") }
end

local function slow_row(ci_body)
    local slow = table.concat({
        "echo run 8cb600",
        "sleep 30",
        "",
    }, "\n")
    local root, home = git_root({ ["slow.sh"] = slow })
    local id = card_with(root, home, { "sh slow.sh" })
    local env = fake_ci(ci_body)
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "2" }, nil, env)
    testing.eq(code, 1, out)
    return comments(home)[1].body, out
end

testing.test("a timeout row records the state of its ci run", function()
    local body, out = slow_row([[echo '{"status":"running"}']])
    local reason = "The ci run was running at the limit and may still finish."
    testing.ok(body:find("1 timeout 8cb600\n  " .. reason, 1, true), body)
    testing.ok(out:find(reason, 1, true), out)
    testing.ok(not out:find(reason .. ".", 1, true), out)
end)

testing.test("a timeout row says when the ci state is unreadable", function()
    local body = slow_row("exit 1")
    testing.ok(body:find("The ci run state could not be read at the limit.", 1, true), body)
end)

local QUEUED_DOC =
    '{"status":"running","jobs":[{"name":"test","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}]}'
local RUNNING_DOC =
    '{"status":"running","jobs":[{"name":"test","state":"running","exit_code":null,"started_at":1796182084,"elapsed_secs":%d}]}'
local ENDED_DOC =
    '{"status":"passed","jobs":[{"name":"test","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":3}]}'

local FINISHED_AND_QUEUED_DOC =
    '{"status":"running","jobs":[{"name":"lint","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":1},{"name":"test","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}]}'
local FAILED_DOC =
    '{"status":"failed","jobs":[{"name":"test","state":"failed","exit_code":3,"started_at":1796182084,"elapsed_secs":3}]}'

type LimitRowOpts = {
    ---the `ci ps --json` document while the run goes
    doc: string,
    ---the document once the run ended, ENDED_DOC when nil
    ended: string?,
    ---the queue limit, which `check.QUEUE_SECONDS` keeps when nil
    cap: number?,
    ---the watch that ends the run, which is the first one when nil
    ends_on: number?,
}

local function limit_row(opts: LimitRowOpts)
    local root = setup({ ["slow.sh"] = table.concat({ "echo run 8cb600", "sleep 30", "" }, "\n") })
    local dir = support.tempdir()
    local flag, count = dir .. "/ended", dir .. "/watches"
    local env = fake_ci(table.concat({
        'case "$*" in',
        "*--watch*)",
        "    n=$(cat '"
            .. count
            .. "' 2>/dev/null || echo 0); n=$((n + 1)); echo $n > '"
            .. count
            .. "'",
        "    if [ $n -ge "
            .. (opts.ends_on or 1)
            .. " ]; then touch '"
            .. flag
            .. "'; else sleep 5; fi ;;",
        "*--json*) if [ -f '" .. flag .. "' ]; then",
        "echo '" .. (opts.ended or ENDED_DOC) .. "'; else echo '" .. opts.doc .. "'; fi ;;",
        "esac",
    }, "\n"))
    local path, queue = dev_os.getenv("PATH"), check.QUEUE_SECONDS
    dev_os.setenv("PATH", env.PATH)
    check.QUEUE_SECONDS = opts.cap or queue
    local ok, row = pcall(check.run, {
        root = root,
        run = "sh slow.sh",
        argv = { "sh", "slow.sh" },
        seconds = 2,
    })
    dev_os.setenv("PATH", path)
    check.QUEUE_SECONDS = queue
    assert(ok, row)
    return row, tonumber((fs.read(count) or "0"):match("%d+"))
end

testing.test(
    "a row whose run sits queued past the limit records the result once it ends",
    function()
        local row = limit_row({ doc = QUEUED_DOC })
        testing.eq(row.result, "pass")
        testing.eq(row.run_id, "8cb600")
    end
)

testing.test("a row whose job has run under the limit keeps waiting through two watches", function()
    local row, watches = limit_row({ doc = RUNNING_DOC:format(1), ends_on = 2 })
    testing.eq(row.result, "pass")
    testing.eq(watches, 2)
end)

testing.test("a row whose job ran past the limit records a timeout", function()
    local row, watches = limit_row({ doc = RUNNING_DOC:format(5) })
    testing.eq(row.result, "timeout")
    testing.eq(row.reason, "The ci run was running at the limit and may still finish.")
    testing.eq(watches, 0)
end)

testing.test("a row whose job never starts records a timeout naming the queue limit", function()
    local row = limit_row({ doc = QUEUED_DOC, cap = 1 })
    testing.eq(row.result, "timeout")
    testing.eq(
        row.reason,
        "The job of ci run 8cb600 never started in the queue limit of 1 seconds."
    )
end)

testing.test("a row with one job finished and another queued ends at the queue limit", function()
    local row = limit_row({ doc = FINISHED_AND_QUEUED_DOC, cap = 1, ends_on = 99 })
    testing.eq(row.result, "timeout")
    testing.eq(
        row.reason,
        "The job of ci run 8cb600 never started in the queue limit of 1 seconds."
    )
end)

testing.test("a row whose run ends failed while it waited records a fail", function()
    local row = limit_row({ doc = QUEUED_DOC, ended = FAILED_DOC })
    testing.eq(row.result, "fail")
    testing.eq(row.run_id, "8cb600")
end)

local function quick_row(ci_body)
    local root, home = git_root({ ["quick.sh"] = "echo run 8cb600\n" })
    local id = card_with(root, home, { "sh quick.sh" })
    local out, code = dev(root, home, { "board", "check", id }, nil, fake_ci(ci_body))
    return out, code, comments(home)[1].body
end

testing.test("a zero-exit row whose ci run is still running records error", function()
    local out, code, body = quick_row([[echo '{"status":"running"}']])
    testing.eq(code, 1, out)
    testing.ok(body:find("1 error 8cb600", 1, true), body)
    testing.ok(out:find("The ci run 8cb600 was running, not passed.", 1, true), out)
end)

testing.test("a zero-exit row whose ci run passed records pass", function()
    local out, code, body = quick_row([[echo '{"status":"passed"}']])
    testing.eq(code, 0, out)
    testing.ok(body:find("1 pass 8cb600", 1, true), body)
end)

testing.test("a zero-exit row with an unreadable ci state records error naming the run", function()
    local out, code, body = quick_row("exit 1")
    testing.eq(code, 1, out)
    testing.ok(body:find("1 error 8cb600", 1, true), body)
    testing.ok(out:find("The state of ci run 8cb600 could not be read.", 1, true), out)
end)

local PASSED =
    '{"name":"lint","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":100},{"name":"test","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":100}'
local TEST_FAILED =
    '{"name":"lint","state":"passed","exit_code":0},{"name":"test","state":"failed","exit_code":3}'

local function group_run(code)
    return 'echo "$DEV_AGENT $*" >> "$CI_LOG"; [ -n "$DEV_AGENT" ] || exit 9; echo "run 8cb600"; exit '
        .. code
end

local function group_ci(opts, head)
    local status = opts.status or "passed"
    local ps = opts.unreadable and "exit 1"
        or string.format(
            [[echo '{"status":"%s","source":"local@%s","jobs":[%s]}']],
            status,
            opts.source or head:sub(1, 12),
            opts.jobs
        )
    if opts.queued_until_watched then
        local queued =
            '{"name":"%s","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}'
        local jobs = queued:format("lint") .. "," .. queued:format("test")
        local waiting = string.format(
            [[echo '{"status":"running","source":"local@%s","jobs":[%s]}']],
            head:sub(1, 12),
            jobs
        )
        ps = 'if [ -f "$CI_LOG.ended" ]; then ' .. ps .. "; else " .. waiting .. "; fi"
    end
    local script = table.concat({
        'case "$1" in',
        "-C)",
        '    case "$3" in',
        '    ps) echo "watch $4 $5" >> "$CI_LOG"; %s ;;',
        "    *)",
        '        case "$4" in',
        [[        "--list") echo '{"jobs":[{"name":"lint"},{"name":"test"}]}' ;;]],
        "        *) %s ;;",
        "        esac ;;",
        "    esac ;;",
        "ps) %s ;;",
        "logs) %s ;;",
        "esac",
    }, "\n")
    return string.format(
        script,
        opts.watch or "exit 0",
        opts.run or "exit 9",
        ps,
        opts.logs and 'echo "logs $*" >> "$CI_LOG"; ' .. opts.logs or 'echo "output of $4"'
    )
end

type GroupCheckOpts = {
    ---the jobs `ci ps` reports
    jobs: string?,
    ---the run state `ci ps` reports, failed when a job failed and passed otherwise
    status: string?,
    ---whether `ci ps` fails
    unreadable: boolean?,
    ---the shell the fake `ci run` runs
    run: string?,
    ---the card's checks, a lint row and a test row when nil
    rows: { string }?,
    ---the `--timeout` seconds
    timeout: string?,
    ---the run id passed to `--run`
    attach: string?,
    ---the place passed to `--row`
    row: string?,
    ---whether the check passes `--expect-fail`
    expect_fail: boolean?,
    ---the commit the fake run reports, the working copy's commit when nil
    source: string?,
    ---whether the record read back is the newest comment, a partial one included
    partial: boolean?,
    ---whether the working copy's commit is an empty commit above the commit the fake run reports
    emptied: boolean?,
    ---the shell the fake `ci ps --watch` runs
    watch: string?,
    ---whether `ci ps` reports every job queued until a watch touches `$CI_LOG.ended`
    queued_until_watched: boolean?,
    ---the shell the fake `ci logs` runs, which also notes its call in the ci log
    logs: string?,
    ---a suite the working copy's commit adds alone, which narrows a plain test row
    touch: string?,
    ---the value of `narrow` under `[board.check]`, as TOML text, unset when nil
    narrow: string?,
    ---the shell a fake `dev` runs for a row that runs on its own, which notes its call in the
    ---ci log
    own: string?,
    ---a second check at the same commit, whose result is returned
    again: GroupCheckOpts?,
}

local function group_check(opts)
    -- Make a repo holding three suites
    local files = {
        ["tests/a_test.lua"] = "x\n",
        ["tests/x_test.lua"] = "x\n",
        ["tests/y_test.lua"] = "x\n",
    }
    if opts.narrow then
        files[".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
            "[board.check]",
            "narrow = " .. opts.narrow,
            "",
        }, "\n")
    end
    local root, home, head = git_root(files)

    -- Commit a suite that only the working copy adds
    if opts.touch then
        assert(fs.write(root .. "/" .. opts.touch, "x\n"), "write failed")
        local identity = { "-c", "user.name=t", "-c", "user.email=t@example.com" }
        for _, step in ipairs({ { "add", "-A" }, { "commit", "-q", "-m", "touch" } }) do
            local argv = { "git", "-C", root, table.unpack(identity) }
            for _, word in ipairs(step) do
                argv[#argv + 1] = word
            end
            must(dev_os.run(argv, { stdout = "null" }))
        end
        head = dev_os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    end

    -- Commit an empty change above the commit the fake run reports
    local built = head
    if opts.emptied then
        local argv = {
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
            "empty",
        }
        must(dev_os.run(argv, { stdout = "null" }))
    end

    -- Give a card its rows
    local id = card_with(root, home, opts.rows or { "dev --remote lint", "dev --remote test" })

    -- Define one check against a fake ci and a log of its calls
    local function once(run)
        -- Put a fake ci on the path, and a fake dev for a row that runs on its own
        local env = fake_ci(group_ci(run, built))
        if run.own then
            local stub = env.PATH:match("^([^:]+)") .. "/dev"
            local script = table.concat({
                "#!/bin/sh",
                'echo "dev $*" >> "$CI_LOG"',
                run.own,
                "",
            }, "\n")
            assert(fs.write(stub, script))
            must(dev_os.run({ "chmod", "755", stub }))
        end

        -- Point the fake tools at a fresh log
        local log = support.tempdir() .. "/ci.log"
        env.CI_LOG = log
        env.DEV_AGENT = ""

        -- Build the check arguments from the options
        local args = { "board", "check", id }
        if run.attach then
            args[#args + 1] = "--run"
            args[#args + 1] = run.attach
        end
        if run.row then
            args[#args + 1] = "--row"
            args[#args + 1] = run.row
        end
        if run.expect_fail then
            args[#args + 1] = "--expect-fail"
        end
        if run.timeout then
            args[#args + 1] = "--timeout"
            args[#args + 1] = run.timeout
        end

        -- Run the check
        local out, status = dev(root, home, args, nil, env)
        return out, status, log
    end

    -- Check once, and again at the same commit when asked
    local out, status, log = once(opts)
    if opts.again then
        out, status, log = once(opts.again)
    end

    -- Read back the record and the card's view of it
    local held = opts.partial and all_comments(home) or comments(home)
    local first = held[(opts.again or opts.partial) and #held or 1]
    local shown = opts.show and (dev(root, home, { "board", "show", id })) or nil
    return out, status, first and first.body, fs.read(log) or "", #start_notes(home), shown
end

testing.test("a card with a lint row and a test row makes one ci run", function()
    local out, code, body, log = group_check({ jobs = PASSED, run = group_run(0) })
    testing.eq(code, 0, out)
    testing.eq(select(2, log:gsub("\n", "")), 1, log)
    testing.ok(log:find("mine/check/", 1, true), log)
    testing.ok(out:find("1 pass 8cb600 dev --remote lint", 1, true), out)
    testing.ok(out:find("2 pass 8cb600 dev --remote test", 1, true), out)
    local record = check.parse(body)
    testing.eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test("a failed job records its own row and shows its own tail", function()
    local out, code, body =
        group_check({ jobs = TEST_FAILED, status = "failed", run = group_run(1) })
    testing.eq(code, 1, out)
    testing.ok(out:find("1 pass 8cb600", 1, true), out)
    testing.ok(out:find("2 fail 8cb600", 1, true), out)
    testing.ok(out:find("    output of test", 1, true), out)
    testing.ok(not out:find("output of lint", 1, true), out)
    testing.ok(body:find("2 fail 8cb600", 1, true), body)
end)

local STRAY_FAILED = PASSED .. ',{"name":"test-release","state":"failed","exit_code":1}'

testing.test("a failed run marks every row fail and names the job no row claims", function()
    local out, code, body =
        group_check({ jobs = STRAY_FAILED, status = "failed", run = group_run(0) })
    testing.eq(code, 1, out)
    testing.ok(body:find("1 fail 8cb600", 1, true), body)
    testing.ok(body:find("2 fail 8cb600", 1, true), body)
    testing.ok(out:find("job test-release failed and no row names it.", 1, true), out)
end)

testing.test("a run that reads failed with every job passed marks every row fail", function()
    local out, code, body = group_check({ jobs = PASSED, status = "failed", run = group_run(0) })
    testing.eq(code, 1, out)
    testing.ok(body:find("1 fail 8cb600", 1, true), body)
    testing.ok(body:find("2 fail 8cb600", 1, true), body)
    testing.ok(out:find("the run was failed, not passed.", 1, true), out)
end)

testing.test("the words after the double dash of a test row reach the one ci run", function()
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("-- tests/a_test.lua", 1, true), log)
end)

local FOLD_ROWS = {
    "dev --remote lint",
    "dev --remote test",
    "dev --remote test -- tests/x_test.lua",
    "dev --remote test -- tests/y_test.lua",
}
local FOLD_PASSED = 'echo "PASS tests/x_test.lua"; echo "PASS tests/y_test.lua"'
local FOLD_ONE_FAILED = 'echo "PASS tests/x_test.lua"; echo "FAIL tests/y_test.lua"'

testing.test("a named test row starts no ci run of its own beside a plain test row", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    testing.eq(code, 0, out)
    testing.eq(select(2, log:gsub("mine/check/", "")), 1, log)
    testing.ok(not log:find("-- tests/x_test.lua", 1, true), log)
    testing.ok(log:find("logs 8cb600 --job test", 1, true), log)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test("a folded row reads the test log of the run a reused test job names", function()
    local reused = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"passed","exit_code":0,"reused_from":"5ea111"}'
    local out, code, body, log = group_check({
        jobs = reused,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = '[ "$2" = 5ea111 ] && { ' .. FOLD_PASSED .. '; } || echo "nothing"',
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("logs 5ea111 --job test", 1, true), log)
    testing.ok(not log:find("logs 8cb600", 1, true), log)
    testing.eq(select(2, log:gsub("mine/check/", "")), 1, log)
    testing.eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600" })
    testing.eq(check.parse(body).rows[4], { result = "pass", run_id = "8cb600" })
end)

testing.test("a folded row reads the host run log when only the lint job was reused", function()
    local reused = '{"name":"lint","state":"passed","exit_code":0,"reused_from":"5ea111"},'
        .. '{"name":"test","state":"passed","exit_code":0}'
    local out, code, body, log = group_check({
        jobs = reused,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = '[ "$2" = 8cb600 ] && { ' .. FOLD_PASSED .. '; } || echo "nothing"',
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("logs 8cb600 --job test", 1, true), log)
    testing.ok(not log:find("logs 5ea111", 1, true), log)
    testing.eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600" })
    testing.eq(check.parse(body).rows[4], { result = "pass", run_id = "8cb600" })
end)

testing.test("a folded row records its own result from the test log", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_FAILED,
    })
    testing.eq(code, 1, out)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "fail", run_id = "8cb600", reason = "FAIL tests/y_test.lua" },
    })
    testing.ok(out:find("3 pass 8cb600 dev --remote test -- tests/x_test.lua", 1, true), out)
    testing.ok(out:find("4 fail 8cb600 dev --remote test -- tests/y_test.lua", 1, true), out)
end)

local FOLD_ONE_NAMED = 'echo "PASS tests/x_test.lua"'

testing.test("a folded row the test log never names runs on its own", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = "exit 0",
    })
    testing.eq(code, 0, out)
    testing.eq(select(2, log:gsub("mine/check/", "")), 1, log)
    testing.ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    testing.eq(check.parse(body).rows[3].result, "pass")
    testing.eq(check.parse(body).rows[4].result, "pass")
    testing.ok(not out:find("no result line names", 1, true), out)
end)

testing.test("a folded row whose host log is empty runs on its own", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = "",
        own = "exit 0",
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("dev --remote test -- tests/x_test.lua", 1, true), log)
    testing.ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    testing.eq(check.parse(body).rows[3].result, "pass")
    testing.eq(check.parse(body).rows[4].result, "pass")
end)

testing.test("a folded row that runs on its own records its own failure", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = "exit 1",
    })
    testing.eq(code, 1, out)
    testing.ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    testing.eq(check.parse(body).rows[3].result, "pass")
    testing.eq(check.parse(body).rows[4].result, "fail")
end)

testing.test("a folded row that a log line names starts no run of its own", function()
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    testing.eq(code, 0, out)
    testing.ok(not log:find("-- tests/y_test.lua", 1, true), log)
end)

testing.test("a guest beside a kept host runs alone", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "printenv GATE_OPEN", table.unpack(FOLD_ROWS) },
        logs = FOLD_ONE_FAILED,
        again = {
            jobs = PASSED,
            run = group_run(0),
            logs = FOLD_PASSED,
            own = "exit 0",
        },
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("Row 3 of 5 passed in ci run 8cb600 at this commit", 1, true), out)
    testing.ok(not log:find("logs 8cb600", 1, true), log)
    testing.ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    testing.eq(check.parse(body).rows[5].result, "pass")
end)

testing.test("a folded host and its guests read fail when a job outside test failed", function()
    local out, code, body, log = group_check({
        jobs = STRAY_FAILED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    for place = 1, 4 do
        testing.eq(rows[place].result, "fail", body)
    end
    testing.ok(rows[3].reason:find("test-release", 1, true), body)
    testing.ok(rows[4].reason:find("test-release", 1, true), body)
    testing.ok(not log:find("logs 8cb600", 1, true), log)
end)

testing.test("a folded host and its guests read fail when the run reads failed", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    for place = 1, 4 do
        testing.eq(rows[place].result, "fail", body)
    end
    testing.ok(rows[3].reason:find("was failed, not passed.", 1, true), body)
    testing.ok(not log:find("logs 8cb600", 1, true), log)
end)

testing.test("a folded guest reads fail when ci cannot read the host run", function()
    local out, code, body, log = group_check({
        unreadable = true,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    testing.eq(rows[3].result, "fail", body)
    testing.ok(rows[3].reason:find("unread, not passed.", 1, true), body)
    testing.ok(not log:find("logs 8cb600", 1, true), log)
end)

testing.test("an expect-fail guest of a broken run is an error, not the wanted failure", function()
    local out, _, body = group_check({
        jobs = STRAY_FAILED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
        expect_fail = true,
    })
    local rows = check.parse(body).rows
    testing.ok(rows[3] and rows[3].result ~= "fail", out)
    testing.ok(rows[4] and rows[4].result ~= "fail", out)
end)

testing.test("a rerun does not keep a passed row whose run no longer reads passed", function()
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        again = { jobs = PASSED, status = "failed", run = group_run(0) },
    })
    testing.eq(code, 1, out)
    testing.ok(not out:find("so it is skipped", 1, true), out)
    testing.ok(out:find("1 fail 8cb600", 1, true), out)
end)

testing.test("a folded row of a host that timed out records timeout without a log read", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "running",
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
        timeout = "2",
        run = 'echo "run 8cb600"; sleep 30',
        watch = "sleep 30",
    })
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    testing.eq(rows[3], { result = "timeout", run_id = "8cb600" })
    testing.eq(rows[4], { result = "timeout", run_id = "8cb600" })
    testing.ok(not log:find("logs 8cb600", 1, true), log)
end)

testing.test("a named row between the shared rows keeps its place in the record", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test -- tests/x_test.lua", "dev --remote test" },
        logs = FOLD_PASSED,
    })
    testing.eq(code, 0, out)
    testing.eq(select(2, log:gsub("mine/check/", "")), 1, log)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test(
    "a folded directory row with a trailing slash reads the log by its plain name",
    function()
        local out, code, body = group_check({
            jobs = PASSED,
            run = group_run(0),
            rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- tests/" },
            logs = FOLD_PASSED,
        })
        testing.eq(code, 0, out)
        testing.eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600" })
    end
)

testing.test("a narrowed test run also runs the files of the named rows", function()
    local out, code, body, log, _, shown = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- tests/x_test.lua" },
        logs = 'echo "PASS tests/x_test.lua"; echo "PASS tests/b_test.lua"',
        touch = "tests/b_test.lua",
        show = true,
    })
    testing.eq(code, 0, out)
    testing.ok(body:find("2 pass 8cb600 ran=tests/b_test.lua", 1, true), body)
    testing.eq(check.parse(body).rows[1].ran, nil)
    testing.ok(shown:find("2 pass 8cb600 dev --remote test -- tests/b_test.lua", 1, true), shown)
    testing.ok(log:find("-- tests/b_test.lua tests/x_test.lua", 1, true), log)
    testing.ok(out:find("3 pass 8cb600 dev --remote test -- tests/x_test.lua", 1, true), out)
end)

testing.test("narrow = false runs a plain test row whole and records no ran field", function()
    -- Check a change that touches one suite with narrowing off
    local out, code, body, log, _, shown = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = "false",
        show = true,
    })

    -- Expect the row as written and no suites on it
    testing.eq(code, 0, out)
    testing.eq(check.parse(body).rows[2].ran, nil)
    testing.ok(not body:find("ran=", 1, true), body)
    testing.ok(not out:find("narrowed", 1, true), out)
    testing.ok(not log:find("tests/b_test.lua", 1, true), log)
    testing.ok(shown:find("2 pass 8cb600 dev --remote test", 1, true), shown)
    testing.ok(not shown:find("dev --remote test --", 1, true), shown)
end)

testing.test("narrow = true narrows a plain test row like an unset setting", function()
    -- Check the same change with narrowing on
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = "true",
    })

    -- Expect the row narrowed to the touched suite
    testing.eq(code, 0, out)
    testing.ok(body:find("2 pass 8cb600 ran=tests/b_test.lua", 1, true), body)
end)

testing.test("a narrow setting that is no boolean is refused", function()
    -- Check under a text value
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = '"no"',
    })

    -- Expect exit 1 naming the setting
    testing.eq(code, 1, out)
    testing.ok(out:find("board.check.narrow", 1, true), out)
end)

testing.test("a zero-exit shared run records error for a row whose job is unfinished", function()
    -- Report the test job as still running
    local jobs = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"running","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that says why
    testing.eq(code, 1, out)
    testing.ok(body:find("1 pass 8cb600", 1, true), body)
    testing.ok(body:find("2 error 8cb600", 1, true), body)
    testing.ok(out:find("The ci run 8cb600: job test was running, not passed.", 1, true), out)
end)

testing.test("a zero-exit shared run records error for a row whose job still waits", function()
    -- Report the test job as still waiting
    local jobs = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"waiting","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that says why and shows no output
    testing.eq(code, 1, out)
    testing.ok(body:find("2 error 8cb600", 1, true), body)
    testing.ok(out:find("job test was waiting, not passed.", 1, true), out)
    testing.ok(not out:find("output of test", 1, true), out)
end)

testing.test("a zero-exit shared run names a job ci did not list", function()
    -- Report the lint job alone
    local jobs = '{"name":"lint","state":"passed","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that names the missing job
    testing.eq(code, 1, out)
    testing.ok(body:find("2 error 8cb600", 1, true), body)
    testing.ok(out:find("job test is not among the jobs ci read.", 1, true), out)
end)

testing.test(
    "a zero-exit shared run records error for every row when ci cannot list the jobs",
    function()
        local out, code, body = group_check({ unreadable = true, run = group_run(0) })
        testing.eq(code, 1, out)
        testing.ok(body:find("1 error 8cb600", 1, true), body)
        testing.ok(body:find("2 error 8cb600", 1, true), body)
        testing.ok(out:find("The ci run 8cb600: its jobs could not be read.", 1, true), out)
    end
)

testing.test("a shared run the hub refused records nothing and names its first row", function()
    local out, code, body = group_check({ jobs = PASSED, run = REFUSED_STUB })
    testing.eq(code, 1, out)
    testing.eq(body, nil)
    testing.ok(out:find("The ci hub refused row 1 (dev --remote lint).", 1, true), out)
    testing.ok(out:find("The hub said: " .. REFUSAL, 1, true), out)
end)

testing.test("a shared run that outlasts the limit records every row as a timeout", function()
    local out, code, body = group_check({
        jobs = PASSED,
        status = "running",
        run = 'echo "run 8cb600"; sleep 30',
        timeout = "2",
    })
    testing.eq(code, 1, out)
    local reason = "The ci run was running at the limit and may still finish."
    testing.ok(body:find("1 timeout 8cb600\n  " .. reason, 1, true), body)
    testing.ok(body:find("2 timeout 8cb600\n  " .. reason, 1, true), body)
end)

testing.test(
    "a shared run that sits queued past the limit records its rows once it ends",
    function()
        local out, code, body = group_check({
            jobs = PASSED,
            queued_until_watched = true,
            run = 'echo "run 8cb600"; sleep 30',
            watch = 'touch "$CI_LOG.ended"',
            timeout = "2",
        })
        testing.eq(code, 0, out)
        testing.eq(check.parse(body).rows, {
            { result = "pass", run_id = "8cb600" },
            { result = "pass", run_id = "8cb600" },
        })
    end
)

testing.test("a row whose wait ends early names its run and the command that records it", function()
    local out, code = group_check({
        jobs = PASSED,
        status = "running",
        run = 'echo "run 8cb600"; sleep 30',
        timeout = "2",
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("rows 1, 2 run 8cb600", 1, true), out)
    testing.ok(out:find("`dev board check %x+ %-%-run 8cb600`"), out)
end)

testing.test("check --run records the rows from a run that has ended", function()
    local out, code, body, log = group_check({ jobs = PASSED, attach = "8cb600" })
    testing.eq(code, 0, out)
    testing.ok(log:find("watch 8cb600 --watch", 1, true), log)
    testing.ok(not log:find("run --local", 1, true), log)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test("check --run records a failed job of the named run", function()
    local out, code, body = group_check({
        jobs = TEST_FAILED,
        status = "failed",
        attach = "8cb600",
        watch = "exit 1",
    })
    testing.eq(code, 1, out)
    testing.ok(body:find("1 pass 8cb600", 1, true), body)
    testing.ok(body:find("2 fail 8cb600", 1, true), body)
end)

testing.test("check --run refuses a run of another commit and records nothing", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        attach = "8cb600",
        source = "abcdef012345",
    })
    testing.eq(code, 1, out)
    testing.eq(body, nil)
    testing.ok(out:find("is of commit abcdef012345, not the checked commit", 1, true), out)
    testing.ok(out:find("and its tree differs", 1, true), out)
    testing.ok(not log:find("watch", 1, true), log)
end)

testing.test("check --run refuses a bad run id and a card with no shared run", function()
    -- Give a card one row with no shared run
    local root, home = git_root()
    local id = card_with(root, home, { "true" })

    -- Refuse a run id that is no hex word
    local _, code = dev(root, home, { "board", "check", id, "--run", "xyz" })
    testing.eq(code, 2)

    -- Refuse a run id when the card has no shared run
    local out
    out, code = dev(root, home, { "board", "check", id, "--run", "8cb600" })
    testing.eq(code, 1, out)
    testing.ok(out:find("--run has nothing to record", 1, true), out)

    -- Refuse it under expect-fail as well
    out, code = dev(root, home, { "board", "check", id, "--run", "8cb600", "--expect-fail" })
    testing.eq(code, 1, out)
    testing.ok(out:find("--run has nothing to record", 1, true), out)
end)

testing.test("check --run --expect-fail records the run rows as expect-fail", function()
    local out, code, body = group_check({
        jobs = TEST_FAILED,
        status = "failed",
        attach = "8cb600",
        expect_fail = true,
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
    })
    testing.eq(code, 0, out)
    testing.ok(body:find("mode=expect-fail", 1, true), body)
    testing.ok(body:find("2 fail 8cb600", 1, true), body)
end)

testing.test("check --run --expect-fail exits 1 when the run rows passed", function()
    local out, code, body = group_check({
        jobs = PASSED,
        attach = "8cb600",
        expect_fail = true,
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("the passing ones prove nothing", 1, true), out)
    testing.ok(body:find("mode=expect-fail", 1, true), body)
end)

local BASELINE_ROWS = {
    "dev --remote test",
    "dev --remote test -- tests/x_test.lua",
    "dev --remote test -- tests/y_test.lua",
}

local function baseline_check(logs)
    -- Make a repo holding three suites
    local root, home = git_root({
        ["tests/a_test.lua"] = "x\n",
        ["tests/x_test.lua"] = "x\n",
        ["tests/y_test.lua"] = "x\n",
    })

    -- Give a card the baseline rows
    local id = card_with(root, home, BASELINE_ROWS)

    -- Write a fake ci that reads a failed run and prints the given log
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local ci_script = table.concat({
        "#!/bin/sh",
        'case "$1" in',
        [[-C) echo '{"jobs":[{"name":"lint"},{"name":"test"}]}' ;;]],
        [[ps) echo '{"status":"failed"}' ;;]],
        'logs) echo "logs $*" >> "$CI_LOG"; ' .. logs,
        "esac",
        "",
    }, "\n")
    assert(fs.write(bin .. "/ci", ci_script), "write failed")

    -- Write a fake dev that starts a run and fails
    local dev_script = table.concat({
        "#!/bin/sh",
        'echo "dev $*" >> "$CI_LOG"',
        'echo "run 8cb600"',
        "exit 1",
        "",
    }, "\n")
    assert(fs.write(bin .. "/dev", dev_script), "write failed")

    -- Make both fakes executable and point them at a fresh log
    must(dev_os.run({ "chmod", "755", bin .. "/ci", bin .. "/dev" }))
    local log = support.tempdir() .. "/ci.log"
    local env = { PATH = bin .. ":" .. dev_os.getenv("PATH"), CI_LOG = log, DEV_AGENT = "" }

    -- Check the card expecting failure and read back its record
    local out, status = dev(root, home, { "board", "check", id, "--expect-fail" }, nil, env)
    local held = comments(home)
    return out, status, held[#held] and held[#held].body, fs.read(log) or ""
end

testing.test("an expect-fail named row starts no ci run of its own", function()
    local out, _, body, log =
        baseline_check('echo "PASS tests/x_test.lua"; echo "PASS tests/y_test.lua"')
    testing.eq(select(2, log:gsub("dev %-%-remote test", "")), 1, out .. log)
    testing.ok(log:find("logs 8cb600 --job test", 1, true), log)
    testing.eq(#check.parse(body).rows, 3, body)
end)

testing.test("an expect-fail named row missing from the log records fail", function()
    local out, code, body = baseline_check('echo "PASS tests/a_test.lua"')
    testing.eq(code, 0, out)
    local rows = check.parse(body).rows
    testing.eq(rows[2].result, "fail", body)
    testing.eq(rows[3].result, "fail", body)
    testing.eq(rows[3].run_id, "8cb600", body)
end)

testing.test("an expect-fail named row that trunk passes still proves nothing", function()
    local out, code, body = baseline_check('echo "PASS tests/x_test.lua"')
    testing.eq(code, 1, out)
    testing.eq(check.parse(body).rows[2].result, "pass", body)
    testing.ok(out:find("the passing ones prove nothing", 1, true), out)
end)

testing.test("an expect-fail named row with an empty test log runs on its own", function()
    local out, code, body, log = baseline_check("true")
    testing.eq(code, 0, out)
    testing.ok(log:find("dev --remote test -- tests/x_test.lua", 1, true), log)
    testing.ok(check.parse(body).rows[2].result ~= "error", body)
end)

testing.test("check --run records a one-row card from a run that has ended", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        attach = "8cb600",
        rows = { "dev --remote test -- tests/a_test.lua" },
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("watch 8cb600 --watch", 1, true), log)
    testing.eq(check.parse(body).rows, { { result = "pass", run_id = "8cb600" } })
end)

local TIMED_OUT = 'echo "run 8cb600"; sleep 30'

testing.test("check --run --row replaces only the timed-out row of the earlier record", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "running",
        run = TIMED_OUT,
        timeout = "2",
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    testing.ok(out:find("recorded on", 1, true), out)
    testing.ok(log:find("watch 8cb600 --watch", 1, true), log)
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    testing.eq(#rows, 2)
    testing.eq(rows[1].result, "timeout")
    testing.eq(rows[2], { result = "pass", run_id = "8cb600" })
end)

testing.test("a --row run that times out again names --row in its hint", function()
    local out, code = group_check({
        jobs = PASSED,
        status = "running",
        run = TIMED_OUT,
        timeout = "2",
        again = {
            jobs = PASSED,
            status = "running",
            attach = "8cb600",
            row = "2",
            watch = "sleep 30",
            timeout = "2",
        },
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("`dev board check %x+ %-%-run 8cb600 %-%-row 2`"), out)
end)

testing.test(
    "check --run --row at a commit with no record writes a partial record of that row",
    function()
        local out, code, body, log =
            group_check({ jobs = PASSED, attach = "8cb600", row = "2", partial = true })
        testing.eq(code, 0, out)
        testing.ok(log:find("watch 8cb600 --watch", 1, true), log)
        local record = check.parse(body)
        testing.eq(record.mode, check.Mode.PARTIAL)
        testing.eq(record.rows, {
            { result = "not-run", run_id = "-" },
            { result = "pass", run_id = "8cb600" },
        })
    end
)

testing.test("check --run --row on a partial record adds the row and keeps the others", function()
    local out, code, body = group_check({
        jobs = PASSED,
        attach = "8cb600",
        row = "1",
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    testing.eq(code, 0, out)
    local record = check.parse(body)
    testing.eq(record.mode, check.Mode.RUN)
    testing.eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test(
    "check --run --row fills a row past a two-row partial record of a three-row card",
    function()
        local out, code, body = group_check({
            jobs = PASSED,
            attach = "8cb600",
            row = "2",
            partial = true,
            rows = {
                "dev --remote lint",
                "dev --remote test",
                "dev --remote test -- tests/a_test.lua",
            },
            again = { jobs = PASSED, attach = "8cb600", row = "3" },
        })
        testing.ok(not out:find("holds other checks rows", 1, true), out)
        testing.eq(code, 0, out)
        local record = check.parse(body)
        testing.eq(record.mode, check.Mode.PARTIAL)
        testing.eq(#record.rows, 3)
        testing.eq(record.rows[1].result, "not-run")
        testing.eq(record.rows[2].result, "pass")
        testing.eq(record.rows[3].result, "pass")
    end
)

testing.test("check --run adopts a run built from another commit with the same tree", function()
    local out, code, body = group_check({ jobs = PASSED, attach = "8cb600", emptied = true })
    testing.eq(code, 0, out)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

testing.test("check --run --row refuses a row that did not time out", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("Row 2 did not time out in the newest record at this commit", 1, true), out)
    testing.ok(body:find("2 pass 8cb600", 1, true), body)
end)

testing.test("check --run --row refuses a row past the end", function()
    local out, code = group_check({
        jobs = PASSED,
        run = TIMED_OUT,
        timeout = "2",
        again = { jobs = PASSED, attach = "8cb600", row = "3" },
    })
    testing.eq(code, 1, out)
    testing.ok(out:find("The card has no row 3.", 1, true), out)
end)

testing.test("plan shares one run only among rows that cover the whole pipeline", function()
    -- Define a job lister and a planner over rows
    local function jobs(...)
        local names = { ... }
        return function()
            return names
        end
    end
    local function plan(rows, list)
        local argvs = {}
        for i, row in ipairs(rows) do
            argvs[i] = check.argv(row)
        end
        return check.plan(rows, argvs, list)
    end

    -- Plan a lint row and a test row that cover the whole pipeline
    local both = { "dev --remote lint", "dev --remote test -- a b" }
    local found = plan(both, jobs("lint", "test"))
    testing.eq(found.args, { "a", "b" })
    testing.eq(found.rows[2], { index = 2, job = "test", run = "dev --remote test -- a b" })

    -- Share no run when the jobs or the rows do not fit the pipeline
    testing.eq(plan(both, jobs("lint", "test", "docs")), nil)
    testing.eq(plan(both, jobs("lint", "docs")), nil)
    testing.eq(plan(both, function() end), nil)
    testing.eq(plan({ "dev --remote lint" }, jobs("lint")), nil)
    testing.eq(plan({ "dev --remote lint", "dev --remote lint" }, jobs("lint", "test")), nil)
    testing.eq(plan({ "dev --remote lint", "! dev --remote test" }, jobs("lint", "test")), nil)
    testing.eq(plan({ "dev --remote lint -v", "dev --remote test" }, jobs("lint", "test")), nil)
    testing.eq(
        plan({ "dev --remote test -- a", "dev --remote lint -- b" }, jobs("lint", "test")),
        nil
    )

    -- Skip a row that is no job of the pipeline
    local mixed = plan({ "rg x y", "dev --remote lint", "dev --remote test" }, jobs("lint", "test"))
    testing.eq(mixed.rows[1].index, 2)
end)

testing.test("the default row limit is two hours and within the most --timeout accepts", function()
    testing.eq(check.DEFAULT_SECONDS, 7200)
    testing.ok(check.DEFAULT_SECONDS <= check.MAX_SECONDS)
end)

testing.test("--expect-fail records failing rows and reports a passing one", function()
    -- Give a card one failing row
    local root, home, head = git_root()
    local id = card_with(root, home, { "false" })

    -- Check it expecting failure and see the failure recorded
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    testing.eq(code, 0, out)
    testing.eq(
        comments(home)[1].body,
        expected_head(head, "-", "expect-fail", { "false" }) .. "\n1 fail -"
    )

    -- Add a passing row and see it reported
    must(dev(root, home, { "board", "checks", id, "true", "false" }))
    out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    testing.eq(code, 1, out)
    testing.ok(out:find("the passing ones prove nothing", 1, true), out)

    -- Leave only the passing row and see it reported again
    must(dev(root, home, { "board", "checks", id, "true" }))
    out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    testing.eq(code, 1, out)
    testing.ok(out:find("the passing ones prove nothing", 1, true), out)
    testing.eq(#comments(home), 3)
end)

testing.test("an expect-fail row that exits 127 fails the run", function()
    -- Give a card a row naming a command that does not exist
    local root, home = git_root()
    local id = card_with(root, home, { "/no-such-dir/no-such-command-for-check" })

    -- Check it expecting failure and see the run fail on a row that never started
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    testing.eq(code, 1, out)
    testing.ok(out:find("The row never started (exit 127).", 1, true), out)
    testing.ok(out:find("a row that never started proves nothing.", 1, true), out)

    -- Check the record holds an error for the row
    local record = check.parse(comments(home)[1].body)
    testing.eq(record.mode, "expect-fail")
    testing.eq(record.rows[1].result, "error")

    -- Check the same row run bare counts as a plain failure
    testing.eq(
        check.run({
            root = root,
            run = "/no-such-dir/no-such-command-for-check",
            argv = { "/no-such-dir/no-such-command-for-check" },
            seconds = 30,
        }).result,
        "fail"
    )
end)

testing.test("an expect-fail row that exits 1 still counts as the expected failure", function()
    -- Make an empty sandbox
    local root = setup()

    -- Run a failing row expecting failure
    local row = check.run({
        root = root,
        run = "false",
        argv = { "false" },
        seconds = 30,
        expect_fail = true,
    })

    -- Check the row failed and the summary counts that as good
    testing.eq(row.result, "fail")
    local summary = check.summarize({ row }, true)
    testing.eq({ summary.passed, summary.good, summary.errors }, { 0, true, 0 })
end)

testing.test(
    "an expect-fail run passes the plain lint and test rows beside a failing row",
    function()
        -- List two passing plain rows and a failing named row
        local rows = {
            { result = check.Result.PASS, run = "dev --remote lint" },
            { result = check.Result.PASS, run = "dev --remote test" },
            { result = check.Result.FAIL, run = "dev --remote test -- tests/lua/new_test.lua" },
        }

        -- Check the plain passes prove nothing and the run is good
        local summary = check.summarize(rows, true)
        testing.eq(
            summary,
            { passed = 2, not_run = 0, good = true, errors = 0, proves_nothing = 0 }
        )

        -- Make the named row pass as well
        rows[3] =
            { result = check.Result.PASS, run = "dev --remote test -- tests/lua/new_test.lua" }

        -- Check the run is bad because a named pass proves nothing
        summary = check.summarize(rows, true)
        testing.eq(
            summary,
            { passed = 3, not_run = 0, good = false, errors = 0, proves_nothing = 1 }
        )
    end
)

testing.test("an expect-fail run where no row fails is bad", function()
    -- List two passing plain rows
    local rows = {
        { result = check.Result.PASS, run = "dev --remote lint" },
        { result = check.Result.PASS, run = "dev --remote test" },
    }

    -- Summarize them expecting failure
    local summary = check.summarize(rows, true)

    -- Check the run is bad
    testing.eq(summary, { passed = 2, not_run = 0, good = false, errors = 0, proves_nothing = 0 })
end)

testing.test("an expect-fail remote row that printed no run id never ran", function()
    testing.ok(check.never_started({ "dev", "--remote", "test" }, 1, nil))
    testing.ok(check.never_started({ "ci", "run" }, 2, nil))
    testing.ok(not check.never_started({ "dev", "--remote", "test" }, 1, "abc123"))
    testing.ok(not check.never_started({ "dev", "--remote", "test" }, 124, nil))
    testing.ok(not check.never_started({ "dev", "test", "--", "--remote" }, 1, nil))
    testing.ok(not check.never_started({ "rg", "-n", "x" }, 1, nil))
    testing.ok(check.never_started({ "rg", "-n", "x" }, 126, nil))
    local summary = check.summarize({ { result = "error" } }, true)
    testing.eq({ summary.passed, summary.good, summary.errors }, { 0, false, 1 })
end)

testing.test(
    "note refuses the reserved prefix, and the record cannot be edited or deleted",
    function()
        -- Give a card one row
        local root, home = git_root()
        local id = card_with(root, home, { "true" })

        -- Refuse a note that carries the reserved prefix
        local out, code = dev(root, home, { "board", "note", id, "dev-check:", "commit=x" })
        testing.eq(code, 1, out)
        testing.ok(
            out:find("dev-check:", 1, true) and out:find("`dev board check` writes", 1, true),
            out
        )
        testing.eq(#comments(home), 0)

        -- Check the card to record a result and find its note id
        must(dev(root, home, { "board", "check", id }))
        local listed = "\n" .. dev(root, home, { "board", "notes", id })
        local first = assert(listed:match("\n(%x+)[^\n]*dev%-check:"))

        -- Refuse to edit or delete the record
        out, code = dev(root, home, { "board", "note", id, "--edit", first, "fine" })
        testing.eq(code, 1, out)
        out, code = dev(root, home, { "board", "note", id, "--delete", first })
        testing.eq(code, 1, out)

        -- Refuse to edit a plain note into a forged record
        must(dev(root, home, { "board", "note", id, "plain" }))
        listed = "\n" .. dev(root, home, { "board", "notes", id })
        local second = assert(listed:match("\n(%x+)[^\n]*plain"))
        out, code = dev(root, home, { "board", "note", id, "--edit", second, "dev-check: forged" })
        testing.eq(code, 1, out)
        testing.eq(#comments(home), 2)
    end
)

testing.test("a result that cannot be written is never reported as recorded", function()
    -- Make a repo and a card with one row
    local root = git_root()
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = { "true" },
        outcomes = {},
    }

    -- Fake a backend whose note write fails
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
        return nil, "curl exit 28"
    end

    -- Check the card through the command
    local result = cmd_board.run("check", { "11111111" }, backend)

    -- Check the result says the record was not written
    testing.eq(result.output, nil)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("was NOT recorded", 1, true), result.message)
    testing.ok(result.message:find("Curl exit 28.", 1, true), result.message)
    testing.ok(result.message:find("1 pass - true", 1, true), result.message)
    testing.eq(result.unqueued, nil)
end)

testing.test("a second card's record that cannot be written names the cards recorded", function()
    -- Make a repo and two claimed cards that share one row
    local root = git_root()
    local function claimed(id)
        return {
            id = id,
            name = "Card",
            column = support.COLUMN_NAME.PROGRESS,
            size = "unsized",
            labels = {},
            checks = { "true" },
            outcomes = {},
            claimant = "t/runner/a",
        }
    end
    local first = claimed("11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
    local second = claimed("22222222-aaaa-4aaa-8aaa-aaaaaaaaaaaa")

    -- Fake a backend whose note write fails for the second card only
    local backend = { root = root }
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:cards()
        return { first, second }
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end
    function backend:note(id)
        if id == second.id then
            return nil, "curl exit 28"
        end
        return true
    end

    -- Check both cards as their claimant
    local previous = dev_os.getenv("DEV_AGENT")
    dev_os.setenv("DEV_AGENT", "t/runner/a")
    local result = cmd_board.run("check", { "11111111", "22222222" }, backend)
    dev_os.setenv("DEV_AGENT", previous or "")

    -- Check the failure names the second card and says the first was recorded
    testing.eq(result.code, 1)
    testing.ok(result.message:find("NOT recorded on card 22222222", 1, true), result.message)
    testing.ok(result.message:find("were recorded: 11111111.", 1, true), result.message)
end)

testing.test("a partial record that cannot be written does not stop the check", function()
    -- Make a repo and a card with two rows
    local root = git_root()
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = { "true", "echo run 8cb600" },
        outcomes = {},
    }

    -- Fake a backend whose note write always fails and counts its tries
    local backend = { root = root }
    local tries = 0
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
        tries = tries + 1
        return nil, "curl exit 28"
    end

    -- Check the card through the command
    local result
    with_passing_ci(function()
        result = cmd_board.run("check", { "11111111" }, backend)
    end)

    -- Check the check went on past every failed note and reported both rows
    testing.eq(tries, 3)
    testing.ok(result.message:find("1 pass - true", 1, true), result.message)
    testing.ok(result.message:find("2 pass 8cb600 echo run 8cb600", 1, true), result.message)
end)

testing.test("check posts a status note when it starts its rows", function()
    -- Give a card two rows
    local root, home, head = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card as a named agent
    local out, code = dev(root, home, { "board", "check", id }, nil, { DEV_AGENT = "t/runner/a" })
    testing.eq(code, 0, out)

    -- Check one start note names the commit, the row count and the agent
    local started = start_notes(home)
    testing.eq(#started, 1)
    testing.eq(
        started[1].body,
        "Check started at commit " .. head:sub(1, 12) .. " on 2 rows, by t/runner/a."
    )
end)

local function second_card(root, home, rows)
    -- Add a second one-Pomodoro card
    local out = dev(
        root,
        home,
        outcome_args({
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
        }, true)
    )
    local id = assert(out:match("added (%x+)"), out)

    -- Give it its checks rows
    local args = { "board", "checks", id }
    for _, row in ipairs(rows) do
        args[#args + 1] = row
    end
    if #rows > 0 then
        must(dev(root, home, args))
    end
    return id
end

local function claim(root, home, id, name)
    must(
        dev(root, home, { "board", "move", id, support.Column.PROGRESS }, nil, { DEV_AGENT = name })
    )
end

local function records_of(home, id)
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    local found = {}
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            for _, comment in ipairs(card.comments or {}) do
                if comment.body:sub(1, #board.CHECK_PREFIX) == board.CHECK_PREFIX then
                    local record = check.parse(comment.body)
                    if record.mode ~= check.Mode.PARTIAL then
                        found[#found + 1] = record
                    end
                end
            end
        end
    end
    return found
end

local function start_note_bodies(home)
    local bodies = {}
    for _, card in
        ipairs(assert(json.decode(assert(fs.read(support.board_file(home, "mine"))))).cards)
    do
        for _, comment in ipairs(card.comments or {}) do
            if comment.body:sub(1, #START_NOTE) == START_NOTE then
                bodies[#bodies + 1] = comment.body
            end
        end
    end
    return bodies
end

local function start_note_count(home)
    return #start_note_bodies(home)
end

testing.test("check with two cards runs a shared row once and records each its own rows", function()
    -- Claim two cards that share the first row
    local root, home, head = git_root()
    local first = card_with(root, home, { "true", "echo one" }, true)
    local second = second_card(root, home, { "true", "echo two" })
    claim(root, home, first, "t/runner/a")
    claim(root, home, second, "t/runner/a")

    -- Check both cards in one call
    local out, code = dev(
        root,
        home,
        { "board", "check", first, second },
        nil,
        { DEV_AGENT = "t/runner/a" }
    )
    testing.eq(code, 0, out)

    -- Check the rows ran as three, once for the shared one
    testing.eq(start_note_count(home), 1)
    testing.ok(start_note_bodies(home)[1]:find(" on 3 rows, ", 1, true), start_note_bodies(home)[1])

    -- Check each card holds one passing record of its own two rows and their sum
    for id, commands in pairs({
        [first] = { "true", "echo one" },
        [second] = { "true", "echo two" },
    }) do
        local records = records_of(home, id)
        testing.eq(#records, 1, id)
        testing.eq(#records[1].rows, 2, id)
        testing.eq(records[1].rows[1].result, "pass", id)
        testing.eq(records[1].rows[2].result, "pass", id)
        testing.eq(records[1].sum, check.fingerprint(commands), id)
        testing.eq(records[1].commit, head, id)
    end
end)

testing.test(
    "check with a second card its caller has not claimed refuses before any row runs",
    function()
        -- Claim only the first of two cards
        local root, home = git_root()
        local first = card_with(root, home, { "true" }, true)
        local second = second_card(root, home, { "true" })
        claim(root, home, first, "t/runner/a")

        -- Check both cards in one call
        local out, code = dev(
            root,
            home,
            { "board", "check", first, second },
            nil,
            { DEV_AGENT = "t/runner/a" }
        )

        -- Check the refusal names the card and nothing ran or was recorded
        testing.eq(code, 1, out)
        testing.ok(out:find("only its claimant checks it", 1, true), out)
        testing.eq(start_note_count(home), 0)
        testing.eq(#records_of(home, first), 0)
        testing.eq(#records_of(home, second), 0)
    end
)

testing.test("check with several cards takes no --expect-fail, --run or --hold", function()
    -- Name two cards
    local root, home = git_root()
    local first = card_with(root, home, { "true" }, true)
    local second = second_card(root, home, { "true" })

    -- Check each flag makes the call a usage error
    for _, flag in ipairs({ { "--expect-fail" }, { "--run", "8cb600" }, { "--hold" } }) do
        local argv = { "board", "check", first, second, table.unpack(flag) }
        local out, code = dev(root, home, argv, nil, { DEV_AGENT = "t/runner/a" })
        testing.eq(code, 2, out)
        testing.ok(out:find("Several cards take a plain check", 1, true), out)
    end
end)

testing.test(
    "check with several cards refuses a card named twice, one with no rows and no caller",
    function()
        -- Claim a first card and add a second with no checks rows
        local root, home = git_root()
        local first = card_with(root, home, { "true" }, true)
        local second = second_card(root, home, {})
        claim(root, home, first, "t/runner/a")
        local env = { DEV_AGENT = "t/runner/a" }

        -- Name the first card twice
        local out, code = dev(root, home, { "board", "check", first, first }, nil, env)
        testing.eq(code, 2, out)
        testing.ok(out:find("twice", 1, true), out)

        -- Name a card that has no rows
        out, code = dev(root, home, { "board", "check", first, second }, nil, env)
        testing.eq(code, 1, out)
        testing.ok(out:find("has no checks rows", 1, true), out)

        -- Name two cards with no caller name
        out, code = dev(root, home, { "board", "check", first, second }, nil, { DEV_AGENT = "" })
        testing.eq(code, 2, out)
        testing.ok(out:find("Needs DEV_AGENT", 1, true), out)

        -- Check nothing ran or was recorded
        testing.eq(start_note_count(home), 0)
        testing.eq(#records_of(home, first), 0)
    end
)

testing.test("check with two cards records a failing shared row in each card's own rows", function()
    -- Claim two cards whose shared row fails
    local root, home = git_root()
    local first = card_with(root, home, { "true", "false" }, true)
    local second = second_card(root, home, { "false", "echo two" })
    claim(root, home, first, "t/runner/a")
    claim(root, home, second, "t/runner/a")

    -- Check both cards in one call
    local out, code = dev(
        root,
        home,
        { "board", "check", first, second },
        nil,
        { DEV_AGENT = "t/runner/a" }
    )
    testing.eq(code, 1, out)

    -- Check each card records the failure at its own place with its own sum
    local wanted = {
        [first] = { commands = { "true", "false" }, shared = 2 },
        [second] = { commands = { "false", "echo two" }, shared = 1 },
    }
    for id, want in pairs(wanted) do
        local records = records_of(home, id)
        testing.eq(#records, 1, id)
        testing.eq(#records[1].rows, 2, id)
        testing.eq(records[1].rows[want.shared].result, "fail", id)
        testing.eq(records[1].rows[3 - want.shared].result, "pass", id)
        testing.eq(records[1].sum, check.fingerprint(want.commands), id)
    end
end)

testing.test("a check start note that cannot be written is told and the check goes on", function()
    -- Make a repo and a card with one row
    local root = git_root()
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = { "true" },
        outcomes = {},
    }

    -- Fake a backend that fails the start note only and keeps every body
    local backend = { root = root }
    local bodies = {}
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
    function backend:note(_, body)
        bodies[#bodies + 1] = body
        if body:sub(1, #START_NOTE) == START_NOTE then
            return nil, "curl exit 28"
        end
        return true
    end

    -- Check the card through the command
    local result = cmd_board.run("check", { "11111111" }, backend)

    -- Check the check went on and still wrote its record
    testing.ok(result.code == nil or result.code == 0, result.message)
    testing.eq(#bodies, 2)
    testing.ok(bodies[2]:find("dev-check:", 1, true), bodies[2])
end)

testing.test("a check with run posts no start note", function()
    local out, code, _, _, started = group_check({ jobs = PASSED, attach = "8cb600" })
    testing.eq(code, 0, out)
    testing.eq(started, 0)
end)

if has_jj then
    local function jj(root, ...)
        local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
        local out, code = dev_os.capture(argv, { stderr = "null", env = IDENT })
        assert(code == 0, out)
        return out
    end

    local function workspace()
        local root, home = setup()
        local init = { stdout = "null", stderr = "null", env = IDENT }
        must(dev_os.run({ "jj", "git", "init", root }, init))
        jj(root, "commit", "-m", "base")
        local ws = assert(fs.realpath(support.tempdir())) .. "/ws"
        jj(root, "workspace", "add", "--name", "w2", "-r", "@-", ws)
        return root, home, ws
    end

    testing.test("a parent behind the trunk tip is on trunk for the stack note", function()
        -- Make a repo whose trunk lives in a bare remote
        local root = setup()
        local bare = support.tempdir()
        local quiet = { stdout = "null", stderr = "null", env = IDENT }
        must(dev_os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, quiet))
        must(dev_os.run({ "jj", "git", "init", root }, quiet))
        jj(root, "git", "remote", "add", "origin", bare)

        -- Land a base and a tip on trunk
        jj(root, "commit", "-m", "base")
        jj(root, "commit", "-m", "tip")
        jj(root, "bookmark", "create", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Start work behind the tip and see it needs no note
        jj(root, "new", "-m", "work", "@--")
        testing.eq(land.stack_note(root), nil)

        -- Stack work on an unlanded change and see the note says so
        jj(root, "new", "-m", "unlanded", "@")
        jj(root, "new", "-m", "work")
        local note = land.stack_note(root)
        testing.ok(note and note:find("not on trunk", 1, true), note)
    end)

    testing.test("check refuses outside the workspace named for the card", function()
        -- Give a card a row and a workspace not named for it
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the workspace and the command to make one
        testing.eq(code, 1, out)
        testing.ok(out:find("w2", 1, true), out)
        testing.ok(out:find("dev ws new " .. id, 1, true), out)
        testing.ok(out:find("dev board check FIRST " .. id, 1, true), out)
        testing.eq(#comments(home), 0)
    end)

    testing.test(
        "check with a second card that has its own workspace refuses before any row",
        function()
            -- Claim two cards, name one workspace for the first and another for the second
            local root, home, ws = workspace()
            local first = card_with(root, home, { "true" }, true)
            local second = second_card(root, home, { "true" })
            claim(root, home, first, "t/runner/a")
            claim(root, home, second, "t/runner/a")
            jj(ws, "workspace", "rename", first)
            local named = home .. "/.local/share/workspaces/" .. fs.basename(root)
            assert(fs.mkdir(named, { parents = true }))
            local other = named .. "/" .. second
            jj(root, "workspace", "add", "--name", second, "-r", "@-", other)
            assert(fs.write(ws .. "/work.txt", "work\n"))

            -- Check both cards from the first card's workspace
            local out, code = dev(
                root,
                home,
                { "board", "check", first, second },
                ws,
                { DEV_AGENT = "t/runner/a" }
            )

            -- Check the refusal names the other workspace and nothing ran or was recorded
            testing.eq(code, 1, out)
            testing.ok(out:find("has its own workspace", 1, true), out)
            testing.eq(start_note_count(home), 0)
            testing.eq(#records_of(home, first), 0)
            testing.eq(#records_of(home, second), 0)
        end
    )

    testing.test("check --expect-fail records in a workspace not named for the card", function()
        -- Give a failing card a workspace not named for it
        local root, home, ws = workspace()
        local id = card_with(root, home, { "false" })

        -- Check the card expecting failure from that workspace
        local out, code = dev(root, home, { "board", "check", id, "--expect-fail" }, ws)

        -- Check the failure was recorded
        testing.eq(code, 0, out)
        testing.eq(#comments(home), 1)
    end)

    testing.test("check refuses an empty jj working-copy commit and names its parent", function()
        -- Give a card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)

        -- Read the parent change of the working copy
        local parent = jj(ws, "log", "-r", "@-", "--no-graph", "-T", "change_id"):match("^(%a+)")

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the parent and nothing was recorded
        testing.eq(code, 1, out)
        testing.ok(out:find("jj edit " .. parent, 1, true), out)
        testing.eq(out:find(board.NO_CHANGE, 1, true), nil, out)
        testing.eq(#comments(home), 0)
    end)

    testing.test(
        "check names the no-change label when the empty commit's parent is immutable",
        function()
            -- Give a card a workspace named for it, with an empty working copy on immutable trunk
            local root, home, ws = workspace()
            local id = card_with(root, home, { "true" })
            jj(ws, "workspace", "rename", id)
            local bare = support.tempdir()
            local quiet = { stdout = "null", stderr = "null", env = IDENT }
            must(dev_os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, quiet))
            jj(root, "git", "remote", "add", "origin", bare)
            jj(root, "bookmark", "create", "master", "-r", "@-")
            jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")

            -- Check the card from that workspace
            local out, code = dev(root, home, { "board", "check", id }, ws)

            -- Check the refusal names the label, gives no jj edit advice and nothing was recorded
            testing.eq(code, 1, out)
            testing.ok(
                out:find(`dev board label {id:sub(1, board.MIN_PREFIX)} {board.NO_CHANGE}`, 1, true),
                out
            )
            testing.eq(out:find("jj edit", 1, true), nil, out)
            testing.eq(#comments(home), 0)
        end
    )

    testing.test("check records a no-change card on an empty jj working-copy commit", function()
        -- Give a card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)

        -- Label the card as needing no change
        must(dev(root, home, { "board", "label", id, "+" .. board.NO_CHANGE }))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the result was recorded
        testing.eq(code, 0, out)
        testing.eq(#comments(home), 1)
    end)

    testing.test("check --expect-fail still runs on an empty jj working-copy commit", function()
        -- Give a failing card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "false" })
        jj(ws, "workspace", "rename", id)

        -- Check the card expecting failure from that workspace
        local out, code = dev(root, home, { "board", "check", id, "--expect-fail" }, ws)

        -- Check the failure was recorded
        testing.eq(code, 0, out)
        testing.eq(#comments(home), 1)
    end)

    testing.test(
        "in a jj workspace the working-copy commit is the commit, edits included",
        function()
            -- Give a card a workspace named for it
            local root, home, ws = workspace()
            local id = card_with(root, home, { "true" })
            jj(ws, "workspace", "rename", id)

            -- Edit a file in the workspace
            assert(fs.write(ws .. "/edited", "x"))

            -- Check the card from that workspace
            local out, code = dev(root, home, { "board", "check", id }, ws)
            testing.eq(code, 0, out)

            -- Check the record names the working-copy commit
            local want =
                jj(ws, "log", "-r", "@", "--no-graph", "-T", "commit_id ++ ' ' ++ change_id")
            local commit, change = want:match("^(%x+) (%a+)")
            testing.eq(
                comments(home)[1].body,
                expected_head(commit, change, "run", { "true" }) .. "\n1 pass -"
            )
            testing.ok(out:find(commit:sub(1, 12), 1, true), out)
        end
    )

    testing.test("in a jj workspace a row that edits files leaves nothing recorded", function()
        -- Give a card a workspace named for it, with a row that edits files
        local root, home, ws = workspace()
        local id = card_with(root, home, { "touch made" })
        jj(ws, "workspace", "rename", id)

        -- Edit a file in the workspace
        assert(fs.write(ws .. "/edited", "x"))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the run was refused and nothing was recorded
        testing.eq(code, 1, out)
        testing.ok(out:find("changed while the checks ran", 1, true), out)
        testing.eq(#comments(home), 0)
    end)
end

local DETACH_ROWS = { "dev --remote lint", "true", "dev --remote test" }

type DetachCheckOpts = {
    ---the card's checks, DETACH_ROWS when nil
    rows: { string }?,
    ---how the test job ended, passed when nil
    test_state: string?,
    ---the shell the fake `ci ps RUN --watch` runs, given the run id as $4
    watch: string?,
    ---the `--timeout` seconds
    timeout: string?,
    ---whether the check passes `--expect-fail`
    expect_fail: boolean?,
    ---the shell the fake `dev --remote --detach lint` runs, printing the id when nil
    lint_start: string?,
    ---the shell the fake `dev --remote --detach test` runs, printing the id when nil
    test_start: string?,
}

local function detach_check(opts)
    -- Give a card the rows
    local root, home = git_root({ ["tests/a_test.lua"] = "x\n" })
    local id = card_with(root, home, opts.rows or DETACH_ROWS)

    -- Make a bin directory and decide how the test job ends
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local state = opts.test_state or "passed"
    local code = state == "passed" and "0" or "3"

    -- Write a fake ci that lists jobs and reads their states
    local ci_script = table.concat({
        "#!/bin/sh",
        'case "$1" in',
        "-C)",
        '    case "$3" in',
        '    ps) echo "watch $4" >> "$CI_LOG"; ' .. (opts.watch or "exit 0") .. " ;;",
        [[    run) echo '{"jobs":[{"name":"lint"},{"name":"test"},{"name":"docs"}]}' ;;]],
        "    esac ;;",
        "ps)",
        '    case "$2" in',
        [[    8cb600) echo '{"status":"passed","jobs":[{"name":"lint","state":"passed","exit_code":0}]}' ;;]],
        [[    1f2e3d) echo '{"status":"]]
            .. state
            .. [[","jobs":[{"name":"test","state":"]]
            .. state
            .. [[","exit_code":]]
            .. code
            .. [[,"started_at":1796182084,"elapsed_secs":100}]}' ;;]],
        "    esac ;;",
        'logs) echo "logs $*" >> "$CI_LOG"; echo "output of $4" ;;',
        "esac",
        "",
    }, "\n")
    assert(fs.write(bin .. "/ci", ci_script), "write failed")

    -- Write a fake dev that starts rows detached
    local dev_script = table.concat({
        "#!/bin/sh",
        'echo "dev $*" >> "$CI_LOG"',
        'case "$2" in',
        "*detach*)",
        '    case "$3" in',
        "    lint) " .. (opts.lint_start or "echo 8cb600") .. " ;;",
        "    test) " .. (opts.test_start or "echo 1f2e3d") .. " ;;",
        "    esac ;;",
        "esac",
        "",
    }, "\n")
    assert(fs.write(bin .. "/dev", dev_script), "write failed")

    -- Make both fakes executable and point them at a fresh log
    must(dev_os.run({ "chmod", "755", bin .. "/ci", bin .. "/dev" }))
    local log = support.tempdir() .. "/ci.log"
    local env = { PATH = bin .. ":" .. dev_os.getenv("PATH"), CI_LOG = log, DEV_AGENT = "" }

    -- Build the check arguments from the options
    local args = { "board", "check", id }
    if opts.expect_fail then
        args[#args + 1] = "--expect-fail"
    end
    if opts.timeout then
        args[#args + 1] = "--timeout"
        args[#args + 1] = opts.timeout
    end

    -- Run the check and read back its records
    local out, status = dev(root, home, args, nil, env)
    local held = comments(home)
    return out, status, held[#held] and held[#held].body, fs.read(log) or "", #held
end

testing.test("check starts every ci row first and waits for them afterwards", function()
    -- Check a card with the standard rows and a plain one between them
    local out, code, body, log = detach_check({})
    testing.eq(code, 0, out)

    -- Check both ci rows were started before any wait
    local lint = log:find("dev --remote --detach lint", 1, true)
    local test = log:find("dev --remote --detach test", 1, true)
    local watch = log:find("watch ", 1, true)
    testing.ok(lint and test and watch and lint < watch and test < watch, log)

    -- Check the started row was announced before the plain row ran and the waits followed
    local started = out:find("started row 3 of 3 as ci run 1f2e3d", 1, true)
    testing.ok(started and started < out:find("running 2 of 3: true", 1, true), out)
    testing.ok(out:find("running 2 of 3: true", 1, true) < out:find("waiting on row 1", 1, true))

    -- Check the record has a result for every row
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "-" },
        { result = "pass", run_id = "1f2e3d" },
    })
end)

testing.test("a check with a failed row others report and record, and it fails", function()
    local out, code, body = detach_check({ test_state = "failed" })
    testing.eq(code, 1, out)
    testing.ok(out:find("1 pass 8cb600 dev --remote lint", 1, true), out)
    testing.ok(out:find("3 fail 1f2e3d dev --remote test", 1, true), out)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "-" },
        { result = "fail", run_id = "1f2e3d" },
    })
end)

testing.test("an expect-fail stays serial and starts no row detached", function()
    local out, _, _, log =
        detach_check({ rows = { "dev --remote lint", "true" }, expect_fail = true })
    testing.ok(not log:find("--detach", 1, true), log)
    testing.ok(out:find("running 1 of 2: dev --remote lint", 1, true), out)
    testing.ok(not out:find("started row", 1, true), out)
end)

testing.test("a row wait keeps time limit and a started row that outlives it times out", function()
    local out, code, body = detach_check({
        timeout = "2",
        test_state = "running",
        watch = [[case "$4" in 1f2e3d) sleep 30 ;; esac]],
    })
    testing.eq(code, 1, out)
    testing.eq(check.parse(body).rows[1], { result = "pass", run_id = "8cb600" })
    local last = check.parse(body).rows[3]
    testing.eq({ last.result, last.run_id }, { "timeout", "1f2e3d" })
end)

testing.test("a refused start records nothing, names the row and starts no more", function()
    local out, code, _, log, held = detach_check({
        lint_start = 'echo "error: fleet is draining"; exit 12',
    })
    testing.eq(code, 1, out)
    testing.eq(held, 0)
    testing.ok(out:find("The ci hub refused row 1 (dev --remote lint)", 1, true), out)
    testing.ok(not log:find("--detach test", 1, true), log)
end)

testing.test("a start that fails with no run id records the row as fail", function()
    local out, code, body = detach_check({ lint_start = "echo boom; exit 1" })
    testing.eq(code, 1, out)
    local rows = check.parse(body).rows
    testing.eq({ rows[1].result, rows[1].run_id }, { "fail", "-" })
    testing.eq({ rows[3].result, rows[3].run_id }, { "pass", "1f2e3d" })
end)

testing.test("a start that exits 0 with no run id records the row as pass", function()
    local out, code, body = detach_check({ lint_start = "true" })
    testing.eq(code, 0, out)
    testing.eq(check.parse(body).rows[1], { result = "pass", run_id = "-" })
end)

testing.test("a named row runs on its own without a plain test row", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
    })
    testing.eq(code, 0, out)
    testing.ok(log:find("dev --remote --detach test -- tests/a_test.lua", 1, true), log)
    testing.ok(not log:find("logs ", 1, true), log)
    testing.eq(#check.parse(body).rows, 2)
end)

testing.test("a named row runs on its own when the plain test row has no ci run id", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote test", "dev --remote test -- tests/a_test.lua" },
        test_start = "true",
    })
    testing.eq(code, 0, out)
    testing.ok(out:find("running 2 of 2: dev --remote test -- tests/a_test.lua", 1, true), out)
    testing.ok(log:find("dev --remote test -- tests/a_test.lua", 1, true), log)
    testing.ok(not log:find("logs ", 1, true), log)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "-" },
        { result = "pass", run_id = "-" },
    })
end)

testing.test("a named row with a dashed word runs on its own beside a plain test row", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote test", "dev --remote test -- --verbose tests/a_test.lua" },
    })
    testing.eq(code, 0, out)
    testing.eq(select(2, log:gsub("dev %-%-remote %-%-detach test", "")), 2, log)
    testing.eq(check.parse(body).rows, {
        { result = "pass", run_id = "1f2e3d" },
        { result = "pass", run_id = "1f2e3d" },
    })
end)

local function baseline_of(rows)
    local argvs = {}
    for i, row in ipairs(rows) do
        argvs[i] = check.argv(row)
    end
    return check.baseline(rows, argvs)
end

testing.test("the baseline drops the standard rows and keeps the rows a card adds", function()
    local both = { "rg -n x y", "dev --remote lint", "dev --remote test" }
    testing.eq(baseline_of(both).commands, { "rg -n x y" })
    testing.eq(baseline_of(both).skipped, 2)
    testing.eq(baseline_of({ "false", "! rg -n x y" }).skipped, 0)
end)

testing.test("the baseline keeps the standard test row when a new row is a test", function()
    -- List the standard rows and a named test row
    local rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- tests/a.lua" }

    -- Build their baseline
    local baseline = baseline_of(rows)

    -- Check the standard test row stays beside the named one
    testing.eq(baseline.commands, { "dev --remote test", "dev --remote test -- tests/a.lua" })
    testing.eq(baseline.skipped, 1)
end)

testing.test("the baseline keeps every row when the card adds none", function()
    -- List only the standard rows
    local rows = { "dev --remote lint", "dev --remote test" }

    -- Build their baseline
    local baseline = baseline_of(rows)

    -- Check every row stays and none is skipped
    testing.eq(baseline.commands, rows)
    testing.eq(baseline.skipped, 0)
end)

testing.test("a record names its trunk proof and parse reads it back", function()
    -- Record a failed row under a trunk proof
    local state = { commit = "abc123", change = "-", proof = "8af0e001@0123456789ab" }
    local rows = { { result = "fail", run_id = "-", run = "false" } }

    -- Parse the record back
    local record = check.parse(check.record(state, rows, true))
    testing.eq(record.proof, "8af0e001@0123456789ab")
    testing.eq(record.mode, "expect-fail")
    testing.eq(#record.rows, 1)

    -- Check a record without the proof parses to none
    testing.eq(check.parse(check.record(state, rows, true):gsub(" proof=%S+", "")).proof, nil)
end)

testing.test("expect-fail skips the standard rows when a landed card proves trunk", function()
    -- Commit a new file on top of the base
    local root, home, base = git_root()
    assert(fs.write(root .. "/next.txt", "x\n"))
    local function git(...)
        local argv =
            { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
        must(dev_os.run(argv, { stdout = "null" }))
    end
    git("add", "-A")
    git("commit", "-q", "-m", "next")

    -- A landed card in Release proves the parent commit
    local landed = card_with(root, home, { "true" })
    local note = "Landed commit " .. base .. " on trunk, run by x."
    must(dev(root, home, { "board", "note", landed, note }))
    support.place(support.board_file(home, "mine"), landed, support.COLUMN_NAME.RELEASE)

    -- The baseline runs only the new row and names the proof
    local id = card_with(root, home, { "false", "dev --remote lint", "dev --remote test" })
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    testing.eq(code, 0, out)
    testing.ok(out:find("1 fail - false", 1, true), out)
    testing.ok(out:find("left out 2 standard rows", 1, true), out)
    local proof = landed .. "@" .. base:sub(1, 12)
    testing.ok(out:find(proof, 1, true), out)

    -- The stored record carries the proof
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            local record = check.parse(card.comments[#card.comments].body)
            testing.eq(record.proof, proof)
            testing.eq(#record.rows, 1)
        end
    end
end)

testing.test("the claimant's note is found by the token that posted the claim", function()
    -- Build notes by author, body and kind
    local STATUS, DECISION = board.NoteKind.STATUS, board.NoteKind.DECISION
    local function note(who, body, kind)
        return { who = who, body = body, kind = kind }
    end

    -- Make a claim record and a reader of the notes after it
    local claim = note("agents", board.claim_record("r/one"), STATUS)
    local function noted(...)
        return board.noted_since_claim({ ... }, "r/one")
    end

    -- Check only the claimant's own plain note after the claim counts
    testing.eq(noted(note("agents", "built it")), nil)
    testing.eq(noted(claim), false)
    testing.eq(noted(claim, note("agents", "[runner agent] done")), true)
    testing.eq(noted(note("agents", "early"), claim), false)
    testing.eq(noted(claim, note("other", "built it")), false)
    testing.eq(noted(claim, note("agents", "ruled", DECISION)), false)
    testing.eq(noted(claim, note("agents", "dev-check: x", STATUS)), false)
    testing.eq(noted(claim, note("agents", "dev-review: x", STATUS)), false)
    testing.eq(noted(claim, note("agents", "old"), claim), false)
end)

testing.test("board.worked finds a note after a claim record and stops at the next one", function()
    -- Build notes by author, body and kind
    local STATUS, DECISION = board.NoteKind.STATUS, board.NoteKind.DECISION
    local function note(who, body, kind)
        return { who = who, body = body, kind = kind }
    end

    -- Make a claim record and a reader of the work after it
    local claim = note("agents", board.claim_record("r/one"), STATUS)
    local function worked(...)
        return board.worked({ ... }, "r/one")
    end

    -- Check only a plain note after the claim, before the next claim, counts as work
    testing.eq(worked(note("agents", "built it")), false)
    testing.eq(worked(claim), false)
    testing.eq(worked(claim, note("agents", "built it")), true)
    testing.eq(worked(claim, note("other", "built it")), false)
    testing.eq(worked(claim, note("agents", "ruled", DECISION)), false)
    testing.eq(worked(claim, note("agents", "dev-check: x", STATUS)), false)
    testing.eq(worked(claim, claim, note("agents", "built it")), true)
    testing.eq(
        worked(
            claim,
            note("agents", board.claim_record("r/two"), STATUS),
            note("agents", "built it")
        ),
        false
    )
    testing.eq(worked(claim, note("agents", "built it"), claim), true)
end)

local DEV_LOG = table.concat({
    "running tests",
    "PASS tests/lua/a_test.lua",
    "SKIP tests/lua/b_test.lua (every case skipped)",
    "FAIL tests/lua/c_test.lua",
    "TIMEOUT tests/lua/d_test.lua",
    "SIGSEGV tests/lua/e_test.lua",
    "> tests/lua/a_test.lua",
}, "\n")

local NEXTEST_LOG = table.concat({
    "        PASS [   0.016s] (1/2) ci agent::tests::step_title::should_x",
    "        FAIL [   0.020s] (2/2) ci agent::tests::step_title::should_y",
    "        PASS [   0.011s] (3/3) ci other::tests::ok",
}, "\n")

local LIBTEST_LOG = table.concat({
    "running 3 tests",
    "test tests::box_vs_box_stacks_should_hold_lua_numbers ... ok",
    "test tests::step_title::should_y ... FAILED",
    "test tests::slow_path ... ignored",
    "test result: FAILED. 1 passed; 1 failed; 1 ignored; finished in 0.01s",
}, "\n")

testing.test("a named test passes on a PASS or SKIP line", function()
    -- Name the two outcomes
    local PASS, FAIL = check.Result.PASS, check.Result.FAIL

    -- Check a PASS or SKIP line passes and a FAIL, TIMEOUT or SIGSEGV line fails
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/a_test.lua" })), PASS)
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/b_test.lua" })), PASS)
    testing.eq(
        (check.named_result(DEV_LOG, { "tests/lua/a_test.lua", "tests/lua/b_test.lua" })),
        PASS
    )
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/c_test.lua" })), FAIL)
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/d_test.lua" })), FAIL)
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/e_test.lua" })), FAIL)

    -- Check a failing name in a list gives its line as the reason
    local result, reason =
        check.named_result(DEV_LOG, { "tests/lua/a_test.lua", "tests/lua/c_test.lua" })
    testing.eq(result, FAIL)
    testing.eq(reason, "FAIL tests/lua/c_test.lua")
end)

testing.test("a TAP ok line passes a named row", function()
    local log = table.concat({
        "1..3",
        "ok 240 volume-restart-vm",
        "ok 241 volume-skip # skip no vm",
        "not ok 242 volume-broken",
    }, "\n")
    testing.eq((check.named_result(log, { "volume-restart-vm" })), check.Result.PASS)
    testing.eq((check.named_result(log, { "volume-skip" })), check.Result.PASS)
    testing.eq((check.named_result(DEV_LOG, { "tests/lua/a_test.lua" })), check.Result.PASS)
end)

testing.test("a TAP not ok line fails a named row", function()
    -- Build a TAP log with one ok line and one not ok line
    local log = table.concat({ "ok 1 fine", "not ok 2 volume-broken" }, "\n")

    -- Read the not ok name and see its line as the reason
    local result, reason = check.named_result(log, { "volume-broken" })
    testing.eq(result, check.Result.FAIL)
    testing.eq(reason, "not ok 2 volume-broken")

    -- Check a list holding it fails too
    testing.eq((check.named_result(log, { "fine", "volume-broken" })), check.Result.FAIL)
end)

testing.test("a named test matches whole nextest path segments", function()
    local PASS, FAIL, ERROR = check.Result.PASS, check.Result.FAIL, check.Result.ERROR
    testing.eq((check.named_result(NEXTEST_LOG, { "other::tests::ok" })), PASS)
    testing.eq((check.named_result(NEXTEST_LOG, { "other" })), PASS)
    testing.eq((check.named_result(NEXTEST_LOG, { "tests::ok" })), PASS)
    testing.eq((check.named_result(NEXTEST_LOG, { "step_title::should_y" })), FAIL)
    testing.eq((check.named_result(NEXTEST_LOG, { "step_title" })), FAIL)
    testing.eq((check.named_result(NEXTEST_LOG, { "should" })), ERROR)
    testing.eq((check.named_result(NEXTEST_LOG, { "tests::o" })), ERROR)
    testing.eq((check.named_result(NEXTEST_LOG, { "gent::tests" })), ERROR)
end)

testing.test("a libtest ok line passes the name it holds", function()
    local PASS, ERROR = check.Result.PASS, check.Result.ERROR
    local box = "box_vs_box_stacks_should_hold_lua_numbers"
    testing.eq((check.named_result(LIBTEST_LOG, { box })), PASS)
    testing.eq((check.named_result(LIBTEST_LOG, { "tests::" .. box })), PASS)
    testing.eq((check.named_result(LIBTEST_LOG, { "test" })), ERROR)
    testing.eq((check.named_result(LIBTEST_LOG, { "ok" })), ERROR)
end)

testing.test("a libtest FAILED line fails the name it holds", function()
    -- Name the failing outcome
    local FAIL = check.Result.FAIL

    -- Read the failing name and see its line as the reason
    local result, reason = check.named_result(LIBTEST_LOG, { "step_title::should_y" })
    testing.eq(result, FAIL)
    testing.eq(reason, "test tests::step_title::should_y ... FAILED")

    -- Check a list holding it fails too
    local both = { "box_vs_box_stacks_should_hold_lua_numbers", "step_title" }
    testing.eq((check.named_result(LIBTEST_LOG, both)), FAIL)
end)

testing.test("a libtest ignored line passes the name it holds", function()
    testing.eq((check.named_result(LIBTEST_LOG, { "slow_path" })), check.Result.PASS)
end)

testing.test("a libtest summary line names no test", function()
    -- Take a libtest summary line as the whole log
    local summary = "test result: ok. 3 passed; 0 failed; finished in 0.01s"

    -- Read the name test off it and see no result line names it
    local result, reason = check.named_result(summary, { "test" })
    testing.eq(result, check.Result.ERROR)
    testing.eq(reason, "no result line names test")

    -- Check a word from the summary is no name either
    testing.eq((check.named_result(summary, { "ok." })), check.Result.ERROR)
end)

testing.test("a named test missing from the log is an error", function()
    -- List a suite the log names and one it never names
    local missing = { "tests/lua/a_test.lua", "tests/lua/zzz_test.lua" }

    -- Read the list as an error that names the missing suite
    local result, reason = check.named_result(DEV_LOG, missing)
    testing.eq(result, check.Result.ERROR)
    testing.eq(reason:find("tests/lua/zzz_test.lua", 1, true) ~= nil, true)

    -- Read it as a failure when the rows are expected to fail
    result, reason = check.named_result(DEV_LOG, missing, true)
    testing.eq(result, check.Result.FAIL)
    testing.eq(reason:find("tests/lua/zzz_test.lua", 1, true) ~= nil, true)

    -- Read an empty log as an error
    testing.eq((check.named_result("", { "x" })), check.Result.ERROR)

    -- Let a failing suite win over a missing one
    local both = { "tests/lua/c_test.lua", "tests/lua/zzz_test.lua" }
    testing.eq((check.named_result(DEV_LOG, both)), check.Result.FAIL)

    -- Read a log of header lines alone as an error
    local header = table.concat({ "running tests", "> tests/lua/a_test.lua" }, "\n")
    testing.eq((check.named_result(header, { "tests/lua/a_test.lua" })), check.Result.ERROR)
end)

testing.test("a named directory reads every suite under it", function()
    -- Build a log of passing suites under two directories
    local PASS, FAIL = check.Result.PASS, check.Result.FAIL
    local lines =
        { "PASS tests/lua/a_test.lua", "SKIP tests/lua/b_test.lua", "PASS tests/bats/x.bats" }
    local passing = table.concat(lines, "\n")

    -- Check a directory passes when every suite under it passes
    testing.eq((check.named_result(passing, { "tests/lua" })), PASS)
    testing.eq((check.named_result(passing, { "tests" })), PASS)

    -- Check it fails when a suite under it fails
    testing.eq((check.named_result(DEV_LOG, { "tests/lua" })), FAIL)
    local failing = table.concat({ passing, "FAIL tests/lua/z_test.lua" }, "\n")
    testing.eq((check.named_result(failing, { "tests/lua" })), FAIL)

    -- Check a partial path is an error and a sibling directory passes
    testing.eq((check.named_result(passing, { "tests/lu" })), check.Result.ERROR)
    testing.eq((check.named_result(passing, { "tests/bats" })), PASS)
end)
