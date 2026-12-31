--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local localboard = require("@dev/board/localboard")
local pomb = require("@dev/board/pomb")
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local json = require("@dev/json")
local scm = require("@dev/scm")
local support = require("./support")

local BOARD = "mine"

local function command(body)
    return table.concat({
        'local command = require("@dev/command")',
        "return command({",
        '    summary = "A test command",',
        '    args = { { name = "card", required = true }, { name = "mode" } },',
        "    run = function(_, args, ctx)",
        "        ctx = { root = ctx.root, args = { args.card, args.mode } }",
        (body:gsub("^local ctx = %.%.%.\n", ""):gsub("\n$", "")),
        "        return 0",
        "    end,",
        "})",
        "",
    }, "\n")
end

local LAND_SCRIPT = command(table.concat({
    "local ctx = ...",
    'local board = require("@dev/board")',
    'local scm = require("@dev/scm")',
    "",
    "local workspace = scm.workspace(ctx.root)",
    "local found = assert(board.find(workspace))",
    "local card = assert(found:find_card(ctx.args[1]))",
    "assert(workspace:rebase() ~= nil)",
    "local state = assert(workspace:state())",
    "assert(workspace:merge_into_trunk())",
    "assert(card[ctx.args[2]](card, state))",
    'print("landed " .. found:release_column() .. " " .. found:done_column())',
    "",
}, "\n"))

local PROVE_SCRIPT = command(table.concat({
    "local ctx = ...",
    'local board = require("@dev/board")',
    'local check = require("@dev/board/check")',
    'local core = require("@dev/board/core")',
    'local review = require("@dev/board/review")',
    'local scm = require("@dev/scm")',
    "",
    "local workspace = scm.workspace(ctx.root)",
    "local found = assert(board.find(workspace))",
    "local card = assert(found:find_card(ctx.args[1]))",
    "local state = workspace:state()",
    'if ctx.args[2] == "fake" then',
    '    state = { commit = "abcdef1234", change = "klmnopqrst" }',
    "end",
    'local rows = { { run = "dev test", result = check.Result.PASS, run_id = "ab12" } }',
    "assert(found.backend:note(card.card.id, check.record(state, rows, false)))",
    'for _, kind in ipairs({ "code", "style" }) do',
    '    assert(found.backend:note(card.card.id, review.record(kind, "r/" .. kind, state, "clean")))',
    "end",
    'assert(found.backend:note(card.card.id, core.tick_record("r/verifier", 1, state)))',
    "",
}, "\n"))

local MOVE_SCRIPT = command(table.concat({
    "local ctx = ...",
    'local board = require("@dev/board")',
    'local scm = require("@dev/scm")',
    "",
    "local found = assert(board.find(scm.workspace(ctx.root)))",
    "local card = assert(found:find_card(ctx.args[1]))",
    "local state",
    'if ctx.args[2] == "fake" then',
    '    state = { commit = "abcdef1234", change = "klmnopqrst" }',
    "end",
    "local ok, message = card:move_to_release(state)",
    'print((ok and "moved" or "refused") .. ": " .. tostring(message))',
    "",
}, "\n"))

local PROOF_SCRIPT = command(table.concat({
    "local ctx = ...",
    'local board = require("@dev/board")',
    'local scm = require("@dev/scm")',
    "",
    "local found = assert(board.find(scm.workspace(ctx.root)))",
    "local card = assert(found:find_card(ctx.args[1]))",
    'print("problem: " .. tostring(card:land_problem()))',
    "",
}, "\n"))

local function must(first, second)
    local code = type(first) == "number" and first or second
    assert(code == 0, tostring(first))
end

local function git(root, ...)
    local argv = {
        "git",
        "-C",
        root,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "-c",
        "commit.gpgsign=false",
        ...,
    }
    must(os.run(argv, { stdout = "null", stderr = "null" }))
end

