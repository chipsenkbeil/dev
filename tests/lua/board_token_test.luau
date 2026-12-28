--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local leadlog = require("@dev/board/leadlog")
local review = require("@dev/board/review")
local tokenfile = require("@dev/board/tokenfile")
local tokenorder = require("@dev/board/tokenorder")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local check = require("@dev/board/check")
local hash = require("@dev/hash")
local support = require("./support")

local LEAD = "pomb_LEADtoken0123456789"
local WORKER = "pomb_WORKERtoken0123456789"
local RAW = "pomb_ROLEtoken0123456789"
local STANDING = "pomb_STANDINGtoken0123456789"
local VERIFIER_STANDING = "pomb_VERIFIERSTANDINGtoken0123"
local ENV_TOKEN = "pomb_ENVtoken0123456789"
local LOG_ID = "99999999-1111-4111-8111-111111111111"
local NAME = "dotfiles/implementer/72f0e012/1"
local EXPIRES = 4102444800
local ROLE = "implementer"
local ROLES = '[{"id":"role-impl","name":"' .. ROLE .. '"},{"id":"role-rev","name":"reviewer"}]'
local CREATED = '{"name":"'
    .. NAME
    .. '","role_name":"'
    .. ROLE
    .. '","label":"agent-3","expires_at":'
    .. EXPIRES
    .. ',"raw_token":"'
    .. RAW
    .. '"}'
