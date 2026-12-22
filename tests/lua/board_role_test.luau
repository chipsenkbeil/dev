--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local pombroles = require("@dev/board/pombroles")
local tokenfile = require("@dev/board/tokenfile")
local support = require("./support")

local ROLES = pombroles.ROLES_PATH
local CODES = pombroles.CODES

local WORKER = "pomb_WORKERtoken0123456789"
local LEAD = "pomb_LEADtoken0123456789"
local ENV_TOKEN = "pomb_ENVtoken0123456789"
local FILE_TOKEN = "pomb_FILEtoken0123456789"
local LEAD_NAME = "dotfiles/lead/1"
local ROLE_ID = "role-scout"
local NEW_ID = "abcdef12-0000-4000-8000-000000000001"
local CODE = "ABCD-EFGH"
local PAGE = "<html><body>That code is no longer waiting for approval.</body></html>"

local function user_config(url)
    return table.concat({
        "[board.pomb]",
        `url = "{url}"`,
        'token = "pass:secrets/worker/token/pomb"',
        'lead_token = "pass:secrets/lead/token/pomb"',
        "",
    }, "\n")
end

local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

---Lay out a project and a home on a fake Pomb, with the worker and lead tokens in the stub store.
local function sandbox(backend)
    local config = table.concat({
        "[board]",
        `backend = "{backend or "pomb"}"`,
        'name = "dotfiles"',
        "",
    }, "\n")
    local root = support.sandbox({ [".dev/config.toml"] = config }, {})
    local home = support.tempdir()
    local server = support.fake_http({})
    assert(fs.mkdir(`{home}/.config/dev`, { parents = true }))
    assert(fs.write(`{home}/.config/dev/config.toml`, user_config(server.url)))

    -- Stub the credential helpers so the worker and the lead each find their own token
    executable(`{root}/bin/security`, table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))
    support.gpg_stub(
        root,
        table.concat({
            `case "$*" in *lead*) echo "{LEAD}" ;; *) echo "{WORKER}" ;; esac`,
        }, "\n")
    )
    return { root = root, home = home, server = server }
end

