--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample
local with_comments = board_support.with_comments
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local answering = board_sandbox_support.answering

local function refusing(root, who, status_line)
    answering(
        root,
        table.concat({
            "*/api/v1/auth/whoami) printf '" .. who .. "\\n200' ;;",
            "*) printf '" .. status_line .. "' ;;",
            "",
        }, "\n")
    )
end

testing.test("whoami-preset prints the preset line only when whoami holds one", function()
    for _, case in ipairs({
        { who = '{"name":"n","role_name":"implementer","preset":"work"}', line = "preset: work\n" },
        { who = '{"name":"n","role_name":"implementer","preset":null}', line = nil },
        { who = '{"name":"n","role_name":"implementer"}', line = nil },
    }) do
        local root, home = sandbox()
        answering(root, "*/api/v1/auth/whoami) printf '" .. case.who .. "\\n200' ;;\n")
        local out, code = dev(root, home, { "board", "whoami" })
        testing.eq(code, 0, out)
        if case.line then
            testing.ok(out:find("role: implementer\n" .. case.line, 1, true), out)
        else
            testing.eq(out:find("preset", 1, true), nil, out)
        end
    end
end)

testing.test("role-refusal-denied names the refused permission and the role", function()
    -- Refuse a permission for a named role
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer","permissions":[]}',
        '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":null}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: Pomb answered 403. This token (role implementer) lacks the "
            .. "tasks.edit permission on every board. Use a token that has it.\n"
    )
end)

testing.test("role-refusal-denied-board names the role and the board", function()
    -- Refuse a permission on a named board for a named role
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer","permissions":[]}',
        '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":"board-9"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: This token (role implementer) has the tasks.edit permission "
            .. "but is not assigned to board board-9. Add the board to the token.\n"
    )
end)

testing.test("role-refusal-exceeds-grant names the refused action and the role", function()
    -- Refuse an action beyond the role's grant
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer"}',
        '{"code":"exceeds_grant","action":"tasks.bin","message":"m"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: the implementer role cannot tasks.bin.\n")
end)

testing.test("role-refusal-norole keeps the refusal text with no role named", function()
    -- Refuse an action with no role named
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":null}',
        '{"code":"exceeds_grant","action":"tasks.bin","message":"too much"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: too much.\n")
end)

testing.test("role-refusal-expired says the role token expired and to mint it again", function()
    -- Answer every route with an expired token
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"token_expired","message":"whatever"}\n401' ;;
]]
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board unavailable: The role token expired. Mint it again from its issuer.\n")
end)

testing.test("an insufficient_scope 403 still reports the server's message", function()
    -- Answer every route with an insufficient scope refusal
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"insufficient_scope","message":"insufficient token scope: needs admin"}\n403' ;;
]]
    )

    -- List the board and check the server's message is reported
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: insufficient token scope: needs admin.\n")
end)

testing.test("a board missing from a token's assigned boards gets its own message", function()
    -- Assign the token to another board only
    local root, home = sandbox()
    answering(
        root,
        table.concat({
            '*/api/v1/auth/whoami) printf \'{"permissions":["tasks.read"],"boards":[{"id":"b1","name":"Other"}]}\\n200\' ;;',
            '*/api/boards) printf \'[{"id":"b1","name":"Other"}]\\n200\' ;;',
            "",
        }, "\n")
    )

    -- List the board and check the message names the assigned board
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board unavailable: Pomb lists no board named dotfiles for this token, which is "
            .. "assigned only to Other. If the board exists, add it to the token.\n"
    )
end)

testing.test("a missing board stays plain on a token that sees every board", function()
    for _, who in ipairs({ '{"scope":"work"}', '{"permissions":["tasks.read"],"boards":"all"}' }) do
        local root, home = sandbox()
        answering(
            root,
            table.concat({
                "*/api/v1/auth/whoami) printf '" .. who .. "\\n200' ;;",
                '*/api/boards) printf \'[{"id":"b1","name":"Other"}]\\n200\' ;;',
                "",
            }, "\n")
        )
        local out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 1)
        testing.eq(out, "Board unavailable: Pomb has no board named dotfiles.\n")
    end