local function user_config(url, extra)
    local lines = {
        "[board.pomb]",
        'url = "' .. url .. '"',
        'token = "pass:secrets/worker/token/pomb"',
        'lead_token = "pass:secrets/lead/token/pomb"',
    }
    for _, line in ipairs(extra or {}) do
        lines[#lines + 1] = line
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

local function token_text(token, expires)
    return table.concat({ token, expires, "" }, "\n")
end

---Return the file text of a token minted for the implementer role, with the role on line three.
local function role_text(token, expires)
    return table.concat({ token, expires, ROLE, "" }, "\n")
end

local SERVERS = {}
local URLS = {}

---Make the server answer the way the old curl stub answered, from the control files in `root`.
local function sync(root, swap_to)
    -- Treat a missing control file as the test not asking for that route
    local function control(name)
        return fs.read(root .. "/" .. name)
    end

    -- Refuse every request when the test asks for it
    local routes = {}
    if fs.exists(root .. "/refuse") then
        routes[#routes + 1] = { path = "*", status = 401, body = '{"message":"bad"}' }
    end

    -- Expire the token the test names and optionally swap the token file
    local expire = control("expire")
    if expire then
        local route = {
            path = "*",
            status = 401,
            body = '{"code":"token_expired","message":"expired"}',
            contains = expire,
        }
        if fs.exists(root .. "/swap") and swap_to then
            route.copy = root .. "/swap>" .. swap_to
        end
        routes[#routes + 1] = route
    end

    -- Route the child token endpoints from the control files
    local children_status = tonumber((control("children_status"))) or 200
    local revoke = control("revoke.json") or "{}"
    local listing = control("list.json")
    local created = control("children.json") or ""
    routes[#routes + 1] = {
        path = "/api/v1/auth/tokens/children/*",
        status = tonumber((control("revoke_status"))) or 200,
        body = revoke,
    }
    routes[#routes + 1] = {
        method = "GET",
        path = "/api/v1/auth/tokens/children",
        status = children_status,
        body = listing or created,
    }
    routes[#routes + 1] = {
        method = "POST",
        path = "/api/v1/auth/tokens/children",
        status = tonumber((control("post_status"))) or children_status,
        body = created,
    }

    -- Answer the board, whoami and role routes with fixed bodies
    local plain = {
        { "/api/boards", '[{"id":"board-1","name":"dotfiles","archived":false}]' },
        {
            "/api/boards/board-1",
            '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":[{"id":"c1","name":"Ready"},{"id":"c2","name":"Done","is_done":true}]}',
        },
        { "/api/v1/auth/whoami", '{"role_name":null}' },
        { "/api/v1/agent-roles", control("roles.json") or "[]" },
        {
            "/api/boards/board-1/tasks",
            control("tasks.json") or '{"items":[],"next_cursor":null}',
        },
    }
    routes[#routes + 1] = {
        path = "/api/tasks/" .. LOG_ID .. "/comments",
        status = control("log_refusal") and 500 or 200,
        body = control("log_refusal") and '{"message":"no comments"}' or "{}",
    }
    for _, entry in ipairs(plain) do
        routes[#routes + 1] = { path = entry[1], body = entry[2] }
    end
    routes[#routes + 1] =
        { method = "POST", path = "/api/tasks", body = '{"id":"' .. LOG_ID .. '"}' }

    -- Answer anything else with an empty object
    routes[#routes + 1] = { path = "*", body = "{}" }

    -- Rate limit the mint, once or for good, and the board list, when the test asks
    local limited = control("mint_429")
    if limited then
        local limit = {
            method = "POST",
            path = "/api/v1/auth/tokens/children",
            status = 429,
            headers = { `Retry-After: {control("mint_429_after") or "0"}` },
            body = '{"code":"rate_limited","message":"slow down"}',
        }
        if limited == "once" then
            limit.copy = SERVERS[root]:stage_copy("after_limit", routes)
        end
        table.insert(routes, 1, limit)
    end
    if fs.exists(root .. "/boards_429") then
        table.insert(routes, 1, {
            method = "GET",
            path = "/api/boards",
            status = 429,
            headers = { "Retry-After: 0" },
            body = '{"code":"rate_limited","message":"slow down"}',
        })
    end
    SERVERS[root]:set(routes)
end

---Read what Pomb was sent, the request lines with their headers.
local function requests(root)
    return SERVERS[root]:requests()
end

local function executable(path, body)
    assert(fs.write(path, body))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox()
    -- Sandbox the project on a pomb board served by a fake server
    local config = table.concat({
        "[board]",
        'backend = "pomb"',
        'name = "dotfiles"',
        "",
    }, "\n")
    local root = support.sandbox({
        [".dev/config.toml"] = config,
    }, {})
    local home = support.tempdir()
    SERVERS[root] = support.fake_http({})
    URLS[home] = SERVERS[root].url

    -- Give the user a config that points at the server and seed the control files
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(home .. "/.config/dev/config.toml", user_config(SERVERS[root].url)))
    assert(fs.write(root .. "/roles.json", ROLES))
    assert(fs.write(root .. "/children.json", CREATED))

    -- Stub the credential helpers so each role finds its own standing token
    executable(root .. "/bin/security", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))
    support.gpg_stub(
        root,
        table.concat({
            'printf "gpg %s\\n" "$*" >>"$ROOT/calls"',
            'case "$*" in *lead*) echo "'
                .. LEAD
                .. '" ;; *reviewer*) echo "'
                .. STANDING
                .. '" ;; *verifier*) echo "'
                .. VERIFIER_STANDING
                .. '" ;; *) echo "'
                .. WORKER
                .. '" ;; esac',
        }, "\n")
    )
    return root, home
end

local function dev(root, home, args, opts)
    -- Build the environment for the agent the test runs as
    opts = opts or {}
    local env = {
        HOME = home,
        ROOT = root,
        XDG_STATE_HOME = home .. "/state",
        XDG_RUNTIME_DIR = opts.runtime or "",
        CI = "",
        DEV_AGENT = opts.agent or "dotfiles/lead/1",
        DEV_PASS_LOCK = root .. "/pass.lock",
    }

    -- Let the test override any variable
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end

    -- Point the server at the control files and run dev
    sync(root, env.SWAPTO)
    return support.dev(root, args, { env = env })
end

local function read(root, name)
    return fs.read(root .. "/" .. name) or ""
end

---The last request the server logged, with its headers.
local function last(root)
    local entries = support.pomb_requests(SERVERS[root])
    return assert(entries[#entries], "no request logged").text
end

---The first request of a method the server logged, with its headers.
local function first_of(root, method)
    for _, entry in ipairs(support.pomb_requests(SERVERS[root])) do
        if entry.method == method then
            return entry.text
        end
    end
    error("no " .. method .. " request logged")
end

---Every request line without its body, so a token in a URL shows.
local function targets(root)
    return (requests(root):gsub(" body=[^\n]*", ""):gsub("\n  [^\n]*", ""))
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

local function mint(root, home, opts)
    return dev(
        root,
        home,
        { "board", "token", "mint", "--role", "implementer", "--as", NAME },
        opts
    )
end

local function token_files(dir)
    return fs.list(dir) or {}
end

local function mode_of(path)
    return bit32.band(fs.stat(path).mode, tonumber("777", 8))
end

test("token mint sends expires_in_hours 8 by default", function()
    local root, home = sandbox()
    local out, code = mint(root, home)
    eq(code, 0, out)
    ok(requests(root):find('"expires_in_hours":8', 1, true), requests(root))
end)

test("token mint --hours 3 sends 3 and --hours 9 is a usage error", function()
    -- Send an explicit lifetime through to Pomb
    local root, home = sandbox()
    local out, code = dev(
        root,
        home,
        { "board", "token", "mint", "--role", "implementer", "--as", NAME, "--hours", "3" }
    )
    eq(code, 0, out)
    ok(requests(root):find('"expires_in_hours":3', 1, true), requests(root))

    -- Refuse a lifetime outside 1 to 8 before any request
    root, home = sandbox()
    for _, bad in ipairs({ "9", "0", "x" }) do
        out, code = dev(
            root,
            home,
            { "board", "token", "mint", "--role", "implementer", "--as", NAME, "--hours", bad }
        )
        eq(code, 2, out)
        ok(out:find("--hours takes a whole number from 1 to 8", 1, true), out)
    end

    -- Make no call to Pomb for a refused lifetime
    eq(read(root, "calls"), "")
    eq(requests(root), "")
end)

test("token mint names --hours when Pomb refuses the lifetime", function()
    local root, home = sandbox()
    assert(fs.write(root .. "/children_status", "400"))
    assert(
        fs.write(
            root .. "/children.json",
            '{"message":"the owner allows this token\'s children 4 hours at most"}'
        )
    )
    local out, code = mint(root, home)
    eq(code, 1, out)
    ok(out:find("refused the lifetime", 1, true), out)
    ok(out:find("4 hours at most", 1, true), out)
    ok(out:find("--hours", 1, true), out)
end)

test("token-mint-issue finds the role id by name and issues the child as NAME", function()
    local root, home = sandbox()
    local out, code = mint(root, home)
    ok(code == 0, out)
    local calls = requests(root)
    ok(calls:find("/api/v1/agent-roles", 1, true), calls)
    ok(calls:find("POST /", 1, true), calls)
    ok(calls:find("/api/v1/auth/tokens/children", 1, true), calls)
    ok(calls:find('"role_id":"role-impl"', 1, true), calls)
    ok(calls:find('"name":"' .. NAME .. '"', 1, true), calls)
    ok(requests(root):find("Bearer " .. LEAD, 1, true), requests(root))
    eq(
        out,
        "minted role implementer as " .. NAME .. ", label agent-3, expires 2100-01-01T00:00:00Z\n"
    )
end)

test(
    "token-mint-lead-role mints a role token for a DEV_AGENT whose role segment is lead",
    function()
        local root, home = sandbox()
        local out, code = mint(root, home, { agent = "dotfiles/lead/82f0e002/1" })
        ok(code == 0, out)
        ok(requests(root):find("/api/v1/auth/tokens/children", 1, true), requests(root))
        ok(first_of(root, "POST"):find("Bearer " .. LEAD, 1, true), requests(root))
    end
)

test(
    "token-mint-silent never prints the token or puts it in a request line or a pass argument",
    function()
        -- Mint a token and look for the new secret in every output
        local root, home = sandbox()
        local out, code = mint(root, home)
        ok(code == 0, out)
        eq(out:find(RAW, 1, true), nil, out)
        eq(read(root, "calls"):find(RAW, 1, true), nil)
        eq(requests(root):find(RAW, 1, true), nil)
        eq(targets(root):find(RAW, 1, true), nil)

        -- Look for the lead token in the pass calls and the request lines
        eq(occurrences(read(root, "calls"), LEAD), 0)
        eq(occurrences(targets(root), LEAD), 0)

        -- Mint through a refusal that echoes the secret and look again
        assert(fs.write(root .. "/children_status", "409"))
        assert(fs.write(root .. "/children.json", '{"message":"' .. RAW .. '"}'))
        out = mint(root, home)
        eq(out:find(RAW, 1, true), nil, out)
    end
)

test("token-mint-file writes a 0600 file in a 0700 dir named by a hash of NAME", function()
    -- Mint with a runtime directory
    local root, home = sandbox()
    local runtime = root .. "/run"
    assert(fs.mkdir(runtime, { parents = true }))
    local out, code = mint(root, home, { runtime = runtime })
    ok(code == 0, out)

    -- Check the file sits under the runtime directory with the right modes and content
    local dir = runtime .. "/dev/tokens"
    local files = token_files(dir)
    eq(#files, 1)
    ok(files[1]:find("^%x+$") and #files[1] == 64, files[1])
    eq(files[1]:find("implementer", 1, true), nil)
    eq(mode_of(dir), tonumber("700", 8))
    eq(mode_of(dir .. "/" .. files[1]), tonumber("600", 8))
    eq(fs.read(dir .. "/" .. files[1]), role_text(RAW, EXPIRES))

    -- Mint without one and check the file sits under the state home
    root, home = sandbox()
    out, code = mint(root, home)
    ok(code == 0, out)
    dir = home .. "/state/dev/tokens"
    files = token_files(dir)
    eq(#files, 1)
    eq(mode_of(dir), tonumber("700", 8))
    eq(mode_of(dir .. "/" .. files[1]), tonumber("600", 8))
end)

test("a token file write that cannot make its directory returns the make reason", function()
    -- Point the token directories at a state home that holds a file where a directory goes
    local previous_state = dev_os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = dev_os.getenv("XDG_RUNTIME_DIR") or ""
    local state = support.tempdir()
    dev_os.setenv("XDG_RUNTIME_DIR", "")
    dev_os.setenv("XDG_STATE_HOME", state)
    assert(fs.write(state .. "/dev", "not a directory"))

    -- Write a token file
    local written, message, reason, detail = tokenfile.write(NAME, RAW, EXPIRES)
    local dir = tokenfile.dir()

    -- Restore the environment and check the reason names the directory
    dev_os.setenv("XDG_STATE_HOME", previous_state)
    dev_os.setenv("XDG_RUNTIME_DIR", previous_runtime)
    eq({ written, message, reason, detail }, { nil, nil, board.FileReason.MAKE_DIR, dir })
end)

test("token-mint-write-failure revokes the token it just issued", function()
    -- Block the state directory and list the child Pomb would issue
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state", { parents = true }))
    assert(fs.write(home .. "/state/dev", "not a directory"))
    assert(fs.write(root .. "/list.json", '[{"id":"tok-child-9","name":"' .. NAME .. '"}]'))

    -- Mint and see the failure with the revoke note
    local out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("Cannot make ", 1, true), out)
    ok(out:find("The token was revoked.", 1, true), out)
    eq(out:find("..", 1, true), nil, out)

    -- Check Pomb was asked to delete the child and never saw the secret
    local calls = requests(root)
    ok(calls:find("DELETE /", 1, true), calls)
    ok(calls:find("/api/v1/auth/tokens/children/tok-child-9 body=", 1, true), calls)
    eq(requests(root):find(RAW, 1, true), nil)
end)

test("token-mint-write-none says Pomb listed no token to revoke", function()
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state", { parents = true }))
    assert(fs.write(home .. "/state/dev", "not a directory"))
    assert(fs.write(root .. "/list.json", "[]"))
    local out, code = mint(root, home)
    eq(code, 1)
    ok(out:find("Cannot make ", 1, true), out)
    ok(out:find("Pomb listed no token to revoke.", 1, true), out)
    eq(requests(root):find("DELETE /", 1, true), nil)
    eq(out:find(RAW, 1, true), nil, out)
end)

test("token-mint-write-and-delete-both-fail names the revoke once", function()
    -- Resolve the token file path under the sandbox state home
    local root, home = sandbox()
    local previous_state = dev_os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = dev_os.getenv("XDG_RUNTIME_DIR") or ""
    dev_os.setenv("XDG_RUNTIME_DIR", "")
    dev_os.setenv("XDG_STATE_HOME", home .. "/state")
    local path = assert(tokenfile.path(NAME))
    dev_os.setenv("XDG_STATE_HOME", previous_state)
    dev_os.setenv("XDG_RUNTIME_DIR", previous_runtime)

    -- Block both the write and the delete of the token file
    assert(fs.mkdir(path, { parents = true }))
    assert(fs.write(path .. "/held", "x"))
    assert(fs.mkdir(path .. ".new"))
    assert(fs.write(root .. "/list.json", '[{"id":"tok-child-9","name":"' .. NAME .. '"}]'))

    -- Mint and name the revoke once, never claiming the token stays issued
    local out, code = mint(root, home)
    eq(code, 1)
    ok(
        out:find(
            "Cannot write " .. path .. ". Revoked the token. Cannot delete " .. path .. ".",
            1,
            true
        ),
        out
    )
    eq(out:find("stays issued", 1, true), nil, out)
    ok(requests(root):find("DELETE /", 1, true), requests(root))
    eq(out:find(RAW, 1, true), nil, out)
end)

test("token-mint-write-stays says the token stays issued when the revoke fails", function()
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state", { parents = true }))
    assert(fs.write(home .. "/state/dev", "not a directory"))
    assert(fs.write(root .. "/list.json", '[{"id":"tok-child-9","name":"' .. NAME .. '"}]'))
    assert(fs.write(root .. "/revoke_status", "403"))
    assert(fs.write(root .. "/revoke.json", '{"code":"permission_denied","message":"no"}'))
    local out, code = mint(root, home)
    eq(code, 1)
    ok(out:find("Cannot make ", 1, true), out)
    ok(out:find("The token stays issued. ", 1, true), out)
    eq(out:find("The token was revoked.", 1, true), nil, out)
    ok(requests(root):find("DELETE /", 1, true), requests(root))
    eq(out:find(RAW, 1, true), nil, out)
end)

test("token-read-junk returns the not-a-token-file reason and the path", function()
    -- Point the token directories at a fresh state home
    local previous_state = dev_os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = dev_os.getenv("XDG_RUNTIME_DIR") or ""
    dev_os.setenv("XDG_RUNTIME_DIR", "")
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Read a token file that holds only junk
    assert(fs.mkdir(tokenfile.dir(), { parents = true }))
    local path = assert(tokenfile.path(NAME))
    assert(fs.write(path, "junk\n"))
    local found, message, reason, detail = tokenfile.read(NAME)

    -- Restore the environment and check the reason names the path
    dev_os.setenv("XDG_STATE_HOME", previous_state)
    dev_os.setenv("XDG_RUNTIME_DIR", previous_runtime)
    eq({ found, message, reason, detail }, { nil, nil, board.FileReason.NOT_TOKEN_FILE, path })
end)

test("token-mint-sweep deletes expired token files and keeps live ones", function()
    -- Leave an expired token file and a live one in the token directory
    local root, home = sandbox()
    local dir = home .. "/state/dev/tokens"
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(dir .. "/expired", token_text("pomb_OLD0123456789", 1)))
    assert(fs.write(dir .. "/live", token_text("pomb_LIVE0123456789", EXPIRES)))

    -- Mint a new token
    local out, code = mint(root, home)
    ok(code == 0, out)

    -- Check only the expired file was swept
    eq(fs.exists(dir .. "/expired"), false)
    eq(fs.exists(dir .. "/live"), true)
    eq(#token_files(dir), 2)
end)

test("token-status-counts counts files near expiry and expired, and names no token", function()
    local root, home = sandbox()
    local dir = home .. "/state/dev/tokens"
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(dir .. "/expired", token_text("pomb_OLD0123456789", 1)))
    assert(fs.write(dir .. "/soon", token_text("pomb_SOON0123456789", os.time() + 600)))
    assert(fs.write(dir .. "/live", token_text("pomb_LIVE0123456789", EXPIRES)))
    local out, code = dev(root, home, { "board", "status" })
    ok(code == 0, out)
    ok(out:find("tokens: 1 expire within an hour, 1 expired", 1, true), out)
    eq(out:find("pomb_", 1, true), nil, out)
end)

test("token-status-quiet prints no tokens line when every file is live", function()
    local root, home = sandbox()
    local dir = home .. "/state/dev/tokens"
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(dir .. "/live", token_text("pomb_LIVE0123456789", EXPIRES)))
    local out, code = dev(root, home, { "board", "status" })
    ok(code == 0, out)
    eq(out:find("tokens:", 1, true), nil, out)
end)

test("token-mint-refused shows an unknown role, exceeds_grant and a taken name in words", function()
    -- Refuse a role that Pomb does not list and name the roles it does
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "token", "mint", "--role", "ghost", "--as", NAME })
    ok(code == 1, out)
    ok(out:find("no agent role named ghost", 1, true), out)
    ok(out:find("implementer, reviewer", 1, true), out)

    -- Show an unknown_role refusal in words
    assert(fs.write(root .. "/children_status", "400"))
    assert(
        fs.write(root .. "/children.json", '{"code":"unknown_role","message":"no such agent role"}')
    )
    out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("no agent role named implementer", 1, true), out)

    -- Show an exceeds_grant refusal in words
    assert(fs.write(root .. "/children_status", "403"))
    assert(fs.write(root .. "/children.json", '{"code":"exceeds_grant","message":"tasks.bin"}'))
    out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("cannot issue the implementer role", 1, true), out)
    ok(out:find("tasks.bin", 1, true), out)

    -- Show a taken name in words and write no token file
    assert(fs.write(root .. "/children_status", "409"))
    assert(
        fs.write(
            root .. "/children.json",
            '{"message":"another token of the account has that name"}'
        )
    )
    out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("Another token already has the name " .. NAME, 1, true), out)
    eq(fs.exists(home .. "/state/dev/tokens"), false)

    -- Leave minting to the lead
    out, code = mint(root, home, { agent = "dotfiles/implementer/other/1" })
    ok(code == 1, out)
    ok(out:find("Only the lead mints a role token", 1, true), out)

    -- Require a name to mint as
    out, code = dev(root, home, { "board", "token", "mint", "--role", "implementer" })
    ok(code == 2, out)
end)

local function minted()
    local root, home = sandbox()
    local out, code = mint(root, home)
    ok(code == 0, out)
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))
    assert(fs.write(SERVERS[root].log, ""))
    return root, home
