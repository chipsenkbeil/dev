--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local leadlog = require("@dev/board/leadlog")
local limits = require("@dev/board/limits")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local TOKEN = "pomb_SECRETtoken0123456789"
local LEAD = "dotfiles/lead"
local LEAD_SECRET = "pomb_LEADtoken9876543210"
local Column = support.Column
local POMB = table.concat({
    "[board]",
    'backend = "pomb"',
    'name = "dotfiles"',
    "",
}, "\n")
local LOCAL = table.concat({
    "[board]",
    'backend = "local"',
    'name = "mine"',
    "",
}, "\n")
local NEW = "dotfiles/implementer"
local NAME = support.COLUMN_NAME
local ID = {
    DONE = "col-done",
    PROGRESS = "col-progress",
    READY = "col-ready",
    REVIEW = "col-review",
    VERIFY = "col-verify",
}
local TASK = "task"
local LIMIT_TEXT = NAME.PROGRESS .. " is at its limit of 4"
local LIMIT_BODY = '{"code":"wip_limit_reached","message":"' .. LIMIT_TEXT .. '"}'
local EPIC = "epic"
local COUNT = "count"
local HOURS = "hours"
local IN_FLIGHT = string.format(
    "2 cards are in flight in %s and %s (aaaaaaaa, bbbbbbbb), at the limit of 2. Land one first.\n",
    NAME.PROGRESS,
    NAME.REVIEW
)
local FLIGHT = {
    { "a", ID.PROGRESS, TASK },
    { "b", ID.REVIEW, TASK },
    { "c", ID.VERIFY, TASK },
    { "d", ID.READY, TASK },
}
local GROUP = `[\{"id":"g1","column_ids":["{ID.PROGRESS}","{ID.REVIEW}"],`
local PLANNED = support.READY_DESCRIPTION_JSON
local SUBTASKS = support.subtasks(support.READY_OUTCOMES)
local BOARDS =
    '[{"id":"board-1","name":"dotfiles","archived":false},{"id":"board-2","name":"other","archived":false}]'
local COLORS = '[{"id":"yellow-id","value":"yellow","label":"1 Pomodoro"}]'
local COLUMNS = {
    { ID.READY, NAME.READY },
    { ID.PROGRESS, NAME.PROGRESS },
    { ID.REVIEW, NAME.REVIEW },
    { ID.VERIFY, NAME.VERIFY },
    { ID.DONE, NAME.DONE },
}

local PASS =
    string.format('case "$*" in *lead*) echo "%s" ;; *) echo "%s" ;; esac', LEAD_SECRET, TOKEN)

local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local SERVERS = {}
local LOG_ID = "99999999-1111-4111-8111-111111111111"
local LOG_TASK = '{"id":"' .. LOG_ID .. '"}'

