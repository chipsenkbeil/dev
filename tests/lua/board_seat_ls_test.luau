--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local test, eq, ok = testing.test, testing.eq, testing.ok

local WORKER = "pomb_WORKERtoken0123456789"
local BOARDS = '[{"id":"board-1","name":"dotfiles"},{"id":"board-2","name":"pomb"}]'
local OWN_SEATS = '{"seats":[{"name":"code","role":"reviewer"},{"name":"style","role":"reviewer"},'
    .. '{"name":"test","role":"reviewer"}]}'
local OTHER_SEATS =
    '{"seats":[{"name":"verify","role":"verifier"},{"name":"code","role":"reviewer"}]}'

local SERVERS = {}

local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox(backend)
    -- Make a project on a board of the given backend and serve two boards
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            `backend = "{backend}"`,
            'name = "dotfiles"',
            "",
        }, "\n"),
    }, {})
    local home = support.tempdir()
    SERVERS[root] = support.fake_http({
        { path = "/api/boards", body = BOARDS },
        { path = "/api/boards/board-1/seats", body = OWN_SEATS },
        { path = "/api/boards/board-2/seats", body = OTHER_SEATS },
    })

    -- Point the home config at the server
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            `url = "{SERVERS[root].url}"`,
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    ))

    -- Stub the keychain and the pass helper
    executable(root .. "/bin/security", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))
    executable(root .. "/bin/pass", table.concat({ "#!/bin/sh", `echo "{WORKER}"`, "" }, "\n"))
    return root, home
end

local function seat_ls(root, home, flags)
    local words = { "board", "seat", "ls" }
    for _, word in ipairs(flags or {}) do
        words[#words + 1] = word
    end
    return support.dev(root, words, {
        env = {
            HOME = home,
            ROOT = root,
            XDG_STATE_HOME = home .. "/state",
            XDG_RUNTIME_DIR = "",
            CI = "",
            DEV_AGENT = "",
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
    })
end

test("seat ls prints each seat's name and role in the order Pomb keeps them", function()
    -- Make a Pomb project whose board holds three seats
    local root, home = sandbox("pomb")

    -- List the seats
    local out, code = seat_ls(root, home)
    eq(code, 0, out)

    -- Read them from the board's seats route
    ok(
        SERVERS[root]:requests():find("GET /api/boards/board-1/seats", 1, true),
        SERVERS[root]:requests()
    )

    -- Print one line per seat in the served order
    eq(out, "code reviewer\nstyle reviewer\ntest reviewer\n")
end)

test("seat ls --board reads the seats of another Pomb board", function()
    -- Make a Pomb project and name the other board
    local root, home = sandbox("pomb")

    -- List the seats of the other board
    local out, code = seat_ls(root, home, { "--board", "pomb" })
    eq(code, 0, out)

    -- Read the other board's route and print its seats
    ok(
        SERVERS[root]:requests():find("GET /api/boards/board-2/seats", 1, true),
        SERVERS[root]:requests()
    )
    eq(out, "verify verifier\ncode reviewer\n")
end)

test("seat ls --board names a missing board and exits 1", function()
    -- Make a Pomb project and name a board Pomb does not hold
    local root, home = sandbox("pomb")

    -- List the seats of that board
    local out, code = seat_ls(root, home, { "--board", "nowhere" })

    -- Refuse and name the board
    eq(code, 1, out)
    ok(out:find("Pomb has no board named nowhere.", 1, true), out)
end)

test("seat ls on a local board exits 1 and sends no request", function()
    -- Make a project on a local board
    local root, home = sandbox("local")

    -- List the seats
    local out, code = seat_ls(root, home)

    -- Refuse without a request
    eq(code, 1, out)
    ok(out:find("A local board has no seats.", 1, true), out)
    eq(SERVERS[root]:requests(), "")
end)

test("seat ls --board on a local project exits 1 and says the board is not reachable", function()
    -- Make a project on a local board
    local root, home = sandbox("local")

    -- Name another board from it
    local out, code = seat_ls(root, home, { "--board", "pomb" })

    -- Refuse with the local board's reason
    eq(code, 1, out)
    ok(out:find("A local board links only its own cards", 1, true), out)
end)

test("seat ls prints No seats. for a board that holds none", function()
    -- Make a Pomb project whose board holds no seats
    local root, home = sandbox("pomb")
    SERVERS[root]:set({
        { path = "/api/boards", body = BOARDS },
        { path = "/api/boards/board-1/seats", body = '{"seats":[]}' },
    })

    -- List the seats
    local out, code = seat_ls(root, home)

    -- Say there are none
    eq(code, 0, out)
    eq(out, "No seats.\n")
end)

test("seat ls prints a question mark for a seat that has no role", function()
    -- Make a Pomb project whose board holds a seat without a role
    local root, home = sandbox("pomb")
    SERVERS[root]:set({
        { path = "/api/boards", body = BOARDS },
        { path = "/api/boards/board-1/seats", body = '{"seats":[{"name":"code"}]}' },
    })

    -- List the seats
    local out, code = seat_ls(root, home)

    -- Print the placeholder in place of the role
    eq(code, 0, out)
    eq(out, "code ?\n")
end)

test("seat ls reports a refused read and exits 1", function()
    -- Make a Pomb project whose seats read is refused
    local root, home = sandbox("pomb")
    SERVERS[root]:set({
        { path = "/api/boards", body = BOARDS },
        {
            path = "/api/boards/board-1/seats",
            status = 403,
            body = '{"code":"permission_denied","message":"no boards.read"}',
        },
    })

    -- List the seats
    local out, code = seat_ls(root, home)

    -- Report the refusal without the token
    eq(code, 1, out)
    ok(out:find("Board refused: Pomb answered 403.", 1, true), out)
    eq(out:find(WORKER, 1, true), nil, out)
end)