end

test("token-lookup-order reads DEV_BOARD_TOKEN, then the file for DEV_AGENT, then pass", function()
    -- Prefer the environment token over the agent's file
    local root, home = minted()
    local out, code = dev(root, home, { "board", "boards" }, {
        agent = NAME,
        env = { DEV_BOARD_TOKEN = ENV_TOKEN },
    })
    ok(code == 0, out)
    ok(last(root):find("Bearer " .. ENV_TOKEN, 1, true), requests(root))
    eq(requests(root):find(RAW, 1, true), nil)
    eq(occurrences(read(root, "calls"), "gpg read"), 0)

    -- Read the agent's own file when there is no environment token
    assert(fs.write(SERVERS[root].log, ""))
    out, code = dev(root, home, { "board", "boards" }, { agent = NAME })
    ok(code == 0, out)
    ok(last(root):find("Bearer " .. RAW, 1, true), requests(root))
    eq(occurrences(read(root, "calls"), "gpg read"), 0)

    -- Fall back to the worker token for an agent with no file
    assert(fs.write(SERVERS[root].log, ""))
    out, code = dev(root, home, { "board", "boards" }, { agent = "dotfiles/implementer/other/1" })
    ok(code == 0, out)
    ok(last(root):find("Bearer " .. WORKER, 1, true), requests(root))

    -- Fall back to the worker token for the default agent
    assert(fs.write(SERVERS[root].log, ""))
    out, code = dev(root, home, { "board", "boards" })
    ok(code == 0, out)
    ok(last(root):find("Bearer " .. WORKER, 1, true), requests(root))
end)