---Make the server answer the way the old curl stub answered, from the control files in the box.
local function sync(box)
    -- Treat a missing control file as the test not asking for that route
    local root = box.root
    local function control(name)
        return fs.read(root .. "/" .. name)
    end
    local export = control("export.json")
    local refusal = control("move_refusal")

    -- Build the routes for an owner and the stage it owns
    local function routes_for(owner, owned)
        -- List the fixed board routes
        local routes = {
            {
                path = "/api/boards/board-1/limit-groups/g1",
                status = control("limit_refusal") and 403 or 200,
                body = control("limit_refusal") and '{"message":"columns.edit is required"}'
                    or '{"ok":true}',
            },
            {
                method = "PUT",
                path = "/api/boards/board-1/limit-mode",
                status = control("mode_refusal") and 403 or 200,
                body = control("mode_refusal") and '{"message":"permission_denied"}'
                    or '{"limit_mode":"refuse"}',
            },
            { path = "/api/boards", body = control("boards.json") },
            { path = "/api/boards/board-1", body = control("detail.json") },
            { path = "/api/boards/board-2", body = control("detail2.json") },
            { path = "/api/boards/board-1/colors", body = control("colors.json") },
            { path = "/api/boards/board-1/fields", body = control("fields.json") },
        }

        -- Add the task routes
        for _, route in
            ipairs(support.pomb_task_routes({
                export = export,
                owner = owner,
                move_status = refusal and 409 or nil,
                move_body = refusal,
                owner_stage = owned,
            }))
        do
            routes[#routes + 1] = route
        end

        -- Answer the lead log card's creation and its notes
        routes[#routes + 1] = { method = "POST", path = "/api/tasks", body = LOG_TASK }
        routes[#routes + 1] = {
            path = "/api/tasks/" .. LOG_ID .. "/comments",
            status = control("log_refusal") and 500 or 200,
            body = control("log_refusal") and '{"message":"no comments"}' or "{}",
        }
        routes[#routes + 1] = {
            path = "/api/columns/" .. ID.REVIEW,
            status = control("column_refusal") and 403 or 200,
            body = control("column_refusal") and '{"message":"columns.edit is required"}'
                or '{"ok":true}',
        }

        -- End with a catch-all route
        routes[#routes + 1] = { path = "*", body = '{"ok":true}' }
        return routes
    end

    -- Serve the routes and stage a copy for the owned card
    local server = SERVERS[root]
    server:set(routes_for(nil, server:stage_copy("owned", routes_for(NEW))))
end

local function requests(box)
    return SERVERS[box.root]:requests()
end

---The request of a method the backend logged last, with its headers.
local function entry_of(box, method)
    -- Track the last match
    local found

    -- Keep each request of the method as the last match
    for _, entry in ipairs(support.pomb_requests(SERVERS[box.root])) do
        if entry.method == method then
            found = entry
        end
    end

    -- Hand back the match or fail
    return assert(found, "no " .. method .. " request logged"), found
end

local function uuid(letter)
    return letter:rep(8) .. "-1111-4111-8111-111111111111"
end

local function detail(wip, opts)
    -- Read the options and start the column list
    local groups, units = opts and opts.groups, opts and opts.units
    local parts = {}

    -- Render each column with its limit and unit
    for _, column in ipairs(COLUMNS) do
        local limit = "null"
        if wip[column[2]] then
            limit = tostring(wip[column[2]])
        end
        local unit = ""
        if units and units[column[2]] then
            unit = string.format('"limit_unit":"%s",', units[column[2]])
        end
        parts[#parts + 1] = string.format(
            '{"id":"%s","name":"%s",%s"wip_limit":%s,"is_done":%s}',
            column[1],
            column[2],
            unit,
            limit,
            tostring(column[1] == ID.DONE)
        )
    end

    -- Wrap the columns and the limit groups in the board
    return '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
        .. table.concat(parts, ",")
        .. "]"
        .. (groups and (',"limit_groups":' .. groups) or "")
        .. (opts and opts.mode and (',"limit_mode":"' .. opts.mode .. '"') or "")
        .. "}"
end

local function export(placed)
    -- Start the card list
    local parts = {}

    -- Render each placed card as a ready task
    for index, place in ipairs(placed) do
        parts[#parts + 1] = support.pomb_export_task({
            id = uuid(place[1]),
            name = "Card " .. place[1],
            column_id = place[2],
            position = index,
            color_id = "yellow-id",
            kind = place[3],
            labels = place[4],
            description = PLANNED,
            subtasks = SUBTASKS,
            fields = support.ready_fields(),
        })
    end

    -- Wrap the cards in the export
    return '{"tasks":[' .. table.concat(parts, ",") .. "]}"
end

local function sandbox(opts)
    -- Make the project and a home with a fake server
    local root = support.sandbox({
        [".dev/config.toml"] = opts.project,
    }, {})
    local home = support.tempdir()
    SERVERS[root] = support.fake_http({})
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))

    -- Point the user config at the server and its two token commands
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            'url = "' .. SERVERS[root].url .. '"',
            'field_prefix = "runner"',
            'token = "pass:secrets/worker/token/pomb"',
            'lead_token = "pass:secrets/lead/token/pomb"',
            "",
        }, "\n")
    ))

    -- Write the canned responses the server serves
    for name, body in pairs({
        ["boards.json"] = BOARDS,
        ["detail.json"] = opts.detail,
        ["colors.json"] = COLORS,
        ["fields.json"] = support.FIELDS,
        ["export.json"] = opts.export,
        ["detail2.json"] = opts.other or "{}",
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Stub the secret tools and hand back the box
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
            "exec " .. os.which("sleep") .. " 0.2",
            "",
        }, "\n")
    )
    support.gpg_stub(root, PASS)
    return { root = root, home = home }
end

local function dev(box, args, agent)
    sync(box)
    return support.dev(box.root, args, {
        env = {
            HOME = box.home,
            ROOT = box.root,
            XDG_STATE_HOME = box.home .. "/state",
            CI = "",
            CLAUDE_SESSION_ID = "one",
            DEV_AGENT = agent,
            DEV_PASS_LOCK = box.root .. "/pass.lock",
        },
    })
end

test("take refuses at the group limit and names the cards", function()
    -- Open a board whose limit group is full
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":2}]' }),
        export = export(FLIGHT),
    })

    -- Take a Ready card
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")

    -- Expect a refusal that names the cards and no claim
    eq(code, 3, out)
    eq(out, IN_FLIGHT)
    eq(requests(box):find("/owner", 1, true), nil)
end)

test("take refuses at a column limit with room in its group", function()
    -- Open a board whose Progress column is full but whose group has room
    local box = sandbox({
        project = POMB,
        detail = detail({ [NAME.PROGRESS] = 1 }, { groups = GROUP .. '"limit":3,"count":2}]' }),
        export = export(FLIGHT),
    })

    -- Take a Ready card
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")

    -- Expect a refusal that names the column and no claim
    eq(code, 3, out)
    eq(out, NAME.PROGRESS .. " holds 1 card (aaaaaaaa), at its limit of 1. Land one first.\n")
    eq(requests(box):find("/owner", 1, true), nil)
end)

