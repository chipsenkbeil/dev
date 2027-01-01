--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local check = require("@dev/board/check")
local cmd_board = require("@dev/cmd/board")
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local land = require("@dev/board/land")
local pombcomment = require("@dev/board/pombcomment")
local prose = require("@dev/prose")
local review = require("@dev/board/review")
local store = require("@dev/board/store")
local support = require("./support")

local has_jj = os.which("jj") ~= nil
local MULTILINE_PATTERN = [[ruling\.\n-\x20(?:[^\n]|\n\x20\x20)*?land\s+code]]
---Row forms an rg row accepts, which must split on whitespace alone.
local RG_ACCEPTED = {
    "rg -n foo.*bar file.txt",
    "rg -nx ^a$ file.txt",
    "rg -n colou?r file.txt",
    "rg -n (a|b)+ file.txt",
    "rg -n a|b file.txt",
    "rg -n a\\.b file.txt",
    "rg -n -- a|b file.txt",
    "rg -n -e ^a$ -e (b|c) file.txt",
    "rg --regexp a* file.txt",
    "rg -g *.lua word dir",
    "rg --glob *.lua --iglob *.md word dir",
    "! rg -n ^a.*$ file.txt",
    "rg -U -n " .. MULTILINE_PATTERN .. " README.md",
}
local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }
local TARGET_RUN = 'echo "target=[$CI_DEFAULT_TARGET]" >> "$CI_LOG"; echo "run 8cb600"; exit 0'
local TARGET_CONFIG = table.concat({
    "[ci]",
    'target = "plain-target"',
    'rust_target = "rust-target"',
    "",
}, "\n")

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

local function passing_ci_path()
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local script = table.concat({
        "#!/bin/sh",
        [[echo '{"status":"passed"}']],
        "",
    }, "\n")
    assert(fs.write(bin .. "/ci", script), "write failed")
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    return bin .. ":" .. os.getenv("PATH")
end

local function with_passing_ci(body)
    local saved = os.defaults.env.PATH
    os.defaults.env.PATH = passing_ci_path()
    local passed, err = pcall(body)
    os.defaults.env.PATH = saved
    assert(passed, err)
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

local function outcome_args(args, ready, rows)
    if not ready then
        args[#args + 1] = "--done-when"
        args[#args + 1] = "a"
        return args
    end
    for index, outcome in ipairs(support.READY_OUTCOMES) do
        local ending = board.JUDGEMENT
        if index > 1 and rows and rows[1] then
            ending = board.CHECK_OPEN .. rows[1] .. ")"
        end
        args[#args + 1] = "--done-when"
        args[#args + 1] = (outcome.name:gsub("%(check: .*%)$", (ending:gsub("%%", "%%%%"))))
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
        }, ready, rows)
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
        must(os.run(argv, { stdout = "null" }))
    end

    -- Commit the whole sandbox as the base
    must(os.run({ "git", "init", "-q", root }, { stdout = "null" }))
    git("add", "-A")
    git("commit", "-q", "-m", "base")

    -- Read the commit the checks run at
    local head = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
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

test("a row is split into words and a shell character is refused", function()
    -- Split a row into words
    eq(check.argv("dev --remote  lint"), { "dev", "--remote", "lint" })

    -- Refuse every row that only a shell reads
    for _, row in ipairs({
        "a; b",
        "a | b",
        "a && b",
        "echo $(x)",
        "echo `x`",
        "a > f",
        "a\nb",
        "a 'b\nc'",
    }) do
        local argv, why = check.argv(row)
        eq(argv, nil, row)
        ok(why:find("only a shell reads", 1, true), why)
    end

    -- Refuse a blank row
    eq(check.argv("  "), nil)
end)

test("checks refuses a row with a shell character", function()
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
        "*",
        "?",
        "!",
        "\n",
    }) do
        local row = "grep a" .. char .. "b"
        ok(check.refusal(row):find("only a shell reads", 1, true), row)
        eq(check.argv(row), nil, row)
    end
    eq(check.refusal("! rg -q a b"), nil)
    eq(check.argv("! rg -q a b"), { "rg", "-q", "a", "b" })
    ok(check.refusal("! grep a|b"), "a negated row keeps the refusal")
    ok(check.refusal("grep -n a*b file"), "a non-rg row with a star keeps the refusal")
    ok(check.refusal("grep -n a*b file"):find("rg -g", 1, true), "and its hint")
end)

test("an rg row lets regex and glob characters through in its pattern and glob words", function()
    for _, row in ipairs(RG_ACCEPTED) do
        eq(check.refusal(row), nil, row)
        ok(check.argv(row), row)
    end
end)

test("a row that trunk accepted splits into the words a whitespace split gives", function()
    for _, row in ipairs(RG_ACCEPTED) do
        local want = {}
        for word in row:gsub("^! ", ""):gmatch("%S+") do
            want[#want + 1] = word
        end
        eq(check.argv(row), want, row)
    end
    eq(check.argv("rg -U -n " .. MULTILINE_PATTERN .. " README.md")[4], MULTILINE_PATTERN)
end)

test("a single-quoted part of a row is one word taken as written", function()
    eq(check.argv("rg -n -F 'a b' f"), { "rg", "-n", "-F", "a b", "f" })
    eq(check.argv("echo a'b c'd"), { "echo", "ab cd" })
    eq(check.argv("echo ''"), { "echo", "" })
    eq(check.argv([[jq -e '.a == "b"' FILE]]), { "jq", "-e", '.a == "b"', "FILE" })
    eq(check.argv([[echo 'a;b|c\d"e']]), { "echo", [[a;b|c\d"e]] })
    eq(check.argv("rg -n -F 'Option<string>' src"), { "rg", "-n", "-F", "Option<string>", "src" })
    eq(check.argv("'rg' -n -e '|' src"), { "rg", "-n", "-e", "|", "src" })
    eq(check.argv("! rg -n 'a b' f"), { "rg", "-n", "a b", "f" })
    eq(check.words("a'b c'd e"), { "ab cd", "e" })
end)

test("a quoted rg row searches for text with a space, a quote and a less-than sign", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/a.txt", 'x a "b" <c y\n'))
    local function ran(row)
        local argv = assert(check.argv(row))
        return check.run({ root = root, run = row, argv = argv, seconds = 30 }).result
    end
    eq(ran([[rg -c -F 'a "b" <c' a.txt]]), "pass")
    eq(ran([[rg -c -F 'a "b" <d' a.txt]]), "fail")
end)

test("a row still refuses a shell character outside its single quotes", function()
    for _, row in ipairs({
        "echo 'a b'; true",
        "echo 'a' | cat",
        "echo 'a'\\b",
        [[echo 'a'"b"]],
        "rg -n 'a' | head",
        "rg |",
        "rg -n a<b 'c d'",
    }) do
        local why = check.refusal(row)
        ok(why and why:find("only a shell reads", 1, true), row)
        eq(check.argv(row), nil, row)
    end
end)

test("a row that ends inside a single quote is refused", function()
    for _, row in ipairs({ "rg -n 'a b file", "echo ab'", "rg -n -F 'a", "rg -n a'b file" }) do
        local why = check.refusal(row)
        ok(why and why:find("ends inside a single quote", 1, true), row)
        eq(check.argv(row), nil, row)
    end
end)

test("a refusal prints the row as written and says a single quote passes the character", function()
    local why = check.refusal([[grep -n a\b docs]])
    ok(why:find([["grep -n a\b docs"]], 1, true), why)
    ok(not why:find([[\\]], 1, true), why)
    ok(why:find("single-quoted word passes the character to the command as written", 1, true), why)
    local quoted = check.refusal([[grep -n a"b docs]])
    ok(quoted:find([["grep -n a"b docs"]], 1, true), quoted)
    ok(check.refusal("a\nb"):find("a\\nb", 1, true), "a line break stays on one line")

    -- Print a quoted row as written in the dotted-run, the not-on-PATH and the rg path messages
    local dotted = check.refusal([[a.b.c 'x\y "z"']])
    ok(dotted:find([["a.b.c 'x\y "z"'"]], 1, true), dotted)
    local root = support.tempdir()
    local missing = check.unrunnable([[rg -n -F 'a\b "c"' missing.txt]], root)
    ok(missing:find([["rg -n -F 'a\b "c"' missing.txt"]], 1, true), missing)
    ok(missing:find("single quotes", 1, true), missing)
    local off_path = check.unrunnable([[no-such-tool-xyz 'a\b']], root)
    ok(off_path:find([["no-such-tool-xyz 'a\b'"]], 1, true), off_path)
end)

test("an rg pattern with regex characters reaches rg as one word", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/a.txt", "foo\nbar\n"))
    eq(check.argv("rg -c ^(foo|bar)$ a.txt"), { "rg", "-c", "^(foo|bar)$", "a.txt" })
    eq(check.argv("rg -g *.txt o+ ."), { "rg", "-g", "*.txt", "o+", "." })
    local function ran(row)
        local argv = assert(check.argv(row))
        return check.run({ root = root, run = row, argv = argv, seconds = 30 }).result
    end
    eq(ran("rg -c ^(foo|bar)$ a.txt"), "pass")
    eq(ran("rg -c ^(foo|baz)$x a.txt"), "fail")
    eq(ran("rg -g *.txt -c foo ."), "pass")
end)

test("an rg row still refuses a lone bar, shell characters and a glob in a path", function()
    for _, row in ipairs({
        "rg |",
        "rg -n a | head",
        "rg -n a; true",
        "rg -n a&b file",
        "rg -n a<b file",
        "rg -n a>b file",
        "rg -n a`b file",
        'rg -n a"b file',
        "rg -n a!b file",
        "rg -n a\nb file",
        "rg -n word src/*.lua",
        "rg -n word src/$X",
        "rg -f p* file",
        "rg --color nev*r word file",
        "rg -n -e a b|c file",
    }) do
        local why = check.refusal(row)
        ok(why and why:find("only a shell reads", 1, true), row)
        eq(check.argv(row), nil, row)
    end
    ok(check.refusal("rg -n word src/*.lua"):find("rg -g", 1, true))
end)

test("checks refuses a dotted first word", function()
    local why = check.refusal("dev.--remote.lint")
    ok(why:find("dev.--remote.lint", 1, true), why)
    ok(check.refusal("! dev.--remote.lint"))
    eq(check.argv("dev.--remote.lint"), nil)
    eq(check.refusal("tests/a.b.sh x"), nil)
    eq(check.refusal("rg a.b.c file"), nil)
    eq(check.refusal("dev --remote lint"), nil)
end)

test("checks refuses a bare test name", function()
    local why = check.refusal("dev --remote test parse")
    ok(why:find("dev --remote test -- parse", 1, true), why)
    ok(check.refusal("! dev --remote test parse"))
    ok(check.refusal("dev test --remote parse"))
    eq(check.refusal("dev --remote lint -v"), nil)
    eq(check.refusal("dev --remote lint -vvv"), nil)
    eq(check.refusal("dev --remote lint --verbose"), nil)
    eq(check.refusal("dev --remote lint -C sub"), nil)
    ok(check.refusal("dev -C sub --remote test parse"))
    ok(check.refusal("dev test parse --remote"))
    eq(check.refusal("dev test parse"), nil)
    eq(check.refusal("dev --remote test"), nil)
    eq(check.refusal("dev --remote test -- parse"), nil)
    eq(check.refusal("dev --remote lint"), nil)
    eq(check.refusal("rg -q parse tests/lua/a_test.lua"), nil)
end)

test("a negated row passes on no match, fails on a match and fails as an error", function()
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
    eq(row.result, "pass")
    eq(row.code, 1)

    -- Fail it when something matches
    row = ran("! grep -q needle hit.txt")
    eq(row.result, "fail")
    ok(row.tail:find("A match was found.", 1, true), row.tail)

    -- Fail it as an error when the file is absent
    row = ran("! grep -q needle absent.txt")
    eq(row.result, "fail")
    eq(row.code, 2)
    ok(row.tail:find("is an error", 1, true), row.tail)

    -- Drop the bang from the argv and refuse it anywhere but first
    eq(check.argv("! grep -q needle miss.txt"), { "grep", "-q", "needle", "miss.txt" })
    for _, bad in ipairs({ "grep ! needle miss.txt", "! grep -q ! miss.txt", "!grep x y" }) do
        local argv, why = check.argv(bad)
        eq(argv, nil, bad)
        ok(why:find("only a shell reads", 1, true), why)
    end
    eq(check.argv("!"), nil)
end)

local USER_TOKENS = table.concat({
    "[board.pomb]",
    'token = "env:DEV_TEST_POMB_TOKEN"',
    'lead_token = "env:DEV_TEST_LEAD_TOKEN"',
    "",
}, "\n")

---The variables each row probes with printenv.
local PROBED =
    { "DEV_BOARD_TOKEN", "DEV_TEST_POMB_TOKEN", "DEV_TEST_LEAD_TOKEN", "DEV_TEST_UNRELATED" }

local function token_root()
    -- Let the project file name the unrelated variable, which a project file must not do
    return support.sandbox({
        [".dev/config.toml"] = '[board.pomb]\ntoken = "env:DEV_TEST_UNRELATED"\n',
    }, {})
end

local function with_held_tokens(body)
    local held = {
        DEV_BOARD_TOKEN = "secret-for-test",
        DEV_TEST_POMB_TOKEN = "secret-for-test",
        DEV_TEST_LEAD_TOKEN = "secret-for-test",
        DEV_TEST_UNRELATED = "kept-for-test",
    }
    support.with_user_config(USER_TOKENS, function()
        support.with_vars(held, body)
    end)
end

test("a row run never sees DEV_BOARD_TOKEN or the variable an env: token names", function()
    -- Run printenv for each variable while the fake tokens are set
    local root = token_root()
    local rows = {}
    with_held_tokens(function()
        for _, name in ipairs(PROBED) do
            local run = "printenv " .. name
            rows[name] =
                check.run({ root = root, run = run, argv = assert(check.argv(run)), seconds = 30 })
        end
    end)

    -- Fail printenv for each token name, which it does when the variable is gone
    eq(rows.DEV_BOARD_TOKEN.code, 1)
    eq(rows.DEV_TEST_POMB_TOKEN.code, 1)
    eq(rows.DEV_TEST_LEAD_TOKEN.code, 1)

    -- Keep a variable that holds no token
    eq(rows.DEV_TEST_UNRELATED.code, 0)
    ok(rows.DEV_TEST_UNRELATED.tail:find("kept-for-test", 1, true), rows.DEV_TEST_UNRELATED.tail)
end)

test("a detached row start never sees DEV_BOARD_TOKEN or the env: token variable", function()
    -- Start printenv for each variable while the fake tokens are set
    local root = token_root()
    local rows = {}
    with_held_tokens(function()
        for _, name in ipairs(PROBED) do
            local run = "printenv " .. name
            local _, row = check.start({
                root = root,
                run = run,
                argv = assert(check.argv(run)),
                seconds = 30,
            })
            rows[name] = row
        end
    end)

    -- Fail printenv for each token name, which it does when the variable is gone
    eq(rows.DEV_BOARD_TOKEN.code, 1)
    eq(rows.DEV_TEST_POMB_TOKEN.code, 1)
    eq(rows.DEV_TEST_LEAD_TOKEN.code, 1)

    -- Pass a variable that holds no token
    eq(rows.DEV_TEST_UNRELATED.code, 0)
end)

test("a grouped ci run never sees DEV_BOARD_TOKEN or the env: token variable", function()
    -- Put a ci that prints the variables it holds ahead of the real one
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local script = table.concat({
        "#!/bin/sh",
        'echo "t=[$DEV_BOARD_TOKEN] e=[$DEV_TEST_POMB_TOKEN] l=[$DEV_TEST_LEAD_TOKEN] o=[$DEV_TEST_UNRELATED]"',
        "exit 3",
        "",
    }, "\n")
    assert(fs.write(bin .. "/ci", script), "write failed")
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    local root = token_root()
    local saved = os.defaults.env.PATH
    os.defaults.env.PATH = bin .. ":" .. os.getenv("PATH")
    local rows
    local passed, err = pcall(function()
        with_held_tokens(function()
            rows = check.run_group({
                root = root,
                plan = { rows = { { index = 1, run = "dev --remote test" } }, args = {} },
                seconds = 30,
            })
        end)
    end)
    os.defaults.env.PATH = saved
    assert(passed, err)

    -- Show empty brackets for each token variable and the value of the other one
    eq(rows[1].tail, "t=[] e=[] l=[] o=[kept-for-test]")
end)

test("a row naming a command off PATH is unrunnable", function()
    local root = support.tempdir()
    local why = check.unrunnable("no-such-tool-xyz --flag", root)
    ok(why:find("not on PATH", 1, true), why)
    ok(check.unrunnable("! no-such-tool-xyz", root))
    eq(check.unrunnable("true", root), nil)
end)

test("an rg row with a word that is no path is unrunnable", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/a.txt", "x\n"))
    local why = check.unrunnable("rg -n two words a.txt", root)
    ok(why:find('"words"', 1, true), why)
    eq(check.unrunnable("rg -n word a.txt", root), nil)
    eq(check.unrunnable("! rg -n word a.txt", root), nil)
    eq(check.unrunnable("rg -g a.txt word a.txt", root), nil)
    eq(check.unrunnable("rg -e word a.txt", root), nil)
    eq(check.unrunnable("rg -n -- word a.txt", root), nil)
    eq(check.unrunnable("rg --color never word a.txt", root), nil)
    ok(check.unrunnable("rg -- word missing.txt", root))
    ok(check.unrunnable("rg word missing.txt", root))
end)

test("an rg row whose quoted pattern holds a space is runnable when its path exists", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/a.txt", "x\n"))
    eq(check.unrunnable("rg -n -F 'two words' a.txt", root), nil)
    eq(check.unrunnable("! rg -n 'two words' a.txt", root), nil)
    ok(check.unrunnable("rg -n -F 'two words' missing.txt", root))
end)

test("a row holding a glob character is refused with a reason naming rg -g", function()
    local root = support.tempdir()
    local star = check.refusal("rg -n word src/*.lua")
    ok(star:find("rg -g", 1, true), star)
    local brace = check.unrunnable("rg -n word src/{a,b}.lua", root)
    ok(brace:find("rg -g", 1, true), brace)
    local plain = check.unrunnable("rg -n word missing.txt", root)
    ok(not plain:find("rg -g", 1, true), plain)
end)

test("a row whose rg exits 2 is an error with rg's stderr", function()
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
    eq(row.result, "error")
    eq(row.code, 2)
    ok(row.tail:find("absent.txt", 1, true), row.tail)
end)

test("board check prints the row error and rg's stderr for an rg exit 2", function()
    -- Give a card an rg row with a bad pattern
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = card_with(root, home, { "rg [ a.txt" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })

    -- Check the run failed with the row error, rg's stderr and an error record
    ok(code ~= 0, out)
    ok(out:find("rg exited 2", 1, true), out)
    ok(out:find("regex parse error", 1, true), out)
    eq(check.parse(comments(home)[1].body).rows[1].result, "error")
end)

test("board checks refuses an unrunnable row and keeps the old rows", function()
    -- Give a card one runnable row
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = card_with(root, home, { "true" })

    -- Refuse a row naming a command off PATH
    local out, code = dev(root, home, { "board", "checks", id, "no-such-tool-xyz" })
    ok(code ~= 0, out)
    ok(out:find("not on PATH", 1, true), out)

    -- Refuse an rg row with a word that is no path
    out, code = dev(root, home, { "board", "checks", id, "rg two words a.txt" })
    ok(code ~= 0, out)
    ok(out:find('"words"', 1, true), out)
end)

test("a dev test row naming a missing suite is unrunnable", function()
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/tests/lua", { parents = true }))
    assert(fs.write(root .. "/tests/lua/a_test.lua", "x\n"))
    local why = check.unrunnable("dev --remote test -- tests/lua/b_test.lua", root)
    ok(why:find('"tests/lua/b_test.lua"', 1, true), why)
    ok(why:find("names no suite in the workspace", 1, true), why)
    ok(check.unrunnable("dev test -- tests/lua/a_test.lua tests/nope", root))
    ok(check.unrunnable("! dev --local test -- ./missing/", root))
    eq(check.unrunnable("dev --remote test -- tests/lua/a_test.lua", root), nil)
    eq(check.unrunnable("dev --remote test -- ./tests/lua/", root), nil)
    eq(check.unrunnable("dev --remote test", root), nil)
    eq(check.unrunnable("dev --remote lint -- missing", root), nil)
end)

test("a dev test row naming a bare test name is runnable", function()
    local root = support.tempdir()
    local row = "dev --remote test -- ui_layout_should_equal_the_love2d_golden"
    eq(check.unrunnable(row, root), nil)
end)

test("a dev test row naming a missing path is still refused", function()
    local root = support.tempdir()
    local why = check.unrunnable("dev --remote test -- tests/lua/x_test.lua", root)
    ok(why:find('"tests/lua/x_test.lua"', 1, true), why)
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
        "b (check: " .. row .. ")",
        "--done-when",
        "c (check: " .. row .. ")",
        "--checks",
        row,
    })
    return assert(out:match("added (%x+)"), out)
end

test("move ready refuses a card whose rg row names a missing path", function()
    -- Make a Ready candidate whose rg row names a file
    local root, home = git_root({ ["a.txt"] = "x\n" })
    local id = ready_candidate(root, home, "rg -n x a.txt")

    -- Delete that file
    assert(fs.remove(root .. "/a.txt"))

    -- Try to move the card to Ready
    local out, code = dev(root, home, { "board", "move", id, "ready" })

    -- Check the move was refused and names the missing path
    eq(code, 1, out)
    ok(out:find("has a checks row that cannot run and cannot enter Ready.", 1, true), out)
    ok(out:find('gives rg the word "a.txt"', 1, true), out)
end)

test("move ready refuses a card whose dev test row names a missing suite", function()
    -- Make a Ready candidate whose dev test row names a suite
    local root, home = git_root({ ["tests/a_test.lua"] = "x\n" })
    local id = ready_candidate(root, home, "dev --remote test -- tests/a_test.lua")

    -- Delete that suite
    assert(fs.remove(root .. "/tests/a_test.lua"))

    -- Try to move the card to Ready
    local out, code = dev(root, home, { "board", "move", id, "ready" })

    -- Check the move was refused and names the missing suite
    eq(code, 1, out)
    ok(out:find("has a checks row that cannot run and cannot enter Ready.", 1, true), out)
    ok(out:find("names no suite in the workspace", 1, true), out)
end)

test("the reserved prefix is found whatever its case and leading space", function()
    ok(board.reserved("dev-check: commit=x"))
    ok(board.reserved("  DEV-CHECK: x"))
    eq(board.reserved("Tests pass, dev-check: fine"), false)
end)

test(
    "a body that starts the way a land note does is reserved, whatever its case and space",
    function()
        -- Check each form of land note is reserved
        ok(board.reserved("Landed commit abc123 on trunk, run by x."))
        ok(board.reserved("  LANDED COMMIT ABC123 (change z) on trunk."))
        ok(board.reserved("landed abc123 on dev/main"))
        ok(
            board.reserved(
                "Landed change kxy, run by x. Trunk could not be read after the land, so."
            )
        )

        -- Check prose that only mentions a landing is free
        eq(board.reserved("We landed commit abc123 yesterday"), false)
        eq(board.reserved("Landed commit zzz is missing"), false)
        eq(board.reserved("Landed change kxy, run by x."), false)
    end
)

local BARE_CONFIG = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "[board.lint]",
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

test("check refuses a card with no bare row before it runs any row", function()
    -- Give a card rows when the config demands a bare one
    local root, home =
        git_root({ [".dev/config.toml"] = BARE_CONFIG, ["tests/a_test.lua"] = "x\n" })
    local id = card_with(root, home, { "true", "dev --remote test -- tests/a_test.lua" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })

    -- Check it was refused before any row ran
    eq(code, 1, out)
    ok(out:find("lacks the bare row dev --remote test and cannot be checked.", 1, true), out)
    ok(not out:find("1 pass", 1, true), out)
    eq(#comments(home), 0)
end)

test("check refuses a bare_rows that is not a list of commands", function()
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
    eq(code, 1, out)
    ok(out:find("`bare_rows` setting of `[board.lint]` must be a list", 1, true), out)
end)

test("check records each row and the commit, and the run is clean in git", function()
    -- Give a card one passing and one failing row
    local root, home, head = git_root()
    local id = card_with(root, home, { "true", "false" })

    -- Check the card and read what it printed
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)
    ok(out:find("1 pass - true", 1, true) and out:find("2 fail - false", 1, true), out)
    ok(out:find("recorded on " .. id .. " at commit " .. head:sub(1, 12), 1, true), out)

    -- Check the recorded comment
    local body = comments(home)[1].body
    eq(
        body,
        table.concat({
            expected_head(head, "-", "run", { "true", "false" }),
            "1 pass -",
            "2 fail -",
        }, "\n")
    )
    eq(comments(home)[1].kind, "status")

    -- Fix the rows and check again
    must(dev(root, home, { "board", "checks", id, "true" }))
    out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)
    eq(#comments(home), 2)
end)

test("check records the ci run id each row printed", function()
    -- Give a card two rows that print ci run ids
    local root, home, head = git_root()
    local id = card_with(root, home, { "echo run 8cb600", "echo run 1f2e3d" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)
    ok(out:find("1 pass 8cb600 echo run 8cb600", 1, true), out)
    ok(out:find("2 pass 1f2e3d echo run 1f2e3d", 1, true), out)

    -- Check the record keeps each run id
    local record = check.parse(comments(home)[1].body)
    eq(record.commit, head)
    eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "1f2e3d" },
    })
end)

test("check records each passed row as a partial record before the next row", function()
    -- Make a repo to hold the card
    local root, home, head = git_root()

    -- Give a card two passing rows and a failing one
    local rows = { "true", "echo run 8cb600", "false" }
    local id = card_with(root, home, rows)

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check a partial record followed each pass and the run record closed the list
    local held = all_comments(home)
    eq(#held, 3)
    eq(held[1].body, expected_head(head, "-", "partial", { rows[1] }) .. "\n1 pass -")
    eq(
        held[2].body,
        table.concat({
            expected_head(head, "-", "partial", { rows[1], rows[2] }),
            "1 pass -",
            "2 pass 8cb600",
        }, "\n")
    )
    eq(
        held[3].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass -",
            "2 pass 8cb600",
            "3 fail -",
        }, "\n")
    )
end)

test("a rerun at the same commit skips passed rows and names them", function()
    -- Give a card two ci rows and a row behind a gate
    local root, home, head = git_root()
    local rows = { "echo run 8cb600", "echo run 1f2e3d", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Rerun with the gate open
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    eq(code, 0, out)
    ok(out:find("Row 1 of 3 passed in ci run 8cb600 at this commit", 1, true), out)
    ok(out:find("Row 2 of 3 passed in ci run 1f2e3d at this commit", 1, true), out)
    ok(not out:find("running 1 of 3", 1, true), out)
    ok(not out:find("running 2 of 3", 1, true), out)
    ok(out:find("running 3 of 3", 1, true), out)

    -- Check the record keeps the earlier run ids
    local held = comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass 8cb600",
            "2 pass 1f2e3d",
            "3 pass -",
        }, "\n")
    )
end)

test("check --rows runs only the named row and records the others as not-run", function()
    -- Give a card three rows
    local root, home, head = git_root()
    local rows = { "true", "echo run 8cb600", "false" }
    local id = card_with(root, home, rows)

    -- Check the second row alone
    local out, code = dev(root, home, { "board", "check", id, "--rows", "2" })
    eq(code, 0, out)
    ok(out:find("running 2 of 3", 1, true), out)
    ok(not out:find("running 1 of 3", 1, true), out)
    ok(not out:find("running 3 of 3", 1, true), out)

    -- Check the record is a partial one with a not-run row for each other place
    local held = all_comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "partial", rows),
            "1 not-run -",
            "2 pass 8cb600",
            "3 not-run -",
        }, "\n")
    )
end)

test("check --rows skips a named row that already passed at the commit", function()
    -- Pass the first row alone while the gate row stays unrun
    local root, home, head = git_root()
    local rows = { "echo run 8cb600", "true", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)
    local out, code = dev(root, home, { "board", "check", id, "--rows", "1" })
    eq(code, 0, out)

    -- Name the first and third rows with the gate open
    out, code = dev(root, home, { "board", "check", id, "--rows", "1,3" }, nil, { GATE_OPEN = "1" })
    eq(code, 0, out)
    ok(out:find("Row 1 of 3 passed in ci run 8cb600 at this commit", 1, true), out)
    ok(out:find("running 3 of 3", 1, true), out)
    ok(not out:find("running 1 of 3", 1, true), out)
    ok(not out:find("running 2 of 3", 1, true), out)

    -- Check the record leaves the second row not-run
    local held = all_comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "partial", rows),
            "1 pass 8cb600",
            "2 not-run -",
            "3 pass -",
        }, "\n")
    )