test("token-lookup-refused never retries a refused file token with pass", function()
    -- Make Pomb refuse every request
    local root, home = minted()
    assert(fs.write(root .. "/refuse", ""))

    -- Call with the file token and check pass is never tried
    local out, code = dev(root, home, { "board", "boards" }, { agent = NAME })
    ok(code == 1, out)
    ok(out:find("role token file for DEV_AGENT was refused", 1, true), out)
    eq(occurrences(read(root, "calls"), "gpg read"), 0)
    eq(out:find(RAW, 1, true), nil, out)
    eq(read(root, "calls"):find(RAW, 1, true), nil)
    eq(targets(root):find(RAW, 1, true), nil)

    -- Expire the file token and call again
    assert(fs.remove(root .. "/refuse"))
    local dir = home .. "/state/dev/tokens"
    assert(fs.write(dir .. "/" .. token_files(dir)[1], token_text(RAW, 1)))
    out, code = dev(root, home, { "board", "boards" }, { agent = NAME })
    ok(code == 1, out)
    ok(out:find("expired", 1, true), out)
    eq(occurrences(read(root, "calls"), "gpg read"), 0)
end)

test("token-dir-relative writes the token file under the state home", function()
    local root, home = sandbox()
    local out, code = mint(root, home, { runtime = "relative/run" })
    ok(code == 0, out)
    eq(#token_files(home .. "/state/dev/tokens"), 1)
    eq(fs.exists(root .. "/relative"), false)
end)

local CHILD_ID = "tok-child-7"

local function revoke(root, home, opts)
    return dev(root, home, { "board", "token", "revoke", "--as", NAME }, opts)
end

local function listed(root, name)
    assert(
        fs.write(
            root .. "/children.json",
            '[{"id":"tok-other","name":"dotfiles/reviewer/other/1"},{"id":"'
                .. CHILD_ID
                .. '","name":"'
                .. name
                .. '"}]'
        )
    )
end

test("token-revoke-issue finds the child by NAME in the lead's list and revokes it", function()
    -- Revoke the child listed under the name
    local root, home = minted()
    listed(root, NAME)
    local out, code = revoke(root, home)
    ok(code == 0, out)
    eq(out, "Revoked the role token of " .. NAME .. "\n")

    -- Check the delete follows the lead's list and spares other children
    local calls = requests(root)
    local listing = calls:find("GET /", 1, true)
    local revoking = calls:find("DELETE /", 1, true)
    ok(listing and revoking and listing < revoking, calls)
    ok(calls:find("/api/v1/auth/tokens/children/" .. CHILD_ID .. " body=", 1, true), calls)
    eq(calls:find("tok-other", 1, true), nil, calls)
    ok(requests(root):find("Bearer " .. LEAD, 1, true), requests(root))
    eq(requests(root):find(RAW, 1, true), nil)

    -- Refuse a caller that is not the lead and a call with no name
    out, code = revoke(root, home, { agent = "dotfiles/implementer/other/1" })
    ok(code == 1, out)
    ok(out:find("Only the lead revokes a role token", 1, true), out)
    out, code = dev(root, home, { "board", "token", "revoke" })
    ok(code == 2, out)
end)

test(
    "token-revoke-file deletes the file after Pomb accepts and keeps it when Pomb refuses",
    function()
        -- List the child and make Pomb refuse its revoke
        local root, home = minted()
        listed(root, NAME)
        local dir = home .. "/state/dev/tokens"
        assert(fs.write(root .. "/revoke_status", "403"))
        assert(fs.write(root .. "/revoke.json", '{"code":"permission_denied","message":"no"}'))

        -- Revoke and check the file stays
        local out, code = revoke(root, home)
        ok(code == 1, out)
        eq(#token_files(dir), 1)

        -- Let Pomb accept the revoke and check the file goes
        assert(fs.remove(root .. "/revoke_status"))
        assert(fs.write(root .. "/revoke.json", '{"revoked":"' .. CHILD_ID .. '"}'))
        out, code = revoke(root, home)
        ok(code == 0, out)
        eq(#token_files(dir), 0)
    end
)

test("token-revoke-none exits 0 for an unknown or already revoked name", function()
    -- List a child under a different name
    local root, home = minted()
    local dir = home .. "/state/dev/tokens"
    listed(root, "dotfiles/reviewer/another/1")

    -- Revoke and check nothing was left to revoke
    local out, code = revoke(root, home)
    ok(code == 0, out)
    eq(out, "Nothing was left to revoke for " .. NAME .. ".\n")
    eq(requests(root):find("DELETE /", 1, true), nil)
    eq(#token_files(dir), 0)

    -- List the child again and make Pomb answer that it is already gone
    root, home = minted()
    listed(root, NAME)
    assert(fs.write(root .. "/revoke_status", "404"))
    assert(fs.write(root .. "/revoke.json", '{"message":"no such child token"}'))
    out, code = revoke(root, home)
    ok(code == 0, out)
    eq(out, "Nothing was left to revoke for " .. NAME .. ".\n")
    eq(#token_files(home .. "/state/dev/tokens"), 0)
end)

local LEAD_NAME = "dotfiles/lead/1"

local function log_made(root)
    return requests(root):find("POST /api/tasks body=", 1, true)
end

local function log_noted(root)
    return requests(root):find("/api/tasks/" .. LOG_ID .. "/comments body=", 1, true)
end

---The request line that starts at a place in the request log, with its body.
local function line_at(root, place)
    return requests(root):match("[^\n]*", place)
end

test("token mint and revoke make the lead log in Done on first use and note each line", function()
    -- Mint as the lead and expect the card made in Done, then one note with the line
    local root, home = minted()
    local out, code = mint(root, home, { agent = LEAD_NAME })
    eq(code, 0, out)
    local made, noted = log_made(root), log_noted(root)
    ok(made and noted and made < noted, requests(root))
    local creation = line_at(root, made)
    ok(creation:find('"column_id":"c2"', 1, true), creation)
    ok(creation:find('"labels":["' .. leadlog.LABEL .. '"]', 1, true), creation)
    ok(creation:find('"name":"' .. leadlog.NAME .. '"', 1, true), creation)
    local note = line_at(root, noted)
    ok(note:find(" " .. LEAD_NAME .. " token mint --role implementer --as " .. NAME, 1, true), note)
    ok(note:find("%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ " .. LEAD_NAME), note)
    eq(requests(root):find(RAW, 1, true), nil, requests(root))

    -- Revoke as the lead and expect a line for the revoke
    root, home = minted()
    listed(root, NAME)
    out, code = revoke(root, home, { agent = LEAD_NAME })
    eq(code, 0, out)
    note = line_at(root, assert(log_noted(root), requests(root)))
    ok(note:find(" " .. LEAD_NAME .. " token revoke --as " .. NAME, 1, true), note)
end)

test("token mint logs its --hours and --renew flags", function()
    local root, home = minted()
    assert(
        fs.write(root .. "/list.json", '[{"id":"tok-other","name":"dotfiles/reviewer/other/1"}]')
    )
    local out, code = dev(root, home, {
        "board",
        "token",
        "mint",
        "--role",
        "implementer",
        "--as",
        NAME,
        "--hours",
        "3",
        "--renew",
    }, { agent = LEAD_NAME })
    eq(code, 0, out)
    local note = line_at(root, assert(log_noted(root), requests(root)))
    ok(
        note:find("token mint --role implementer --as " .. NAME .. " --hours 3 --renew", 1, true),
        note
    )
end)

test("a token mint whose log line fails has already issued the token and exits 1", function()
    -- Have the lead log refuse its note
    local root, home = minted()
    assert(fs.write(root .. "/log_refusal", "x"))
    local out, code = mint(root, home, { agent = LEAD_NAME })

    -- Expect the child token issued, the failure named and exit 1
    eq(code, 1, out)
    ok(out:find("The command succeeded, but its lead log line was not written", 1, true), out)
    ok(requests(root):find("POST /api/v1/auth/tokens/children", 1, true), requests(root))
end)

test("token mint finds the lead log by its label and only adds a note", function()
    -- List a lead log card in Done
    local root, home = minted()
    local task = support.pomb_export_task({
        id = LOG_ID,
        name = leadlog.NAME,
        column_id = "c2",
        labels = { leadlog.LABEL },
    })
    assert(fs.write(root .. "/tasks.json", '{"items":[' .. task .. '],"next_cursor":null}'))
    local out, code = mint(root, home, { agent = LEAD_NAME })
    eq(code, 0, out)

    -- Expect no new card and a note on the found one
    eq(log_made(root), nil, requests(root))
    ok(log_noted(root), requests(root))
end)

test("a token mint or revoke that fails writes no lead log line", function()
    -- Refuse the mint and the revoke
    local root, home = minted()
    assert(fs.write(root .. "/children_status", "409"))
    assert(fs.write(root .. "/children.json", '{"message":"taken"}'))
    local out, code = mint(root, home, { agent = LEAD_NAME })
    eq(code, 1, out)
    assert(fs.remove(root .. "/children_status"))
    listed(root, NAME)
    assert(fs.write(root .. "/revoke_status", "403"))
    assert(fs.write(root .. "/revoke.json", '{"code":"permission_denied","message":"no"}'))
    out, code = revoke(root, home, { agent = LEAD_NAME })
    eq(code, 1, out)

    -- Expect no card made and no note written
    eq(log_made(root), nil, requests(root))
    eq(log_noted(root), nil, requests(root))
end)

local NEW = "pomb_NEWROLEtoken0123456789"

local function filed_path(home)
    local dir = home .. "/state/dev/tokens"
    return dir .. "/" .. token_files(dir)[1]
end

local function curl_calls(root)
    return occurrences(requests(root), "body=")
end

test("token-remint-retry retries once with the new token the file holds", function()
    -- Expire the file token and prepare the token that replaces it
    local root, home = minted()
    local path = filed_path(home)
    assert(fs.write(root .. "/expire", RAW))
    assert(fs.write(root .. "/swap", token_text(NEW, EXPIRES)))

    -- Call as the agent so the expired token is swapped
    local out, code = dev(root, home, { "board", "boards" }, {
        agent = NAME,
        env = { SWAPTO = path },
    })
    ok(code == 0, out)

    -- Check the expired token was sent once and the new one after it
    eq(occurrences(requests(root), "Bearer " .. RAW), 1)
    local sent = requests(root)
    local old = sent:find("Bearer " .. RAW, 1, true)
    local new = sent:find("Bearer " .. NEW, 1, true)
    ok(old and new and old < new, sent)
end)

test("token-remint-stale fails with the expired message and no second retry", function()
    local root, home = minted()
    assert(fs.write(root .. "/expire", RAW))
    assert(fs.write(root .. "/swap", token_text(RAW, EXPIRES)))
    local out, code = dev(root, home, { "board", "boards" }, {
        agent = NAME,
        env = { SWAPTO = filed_path(home) },
    })
    ok(code == 1, out)
    ok(out:find("expired", 1, true), out)
    eq(curl_calls(root), 2)
    eq(out:find(RAW, 1, true), nil, out)
end)

test("token-remint-env never retries an expired env or pass token from the file", function()
    -- Expire the environment token and offer a swap file
    local root, home = minted()
    assert(fs.write(root .. "/expire", ENV_TOKEN))
    assert(fs.write(root .. "/swap", token_text(NEW, EXPIRES)))

    -- Call and check the environment token is never retried from the file
    local out, code = dev(root, home, { "board", "boards" }, {
        agent = NAME,
        env = { DEV_BOARD_TOKEN = ENV_TOKEN, SWAPTO = filed_path(home) },
    })
    ok(code == 1, out)
    ok(out:find("expired", 1, true), out)
    eq(curl_calls(root), 2)
    eq(requests(root):find(NEW, 1, true), nil)

    -- Do the same with an expired pass token
    root, home = minted()
    assert(fs.write(root .. "/expire", WORKER))
    assert(fs.write(root .. "/swap", token_text(NEW, EXPIRES)))
    out, code = dev(root, home, { "board", "boards" }, {
        env = { SWAPTO = filed_path(home) },
    })
    ok(code == 1, out)
    ok(out:find("expired", 1, true), out)
    eq(curl_calls(root), 2)
    eq(requests(root):find(NEW, 1, true), nil)
end)

test("token-remint-name replaces the file under the same name and refuses a live clash", function()
    -- Have Pomb issue a new token under the same name
    local root, home = minted()
    local path = filed_path(home)
    assert(fs.write(root .. "/children.json", (CREATED:gsub(RAW, NEW))))
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))

    -- Mint again and check the file is replaced in place
    local out, code = mint(root, home)
    ok(code == 0, out)
    eq(occurrences(requests(root), '"name":"' .. NAME .. '"'), 1)
    eq(#token_files(home .. "/state/dev/tokens"), 1)
    eq(filed_path(home), path)
    eq(fs.read(path), role_text(NEW, EXPIRES))

    -- Refuse a live name clash and keep the file
    assert(fs.write(root .. "/children_status", "409"))
    assert(
        fs.write(
            root .. "/children.json",
            '{"code":"name_taken","message":"a live token has that name"}'
        )
    )
    out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("Another token already has the name " .. NAME, 1, true), out)
    eq(fs.read(path), role_text(NEW, EXPIRES))
end)

local POST_CHILD = "POST /api/v1/auth/tokens/children\n"

test("a mint 429 waits retry after within its budget", function()
    -- Answer the first mint with a 429 that asks for 2 seconds, and check it waits and goes on
    local root, home = sandbox()
    assert(fs.write(root .. "/mint_429", "once"))
    assert(fs.write(root .. "/mint_429_after", "2"))
    local started = dev_os.monotonic()
    local out, code = mint(root, home)
    eq(code, 0, out)
    ok(dev_os.monotonic() - started >= 2, "the mint did not wait for Retry-After")
    eq(occurrences(targets(root), POST_CHILD), 2, targets(root))

    -- Answer every mint with a 429 and check it gives up after 30 retries and names the limit
    root, home = sandbox()
    assert(fs.write(root .. "/mint_429", "always"))
    out, code = mint(root, home)
    eq(code, 1, out)
    ok(out:find("Pomb's mint limit held through every wait", 1, true), out)
    eq(occurrences(targets(root), POST_CHILD), 31, targets(root))

    -- Check another request stops after 3 retries, and the command asks twice
    assert(fs.write(root .. "/boards_429", ""))
    assert(fs.write(SERVERS[root].log, ""))
    out, code = dev(root, home, { "board", "boards" })
    eq(code, 1, out)
    eq(occurrences(targets(root), "GET /api/boards\n"), 8, targets(root))
end)

test("a token file keeps the role on line three and a two-line file has none", function()
    -- Point the token directories at a fresh state home
    local previous_state = dev_os.getenv("XDG_STATE_HOME") or ""
    local previous_runtime = dev_os.getenv("XDG_RUNTIME_DIR") or ""
    dev_os.setenv("XDG_RUNTIME_DIR", "")
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Write a file with a role and one without, and read both
    assert(tokenfile.write(NAME, RAW, EXPIRES, ROLE))
    local text = fs.read(tokenfile.path(NAME))
    local with_role = tokenfile.read(NAME)
    assert(tokenfile.write(NAME, RAW, EXPIRES))
    local plain_text = fs.read(tokenfile.path(NAME))
    local without_role = tokenfile.read(NAME)

    -- Read a file with an empty third line and one with a fourth line
    assert(fs.write(tokenfile.path(NAME), token_text(RAW, EXPIRES) .. "\n"))
    local empty_role = tokenfile.read(NAME)
    assert(fs.write(tokenfile.path(NAME), role_text(RAW, EXPIRES) .. "extra\n"))
    local extra_line = tokenfile.read(NAME)

    -- Restore the environment and check the lines
    dev_os.setenv("XDG_STATE_HOME", previous_state)
    dev_os.setenv("XDG_RUNTIME_DIR", previous_runtime)
    eq(text, role_text(RAW, EXPIRES))
    eq(with_role, { token = RAW, expires = EXPIRES, role = ROLE })
    eq(plain_text, token_text(RAW, EXPIRES))
    eq(without_role, { token = RAW, expires = EXPIRES })
    eq(empty_role, nil)
    eq(extra_line, nil)
end)

local function renewing(root)
    assert(
        fs.write(
            root .. "/list.json",
            '[{"id":"tok-other","name":"dotfiles/reviewer/other/1"},{"id":"'
                .. CHILD_ID
                .. '","name":"'
                .. NAME
                .. '"}]'
        )
    )
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))
end

local function renew(root, home)
    return dev(
        root,
        home,
        { "board", "token", "mint", "--role", "implementer", "--as", NAME, "--renew" }
    )
end

test("token mint renew replaces a live token and never deletes its file", function()
    -- List the live child and have Pomb issue the replacement under a new secret
    local root, home = minted()
    local path = filed_path(home)
    assert(fs.write(root .. "/children.json", (CREATED:gsub(RAW, NEW))))
    renewing(root)

    -- Renew once and expect the delete before the issue
    local out, code = renew(root, home)
    ok(code == 0, out)
    local calls = requests(root)
    local deleting = calls:find("/api/v1/auth/tokens/children/" .. CHILD_ID .. " body=", 1, true)
    local posting = calls:find("POST /", 1, true)
    ok(deleting and posting and deleting < posting, calls)
    eq(calls:find("tok-other", 1, true), nil, calls)
    eq(filed_path(home), path)
    eq(fs.read(path), role_text(NEW, EXPIRES))

    -- Refuse the issue after the delete and keep the file
    assert(fs.write(root .. "/post_status", "409"))
    assert(fs.write(root .. "/children.json", '{"code":"name_taken","message":"taken"}'))
    out, code = renew(root, home)
    ok(code == 1, out)
    ok(out:find("The old token was already deleted", 1, true), out)
    eq(fs.read(path), role_text(NEW, EXPIRES))
end)

test("token mint renew with no live token still mints", function()
    local root, home = minted()
    assert(
        fs.write(root .. "/list.json", '[{"id":"tok-other","name":"dotfiles/reviewer/other/1"}]')
    )
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))
    local out, code = renew(root, home)
    ok(code == 0, out)
    eq(requests(root):find("DELETE /", 1, true), nil, requests(root))
    ok(requests(root):find("POST /", 1, true), requests(root))
