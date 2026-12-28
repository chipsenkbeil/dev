--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local core = require("@dev/board/core")
local fs = require("@dev/fs")
local json = require("@dev/json")
local support = require("./support")

local TOKEN = "pomb_SECRETtoken0123456789"
local NAME = support.COLUMN_NAME
local WAITING = board.DEFAULT_NAMES.waiting
local WAITING_ID = support.column_id(WAITING)
local READY_ID = support.column_id(NAME.READY)
local STACKING_KEY = "stack.on"
local BOARDS = '[{"id":"board-1","name":"demo","archived":false},'
    .. '{"id":"board-2","name":"other","archived":false}]'
local COLORS = '[{"id":"white-id","value":"white","label":"Unsized","is_default":true}]'
local NONE_LINE = "No Ready card waits on an open blocker."
local NO_STAGE = "This board has no column with the waiting stage, so nothing moved."
local WIP_LIMIT = "wip_limit_reached"
local BLOCKED_BY = core.LinkKind.BLOCKED_BY
local LANES = '[{"id":"lane-a","name":"Alpha"},{"id":"lane-b","name":"Beta"}]'
local MOVE_PATTERN = "POST (/api/tasks/%S+/move) body=([^\n]*)"
local RELEASED_ROW = "10000005%s+Released%s+blocked by 20000004\n$"

local STAGE = {}
for _, stage in ipairs(core.STAGES) do
    STAGE[stage] = stage
end

local COLUMNS = {
    { NAME.ICEBOX, STAGE.icebox },
    { NAME.BACKLOG, STAGE.backlog },
    { WAITING, board.WAITING_STAGE },
    { NAME.READY, STAGE.ready },
    { NAME.PROGRESS, STAGE.progress },
    { NAME.REVIEW, STAGE.review },
    { NAME.VERIFY, STAGE.verify },
    { NAME.RELEASE, STAGE.release },
    { NAME.BLOCKED, STAGE.blocked },
    { NAME.DONE, "done" },
}

local ID = {
    FIRST = "10000001-aaaa",
    FREE = "10000002-aaaa",
    SECOND = "10000003-aaaa",
    STACKED = "10000004-aaaa",
    RELEASED = "10000005-aaaa",
    FINISHED = "10000006-aaaa",
    BUILDING = "20000001-bbbb",
    DONE = "20000002-bbbb",
    PLANNED = "20000003-bbbb",
    SHIPPING = "20000004-bbbb",
    STACK_BASE = "20000005-bbbb",
    LANE_FREE = "30000001-cccc",
    LANE_A = "30000002-cccc",
    LANE_B = "30000003-cccc",
    CROSS = "30000004-cccc",
    FAR = "40000001-dddd",
}

local SERVERS = {}

---Write the board detail, with or without the Waiting column and the stacking field.
local function detail(opts)
    local parts = {}
    for _, column in ipairs(COLUMNS) do
        local name, stage = column[1], column[2]
        if name == WAITING and opts.no_waiting then
            continue
        end
        parts[#parts + 1] = string.format(
            '{"id":"%s","name":"%s","is_done":%s,"is_blocked":false,"stage":"%s"}',
            support.column_id(name),
            name,
            name == NAME.DONE and "true" or "false",
            stage
        )
    end
    local stacking = ""
    if opts.stacking == false then
        stacking = ',"stacking_field":null'
    elseif opts.stacking ~= nil then
        stacking = ',"stacking_field":"' .. opts.stacking .. '"'
    end
    return '{"id":"board-1","name":"demo","swimlanes":'
        .. (opts.lanes and LANES or "[]")
        .. ',"columns":['
        .. table.concat(parts, ",")
        .. "]"
        .. stacking
        .. "}"
end

---Build one task of the export.
local function task(id, name, column, position, fields, lane)
    return support.pomb_export_task({
        id = id,
        name = name,
        column_id = support.column_id(column),
        position = position,
        color_id = false,
        fields = fields,
        swimlane_id = lane,
    })
end