end)

test("check --rows records a failing named row and leaves the others not-run", function()
    -- Give a card three rows whose second fails
    local root, home, head = git_root()
    local rows = { "true", "false", "true" }
    local id = card_with(root, home, rows)

    -- Check the failing row alone
    local out, code = dev(root, home, { "board", "check", id, "--rows", "2" })
    eq(code, 1, out)

    -- Check the record holds the failure and no run of the others
    local held = all_comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "partial", rows),
            "1 not-run -",
            "2 fail -",
            "3 not-run -",
        }, "\n")
    )
end)

test("check --rows refuses a bad row list before any row runs", function()
    -- Give a card three rows
    local root, home = git_root()
    local id = card_with(root, home, { "true", "true", "true" })

    -- Check each bad list is a usage error that ran nothing
    for _, list in ipairs({ "4", "1,1", "x", "0", "1," }) do
        local out, code = dev(root, home, { "board", "check", id, "--rows", list })
        eq(code, 2, out)
        ok(not out:find("running", 1, true), out)
    end
    local out, code = dev(root, home, { "board", "check", id, "--rows", "4" })
    ok(out:find("names row 4, and card " .. id .. " has 3 rows", 1, true), out)
    eq(#all_comments(home), 0)

    -- Check each flag and a second card that --rows cannot join is refused
    for _, extra in ipairs({
        { "--run", "8cb600" },
        { "--run", "8cb600", "--row", "1" },
        { "--expect-fail" },
        { id },
    }) do
        local args = { "board", "check", id, "--rows", "1", table.unpack(extra) }
        out, code = dev(root, home, args)
        eq(code, 2, out)
        ok(out:find("--rows", 1, true), out)
    end
    eq(#all_comments(home), 0)
end)

test("a full check after check --rows keeps the passed row and lands on its own record", function()
    -- Pass the first row alone
    local root, home, head = git_root()
    local rows = { "echo run 8cb600", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)
    local out, code = dev(root, home, { "board", "check", id, "--rows", "1" })
    eq(code, 0, out)

    -- Check land finds no run in the partial record
    local partial = comments(home)
    eq(#partial, 0)
    local record = check.parse(all_comments(home)[1].body)
    eq(record.mode, check.Mode.PARTIAL)
    local state = { commit = head, change = record.change }
    local problem = land.checks_problem(all_comments(home), state, rows)
    ok(problem and problem:find("No run", 1, true), problem)

    -- Run the whole check, which keeps the passed row
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    eq(code, 0, out)
    ok(out:find("Row 1 of 2 passed in ci run 8cb600 at this commit", 1, true), out)
    ok(not out:find("running 1 of 2", 1, true), out)
    local held = comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, record.change, "run", rows),
            "1 pass 8cb600",
            "2 pass -",
        }, "\n")
    )
    eq(land.checks_problem(all_comments(home), state, rows), nil)
end)

test("a rerun at a new commit runs every row", function()
    -- Give a card two ci rows and a row behind a gate
    local root, home = git_root()
    local rows = { "echo run 8cb600", "echo run 1f2e3d", "printenv GATE_OPEN" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Move the head with an empty commit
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

    -- Rerun with the gate open and check every row ran again
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    eq(code, 0, out)
    ok(out:find("running 1 of 3", 1, true), out)
    ok(out:find("running 2 of 3", 1, true), out)
    ok(out:find("running 3 of 3", 1, true), out)
    ok(not out:find("so it is skipped", 1, true), out)
end)

test("a rerun skips no row once the card's rows changed", function()
    -- Give a card a passing and a failing row
    local root, home = git_root()
    local id = card_with(root, home, { "true", "false" })

    -- Fail the first run
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Replace the rows
    must(dev(root, home, { "board", "checks", id, "echo run 8cb600", "true" }))

    -- Rerun and check no row was skipped
    local out
    out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)
    ok(not out:find("so it is skipped", 1, true), out)
end)

