--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local box = require("@dev/cmd/box")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local ID_D = board_support.ID_D
local PROGRESS_COLUMN = board_support.PROGRESS_COLUMN
local READY_COLUMN = board_support.READY_COLUMN
local LIVE_LEASE = board_support.LIVE_LEASE
local export_with_first_card = board_sandbox_support.export_with_first_card
local TASK = board_sandbox_support.TASK
local requests = board_sandbox_support.requests
local pomb_script = board_sandbox_support.pomb_script
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev

testing.test("a lapsed owner lease counts as unowned in lint", function()
    -- Build an in-progress export held until a given lease
    local function in_progress(lease)
        return export_with_first_card({
            column_id = PROGRESS_COLUMN,
            holder = "dev@box:42",
            lease_expires_at = lease,
        })
    end
    local live = LIVE_LEASE
    local dead = "2001-01-01T00:00:00Z"

    -- Check a live lease raises no unclaimed warning
    local root, home = sandbox({ export = in_progress(live) })
    local out = dev(root, home, { "board", "lint" })
    testing.eq(out:find("in progress with no claimant", 1, true), nil, out)

    -- Check a lapsed lease raises the unclaimed warning
    root, home = sandbox({ export = in_progress(dead) })
    out = dev(root, home, { "board", "lint" })
    testing.ok(out:find("in progress with no claimant", 1, true), out)
end)

local function claimants_at(root, home, now)
    -- Build a script that reads the claimant at a fixed clock
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
            .. "require('@dev/board/store').now = function() return %d end; "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local held = 'nobody'; "
            .. "for _, card in ipairs(assert(b:cards())) do held = card.claimant or held end; "
            .. "print(json.encode({claimant = held}))",
        now
    )

    -- Run the script
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })
    testing.eq(code, 0, out)

    -- Return the claimant it printed
    return assert(json.decode(out), out).claimant
end

testing.test("a pomb claim holds until store.now passes its lease", function()
    -- Seed an in-progress card with a lease
    local root, home = sandbox({
        export = export_with_first_card({
            column_id = PROGRESS_COLUMN,
            holder = "dev@box:42",
            lease_expires_at = "2026-01-01T00:00:00Z",
        }),
    })
    local lease = assert(box.parse_time("2026-01-01T00:00:00Z"))

    -- Check the claim holds before the lease ends and lapses after
    testing.eq(claimants_at(root, home, lease - 3600), "dev@box:42")
    testing.eq(claimants_at(root, home, lease + 3600), "nobody")
end)

local function card_read(root, home, id)
    -- Build a script that reads one card
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local card, message = b:card(%q); "
            .. "print(json.encode({name = card and card.name, done = card and card.done, "
            .. "claimant = card and card.claimant, found = card ~= nil, message = message}))",
        id
    )

    -- Run the script
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })
    testing.eq(code, 0, out)

    -- Return what it printed
    return assert(json.decode(out), out)
end

testing.test("the pomb card read returns the name, done flag and claimant of one task", function()
    -- Seed a done task held by an owner
    local pattern = READY_COLUMN:gsub("%p", "%%%0")
    local done = TASK:gsub(pattern, support.column_id(support.Column.DONE), 1)
    local root, home = sandbox({ export = '{"tasks":[]}', task = done })
    assert(fs.write(root .. "/owner_name", "dev@box:42"))

    -- Read the card and check its fields
    local card = card_read(root, home, ID_A)
    testing.eq(card.name, "First")
    testing.eq(card.done, true)
    testing.eq(card.claimant, "dev@box:42")

    -- Check the read used the task detail, not the export
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
    testing.eq(calls:find("export-data", 1, true), nil)
end)

testing.test("the pomb card read of a missing task returns nil and names the task", function()
    -- Make the task missing
    local root, home = sandbox({ export = '{"tasks":[]}' })
    assert(fs.write(root .. "/far.json", '{"message":"task ' .. ID_D .. ' not found"}'))
    assert(fs.write(root .. "/far_gone", ""))

    -- Read the card and check the message names the task
    local card = card_read(root, home, ID_D)
    testing.eq(card.found, false)
    testing.ok(card.message:find("404", 1, true), card.message)
    testing.ok(card.message:find(ID_D, 1, true), card.message)

    -- Check the read made no export request
    testing.eq(requests(root):find("export-data", 1, true), nil)
end)

testing.test("a prefix skips the list and writes with the full id", function()
    -- Add a note by prefix
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "note", "11111111-a", "hello" })
    testing.eq(code, 0, out)

    -- Check the list was skipped and the write used the full id
    local calls = requests(root)
    testing.eq(calls:find("export-data", 1, true), nil)
    testing.eq(calls:find("/tasks?limit=1000", 1, true), nil)
    testing.ok(calls:find("/api/tasks/11111111-a body=", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
end)

testing.test("a prefix 404 falls back to the list and keeps the refusal texts", function()
    -- Add a note by an ambiguous prefix
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "note", "11111111", "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("More than one card starts with 11111111.", 1, true), out)

    -- Add a note by an unknown prefix
    out, code = dev(root, home, { "board", "note", "99999999", "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("No card starts with 99999999.", 1, true), out)

    -- Check the requests fell back to the list and wrote no comment
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/99999999 body=", 1, true), calls)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
    testing.eq(calls:find("/comments", 1, true), nil)
end)
