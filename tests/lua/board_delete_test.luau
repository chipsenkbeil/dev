--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local cmd_board = require("@dev/cmd/board")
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

testing.test("delete needs a card and a reason", function()
    -- Build a fake board
    local backend = fake(sample())

    -- Delete with a card or a reason missing
    for _, args in ipairs({
        {},
        { "cccccccc" },
        { "cccccccc", "--reason", " " },
        { "--reason", "x" },
    }) do
        local result = cmd_board.run("delete", args, backend)
        testing.eq(result.code, 2)
        testing.eq(result.message, "Needs a card and --reason TEXT.")
    end

    -- Expect the board never called
    testing.eq(backend.calls, {})
end)

testing.test(
    "delete notes the reason, then moves the card to the bin with the lead token",
    function()
        -- Delete a card with a reason as the lead
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = LEAD }
        )

        -- Expect the card moved to the bin
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to the bin\n")

        -- Expect the note posted before the delete
        local calls = read(root, "calls")
        local sent = requests(root)
        local noted = sent:find("POST /", 1, true)
        local binned = sent:find("DELETE /", 1, true)
        testing.ok(noted and binned and noted < binned, sent)
        testing.ok(sent:find("/api/tasks/" .. ID_A .. "/comments", 1, true), sent)
        testing.ok(sent:find("DELETE /api/tasks/" .. ID_A .. " ", 1, true), sent)

        -- Expect the lead token to be the only one read
        testing.ok(calls:find("pass show secrets/lead/token/pomb", 1, true), calls)
        testing.eq(calls:find("pass show secrets/worker", 1, true), nil)
        testing.ok(sent:find("the lead deletes this card, reason: duplicate", 1, true), sent)
    end
)

testing.test(
    "delete-lead-role deletes a card for a DEV_AGENT whose role segment is lead",
    function()
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = "dotfiles/lead/82f0e002/1" }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to the bin\n")
        testing.ok(requests(root):find("DELETE /", 1, true), requests(root))
    end
)

testing.test("delete-runner-role refuses a runner name, with no call and no token read", function()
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
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead deletes a card", 1, true), out)
        testing.ok(out:find(name, 1, true), out)

        -- Expect no call and no token read
        testing.eq(read(root, "calls"), "")
        testing.eq(requests(root), "")
    end
end)

testing.test(
    "a lead command refuses an empty or slashless name when stdin is no terminal",
    function()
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
            testing.eq(code, 1, out)
            testing.ok(out:find("Only the lead deletes a card", 1, true), out)
            testing.ok(out:find("only at a terminal", 1, true), out)
            testing.eq(read(root, "calls"), "")
            testing.eq(requests(root), "")

            -- Delete an outcome under the same name
            root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
            out, code = dev(
                root,
                home,
                { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
                { agent = name, env = { FAKE_DEV = "1", FAKE_TTY = "0" } }
            )

            -- Expect the same refusal with no call
            testing.eq(code, 1, out)
            testing.ok(out:find("Only the lead deletes an outcome", 1, true), out)
            testing.eq(read(root, "calls"), "")
            testing.eq(requests(root), "")
        end
    end
)

testing.test("a lead command accepts an empty name when stdin is a terminal", function()
    -- Delete a card under an empty name with a terminal behind it
    local root, home = sandbox({ user = LEAD_USER })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "duplicate" },
        { agent = "", env = { FAKE_DEV = "1", FAKE_TTY = "1" } }
    )

    -- Expect the card moved to the bin
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to the bin\n")
end)

testing.test("lead-name-helper counts a name with no slash or a lead role as the lead", function()
    testing.eq(guards.is_lead("", true), true)
    testing.eq(guards.is_lead("project-lead", true), true)
    testing.eq(guards.is_lead("", false), false)
    testing.eq(guards.is_lead("project-lead", false), false)
    testing.eq(guards.is_lead("dotfiles/lead/82f0e002/1", false), true)
    testing.eq(guards.is_lead("dotfiles/lead/82f0e002/1", true), true)
    testing.eq(guards.is_lead("dotfiles/lead", false), true)
    testing.eq(guards.is_lead("dotfiles/implementer/82f0e002/1"), false)
    testing.eq(guards.is_lead("dotfiles/leader/82f0e002/1"), false)
    testing.eq(guards.is_lead("lead/implementer/82f0e002/1"), false)
    testing.eq(guards.is_lead("project-run/pombbin"), false)
end)

testing.test("delete without a lead token or on a local board does nothing", function()
    -- Delete a card on a board with no lead token
    local root, home = sandbox()
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect a refusal with no call
    testing.eq(code, 1, out)
    testing.ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")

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
    testing.eq(code, 1, out)
    testing.ok(out:find("keeps no recycle bin", 1, true), out)
end)

testing.test("delete shows Pomb's permission_denied and card_locked as they come", function()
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
    testing.eq(code, 1, out)
    testing.ok(out:find("tasks.bin", 1, true), out)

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
    testing.eq(code, 1, out)
    testing.ok(out:find("Pomb locked this card: locked", 1, true), out)
    testing.eq(requests(root):find("DELETE /", 1, true), nil)
end)

local RESTORED_TEXT = "restored 11111111 to Ready. The links the delete dropped stay dropped."
    .. " Add them again with `dev board link`."

testing.test("restore brings a binned card back and says its links stay dropped", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore it by prefix
    local result = cmd_board.run("restore", { "11111111" }, backend)

    -- Expect the card restored with the notice about its links
    testing.eq(result.output, RESTORED_TEXT)
    testing.eq(backend.calls, { { "binned" }, { "restore", ID_A } })
end)

testing.test("restore refuses a card that is not in the bin", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore a card that is not there
    local result = cmd_board.run("restore", { "cccccccc" }, backend)

    -- Expect a refusal after only reading the bin
    testing.eq(result.code, 1)
    testing.eq(result.message, "No card in the bin starts with cccccccc.")
    testing.eq(backend.calls, { { "binned" } })
end)

testing.test("restore needs one card and a backend with a bin", function()
    -- Build a fake board with a bin
    local backend = fake(sample())

    -- Restore with no card or two cards
    testing.eq(cmd_board.run("restore", {}, backend).code, 2)
    testing.eq(cmd_board.run("restore", { "11111111", "x" }, backend).code, 2)

    -- Restore on a board whose backend has no bin
    backend.restore = nil
    local result = cmd_board.run("restore", { "11111111" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("keeps no recycle bin", 1, true), result.message)
end)

testing.test("restore reads the bin and posts the restore with the ordinary token", function()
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
    testing.eq(code, 0, out)
    testing.eq(out, RESTORED_TEXT .. "\n")

    -- Expect the bin read and the restore posted with the ordinary token
    local sent = requests(root)
    testing.ok(sent:find("/api/boards/board-1/bin", 1, true), sent)
    testing.ok(sent:find("POST /", 1, true), sent)
    testing.ok(sent:find("/api/bin/" .. ID_A .. "/restore", 1, true), sent)
    testing.ok(read(root, "calls"):find("pass show secrets/worker/token/pomb", 1, true))
end)

testing.test("restore on a local board says it has no bin", function()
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
    testing.eq(code, 1, out)
    testing.ok(out:find("keeps no recycle bin", 1, true), out)
end)
