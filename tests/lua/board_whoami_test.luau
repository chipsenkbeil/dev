--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local tokenfile = require("@dev/board/tokenfile")
local support = require("./support")

local function secret(entry: string): string
    return `pomb_{entry}token0123456789`
end
local SEAT = "code"
local WORKER = secret("pomb")
local ISSUED = "pomb_ISSUEDtoken0123456789"
local FILED = "pomb_FILEDtoken0123456789"
local EXPIRES = 4102444800
local function user_config(url: string, settings: { string }?): string
    local lines = {
        "[board.pomb]",
        `url = "{url}"`,
        'token = "pass:secrets/worker/token/pomb"',
    }
    for _, key in ipairs(settings or {}) do
        lines[#lines + 1] = `{key} = "pass:secrets/{key}"`
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end
local ROLE_WHO = '{"kind":"token","name":"dotfiles/implementer/72f0e012/1","scope":"write",'
    .. '"expires_at":'
    .. EXPIRES
    .. ',"handle":"me","role_name":"implementer","label":"agent-3",'
    .. '"parent_token":{"id":"tok-lead","name":"dotfiles/lead/82f0e002/1"},'
    .. '"permissions":["cards.read","cards.write"],'
    .. '"drift":{"beyond":["cards.write","cards.bin"],"lacks":["cards.move"]},'
    .. '"boards":[{"id":"board-1","name":"dotfiles"},{"id":"board-2","name":"pomb"}]}'
local PLAIN_WHO = '{"kind":"token","name":"plain","scope":"read","expires_at":null,"handle":"me",'
    .. '"role_name":null,"label":null,"parent_token":null,"drift":null,'
    .. '"permissions":["cards.read"],"boards":"all"}'

local SERVERS = {}

local function sync(root)
    SERVERS[root]:set({
        {
            path = "/api/v1/auth/whoami",
            status = tonumber((fs.read(root .. "/who_status"))) or 200,
            body = fs.read(root .. "/who.json"),
        },
        { path = "*", body = "{}" },
    })
end

local function executable(path, body)
    assert(fs.write(path, body))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox(who, settings)
    -- Make a project on a Pomb board and a home that points at a server
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
        }, "\n"),
    }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    SERVERS[root] = support.fake_http({})
    assert(fs.write(home .. "/.config/dev/config.toml", user_config(SERVERS[root].url, settings)))

    -- Have the server say who the token is
    assert(fs.write(root .. "/who.json", who))

    -- Stub the keychain and the pass helper
    executable(root .. "/bin/security", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            [[printf 'pomb_%stoken0123456789\n' "$(basename "$2")"]],
            "",
        }, "\n")
    )
    return root, home
end

