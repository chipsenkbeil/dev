--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local PROGRESS_COLUMN = board_support.PROGRESS_COLUMN
local READY_COLUMN = board_support.READY_COLUMN
local BACKLOG_COLUMN = board_support.BACKLOG_COLUMN
local ICEBOX_COLUMN = board_support.ICEBOX_COLUMN
local PROGRESS_NAME = board_support.PROGRESS_NAME
local fake = board_support.fake
local sample = board_support.sample
local colored = board_support.colored
local as_agent = board_support.as_agent
local PLANNER = board_support.PLANNER
local DETAIL = board_sandbox_support.DETAIL
local export_with_first_card = board_sandbox_support.export_with_first_card
local PLANNED_TEXT = board_sandbox_support.PLANNED_TEXT
local READY_FIELDS = board_sandbox_support.READY_FIELDS
local SUBTASKS = board_sandbox_support.SUBTASKS
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local WORKING_EXPORT = board_sandbox_support.WORKING_EXPORT
local TASK = board_sandbox_support.TASK
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local EPIC_TASK = board_sandbox_support.EPIC_TASK
local heartbeats = board_sandbox_support.heartbeats
local wait_until = board_sandbox_support.wait_until
local state_file = board_sandbox_support.state_file
local loop_pid = board_sandbox_support.loop_pid
local loop_gone = board_sandbox_support.loop_gone
local settle = board_sandbox_support.settle

testing.test("take names --from when another agent holds the card", function()
    -- Make another agent hold the card
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "dotfiles/other",
        lease_expires_at = "2999-01-01T00:00:00Z",
    })
    local root, home = sandbox({ export = export })
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the refusal names the holder and --from
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
    testing.ok(
        out:find("To take it over, run dev board take 11111111 --from dotfiles/other.", 1, true),
        out
    )
end)

testing.test("take refuses an epic with an open child and grabs nothing", function()
    -- Seed an epic with an open child
    local export = PLANNED_EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1) })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("cannot be taken. 2 of 3 children are open.", 1, true), out)
    testing.eq(requests(root):find("/owner body=", 1, true), nil)
end)

testing.test("a retake renews its fence and grabs again when Pomb answers stale_fence", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Stop the renew loop
    local pid = loop_pid(home)
    dev_os.run({ "kill", pid })
    testing.ok(loop_gone(pid))

    -- Make the renew answer stale_fence and take the card again
    assert(fs.write(root .. "/hb_status", "409"))
    local before = #requests(root)
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)

    -- Check the renew was tried and then the grab was sent again
    local calls = requests(root):sub(before)
    local renewed = calls:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true)
    testing.ok(renewed, calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", renewed, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a retake against another live owner shows the owner held message", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Make the renew conflict and another live owner hold the card
    assert(fs.write(root .. "/hb_status", "409"))
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card again
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the owner held message is shown
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
end)

testing.test("release without a taken claim is a plain error", function()
    -- Set up a board with no claim
    local root, home = sandbox()

    -- Release the card
    local out, code = dev(root, home, { "board", "release", "11111111-a" })

    -- Check the release was refused and sent nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("No claim was taken", 1, true), out)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)
end)

testing.test("release refuses a card a person owns", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Give the card to a person
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Release the card and check the refusal names the member
    local out, code = dev(root, home, { "board", "release", "11111111-a" })
    testing.eq(code, 1, out)
    testing.ok(out:find("The card is held by member 7.", 1, true), out)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)

    -- Give the card back and release it
    assert(fs.write(root .. "/task.json", TASK))
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("move out of progress stops the loop and sends the fence", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Move the card to Review
    local pid = loop_pid(home)
    assert(fs.write(root .. "/export.json", WORKING_EXPORT))
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(code, 0)
    testing.eq(out, "moved 11111111 to Review\n")

    -- Check the move carried the fence and released the claim
    local moved = block_with(requests(root), "/move")
    testing.ok(moved:find("If-Owner-Fence: 7", 1, true), moved)
    testing.ok(
        requests(root):find("/api/tasks/" .. ID_A .. "/owner/release", 1, true),
        requests(root)
    )

    -- Check the state file is gone and the loop stopped renewing
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
    local after = settle(root)
    testing.eq(heartbeats(root), after)
end)

