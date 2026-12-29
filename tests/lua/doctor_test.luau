--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local os = require("@dev/os")
local support = require("./support")
local board_support = require("./board_support")

local ID_A = board_support.POMB_ID_A
local TOKEN = board_support.TOKEN
local pomb, pomb_dev = board_support.pomb, board_support.pomb_dev
local calls, queue_path = board_support.calls, board_support.queue_path

local WHO = '{"kind":"token","name":"dotfiles/implementer/x/1","scope":"write",'
    .. '"expires_at":4102444800,"role_name":"implementer","permissions":["cards.read"],'
    .. '"boards":[{"id":"board-1","name":"dotfiles"}]}'

---Put a stub `tailscale` in the project's bin that reports a backend state.
local function tailscale(root, state)
    board_support.executable(
        root .. "/bin/tailscale",
        table.concat({ "#!/bin/sh", 'echo \'{"BackendState":"' .. state .. "\"}'", "" }, "\n")
    )
end

---Count the lines of an output that start with a word.
local function lines_with(out, prefix)
    local count = 0
    for line in out:gmatch("[^\n]+") do
        if line:sub(1, #prefix) == prefix then
            count += 1
        end
    end
    return count
end

---Check that Pomb was sent reads only.
local function only_reads(root)
    for line in calls(root):gmatch("[^\n]+") do
        ok(line:sub(1, 4) == "GET ", "Pomb was sent " .. line)
    end
end

test("doctor passes the tailnet, the board and the token on a healthy node", function()
    -- Answer whoami with a bounded credential and report the tailnet running
    local root, home = pomb()
    assert(fs.write(root .. "/who.json", WHO))
    tailscale(root, "Running")

    -- Run doctor and expect one PASS line for each of the three checks
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 0, out)
    eq(lines_with(out, "PASS tailnet "), 1, out)
    eq(lines_with(out, "PASS board-reachable "), 1, out)
    eq(lines_with(out, "PASS token-valid "), 1, out)
    eq(lines_with(out, "PASS token-scope kind token, boards dotfiles, expires 2100-01-01"), 1, out)
    eq(lines_with(out, "PASS queue "), 1, out)
    ok(not out:find(TOKEN, 1, true), "no token in the output")
end)

test("doctor counts a queued change, leaves it queued and sends nothing", function()
    -- Queue a note while Pomb is down, then bring Pomb back
    local root, home = pomb()
    tailscale(root, "Running")
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })
    local before = assert(fs.read(queue_path(home)))
    assert(fs.remove(root .. "/down"))
    assert(fs.write(root .. "/who.json", WHO))

    -- Run doctor and expect a WARN that names the change and the command to send it
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 0, out)
    ok(out:find("WARN queue 1 change waits in the offline queue. Run dev board sync", 1, true), out)

    -- Check the queue file is as it was and Pomb was sent reads only
    eq(assert(fs.read(queue_path(home))), before)
    only_reads(root)
end)

test("doctor fails first and exits 1 when the tailnet needs a login", function()
    -- Report a tailnet that is logged out
    local root, home = pomb()
    assert(fs.write(root .. "/who.json", WHO))
    tailscale(root, "NeedsLogin")

    -- Run doctor and expect the failure on the first line
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("^FAIL tailnet BackendState NeedsLogin"), out)
    ok(out:find("\nPASS token-valid ", 1, true), out)
end)

test("doctor leaves the tailnet unproven when tailscale is not on PATH", function()
    -- Run with a PATH that holds the project's bin only, which has no tailscale
    local root, home = pomb()
    assert(fs.write(root .. "/who.json", WHO))
    local out, code = board_support.dev(
        root,
        home,
        { "doctor" },
        { ROOT = root, PATH = root .. "/bin" }
    )

    -- Expect the tailnet unproven and exit 1
    eq(code, 1, out)
    ok(out:find("UNPROVEN tailnet The tailscale tool is not on PATH", 1, true), out)
end)

test("doctor leaves the tailnet unproven when tailscale names no state", function()
    -- Make tailscale answer with an empty document
    local root, home = pomb()
    assert(fs.write(root .. "/who.json", WHO))
    board_support.executable(root .. "/bin/tailscale", "#!/bin/sh\necho '{}'\n")

    -- Run doctor and expect the tailnet unproven
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("UNPROVEN tailnet The tailscale tool gave no BackendState.", 1, true), out)
end)

test("doctor warns about a credential that reaches every board", function()
    -- Answer whoami with a credential for every board that expires
    local root, home = pomb()
    tailscale(root, "Running")
    assert(
        fs.write(
            root .. "/who.json",
            '{"kind":"token","name":"x","scope":"write","expires_at":4102444800,"boards":"all"}'
        )
    )

    -- Run doctor and expect a WARN that names kind, boards and expiry, and no token
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 0, out)
    ok(out:find("WARN token-scope kind token, boards all, expires 2100-01-01\n", 1, true), out)
    ok(not out:find(TOKEN, 1, true), "no token in the output")
end)

