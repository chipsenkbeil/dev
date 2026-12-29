--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local eq = testing.eq
local board = require("@dev/cmd/board")
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local TOKEN = board_support.TOKEN
local FROZEN_NAP_SECS = board_support.FROZEN_NAP_SECS
local HOLD_AFTER_NAPS = board_support.HOLD_AFTER_NAPS
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local PROGRESS_COLUMN = board_support.PROGRESS_COLUMN
local READY_COLUMN = board_support.READY_COLUMN
local BACKLOG_COLUMN = board_support.BACKLOG_COLUMN
local LIVE_LEASE = board_support.LIVE_LEASE
local LEAD_USER = board_support.LEAD_USER
local executable = board_support.executable
local fake = board_support.fake
local colored = board_support.colored

local BOARDS = '[{"id":"board-1","name":"dotfiles","archived":false}]'

local DETAIL = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
    .. '{"id":"col-icebox","name":"Icebox"},{"id":"col-backlog","name":"Backlog"},'
    .. '{"id":"col-ready","name":"Ready"},{"id":"col-progress","name":"In Progress"},'
    .. '{"id":"col-review","name":"Review"},{"id":"col-blocked","name":"Blocked"},'
    .. '{"id":"col-done","name":"Done","is_done":true}]}'

local GATED_DETAIL = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
    .. '{"id":"col-ready","name":"Ready"},{"id":"col-parked","name":"Parked","stage":"waiting"},'
    .. '{"id":"col-landed","name":"Landed","gate_pending":true},'
    .. '{"id":"col-shipped","name":"Shipped","is_done":true}]}'

local COLORS = '[{"id":"yellow-id","value":"yellow","label":"1 Pomodoro"},'
    .. '{"id":"green-id","value":"green","label":"Two"},{"id":"blue-id","value":"blue","label":"Three"},'
    .. '{"id":"red-id","value":"red","label":"More"},{"id":"white-id","value":"white","label":"Unsized"}]'

local FIRST_CARD = {
    id = ID_A,
    name = "First",
    column_id = READY_COLUMN,
    color_id = "yellow-id",
    labels = { "docs" },
    description = "Why it matters.",
    fields = '{"runner.checks":[{"run":"dev test"},{"on":["local"],"run":"dev lint"}]}',
}

local function export_with_first_card(first)
    return '{"tasks":['
        .. support.pomb_export_task({
            id = ID_B,
            name = "Second",
            column_id = READY_COLUMN,
            position = 2,
            color_id = false,
        })
        .. ","
        .. support.pomb_export_task(setmetatable(first or {}, { __index = FIRST_CARD }))
        .. ","
        .. support.pomb_export_task({
            id = ID_C,
            name = "Early",
            column_id = BACKLOG_COLUMN,
            color_id = "white-id",
        })
        .. "]}"
end

local EXPORT = export_with_first_card()

---Make an export of a planned Ready card with a files field and other cards with theirs.
---@param first_files the lines of the Ready card's files field, none for no field
---@param others the other cards, each with an id, a column and a files field
local function export_with_files(
    first_files: string?,
    others: { { id: string, column: string, files: string } }
): string
    local fields = support.ready_fields()
    if first_files then
        fields = fields:gsub("}$", ',"runner.files":"' .. first_files .. '"}')
    end
    local tasks = {
        support.pomb_export_task(setmetatable({
            description = support.READY_DESCRIPTION_JSON,
            subtasks = support.subtasks(support.READY_OUTCOMES),
            fields = fields,
        }, { __index = FIRST_CARD })),
    }
    for index, other in ipairs(others) do
        tasks[#tasks + 1] = support.pomb_export_task({
            id = other.id,
            name = "Other " .. index,
            column_id = support.column_id(other.column),
            position = index + 1,
            color_id = false,
            fields = '{"runner.files":"' .. other.files .. '"}',
        })
    end
    return '{"tasks":[' .. table.concat(tasks, ",") .. "]}"
end

local PLANNED_TEXT = support.READY_DESCRIPTION_JSON

local READY_FIELDS = support.ready_fields()

local SUBTASKS = support.subtasks(support.READY_OUTCOMES)

local SUBTASKS_DONE = support.subtasks(support.READY_OUTCOMES, true)

