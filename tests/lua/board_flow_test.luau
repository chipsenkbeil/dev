--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok, raises = testing.test, testing.eq, testing.ok, testing.raises
local board = require("@dev/cmd/board")
local check = require("@dev/board/check")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_C = board_support.ID_C
local fake = board_support.fake
local sample = board_support.sample
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev

test("flow exits 1 on a local board", function()
    -- Set up a local board
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    })

    -- Initialise the board
    local out, code = dev(root, home, { "board", "init" })
    eq(code, 0, out)

    -- Read the flow and check the board keeps no history
    out, code = dev(root, home, { "board", "flow" })
    eq(code, 1, out)
    ok(out:find("keeps no history", 1, true), out)
end)

local function add_card(root, home)
    local out, code = dev(root, home, {
        "board",
        "add",
        "Fresh",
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
    eq(code, 0, out)
    return assert(out:match("added (%x+)"), out)
end

test(
    "a checks row refusal prints its reason alone and a spec refusal keeps the usage line",
    function()
        -- Set up a local board with one card
        local root, home = board_sandbox_support.local_sandbox()
        local id = add_card(root, home)
        local row = 'echo "x"'

        -- Refuse a row that only a shell reads and see the reason as the only line
        local out, code, errors = dev(root, home, { "board", "checks", id, row }, { split = true })
        eq(code, 2, out)
        eq(errors, "dev board checks: " .. assert(check.refusal(row)) .. "\n")

        -- Pass a flag the spec does not know and see the reason and then the usage line
        out, code, errors = dev(root, home, { "board", "checks", id, "--bogus" }, { split = true })
        eq(code, 2, out)
        eq(
            errors,
            "dev board checks: Unknown flag --bogus.\nusage: dev board checks [card] [rows...]\n"
        )
    end
)

test("add and note refusals print their reason alone", function()
    -- Set up a local board with one card
    local root, home = board_sandbox_support.local_sandbox()
    local id = add_card(root, home)
    local row = 'echo "x"'

    -- Refuse a checks row that only a shell reads
    local out, code, errors = dev(root, home, {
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
        "a",
        "--checks",
        row,
    }, { split = true })
    eq(code, 2, out)
    eq(errors, "dev board add: " .. assert(check.refusal(row)) .. "\n")

    -- Refuse a note that is mostly ids
    out, code, errors = dev(root, home, {
        "board",
        "note",
        id,
        "see",
        "a/b.lua",
        "2af0e003",
        "0ef0e008",
        "and",
        "c/d.md",
    }, { split = true })
    eq(code, 2, out)
    eq(
        errors,
        "dev board note: That note is mostly ids, hashes and paths. "
            .. "Write two or three sentences for a person.\n"
    )
end)

test("a refusal raised by invoke or an own handler prints its reason alone", function()
    -- Set up a local board
    local root, home = board_sandbox_support.local_sandbox()

    -- Ship with a dash and no command
    local out, code, errors = dev(root, home, { "board", "ship", "--" }, { split = true })
    eq(code, 2, out)
    eq(errors, "dev board ship: Needs a command after --.\n")

    -- Mint a token with no role
    out, code, errors = dev(root, home, { "board", "token", "mint" }, { split = true })
    eq(code, 2, out)
    eq(errors, "dev board token mint: needs --role ROLE and --as NAME\n")
end)

test("a 403 on a comment says it is not yours and exits 1", function()
    -- Set up a board whose comments belong to another author
    local root, home = sandbox()

    -- Edit a comment that is not ours
    local out, code = dev(root, home, { "board", "note", "11111111-a", "--edit", "dddddddd", "x" })
    eq(code, 1)
    eq(out, "That comment is not yours to change.\n")

    -- Delete a comment that is not ours
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "dddddddd" })
    eq(code, 1)
    eq(out, "That comment is not yours to change.\n")

    -- Delete a comment with too short an id
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "eeee" })
    eq(code, 1)
    eq(out, "A comment id needs at least 8 hex characters: eeee.\n")
end)