test("a count limit still refuses at its limit", function()
    -- Open a board whose Progress column has a count limit of one
    local box = sandbox({
        project = POMB,
        detail = detail({ [NAME.PROGRESS] = 1 }, { units = { [NAME.PROGRESS] = COUNT } }),
        export = export(FLIGHT),
    })

    -- Take a Ready card
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")

    -- Expect a refusal that names the column
    eq(code, 3, out)
    eq(out, NAME.PROGRESS .. " holds 1 card (aaaaaaaa), at its limit of 1. Land one first.\n")
end)

test("an hours limit never refuses a take or move", function()
    -- Open a board whose Progress column has an hours limit of one
    local box = sandbox({
        project = POMB,
        detail = detail({ [NAME.PROGRESS] = 1 }, { units = { [NAME.PROGRESS] = HOURS } }),
        export = export(FLIGHT),
    })

    -- Take a Ready card and expect the take to go through
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)
    ok(out:find("took dddddddd", 1, true), out)

    -- Release the card and move it into Progress
    dev(box, { "board", "release", "dddddddd" }, "")
    out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)
    eq(code, 0, out)
    ok(requests(box):find("/move", 1, true), requests(box))
end)

test("a board with no limits is uncapped", function()
    -- Open a board with no limits
    local box = sandbox({ project = POMB, detail = detail({}), export = export(FLIGHT) })

    -- Take a Ready card and expect the take to go through
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)
    ok(out:find("took dddddddd", 1, true), out)

    -- Release the card
    dev(box, { "board", "release", "dddddddd" }, "")
end)

test("an epic in the group is not counted", function()
    -- Open a board whose group holds one task and an epic
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":1}]' }),
        export = export({
            { "a", ID.PROGRESS, TASK },
            { "b", ID.REVIEW, EPIC },
            { "c", ID.VERIFY, TASK },
            { "d", ID.READY, TASK },
        }),
    })

    -- Take a Ready card and expect the take to go through
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)

    -- Release the card
    dev(box, { "board", "release", "dddddddd" }, "")
end)

test("a run card in the group is not counted", function()
    -- Open a board whose group holds one task and a run card
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":1}]' }),
        export = export({
            { "a", ID.PROGRESS, TASK },
            { "b", ID.REVIEW, TASK, { board.RUN } },
            { "c", ID.VERIFY, TASK },
            { "d", ID.READY, TASK },
        }),
    })

    -- Take a Ready card and expect the take to go through
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)

    -- Release the card
    dev(box, { "board", "release", "dddddddd" }, "")
end)

test("move refuses a card entering a full group and names the cards", function()
    -- Open a board whose limit group is full
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":2}]' }),
        export = export(FLIGHT),
    })

    -- Move a Ready card into Review
    local out, code = dev(box, { "board", "move", "dddddddd", Column.REVIEW }, "")

    -- Expect a refusal that names the cards and no move request
    eq(code, 3, out)
    eq(out, IN_FLIGHT)
    eq(requests(box):find("/move", 1, true), nil)
end)

local function flight_with(labels)
    return {
        { "a", ID.PROGRESS, TASK },
        { "b", ID.REVIEW, TASK },
        { "c", ID.VERIFY, TASK },
        { "d", ID.READY, TASK, labels },
    }
end

test("take and move accept a trunk-blocker card at the group limit", function()
    -- Open a full group whose Ready card is a trunk blocker
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":2}]' }),
        export = export(flight_with({ board.TRUNK_BLOCKER })),
    })

    -- Take the card and expect a forced move
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)
    ok(out:find("took dddddddd", 1, true), out)
    local calls = requests(box)
    ok(calls:find("/move?force=true", 1, true), calls)

    -- Move the card and expect a forced move through the query alone
    out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)
    eq(code, 0, out)
    calls = requests(box)
    ok(calls:find("/move?force=true", 1, true), calls)
    eq(calls:find('"force"', 1, true), nil)
end)

test("a second trunk-blocker card at the group limit is refused", function()
    -- Open a full group whose In Progress and Ready cards are both trunk blockers
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":2}]' }),
        export = export({
            { "a", ID.PROGRESS, TASK, { board.TRUNK_BLOCKER } },
            { "b", ID.REVIEW, TASK },
            { "c", ID.VERIFY, TASK },
            { "d", ID.READY, TASK, { board.TRUNK_BLOCKER } },
        }),
    })

    -- Expect the take to be refused
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 3, out)
    eq(out, IN_FLIGHT)

    -- Expect the move to be refused with no move request
    out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)
    eq(code, 3, out)
    eq(requests(box):find("/move", 1, true), nil)
end)

test("a card with another label is still refused at the group limit", function()
    -- Open a full group whose Ready card carries an ordinary label
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":2}]' }),
        export = export(flight_with({ "docs" })),
    })

    -- Expect the take to be refused
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 3, out)
    eq(out, IN_FLIGHT)

    -- Expect the move to be refused with no move request
    out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)
    eq(code, 3, out)
    eq(requests(box):find("/move", 1, true), nil)
end)

