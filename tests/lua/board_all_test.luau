--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local TOKEN = "pomb_SECRETtoken0123456789"
local POMB = table.concat({
    "[board]",
    'backend = "pomb"',
    'name = "dotfiles"',
    "",
}, "\n")
local NAME = support.COLUMN_NAME
local READY = "col-ready"
local DONE = "col-done"
local BOARDS =
    '[{"id":"board-1","name":"dotfiles","archived":false},{"id":"board-2","name":"other","archived":false}]'
local COLORS = '[{"id":"yellow-id","value":"yellow","label":"1 Pomodoro"}]'
local DETAIL = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
    .. '{"id":"'
    .. READY
    .. '","name":"'
    .. NAME.READY
    .. '","wip_limit":null,"is_done":false},'
    .. '{"id":"'
    .. DONE
    .. '","name":"'
    .. NAME.DONE
    .. '","wip_limit":null,"is_done":true}]}'

local UUID = ("%w"):rep(8)
    .. "%-"
    .. ("%w"):rep(4)
    .. "%-"
    .. ("%w"):rep(4)
    .. "%-"
    .. ("%w"):rep(4)
    .. "%-"
    .. ("%w"):rep(12)

---Make the server answer the way the old curl stub answered, from the fixture files in the box.
local function sync(box)
    -- Read the fixtures through the one helper so a missing file is nil
    local function control(name)
        return fs.read(box.root .. "/" .. name)
    end

    -- Collect every card id the fixture files mention
    local routes = {}
    local ids, seen = {}, {}
    for _, name in ipairs(fs.list(box.root) or {}) do
        local text = name:find("%.json$") and control(name) or ""
        for id in text:gmatch(UUID) do
            if not seen[id] then
                seen[id] = true
                ids[#ids + 1] = id
            end
        end
    end

    -- Answer each search page by its cursor
    routes[#routes + 1] =
        { path = "/api/search*", contains = "cursor=c2", body = control("search2.json") }
    routes[#routes + 1] = { path = "/api/search*", body = control("search1.json") }

    -- Answer each card from its file, or refuse it when it has none
    for _, id in ipairs(ids) do
        local comments = control("comments_" .. id .. ".json")
        routes[#routes + 1] = comments == "forbidden"
                and {
                    path = "/api/tasks/" .. id .. "/comments",
                    status = 403,
                    body = '{"code":"forbidden","message":"the token cannot read this board"}',
                }
            or { path = "/api/tasks/" .. id .. "/comments", body = comments or "[]" }
        local links = control("links_" .. id .. ".json") or "[]"
        routes[#routes + 1] = links == "forbidden"
                and {
                    path = "/api/tasks/" .. id .. "/links",
                    status = 403,
                    body = '{"code":"forbidden","message":"the token cannot read this board"}',
                }
            or { path = "/api/tasks/" .. id .. "/links", body = links }
        local task = control("task_" .. id .. ".json")
        routes[#routes + 1] = task and { path = "/api/tasks/" .. id, body = task }
            or {
                path = "/api/tasks/" .. id,
                status = 403,
                body = '{"code":"forbidden","message":"the token cannot read this board"}',
            }
    end

    -- Answer the board-wide routes from their files
    local export = control("export.json") or '{"tasks":[]}'
    local plain = {
        { "/api/boards", control("boards.json") },
        { "/api/boards/board-1", control("detail.json") },
        { "/api/boards/board-1/colors", control("colors.json") },
        { "/api/boards/board-1/fields", control("fields.json") },
        { "/api/boards/board-1/export-data", export },
        { "/api/boards/board-1/tasks", support.export_page(export) },
    }
    for _, entry in ipairs(plain) do
        routes[#routes + 1] = { path = entry[1], body = entry[2] }
    end
    routes[#routes + 1] = { path = "*", body = '{"ok":true}' }
    box.server:set(routes)
end
local PASS = table.concat({
    "#!/bin/sh",
    string.format('echo "%s"', TOKEN),
    "",
}, "\n")

local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function uuid(letter)
    return letter:rep(8) .. "-1111-4111-8111-111111111111"
end

local function hit(letter, board_name, name)
    return string.format(
        '{"task_id":"%s","name":"%s","board_id":"id-%s","board_name":"%s",'
            .. '"column_name":"%s","status":"open"}',
        uuid(letter),
        name,
        board_name,
        board_name,
        support.COLUMN_NAME.BLOCKED
    )
end

local function page(hits, cursor)
    return string.format(
        '{"items":[%s],"truncated":%s,"next_cursor":%s}',
        table.concat(hits, ","),
        cursor and "true" or "false",
        cursor and ('"' .. cursor .. '"') or "null"
    )
end

local function sandbox(files)
    -- Make a project, a home and a server to talk to
    local root = support.sandbox({ [".dev/config.toml"] = POMB }, {})
    local home = support.tempdir()
    local server = support.fake_http({})

    -- Point the home config at the server
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            'url = "' .. server.url .. '"',
            'field_prefix = "runner"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    ))

    -- Write the answers the server gives, the caller's over the defaults
    local all = {
        ["boards.json"] = BOARDS,
        ["detail.json"] = DETAIL,
        ["colors.json"] = COLORS,
        ["fields.json"] = support.FIELDS,
        ["export.json"] = '{"tasks":[]}',
    }
    for name, body in pairs(files) do
        all[name] = body
    end
    for name, body in pairs(all) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Stub the keychain and the pass helper
    executable(root .. "/bin/security", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))
    executable(root .. "/bin/pass", PASS)
    return { root = root, home = home, server = server }
end

local function dev(box, args)
    sync(box)
    return support.dev(box.root, args, {
        env = {
            HOME = box.home,
            ROOT = box.root,
            XDG_STATE_HOME = box.home .. "/state",
            CI = "",
            CLAUDE_SESSION_ID = "one",
            DEV_AGENT = "",
            DEV_PASS_LOCK = box.root .. "/pass.lock",
        },
    })
end

local function task(letter, entered, epic)
    return string.format(
        '{"id":"%s","name":"Card %s","column_entered_at":"%s","created_at":"2026-01-01T00:00:00Z"%s}',
        uuid(letter),
        letter,
        entered,
        epic and (',"parent":{"id":"' .. uuid("e") .. '","name":"' .. epic .. '"}') or ""
    )
end

local function at(text, needle)
    local found = text:find(needle, 1, true)
    ok(found, needle .. " is missing from " .. text)
    return found
end

local function link(kind)
    return string.format(
        '{"id":"l-%s","kind":"%s","target_id":"%s","board_id":"board-1"}',
        kind,
        kind,
        uuid("x")
    )
end

local function line_of(out, letter)
    return out:match("[^\n]*" .. letter:rep(8) .. "[^\n]*")
end

---Check that a row holds a whole cell, so `blocks 2` never matches `blocks 20`.
local function has_cell(row, cell)
    ok((" " .. row .. " "):find(" " .. cell .. " ", 1, true), cell .. " is missing from " .. row)
end

local function list(items)
    return "[" .. table.concat(items, ",") .. "]"
end

local function comment(id, actor, answered)
    return string.format(
        '{"id":"%s","actor_kind":"%s","created_at":"2026-11-04T10:00:00Z","body":"text",'
            .. '"question":{"text":"Which?","choices":[],"answer":%s}}',
        id,
        actor,
        answered and '{"choice":1,"quote":"one"}' or "null"
    )
end

local function human_comment(id)
    return string.format(
        '{"id":"%s","actor_kind":"user","created_at":"2026-11-05T10:00:00Z","body":"hm"}',
        id
    )
end

local function question(id, answered)
    return comment(id, "api_token", answered)
end

test("status --all lists cards of two boards by blocked count then oldest across pages", function()
    -- Serve two boards' cards over two search pages, one card blocking two cards
    local box = sandbox({
        ["search1.json"] = page({
            hit("a", "dotfiles", "Oldest card"),
            hit("b", "other", "Newest card"),
        }, "c2"),
        ["search2.json"] = page({
            hit("c", "dotfiles", "Middle card"),
            hit("d", "dotfiles", "Blocking card"),
        }),
        ["task_" .. uuid("a") .. ".json"] = task("a", "2026-11-01T10:00:00Z", "Big epic"),
        ["task_" .. uuid("b") .. ".json"] = task("b", "2026-11-03T10:00:00Z"),
        ["task_" .. uuid("c") .. ".json"] = task("c", "2026-11-02T10:00:00Z"),
        ["task_" .. uuid("d") .. ".json"] = task("d", "2026-11-05T10:00:00Z"),
        ["links_" .. uuid("d") .. ".json"] = list({
            link("blocks"),
            link("blocks"),
            link("related"),
        }),
    })

    -- List the cards of every board
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)
    ok(out:find("backend: pomb", 1, true), out)

    -- Put the card that blocks the most first, then the rest oldest first
    local blocker, oldest = at(out, "dddddddd"), at(out, "aaaaaaaa")
    local middle, newest = at(out, "cccccccc"), at(out, "bbbbbbbb")
    ok(blocker < oldest and oldest < middle and middle < newest, out)
    has_cell(line_of(out, "d"), "blocks 2")
    has_cell(line_of(out, "a"), "blocks 0")
    at(out, "other")
    at(out, "Big epic")
    at(out, "Newest card")
    eq(out:find("unreadable", 1, true), nil)

    -- Follow the search cursor to the second page
    local calls = box.server:requests()
    at(calls, "/api/search?q=label:needs:human&limit=100")
    at(calls, "cursor=c2")
end)

test("status --all breaks ties by oldest entry, unknown entry last, then id", function()
    -- Serve two cards that entered together, an older one with refused links and one with no task
    local box = sandbox({
        ["search1.json"] = page({
            hit("g", "dotfiles", "Second twin"),
            hit("h", "dotfiles", "Unread card"),
            hit("f", "dotfiles", "First twin"),
            hit("i", "dotfiles", "Refused links"),
        }),
        ["task_" .. uuid("f") .. ".json"] = task("f", "2026-11-01T10:00:00Z"),
        ["task_" .. uuid("g") .. ".json"] = task("g", "2026-11-01T10:00:00Z"),
        ["task_" .. uuid("i") .. ".json"] = task("i", "2026-10-31T10:00:00Z"),
        ["links_" .. uuid("i") .. ".json"] = "forbidden",
    })

    -- Count a card whose links Pomb refuses as blocking nothing
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)
    has_cell(line_of(out, "i"), "blocks 0")

    -- Order by entry, the twins by id, and the card with no known entry last
    local refused, first = at(out, "iiiiiiii"), at(out, "ffffffff")
    local second, unread = at(out, "gggggggg"), at(out, "hhhhhhhh")
    ok(refused < first and first < second and second < unread, out)
end)

test("status --all gives each card its page on the host", function()
    -- Serve one card
    local box = sandbox({
        ["search1.json"] = page({ hit("a", "dotfiles", "Linked card") }),
        ["task_" .. uuid("a") .. ".json"] = task("a", "2026-11-01T10:00:00Z"),
    })

    -- Print the card's page on the host after its name
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)
    at(line_of(out, "a"), box.server.url .. "/t/" .. uuid("a"))
end)

test("status --all names an owner comment and no state for a silent card", function()
    -- Serve a card the owner commented on, one with no comments and one the owner answered
    local box = sandbox({
        ["search1.json"] = page({
            hit("a", "dotfiles", "Spoken card"),
            hit("b", "dotfiles", "Silent card"),
            hit("c", "dotfiles", "Answered card"),
        }),
        ["task_" .. uuid("a") .. ".json"] = task("a", "2026-11-01T10:00:00Z"),
        ["task_" .. uuid("b") .. ".json"] = task("b", "2026-11-02T10:00:00Z"),
        ["task_" .. uuid("c") .. ".json"] = task("c", "2026-11-03T10:00:00Z"),
        ["comments_" .. uuid("a") .. ".json"] = list({
            question("q1", true),
            human_comment("h1"),
        }),
        ["comments_" .. uuid("c") .. ".json"] = list({ comment("q3", "user", true) }),
    })

    -- Name the owner comment, no state for a silent card and none for a structured answer
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)
    has_cell(line_of(out, "a"), "owner commented")
    has_cell(line_of(out, "b"), "none")
    has_cell(line_of(out, "c"), "none")
end)

test("status --all names a partly answered card and an unreadable one unknown", function()
    -- Serve a card with one answered and one open question, and one whose comments are refused
    local box = sandbox({
        ["search1.json"] = page({
            hit("a", "dotfiles", "Half card"),
            hit("b", "dotfiles", "Hidden comments"),
            hit("c", "dotfiles", "Answered card"),
        }),
        ["task_" .. uuid("a") .. ".json"] = task("a", "2026-11-01T10:00:00Z"),
        ["task_" .. uuid("b") .. ".json"] = task("b", "2026-11-02T10:00:00Z"),
        ["task_" .. uuid("c") .. ".json"] = task("c", "2026-11-03T10:00:00Z"),
        ["comments_" .. uuid("a") .. ".json"] = list({
            question("q1", true),
            question("q2", false),
        }),
        ["comments_" .. uuid("b") .. ".json"] = "forbidden",
        ["comments_" .. uuid("c") .. ".json"] = list({ question("q3", true) }),
    })

    -- Show each state on its own row
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)
    has_cell(line_of(out, "a"), "partly answered")
    has_cell(line_of(out, "b"), "unknown")
    has_cell(line_of(out, "c"), "none")
end)

test("status --all names a board it cannot read and lists the rest", function()
    -- Serve a card on a board the token cannot read
    local box = sandbox({
        ["search1.json"] = page({
            hit("a", "dotfiles", "Readable card"),
            hit("b", "secret", "Hidden card"),
        }),
        ["task_" .. uuid("a") .. ".json"] = task("a", "2026-11-01T10:00:00Z", "Big epic"),
    })

    -- List the cards of every board
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)

    -- Name the unreadable board beside the readable cards
    at(out, "Readable card")
    at(out, "Hidden card")
    at(out, "unreadable: secret")
end)

test("status --all with no cards says so", function()
    -- Serve a search with no hits
    local box = sandbox({ ["search1.json"] = page({}) })

    -- List the cards of every board
    local out, code = dev(box, { "board", "status", "--all" })
    eq(code, 0, out)

    -- Say that no cards exist
    at(out, "No cards.")
end)

test("show on an epic names the board of a child on another board", function()
    -- Build an epic whose children sit on two boards
    local epic = uuid("e")
    local children = string.format(
        '[{"id":"%s","name":"Far child","board_id":"board-2","column_name":"%s","done":false},'
            .. '{"id":"%s","name":"Own child","board_id":"board-1","column_name":"%s","done":true}]',
        uuid("f"),
        NAME.READY,
        uuid("g"),
        NAME.DONE
    )
    local box = sandbox({
        ["export.json"] = '{"tasks":[' .. support.pomb_export_task({
            id = epic,
            name = "Big epic",
            column_id = READY,
            color_id = "yellow-id",
            kind = "epic",
        }) .. "]}",
        ["task_" .. epic .. ".json"] = '{"id":"'
            .. epic
            .. '","name":"Big epic","column_id":"'
            .. READY
            .. '","color_id":"yellow-id","labels":[],"kind":"epic","children_total":2,"children_done":1,"children":'
            .. children
            .. "}",
    })

    -- Show the epic
    local out, code = dev(box, { "board", "show", "eeeeeeee" })
    eq(code, 0, out)

    -- Mark the child of the other board with its board name
    at(out, "children: 1 of 2 done")
    at(out, "- [other] ffffffff Far child (" .. NAME.READY .. ")")
    at(out, "- gggggggg Own child (" .. NAME.DONE .. ")")
end)
