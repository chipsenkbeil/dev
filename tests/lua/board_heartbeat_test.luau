--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local ID_A = board_support.ID_A
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local heartbeats = board_sandbox_support.heartbeats
local wait_until = board_sandbox_support.wait_until
local state_file = board_sandbox_support.state_file
local loop_pid = board_sandbox_support.loop_pid
local loop_gone = board_sandbox_support.loop_gone
local settle = board_sandbox_support.settle

testing.test(
    "take grabs the owner with the agent name and renews the lease while the loop runs",
    function()
        -- Claim the card
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, { "board", "take", "11111111-a" })
        testing.eq(code, 0)
        testing.ok(
            out:find("took 11111111, fence 7, renewing every 5m for up to 50m", 1, true),
            out
        )

        -- Check the grab carried the agent name and the lease
        local calls = requests(root)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner", 1, true), calls)
        testing.ok(calls:find('"ttl_seconds":900', 1, true), calls)
        testing.ok(calls:find('"name":"dotfiles/one"', 1, true), calls)

        -- Wait for the loop to renew the lease
        testing.ok(wait_until(function()
            return heartbeats(root) >= 3
        end))

        -- Check the renew carried the fence, the name and the lease
        local renewed = block_with(requests(root), "/owner/renew")
        testing.ok(renewed:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true), renewed)
        testing.ok(renewed:find("If-Owner-Fence: 7", 1, true), renewed)
        testing.ok(renewed:find('"name":"dotfiles/one"', 1, true), renewed)
        testing.ok(renewed:find('"ttl_seconds":900', 1, true), renewed)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("take under DEV_AGENT sends the role part of the name with the grab", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Claim the card as a runner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a" },
        { agent = "pomb/runner/abc" }
    )
    testing.eq(code, 0, out)

    -- Check the grab carried the name and the role
    local calls = requests(root)
    testing.ok(calls:find('"name":"pomb/runner/abc"', 1, true), calls)
    testing.ok(calls:find('"role":"runner"', 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "pomb/runner/abc" })
end)

testing.test("a claim renew sends the role part of the name under DEV_AGENT", function()
    -- Claim the card as a runner
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local agent = { agent = "pomb/runner/abc" }
    dev(root, home, { "board", "take", "11111111-a" }, agent)

    -- Stop the renew loop
    local pid = loop_pid(home)
    dev_os.run({ "kill", pid })
    testing.ok(loop_gone(pid))

    -- Take the card again
    local before = #requests(root)
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)

    -- Check the renew carried the name and the role
    local renewed = block_with(requests(root):sub(before), "/owner/renew")
    testing.ok(renewed:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true), renewed)
    testing.ok(renewed:find('"name":"pomb/runner/abc"', 1, true), renewed)
    testing.ok(renewed:find('"role":"runner"', 1, true), renewed)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take with no DEV_AGENT is refused and claims nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Take the card with no agent name
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "" })

    -- Check the take was refused and claimed nothing
    testing.eq(code, 2, out)
    testing.ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("a move to progress with no DEV_AGENT is refused and claims nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Move the card to progress with no agent name
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "" }
    )

    -- Check the move was refused and claimed nothing
    testing.eq(code, 2, out)
    testing.ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("the state file holds the card, the fence and the pid at mode 600", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Check the state file holds the card, the fence and the pid but no token
    local state = read(home, "state/dev/board/" .. ID_A)
    testing.ok(state:find("card=" .. ID_A .. "\nfence=7\npid=", 1, true), state)
    testing.ok(state:find("pid=%d+\n$"), state)
    testing.eq(state:find(TOKEN, 1, true), nil)

    -- Check the file and its directory are private
    local mode = dev_os.capture({ "ls", "-l", state_file(home) })
    testing.ok(mode:find("^%-rw%-%-%-%-%-%-%-"), mode)
    mode = dev_os.capture({ "ls", "-ld", home .. "/state/dev/board" })
    testing.ok(mode:find("^drwx%-%-%-%-%-%-"), mode)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("release ends the owner lease and stops the loop", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/hold", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Release the claim while the held loop is still live
    local pid = loop_pid(home)
    local held = fs.exists(state_file(home))
    local alive = dev_os
        .capture({ "ps", "-p", pid, "-o", "command=" }, { stderr = "null" })
        :find("keepalive", 1, true)
    local out, code, errors = dev(
        root,
        home,
        { "board", "release", "11111111-a" },
        { split = true }
    )
    assert(fs.remove(root .. "/hold"))
    testing.eq(held, true)
    testing.ok(alive)
    testing.eq(code, 0, out .. errors)
    testing.eq(out, "released 11111111, fence 7\n")

    -- Check the release carried the fence and the name
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.ok(released:find('"name":"dotfiles/one"', 1, true), released)

    -- Check the state file is gone and the loop stopped renewing
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
    local after = settle(root)
    testing.eq(heartbeats(root), after)
end)

testing.test("take loses to another live owner and leaves no loop running", function()
    -- Make another live owner hold the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take lost and left nothing running
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
    testing.eq(fs.exists(state_file(home)), false)
    testing.eq(requests(root):find("/owner/renew", 1, true), nil)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)
    testing.eq(out:find("To take it over", 1, true), nil, out)
end)