test("a plain move sends no force", function()
    -- Open a board with no limits
    local box = sandbox({ project = POMB, detail = detail({}), export = export(FLIGHT) })

    -- Move a Ready card into Progress
    local out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)
    eq(code, 0, out)

    -- Expect the move to name the column and carry no force
    local calls = requests(box)
    ok(calls:find('"column_id":"' .. ID.PROGRESS .. '"', 1, true), calls)
    eq(calls:find("force", 1, true), nil)
end)

test("move refuses a card entering a full column", function()
    -- Open a board whose Review column is full but whose group has room
    local box = sandbox({
        project = POMB,
        detail = detail({ [NAME.REVIEW] = 1 }, { groups = GROUP .. '"limit":3,"count":2}]' }),
        export = export(FLIGHT),
    })

    -- Move a Ready card into Review
    local out, code = dev(box, { "board", "move", "dddddddd", Column.REVIEW }, "")

    -- Expect a refusal that names the column and no move request
    eq(code, 3, out)
    eq(out, NAME.REVIEW .. " holds 1 card (bbbbbbbb), at its limit of 1. Land one first.\n")
    eq(requests(box):find("/move", 1, true), nil)
end)

test("a move inside the group is not counted", function()
    -- Open a board whose group limit is below its count
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":1,"count":2}]' }),
        export = export(FLIGHT),
    })

    -- Move a card from Review back into Progress
    local out, code = dev(box, { "board", "move", "bbbbbbbb", Column.PROGRESS }, NEW)

    -- Expect the move to go through
    eq(code, 0, out)
    eq(out:sub(1, 31), "moved bbbbbbbb to In Progress\n\n")
    ok(requests(box):find("/move", 1, true), requests(box))
end)

test("a card in Verify holds no slot in the group", function()
    -- Open a board whose group holds one task beside two cards in Verify
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. '"limit":2,"count":1}]' }),
        export = export({
            { "a", ID.PROGRESS, TASK },
            { "b", ID.VERIFY, TASK },
            { "c", ID.VERIFY, TASK },
            { "d", ID.READY, TASK },
        }),
    })

    -- Take a Ready card and expect the take to go through
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")
    eq(code, 0, out)

    -- Release the card
    dev(box, { "board", "release", "dddddddd" }, "")
end)

test("a 409 wip_limit_reached becomes the refusal and move releases the claim", function()
    -- Open a board whose server refuses the move
    local box = sandbox({ project = POMB, detail = detail({}), export = export(FLIGHT) })
    assert(fs.write(box.root .. "/move_refusal", LIMIT_BODY))

    -- Move a claimed card into Progress
    local out, code = dev(box, { "board", "move", "dddddddd", Column.PROGRESS }, NEW)

    -- Expect the server's refusal as the answer
    eq(code, 3, out)
    eq(out, "Pomb refused the move: " .. LIMIT_TEXT .. "\n")

    -- Expect the claim released with no force and no local claim left
    local calls = requests(box)
    ok(calls:find("/api/tasks/" .. uuid("d") .. "/owner/release", 1, true), calls)
    eq(calls:find("force", 1, true), nil)
    eq(fs.exists(box.home .. "/state/dev/board/" .. uuid("d")), false)
end)

test("take of a Ready card whose move is refused releases the claim", function()
    -- Open a board whose server refuses the move
    local box = sandbox({ project = POMB, detail = detail({}), export = export(FLIGHT) })
    assert(fs.write(box.root .. "/move_refusal", LIMIT_BODY))

    -- Take a Ready card
    local out, code = dev(box, { "board", "take", "dddddddd", "--as", NEW }, "")

    -- Expect the take to fail with the server's text
    eq(code, 1, out)
    ok(out:find(LIMIT_TEXT, 1, true), out)

    -- Expect the claim released and no local claim left
    local calls = requests(box)
    ok(calls:find("/api/tasks/" .. uuid("d") .. "/owner/release", 1, true), calls)
    eq(fs.exists(box.home .. "/state/dev/board/" .. uuid("d")), false)
end)