test("doctor warns about a credential that never expires", function()
    -- Answer whoami with a credential that has no expiry
    local root, home = pomb()
    tailscale(root, "Running")
    assert(
        fs.write(
            root .. "/who.json",
            '{"kind":"token","name":"x","scope":"write","boards":[{"id":"b","name":"dotfiles"}]}'
        )
    )

    -- Run doctor and expect the WARN to say never
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 0, out)
    ok(out:find("WARN token-scope kind token, boards dotfiles, expires never\n", 1, true), out)
    ok(not out:find(TOKEN, 1, true), "no token in the output")
end)

test("doctor fails the board and leaves the token unproven when Pomb is down", function()
    -- Take Pomb down
    local root, home = pomb()
    tailscale(root, "Running")
    assert(fs.write(root .. "/down", ""))

    -- Run doctor and expect the failure first and the token unproven
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("^FAIL board%-reachable "), out)
    ok(out:find("\nUNPROVEN token-valid ", 1, true), out)
    ok(out:find("\nUNPROVEN token-scope ", 1, true), out)
end)

test("doctor fails the token and passes the board when Pomb refuses the credential", function()
    -- Make Pomb answer the credential read with a refusal
    local root, home = pomb()
    tailscale(root, "Running")
    assert(fs.write(root .. "/who.json", '{"code":"not_found","message":"no such credential"}'))
    assert(fs.write(root .. "/who_status", "404"))

    -- Run doctor and expect the board reached, the token failed and no token printed
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("^FAIL token%-valid Board refused: "), out)
    ok(out:find("\nPASS board-reachable ", 1, true), out)
    ok(out:find("\nUNPROVEN token-scope ", 1, true), out)
    ok(not out:find(TOKEN, 1, true), "no token in the output")
end)

---Read the `STATUS id` of each line a doctor run printed.
local function statuses_of(out)
    local statuses = {}
    for status, id in out:gmatch("(%u+) ([%w%-]+) ") do
        statuses[#statuses + 1] = status .. " " .. id
    end
    return statuses
end

---Run doctor in the process with every refusal sentence of the board reworded.
---@return the `STATUS id` of each line it printed, in order
local function reworded_statuses(root, home)
    local script = table.concat({
        'local core = require("@dev/board/core")',
        'core.transport_refusal = function() return "Reworded sentence." end',
        'require("@dev/cmd/doctor").run({}, { root = require("@dev/os").getenv("ROOT") })',
        "",
    }, "\n")
    local out = os.capture(support.eval(script), {
        env = {
            PATH = root .. "/bin:" .. os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            XDG_STATE_HOME = home .. "/state",
            DEV_PASS_LOCK = home .. "/pass.lock",
            PASSWORD_STORE_DIR = root .. "/store",
        },
        stderr = "stdout",
    })
    return statuses_of(out)
end

test("doctor sorts a whoami failure by its reason, whatever its sentence says", function()
    -- Fail the credential read two ways, the board down and the credential refused
    local cases = {
        {
            stage = function(root: string)
                assert(fs.write(root .. "/down", ""))
            end,
            expect = { "FAIL board-reachable", "UNPROVEN token-valid", "UNPROVEN token-scope" },
        },
        {
            stage = function(root: string)
                assert(fs.write(root .. "/who.json", '{"code":"not_found","message":"no such"}'))
                assert(fs.write(root .. "/who_status", "404"))
            end,
            expect = { "PASS board-reachable", "FAIL token-valid", "UNPROVEN token-scope" },
        },
        {
            stage = function(root: string)
                assert(
                    fs.write(root .. "/who.json", '{"code":"token_expired","message":"too old"}')
                )
                assert(fs.write(root .. "/who_status", "401"))
            end,
            expect = { "PASS board-reachable", "FAIL token-valid", "UNPROVEN token-scope" },
        },
    }
    for _, case in ipairs(cases) do
        local root, home = pomb()
        tailscale(root, "Running")
        case.stage(root)

        -- Run doctor once as dev does, then in the process with every sentence reworded
        local out = pomb_dev(root, home, { "doctor" })
        local plain = statuses_of(out)
        for _, line in ipairs(case.expect) do
            ok(table.find(plain, line) ~= nil, out)
        end
        eq(reworded_statuses(root, home), plain, out)
    end
end)

test("doctor claims no reach when the token store is locked", function()
    -- Lock the token store so no request is sent
    local root, home = pomb({ locked = true })
    tailscale(root, "Running")

    -- Run doctor and expect the board unproven, never passed, and no Pomb call
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("UNPROVEN board-reachable ", 1, true), out)
    eq(lines_with(out, "PASS board-reachable"), 0, out)
    eq(calls(root), "")
end)

test("doctor reports an unreadable queue as a failure and leaves the file", function()
    -- Write a queue file that is not a list of commands
    local root, home = pomb()
    tailscale(root, "Running")
    assert(fs.write(root .. "/who.json", WHO))
    assert(fs.mkdir(home .. "/state/dev/boards", { parents = true }))
    assert(fs.write(queue_path(home), "not json"))

    -- Run doctor and expect the failure and the file as it was
    local out, code = pomb_dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("FAIL queue ", 1, true), out)
    eq(assert(fs.read(queue_path(home))), "not json")
end)