test("a card_locked 403 on a comment says the card is locked and exits 1", function()
    local root, home = sandbox()
    assert(fs.write(root .. "/locked", ""))
    for _, args in ipairs({
        { "board", "note", "11111111-a", "--edit", "dddddddd", "x" },
        { "board", "note", "11111111-a", "--delete", "dddddddd" },
        { "board", "note", "11111111-a", "a new note" },
    }) do
        local out, code = dev(root, home, args)
        eq(code, 1)
        ok(out:find("Pomb locked this card: locked", 1, true), out)
        eq(out:find("not yours", 1, true), nil)
    end
end)

local function locked_curl(root, method, path)
    override(root, {
        {
            method = method,
            path = path,
            status = 403,
            body = '{"code":"card_locked","message":"this task carries a locking label"}',
        },
    })
end

test("a card_locked 403 on size prints Pomb's reason and exits 1", function()
    -- Make Pomb lock the card on every patch
    local root, home = sandbox()
    locked_curl(root, "PATCH", "*")

    -- Resize the card
    local out, code = dev(root, home, { "board", "size", "11111111-a", "2" })

    -- Check Pomb's reason is printed
    eq(code, 1, out)
    ok(out:find("Pomb locked this card: this task carries a locking label", 1, true), out)
end)

test("a card_locked 403 on order prints Pomb's reason and exits 1", function()
    -- Make Pomb lock the card on every move
    local root, home = sandbox()
    locked_curl(root, "*", "*/move*")

    -- Order the cards
    local out, code = dev(root, home, { "board", "order", "11111111-b", "11111111-a" })

    -- Check Pomb's reason is printed
    eq(code, 1, out)
    ok(out:find("Pomb locked this card: this task carries a locking label", 1, true), out)
end)

test("prose warnings reach standard error and the write still happens", function()
    -- Set up a board and the warning every write must print
    local root, home = sandbox()
    local warning = "Card prose holds a path: src/a.lua. The write still went through.\n"

    -- Define a write that adds a card and one that edits a description
    local cases = {
        {
            args = {
                "board",
                "add",
                "Fresh",
                "--description",
                table.concat({
                    "## Problem",
                    "look in src/a.lua",
                    "",
                    "## Change",
                    "- x",
                    "",
                    "## Out of scope",
                    "none",
                    "",
                }, "\n"),
                "--size",
                "1",
                "--done-when",
                "a",
            },
            marker = "Fresh",
            verb = "POST",
        },
        {
            args = { "board", "edit", "11111111-a" },
            input = table.concat({
                "## Problem",
                "look in src/a.lua",
                "",
                "## Change",
                "- x",
                "",
                "## Out of scope",
                "none",
                "",
            }, "\n"),
            marker = "description",
            verb = "PATCH",
        },
    }

    -- Check each write warns on standard error and still goes through
    for _, case in ipairs(cases) do
        local before = #requests(root)
        local out, code, errors = dev(root, home, case.args, { split = true, input = case.input })
        eq(code, 0)
        eq(errors, warning)
        eq(out:find("warning", 1, true), nil)
        local calls = requests(root):sub(before + 1)
        ok(calls:find(case.verb .. " /", 1, true), calls)
        ok(calls:find(case.marker, 1, true), calls)
    end
end)