test("a local board is uncapped", function()
    -- Open a local board
    local box = sandbox({
        project = LOCAL,
        detail = detail({}),
        export = export({}),
    })

    -- Create its files
    local out, code = dev(box, { "board", "init" }, "")
    eq(code, 0, out)

    -- Add six cards and move each into Progress
    for index = 1, 6 do
        local args = {
            "board",
            "add",
            "Card" .. index,
            "--column",
            Column.READY,
            "--size",
            "1",
            "--description",
            support.READY_DESCRIPTION,
        }
        for _, outcome in ipairs(support.READY_OUTCOMES) do
            args[#args + 1] = "--done-when"
            args[#args + 1] = outcome.name
        end
        for _, row in ipairs(support.READY_CHECKS) do
            args[#args + 1] = "--checks"
            args[#args + 1] = row
        end
        out, code = dev(box, args, "dotfiles/planner")
        eq(code, 0, out)
        local id = assert(out:match("added (%x+)"), out)
        out, code = dev(box, { "board", "move", id, Column.PROGRESS }, NEW .. "/" .. index)
        eq(code, 0, out)
    end
end)

local UNITS = '"limit":4,"limit_unit":"count","count":2}]'

test("limits prints each column limit with its unit and each group", function()
    -- Open a board with an hours limit on Progress and a group
    local box = sandbox({
        project = POMB,
        detail = detail(
            { [NAME.PROGRESS] = 2 },
            { groups = GROUP .. UNITS, units = { [NAME.PROGRESS] = HOURS }, mode = "refuse" }
        ),
        export = export({}),
    })

    -- Print the limits
    local out, code = dev(box, { "board", "limits" }, "")

    -- Expect the column limit and the group line
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "mode: refuse",
            NAME.PROGRESS .. ": 2 hours",
            `{NAME.PROGRESS}, {NAME.REVIEW}: 4 (2 in flight)`,
            "",
        }, "\n")
    )
end)

test("limits --set patches the group with its columns and the new limit", function()
    -- Open a board with a limit group
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Set the limit as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)

    -- Expect a confirmation that names the columns
    eq(code, 0, out)
    eq(out, string.format("Set the limit of %s and %s to 6.\n", NAME.PROGRESS, NAME.REVIEW))

    -- Expect a patch that carries the columns and the new limit
    local want = "PATCH /api/boards/board-1/limit-groups/g1 body="
        .. string.format('{"column_ids":["%s","%s"],"limit":6}', ID.PROGRESS, ID.REVIEW)
    ok(requests(box):find("PATCH /", 1, true), requests(box))
    ok(requests(box):find(want, 1, true), requests(box))
end)

test("limits --set names the lead token when Pomb answers 403", function()
    -- Open a board whose server refuses the limit change
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })
    assert(fs.write(box.root .. "/limit_refusal", "x"))

    -- Set the limit as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)

    -- Expect a failure that names the lead token
    eq(code, 1, out)
    ok(out:find("use a lead token, which holds columns.edit.", 1, true), out)
end)

test("limits --set refuses a board with no group and a bad number", function()
    -- Open a board with no limit group
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })

    -- Expect a refusal that names the missing group
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)
    eq(code, 1, out)
    ok(out:find("has no limit group that holds", 1, true), out)

    -- Expect a usage error for each bad number
    for _, bad in ipairs({ "0", "x", "2.5" }) do
        out, code = dev(box, { "board", "limits", "--set", bad }, LEAD)
        eq(code, 2, out)
        ok(out:find("needs a whole number", 1, true), out)
    end
end)

test("limits --set refuses a board name beside it", function()
    -- Open a board with no limit group
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })

    -- Set the limit with a board name beside it
    local out, code = dev(box, { "board", "limits", "other", "--set", "6" }, LEAD)

    -- Expect a usage error that names the flag
    eq(code, 2, out)
    ok(out:find("The --set flag changes only this project's board.", 1, true), out)
end)

test("limits --set under a lead name sends the lead token", function()
    -- Open a board with a limit group
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Set the limit as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)

    -- Expect the patch to carry the lead token
    eq(code, 0, out)
    ok(entry_of(box, "PATCH").text:find(LEAD_SECRET, 1, true), requests(box))
end)

test("column under a lead name sends the lead token to the column", function()
    -- Open a board with a limit group
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Block the Review column as the lead
    local out, code = dev(box, { "board", "column", NAME.REVIEW, "--blocked", "on" }, LEAD)

    -- Expect a patch to the column that carries the lead token
    eq(code, 0, out)
    ok(requests(box):find("PATCH /", 1, true), requests(box))
    ok(requests(box):find("/api/columns/" .. ID.REVIEW, 1, true), requests(box))
    ok(entry_of(box, "PATCH").text:find(LEAD_SECRET, 1, true), requests(box))
end)

---The lead-only commands whose line the lead log holds, with the line each one writes
local LOGGED = {
    { { "limits", "--set", "6" }, "limits --set 6" },
    { { "limits", "--mode", "refuse" }, "limits --mode refuse" },
    { { "column", NAME.REVIEW, "--blocked", "on" }, "column " .. NAME.REVIEW .. " --blocked on" },
}

local function has_log_write(box)
    local sent = requests(box)
    return sent:find("POST /api/tasks body=", 1, true) ~= nil
        or sent:find("/comments body=", 1, true) ~= nil
end

---The request line that starts at a place in the request log, with its body.
local function line_at(sent, place)
    return sent:match("[^\n]*", place)
end