end)

test("token mint renew issues nothing when the delete fails", function()
    local root, home = minted()
    local path = filed_path(home)
    renewing(root)
    assert(fs.write(root .. "/revoke_status", "403"))
    assert(fs.write(root .. "/revoke.json", '{"code":"permission_denied","message":"no"}'))
    local out, code = renew(root, home)
    ok(code == 1, out)
    eq(requests(root):find("POST /", 1, true), nil, requests(root))
    eq(fs.read(path), role_text(RAW, EXPIRES))
end)

test("token mint without renew still refuses a live name and deletes nothing", function()
    local root, home = minted()
    local path = filed_path(home)
    renewing(root)
    assert(fs.write(root .. "/children_status", "409"))
    assert(fs.write(root .. "/children.json", '{"code":"name_taken","message":"taken"}'))
    local out, code = mint(root, home)
    ok(code == 1, out)
    ok(out:find("Another token already has the name " .. NAME, 1, true), out)
    eq(requests(root):find("DELETE /", 1, true), nil, requests(root))
    eq(fs.read(path), role_text(RAW, EXPIRES))
end)

local REVIEWERS = {}
for _, kind in ipairs(review.KINDS) do
    table.insert(REVIEWERS, "dotfiles/" .. kind .. "-reviewer/bff0e010")
