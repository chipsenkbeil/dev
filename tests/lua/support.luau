--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local runtime = require("@dev/runtime")
local board = require("@dev/board")
local clock = require("@dev/board/clock")
local testenv = require("@dev/testenv")

local M = {}

local HALT_ATTEMPTS = 100
local HALT_NAP_SECS = 0.02

---The dev binary the suites run.
M.DEV = runtime.exe

---The script that runs dev under the fakes of fake_env.luau, the way LUA_INIT did.
M.FAKE_DEV = assert(
    fs.realpath((arg[0]:match("^(.*)/tests/lua/") or ".") .. "/tests/lua/fixtures/fake_dev.luau")
)

export type Route = {
    ---the request method, any when unset
    method: string?,
    ---the request path, a prefix when it ends in `*`
    path: string,
    ---the status, 200 when unset, 0 to close the connection unanswered, -1 to stop listening and
    ---then reset the connection, so later connects are refused
    status: number?,
    ---the response headers as `Name: value`
    headers: { string }?,
    ---the response body
    body: string?,
    ---a text the request target, headers or body must hold
    contains: string?,
    ---`SRC>DEST`, files to copy when the route answers
    copy: string?,
}

export type FakeHttp = {
    ---the loopback port the server listens on
    port: number,
    ---the base url, `http://127.0.0.1:PORT`
    url: string,
    ---the file the server records requests in
    log: string,
    ---the directory of the routes and bodies
    dir: string,
    ---the process id of the server
    pid: string,
}

local FakeHttp = {}
FakeHttp.__index = FakeHttp

local function route_line(server, route)
    local body = "-"
    if route.body then
        body = server.bodies[route.body]
        if not body then
            server.counted = server.counted + 1
            body = "body" .. server.counted
            server.bodies[route.body] = body
            assert(fs.write(server.dir .. "/" .. body, route.body))
        end
    end
    local headers = route.headers and table.concat(route.headers, "|") or "-"
    return table.concat({
        route.method or "*",
        route.path,
        tostring(route.status or 200),
        headers,
        body,
        route.contains or "-",
        route.copy or "-",
    }, "\t")
end

---Replace the routes the server answers, which it reads again on every request.
---@param routes the routes, the first match wins
---@param file the routes file to write, `routes.tsv` by default
function FakeHttp:set(routes, file)
    local lines = {}
    for index, route in ipairs(routes) do
        lines[index] = route_line(self, route)
    end
    local target = self.dir .. "/" .. (file or "routes.tsv")
    assert(fs.write(target, table.concat(lines, "\n") .. "\n", { atomic = true }))
end

---Write a routes file the server does not read yet, for a route to switch to with `copy`.
---@param name the file name without `.tsv`
---@param routes the routes, the first match wins
---@return the file, to put in a route's `copy` as `PATH>` plus `self:path()`
function FakeHttp:stage(name, routes)
    self:set(routes, name .. ".tsv")
    return self.dir .. "/" .. name .. ".tsv"
end

---The file the server reads its routes from.
---@return the routes file
function FakeHttp:path()
    return self.dir .. "/routes.tsv"
end

---Read what the server recorded, one `METHOD TARGET body=BODY` line per request with its headers
---indented below.
---@return the log, empty when nothing arrived
function FakeHttp:requests()
    return fs.read(self.log) or ""
end

---Kill the server on purpose and wait until it is gone, so a later `vanished` does not report it.
function FakeHttp:halt()
    if self.pid == "" then
        return
    end
    os.run({
        "sh",
        "-c",
        'kill "$1" 2>/dev/null; i=0; while kill -0 "$1" 2>/dev/null && [ "$i" -lt "$2" ]; do sleep "$3"; i=$((i + 1)); done',
        "sh",
        self.pid,
        tostring(HALT_ATTEMPTS),
        tostring(HALT_NAP_SECS),
    })
    self.pid = ""
end

---Say why the server is gone, when it is gone with no `exit` line in its events file, which means
---something ended it that the suite did not.
---@return the sentence, nil for a live server and one that logged exit
function FakeHttp:vanished(): string?
    if self.pid == "" then
        return nil
    end
    if os.run({ "kill", "-0", self.pid }, { stderr = "null" }) == 0 then
        return nil
    end

    -- Read the events, where an exit line means the server stopped on its own route
    local events = self.log .. ".events"
    local last = "none"
    for line in (fs.read(events) or ""):gmatch("[^\n]+") do
        if line == "exit" then
            return nil
        end
        last = line
    end
    return string.format(
        "The fake HTTP server with pid %s is gone with no exit line in %s, so something ended it (last event: %s).",
        self.pid,
        events,
        last
    )
end

---Stop the server and remove its directory.
function FakeHttp:stop()
    local gone = self:vanished()
    if gone then
        os.stderr:write(gone, "\n")
    end
    self:halt()
    fs.remove(self.dir, { recursive = true })
end

---Start the fake HTTP server of examples/fake_http.rs on a free loopback port.
---@param routes the routes, the first match wins
---@return the running server, to stop with `server:stop()`
function M.fake_http(routes)
    -- Find the built server binary
    local exe = fs.dirname(runtime.exe) .. "/examples/fake_http"
    assert(fs.exists(exe), exe .. " is not built, run cargo build --examples")

    -- Give the server its own directory and routes
    local dir = assert(fs.realpath(M.tempdir()))
    local server = setmetatable({
        dir = dir,
        log = dir .. "/requests.log",
        port = 0,
        url = "",
        pid = "",
        bodies = {},
        counted = 0,
    }, FakeHttp)
    server:set(routes)

    -- Start it in the background and keep its process id
    local code = os.run({
        "sh",
        "-c",
        '"$1" "$2/routes.tsv" --log "$2/requests.log" >"$2/port" & echo $! >"$2/pid"',
        "sh",
        exe,
        dir,
    })
    assert(code == 0, "fake_http did not start")
    server.pid = assert(fs.read(dir .. "/pid")):gsub("%s+", "")

    -- Wait for it to print the port it listens on
    for _ = 1, 100 do
        local port = tonumber((fs.read(dir .. "/port") or ""):match("^(%d+)"))
        if port then
            server.port = port
            server.url = "http://127.0.0.1:" .. port
            os.on_exit(function()
                server:stop()
            end)
            return server
        end
        os.nap(0.05)
    end
    server:stop()
    error("fake_http printed no port")
end

---@section fake Pomb on fake_http (shared by the board suites)

---Write a routes file the server can switch to later, and return the `copy` field that switches
---to it. A route that carries the result answers once and then every later request meets the
---staged routes, which is how a suite makes the fake remember a claim or a call count.
---@param name the name of the stage
---@param routes the routes of the stage
---@return the `copy` field to put on the route that triggers the switch
function FakeHttp:stage_copy(name, routes)
    return self:stage(name, routes) .. ">" .. self:path()
end