---The cards of the board, each Ready card with the column `moved` names for the ones that left.
local function export(moved)
    local function where(id, column)
        return moved and moved[id] or column
    end
    return '{"tasks":['
        .. table.concat({
            task(ID.FIRST, "Blocked one", where(ID.FIRST, NAME.READY), 1),
            task(ID.FREE, "Free", where(ID.FREE, NAME.READY), 2),
            task(ID.SECOND, "Blocked two", where(ID.SECOND, NAME.READY), 3),
            task(
                ID.STACKED,
                "Stacked",
                where(ID.STACKED, NAME.READY),
                4,
                '{"' .. STACKING_KEY .. '":"  ' .. ID.STACK_BASE:sub(1, 10) .. ' "}'
            ),
            task(ID.RELEASED, "Released", where(ID.RELEASED, NAME.READY), 5),
            task(ID.FINISHED, "Finished", where(ID.FINISHED, NAME.READY), 6),
            task(ID.BUILDING, "Building", NAME.PROGRESS, 1),
            task(ID.DONE, "Shipped", NAME.DONE, 1),
            task(ID.PLANNED, "Planned", NAME.BACKLOG, 1),
            task(ID.SHIPPING, "Shipping", NAME.RELEASE, 1),
            task(ID.STACK_BASE, "Base", NAME.PROGRESS, 2),
        }, ",")
        .. "]}"
end