test("add prints its prose warning after the added line", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card whose description holds a path
    local out, code = dev(root, home, {
        "board",
        "add",
        "Fresh",
        "--description",
        table.concat({
            "## Problem",
            "look in src/a.lua",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    })
    eq(code, 0, out)

    -- Check the warning follows the added line
    local added, warning = out:match("^(added [^\n]*)\n.*\n(Card prose [^\n]*)\n$")
    ok(added, out)
    eq(warning, "Card prose holds a path: src/a.lua. The write still went through.")
end)

test("a prose warning says the write still went through", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card whose description holds a path and a commit hash
    local _, code, errors = dev(root, home, {
        "board",
        "add",
        "Fresh",
        "--description",
        table.concat({
            "## Problem",
            "look in src/a.lua and 2af0e003",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    }, { split = true })
    eq(code, 0)

    -- Check each warning line says the write went through
    local count = 0
    for line in errors:gmatch("[^\n]+") do
        count = count + 1
        ok(line:find("^Card prose holds .* The write still went through%.$"), line)
    end
    eq(count, 2, errors)
end)

test("edit finds the board from a subdirectory and not from outside the project", function()
    -- Set up a board with a nested directory
    local root, home = sandbox()
    local text = table.concat({
        "## Problem",
        "why",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
        "",
    }, "\n")
    local sub = root .. "/src/deep"
    assert(fs.mkdir(sub, { parents = true }))

    -- Edit the card from the root and from the subdirectory
    for _, cwd in ipairs({ root, sub }) do
        local out, code = dev(
            root,
            home,
            { "board", "edit", "11111111-a" },
            { input = text, cwd = cwd }
        )
        eq(code, 0, out)
        eq(out, "edited 11111111\n")
    end

    -- Edit and show the card from outside the project
    for _, word in ipairs({ "edit", "show" }) do
        local out, code = dev(
            root,
            home,
            { "board", word, "11111111-a" },
            { input = text, cwd = home }
        )
        eq(code, 1, out)
        eq(out, "This project has no board.\n")
    end
end)

test("a nonexistent column on the board is reported", function()
    -- Give the board no columns
    local root, home = sandbox()
    assert(fs.write(root .. "/detail.json", '{"id":"board-1","name":"dotfiles","columns":[]}'))

    -- Add a card to the missing Backlog column
    local out, code = dev(root, home, {
        "board",
        "add",
        "x",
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

    -- Check the missing column is named
    eq(code, 1)
    ok(out:find("The board has no Backlog column", 1, true), out)
end)

test("board refuses --remote like the other machine-local parent commands", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Run a board command with --remote
    local out, code = dev(root, home, { "--remote", "--", "board", "ls" })

    -- Check the command is refused
    eq(code, 2)
    eq(out, "dev board ls: runs on this machine only, so --remote does not apply\n")
end)

test("capture_input hands the input to stdin and keeps it out of argv", function()
    -- Pass the input on standard input and read it back
    local out, code = os.capture_input({ "sh", "-c", "cat; echo done" }, "secret\n")
    eq(out, table.concat({ "secret", "done", "" }, "\n"))
    eq(code, 0)

    -- Pass the exit code through
    out, code = os.capture_input({ "sh", "-c", "cat >/dev/null; exit 5" }, "x")
    eq(code, 5)

    -- Refuse a call that sends standard output to null
    raises(function()
        os.capture_input({ "cat" }, "x", { stdout = "null" })
    end, "standard output")
end)

test("capture_input merges standard error into the output when asked", function()
    local out, code = os.capture_input(
        { "sh", "-c", "cat >/dev/null; echo oops >&2" },
        "x",
        { stderr = "stdout" }
    )
    eq(out, "oops\n")
    eq(code, 0)
end)

test("capture_input leaves no temporary file behind", function()
    -- Make a temporary directory
    local dir = support.tempdir()

    -- Build a script that captures input twice
    local script = string.format(
        "local o = require('@dev/os'); o.capture_input({'cat'}, 'x'); o.capture_input({'sh', '-c', 'cat >/dev/null; exit 3'}, 'x')"
    )

    -- Run the script with the temporary directory set
    local _, code = os.capture(support.eval(script), { env = { TMPDIR = dir } })
    eq(code, 0)

    -- Check nothing was left behind
    eq(fs.list(dir), {})
end)

test("a non-JSON answer from the server is reported as unreadable", function()
    -- Make every answer a non-JSON page
    local root, home = sandbox()
    override(root, { { path = "*", status = 200, body = "<html>bad gateway</html>" } })

    -- List the board
    local out, code = dev(root, home, { "board", "ls" })

    -- Check the answer is reported as unreadable
    eq(code, 1)
    ok(out:find("Board unavailable: Pomb sent an answer dev cannot read", 1, true), out)
end)

test("a note may begin with a dash", function()
    -- Set up a fake backend
    local backend = fake(sample())

    -- Post a note that begins with a dash
    local result = board.run("note", { "cccccccc", "- fixed", "it" }, backend)

    -- Check the note reached the backend whole
    eq(backend.calls[1], { "note", ID_C, "- fixed it", { agent = true } })
    eq(result.output, "noted cccccccc")
end)