local PLANNED_EXPORT = export_with_first_card({
    description = PLANNED_TEXT,
    subtasks = SUBTASKS,
    fields = READY_FIELDS,
})

local PLANNED_DONE_EXPORT = export_with_first_card({
    description = PLANNED_TEXT,
    subtasks = SUBTASKS_DONE,
    fields = READY_FIELDS,
})

local WORKING_EXPORT = export_with_first_card({
    description = PLANNED_TEXT,
    subtasks = SUBTASKS,
    fields = READY_FIELDS,
    column_id = PROGRESS_COLUMN,
    holder = "project-run/a",
    lease_expires_at = LIVE_LEASE,
})

local COMMENTS = '[{"id":"aaaaaaaa-1111-4111-8111-111111111111","author":"api-token","actor_kind":"api_token",'
    .. '"token_name":"worker","created_at":"2026-10-27T09:30:12Z","body":"first\\nline"},'
    .. '{"id":"dddddddd-4444-4444-8444-444444444444","author":"x","actor_kind":"user",'
    .. '"token_name":null,"created_at":"2026-10-27T10:00:00Z","body":"mine? no"}]'

local TASK = '{"id":"'
    .. ID_A
    .. '","name":"First","column_id":"'
    .. READY_COLUMN
    .. '","color_id":"yellow-id","labels":["docs"]}'

local IDS = { first = ID_A, second = ID_B, links = ID_C }

local SERVERS = {}

local OVERRIDES = {}

---Answer a route ahead of the standard Pomb routes for one sandbox.
local function override(root, routes)
    OVERRIDES[root] = routes
end

---Read what Pomb was sent, the request lines with their headers.
local function requests(root)
    return SERVERS[root]:requests()
end

---The link line of the first card, under the server of this sandbox.
local function link_a(root)
    return "link: " .. SERVERS[root].url .. "/t/" .. ID_A
end

local function base_url(root)
    return SERVERS[root].url
end

---Close the server's port so that a request is refused at the connection, as curl exit 7 was.
local function refuse_connections(root)
    SERVERS[root]:halt()
end