local function whoami(
    root: string,
    home: string,
    agent: string?,
    flags: { string }?,
    extra: { [string]: string }?
): (string, number)
    if SERVERS[root] then
        sync(root)
    end
    local argv = { "board", "whoami" }
    for _, flag in ipairs(flags or {}) do
        argv[#argv + 1] = flag
    end
    local env = {
        HOME = home,
        ROOT = root,
        XDG_STATE_HOME = home .. "/state",
        XDG_RUNTIME_DIR = "",
        CI = "",
        DEV_AGENT = agent or "",
        DEV_PASS_LOCK = root .. "/pass.lock",
    }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return support.dev(root, argv, { env = env })
end

testing.test(
    "whoami-fields prints the name, kind, scope, role, label, issuer and expiry",
    function()
        -- Serve a token whose role and label the output must show
        local root, home = sandbox(ROLE_WHO)

        -- Ask who the token is
        local out, code = whoami(root, home)
        testing.ok(code == 0, out)
        testing.ok(
            SERVERS[root]:requests():find("/api/v1/auth/whoami", 1, true),
            SERVERS[root]:requests()
        )

        -- Print each field
        testing.ok(out:find("name: dotfiles/implementer/72f0e012/1\n", 1, true), out)
        testing.ok(out:find("kind: token\n", 1, true), out)
        testing.ok(out:find("scope: write\n", 1, true), out)
        testing.ok(out:find("role: implementer\n", 1, true), out)
        testing.ok(out:find("label: agent-3\n", 1, true), out)
        testing.ok(out:find("issuer: dotfiles/lead/82f0e002/1\n", 1, true), out)
        testing.ok(out:find("expires: 2100-01-01T00:00:00Z\n", 1, true), out)
    end
)

testing.test(
    "whoami-norole prints none for the role, label and issuer of a token with no role",
    function()
        local root, home = sandbox(PLAIN_WHO)
        local out, code = whoami(root, home)
        testing.ok(code == 0, out)
        testing.ok(out:find("role: none\n", 1, true), out)
        testing.ok(out:find("label: none\n", 1, true), out)
        testing.ok(out:find("issuer: none\n", 1, true), out)
        testing.ok(out:find("expires: never\n", 1, true), out)
    end
)

testing.test("whoami-silent prints the boards and permissions and never the token", function()
    -- Print the boards and permissions of a role token
    local root, home = sandbox(ROLE_WHO)
    local out, code = whoami(root, home)
    testing.ok(code == 0, out)
    testing.ok(out:find("boards: dotfiles, pomb\n", 1, true), out)
    testing.ok(out:find("permissions: cards.read, cards.write", 1, true), out)
    testing.eq(out:find(WORKER, 1, true), nil, out)
    testing.eq(out:find(WORKER, 1, true), nil, out)

    -- Print all boards for a token that spans them
    root, home = sandbox(PLAIN_WHO)
    out, code = whoami(root, home)
    testing.ok(out:find("boards: all\n", 1, true), out)

    -- Refuse an expired token without printing it
    assert(fs.write(root .. "/who.json", '{"code":"token_expired","message":"' .. WORKER .. '"}'))
    assert(fs.write(root .. "/who_status", "401"))
    out, code = whoami(root, home)
    testing.ok(code == 1, out)
    testing.ok(out:find("expired", 1, true), out)
    testing.eq(out:find(WORKER, 1, true), nil, out)
end)

testing.test("whoami-drift prints the permissions beyond and lacking as the last line", function()
    local root, home = sandbox(ROLE_WHO)
    local out, code = whoami(root, home)
    testing.ok(code == 0, out)
    testing.ok(out:find("\ndrift: beyond cards.write, cards.bin; lacks cards.move\n?$"), out)
end)

testing.test("whoami-drift-none prints drift none with no role, no drift or empty lists", function()
    local empty = ROLE_WHO:gsub('"drift":{[^}]*},', '"drift":{"beyond":[],"lacks":[]},')
    local only = ROLE_WHO:gsub('"lacks":%["cards.move"%]', '"lacks":[]')
    for _, case in ipairs({
        { who = PLAIN_WHO, line = "\ndrift: none\n?$" },
        { who = empty, line = "\ndrift: none\n?$" },
        { who = only, line = "\ndrift: beyond cards.write, cards.bin\n?$" },
    }) do
        local root, home = sandbox(case.who)
        local out, code = whoami(root, home)
        testing.ok(code == 0, out)
        testing.ok(out:find(case.line), out)
    end
end)

testing.test(
    "whoami-setting names the setting each kind of agent read its credential from",
    function()
        for _, case in ipairs({
            { agent = "dotfiles/implementer/72f0e012", setting = "token", sent = WORKER },
            { agent = "dotfiles/lead", setting = "token", sent = WORKER },
            {
                agent = `dotfiles/{SEAT}-reviewer/72f0e012`,
                setting = "reviewer_token",
                sent = secret("reviewer_token"),
            },
            {
                agent = "dotfiles/test-reviewer/72f0e012",
                setting = "reviewer_token",
                sent = secret("reviewer_token"),
            },
            {
                agent = "dotfiles/verifier/72f0e012",
                setting = "verifier_token",
                sent = secret("verifier_token"),
            },
        }) do
            local root, home =
                sandbox(ROLE_WHO, { "reviewer_token", "verifier_token", "lead_token" })
            local out, code = whoami(root, home, case.agent)
            testing.eq(code, 0, out)
            testing.ok(
                out:find(`\nsetting: {case.setting}\ndrift:`, 1, true),
                `{case.agent}\n{out}`
            )
            testing.ok(
                SERVERS[root]:requests():find(`Bearer {case.sent}`, 1, true),
                SERVERS[root]:requests()
            )
        end
    end
)

testing.test("whoami-issued names DEV_BOARD_TOKEN or the role token file as the source", function()
    -- Read an issued token from the environment
    local root, home = sandbox(ROLE_WHO)
    local out, code =
        whoami(root, home, "dotfiles/implementer/72f0e012", nil, { DEV_BOARD_TOKEN = ISSUED })
    testing.eq(code, 0, out)
    testing.ok(out:find("\nsetting: DEV_BOARD_TOKEN\ndrift:", 1, true), out)
    testing.ok(SERVERS[root]:requests():find(`Bearer {ISSUED}`, 1, true), SERVERS[root]:requests())

    -- Read the token file of the agent
    root, home = sandbox(ROLE_WHO)
    local agent = "dotfiles/implementer/72f0e012"
    local previous_state = dev_os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = dev_os.getenv("XDG_RUNTIME_DIR") or ""
    dev_os.setenv("XDG_RUNTIME_DIR", "")
    dev_os.setenv("XDG_STATE_HOME", home .. "/state")
    local written = tokenfile.write(agent, FILED, EXPIRES)
    dev_os.setenv("XDG_STATE_HOME", previous_state)
    dev_os.setenv("XDG_RUNTIME_DIR", previous_runtime)
    assert(written, "token file not written")
    out, code = whoami(root, home, agent)
    testing.eq(code, 0, out)
    testing.ok(out:find("\nsetting: role token file\ndrift:", 1, true), out)
    testing.ok(SERVERS[root]:requests():find(`Bearer {FILED}`, 1, true), SERVERS[root]:requests())
end)

testing.test("whoami-credential reads the named setting whatever the agent is called", function()
    for _, case in ipairs({
        { name = "worker", setting = "token", sent = WORKER },
        { name = "lead", setting = "lead_token", sent = secret("lead_token") },
        { name = "reviewer", setting = "reviewer_token", sent = secret("reviewer_token") },
        { name = "verifier", setting = "verifier_token", sent = secret("verifier_token") },
    }) do
        local root, home = sandbox(ROLE_WHO, { "reviewer_token", "verifier_token", "lead_token" })
        local out, code = whoami(root, home, "dotfiles/lead", { "--credential", case.name })
        testing.eq(code, 0, `{case.name}\n{out}`)
        testing.ok(out:find(`\nsetting: {case.setting}\ndrift:`, 1, true), out)
        testing.ok(
            SERVERS[root]:requests():find(`Bearer {case.sent}`, 1, true),
            SERVERS[root]:requests()
        )
    end
end)

testing.test("whoami-credential sends the named token even for an issued one", function()
    local root, home = sandbox(ROLE_WHO, { "reviewer_token" })
    local out, code = whoami(
        root,
        home,
        "dotfiles/implementer/72f0e012",
        { "--credential", "reviewer" },
        { DEV_BOARD_TOKEN = ISSUED }
    )
    testing.eq(code, 0, out)
    testing.ok(out:find("\nsetting: reviewer_token\ndrift:", 1, true), out)
    testing.eq(SERVERS[root]:requests():find(`Bearer {ISSUED}`, 1, true), nil)
end)

testing.test(
    "whoami-credential-lead refuses a name that is not a lead without a request",
    function()
        local root, home = sandbox(ROLE_WHO, { "lead_token" })
        local out, code =
            whoami(root, home, "dotfiles/implementer/72f0e012", { "--credential", "lead" })
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead shows the lead credential.", 1, true), out)
        testing.eq(SERVERS[root]:requests():find("/api/v1/auth/whoami", 1, true), nil)
    end
)

testing.test("whoami-credential-unset names the setting and exits 1 without a request", function()
    for _, case in ipairs({
        { name = "lead", setting = "lead_token" },
        { name = "reviewer", setting = "reviewer_token" },
        { name = "verifier", setting = "verifier_token" },
    }) do
        local root, home = sandbox(ROLE_WHO)
        local out, code = whoami(root, home, "dotfiles/lead", { "--credential", case.name })
        testing.eq(code, 1, out)
        testing.ok(
            out:find("`" .. case.setting .. "` setting of `[board.pomb]` is not set", 1, true),
            out
        )
        testing.eq(SERVERS[root]:requests():find("/api/v1/auth/whoami", 1, true), nil)
    end
end)

testing.test("whoami-credential-unknown is refused with a sentence listing the four", function()
    local root, home = sandbox(ROLE_WHO, { "lead_token" })
    local out, code = whoami(root, home, "dotfiles/lead", { "--credential", "admin" })
    testing.eq(code, 2, out)
    testing.ok(out:find("The names are worker, lead, reviewer and verifier.", 1, true), out)
    testing.eq(SERVERS[root]:requests():find("/api/v1/auth/whoami", 1, true), nil)
end)

testing.test(
    "whoami-credential-local says a local board holds no credential for both forms",
    function()
        local root = support.sandbox({
            [".dev/config.toml"] = table.concat({
                "[board]",
                'backend = "local"',
                'name = "dotfiles"',
                "",
            }, "\n"),
        }, {})
        local home = support.tempdir()
        for _, flags in ipairs({ {}, { "--credential", "lead" } }) do
            local out, code = whoami(root, home, "", flags)
            testing.eq(code, 1, out)
            testing.ok(out:find("This board holds no credential.", 1, true), out)
        end
    end
)