test("doctor skips the network rows under the bootstrap profile and stays quiet", function()
    -- Leave the token readable and tailscale off PATH
    local root, home = pomb()
    assert(fs.write(root .. "/who.json", WHO))
    local out, code = board_support.dev(
        root,
        home,
        { "doctor", "--profile", "bootstrap" },
        { ROOT = root, PATH = root .. "/bin" }
    )

    -- Expect each network row skipped, never passed, and the queue checked
    eq(code, 0, out)
    for _, id in ipairs({ "tailnet", "board-reachable", "token-valid", "token-scope" }) do
        ok(out:find("SKIP " .. id .. " not in this profile\n", 1, true), out)
        eq(lines_with(out, "PASS " .. id), 0, out)
    end
    ok(out:find("PASS queue ", 1, true), out)

    -- Check Pomb was sent nothing
    eq(calls(root), "")
end)

test("doctor counts the queue under the bootstrap profile without sending it", function()
    -- Queue a note while Pomb is down, then bring Pomb back
    local root, home = pomb()
    assert(fs.write(root .. "/down", ""))
    pomb_dev(root, home, { "board", "note", ID_A:sub(1, 8), "waiting" })
    local before = assert(fs.read(queue_path(home)))
    assert(fs.remove(root .. "/down"))

    -- Run doctor and expect the count, the queue as it was and no call to Pomb
    local out, code = pomb_dev(root, home, { "doctor", "--profile", "bootstrap" })
    eq(code, 0, out)
    ok(out:find("WARN queue 1 change waits", 1, true), out)
    eq(assert(fs.read(queue_path(home))), before)
    eq(calls(root), "")
end)

test("doctor answers a local board without a credential", function()
    -- Make a project with a local board
    local root, home = board_support.setup(
        table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n")
    )
    tailscale(root, "Running")

    -- Run doctor and expect nothing to reach and no credential to read
    local out, code = board_support.dev(root, home, { "doctor" })
    eq(code, 0, out)
    ok(out:find("PASS board-reachable a local board has nothing to reach", 1, true), out)
    ok(out:find("SKIP token-valid a local board holds no credential", 1, true), out)
    ok(out:find("SKIP token-scope a local board holds no credential", 1, true), out)
    ok(out:find("PASS queue ", 1, true), out)
end)

test("doctor prints every row and exits 1 when the board backend is malformed", function()
    -- Make a project whose board backend is neither pomb nor local
    local root, home = board_support.setup(
        table.concat({ "[board]", 'backend = "carrier"', 'name = "mine"', "" }, "\n")
    )
    tailscale(root, "Running")

    -- Run doctor and expect the setting named on the failure, which prints first
    local out, code = board_support.dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("^FAIL board%-reachable The `backend` setting of `%[board%]` must be"), out)
    ok(out:find("\nPASS tailnet ", 1, true), out)
    ok(out:find("\nUNPROVEN token-valid ", 1, true), out)
    ok(out:find("\nUNPROVEN token-scope ", 1, true), out)
    ok(out:find("\nUNPROVEN queue The `backend` setting", 1, true), out)
end)

test("doctor fails the queue on a malformed board under the bootstrap profile", function()
    -- Make a project whose board name is empty
    local root, home =
        board_support.setup(table.concat({ "[board]", 'backend = "pomb"', 'name = ""', "" }, "\n"))

    -- Run doctor under bootstrap and expect the setting named on the queue row
    local out, code = board_support.dev(root, home, { "doctor", "--profile", "bootstrap" })
    eq(code, 1, out)
    ok(out:find("^FAIL queue The `name` setting of `%[board%]` must be"), out)
    ok(out:find("\nSKIP tailnet not in this profile\n", 1, true), out)
end)

test("doctor fails the board when the Pomb url is unset and never prompts", function()
    -- Make a Pomb project with a running server, whose user config sets no url
    local root, home = board_support.pomb()
    assert(fs.write(root .. "/unset_url", ""))
    tailscale(root, "Running")

    -- Run doctor and expect the unset setting named and the other rows printed
    local out, code = board_support.dev(root, home, { "doctor" })
    eq(code, 1, out)
    ok(out:find("^FAIL board%-reachable The board.pomb.url setting is not set"), out)
    ok(out:find("\nPASS tailnet ", 1, true), out)
    ok(out:find("\nUNPROVEN token-valid ", 1, true), out)
    ok(out:find("\nUNPROVEN queue The board.pomb.url setting is not set", 1, true), out)
    eq(lines_with(out, "PASS board-reachable"), 0, out)
    eq(board_support.requests(root), "", out)
end)

test("doctor skips the board rows for a project with no board", function()
    -- Make a project whose config has no board section
    local root, home = board_support.setup("")
    tailscale(root, "Running")

    -- Run doctor and expect the board rows skipped
    local out, code = board_support.dev(root, home, { "doctor" })
    eq(code, 0, out)
    ok(out:find("PASS tailnet ", 1, true), out)
    for _, id in ipairs({ "board-reachable", "token-valid", "token-scope", "queue" }) do
        ok(out:find("SKIP " .. id .. " the project has no [board] section", 1, true), out)
    end
end)
