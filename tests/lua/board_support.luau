--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local ok = testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local box = require("@dev/cmd/box")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

---The ask flag and key that name the taste list
local ASK_TASTE = { "--list", "taste" }

local TOKEN = "pomb_SECRETtoken0123456789"

local FROZEN_NAP_SECS = 1

local HOLD_AFTER_NAPS = 2

local ID_A = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

local ID_B = "11111111-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

local ID_C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

local ID_D = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

local MOVED_A = "moved 11111111 out of " .. board.DEFAULT_NAMES.blocked

local TRIMMED_NOTICE = "\nEvents were trimmed. Check the board."

local LEAD = "dotfiles/lead/1"

local PROGRESS_COLUMN = support.column_id(support.Column.PROGRESS)

local READY_COLUMN = support.column_id(support.Column.READY)

local BACKLOG_COLUMN = support.column_id(support.Column.BACKLOG)

local ICEBOX_COLUMN = support.column_id(support.Column.ICEBOX)

local LIVE_LEASE = "2999-01-01T00:00:00Z"

local PROGRESS_NAME = support.COLUMN_NAME.PROGRESS

local V1 = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
    "",
    "## Done when",
    "- [ ] done",
}, "\n")

local SCAFFOLD = table.concat({
    "## Problem",
    "x",
    "",
    "## Change",
    "",
    "## Out of scope",
    "",
}, "\n")

local COMPOSED = table.concat({
    "## Problem",
    "x",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "y",
    "",
}, "\n")

local V2 = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
}, "\n")

local LEAD_USER = table.concat({
    "[board.pomb]",
    'url = "https://pomb.example"',
    'field_prefix = "runner"',
    'token = "pass:secrets/worker/token/pomb"',
    'lead_token = "pass:secrets/lead/token/pomb"',
    "",
}, "\n")

