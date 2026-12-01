--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local BACKLOG_COLUMN = board_support.BACKLOG_COLUMN
local LIVE_LEASE = board_support.LIVE_LEASE
local LEAD_USER = board_support.LEAD_USER
local DETAIL = board_sandbox_support.DETAIL
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local queue_file = board_sandbox_support.queue_file
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local export_with_subtasks_card = board_sandbox_support.export_with_subtasks_card
local SUBTASKS_EXPORT = board_sandbox_support.SUBTASKS_EXPORT
local BACKLOG_EXPORT = board_sandbox_support.BACKLOG_EXPORT
local WORK_SECRET = board_sandbox_support.WORK_SECRET
local LEAD_SECRET = board_sandbox_support.LEAD_SECRET
local two_tokens = board_sandbox_support.two_tokens
local epic_sandbox = board_sandbox_support.epic_sandbox

testing.test("a claimed card's tick needs a name other than the claimant's", function()
    -- Give a card a live claim
    local claimed =
        export_with_subtasks_card({ holder = "project-run/a", lease_expires_at = LIVE_LEASE })
    local root, home = sandbox({ export = claimed })

    -- Refuse a tick that names no ticker
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "" }
    )
    testing.eq(code, 2, out)
    testing.ok(out:find("needs the ticker's name", 1, true), out)

    -- Refuse a tick by the claimant
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/a" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)
    testing.eq(requests(root):find('body={"done":true}', 1, true), nil)

    -- Allow an untick without a name
    out, code = dev(root, home, { "board", "outcome", "11111111", "--untick", "2" })
    testing.eq(out, "outcome 11111111 2 unticked\n", out)
    testing.ok(requests(root):find('body={"done":false}', 1, true), out)

    -- Allow a tick by another name
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/b" }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 1 ticked by project-run/b\n", out)
    testing.ok(requests(root):find('body={"done":true}', 1, true), out)
end)

testing.test("the claimant named by DEV_AGENT cannot delete or reword its outcome", function()
    -- Give a Backlog card a live claim
    local claimed = export_with_subtasks_card({
        column_id = BACKLOG_COLUMN,
        holder = "project-run/a",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = claimed, user = LEAD_USER })
    local own = { agent = "project-run/a" }

    -- Refuse a lead's delete that passes the claimant's name
    local out, code = dev(root, home, {
        "board",
        "outcome",
        "11111111",
        "--delete",
        "1",
        "--reason",
        "x",
        "--as",
        "project-run/a",
    }, { agent = LEAD })
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)

    -- Refuse the claimant's own reword and expect no write
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--rename", "1", "New", "--reason", "r" },
        own
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)
    testing.eq(requests(root):find("DELETE /", 1, true), nil)
    testing.eq(requests(root):find("PATCH /", 1, true), nil)

    -- Allow the lead's delete under its own name
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 2 deleted\n")
    local calls = requests(root)
    testing.ok(calls:find("DELETE /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-b", 1, true), calls)
    testing.ok(calls:find("Deleted outcome 2: B works Reason: never possible", 1, true), calls)
end)

testing.test(
    "a refused outcome delete prints Pomb's reason, writes no note and is not queued",
    function()
        local cases = {
            {
                body = '{"code":"permission_denied","permission":"subtasks.delete","message":"denied"}',
                want = "needs subtasks.delete, which only the lead token holds",
            },
            {
                body = '{"code":"permission_denied","permission":"subtasks.delete","board_id":"board-9","message":"denied"}',
                want = "Set [board.pomb] lead_token",
            },
            {
                body = '{"code":"permission_denied","permission":"subtasks.edit","message":"denied"}',
                want = "lacks the subtasks.edit permission",
            },
            {
                body = '{"code":"card_locked","message":"this task carries a locking label, so only the owner can change it"}',
                want = "Pomb locked this card: this task carries a locking label",
            },
        }
        for _, case in ipairs(cases) do
            local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
            override(root, { { path = "*/subtasks/*", status = 403, body = case.body } })
            local out, code = dev(
                root,
                home,
                { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
                { agent = LEAD }
            )
            testing.eq(code, 1, out)
            testing.ok(out:find(case.want, 1, true), out)
            testing.eq(requests(root):find("POST /", 1, true), nil)
            testing.eq(fs.exists(queue_file(home)), false)
        end
    end
)

local ISSUED_SECRET = "pomb_ISSUEDtoken0123456789"

testing.test("outcome delete on a pomb board sends the DELETE with the lead token", function()
    -- Give the board a work token and a lead token
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    two_tokens(root)

    -- Delete an outcome as the lead with an issued token in the environment
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD, env = { DEV_BOARD_TOKEN = ISSUED_SECRET } }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 2 deleted\n")

    -- Expect the DELETE to carry the lead token alone
    local sent = block_with(requests(root), "DELETE ") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the DELETE did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
    testing.eq(sent:find(ISSUED_SECRET, 1, true), nil)
end)

testing.test("board init under DEV_BOARD_TOKEN sends the lead token, not the issued one", function()
    local root, home = sandbox({ user = LEAD_USER })
    two_tokens(root)
    dev(
        root,
        home,
        { "board", "init" },
        { agent = LEAD, env = { DEV_BOARD_TOKEN = ISSUED_SECRET } }
    )
    local sent = requests(root)
    testing.ok(sent:find("Bearer " .. LEAD_SECRET, 1, true), "init did not send the lead token")
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
    testing.eq(sent:find(ISSUED_SECRET, 1, true), nil)
end)

testing.test("outcome delete with no lead token exits 1 naming subtasks.delete", function()
    local root, home = sandbox({ export = BACKLOG_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    testing.ok(out:find("subtasks.delete", 1, true), out)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("a 403 on outcome delete names subtasks.delete and the lead token", function()
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    override(root, {
        {
            path = "*/subtasks/*",
            status = 403,
            body = '{"code":"permission_denied","permission":"subtasks.delete","board_id":"board-1","message":"denied"}',
        },
    })
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("subtasks.delete", 1, true), out)
    testing.ok(out:find("lead token", 1, true), out)
    testing.eq(requests(root):find("POST /", 1, true), nil)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test(
    "outcome delete refuses a non-lead name before any request and a locked column before the DELETE",
    function()
        -- Lock the outcomes of the Ready column
        local locked = DETAIL:gsub('"name":"Ready"', '"name":"Ready","outcomes_locked":true')
        local root, home = sandbox({ export = SUBTASKS_EXPORT, user = LEAD_USER, detail = locked })

        -- Refuse a delete by a name that is not a lead before any request
        local out, code = dev(
            root,
            home,
            { "board", "outcome", "11111111", "--delete", "1", "--reason", "x" },
            { agent = "dotfiles/implementer/82f0e002/1" }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead deletes an outcome", 1, true), out)
        testing.eq(read(root, "calls"), "")
        testing.eq(requests(root), "")

        -- Refuse the lead's delete in the locked column before the DELETE
        out, code = dev(
            root,
            home,
            { "board", "outcome", "11111111", "--delete", "1", "--reason", "x" },
            { agent = LEAD }
        )
        testing.eq(code, 1, out)
        testing.eq(requests(root):find("DELETE /", 1, true), nil)
    end
)

testing.test("the lead closes an epic with the lead token", function()
    local root, home = epic_sandbox(2, true)
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Done\n")
    local sent = block_with(requests(root), "/move") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the move did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
end)