test("each lead-only command makes the lead log in Done on first use and notes it", function()
    for _, case in ipairs(LOGGED) do
        -- Run the command as the lead on a board with no lead log
        local box = sandbox({
            project = POMB,
            detail = detail({}, { groups = GROUP .. UNITS }),
            export = export({}),
        })
        local words = { "board" }
        table.move(case[1], 1, #case[1], 2, words)
        local out, code = dev(box, words, LEAD)
        eq(code, 0, out)

        -- Expect the card made in Done under its label, then one note with the line
        local sent = requests(box)
        local made = assert(sent:find("POST /api/tasks body=", 1, true), sent)
        local creation = line_at(sent, made)
        ok(creation:find('"column_id":"' .. ID.DONE .. '"', 1, true), creation)
        ok(creation:find('"labels":["' .. leadlog.LABEL .. '"]', 1, true), creation)
        ok(creation:find('"name":"' .. leadlog.NAME .. '"', 1, true), creation)
        local noted = assert(sent:find("/api/tasks/" .. LOG_ID .. "/comments body=", 1, true), sent)
        ok(noted > made, sent)
        local note = line_at(sent, noted)
        ok(note:find(" " .. LEAD .. " " .. case[2], 1, true), note)
        ok(note:find("%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ " .. LEAD), note)
        ok(note:find('"kind":"status"', 1, true), note)
    end
end)

test("a lead-only command whose log line fails has already run and exits 1", function()
    -- Have the lead log refuse its note
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })
    assert(fs.write(box.root .. "/log_refusal", "x"))

    -- Set the limit as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)

    -- Expect the limit patch sent, the failure named and exit 1
    eq(code, 1, out)
    ok(out:find("The command succeeded, but its lead log line was not written", 1, true), out)
    ok(requests(box):find("PATCH /api/boards/board-1/limit-groups/g1", 1, true), requests(box))
end)

test("a lead-only command finds the lead log by its label and only adds a note", function()
    -- Open a board that already holds a lead log card in Done
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({ { "f", ID.DONE, TASK, { leadlog.LABEL } } }),
    })

    -- Run a command as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)
    eq(code, 0, out)

    -- Expect no new card and one note on the found card
    local sent = requests(box)
    eq(sent:find("POST /api/tasks body=", 1, true), nil, sent)
    ok(sent:find("/api/tasks/" .. uuid("f") .. "/comments body=", 1, true), sent)
    ok(sent:find(" " .. LEAD .. " limits --set 6", 1, true), sent)
end)

test("a lead-only command that fails or is refused writes no lead log line", function()
    -- Have Pomb refuse the limit and the mode
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })
    assert(fs.write(box.root .. "/limit_refusal", "x"))
    assert(fs.write(box.root .. "/mode_refusal", "x"))
    assert(fs.write(box.root .. "/column_refusal", "x"))
    for _, words in ipairs({
        { "board", "limits", "--set", "6" },
        { "board", "limits", "--mode", "refuse" },
        { "board", "column", NAME.REVIEW, "--blocked", "on" },
        { "board", "limits", "--set", "x" },
        { "board", "column", "Nope", "--blocked", "on" },
        { "board", "column", NAME.REVIEW, "--blocked", "maybe" },
    }) do
        local out, code = dev(box, words, LEAD)
        ok(code ~= 0, out)
    end

    -- Expect no card made and no note written
    eq(has_log_write(box), false, requests(box))

    -- Refuse the command before any request for a caller that is not the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, NEW)
    eq(code, 1, out)
    eq(has_log_write(box), false, requests(box))
end)

test("limits without --set under a lead name sends the worker token", function()
    -- Open a board with a limit group
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Print the limits as the lead and expect no lead log line for a read
    local out, code = dev(box, { "board", "limits" }, LEAD)
    eq(code, 0, out)
    eq(has_log_write(box), false, requests(box))

    -- Expect the worker token on the wire and the lead token nowhere
    local sent = requests(box)
    ok(sent:find(TOKEN, 1, true), sent)
    eq(sent:find(LEAD_SECRET, 1, true), nil)
end)

test("limits --set under a non-lead name is refused before any request", function()
    -- Open a board with a limit group
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Set the limit as an implementer
    local out, code = dev(box, { "board", "limits", "--set", "6" }, NEW)

    -- Expect a refusal and no request
    eq(code, 1, out)
    ok(out:find("Only the lead sets a limit.", 1, true), out)
    eq(requests(box), "")
end)

test("limits --set refuses a local board with a sentence", function()
    -- Open a local board
    local box = sandbox({
        project = LOCAL,
        detail = detail({}),
        export = export({}),
    })

    -- Set the limit as the lead
    local out, code = dev(box, { "board", "limits", "--set", "6" }, LEAD)

    -- Expect a refusal that says a local board has no group
    eq(code, 1, out)
    ok(out:find("A local board has no limit group to set.", 1, true), out)
    eq(has_log_write(box), false, requests(box))
end)

test("limits reads a missing limit_mode as warn and a refuse as refuse", function()
    for _, case in ipairs({ { nil, "mode: warn\n" }, { "refuse", "mode: refuse\n" } }) do
        -- Open a board with a group and the mode
        local box = sandbox({
            project = POMB,
            detail = detail({}, { groups = GROUP .. UNITS, mode = case[1] }),
            export = export({}),
        })

        -- Expect the mode line first
        local out, code = dev(box, { "board", "limits" }, "")
        eq(code, 0, out)
        eq(out:sub(1, #case[2]), case[2])
    end
end)

test("limits --mode puts the mode with the lead token", function()
    for _, mode in ipairs({ "refuse", "warn" }) do
        -- Set the mode as the lead
        local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })
        local out, code = dev(box, { "board", "limits", "--mode", mode }, LEAD)

        -- Expect a confirmation and one put with the body and the lead token
        eq(code, 0, out)
        eq(out, "Set the limit mode to " .. mode .. ".\n")
        local put = entry_of(box, "PUT")
        ok(put.text:find("/api/boards/board-1/limit-mode", 1, true), requests(box))
        ok(put.text:find('{"limit_mode":"' .. mode .. '"}', 1, true), requests(box))
        ok(put.text:find(LEAD_SECRET, 1, true), requests(box))
    end
end)

