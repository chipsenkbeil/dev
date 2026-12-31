--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local LEAD_USER = board_support.LEAD_USER
local fake = board_support.fake
local sample = board_support.sample
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local BACKLOG_EXPORT = board_sandbox_support.BACKLOG_EXPORT

test("delete refuses a blank reason with no board call", function()
    -- Build a fake board
    local backend = fake(sample())

    -- Delete with a blank reason, which the spec parser accepts
    local result = board.run("delete", { "cccccccc", "--reason", " " }, backend)
    eq(result.code, 2)
    eq(result.message, "Needs a card and --reason TEXT.")

    -- Expect the board never called
    eq(backend.calls, {})
end)

test("delete with no reason or no card is a usage error before any token is read", function()
    for _, case in ipairs({
        {
            args = { "board", "delete", "11111111-a" },
            sentence = "The flag `--reason` is required.",
        },
        {
            args = { "board", "delete", "--reason", "x" },
            sentence = "The argument card is required.",
        },
    }) do
        -- Delete as the lead with one of the two missing
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(root, home, case.args, { agent = LEAD })

        -- Expect the parser sentence, then the usage line with both marked required
        eq(code, 2, out)
        eq(
            out,
            "dev board delete: "
                .. case.sentence
                .. "\nusage: dev board delete --reason NAME <card>\n"
        )

        -- Expect no token read and no request
        eq(read(root, "calls"), "")
        eq(requests(root), "")
    end
end)

test("delete notes the reason, then moves the card to the bin with the lead token", function()
    -- Delete a card with a reason as the lead
    local root, home = sandbox({ user = LEAD_USER })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "duplicate" },
        { agent = LEAD }
    )

    -- Expect the card moved to the bin
    eq(code, 0, out)
    eq(out, "moved 11111111 to the bin\n")

    -- Expect the note posted before the delete
    local calls = read(root, "calls")
    local sent = requests(root)
    local noted = sent:find("POST /", 1, true)
    local binned = sent:find("DELETE /", 1, true)
    ok(noted and binned and noted < binned, sent)
    ok(sent:find("/api/tasks/" .. ID_A .. "/comments", 1, true), sent)
    ok(sent:find("DELETE /api/tasks/" .. ID_A .. " ", 1, true), sent)

    -- Expect the lead token to be the only one read
    ok(calls:find("gpg read secrets/lead/token/pomb", 1, true), calls)
    eq(calls:find("gpg read secrets/worker", 1, true), nil)
    ok(sent:find("the lead deletes this card, reason: duplicate", 1, true), sent)
end)

test("delete-lead-role deletes a card for a DEV_AGENT whose role segment is lead", function()
    local root, home = sandbox({ user = LEAD_USER })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "duplicate" },
        { agent = "dotfiles/lead/82f0e002/1" }
    )
    eq(code, 0, out)
    eq(out, "moved 11111111 to the bin\n")
    ok(requests(root):find("DELETE /", 1, true), requests(root))
end)

test("delete-runner-role refuses a runner name, with no call and no token read", function()
    for _, name in ipairs({
        "dotfiles/implementer/82f0e002/1",
        "dotfiles/leader/82f0e002/1",
        "lead/implementer/82f0e002/1",
        "project-run/pombbin",
    }) do
        -- Delete a card under a runner name
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = name }
        )

        -- Expect a refusal that names the caller
        eq(code, 1, out)
        ok(out:find("Only the lead deletes a card", 1, true), out)
        ok(out:find(name, 1, true), out)

        -- Expect no call and no token read
        eq(read(root, "calls"), "")
        eq(requests(root), "")
    end
end)

test("a lead command refuses an empty or slashless name when stdin is no terminal", function()
    for _, name in ipairs({ "", "project-lead" }) do
        -- Delete a card under a name with no terminal behind it
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "x" },
            { agent = name, env = { FAKE_DEV = "1", FAKE_TTY = "0" } }
        )

        -- Expect a refusal with no call
        eq(code, 1, out)
        ok(out:find("Only the lead deletes a card", 1, true), out)
        ok(out:find("Ask the lead, with the card and the reason.", 1, true), out)
        for _, rule in ipairs({ "role segment", "slash", "terminal", "lead name" }) do
            eq(out:find(rule, 1, true), nil, out)
        end
        eq(read(root, "calls"), "")
        eq(requests(root), "")

        -- Delete an outcome under the same name
        root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
        out, code = dev(
            root,
            home,
            { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
            { agent = name, env = { FAKE_DEV = "1", FAKE_TTY = "0" } }
        )

        -- Expect the same refusal with no call
        eq(code, 1, out)
        ok(out:find("Only the lead deletes an outcome", 1, true), out)
        ok(out:find(`DEV_AGENT {name} is refused`, 1, true), out)
        ok(out:find("Ask the lead.", 1, true), out)
        for _, rule in ipairs({ "role segment", "slash", "terminal", "lead name" }) do
            eq(out:find(rule, 1, true), nil, out)
        end
        eq(read(root, "calls"), "")
        eq(requests(root), "")
    end
end)

test("a lead command accepts an empty name when stdin is a terminal", function()
    -- Delete a card under an empty name with a terminal behind it
    local root, home = sandbox({ user = LEAD_USER })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "duplicate" },
        { agent = "", env = { FAKE_DEV = "1", FAKE_TTY = "1" } }
    )

    -- Expect the card moved to the bin
    eq(code, 0, out)
    eq(out, "moved 11111111 to the bin\n")