testing.test("take of a Backlog card with no checks row is refused", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take lets a planner take an unplanned Backlog card", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })
    local agent = { agent = PLANNER }

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take still refuses an unplanned card for a runner", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })
    local implementer = "dotfiles/implementer/abc"

    -- Take the card as an implementer
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = implementer })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take lets a planner take an unplanned Backlog card but not a Ready one", function()
    -- Seed a Ready card with no checks row
    local export = export_with_first_card({
        column_id = READY_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = PLANNER })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take refuses a Backlog card with an outcome that names no check", function()
    -- Seed a Backlog card whose outcomes name no deciding check
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = '[{"id":"sub-a","name":"a","done":false},'
            .. '{"id":"sub-b","name":"b","done":false},'
            .. '{"id":"sub-c","name":"c","done":false}]',
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("names no deciding check", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take refuses a card with an open blocker and names it", function()
    -- Seed an open blocker on the card
    local backend = fake(sample())
    backend.blockers = { [ID_A] = "bbbbbbbb" }

    -- Take the card and check the blocker is named
    local result = cmd_board.run("take", { "11111111-a", "--as", "dotfiles/implementer" }, backend)
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Fail the blocker lookup and check Pomb's error is shown
    backend.blocked_error = "pomb is down"
    result = cmd_board.run("take", { "11111111-a", "--as", "dotfiles/implementer" }, backend)
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("Pomb is down", 1, true), result.message)
end)

testing.test("take lets a planner take a blocked card", function()
    -- Seed a blocked Backlog card
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]'
    local root, home = sandbox({ export = export, links = links })
    local agent = { agent = PLANNER }

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take refuses a red Backlog card", function()
    -- Seed a red Backlog card
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        color_id = "red-id",
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("is red, more than 3 Pomodori", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of an Icebox card is refused for a runner and allowed for a planner", function()
    -- Seed an unsized Icebox card
    local export = export_with_first_card({
        column_id = ICEBOX_COLUMN,
        color_id = false,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
    })
    local root, home = sandbox({ export = export })
    local implementer = { agent = "dotfiles/implementer/abc" }

    -- Refuse the take for a runner because the card has no size
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, implementer)
    testing.eq(code, 1, out)
    testing.ok(out:find("has no size. It cannot enter Ready.", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)

    -- Refuse the take for a runner when the card is red
    root, home = sandbox({
        export = export_with_first_card({
            column_id = ICEBOX_COLUMN,
            color_id = "red-id",
            description = PLANNED_TEXT,
            subtasks = SUBTASKS,
        }),
    })
    out, code = dev(root, home, { "board", "take", "11111111-a" }, implementer)
    testing.eq(code, 1, out)
    testing.ok(out:find("is red, more than 3 Pomodori", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)

    -- Allow the take for a planner
    root, home = sandbox({ export = export })
    out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = PLANNER })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
    dev(root, home, { "board", "release", "11111111-a" }, { agent = PLANNER })
end)

testing.test("take of an epic with children skips the outcome and checks requirements", function()
    -- Seed an epic with children and no outcomes
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = "[]",
        fields = "{}",
    })
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3) })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take of a childless epic with no outcomes is refused", function()
    -- Seed an epic with no children and no outcomes
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = "[]",
        fields = "{}",
    })
    local task = EPIC_TASK:format(0):gsub('"children_total":3', '"children_total":0', 1)
    local root, home = sandbox({ export = export, task = task })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("Done when outcomes for an epic", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of a Ready card with no checks row is refused", function()
    -- Seed a Ready card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.READY),
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of a card in Review is not held to the Ready requirements", function()
    -- Seed a Review card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.REVIEW),
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take went through
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
end)

testing.test("move to In Progress takes a card from Review past an open blocker", function()
    -- Seed a blocked Review card
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.REVIEW),
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]'
    local root, home = sandbox({ export = export, links = links })

    -- Move the card into progress
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    testing.eq(code, 0, out)
    testing.ok(not out:find("blocked by open card", 1, true), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

local RELEASE_DETAIL = DETAIL:gsub(
    '{"id":"col%-done"',
    '{"id":"col-verify","name":"Verify"},{"id":"col-release","name":"Release"},{"id":"col-done"'
)

local function blocker_sandbox(blocker_column)
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = "yellow-id",
            description = PLANNED_TEXT,
            subtasks = SUBTASKS,
            fields = READY_FIELDS,
        })
        .. ","
        .. support.pomb_export_task({
            id = ID_B,
            name = "Second",
            column_id = support.column_id(blocker_column),
            position = 2,
            color_id = false,
        })
        .. "]}"
    return sandbox({
        export = export,
        detail = RELEASE_DETAIL,
        links = '[{"kind":"blocked_by","target_id":"' .. ID_B .. '"}]',
    })