end)

testing.test(
    "add --checks on a Pomb board without the checks field is refused before any write",
    function()
        -- Seed a board without the checks field
        local root, home = sandbox({ fields = "[]" })

        -- Add a card with --checks
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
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
            "dev test",
        })

        -- Check the add was refused before any write
        testing.eq(code, 2)
        testing.ok(out:find("no checks field", 1, true), out)
        testing.eq(requests(root):find("POST /", 1, true), nil)
    end
)

testing.test("note and note --edit with a commit id print no warning", function()
    -- Add a note that names a commit id
    local backend = with_comments()
    local result = cmd_board.run(
        "note",
        { "cccccccc", "checked", "at", "commit", "2af0e003", "with", "a", "green", "run" },
        backend
    )
    testing.eq(result.output, "noted cccccccc")
    testing.eq(result.warnings, nil)

    -- Edit that note to name another commit id
    result = cmd_board.run("note", {
        "cccccccc",
        "--edit",
        "bbbbbbbb",
        "checked",
        "at",
        "commit",
        "0ef0e008",
        "with",
        "a",
        "green",
        "run",
    }, backend)
    testing.eq(result.output, "edited cccccccc bbbbbbbb")
    testing.eq(result.warnings, nil)
end)

testing.test("add with a hex id in its Problem still warns", function()
    -- Add a card whose Problem holds a hex id
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--description",
        table.concat({
            "## Problem",
            "broke at 2af0e003",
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
    }, backend)

    -- Check the warning was reported and the write went through
    testing.eq(
        result.warnings,
        { "Card prose holds a hex id or hash: 2af0e003. The write still went through." }
    )
end)

testing.test("add and edit report prose warnings and still write", function()
    -- Add a card whose Problem holds a path
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--description",
        table.concat({
            "## Problem",
            "in src/a.lua",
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
    }, backend)
    testing.eq(
        result.warnings,
        { "Card prose holds a path: src/a.lua. The write still went through." }
    )

    -- Add a clean card and check it warns of nothing
    result = cmd_board.run(
        "add",
        { "X", "--description", V2, "--size", "1", "--done-when", "a" },
        backend
    )
    testing.eq(result.warnings, {})

    -- Edit a card whose Problem holds a path outside Change
    result = cmd_board.run("edit", {
        "cccccccc",
        table.concat({
            "## Change",
            "- a/b.lua",
            "## Problem",
            "x/y.sh",
            "## Out of scope",
            "n",
        }, "\n"),
    }, backend)
    testing.eq(
        result.warnings,
        { "Card prose holds a path: x/y.sh. The write still went through." }
    )
end)

testing.test("split_checklist takes the Done when items and leaves the rest", function()
    -- Split a description with a Done when section
    local items, rest = board.split_checklist(table.concat({
        "## Problem",
        "P",
        "",
        "",
        "## Done when",
        "* [X] one",
        "  - [ ] two",
        "",
        "## Out of scope",
        "N",
        "",
    }, "\n"))
    testing.eq(items, { { name = "one", done = true }, { name = "two", done = false } })
    testing.eq(
        rest,
        table.concat({
            "## Problem",
            "P",
            "",
            "",
            "## Out of scope",
            "N",
        }, "\n")
    )

    -- Split a description that holds only a Done when section
    items, rest = board.split_checklist(table.concat({ "## Done when", "- [ ] only", "" }, "\n"))
    testing.eq(#items, 1)
    testing.eq(rest, "")

    -- Check a checklist outside the Done when heading is left alone
    testing.eq(
        board.split_checklist(
            table.concat({ "## Problem", "- [ ] not under the heading", "" }, "\n")
        ),
        nil
    )
end)