end)

test("lead-name-helper counts a name with no slash or a lead role as the lead", function()
    eq(guards.is_lead("", true), true)
    eq(guards.is_lead("project-lead", true), true)
    eq(guards.is_lead("", false), false)
    eq(guards.is_lead("project-lead", false), false)
    eq(guards.is_lead("dotfiles/lead/82f0e002/1", false), true)
    eq(guards.is_lead("dotfiles/lead/82f0e002/1", true), true)
    eq(guards.is_lead("dotfiles/lead", false), true)
    eq(guards.is_lead("dotfiles/implementer/82f0e002/1"), false)
    eq(guards.is_lead("dotfiles/leader/82f0e002/1"), false)
    eq(guards.is_lead("lead/implementer/82f0e002/1"), false)
    eq(guards.is_lead("project-run/pombbin"), false)
end)

test("delete without a lead token or on a local board does nothing", function()
    -- Delete a card on a board with no lead token
    local root, home = sandbox()
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect a refusal with no call
    eq(code, 1, out)
    ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    eq(read(root, "calls"), "")
    eq(requests(root), "")

    -- Delete a card on a local board
    root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "scratch"',
            "",
        }, "\n"),
    })
    out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect a refusal that says there is no bin
    eq(code, 1, out)
    ok(out:find("keeps no recycle bin", 1, true), out)
end)

test("delete shows Pomb's permission_denied and card_locked as they come", function()
    -- Delete a card that Pomb refuses with permission_denied
    local root, home = sandbox({ user = LEAD_USER })
    assert(
        fs.write(
            root .. "/delete_body",
            '{"code":"permission_denied","permission":"tasks.bin","message":"m","board_id":null}'
        )
    )
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect the refusal to name the permission
    eq(code, 1, out)
    ok(out:find("tasks.bin", 1, true), out)

    -- Delete a card that Pomb locks
    root, home = sandbox({ user = LEAD_USER })
    assert(fs.write(root .. "/locked", ""))
    out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect the refusal to say the card is locked and no delete sent
    eq(code, 1, out)
    ok(out:find("Pomb locked this card: locked", 1, true), out)
    eq(requests(root):find("DELETE /", 1, true), nil)
end)

local RESTORED_TEXT = "restored 11111111 to Ready. The links the delete dropped stay dropped."
    .. " Add them again with `dev board link`."

test("restore brings a binned card back and says its links stay dropped", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore it by prefix
    local result = board.run("restore", { "11111111" }, backend)

    -- Expect the card restored with the notice about its links
    eq(result.output, RESTORED_TEXT)
    eq(backend.calls, { { "binned" }, { "restore", ID_A } })
end)

test("restore refuses a card that is not in the bin", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore a card that is not there
    local result = board.run("restore", { "cccccccc" }, backend)

    -- Expect a refusal after only reading the bin
    eq(result.code, 1)
    eq(result.message, "No card in the bin starts with cccccccc.")
    eq(backend.calls, { { "binned" } })
end)

test("restore needs one card and a backend with a bin", function()
    -- Build a fake board with a bin
    local backend = fake(sample())

    -- Restore with no card or two cards
    eq(board.run("restore", {}, backend).code, 2)
    eq(board.run("restore", { "11111111", "x" }, backend).code, 2)

    -- Restore on a board whose backend has no bin
    backend.restore = nil
    local result = board.run("restore", { "11111111" }, backend)
    eq(result.code, 1)
    ok(result.message:find("keeps no recycle bin", 1, true), result.message)
end)

test("restore reads the bin and posts the restore with the ordinary token", function()
    -- Serve a binned card and a restore reply
    local root, home = sandbox()
    assert(
        fs.write(
            root .. "/bin.json",
            '{"retention_days":30,"permanent_delete":false,"tasks":[{"id":"'
                .. ID_A
                .. '","name":"Gone","location":"Review","restores_to":"Ready"}]}'
        )
    )
    assert(
        fs.write(
            root .. "/restore.json",
            '{"id":"' .. ID_A .. '","column_id":"col-ready","column_name":"Ready"}'
        )
    )

    -- Restore the card from the command line
    local out, code = dev(root, home, { "board", "restore", "11111111-a" })

    -- Expect the card restored with the notice about its links
    eq(code, 0, out)
    eq(out, RESTORED_TEXT .. "\n")

    -- Expect the bin read and the restore posted with the ordinary token
    local sent = requests(root)
    ok(sent:find("/api/boards/board-1/bin", 1, true), sent)
    ok(sent:find("POST /", 1, true), sent)
    ok(sent:find("/api/bin/" .. ID_A .. "/restore", 1, true), sent)
    ok(read(root, "calls"):find("gpg read secrets/worker/token/pomb", 1, true))
end)

test("restore on a local board says it has no bin", function()
    -- Open a local board
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "scratch"',
            "",
        }, "\n"),
    })

    -- Restore a card from it
    local out, code = dev(root, home, { "board", "restore", "11111111-a" })

    -- Expect a refusal that says there is no bin
    eq(code, 1, out)
    ok(out:find("keeps no recycle bin", 1, true), out)
end)