test("resume keeps rows of one shared ci run all or none", function()
    local state = { commit = string.rep("a", 40), change = "-" }
    local commands = { "true", "dev --remote lint", "dev --remote test" }
    local partial = {
        body = check.record(state, {
            { run = commands[1], run_id = "-", result = "pass" },
            { run = commands[2], run_id = "8cb600", result = "pass" },
        }, check.Mode.PARTIAL),
    }
    eq(#check.resume({ partial }, state.commit, commands, {}), 2)
    eq(#check.resume({ partial }, state.commit, commands, { 2, 3 }), 1)
    eq(#check.resume({ partial }, string.rep("b", 40), commands, {}), 0)
end)

test("resume keeps a passed row after a failed one", function()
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
    eq(kept[1], nil)
    eq(kept[2].result, "pass")
    eq(kept[3].run_id, "8cb600")
end)

test("resume drops every passed row of a run that did not end passed", function()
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
    local kept = check.resume({ run }, state.commit, commands, {}, function(run_id: string)
        asked[#asked + 1] = run_id
        return run_id == "9dd700"
    end)

    -- Check the failed run's rows are dropped and each run was asked once
    eq(kept[1], nil)
    eq(kept[2], nil)
    eq(kept[3].run_id, "9dd700")
    eq(asked, { "8cb600", "9dd700" })
end)

test("resume trusts a passed row that holds a ci run when no check is given", function()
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
    eq(kept[1].run_id, "8cb600")
    eq(kept[1].result, "pass")
end)

test("resume keeps a passed row that holds no ci run without asking", function()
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
    eq(kept[1].result, "pass")
end)

test("resume keeps a row past an unrun row", function()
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
    eq(kept[1].result, "pass")
    eq(kept[2], nil)
    eq(kept[3].run_id, "8cb600")
end)

test("a partial record marks unrun rows as not run", function()
    -- Give a card a row that fails between two that pass
    local root, home, head = git_root()
    local rows = { "true", "false", "echo run 8cb600", "false" }
    local id = card_with(root, home, rows)

    -- Check the card
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Check the second record marks the failed row as not run
    local held = all_comments(home)
    eq(#held, 3)
    eq(
        held[2].body,
        table.concat({
            expected_head(head, "-", "partial", { rows[1], rows[2], rows[3] }),
            "1 pass -",
            "2 not-run -",
            "3 pass 8cb600",
        }, "\n")
    )
end)

test("a cut-off rerun keeps a kept row beyond the leading run", function()
    -- Give a card a gated row and a failing row among its passing rows
    local root, home, head = git_root()
    local rows = { "true", "printenv GATE_OPEN", "echo run 8cb600", "false", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)
    local before = #all_comments(home)

    -- Rerun with the gate open and fail on the other row
    _, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    eq(code, 1)

    -- Check the new partial record keeps the row beyond the failure
    local held = all_comments(home)
    eq(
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

test("a partial is not rewritten when no new row passed", function()
    -- Give a card five rows with two failures
    local root, home = git_root()
    local rows = { "true", "false", "echo run 8cb600", "false", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)
    local before = #all_comments(home)

    -- Fail the same run again
    _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Check only the run record was added
    local held = all_comments(home)
    eq(#held, before + 1)
    ok(not held[#held].body:find(" mode=partial ", 1, true), held[#held].body)
end)

test("resume drops shared rows unless all passed", function()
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
    eq(failed[1].result, "pass")
    eq(failed[2], nil)
    eq(failed[3], nil)
    eq(failed[4].result, "pass")

    -- Keep both shared rows when an unshared row failed
    local whole = check.resume(
        { newest({ "fail", "pass", "pass", "pass" }) },
        state.commit,
        commands,
        { 2, 3 }
    )
    eq(whole[1], nil)
    eq(whole[2].result, "pass")
    eq(whole[3].result, "pass")
end)

test("a rerun skips every passed row not only leading ones", function()
    -- Give a card a gated row ahead of two ci rows
    local root, home, head = git_root()
    local rows = { "printenv GATE_OPEN", "echo run 8cb600", "echo run 1f2e3d" }
    local id = card_with(root, home, rows)

    -- Fail the first run on the closed gate
    local _, code = dev(root, home, { "board", "check", id })
    eq(code, 1)

    -- Rerun with the gate open
    local out
    out, code = dev(root, home, { "board", "check", id }, nil, { GATE_OPEN = "1" })
    eq(code, 0, out)
    ok(out:find("Row 2 of 3 passed in ci run 8cb600 at this commit", 1, true), out)
    ok(out:find("Row 3 of 3 passed in ci run 1f2e3d at this commit", 1, true), out)
    ok(out:find("running 1 of 3", 1, true), out)
    ok(not out:find("running 2 of 3", 1, true), out)
    ok(not out:find("running 3 of 3", 1, true), out)

    -- Check the record keeps the earlier run ids
    local held = comments(home)
    eq(
        held[#held].body,
        table.concat({
            expected_head(head, "-", "run", rows),
            "1 pass -",
            "2 pass 8cb600",
            "3 pass 1f2e3d",
        }, "\n")
    )
end)

test("record keeps the suites of a narrowed row", function()
    -- Record one row that ran a narrowed list of suites
    local state = { commit = string.rep("a", 40), change = "-" }
    local narrowed = { "a_test.lua", "b_test.lua" }
    local body = check.record(state, {
        { run = "dev --remote test", run_id = "8cb600", result = "pass", ran = narrowed },
        { run = "dev --remote lint", run_id = "8cb600", result = "pass" },
    }, check.Mode.RUN)

    -- Check the body names the suites
    ok(body:find("1 pass 8cb600 ran=a_test.lua,b_test.lua", 1, true), body)

    -- Check parsing gives the suites back to that row only
    local record = check.parse(body)
    eq(record.rows[1].ran, narrowed)
    eq(record.rows[2].ran, nil)
end)

test("a partial record never lets a card land or blocks a carry", function()
    -- Record a partial run of the first row
    local state = { commit = string.rep("a", 40), change = "chg" }
    local rows = { "true", "false" }
    local first = { run = rows[1], run_id = "-", result = check.Result.PASS }
    local partial = { body = check.record(state, { first }, check.Mode.PARTIAL) }

    -- Check the partial record gives the land check no run to stand on
    ok(land.checks_problem({ partial }, state, rows):find("No run", 1, true))
    local done = { body = check.record(state, { first, first }, check.Mode.RUN) }
    eq(land.checks_problem({ done, partial }, state, { "true", "true" }), nil)

    -- Record an earlier passing run of the same change at another commit
    local earlier_state = { commit = string.rep("b", 40), change = "chg" }
    local earlier = { body = check.record(earlier_state, { first, first }, check.Mode.RUN) }

    -- Check a partial record leaves the carry going, and a run after it stops the carry
    local opts =
        { root = "/nonexistent", comments = { earlier, partial }, state = state, rows = rows }
    ok(select(2, land.carry(opts)) ~= nil)
    opts.comments = { earlier, partial, done }
    eq({ land.carry(opts) }, { nil, nil, nil })
end)

test("a 147 row check record stays under the pomb comment cap", function()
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
    ok(#body < COMMENT_CAP_BYTES, #body)
    local record = check.parse(body)
    eq(#record.rows, 147)
    eq(record.sum, check.fingerprint(commands))

    -- Check passing rows with run ids and no reasons make a short record
    for i = 1, 147 do
        rows[i].reason = nil
        rows[i].run_id = "007201"
        rows[i].result = "pass"
    end
    ok(#check.record(state, rows, false) < SHORT_RECORD_BYTES)
end)

test("show names each check row command", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)

    -- Show the card and check the row names its command
    out, code = dev(root, home, { "board", "show", id })
    eq(code, 0, out)
    ok(out:find("2 pass 8cb600 echo run 8cb600", 1, true), out)

    -- Change the second row and check the stale record drops the command
    must(dev(root, home, { "board", "checks", id, "true", "echo run 8cb601" }))
    out, code = dev(root, home, { "board", "show", id })
    eq(code, 0, out)
    ok(out:find("2 pass 8cb600", 1, true), out)
    eq(out:find("2 pass 8cb600 echo", 1, true), nil, out)
end)

test("show lists a short check record", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)

    -- Show the card and check the record is listed in short form
    out, code = dev(root, home, { "board", "show", id })
    eq(code, 0, out)
    ok(out:find("rows=2 sum=", 1, true), out)
    ok(out:find("2 pass 8cb600", 1, true), out)
end)

test("check prints each row ci run id before the row finishes", function()
    -- Give a card two rows that print ci run ids
    local root, home = git_root()
    local id = card_with(root, home, { "echo run 8cb600", "echo run 1f2e3d" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)

    -- Find where each run id line sits in the output
    local first = out:find("row 1 run 8cb600", 1, true)
    local second = out:find("row 2 run 1f2e3d", 1, true)
    ok(first and second, out)

    -- Check each run id came before its result line
    ok(first < out:find("1 pass 8cb600", 1, true), out)
    ok(second < out:find("2 pass 1f2e3d", 1, true), out)
end)

test("a quiet board check prints no row line", function()
    -- Give a card two passing rows that print ci run ids
    local root, home = git_root()
    local id = card_with(root, home, { "echo run 8cb600", "echo run 1f2e3d" })

    -- Check the card under -q
    local out, code = dev(root, home, { "-q", "board", "check", id })
    eq(code, 0, out)

    -- Find no row line and no wait line
    eq(out:find("row 1 run", 1, true), nil, out)
    eq(out:find("row 2 run", 1, true), nil, out)
    eq(out:find("waiting on row", 1, true), nil, out)
end)

test("check.run hands each ci run id to on_run_id before the row ends", function()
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
                "echo run 8cb600; echo run 8cb600; while [ ! -e seen ]; do sleep 0.1; done",
            },
            seconds = 30,
            on_run_id = function(run_id: string)
                seen[#seen + 1] = run_id
                assert(fs.write(dir .. "/seen", "x"))
            end,
        })
    end)

    -- Check the row passed with the repeated run id handed over once
    eq(row.result, "pass")
    eq(seen, { "8cb600" })
    eq(row.run_id, "8cb600")
end)

test("check refuses a row that prints two ci runs", function()
    -- Run a row whose second run line names another run after the first was handed over
    local dir = support.tempdir()
    local seen = {}
    local row
    with_passing_ci(function()
        row = check.run({
            root = dir,
            run = "row",
            argv = {
                "sh",
                "-c",
                "echo run 8cb600; while [ ! -e seen ]; do sleep 0.1; done; "
                    .. "echo run ffffff; echo run 1f2e3d; echo run ffffff; echo run 2a3b4c",
            },
            seconds = 30,
            on_run_id = function(run_id: string)
                seen[#seen + 1] = run_id
                assert(fs.write(dir .. "/seen", "x"))
            end,
        })
    end)

    -- Check the row is an error naming every id and reads no run
    eq(row.result, "error")
    eq(row.run_id, "-")
    local listed = "4 different ci runs (8cb600, ffffff, 1f2e3d, 2a3b4c)"
    ok(row.reason:find(listed, 1, true), row.reason)
    eq(seen, { "8cb600", "ffffff", "1f2e3d", "2a3b4c" })
end)

test("check refuses a row that prints two ci runs and then times out", function()
    -- Run a row that prints two run lines and then outlives its seconds
    local row = check.run({
        root = support.tempdir(),
        run = "row",
        argv = { "sh", "-c", "echo run 8cb600; echo run ffffff; sleep 30" },
        seconds = 2,
    })

    -- Check it is an error naming both ids, not a timeout of either run
    eq(row.result, "error")
    eq(row.run_id, "-")
    ok(row.reason:find("2 different ci runs (8cb600, ffffff)", 1, true), row.reason)
end)

test("check refuses a negated row that prints two ci runs", function()
    -- Run a negated row that prints two run lines and exits 1
    local row = check.run({
        root = support.tempdir(),
        run = "! row",
        argv = { "sh", "-c", "echo run 8cb600; echo run ffffff; exit 1" },
        seconds = 30,
    })

    -- Check it is an error, not the pass a negated exit 1 would be
    eq(row.result, "error")
    eq(row.run_id, "-")
end)

test("check reads no run from a failing row that prints two ci runs", function()
    -- Run a failing row that prints two run lines
    local row = check.run({
        root = support.tempdir(),
        run = "row",
        argv = { "sh", "-c", "echo run 8cb600; echo run ffffff; exit 1" },
        seconds = 30,
    })

    -- Check it is an error, not a fail read from either run
    eq(row.result, "error")
    eq(row.run_id, "-")
end)

test("check reads the failing case names", function()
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
    eq(row.failed, { "tests/lua/a_test.lua", "tests/lua/b_test.lua" })
    eq(row.cases, { "first case", "second case", "tests/lua/b_test.lua" })
end)

test("check records why a row failed without a run", function()
    -- Give a card a row that cannot start a run
    local root, home, head = git_root()
    local id = card_with(root, home, { "ls dev-board-check-missing-path", "false" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the record names the reason and no run id
    local record = check.parse(comments(home)[1].body)
    eq(record.commit, head)
    ok(record.rows[1].reason:find("dev-board-check-missing-path", 1, true), out)
    eq(record.rows[1].run_id, "-")
    eq(record.rows[2].reason, nil)
end)

local REFUSED_STUB = table.concat({
    "echo 'error: the hub is closed since 1m ago by agent:ops: protocol 67 deploy; open it with `ci hub open`' >&2",
    "exit 12",
}, "\n")
local TARGET_STUB = table.concat({
    "echo 'error: Target linux is closed since 1m ago by agent:ops; open it with `ci host open linux`.' >&2",
    "exit 12",
}, "\n")
local OLD_PROSE_STUB = table.concat({
    "echo 'error: the hub is draining since 1m ago by agent:ops: protocol 67 deploy; running jobs finish and nothing new starts until it lifts' >&2",
    "exit 1",
}, "\n")
local FAILED_STUB = table.concat({
    "echo 'error: Failed to run the pipeline' >&2",
    "exit 1",
}, "\n")
local REFUSAL =
    "error: the hub is closed since 1m ago by agent:ops: protocol 67 deploy; open it with `ci hub open`"

test("check records no row for a run the hub refused", function()
    -- Give a card a row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "true", "sh stub-ci.sh", "false" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check no record was written
    eq(comments(home)[1], nil)
end)

test("check prints the refusal reason of a refused run and exits 1", function()
    -- Give a card a row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the output carries the hub's reason and no pass
    ok(out:find("The ci hub refused row 1 (sh stub-ci.sh).", 1, true), out)
    ok(out:find("The hub said: " .. REFUSAL, 1, true), out)
    eq(out:find("passed", 1, true), nil, out)
end)

test("check treats drain prose with another exit code as a failed row", function()
    -- Give a card a row that calls a ci stub with the drain prose and exit 1
    local root, home = git_root({ ["stub-ci.sh"] = OLD_PROSE_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card and see the hub is not blamed
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)
    eq(out:find("The ci hub refused", 1, true), nil, out)

    -- Check the record names the failed row and its line
    local record = check.parse(comments(home)[1].body)
    eq(record.rows[1].result, "fail")
    ok(record.rows[1].reason:find("is draining", 1, true), out)
end)

test("check records no row for a run a draining target refused", function()
    -- Give a card a row that calls a ci stub whose target is draining
    local root, home = git_root({ ["stub-ci.sh"] = TARGET_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check no record was written
    eq(comments(home)[1], nil)
end)

test("check records no row for a negated run the hub refused", function()
    -- Give a card a negated row that calls a ci stub the hub refuses
    local root, home = git_root({ ["stub-ci.sh"] = REFUSED_STUB })
    local id = card_with(root, home, { "! sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check no record was written
    eq(comments(home)[1], nil)
end)

test("check run fails a negated row the hub refused", function()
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
    eq(row.result, "fail")
    eq(row.refused, REFUSAL)
end)

test("check tells a refused run from a failed one", function()
    -- Give a card a row that calls a ci stub which fails
    local root, home = git_root({ ["stub-ci.sh"] = FAILED_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card and see the hub is not blamed
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)
    eq(out:find("The ci hub refused", 1, true), nil, out)

    -- Check the record names the failure
    local record = check.parse(comments(home)[1].body)
    eq(record.rows[1].result, "fail")
    eq(record.rows[1].reason, "error: Failed to run the pipeline")
end)

local EXIT_12_STUB = table.concat({
    "echo 'error: something else' >&2",
    "exit 12",
}, "\n")
local MANY_LINES_12_STUB = table.concat({
    "echo 'first line' >&2",
    "echo 'the reason' >&2",
    "echo '   ' >&2",
    "exit 12",
}, "\n")
local SILENT_EXIT_12_STUB = table.concat({
    "exit 12",
    "",
}, "\n")
local RUN_THEN_12_STUB = table.concat({
    "echo 'run 8cb600'",
    "echo 'error: late' >&2",
    "exit 12",
}, "\n")

test("a row that exits 12 with no run id is refused", function()
    -- Give a card a row that calls a ci stub exiting 12 with no run id
    local root, home = git_root({ ["stub-ci.sh"] = EXIT_12_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the hub's message is printed and no record was written
    ok(out:find("The ci hub refused row 1 (sh stub-ci.sh).", 1, true), out)
    ok(out:find("The hub said: error: something else", 1, true), out)
    eq(comments(home)[1], nil)
end)

test("a row that exits 12 after its run id is not refused", function()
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
    eq(row.result, "fail")
    eq(row.refused, nil)
    eq(row.run_id, "8cb600")
end)

test("a row that exits 12 names the last non-empty line as the reason", function()
    -- Give a card a row that calls a ci stub printing two lines and a blank one
    local root, home = git_root({ ["stub-ci.sh"] = MANY_LINES_12_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the reason is the last line with text and no record was written
    ok(out:find("The hub said: the reason", 1, true), out)
    eq(comments(home)[1], nil)
end)

test("a row that prints nothing and exits 12 is refused with a fixed line", function()
    -- Give a card a row that calls a ci stub exiting 12 with no output at all
    local root, home = git_root({ ["stub-ci.sh"] = SILENT_EXIT_12_STUB })
    local id = card_with(root, home, { "sh stub-ci.sh" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the refusal names the code and no record was written
    ok(out:find("The ci hub refused row 1 (sh stub-ci.sh).", 1, true), out)
    ok(
        out:find("The hub said: ci exited 12, the draining code, and printed no text.", 1, true),
        out
    )
    eq(comments(home)[1], nil)
end)

test("check records no reason for a row with a run id", function()
    -- Give a card a row that prints a ci run id
    local root, home = git_root()
    local id = card_with(root, home, { "echo run 8cb600" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)

    -- Check the record has no reason line under the row
    local body = comments(home)[1].body
    ok(body:find("\n1 pass 8cb600", 1, true), body)
    eq(check.parse(body).rows[1].reason, nil)
    eq(body:find("\n%s", 1), nil)
end)

test("check parse reads the reason of a row", function()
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
    ok(body:find(reason_lines, 1, true), body)
    eq(check.parse(body).rows, {
        { result = "fail", run_id = "-", reason = "the hub is draining" },
        { result = "pass", run_id = "8cb600" },
    })

    -- Check a second reason line and an orphan reason line are refused
    eq(check.parse((body:gsub("draining\n", "draining\n  again\n"))), nil)
    local head = "dev-check: commit=abc123 change=- mode=run rows=0 sum=ab"
    eq(check.parse(head .. "\n  orphan"), nil)
end)

test("check labels the ci run of a row as repo/check/card", function()
    local root, home = git_root()
    local script = home .. "/print_labels.sh"
    local body = table.concat({
        "#!/bin/sh",
        "printenv DEV_CI_COMMAND",
        "printenv DEV_CI_CARD",
        "",
    }, "\n")
    assert(fs.write(script, body))
    assert(os.run({ "chmod", "755", script }) == 0, "chmod failed")
    local id = card_with(root, home, { "! " .. script })
    local out = dev(root, home, { "board", "check", id })
    ok(out:find("    check\n    " .. id, 1, true), out)
end)

test("check refuses a dirty git tree and records nothing", function()
    -- Give a card a row and dirty the tree with a stray file
    local root, home = git_root()
    local id = card_with(root, home, { "true" })
    assert(fs.write(root .. "/stray", "x"))

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the refusal names the dirty tree and nothing was recorded
    ok(out:find("working copy is dirty", 1, true), out)
    eq(#comments(home), 0)
end)

test("check refuses a tree that changed while the rows ran", function()
    -- Give a card a row that dirties the tree
    local root, home = git_root()
    local id = card_with(root, home, { "touch moved" })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the run was not recorded
    ok(out:find("NOT recorded", 1, true) and out:find("changed while the checks ran", 1, true), out)
    eq(#comments(home), 0)
end)

test("check runs a row as a plain command and never through a shell", function()
    -- Give a card a row only a shell could run, written past the checks command
    local root, home = git_root()
    local id = card_with(root, home, { "true" })
    local path = support.board_file(home, "mine")
    local doc = assert(json.decode(assert(fs.read(path))))
    doc.cards[1].checks = { "touch marker; true" }
    assert(fs.write(path, json.encode(doc)))

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the row was refused, never run and not recorded
    ok(out:find("only a shell reads", 1, true), out)
    eq(fs.exists(root .. "/marker"), false)
    eq(#comments(home), 0)
end)

test("check ends a row at the time limit and records a timeout", function()
    -- Give a card a row that outlasts the limit
    local root, home = git_root()
    local id = card_with(root, home, { "sleep 30" })

    -- Check the card with a one second limit and see the timeout recorded
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "1" })
    eq(code, 1, out)
    eq(comments(home)[1].body:match("\n(.*)$"), "1 timeout -")

    -- Refuse a limit of zero
    out, code = dev(root, home, { "board", "check", id, "--timeout", "0" })
    eq(code, 2, out)
end)

test("check takes a duration for the time limit", function()
    -- Give a card a row that outlasts a one second limit
    local root, home = git_root()
    local id = card_with(root, home, { "sleep 30" })

    -- Check with a limit written as a duration and see the timeout recorded
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "1s" })
    eq(code, 1, out)
    eq(comments(home)[1].body:match("\n(.*)$"), "1 timeout -")
end)

test("check reads a minute limit as sixty seconds and a bare number as seconds", function()
    -- Give a card a row that outlasts one second and ends well within a minute
    local root, home = git_root()
    local id = card_with(root, home, { "sleep 2" })

    -- Check with a limit of one minute and see the row pass
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "1m" })
    eq(code, 0, out)

    -- Check again with a bare number of seconds
    out, code = dev(root, home, { "board", "check", id, "--timeout", "30" })
    eq(code, 0, out)
end)

test("check accepts the longest time limit of a day", function()
    -- Give a card a row that ends at once
    local root, home = git_root()
    local id = card_with(root, home, { "true" })

    -- Check with 86400 seconds and with a day written as hours
    for _, value in ipairs({ "86400", "24h" }) do
        local out, code = dev(root, home, { "board", "check", id, "--timeout", value })
        eq(code, 0, `{value}: {out}`)
    end
end)

test("check refuses a time limit that is out of bounds or not a duration", function()
    -- Give a card a row that ends at once
    local root, home = git_root()
    local id = card_with(root, home, { "true" })

    -- Refuse each bad limit with the usage line and record nothing
    for _, value in ipairs({ "0", "86401", "25h", "1.5s", "soon" }) do
        local out, code = dev(root, home, { "board", "check", id, "--timeout", value })
        eq(code, 2, `{value}: {out}`)
        ok(
            out:find("flag needs whole seconds or a duration such as 20m", 1, true),
            `{value}: {out}`
        )
    end
    eq(#comments(home), 0)
end)

local CONFIG = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
    "[board.check]",
    "seconds = ",
}, "\n")

test("check setting sets the default wait", function()
    -- Give a card a row that outlasts a one second default wait
    local root, home = git_root({ [".dev/config.toml"] = CONFIG .. "1\n" })
    local id = card_with(root, home, { "sleep 3" })

    -- Check the card and see the default wait recorded as a timeout
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)
    eq(comments(home)[1].body:match("\n(.*)$"), "1 timeout -")

    -- Check again with a longer wait of its own
    out, code = dev(root, home, { "board", "check", id, "--timeout", "30" })
    eq(code, 0, out)
end)

test("check setting refuses a bad value", function()
    -- Give a card a row under a valid wait setting
    local root, home = git_root({ [".dev/config.toml"] = CONFIG .. "1\n" })
    local id = card_with(root, home, { "true" })

    -- Refuse each bad value of the setting
    for _, value in ipairs({ "0", "86401", '"60"', "true" }) do
        assert(fs.write(root .. "/.dev/config.toml", CONFIG .. value .. "\n"))
        local out, code = dev(root, home, { "board", "check", id })
        eq(code, 1, out)
        ok(out:find("board.check.seconds", 1, true), out)
    end

    -- Commit the bad setting
    must(os.run({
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
    eq(code, 0, out)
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

test("NOT_RUN row for a listed mac-only file is recorded and never started", function()
    -- Give a card a mac-only row under a config that lists its file
    local root, home, head = mac_root('mac_only = ["' .. MAC_FILE .. '"]\n')
    local id = card_with(root, home, { "true", MAC_ROW })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 0, out)
    ok(out:find("2 not-run - " .. MAC_ROW, 1, true), out)
    ok(not out:find("row 2 run", 1, true), out)

    -- Check the record marks the row as not run
    local body = comments(home)[1].body
    eq(
        body,
        table.concat({
            expected_head(head, "-", "run", { "true", MAC_ROW }),
            "1 pass -",
            "2 not-run -",
        }, "\n")
    )
end)

test("a mac_only setting that is no list of paths is refused", function()
    -- Give a card a mac-only row under a config that sets a string
    local root, home = mac_root('mac_only = "' .. MAC_FILE .. '"\n')
    local id = card_with(root, home, { MAC_ROW })

    -- Check the card
    local out, code = dev(root, home, { "board", "check", id })
    eq(code, 1, out)

    -- Check the setting was refused
    ok(out:find("board.check.mac_only", 1, true), out)
end)

test("not.run.parse reads a not-run row back", function()
    -- Record a passed row and a not-run row
    local commands = { "true", MAC_ROW }
    local state = { commit = "abc123", change = "-" }
    local rows = { { run = "true", result = "pass", run_id = "-" }, check.not_run(MAC_ROW) }

    -- Parse the record
    local record = check.parse(check.record(state, rows, false))

    -- Check the rows, the fingerprint and the printed line
    eq(record.rows, {
        { result = "pass", run_id = "-" },
        { result = "not-run", run_id = "-" },
    })
    eq(record.sum, check.fingerprint(commands))
    eq(check.line(2, rows[2]), "2 not-run - " .. MAC_ROW)
end)

test("summarize counts a not-run row as neither passed nor an error", function()
    local not_run = check.not_run(MAC_ROW)
    local pass = { run = "true", run_id = "-", result = "pass", code = 0, tail = "" }
    local fail = { run = "false", run_id = "-", result = "fail", code = 1, tail = "" }
    local summary = check.summarize({ pass, not_run }, false)
    eq({ summary.passed, summary.not_run, summary.errors, summary.good }, { 1, 1, 0, true })
    eq(check.summarize({ not_run }, false).good, true)
    eq(check.summarize({ pass, not_run, fail }, false).good, false)
    local lint = { run = "dev --remote lint", run_id = "-", result = "pass", code = 0, tail = "" }
    eq(check.summarize({ lint, not_run }, true).good, false)
end)

test("mac_only names a dev test row with a listed file after the double dash", function()
    local listed = { [MAC_FILE] = true }
    eq(check.mac_only({ "dev", "--remote", "test", "--", MAC_FILE }, listed), true)
    eq(check.mac_only({ "dev", "--remote", "test", "--", MAC_FILE, MAC_FILE }, listed), true)
    eq(check.mac_only({ "dev", "--remote", "test", "--", "a", MAC_FILE }, listed), false)
    eq(check.mac_only({ "dev", "--remote", "test", "--", "Cargo.toml", MAC_FILE }, listed), true)
    eq(check.mac_only({ "dev", "--remote", "test", "--", "Cargo.toml", "a" }, listed), false)
    eq(check.mac_only({ "dev", "--remote", "test", "--", "Cargo.toml" }, listed), false)
    eq(check.mac_only({ "dev", "--remote", "test" }, listed), false)
    eq(check.mac_only({ "dev", "--remote", "test", "--", "tests/a.lua" }, listed), false)
    eq(check.mac_only({ "dev", "--remote", "lint", "--", MAC_FILE }, listed), false)
    eq(check.mac_only({ "rg", "-n", "x", MAC_FILE }, listed), false)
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
    must(os.run({ "chmod", "755", bin .. "/ci" }))
    return { PATH = bin .. ":" .. os.getenv("PATH") }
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
    eq(code, 1, out)
    return comments(home)[1].body, out
end

test("a timeout row records the state of its ci run", function()
    local body, out = slow_row([[echo '{"status":"running"}']])
    local reason = "The ci run was running at the limit and may still finish."
    ok(body:find("1 timeout 8cb600\n  " .. reason, 1, true), body)
    ok(out:find(reason, 1, true), out)
    ok(not out:find(reason .. ".", 1, true), out)
end)

test("a timeout row says when the ci state is unreadable", function()
    local body = slow_row("exit 1")
    ok(body:find("The ci run state could not be read at the limit.", 1, true), body)
end)

local QUEUED_DOC =
    '{"status":"running","jobs":[{"name":"test","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}]}'
local RUNNING_DOC =
    '{"status":"running","jobs":[{"name":"test","state":"running","exit_code":null,"started_at":1796182084,"elapsed_secs":%d}]}'
local ENDED_DOC =
    '{"status":"passed","jobs":[{"name":"test","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":3}]}'

local FINISHED_AND_QUEUED_DOC =
    '{"status":"running","jobs":[{"name":"lint","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":1},{"name":"test","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}]}'
local TWO_QUEUED_DOC =
    '{"status":"running","jobs":[{"name":"lint","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null},{"name":"test","state":"queued","exit_code":null,"started_at":null,"elapsed_secs":null}]}'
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
    ---called before each watch window with the seconds it may take
    on_wait: ((seconds: number) -> ())?,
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
    local path, queue = os.getenv("PATH"), check.QUEUE_SECONDS
    os.setenv("PATH", env.PATH)
    check.QUEUE_SECONDS = opts.cap or queue
    local passed, row = pcall(check.run, {
        root = root,
        run = "sh slow.sh",
        argv = { "sh", "slow.sh" },
        seconds = 2,
        on_wait = opts.on_wait,
    })
    os.setenv("PATH", path)
    check.QUEUE_SECONDS = queue
    assert(passed, row)
    return row, tonumber((fs.read(count) or "0"):match("%d+"))
end

test("a row whose run sits queued past the limit records the result once it ends", function()
    local row = limit_row({ doc = QUEUED_DOC })
    eq(row.result, "pass")
    eq(row.run_id, "8cb600")
end)

test("a row whose job has run under the limit keeps waiting through two watches", function()
    local row, watches = limit_row({ doc = RUNNING_DOC:format(1), ends_on = 2 })
    eq(row.result, "pass")
    eq(watches, 2)
end)

test("a row that keeps waiting in the queue calls on_wait before each watch", function()
    -- Wait through two watches and record the seconds each window may take
    local windows: { number } = {}
    local row, watches = limit_row({
        doc = RUNNING_DOC:format(1),
        ends_on = 2,
        on_wait = function(seconds: number)
            windows[#windows + 1] = seconds
        end,
    })

    -- The callback ran once per watch, with the limit that was left
    eq(row.result, "pass")
    eq(watches, 2)
    eq(windows, { 1, 1 })
end)

test("a waited-on shared run calls on_wait before each watch past its limit", function()
    -- Fake a ci whose first watch outlasts the limit and whose second ends the run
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
        "    if [ $n -ge 2 ]; then touch '" .. flag .. "'; else sleep 5; fi ;;",
        "*--json*) if [ -f '" .. flag .. "' ]; then",
        "echo '" .. ENDED_DOC .. "'; else echo '" .. RUNNING_DOC:format(1) .. "'; fi ;;",
        "esac",
    }, "\n"))
    local path = os.getenv("PATH")
    os.setenv("PATH", env.PATH)
    local windows: { number } = {}
    local passed, rows = pcall(check.run_group, {
        root = support.tempdir(),
        plan = { rows = { { index = 1, job = "test", run = "dev --remote test" } }, args = {} },
        seconds = 2,
        attach = "8cb600",
        on_wait = function(seconds: number)
            windows[#windows + 1] = seconds
        end,
    })
    os.setenv("PATH", path)
    assert(passed, rows)

    -- One window ran after the first watch hit the limit, with the limit that was left
    eq(rows[1].result, "pass")
    eq(windows, { 1 })
end)

test("a row whose job already ran past the limit never calls on_wait", function()
    local calls = 0
    local row = limit_row({
        doc = RUNNING_DOC:format(5),
        on_wait = function()
            calls = calls + 1
        end,
    })
    eq(row.result, "timeout")
    eq(calls, 0)
end)

test("a row whose job ran past the limit records a timeout", function()
    local row, watches = limit_row({ doc = RUNNING_DOC:format(5) })
    eq(row.result, "timeout")
    eq(row.reason, "The ci run was running at the limit and may still finish.")
    eq(watches, 0)
end)

test("a row whose only job never starts records a timeout naming that job and the cap", function()
    local row = limit_row({ doc = QUEUED_DOC, cap = 1 })
    eq(row.result, "timeout")
    eq(row.reason, "Job test of ci run 8cb600 never started in the queue limit of 1 seconds.")
end)

test("a row with one job finished and another queued names the queued job at the cap", function()
    local row = limit_row({ doc = FINISHED_AND_QUEUED_DOC, cap = 1, ends_on = 99 })
    eq(row.result, "timeout")
    eq(row.reason, "Job test of ci run 8cb600 never started in the queue limit of 1 seconds.")
end)

test("a row whose two jobs never start names both at the cap", function()
    local row = limit_row({ doc = TWO_QUEUED_DOC, cap = 1 })
    eq(row.result, "timeout")
    eq(
        row.reason,
        "Jobs lint, test of ci run 8cb600 never started in the queue limit of 1 seconds."
    )
end)

test("a row whose started job gains no run time says that no job progressed", function()
    local row = limit_row({ doc = RUNNING_DOC:format(0), cap = 1, ends_on = 99 })
    eq(row.result, "timeout")
    eq(row.reason, "No job of ci run 8cb600 progressed in the queue limit of 1 seconds.")
end)

test("a row whose run ends failed while it waited records a fail", function()
    local row = limit_row({ doc = QUEUED_DOC, ended = FAILED_DOC })
    eq(row.result, "fail")
    eq(row.run_id, "8cb600")
end)

local function quick_row(ci_body)
    local root, home = git_root({ ["quick.sh"] = "echo run 8cb600\n" })
    local id = card_with(root, home, { "sh quick.sh" })
    local out, code = dev(root, home, { "board", "check", id }, nil, fake_ci(ci_body))
    return out, code, comments(home)[1].body
end

test("a zero-exit row whose ci run is still running records error", function()
    local out, code, body = quick_row([[echo '{"status":"running"}']])
    eq(code, 1, out)
    ok(body:find("1 error 8cb600", 1, true), body)
    ok(out:find("The ci run 8cb600 was running, not passed.", 1, true), out)
end)

test("a zero-exit row whose ci run passed records pass", function()
    local out, code, body = quick_row([[echo '{"status":"passed"}']])
    eq(code, 0, out)
    ok(body:find("1 pass 8cb600", 1, true), body)
end)

test("a zero-exit row with an unreadable ci state records error naming the run", function()
    local out, code, body = quick_row("exit 1")
    eq(code, 1, out)
    ok(body:find("1 error 8cb600", 1, true), body)
    ok(out:find("The state of ci run 8cb600 could not be read.", 1, true), out)
end)

local PASSED =
    '{"name":"lint","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":100},{"name":"test","state":"passed","exit_code":0,"started_at":1796182084,"elapsed_secs":100}'
local A_PASSED = 'echo "PASS tests/a_test.lua"'
local WIDE_PIPELINE = '{"name":"lint"},{"name":"test"},{"name":"docs"}'
local TEST_FAILED =
    '{"name":"lint","state":"passed","exit_code":0},{"name":"test","state":"failed","exit_code":3}'

local function group_run(code)
    return 'echo "$DEV_AGENT $*" >> "$CI_LOG"; [ -n "$DEV_AGENT" ] || exit 9; echo "run 8cb600"; exit '
        .. code
end

local function group_ci(opts, head, checked_tree)
    local status = opts.status or "passed"
    local tree = opts.tree
    if tree == true then
        tree = checked_tree
    end
    local reused_tree = opts.reused_tree
    if reused_tree == true then
        reused_tree = checked_tree
    end
    local reused_source = opts.reused_source_tree
    if reused_source == true then
        reused_source = checked_tree
    end
    local source_tree = opts.source_tree
    if source_tree == true then
        source_tree = checked_tree
    end
    local tree_field = ""
    if tree then
        tree_field = string.format('"tree":"%s",', tree)
    end
    if source_tree then
        tree_field = tree_field .. string.format('"source_tree":"%s",', source_tree)
    end
    local ps = opts.ps
        or opts.unreadable and "exit 1"
        or string.format(
            [[echo '{"status":"%s","source":"local@%s",%s"jobs":[%s]}']],
            status,
            opts.source or head:sub(1, 12),
            tree_field,
            opts.jobs
        )
    if reused_tree then
        local reused_field = ""
        if reused_tree ~= "" then
            reused_field = string.format('"tree":"%s",', reused_tree)
        end
        if reused_source then
            reused_field = reused_field .. string.format('"source_tree":"%s",', reused_source)
        end
        ps = string.format(
            [[if [ "$2" = 5ea111 ]; then echo '{"status":"passed",%s"jobs":[]}'; else %s; fi]],
            reused_field,
            ps
        )
    end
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
        [[        "--list") echo '{"jobs":[%s]}' ;;]],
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
        opts.pipeline or '{"name":"lint"},{"name":"test"}',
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
    ---the jobs `ci run --list` reports as the default pipeline, lint and test when nil
    pipeline: string?,
    ---whether `ci ps` fails
    unreadable: boolean?,
    ---the shell the fake `ci ps` runs in place of its jobs
    ps: string?,
    ---the shell the fake `ci run` runs
    run: string?,
    ---the card's checks, a lint row and a test row when nil
    rows: { string }?,
    ---the `--timeout` seconds
    timeout: string?,
    ---the run id passed to `--run`
    attach: string?,
    ---the places passed to `--rows`
    only: string?,
    ---the place passed to `--row`
    row: string?,
    ---whether the check passes `--expect-fail`
    expect_fail: boolean?,
    ---the tree the fake run reports, true for the working copy's tree, none when nil
    tree: (string | boolean)?,
    ---the tree the fake run `5ea111` reports, which a reused job names, true for the working
    ---copy's tree
    reused_tree: (string | boolean)?,
    ---the source tree the fake run reports, true for the working copy's tree, none when nil
    source_tree: (string | boolean)?,
    ---the source tree the fake run `5ea111` reports, true for the working copy's tree
    reused_source_tree: (string | boolean)?,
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
    ---the value of `source_tree_rows` under `[board.check]`, as TOML text, unset when nil
    source_rows: string?,
    ---the value of `checks` under `[board.release]`, as TOML array text, unset when nil
    release: string?,
    ---the shell a fake `dev` runs for a row that runs on its own, which notes its call in the
    ---ci log
    own: string?,
    ---a second check at the same commit, whose result is returned
    again: GroupCheckOpts?,
    ---project files the repo holds besides its suites, by path
    files: { [string]: string }?,
    ---the text of the user config file, none when nil
    config: string?,
    ---variables set for the check, beside an empty `CI_DEFAULT_TARGET`
    env: { [string]: string }?,
}

local function group_check(opts)
    -- Make a repo holding three suites
    local files = {
        ["tests/a_test.lua"] = "x\n",
        ["tests/x_test.lua"] = "x\n",
        ["tests/y_test.lua"] = "x\n",
    }
    for path, text in pairs(opts.files or {}) do
        files[path] = text
    end
    if opts.narrow or opts.source_rows or opts.release then
        local settings = {}
        if opts.narrow then
            settings[#settings + 1] = "narrow = " .. opts.narrow
        end
        if opts.source_rows then
            settings[#settings + 1] = "source_tree_rows = " .. opts.source_rows
        end
        local lines = {
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
            "[board.check]",
            table.concat(settings, "\n"),
            "",
        }
        if opts.release then
            lines[#lines + 1] = "[board.release]"
            lines[#lines + 1] = "checks = " .. opts.release
            lines[#lines + 1] = ""
        end
        files[".dev/config.toml"] = table.concat(lines, "\n")
    end
    local root, home, head = git_root(files)

    -- Write the user config
    if opts.config then
        assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
        assert(fs.write(home .. "/.config/dev/config.toml", opts.config), "write failed")
    end

    -- Commit a suite that only the working copy adds
    if opts.touch then
        assert(fs.write(root .. "/" .. opts.touch, "x\n"), "write failed")
        local identity = { "-c", "user.name=t", "-c", "user.email=t@example.com" }
        for _, step in ipairs({ { "add", "-A" }, { "commit", "-q", "-m", "touch" } }) do
            local argv = { "git", "-C", root, table.unpack(identity) }
            for _, word in ipairs(step) do
                argv[#argv + 1] = word
            end
            must(os.run(argv, { stdout = "null" }))
        end
        head = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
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
        must(os.run(argv, { stdout = "null" }))
    end

    -- Give a card its rows
    local id = card_with(root, home, opts.rows or { "dev --remote lint", "dev --remote test" })
    local checked_tree = os.capture({ "git", "-C", root, "rev-parse", "HEAD^{tree}" })
        :gsub("\n$", "")

    -- Define one check against a fake ci and a log of its calls
    local function once(run)
        -- Put a fake ci on the path, and a fake dev for a row that runs on its own
        local env = fake_ci(group_ci(run, built, checked_tree))
        if run.own then
            local stub = env.PATH:match("^([^:]+)") .. "/dev"
            local script = table.concat({
                "#!/bin/sh",
                'echo "dev $*" >> "$CI_LOG"',
                run.own,
                "",
            }, "\n")
            assert(fs.write(stub, script))
            must(os.run({ "chmod", "755", stub }))
        end

        -- Point the fake tools at a fresh log
        local log = support.tempdir() .. "/ci.log"
        env.CI_LOG = log
        env.DEV_AGENT = ""
        env.CI_DEFAULT_TARGET = ""
        for name, value in pairs(run.env or {}) do
            env[name] = value
        end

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
        if run.only then
            args[#args + 1] = "--rows"
            args[#args + 1] = run.only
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
    return out,
        status,
        first and first.body,
        fs.read(log) or "",
        #start_notes(home),
        shown,
        checked_tree,
        all_comments(home)
end

test("a card with a lint row and a test row makes one ci run", function()
    local out, code, body, log = group_check({ jobs = PASSED, run = group_run(0) })
    eq(code, 0, out)
    eq(select(2, log:gsub("\n", "")), 1, log)
    ok(log:find("mine/check/", 1, true), log)
    ok(out:find("1 pass 8cb600 dev --remote lint", 1, true), out)
    ok(out:find("2 pass 8cb600 dev --remote test", 1, true), out)
    local record = check.parse(body)
    eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("a shared run starts on the target the user config names", function()
    -- Check a card whose repo is no Rust project
    local out, code, _, log =
        group_check({ jobs = PASSED, run = TARGET_RUN, config = TARGET_CONFIG })
    eq(code, 0, out)
    eq(log, "target=[plain-target]\n")

    -- Check a card whose repo is a Rust project
    out, code, _, log = group_check({
        jobs = PASSED,
        run = TARGET_RUN,
        config = TARGET_CONFIG,
        files = { ["Cargo.toml"] = "[package]\n" },
    })
    eq(code, 0, out)
    eq(log, "target=[rust-target]\n")
end)

test("a shared run leaves the ci default target when the config names none", function()
    local out, code, _, log = group_check({ jobs = PASSED, run = TARGET_RUN })
    eq(code, 0, out)
    eq(log, "target=[]\n")
end)

test("a shared run keeps a CI_DEFAULT_TARGET the caller set", function()
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = TARGET_RUN,
        config = TARGET_CONFIG,
        env = { CI_DEFAULT_TARGET = "mine" },
    })
    eq(code, 0, out)
    eq(log, "target=[mine]\n")
end)

local REUSED_LINT = '{"name":"lint","state":"passed","exit_code":0,"reused_from":"5ea111"},'
    .. '{"name":"test","state":"passed","exit_code":0}'
local OTHER_TREE = string.rep("a", 40)

test("check writes the tree of a row ci run on its row line", function()
    local out, code, body, _, _, _, tree =
        group_check({ jobs = PASSED, run = group_run(0), tree = true })
    eq(code, 0, out)
    local record = check.parse(body)
    eq(record.rows[1].tree, tree)
    eq(record.rows[2].tree, tree)
    ok(body:find("1 pass 8cb600 tree=" .. tree, 1, true), body)
    ok(not out:find("no tree", 1, true), out)
end)

test("a mismatched tree under --expect-fail is printed and fails no row", function()
    local out, _, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = OTHER_TREE,
        attach = "8cb600",
        expect_fail = true,
    })
    ok(out:find("Row 1: The ci run 8cb600 tested tree aaaaaaaaaaaa", 1, true), out)
    eq(check.parse(body).rows[1].result, "pass")
end)

test("a mismatched row is never saved as passed in a partial record", function()
    local out, code, _, _, _, _, _, all = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = OTHER_TREE,
        rows = { "dev --remote lint", "dev --remote test", "true" },
    })
    eq(code, 1, out)
    for _, comment in ipairs(all) do
        local record = check.parse(comment.body)
        ok(not record or record.mode ~= check.Mode.PARTIAL, comment.body)
    end
end)

test("show leaves tree= and reused= out of the row lines", function()
    local out, code, _, _, _, shown = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = true,
        show = true,
    })
    eq(code, 0, out)
    ok(shown:find("1 pass 8cb600 dev --remote lint", 1, true), shown)
    ok(not shown:find("tree=", 1, true), shown)
    ok(not shown:find("reused=", 1, true), shown)
end)

test("a row whose run tree differs from the checked commit fails naming both trees", function()
    local out, code, body = group_check({ jobs = PASSED, run = group_run(0), tree = OTHER_TREE })
    eq(code, 1, out)
    ok(
        out:find(
            "The ci run 8cb600 tested tree aaaaaaaaaaaa, but the checked commit holds tree",
            1,
            true
        ),
        out
    )
    eq(check.parse(body).rows[1].result, "fail")
    eq(check.parse(body).rows[1].tree, OTHER_TREE)
end)

test("a run with no tree records its rows with no comparison and says so", function()
    local out, code, body = group_check({ jobs = PASSED, run = group_run(0) })
    eq(code, 0, out)
    ok(
        out:find(
            "Row 1: ci run 8cb600 names no tree, so it was recorded with no tree comparison.",
            1,
            true
        ),
        out
    )
    eq(check.parse(body).rows[1].tree, nil)
    ok(not body:find("tree=", 1, true), body)
end)

test(
    "a reused job writes its reused run and passes when that run holds the checked tree",
    function()
        local out, code, body = group_check({
            jobs = REUSED_LINT,
            run = group_run(0),
            tree = true,
            reused_tree = true,
        })
        eq(code, 0, out)
        local rows = check.parse(body).rows
        eq(rows[1].reused, "5ea111")
        eq(rows[2].reused, nil)
        ok(body:find(" reused=5ea111", 1, true), body)
    end
)

test("a reused job whose run tested another tree fails the row naming both trees", function()
    local out, code, body = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = OTHER_TREE,
    })
    eq(code, 1, out)
    ok(out:find("took its result from run 5ea111, which tested tree aaaaaaaaaaaa", 1, true), out)
    local rows = check.parse(body).rows
    eq(rows[1].result, "fail")
    eq(rows[2].result, "pass")
end)

test("a rerun keeps the tree of a row it skips", function()
    local out, code, body, _, _, _, tree = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = true,
        again = { jobs = PASSED, run = group_run(0) },
    })
    eq(code, 0, out)
    ok(out:find("passed in ci run 8cb600 at this commit", 1, true), out)
    eq(check.parse(body).rows[1].tree, tree)
end)

test("a reused run that names no tree is recorded with no comparison and says so", function()
    local out, code = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = "",
    })
    eq(code, 0, out)
    ok(out:find("the reused run 5ea111 names no tree", 1, true), out)
end)

local STAGING = '["dev --remote lint", "dev --remote test"]'

test("a run whose source tree is the checked tree passes despite its own tree", function()
    local out, code, body, _, _, _, tree = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = OTHER_TREE,
        source_tree = true,
        source_rows = STAGING,
    })
    eq(code, 0, out)
    eq(check.parse(body).rows[1].result, "pass")
    eq(check.parse(body).rows[1].tree, tree)
end)

test("a run whose source tree differs fails naming the run, both trees and source", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = true,
        source_tree = OTHER_TREE,
        source_rows = STAGING,
    })
    eq(code, 1, out)
    ok(
        out:find(
            "The ci run 8cb600 tested source tree aaaaaaaaaaaa, but the checked commit holds tree",
            1,
            true
        ),
        out
    )
    eq(check.parse(body).rows[1].result, "fail")
end)

test("a reused run is held to its source tree when it names one", function()
    local out, code = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = OTHER_TREE,
        reused_source_tree = true,
        source_rows = STAGING,
    })
    eq(code, 0, out)

    out, code = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = true,
        reused_source_tree = OTHER_TREE,
        source_rows = STAGING,
    })
    eq(code, 1, out)
    ok(
        out:find("took its result from run 5ea111, which tested source tree aaaaaaaaaaaa", 1, true),
        out
    )
end)

test(
    "a run that declares a source tree on a row the setting does not list fails the row",
    function()
        local out, code, body = group_check({
            jobs = PASSED,
            run = group_run(0),
            tree = true,
            source_tree = true,
        })
        eq(code, 1, out)
        ok(out:find("The ci run 8cb600 declares source tree", 1, true), out)
        ok(
            out:find(
                "but row dev --remote lint is not listed in board.check.source_tree_rows.",
                1,
                true
            ),
            out
        )
        eq(check.parse(body).rows[1].result, "fail")
    end
)

test("a source tree on an unlisted row is only printed under expect-fail", function()
    local out, _, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = true,
        source_tree = true,
        attach = "8cb600",
        expect_fail = true,
    })
    ok(out:find("Row 1: The ci run 8cb600 declares source tree", 1, true), out)
    eq(check.parse(body).rows[1].result, "pass")
end)

test("a reused run that declares a source tree under an unlisted row fails the row", function()
    local out, code = group_check({
        jobs = REUSED_LINT,
        run = group_run(0),
        tree = true,
        reused_tree = true,
        reused_source_tree = true,
    })
    eq(code, 1, out)
    ok(out:find("took its result from run 5ea111, which declares source tree", 1, true), out)
    ok(out:find("is not listed in board.check.source_tree_rows.", 1, true), out)
end)

test("a source_tree_rows setting that is no list of rows is refused before any row runs", function()
    for _, setting in ipairs({ '"dev regress"', '[""]', "[1]" }) do
        local out, code, _, log = group_check({
            jobs = PASSED,
            run = group_run(0),
            tree = true,
            source_rows = setting,
        })
        eq(code, 1, out)
        ok(out:find("board.check.source_tree_rows", 1, true), out)
        eq(log, "")
    end
end)

test("an entry of source_tree_rows lists every row that begins with its words", function()
    local function listed(row, entries)
        local words = {}
        for _, entry in ipairs(entries) do
            words[#words + 1] = check.argv(entry)
        end
        return check.staging_row(check.argv(row), words)
    end
    eq(listed("dev oracle check a", { "dev oracle check" }), true)
    eq(listed("dev oracle check", { "dev oracle check" }), true)
    eq(listed("! dev  oracle   check a", { "dev oracle check" }), true)
    eq(listed("dev oracle check a", { "!  dev   oracle check" }), true)
    eq(listed("dev oraclex check a", { "dev oracle" }), false)
    eq(listed("dev oracle", { "dev oracle check" }), false)
    eq(listed("dev --remote lint", {}), false)
end)

test("a run whose source tree is not a tree id is compared by its own tree", function()
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = OTHER_TREE,
        source_tree = "none",
    })
    eq(code, 1, out)
    ok(out:find("The ci run 8cb600 tested tree aaaaaaaaaaaa", 1, true), out)
    ok(not out:find("source tree", 1, true), out)
end)

test("a shared ci run starts with the checked commit's tree in the env", function()
    local run =
        string.format('echo "tree=$%s" >> "$CI_LOG"; echo "run 8cb600"; exit 0', check.TREE_ENV)
    local out, code, _, log, _, _, tree = group_check({ jobs = PASSED, run = run, tree = true })
    eq(code, 0, out)
    ok(log:find("tree=" .. tree .. "\n", 1, true), log)
end)

test("a row that runs on its own starts with the checked commit's tree in the env", function()
    -- Fake the dev a lone test row starts, and have it log the env it was given
    local own = string.format('echo "own tree=$%s" >> "$CI_LOG"; exit 0', check.TREE_ENV)
    local out, code, _, log, _, _, tree = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = own,
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
    })
    eq(code, 0, out)
    ok(log:find("own tree=" .. tree .. "\n", 1, true), log)
end)

test("check --rows groups the named jobs into one ci run and leaves the others not-run", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "1,2",
        partial = true,
        rows = { "dev --remote lint", "dev --remote test", "true" },
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("\n", "")), 1, log)
    local record = check.parse(body)
    eq(record.mode, check.Mode.PARTIAL)
    eq(record.rows, {
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.NOT_RUN, run_id = "-" },
    })
end)

test("check --rows keeps the shared ci run when an unchosen row is mac-only", function()
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "",
        "[board.check]",
        'mac_only = ["' .. MAC_FILE .. '"]',
        "",
    }, "\n")
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "1,2",
        partial = true,
        rows = { "dev --remote lint", "dev --remote test", MAC_ROW },
        files = { [".dev/config.toml"] = config, [MAC_FILE] = "x\n" },
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("\n", "")), 1, log)
    eq(check.parse(body).rows, {
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.NOT_RUN, run_id = "-" },
    })