---Write the body of a `blocked_by` link list.
local function blocked_by(...)
    local rows = {}
    for _, id in ipairs({ ... }) do
        rows[#rows + 1] = '{"kind":"'
            .. BLOCKED_BY
            .. '","target_id":"'
            .. id
            .. '","board_id":"board-1"}'
    end
    return "[" .. table.concat(rows, ",") .. "]"
end

local LINKS = {
    [ID.LANE_A] = blocked_by(ID.BUILDING),
    [ID.LANE_B] = blocked_by(ID.BUILDING),
    [ID.CROSS] = '[{"kind":"'
        .. BLOCKED_BY
        .. '","target_id":"'
        .. ID.FAR
        .. '","board_id":"board-2"}]',
    [ID.FIRST] = blocked_by(ID.BUILDING),
    [ID.SECOND] = blocked_by(ID.DONE, ID.PLANNED),
    [ID.STACKED] = blocked_by(ID.STACK_BASE),
    [ID.RELEASED] = blocked_by(ID.SHIPPING),
    [ID.FINISHED] = blocked_by(ID.DONE),
}

---Answer the way Pomb answers for the files a test left in `root`.
local function sync(root)
    local function control(name)
        return fs.read(root .. "/" .. name)
    end
    local routes = {}
    local refuse = control("move.fail")
    if refuse then
        local only = control("move.fail.on")
        routes[#routes + 1] = {
            method = "POST",
            path = "/api/tasks/" .. (only or "*") .. "/move",
            status = 409,
            body = refuse,
        }
    end
    if control("links.fail") then
        routes[#routes + 1] =
            { method = "GET", path = "/api/tasks/*/links", status = 500, body = "{}" }
    end
    routes[#routes + 1] = { path = "/api/boards", body = BOARDS }
    routes[#routes + 1] = { path = "/api/boards/board-1", body = control("detail.json") }
    routes[#routes + 1] = { path = "/api/boards/board-1/colors", body = COLORS }
    routes[#routes + 1] = {
        path = "/api/boards/board-1/tasks?limit=1000",
        body = '{"items":['
            .. table.concat(support.export_lines(control("export.json") or ""), ",")
            .. '],"next_cursor":null}',
    }
    routes[#routes + 1] =
        { path = "/api/boards/board-1/export-data", body = control("export.json") }
    for id, links in pairs(LINKS) do
        routes[#routes + 1] =
            { method = "GET", path = "/api/tasks/" .. id .. "/links", body = links }
    end
    routes[#routes + 1] = { method = "GET", path = "/api/tasks/*/links", body = "[]" }
    routes[#routes + 1] = { path = "*", body = '{"ok":true}' }
    SERVERS[root]:set(routes)
end

local function sandbox(opts)
    opts = opts or {}
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat(
            { "[board]", 'backend = "pomb"', 'name = "demo"', "" },
            "\n"
        ),
    }, {})
    local home = support.tempdir()
    local server = support.fake_http({})
    SERVERS[root] = server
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
    assert(fs.write(root .. "/detail.json", detail(opts)))
    assert(fs.write(root .. "/export.json", export()))
    support.gpg_stub(root, 'echo "' .. TOKEN .. '"')
    return root, home
end

local function dev(root, home, args)
    sync(root)
    return support.dev(root, args, {
        env = {
            HOME = home,
            DEV_AGENT = "demo/one",
            ROOT = root,
            XDG_STATE_HOME = home .. "/state",
            DEV_PASS_LOCK = home .. "/pass.lock",
        },
    })
end

---List the moves Pomb was sent, in order, as the card's id and the decoded body.
local function moves(root)
    local sent = {}
    for target, body in SERVERS[root]:requests():gmatch(MOVE_PATTERN) do
        sent[#sent + 1] = { id = target:match("/api/tasks/([^/]+)/move"), body = json.decode(body) }
    end
    return sent
end

local function receipt_in(out)
    local path = assert(out:match("receipt (%S+)"), out)
    return path, assert(json.decode(assert(fs.read(path))))
end

local function receipts(home)
    local dir = home .. "/state/dev/boards"
    local found = {}
    for _, entry in ipairs(fs.list(dir) or {}) do
        if entry:find("-migrate-waiting-", 1, true) then
            found[#found + 1] = dir .. "/" .. entry
        end
    end
    return found
end

test(
    "migrate waiting --dry-run lists each blocked Ready card with its blockers and writes nothing",
    function()
        -- List the cards with Pomb's stacking field named by the board
        local root, home = sandbox({ stacking = STACKING_KEY })
        local out, code = dev(root, home, { "board", "migrate", "waiting", "--dry-run" })

        -- Expect the cards with a blocker that is not Done, and not the stacked or finished ones
        eq(code, 0, out)
        ok(out:find("3 cards would move from Ready to Waiting:", 1, true), out)
        ok(out:find("10000001%s+Blocked one%s+blocked by 20000001\n"), out)
        ok(out:find("10000003%s+Blocked two%s+blocked by 20000003\n"), out)
        ok(out:find(RELEASED_ROW), out)
        eq(out:find("Free", 1, true), nil, out)
        eq(out:find("Stacked", 1, true), nil, out)
        eq(out:find("Finished", 1, true), nil, out)
        eq(out:find("20000002", 1, true), nil, out)

        -- Expect no move and no receipt
        eq(moves(root), {})
        eq(receipts(home), {})
    end
)

test("a board detail with no stacking field keeps no card in Ready", function()
    -- Read a detail that leaves the key out, then one that sets it null
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "migrate", "waiting", "--dry-run" })
    eq(code, 0, out)
    ok(out:find("4 cards would move", 1, true) and out:find("10000004%s+Stacked"), out)
    local nulled
    root, home = sandbox({ stacking = false })
    nulled, code = dev(root, home, { "board", "migrate", "waiting", "--dry-run" })
    eq(code, 0, nulled)
    ok(nulled:find("4 cards would move", 1, true) and nulled:find("10000004%s+Stacked"), nulled)
end)

test(
    "migrate waiting moves each listed card, writes a receipt and a second run moves nothing",
    function()
        -- Run it live
        local root, home = sandbox({ stacking = STACKING_KEY })
        local out, code = dev(root, home, { "board", "migrate", "waiting" })
        eq(code, 0, out)
        ok(out:find("Moved 3 cards from Ready to Waiting:", 1, true), out)

        -- Expect the last card moved first, each to the top of Waiting
        local sent = moves(root)
        eq({ sent[1].id, sent[2].id, sent[3].id }, { ID.RELEASED, ID.SECOND, ID.FIRST })
        eq(sent[1].body, { column_id = WAITING_ID, position = 0 })

        -- Expect a receipt that names the board and each card with its prior place in Ready
        local path, receipt = receipt_in(out)
        eq(receipt.board, "pomb demo")
        eq(receipt.ready, NAME.READY)
        eq(receipt.waiting, WAITING)
        local places = {}
        for _, entry in ipairs(receipt.cards) do
            places[#places + 1] = { entry.id, entry.position }
        end
        eq(places, { { ID.FIRST, 0 }, { ID.SECOND, 2 }, { ID.RELEASED, 4 } })
        eq(receipts(home), { path })

        -- Run again on the board as the first run left it
        local after = {
            [ID.FIRST] = WAITING,
            [ID.SECOND] = WAITING,
            [ID.RELEASED] = WAITING,
        }
        assert(fs.write(root .. "/export.json", export(after)))
        local again
        again, code = dev(root, home, { "board", "migrate", "waiting" })
        eq(code, 0, again)
        eq(again, NONE_LINE .. "\n")
        eq(#moves(root), 3)
        eq(#receipts(home), 1)
    end
)

test(
    "migrate waiting --rollback restores the prior order and refuses a receipt of another board",
    function()
        -- Migrate, then leave one card of the receipt out of Waiting
        local root, home = sandbox({ stacking = STACKING_KEY })
        local out, code = dev(root, home, { "board", "migrate", "waiting" })
        eq(code, 0, out)
        local path, receipt = receipt_in(out)
        assert(fs.write(
            root .. "/export.json",
            export({
                [ID.FIRST] = WAITING,
                [ID.SECOND] = WAITING,
                [ID.RELEASED] = NAME.DONE,
            })
        ))
        local before = #moves(root)

        -- Roll back and expect the first card first, each to its prior place, and the other left
        local back
        back, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", path })
        eq(code, 0, back)
        ok(back:find("Moved 2 cards back to Ready.", 1, true), back)
        ok(back:find("left 10000005, which is no longer in Waiting", 1, true), back)
        local sent = moves(root)
        eq(#sent, before + 2)
        local first, second = sent[before + 1], sent[before + 2]
        eq(first, { id = ID.FIRST, body = { column_id = READY_ID, position = 0 } })
        eq(second, { id = ID.SECOND, body = { column_id = READY_ID, position = 2 } })

        -- Change the board of the receipt and expect the refusal and no move
        receipt.board = "pomb elsewhere"
        assert(fs.write(path, assert(json.encode(receipt))))
        local refused
        refused, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", path })
        eq(code, 1, refused)
        ok(refused:find("The receipt is from pomb elsewhere, not pomb demo", 1, true), refused)
        eq(#moves(root), before + 2)
    end
)

test("migrate waiting on a board with no Waiting column refuses and moves nothing", function()
    local root, home = sandbox({ no_waiting = true, stacking = STACKING_KEY })
    local out, code = dev(root, home, { "board", "migrate", "waiting" })
    eq(code, 1, out)
    ok(out:find(NO_STAGE, 1, true), out)
    eq(moves(root), {})
    eq(receipts(home), {})
    out, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", "nowhere.json" })
    eq(code, 1, out)
    ok(out:find(NO_STAGE, 1, true), out)
end)

local FULL_BODY = '{"code":"' .. WIP_LIMIT .. '","message":"Waiting is full"}'

test(
    "migrate waiting names the cards moved and the receipt when Pomb refuses the third move",
    function()
        -- Refuse the move of the last card of the run
        local root, home = sandbox({ stacking = STACKING_KEY })
        assert(fs.write(root .. "/move.fail", FULL_BODY))
        assert(fs.write(root .. "/move.fail.on", ID.FIRST))
        local out, code = dev(root, home, { "board", "migrate", "waiting" })

        -- Expect the count, Pomb's reason, the receipt and the two moves that went through
        eq(code, 1, out)
        ok(
            out:find(
                "Moved 2 of 3 cards to Waiting, then Pomb refused 10000001: Waiting is full.",
                1,
                true
            ),
            out
        )
        local receipt = assert(receipts(home)[1])
        ok(out:find(receipt, 1, true), out)
        eq(#assert(json.decode(assert(fs.read(receipt)))).cards, 3)
        eq(#moves(root), 3)

        -- Roll the partial run back and expect the two moved cards back and the third left
        assert(fs.remove(root .. "/move.fail"))
        assert(
            fs.write(
                root .. "/export.json",
                export({ [ID.SECOND] = WAITING, [ID.RELEASED] = WAITING })
            )
        )
        local back
        back, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", receipt })
        eq(code, 0, back)
        ok(back:find("Moved 2 cards back to Ready.", 1, true), back)
        ok(back:find("left 10000001, which is no longer in Waiting", 1, true), back)
        eq(#moves(root), 5)
    end
)

test(
    "migrate waiting --rollback names the card Pomb refuses and the cards moved before it",
    function()
        -- Migrate, then put the three cards in Waiting and refuse the second move back
        local root, home = sandbox({ stacking = STACKING_KEY })
        local out = dev(root, home, { "board", "migrate", "waiting" })
        local path = receipt_in(out)
        local all = { [ID.FIRST] = WAITING, [ID.SECOND] = WAITING, [ID.RELEASED] = WAITING }
        assert(fs.write(root .. "/export.json", export(all)))
        assert(fs.write(root .. "/move.fail", FULL_BODY))
        assert(fs.write(root .. "/move.fail.on", ID.SECOND))

        -- Expect the card that moved before the refusal and Pomb's reason
        local back, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", path })
        eq(code, 1, back)
        ok(
            back:find(
                "Moved 1 card back to Ready, then Pomb refused 10000003: Waiting is full.",
                1,
                true
            ),
            back
        )
    end
)

test("migrate waiting --rollback refuses a receipt it cannot use and moves nothing", function()
    local root, home = sandbox({ stacking = STACKING_KEY })
    local function rollback(path)
        local out, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", path })
        eq(code, 1, out)
        eq(moves(root), {})
        return out
    end
    local function receipt_of(name, text)
        local path = root .. "/" .. name
        assert(fs.write(path, text))
        return path
    end
    local not_receipt = " is not a migrate-waiting receipt."

    -- Expect a sentence naming the file for a missing, garbled or misshapen receipt
    local missing = root .. "/missing.json"
    ok(rollback(missing):find("There is no receipt at " .. missing .. ".", 1, true))
    local garbled = receipt_of("garbled.json", "{not json")
    ok(rollback(garbled):find(garbled .. " is not valid JSON.", 1, true))
    local bare = receipt_of("bare.json", '{"board":"pomb demo"}')
    ok(rollback(bare):find("The file " .. bare .. not_receipt, 1, true))
    local nameless = receipt_of("nameless.json", '{"board":"pomb demo","cards":[{"position":1}]}')
    ok(rollback(nameless):find("The file " .. nameless .. not_receipt, 1, true))
    local placeless = receipt_of("placeless.json", '{"board":"pomb demo","cards":[{"id":"x"}]}')
    ok(rollback(placeless):find("The file " .. placeless .. not_receipt, 1, true))
end)

test("migrate waiting stops and moves nothing when the links of a card cannot be read", function()
    local root, home = sandbox({ stacking = STACKING_KEY })
    assert(fs.write(root .. "/links.fail", "1"))
    local out, code = dev(root, home, { "board", "migrate", "waiting" })
    eq(code, 1, out)
    eq(moves(root), {})
    eq(receipts(home), {})
end)

test("migrate waiting keeps each card's lane and place in the receipt and the rollback", function()
    -- Two lanes: Alpha holds a free card then a blocked one, Beta holds a blocked one
    local root, home = sandbox({ stacking = STACKING_KEY, lanes = true })
    local lane_a, lane_b = "lane-a", "lane-b"
    local function lanes(column_a, column_b)
        return '{"tasks":['
            .. table.concat({
                task(ID.LANE_FREE, "Free", NAME.READY, 1, nil, lane_a),
                task(ID.LANE_A, "Alpha blocked", column_a, 2, nil, lane_a),
                task(ID.LANE_B, "Beta blocked", column_b, 1, nil, lane_b),
                task(ID.BUILDING, "Building", NAME.PROGRESS, 1, nil, lane_a),
            }, ",")
            .. "]}"
    end
    assert(fs.write(root .. "/export.json", lanes(NAME.READY, NAME.READY)))
    local out, code = dev(root, home, { "board", "migrate", "waiting" })
    eq(code, 0, out)

    -- Expect each place counted within its lane
    local path, receipt = receipt_in(out)
    local places = {}
    for _, entry in ipairs(receipt.cards) do
        places[#places + 1] = { entry.id, entry.lane, entry.position }
    end
    eq(places, { { ID.LANE_A, "Alpha", 1 }, { ID.LANE_B, "Beta", 0 } })

    -- Expect the rollback to name each card's lane and place
    assert(fs.write(root .. "/export.json", lanes(WAITING, WAITING)))
    local before = #moves(root)
    local back
    back, code = dev(root, home, { "board", "migrate", "waiting", "--rollback", path })
    eq(code, 0, back)
    local sent = moves(root)
    eq(sent[before + 1], {
        id = ID.LANE_A,
        body = { column_id = READY_ID, position = 1, swimlane_id = lane_a },
    })
    eq(sent[before + 2], {
        id = ID.LANE_B,
        body = { column_id = READY_ID, position = 0, swimlane_id = lane_b },
    })
end)

test(
    "migrate waiting names a blocker on another board and counts one it cannot read as open",
    function()
        local root, home = sandbox({ stacking = STACKING_KEY })
        local cross = task(ID.CROSS, "Far blocked", NAME.READY, 1)
        assert(fs.write(root .. "/export.json", '{"tasks":[' .. cross .. "]}"))
        local out, code = dev(root, home, { "board", "migrate", "waiting", "--dry-run" })
        eq(code, 0, out)
        ok(out:find("1 card would move from Ready to Waiting:", 1, true), out)
        ok(out:find("30000004%s+Far blocked%s+blocked by other:40000001\n$"), out)
    end
)

test("migrate waiting takes --dry-run or --rollback and not both", function()
    local root, home = sandbox({ stacking = STACKING_KEY })
    local out, code =
        dev(root, home, { "board", "migrate", "waiting", "--dry-run", "--rollback", "x" })
    eq(code, 2, out)
    ok(out:find("Give --dry-run or --rollback, not both.", 1, true), out)
    eq(moves(root), {})
end)