local function executable(path, body)
    assert(fs.write(path, body))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function fake(cards, times, finished): any
    finished = finished or { support.COLUMN_NAME.DONE }
    local is_finished = {}
    for _, name in ipairs(finished) do
        is_finished[name] = true
    end
    for _, card in ipairs(cards) do
        card.outcomes = card.outcomes or {}
        card.done = is_finished[card.column] == true
    end
    local calls = {}
    local backend = { calls = calls }
    function backend:done_columns()
        return finished
    end
    function backend:columns()
        local rows = {}
        for _, name in ipairs(finished) do
            rows[#rows + 1] = { name = name, is_done = true }
        end
        for _, name in ipairs(backend.limited or {}) do
            rows[#rows + 1] = { name = name, is_done = false, wip_limit = 2 }
        end
        for _, name in ipairs(backend.locked or {}) do
            rows[#rows + 1] = { name = name, is_done = false, outcomes_locked = true }
        end
        return rows
    end
    function backend:entered()
        return times or {}
    end
    function backend:find()
        return true
    end
    function backend:limits()
        return { columns = {}, groups = {} }
    end
    function backend:describe()
        return "fake"
    end
    function backend:cards()
        return cards
    end
    function backend:card(id)
        for _, card in ipairs(cards) do
            if card.id == id then
                return card
            end
        end
        return nil, "no card " .. id
    end
    function backend:next(column, opts)
        local label = opts and opts.label
        calls[#calls + 1] = { "next", column, label }
        if not label then
            return cards[1]
        end
        for _, card in ipairs(cards) do
            local labels = table.concat(card.labels, ",")
            if
                card.column == column
                and not card.claimant
                and labels:find(label, 1, true)
                and not labels:find("needs:human", 1, true)
            then
                return card
            end
        end
    end
    function backend:has_field()
        return not backend.nofield
    end
    function backend:blocked(id, except)
        if backend.blocked_error then
            return nil, backend.blocked_error
        end
        local held = (backend.blockers or {})[id]
        if held and held ~= except then
            return true, held
        end
        return false
    end
    function backend:add(name, column, opts)
        backend.opts = opts
        calls[#calls + 1] = { "add", name, column, opts.description, opts.color, opts.labels }
        return {
            id = ID_C,
            name = name,
            column = column,
            size = "unsized",
            labels = {},
            checks = {},
            outcomes = {},
        }
    end
    function backend:note(id, text, _, opts)
        calls[#calls + 1] = { "note", id, text, opts }
        return backend.note_refusal == nil, backend.note_refusal
    end
    function backend:log_time(id, minutes, role, note)
        calls[#calls + 1] = { "log_time", id, minutes, role, note }
        local refusal = backend.time_refusal or backend.refusal
        return refusal == nil, refusal
    end
    function backend:time_entries(day)
        calls[#calls + 1] = { "time_entries", day }
        local refusal = backend.time_refusal or backend.refusal
        if refusal then
            return nil, refusal
        end
        return backend.time_rows or {}
    end
    function backend:ask(id, question, fence)
        calls[#calls + 1] = { "ask", id, question, fence }
        return backend.refusal == nil, backend.refusal
    end
    function backend:escalate(id, tier, reason, fence)
        calls[#calls + 1] = { "escalate", id, tier, reason, fence }
        return backend.refusal == nil, backend.refusal
    end
    function backend:answer(id, answer, quote, fence)
        calls[#calls + 1] = { "answer", id, answer, quote, fence }
        if backend.refusal then
            return nil, backend.refusal
        end
        return {}, nil
    end
    function backend:comments(id)
        calls[#calls + 1] = { "comments", id }
        if backend.listed_error then
            return nil, backend.listed_error
        end
        return backend.listed or {}
    end
    function backend:edit_note(id, comment, text)
        calls[#calls + 1] = { "edit_note", id, comment, text }
        return true
    end
    function backend:delete_note(id, comment)
        calls[#calls + 1] = { "delete_note", id, comment }
        return true
    end
    function backend:set_labels(id, labels, fence)
        calls[#calls + 1] = { "set_labels", id, labels, fence }
        return true
    end
    function backend:add_outcome(id, text, fence)
        calls[#calls + 1] = { "add_outcome", id, text, fence }
        return true
    end
    function backend:delete_outcome(id, outcome, fence)
        calls[#calls + 1] = { "delete_outcome", id, outcome, fence }
        return true
    end
    function backend:set_outcome(id, outcome, fields, fence)
        calls[#calls + 1] = { "set_outcome", id, outcome, fields, fence }
        return true
    end
    function backend:set_description(id, text, fence)
        calls[#calls + 1] = { "set_description", id, text, fence }
        return true
    end
    function backend:set_name(id, name, fence)
        calls[#calls + 1] = { "set_name", id, name, fence }
        return true
    end
    function backend:set_checks(id, runs, fence)
        calls[#calls + 1] = { "set_checks", id, runs, fence }
        return true
    end
    function backend:set_field(id, key, value, fence)
        calls[#calls + 1] = { "set_field", id, key, value, fence }
        return true
    end
    function backend:set_size(id, color, fence)
        calls[#calls + 1] = { "set_size", id, color, fence }
        return true
    end
    function backend:make_epic(id, fence)
        calls[#calls + 1] = { "make_epic", id, fence }
        return backend.refusal == nil, backend.refusal
    end
    function backend:link(id, kind, other)
        calls[#calls + 1] = { "link", id, kind, other }
        return true
    end
    function backend:links(id)
        calls[#calls + 1] = { "links", id }
        return backend.held or {}
    end
    function backend:unlink(id, kind, other)
        calls[#calls + 1] = { "unlink", id, kind, other }
        return true
    end
    function backend:bin(id)
        calls[#calls + 1] = { "bin", id }
        return true
    end
    function backend:binned()
        calls[#calls + 1] = { "binned" }
        return backend.in_bin or {}
    end
    function backend:restore(id)
        calls[#calls + 1] = { "restore", id }
        return "Ready"
    end
    function backend:family(id)
        calls[#calls + 1] = { "family", id }
        return backend.kin or {}
    end
    function backend:other_board(name)
        calls[#calls + 1] = { "other_board", name }
        if name == "ci" then
            return backend.sibling
        end
        return nil, "pomb has no board named " .. name
    end
    function backend:release(id)
        for _, card in ipairs(cards) do
            if card.id == id then
                if not card.claimant then
                    return nil, "the claim on " .. id .. " is not held"
                end
                card.claimant = nil
                return true
            end
        end
        return nil, "no card " .. id
    end
    function backend:move(id, column, opts)
        local position = opts and opts.position
        calls[#calls + 1] = { "move", id, column, position }
        local ignored = position and (backend.ignore_moves or 0) > 0
        if ignored then
            backend.ignore_moves = backend.ignore_moves - 1
        end
        if position and not ignored then
            local moved
            for at, card in ipairs(cards) do
                if card.id == id then
                    moved = table.remove(cards, at)
                    break
                end
            end
            local seen, at = 0, #cards + 1
            for i, other in ipairs(cards) do
                if other.column == column and other.lane == moved.lane then
                    if seen == position then
                        at = i
                        break
                    end
                    seen = seen + 1
                end
            end
            table.insert(cards, at, moved)
        end
        return true
    end
    return backend
end

local function only_comment_reads(backend)
    for _, call in ipairs(backend.calls) do
        ok(call[1] == "comments", call[1])
    end
end

local function sample()
    return {
        {
            id = ID_A,
            name = "Write docs",
            column = support.COLUMN_NAME.READY,
            size = "1 Pomodoro",
            color = "yellow",
            description = V2,
            labels = { "docs" },
            checks = {},
            outcomes = {},
        },
        {
            id = ID_B,
            name = "Fix lint",
            column = support.COLUMN_NAME.BACKLOG,
            size = "unsized",
            labels = {},
            checks = {},
            outcomes = {},
        },
        {
            id = ID_C,
            name = "Old thing",
            column = support.COLUMN_NAME.DONE,
            size = "unsized",
            labels = {},
            checks = {},
            outcomes = {},
        },
    }
end

local function planned()
    return {
        id = ID_C,
        name = "Card",
        column = support.COLUMN_NAME.BACKLOG,
        size = "2 Pomodori",
        color = "green",
        description = V2,
        labels = {},
        checks = { "dev test" },
        outcomes = {},
    }
end

local COMMENT_1 = "aaaaaaaa-1111-4111-8111-111111111111"

local COMMENT_2 = "bbbbbbbb-2222-4222-8222-222222222222"

local BODY_COLUMN = 56

local function with_comments()
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = "first line\nsecond",
            kind = "decision",
            author = "reviewer",
        },
        { id = COMMENT_2, who = "human", at = "2026-10-27T10:00:00Z", body = "ok" },
    }
    return backend
end

local function colored(color)
    local card = {
        id = ID_C,
        name = "Card",
        column = support.COLUMN_NAME.BACKLOG,
        size = "x",
        labels = {},
        description = support.READY_DESCRIPTION,
        outcomes = {},
        checks = { table.unpack(support.READY_CHECKS) },
    }
    for _, outcome in ipairs(support.READY_OUTCOMES) do
        card.outcomes[#card.outcomes + 1] =
            { id = outcome.id, name = outcome.name, done = outcome.done }
    end
    card.color = color
    return card
end

local function outcomes(count, ticked, marker)
    local list = {}
    for i = 1, count do
        list[i] = {
            id = "s" .. i,
            name = "Outcome " .. i .. (marker or ""),
            done = i <= (ticked or 0),
        }
    end
    return list
end

local function as_agent(name, run)
    local previous = dev_os.getenv("DEV_AGENT") or ""
    dev_os.setenv("DEV_AGENT", name)
    local passed, err = pcall(run)
    dev_os.setenv("DEV_AGENT", previous)
    assert(passed, err)
end

local PLANNER = "dotfiles/planner"

local function blocked_cards()
    local cards = sample()
    cards[1].labels = { "needs:human", "docs" }
    cards[1].column = support.COLUMN_NAME.BLOCKED
    return cards
end

local function with_taste(args)
    for _, word in ipairs(ASK_TASTE) do
        args[#args + 1] = word
    end
    return args
end

local function new_card_args()
    return {
        "A",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }
end

local NOW = assert(box.parse_time("2026-10-27T12:00:00Z"))

---Write a time in seconds since the epoch as the RFC 3339 stamp Pomb sends.
local function stamp(at)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", at)
end

local function aged(columns, days, labels)
    local cards, times = {}, {}
    for i, column in ipairs(columns) do
        local id = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", i)
        cards[i] = {
            id = id,
            name = "Card " .. i,
            column = column,
            size = "unsized",
            color = "green",
            labels = {},
            checks = {},
        }
        for _, label in ipairs(labels and labels[i] or {}) do
            cards[i].labels[#cards[i].labels + 1] = label
        end
        local at = NOW - days[i] * box.SECONDS_PER_DAY - (days[i] > 0 and 60 or 0)
        times[id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", at)
    end
    return cards, times
end

local POMB_ID_A = "aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa"
local POMB_ID_B = "bbbbbbbb-1111-4bbb-8bbb-bbbbbbbbbbbb"
local YELLOW_ID = "yellow-id"
local BLUE_ID = "blue-id"

local SERVERS = {}

---Make a project and a home whose user config points at a Pomb.
---@param project the project's `.dev/config.toml`
---@return the project root
---@return the home directory
local function setup(project)
    local root = support.sandbox({ [".dev/config.toml"] = project }, {})
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'field_prefix = "runner"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    ))
    return root, home
end

---Make the environment a board test runs dev in.
---@param home the home directory from `setup`
---@param extra variables to add or replace
---@return the environment
local function env_of(home, extra)
    local env = {
        HOME = home,
        XDG_STATE_HOME = home .. "/state",
        CLAUDE_SESSION_ID = "one",
        DEV_AGENT = "dotfiles/one",
        DEV_PASS_LOCK = home .. "/pass.lock",
    }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return env
end

local sync

---Run dev on a board project, pointing the user config at its fake Pomb first.
---@param root the project root
---@param home the home directory
---@param args the command line after `dev`
---@param extra variables to add to the environment
---@return the output
---@return the exit code
local function dev(root, home, args, extra)
    if SERVERS[root] then
        sync(root, home)
    end
    return support.dev(root, args, { env = env_of(home, extra) })
end

local BOARDS = '[{"id":"board-1","name":"dotfiles","archived":false}]'
local DETAIL = '{"id":"board-1","name":"dotfiles","columns":['
    .. '{"id":"col-backlog","name":"'
    .. support.COLUMN_NAME.BACKLOG
    .. '"},{"id":"col-ready","name":"'
    .. support.COLUMN_NAME.READY
    .. '"},'
    .. '{"id":"col-progress","name":"'
    .. support.COLUMN_NAME.PROGRESS
    .. '"},'
    .. '{"id":"col-review","name":"'
    .. support.COLUMN_NAME.REVIEW
    .. '"},{"id":"col-done","name":"'
    .. support.COLUMN_NAME.DONE
    .. '"}]}'
local COLORS = '[{"id":"'
    .. YELLOW_ID
    .. '","value":"yellow","label":"1 Pomodoro"},'
    .. '{"id":"'
    .. BLUE_ID
    .. '","value":"blue","label":"3 Pomodori"},'
    .. '{"id":"white-id","value":"white","label":"Unsized"}]'
local EXPORT = '{"tasks":['
    .. support.pomb_export_task({
        id = POMB_ID_A,
        name = "First",
        column_id = READY_COLUMN,
        color_id = false,
    })
    .. ","
    .. support.pomb_export_task({
        id = POMB_ID_B,
        name = "Second",
        column_id = READY_COLUMN,
        position = 2,
        color_id = false,
    })
    .. "]}"

local CLOSED_URL = "http://127.0.0.1:1"
local GATEWAY = "<html>bad gateway</html>"

---Make the server answer the way the old curl stub answered, from the control files in `root`.
---A `down` file points the config at a closed port, and a `gateway` file makes every answer a 502.
---A `who.json` file answers whoami.
---An `unset_url` file leaves `url` out of the config while the server still runs.
---@param root the project root
---@param home the home directory
function sync(root, home)
    -- Point the user config at the server, at a closed port when down, or at nothing when unset
    local function control(name)
        return fs.read(root .. "/" .. name)
    end
    local server = SERVERS[root]
    local url = fs.exists(root .. "/down") and CLOSED_URL or server.url
    local config = { "[board.pomb]" }
    if not fs.exists(root .. "/unset_url") then
        config[#config + 1] = `url = "{url}"`
    end
    config[#config + 1] = 'field_prefix = "runner"'
    config[#config + 1] = 'token = "pass:secrets/worker/token/pomb"'
    config[#config + 1] = ""
    assert(fs.write(home .. "/.config/dev/config.toml", table.concat(config, "\n")))

    -- Define the routes the server answers with
    local function routes_for(export, with_dead)
        -- Answer every request with a gateway error when asked
        local routes = {}
        if fs.exists(root .. "/gateway") then
            routes[#routes + 1] = { path = "*", status = 502, body = GATEWAY }
            return routes
        end

        -- Refuse writes with a held claim when asked
        if fs.exists(root .. "/held") then
            routes[#routes + 1] = {
                method = "PATCH",
                path = "*",
                status = 409,
                body = '{"code":"claim_held","message":"the card holds a live claim"}',
            }
        end

        -- Answer whoami with the credential a test wrote, when it did
        local who = control("who.json")
        if who then
            routes[#routes + 1] = {
                path = "/api/v1/auth/whoami",
                status = tonumber((control("who_status"))),
                body = who,
            }
        end

        -- Serve the second card's links and the first card with its parent
        local links_b = control("links_b.json")
        if links_b then
            routes[#routes + 1] = { path = "/api/tasks/" .. POMB_ID_B .. "/links", body = links_b }
        end
        local parent = ',"parent":{"id":"'
            .. POMB_ID_B
            .. '","name":"Epic"},"children_done":1,'
            .. '"children_total":3}'
        local first = support.export_task(export, POMB_ID_A)
        if first then
            first = first:gsub("}$", function()
                return parent
            end)
        else
            first = '{"id":"' .. POMB_ID_A .. '"' .. parent
        end

        -- Stage a dead copy of the card routes when asked
        local dead
        if with_dead and fs.exists(root .. "/detail_once") then
            local plain = routes_for(export)
            table.insert(plain, 1, { path = "/api/tasks/*", status = -1 })
            dead = server:stage_copy("dead", plain)
        end

        -- Serve the card routes and the board routes
        routes[#routes + 1] = { path = "/api/tasks/" .. POMB_ID_A, body = first, copy = dead }
        routes[#routes + 1] =
            { path = "/api/tasks/" .. POMB_ID_A:sub(1, 8), body = first, copy = dead }
        routes[#routes + 1] = {
            path = "/api/tasks/cccccccc-2222-4ccc-8ccc-cccccccccccc",
            body = control("big.json"),
        }
        routes[#routes + 1] = {
            path = "/api/tasks/dddddddd-2222-4ddd-8ddd-dddddddddddd",
            body = control("small.json"),
        }
        for _, board in ipairs({ "board-1", "board-3" }) do
            routes[#routes + 1] =
                { path = "/api/boards/" .. board .. "/colors", body = control("colors.json") }
            routes[#routes + 1] =
                { path = "/api/boards/" .. board .. "/fields", body = control("fields.json") }
        end
        routes[#routes + 1] = { path = "/api/boards", body = control("boards.json") }
        routes[#routes + 1] = { path = "/api/boards/board-1", body = control("detail.json") }
        routes[#routes + 1] = { path = "/api/boards/board-3", body = control("ci.json") }
        routes[#routes + 1] = { path = "/api/boards/board-3/export-data", body = export }
        routes[#routes + 1] = {
            path = "/api/boards/board-3/tasks",
            body = export and support.export_page(export) or '{"items":[],"next_cursor":null}',
        }
        local page = control("page.json")
        if page then
            routes[#routes + 1] = { path = "/api/boards/board-1/tasks", body = page }
        end

        -- Serve the cards' own routes, the create route and the fallbacks
        local after = control("after_post.json")
        local owner_body = after and '{"holder":{"kind":"agent","name":"dotfiles/one"},"fence":1}'
            or nil
        local own = support.pomb_task_routes({ export = export, owner_body = owner_body })
        for _, route in ipairs(own) do
            routes[#routes + 1] = route
        end
        routes[#routes + 1] = {
            method = "POST",
            path = "/api/tasks",
            body = '{"id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","name":"x","column_id":"col-backlog"}',
        }
        routes[#routes + 1] = { method = "GET", path = "/api/tasks/*/links", body = "[]" }
        routes[#routes + 1] = { method = "GET", path = "/api/tasks/*/comments", body = "[]" }
        routes[#routes + 1] = {
            method = "GET",
            path = "/api/tasks/*",
            status = 404,
            body = '{"code":"not_found","message":"task not found"}',
        }
        routes[#routes + 1] = { path = "*", body = '{"ok":true}' }
        return routes
    end

    -- Install the routes and stage the copy served after a create
    local export = control("export.json")
    local routes = routes_for(export, true)
    local after = control("after_post.json")
    if after then
        local staged = server:stage_copy("after_post", routes_for(after))
        for _, route in ipairs(routes) do
            if route.method == "POST" and route.path == "/api/tasks" then
                route.copy = staged
            end
        end
    end
    server:set(routes)
end

---Read what Pomb was sent, one `METHOD TARGET body=BODY` line per request.
---@param root the project root
---@return the request log
local function requests(root)
    return SERVERS[root]:requests()
end

---Read the bodies Pomb was sent, one per line.
---@param root the project root
---@return the bodies
local function sent_bodies(root)
    local lines = {}
    for body in requests(root):gmatch("\n?%u+ %S+ body=([^\n]+)") do
        lines[#lines + 1] = body
    end
    return table.concat(lines, "\n") .. (#lines > 0 and "\n" or "")
end

---Make a Pomb project with a fake server, a stub `gpg` and a stub `pomb`.
---@param opts `locked` makes the stub `gpg` refuse
---@return the project root
---@return the home directory
local function pomb(opts)
    -- Set up a Pomb project and write the answers the server serves
    opts = opts or {}
    local root, home = setup(table.concat({
        "[board]",
        'backend = "pomb"',
        'name = "dotfiles"',
        "",
    }, "\n"))
    for name, body in pairs({
        ["boards.json"] = BOARDS,
        ["detail.json"] = DETAIL,
        ["colors.json"] = COLORS,
        ["export.json"] = EXPORT,
        ["fields.json"] = support.FIELDS,
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Start a fake Pomb server for the project
    SERVERS[root] = support.fake_http({})

    -- Stub gpg so it hands out the token or stays locked
    support.gpg_stub(root, opts.locked and "exit 1" or ('echo "' .. TOKEN .. '"'))

    -- Stub the pomb binary, which status looks for
    executable(`{root}/bin/pomb`, "#!/bin/sh\nexit 0\n")
    return root, home
end

---Run dev on a Pomb project with `ROOT` set.
---@param root the project root
---@param home the home directory
---@param args the command line after `dev`
---@param extra variables to add to the environment
---@return the output
---@return the exit code
local function pomb_dev(root, home, args, extra)
    local env = { ROOT = root }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return dev(root, home, args, env)
end

---Name the offline queue file of the board `dotfiles`.
---@param home the home directory
---@return the path
local function queue_path(home)
    return home .. "/state/dev/boards/dotfiles.queue"
end

---List the calls Pomb was sent, one `METHOD TARGET` line each.
---@param root the project root
---@return the calls
local function calls(root)
    local lines = {}
    for method, target in requests(root):gmatch("\n?(%u+) (%S+) body=") do
        lines[#lines + 1] = method .. " " .. target .. "\n"
    end
    return table.concat(lines)
end

---Run `board add` in process as a planner, the role that may file into Ready.
---@param args the add arguments
---@param backend the board
---@return the result
local function add_as_planner(args, backend)
    local result
    support.with_env("DEV_AGENT", "dotfiles/planner", function()
        result = cmd_board.run("add", args, backend)
    end)
    return result
end

---Run a function with a user config that sets one `[board.pomb]` token setting, or none.
---@param key the setting's key, such as `verifier_token`
---@param set whether the config sets it
---@param run the function to run
local function with_standing_token(key: string, set: boolean, run: () -> ())
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    local text = set and table.concat({ "[board.pomb]", key .. ' = "t"', "" }, "\n") or ""
    assert(fs.write(home .. "/.config/dev/config.toml", text), "write failed")
    local previous = dev_os.getenv("HOME")
    dev_os.setenv("HOME", home)
    local passed, err = pcall(run)
    dev_os.setenv("HOME", previous)
    assert(passed, err)
end

return {
    with_standing_token = with_standing_token,
    add_as_planner = add_as_planner,
    POMB_ID_A = POMB_ID_A,
    POMB_ID_B = POMB_ID_B,
    YELLOW_ID = YELLOW_ID,
    BLUE_ID = BLUE_ID,
    SERVERS = SERVERS,
    BOARDS = BOARDS,
    DETAIL = DETAIL,
    COLORS = COLORS,
    EXPORT = EXPORT,
    setup = setup,
    env_of = env_of,
    dev = dev,
    sync = sync,
    requests = requests,
    sent_bodies = sent_bodies,
    pomb = pomb,
    pomb_dev = pomb_dev,
    queue_path = queue_path,
    calls = calls,
    ASK_TASTE = ASK_TASTE,
    TOKEN = TOKEN,
    FROZEN_NAP_SECS = FROZEN_NAP_SECS,
    HOLD_AFTER_NAPS = HOLD_AFTER_NAPS,
    ID_A = ID_A,
    ID_B = ID_B,
    ID_C = ID_C,
    ID_D = ID_D,
    MOVED_A = MOVED_A,
    TRIMMED_NOTICE = TRIMMED_NOTICE,
    LEAD = LEAD,
    PROGRESS_COLUMN = PROGRESS_COLUMN,
    READY_COLUMN = READY_COLUMN,
    BACKLOG_COLUMN = BACKLOG_COLUMN,
    ICEBOX_COLUMN = ICEBOX_COLUMN,
    LIVE_LEASE = LIVE_LEASE,
    PROGRESS_NAME = PROGRESS_NAME,
    V1 = V1,
    SCAFFOLD = SCAFFOLD,
    COMPOSED = COMPOSED,
    V2 = V2,
    LEAD_USER = LEAD_USER,
    executable = executable,
    fake = fake,
    only_comment_reads = only_comment_reads,
    sample = sample,
    planned = planned,
    COMMENT_1 = COMMENT_1,
    COMMENT_2 = COMMENT_2,
    BODY_COLUMN = BODY_COLUMN,
    with_comments = with_comments,
    colored = colored,
    outcomes = outcomes,
    as_agent = as_agent,
    PLANNER = PLANNER,
    blocked_cards = blocked_cards,
    with_taste = with_taste,
    new_card_args = new_card_args,
    NOW = NOW,
    aged = aged,
    stamp = stamp,
}