end
local VERIFIER = "dotfiles/verifier/bff0e010"
local SEATS = table.clone(REVIEWERS)
table.insert(SEATS, VERIFIER)

local function standing(home, verifier)
    local extra = { 'reviewer_token = "pass:secrets/reviewer/token/pomb"' }
    if verifier then
        extra[#extra + 1] = 'verifier_token = "pass:secrets/verifier/token/pomb"'
    end
    assert(fs.write(home .. "/.config/dev/config.toml", user_config(URLS[home], extra)))
end

local function filed_as(root, home, name)
    local out, code =
        dev(root, home, { "board", "token", "mint", "--role", "reviewer", "--as", name })
    ok(code == 0, out)
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))
    assert(fs.write(SERVERS[root].log, ""))
end

test("a reviewer name sends the standing reviewer token", function()
    for _, name in ipairs(REVIEWERS) do
        local root, home = sandbox()
        filed_as(root, home, name)
        standing(home)
        local out, code = dev(root, home, { "board", "boards" }, {
            agent = name,
            env = { DEV_BOARD_TOKEN = ENV_TOKEN },
        })
        ok(code == 0, out)
        local sent = requests(root)
        ok(sent:find("Bearer " .. STANDING, 1, true), name .. "\n" .. sent)
        eq(sent:find(RAW, 1, true), nil, sent)
        eq(sent:find(ENV_TOKEN, 1, true), nil, sent)
        eq(sent:find(WORKER, 1, true), nil, sent)
        eq(read(root, "calls"):find(STANDING, 1, true), nil)
        eq(targets(root):find(STANDING, 1, true), nil)
    end
end)

test("a verifier name sends the standing verifier token", function()
    local root, home = sandbox()
    filed_as(root, home, VERIFIER)
    standing(home, true)
    local out, code = dev(root, home, { "board", "boards" }, {
        agent = VERIFIER,
        env = { DEV_BOARD_TOKEN = ENV_TOKEN },
    })
    ok(code == 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. VERIFIER_STANDING, 1, true), sent)
    eq(sent:find(STANDING, 1, true), nil, sent)
    eq(sent:find(RAW, 1, true), nil, sent)
    eq(sent:find(ENV_TOKEN, 1, true), nil, sent)
    eq(read(root, "calls"):find(STANDING, 1, true), nil)
    eq(targets(root):find(STANDING, 1, true), nil)
end)

test("a verifier name never sends the standing reviewer token", function()
    local root, home = sandbox()
    filed_as(root, home, VERIFIER)
    standing(home)
    local out, code = dev(root, home, { "board", "boards" }, { agent = VERIFIER })
    ok(code == 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. RAW, 1, true), sent)
    eq(sent:find(STANDING, 1, true), nil, sent)
    eq(sent:find(VERIFIER_STANDING, 1, true), nil, sent)
    eq(occurrences(read(root, "calls"), "Reviewer"), 0)
end)

test("a reviewer name with no standing token reads its own file", function()
    for _, name in ipairs(SEATS) do
        local root, home = sandbox()
        filed_as(root, home, name)
        local out, code = dev(root, home, { "board", "boards" }, { agent = name })
        ok(code == 0, out)
        local sent = requests(root)
        ok(sent:find("Bearer " .. RAW, 1, true), name .. "\n" .. sent)
        eq(sent:find(STANDING, 1, true), nil, sent)
        eq(occurrences(read(root, "calls"), "Reviewer"), 0)
    end

    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "boards" }, { agent = REVIEWERS[1] })
    ok(code == 0, out)
    ok(requests(root):find("Bearer " .. WORKER, 1, true), requests(root))
    eq(requests(root):find(STANDING, 1, true), nil)
    eq(occurrences(read(root, "calls"), "Reviewer"), 0)
end)

test("reviewer roles follow the review kinds", function()
    for _, kind in ipairs(review.KINDS) do
        local name = "dotfiles/" .. kind .. "-reviewer/bff0e010"
        local root, home = sandbox()
        filed_as(root, home, name)
        standing(home)
        local out, code = dev(root, home, { "board", "boards" }, { agent = name })
        ok(code == 0, name .. "\n" .. out)
        ok(requests(root):find("Bearer " .. STANDING, 1, true), name)
    end
end)