end

testing.test("a blocker in Release does not hold a card", function()
    -- Seed a card blocked by a card in Release
    local root, home = blocker_sandbox(support.Column.RELEASE)

    -- Ask for the next card and check it is offered
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^11111111", 1), out)

    -- Take the card and check the take went through
    out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a blocker in Verify or Ready still holds a card", function()
    for _, column in ipairs({ support.Column.VERIFY, support.Column.READY }) do
        -- Seed a card blocked by a card in this column
        local root, home = blocker_sandbox(column)

        -- Ask for the next card and check none is offered
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.eq(out, "No ready cards.\n")

        -- Take the card and check the blocker is named
        out, code = dev(root, home, { "board", "take", "11111111-a" })
        testing.eq(code, 1, out)
        testing.ok(out:find("blocked by open card", 1, true), out)
    end
end)

testing.test("take of a card in Verify is not held to the Ready requirements", function()
    -- Seed a Verify card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.VERIFY),
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take went through
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
end)

testing.test("move into progress refuses a card with no checks row as Ready does", function()
    -- Seed a card with no checks row
    local card = colored("green")
    card.checks = {}
    card.outcomes = {
        { id = "s1", name = "a " .. board.JUDGEMENT, done = false },
        { id = "s2", name = "b " .. board.JUDGEMENT, done = false },
        { id = "s3", name = "c " .. board.JUDGEMENT, done = false },
    }

    -- Move toward Ready and keep the refusal
    local toward_ready = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    testing.eq(toward_ready.code, 1)

    -- Move into progress and check the same refusal
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, toward_ready.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move into progress refuses a Backlog card as Ready does", function()
    for _, origin in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
    }) do
        -- Seed a card whose outcome names no deciding check
        local card = colored("green")
        card.column = origin
        card.outcomes[1].name = "an outcome that names no deciding check"

        -- Move toward Ready and keep the refusal
        local toward_ready =
            cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
        testing.eq(toward_ready.code, 1)
        testing.ok(
            toward_ready.message:find("names no deciding check", 1, true),
            toward_ready.message
        )

        -- Move into progress and check the same refusal
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        testing.eq(result.code, 1)
        testing.eq(result.message, toward_ready.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("move into progress does not release the claim", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Move the card into progress and check the claim was kept
    dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    testing.eq(requests(root):find("/owner/release", 1, true), nil)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take prints the card with every comment in full after the claim", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111, fence 7"), out)

    -- Check the card and its comments are printed in full
    testing.ok(out:find("\n\n11111111  In Progress  1 Pomodoro  docs  First\n", 1, true), out)
    testing.ok(out:find("first\n", 1, true) and out:find("line", 1, true), out)
    testing.ok(out:find("mine? no", 1, true), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test(
    "a move into progress that takes the claim prints the card and its comments",
    function()
        -- Seed a planned card
        local root, home = sandbox({ export = PLANNED_EXPORT })

        -- Move the card into progress and check it prints the card and its comments
        local out, code =
            dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
        testing.eq(code, 0, out)
        testing.ok(out:find("^moved 11111111 to In Progress\n\n11111111  In Progress  "), out)
        testing.ok(out:find("mine? no", 1, true), out)

        -- Move it again and check it prints only the move
        out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to In Progress\n")

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("move into progress posts the claim then the move to In Progress", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 0, out)
    testing.ok(out:find("^moved 11111111 to " .. PROGRESS_NAME .. "\n"), out)

    -- Check the claim was posted before the move
    local calls = requests(root)
    local claim = calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true)
    local moved = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    testing.ok(claim and moved and claim < moved, calls)

    -- Check the move named the column and carried the fence
    local move_line = block_with(calls, "/move")
    testing.ok(move_line:find('"column_id":"' .. PROGRESS_COLUMN .. '"', 1, true), move_line)
    testing.ok(move_line:find("If-Owner-Fence: 7", 1, true), move_line)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take keeps the claim and warns when the card cannot be read after it", function()
    -- Make the card unreadable once the grab is sent
    local root, home = sandbox({ export = PLANNED_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path == "*/api/tasks/" .. ID_A
                        or route.path == "/api/tasks/11111111-a"
                end,
            },
            {
                prepend = {
                    { path = "*/api/tasks/" .. ID_A, status = 0 },
                    { path = "/api/tasks/11111111-a", status = 0 },
                },
            },
        },
    })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the claim was kept and the unreadable card was warned about
    testing.eq(code, 0, out)
    testing.ok(out:find("took 11111111, fence 7", 1, true), out)
    testing.ok(out:find("Took card 11111111, but ", 1, true), out)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take names the claimant from --as, then DEV_AGENT, else dev@host", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Take the card under --as and check the name sent
    local out, code = dev(root, home, { "board", "take", "11111111-a", "--as", "project-alt/x" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"name":"project-alt/x"', 1, true), requests(root))
    dev(root, home, { "board", "release", "11111111-a" })

    -- Take the card under DEV_AGENT and check the name sent
    out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "dotfiles/env" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"name":"dotfiles/env"', 1, true), requests(root))
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take refuses a name that is not one word of the allowed characters", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Refuse each bad --as name
    for _, name in ipairs({ "two words", "semi;colon", "a:b" }) do
        local out, code = dev(root, home, { "board", "take", "11111111-a", "--as", name })
        testing.eq(code, 2, out)
    end
    testing.eq(cmd_board.run("take", { "11111111-a", "--as", "" }, fake(sample())).code, 2)

    -- Refuse a bad DEV_AGENT name and check nothing was claimed
    local _, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "bad name" })
    testing.eq(code, 2)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("DEV_AGENT shape accepts repo/role and repo/role/card", function()
    for _, name in ipairs({ "dotfiles/lead", "example/runner/39f0e015", "a.b_c/d-e/1" }) do
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = name })
        testing.eq(code, 0, out)
        testing.ok(requests(root):find('"name":"' .. name .. '"', 1, true), requests(root))
        dev(root, home, { "board", "release", "11111111-a" })
    end