test("limits --mode names the lead token when refuse answers 403", function()
    -- Open a board whose server refuses the mode
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })
    assert(fs.write(box.root .. "/mode_refusal", "x"))

    -- Set refuse as the lead
    local out, code = dev(box, { "board", "limits", "--mode", "refuse" }, LEAD)

    -- Expect a failure that names columns.edit
    eq(code, 1, out)
    ok(out:find("which holds columns.edit.", 1, true), out)
end)

test("limits --mode warn says it needs boards.configure on a 403", function()
    -- Open a board whose server refuses the mode
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })
    assert(fs.write(box.root .. "/mode_refusal", "x"))

    -- Set warn as the lead
    local out, code = dev(box, { "board", "limits", "--mode", "warn" }, LEAD)

    -- Expect a failure that names the admin permission
    eq(code, 1, out)
    ok(out:find("Setting the mode to warn needs an admin token", 1, true), out)
    ok(out:find("boards.configure", 1, true), out)
end)

test("limits --mode refuses a bad value, a board name and --set beside it", function()
    -- Give the project a Pomb board so the mode and set flags are checked
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })

    -- Expect a usage error for a value other than refuse or warn
    local out, code = dev(box, { "board", "limits", "--mode", "strict" }, LEAD)
    eq(code, 2, out)
    ok(out:find("The --mode flag takes refuse or warn.", 1, true), out)

    -- Expect a usage error for a board name beside it
    out, code = dev(box, { "board", "limits", "other", "--mode", "refuse" }, LEAD)
    eq(code, 2, out)
    ok(out:find("The --mode flag changes only this project's board.", 1, true), out)

    -- Expect a usage error for --set beside it
    out, code = dev(box, { "board", "limits", "--set", "6", "--mode", "refuse" }, LEAD)
    eq(code, 2, out)
    ok(out:find("do not combine", 1, true), out)
    eq(requests(box):find("PUT /", 1, true), nil)
end)

test("limits --mode under a non-lead name is refused before any request", function()
    -- Set the mode as an implementer
    local box = sandbox({ project = POMB, detail = detail({}), export = export({}) })
    local out, code = dev(box, { "board", "limits", "--mode", "refuse" }, NEW)

    -- Expect a refusal and no request
    eq(code, 1, out)
    ok(out:find("Only the lead sets a limit mode.", 1, true), out)
    eq(requests(box), "")
end)

test("limits --mode refuses a local board with a sentence", function()
    -- Open a local board
    local box = sandbox({ project = LOCAL, detail = detail({}), export = export({}) })

    -- Set the mode as the lead
    local out, code = dev(box, { "board", "limits", "--mode", "refuse" }, LEAD)

    -- Expect a refusal that says a local board has no mode
    eq(code, 1, out)
    ok(out:find("A local board has no limit mode to set.", 1, true), out)
end)

test("limits exits 1 with no limit group when the board has none", function()
    -- Open a board with an empty group list
    local box = sandbox({
        project = POMB,
        detail = detail({}, { groups = "[]" }),
        export = export({}),
    })

    -- Print the limits
    local out, code = dev(box, { "board", "limits" }, "")

    -- Expect a failure that says the board has no group
    eq(code, 1, out)
    eq(out, "mode: warn\nThe board has no limit group.\n")
end)

test("limits names a column limit with no group and still exits 1", function()
    -- Open a board with a column limit and no group
    local box = sandbox({
        project = POMB,
        detail = detail({ [NAME.READY] = 5 }),
        export = export({}),
    })

    -- Print the limits of the project's board by name
    local out, code = dev(box, { "board", "limits", "dotfiles" }, "")

    -- Expect the column limit and the missing group
    eq(code, 1, out)
    eq(
        out,
        table.concat({
            "mode: warn",
            NAME.READY .. ": 5 count",
            "The board has no limit group.",
            "",
        }, "\n")
    )
end)

test("limits names another board and reads its limits", function()
    -- Open a project board and a second board with a group
    local box = sandbox({
        project = POMB,
        detail = detail({}),
        other = detail({}, { groups = GROUP .. UNITS }),
        export = export({}),
    })

    -- Print the limits of the second board
    local out, code = dev(box, { "board", "limits", "other" }, "")

    -- Expect its group line
    eq(code, 0, out)
    eq(out, `mode: warn\n{NAME.PROGRESS}, {NAME.REVIEW}: 4 (2 in flight)\n`)
end)

local function held(id, column, labels)
    return { id = id, column = column, kind = TASK, labels = labels or {} }
end