test("a role outside the seats sends no standing token", function()
    for _, name in ipairs({ "dotfiles/lint-reviewer/bff0e010", "dotfiles/code/bff0e010" }) do
        local root, home = minted()
        standing(home)
        local out, code = dev(root, home, { "board", "boards" }, { agent = name })
        ok(code == 0, name .. "\n" .. out)
        local sent = requests(root)
        eq(sent:find(STANDING, 1, true), nil, name .. "\n" .. sent)
        eq(occurrences(read(root, "calls"), "Reviewer"), 0, name)
    end
end)

local KEY_TOKEN = "pomb_AGENTKEYtoken0123456789"
local KEY_AGENT = "agent7"
local KEY_CHILD = "agent-key/code/" .. KEY_AGENT
local KEY_ROLES = '[{"id":"role-rev","name":"reviewer"},{"id":"role-ver","name":"verifier"}]'

local function key_created(name)
    return '{"name":"'
        .. name
        .. '","role_name":"reviewer","label":"agent-4","expires_at":'
        .. EXPIRES
        .. ',"raw_token":"'
        .. KEY_TOKEN
        .. '"}'
end

local function key_sandbox()
    local root, home = sandbox()
    assert(fs.write(root .. "/roles.json", KEY_ROLES))
    assert(fs.write(root .. "/children.json", key_created(KEY_CHILD)))
    return root, home
end

local function key_mint(root, home, kind)
    return dev(root, home, { "__board", "agentkey", "mint", kind, KEY_AGENT })
end

local function key_file(home, handle)
    return home .. "/state/dev/tokens/" .. hash.sha256(handle)
end

test(
    "agent key mint issues a reviewer child of the lead token and prints only the handle",
    function()
        -- Mint a key for a code reviewer
        local root, home = key_sandbox()
        local out, code = key_mint(root, home, "code")
        eq(code, 0, out)

        -- Print the handle alone, 32 hex digits, and never the token
        local handle = out:match("^(%x+)\n$")
        ok(handle and #handle == 32, out)
        eq(out:find(KEY_TOKEN, 1, true), nil, out)

        -- Issue the child under the agent's name, as the reviewer role, for 8 hours
        local sent = requests(root)
        ok(sent:find('"name":"' .. KEY_CHILD .. '"', 1, true), sent)
        ok(sent:find('"role_id":"role-rev"', 1, true), sent)
        ok(sent:find('"expires_in_hours":8', 1, true), sent)
        ok(sent:find("Bearer " .. LEAD, 1, true), sent)

        -- Keep the token in the handle's file and write no lead log line
        eq(fs.read(key_file(home, handle)), token_text(KEY_TOKEN, EXPIRES))
        eq(sent:find("/comments", 1, true), nil, sent)

        -- Issue a verifier key as the verifier role
        root, home = key_sandbox()
        out, code = key_mint(root, home, "verifier")
        eq(code, 0, out)
        ok(requests(root):find('"role_id":"role-ver"', 1, true), requests(root))
        ok(requests(root):find('"name":"agent-key/verifier/' .. KEY_AGENT .. '"', 1, true))
    end
)

test("agent key mint refuses an unknown agent type before any request", function()
    local root, home = key_sandbox()
    for _, kind in ipairs({ "implementer", "reviewer", "lead", "recheck", "code/x" }) do
        local out, code = key_mint(root, home, kind)
        eq(code, 2, out)
        ok(out:find("is no agent kind", 1, true), out)
    end
    local out, code = dev(root, home, { "__board", "agentkey", "revoke", "implementer", KEY_AGENT })
    eq(code, 2, out)
    ok(out:find("is no agent kind", 1, true), out)
    eq(requests(root), "")
    eq(read(root, "calls"), "")
    eq(#token_files(home .. "/state/dev/tokens"), 0)
end)

test("agent key outranks the standing reviewer token, the env token and the role file", function()
    -- Hold every other token a reviewer could send
    local root, home = sandbox()
    filed_as(root, home, REVIEWERS[1])
    standing(home)

    -- Mint the key and forget the requests so far
    assert(fs.write(root .. "/roles.json", KEY_ROLES))
    assert(fs.write(root .. "/children.json", key_created(KEY_CHILD)))
    local out, code = key_mint(root, home, "code")
    eq(code, 0, out)
    local handle = assert(out:match("^(%x+)\n$"))
    assert(fs.write(root .. "/calls", ""))
    assert(fs.write(SERVERS[root].log, ""))

    -- Send a board call under the key
    out, code = dev(root, home, { "--agent-key", handle, "board", "boards" }, {
        agent = REVIEWERS[1],
        env = { DEV_BOARD_TOKEN = ENV_TOKEN },
    })
    ok(code == 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. KEY_TOKEN, 1, true), sent)
    for _, other in ipairs({ STANDING, ENV_TOKEN, RAW, WORKER, LEAD }) do
        eq(sent:find(other, 1, true), nil, sent)
    end
    eq(read(root, "calls"), "")
end)

test("a refused agent key never falls back to another token", function()
    -- Name a handle that has no file
    local root, home = key_sandbox()
    local out, code = dev(root, home, { "--agent-key", "feedface", "board", "boards" })
    ok(code ~= 0, out)
    ok(out:find("agent key has no token file", 1, true), out)
    eq(requests(root), "")
    eq(read(root, "calls"), "")

    -- Name a handle whose key expired
    assert(fs.mkdir(home .. "/state/dev/tokens", { parents = true }))
    assert(fs.write(key_file(home, "feedface"), token_text(KEY_TOKEN, 1)))
    out, code = dev(root, home, { "--agent-key", "feedface", "board", "boards" })
    ok(code ~= 0, out)
    ok(out:find("The agent key expired", 1, true), out)
    eq(requests(root), "")

    -- Send a key that Pomb refuses and see no second token tried
    assert(fs.write(key_file(home, "feedface"), token_text(KEY_TOKEN, EXPIRES)))
    assert(fs.write(root .. "/refuse", ""))
    out, code = dev(root, home, { "--agent-key", "feedface", "board", "boards" })
    ok(code ~= 0, out)
    ok(out:find("The agent key was refused by Pomb", 1, true), out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. KEY_TOKEN, 1, true), sent)
    eq(occurrences(sent, "Bearer "), occurrences(sent, "Bearer " .. KEY_TOKEN), sent)
    for _, other in ipairs({ WORKER, LEAD, STANDING, RAW }) do
        eq(sent:find(other, 1, true), nil, sent)
    end
    eq(read(root, "calls"), "")
end)

---Run one pass of the claim keep-alive loop with every other token source held.
local function keep_alive(root, home, env, role_expires)
    assert(fs.write(root .. "/state", "fence=7\n"))
    assert(fs.write(root .. "/role-token", token_text(RAW, role_expires or 0)))
    local out, code = dev(root, home, {
        "__board",
        "keepalive",
        root .. "/state",
        "card",
        "7",
        "1",
        URLS[home],
        "pass:Agents/x",
        "0",
        "dotfiles/x",
        "900",
        root .. "/role-token",
    }, { env = env })
    eq(code, 0, "the keep-alive loop failed")
    return out
end

---Run the loop under an agent key with the issued token and the role file also held.
local function keep_alive_keyed(root, home, handle)
    return keep_alive(root, home, { DEV_AGENT_KEY = handle, DEV_BOARD_TOKEN = ENV_TOKEN })
end

---Fail when a request sent a token other than the allowed one.
local function only_token(root, allowed)
    local sent = requests(root)
    for _, other in ipairs({ ENV_TOKEN, RAW, WORKER, LEAD, STANDING, KEY_TOKEN }) do
        if other ~= allowed then
            eq(sent:find(other, 1, true), nil, "a request sent a token that is not allowed")
        end
    end
    eq(read(root, "calls"), "")
end

---Fail when the loop sent a request, read pass or left the sentence out of its failed file.
local function sent_nothing_and_named(root, sentence)
    ok(requests(root) == "", "a request was sent")
    eq(read(root, "calls"), "")
    ok(read(root, "state.failed"):find(sentence, 1, true), "the failed file lacks the sentence")