end)

test("a failed job records its own row and shows its own tail", function()
    local out, code, body =
        group_check({ jobs = TEST_FAILED, status = "failed", run = group_run(1) })
    eq(code, 1, out)
    ok(out:find("1 pass 8cb600", 1, true), out)
    ok(out:find("2 fail 8cb600", 1, true), out)
    ok(out:find("    output of test", 1, true), out)
    ok(not out:find("output of lint", 1, true), out)
    ok(body:find("2 fail 8cb600", 1, true), body)
end)

local STRAY_FAILED = PASSED .. ',{"name":"test-release","state":"failed","exit_code":1}'

test("a failed run marks every row fail and names the job no row claims", function()
    local out, code, body =
        group_check({ jobs = STRAY_FAILED, status = "failed", run = group_run(0) })
    eq(code, 1, out)
    ok(body:find("1 fail 8cb600", 1, true), body)
    ok(body:find("2 fail 8cb600", 1, true), body)
    ok(out:find("job test-release failed and no row names it.", 1, true), out)
end)

test("a run that reads failed with every job passed marks every row fail", function()
    local out, code, body = group_check({ jobs = PASSED, status = "failed", run = group_run(0) })
    eq(code, 1, out)
    ok(body:find("1 fail 8cb600", 1, true), body)
    ok(body:find("2 fail 8cb600", 1, true), body)
    ok(out:find("the run was failed, not passed.", 1, true), out)
end)

test("a lint row and a test row with words run as two ci runs, so lint gets no words", function()
    -- Check a lint row beside a test row that names a suite, each on a fake dev
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
        own = 'echo "run 075b00"; exit 0',
        logs = A_PASSED,
    })

    -- Expect no shared ci run, and the words on the test row only
    eq(code, 0, out)
    ok(not log:find("mine/check/", 1, true), log)
    ok(log:find("dev --remote --detach lint\n", 1, true), log)
    ok(log:find("dev --remote --detach test -- tests/a_test.lua", 1, true), log)
end)

test("a shared ci run over the whole pipeline names no job", function()
    local out, code, _, log = group_check({ jobs = PASSED, run = group_run(0) })
    eq(code, 0, out)
    ok(not log:find("--job", 1, true), log)
    ok(log:find("run --tree local --follow --", 1, true), log)
    ok(not log:find("--local", 1, true), log)
end)

test("a job outside the rows of a shared run does not fail them", function()
    local jobs = PASSED .. ',{"name":"docs","state":"failed","exit_code":1}'
    local out, code, body = group_check({
        jobs = jobs,
        status = "failed",
        run = group_run(0),
        pipeline = WIDE_PIPELINE,
    })
    eq(code, 0, out)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("a failed job of a shared run in a wider pipeline fails only its own row", function()
    local out, code, body = group_check({
        jobs = TEST_FAILED,
        status = "failed",
        run = group_run(1),
        pipeline = WIDE_PIPELINE,
    })
    eq(code, 1, out)
    ok(body:find("1 pass 8cb600", 1, true), body)
    ok(body:find("2 fail 8cb600", 1, true), body)
end)

local FOLD_ROWS = {
    "dev --remote lint",
    "dev --remote test",
    "dev --remote test -- tests/x_test.lua",
    "dev --remote test -- tests/y_test.lua",
}
local FOLD_PASSED = 'echo "PASS tests/x_test.lua"; echo "PASS tests/y_test.lua"'
local FOLD_ONE_FAILED = 'echo "PASS tests/x_test.lua"; echo "FAIL tests/y_test.lua"'

test("a named test row starts no ci run of its own beside a plain test row", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    ok(not log:find("-- tests/x_test.lua", 1, true), log)
    ok(log:find("logs 8cb600 --job test", 1, true), log)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("a named Rust test row folds into a plain test row and records the tests it read", function()
    -- Log three passing lines a substring word selects
    local lines = {}
    for _, suffix in ipairs({ "a", "b", "c" }) do
        local name = "app box::tests::targets_should_" .. suffix
        table.insert(lines, 'echo "        PASS [   0.030s] ( 440/3103) ' .. name .. '"')
    end

    -- Fold the named row into the plain test row
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- targets_should" },
        logs = table.concat(lines, "; "),
    })

    -- Expect one ci run, a pass on the host run id and the reason line under the row
    eq(code, 0, out)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    ok(not log:find("-- targets_should", 1, true), log)
    eq(check.parse(body).rows[3].result, "pass")
    eq(check.parse(body).rows[3].run_id, "8cb600")
    ok(body:find("targets_should matched 3 tests:", 1, true), body)
end)

test("check --rows prints no narrowing note for a test row it leaves out", function()
    -- Narrow the test row to a suite the commit adds, and name only the third row
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "3",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
    })

    -- Expect no line about the row left out
    eq(code, 0, out)
    ok(not out:find("narrowed", 1, true), out)

    -- Name the test row and expect its note
    out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "1,2",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
        own = "exit 0",
    })
    eq(code, 0, out)
    ok(out:find("Row 2 narrowed to 1 suites.", 1, true), out)
end)

test("a narrowed row note names ship when the release rows hold the test row", function()
    -- Narrow the test row in a project whose release rows run the plain test row
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = "exit 0",
        release = '["dev --remote lint", "dev --remote test"]',
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
    })

    -- Expect the note to say ship runs the whole suite
    eq(code, 0, out)
    ok(out:find("Row 2 narrowed to 1 suites. That is not a full test run.", 1, true), out)
    ok(out:find("`dev board ship` runs the whole suite.", 1, true), out)
    ok(not out:find("No later step", 1, true), out)
end)

test(
    "a narrowed row note says no later step runs the whole suite without a release test row",
    function()
        -- Narrow the test row in a project whose release rows hold no plain test row
        local out, code = group_check({
            jobs = PASSED,
            run = group_run(0),
            only = "2",
            own = "exit 0",
            release = '["dev --remote lint"]',
            rows = { "dev --remote lint", "dev --remote test", "true" },
            touch = "tests/b_test.lua",
        })

        -- Expect the note to send the lead to the plain test row
        eq(code, 0, out)
        ok(out:find("Row 2 narrowed to 1 suites. That is not a full test run.", 1, true), out)
        ok(
            out:find(
                "No later step runs the whole suite, so run plain `dev --remote test` first"
                    .. " when the card needs one.",
                1,
                true
            ),
            out
        )
        ok(not out:find("ship", 1, true), out)
    end
)

test("a narrowed row note says no later step runs the whole suite with no release rows", function()
    -- Narrow the test row in a project that sets no release rows at all
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = "exit 0",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
    })

    -- Expect the note to send the lead to the plain test row
    eq(code, 0, out)
    ok(out:find("No later step runs the whole suite", 1, true), out)
    ok(not out:find("ship", 1, true), out)
end)

test("check --rows naming one test row prints only that row's narrowing note", function()
    -- Fake the dev a lone test row starts, so no real dev or ci runs
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = "exit 0",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        touch = "tests/b_test.lua",
    })

    -- Expect the note for row 2, and the fake dev to have run the narrowed row
    eq(code, 0, out)
    ok(out:find("Row 2 narrowed to 1 suites.", 1, true), out)
    ok(not out:find("Row 1", 1, true), out)
    ok(not out:find("Row 3", 1, true), out)
    ok(log:find("test -- tests/b_test.lua", 1, true), log)
end)

test("check names the suites that only a touched module file name added to the row", function()
    -- Touch a module that one suite requires and another suite reads by its path
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = "exit 0",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        files = {
            ["lua/m.lua"] = "return 1\n",
            ["tests/a_test.lua"] = 'local m = require("m")\n',
            ["tests/x_test.lua"] = 'local text = fs.read("lua/m.lua")\n',
        },
        touch = "lua/m.lua",
    })

    -- Expect both suites to run, and the note to name only the one the name match added
    eq(code, 0, out)
    ok(
        out:find(
            "Row 2 narrowed to 2 suites. 1 of them only because their text names a changed file"
                .. " or quotes a folder that holds it: tests/x_test.lua.",
            1,
            true
        ),
        out
    )
    ok(log:find("test -- tests/a_test.lua tests/x_test.lua", 1, true), log)
end)

test("narrowing note names the suites the folder rule added", function()
    -- Touch a module that one suite requires and another suite reaches by a quoted folder
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "2",
        own = "exit 0",
        rows = { "dev --remote lint", "dev --remote test", "true" },
        files = {
            ["lua/m.lua"] = "return 1\n",
            ["tests/a_test.lua"] = 'local m = require("m")\n',
            ["tests/w_test.lua"] = 'local all = fs.walk("lua")\n',
        },
        touch = "lua/m.lua",
    })

    -- Expect both suites to run, and the note to name the one the folder rule added
    eq(code, 0, out)
    ok(
        out:find(
            "Row 2 narrowed to 2 suites. 1 of them only because their text names a changed file"
                .. " or quotes a folder that holds it: tests/w_test.lua.",
            1,
            true
        ),
        out
    )
    ok(log:find("test -- tests/a_test.lua tests/w_test.lua", 1, true), log)
end)

test("check --rows prints the mac-only note only for a mac row it names", function()
    -- List two mac-only suites and name the first of their rows
    local other = "tests/lua/other_mac_test.lua"
    local config = table.concat({
        "[board]",
        'backend = "local"',
        'name = "mine"',
        "",
        "[board.check]",
        'mac_only = ["' .. MAC_FILE .. '", "' .. other .. '"]',
        "",
    }, "\n")
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "1,2",
        rows = { "true", MAC_ROW, "dev --remote test -- " .. other },
        files = { [".dev/config.toml"] = config, [MAC_FILE] = "x\n", [other] = "x\n" },
    })

    -- Expect the note for the named row and none for the other
    eq(code, 0, out)
    ok(out:find("Not running row 2 of 3.", 1, true), out)
    ok(not out:find("Not running row 3", 1, true), out)
end)

test("check --rows keeps an unchosen named test row out of the plain test row's run", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        only = "1,2,3",
        partial = true,
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    ok(not log:find("y_test.lua", 1, true), log)
    eq(check.parse(body).rows, {
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.PASS, run_id = "8cb600" },
        { result = check.Result.NOT_RUN, run_id = "-" },
    })
end)

test("a folded row reads the test log of the run a reused test job names", function()
    local reused = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"passed","exit_code":0,"reused_from":"5ea111"}'
    local out, code, body, log = group_check({
        jobs = reused,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = '[ "$2" = 5ea111 ] && { ' .. FOLD_PASSED .. '; } || echo "nothing"',
    })
    eq(code, 0, out)
    ok(log:find("logs 5ea111 --job test", 1, true), log)
    ok(not log:find("logs 8cb600", 1, true), log)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600", reused = "5ea111" })
    eq(check.parse(body).rows[4], { result = "pass", run_id = "8cb600", reused = "5ea111" })
end)

test("a folded row reads the host run log when only the lint job was reused", function()
    local reused = '{"name":"lint","state":"passed","exit_code":0,"reused_from":"5ea111"},'
        .. '{"name":"test","state":"passed","exit_code":0}'
    local out, code, body, log = group_check({
        jobs = reused,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = '[ "$2" = 8cb600 ] && { ' .. FOLD_PASSED .. '; } || echo "nothing"',
    })
    eq(code, 0, out)
    ok(log:find("logs 8cb600 --job test", 1, true), log)
    ok(not log:find("logs 5ea111", 1, true), log)
    eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600" })
    eq(check.parse(body).rows[4], { result = "pass", run_id = "8cb600" })
end)

test("a folded row records its own result from the test log", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_FAILED,
    })
    eq(code, 1, out)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "fail", run_id = "8cb600", reason = "FAIL tests/y_test.lua" },
    })
    ok(out:find("3 pass 8cb600 dev --remote test -- tests/x_test.lua", 1, true), out)
    ok(out:find("4 fail 8cb600 dev --remote test -- tests/y_test.lua", 1, true), out)
end)

local FOLD_ONE_NAMED = 'echo "PASS tests/x_test.lua"'

test("a folded row the test log never names runs on its own", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = "exit 0",
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    eq(check.parse(body).rows[3].result, "pass")
    eq(check.parse(body).rows[4].result, "pass")
    ok(not out:find("no result line names", 1, true), out)
end)

test("a folded row whose host log is empty runs on its own", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = "",
        own = "exit 0",
    })
    eq(code, 0, out)
    ok(log:find("dev --remote test -- tests/x_test.lua", 1, true), log)
    ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    eq(check.parse(body).rows[3].result, "pass")
    eq(check.parse(body).rows[4].result, "pass")
end)

test("a folded row that runs on its own records its own failure", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = "exit 1",
    })
    eq(code, 1, out)
    ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    eq(check.parse(body).rows[3].result, "pass")
    eq(check.parse(body).rows[4].result, "fail")
end)

test("folded rows whose host log holds no result line record an error and start no run", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = 'echo "error[E0432]: unresolved import"',
        own = "exit 0",
    })
    eq(code, 1, out)
    ok(not log:find("dev --remote test -- tests/", 1, true), log)
    eq(check.parse(body).rows[3].result, "error")
    eq(check.parse(body).rows[3].reason, "no result line names tests/x_test.lua")
    eq(check.parse(body).rows[4].result, "error")
    eq(check.parse(body).rows[4].reason, "no result line names tests/y_test.lua")
    ok(out:find("with no test result in its log", 1, true), out)
end)

test("a folded guest the host log names alone runs apart from the one it does not", function()
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = "exit 0",
    })
    eq(code, 0, out)
    ok(not log:find("dev --remote test -- tests/x_test.lua", 1, true), log)
    ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    ok(not out:find("with no test result in its log", 1, true), out)
end)

local OWN_RUN = 'echo "run 075b00"; exit 0'

test("a named row whose own run log names no such test is an error", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = OWN_RUN,
    })
    eq(code, 1, out)
    ok(log:find("logs 075b00 --job test", 1, true), log)
    local rows = check.parse(body).rows
    eq(rows[3].result, "pass")
    eq(rows[4].result, "error")
    eq(rows[4].run_id, "075b00")
    ok(rows[4].reason:find("no result line names tests/y_test.lua", 1, true), body)
end)

test("a named row whose own run log names it still passes", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED .. '; [ "$2" = 075b00 ] && echo "PASS tests/y_test.lua"',
        own = OWN_RUN,
    })
    eq(code, 0, out)
    eq(check.parse(body).rows[4], { result = "pass", run_id = "075b00" })
end)

test("a named row's own run under expect-fail is an error when the log never names it", function()
    local out, _, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_NAMED,
        own = OWN_RUN,
        expect_fail = true,
    })
    local rows = check.parse(body).rows
    eq(rows[4].result, "error", out)
    eq(rows[4].run_id, "075b00")
    ok(rows[4].reason:find("no result line names tests/y_test.lua", 1, true), body)
end)

local LONE_ROW = { "dev --remote test -- tests/y_test.lua" }

local OWN_RUN_FAILED = 'echo "run 075b00"; exit 1'

test("an expect-fail named row that exits 0 is an error when the log lacks it", function()
    local out, _, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = FOLD_ONE_NAMED,
        own = OWN_RUN,
        expect_fail = true,
    })
    local rows = check.parse(body).rows
    eq(rows[1].result, "error", out)
    eq(rows[1].run_id, "075b00")
    ok(rows[1].reason:find("no result line names tests/y_test.lua", 1, true), body)
end)

test("an expect-fail named row that exits 1 is an error when the log lacks it", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = FOLD_ONE_NAMED,
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    eq(code, 1, out)
    ok(log:find("logs 075b00 --job test", 1, true), log)
    local rows = check.parse(body).rows
    eq(rows[1].result, "error", out)
    ok(rows[1].reason:find("no result line names tests/y_test.lua", 1, true), body)
end)

test("an expect-fail named row that exits 1 is red when the log shows it failing", function()
    local out, code, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = 'echo "FAIL tests/y_test.lua"',
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    eq(code, 0, out)
    local rows = check.parse(body).rows
    eq(rows[1].result, "fail", out)
    eq(rows[1].run_id, "075b00")
end)

test("an expect-fail row of two names is an error when the log lacks one", function()
    local out, _, body = group_check({
        jobs = PASSED,
        rows = { "dev --remote test -- tests/x_test.lua tests/y_test.lua" },
        logs = 'echo "FAIL tests/y_test.lua"',
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    local row = check.parse(body).rows[1]
    eq(row.result, "error", out)
    ok(row.reason:find("no result line names tests/x_test.lua", 1, true), body)
end)

test("an expect-fail named row that exits 1 is a pass when the log shows it passing", function()
    local out, code, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = 'echo "PASS tests/y_test.lua"',
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    eq(code, 1, out)
    local row = check.parse(body).rows[1]
    eq(row.result, "pass", out)
    ok(row.reason:find("no failed result line names tests/y_test.lua", 1, true), body)
end)

test("an expect-fail row of two names is a pass when one name only passes", function()
    local out, code, body = group_check({
        jobs = PASSED,
        rows = { "dev --remote test -- tests/x_test.lua tests/y_test.lua" },
        logs = 'echo "FAIL tests/y_test.lua"; echo "PASS tests/x_test.lua"',
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    eq(code, 1, out)
    local row = check.parse(body).rows[1]
    eq(row.result, "pass", out)
    ok(row.reason:find("no failed result line names tests/x_test.lua", 1, true), body)
end)

test(
    "an expect-fail row of two names is an error when one name is absent and one passes",
    function()
        local out, _, body = group_check({
            jobs = PASSED,
            rows = { "dev --remote test -- tests/x_test.lua tests/y_test.lua" },
            logs = 'echo "PASS tests/y_test.lua"',
            own = OWN_RUN_FAILED,
            expect_fail = true,
        })
        local row = check.parse(body).rows[1]
        eq(row.result, "error", out)
        ok(row.reason:find("no result line names tests/x_test.lua", 1, true), body)
    end
)

test("an expect-fail row of two names is red when each name fails", function()
    local out, code, body = group_check({
        jobs = PASSED,
        rows = { "dev --remote test -- tests/x_test.lua tests/y_test.lua" },
        logs = 'echo "FAIL tests/y_test.lua"; echo "FAIL tests/x_test.lua"',
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    eq(code, 0, out)
    eq(check.parse(body).rows[1].result, "fail", out)
end)

test("a lone named row that exits 1 under expect-fail is an error when its log is empty", function()
    local out, _, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = "",
        own = OWN_RUN_FAILED,
        expect_fail = true,
    })
    local row = check.parse(body).rows[1]
    eq(row.result, "error", out)
    ok(row.reason:find("075b00 is empty", 1, true), body)
end)

test("a lone named row that exits 1 in a run keeps its failure without a log read", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = FOLD_ONE_NAMED,
        own = OWN_RUN_FAILED,
    })
    eq(code, 1, out)
    ok(not log:find("logs 075b00", 1, true), log)
    eq(check.parse(body).rows[1].result, "fail")
end)

test("a named row reads the log of the run its test job reused", function()
    local reused = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"passed","exit_code":0,"reused_from":"5ea111"}'
    local _, _, body, log = group_check({
        jobs = reused,
        rows = LONE_ROW,
        logs = '[ "$2" = 5ea111 ] && echo "PASS tests/y_test.lua" || echo "PASS tests/x_test.lua"',
        own = OWN_RUN,
        expect_fail = true,
    })
    ok(log:find("logs 5ea111 --job test", 1, true), log)
    eq(check.parse(body).rows[1].result, "pass")
end)

test("a named row whose own run log is empty is an error", function()
    local _, _, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = "",
        own = OWN_RUN,
    })
    local row = check.parse(body).rows[1]
    eq(row.result, "error")
    ok(row.reason:find("075b00 is empty", 1, true), body)