local function project()
    -- A project whose board is local and whose commands drive the board api
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "local"',
            'name = "' .. BOARD .. '"',
            "",
        }, "\n"),
        [".dev/commands/apiland.luau"] = LAND_SCRIPT,
        [".dev/commands/apiproof.luau"] = PROOF_SCRIPT,
        [".dev/commands/apiprove.luau"] = PROVE_SCRIPT,
        [".dev/commands/apimove.luau"] = MOVE_SCRIPT,
    }, {})

    -- A private home with an empty user config
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", ""), "write failed")

    -- A bare remote that the project pushes to
    local bare = assert(fs.realpath(support.tempdir()))
    must(os.run({ "git", "init", "--bare", "-q", "-b", "master", bare }, { stdout = "null" }))
    must(os.run({ "git", "init", "-q", "-b", "master", root }, { stdout = "null" }))
    git(root, "remote", "add", "origin", bare)

    -- A base commit on the remote trunk
    assert(fs.write(root .. "/seed.txt", "seed\n"), "write failed")
    git(root, "add", "seed.txt", ".dev")
    git(root, "commit", "-q", "-m", "base")
    git(root, "push", "-q", "origin", "master")
    return root, home, bare
end

local function dev(root, home, args)
    return support.dev(root, args, {
        env = {
            HOME = home,
            XDG_STATE_HOME = home .. "/state",
            DEV_AGENT = "dotfiles/lander",
            DEV_SELF = runtime.exe,
        },
    })
end

local function card(root, home, start, with_checks)
    -- Add a card in the start column
    local out = dev(root, home, {
        "board",
        "add",
        "First",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--column",
        start,
        "--done-when",
        "It works",
    })
    local id = assert(out:match("added (%x+)"), out)

    -- Tick its outcome as the verifier
    must(dev(root, home, { "board", "outcome", id, "--tick", "1", "--as", "verifier" }))

    -- Give it a checks row when asked
    if with_checks then
        must(dev(root, home, { "board", "checks", id, "dev test" }))
    end
    return id
end