end

test("a keep alive under an agent key sends the key", function()
    -- Hold the key and every other token the loop could send
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state/dev/tokens", { parents = true }))
    assert(fs.write(key_file(home, "feedface"), token_text(KEY_TOKEN, EXPIRES)))

    -- Renew once under the key
    keep_alive_keyed(root, home, "feedface")

    -- Expect one renewal that carries the key and no other token
    local sent = requests(root)
    ok(sent:find("/owner/renew", 1, true), "no renewal was sent")
    ok(sent:find("Bearer " .. KEY_TOKEN, 1, true), "the renewal did not carry the agent key")
    eq(occurrences(sent, "Bearer "), 1)
    only_token(root, KEY_TOKEN)
end)

test("a refused agent key keep alive sends no second request", function()
    -- Make Pomb refuse every token
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state/dev/tokens", { parents = true }))
    assert(fs.write(key_file(home, "feedface"), token_text(KEY_TOKEN, EXPIRES)))
    assert(fs.write(root .. "/refuse", ""))

    -- Renew once under the refused key
    keep_alive_keyed(root, home, "feedface")

    -- Expect the one request under the key and the sentence that names it
    local sent = requests(root)
    eq(occurrences(sent, "Bearer "), 1)
    ok(sent:find("Bearer " .. KEY_TOKEN, 1, true), "the renewal did not carry the agent key")
    only_token(root, KEY_TOKEN)
    ok(read(root, "state.failed"):find(tokenorder.KEY_REFUSED, 1, true))
end)

test("a keep alive under a missing agent key sends no request and names the key", function()
    -- Name a handle that has no file
    local root, home = sandbox()

    -- Renew once under it
    keep_alive_keyed(root, home, "feedface")

    -- Expect no request under any token and the sentence that names the key
    sent_nothing_and_named(root, tokenorder.KEY_MISSING)
end)

test("a keep alive under an expired agent key sends no request and names the key", function()
    -- Hold a key that expired
    local root, home = sandbox()
    assert(fs.mkdir(home .. "/state/dev/tokens", { parents = true }))
    assert(fs.write(key_file(home, "feedface"), token_text(KEY_TOKEN, 1)))

    -- Renew once under it
    keep_alive_keyed(root, home, "feedface")

    -- Expect no request under any token and the sentence that names the key
    sent_nothing_and_named(root, tokenorder.KEY_EXPIRED)
end)

test("a keep alive under an expired role file sends no request and names the file", function()
    -- Hold an expired role token file and no key
    local root, home = sandbox()

    -- Renew once under it
    keep_alive(root, home, {}, 1)

    -- Expect no request under any token and the sentence that names the file
    sent_nothing_and_named(root, tokenorder.FILE_UNUSABLE)
end)

test("a keep alive under a refused issued token names it and sends no second request", function()
    -- Make Pomb refuse every token
    local root, home = sandbox()
    assert(fs.write(root .. "/refuse", ""))

    -- Renew once under the issued token
    keep_alive(root, home, { DEV_BOARD_TOKEN = ENV_TOKEN })

    -- Expect the one request under the issued token and the sentence that names it
    eq(occurrences(requests(root), "Bearer "), 1)
    only_token(root, ENV_TOKEN)
    ok(read(root, "state.failed"):find(tokenorder.ISSUED_REFUSED, 1, true))
end)

test("a keep alive under an issued token that is not plain text sends no request", function()
    -- Hold an issued token with a character the pattern refuses
    local root, home = sandbox()

    -- Renew once under it
    keep_alive(root, home, { DEV_BOARD_TOKEN = "pomb_BAD token" })

    -- Expect no request under any token and the sentence that names the variable
    sent_nothing_and_named(root, tokenorder.ISSUED_BAD)
end)

test("a refused agent key lifetime names the key, the 8 hours and the limit", function()
    local root, home = key_sandbox()
    assert(fs.write(root .. "/children_status", "400"))
    assert(
        fs.write(
            root .. "/children.json",
            '{"message":"the owner allows this token\'s children 4 hours at most"}'
        )
    )
    local out, code = key_mint(root, home, "code")
    eq(code, 1, out)
    ok(out:find("refused the agent key", 1, true), out)
    ok(out:find("8 hours", 1, true), out)
    ok(out:find("4 hours at most", 1, true), out)
    eq(#token_files(home .. "/state/dev/tokens"), 0)
end)

test(
    "agent key revoke deletes the child and its handle file and exits 0 when none is left",
    function()
        -- Mint a key and list its child
        local root, home = key_sandbox()
        local out, code = key_mint(root, home, "code")
        eq(code, 0, out)
        local handle = assert(out:match("^(%x+)\n$"))
        listed(root, KEY_CHILD)

        -- Revoke it and see the child deleted and both files gone
        out, code = dev(root, home, { "__board", "agentkey", "revoke", "code", KEY_AGENT })
        eq(code, 0, out)
        ok(
            requests(root):find("/api/v1/auth/tokens/children/" .. CHILD_ID .. " body=", 1, true),
            requests(root)
        )
        eq(fs.exists(key_file(home, handle)), false)
        eq(#token_files(home .. "/state/dev/tokens"), 0)

        -- Revoke again with no child listed and still exit 0
        assert(fs.write(SERVERS[root].log, ""))
        listed(root, "agent-key/code/other")
        out, code = dev(root, home, { "__board", "agentkey", "revoke", "code", KEY_AGENT })
        eq(code, 0, out)
        eq(requests(root):find("DELETE /", 1, true), nil)
    end
)

test("a check row never sees DEV_AGENT_KEY", function()
    -- Run printenv for a variable the row keeps and for the key
    local root = support.sandbox({}, {})
    local rows = {}
    support.with_user_config(user_config("http://127.0.0.1:1"), function()
        support.with_vars({ DEV_AGENT_KEY = "feedface" }, function()
            for _, name in ipairs({ "PATH", "DEV_AGENT_KEY" }) do
                local run = "printenv " .. name
                rows[name] = check.run({
                    root = root,
                    run = run,
                    argv = assert(check.argv(run)),
                    seconds = 30,
                })
            end
        end)
    end)

    -- Keep PATH and fail printenv for the key, which it does when the variable is gone
    eq(rows.PATH.code, 0)
    eq(rows.DEV_AGENT_KEY.code, 1)
end)

test(
    "agent key mint revokes the child and names it when the index file cannot be written",
    function()
        -- Make the pending path of the index file a directory, so only the index write fails
        local root, home = key_sandbox()
        local dir = home .. "/state/dev/tokens"
        local pending = hash.sha256(KEY_CHILD) .. ".new"
        assert(fs.mkdir(dir .. "/" .. pending, { parents = true }))
        assert(
            fs.write(
                root .. "/list.json",
                '[{"id":"' .. CHILD_ID .. '","name":"' .. KEY_CHILD .. '"}]'
            )
        )

        -- Fail the mint, revoke the child and leave no token file
        local out, code = key_mint(root, home, "code")
        eq(code, 1, out)
        ok(out:find("The key was revoked", 1, true), out)
        ok(requests(root):find("DELETE /api/v1/auth/tokens/children/" .. CHILD_ID, 1, true))
        eq(out:find(KEY_TOKEN, 1, true), nil, out)
        eq(token_files(dir), { pending })
    end
)

test("a runner name never sends the standing reviewer token", function()
    local names = {
        NAME,
        "dotfiles/implementer/other/1",
        "dotfiles/runner/bff0e010",
        "dotfiles/lead/1",
        "dotfiles/planner/1",
        "dotfiles/reviewer/bff0e010",
    }
    for _, name in ipairs(names) do
        local root, home = minted()
        standing(home)
        local out, code = dev(root, home, { "board", "boards" }, { agent = name })
        ok(code == 0, name .. "\n" .. out)
        local sent = requests(root)
        eq(sent:find(STANDING, 1, true), nil, name .. "\n" .. sent)
        eq(occurrences(read(root, "calls"), "Reviewer"), 0, name)
    end
end)