---Answer the role, board, whoami and approval routes, with the routes a test gives going first.
local function serve(box, first, opted_in)
    local routes = {}
    for _, route in ipairs(first or {}) do
        routes[#routes + 1] = route
    end
    local whoami = `\{"role_name":null,"issues_roots":{tostring(opted_in ~= false)}}`
    local board_list = '[{"id":"board-1","name":"dotfiles"},{"id":"board-2","name":"plans"}]'
    local made =
        `\{"id":"{NEW_ID}","name":"scout","permissions":["tasks.read"],"all":false,"boards":[]}`
    local fallback = {
        { path = "/api/v1/auth/whoami", body = whoami },
        {
            method = "GET",
            path = ROLES,
            body = `[\{"id":"{ROLE_ID}","name":"scout"}]`,
        },
        { method = "POST", path = ROLES, body = made },
        { method = "GET", path = pombroles.BOARDS_PATH, body = board_list },
        { method = "PUT", path = `{ROLES}/{ROLE_ID}/boards/*`, body = made },
        { method = "POST", path = pombroles.DEVICE_APPROVE_PATH, body = "<html>approved</html>" },
    }
    for _, route in ipairs(fallback) do
        routes[#routes + 1] = route
    end
    box.server:set(routes)
end

local function run(box, args, opts)
    opts = opts or {}
    local env = {
        HOME = box.home,
        ROOT = box.root,
        XDG_STATE_HOME = `{box.home}/state`,
        XDG_RUNTIME_DIR = "",
        CI = "",
        DEV_AGENT = opts.agent or LEAD_NAME,
        DEV_PASS_LOCK = `{box.root}/pass.lock`,
    }
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end
    return support.dev(box.root, args, { env = env })
end

local function requests(box)
    return box.server:requests()
end

local function occurrences(text, word)
    local count, at = 0, 1
    while true do
        local from, to = text:find(word, at, true)
        if not from then
            return count
        end
        count, at = count + 1, to + 1
    end
end

local function has(text, word)
    return text:find(word, 1, true) ~= nil
end

local function refusing(status, body, extra)
    local route = { status = status, body = body }
    for key, value in pairs(extra) do
        route[key] = value
    end
    return route
end

test("role add posts the name and every permission and prints the new role", function()
    -- Make the role with two permissions
    local box = sandbox()
    serve(box)
    local out, code = run(box, {
        "board",
        "role",
        "add",
        "scout",
        "--permission",
        "tasks.read",
        "--permission",
        "comments.add",
    })

    -- Check the one POST carries the name and both permissions in order
    eq(code, 0, out)
    eq(out, "added role scout abcdef12\n")
    local calls = requests(box)
    eq(occurrences(calls, `POST {ROLES} body=`), 1, calls)
    ok(has(calls, '"name":"scout"'), calls)
    ok(has(calls, '"permissions":["tasks.read","comments.add"]'), calls)
end)

test(
    "role add sends the configured token even with DEV_BOARD_TOKEN and a role token file",
    function()
        -- Leave a role token file for the agent and set the issued token variable
        local box = sandbox()
        serve(box)
        local previous_state = os.getenv("XDG_STATE_HOME")
        local previous_runtime = os.getenv("XDG_RUNTIME_DIR")
        os.setenv("XDG_RUNTIME_DIR", "")
        os.setenv("XDG_STATE_HOME", `{box.home}/state`)
        local written = tokenfile.write(LEAD_NAME, FILE_TOKEN, 4102444800)
        os.setenv("XDG_STATE_HOME", previous_state)
        os.setenv("XDG_RUNTIME_DIR", previous_runtime)
        ok(written, "the token file was not written")

        -- Make a role and read what Pomb was sent
        local out, code = run(box, {
            "board",
            "role",
            "add",
            "scout",
            "--permission",
            "tasks.read",
        }, { env = { DEV_BOARD_TOKEN = ENV_TOKEN } })
        eq(code, 0, out)
        local calls = requests(box)
        ok(has(calls, `Bearer {WORKER}`), calls)
        eq(has(calls, ENV_TOKEN), false, calls)
        eq(has(calls, FILE_TOKEN), false, calls)
        eq(has(calls, LEAD), false, calls)
    end
)

test("role add names the code of each refusal and the message of a 400", function()
    -- Refuse the create with each code Pomb answers
    local box = sandbox()
    local cases = {
        {
            403,
            `\{"code":"{CODES.SESSION_REQUIRED}"}`,
            "Pomb refused to create the role scout with session_required: this token cannot do that, which needs the browser or a root token with the all grant.",
        },
        {
            403,
            `\{"code":"{CODES.EXCEEDS_GRANT}","message":"the token lacks tasks.edit_locked"}`,
            "Pomb refused to create the role scout with exceeds_grant: the request asks for more than this token holds (the token lacks tasks.edit_locked).",
        },
        {
            409,
            `\{"code":"{CODES.QUOTA_EXCEEDED}","message":"the account holds 100 roles already"}`,
            "Pomb refused to create the role scout with quota_exceeded: the account holds the most roles Pomb allows (the account holds 100 roles already).",
        },
        {
            400,
            '{"message":"unknown permission: nope."}',
            "Pomb refused to create the role scout: it answered 400, unknown permission: nope.",
        },
    }
    for _, case in ipairs(cases) do
        serve(box, { refusing(case[1], case[2], { method = "POST", path = ROLES }) })
        local out, status = run(box, {
            "board",
            "role",
            "add",
            "scout",
            "--permission",
            "tasks.read",
        })
        eq(status, 1, out)
        ok(has(out, case[3]), out)
    end
end)

test("role add exits 1 when Pomb answers with no role id", function()
    -- Answer the create with an object that has no id
    local box = sandbox()
    serve(box, { { method = "POST", path = ROLES, body = "{}" } })
    local out, code = run(box, { "board", "role", "add", "scout", "--permission", "tasks.read" })
    eq(code, 1, out)
    eq(has(out, "added role"), false, out)
end)

test("role grant puts one grant per board after finding the role and boards by name", function()
    -- Grant the role on two boards
    local box = sandbox()
    serve(box)
    local out, code = run(box, { "board", "role", "grant", "scout", "dotfiles", "plans" })

    -- Check each board got its own PUT and the output names each grant
    eq(code, 0, out)
    eq(out, "granted scout on dotfiles\ngranted scout on plans\n")
    local calls = requests(box)
    eq(occurrences(calls, `PUT {ROLES}/{ROLE_ID}/boards/board-1`), 1, calls)
    eq(occurrences(calls, `PUT {ROLES}/{ROLE_ID}/boards/board-2`), 1, calls)
    ok(has(calls, `Bearer {WORKER}`), calls)
end)

test("role grant exits 1 before any write for an unknown role or board", function()
    -- Name a role Pomb does not have
    local box = sandbox()
    serve(box)
    local out, code = run(box, { "board", "role", "grant", "ghost", "dotfiles" })
    eq(code, 1, out)
    ok(has(out, "Pomb has no agent role named ghost. The roles are scout."), out)
    eq(has(requests(box), "PUT "), false, requests(box))

    -- Name a board after a good one, which must not be granted either
    box = sandbox()
    serve(box)
    out, code = run(box, { "board", "role", "grant", "scout", "dotfiles", "nowhere" })
    eq(code, 1, out)
    ok(has(out, "Pomb has no board named nowhere."), out)
    eq(has(requests(box), "PUT "), false, requests(box))
    eq(has(out, "granted"), false, out)
end)

test("role grant names the code of each refusal and keeps the grants already made", function()
    -- Refuse the second board for a token without roles.grant
    local box = sandbox()
    local board_two = { method = "PUT", path = `{ROLES}/{ROLE_ID}/boards/board-2` }
    local denied = `\{"code":"{CODES.PERMISSION_DENIED}","permission":"roles.grant"}`
    serve(box, { refusing(403, denied, board_two) })
    local out, code = run(box, { "board", "role", "grant", "scout", "dotfiles", "plans" })
    eq(code, 1, out)
    ok(has(out, "granted scout on dotfiles"), out)
    ok(
        has(
            out,
            "Pomb refused to grant scout on plans with permission_denied: this token lacks the roles.grant permission."
        ),
        out
    )

    -- Refuse a board the token does not hold
    local exceeds =
        `\{"code":"{CODES.EXCEEDS_GRANT}","message":"the calling token does not hold board board-2"}`
    serve(box, { refusing(403, exceeds, board_two) })
    out, code = run(box, { "board", "role", "grant", "scout", "plans" })
    eq(code, 1, out)
    ok(
        has(
            out,
            "Pomb refused to grant scout on plans with exceeds_grant: the request asks for more than this token holds (the calling token does not hold board board-2)."
        ),
        out
    )

    -- Refuse a role that vanished between the lookup and the grant
    local vanished = `\{"code":"{CODES.UNKNOWN_ROLE}","message":"no such agent role"}`
    serve(box, { refusing(404, vanished, board_two) })
    out, code = run(box, { "board", "role", "grant", "scout", "plans" })
    eq(code, 1, out)
    ok(
        has(
            out,
            "Pomb refused to grant scout on plans with unknown_role: Pomb has no such role (no such agent role)."
        ),
        out
    )
end)

test("device approve posts the code and role id as a form once whoami shows the opt-in", function()
    -- Approve a pairing as the role
    local box = sandbox()
    serve(box)
    local out, code = run(box, { "board", "device", "approve", CODE, "--role", "scout" })

    -- Check the form went out after whoami was read
    eq(code, 0, out)
    eq(out, `approved {CODE} as scout\n`)
    local calls = requests(box)
    local asked = calls:find("GET /api/v1/auth/whoami", 1, true)
    local posted = calls:find(`POST {pombroles.DEVICE_APPROVE_PATH}`, 1, true)
    ok(asked and posted and asked < posted, calls)
    ok(has(calls, `body=user_code={CODE}&role_id={ROLE_ID}`), calls)
    ok(has(calls, "Content-Type: application/x-www-form-urlencoded"), calls)
    ok(has(calls, `Bearer {WORKER}`), calls)
end)

test("device approve without the opt-in names the browser and sends no approval", function()
    -- Show a token that lacks issues_roots
    local box = sandbox()
    serve(box, nil, false)
    local out, code = run(box, { "board", "device", "approve", CODE, "--role", "scout" })

    -- Check dev stopped after whoami
    eq(code, 1, out)
    ok(has(out, "lacks the issues_roots opt-in"), out)
    ok(has(out, "Approve the pairing in the browser"), out)
    eq(has(requests(box), "POST "), false, requests(box))
end)

test("device approve names the code of a refusal and never prints the 400 page", function()
    -- Refuse the approval for a token that needs the browser
    local box = sandbox()
    local approve = { method = "POST", path = pombroles.DEVICE_APPROVE_PATH }
    serve(box, { refusing(403, `\{"code":"{CODES.SESSION_REQUIRED}"}`, approve) })
    local out, code = run(box, { "board", "device", "approve", CODE, "--role", "scout" })
    eq(code, 1, out)
    ok(
        has(
            out,
            "Pomb refused to approve the pairing with session_required: this token cannot do that, which needs the browser or a root token with the all grant."
        ),
        out
    )

    -- Refuse it with the HTML page the browser form answers with
    serve(box, { refusing(400, PAGE, approve) })
    out, code = run(box, { "board", "device", "approve", CODE, "--role", "scout" })
    eq(code, 1, out)
    ok(has(out, "Pomb refused to approve the pairing with 400"), out)
    ok(has(out, "a page that dev does not print"), out)
    eq(has(out, "<html"), false, out)
    eq(has(out, "no longer waiting"), false, out)

    -- Refuse it with a 400 that says why in JSON
    serve(box, { refusing(400, '{"message":"the code expired."}', approve) })
    out, code = run(box, { "board", "device", "approve", CODE, "--role", "scout" })
    eq(code, 1, out)
    ok(has(out, "Pomb refused to approve the pairing: it answered 400, the code expired."), out)
    eq(has(out, "a page that dev does not print"), false, out)
end)

test("device approve exits 1 before any approval for an unknown role", function()
    -- Name a role Pomb does not have
    local box = sandbox()
    serve(box)
    local out, code = run(box, { "board", "device", "approve", CODE, "--role", "ghost" })
    eq(code, 1, out)
    ok(has(out, "Pomb has no agent role named ghost. The roles are scout."), out)
    eq(has(requests(box), "POST "), false, requests(box))
end)

local COMMANDS = {
    { "board", "role", "add", "scout", "--permission", "tasks.read" },
    { "board", "role", "grant", "scout", "dotfiles" },
    { "board", "device", "approve", CODE, "--role", "scout" },
}

test("the role and device commands refuse a non-lead agent and send no request", function()
    -- Run each command as an implementer
    local box = sandbox()
    serve(box)
    for _, args in ipairs(COMMANDS) do
        local out, code = run(box, args, { agent = "dotfiles/implementer/1" })
        eq(code, 1, out)
        ok(has(out, "Only the lead"), out)
        eq(requests(box), "")
    end
end)

test("the role and device commands refuse a local board and send no request", function()
    -- Run each command as the lead on a local board
    local box = sandbox("local")
    serve(box)
    for _, args in ipairs(COMMANDS) do
        local out, code = run(box, args)
        eq(code, 1, out)
        ok(has(out, "A local board has no agent roles or device pairings."), out)
        eq(requests(box), "")
    end
end)

test(
    "a missing permission, role, board or a bad code is a usage error and sends no request",
    function()
        -- Leave out what each command needs
        local box = sandbox()
        serve(box)
        local bad = {
            { "board", "role", "add", "scout" },
            { "board", "role", "add", "--permission", "tasks.read" },
            { "board", "role", "grant", "scout" },
            { "board", "device", "approve", CODE },
            { "board", "device", "approve", "--role", "scout" },
            { "board", "device", "approve", "AB CD&x", "--role", "scout" },
        }
        for _, args in ipairs(bad) do
            local out, code = run(box, args)
            eq(code, 2, out)
            eq(requests(box), "")
        end
    end
)