end)

test("a named row that printed no run id keeps its exit-code result", function()
    local _, _, body = group_check({
        jobs = PASSED,
        rows = LONE_ROW,
        logs = FOLD_ONE_NAMED,
        own = "exit 0",
        expect_fail = true,
    })
    eq(check.parse(body).rows[1], { result = "pass", run_id = "-" })
end)

test("a folded row that a log line names starts no run of its own", function()
    local out, code, _, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 0, out)
    ok(not log:find("-- tests/y_test.lua", 1, true), log)
end)

test("a guest beside a kept host runs alone", function()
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
    eq(code, 1, out)
    ok(out:find("Row 3 of 5 passed in ci run 8cb600 at this commit", 1, true), out)
    ok(not log:find("logs 8cb600", 1, true), log)
    ok(log:find("dev --remote test -- tests/y_test.lua", 1, true), log)
    eq(check.parse(body).rows[5].result, "pass")
end)

test("a folded host and its guests read fail when a job outside test failed", function()
    local out, code, body, log = group_check({
        jobs = STRAY_FAILED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    for place = 1, 4 do
        eq(rows[place].result, "fail", body)
    end
    ok(rows[3].reason:find("test-release", 1, true), body)
    ok(rows[4].reason:find("test-release", 1, true), body)
    ok(not log:find("logs 8cb600", 1, true), log)
end)

local LINT_FAILED =
    '{"name":"lint","state":"failed","exit_code":1},{"name":"test","state":"passed","exit_code":0}'
local LINT_AND_TEST_FAILED =
    '{"name":"lint","state":"failed","exit_code":1},{"name":"test","state":"failed","exit_code":3}'

test(
    "a folded guest reads its test log when the job that failed is one another row names",
    function()
        local out, code, body, log = group_check({
            jobs = LINT_FAILED,
            status = "failed",
            run = group_run(0),
            rows = FOLD_ROWS,
            logs = FOLD_PASSED,
        })
        eq(code, 1, out)
        local rows = check.parse(body).rows
        eq(rows[1].result, "fail", body)
        eq(rows[2].result, "pass", body)
        eq(rows[3].result, "pass", body)
        eq(rows[4].result, "pass", body)
        ok(log:find("logs 8cb600 --job test", 1, true), log)
    end
)

test("a folded guest reads fail from the log when lint and the test job both failed", function()
    local out, code, body, log = group_check({
        jobs = LINT_AND_TEST_FAILED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_ONE_FAILED,
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[1].result, "fail", body)
    eq(rows[2].result, "fail", body)
    eq(rows[3].result, "pass", body)
    eq(rows[4].result, "fail", body)
    ok(rows[4].reason:find("tests/y_test.lua", 1, true), body)
    ok(not rows[4].reason:find("lint", 1, true), body)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    ok(not log:find("-- tests/y_test.lua", 1, true), log)
end)

test("a folded host and its guests read fail when the run reads failed", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    for place = 1, 4 do
        eq(rows[place].result, "fail", body)
    end
    ok(rows[3].reason:find("was failed, not passed.", 1, true), body)
    ok(not log:find("logs 8cb600", 1, true), log)
end)

test("a folded guest reads fail when ci cannot read the host run", function()
    local out, code, body, log = group_check({
        unreadable = true,
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[3].result, "fail", body)
    ok(rows[3].reason:find("unread, not passed.", 1, true), body)
    ok(not log:find("logs 8cb600", 1, true), log)
end)

test("an expect-fail guest of a broken run is an error, not the wanted failure", function()
    local out, _, body = group_check({
        jobs = STRAY_FAILED,
        status = "failed",
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
        expect_fail = true,
    })
    local rows = check.parse(body).rows
    ok(rows[3] and rows[3].result ~= "fail", out)
    ok(rows[4] and rows[4].result ~= "fail", out)
end)

test("a rerun does not keep a passed row whose run no longer reads passed", function()
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        again = { jobs = PASSED, status = "failed", run = group_run(0) },
    })
    eq(code, 1, out)
    ok(not out:find("so it is skipped", 1, true), out)
    ok(out:find("1 fail 8cb600", 1, true), out)
end)

test("a folded row of a host that timed out records timeout without a log read", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "running",
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
        timeout = "2",
        run = 'echo "run 8cb600"; sleep 30',
        watch = "sleep 30",
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[3], { result = "timeout", run_id = "8cb600" })
    eq(rows[4], { result = "timeout", run_id = "8cb600" })
    ok(not log:find("logs 8cb600", 1, true), log)
end)

test("a named row between the shared rows keeps its place in the record", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test -- tests/x_test.lua", "dev --remote test" },
        logs = FOLD_PASSED,
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("mine/check/", "")), 1, log)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("a folded directory row with a trailing slash reads the log by its plain name", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- tests/" },
        logs = FOLD_PASSED,
    })
    eq(code, 0, out)
    eq(check.parse(body).rows[3], { result = "pass", run_id = "8cb600" })
end)

test("a narrowed test run also runs the files of the named rows", function()
    local out, code, body, log, _, shown = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote test", "dev --remote test -- tests/x_test.lua" },
        logs = 'echo "PASS tests/x_test.lua"; echo "PASS tests/b_test.lua"',
        own = OWN_RUN,
        touch = "tests/b_test.lua",
        show = true,
    })
    eq(code, 0, out)
    ok(shown:find("1 pass 075b00 dev --remote test -- tests/b_test.lua", 1, true), shown)
    ok(body:find("1 pass 075b00 ran=tests/b_test.lua", 1, true), body)
    ok(log:find("-- tests/b_test.lua tests/x_test.lua", 1, true), log)
    ok(out:find("2 pass 075b00 dev --remote test -- tests/x_test.lua", 1, true), out)
end)

test("check records the manifest in ran ahead of the narrowed suites", function()
    -- Check a change that touches one suite in a project that holds a native suite
    local out, code, body, log = group_check({
        jobs = PASSED,
        run = group_run(0),
        rows = { "dev --remote test" },
        own = OWN_RUN,
        touch = "tests/b_test.lua",
        files = { ["tests/native/probe_test.lua"] = "x\n" },
    })

    -- Expect the manifest word first in ran, and the note to count the suite alone
    eq(code, 0, out)
    ok(body:find("1 pass 075b00 ran=Cargo.toml,tests/b_test.lua", 1, true), body)
    ok(log:find("test -- Cargo.toml tests/b_test.lua", 1, true), log)
    ok(out:find("Row 1 narrowed to 1 suites.", 1, true), out)
end)

test("the unlisted-row refusal of a narrowed own run names the card's row", function()
    -- Check a narrowed test row on its own run that source_tree_rows leaves out
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        tree = true,
        source_tree = true,
        source_rows = '["dev --remote lint"]',
        touch = "tests/b_test.lua",
        own = OWN_RUN,
        rows = { "dev --remote test" },
    })

    -- Expect the card's row without the suite narrowing added
    eq(code, 1, out)
    ok(
        out:find(
            "but row dev --remote test is not listed in board.check.source_tree_rows.",
            1,
            true
        ),
        out
    )
    ok(not out:find("tests/b_test.lua is not listed", 1, true), out)
end)

test("the reused-run refusal of a narrowed own run names the card's row", function()
    -- Check a narrowed test row on its own run whose reused run declares a source tree
    local out, code = group_check({
        jobs = '{"name":"lint","state":"passed","exit_code":0},'
            .. '{"name":"test","state":"passed","exit_code":0,"reused_from":"5ea111"}',
        run = group_run(0),
        tree = true,
        reused_tree = true,
        reused_source_tree = true,
        source_rows = '["dev --remote lint"]',
        touch = "tests/b_test.lua",
        own = OWN_RUN,
        rows = { "dev --remote test" },
    })

    -- Expect the card's row without the suite narrowing added
    eq(code, 1, out)
    ok(out:find("took its result from run 5ea111, which declares source tree", 1, true), out)
    ok(
        out:find(
            ", but row dev --remote test is not listed in board.check.source_tree_rows.",
            1,
            true
        ),
        out
    )
    ok(not out:find("tests/b_test.lua is not listed", 1, true), out)
end)

test("narrow = false runs a plain test row whole and records no ran field", function()
    -- Check a change that touches one suite with narrowing off
    local out, code, body, log, _, shown = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = "false",
        show = true,
    })

    -- Expect the row as written and no suites on it
    eq(code, 0, out)
    eq(check.parse(body).rows[2].ran, nil)
    ok(not body:find("ran=", 1, true), body)
    ok(not out:find("narrowed", 1, true), out)
    ok(not log:find("tests/b_test.lua", 1, true), log)
    ok(shown:find("2 pass 8cb600 dev --remote test", 1, true), shown)
    ok(not shown:find("dev --remote test --", 1, true), shown)
end)

test("narrow = true narrows a plain test row like an unset setting", function()
    -- Check the same change with narrowing on
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = "true",
        own = OWN_RUN,
        rows = { "dev --remote test" },
    })

    -- Expect the row narrowed to the touched suite
    eq(code, 0, out)
    ok(body:find("1 pass 075b00 ran=tests/b_test.lua", 1, true), body)
end)

test("a narrow setting that is no boolean is refused", function()
    -- Check under a text value
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        touch = "tests/b_test.lua",
        narrow = '"no"',
    })

    -- Expect exit 1 naming the setting
    eq(code, 1, out)
    ok(out:find("board.check.narrow", 1, true), out)
end)

test("a zero-exit shared run records error for a row whose job is unfinished", function()
    -- Report the test job as still running
    local jobs = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"running","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that says why
    eq(code, 1, out)
    ok(body:find("1 pass 8cb600", 1, true), body)
    ok(body:find("2 error 8cb600", 1, true), body)
    ok(out:find("The ci run 8cb600: job test was running, not passed.", 1, true), out)
end)

test("a zero-exit shared run records error for a row whose job still waits", function()
    -- Report the test job as still waiting
    local jobs = '{"name":"lint","state":"passed","exit_code":0},'
        .. '{"name":"test","state":"waiting","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that says why and shows no output
    eq(code, 1, out)
    ok(body:find("2 error 8cb600", 1, true), body)
    ok(out:find("job test was waiting, not passed.", 1, true), out)
    ok(not out:find("output of test", 1, true), out)
end)

test("a zero-exit shared run names a job ci did not list", function()
    -- Report the lint job alone
    local jobs = '{"name":"lint","state":"passed","exit_code":0}'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ jobs = jobs, run = group_run(0) })

    -- Check the test row is an error that names the missing job
    eq(code, 1, out)
    ok(body:find("2 error 8cb600", 1, true), body)
    ok(out:find("job test is not among the jobs ci read.", 1, true), out)
end)

test("a zero-exit shared run records error for every row when ci cannot list the jobs", function()
    local out, code, body = group_check({ unreadable = true, run = group_run(0) })
    eq(code, 1, out)
    ok(body:find("1 error 8cb600", 1, true), body)
    ok(body:find("2 error 8cb600", 1, true), body)
    ok(out:find("The ci run 8cb600: its jobs could not be read.", 1, true), out)
end)

test("a jobs read that fails says ci's last stderr line in the row's reason and tail", function()
    -- Fail the jobs read with an ssh refusal after a banner line
    local ssh = "Permission denied (publickey)."
    local ps = 'echo "connecting" >&2; echo "' .. ssh .. '" >&2; exit 255'

    -- Check a card whose shared run exits zero
    local out, code, body = group_check({ ps = ps, run = group_run(0) })

    -- Expect the reason on both rows and at the head of the tail
    eq(code, 1, out)
    local why = "The ci run 8cb600: its jobs could not be read. The ci ps call exited 255: " .. ssh
    ok(body:find("1 error 8cb600\n  " .. why, 1, true), body)
    ok(body:find("2 error 8cb600\n  " .. why, 1, true), body)
    ok(out:find(why .. "\n", 1, true), out)
    ok(not body:find("connecting", 1, true), body)
end)

test("a jobs read that fails with nothing on stderr says so", function()
    local out, code = group_check({ ps = "exit 3", run = group_run(0) })
    eq(code, 1, out)
    local why = "its jobs could not be read. The ci ps call exited 3 and printed nothing"
    ok(out:find(why, 1, true), out)
end)

test("a jobs read that fails with a line without a period ends it with one", function()
    local out, code = group_check({
        ps = 'echo "connection refused" >&2; exit 255',
        run = group_run(0),
    })
    eq(code, 1, out)
    ok(out:find("The ci ps call exited 255: connection refused.\n", 1, true), out)
end)

test("a jobs read that is not JSON says so in the row's reason", function()
    local out, code, body = group_check({ ps = "echo 'no json here'", run = group_run(0) })
    eq(code, 1, out)
    local why = "its jobs could not be read. The ci ps call printed output that is not JSON."
    ok(body:find(why, 1, true), body)
    ok(out:find(why, 1, true), out)
end)

test("a jobs read with no jobs list says so in the row's reason", function()
    local out, code, body = group_check({ ps = [[echo '{"status":"passed"}']], run = group_run(0) })
    eq(code, 1, out)
    local why = "its jobs could not be read. The ci ps call printed a document with no jobs list."
    ok(body:find(why, 1, true), body)
    ok(out:find(why, 1, true), out)
end)

test("a folded guest reads the same when the jobs read fails with a stderr line", function()
    local out, code, body, log = group_check({
        ps = 'echo "Permission denied (publickey)." >&2; exit 255',
        run = group_run(0),
        rows = FOLD_ROWS,
        logs = FOLD_PASSED,
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[3].result, "fail", body)
    eq(rows[3].reason, "The ci run 8cb600 was unread, not passed.")
    ok(not log:find("logs 8cb600", 1, true), log)
end)

test("a named row's own run reads the same when its second jobs read fails", function()
    -- Answer the first jobs read and fail every later one with a stderr line
    local ps = table.concat({
        'if [ -f "$CI_LOG.seen" ]; then echo "Permission denied (publickey)." >&2; exit 255; fi',
        'touch "$CI_LOG.seen"',
        'echo \'{"status":"passed","jobs":[{"name":"lint","state":"passed","exit_code":0},'
            .. '{"name":"test","state":"passed","exit_code":0,"reused_from":"5ea111"}]}\'',
    }, "; ")

    -- Check a named row that runs on its own
    local _, _, body, log = group_check({
        ps = ps,
        rows = LONE_ROW,
        logs = '[ "$2" = 5ea111 ] && echo "PASS tests/y_test.lua" || echo "PASS tests/x_test.lua"',
        own = OWN_RUN,
        expect_fail = true,
    })

    -- Expect the log of the row's own run, since the reused run could not be read
    ok(log:find("logs 075b00 --job test", 1, true), log)
    ok(not log:find("5ea111", 1, true), log)
    eq(check.parse(body).rows[1].result, "error")
end)

test("a shared run the hub refused records nothing and names its first row", function()
    local out, code, body = group_check({ jobs = PASSED, run = REFUSED_STUB })
    eq(code, 1, out)
    eq(body, nil)
    ok(out:find("The ci hub refused row 1 (dev --remote lint).", 1, true), out)
    ok(out:find("The hub said: " .. REFUSAL, 1, true), out)
end)

test("a shared run that outlasts the limit records every row as a timeout", function()
    local out, code, body = group_check({
        jobs = PASSED,
        status = "running",
        run = 'echo "run 8cb600"; sleep 30',
        timeout = "2",
    })
    eq(code, 1, out)
    local reason = "The ci run was running at the limit and may still finish."
    ok(body:find("1 timeout 8cb600\n  " .. reason, 1, true), body)
    ok(body:find("2 timeout 8cb600\n  " .. reason, 1, true), body)
end)

test("a shared run that sits queued past the limit records its rows once it ends", function()
    local out, code, body = group_check({
        jobs = PASSED,
        queued_until_watched = true,
        run = 'echo "run 8cb600"; sleep 30',
        watch = 'touch "$CI_LOG.ended"',
        timeout = "2",
    })
    eq(code, 0, out)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("a row whose wait ends early names its run and the command that records it", function()
    local out, code = group_check({
        jobs = PASSED,
        status = "running",
        run = 'echo "run 8cb600"; sleep 30',
        timeout = "2",
    })
    eq(code, 1, out)
    ok(out:find("rows 1, 2 run 8cb600", 1, true), out)
    ok(out:find("`dev board check %x+ %-%-run 8cb600`"), out)
end)

test("check --run records the rows from a run that has ended", function()
    local out, code, body, log = group_check({ jobs = PASSED, attach = "8cb600" })
    eq(code, 0, out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    ok(not log:find("run --tree local", 1, true), log)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("check --run records a failed job of the named run", function()
    local out, code, body = group_check({
        jobs = TEST_FAILED,
        status = "failed",
        attach = "8cb600",
        watch = "exit 1",
    })
    eq(code, 1, out)
    ok(body:find("1 pass 8cb600", 1, true), body)
    ok(body:find("2 fail 8cb600", 1, true), body)
end)

test("check --run refuses a run of another commit and records nothing", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        attach = "8cb600",
        source = "abcdef012345",
    })
    eq(code, 1, out)
    eq(body, nil)
    ok(out:find("is of commit abcdef012345, not the checked commit", 1, true), out)
    ok(out:find("and its tree differs", 1, true), out)
    ok(not log:find("watch", 1, true), log)
end)

test("check --run refuses a bad run id and a card with no shared run", function()
    -- Give a card one row with no shared run
    local root, home = git_root()
    local id = card_with(root, home, { "true" })

    -- Refuse a run id that is no hex word
    local _, code = dev(root, home, { "board", "check", id, "--run", "xyz" })
    eq(code, 2)

    -- Refuse a run id when the card has no shared run
    local out
    out, code = dev(root, home, { "board", "check", id, "--run", "8cb600" })
    eq(code, 1, out)
    ok(out:find("--run has nothing to record", 1, true), out)

    -- Refuse it under expect-fail as well
    out, code = dev(root, home, { "board", "check", id, "--run", "8cb600", "--expect-fail" })
    eq(code, 1, out)
    ok(out:find("--run has nothing to record", 1, true), out)
end)

test("check --run --expect-fail records the run rows as expect-fail", function()
    local out, code, body = group_check({
        jobs = TEST_FAILED,
        status = "failed",
        attach = "8cb600",
        expect_fail = true,
    })
    eq(code, 0, out)
    ok(body:find("mode=expect-fail", 1, true), body)
    ok(body:find("2 fail 8cb600", 1, true), body)
end)

test("check --run --expect-fail exits 1 when the run rows passed", function()
    local out, code, body = group_check({
        jobs = PASSED,
        attach = "8cb600",
        expect_fail = true,
    })
    eq(code, 1, out)
    ok(out:find("a new row should fail, and none did", 1, true), out)
    ok(body:find("mode=expect-fail", 1, true), body)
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
    must(os.run({ "chmod", "755", bin .. "/ci", bin .. "/dev" }))
    local log = support.tempdir() .. "/ci.log"
    local env = { PATH = bin .. ":" .. os.getenv("PATH"), CI_LOG = log, DEV_AGENT = "" }

    -- Check the card expecting failure and read back its record
    local out, status = dev(root, home, { "board", "check", id, "--expect-fail" }, nil, env)
    local held = comments(home)
    return out, status, held[#held] and held[#held].body, fs.read(log) or ""
end

test("an expect-fail named row starts no ci run of its own", function()
    local out, _, body, log =
        baseline_check('echo "PASS tests/x_test.lua"; echo "PASS tests/y_test.lua"')
    eq(select(2, log:gsub("dev %-%-remote test", "")), 1, out .. log)
    ok(log:find("logs 8cb600 --job test", 1, true), log)
    eq(#check.parse(body).rows, 3, body)
end)

test("an expect-fail named row missing from the log records error", function()
    local out, code, body = baseline_check('echo "PASS tests/a_test.lua"')
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[2].result, "error", body)
    eq(rows[3].result, "error", body)
    eq(rows[3].run_id, "8cb600", body)
    ok(rows[3].reason:find("no result line names tests/y_test.lua", 1, true), body)
end)

test("an expect-fail named row the log shows failing still records fail", function()
    local failing = 'echo "FAIL tests/x_test.lua"; echo "FAIL tests/y_test.lua"'
    local out, code, body = baseline_check(failing)
    eq(code, 0, out)
    local rows = check.parse(body).rows
    eq(rows[2].result, "fail", body)
    eq(rows[3].result, "fail", body)
end)

test("an expect-fail named row that trunk passes still proves nothing", function()
    local out, code, body = baseline_check('echo "PASS tests/x_test.lua"')
    eq(code, 1, out)
    eq(check.parse(body).rows[2].result, "pass", body)
    ok(out:find("the passing ones prove nothing", 1, true), out)
end)

test("an expect-fail named row with an empty test log is an error", function()
    local out, code, body, log = baseline_check("true")
    eq(code, 1, out)
    ok(log:find("dev --remote test -- tests/x_test.lua", 1, true), log)
    local row = check.parse(body).rows[2]
    eq(row.result, "error", body)
    ok(row.reason:find("8cb600 is empty", 1, true), body)
end)

test("check --run records a one-row card from a run that has ended", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        attach = "8cb600",
        rows = { "dev --remote test -- tests/a_test.lua" },
        logs = A_PASSED,
    })
    eq(code, 0, out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    eq(check.parse(body).rows, { { result = "pass", run_id = "8cb600" } })
end)

test("check --run records a passed run for a hyphenated job row", function()
    local out, code, body, log = group_check({
        jobs = '{"name":"test-macos","state":"passed","exit_code":0}',
        pipeline = '{"name":"test-macos"}',
        attach = "8cb600",
        rows = { "dev --remote test-macos" },
    })
    eq(code, 0, out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    eq(check.parse(body).rows, { { result = "pass", run_id = "8cb600" } })
end)

local OWN_ROW = "dev --remote platformtest"

---The project files of a runs_local command that no pipeline job shares its name with
local OWN_FILES = {
    [".dev/commands/platformtest.luau"] = table.concat({
        'local c = require("@dev/command")',
        'return c({ summary = "Test the platforms.", runs_local = true, run = function() end })',
        "",
    }, "\n"),
}
local CLIENT_PASSED = '{"name":"client","state":"passed","exit_code":0}'
local CLIENT_FAILED = '{"name":"client","state":"failed","exit_code":3}'

test("a row of a runs_local command that exits 0 on a passed run records pass", function()
    -- Start the row's own run, whose jobs carry no job named like the command
    local out, code, body, log = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = CLIENT_PASSED,
        own = 'echo "run 8cb600"',
    })

    -- Expect the plain row to run as the command and pass on the run's state
    eq(code, 0, out)
    ok(log:find("dev --remote platformtest", 1, true), log)
    ok(not out:find("is not among the jobs", 1, true), out)
    eq(check.parse(body).rows, { { result = "pass", run_id = "8cb600" } })
end)

test("a row of a runs_local command that exits non-zero records fail and names its run", function()
    local out, code, body = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = CLIENT_FAILED,
        status = "failed",
        own = 'echo "run 8cb600"; exit 3',
    })
    eq(code, 1, out)
    ok(out:find("1 fail 8cb600 dev --remote platformtest", 1, true), out)
    eq(check.parse(body).rows, { { result = "fail", run_id = "8cb600" } })
end)

test("check --run records a passed run for a row of a runs_local command", function()
    local out, code, body, log = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = CLIENT_PASSED,
        attach = "8cb600",
    })
    eq(code, 0, out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    ok(not out:find("is not among the jobs", 1, true), out)
    eq(check.parse(body).rows, { { result = "pass", run_id = "8cb600" } })
end)

test("check --run records a failed run for a row of a runs_local command as fail", function()
    local out, code, body = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = CLIENT_FAILED,
        status = "failed",
        attach = "8cb600",
        watch = "exit 1",
    })
    eq(code, 1, out)
    eq(check.parse(body).rows, { { result = "fail", run_id = "8cb600" } })
end)

test("lint and test rows still share one ci run beside a runs_local command row", function()
    -- Check a card holding the two job rows and the command's row
    local out, code, body, log = group_check({
        rows = { "dev --remote lint", "dev --remote test", OWN_ROW },
        files = OWN_FILES,
        jobs = PASSED,
        run = group_run(0),
        own = 'echo "run 8cb600"',
    })

    -- Expect one shared run, and the command run on its own without a detached start
    eq(code, 0, out)
    eq(select(2, log:gsub("\n", "")), 2, log)
    ok(log:find("dev --remote platformtest", 1, true), log)
    ok(not log:find("--detach", 1, true), log)
    eq(#check.parse(body).rows, 3)
    ok(out:find("3 pass 8cb600 dev --remote platformtest", 1, true), out)
end)

test("a row of a runs_local command that exits 0 on a run that failed records error", function()
    local out, code, body = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = CLIENT_FAILED,
        status = "failed",
        own = 'echo "run 8cb600"',
    })
    eq(code, 1, out)
    eq(check.parse(body).rows[1].result, "error")