---Split the raw JSON of an export document into one JSON text per task.
---@param text the export document, `{"tasks":[...]}`
---@return the tasks
function M.export_lines(text)
    local lines = {}
    local _, open = text:find('^%s*{%s*"tasks"%s*:%s*%[')
    if not open then
        return lines
    end

    -- Cut each top-level object out of the array, whatever key leads it
    local depth = 0
    local first = 0
    local in_string = false
    local escaped = false
    for at = open + 1, #text do
        local char = text:sub(at, at)
        if in_string then
            if escaped then
                escaped = false
            elseif char == "\\" then
                escaped = true
            elseif char == '"' then
                in_string = false
            end
        elseif char == '"' then
            in_string = true
        elseif char == "{" then
            if depth == 0 then
                first = at
            end
            depth += 1
        elseif char == "}" then
            depth -= 1
            if depth == 0 then
                lines[#lines + 1] = text:sub(first, at)
            end
        end
    end
    return lines
end

---Decode a task's raw JSON and read its id field.
---@param line the task JSON
---@return the id, or nil when the row holds none
function M.task_id(line)
    local row = json.decode(line)
    if type(row) ~= "table" or type(row.id) ~= "string" then
        return nil
    end
    return row.id
end

---Find the raw JSON of the task whose decoded id field is `id`.
---@param text the export document, `{"tasks":[...]}`
---@param id the full task id
---@return the task JSON, or nil when no row has that id
function M.export_task(text, id)
    for _, line in ipairs(M.export_lines(text)) do
        if M.task_id(line) == id then
            return line
        end
    end
    return nil
end

---Give a task's raw JSON the owner a claim would have made.
---@param line the task JSON
---@param name the agent name that holds it
---@return the task JSON
function M.owned_task(line, name)
    line = line:gsub(',"owner":.*,"claim_fence":%d+}$', "}")
    return (
        line:gsub("^{", function()
            return '{"owner":{"holder":{"kind":"agent","name":"'
                .. name
                .. '"},"lease_expires_at":null,"live":true,"fence":7},"claim":{"fence":7},'
        end, 1)
    )
end

export type PombRoutes = {
    ---the board id the task list and export hang from, `board-1` by default
    board: string?,
    ---the agent name that holds every task a single read answers
    owner: string?,
    ---the raw export document
    export: string,
    ---the status of a move, 200 by default
    move_status: number?,
    ---the body of a move
    move_body: string?,
    ---the `copy` field to put on a claim, to switch to the owned routes
    owner_stage: string?,
    ---the body of a claim and a renew, `{"live":true,"fence":7}` by default
    owner_body: string?,
}

---The routes of the task endpoints a fake Pomb answers from an export document: the task list
---and export of the board, one task by id and by its first eight characters, and the claim,
---move, comment and link calls of each task.
---@param opts what to answer
---@return the routes
function M.pomb_task_routes(opts)
    -- Answer each task by id and by its short prefix
    local board = opts.board or "board-1"
    local lines = M.export_lines(opts.export)
    local routes = {}
    local ids = {}
    for _, line in ipairs(lines) do
        local id = assert(M.task_id(line), line)
        ids[#ids + 1] = id
        local body = opts.owner and M.owned_task(line, opts.owner) or line
        routes[#routes + 1] = { path = "/api/tasks/" .. id, body = body }
        routes[#routes + 1] = { path = "/api/tasks/" .. id:sub(1, 8), body = body }
    end

    -- Answer the write calls of each task
    for _, id in ipairs(ids) do
        local base = "/api/tasks/" .. id
        routes[#routes + 1] = {
            path = base .. "/move",
            status = opts.move_status,
            body = opts.move_body or '{"ok":true}',
        }
        routes[#routes + 1] = {
            path = base .. "/owner",
            body = opts.owner_body or '{"live":true,"fence":7}',
            copy = opts.owner_stage,
        }
        routes[#routes + 1] =
            { path = base .. "/owner/renew", body = opts.owner_body or '{"ok":true}' }
        routes[#routes + 1] = { path = base .. "/links", body = '{"ok":true}' }
        routes[#routes + 1] = { path = base .. "/owner/release" }
        routes[#routes + 1] = { path = base .. "/comments", body = "[]" }
    end

    -- Answer the board's task list and export
    routes[#routes + 1] = {
        path = "/api/boards/" .. board .. "/tasks",
        body = '{"items":[' .. table.concat(lines, ",") .. '],"next_cursor":null}',
    }
    routes[#routes + 1] = { path = "/api/boards/" .. board .. "/export-data", body = opts.export }
    return routes
end

---@endsection

---Turn an export-data answer into the page of the task list that holds the same tasks.
---@param export the `{"tasks":[...]}` text
---@return the `{"items":[...],"next_cursor":null}` text
function M.export_page(export)
    return '{"items":' .. (export:match('^{"tasks":(.*)}%s*$') or "[]") .. ',"next_cursor":null}'
end

---Put a Luau snippet in a file.
---@param code the snippet
---@return the file
function M.script(code)
    local path = assert(fs.mktemp({ prefix = "snippet" }))
    assert(fs.write(path, code))
    return path
end

---Return the command line that runs a Luau snippet under dev.
---@param code the snippet
---@param ... the words the snippet reads from `arg`
---@return the command line
function M.eval(code, ...)
    return { runtime.exe, "-l", M.script(code), ... }
end

---Return the command line that runs a Luau snippet that sits beside a `.luaurc` with `aliases`.
---@param aliases the alias names and the folders they stand for
---@param code the snippet
---@param ... the words the snippet reads from `arg`
---@return the command line
function M.eval_aliased(aliases, code, ...)
    local dir = M.tempdir()
    assert(fs.write(dir .. "/.luaurc", json.encode({ aliases = aliases })))
    assert(fs.write(dir .. "/snippet.luau", code))
    return { runtime.exe, "-l", dir .. "/snippet.luau", ... }
end

---Return the local backend's board file path for a test home.
---@param home the test home
---@param name the board name
---@return the board file
function M.board_file(home, name)
    return home .. "/state/dev/boards/" .. name .. ".json"
end

---Remove the landing turn card `dev board init` made from a local board file, to leave a test
---with only the cards it adds.
---@param path the local board file
function M.drop_turn_card(path)
    -- Keep every card but the turn card
    local doc = assert(json.decode(assert(fs.read(path))))
    local kept = {}
    for _, card in ipairs(doc.cards) do
        if card.name ~= board.TURN_NAME then
            kept[#kept + 1] = card
        end
    end

    -- Save the board file without it
    doc.cards = kept
    assert(fs.write(path, json.encode(doc)))
end

---Look a card up in a fake backend's own list.
---@param backend the fake to search
---@param id the card id
---@return the card with that id, nil when none matches
---@return why no card was found, nil when one was found
function M.listed_card(backend, id)
    local cards, message = backend:cards()
    if not cards then
        return nil, message
    end
    for _, listed in ipairs(cards) do
        if listed.id == id then
            return listed
        end
    end
    return nil, "no card " .. id
end

---Write the record `Backend:failure` holds after a fake backend answered with a refusal text.
---@param message what the fake returned, nil after an answer that succeeded
---@return the record, nil when the fake did not fail
function M.failure_of(message)
    if type(message) ~= "string" then
        return nil
    end
    local Reason = board.TransportReason
    local lowered = message:lower()
    local code = lowered:match("curl exit (%d+)")
    local status = lowered:match("pomb answered (%d+)")
    if code then
        return { reason = Reason.UNREACHABLE, detail = { url = "https://p", code = tonumber(code) } }
    elseif lowered:find("pass timed out", 1, true) then
        return { reason = Reason.PASS_TIMEOUT, detail = {} }
    elseif lowered:find("pass is locked or has no entry", 1, true) then
        return { reason = Reason.PASS_ENTRY, detail = {} }
    elseif lowered:find("answer dev cannot read", 1, true) then
        return { reason = Reason.UNREADABLE, detail = {} }
    end
    return { reason = Reason.REFUSED, detail = { status = tonumber(status) } }
end

---Put a card in a column of a local board file, the way a landed card arrives, so the proof guard
---on a move into Release or Done never reads it.
---@param path the local board file
---@param id the card id or a prefix of it
---@param column the column display name, one of `COLUMN_NAME`
function M.place(path, id, column)
    -- Find the column's id
    local doc = assert(json.decode(assert(fs.read(path))))
    local column_id
    for _, row in ipairs(doc.columns) do
        if row.name == column then
            column_id = row.id
        end
    end
    assert(column_id, "no column " .. column)

    -- Move the card into it
    for _, card in ipairs(doc.cards) do
        if card.id:sub(1, #id) == id then
            card.column_id = column_id
        end
    end

    -- Save the board file
    assert(fs.write(path, json.encode(doc)))
end

---Flag a column of a local board file `gate_pending`, the landed column that waits for trunk runs.
---@param path the local board file
---@param column the column display name, one of `COLUMN_NAME`
function M.flag_gate(path, column)
    local doc = assert(json.decode(assert(fs.read(path))))
    local found = false
    for _, row in ipairs(doc.columns) do
        row.gate_pending = row.name == column
        found = found or row.gate_pending
    end
    assert(found, "no column " .. column)
    assert(fs.write(path, json.encode(doc)))
end

---Make a temporary directory, which the test runner removes when the case ends.
---@param opts `suite` keeps the directory until the suite ends
---@return the new directory
function M.tempdir(opts: { suite: boolean? }?)
    return testenv.tempdir(opts)
end

---Run `run` with an environment variable set, then put the variable back.
---@param name the variable
---@param value the value, empty when nil
---@param run the body to run
function M.with_env(name, value, run)
    local previous = os.getenv(name)
    os.setenv(name, value or "")
    local ok, err = pcall(run)
    os.setenv(name, previous or "")
    assert(ok, err)
end

---Run `run` with HOME pointing at a temporary home whose user config holds `text`.
---@param text the content of `~/.config/dev/config.toml`
---@param run the body to run
function M.with_user_config(text, run)
    -- Make a home that holds the user config
    local home = M.tempdir()
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }), "mkdir failed")
    assert(fs.write(home .. "/.config/dev/config.toml", text), "write failed")

    -- Point HOME at it while the body runs
    local previous = os.getenv("HOME")
    os.setenv("HOME", home)
    local ok, err = pcall(run)

    -- Put HOME back and surface a failure of the body
    os.setenv("HOME", previous)
    assert(ok, err)
end

---The author and committer a test's git commits carry.
M.GIT_IDENT = {
    GIT_AUTHOR_NAME = "t",
    GIT_AUTHOR_EMAIL = "t@example.com",
    GIT_COMMITTER_NAME = "t",
    GIT_COMMITTER_EMAIL = "t@example.com",
}

---Run git in a directory with the test identity and no signing, failing the test when git fails.
---@param dir the repository directory
---@param ... the git arguments
function M.git(dir, ...)
    local argv = { "git", "-C", dir, "-c", "commit.gpgsign=false", ... }
    local code = os.run(argv, { stdout = "null", stderr = "null", env = M.GIT_IDENT })
    assert(code == 0, "git failed: " .. table.concat({ ... }, " "))
end

---The user and email a test's jj commits carry.
M.JJ_IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }

---Run a command with no output, failing the test when it fails.
---@param argv the command and its arguments
---@param env the extra environment, none when nil
function M.quietly(argv, env)
    local code = os.run(argv, { stdout = "null", stderr = "null", env = env })
    assert(code == 0, "failed: " .. table.concat(argv, " "))
end

---Run `run` with environment variables set, then put each back.
---@param vars the variables by name
---@param run the body to run
function M.with_vars(vars, run)
    local previous = {}
    for name, value in pairs(vars) do
        previous[name] = os.getenv(name)
        os.setenv(name, value)
    end
    local passed, err = pcall(run)
    for name in pairs(vars) do
        os.setenv(name, previous[name] or "")
    end
    assert(passed, err)
end

---Run `run` with `os.which` answering the named tools, then put the lookup back.
---@param tools a path for a present tool and false for a missing one, by name
---@param run the body to run
function M.with_tools(tools, run)
    local previous = os.which
    os.which = function(tool: string)
        local answer = tools[tool]
        if answer == nil then
            return previous(tool)
        end
        return answer or nil
    end
    local passed, err = pcall(run)
    os.which = previous
    assert(passed, err)
end

---Report whether a tool is on PATH.
---@param tool the tool name
function M.has_tool(tool)
    return os.which(tool) ~= nil
end

---Make an empty bare git repository to push to.
---@return the repository directory
function M.bare_remote()
    local bare = M.tempdir()
    M.quietly({ "git", "init", "--bare", "-q", "-b", "master", bare })
    return bare
end

---Make a jj project whose base commit is published as master to a bare remote.
---@return the project root
function M.jj_project()
    local root = assert(fs.realpath(M.tempdir()))
    M.quietly({ "jj", "git", "init", root }, M.JJ_IDENT)
    M.quietly({ "jj", "-R", root, "git", "remote", "add", "origin", M.bare_remote() }, M.JJ_IDENT)
    assert(fs.write(root .. "/base", "1"))
    M.quietly({ "jj", "-R", root, "commit", "-m", "base" }, M.JJ_IDENT)
    M.quietly({ "jj", "-R", root, "bookmark", "create", "master", "-r", "@-" }, M.JJ_IDENT)
    M.quietly(
        { "jj", "-R", root, "git", "push", "--remote", "origin", "--bookmark", "master" },
        M.JJ_IDENT
    )
    return root
end

---Make a git project whose base commit is published as master to a bare remote.
---@return the project root
function M.git_project()
    local root = assert(fs.realpath(M.tempdir()))
    M.quietly({ "git", "init", "-q", "-b", "master", root })
    assert(fs.write(root .. "/base", "1"))
    M.git(root, "add", "-A")
    M.git(root, "commit", "-q", "-m", "base")
    M.git(root, "remote", "add", "origin", M.bare_remote())
    M.git(root, "push", "-q", "origin", "master")
    return root
end

---Resolve a name to a commit in a repository.
---@param dir the repository directory
---@param name a ref or revision
---@return the full commit id
function M.rev(dir, name)
    return (os.capture({ "git", "-C", dir, "rev-parse", name }):match("^(%x+)"))
end

local STUB = table.concat({
    "#!/bin/sh",
    'echo "$(basename "$0") $* cwd=$PWD"',
    'exit "${STUB_CODE:-0}"',
    "",
}, "\n")
local ASYNC_WAIT_SECONDS = 120
---Make a project directory with a `.dev` directory and stub tools in `bin`.
---
---Each stub prints its name, its arguments and its directory, then exits with `STUB_CODE`.
---@param files file contents by path under the project
---@param tools the stubs to make, `make`, `npm`, `cargo` and `ast-grep` when nil
---@return the project's real path
function M.sandbox(files, tools)
    -- Lay out the project and its tool directory
    local root = assert(fs.realpath(M.tempdir()))
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.mkdir(root .. "/bin", { parents = true }))

    -- Write the files the test asked for
    for name, text in pairs(files) do
        assert(fs.mkdir(fs.dirname(root .. "/" .. name), { parents = true }))
        assert(fs.write(root .. "/" .. name, text))
    end

    -- Make each stub tool executable
    for _, tool in ipairs(tools or { "make", "npm", "cargo", "ast-grep" }) do
        assert(fs.write(root .. "/bin/" .. tool, STUB))
        assert(os.run({ "chmod", "755", root .. "/bin/" .. tool }) == 0, "chmod failed")
    end
    return root
end

---Write the fake `ci` into a sandbox's `bin`.
---
---It answers `--json --version` with the protocol in `CI_PROTOCOL`, 132 when unset, and counts the
---call in `log.version`. Any other call logs its arguments to `log` under root, prints the
---`<second argument>.json` file, `create.json` for `new` and `delete.json` for `rm`, and for
---`targets` the `shapes.json` file after it, then exits with the number in an `rc` file under
---root when one exists, or the number in `rc_shapes` for `box targets` alone. From protocol 143,
---`box targets` prints `shapes.json` alone and `target ls` prints `target_ls.json`. From protocol
---150, `machine` takes the place of `box`, `sizes` of `targets` and `move` of `retag`, and each
---prints the file of its old word.
---Like each real client, it refuses the other protocol's forms with 2, and that includes a
---`--ttl` with a unit before 134, a bare number on `--ttl` or `--wait` from it, `--shape` and
---`--size`, and the lifetime of `extend` as a flag or as a word.
---@param root the project's real path from `sandbox`
function M.fake_ci(root)
    local body = table
        .concat({
            "#!/bin/sh",
            'protocol="${CI_PROTOCOL:-132}"',
            'if [ "$*" = "--json --version" ]; then',
            '    echo version >> "%s/log.version"',
            '    printf \'{"protocol":%%s}\\n\' "$protocol"',
            "    exit 0",
            "fi",
            'group="$1"',
            'verb="$2"',
            'case "$1" in',
            'box) [ "$protocol" -lt 150 ] || exit 2 ;;',
            'machine) [ "$protocol" -ge 150 ] || exit 2; group=box ;;',
            "esac",
            'case "$1 $2" in',
            '"machine sizes") verb=targets ;;',
            '"machine move") verb=retag ;;',
            "esac",
            'case "$group $verb" in',
            '"box new"|"box rm"|"box targets") [ "$protocol" -ge 134 ] || exit 2 ;;',
            '"box create"|"box delete") [ "$protocol" -lt 134 ] || exit 2 ;;',
            '"target ls") [ "$protocol" -ge 143 ] || exit 2 ;;',
            "esac",
            'prev=""',
            'for arg in "$@"; do',
            '    case "$prev:$arg" in',
            '    --ttl:*[!0-9]*) [ "$protocol" -ge 134 ] || exit 2 ;;',
            "    --wait:*[!0-9]*) ;;",
            '    --ttl:*|--wait:*) [ "$protocol" -lt 134 ] || exit 2 ;;',
            "    esac",
            '    case "$1:$arg" in',
            "    box:--size|machine:--shape) exit 2 ;;",
            '    machine:--target) [ "$verb" != retag ] || exit 2 ;;',
            '    machine:--ttl|machine:--keep) [ "$verb" != extend ] || exit 2 ;;',
            "    esac",
            '    prev="$arg"',
            "done",
            'case "$1 $verb $4" in',
            '"box extend -"*) ;;',
            '"box extend "*|"machine extend -"*) exit 2 ;;',
            "esac",
            'echo "$*" >> "%s/log"',
            'doc="$verb"',
            'case "$doc" in new) doc=create ;; rm) doc=delete ;; esac',
            '[ "$group $verb" != "target ls" ] || doc=target_ls',
            '[ "$group $verb" != "box targets" ] || [ "$protocol" -lt 143 ] || doc=shapes',
            'cat "%s/$doc.json"',
            '[ "$verb" != targets ] || [ "$protocol" -ge 143 ] || cat "%s/shapes.json"',
            '[ "$group $verb" != "box targets" ] || [ ! -f "%s/rc_shapes" ] || exit "$(cat "%s/rc_shapes")"',
            '[ ! -f "%s/rc" ] || exit "$(cat "%s/rc")"',
            "",
        }, "\n")
        :format(root, root, root, root, root, root, root, root)
    assert(fs.write(root .. "/bin/ci", body))
    assert(os.run({ "chmod", "755", root .. "/bin/ci" }) == 0, "chmod failed")
end

local PASS_ENTRIES = {
    "secrets/worker/token/pomb",
    "secrets/lead/token/pomb",
    "secrets/reviewer/token/pomb",
    "secrets/verifier/token/pomb",
    "Agents/x",
    "Agents/y",
}

---Stub `gpg` in a sandbox's `bin` and lay an empty entry file for each entry the board tests read.
---
---dev.secret reads the store in `PASSWORD_STORE_DIR`, which `M.dev` points at `store` under root,
---and runs the `gpg` on the PATH on an entry file that exists. The stub runs `body` with its
---arguments set to `read ENTRY`, where ENTRY is the entry gpg was asked to decrypt, and the
---arguments gpg got in `$args`.
---@param root the project's real path from `sandbox`
---@param body the shell lines after the shebang, which print the token and may log the call
---@param extra more entries to lay a file for
function M.gpg_stub(root, body, extra)
    local store = root .. "/store"
    local entries = table.clone(PASS_ENTRIES)
    local more = extra or {}
    table.move(more, 1, #more, #entries + 1, entries)
    for _, entry in ipairs(entries) do
        local file = store .. "/" .. entry .. ".gpg"
        assert(fs.mkdir(fs.dirname(file), { parents = true }))
        assert(fs.write(file, ""))
    end
    local script = table.concat({
        "#!/bin/sh",
        "for last; do :; done",
        'entry=${last#"$PASSWORD_STORE_DIR/"}',
        "entry=${entry%.gpg}",
        'args="$*"',
        'set -- read "$entry"',
        body,
        "",
    }, "\n")
    assert(fs.write(root .. "/bin/gpg", script))
    assert(os.run({ "chmod", "755", root .. "/bin/gpg" }) == 0, "chmod failed")
end

export type DevOpts = {
    ---where to run, the project root when nil
    cwd: string?,
    ---the exit code the stubs return
    code: string?,
    ---more environment variables, and FAKE_DEV to run under fake_env.luau
    env: { [string]: string }?,
    ---keep standard error apart and return it as a third value
    split: boolean?,
}

local function invocation(root, args, opts)
    local fake = opts.env and opts.env.FAKE_DEV
    local argv = fake and { runtime.exe, "-l", M.FAKE_DEV } or { runtime.exe }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    local env = {
        DEV_SELF = runtime.exe,
        DEV_BOARD_TOKEN = "",
        PASSWORD_STORE_DIR = root .. "/store",
        PATH = root .. "/bin:" .. os.getenv("PATH"),
        XDG_CONFIG_HOME = M.tempdir(),
    }
    env.STUB_CODE = opts.code
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end
    env.FAKE_DEV = nil
    return argv, { cwd = opts.cwd or root, stderr = "stdout", env = env }
end

---Run `dev` on a project with its `bin` first on PATH.
---@param root the project root from `sandbox`
---@param args the command line after `dev`
---@param opts where to run and what to set
---@return standard output, with standard error merged in unless `opts.split` is set
---@return dev's exit code, nil when it did not exit
---@return standard error alone, only when `opts.split` is set
function M.dev(root, args, opts)
    -- Build the command and, when asked, keep standard error apart
    opts = opts or {}
    local argv, run = invocation(root, args, opts)
    local errors
    if opts.split then
        errors = assert(fs.mktemp({ prefix = "stderr" }))
        run.stderr = errors
    end

    -- Run it with or without input
    local out, code
    if opts.input then
        out, code = os.capture_input(argv, opts.input, run)
    else
        out, code = os.capture(argv, run)
    end

    -- Return standard error as a third value when kept apart
    if errors then
        local text = fs.read(errors) or ""
        fs.remove(errors)
        return out, code, text
    end
    return out, code
end

export type Running = {
    ---whether the command has exited
    finished: () -> boolean,
    ---the output and exit code once it has exited
    wait: () -> (string, number?),
}

---Start `dev` on a project in the background.
---@param root the project root from `sandbox`
---@param args the command line after `dev`
---@param opts where to run and what to set
---@return the handle of the started command
function M.dev_async(root, args, opts)
    -- Wrap the command so it records its output and then its exit status
    local argv, run = invocation(root, args, opts or {})
    local dir = M.tempdir()
    local out, status = dir .. "/out", dir .. "/status"
    local line = os.command(argv)
        .. " >"
        .. out
        .. " 2>&1; echo $? >"
        .. status
        .. ".tmp; mv "
        .. status
        .. ".tmp "
        .. status

    -- Start it in the background
    assert(
        os.run({ "sh", "-c", "(" .. line .. ") &" }, { cwd = run.cwd, env = run.env }) == 0,
        "start failed"
    )

    -- Hand back a handle that polls for the status file
    local function finished()
        return fs.is_file(status)
    end
    return {
        finished = finished,
        wait = function()
            local waited = 0
            while not finished() and waited < ASYNC_WAIT_SECONDS * 10 do
                os.nap(0.1)
                waited = waited + 1
            end
            return fs.read(out) or "", tonumber((fs.read(status) or ""):match("%d+"))
        end,
    }
end

export type PombExportTask = {
    ---task id
    id: string,
    ---task name
    name: string,
    ---id of the column the task sits in
    column_id: string,
    ---id of the swimlane the task sits in, left out by default
    swimlane_id: string?,
    ---name of the agent that owns the task
    holder: string?,
    ---end of the owner's lease as a timestamp, null by default
    lease_expires_at: string?,
    ---counter of the latest claim, 0 by default
    claim_fence: number?,
    ---place in the column, 1 by default
    position: number?,
    ---id of the card's color, false for a null one, left out by default
    color_id: (string | false)?,
    ---label names, none by default
    labels: { string }?,
    ---card kind such as "epic", left out by default
    kind: string?,
    ---description as JSON string content, left out by default
    description: string?,
    ---raw JSON of the subtasks value, left out by default
    subtasks: string?,
    ---raw JSON object of the card's field values, left out by default
    fields: string?,
}

---Build one task of Pomb's export-data endpoint as the endpoint sends it.
---
---The owner carries only its holder and its lease, the time limit on the hold. The fence of the
---latest claim, the counter a write must present to prove it still holds the task, rides on the
---task as `claim_fence`, which is 0 for a task never claimed.
---@param task the task to build
---@return the task object
function M.pomb_export_task(task)
    -- Fill the defaults and the owner
    local claim_fence = task.claim_fence or 0
    local position = task.position or 1
    local task_labels = task.labels or {}
    local owner = "null"
    if task.holder then
        local lease = task.lease_expires_at and ('"' .. task.lease_expires_at .. '"') or "null"
        owner = '{"holder":{"kind":"agent","name":"'
            .. task.holder
            .. '"},"lease_expires_at":'
            .. lease
            .. "}"
    end

    -- Render the swimlane, color and labels
    local swimlane = task.swimlane_id and ('"swimlane_id":"' .. task.swimlane_id .. '",') or ""
    local color = ""
    if task.color_id == false then
        color = '"color_id":null,'
    elseif task.color_id then
        color = '"color_id":"' .. task.color_id .. '",'
    end
    local labels = {}
    for _, label in ipairs(task_labels) do
        labels[#labels + 1] = '"' .. label .. '"'
    end

    -- Add the optional fields
    local extra = ""
    if task.kind then
        extra = extra .. ',"kind":"' .. task.kind .. '"'
    end
    if task.description then
        extra = extra .. ',"description":"' .. task.description .. '"'
    end
    if task.subtasks then
        extra = extra .. ',"subtasks":' .. task.subtasks
    end
    if task.fields then
        extra = extra .. ',"fields":' .. task.fields
    end
    if task.history then
        extra = extra .. ',"history":' .. task.history
    end

    -- Assemble the task object
    return '{"id":"'
        .. task.id
        .. '","name":"'
        .. task.name
        .. '","column_id":"'
        .. task.column_id
        .. '",'
        .. swimlane
        .. '"position":'
        .. position
        .. ","
        .. color
        .. '"labels":['
        .. table.concat(labels, ",")
        .. "]"
        .. extra
        .. ',"owner":'
        .. owner
        .. ',"claim_fence":'
        .. claim_fence
        .. "}"
end

---Three outcomes that each name a deciding check, the shape a card needs to be taken.
M.READY_OUTCOMES = {
    { id = "r1", name = "a works (check: dev --remote lint)", done = false },
    { id = "r2", name = "b works (check: dev --remote lint)", done = false },
    { id = "r3", name = "c works (check: dev --remote lint)", done = false },
}

---The checks rows that decide `M.READY_OUTCOMES`.
M.READY_CHECKS = { "dev --remote lint" }

---A v4 description with its Problem, Change and Out of scope.
M.READY_DESCRIPTION = table.concat({
    "## Problem",
    "why",
    "",
    "## Change",
    "- x",
    "",
    "## Out of scope",
    "none",
}, "\n")

---`M.READY_DESCRIPTION` as the content of a JSON string.
M.READY_DESCRIPTION_JSON = M.READY_DESCRIPTION:gsub("\n", "\\n")

---Render outcomes as the raw JSON of an export's subtasks value.
---@param outcomes the outcomes
---@param done whether every subtask is ticked
---@return the subtasks array
function M.subtasks(outcomes, done)
    local parts = {}
    for _, outcome in ipairs(outcomes) do
        parts[#parts + 1] = string.format(
            '{"id":"%s","name":"%s","done":%s}',
            outcome.id,
            outcome.name,
            tostring(done == true)
        )
    end
    return "[" .. table.concat(parts, ",") .. "]"
end

---Build the runner checks field of an export card from `M.READY_CHECKS`.
---@return the fields object
function M.ready_fields()
    local runs = {}
    for _, row in ipairs(M.READY_CHECKS) do
        runs[#runs + 1] = '{"run":"' .. row .. '"}'
    end
    return '{"runner.checks":[' .. table.concat(runs, ",") .. "]}"
end

---The fields JSON of a Pomb board that defines the four runner fields.
M.FIELDS = '[{"id":"f1","key":"runner.checks","label":"Checks","kind":"table",'
    .. '"options":[],"columns":[],"required":true},'
    .. '{"id":"f2","key":"runner.allow","label":"Allow","kind":"multiselect",'
    .. '"options":["test-edits","ci-edits"],"columns":[],"required":false},'
    .. '{"id":"f3","key":"runner.tests","label":"Tests","kind":"multiline",'
    .. '"options":[],"columns":[],"required":false},'
    .. '{"id":"f4","key":"runner.files","label":"Files","kind":"multiline",'
    .. '"options":[],"columns":[],"required":false}]'

export type Column =
    "backlog"
    | "blocked"
    | "done"
    | "icebox"
    | "progress"
    | "ready"
    | "release"
    | "review"
    | "verify"

---The board column names, by constant.
M.Column = {
    BACKLOG = "backlog",
    BLOCKED = "blocked",
    DONE = "done",
    ICEBOX = "icebox",
    PROGRESS = "progress",
    READY = "ready",
    RELEASE = "release",
    REVIEW = "review",
    VERIFY = "verify",
}

---Make the JSON of a failed job in `ci ps RUN --json` that no machine ever started.
---@param cause the job's `cause`
---@return json the job's record
function M.unstarted_job(cause: string): string
    return `\{"job":"verify:macos:5","state":"failed","machine":null,"cause":"{cause}",`
        .. '"started_at":null,"steps":[]}'
end

---The JSON of jobs in `ci ps RUN --json`, as a real run records them.
M.CI_JOB = {
    PASSED = '{"job":"verify:linux:1","state":"passed","cause":null,"started_at":1000}',
    REFUSED = M.unstarted_job("cannot_run"),
    FAILED = '{"job":"verify:linux:2","state":"failed","cause":null,"started_at":1001}',
    STARTED_REFUSED = '{"job":"verify:macos:6","state":"failed","cause":"cannot_run",'
        .. '"started_at":1002}',
}

---The Pomb display name of a column, by constant.
M.COLUMN_NAME = {
    BACKLOG = "Backlog",
    BLOCKED = "Blocked",
    DONE = "Done",
    ICEBOX = "Icebox",
    IN_REVIEW = "In Review",
    PROGRESS = "In Progress",
    READY = "Ready",
    RELEASE = "Release",
    REVIEW = "Review",
    VERIFY = "Verify",
}

---Add the `--of code` a recheck review needs to the arguments of a `review` call.
---@param kind the review kind
---@param args the arguments
---@return the same list, with `--of code` appended for a recheck
function M.with_of(kind, args)
    if kind == "recheck" then
        args[#args + 1] = "--of"
        args[#args + 1] = "code"
    end
    return args
end

---Walk a card to Review through In Progress and the status note.
---
---Stops at the first step that exits non-zero.
---@param run one-command runner returning output and code
---@param id the card id
---@return the output of the last step run
---@return the exit code of the last step run, nil when it did not exit
function M.to_review(run, id)
    local steps = {
        { "board", "move", id, M.Column.PROGRESS },
        { "board", "note", id, "built, tried, learned" },
        { "board", "move", id, M.Column.REVIEW },
    }
    local out, code
    for _, args in ipairs(steps) do
        out, code = run(args)
        if code ~= 0 then
            break
        end
    end
    return out, code
end

---The id Pomb gives a column in the fixtures, from a column constant or display name.
---@param column the column constant or display name
---@return the column id
function M.column_id(column)
    return "col-" .. column
end

-- Pomb routes for the fake HTTP server
local POMB = {}

---Make the routes that answer the task list of one column, as Pomb does for `column_id`.
---
---A column of the export gets the tasks it holds, and any other column gets an empty page. A row
---keeps the description of the export, which the real list leaves out, so a test of that gap
---serves its own rows.
---@param lines one JSON text per task
---@return the routes, the first match wins
local function column_routes(lines)
    local order: { string } = {}
    local held: { [string]: { string } } = {}
    for _, line in ipairs(lines) do
        local column = line:match('"column_id":"([^"]+)"')
        if column then
            if not held[column] then
                held[column] = {}
                order[#order + 1] = column
            end
            table.insert(held[column], line)
        end
    end
    local routes = {}
    for _, column in ipairs(order) do
        routes[#routes + 1] = {
            path = "*/tasks?limit=1000&column_id=" .. column .. "*",
            body = '{"items":[' .. table.concat(held[column], ",") .. '],"next_cursor":null}',
        }
    end
    routes[#routes + 1] =
        { path = "*/tasks?limit=1000&column_id=*", body = '{"items":[],"next_cursor":null}' }
    return routes
end

local function export_lines(root)
    return M.export_lines(fs.read(root .. "/export.json") or '{"tasks":[]}')
end

local function task_of(root, id)
    return M.export_task(fs.read(root .. "/export.json") or "", id) or ""
end

local function first_task_body(root, id)
    local body = task_of(root, id)
    local named = fs.read(root .. "/owner_name")
    if named then
        body = body:gsub(',"owner":.*,"claim_fence":%d*}$', "}")
    end
    local task = fs.read(root .. "/task.json")
    if task then
        if body ~= "" then
            body = body:gsub("}$", ",") .. task:gsub("^{", "")
        else
            body = task
        end
    end
    local seats = fs.read(root .. "/task.seats.json")
    if seats then
        body = body:gsub("}$", ',"seats":') .. seats .. "}"
    end
    if named then
        named = named:gsub("%s+$", "")
        body = body:gsub(
            "^{",
            '{"owner":{"holder":{"kind":"agent","name":"'
                .. named
                .. '"},"lease_expires_at":null,"live":true,"fence":7},"claim":{"fence":7},',
            1
        )
    end
    return body
end

---Build the routes that answer like the old fake curl, from the control files in `root`.
---
---The files are read when this runs, so call `support.pomb_sync` again after a test writes one.
---Not carried over: the counters of subtask and attachment uploads, and reading a task by a short
---id prefix.
---@param root the sandbox the control files sit in
---@param first_id id of the card the task routes answer for
---@param second_id id of the card the second page of the card list holds
---@param links_id id of the card the link routes answer for
---@return the routes, the first match wins
function M.pomb_routes(root, first_id, second_id, links_id)
    local routes = {}
    local function file(name)
        return fs.read(root .. "/" .. name) or ""
    end
    local function add(route)
        routes[#routes + 1] = route
    end
    local function has(name)
        return fs.exists(root .. "/" .. name)
    end
    local page = {}
    for _, line in ipairs(export_lines(root)) do
        page[#page + 1] = line
    end
    local far = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    add({ path = "/api/boards", body = file("boards.json") })
    add({ path = "/api/boards/board-1", body = file("detail.json") })
    add({ path = "/api/boards/board-2", body = file("general.json") })
    add({ path = "*/colors", body = file("colors.json") })
    add({ path = "*/fields", body = file("fields.json") })
    add({ path = "/api/boards/board-1/bin", body = file("bin.json") })
    add({ path = "*/restore", body = file("restore.json") })
    add({ path = "*/export-data", body = file("export.json") })
    add({ path = "*/history?cursor=*", body = file("history_next.json") })
    add({ path = "*/history", body = file("history.json") })
    add({
        path = "*/tasks?limit=500&cursor=c2",
        body = '{"items":[{"id":"'
            .. second_id
            .. '","column_entered_at":"2020-02-01T00:00:00Z"}],"next_cursor":null}',
    })
    add({
        path = "*/tasks?limit=500",
        body = '{"items":[{"id":"'
            .. first_id
            .. '","column_entered_at":"2020-01-01T00:00:00.5+00:00"}],"next_cursor":"c2"}',
    })
    for _, route in ipairs(column_routes(page)) do
        add(route)
    end
    add({
        path = "*/tasks?limit=1000*",
        body = '{"items":[' .. table.concat(page, ",") .. '],"next_cursor":null}',
    })
    add({
        path = "*/tasks?*",
        body = '{"items":[{"id":"' .. first_id .. '"}],"next_cursor":null}',
    })
    add({ path = "*/attachments", body = file("attachments.json") })
    if has("label_fail") then
        add({
            method = "PATCH",
            path = "/api/tasks/" .. first_id,
            status = 400,
            body = '{"message":"nope"}',
        })
    end
    if has("delete_body") then
        add({
            method = "DELETE",
            path = "/api/tasks/" .. first_id,
            status = 403,
            body = file("delete_body"),
        })
    end
    add({ path = "/api/tasks/" .. first_id, body = first_task_body(root, first_id) })
    add({
        path = "/api/tasks/" .. far,
        status = has("far_gone") and 404 or 200,
        body = file("far.json"),
    })
    add({
        method = "GET",
        path = "/api/tasks/" .. links_id .. "/links",
        body = file("holder_links.json"),
    })
    add({ path = "*/links", body = file("links.json") })
    add({ path = "*/subtasks", body = '{"id":"sub-1","name":"x","done":false}' })
    add({
        path = "*/owner/renew",
        status = tonumber(file("hb_status")) or 200,
        body = '{"live":true,"fence":7}',
    })
    add({ path = "*/owner/release", body = "" })
    if has("answer_refusal") then
        add({ method = "POST", path = "*/answer", status = 403, body = file("answer_refusal") })
    end
    add({
        path = "*/comments/dddddddd*",
        status = 403,
        body = has("locked") and '{"code":"card_locked","message":"locked"}'
            or '{"message":"not yours"}',
    })
    add({ path = "*/comments/*", body = '{"ok":true}' })
    if has("locked") then
        add({
            method = "POST",
            path = "*/comments",
            status = 403,
            body = '{"code":"card_locked","message":"locked"}',
        })
    end
    if has("ask_refusal") then
        add({ method = "POST", path = "*/comments", status = 400, body = file("ask_refusal") })
    end
    add({ path = "*/comments", body = file("comments.json") })
    if has("owner_held") then
        add({
            path = "*/owner",
            status = 409,
            body = '{"code":"owner_held","message":"task owned by dotfiles/other '
                .. 'until 2999-01-01T00:00:00Z"}',
        })
    else
        add({
            path = "*/owner",
            body = '{"holder":{"kind":"agent","name":"x"},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
        })
    end
    if has("board_seats_status") then
        add({
            method = "PUT",
            path = "/api/boards/board-1/seats",
            status = tonumber(file("board_seats_status")),
            body = '{"code":"permission_denied","message":"seats.manage is needed"}',
        })
    end
    add({
        path = "/api/boards/board-1/seats",
        body = has("board_seats.json") and file("board_seats.json") or '{"seats":[]}',
    })
    if has("no_seat") then
        add({
            path = "*/seats/take",
            status = 404,
            body = '{"message":"the task has no such seat"}',
        })
    end
    if has("seat_drop_refused") then
        add({
            path = "*/seats?name=*",
            status = 403,
            body = '{"code":"permission_denied","message":"seats.manage is needed"}',
        })
    end
    if has("seat_refused") then
        add({
            path = "*/seats",
            status = 403,
            body = '{"code":"permission_denied","message":"the role cannot add a seat"}',
        })
    end
    add({ path = "*", body = '{"ok":true}' })
    return routes
end

---Start the fake HTTP server for a sandbox and answer with `pomb_routes`.
---@param root the sandbox
---@param first_id id of the card the task routes answer for
---@param second_id id of the card the second page of the card list holds
---@param links_id id of the card the link routes answer for
---@return the running server
function M.pomb_server(root, first_id, second_id, links_id)
    local server = M.fake_http({})
    POMB[root] = { server = server, ids = { first_id, second_id, links_id } }
    M.pomb_sync(root)
    return server
end

---Answer again from the control files, after a test wrote one.
---@param root the sandbox `pomb_server` started a server for
function M.pomb_sync(root)
    local state = POMB[root]
    state.server:set(M.pomb_routes(root, state.ids[1], state.ids[2], state.ids[3]))
end

---Read the requests a server logged as entries.
---@param server the server
---@return the entries, one per request, in order
function M.pomb_requests(server)
    local entries = {}
    for line in (server:requests() .. "\n"):gmatch("([^\n]*)\n") do
        local method, target = line:match("^(%u+) (%S+)")
        if method then
            entries[#entries + 1] = { method = method, target = target, text = line }
        elseif line ~= "" and #entries > 0 then
            entries[#entries].text = entries[#entries].text .. "\n" .. line
        end
    end
    return entries
end

---@endsection

-- Pomb fake routes for the board suites
local TASK_PREFIX = "/api/tasks/"
local EXTRA_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

local function trimmed(text)
    return (text:gsub("\n+$", ""))
end

---Split an export-data document into its cards, as the old curl stub did.
---@param export the document
---@return the cards in order
local function export_cards(export)
    local cards = {}
    for _, line in ipairs(M.export_lines(export)) do
        local id = M.task_id(line)
        if id then
            cards[#cards + 1] = { id = id, json = line }
        end
    end
    return cards
end

---Build the routes the Pomb board suites expect from the control files in `root`.
---
---The files are the ones the old curl stub read: boards.json, detail.json, export.json,
---task.json and so on. `att_step` and `sub_step` say which attachment upload and which
---subtask creation the routes answer, for the files that change from one call to the next.
---@param root the sandbox directory holding the control files
---@param ids the ids the routes answer for
---@param att_step which POST to /attachments the routes answer
---@param sub_step which POST to /subtasks the routes answer
---@return the routes
local function pomb_routes_at(root, ids, att_step, sub_step)
    -- Treat a missing control file as the test not asking for that route
    local function control(name)
        local text = fs.read(root .. "/" .. name)
        return text and trimmed(text) or nil
    end
    local function has(name)
        return fs.exists(root .. "/" .. name)
    end
    local routes = {}
    local function add(path, body, status, method, extra)
        local route = { method = method, path = path, body = body, status = status }
        for key, value in pairs(extra or {}) do
            route[key] = value
        end
        routes[#routes + 1] = route
    end
    local export = control("export.json") or ""
    local cards = export_cards(export)
    local function task_of(id)
        for _, card in ipairs(cards) do
            if card.id == id then
                return card.json
            end
        end
        return ""
    end
    local function first_body()
        local body = task_of(ids.first)
        if has("owner_name") then
            body = body:gsub(',"owner":.*,"claim_fence":%d+}$', "}")
        end
        if has("task.json") then
            local extra = control("task.json")
            if body ~= "" then
                body = body:gsub("}$", ",") .. extra:gsub("^{", "")
            else
                body = extra
            end
        end
        if has("task.seats.json") then
            body = body:gsub("}$", ',"seats":') .. control("task.seats.json") .. "}"
        end
        if has("owner_name") then
            local owner = '{"owner":{"holder":{"kind":"agent","name":"'
                .. control("owner_name")
                .. '"},"lease_expires_at":null,"live":true,"fence":7},"claim":{"fence":7},'
            body = body:gsub("^{", function()
                return owner
            end)
        end
        return body
    end

    -- Collect every id the routes must answer for
    local known = {}
    for _, card in ipairs(cards) do
        known[#known + 1] = card.id
    end
    known[#known + 1] = EXTRA_ID

    -- Answer a task path by which task it names
    local function answers(path, id)
        if id == ids.first then
            local body = first_body()
            add(
                path,
                has("label_fail") and '{"message":"nope"}' or body,
                has("label_fail") and 400 or 200,
                "PATCH"
            )
            add(
                path,
                has("delete_body") and control("delete_body") or body,
                has("delete_body") and 403 or 200,
                "DELETE"
            )
            add(path, body)
        elseif id == EXTRA_ID then
            add(path, control("far.json") or "", has("far_gone") and 404 or 200)
        else
            local body = task_of(id)
            add(path, body ~= "" and body or '{"ok":true}')
        end
    end

    -- Route each id by every prefix that names it alone
    for _, id in ipairs(known) do
        for length = 6, 35 do
            local prefix = id:sub(1, length)
            local count = 0
            for _, other in ipairs(known) do
                if other:sub(1, length) == prefix then
                    count = count + 1
                end
            end
            if count == 1 then
                answers(TASK_PREFIX .. prefix, id)
            end
        end
    end
    for length = 6, 35 do
        add(
            TASK_PREFIX .. ("#"):rep(length),
            '{"code":"not_found","message":"task not found"}',
            404
        )
    end

    -- Serve the board, history and task listing fixtures
    add("/api/boards", control("boards.json"))
    add("/api/boards/board-1", control("detail.json"))
    add("/api/boards/board-2", control("general.json"))
    add("*/colors", control("colors.json"))
    add("*/fields", control("fields.json"))
    add("/api/boards/board-1/bin", control("bin.json"))
    add("*/restore", control("restore.json"))
    add("*/export-data", export)
    add("*/history?cursor=*", control("history_next.json"))
    add("*/history", control("history.json"))
    add(
        "*/tasks?limit=500&cursor=c2",
        '{"items":[{"id":"'
            .. ids.second
            .. '","column_entered_at":"2020-02-01T00:00:00Z"}],"next_cursor":null}'
    )
    add(
        "*/tasks?limit=500",
        '{"items":[{"id":"'
            .. ids.first
            .. '","column_entered_at":"2020-01-01T00:00:00.5+00:00"}],"next_cursor":"c2"}'
    )
    local page = {}
    for _, card in ipairs(cards) do
        page[#page + 1] = card.json
    end
    for _, route in ipairs(column_routes(page)) do
        add(route.path, route.body)
    end
    add("*/tasks?limit=1000*", '{"items":[' .. table.concat(page, ",") .. '],"next_cursor":null}')
    add("*/tasks?*", '{"items":[{"id":"' .. ids.first .. '"}],"next_cursor":null}')

    -- Answer the open questions, or refuse them with the status of questions_status
    add(
        "/api/questions/open",
        control("questions.json") or "[]",
        tonumber((control("questions_status"))) or 200
    )

    -- Answer attachment calls, refusing the first uploads as busy
    local attachments = control("attachments.json") or ""
    local busy = tonumber((control("busy"))) or 0
    if att_step <= busy then
        add(
            "*/attachments",
            '{"code":"busy","message":"the server is busy"}',
            503,
            "POST",
            { advance = "att" }
        )
    else
        add(
            "*/attachments",
            control("upload_" .. att_step .. ".json") or control("upload.json") or "",
            200,
            "POST",
            { advance = "att" }
        )
    end
    add("*/attachments", attachments)
    if has("replace_body") and att_step <= busy then
        add(
            "*/attachments/*/file",
            '{"code":"busy","message":"the server is busy"}',
            503,
            "PUT",
            { advance = "att" }
        )
    elseif has("replace_body") then
        add(
            "*/attachments/*/file",
            control("replace_body"),
            tonumber((control("replace_status"))) or 200,
            "PUT",
            { advance = "att" }
        )
    end
    local file_status = tonumber((control("file_status"))) or 200
    add(
        "*/attachments/*/file",
        file_status >= 400 and '{"code":"not_found","message":"no such file"}'
            or "bytes of the file",
        file_status
    )
    if has("detach_body") then
        add("*/attachments/*", control("detach_body"), 403)
    else
        add("*/attachments/*", "")
    end

    -- Answer task calls by id, then the link routes
    answers("*/api/tasks/" .. ids.first, ids.first)
    add("*/api/tasks", has("task.json") and control("task.json") or task_of(ids.first))
    answers("*/api/tasks/" .. EXTRA_ID, EXTRA_ID)
    for _, card in ipairs(cards) do
        if card.id ~= ids.first then
            answers("*/api/tasks/" .. card.id, card.id)
        end
    end
    add("*/api/tasks/" .. ids.links .. "/links", control("holder_links.json"))
    add("*/links", control("links.json"))
    local sub_fail = tonumber((control("sub_fail")))
    if sub_fail == sub_step then
        add("*/subtasks", '{"message":"nope"}', 400, nil, { advance = "sub" })
    else
        add("*/subtasks", '{"id":"sub-1","name":"x","done":false}', 200, nil, { advance = "sub" })
    end
    add("*/owner/renew", '{"live":true,"fence":7}', tonumber((control("hb_status"))) or 200)
    add("*/owner/release", "")
    if has("answer_refusal") then
        add("*/answer", control("answer_refusal"), 403, "POST")
    end
    add(
        "*/comments/dddddddd*",
        has("locked") and '{"code":"card_locked","message":"locked"}' or '{"message":"not yours"}',
        403
    )
    add("*/comments/*", '{"ok":true}')
    if has("locked") then
        add("*/comments", '{"code":"card_locked","message":"locked"}', 403, "POST")
    elseif has("ask_refusal") then
        add("*/comments", control("ask_refusal"), 400, "POST")
    end
    add("*/comments", control("comments.json"))
    if has("owner_held") then
        add(
            "*/owner",
            '{"code":"owner_held","message":"task owned by dotfiles/other until 2999-01-01T00:00:00Z"}',
            409
        )
    else
        add(
            "*/owner",
            '{"holder":{"kind":"agent","name":"x"},"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}'
        )
    end
    local seats = control("board_seats.json") or '{"seats":[]}'
    if has("board_seats_status") then
        add(
            "/api/boards/board-1/seats",
            '{"code":"permission_denied","message":"seats.manage is needed"}',
            tonumber((control("board_seats_status"))),
            "PUT"
        )
    end
    add("/api/boards/board-1/seats", seats)
    add(
        "*/seats/take",
        has("no_seat") and '{"message":"the task has no such seat"}' or "",
        has("no_seat") and 404 or 200
    )
    add(
        "*/seats",
        has("seat_refused")
                and '{"code":"permission_denied","message":"the role cannot add a seat"}'
            or "",
        has("seat_refused") and 403 or 200
    )
    add(
        "*/seats?name=*",
        has("seat_drop_refused")
                and '{"code":"permission_denied","message":"seats.manage is needed"}'
            or "",
        has("seat_drop_refused") and 403 or 200
    )
    add("*", '{"ok":true}')
    return routes
end

export type PombPlan = {
    ---routes that come before the standard ones
    prepend: { Route }?,
    ---changes each standard route
    transform: ((route: Route) -> Route)?,
    ---picks the routes whose request moves on to the next step
    advance: ((route: Route) -> boolean)?,
    ---one plan per request that advances, the last one for every request after
    steps: { PombPlan }?,
}

---Make a fake server answer Pomb's routes from the control files in `root`, as the old fake curl
---did.
---
---Run it before each command, since the files change between commands. A call that answers
---differently the second time (an upload, a subtask creation, a plan with `steps`) is answered by
---a chain of routes files that each advancing request moves on by one.
---@param server the running server
---@param root the sandbox directory holding the control files
---@param ids the ids the routes answer for
---@param plan extra routes or a plan
function M.pomb_plan_sync(server, root, ids, plan)
    -- Read a control file of the sandbox
    local function control(name)
        return fs.read(root .. "/" .. name)
    end

    -- Normalize the plan into one plan per step
    local plans = { {} }
    if plan then
        if plan.steps then
            plans = plan.steps
        elseif plan.prepend or plan.transform or plan.advance then
            plans = { plan }
        else
            plans = { { prepend = plan } }
        end
    end

    -- Count the steps the control files call for
    local counted = 1
    local busy = tonumber(control("busy") or "") or 0
    counted = math.max(counted, busy + 2)
    for step = 1, 9 do
        if fs.exists(root .. "/upload_" .. step .. ".json") then
            counted = math.max(counted, step + 1)
        end
    end
    local sub_fail = tonumber(control("sub_fail") or "")
    if sub_fail then
        counted = math.max(counted, sub_fail + 1)
    end

    -- Write one routes file per step, each advancing to the next
    local steps = math.max(counted, #plans)
    for step = 1, steps do
        local current = plans[math.min(step, #plans)]
        local routes = {}
        local function push(route, standard)
            if standard and current.transform then
                route = current.transform(route)
            end
            local advancing = route.advance == true
                or (standard and current.advance and current.advance(route))
                or (standard and counted > 1 and route.advance ~= nil)
            if advancing and step < steps then
                route.copy = server.dir
                    .. "/routes."
                    .. (step + 1)
                    .. ".tsv>"
                    .. server.dir
                    .. "/routes.tsv"
            end
            routes[#routes + 1] = route
        end
        for _, route in ipairs(current.prepend or {}) do
            push(route, false)
        end
        for _, route in ipairs(pomb_routes_at(root, ids, step, step)) do
            push(route, true)
        end
        server:set(routes, step == 1 and "routes.tsv" or ("routes." .. step .. ".tsv"))
    end
end

---A task history page whose oldest event comes before every question the Pomb suites ask.
M.UNCHANGED_HISTORY = '{"rows":[{"id":"e1","kind":"created","time":"2026-10-01T08:00:00Z",'
    .. '"user":"admin","old_value":null,"new_value":null}],"next_cursor":null}'

---Plan a Pomb whose comment list shows `stored` once an answer was posted to it.
---@param stored the comment list the card holds after the answer
---@param reply the answer route's reply, a quiet success by default
---@return plan for `override`
function M.answer_plan(stored, reply)
    return {
        steps = {
            {
                prepend = {
                    reply or { method = "POST", path = "*/answer", body = "{}", advance = true },
                },
            },
            { prepend = { { method = "GET", path = "*/comments", body = stored } } },
        },
    }
end

---The role a clock counts for, by constant.
M.ROLE = {
    SCOPER = "scoper",
    PLANNER = "planner",
    IMPLEMENTER = "implementer",
    REVIEWER = "reviewer",
    VERIFIER = "verifier",
    LEAD = "lead",
}

---The second the clock helpers start a stretch at.
M.CLOCK_START = 5000

---Start a card's clock at CLOCK_START and leave the clock `seconds` later.
---@param card the card
---@param role the role to start
---@param seconds how long the stretch has run
---@return restore puts the real clock back
---@return started the result of the start
function M.start_aged(
    card: { id: string, labels: { string }? },
    role: string,
    seconds: number
): (() -> (), { code: number?, message: string? })
    -- Start the stretch at a fixed second
    local original = clock.now
    clock.now = function()
        return M.CLOCK_START
    end
    local started = clock.start(card, role)

    -- Age the clock past the stretch
    clock.now = function()
        return M.CLOCK_START + seconds
    end

    -- Hand back a way to restore the real clock
    return function()
        clock.now = original
    end, started
end

os.setenv("XDG_CONFIG_HOME", M.tempdir({ suite = true }))

return M