---Start a fresh server for a sandbox whose first one stopped listening, and point the config at it.
local function restart_server(root, home)
    local config = home .. "/.config/dev/config.toml"
    local old = SERVERS[root].url
    SERVERS[root] = support.fake_http({})
    local text = assert(fs.read(config))
    local at = assert(text:find(old, 1, true))
    assert(fs.write(config, text:sub(1, at - 1) .. SERVERS[root].url .. text:sub(at + #old)))
end

local function sync(root)
    support.pomb_plan_sync(SERVERS[root], root, IDS, OVERRIDES[root])
end

---Point a Luau snippet that builds a pomb backend at the sandbox's server.
local function pomb_script(root, script)
    sync(root)
    return (script:gsub("https://pomb%.example", base_url(root)))
end

---Find the first request whose line holds `needle`, with its header lines.
local function block_with(log, needle)
    local found
    for line in log:gmatch("[^\n]+") do
        if line:sub(1, 2) ~= "  " then
            if found then
                break
            end
            if line:find(needle, 1, true) then
                found = { line }
            end
        elseif found then
            found[#found + 1] = line
        end
    end
    return found and table.concat(found, "\n")
end

---How many requests a log holds.
local function request_count(log)
    local count = 0
    for line in log:gmatch("[^\n]+") do
        if line:sub(1, 2) ~= "  " then
            count = count + 1
        end
    end
    return count
end

---Turn the shell cases the old stub took into routes, the form `PATH) body='JSON'; status=N ;;`.
local function parse_cases(text)
    local routes = {}
    for line in text:gmatch("[^\n]+") do
        local path, rest = line:match("^(%S+)%) (.*)$")
        if path then
            local body = rest:match("body='(.-)'")
            local status = tonumber(rest:match("status=(%d+)"))
            if body or status then
                routes[#routes + 1] = { path = path, body = body or "", status = status }
            end
        end
    end
    return routes
end

local function curl_with(root, replacement)
    override(root, parse_cases(replacement))
end

local function queue_file(home)
    return home .. "/state/dev/boards/dotfiles.queue"
end

---Make a sandbox with a fake Pomb server, a home and stubbed commands.
---
---A claim loop that a take starts lives about two seconds by default, then ends by itself and
---deletes its state file. With `opts.long_loop` it lasts until the test ends, so a test that takes
---a card and then runs more commands still finds the loop. A test that watches the loop end by
---itself leaves `long_loop` off.
---@param opts the sandbox options, such as export, project, user, locked and long_loop
local function sandbox(opts)
    -- Write the project config in a fresh sandbox
    opts = opts or {}
    local root = support.sandbox({
        [".dev/config.toml"] = opts.project or table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
        }, "\n"),
    }, {})

    -- Start a fake server and point the user config at it
    local home = support.tempdir()
    SERVERS[root] = support.fake_http({})
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    local user = opts.user
        or table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'field_prefix = "runner"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    assert(
        fs.write(
            home .. "/.config/dev/config.toml",
            (user:gsub("https://pomb%.example", SERVERS[root].url))
        )
    )

    -- Write the files the fake server answers from
    local export = opts.export or EXPORT
    for name, body in pairs({
        ["boards.json"] = BOARDS,
        ["detail.json"] = opts.detail or DETAIL,
        ["colors.json"] = COLORS,
        ["fields.json"] = opts.fields or support.FIELDS,
        ["export.json"] = export,
        ["task.json"] = opts.task or (not export:find(ID_A, 1, true) and TASK or nil),
        ["comments.json"] = COMMENTS,
        ["links.json"] = opts.links or "[]",
        ["holder_links.json"] = opts.holder_links or "[]",
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Stretch every nap of the stub sleep when the claim loop has to outlive the test
    if opts.long_loop then
        assert(fs.write(root .. "/freeze", ""))
    end

    -- Stub the security, sleep and gpg commands, with a password store gpg reads
    executable(
        root .. "/bin/security",
        table.concat({
            "#!/bin/sh",
            "exit 1",
            "",
        }, "\n")
    )
    executable(
        root .. "/bin/sleep",
        table.concat({
            "#!/bin/sh",
            "nap=0.2",
            '[ -e "$ROOT/freeze" ] && nap=' .. FROZEN_NAP_SECS,
            'if [ -e "$ROOT/hold" ]; then',
            '    echo >>"$ROOT/naps"',
            '    while [ "$(wc -l <"$ROOT/naps")" -gt '
                .. HOLD_AFTER_NAPS
                .. ' ] && [ -e "$ROOT/hold" ]; do',
            "        " .. os.which("sleep") .. " 0.05",
            "    done",
            "fi",
            "exec " .. os.which("sleep") .. ' "$nap"',
            "",
        }, "\n")
    )
    support.gpg_stub(
        root,
        table.concat({
            'printf "gpg %s args=%s\\n" "$*" "$args" >>"$ROOT/calls"',
            'env >"$ROOT/env"',
            opts.locked and "exit 1" or ('echo "' .. TOKEN .. '"'),
        }, "\n")
    )

    -- Stub the pomb binary, which status looks for
    executable(`{root}/bin/pomb`, "#!/bin/sh\nexit 0\n")

    -- Stub ci with one trunk pipeline, or the pipelines and runs a test writes to disk
    executable(
        root .. "/bin/ci",
        table.concat({
            "#!/bin/sh",
            [[[ "$*" != "--json --version" ] || { echo "{\"protocol\":${CI_PROTOCOL:-132}}"; exit 0; }]],
            'echo "$*" >>"$ROOT/ci_calls"',
            '[ ! -e "$ROOT/ci_down" ] || exit 1',
            'case "$*" in',
            '*"run --list"*|*"run ls"*)',
            '    if [ "$1" = -C ] && [ -d "$2/.ci" ]; then cat "$2"/.ci/*; exit 0; fi',
            [[    cat "$ROOT/ci_pipelines" 2>/dev/null || echo '{"name":"trunk","on":{"change":false,"nightly":true,"trunk":true}}']],
            "    exit 0",
            "    ;;",
            '*" ps -a "*)',
            "    ;;",
            '*" ps "*)',
            "    run=",
            '    for arg in "$@"; do',
            '        [ "$prev" = ps ] && run=$arg',
            "        prev=$arg",
            "    done",
            '    cat "$ROOT/ci_run_$run.json" 2>/dev/null || exit 1',
            "    exit 0",
            "    ;;",
            "esac",
            "pipeline=",
            'for arg in "$@"; do',
            '    [ "$prev" = --pipeline ] && pipeline=$arg',
            "    prev=$arg",
            "done",
            [[cat "$ROOT/ci_$pipeline.json" 2>/dev/null || cat "$ROOT/ci.json" 2>/dev/null || echo '{"runs":[]}']],
            "",
        }, "\n")
    )
    return root, home
end

---How much of each sandbox's request log `follow_owner` has read, by root.
local OWNER_SEEN = {}

local function follow_owner(root)
    local log = requests(root)
    local seen = OWNER_SEEN[root] or 0
    OWNER_SEEN[root] = #log
    for line in log:sub(seen + 1):gmatch("[^\n]+") do
        local name = line:match('^POST /api/tasks/[%w%-]+/owner body={"name":"([^"]*)"')
        if name and not fs.exists(root .. "/owner_held") then
            fs.write(root .. "/owner_name", name)
        elseif line:match("^POST /api/tasks/[%w%-]+/owner/release ") then
            fs.remove(root .. "/owner_name")
        end
    end
end

local function dev(root, home, args, opts)
    -- Build the environment of the child
    opts = opts or {}
    local env = {
        HOME = home,
        ROOT = root,
        XDG_STATE_HOME = home .. "/state",
        CI = "",
        DEV_AGENT = opts.agent == nil and "dotfiles/one" or opts.agent,
        DEV_PASS_LOCK = root .. "/pass.lock",
    }
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end

    -- Sync the fake server and run dev
    sync(root)
    local out, code, errors = support.dev(root, args, {
        env = env,
        split = opts.split,
        input = opts.input,
        cwd = opts.cwd,
    })

    -- Record the owner changes the run made
    follow_owner(root)
    return out, code, errors
end

local function read(root, name)
    return fs.read(root .. "/" .. name) or ""
end

---The states ci reports for a run.
local TRUNK = {
    FAILED = "failed",
    PASSED = "passed",
    RUNNING = "running",
    INTERRUPTED = "interrupted",
}

---Make the stub ci list one trunk run with a state.
---@param root the sandbox root
---@param state the state ci reports, such as `failed` or `passed`
local function trunk_run(root, state)
    assert(
        fs.write(
            `{root}/ci.json`,
            `\{"runs":[\{"run":"f52f00","commit":"bfc5286929de46def983313c3f7376d351a3ed1a","pipeline":"trunk","status":"{state}"}]}`
        )
    )
end

---Make a sandbox with an initialised local board, which needs no server.
---@return the sandbox root
---@return the home directory
local function local_sandbox()
    local root, home = sandbox({
        project = table.concat({ "[board]", 'backend = "local"', 'name = "mine"', "" }, "\n"),
    })
    local out, code = dev(root, home, { "board", "init" })
    assert(code == 0, out)
    return root, home
end

local BOARD = os.quote(runtime.exe) .. " __board "

local function occurrences(text, word)
    return select(2, text:gsub(word, ""))
end

local function shell(root, lock, script, secs, extra)
    local env = {
        PASSWORD_STORE_DIR = root .. "/store",
        PATH = root .. "/bin:" .. os.getenv("PATH"),
        ROOT = root,
        DEV_PASS_LOCK = lock,
        DEV_PASS_LOCK_SECS = secs or "60",
    }
    for name, value in pairs(extra or {}) do
        env[name] = value
    end
    return os.capture({ "sh", "-c", script }, { env = env, stderr = "stdout" })
end

local SECURITY = table.concat({
    "#!/bin/sh",
    [[printf 'security %s\n' "$*" >>"$ROOT/seccalls"]],
    [[case "$1" in]],
    "find-generic-password)",
    [[    [ -f "$ROOT/kc" ] || exit 44]],
    [[    cat "$ROOT/kc"]],
    "    ;;",
    "-i)",
    "    read -r line",
    [[    service=${line#*-s \"}]],
    [[    printf 'put %s\n' "${service%%\"*}" >>"$ROOT/seccalls"]],
    [[    token=${line##*-w \"}]],
    [[    printf '%s\n' "${token%\"}" >"$ROOT/kc"]],
    "    ;;",
    "delete-generic-password)",
    [[    rm -f "$ROOT/kc"]],
    "    ;;",
    "esac",
    "",
}, "\n")

local function with_security(root, body)
    executable(root .. "/bin/security", body or SECURITY)
end

---Build the line that runs the keep-alive loop on a state file named `state` in the sandbox.
---@param root the sandbox root
---@param ticks the most renewals to send
---@param tick_time the seconds between two renewals
---@param tokenfile the role token file, nil for none
---@param reference the token reference, nil for a pass entry
---@param idle the idle limit in seconds, `seen` and `card_seen` stamp files, nil to run no idle stop
local function keepalive(root, ticks, tick_time, tokenfile, reference, idle)
    sync(root)
    local tail = tokenfile and " " .. tokenfile or (idle and ' ""' or "")
    if idle then
        tail ..= ` {idle.limit} {idle.seen} {idle.card_seen or '""'}`
    end
    return BOARD
        .. "keepalive "
        .. root
        .. "/state card 7 "
        .. ticks
        .. " "
        .. base_url(root)
        .. " "
        .. (reference or "pass:Agents/x")
        .. " "
        .. tick_time
        .. " dotfiles/x 900"
        .. tail
end

local SUBTASKS_CARD = {
    id = ID_A,
    name = "First",
    column_id = READY_COLUMN,
    color_id = "yellow-id",
    labels = { "docs" },
    description = "## Problem\\nWhy.\\n\\n## Change\\n- x\\n\\n## Out of scope\\nnone",
    subtasks = '[{"id":"sub-a","name":"A works","done":false},'
        .. '{"id":"sub-b","name":"B works","done":true}]',
    fields = '{"runner.checks":[{"run":"dev test"}]}',
}

local function export_with_subtasks_card(card)
    return '{"tasks":['
        .. support.pomb_export_task(setmetatable(card or {}, { __index = SUBTASKS_CARD }))
        .. "]}"
end

local SUBTASKS_EXPORT = export_with_subtasks_card()

local BACKLOG_EXPORT = export_with_subtasks_card({ column_id = BACKLOG_COLUMN })

local WORK_SECRET = "pomb_WORKtoken0123456789"

local LEAD_SECRET = "pomb_LEADtoken0123456789"

local function two_tokens(root)
    support.gpg_stub(
        root,
        table.concat({
            'printf "gpg %s\\n" "$*" >>"$ROOT/calls"',
            'case "$*" in',
            "*lead*) echo " .. LEAD_SECRET .. " ;;",
            "*) echo " .. WORK_SECRET .. " ;;",
            "esac",
        }, "\n")
    )
end

local function epic_sandbox(children_done, ticked)
    -- Turn the card into an epic with every subtask ticked or none
    local export = SUBTASKS_EXPORT:gsub('"done":%a+', '"done":' .. tostring(ticked))
        :gsub('"labels":%["docs"%]', '"kind":"epic","labels":["docs"]')

    -- Describe its children
    local task = '{"id":"'
        .. ID_A
        .. '","name":"First","column_id":"'
        .. READY_COLUMN
        .. '","color_id":"yellow-id","kind":"epic",'
        .. '"children_total":2,"children_done":'
        .. children_done
        .. ',"labels":[]}'

    -- Give the board a work token and a lead token
    local root, home = sandbox({ export = export, task = task, user = LEAD_USER })
    two_tokens(root)
    return root, home
end

local EPIC_TASK = '{"id":"' .. ID_A .. '","kind":"epic","children_total":3,"children_done":%d}'

local function far_sandbox(column, links)
    -- Default to a blocker on the other board
    local link = links
        or '[{"kind":"blocked_by",'
            .. '"target_id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","board_id":"board-2"}]'

    -- Write the other board's files and the blocker card
    local root, home = sandbox({ links = link })
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles"},{"id":"board-2","name":"ci"}]'
        )
    )
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"ci","swimlanes":[],"columns":['
                .. '{"id":"far-ready","name":"Ready"},'
                .. '{"id":"far-done","name":"Done","is_done":true}]}'
        )
    )
    assert(
        fs.write(
            root .. "/far.json",
            '{"id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","name":"Far","column_id":"'
                .. column
                .. '","labels":[]}'
        )
    )

    -- Hand back the sandbox
    return root, home
end

local QUESTION_COMMENT = '[{"id":"qqqqqqqq-1111-4111-8111-111111111111","author":"api-token",'
    .. '"actor_kind":"api_token","token_name":"worker","created_at":"2026-10-27T09:30:12Z",'
    .. '"body":"Which way?","kind":"question","question":{"text":"Which way?","choices":['
    .. '{"label":"Ship it","column_id":"col-ready"},{"label":"Park it","column_id":"col-icebox"}],'
    .. '"recommended":1,"why":"w","answer":%s}}]'

local function heartbeats(root)
    local count = 0
    for _ in requests(root):gmatch("/owner/renew") do
        count = count + 1
    end
    return count
end

local function wait_until(test)
    for _ = 1, 100 do
        if test() then
            return true
        end
        os.run({ "sleep", "0.1" })
    end
    return false
end

local function state_file(home)
    return home .. "/state/dev/board/" .. ID_A
end

local function loop_pid(home)
    return assert(read(home, "state/dev/board/" .. ID_A):match("pid=(%d+)"))
end

local function loop_gone(pid)
    return wait_until(function()
        return os.capture({ "ps", "-p", pid, "-o", "command=" }, { stderr = "null" })
            :find("keepalive", 1, true) == nil
    end)
end

local function settle(root)
    local before
    repeat
        before = heartbeats(root)
        os.run({ "sleep", "0.6" })
    until heartbeats(root) == before
    return before
end

local function export_fetches(root, home, steps)
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "%s",
        steps
    )
    local out, code = os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PASSWORD_STORE_DIR = root .. "/store",
            PATH = root .. "/bin:" .. os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })
    eq(code, 0, out)
    local _, fetches = requests(root):gsub("export%-data", "")
    return fetches
end

---Answer only the routes given as the old stub's shell cases, `PATH) printf 'BODY\nSTATUS' ;;`.
local function answering(root, cases)
    local routes = {}
    for line in cases:gmatch("[^\n]+") do
        local path, body, status = line:match("^(%S+)%) printf '(.*)\\n(%d+)' ;;$")
        if path then
            routes[#routes + 1] = { path = path, body = body, status = tonumber(status) }
        end
    end
    override(root, {
        prepend = routes,
        transform = function(route: support.Route)
            route.body = ""
            route.status = 200
            return route
        end,
    })
end

local function wait_flags(args)
    local flags = {}
    for i = 1, #args, 2 do
        flags[(args[i]:gsub("^%-%-", ""))] = args[i + 1]
    end
    return flags
end

local function waiter(replies)
    -- Record what each wait was asked
    local seen = { afters = {}, kinds = {}, timeouts = {}, naps = {}, notices = {} }
    local backend = {}
    function backend:wait(after, kinds, timeout)
        seen.timeouts[#seen.timeouts + 1] = timeout or "default"
        seen.afters[#seen.afters + 1] = after or "none"
        seen.kinds[#seen.kinds + 1] = table.concat(kinds, ",")
        local reply = table.remove(replies, 1)
        backend.last = reply.message
        return reply.got, reply.message, reply.oldest, reply.refused
    end

    -- Answer the other reads the wait command makes
    function backend:failure()
        return support.failure_of(backend.last)
    end
    function backend:columns()
        return backend.rows or {}
    end

    -- Hand back the backend with what it saw
    return backend, seen
end

local function waited(replies, args, opts)
    -- Default the options
    opts = opts or {}

    -- Let a test change the world before a numbered wait
    local backend, seen = waiter(replies)
    if opts.before then
        local inner = backend.wait
        function backend:wait(...)
            local change = opts.before[#seen.afters + 1]
            if change then
                change()
            end
            return inner(self, ...)
        end
    end

    -- Answer card reads, failing as the test asks
    function backend:cards()
        local down = opts.cards_errors and table.remove(opts.cards_errors, 1)
        if down then
            backend.last = down
            return nil, down
        end
        if opts.cards_error then
            backend.last = opts.cards_error
            return nil, opts.cards_error
        end
        backend.last = nil
        return opts.cards or {}
    end

    -- Answer comment reads, failing or vanishing as the test asks
    if opts.comments then
        function backend:comments(id)
            if opts.comments_errors and table.remove(opts.comments_errors, 1) then
                backend.last = "Pomb refused the read."
                return nil, backend.last
            end
            if opts.comments_gone and opts.comments_gone[id] then
                backend.last = "Board refused: Pomb answered 404: not found."
                return nil, backend.last
            end
            backend.last = nil
            if opts.reads then
                opts.reads[#opts.reads + 1] = id
            end
            return opts.comments[id] or {}
        end
    end

    -- Answer blocker reads for the cards the test marks
    function backend:blocked(id)
        if opts.blocked_error then
            backend.last = opts.blocked_error
            return nil, opts.blocked_error
        end
        backend.last = nil
        return (opts.blockers or {})[id] == true
    end

    -- Run the wait command with the clock, naps and notices stubbed
    local path = opts.path or support.tempdir() .. "/wait"
    local result = board.wait(backend, wait_flags(args), {
        stem = path,
        nap = function(seconds: number)
            seen.naps[#seen.naps + 1] = seconds
        end,
        random = function()
            return 0
        end,
        now = function()
            if type(opts.now) == "function" then
                return opts.now(#seen.afters)
            end
            return opts.now or 0
        end,
        notice = function(line: string)
            seen.notices[#seen.notices + 1] = line
        end,
    })
    return result, seen, path
end

local function got(cursor, ...)
    return { got = { cursor = cursor, events = { ... } } }
end

local function taken(maker)
    local result
    support.with_env("XDG_STATE_HOME", support.tempdir(), function()
        local card = colored("green")
        card.column = support.COLUMN_NAME.READY
        local backend = fake({ card })
        backend.root = "/proof"
        backend.timed = false
        function backend:claim()
            return 7
        end
        function backend:keepalive()
            return 0
        end
        local args = { "cccccccc", "--as", "dotfiles/implementer/cccccccc" }
        result = board.take(backend, args, { new_workspace = maker })
    end)
    return result
end

return {
    DETAIL = DETAIL,
    GATED_DETAIL = GATED_DETAIL,
    COLORS = COLORS,
    FIRST_CARD = FIRST_CARD,
    export_with_first_card = export_with_first_card,
    export_with_files = export_with_files,
    EXPORT = EXPORT,
    PLANNED_TEXT = PLANNED_TEXT,
    READY_FIELDS = READY_FIELDS,
    SUBTASKS = SUBTASKS,
    PLANNED_EXPORT = PLANNED_EXPORT,
    PLANNED_DONE_EXPORT = PLANNED_DONE_EXPORT,
    WORKING_EXPORT = WORKING_EXPORT,
    TASK = TASK,
    refuse_connections = refuse_connections,
    restart_server = restart_server,
    override = override,
    requests = requests,
    link_a = link_a,
    base_url = base_url,
    pomb_script = pomb_script,
    block_with = block_with,
    request_count = request_count,
    curl_with = curl_with,
    queue_file = queue_file,
    sandbox = sandbox,
    sync = sync,
    dev = dev,
    read = read,
    TRUNK = TRUNK,
    trunk_run = trunk_run,
    local_sandbox = local_sandbox,
    BOARD = BOARD,
    occurrences = occurrences,
    shell = shell,
    SECURITY = SECURITY,
    with_security = with_security,
    keepalive = keepalive,
    export_with_subtasks_card = export_with_subtasks_card,
    SUBTASKS_EXPORT = SUBTASKS_EXPORT,
    BACKLOG_EXPORT = BACKLOG_EXPORT,
    WORK_SECRET = WORK_SECRET,
    LEAD_SECRET = LEAD_SECRET,
    two_tokens = two_tokens,
    epic_sandbox = epic_sandbox,
    EPIC_TASK = EPIC_TASK,
    far_sandbox = far_sandbox,
    QUESTION_COMMENT = QUESTION_COMMENT,
    heartbeats = heartbeats,
    wait_until = wait_until,
    state_file = state_file,
    loop_pid = loop_pid,
    loop_gone = loop_gone,
    settle = settle,
    export_fetches = export_fetches,
    answering = answering,
    waiter = waiter,
    waited = waited,
    got = got,
    taken = taken,
}