end)

test("check --run records error for a runs_local row whose run is still going", function()
    local out, code, body = group_check({
        rows = { OWN_ROW },
        files = OWN_FILES,
        jobs = '{"name":"client","state":"running","exit_code":0}',
        status = "running",
        attach = "8cb600",
    })
    eq(code, 1, out)
    eq(check.parse(body).rows[1].result, "error")
    ok(out:find("the run was running, not passed.", 1, true), out)
end)

local TIMED_OUT = 'echo "run 8cb600"; sleep 30'

test("check --run --row replaces only the timed-out row of the earlier record", function()
    local out, code, body, log = group_check({
        jobs = PASSED,
        status = "running",
        run = TIMED_OUT,
        timeout = "2",
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    ok(out:find("recorded on", 1, true), out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(#rows, 2)
    eq(rows[1].result, "timeout")
    eq(rows[2], { result = "pass", run_id = "8cb600" })
end)

test("a --row run that times out again names --row in its hint", function()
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
    eq(code, 1, out)
    ok(out:find("`dev board check %x+ %-%-run 8cb600 %-%-row 2`"), out)
end)

test("check --run --row at a commit with no record writes a partial record of that row", function()
    local out, code, body, log =
        group_check({ jobs = PASSED, attach = "8cb600", row = "2", partial = true })
    eq(code, 0, out)
    ok(log:find("watch 8cb600 --watch", 1, true), log)
    local record = check.parse(body)
    eq(record.mode, check.Mode.PARTIAL)
    eq(record.rows, {
        { result = "not-run", run_id = "-" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("check --run --row on a partial record adds the row and keeps the others", function()
    local out, code, body = group_check({
        jobs = PASSED,
        attach = "8cb600",
        row = "1",
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    eq(code, 0, out)
    local record = check.parse(body)
    eq(record.mode, check.Mode.RUN)
    eq(record.rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("check --run --row fills a row past a two-row partial record of a three-row card", function()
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
        logs = A_PASSED,
        again = { jobs = PASSED, attach = "8cb600", row = "3", logs = A_PASSED },
    })
    ok(not out:find("holds other checks rows", 1, true), out)
    eq(code, 0, out)
    local record = check.parse(body)
    eq(record.mode, check.Mode.PARTIAL)
    eq(#record.rows, 3)
    eq(record.rows[1].result, "not-run")
    eq(record.rows[2].result, "pass")
    eq(record.rows[3].result, "pass")
end)

test("check --run adopts a run built from another commit with the same tree", function()
    local out, code, body = group_check({ jobs = PASSED, attach = "8cb600", emptied = true })
    eq(code, 0, out)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "8cb600" },
    })
end)

test("check --run --row refuses a row that did not time out", function()
    local out, code, body = group_check({
        jobs = PASSED,
        run = group_run(0),
        again = { jobs = PASSED, attach = "8cb600", row = "2" },
    })
    eq(code, 1, out)
    ok(out:find("Row 2 did not time out in the newest record at this commit", 1, true), out)
    ok(body:find("2 pass 8cb600", 1, true), body)
end)

test("check --run --row refuses a row past the end", function()
    local out, code = group_check({
        jobs = PASSED,
        run = TIMED_OUT,
        timeout = "2",
        again = { jobs = PASSED, attach = "8cb600", row = "3" },
    })
    eq(code, 1, out)
    ok(out:find("The card has no row 3.", 1, true), out)
end)

test("plan shares one run among rows whose jobs the pipeline holds", function()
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
    local both = { "dev --remote lint", "dev --remote test" }
    local found = plan(both, jobs("lint", "test"))
    eq(found.args, {})
    eq(found.rows[2], { index = 2, job = "test", run = "dev --remote test" })
    eq(found.filtered, false)

    -- Plan the same rows against a pipeline that holds more jobs
    local subset = plan(both, jobs("lint", "test", "docs"))
    eq(subset.filtered, true)
    eq(subset.args, {})
    eq(#subset.rows, 2)

    -- Share no run when a row passes words, which ci would hand to the lint job too
    eq(plan({ "dev --remote lint", "dev --remote test -- a b" }, jobs("lint", "test")), nil)

    -- Share no run when the jobs or the rows do not fit the pipeline
    eq(plan(both, jobs("lint", "docs")), nil)
    eq(plan(both, function() end), nil)
    eq(plan({ "dev --remote lint" }, jobs("lint")), nil)
    eq(plan({ "dev --remote lint", "dev --remote lint" }, jobs("lint", "test")), nil)
    eq(plan({ "dev --remote lint", "! dev --remote test" }, jobs("lint", "test")), nil)
    eq(plan({ "dev --remote lint -v", "dev --remote test" }, jobs("lint", "test")), nil)
    eq(plan({ "dev --remote test -- a", "dev --remote lint -- b" }, jobs("lint", "test")), nil)

    -- Skip a row that is no job of the pipeline
    local mixed = plan({ "rg x y", "dev --remote lint", "dev --remote test" }, jobs("lint", "test"))
    eq(mixed.rows[1].index, 2)
end)

test("the default row limit is two hours and within the most --timeout accepts", function()
    eq(check.DEFAULT_SECONDS, 7200)
    ok(check.DEFAULT_SECONDS <= check.MAX_SECONDS)
end)

test("--expect-fail records failing rows and reports a passing one", function()
    -- Give a card one failing row
    local root, home, head = git_root()
    local id = card_with(root, home, { "false" })

    -- Check it expecting failure and see the failure recorded
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    eq(code, 0, out)
    eq(comments(home)[1].body, expected_head(head, "-", "expect-fail", { "false" }) .. "\n1 fail -")

    -- Add a passing row and see it reported
    must(dev(root, home, { "board", "checks", id, "true", "false" }))
    out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    eq(code, 1, out)
    ok(out:find("the passing ones prove nothing", 1, true), out)

    -- Leave only the passing row and see it reported again
    must(dev(root, home, { "board", "checks", id, "true" }))
    out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    eq(code, 1, out)
    ok(out:find("the passing ones prove nothing", 1, true), out)
    eq(#comments(home), 3)
end)

test("an expect-fail row that exits 127 fails the run", function()
    -- Give a card a row naming a command that does not exist
    local root, home = git_root()
    local id = card_with(root, home, { "/no-such-dir/no-such-command-for-check" })

    -- Check it expecting failure and see the run fail on a row that never started
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    eq(code, 1, out)
    ok(out:find("The row never started (exit 127).", 1, true), out)
    ok(out:find("a row that never started proves nothing.", 1, true), out)

    -- Check the record holds an error for the row
    local record = check.parse(comments(home)[1].body)
    eq(record.mode, "expect-fail")
    eq(record.rows[1].result, "error")

    -- Check the same row run bare counts as a plain failure
    eq(
        check.run({
            root = root,
            run = "/no-such-dir/no-such-command-for-check",
            argv = { "/no-such-dir/no-such-command-for-check" },
            seconds = 30,
        }).result,
        "fail"
    )
end)

test("an expect-fail row that exits 1 still counts as the expected failure", function()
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
    eq(row.result, "fail")
    local summary = check.summarize({ row }, true)
    eq({ summary.passed, summary.good, summary.errors }, { 0, true, 0 })
end)

test("an expect-fail run passes the plain lint and test rows beside a failing row", function()
    -- List two passing plain rows and a failing named row
    local rows = {
        { result = check.Result.PASS, run = "dev --remote lint" },
        { result = check.Result.PASS, run = "dev --remote test" },
        { result = check.Result.FAIL, run = "dev --remote test -- tests/lua/new_test.lua" },
    }

    -- Check the plain passes prove nothing and the run is good
    local summary = check.summarize(rows, true)
    eq(summary, { passed = 2, not_run = 0, good = true, errors = 0, proves_nothing = 0 })

    -- Make the named row pass as well
    rows[3] = { result = check.Result.PASS, run = "dev --remote test -- tests/lua/new_test.lua" }

    -- Check the run is bad because a named pass proves nothing
    summary = check.summarize(rows, true)
    eq(summary, { passed = 3, not_run = 0, good = false, errors = 0, proves_nothing = 1 })
end)

test("an expect-fail run where no row fails is bad", function()
    -- List two passing plain rows
    local rows = {
        { result = check.Result.PASS, run = "dev --remote lint" },
        { result = check.Result.PASS, run = "dev --remote test" },
    }

    -- Summarize them expecting failure
    local summary = check.summarize(rows, true)

    -- Check the run is bad
    eq(summary, { passed = 2, not_run = 0, good = false, errors = 0, proves_nothing = 0 })
end)

test("an expect-fail remote row that printed no run id never ran", function()
    ok(check.never_started({ "dev", "--remote", "test" }, 1, nil))
    ok(check.never_started({ "ci", "run" }, 2, nil))
    ok(not check.never_started({ "dev", "--remote", "test" }, 1, "abc123"))
    ok(not check.never_started({ "dev", "--remote", "test" }, 124, nil))
    ok(not check.never_started({ "dev", "test", "--", "--remote" }, 1, nil))
    ok(not check.never_started({ "rg", "-n", "x" }, 1, nil))
    ok(check.never_started({ "rg", "-n", "x" }, 126, nil))
    local summary = check.summarize({ { result = "error" } }, true)
    eq({ summary.passed, summary.good, summary.errors }, { 0, false, 1 })
end)

test("note refuses the reserved prefix, and the record cannot be edited or deleted", function()
    -- Give a card one row
    local root, home = git_root()
    local id = card_with(root, home, { "true" })

    -- Refuse a note that carries the reserved prefix
    local out, code = dev(root, home, { "board", "note", id, "dev-check:", "commit=x" })
    eq(code, 1, out)
    ok(out:find("dev-check:", 1, true) and out:find("`dev board check` writes", 1, true), out)
    eq(#comments(home), 0)

    -- Check the card to record a result and find its note id
    must(dev(root, home, { "board", "check", id }))
    local listed = "\n" .. dev(root, home, { "board", "notes", id })
    local first = assert(listed:match("\n(%x+)[^\n]*dev%-check:"))

    -- Refuse to edit or delete the record
    out, code = dev(root, home, { "board", "note", id, "--edit", first, "fine" })
    eq(code, 1, out)
    out, code = dev(root, home, { "board", "note", id, "--delete", first })
    eq(code, 1, out)

    -- Refuse to edit a plain note into a forged record
    must(dev(root, home, { "board", "note", id, "plain" }))
    listed = "\n" .. dev(root, home, { "board", "notes", id })
    local second = assert(listed:match("\n(%x+)[^\n]*plain"))
    out, code = dev(root, home, { "board", "note", id, "--edit", second, "dev-check: forged" })
    eq(code, 1, out)
    eq(#comments(home), 2)
end)

test("a result that cannot be written is never reported as recorded", function()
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
    eq(result.output, nil)
    eq(result.code, 1)
    ok(result.message:find("was NOT recorded", 1, true), result.message)
    ok(result.message:find("Curl exit 28.", 1, true), result.message)
    ok(result.message:find("1 pass - true", 1, true), result.message)
    eq(result.unqueued, nil)
end)

local function gateway_backend(root, answers, opts)
    opts = opts or {}
    local card = {
        id = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = opts.checks or { "echo run 8cb600" },
        outcomes = {},
    }
    local backend = { root = root, stored = opts.stored or {}, tries = 0 }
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
        if opts.unreadable and self.tries > 0 then
            return nil, "curl exit 28"
        end
        return self.stored
    end
    function backend:failure(message)
        return support.failure_of(message)
    end
    function backend:note(_, body)
        if body:sub(1, 11) ~= "dev-check: " then
            return true
        end
        self.tries = self.tries + 1
        local answer = answers[self.tries] or "stored"
        if answer ~= "lost" and answer ~= "refused" then
            self.stored[#self.stored + 1] = { body = body }
        end
        if answer == "stored" then
            return true
        elseif answer == "refused" then
            return nil, "Pomb answered 400."
        end
        return nil, "Pomb answered 502."
    end
    return backend
end

local function gateway_check(backend, args)
    -- Stub the nap so the retries record their pauses and sleep never
    local nap = os.nap
    local naps = {}
    os.nap = function(seconds: number)
        naps[#naps + 1] = seconds
    end

    -- Check the card through the command, with the nap restored after it
    local result
    local passed, err = pcall(function()
        with_passing_ci(function()
            result = cmd_board.run("check", args or { "11111111" }, backend)
        end)
    end)
    os.nap = nap
    assert(passed, err)
    return result, naps
end

test("a gateway answer that followed a stored record writes no second record", function()
    -- Fake a backend that stores the record and then answers 502
    local backend = gateway_backend(git_root(), { "stored-then-502" })

    -- Check the card through the command
    local result, naps = gateway_check(backend)

    -- Check the command reported the record and the card holds it once
    ok(result.code == nil or result.code == 0, result.message)
    ok(result.output:find("recorded on 11111111", 1, true), result.output)
    eq(backend.tries, 1)
    eq(#backend.stored, 1)
    eq(naps, { 2 })
end)

test("a gateway answer that lost the record writes it again once", function()
    -- Fake a backend that drops the record with a 502 and then accepts it
    local backend = gateway_backend(git_root(), { "lost" })

    -- Check the card through the command
    local result, naps = gateway_check(backend)

    -- Check the record was written the second time and only once
    ok(result.code == nil or result.code == 0, result.message)
    eq(backend.tries, 2)
    eq(#backend.stored, 1)
    eq(naps, { 2 })
end)

test("a record that every gateway answer lost names the command that adopts each run", function()
    -- Fake a backend that drops the record every time
    local backend = gateway_backend(git_root(), { "lost", "lost", "lost" })

    -- Check the card through the command
    local result, naps = gateway_check(backend)

    -- Check the tries are bounded and the run can be adopted
    eq(result.code, 1)
    eq(backend.tries, 3)
    eq(#backend.stored, 0)
    eq(naps, { 2, 2, 2 })
    ok(result.message:find("was NOT recorded", 1, true), result.message)
    ok(
        result.message:find("`dev board check 11111111 --run 8cb600 --row 1`", 1, true),
        result.message
    )
end)

test("an answer that is no gateway error writes the record once with no pause", function()
    -- Fake a backend that refuses the record with a 400
    local backend = gateway_backend(git_root(), { "refused" })

    -- Check the card through the command
    local result, naps = gateway_check(backend)

    -- Check it tried once, slept never and failed
    eq(result.code, 1)
    eq(backend.tries, 1)
    eq(naps, {})
    ok(result.message:find("was NOT recorded", 1, true), result.message)
end)

test("a gateway answer with notes that cannot be read stops at once", function()
    -- Fake a backend that loses the record and then cannot list its notes
    local backend = gateway_backend(git_root(), { "lost" }, { unreadable = true })

    -- Check the card through the command
    local result, naps = gateway_check(backend)

    -- Check it did not write again on a guess
    eq(result.code, 1)
    eq(backend.tries, 1)
    eq(naps, { 2 })
end)

test("a stored record of another sum does not stand for the record being written", function()
    -- Seed a record of the same commit whose row is another command
    local root, _, head = git_root()
    local other = check.record(
        { commit = head, change = "-" },
        { { run = "true", result = check.Result.PASS, run_id = "-", code = 0, tail = "" } },
        check.Mode.RUN
    )
    local backend = gateway_backend(root, { "lost" }, { stored = { { body = other } } })

    -- Check the card through the command
    local result = gateway_check(backend)

    -- Check the record was written again beside it
    ok(result.code == nil or result.code == 0, result.message)
    eq(backend.tries, 2)
    eq(#backend.stored, 2)
end)

test("a record that was not written names no run for a failed row", function()
    -- Fake a backend that drops the record, for a card with a failing row
    local backend = gateway_backend(
        git_root(),
        { "lost", "lost", "lost", "lost", "lost" },
        { checks = { "echo run 8cb600", "! echo run 9dc711" } }
    )

    -- Check the card through the command
    local result = gateway_check(backend)

    -- Check the failed row holds a run id and only the row that passed is named
    ok(result.message:find("2 fail 9dc711", 1, true), result.message)
    ok(result.message:find("--run 8cb600 --row 1", 1, true), result.message)
    ok(not result.message:find("--run 9dc711", 1, true), result.message)
end)

test("a record that was not written names no run for a row an earlier record kept", function()
    -- Seed a record that holds row 1 as passed at the commit
    local root, _, head = git_root()
    local earlier = check.record({ commit = head, change = "-" }, {
        {
            run = "echo run 8cb600",
            result = check.Result.PASS,
            run_id = "8cb600",
            code = 0,
            tail = "",
        },
    }, check.Mode.PARTIAL)
    local backend = gateway_backend(
        root,
        { "lost", "lost", "lost", "lost", "lost", "lost" },
        { checks = { "echo run 8cb600", "echo run 9dc711" }, stored = { { body = earlier } } }
    )

    -- Check the card through the command
    local result = gateway_check(backend)

    -- Check the kept row gets no line and the row that ran does
    ok(result.message:find("--run 9dc711 --row 2", 1, true), result.message)
    ok(not result.message:find("--run 8cb600", 1, true), result.message)
end)

test("a second card's record that cannot be written names the cards recorded", function()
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
    function backend:claim()
        return nil, "Both cards are held elsewhere."
    end
    function backend:failure()
        return nil
    end
    function backend:note(id)
        if id == second.id then
            return nil, "curl exit 28"
        end
        return true
    end

    -- Check both cards as their claimant
    local previous = os.getenv("DEV_AGENT")
    os.setenv("DEV_AGENT", "t/runner/a")
    local result = cmd_board.run("check", { "11111111", "22222222" }, backend)
    os.setenv("DEV_AGENT", previous or "")

    -- Check the failure names the second card and says the first was recorded
    eq(result.code, 1)
    ok(result.message:find("NOT recorded on card 22222222", 1, true), result.message)
    ok(result.message:find("were recorded: 11111111.", 1, true), result.message)
end)

test("a partial record that cannot be written does not stop the check", function()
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
    eq(tries, 3)
    ok(result.message:find("1 pass - true", 1, true), result.message)
    ok(result.message:find("2 pass 8cb600 echo run 8cb600", 1, true), result.message)
end)

test("check posts a status note when it starts its rows", function()
    -- Give a card two rows
    local root, home, head = git_root()
    local id = card_with(root, home, { "true", "echo run 8cb600" })

    -- Check the card as a named agent
    local out, code = dev(root, home, { "board", "check", id }, nil, { DEV_AGENT = "t/runner/a" })
    eq(code, 0, out)

    -- Check one start note names the commit, the row count and the agent
    local started = start_notes(home)
    eq(#started, 1)
    eq(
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
        }, true, rows)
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

test("a check renews the claim before each watch of a row that waits in the queue", function()
    -- Claim a card as a runner and give it a row that outlasts its limit in the ci queue
    local root, home = git_root({
        ["slow.sh"] = table.concat({ "echo run 8cb600", "sleep 30", "" }, "\n"),
    })
    local id = card_with(root, home, { "sh slow.sh" }, true)
    claim(root, home, id, "t/runner/a")

    -- Fake a ci whose run stays running through two watches and ends on the third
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
        "    if [ $n -ge 3 ]; then touch '" .. flag .. "'; else sleep 5; fi ;;",
        "*--json*) if [ -f '" .. flag .. "' ]; then",
        "echo '" .. ENDED_DOC .. "'; else echo '" .. RUNNING_DOC:format(1) .. "'; fi ;;",
        "esac",
    }, "\n"))
    env.DEV_AGENT = "t/runner/a"

    -- Check the card as the claimant
    local started = store.now()
    local out, code = dev(root, home, { "board", "check", id, "--timeout", "2" }, nil, env)
    eq(code, 0, out)

    -- The last renewal came at or after the second watch window, 3 seconds past the row start
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    local expires
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            expires = card.claim.expires_at
        end
    end
    ok(expires >= store.stamp(started + 900 + 3), tostring(expires))
end)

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

test("check with two cards runs a shared row once and records each its own rows", function()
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
    eq(code, 0, out)

    -- Check the rows ran as three, once for the shared one
    eq(start_note_count(home), 1)
    ok(start_note_bodies(home)[1]:find(" on 3 rows, ", 1, true), start_note_bodies(home)[1])

    -- Check each card holds one passing record of its own two rows and their sum
    for id, commands in pairs({
        [first] = { "true", "echo one" },
        [second] = { "true", "echo two" },
    }) do
        local records = records_of(home, id)
        eq(#records, 1, id)
        eq(#records[1].rows, 2, id)
        eq(records[1].rows[1].result, "pass", id)
        eq(records[1].rows[2].result, "pass", id)
        eq(records[1].sum, check.fingerprint(commands), id)
        eq(records[1].commit, head, id)
    end
end)

test("check with a second card its caller has not claimed refuses before any row runs", function()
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
    eq(code, 1, out)
    ok(out:find("only its claimant checks it", 1, true), out)
    eq(start_note_count(home), 0)
    eq(#records_of(home, first), 0)
    eq(#records_of(home, second), 0)
end)

test("check with several cards takes no --expect-fail, --run or --hold", function()
    -- Name two cards
    local root, home = git_root()
    local first = card_with(root, home, { "true" }, true)
    local second = second_card(root, home, { "true" })

    -- Check each flag makes the call a usage error
    for _, flag in ipairs({ { "--expect-fail" }, { "--run", "8cb600" }, { "--hold" } }) do
        local argv = { "board", "check", first, second, table.unpack(flag) }
        local out, code = dev(root, home, argv, nil, { DEV_AGENT = "t/runner/a" })
        eq(code, 2, out)
        ok(out:find("Several cards take a plain check", 1, true), out)
    end
end)

test(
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
        eq(code, 2, out)
        ok(out:find("twice", 1, true), out)

        -- Name a card that has no rows
        out, code = dev(root, home, { "board", "check", first, second }, nil, env)
        eq(code, 1, out)
        ok(out:find("has no checks rows", 1, true), out)

        -- Name two cards with no caller name
        out, code = dev(root, home, { "board", "check", first, second }, nil, { DEV_AGENT = "" })
        eq(code, 2, out)
        ok(out:find("Needs DEV_AGENT", 1, true), out)

        -- Check nothing ran or was recorded
        eq(start_note_count(home), 0)
        eq(#records_of(home, first), 0)
    end
)

test("check with two cards records a failing shared row in each card's own rows", function()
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
    eq(code, 1, out)

    -- Check each card records the failure at its own place with its own sum
    local wanted = {
        [first] = { commands = { "true", "false" }, shared = 2 },
        [second] = { commands = { "false", "echo two" }, shared = 1 },
    }
    for id, want in pairs(wanted) do
        local records = records_of(home, id)
        eq(#records, 1, id)
        eq(#records[1].rows, 2, id)
        eq(records[1].rows[want.shared].result, "fail", id)
        eq(records[1].rows[3 - want.shared].result, "pass", id)
        eq(records[1].sum, check.fingerprint(want.commands), id)
    end
end)

test("a check start note that cannot be written is told and the check goes on", function()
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
    ok(result.code == nil or result.code == 0, result.message)
    eq(#bodies, 2)
    ok(bodies[2]:find("dev-check:", 1, true), bodies[2])
end)

test("note refuses a body that begins with the dev-description prefix", function()
    -- Refuse a note that forges the description comment
    local root, home = setup()
    local id = card_with(root, home, { "true" })
    local forged = "  " .. board.DESCRIPTION_PREFIX:upper() .. " commit=x hits=1 refuses=0"
    local out, code = dev(root, home, { "board", "note", id, forged })
    eq(code, 1, out)
    ok(out:find(board.DESCRIPTION_PREFIX, 1, true), out)
    eq(#comments(home), 0)
end)

test("a check with run posts no start note", function()
    local out, code, _, _, started = group_check({ jobs = PASSED, attach = "8cb600" })
    eq(code, 0, out)
    eq(started, 0)
end)

if has_jj then
    local function jj(root, ...)
        local argv = { "jj", "--no-pager", "--color", "never", "-R", root, ... }
        local out, code = os.capture(argv, { stderr = "null", env = IDENT })
        assert(code == 0, out)
        return out
    end

    local function workspace()
        local root, home = setup()
        local init = { stdout = "null", stderr = "null", env = IDENT }
        must(os.run({ "jj", "git", "init", root }, init))
        jj(root, "commit", "-m", "base")
        local ws = assert(fs.realpath(support.tempdir())) .. "/ws"
        jj(root, "workspace", "add", "--name", "w2", "-r", "@-", ws)
        return root, home, ws
    end

    test("a parent behind the trunk tip is on trunk for the stack note", function()
        -- Make a repo whose trunk lives in a bare remote
        local root = setup()
        local bare = support.tempdir()
        local quiet = { stdout = "null", stderr = "null", env = IDENT }
        must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, quiet))
        must(os.run({ "jj", "git", "init", root }, quiet))
        jj(root, "git", "remote", "add", "origin", bare)

        -- Land a base and a tip on trunk
        jj(root, "commit", "-m", "base")
        jj(root, "commit", "-m", "tip")
        jj(root, "bookmark", "create", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Start work behind the tip and see it needs no note
        jj(root, "new", "-m", "work", "@--")
        eq(land.stack_note(root), nil)

        -- Stack work on an unlanded change and see the note says so
        jj(root, "new", "-m", "unlanded", "@")
        jj(root, "new", "-m", "work")
        local note = land.stack_note(root)
        ok(note and note:find("not on trunk", 1, true), note)
    end)

    test("check refuses outside the workspace named for the card", function()
        -- Give a card a row and a workspace not named for it
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the workspace and the command to make one
        eq(code, 1, out)
        ok(out:find("w2", 1, true), out)
        ok(out:find("dev vcs ws new " .. id, 1, true), out)
        ok(out:find("dev board check FIRST " .. id, 1, true), out)
        eq(#comments(home), 0)
    end)

    test("check accepts a workspace named r- and the card id", function()
        -- Name the card's workspace with a prefix
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", "r-" .. id)
        assert(fs.write(ws .. "/work.txt", "work\n"))

        -- Check the card from it
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the row ran and was recorded
        eq(code, 0, out)
        eq(#comments(home), 1)
    end)

    test("check refuses a workspace named r- and another card's id", function()
        -- Name the workspace for an id the card does not have
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", "r-deadbeef")

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the workspace and the command to make one
        eq(code, 1, out)
        ok(out:find("r-deadbeef", 1, true), out)
        ok(out:find("dev vcs ws new " .. id, 1, true), out)
        eq(#comments(home), 0)
    end)

    test("check with a second card that has its own workspace refuses before any row", function()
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
        eq(code, 1, out)
        ok(out:find("has its own workspace", 1, true), out)
        eq(start_note_count(home), 0)
        eq(#records_of(home, first), 0)
        eq(#records_of(home, second), 0)
    end)

    test("check --expect-fail records in a workspace not named for the card", function()
        -- Give a failing card a workspace not named for it
        local root, home, ws = workspace()
        local id = card_with(root, home, { "false" })

        -- Check the card expecting failure from that workspace
        local out, code = dev(root, home, { "board", "check", id, "--expect-fail" }, ws)

        -- Check the failure was recorded
        eq(code, 0, out)
        eq(#comments(home), 1)
    end)

    test("check refuses an empty jj working-copy commit and names its parent", function()
        -- Give a card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)

        -- Read the parent change of the working copy
        local parent = jj(ws, "log", "-r", "@-", "--no-graph", "-T", "change_id"):match("^(%a+)")

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the parent and nothing was recorded
        eq(code, 1, out)
        ok(out:find("jj edit " .. parent, 1, true), out)
        eq(out:find(board.NO_CHANGE, 1, true), nil, out)
        eq(#comments(home), 0)
    end)

    test("check names the no-change label when the empty commit's parent is immutable", function()
        -- Give a card a workspace named for it, with an empty working copy on immutable trunk
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)
        local bare = support.tempdir()
        local quiet = { stdout = "null", stderr = "null", env = IDENT }
        must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, quiet))
        jj(root, "git", "remote", "add", "origin", bare)
        jj(root, "bookmark", "create", "master", "-r", "@-")
        jj(root, "git", "push", "--remote", "origin", "--bookmark", "master")

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the refusal names the label, gives no jj edit advice and nothing was recorded
        eq(code, 1, out)
        ok(
            out:find(`dev board label {id:sub(1, board.MIN_PREFIX)} {board.NO_CHANGE}`, 1, true),
            out
        )
        eq(out:find("jj edit", 1, true), nil, out)
        eq(#comments(home), 0)
    end)

    test("check records a no-change card on an empty jj working-copy commit", function()
        -- Give a card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)

        -- Label the card as needing no change
        must(dev(root, home, { "board", "label", id, "+" .. board.NO_CHANGE }))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the result was recorded
        eq(code, 0, out)
        eq(#comments(home), 1)
    end)

    test("check --expect-fail still runs on an empty jj working-copy commit", function()
        -- Give a failing card a workspace named for it, with an empty working copy
        local root, home, ws = workspace()
        local id = card_with(root, home, { "false" })
        jj(ws, "workspace", "rename", id)

        -- Check the card expecting failure from that workspace
        local out, code = dev(root, home, { "board", "check", id, "--expect-fail" }, ws)

        -- Check the failure was recorded
        eq(code, 0, out)
        eq(#comments(home), 1)
    end)

    test("in a jj workspace the working-copy commit is the commit, edits included", function()
        -- Give a card a workspace named for it
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)

        -- Edit a file in the workspace
        assert(fs.write(ws .. "/edited", "x"))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)
        eq(code, 0, out)

        -- Check the record names the working-copy commit
        local want = jj(ws, "log", "-r", "@", "--no-graph", "-T", "commit_id ++ ' ' ++ change_id")
        local commit, change = want:match("^(%x+) (%a+)")
        eq(comments(home)[1].body, expected_head(commit, change, "run", { "true" }) .. "\n1 pass -")
        ok(out:find(commit:sub(1, 12), 1, true), out)
    end)

    test("in a jj workspace a row that edits files leaves nothing recorded", function()
        -- Give a card a workspace named for it, with a row that edits files
        local root, home, ws = workspace()
        local id = card_with(root, home, { "touch made" })
        jj(ws, "workspace", "rename", id)

        -- Edit a file in the workspace
        assert(fs.write(ws .. "/edited", "x"))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)

        -- Check the run was refused and nothing was recorded
        eq(code, 1, out)
        ok(out:find("changed while the checks ran", 1, true), out)
        eq(#comments(home), 0)
    end)

    local DESCRIPTION_PREFIX = board.DESCRIPTION_PREFIX

    local function described(text)
        -- Give a card a workspace with a described working-copy commit
        local root, home, ws = workspace()
        local id = card_with(root, home, { "true" })
        jj(ws, "workspace", "rename", id)
        jj(ws, "describe", "-m", text)
        assert(fs.write(ws .. "/edited", "x"))

        -- Check the card from that workspace
        local out, code = dev(root, home, { "board", "check", id }, ws)
        local want = jj(ws, "log", "-r", "@", "--no-graph", "-T", "commit_id ++ ' ' ++ change_id")
        local commit, change = want:match("^(%x+) (%a+)")
        return out, code, home, commit, change
    end

    local function description_bodies(home)
        local bodies = {}
        for _, comment in ipairs(all_comments(home)) do
            if comment.body:sub(1, #DESCRIPTION_PREFIX) == DESCRIPTION_PREFIX then
                bodies[#bodies + 1] = comment.body
            end
        end
        return bodies
    end

    test("board check notes a description with a foreign trailer", function()
        -- Check a commit whose description ends in an attribution trailer
        local text = "feat: add it\n\nWrite it down.\n\nCo-Authored-By: Someone <a@b.c>\n"
        local out, code, home, commit, change = described(text)
        eq(code, 0, out)

        -- Expect the output to name the line and say land refuses it
        ok(out:find('line 5: foreign trailer "Co-Authored-By", land refuses it', 1, true), out)
        ok(out:find("line 5: attribution", 1, true), out)

        -- Expect one description comment that names the same lines
        local bodies = description_bodies(home)
        eq(#bodies, 1)
        ok(bodies[1]:find("commit=" .. commit .. " hits=2 refuses=2", 1, true), bodies[1])
        ok(bodies[1]:find('foreign trailer "Co-Authored-By"', 1, true), bodies[1])

        -- Expect the record of the run to keep its one row and its sum
        local head = expected_head(commit, change, "run", { "true" }) .. "\n1 pass -"
        local records = {}
        for _, comment in ipairs(all_comments(home)) do
            if comment.body:sub(1, #board.CHECK_PREFIX) == board.CHECK_PREFIX then
                records[#records + 1] = comment.body
            end
        end
        eq(records, { head })
    end)

    test("board check reads the description as commit text", function()
        -- Check a commit whose subject ends in a period and opens with a past tense verb
        local text = "added the thing.\n\nSkip it because it broke\n"
        local out, code, home = described(text)
        eq(code, 0, out)

        -- Expect the note to name the subject rules and the reason word
        local bodies = description_bodies(home)
        eq(#bodies, 1)
        local Rule = prose.Rule
        for _, want in ipairs({ Rule.SUBJECT_PERIOD, Rule.SUBJECT_TENSE, Rule.REASON_WORD }) do
            ok(bodies[1]:find(want, 1, true), bodies[1])
            ok(out:find(want, 1, true), out)
        end

        -- Expect a description that follows the rules to leave no comment and no line
        local clean_out, clean_code, clean_home = described("feat: add the thing\n\nWrite it.\n")
        eq(clean_code, 0, clean_out)
        eq(description_bodies(clean_home), {})
        eq(clean_out:find("description", 1, true), nil, clean_out)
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
    ---the shell the fake `ci logs` runs, printing a line with no result when nil
    logs: string?,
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
        [[--json) echo '{"protocol":147}' ;;]],
        "-C)",
        '    case "$3" in',
        '    ps) echo "watch $4" >> "$CI_LOG"; ' .. (opts.watch or "exit 0") .. " ;;",
        [[    run) echo '{"jobs":[{"name":"lint"},{"name":"docs"}]}' ;;]],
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
        'logs) echo "logs $*" >> "$CI_LOG"; ' .. (opts.logs or 'echo "output of $4"') .. " ;;",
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
    must(os.run({ "chmod", "755", bin .. "/ci", bin .. "/dev" }))
    local log = support.tempdir() .. "/ci.log"
    local env = { PATH = bin .. ":" .. os.getenv("PATH"), CI_LOG = log, DEV_AGENT = "" }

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

test("check starts every ci row first and waits for them afterwards", function()
    -- Check a card with the standard rows and a plain one between them
    local out, code, body, log = detach_check({})
    eq(code, 0, out)

    -- Check both ci rows were started before any wait
    local lint = log:find("dev --remote --detach lint", 1, true)
    local test_row = log:find("dev --remote --detach test", 1, true)
    local watch = log:find("watch ", 1, true)
    ok(lint and test_row and watch and lint < watch and test_row < watch, log)

    -- Check the started row was announced before the plain row ran and the waits followed
    local started = out:find("started row 3 of 3 as ci run 1f2e3d", 1, true)
    ok(started and started < out:find("running 2 of 3: true", 1, true), out)
    ok(out:find("running 2 of 3: true", 1, true) < out:find("waiting on row 1", 1, true))

    -- Check the record has a result for every row
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "-" },
        { result = "pass", run_id = "1f2e3d" },
    })
end)

test("a check with a failed row others report and record, and it fails", function()
    local out, code, body = detach_check({ test_state = "failed" })
    eq(code, 1, out)
    ok(out:find("1 pass 8cb600 dev --remote lint", 1, true), out)
    ok(out:find("3 fail 1f2e3d dev --remote test", 1, true), out)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "8cb600" },
        { result = "pass", run_id = "-" },
        { result = "fail", run_id = "1f2e3d" },
    })
end)

test("an expect-fail stays serial and starts no row detached", function()
    local out, _, _, log =
        detach_check({ rows = { "dev --remote lint", "true" }, expect_fail = true })
    ok(not log:find("--detach", 1, true), log)
    ok(out:find("running 1 of 2: dev --remote lint", 1, true), out)
    ok(not out:find("started row", 1, true), out)
end)

test("a row wait keeps time limit and a started row that outlives it times out", function()
    local out, code, body = detach_check({
        timeout = "2",
        test_state = "running",
        watch = [[case "$4" in 1f2e3d) sleep 30 ;; esac]],
    })
    eq(code, 1, out)
    eq(check.parse(body).rows[1], { result = "pass", run_id = "8cb600" })
    local last = check.parse(body).rows[3]
    eq({ last.result, last.run_id }, { "timeout", "1f2e3d" })
end)

test("a refused start records nothing, names the row and starts no more", function()
    local out, code, _, log, held = detach_check({
        lint_start = 'echo "error: fleet is draining"; exit 12',
    })
    eq(code, 1, out)
    eq(held, 0)
    ok(out:find("The ci hub refused row 1 (dev --remote lint)", 1, true), out)
    ok(not log:find("--detach test", 1, true), log)
end)

test("a start that fails with no run id records the row as fail", function()
    local out, code, body = detach_check({ lint_start = "echo boom; exit 1" })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq({ rows[1].result, rows[1].run_id }, { "fail", "-" })
    eq({ rows[3].result, rows[3].run_id }, { "pass", "1f2e3d" })
end)

test("a start that exits 0 with no run id records the row as pass", function()
    local out, code, body = detach_check({ lint_start = "true" })
    eq(code, 0, out)
    eq(check.parse(body).rows[1], { result = "pass", run_id = "-" })
end)

test("a named row runs on its own without a plain test row", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
        logs = A_PASSED,
    })
    eq(code, 0, out)
    ok(log:find("dev --remote --detach test -- tests/a_test.lua", 1, true), log)
    ok(log:find("logs 1f2e3d --job test", 1, true), log)
    eq(#check.parse(body).rows, 2)
end)

test("a named row that runs on its own is an error when its log names no such test", function()
    local out, code, body = detach_check({
        rows = { "dev --remote lint", "dev --remote test -- tests/a_test.lua" },
    })
    eq(code, 1, out)
    local rows = check.parse(body).rows
    eq(rows[2].result, "error")
    eq(rows[2].run_id, "1f2e3d")
    ok(rows[2].reason:find("no result line names tests/a_test.lua", 1, true), body)
end)

test("a named row runs on its own when the plain test row has no ci run id", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote test", "dev --remote test -- tests/a_test.lua" },
        test_start = "true",
    })
    eq(code, 0, out)
    ok(out:find("running 2 of 2: dev --remote test -- tests/a_test.lua", 1, true), out)
    ok(log:find("dev --remote test -- tests/a_test.lua", 1, true), log)
    ok(not log:find("logs ", 1, true), log)
    eq(check.parse(body).rows, {
        { result = "pass", run_id = "-" },
        { result = "pass", run_id = "-" },
    })
end)

test("a named row with a dashed word runs on its own beside a plain test row", function()
    local out, code, body, log = detach_check({
        rows = { "dev --remote test", "dev --remote test -- --verbose tests/a_test.lua" },
    })
    eq(code, 0, out)
    eq(select(2, log:gsub("dev %-%-remote %-%-detach test", "")), 2, log)
    eq(check.parse(body).rows, {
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

test("the baseline drops the standard rows and keeps the rows a card adds", function()
    local both = { "rg -n x y", "dev --remote lint", "dev --remote test" }
    eq(baseline_of(both).commands, { "rg -n x y" })
    eq(baseline_of(both).skipped, 2)
    eq(baseline_of({ "false", "! rg -n x y" }).skipped, 0)
end)

test("the baseline keeps the standard test row when a new row is a test", function()
    -- List the standard rows and a named test row
    local rows = { "dev --remote lint", "dev --remote test", "dev --remote test -- tests/a.lua" }

    -- Build their baseline
    local baseline = baseline_of(rows)

    -- Check the standard test row stays beside the named one
    eq(baseline.commands, { "dev --remote test", "dev --remote test -- tests/a.lua" })
    eq(baseline.skipped, 1)
end)

test("the baseline keeps every row when the card adds none", function()
    -- List only the standard rows
    local rows = { "dev --remote lint", "dev --remote test" }

    -- Build their baseline
    local baseline = baseline_of(rows)

    -- Check every row stays and none is skipped
    eq(baseline.commands, rows)
    eq(baseline.skipped, 0)
end)

test("a record stays within the comment budget", function()
    -- Name the budget and give two rows 183 suites each, with long reasons
    local state = { commit = string.rep("a", 40), change = string.rep("k", 32) }
    local suites = {}
    for i = 1, 183 do
        suites[i] = string.format("tests/lua/board_suite_%03d_test.luau", i)
    end
    local rows, commands = {}, {}
    for i = 1, 2 do
        commands[i] = "dev --remote test"
        rows[i] = {
            result = "pass",
            run_id = "ac8e0" .. i,
            run = commands[i],
            ran = suites,
            tree = string.rep("b", 40),
            reason = string.rep("a long reason ", 30),
        }
    end
    rows[3] = { result = "pass", run_id = "d64901", run = "dev --remote lint", ran = { "a.lua" } }
    commands[3] = rows[3].run

    -- Check the body fits and the cut rows read back as whole runs with their other fields
    local body = check.record(state, rows, false)
    ok(#body <= check.COMMENT_BUDGET_BYTES, #body)
    ok(body:find(" more=", 1, true), body)
    local record = check.parse(body)
    eq(#record.rows, 3)
    eq(record.sum, check.fingerprint(commands))
    eq(record.rows[1].ran, nil)
    eq(record.rows[1].tree, string.rep("b", 40))
    eq(record.rows[1].run_id, "ac8e01")

    -- Check a row that fits keeps its whole list and says nothing was left out
    eq(record.rows[3].ran, { "a.lua" })
    local short = check.record(state, { rows[3] }, false)
    ok(not short:find("more=", 1, true), short)

    -- Check a cut list names the suites it kept and how many it left out
    local kept, left = body:match("\n1 pass ac8e01 ran=(%S+) more=(%d+)")
    ok(kept, body)
    local count = select(2, kept:gsub(",", ",")) + 1
    eq(count + tonumber(left), 183)

    -- Check a room too small for one suite leaves only the more field, which reads back whole
    local crowded = {}
    for i = 1, 150 do
        crowded[i] = { result = "pass", run_id = "ac8e00", run = "r" .. i, ran = suites }
    end
    local tight = check.record(state, crowded, false)
    ok(tight:find("\n1 pass ac8e00 more=183\n", 1, true), tight)
    ok(not tight:find("\n1 pass ac8e00 ran=", 1, true), tight)
    eq(check.parse(tight).rows[1].ran, nil)
end)

test("a record names its trunk proof and parse reads it back", function()
    -- Record a failed row under a trunk proof
    local state = { commit = "abc123", change = "-", proof = "8af0e001@0123456789ab" }
    local rows = { { result = "fail", run_id = "-", run = "false" } }

    -- Parse the record back
    local record = check.parse(check.record(state, rows, true))
    eq(record.proof, "8af0e001@0123456789ab")
    eq(record.mode, "expect-fail")
    eq(#record.rows, 1)

    -- Check a record without the proof parses to none
    eq(check.parse(check.record(state, rows, true):gsub(" proof=%S+", "")).proof, nil)
end)

test("expect-fail skips the standard rows when a landed card proves trunk", function()
    -- Commit a new file on top of the base
    local root, home, base = git_root()
    assert(fs.write(root .. "/next.txt", "x\n"))
    local function git(...)
        local argv =
            { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
        must(os.run(argv, { stdout = "null" }))
    end
    git("add", "-A")
    git("commit", "-q", "-m", "next")

    -- A landed card in Release proves the parent commit
    local landed = card_with(root, home, { "true" })
    local note = "Landed commit " .. base .. " on trunk, run by x."
    support.add_comment(home, landed, note)
    support.place(support.board_file(home, "mine"), landed, support.COLUMN_NAME.RELEASE)

    -- The baseline runs only the new row and names the proof
    local id = card_with(root, home, { "false", "dev --remote lint", "dev --remote test" })
    local out, code = dev(root, home, { "board", "check", id, "--expect-fail" })
    eq(code, 0, out)
    ok(out:find("1 fail - false", 1, true), out)
    ok(out:find("left out 2 standard rows", 1, true), out)
    local proof = landed .. "@" .. base:sub(1, 12)
    ok(out:find(proof, 1, true), out)

    -- The stored record carries the proof
    local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            local record = check.parse(card.comments[#card.comments].body)
            eq(record.proof, proof)
            eq(#record.rows, 1)
        end
    end
end)

test("the claimant's note is found by the token that posted the claim", function()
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
    eq(noted(note("agents", "built it")), nil)
    eq(noted(claim), false)
    eq(noted(claim, note("agents", "[runner agent] done")), true)
    eq(noted(note("agents", "early"), claim), false)
    eq(noted(claim, note("other", "built it")), false)
    eq(noted(claim, note("agents", "ruled", DECISION)), false)
    eq(noted(claim, note("agents", "dev-check: x", STATUS)), false)
    eq(noted(claim, note("agents", "dev-review: x", STATUS)), false)
    eq(noted(claim, note("agents", "old"), claim), false)
end)

test("the claimant's note is matched on the token id when both comments hold one", function()
    -- Build notes by token name, token id and body
    local function note(who, token_id, body)
        return { who = who, token_id = token_id, body = body }
    end

    -- Make a claim record under a token that was renamed afterwards
    local claim = note("agents (all)", "tok-1", board.claim_record("r/one"))
    local function noted(...)
        return board.noted_since_claim({ claim, ... }, "r/one")
    end
    local function worked(...)
        return board.worked({ claim, ... }, "r/one")
    end

    -- Check the id decides over the name, and the name decides only when an id is missing
    eq(noted(note("agents", "tok-1", "built it")), true)
    eq(worked(note("agents", "tok-1", "built it")), true)
    eq(noted(note("agents (all)", "tok-2", "built it")), false)
    eq(worked(note("agents (all)", "tok-2", "built it")), false)
    eq(noted(note("agents (all)", nil, "built it")), true)
    eq(noted(note("agents", nil, "built it")), false)
end)

test("the claimant's note is matched on the agent name when the token ids differ", function()
    -- Build notes by token id, agent name and body, all on one token name
    local function note(token_id, agent, body)
        return { who = "agents", token_id = token_id, agent = agent, body = body }
    end

    -- Make a claim record by an agent whose token was replaced afterwards
    local claim = note("tok-old", "r/implementer/c1", board.claim_record("r/one"))
    local function noted(...)
        return board.noted_since_claim({ claim, ... }, "r/one")
    end

    -- Check the same agent under a new token id counts, and another agent or none does not
    eq(noted(note("tok-new", "r/implementer/c1", "built it")), true)
    eq(noted(note("tok-new", "r/implementer/c2", "built it")), false)
    eq(noted(note("tok-new", nil, "built it")), false)
    eq(noted(note("tok-new", nil, "r/implementer/c1 built it")), false)
    eq(noted(note("tok-old", "r/implementer/c2", "built it")), true)
    eq(board.worked({ claim, note("tok-new", "r/implementer/c1", "built it") }, "r/one"), true)
    eq(board.worked({ claim, note("tok-new", "r/implementer/c2", "built it") }, "r/one"), false)
end)

test("an agent trailer is read only as the last line of a body", function()
    -- Add a trailer and split it off again
    local posted = board.with_agent("built it", "r/implementer/c1")
    local plain, agent = board.split_agent(posted)
    eq(plain, "built it")
    eq(agent, "r/implementer/c1")

    -- Expect no name from text in the body, a bad shape or no name to add
    for _, body in
        {
            "dev-agent: r/implementer/c1 built it",
            "built it\n\ndev-agent: r/implementer/c1\nmore",
            "built it\n\ndev-agent: not a name",
        }
    do
        eq({ board.split_agent(body) }, { body })
    end
    eq(board.with_agent("built it", nil), "built it")
    eq(board.with_agent("built it", ""), "built it")
    eq(board.with_agent("built it", "single"), "built it")

    -- Expect a note that ends in a trailer to be reserved
    eq(board.reserved(posted), true)
    eq(board.reserved("built it"), false)
end)

test("a record keeps its exact body and only a free note gets the trailer", function()
    -- Build records of every kind dev writes beside a free note
    local state = { commit = "abc123", change = "-" }
    local rows = { { result = "pass", run_id = "8cb600", run = "true" } }
    local agent = "r/implementer/c1"
    local check_record = check.record(state, rows, false)
    local review_record = review.record("code", "r/reviewer/c1", state, "clean")
    local records = {
        board.claim_record("r/one"),
        board.tick_record("r/verifier/c1", 1),
        check_record,
        review_record,
        "dev-turn: x",
        "dev-hold: x",
        "dev-lift: x",
        "dev-trunk: x",
    }

    -- Expect every record to post unchanged and read back by the trunk parsers
    for _, body in ipairs(records) do
        eq(board.with_agent(body, agent), body)
    end
    eq(check.parse(board.with_agent(check_record, agent)).rows[1].result, "pass")
    eq(review.parse(board.with_agent(review_record, agent)).verdict, "clean")

    -- Expect a free note to carry the trailer once, never twice
    local posted = board.with_agent("built it", agent)
    eq(posted, "built it\n\ndev-agent: " .. agent)
    eq(board.with_agent(posted, agent), posted)
end)

test("a claim names its agent from by= and a note under a replaced token matches", function()
    -- Read a claim and a later note from two token ids, the note with its trailer
    local claimed = pombcomment.read({
        id = "c1",
        token_name = "agents",
        token_id = "tok-old",
        body = board.claim_record("r/implementer/c1"),
    })
    local noted = pombcomment.read({
        id = "c2",
        token_name = "agents",
        token_id = "tok-new",
        body = board.with_agent("built it", "r/implementer/c1"),
    })
    local other = pombcomment.read({
        id = "c3",
        token_name = "agents",
        token_id = "tok-new",
        body = board.with_agent("built it", "r/implementer/c2"),
    })

    -- Expect the claim's name from by=, and only the same agent to count
    eq(claimed.agent, "r/implementer/c1")
    eq(board.noted_since_claim({ claimed, noted }, "r/implementer/c1"), true)
    eq(board.noted_since_claim({ claimed, other }, "r/implementer/c1"), false)
    eq(pombcomment.read({ id = "c4", body = "dev-claim: by=not a name" }).agent, nil)
end)

test("a Pomb comment keeps the agent trailer apart from its body", function()
    local read = pombcomment.read({
        id = "c1",
        token_name = "agents",
        token_id = "tok-1",
        actor_kind = "api_token",
        body = board.claim_record("r/one") .. "\n\ndev-agent: r/implementer/c1",
    })
    eq(read.body, board.claim_record("r/one"))
    eq(read.agent, "r/implementer/c1")
    eq(pombcomment.read({ id = "c2", body = "plain" }).agent, nil)
end)

test("a Pomb comment keeps the token id beside the token name", function()
    -- Read a comment whose token carries an id, and one written by a browser session
    local named = pombcomment.read({
        id = "c1",
        token_name = "agents",
        token_id = "tok-1",
        actor_kind = "api_token",
        body = "built it",
        created_at = "2026-12-21T10:00:00Z",
        kind = "status",
        author = "implementer",
    })
    local browser = pombcomment.read({
        id = "c2",
        actor_kind = "user",
        author = "api-token",
        token_id = json.null,
    })

    -- Expect every field kept, the default author dropped and no id for a browser comment
    eq(named.who, "agents")
    eq(named.token_id, "tok-1")
    eq(named.actor, "agent")
    eq(named.body, "built it")
    eq(named.at, "2026-12-21T10:00:00Z")
    eq(named.kind, "status")
    eq(named.author, "implementer")
    eq(browser.author, nil)
    eq(browser.body, "")
    eq(browser.who, "human")
    eq(browser.token_id, nil)
    eq(pombcomment.read({ body = "no id" }), nil)
end)

test("the claim poster names the claim record and the token that wrote it", function()
    -- Build a claim record with and without a token id
    local record = board.claim_record("r/one")
    local with_id = { who = "agents", token_id = "tok-1abcdefgh", body = record }
    local without = { who = "agents", body = record }

    -- Expect the id cut to eight characters, and none when no claim names the claimant
    eq(board.claim_poster({ with_id }, "r/one"), record .. " posted by agents (token tok-1abc)")
    eq(board.claim_poster({ without }, "r/one"), record .. " posted by agents")
    eq(board.claim_poster({ without }, "r/two"), nil)

    -- Expect the newest of two records under different tokens
    local older = { who = "agents", token_id = "tok-old1234", body = record }
    eq(
        board.claim_poster({ older, with_id }, "r/one"),
        record .. " posted by agents (token tok-1abc)"
    )
end)

test("board.worked finds a note after a claim record and stops at the next one", function()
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
    eq(worked(note("agents", "built it")), false)
    eq(worked(claim), false)
    eq(worked(claim, note("agents", "built it")), true)
    eq(worked(claim, note("other", "built it")), false)
    eq(worked(claim, note("agents", "ruled", DECISION)), false)
    eq(worked(claim, note("agents", "dev-check: x", STATUS)), false)
    eq(worked(claim, claim, note("agents", "built it")), true)
    eq(
        worked(
            claim,
            note("agents", board.claim_record("r/two"), STATUS),
            note("agents", "built it")
        ),
        false
    )
    eq(worked(claim, note("agents", "built it"), claim), true)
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

test("a named test passes on a PASS or SKIP line", function()
    -- Name the two outcomes
    local PASS, FAIL = check.Result.PASS, check.Result.FAIL

    -- Check a PASS or SKIP line passes and a FAIL, TIMEOUT or SIGSEGV line fails
    eq((check.named_result(DEV_LOG, { "tests/lua/a_test.lua" })), PASS)
    eq((check.named_result(DEV_LOG, { "tests/lua/b_test.lua" })), PASS)
    eq((check.named_result(DEV_LOG, { "tests/lua/a_test.lua", "tests/lua/b_test.lua" })), PASS)
    eq((check.named_result(DEV_LOG, { "tests/lua/c_test.lua" })), FAIL)
    eq((check.named_result(DEV_LOG, { "tests/lua/d_test.lua" })), FAIL)
    eq((check.named_result(DEV_LOG, { "tests/lua/e_test.lua" })), FAIL)

    -- Check a failing name in a list gives its line as the reason
    local result, reason =
        check.named_result(DEV_LOG, { "tests/lua/a_test.lua", "tests/lua/c_test.lua" })
    eq(result, FAIL)
    eq(reason, "FAIL tests/lua/c_test.lua")
end)

test("a TAP ok line passes a named row", function()
    local log = table.concat({
        "1..3",
        "ok 240 volume-restart-vm",
        "ok 241 volume-skip # skip no vm",
        "not ok 242 volume-broken",
    }, "\n")
    eq((check.named_result(log, { "volume-restart-vm" })), check.Result.PASS)
    eq((check.named_result(log, { "volume-skip" })), check.Result.PASS)
    eq((check.named_result(DEV_LOG, { "tests/lua/a_test.lua" })), check.Result.PASS)
end)

test("a TAP not ok line fails a named row", function()
    -- Build a TAP log with one ok line and one not ok line
    local log = table.concat({ "ok 1 fine", "not ok 2 volume-broken" }, "\n")

    -- Read the not ok name and see its line as the reason
    local result, reason = check.named_result(log, { "volume-broken" })
    eq(result, check.Result.FAIL)
    eq(reason, "not ok 2 volume-broken")

    -- Check a list holding it fails too
    eq((check.named_result(log, { "fine", "volume-broken" })), check.Result.FAIL)
end)

test(
    "a named test matches whole nextest path segments and the substrings of a test name",
    function()
        local PASS, FAIL, ERROR = check.Result.PASS, check.Result.FAIL, check.Result.ERROR
        eq((check.named_result(NEXTEST_LOG, { "other::tests::ok" })), PASS)
        eq((check.named_result(NEXTEST_LOG, { "other" })), PASS)
        eq((check.named_result(NEXTEST_LOG, { "tests::ok" })), PASS)
        eq((check.named_result(NEXTEST_LOG, { "step_title::should_y" })), FAIL)
        eq((check.named_result(NEXTEST_LOG, { "step_title" })), FAIL)
        eq((check.named_result(NEXTEST_LOG, { "should" })), FAIL)
        eq((check.named_result(NEXTEST_LOG, { "gent::tests" })), FAIL)
        eq((check.named_result(NEXTEST_LOG, { "tests::o" })), PASS)
        eq((check.named_result(NEXTEST_LOG, { "tests::zz" })), ERROR)
    end
)

test("a word holds a nextest test name as a substring and the row says which tests", function()
    -- Read three passing lines shaped like a full nextest run
    local PASS = check.Result.PASS
    local log = table.concat({
        "        PASS [   0.030s] ( 440/3103) app box::tests::targets_should_a",
        "        PASS [   0.031s] ( 441/3103) app box::tests::targets_should_b",
        "        PASS [   0.032s] ( 442/3103) app box::tests::targets_should_c",
        "        PASS [   0.033s] ( 443/3103) app box::tests::other",
    }, "\n")

    -- Expect a pass whose reason leads with the word and the count, then the names
    local result, reason = check.named_result(log, { "targets_should" })
    eq(result, PASS)
    eq(
        reason,
        "targets_should matched 3 tests: box::tests::targets_should_a, "
            .. "box::tests::targets_should_b, box::tests::targets_should_c"
    )

    -- Expect a whole-segment word to record no reason
    result, reason = check.named_result(log, { "other" })
    eq(result, PASS)
    eq(reason, nil)

    -- Expect a lintset:: word to pass on lintset::tests:: lines
    local lintset = table.concat({
        "        PASS [   0.010s] ( 1/9) dev lintset::tests::a",
        "        SKIP [   0.000s] ( 2/9) dev lintset::tests::b",
    }, "\n")
    result, reason = check.named_result(lintset, { "lintset::" })
    eq(result, PASS)
    eq(reason, "lintset:: matched 2 tests: lintset::tests::a, lintset::tests::b")

    -- Expect a word no test name holds to stay an error
    result, reason = check.named_result(log, { "targets_must" })
    eq(result, check.Result.ERROR)
    eq(reason, "no result line names targets_must")
end)

test("a substring word fails with the failed line as its reason", function()
    -- Fail one of three lines the word selects
    local log = table.concat({
        "        PASS [   0.030s] ( 1/3) app box::tests::targets_should_a",
        "        FAIL [   0.031s] ( 2/3) app box::tests::targets_should_b",
        "        PASS [   0.032s] ( 3/3) app box::tests::targets_should_c",
    }, "\n")

    -- Expect the row to fail with the failed line
    local result, reason = check.named_result(log, { "targets_should" })
    eq(result, check.Result.FAIL)
    eq(reason, "FAIL [   0.031s] ( 2/3) app box::tests::targets_should_b")
end)

test("a libtest ok line passes the name it holds", function()
    local PASS, FAIL, ERROR = check.Result.PASS, check.Result.FAIL, check.Result.ERROR
    local box = "box_vs_box_stacks_should_hold_lua_numbers"
    eq((check.named_result(LIBTEST_LOG, { box })), PASS)
    eq((check.named_result(LIBTEST_LOG, { "tests::" .. box })), PASS)
    eq((check.named_result(LIBTEST_LOG, { "box_vs_box_stacks" })), PASS)
    eq((check.named_result(LIBTEST_LOG, { "test" })), FAIL)
    eq((check.named_result(LIBTEST_LOG, { "ok" })), ERROR)
end)

test("a libtest FAILED line fails the name it holds", function()
    -- Name the failing outcome
    local FAIL = check.Result.FAIL

    -- Read the failing name and see its line as the reason
    local result, reason = check.named_result(LIBTEST_LOG, { "step_title::should_y" })
    eq(result, FAIL)
    eq(reason, "test tests::step_title::should_y ... FAILED")

    -- Check a list holding it fails too
    local both = { "box_vs_box_stacks_should_hold_lua_numbers", "step_title" }
    eq((check.named_result(LIBTEST_LOG, both)), FAIL)
end)

test("a libtest ignored line passes the name it holds", function()
    eq((check.named_result(LIBTEST_LOG, { "slow_path" })), check.Result.PASS)
end)

test("a libtest summary line names no test", function()
    -- Take a libtest summary line as the whole log
    local summary = "test result: ok. 3 passed; 0 failed; finished in 0.01s"

    -- Read the name test off it and see no result line names it
    local result, reason = check.named_result(summary, { "test" })
    eq(result, check.Result.ERROR)
    eq(reason, "no result line names test")

    -- Check a word from the summary is no name either
    eq((check.named_result(summary, { "ok." })), check.Result.ERROR)
end)

test("a named test missing from the log is an error", function()
    -- List a suite the log names and one it never names
    local missing = { "tests/lua/a_test.lua", "tests/lua/zzz_test.lua" }

    -- Read the list as an error that names the missing suite
    local result, reason = check.named_result(DEV_LOG, missing)
    eq(result, check.Result.ERROR)
    eq(reason:find("tests/lua/zzz_test.lua", 1, true) ~= nil, true)

    -- Read it as an error too when the rows are expected to fail
    result, reason = check.named_result(DEV_LOG, missing, true)
    eq(result, check.Result.ERROR)
    eq(reason:find("tests/lua/zzz_test.lua", 1, true) ~= nil, true)

    -- Read an empty log as an error
    eq((check.named_result("", { "x" })), check.Result.ERROR)

    -- Let a failing suite win over a missing one
    local both = { "tests/lua/c_test.lua", "tests/lua/zzz_test.lua" }
    eq((check.named_result(DEV_LOG, both)), check.Result.FAIL)

    -- Let a missing suite win over a failing one when the rows are expected to fail
    eq((check.named_result(DEV_LOG, both, true)), check.Result.ERROR)

    -- Read a suite that only passes beside a failing one as a pass under expect-fail
    local mixed = { "tests/lua/a_test.lua", "tests/lua/c_test.lua" }
    result, reason = check.named_result(DEV_LOG, mixed, true)
    eq(result, check.Result.PASS)
    eq(reason:find("tests/lua/a_test.lua", 1, true) ~= nil, true)
    eq((check.named_result(DEV_LOG, mixed)), check.Result.FAIL)

    -- Read a log of header lines alone as an error
    local header = table.concat({ "running tests", "> tests/lua/a_test.lua" }, "\n")
    eq((check.named_result(header, { "tests/lua/a_test.lua" })), check.Result.ERROR)
end)

test("a suite path or TAP title word names no part of itself", function()
    -- Read a part of a suite file name and a part of a TAP title
    local tap = table.concat({ "ok 1 fine", "not ok 2 volume-broken" }, "\n")
    local ERROR = check.Result.ERROR

    -- Expect both to stay an error that names the word
    local result, reason = check.named_result(DEV_LOG, { "a_tes" })
    eq(result, ERROR)
    eq(reason, "no result line names a_tes")
    result, reason = check.named_result(tap, { "volume" })
    eq(result, ERROR)
    eq(reason, "no result line names volume")
end)

test("a named directory reads every suite under it", function()
    -- Build a log of passing suites under two directories
    local PASS, FAIL = check.Result.PASS, check.Result.FAIL
    local lines =
        { "PASS tests/lua/a_test.lua", "SKIP tests/lua/b_test.lua", "PASS tests/bats/x.bats" }
    local passing = table.concat(lines, "\n")

    -- Check a directory passes when every suite under it passes
    eq((check.named_result(passing, { "tests/lua" })), PASS)
    eq((check.named_result(passing, { "tests" })), PASS)

    -- Check it fails when a suite under it fails
    eq((check.named_result(DEV_LOG, { "tests/lua" })), FAIL)
    local failing = table.concat({ passing, "FAIL tests/lua/z_test.lua" }, "\n")
    eq((check.named_result(failing, { "tests/lua" })), FAIL)

    -- Check a partial path is an error and a sibling directory passes
    eq((check.named_result(passing, { "tests/lu" })), check.Result.ERROR)
    eq((check.named_result(passing, { "tests/bats" })), PASS)
end)

test("a row word names a node suite by its file stem", function()
    -- Read a passing node suite line that holds its path and its file name
    local log = "PASS tests/js/card_delete.js card_delete.js"

    -- Expect the stem to pass and the full file name and path to pass as before
    eq((check.named_result(log, { "card_delete" })), check.Result.PASS)
    eq((check.named_result(log, { "card_delete.js" })), check.Result.PASS)
    eq((check.named_result(log, { "tests/js/card_delete.js" })), check.Result.PASS)
end)

test("a row word that only prefixes a file stem names nothing", function()
    -- Read the same passing node suite line
    local log = "PASS tests/js/card_delete.js card_delete.js"

    -- Expect a prefix, a suffix and the extension alone to name no line
    local ERROR = check.Result.ERROR
    eq((check.named_result(log, { "delete" })), ERROR)
    eq((check.named_result(log, { "js" })), ERROR)
    local result, reason = check.named_result(log, { "card" })
    eq(result, ERROR)
    eq(reason, "no result line names card")

    -- Expect a directory word to keep naming the suite
    eq((check.named_result(log, { "tests/js" })), check.Result.PASS)
end)

test("two suites that share a stem in different folders are both named", function()
    -- Read two suites that share a stem, one passed and one failed
    local both = table.concat({
        "PASS tests/js/card_delete.js card_delete.js",
        "FAIL tests/e2e/card_delete.js card_delete.js",
    }, "\n")

    -- Expect the failed one to fail the row, and a pass on both to pass it
    local result, reason = check.named_result(both, { "card_delete" })
    eq(result, check.Result.FAIL)
    eq(reason, "FAIL tests/e2e/card_delete.js card_delete.js")
    local passing = table.concat({
        "PASS tests/js/card_delete.js card_delete.js",
        "PASS tests/e2e/card_delete.js card_delete.js",
    }, "\n")
    eq((check.named_result(passing, { "card_delete" })), check.Result.PASS)
end)

test("a row word ending in an underscore passes on several passing Rust lines", function()
    -- Read four passing libtest lines whose names hold the word and one that does not
    local log = table.concat({
        "test pomb_board_json_should_a ... ok",
        "test pomb_board_json_should_b ... ok",
        "test pomb_board_json_should_c ... ok",
        "test pomb_board_json_should_d ... ok",
        "test pomb_other ... ok",
    }, "\n")

    -- Expect a pass that lists the four tests
    local result, reason = check.named_result(log, { "pomb_board_json_should_" })
    eq(result, check.Result.PASS)
    eq(
        reason,
        "pomb_board_json_should_ matched 4 tests: pomb_board_json_should_a, "
            .. "pomb_board_json_should_b, pomb_board_json_should_c, pomb_board_json_should_d"
    )
end)

test(
    "a row word ending in an underscore fails when one matched test failed or none matched",
    function()
        -- Read three libtest lines, one of them failed
        local log = table.concat({
            "test pomb_board_json_should_a ... ok",
            "test pomb_board_json_should_b ... FAILED",
            "test pomb_board_json_should_c ... ok",
        }, "\n")

        -- Expect the failed line to fail the row
        local result, reason = check.named_result(log, { "pomb_board_json_should_" })
        eq(result, check.Result.FAIL)
        eq(reason, "test pomb_board_json_should_b ... FAILED")

        -- Expect a word no test holds to error with the word named
        result, reason = check.named_result(log, { "pomb_missing_" })
        eq(result, check.Result.ERROR)
        eq(reason, "no result line names pomb_missing_")
    end
)

local function patch_config(setting)
    local lines = { "[board]", 'backend = "local"', 'name = "mine"', "" }
    if setting then
        lines[#lines + 1] = "[board.check]"
        lines[#lines + 1] = setting
        lines[#lines + 1] = ""
    end
    return table.concat(lines, "\n")
end

local function patch_repo(setting)
    -- Make a repo whose head has a parent
    local root, home = git_root({ [".dev/config.toml"] = patch_config(setting) })
    local parent = os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", "")
    return root, home, parent
end

local function commit_more(root, name)
    -- Commit one more file and read the new head
    assert(fs.write(root .. "/" .. name, "x\n"), "write failed")
    local identity = { "-c", "user.name=t", "-c", "user.email=t@example.com" }
    for _, step in ipairs({ { "add", "-A" }, { "commit", "-q", "-m", name } }) do
        local argv = { "git", "-C", root, table.unpack(identity) }
        for _, word in ipairs(step) do
            argv[#argv + 1] = word
        end
        must(os.run(argv, { stdout = "null" }))
    end
    return (os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("\n$", ""))
end

local function patch_card(prefix, row)
    return {
        id = prefix .. "-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        name = "Card",
        column = support.COLUMN_NAME.PROGRESS,
        size = "unsized",
        labels = {},
        checks = { row or "true" },
        outcomes = {},
        claimant = "t/runner/a",
    }
end

local function patch_backend(root, cards, opts)
    -- Fake a board that keeps the files sent to it, and reads each one when it arrives
    opts = opts or {}
    local backend = { root = root, held = {}, sent = {} }
    function backend:done_columns()
        return { support.COLUMN_NAME.DONE }
    end
    function backend:cards()
        return cards
    end
    function backend:card(id)
        return support.listed_card(self, id)
    end
    function backend:comments()
        return {}
    end
    function backend:claim()
        return nil, "Both cards are held elsewhere."
    end
    function backend:failure()
        return nil
    end
    function backend:note()
        return true
    end
    function backend:attachments(id)
        if opts.unreadable then
            return nil, opts.unreadable
        end
        return self.held[id] or {}
    end
    function backend:attach(id, path)
        if opts.refuse then
            return nil, opts.refuse
        end
        local body = fs.read(path)
        local made = { id = "a" .. (#self.sent + 1), name = fs.basename(path), size = #body }
        self.sent[#self.sent + 1] = {
            id = id,
            name = made.name,
            body = body,
            started = opts.started and opts.started(),
        }
        self.held[id] = self.held[id] or {}
        table.insert(self.held[id], made)
        return made
    end
    return backend
end

local function patch_check(backend, args, path)
    -- Check through the command with the notes collected, and restore both after it
    local command = require("@dev/command")
    local notes, original = {}, command.note
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local previous, saved = os.getenv("DEV_AGENT"), os.getenv("PATH")
    os.setenv("DEV_AGENT", "t/runner/a")
    if path then
        os.setenv("PATH", path .. ":" .. saved)
    end
    local result
    local passed, err = pcall(function()
        with_passing_ci(function()
            result = cmd_board.run("check", args, backend)
        end)
    end)
    command.note = original
    os.setenv("PATH", saved)
    os.setenv("DEV_AGENT", previous or "")
    assert(passed, err)
    return result, notes
end

local function not_attached(notes)
    for _, line in ipairs(notes) do
        if line:find("was not attached", 1, true) then
            return line
        end
    end
    return nil
end

test("check attaches the commit as a patch based on its parent before any row runs", function()
    -- Check a card whose row leaves a marker, and read the marker when the file arrives
    local root, _, parent = patch_repo("attach_patch = true")
    local head = commit_more(root, "second.txt")
    local marker = support.tempdir() .. "/ran"
    local card = patch_card("11111111", "touch " .. marker)
    local backend = patch_backend(root, { card }, {
        started = function()
            return fs.exists(marker)
        end,
    })
    local result = patch_check(backend, { "11111111" })

    -- Expect one file named for the full commit id, sent before the row ran
    eq(result.code, nil, result.message)
    eq(#backend.sent, 1)
    eq(backend.sent[1].id, card.id)
    eq(backend.sent[1].name, head .. ".patch")
    eq(backend.sent[1].started, false)
    ok(fs.exists(marker), "the row did not run")

    -- Expect git's patch mail, whose base-commit line names the parent
    ok(backend.sent[1].body:find("^From " .. head), backend.sent[1].body)
    ok(
        backend.sent[1].body:find("\nbase-commit: " .. parent .. "\n", 1, true),
        backend.sent[1].body
    )
    ok(backend.sent[1].body:find("second.txt", 1, true), backend.sent[1].body)
end)

test("a second check at the same commit sends no file and a new commit adds its own", function()
    -- Check twice at one commit
    local root = patch_repo("attach_patch = true")
    local first = commit_more(root, "second.txt")
    local backend = patch_backend(root, { patch_card("11111111") })
    patch_check(backend, { "11111111" })
    local _, notes = patch_check(backend, { "11111111" })

    -- Expect one file, and a note that the card holds it
    eq(#backend.sent, 1)
    local held = "Card 11111111 already holds " .. first .. ".patch."
    ok(table.find(notes, held), table.concat(notes, "\n"))

    -- Check again at a new commit
    local second = commit_more(root, "third.txt")
    patch_check(backend, { "11111111" })

    -- Expect the new file beside the first
    eq(#backend.sent, 2)
    eq(backend.sent[2].name, second .. ".patch")
    eq(#backend.held[backend.sent[1].id], 2)
end)

test("a refused attach prints one line and every row still runs", function()
    -- Check a card on a board that refuses the file
    local root = patch_repo("attach_patch = true")
    commit_more(root, "second.txt")
    local backend = patch_backend(root, { patch_card("11111111", "false") }, {
        refuse = "Pomb refused the upload.",
    })
    local result, notes = patch_check(backend, { "11111111" })

    -- Expect one line naming the reason, and the failing row to decide the exit code
    local line = not_attached(notes)
    ok(line and line:find("Pomb refused the upload.", 1, true), tostring(line))
    ok(line:find("card 11111111.", 1, true), line)
    eq(result.code, 1)
    ok(result.message:find("1 fail", 1, true), result.message)
end)

test("a root commit is attached as a patch with no base-commit line", function()
    -- Check a card at the repo's only commit
    local root, _, head = patch_repo("attach_patch = true")
    local backend = patch_backend(root, { patch_card("11111111") })
    local result = patch_check(backend, { "11111111" })

    -- Expect the file, with no parent to base it on
    eq(result.code, nil, result.message)
    eq(#backend.sent, 1)
    eq(backend.sent[1].name, head .. ".patch")
    ok(not backend.sent[1].body:find("base-commit", 1, true), backend.sent[1].body)
end)

test("a card whose attachments cannot be read prints one line and the rows run", function()
    -- Check a card on a board whose listing fails
    local root = patch_repo("attach_patch = true")
    commit_more(root, "second.txt")
    local backend = patch_backend(root, { patch_card("11111111") }, { unreadable = "curl exit 28" })
    local result, notes = patch_check(backend, { "11111111" })

    -- Expect the reason on one line and a passing check
    local line = not_attached(notes)
    ok(line and line:find("exit 28", 1, true), tostring(line))
    eq(#backend.sent, 0)
    eq(result.code, nil, result.message)
    ok(result.output:find("1 pass", 1, true), result.output)
end)

test("a patch git cannot write prints one line and the rows run", function()
    -- Put a git on the path that fails format-patch and runs the real git otherwise
    local root = patch_repo("attach_patch = true")
    commit_more(root, "second.txt")
    local bin = support.tempdir() .. "/bin"
    assert(fs.mkdir(bin, { parents = true }), "mkdir failed")
    local script = table.concat({
        "#!/bin/sh",
        'for word in "$@"; do',
        '    [ "$word" = format-patch ] && exit 3',
        "done",
        "exec " .. os.which("git") .. ' "$@"',
        "",
    }, "\n")
    assert(fs.write(bin .. "/git", script), "write failed")
    must(os.run({ "chmod", "755", bin .. "/git" }))

    -- Check a card through it
    local backend = patch_backend(root, { patch_card("11111111") })
    local result, notes = patch_check(backend, { "11111111" }, bin)

    -- Expect the status in the one line, nothing sent and a passing check
    local line = not_attached(notes)
    ok(line and line:find("format-patch exited with status 3", 1, true), tostring(line))
    eq(#backend.sent, 0)
    eq(result.code, nil, result.message)
    ok(result.output:find("1 pass", 1, true), result.output)
end)

test("a local board prints one line that the patch was not attached and runs the rows", function()
    -- Check a card on the local board with the setting on
    local root, home = patch_repo("attach_patch = true")
    local id = card_with(root, home, { "true" })
    local out, code = dev(root, home, { "board", "check", id })

    -- Expect the reason once and a passing check
    eq(code, 0, out)
    ok(out:find("was not attached to card", 1, true), out)
    ok(out:find("A local board holds no attachments.", 1, true), out)
    ok(out:find("1 pass - true", 1, true), out)
end)

test("check A B attaches the one file to each card", function()
    -- Check two claimed cards that share a row
    local root = patch_repo("attach_patch = true")
    local head = commit_more(root, "second.txt")
    local first, second = patch_card("11111111"), patch_card("22222222")
    local backend = patch_backend(root, { first, second })
    local result = patch_check(backend, { "11111111", "22222222" })

    -- Expect the file on each card
    eq(result.code, nil, result.message)
    eq(#backend.sent, 2)
    eq({ backend.sent[1].id, backend.sent[2].id }, { first.id, second.id })
    eq({ backend.sent[1].name, backend.sent[2].name }, { head .. ".patch", head .. ".patch" })
end)

test("an unset key attaches nothing", function()
    -- Check with no board.check table
    local root = patch_repo(nil)
    commit_more(root, "second.txt")
    local backend = patch_backend(root, { patch_card("11111111") })
    local result, notes = patch_check(backend, { "11111111" })

    -- Expect no file and no line about one
    eq(result.code, nil, result.message)
    eq(#backend.sent, 0)
    eq(not_attached(notes), nil)

    -- Check with the key false
    root = patch_repo("attach_patch = false")
    commit_more(root, "second.txt")
    backend = patch_backend(root, { patch_card("11111111") })
    patch_check(backend, { "11111111" })
    eq(#backend.sent, 0)
end)

test("expect-fail and run attach nothing though the key is true", function()
    -- Check under each flag against a fake ci, with the setting on
    local files = { [".dev/config.toml"] = patch_config("attach_patch = true") }
    local expected = group_check({
        jobs = PASSED,
        run = group_run(0),
        expect_fail = true,
        files = files,
    })
    local reran = group_check({ jobs = PASSED, attach = "8cb600", files = files })

    -- Expect each check to have reached its rows and printed no line about a patch
    ok(expected:find("running 1 of 2", 1, true), expected)
    ok(reran:find("1 pass 8cb600", 1, true), reran)
    ok(not expected:find("was not attached", 1, true), expected)
    ok(not reran:find("was not attached", 1, true), reran)

    -- Expect a plain check on the same repo to print the line
    local plain = group_check({ jobs = PASSED, run = group_run(0), files = files })
    ok(plain:find("was not attached", 1, true), plain)
end)

test("an attach_patch setting that is no boolean is refused", function()
    -- Check under a text value
    local out, code = group_check({
        jobs = PASSED,
        run = group_run(0),
        files = { [".dev/config.toml"] = patch_config('attach_patch = "yes"') },
    })

    -- Expect exit 1 naming the setting
    eq(code, 1, out)
    ok(out:find("board.check.attach_patch", 1, true), out)
end)