-- Make a backend that answers the limits and each column list, and records the lists it read
local function listing(limit_set, cards, failing)
    local backend = { reads = {} }
    function backend:limits()
        return limit_set, nil
    end
    function backend:cards(opts)
        self.reads[#self.reads + 1] = if opts and opts.column then opts.column else "all"
        if failing then
            return nil, "Pomb answered 500"
        end
        local page = {}
        for _, card in ipairs(cards) do
            if not (opts and opts.column) or card.column == opts.column then
                page[#page + 1] = card
            end
        end
        return page, nil
    end
    return backend
end

local function covering(columns, group_limit)
    return {
        columns = columns,
        units = {},
        groups = { { columns = { NAME.PROGRESS, NAME.REVIEW }, limit = group_limit } },
    }
end

local FULL_GROUP = {
    held("a", NAME.PROGRESS),
    held("b", NAME.REVIEW),
    held("c", NAME.VERIFY),
}

test("a move into a column no limit covers reads no card", function()
    -- Move a Ready card into Verify, which no limit covers
    local backend = listing(covering({ [NAME.PROGRESS] = 1 }, 2), FULL_GROUP)
    local refused = limits.refusal(backend, held("d", NAME.READY), NAME.VERIFY)

    -- Check the move fits and not one column was listed
    eq(refused, nil)
    eq(backend.reads, {})

    -- Check a trunk-blocker card reads nothing either
    backend = listing(covering({}, 2), FULL_GROUP)
    eq(limits.refusal(backend, held("d", NAME.READY, { board.TRUNK_BLOCKER }), NAME.VERIFY), nil)
    eq(backend.reads, {})
end)

test("an hours limit and a card already in the column read no card", function()
    -- Move a Ready card into Review, whose own limit counts hours
    local hours =
        { columns = { [NAME.REVIEW] = 1 }, units = { [NAME.REVIEW] = HOURS }, groups = {} }
    local backend = listing(hours, FULL_GROUP)
    eq(limits.refusal(backend, held("d", NAME.READY), NAME.REVIEW), nil)
    eq(backend.reads, {})

    -- Move a card to the column it is in, under a count limit
    local counted = { columns = { [NAME.REVIEW] = 1 }, units = {}, groups = {} }
    backend = listing(counted, FULL_GROUP)
    eq(limits.refusal(backend, held("b", NAME.REVIEW), NAME.REVIEW), nil)
    eq(backend.reads, {})
end)

test("a column's own limit reads only that column and still names the cards", function()
    -- Move a Ready card into a full Review column
    local backend =
        listing({ columns = { [NAME.REVIEW] = 1 }, units = {}, groups = {} }, FULL_GROUP)
    local refused = limits.refusal(backend, held("d", NAME.READY), NAME.REVIEW)

    -- Check the refusal names the card held and only Review was listed
    eq(refused, NAME.REVIEW .. " holds 1 card (b), at its limit of 1. Land one first.")
    eq(backend.reads, { NAME.REVIEW })
end)

test("a group entered from outside reads only the columns it counts", function()
    -- Move a Ready card into a full group
    local backend = listing(covering({}, 2), FULL_GROUP)
    local refused = limits.refusal(backend, held("d", NAME.READY), NAME.REVIEW)

    -- Check the refusal names both cards and Verify was never listed
    eq(
        refused,
        `2 cards are in flight in {NAME.PROGRESS} and {NAME.REVIEW} (a, b), at the limit of 2. Land one first.`
    )
    eq(backend.reads, { NAME.PROGRESS, NAME.REVIEW })

    -- Move a card inside the group and check nothing was listed
    backend = listing(covering({}, 1), FULL_GROUP)
    eq(limits.refusal(backend, held("b", NAME.REVIEW), NAME.PROGRESS), nil)
    eq(backend.reads, {})
end)

test("a failed read of a covered move refuses any card but a trunk-blocker one", function()
    -- Fail the column list under a group the move enters
    local backend = listing(covering({}, 2), FULL_GROUP, true)
    eq(limits.refusal(backend, held("d", NAME.READY), NAME.REVIEW), "Pomb answered 500")

    -- Check a trunk-blocker card is not refused
    backend = listing(covering({}, 2), FULL_GROUP, true)
    eq(limits.refusal(backend, held("d", NAME.READY, { board.TRUNK_BLOCKER }), NAME.REVIEW), nil)
end)

test("a trunk-blocker card reads every group column and skips the limits alone", function()
    -- Move the only trunk-blocker card into a full group
    local backend = listing(covering({ [NAME.REVIEW] = 1 }, 2), FULL_GROUP)
    local refused =
        limits.refusal(backend, held("d", NAME.READY, { board.TRUNK_BLOCKER }), NAME.REVIEW)

    -- Check it skips the limits after listing the target and every group column
    eq(refused, nil)
    eq(backend.reads, { NAME.REVIEW, NAME.PROGRESS })

    -- Label another card in the group and check the limits apply again
    local cards = { held("a", NAME.PROGRESS, { board.TRUNK_BLOCKER }), held("b", NAME.REVIEW) }
    backend = listing(covering({}, 2), cards)
    refused = limits.refusal(backend, held("d", NAME.READY, { board.TRUNK_BLOCKER }), NAME.REVIEW)
    ok(refused:find("2 cards are in flight", 1, true), refused)
end)