end)

testing.test(
    "DEV_AGENT shape refuses one part, four parts, a space and an empty segment",
    function()
        local names =
            { "lander", "dotfiles/implementer/38f0e013/1", "a b/c", "a//b", "/a", "a/b/", "a/b c" }
        for _, name in ipairs(names) do
            local root, home = sandbox({ export = PLANNED_EXPORT })
            local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = name })
            testing.eq(code, 2, out)
            if not name:find(" ", 1, true) then
                testing.ok(
                    out:find(
                        "An agent name is <repo>/<role>[/<card>], got " .. name .. ".",
                        1,
                        true
                    ),
                    out
                )
            end
            testing.eq(requests(root):find("/owner", 1, true), nil)
            out, code = dev(root, home, { "board", "take", "11111111-a", "--as", name })
            testing.eq(code, 2, out)
        end
    end
)

testing.test("DEV_AGENT shape refuses move into progress of an unclaimed card", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "builder" }
    )
    testing.eq(code, 2, out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("an old-shape claimant still moves and lands its claimed card", function()
    local old = "dotfiles/implementer/95f0e009/1"
    local card = colored("green")
    card.column = support.COLUMN_NAME.READY
    card.claimant = old
    local backend = fake({ card })
    as_agent(old, function()
        local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
        testing.eq(result.code, nil, result.message)
        testing.eq(result.output, "moved cccccccc to Backlog")
    end)
end)

testing.test(
    "move into progress takes the claim of an unclaimed card under the agent name",
    function()
        -- Seed a planned card
        local root, home = sandbox({ export = PLANNED_EXPORT })

        -- Move the card into progress
        local out, code = dev(
            root,
            home,
            { "board", "move", "11111111-a", support.Column.PROGRESS },
            { agent = "r/one" }
        )
        testing.eq(code, 0, out)

        -- Check the claim named the agent and kept its fence
        local calls = requests(root)
        testing.ok(calls:find('"name":"r/one"', 1, true), calls)
        testing.ok(calls:find("If-Owner-Fence: 7", 1, true), calls)
        testing.eq(fs.exists(state_file(home)), true)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("an epic whose children are done is claimed like any card", function()
    -- Seed an epic whose children are done
    local root, home = sandbox({
        export = PLANNED_EXPORT,
        task = EPIC_TASK:format(3),
    })

    -- Move the epic into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 0, out)

    -- Check the epic was claimed with its fence
    local calls = requests(root)
    testing.ok(calls:find("/owner", 1, true), calls)
    testing.ok(calls:find("If-Owner-Fence: 7", 1, true), calls)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)