local function column_of(home, id)
    local doc = assert(
        json.decode(assert(fs.read(support.board_file(home, BOARD)), "read failed")),
        "decode failed"
    )
    for _, listed in ipairs(doc.cards) do
        if listed.id:sub(1, #id) == id then
            for _, column in ipairs(doc.columns) do
                if column.id == listed.column_id then
                    return column.name
                end
            end
        end
    end
end

local function land_by_script(method, start)
    -- A project with a proven card in the start column
    local root, home, bare = project()
    must(dev(root, home, { "board", "init" }))
    local id = card(root, home, start, true)

    -- A work commit on top of the base
    assert(fs.write(root .. "/work.txt", "work\n"), "write failed")
    git(root, "add", "work.txt")
    git(root, "commit", "-q", "-m", "feat: work")

    -- Prove the card and land it by script
    must(dev(root, home, { "apiprove", id }))
    local out, code = dev(root, home, { "apiland", id, method })
    eq(code, 0, out)

    -- Check the remote trunk holds the work commit
    local remote = os.capture({ "git", "-C", bare, "rev-parse", "master" })
    local head = os.capture({ "git", "-C", root, "rev-parse", "HEAD" })
    eq(remote, head)
    return column_of(home, id), out
end

test("a script lands a card by calling only dev.scm and dev.board", function()
    local column, out = land_by_script("move_to_done", support.Column.RELEASE)
    eq(column, support.COLUMN_NAME.DONE)
    local names = support.COLUMN_NAME.RELEASE .. " " .. support.COLUMN_NAME.DONE
    ok(out:find("landed " .. names, 1, true), out)
end)

test("a card found by the board api moves to the release column", function()
    local column = land_by_script("move_to_release", support.Column.VERIFY)
    eq(column, support.COLUMN_NAME.RELEASE)
end)

test("move_to refuses an unproven card and leaves it where it is", function()
    -- A project with an unproven card in the verify column
    local root, home = project()
    must(dev(root, home, { "board", "init" }))
    local id = card(root, home, support.Column.VERIFY, true)

    -- Move it to the release column
    local out, code = dev(root, home, { "apimove", id })

    -- Check the move is refused and the card stays
    eq(code, 0, out)
    ok(out:find("refused: Card", 1, true), out)
    ok(out:find("cannot move to " .. support.COLUMN_NAME.RELEASE, 1, true), out)
    eq(column_of(home, id), support.COLUMN_NAME.VERIFY)
end)

test("move_to moves a proven card after a jj merge from the state read before it", function()
    -- A project with a card in the verify column proven for a fake state
    local root, home = project()
    must(dev(root, home, { "board", "init" }))
    local id = card(root, home, support.Column.VERIFY, true)
    must(dev(root, home, { "apiprove", id, "fake" }))

    -- Move it to the release column under that state
    local out, code = dev(root, home, { "apimove", id, "fake" })

    -- Check the move succeeds and the card lands in the release column
    eq(code, 0, out)
    ok(out:find("moved: nil", 1, true), out)
    eq(column_of(home, id), support.COLUMN_NAME.RELEASE)
end)

test("a card found by the board api names why it cannot land and lands nothing", function()
    -- A project with a card in the review column that has no proof
    local root, home, bare = project()
    must(dev(root, home, { "board", "init" }))
    local id = card(root, home, support.Column.REVIEW)
    local trunk = os.capture({ "git", "-C", bare, "rev-parse", "master" })

    -- Ask why it cannot land
    local out, code = dev(root, home, { "apiproof", id })

    -- Check the problems are named and nothing landed or moved
    eq(code, 0, out)
    ok(out:find("problem: No code review of commit", 1, true), out)
    ok(out:find("The card has no checks rows.", 1, true), out)
    eq(os.capture({ "git", "-C", bare, "rev-parse", "master" }), trunk)
    eq(column_of(home, id), support.COLUMN_NAME.VERIFY)
end)

test("board.find names a project with no board", function()
    -- A project whose config has no board section
    local root = support.sandbox({ [".dev/config.toml"] = "" }, {})

    -- Look for its board
    local found, message = board.find(scm.workspace(root))

    -- Check nothing is found and the message says why
    eq(found, nil)
    ok(message:find("no `[board]` section", 1, true), tostring(message))
end)

local function column_backend(answer)
    local backend = {
        patches = {},
        column_map = {},
    }
    function backend:done_columns()
        return {}
    end
    function backend:failure(message)
        return support.failure_of(message)
    end
    function backend:columns()
        return { { name = support.COLUMN_NAME.RELEASE }, { name = support.COLUMN_NAME.BLOCKED } }
    end
    function backend:set_column(name, fields)
        self.patches[#self.patches + 1] = { name, fields }
        if answer then
            return nil, answer
        end
        return true
    end
    return backend
end

test("column sets the clears-blockers flag of the named column", function()
    -- Turn the flag on and check the patch
    local backend = column_backend()
    local result = cmd_board.run("column", { "release", "--clears-blockers", "on" }, backend)
    eq(result.code, nil, result.output)
    eq(backend.patches, { { support.COLUMN_NAME.RELEASE, { clears_blockers = true } } })

    -- Turn the flag off and check the second patch
    result = cmd_board.run(
        "column",
        { support.COLUMN_NAME.RELEASE, "--clears-blockers", "off" },
        backend
    )
    eq(backend.patches[2], { support.COLUMN_NAME.RELEASE, { clears_blockers = false } })
end)

test("column sets the blocked flag of the named column", function()
    local backend = column_backend()
    local result =
        cmd_board.run("column", { support.COLUMN_NAME.BLOCKED, "--blocked", "on" }, backend)
    eq(result.code, nil, result.output)
    eq(backend.patches, { { support.COLUMN_NAME.BLOCKED, { is_blocked = true } } })
end)

test("column sets and clears the gate-pending flag of the named column", function()
    -- Turn the flag on and then off and check each patch
    local backend = column_backend()
    local release = support.COLUMN_NAME.RELEASE
    local result = cmd_board.run("column", { release, "--gate-pending", "on" }, backend)
    eq(result.code, nil, result.output)
    result = cmd_board.run("column", { release, "--gate-pending", "off" }, backend)
    eq(result.code, nil, result.output)
    eq(backend.patches, {
        { support.COLUMN_NAME.RELEASE, { gate_pending = true } },
        { support.COLUMN_NAME.RELEASE, { gate_pending = false } },
    })
end)

test("column refuses a gate-pending value other than on or off", function()
    -- Pass a value that is neither and check the usage sentence and that nothing was sent
    local backend = column_backend()
    local result =
        cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--gate-pending", "yes" }, backend)
    eq(result.code, 2)
    ok(result.message:find("The --gate-pending flag takes on or off.", 1, true), result.message)
    eq(backend.patches, {})
end)

test("column with no flag names all three flags", function()
    local backend = column_backend()
    local result = cmd_board.run("column", { support.COLUMN_NAME.RELEASE }, backend)
    eq(result.code, 2)
    ok(
        result.message:find("Needs --clears-blockers, --blocked or --gate-pending.", 1, true),
        result.message
    )
    eq(backend.patches, {})
end)

test("column sends the flags to Pomb as a PATCH of the column id", function()
    -- A Pomb backend that holds one column and records the request it would send
    local backend = assert(pomb.new({ url = "https://pomb.example", name = "mine", token = "t" }))
    local sent = {}
    function backend:__load()
        self.__detail = { columns = { { id = "col-9", name = support.COLUMN_NAME.RELEASE } } }
        return true
    end
    function backend:__request(method, path, body)
        sent = { method, path, body }
        return {}
    end

    -- Set the flag on that column and check the PATCH of its id
    eq(backend:set_column("release", { clears_blockers = true }), true)
    eq(sent, { "PATCH", "/api/columns/col-9", { clears_blockers = true } })

    -- Set it on a column the board lacks and check the refusal
    local done, message = backend:set_column("Nope", { is_blocked = true })
    eq(done, nil)
    eq(message, "The board has no column Nope.")
end)

test("column prints the permission message for a Pomb 403", function()
    -- A backend that answers the column write with a 403
    local backend = column_backend("Board refused: Pomb answered 403: nope.")

    -- Set the blocked flag
    local result =
        cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--blocked", "on" }, backend)

    -- Check the message names the refusal and the missing permission
    eq(result.code, 1)
    ok(result.message:find("Pomb refused the change", 1, true), result.message)
    ok(result.message:find("columns.edit", 1, true), result.message)
end)

test("column names the lead token by the recorded status, not the wording", function()
    -- Record a 403 behind wording that does not mention one
    local backend = column_backend("the token is too small")
    function backend:failure()
        return { reason = board.TransportReason.REFUSED, detail = { status = 403 } }
    end
    local result =
        cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--blocked", "on" }, backend)
    ok(result.message:find("columns.edit", 1, true), result.message)

    -- Record a 409 behind wording that names a 403 and check no permission is named
    local worded = column_backend("Board refused: Pomb answered 403: nope.")
    function worded:failure()
        return { reason = board.TransportReason.REFUSED, detail = { status = 409 } }
    end
    result = cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--blocked", "on" }, worded)
    eq(result.message:find("columns.edit", 1, true), nil, result.message)
end)

test("a 4xx answer is a board refusal and a 5xx stays board unavailable", function()
    -- Check each 4xx is a refusal and not an unreachable board
    local Reason = board.TransportReason
    for _, status in ipairs({ 400, 404, 409, 429, 499 }) do
        local message =
            board.transport_refusal(Reason.REFUSED, { status = status, message = "nope." })
        eq(message, "Board refused: Pomb answered " .. status .. ": nope.")
        eq(
            pomb.unreachable(
                { reason = Reason.REFUSED, detail = { status = status, message = "nope." } },
                true
            ),
            false,
            message
        )
    end

    -- Check each 5xx stays board unavailable
    for _, status in ipairs({ 500, 502, 503 }) do
        local message =
            board.transport_refusal(Reason.REFUSED, { status = status, message = "down." })
        eq(message, "Board unavailable: Pomb answered " .. status .. ": down.")
    end

    -- Check an unreachable host and a 502 read as unreachable
    eq(
        board.transport_refusal(Reason.UNREACHABLE, { url = "https://p.test", code = 7 }),
        "Board unavailable: Cannot reach https://p.test (curl exit 7)."
    )
    eq(
        pomb.unreachable(
            { reason = Reason.REFUSED, detail = { status = 502, message = "down." } },
            true
        ),
        true
    )
end)

test("column refuses an unknown name, a bad value and a missing flag", function()
    -- Refuse an unknown column name
    local backend = column_backend()
    local result = cmd_board.run("column", { "Nope", "--blocked", "on" }, backend)
    eq(result.code, 1)
    eq(result.message, "The board has no column Nope.")

    -- Refuse a bad value, a missing flag and no arguments
    result = cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--blocked", "yes" }, backend)
    eq(result.code, 2)
    result = cmd_board.run("column", { support.COLUMN_NAME.RELEASE }, backend)
    eq(result.code, 2)
    result = cmd_board.run("column", {}, backend)
    eq(result.code, 2)

    -- Check no patch was sent
    eq(backend.patches, {})
end)

test("column on a local board is refused with a sentence", function()
    -- A backend that passes the column write to a local board
    local backend = column_backend()
    local own = localboard.new({ name = "mine", path = "unused.json" })
    function backend:set_column(...)
        return own:set_column(...)
    end

    -- Set the blocked flag
    local result =
        cmd_board.run("column", { support.COLUMN_NAME.RELEASE, "--blocked", "on" }, backend)

    -- Check the local board refuses with a sentence
    eq(result.code, 1)
    eq(result.message, "A local board has no column flags to set.")
end)
