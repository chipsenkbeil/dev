--!nocheck
local testing = require("@dev/testing")
local board = require("@dev/board")
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local role_clock = require("@dev/board/clock")
local review = require("@dev/board/review")
local board_wait = require("@dev/board/wait")
local box = require("@dev/cmd/box")
local dev_command = require("@dev/command")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local json = require("@dev/json")
local land = require("@dev/board/land")
local stack = require("@dev/stack")
local pomb = require("@dev/board/pomb")
local queue_store = require("@dev/board/queue")
local runner = require("@dev/board/runner")
local ui = require("@dev/ui")
local support = require("./support")

---The ask flag and key that name the taste list
local ASK_TASTE = { "--list", "taste" }
local TOKEN = "pomb_SECRETtoken0123456789"
local OLD_TOKEN = "pomb_OLDtoken9876543210"
local FROZEN_NAP_SECS = 1
local HOLD_AFTER_NAPS = 2
local ID_A = "11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
local ID_B = "11111111-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
local ID_C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
local ID_D = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
local MOVED_A = "moved 11111111 out of " .. board.DEFAULT_NAMES.blocked
local MOVED_B = "moved 11111111 out of " .. board.DEFAULT_NAMES.icebox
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

local function fake(cards, times, finished)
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
        return true
    end
    function backend:log_time(id, minutes, role, note)
        calls[#calls + 1] = { "log_time", id, minutes, role, note }
        local refusal = backend.time_refusal or backend.refusal
        return refusal == nil, refusal
    end
    function backend:ask(id, question, fence)
        calls[#calls + 1] = { "ask", id, question, fence }
        return backend.refusal == nil, backend.refusal
    end
    function backend:escalate(id, tier, reason, fence)
        calls[#calls + 1] = { "escalate", id, tier, reason, fence }
        return backend.refusal == nil, backend.refusal
    end
    function backend:answer(id, choice, quote, fence)
        calls[#calls + 1] = { "answer", id, choice, quote, fence }
        return backend.refusal == nil, backend.refusal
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
    function backend:set_responsible(id, name, fence)
        calls[#calls + 1] = { "set_responsible", id, name, fence }
        return backend.refusal == nil, backend.refusal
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
        testing.ok(call[1] == "comments", call[1])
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

testing.test("column takes the names and the short forms in any case", function()
    local stages = board.stages()
    testing.eq(stages:column(support.Column.READY), support.COLUMN_NAME.READY)
    testing.eq(stages:column("PROGRESS"), support.COLUMN_NAME.PROGRESS)
    testing.eq(stages:column(support.Column.REVIEW), support.COLUMN_NAME.REVIEW)
    for _, short in ipairs({
        support.Column.BLOCKED,
        support.Column.DONE,
        support.Column.BACKLOG,
        support.Column.ICEBOX,
    }) do
        testing.eq(stages:column(short):lower(), short)
    end
    testing.eq(stages:column("doing"), nil)
end)

testing.test("stages take the mapped names, the stage words and the finished columns", function()
    local stages = board.stages(
        { ready = "Next", progress = "Doing", done = "Shipped" },
        { "Old", "Shipped" }
    )
    testing.eq(stages:column(support.Column.READY), "Next")
    testing.eq(stages:column("PROGRESS"), "Doing")
    testing.eq(stages:column("in progress"), nil)
    testing.eq(stages:column(support.Column.DONE), "Shipped")
    testing.eq(stages:column("old"), "Old")
    testing.eq(stages.list, {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        "Next",
        "Doing",
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        "Shipped",
    })
    testing.eq(board.stages(nil, { "Old", "Shipped" }):done_column(), "Old")
    testing.eq(board.stages():done_column(), support.COLUMN_NAME.DONE)
end)

testing.test("a renamed board runs through the column map", function()
    local backend = fake({
        { id = ID_A, name = "A", column = "Next", size = "1 Pomodoro", labels = {}, checks = {} },
        { id = ID_B, name = "B", column = "Inbox", size = "unsized", labels = {}, checks = {} },
    }, nil, { "Shipped" })
    backend.column_map = { backlog = "Inbox", ready = "Next", done = "Shipped" }
    testing.eq(
        cmd_board.run("ls", { "--column", support.Column.READY }, backend).output,
        "11111111  Next  1 Pomodoro  -  A"
    )
    testing.eq(
        cmd_board.run("ls", { "--column", support.Column.BACKLOG }, backend).output,
        "11111111  Inbox  unsized  -  B"
    )
    testing.eq(cmd_board.run("ls", { "--column", "doing" }, backend).code, 2)
    testing.eq(
        cmd_board.run("add", {
            "C",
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
        }, backend).output,
        "added cccccccc Inbox"
    )
end)

testing.test(
    "ls hides every finished column and discard picks the mapped one, else the first",
    function()
        -- Hide every finished column from the listing but still accept it as a filter
        local cards = sample()
        cards[2].column = "Archive"
        local backend = fake(cards, nil, { support.COLUMN_NAME.DONE, "Archive" })
        testing.eq(
            cmd_board.run("ls", {}, backend).output,
            "11111111  Ready  1 Pomodoro  docs  Write docs"
        )
        testing.eq(cmd_board.run("ls", { "--column", "archive" }, backend).message, nil)

        -- Discard into the first finished column
        cmd_board.run("discard", { "11111111-a" }, backend)
        testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })

        -- Discard into the mapped finished column ahead of the first one
        backend = fake(sample(), nil, { "Archive", support.COLUMN_NAME.DONE })
        backend.column_map = { done = support.COLUMN_NAME.DONE }
        cmd_board.run("discard", { "11111111-a" }, backend)
        testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })

        -- Fall back to the first finished column when none is mapped
        backend = fake(sample(), nil, { "Archive", support.COLUMN_NAME.DONE })
        cmd_board.run("discard", { "11111111-a" }, backend)
        testing.eq(backend.calls[#backend.calls], { "move", ID_A, "Archive" })
    end
)

testing.test("resolve takes a unique prefix of at least 8 characters", function()
    local cards = sample()
    testing.eq(board.resolve(cards, "11111111-a").id, ID_A)
    testing.eq(board.resolve(cards, ID_B).id, ID_B)
    testing.eq(board.resolve(cards, "CCCCCCCC").id, ID_C)
end)

testing.test("is_card_prefix wants 8 or more hex digits and hyphens", function()
    testing.ok(board.is_card_prefix("11111111"))
    testing.ok(board.is_card_prefix("11111111-a"))
    testing.ok(board.is_card_prefix("CCCCCCCC"))
    testing.ok(not board.is_card_prefix("1111111"))
    testing.ok(not board.is_card_prefix("zzzzzzzz"))
    testing.ok(not board.is_card_prefix("1111 1111"))
    testing.ok(not board.is_card_prefix(""))
end)

testing.test("resolve refuses a short, unknown or ambiguous prefix", function()
    -- Refuse a prefix shorter than eight characters
    local cards = sample()
    local card, message = board.resolve(cards, "1111111")
    testing.eq(card, nil)
    testing.ok(message:find("at least 8", 1, true), message)

    -- Refuse a prefix that several cards share
    card, message = board.resolve(cards, "11111111")
    testing.eq(card, nil)
    testing.eq(message, "More than one card starts with 11111111. Give more characters.")

    -- Refuse a prefix no card starts with
    card, message = board.resolve(cards, "deadbeef")
    testing.eq(card, nil)
    testing.eq(message, "No card starts with deadbeef.")

    -- Refuse a prefix with characters that are not hex
    card, message = board.resolve(cards, "zzzzzzzz")
    testing.eq(card, nil)
    testing.ok(message:find("hex", 1, true), message)
end)

testing.test("ls hides Done and aligns the columns", function()
    local result = cmd_board.run("ls", {}, fake(sample()))
    testing.eq(
        result.output,
        table.concat({
            "11111111  Ready    1 Pomodoro  docs  Write docs",
            "11111111  Backlog  unsized     -     Fix lint",
        }, "\n")
    )
end)

testing.test("ls filters by column and label", function()
    -- List the cards of one column
    local result = cmd_board.run("ls", { "--column", support.Column.DONE }, fake(sample()))
    testing.eq(result.output, "cccccccc  Done  unsized  -  Old thing")

    -- List the cards that carry a label
    result = cmd_board.run("ls", { "--label", "docs" }, fake(sample()))
    testing.eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs")

    -- Say so when no card carries the label
    result = cmd_board.run("ls", { "--label", "none" }, fake(sample()))
    testing.eq(result.output, "No cards.")
end)

local function coloured(cards, args)
    local screen = ui.context({ color = true, interactive = true, width = 100 })
    return cmd_board.run("ls", args or {}, fake(cards), nil, screen)
end

local function strip(output)
    return (output:gsub("\27%[[%d;]*m", ""))
end

local function split(output)
    local lines, at = {}, 1
    while at <= #output + 1 do
        local stop = output:find("\n", at, true) or #output + 1
        lines[#lines + 1] = output:sub(at, stop - 1)
        at = stop + 1
    end
    return lines
end

local function progress_sample()
    local cards = sample()
    cards[1].color = "yellow"
    cards[1].outcomes = { { done = true }, { done = false }, { done = true }, { done = false } }
    cards[2].column = support.COLUMN_NAME.BLOCKED
    cards[2].claimant = nil
    return cards
end

testing.test("ls on a colour terminal draws the summary, legend, dots and meter", function()
    -- Render the board on a colour terminal
    local result = coloured(progress_sample())
    testing.ok(result.page, "output goes through the pager")

    -- Read the summary, the legend and each row without the colour codes
    local lines = split(strip(result.output))
    testing.eq(lines[1], "2 cards · 1 ready · 1 blocked")
    testing.eq(lines[2], "size  ● 1  ●● 2  ●●● 3  ●●●● >3  ○○○ unsized")
    testing.eq(lines[3], "")
    testing.ok(lines[4]:find("^ID +COLUMN +SIZE +LABELS +DONE +NAME$"), lines[4])
    testing.ok(
        lines[5]:find("^11111111  Ready +● +docs +▰▰▱▱ 2/4 +Write docs$"),
        lines[5]
    )
    testing.ok(lines[6]:find("^11111111  Blocked +○○○ +%- +%- +Fix lint$"), lines[6])

    -- Paint the card colour into the output
    testing.ok(result.output:find("\27[33m", 1, true), "yellow is painted")
end)

testing.test("ls on a colour terminal paints no empty colour code in the meter", function()
    -- Give one card no finished outcome and the other all of them
    local empty_code = "\27%[[%d;]*m\27%[0m"
    local cards = progress_sample()
    cards[1].outcomes = { { done = false }, { done = false } }
    cards[2].outcomes = { { done = true }, { done = true } }

    -- Render the board and look for an empty colour code
    local result = coloured(cards)
    testing.eq(result.output:find(empty_code), nil, result.output)

    -- Draw the empty and the full meter, painting only the full one
    testing.ok(strip(result.output):find("▱▱▱▱ 0/2", 1, true), result.output)
    testing.ok(strip(result.output):find("▰▰▰▰ 2/2", 1, true), result.output)
    testing.ok(result.output:find("\27[32m▰▰▰▰\27[0m", 1, true), result.output)
end)

testing.test("ls shows the held by column only when a listed card is claimed", function()
    -- Claim one of the listed cards
    local cards = progress_sample()
    cards[1].claimant = "dev@host:1"

    -- Render the board on a colour terminal
    local result = coloured(cards)

    -- Show the held by column with the claimant
    testing.ok(strip(result.output):find("HELD BY", 1, true), result.output)
    testing.ok(strip(result.output):find("dev@host:1", 1, true), result.output)
end)

testing.test("ls --group lists the cards under a heading and count per column", function()
    -- Render the board grouped by column
    local result = coloured(progress_sample(), { "--group" })
    local lines = split(strip(result.output))

    -- Give each column a heading with its card count
    testing.eq(lines[3], "")
    testing.eq(lines[4], "Ready  1 card")
    testing.ok(lines[5]:find("^  11111111 +● +docs +▰▰▱▱ 2/4 +Write docs$"), lines[5])
    testing.eq(lines[6], "")
    testing.eq(lines[7], "Blocked  1 card")

    -- Note the left-out Done column unless it is the one asked for
    testing.eq(lines[#lines], "Done is left out unless --column done")
    local filtered =
        strip(coloured(progress_sample(), { "--group", "--column", support.Column.BLOCKED }).output)
    testing.ok(filtered:find("Done is left out unless --column done", 1, true), filtered)
    testing.eq(
        coloured(sample(), { "--group", "--column", support.Column.DONE }).output:find(
            "left out",
            1,
            true
        ),
        nil
    )
end)

testing.test("ls filters by column, label and size in both layouts", function()
    for _, group in ipairs({ {}, { "--group" } }) do
        local function run(...)
            local args = { ... }
            for _, word in ipairs(group) do
                args[#args + 1] = word
            end
            return strip(coloured(progress_sample(), args).output)
        end
        testing.ok(run("--column", support.Column.BLOCKED):find("Fix lint", 1, true))
        testing.eq(run("--column", support.Column.BLOCKED):find("Write docs", 1, true), nil)
        testing.ok(run("--label", "docs"):find("Write docs", 1, true))
        testing.eq(run("--label", "docs"):find("Fix lint", 1, true), nil)
        testing.ok(run("--size", "1"):find("Write docs", 1, true))
        testing.eq(run("--size", "1"):find("Fix lint", 1, true), nil)
        testing.eq(coloured(progress_sample(), { "--label", "none" }).output, "No cards.")
    end
end)

testing.test("ls without colour is the plain lines, --group included", function()
    local plain = ui.context({ color = false, interactive = false, width = 100 })
    local expected = table.concat({
        "11111111  Ready    1 Pomodoro  docs  Write docs",
        "11111111  Backlog  unsized     -     Fix lint",
    }, "\n")
    for _, args in ipairs({ {}, { "--group" } }) do
        local result = cmd_board.run("ls", args, fake(sample()), nil, plain)
        testing.eq(result.output, expected)
        testing.eq(result.page, nil)
    end
end)

testing.test("ls refuses an unknown column and an unknown flag with a usage error", function()
    -- Refuse a column the board does not have
    local result = cmd_board.run("ls", { "--column", "doing" }, fake(sample()))
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown column doing", 1, true), result.message)

    -- Refuse a flag the command does not know
    result = cmd_board.run("ls", { "--bogus" }, fake(sample()))
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown flag --bogus.", 1, true), result.message)

    -- Refuse a column flag with no value
    result = cmd_board.run("ls", { "--column" }, fake(sample()))
    testing.eq(result.code, 2)
end)

testing.test("add defaults to Backlog and joins the words of the name", function()
    -- Add a card with a multi-word name and no column
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "A",
        "new",
        "card",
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
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(
        backend.calls[1],
        { "add", "A new card", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" }
    )

    -- Add a card to a named column with a ready-made description
    result = cmd_board.run("add", {
        "X",
        "--column",
        support.Column.READY,
        "--description",
        V2,
        "--done-when",
        "a " .. board.JUDGEMENT,
        "--done-when",
        "b " .. board.JUDGEMENT,
        "--done-when",
        "c " .. board.JUDGEMENT,
        "--size",
        "2",
        "--checks",
        "dev test",
    }, backend)
    testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.READY, V2, "green" })

    -- Refuse an add that names nothing
    testing.eq(cmd_board.run("add", {}, backend).code, 2)
end)

testing.test("add warns that a needs:human card has no question and names dev board ask", function()
    -- Add an Icebox card that carries the label
    local result = cmd_board.run("add", {
        "Idea",
        "--column",
        support.Column.ICEBOX,
        "--size",
        "UNSIZED",
        "--description",
        "loose",
        "--label",
        "needs:human",
    }, fake(sample()))

    -- Expect one warning that points to dev board ask
    testing.eq(result.code, nil)
    testing.eq(#result.warnings, 1)
    testing.ok(result.warnings[1]:find("needs:human", 1, true), result.warnings[1])
    testing.ok(result.warnings[1]:find("dev board ask", 1, true), result.warnings[1])

    -- Leave a card with no such label unwarned
    result = cmd_board.run("add", {
        "Plain",
        "--column",
        support.Column.ICEBOX,
        "--size",
        "UNSIZED",
        "--description",
        "loose",
    }, fake(sample()))
    testing.eq(#result.warnings, 0)
end)

testing.test("add --checks refuses the rows checks refuses and writes nothing", function()
    for _, row in ipairs({ "rg 'a' f", "rg a.*b f", "dev.--remote.lint" }) do
        local backend = fake(sample())
        local result = cmd_board.run(
            "add",
            { "X", "--problem", "x", "--checks", "dev test", "--checks", row },
            backend
        )
        testing.eq(result.code, 2)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add refuses a name word that reads as a checks row", function()
    for _, row in ipairs({ "rg -n X FILE", "dev --remote lint", "! rg -n X FILE" }) do
        local backend = fake(sample())
        local result = cmd_board.run("add", {
            "X",
            "--problem",
            "x",
            "--checks",
            "dev --remote test -- tests/lua/board_test.lua",
            row,
        }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--checks", 1, true), result.message)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add accepts a title that opens with dev board", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "dev board ls shows a stray column",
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
    }, backend)
    testing.ok(result.output:find("^added "), result.output)
    testing.eq(backend.calls[1][2], "dev board ls shows a stray column")
end)

testing.test("add --board files on the named board and leaves this one alone", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = cmd_board.run("add", {
        "Far",
        "--board",
        "ci",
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
    }, backend)

    -- Look the sibling up and leave this board alone
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(#backend.calls, 1)
    testing.eq(sibling.calls[1], { "add", "Far", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
end)

testing.test("add --board reports a target with no Backlog column and files nothing", function()
    -- Give the board a sibling that has no Backlog column
    local backend = fake(sample())
    local sibling = fake(sample())
    function sibling:add(name)
        sibling.calls[#sibling.calls + 1] = { "refused", name }
        return nil, "the board has no Backlog column"
    end
    backend.sibling = sibling

    -- Add a card to the sibling by naming it
    local result = cmd_board.run("add", {
        "Far",
        "--board",
        "ci",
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
    }, backend)

    -- Report the refusal and file nothing
    testing.eq(result.code, 1)
    testing.ok(result.message:find("The board has no Backlog column", 1, true), result.message)
    testing.eq(sibling.calls, { { "refused", "Far" } })
    testing.eq(#backend.calls, 1)
end)

testing.test("add --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", { "Far", "--board", "nope", "--size", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    local sibling = fake(sample())
    function sibling:find()
        return false
    end
    backend.sibling = sibling
    result = cmd_board.run("add", { "Far", "--board", "ci", "--size", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named ci", 1, true), result.message)
    testing.eq(#sibling.calls, 0)
end)

testing.test("add --blocked-by links the new card to each blocker", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-b",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    testing.eq(#backend.calls, 3)
end)

testing.test("add --from links the new card as related to the card it came from", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "11111111-a",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.calls[2], { "link", ID_C, "related", ID_A })
    testing.eq(#backend.calls, 2)
end)

testing.test("add --from refuses an unknown card before it adds", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "deadbeef",
    }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("add --blocked-by refuses an unknown blocker before it adds", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "deadbeef",
    }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("add --board with --blocked-by looks the blocker up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that is blocked by one of the sibling's cards
    cmd_board.run("add", {
        "X",
        "--board",
        "ci",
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
        "--blocked-by",
        "11111111-a",
    }, backend)

    -- Link on the sibling and leave this board alone
    testing.eq(sibling.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(#backend.calls, 1)
end)

testing.test("add names the card when its blocked-by link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
    }, backend)
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cccccccc was added to Backlog but its blocked_by link", 1, true),
        result.message
    )
    testing.ok(result.unqueued)
end)

testing.test("add reports the links made before a failing blocked-by", function()
    -- Refuse the link to the second blocker after recording the first
    local backend = fake(sample())
    local link = backend.link
    function backend:link(id, kind, other)
        link(self, id, kind, other)
        if other == ID_B then
            return nil, "pomb refused"
        end
        return true
    end

    -- Add a card with two blockers
    local result = cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-b",
    }, backend)

    -- Report how many links were made before the refusal
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "cccccccc was added to Backlog but its blocked_by link to 11111111 was not. "
            .. "1 of 2 links were made before it. Reason: pomb refused."
    )

    -- Record both link attempts and no more
    testing.eq(backend.calls[2], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_B })
    testing.eq(#backend.calls, 3)
end)

testing.test("add names the card when its from link fails", function()
    local backend = fake(sample())
    function backend:link()
        return nil, "pomb refused"
    end
    local result = cmd_board.run("add", {
        "X",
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
        "--from",
        "11111111-a",
    }, backend)
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("cccccccc was added to Backlog but its related link", 1, true),
        result.message
    )
    testing.ok(result.unqueued)
end)

testing.test("add --board with --from looks the card up on the named board", function()
    -- Give the board a sibling to file on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Add a card to the sibling that came from one of the sibling's cards
    cmd_board.run("add", {
        "X",
        "--board",
        "ci",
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
        "--from",
        "11111111-a",
    }, backend)

    -- Link on the sibling and leave this board alone
    testing.eq(sibling.calls[2], { "link", ID_C, "related", ID_A })
    testing.eq(#backend.calls, 1)
end)

testing.test("add --blocked-by drops a repeated blocker and reaches BOARD:CARD", function()
    -- Give the board a sibling that holds a far card
    local backend = fake(sample())
    local far = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    local far_card = {
        id = far,
        name = "Far",
        column = support.COLUMN_NAME.READY,
        labels = {},
        checks = {},
    }
    backend.sibling = {
        cards = function()
            return { far_card }
        end,
        card = function()
            return far_card
        end,
    }

    -- Add a card blocked by a repeated local card and a card on the sibling
    cmd_board.run("add", {
        "X",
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
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "11111111-a",
        "--blocked-by",
        "ci:dddddddd",
    }, backend)

    -- Link each distinct blocker once
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })
    testing.eq(backend.calls[3], { "link", ID_C, "blocked_by", ID_A })
    testing.eq(backend.calls[4], { "link", ID_C, "blocked_by", far })
    testing.eq(#backend.calls, 4)
end)

testing.test("add --change prefixes each line with a dash", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "first",
        "--change",
        "second",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(backend.calls[#backend.calls], {
        "add",
        "X",
        support.COLUMN_NAME.BACKLOG,
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "- first",
            "- second",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n"),
        "yellow",
    })
end)

testing.test("add --change keeps a line that already starts with a dash", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "- first",
        "--change",
        "second",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(backend.calls[#backend.calls], {
        "add",
        "X",
        support.COLUMN_NAME.BACKLOG,
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "- first",
            "- second",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n"),
        "yellow",
    })
end)

testing.test("add --size passes the colour its size word names", function()
    -- Add a card at each size word and read the colour it passes
    local backend = fake(sample())
    for word, color in pairs({ ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }) do
        cmd_board.run("add", {
            "X",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            word,
            "--done-when",
            "a",
        }, backend)
        testing.eq(
            backend.calls[#backend.calls],
            { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, color }
        )
    end

    -- Refuse an unsized card outside Icebox and add nothing
    local calls = #backend.calls
    local refused = cmd_board.run(
        "add",
        { "X", "--problem", "x", "--size", "UNSIZED", "--done-when", "a" },
        backend
    )
    testing.eq(refused.code, 2)
    testing.ok(refused.message:find("a size", 1, true), refused.message)
    testing.eq(#backend.calls, calls)

    -- Allow an unsized card in Icebox
    cmd_board.run(
        "add",
        { "X", "--column", support.Column.ICEBOX, "--size", "UNSIZED", "--description", "loose" },
        backend
    )
    testing.eq(
        backend.calls[#backend.calls],
        { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", "white" }
    )

    -- Refuse an unknown size and a size flag with no value
    local result = cmd_board.run("add", { "X", "--size", "4" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown size 4", 1, true), result.message)
    testing.eq(cmd_board.run("add", { "X", "--size" }, backend).code, 2)
end)

testing.test("size sets the colour of each size word and resolves the card by prefix", function()
    local backend = fake(sample())
    local want = { ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red" }
    for word, color in pairs(want) do
        local result = cmd_board.run("size", { "cccccccc", word }, backend)
        testing.eq(result.output, "sized cccccccc " .. word)
        testing.eq(backend.calls[#backend.calls], { "set_size", ID_C, color, nil })
    end
end)

testing.test("size unsized is refused outside Icebox and works inside it", function()
    local backend = fake(sample())
    local result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("keeps a size", 1, true), result.message)
    testing.eq(#backend.calls, 0)
    local cards = sample()
    cards[3].column = support.COLUMN_NAME.ICEBOX
    backend = fake(cards)
    result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
    testing.eq(result.output, "sized cccccccc unsized")
    testing.eq(backend.calls[#backend.calls], { "set_size", ID_C, "white", nil })
end)

testing.test("size refuses a bad size, a missing argument and an unknown card", function()
    -- Refuse a size outside the list
    local backend = fake(sample())
    local result = cmd_board.run("size", { "cccccccc", "4" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("The sizes are 1, 2, 3, 3+, unsized", 1, true), result.message)

    -- Refuse a missing or surplus argument
    testing.eq(cmd_board.run("size", { "cccccccc" }, backend).code, 2)
    testing.eq(cmd_board.run("size", { "cccccccc", "2", "3" }, backend).code, 2)

    -- Refuse an unknown card and call nothing
    result = cmd_board.run("size", { "deadbeef", "2" }, backend)
    testing.eq(result.code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("ls --size keeps the cards of one colour and counts no colour as unsized", function()
    -- Give each card a size colour
    local cards = sample()
    cards[1].color = "yellow"
    cards[2].color = "white"
    cards[3].color = "blue"

    -- Keep the cards of one size
    local result = cmd_board.run("ls", { "--size", "1" }, fake(cards))
    testing.eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs")

    -- Count a white card and a card with no colour as unsized
    result = cmd_board.run("ls", { "--size", "unsized" }, fake(cards))
    testing.eq(result.output, "11111111  Backlog  unsized  -  Fix lint")
    cards[2].color = nil
    result = cmd_board.run("ls", { "--size", "unsized" }, fake(cards))
    testing.eq(result.output, "11111111  Backlog  unsized  -  Fix lint")

    -- Combine the size with a column
    result = cmd_board.run("ls", { "--size", "3", "--column", support.Column.DONE }, fake(cards))
    testing.eq(result.output, "cccccccc  Done  unsized  -  Old thing")

    -- Say so when no card has the size
    result = cmd_board.run("ls", { "--size", "2" }, fake(cards))
    testing.eq(result.output, "No cards.")
    testing.eq(cmd_board.run("ls", { "--size", "9" }, fake(cards)).code, 2)
end)

testing.test("add --label may repeat and drops a duplicate", function()
    local backend = fake(sample())
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
        "--label",
        "a",
        "--label",
        "needs:lead",
        "--label",
        "a",
    }, backend)
    testing.eq(
        backend.calls[1],
        { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", { "a", "needs:lead" } }
    )
    cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "2",
        "--done-when",
        "a",
    }, backend)
    testing.eq(
        backend.calls[2],
        { "add", "X", support.COLUMN_NAME.BACKLOG, COMPOSED, "green", nil }
    )
end)

testing.test("label adds and removes labels and sends the whole list", function()
    -- Add two labels and send the whole list
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "+needs:lead", "+x" }, backend)
    testing.eq(result.output, "labelled 11111111 docs,needs:lead,x")
    testing.eq(backend.calls[1], { "set_labels", ID_A, { "docs", "needs:lead", "x" }, nil })

    -- Remove the last label and send an empty list
    result = cmd_board.run("label", { "11111111-a", "--remove", "docs" }, backend)
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[2], { "set_labels", ID_A, {}, nil })

    -- Make no call when the labels end up unchanged
    result = cmd_board.run("label", { "11111111-a", "new", "--remove", "new", "+docs" }, backend)
    testing.eq(result.output, "labelled 11111111 docs")
    testing.eq(#backend.calls, 2)

    -- Mix bare words, additions and removals
    result = cmd_board.run(
        "label",
        { "11111111-a", "x", "--remove", "docs", "--remove", "x", "y" },
        backend
    )
    testing.eq(result.output, "labelled 11111111 y")
    testing.eq(backend.calls[3], { "set_labels", ID_A, { "y" }, nil })
end)

testing.test("label applies every addition before every --remove", function()
    -- Remove a label before and after additions that name it again
    local backend = fake(sample())
    local words = { "11111111-a", "--remove", "docs", "+new", "--remove", "new", "+docs" }
    local result = cmd_board.run("label", words, backend)

    -- Expect the additions to go first, so both removals take their labels out
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[1], { "set_labels", ID_A, {}, nil })
end)

testing.test("label replays a queued removal given with --remove", function()
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "--remove", "docs" }, backend)
    testing.eq(result.output, "labelled 11111111 -")
    testing.eq(backend.calls[1], { "set_labels", ID_A, {}, nil })
end)

testing.test("adding a label the card has or removing one it lacks sends nothing", function()
    -- Add a label the card already has
    local backend = fake(sample())
    testing.eq(
        cmd_board.run("label", { "11111111-a", "+docs" }, backend).output,
        "labelled 11111111 docs"
    )

    -- Remove a label the card lacks
    testing.eq(
        cmd_board.run("label", { "11111111-a", "--remove", "nope" }, backend).output,
        "labelled 11111111 docs"
    )

    -- Send nothing for either
    testing.eq(#backend.calls, 0)
end)

testing.test("label refuses a bad label, a bad --remove value and a missing card", function()
    -- Refuse a malformed label word
    local backend = fake(sample())
    for _, word in ipairs({ "+two words", "+--x", "+", "-", "+a\tb", "two words" }) do
        testing.eq(cmd_board.run("label", { "11111111-a", word }, backend).code, 2)
    end

    -- Refuse a missing or malformed --remove value
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove" }, backend).code, 2)
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove", "a b" }, backend).code, 2)
    testing.eq(cmd_board.run("label", { "11111111-a", "--remove", "-a" }, backend).code, 2)

    -- Refuse a call that names no label and a malformed add --label
    testing.eq(cmd_board.run("label", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("add", { "X", "--label", "a b" }, backend).code, 2)
    testing.eq(cmd_board.run("add", { "X", "--label", "-a" }, backend).code, 2)

    -- Refuse an unknown card
    testing.eq(cmd_board.run("label", { "deadbeef", "+x" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("edit sends the whole new description and prints one line", function()
    -- Write a whole new description
    local backend = fake(sample())
    local text = table.concat({
        "## Problem",
        "new plan",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
    }, "\n")

    -- Edit the card with it
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)

    -- Print one line and send the text whole
    testing.eq(result.output, "edited 11111111")
    testing.eq(backend.calls[1], { "set_description", ID_A, text, nil })
end)

testing.test("edit --board changes the description on the named board", function()
    -- Give the board a sibling and write a whole new description
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling
    local text = table.concat({
        "## Problem",
        "new plan",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
    }, "\n")

    -- Edit the sibling's card with it
    local result = cmd_board.run("edit", { "11111111-a", "--board", "ci", text }, backend)

    -- Write on the sibling and leave this board alone
    testing.eq(result.output, "edited 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls], { "set_description", ID_A, text, nil })
end)

testing.test("note BOARD:ID writes the note on the named board's card", function()
    -- Give the board a sibling to write on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Note a card by its board-qualified id
    local result = cmd_board.run("note", { "ci:11111111-a", "Seen" }, backend)

    -- Write the note on the sibling and leave this board alone
    testing.eq(result.output, "noted 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls][1], "note")
    testing.eq(sibling.calls[#sibling.calls][2], ID_A)
end)

testing.test("show BOARD:ID prints the named board's card", function()
    -- Give the board a sibling to read from
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Show a card by its board-qualified id
    local result = cmd_board.run("show", { "ci:11111111-a" }, backend)

    -- Print the sibling's card and leave this board alone
    testing.ok(result.output:find("11111111", 1, true), result.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("notes BOARD:ID lists the named board's card notes", function()
    -- Give the board a sibling to read from
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- List the notes of a card by its board-qualified id
    local result = cmd_board.run("notes", { "ci:11111111-a" }, backend)

    -- Succeed and leave this board alone
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("outcome refuses a card on another board and names the board", function()
    local backend = fake(sample())
    local result = cmd_board.run("outcome", { "ci:11111111-a", "--tick", "1" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("the board ci", 1, true), result.message)
    testing.eq(backend.calls, {})
end)

testing.test("edit --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("edit", { "11111111-a", "--board", "nope", "text" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    result = cmd_board.run("edit", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 1)
end)

testing.test("edit refuses a text that holds a rendered block", function()
    -- Write a text that holds a rendered block
    local backend = fake(sample())
    local text = table.concat({
        "## Problem",
        "words",
        "",
        "done when:",
        "- [ ] one (check: x)",
        "",
    }, "\n")

    -- Refuse the edit
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)
    testing.eq(result.code, 1)

    -- Name the commands that own the block and write nothing
    testing.ok(result.message:find("`dev board outcome`", 1, true), result.message)
    testing.ok(result.message:find("`dev board checks`", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("rendered_blocks finds a whole block line and ignores prose", function()
    testing.eq(board.rendered_blocks(table.concat({ "a", "checks:", "- x" }, "\n")), "checks:")
    testing.eq(board.rendered_blocks("see the checks: row and done when: it ends"), nil)
    testing.eq(board.rendered_blocks(nil), nil)
end)

testing.test("edit outside Icebox refuses a text that drops a v3 section", function()
    -- Refuse a text that drops sections outside Icebox
    local backend = fake(sample())
    local text = table.concat({ "## Problem", "new plan" }, "\n")
    local result = cmd_board.run("edit", { "11111111-a", text }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("## Change, ## Out of scope", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Move the card into Icebox
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.ICEBOX
    backend = fake(cards)

    -- Accept the loose text there
    testing.eq(cmd_board.run("edit", { "11111111-a", "loose" }, backend).code, nil)
    testing.eq(#backend.calls, 1)
end)

testing.test("rename sends the new title and prints renamed", function()
    -- Rename a card with a multi-word title
    local backend = fake(sample())
    local result = cmd_board.run("rename", { "11111111-a", "Better", "title" }, backend)
    testing.eq(result.output, "renamed 11111111")
    testing.eq(backend.calls[1], { "set_name", ID_A, "Better title", nil })

    -- Refuse a missing, blank, flagged or quoted title
    testing.eq(cmd_board.run("rename", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", "  " }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", "x", "--force" }, backend).code, 2)
    testing.eq(cmd_board.run("rename", { "11111111-a", 'say "hi"' }, backend).code, 2)

    -- Refuse an unknown card and send nothing more
    testing.eq(cmd_board.run("rename", { "deadbeef", "x" }, backend).code, 2)
    testing.eq(#backend.calls, 1)
end)

testing.test("rename of a missing card is a usage error", function()
    local backend = fake(sample())
    local result = cmd_board.run("rename", { "deadbeef", "x" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("rename of a card on an unreadable board still fails with exit 1", function()
    -- Make the board unreadable
    local backend = fake(sample())
    backend.cards = function()
        return nil, "Board unavailable"
    end

    -- Rename a card on it
    local result = cmd_board.run("rename", { "11111111-a", "x" }, backend)

    -- Fail with exit 1 and name the problem
    testing.eq(result.code, 1)
    testing.eq(result.message, "Board unavailable.")
end)

testing.test("discard posts the reason, labels the card and moves it to Done", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Not needed" }, backend)
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls[1], { "note", ID_A, "Not needed", { kind = "decision" } })
    testing.eq(backend.calls[2][1], "set_labels")
    testing.ok(table.concat(backend.calls[2][3], ","):find("discarded", 1, true) ~= nil)
    testing.eq(backend.calls[3], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(#backend.calls, 3)
end)

testing.test("discard without a reason only labels and moves, and refuses a blank one", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a" }, backend)
    testing.eq(result.output, "discarded 11111111")
    testing.eq(#backend.calls, 2)
    testing.eq(backend.calls[2], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(cmd_board.run("discard", { "11111111-a", "--reason", " " }, backend).code, 2)
    testing.eq(cmd_board.run("discard", {}, backend).code, 2)
    testing.eq(cmd_board.run("discard", { "deadbeef" }, backend).code, 1)
    testing.eq(#backend.calls, 2)
end)

testing.test("discard refuses a needs:human card before anything is written", function()
    -- Hand a card to the human
    local cards = sample()
    cards[1].labels = { "needs:human" }
    local backend = fake(cards)

    -- Try to discard it
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Dropped" }, backend)

    -- Refuse and write nothing
    testing.eq(result.code, 1)
    testing.ok(result.message:find("needs:human", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("discard --board discards the card on the named board", function()
    -- Give the board a sibling to discard on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Discard a card on it with a reason
    local result = cmd_board.run(
        "discard",
        { "11111111-a", "--board", "ci", "--reason", "Duplicate" },
        backend
    )

    -- Write the note, the label and the move on the sibling, in that order
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[#sibling.calls - 1][1], "set_labels")
    testing.eq(
        sibling.calls[#sibling.calls - 2],
        { "note", ID_A, "Duplicate", { kind = "decision" } }
    )
    testing.eq(sibling.calls[#sibling.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("discard --board queues no step a failed write leaves", function()
    -- Give the board a sibling whose label write fails
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling
    function sibling:set_labels()
        return false, "boom"
    end

    -- Discard a card on it
    local result = cmd_board.run("discard", { "11111111-a", "--board", "ci" }, backend)

    -- Fail without queueing the steps the write left undone
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(result.queue, nil)
    testing.eq(backend.calls, { { "other_board", "ci" } })
end)

testing.test("discard --board refuses a board that is not there", function()
    local backend = fake(sample())
    local result = cmd_board.run("discard", { "11111111-a", "--board", "nope" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)
    result = cmd_board.run("discard", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 1)
end)

testing.test("show and move take a board-qualified card id", function()
    -- Give the board a sibling whose card has a ticked outcome
    local backend = fake(sample())
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = true } }
    local sibling = fake(cards)
    backend.sibling = sibling

    -- Show the sibling's card by its board-qualified id
    local shown = cmd_board.run("show", { "ci:11111111-a" }, backend)
    testing.eq(shown.code, nil)
    testing.ok(shown.output:find("11111111", 1, true), shown.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })

    -- Move the sibling's card the same way
    local moved = cmd_board.run("move", { "ci:11111111-a", support.Column.DONE }, backend)
    testing.eq(moved.output, "moved 11111111 to Done")
    testing.eq(sibling.calls[#sibling.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
    testing.eq(#backend.calls, 2)
end)

testing.test(
    "show and move refuse a board-qualified card id for a board that is not there",
    function()
        local backend = fake(sample())
        for _, subcommand in ipairs({ "show", "move" }) do
            local words = { "nope:11111111-a" }
            if subcommand == "move" then
                words[2] = support.COLUMN_NAME.BACKLOG
            end
            local result = cmd_board.run(subcommand, words, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no board named nope", 1, true), result.message)
        end
    end
)

testing.test("move to Done refuses a card with unticked outcomes and names them", function()
    -- Leave two of a card's three outcomes unticked
    local cards = sample()
    cards[1].outcomes = {
        { id = "s1", name = "A works", done = true },
        { id = "s2", name = "B works", done = false },
        { id = "s3", name = "C works", done = false },
    }
    local backend = fake(cards)

    -- Try to move it to Done
    local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)

    -- Refuse, name the unticked outcomes and write nothing
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to Done. 2 of 3 outcomes are unticked (2. B works, 3. C works). "
            .. "The reviewer ticks them with `dev board outcome CARD --tick N --as NAME`, "
            .. "or `dev board discard CARD` drops it."
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Done takes a planned card whose outcomes are all ticked", function()
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = true } }
    local backend = fake(cards)
    testing.eq(
        cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend).output,
        "moved 11111111 to Done"
    )
    testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("move refuses a card with an open blocker and names it", function()
    -- Block a card on an open card
    local backend = fake(sample())
    backend.blockers = { [ID_A] = "bbbbbbbb" }

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "11111111-a", support.Column.PROGRESS }, backend)

    -- Refuse, name the blocker and write nothing
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move refuses an unsized card into every column but Icebox", function()
    for _, column in ipairs({
        support.Column.BACKLOG,
        support.Column.READY,
        support.Column.PROGRESS,
        support.Column.REVIEW,
        support.Column.BLOCKED,
        support.Column.DONE,
    }) do
        local backend = fake(sample())
        local result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("size", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
    end
    local backend = fake(sample())
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
    testing.eq(backend.calls, { { "move", ID_C, support.COLUMN_NAME.ICEBOX } })
end)

testing.test("an unsized umbrella refusal names the size and not outcomes", function()
    -- Make an unsized epic with open children
    local card = planned()
    card.color = nil
    card.size = "unsized"
    card.epic = { done = 0, total = 2 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)

    -- Refuse for the size alone
    testing.eq(result.code, 1)
    testing.ok(result.message:find("It lacks a size.", 1, true), result.message)
    testing.ok(not result.message:find("outcomes", 1, true), result.message)

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an unsized card with no children still names size and outcomes", function()
    -- Make an unsized card with no children
    local card = planned()
    card.color = nil
    card.size = "unsized"
    local backend = fake({ card })

    -- Try to move it into Progress
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)

    -- Refuse for the size and the outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("It lacks a size, Done when outcomes.", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move refuses a sized card that lacks a section or outcomes outside Icebox", function()
    for _, column in ipairs({
        support.Column.BACKLOG,
        support.Column.PROGRESS,
        support.Column.REVIEW,
        support.Column.BLOCKED,
        support.Column.DONE,
    }) do
        local card = planned()
        card.description = "loose idea"
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("## Change", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
        card = planned()
        card.description = V2
        backend = fake({ card })
        result = cmd_board.run("move", { "cccccccc", column }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("Done when outcomes", 1, true), result.message)
        testing.eq(#backend.calls, 0, column)
    end
end)

testing.test("an epic moves to Done once every child is Done and its outcome is ticked", function()
    -- Make an epic whose children are all Done and whose outcome is ticked
    local card = planned()
    card.epic = { done = 3, total = 3 }
    card.outcomes = { { id = "s1", name = "a", done = true } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

testing.test("an epic with open children is refused a move into Done", function()
    -- Make an epic with open children and a WIP-limited Review column
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 1, total = 3 }
    card.outcomes = { { id = "s1", name = "a", done = true } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }
    backend.limited = { support.COLUMN_NAME.REVIEW }

    -- Refuse a move into Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Done, a done column. 2 of 3 children are open."
    )

    -- Refuse a move into the WIP-limited column
    result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Review, a WIP-limited column. "
            .. "2 of 3 children are open."
    )

    -- Send no refused move and allow a move into Backlog
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)
end)

testing.test("an epic with every child Done closes without outcomes", function()
    -- Make an epic whose children are all Done and that has no outcomes
    local card = planned()
    card.epic = { done = 3, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Send the move
    testing.eq(result.output, "moved cccccccc to Done")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

testing.test("an epic with no outcomes and an open child is refused", function()
    -- Make an epic with an open child and no outcomes
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 1, total = 3 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Refuse a move into Done for the open children
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("2 of 3 children are open", 1, true), result.message)

    -- Refuse it again once an outcome is ticked
    card.outcomes = { { id = "s1", name = "a", done = true } }
    result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Done, a done column. 2 of 3 children are open."
    )

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

testing.test("an epic with no children needs outcomes to close", function()
    -- Make an epic with no children and no outcomes
    local card = planned()
    card.column = support.COLUMN_NAME.READY
    card.epic = { done = 0, total = 0 }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Try to move it to Done
    local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

    -- Refuse for the missing outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("Done when outcomes", 1, true), result.message)

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end
end)

do
    local function four_outcomes(done)
        return {
            { id = "s1", name = "a", done = done },
            { id = "s2", name = "b", done = done },
            { id = "s3", name = "c", done = done },
            { id = "s4", name = "d", done = done },
        }
    end

    testing.test("an epic with every child Done and four ticked outcomes closes", function()
        -- Make an epic whose children are all Done and whose four outcomes are ticked
        local card = planned()
        card.epic = { done = 3, total = 3 }
        card.outcomes = four_outcomes(true)
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Move it to Done
        local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

        -- Send the move
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("an epic with every child Done and four unticked outcomes closes", function()
        -- Make an epic whose children are all Done and whose four outcomes are unticked
        local card = planned()
        card.epic = { done = 3, total = 3 }
        card.outcomes = four_outcomes(false)
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Move it to Done
        local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

        -- Send the move
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("an epic with four outcomes hears about the children first", function()
        -- Make an epic with open children and four ticked outcomes
        local card = planned()
        card.epic = { done = 1, total = 3 }
        card.outcomes = four_outcomes(true)
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Try to move it to Done
        local result = cmd_board.run("move", { "cccccccc", support.Column.DONE }, backend)

        -- Refuse for the children and not for the outcome count
        testing.eq(result.code, 1)
        testing.ok(result.message:find("2 of 3 children are open.", 1, true), result.message)
        testing.eq(result.message:find("1 to 3 Done when outcomes", 1, true), nil)

        -- Send no move
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the refused move was sent")
        end
    end)

    testing.test("a move to Backlog with four epic outcomes still names the count", function()
        -- Make an Icebox epic with open children and four ticked outcomes
        local card = planned()
        card.column = support.COLUMN_NAME.ICEBOX
        card.epic = { done = 1, total = 3 }
        card.outcomes = four_outcomes(true)
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Try to move it to Backlog
        local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)

        -- Refuse and name the outcome count an epic needs
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("1 to 3 Done when outcomes for an epic, not 4", 1, true),
            result.message
        )
    end)

    testing.test("discard closes an epic whose children are open", function()
        -- Give a card children that are all open
        local backend = fake({ planned() })
        backend.kin = { children = { done = 0, total = 2 } }

        -- Discard it
        local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)

        -- Close it without reading its children
        testing.eq(result.output, "discarded cccccccc")
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "family", "discard read the children")
        end
    end)

    testing.test(
        "an epic with children needs no outcome to enter a working column, unlike a card without children",
        function()
            -- Make an epic with open children and no outcomes
            local card = planned()
            card.epic = { done = 0, total = 2 }
            local backend = fake({ card })
            backend.kin = { children = card.epic }

            -- Move it to Backlog without outcomes
            testing.eq(
                cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code,
                nil
            )

            -- Move it to Backlog with an unticked outcome
            card.outcomes = { { id = "s1", name = "a", done = false } }
            testing.eq(
                cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code,
                nil
            )

            -- Move it from Verify to Review
            card.column = support.COLUMN_NAME.VERIFY
            testing.eq(
                cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend).code,
                nil
            )

            -- Refuse the same move for a card without children
            backend = fake({ planned() })
            testing.eq(
                cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend).code,
                1
            )
        end
    )

    testing.test("an unsized epic is refused and a red one is allowed", function()
        -- Make an unsized epic with open children
        local card = planned()
        card.color = nil
        card.epic = { done = 0, total = 2 }
        card.outcomes = { { id = "s1", name = "a", done = false } }
        local backend = fake({ card })
        backend.kin = { children = card.epic }

        -- Refuse a move to Backlog
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, 1)

        -- Allow it once the epic is red
        card.color = "red"
        backend = fake({ card })
        backend.kin = { children = card.epic }
        testing.eq(cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend).code, nil)
    end)

    testing.test(
        "discard refuses an unsized card or one without sections, and takes one without outcomes",
        function()
            -- Refuse an unsized card
            local card = planned()
            card.color = nil
            local backend = fake({ card })
            local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("a size", 1, true), result.message)

            -- Refuse an unsized card in Icebox
            card.column = support.COLUMN_NAME.ICEBOX
            result = cmd_board.run("discard", { "cccccccc" }, fake({ card }))
            testing.eq(result.code, 1)

            -- Refuse a sized card without sections
            card.color = "green"
            card.description = "loose"
            result = cmd_board.run("discard", { "cccccccc" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("## Change", 1, true), result.message)
            testing.eq(#backend.calls, 0)

            -- Take a planned card that has no outcomes
            card.description = V2
            testing.eq(
                cmd_board.run("discard", { "cccccccc" }, backend).output,
                "discarded cccccccc"
            )
        end
    )

    testing.test("discard with a reason drops an unplanned Icebox card", function()
        -- Make an unplanned card in Icebox
        local card = planned()
        card.color = nil
        card.description = "loose"
        card.outcomes = {}
        card.column = support.COLUMN_NAME.ICEBOX
        local backend = fake({ card })

        -- Refuse to discard it without a reason
        testing.eq(cmd_board.run("discard", { "cccccccc" }, backend).code, 1)
        testing.eq(#backend.calls, 0)

        -- Discard it with a reason and move it to Done
        local result = cmd_board.run("discard", { "cccccccc", "--reason", "Dropped" }, backend)
        testing.eq(result.output, "discarded cccccccc")
        testing.eq(backend.calls[#backend.calls][1], "move")
        testing.eq(backend.calls[#backend.calls][3], support.COLUMN_NAME.DONE)
    end)

    testing.test("move to Done refuses outcomes dev cannot read", function()
        -- Make a card whose outcomes cannot be read
        local cards = sample()
        cards[1].outcomes_unreadable = true
        local backend = fake(cards)

        -- Try to move it to Done
        local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)

        -- Refuse and write nothing
        testing.eq(result.code, 1)
        testing.eq(result.unqueued, true)
        testing.eq(
            result.message,
            "Card 11111111 cannot move to Done. Its outcomes cannot be read from Pomb. They cannot be checked."
        )
        testing.eq(#backend.calls, 0)
    end)

    local SHIPPED = "Shipped"

    local function shipped_backend(card)
        local backend = fake({ card }, nil, { SHIPPED })
        backend.column_map = { done = SHIPPED }
        return backend
    end

    testing.test("move to Done names a renamed Done column for unreadable outcomes", function()
        -- Make a card whose outcomes cannot be read on a board that renamed Done
        local card = sample()[1]
        card.outcomes_unreadable = true
        local backend = shipped_backend(card)

        -- Try to move it to the renamed column
        local result = cmd_board.run("move", { "11111111-a", SHIPPED }, backend)

        -- Refuse, name the renamed column and write nothing
        testing.eq(result.code, 1)
        testing.eq(
            result.message,
            "Card 11111111 cannot move to "
                .. SHIPPED
                .. ". Its outcomes cannot be read from Pomb. They cannot be checked."
        )
        testing.eq(#backend.calls, 0)
    end)

    testing.test("move to Done names a renamed Done column for unticked outcomes", function()
        -- Make a card with an unticked outcome on a board that renamed Done
        local card = sample()[1]
        card.outcomes = { { id = "s1", name = "A works", done = false } }
        local backend = shipped_backend(card)

        -- Try to move it to the renamed column
        local result = cmd_board.run("move", { "11111111-a", SHIPPED }, backend)

        -- Refuse, name the renamed column and write nothing
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("cannot move to " .. SHIPPED .. ". 1 of 1 outcomes", 1, true),
            result.message
        )
        testing.eq(#backend.calls, 0)
    end)
end

testing.test("move to Ready refuses outcomes dev cannot read", function()
    -- Make a Backlog card whose outcomes cannot be read
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes_unreadable = true

    -- Try to move it to Ready
    local result = cmd_board.run("move", { "11111111-a", support.Column.READY }, fake(cards))

    -- Refuse and name the unreadable outcomes
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card 11111111 cannot move to Ready. Its outcomes cannot be read from Pomb. They cannot be checked."
    )
end)

testing.test("move to Ready with unreadable outcomes sends no move", function()
    -- Make a Backlog card whose outcomes cannot be read
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes_unreadable = true
    local backend = fake(cards)

    -- Try to move it to Ready
    cmd_board.run("move", { "11111111-a", support.Column.READY }, backend)

    -- Send no move
    testing.eq(#backend.calls, 0)
end)

testing.test("move to Ready still counts outcomes dev can read", function()
    -- Make a Backlog card with one readable outcome
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.BACKLOG
    cards[1].outcomes = { { id = "s1", name = "a", done = false } }

    -- Try to move it to Ready
    local result = cmd_board.run("move", { "11111111-a", support.Column.READY }, fake(cards))

    -- Refuse and count the outcomes
    testing.eq(result.code, 1)
    testing.ok(result.message:find("3 to 7 Done when outcomes, not 1", 1, true), result.message)
end)

testing.test("move to a working column does not demand outcomes dev cannot read", function()
    -- Make a Verify card whose outcomes cannot be read
    local cards = sample()
    cards[1].outcomes_unreadable = true
    cards[1].column = support.COLUMN_NAME.VERIFY
    local backend = fake(cards)

    -- Move it to Review
    local result = cmd_board.run("move", { "11111111-a", support.Column.REVIEW }, backend)

    -- Allow the move
    testing.eq(result.code, nil)
end)

testing.test("move to Done is never queued when the card cannot be read", function()
    -- Make the board unreachable
    local backend = fake(sample())
    local message = "Board unavailable: cannot reach pomb.example (curl exit 7)"
    backend.cards = function()
        return nil, message
    end

    -- Report the failure of a move to Done and keep it out of the queue
    local result = cmd_board.run("move", { "11111111-a", support.Column.DONE }, backend)
    testing.eq(result.message, "Board unavailable: cannot reach pomb.example (curl exit 7).")
    testing.eq(result.unqueued, true)

    -- Report the failure of a move to Review and let it queue
    result = cmd_board.run("move", { "11111111-a", support.Column.REVIEW }, backend)
    testing.eq(result.message, "Board unavailable: cannot reach pomb.example (curl exit 7).")
    testing.eq(result.unqueued, nil)
end)

testing.test("discard closes a card with unticked outcomes", function()
    -- Leave a card's only outcome unticked
    local cards = sample()
    cards[1].outcomes = { { id = "s1", name = "A works", done = false } }
    local backend = fake(cards)

    -- Discard it
    local result = cmd_board.run("discard", { "11111111-a", "--reason", "Dropped" }, backend)

    -- Close it into Done
    testing.eq(result.output, "discarded 11111111")
    testing.eq(backend.calls[#backend.calls], { "move", ID_A, support.COLUMN_NAME.DONE })
end)

testing.test("checks replaces the rows with one row per command", function()
    local backend = fake(sample())
    local result = cmd_board.run("checks", { "11111111-a", "dev lint", "dev test" }, backend)
    testing.eq(result.output, "set checks 11111111, 2 rows")
    testing.eq(backend.calls[1], { "set_checks", ID_A, { "dev lint", "dev test" }, nil })
    result = cmd_board.run("checks", { "11111111-a", "dev lint" }, fake(sample()))
    testing.eq(result.output, "set checks 11111111, 1 row")
end)

testing.test("checks refuses the rows add --checks refuses and writes nothing", function()
    for _, row in ipairs({ "rg 'a' f", "rg a.*b f", "dev.--remote.lint", "rg a|b" }) do
        local backend = fake(sample())
        local result = cmd_board.run("checks", { "11111111-a", "dev lint", row }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find(row, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
    local backend = fake(sample())
    testing.eq(
        cmd_board.run("checks", { "11111111-a", "! rg -q a f" }, backend).output,
        "set checks 11111111, 1 row"
    )
end)

testing.test(
    "checks refuses no command, a blank command, an unknown card and a board without the field",
    function()
        -- Refuse no command, a blank command and an unknown card
        local backend = fake(sample())
        testing.eq(cmd_board.run("checks", { "11111111-a" }, backend).code, 2)
        testing.eq(cmd_board.run("checks", {}, backend).code, 2)
        testing.eq(cmd_board.run("checks", { "11111111-a", "dev lint", " " }, backend).code, 2)
        testing.eq(cmd_board.run("checks", { "deadbeef", "dev lint" }, backend).code, 1)

        -- Refuse a board without the checks field and point at the init
        backend.nofield = true
        local result = cmd_board.run("checks", { "11111111-a", "dev lint" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("no checks field", 1, true), result.message)
        testing.ok(result.message:find("dev board init", 1, true), result.message)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("allow replaces the field with the words once each, and none sends null", function()
    local backend = fake(sample())
    local result =
        cmd_board.run("allow", { "11111111-a", "ci-edits", "test-edits", "ci-edits" }, backend)
    testing.eq(result.output, "set allow 11111111, ci-edits test-edits")
    testing.eq(backend.calls[1], { "set_field", ID_A, "allow", { "ci-edits", "test-edits" }, nil })
    result = cmd_board.run("allow", { "11111111-a", "none" }, backend)
    testing.eq(result.output, "cleared allow 11111111")
    testing.eq(backend.calls[2], { "set_field", ID_A, "allow", json.null, nil })
end)

testing.test(
    "allow refuses no word, another word, none beside a word, an unknown card and a board without the field",
    function()
        -- Refuse no word, another word, none beside a word and an unknown card
        local backend = fake(sample())
        testing.eq(cmd_board.run("allow", { "11111111-a" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", {}, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "11111111-a", "everything" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "11111111-a", "test-edits", "none" }, backend).code, 2)
        testing.eq(cmd_board.run("allow", { "deadbeef", "none" }, backend).code, 1)

        -- Name the prefixed field on a board without it
        backend.nofield = true
        local prefixed = table.concat({
            "[board.pomb]",
            'field_prefix = "runner"',
            "",
        }, "\n")
        support.with_user_config(prefixed, function()
            local result = cmd_board.run("allow", { "11111111-a", "test-edits" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no runner.allow field", 1, true), result.message)
        end)

        -- Name the default field when no prefix is configured
        support.with_user_config("", function()
            local result = cmd_board.run("allow", { "11111111-a", "test-edits" }, backend)
            testing.ok(result.message:find("no dev.allow field", 1, true), result.message)
        end)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("tests and files replace the field with one name per line", function()
    local backend = fake(sample())
    local result =
        cmd_board.run("tests", { "11111111-a", "one_should_be_one", "tests::two" }, backend)
    testing.eq(result.output, "set tests 11111111, 2 names")
    testing.eq(
        backend.calls[1],
        { "set_field", ID_A, "tests", "one_should_be_one\ntests::two", nil }
    )
    result = cmd_board.run("files", { "11111111-a", "src/a.rs" }, backend)
    testing.eq(result.output, "set files 11111111, 1 name")
    testing.eq(backend.calls[2], { "set_field", ID_A, "files", "src/a.rs", nil })
end)

testing.test(
    "tests and files refuse no name, a blank name, a line break, an unknown card and a board without the field",
    function()
        -- Refuse no name, a blank name, a line break and an unknown card
        local backend = fake(sample())
        for _, sub in ipairs({ "tests", "files" }) do
            testing.eq(cmd_board.run(sub, { "11111111-a" }, backend).code, 2)
            testing.eq(cmd_board.run(sub, {}, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "11111111-a", "a", " " }, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "11111111-a", "a\nb" }, backend).code, 2)
            testing.eq(cmd_board.run(sub, { "deadbeef", "a" }, backend).code, 1)
        end

        -- Name the missing field on a board without it
        backend.nofield = true
        support.with_user_config("", function()
            local result = cmd_board.run("files", { "11111111-a", "a" }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("no dev.files field", 1, true), result.message)
            result = cmd_board.run("tests", { "11111111-a", "a" }, backend)
            testing.ok(result.message:find("no dev.tests field", 1, true), result.message)
        end)

        -- Write nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("edit refuses a missing text, an extra word and an unknown card", function()
    local backend = fake(sample())
    testing.eq(cmd_board.run("edit", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("edit", { "11111111-a", "x", "y" }, backend).code, 2)
    testing.eq(cmd_board.run("edit", { "deadbeef", "x" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("link sends the full ids of the card and the other card", function()
    -- Link a card as blocked by another
    local backend = fake(sample())
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "cccccccc" }, backend)
    testing.eq(result.output, "linked 11111111 blocked_by cccccccc")
    testing.eq(backend.calls[1], { "link", ID_A, "blocked_by", ID_C })

    -- Link a card as blocking another
    result = cmd_board.run("link", { "cccccccc", "blocks", "11111111-b" }, backend)
    testing.eq(result.output, "linked cccccccc blocks 11111111")
    testing.eq(backend.calls[2], { "link", ID_C, "blocks", ID_B })

    -- Link two cards as related
    result = cmd_board.run("link", { "cccccccc", "related", "11111111-a" }, backend)
    testing.eq(backend.calls[3], { "link", ID_C, "related", ID_A })
end)

testing.test("link to BOARD:CARD resolves the card on the other board", function()
    -- Give the board a sibling that holds a far card
    local backend = fake(sample())
    local far_card = {
        id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        name = "Far",
        column = support.COLUMN_NAME.READY,
        size = "unsized",
        labels = {},
        checks = {},
    }
    local elsewhere = {
        cards = function()
            return { far_card }
        end,
        card = function(_, id)
            if id == far_card.id then
                return far_card
            end
            return nil, "The board has no card " .. id .. "."
        end,
    }
    backend.sibling = elsewhere

    -- Link to a card on the sibling
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "ci:dddddddd" }, backend)
    testing.eq(result.output, "linked 11111111 blocked_by ci:dddddddd")
    testing.eq(backend.calls[1], { "other_board", "ci" })
    testing.eq(
        backend.calls[2],
        { "link", ID_A, "blocked_by", "dddddddd-dddd-4ddd-8ddd-dddddddddddd" }
    )

    -- Refuse a parent link to a card that is not an epic
    result = cmd_board.run("link", { "11111111-a", "parent", "ci:dddddddd" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card ci:dddddddd is not an epic. Make it one with `dev board epic dddddddd` from the project that owns that board."
    )

    -- Refuse a board that is not there
    result = cmd_board.run("link", { "11111111-a", "related", "nope:dddddddd" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a card the sibling lacks and send no further call
    result = cmd_board.run("link", { "11111111-a", "related", "ci:eeeeeeee" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "No card starts with eeeeeeee.")
    testing.eq(#backend.calls, 5)
end)

testing.test("link names the BOARD:PREFIX form when a bare prefix matches no card", function()
    local backend = fake(sample())
    local result = cmd_board.run("link", { "11111111-a", "blocked_by", "eeeeeeee" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "No card starts with eeeeeeee. For a card on another board, give BOARD:PREFIX."
    )
end)

testing.test("links lists each link with the kind, the id prefix and the board", function()
    -- Hold three links, one of them on another board
    local backend = fake(sample())
    backend.held = {
        { kind = "blocked_by", id = ID_C },
        { kind = "blocks", id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd", board = "ci" },
        { kind = "related", id = ID_B },
    }

    -- List each link with its kind, id prefix, board and column
    local result = cmd_board.run("links", { "11111111-a" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "blocked_by  cccccccc  -   Done",
            "blocks      dddddddd  ci  -",
            "related     11111111  -   Backlog",
        }, "\n")
    )
    testing.eq(backend.calls[1], { "links", ID_A })

    -- Say so when a card holds no links
    testing.eq(cmd_board.run("links", { "11111111-b" }, fake(sample())).output, "No links.")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("links", {}, backend).code, 2)
    testing.eq(cmd_board.run("links", { "deadbeef" }, backend).code, 1)
end)

testing.test(
    "links prints the column on another board and a dash for an unreadable card",
    function()
        -- Give the board a sibling that holds one of the linked cards
        local backend = fake(sample())
        local sibling = fake({
            { id = ID_D, name = "Ci card", column = "Release", size = "unsized", labels = {} },
        })
        backend.sibling = sibling
        backend.held = {
            { kind = "blocked_by", id = ID_D, board = "ci" },
            { kind = "blocked_by", id = ID_C, board = "ci" },
            { kind = "related", id = ID_B },
            { kind = "related", id = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee" },
        }

        -- Print the column of a card on the sibling and a dash for an unreadable card
        local result = cmd_board.run("links", { "11111111-a" }, backend)
        testing.eq(
            result.output,
            table.concat({
                "blocked_by  dddddddd  ci  Release",
                "blocked_by  cccccccc  ci  -",
                "related     11111111  -   Backlog",
                "related     eeeeeeee  -   -",
            }, "\n")
        )

        -- Print a dash for the sibling's card once the sibling is gone
        backend.sibling = nil
        result = cmd_board.run("links", { "11111111-a" }, backend)
        testing.eq(
            result.output,
            table.concat({
                "blocked_by  dddddddd  ci  -",
                "blocked_by  cccccccc  ci  -",
                "related     11111111  -   Backlog",
                "related     eeeeeeee  -   -",
            }, "\n")
        )
    end
)

testing.test(
    "unlink removes the held link of that kind and target, and refuses one it lacks",
    function()
        -- Hold two links
        local backend = fake(sample())
        backend.held = { { kind = "blocked_by", id = ID_C }, { kind = "related", id = ID_B } }

        -- Remove a held link
        local result = cmd_board.run("unlink", { "11111111-a", "blocked_by", "cccccccc" }, backend)
        testing.eq(result.output, "unlinked 11111111 blocked_by cccccccc")
        testing.eq(backend.calls[2], { "unlink", ID_A, "blocked_by", ID_C })

        -- Refuse a link of a kind the card lacks and list the links it holds
        result = cmd_board.run("unlink", { "11111111-a", "blocks", "cccccccc" }, backend)
        testing.eq(result.code, 1)
        testing.eq(
            result.message,
            table.concat({
                "The card holds no blocks link to cccccccc. Its links are listed below.",
                "blocked_by  cccccccc  -",
                "related     11111111  -",
            }, "\n")
        )
        testing.eq(backend.calls[3], { "links", ID_A })

        -- Say that the card holds no links when it holds none
        backend.held = {}
        result = cmd_board.run("unlink", { "11111111-a", "related", "cccccccc" }, backend)
        testing.eq(result.message, "The card holds no related link to cccccccc. It holds no links.")

        -- Refuse a missing target, an unknown kind and an unknown card
        testing.eq(cmd_board.run("unlink", { "11111111-a", "blocked_by" }, backend).code, 2)
        testing.eq(
            cmd_board.run("unlink", { "11111111-a", "depends", "cccccccc" }, backend).code,
            2
        )
        testing.eq(
            cmd_board.run("unlink", { "deadbeef", "blocked_by", "cccccccc" }, backend).code,
            1
        )
        testing.eq(
            cmd_board.run("unlink", { "11111111-a", "blocked_by", "deadbeef" }, backend).code,
            1
        )
    end
)

testing.test("responsible shows, sets and clears the session and refuses a bad call", function()
    -- Give one card a responsible session
    local cards = sample()
    cards[2].responsible = "dotfiles/lead"
    local backend = fake(cards)

    -- Show the session of each card
    testing.eq(
        cmd_board.run("responsible", { "11111111-b" }, backend).output,
        "11111111 dotfiles/lead"
    )
    testing.eq(cmd_board.run("responsible", { "11111111-a" }, backend).output, "11111111 none")

    -- Set the session
    local result = cmd_board.run("responsible", { "11111111-a", "dotfiles/lead" }, backend)
    testing.eq(result.output, "set 11111111 responsible dotfiles/lead")
    testing.eq(backend.calls[#backend.calls], { "set_responsible", ID_A, "dotfiles/lead", nil })

    -- Clear the session
    result = cmd_board.run("responsible", { "11111111-a", "--clear" }, backend)
    testing.eq(result.output, "cleared 11111111 responsible")
    testing.eq(backend.calls[#backend.calls], { "set_responsible", ID_A, nil, nil })

    -- Refuse a missing card and a session given with --clear
    testing.eq(cmd_board.run("responsible", {}, backend).code, 2)
    testing.eq(cmd_board.run("responsible", { "11111111-a", "x", "--clear" }, backend).code, 2)

    -- Report a refusal from the board
    backend.refusal = "pomb answered 403: no"
    result = cmd_board.run("responsible", { "11111111-a", "x" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 403: no.")
end)

local function with_epic()
    local cards = sample()
    cards[1].kind = "epic"
    return fake(cards)
end

testing.test("link refuses a parent that is not an epic before any request", function()
    local backend = fake(sample())
    local result = cmd_board.run("link", { "cccccccc", "parent", "11111111-a" }, backend)
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "Card 11111111 is not an epic. Make it one with `dev board epic 11111111`."
    )
    testing.eq(backend.calls[1], nil)
    result = cmd_board.run("link", { "cccccccc", "related", "11111111-a" }, backend)
    testing.eq(result.output, "linked cccccccc related 11111111")
end)

testing.test("epic turns a card into an epic and prints the refusal as given", function()
    -- Make a card an epic
    local backend = fake(sample())
    local result = cmd_board.run("epic", { "11111111-b" }, backend)
    testing.eq(result.output, "made 11111111 an epic")
    testing.eq(backend.calls[1], { "make_epic", ID_B, nil })

    -- Print the board's refusal as given
    backend.refusal = "pomb answered 409: the card holds a live claim"
    result = cmd_board.run("epic", { "11111111-b" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 409: the card holds a live claim.")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("epic", {}, backend).code, 2)
    testing.eq(cmd_board.run("epic", { "deadbeef" }, backend).code, 1)
end)

testing.test("add --epic creates an epic through the backend", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "Big",
        "--epic",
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
    }, backend)
    testing.eq(result.code, nil, result.message)
    testing.eq(backend.opts.epic, true)
    cmd_board.run("add", {
        "Small",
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
    }, backend)
    testing.eq(backend.opts.epic, nil)
end)

testing.test("link takes parent, and show prints the epic and the children", function()
    -- Link a card to an epic as its parent
    local backend = with_epic()
    local result = cmd_board.run("link", { "cccccccc", "parent", "11111111-a" }, backend)
    testing.eq(result.output, "linked cccccccc parent 11111111")
    testing.eq(backend.calls[1], { "link", ID_C, "parent", ID_A })

    -- Show a child with its parent epic
    backend.kin = { parent = { id = ID_A, name = "Epic" } }
    result = cmd_board.run("show", { "11111111-b" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "parent: 11111111 Epic",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )

    -- Show an epic with the progress of its children
    backend.kin = { children = { done = 1, total = 3 } }
    result = cmd_board.run("show", { "11111111-b" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "children: 1 of 3 done",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )
end)

testing.test("link refuses a bad kind, a missing word and an unknown card", function()
    -- Refuse a kind the board does not know
    local backend = fake(sample())
    testing.eq(cmd_board.run("link", { "11111111-a", "depends", "cccccccc" }, backend).code, 2)

    -- Refuse a missing or surplus word
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks" }, backend).code, 2)
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks", "cccccccc", "x" }, backend).code, 2)

    -- Refuse an unknown card on either side and send nothing
    testing.eq(cmd_board.run("link", { "deadbeef", "blocks", "cccccccc" }, backend).code, 1)
    testing.eq(cmd_board.run("link", { "11111111-a", "blocks", "deadbeef" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test("note and move resolve the card by prefix", function()
    -- Plan a Verify card with an unticked outcome
    local cards = sample()
    cards[3].color = "green"
    cards[3].description = V2
    cards[3].outcomes = { { id = "s1", name = "a", done = false } }
    cards[3].column = support.COLUMN_NAME.VERIFY
    local backend = fake(cards)

    -- Note the card by its prefix
    local result = cmd_board.run("note", { "cccccccc", "landed", "as", "abc" }, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(backend.calls[1], { "note", ID_C, "landed as abc", {} })

    -- Move the card to Blocked by its prefix
    result = cmd_board.run("move", { "cccccccc", support.Column.BLOCKED }, backend)
    testing.eq(result.output, "moved cccccccc to Blocked")
    testing.eq(backend.calls[2], { "move", ID_C, support.COLUMN_NAME.BLOCKED })

    -- Move the card to Review by its prefix
    result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
    testing.eq(backend.calls[3], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("note refuses a body that is mostly ids and paths", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "note",
        { "cccccccc", "see", "a/b.lua", "2af0e003", "0ef0e008", "and", "c/d.md" },
        backend
    )
    testing.eq(result.code, 2)
    testing.ok(result.message:find("two or three sentences for a person", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("note refuses a stray flag as the first body word", function()
    -- Refuse a stray flag in place of the body
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "--text", "body" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Refuse a stray flag after a kind
    result = cmd_board.run("note", { "cccccccc", "--kind", "decision", "--text", "x" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Unknown flag --text.", 1, true), result.message)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("note posts a body that starts with a single dash", function()
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "-", "first", "item" }, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(backend.calls[1], { "note", ID_C, "- first item", {} })
end)

testing.test("note accepts a sentence that holds one id", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "note",
        { "cccccccc", "Card", "2af0e003", "is", "blocked", "on", "the", "hub." },
        backend
    )
    testing.eq(result.output, "noted cccccccc")
end)

testing.test("note accepts a short body of ids and paths", function()
    local backend = fake(sample())
    local result = cmd_board.run("note", { "cccccccc", "a/b.lua", "2af0e003", "c/d.md" }, backend)
    testing.eq(result.output, "noted cccccccc")
end)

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

testing.test("notes lists each comment with its id prefix, writer, time and first line", function()
    -- List the comments with the first line of each body
    local backend = with_comments()
    local result = cmd_board.run("notes", { "cccccccc" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  first line",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
        }, "\n")
    )

    -- Say so when a card has no comments
    testing.eq(cmd_board.run("notes", { "cccccccc" }, fake(sample())).output, "no comments")

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("notes", {}, backend).code, 2)
    testing.eq(cmd_board.run("notes", { "deadbeef" }, backend).code, 1)
end)

testing.test(
    "show indents the rest of a multi-line body under its body, notes keeps one line",
    function()
        -- Give a card two comments with multi-line bodies
        local backend = fake(sample())
        backend.listed = {
            {
                id = COMMENT_1,
                who = "worker",
                at = "2026-10-27T09:30:12Z",
                body = "1. first\r\n\r\n2. second\n\n",
                kind = "decision",
                author = "reviewer",
            },
            { id = COMMENT_2, who = "human", at = "2026-10-27T10:00:00Z", body = "ok\nmore" },
        }

        -- Indent the rest of each body under its first line
        local result = cmd_board.run("show", { "cccccccc" }, backend)
        testing.eq(
            result.output,
            table.concat({
                "cccccccc  Done  unsized  -  Old thing",
                "",
                "no description",
                "",
                "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  1. first",
                "",
                (" "):rep(BODY_COLUMN) .. "2. second",
                "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
                (" "):rep(BODY_COLUMN) .. "more",
            }, "\n")
        )

        -- Keep one line per comment in the notes listing
        testing.eq(
            cmd_board.run("notes", { "cccccccc" }, backend).output,
            table.concat({
                "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  1. first",
                "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
            }, "\n")
        )
    end
)

testing.test("note --board files the note on the crossboard card's board", function()
    -- Give the board a sibling to write on
    local backend = fake(sample())
    local sibling = fake(sample())
    backend.sibling = sibling

    -- Note the sibling's card by naming its board
    local result = cmd_board.run(
        "note",
        { "11111111-a", "--board", "ci", "--kind", "decision", "ok" },
        backend
    )

    -- Write the note on the sibling and leave this board alone
    testing.eq(result.output, "noted 11111111")
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[1], { "note", ID_A, "ok", { kind = "decision" } })
end)

testing.test("show --board prints the crossboard card from the named board", function()
    -- Give the board a sibling whose card has another name
    local backend = fake(sample())
    local far = sample()
    far[1].name = "Far card"
    local sibling = fake(far)
    backend.sibling = sibling

    -- Show the sibling's card by naming its board
    local result = cmd_board.run("show", { "11111111-a", "--board", "ci" }, backend)

    -- Print the sibling's card and leave this board alone
    testing.eq(result.code, nil)
    testing.ok(result.output:find("Far card", 1, true), result.output)
    testing.eq(backend.calls, { { "other_board", "ci" } })
    testing.eq(sibling.calls[1], { "comments", ID_A })
end)

testing.test("note and show --board refuse a crossboard board that is not there", function()
    -- Refuse a note on a board that is not there
    local backend = fake(sample())
    local result = cmd_board.run("note", { "11111111-a", "--board", "nope", "ok" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a show on a board that is not there
    result = cmd_board.run("show", { "11111111-a", "--board", "nope" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no board named nope", 1, true), result.message)

    -- Refuse a board flag with no value and look nothing more up
    result = cmd_board.run("show", { "11111111-a", "--board" }, backend)
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 2)
end)

testing.test("note --board edits and deletes a comment on the named board", function()
    local backend = fake(sample())
    local sibling = with_comments()
    backend.sibling = sibling
    local result = cmd_board.run(
        "note",
        { "11111111-a", "--board", "ci", "--edit", "bbbbbbbb", "fixed", "it" },
        backend
    )
    testing.eq(result.code, nil)
    testing.eq(result.output, "edited 11111111 bbbbbbbb")
    testing.eq(sibling.calls[2], { "edit_note", ID_A, COMMENT_2, "fixed it" })
    result =
        cmd_board.run("note", { "11111111-a", "--board", "ci", "--delete", "aaaaaaaa-1" }, backend)
    testing.eq(result.output, "deleted 11111111 aaaaaaaa")
    testing.eq(sibling.calls[4], { "delete_note", ID_A, COMMENT_1 })
    testing.eq(backend.calls, { { "other_board", "ci" }, { "other_board", "ci" } })
end)

testing.test("note --kind question names dev board ask", function()
    -- Count the calls before any note
    local backend = fake(sample())
    local count = #backend.calls

    -- Refuse a question note in either case and name the ask command
    for _, args in ipairs({
        { "cccccccc", "--kind", "question", "Which way?" },
        { "cccccccc", "--kind", "Question", "Which way?" },
    }) do
        local result = cmd_board.run("note", args, backend)
        testing.eq(result.code, 2)
        testing.ok(
            result.message:find(
                "dev board ask CARD --question TEXT --choice COLUMN=LABEL --recommend N --why TEXT",
                1,
                true
            ),
            result.message
        )
    end

    -- Send nothing
    testing.eq(#backend.calls, count)
end)

testing.test("note sends a lowercase kind and a trimmed role, and refuses a bad one", function()
    -- Send a lowercase kind and a trimmed role
    local backend = fake(sample())
    local args = { "cccccccc", "--kind", "Decision", "--as", " reviewer ", "go", "ahead" }
    local result = cmd_board.run("note", args, backend)
    testing.eq(result.output, "noted cccccccc")
    testing.eq(
        backend.calls[1],
        { "note", ID_C, "go ahead", { kind = "decision", author = "reviewer" } }
    )

    -- Send a role without a kind
    result = cmd_board.run("note", { "cccccccc", "--as", "planner", "text" }, backend)
    testing.eq(backend.calls[2], { "note", ID_C, "text", { author = "planner" } })

    -- Refuse a bad kind or role and send nothing
    local count = #backend.calls
    for _, bad in ipairs({
        { "cccccccc", "--kind", "chatter", "text" },
        { "cccccccc", "--kind" },
        { "cccccccc", "--as", "   ", "text" },
        { "cccccccc", "--as", string.rep("x", 81), "text" },
        { "cccccccc", "--as", "a\nb", "text" },
    }) do
        testing.eq(cmd_board.run("note", bad, backend).code, 2)
    end
    testing.eq(#backend.calls, count)

    -- Keep a flag-like word inside the body
    result = cmd_board.run("note", { "cccccccc", "see", "the", "--as", "flag" }, backend)
    testing.eq(backend.calls[count + 1], { "note", ID_C, "see the --as flag", {} })

    -- Refuse a kind beside --edit
    testing.eq(
        cmd_board.run("note", { "cccccccc", "--kind", "done", "--edit", "bbbbbbbb", "x" }, backend).code,
        2
    )

    -- Accept a role at the length limit
    testing.eq(
        #cmd_board.run("note", { "cccccccc", "--as", string.rep("x", 80), "t" }, backend).output > 0,
        true
    )
end)

testing.test("show prints the card line, its description and its comments", function()
    -- Give a card a two-line description and two comments
    local cards = sample()
    cards[1].description = table.concat({ "Why it matters.", "Second line." }, "\n")
    local backend = with_comments()
    backend.cards = function()
        return cards
    end
    backend.card = function(_, id)
        for _, card in ipairs(cards) do
            if card.id == id then
                return card
            end
        end
        return nil, "no card " .. id
    end

    -- Show the card line, the description and the comments
    local result = cmd_board.run("show", { "11111111-a" }, backend)
    testing.eq(
        result.output,
        table.concat({
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "",
            "Why it matters.",
            "Second line.",
            "",
            "aaaaaaaa  worker  decision  reviewer  2026-10-27 09:30  first line",
            (" "):rep(BODY_COLUMN) .. "second",
            "bbbbbbbb  human   -         -         2026-10-27 10:00  ok",
        }, "\n")
    )
    testing.eq(backend.calls[#backend.calls], { "family", ID_A })

    -- Refuse a card that is not there
    result = cmd_board.run("show", { "bbbbbbbb-b" }, fake(sample()))
    testing.eq(result.code, 1)

    -- Show a card with no description and no comments
    result = cmd_board.run("show", { "11111111-b" }, fake(sample()))
    testing.eq(
        result.output,
        table.concat({
            "11111111  Backlog  unsized  -  Fix lint",
            "",
            "no description",
            "",
            "no comments",
        }, "\n")
    )

    -- Refuse a missing card and an unknown card
    testing.eq(cmd_board.run("show", {}, backend).code, 2)
    testing.eq(cmd_board.run("show", { "deadbeef" }, backend).code, 1)
end)

testing.test("show lists an open ask's choices and marks the recommended one", function()
    -- Give a card an open ask and an answered one
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            at = "2026-10-27T09:30:12Z",
            body = "Which way?",
            kind = "question",
            question = {
                text = "Which way?",
                recommended = 2,
                choices = {
                    { label = "left", column = support.COLUMN_NAME.READY },
                    { label = "right", column = support.COLUMN_NAME.BACKLOG },
                },
            },
        },
        {
            id = COMMENT_2,
            who = "worker",
            at = "2026-10-27T10:00:00Z",
            body = "Done?",
            kind = "question",
            question = {
                answer = "1",
                choices = { { label = "yes", column = support.COLUMN_NAME.DONE } },
            },
        },
    }

    -- Show the card and trim the indent off each line
    local result = cmd_board.run("show", { "11111111-a" }, backend)
    local lines = {}
    for line in result.output:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%s*(.-)$")
    end

    -- Find the open ask's choices and mark the recommended one
    local want = {
        "1. left (" .. support.COLUMN_NAME.READY .. ")",
        "2. right (" .. support.COLUMN_NAME.BACKLOG .. ") [recommended]",
    }
    local at = 0
    for index, line in ipairs(lines) do
        if line == want[1] then
            at = index
        end
    end

    -- Check the open ask's choices and leave out the answered one's
    testing.ok(at > 0, result.output)
    testing.eq({ lines[at], lines[at + 1] }, want)
    testing.ok(not result.output:find("1. yes", 1, true), result.output)
end)

testing.test(
    "notes prints an answered question's choice and quote and an open one's not",
    function()
        -- Give a card an answered question and an open one
        local backend = fake(sample())
        local choices = {
            { label = "left", column = support.COLUMN_NAME.READY },
            { label = "right", column = support.COLUMN_NAME.BACKLOG },
        }
        backend.listed = {
            {
                id = COMMENT_1,
                who = "worker",
                at = "2026-10-27T09:30:12Z",
                body = "Which way?",
                kind = "question",
                question = {
                    text = "Which way?",
                    choices = choices,
                    answer = { choice = 2, quote = "go right" },
                },
            },
            {
                id = COMMENT_2,
                who = "worker",
                at = "2026-10-27T10:00:00Z",
                body = "And now?",
                kind = "question",
                question = { text = "And now?", choices = choices },
            },
        }

        -- Expect notes to show the answer under the first question and nothing under the open one
        local lines = {}
        for line in cmd_board.run("notes", { "cccccccc" }, backend).output:gmatch("[^\n]+") do
            lines[#lines + 1] = line:match("^%s*(.-)$")
        end
        testing.eq(#lines, 4)
        testing.ok(lines[1]:find("Which way?", 1, true), lines[1])
        testing.eq(lines[2], "answered: 2. right (" .. support.COLUMN_NAME.BACKLOG .. ")")
        testing.eq(lines[3], "quote: go right")
        testing.ok(lines[4]:find("And now?", 1, true), lines[4])

        -- Expect show to keep the open question's menu and show the answer too
        local shown = cmd_board.run("show", { "cccccccc" }, backend).output
        testing.ok(shown:find("quote: go right", 1, true), shown)
        testing.ok(shown:find("1. left (" .. support.COLUMN_NAME.READY .. ")", 1, true), shown)
    end
)

testing.test("note --edit and --delete resolve the comment by prefix", function()
    local backend = with_comments()
    local result =
        cmd_board.run("note", { "cccccccc", "--edit", "bbbbbbbb", "fixed", "it" }, backend)
    testing.eq(result.output, "edited cccccccc bbbbbbbb")
    testing.eq(backend.calls[2], { "edit_note", ID_C, COMMENT_2, "fixed it" })
    result = cmd_board.run("note", { "cccccccc", "--delete", "aaaaaaaa-1" }, backend)
    testing.eq(result.output, "deleted cccccccc aaaaaaaa")
    testing.eq(backend.calls[4], { "delete_note", ID_C, COMMENT_1 })
end)

testing.test("note --edit and --delete refuse a bad comment prefix or a bad shape", function()
    -- Refuse a short, unknown or mistaken comment id
    local backend = with_comments()
    for _, args in ipairs({
        { "cccccccc", "--edit", "bbbb", "x" },
        { "cccccccc", "--delete", "zzzzzzzz" },
        { "cccccccc", "--delete", "cccccccc" },
    }) do
        local result = cmd_board.run("note", args, backend)
        testing.eq(result.code, 1)
    end

    -- Name the length a comment id needs
    testing.eq(
        cmd_board.run("note", { "cccccccc", "--delete", "bbbb" }, backend).message,
        "A comment id needs at least 8 hex characters: bbbb."
    )

    -- Name the id no comment starts with
    testing.eq(
        cmd_board.run("note", { "cccccccc", "--delete", "cccccccc" }, backend).message,
        "No comment starts with cccccccc."
    )

    -- Refuse a missing id, a missing body and a stray word
    for _, args in ipairs({
        { "cccccccc", "--edit", "bbbbbbbb" },
        { "cccccccc", "--edit" },
        { "cccccccc", "--delete" },
        { "cccccccc", "--delete", "bbbbbbbb", "extra" },
    }) do
        testing.eq(cmd_board.run("note", args, backend).code, 2)
    end

    -- Change nothing on the board
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] == "comments", call[1])
    end
end)

testing.test("move and note refuse before the backend is called", function()
    -- Refuse a column the board does not have
    local backend = fake(sample())
    local result = cmd_board.run("move", { "cccccccc", "doing" }, backend)
    testing.eq(result.code, 2)

    -- Refuse an unknown card
    result = cmd_board.run("move", { "deadbeef", support.Column.READY }, backend)
    testing.eq(result.code, 1)

    -- Refuse a note with no body
    result = cmd_board.run("note", { "cccccccc" }, backend)
    testing.eq(result.code, 2)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test(
    "add to Ready refuses a card with no size or a red one before the backend is called",
    function()
        -- Refuse a Ready card with no size, an unsized one or a red one
        local backend = fake(sample())
        for _, args in ipairs({
            { "X", "--column", support.Column.READY },
            { "X", "--column", support.Column.READY, "--size", "unsized" },
            { "X", "--column", support.Column.READY, "--size", "3+" },
        }) do
            testing.eq(cmd_board.run("add", args, backend).code, 2)
        end
        testing.eq(#backend.calls, 0)

        -- Accept a sized Backlog card
        testing.eq(
            cmd_board.run("add", {
                "X",
                "--column",
                support.Column.BACKLOG,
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
            }, backend).code,
            nil
        )

        -- Accept a full Ready card
        local full = {
            "X",
            "--column",
            support.Column.READY,
            "--size",
            "3",
            "--description",
            V2,
            "--done-when",
            "a " .. board.JUDGEMENT,
            "--done-when",
            "b " .. board.JUDGEMENT,
            "--done-when",
            "c " .. board.JUDGEMENT,
            "--checks",
            "dev test",
        }
        testing.eq(cmd_board.run("add", full, backend).code, nil)
    end
)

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

testing.test(
    "move to Ready refuses a white, uncoloured or red card and names dev board size",
    function()
        -- Refuse a white or red card and name dev board size
        for _, color in ipairs({ "white", "red" }) do
            local backend = fake({ colored(color) })
            local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("dev board size", 1, true), result.message)
            testing.eq(#backend.calls, 0)
        end

        -- Refuse an uncoloured card
        local backend = fake({ colored(nil) })
        local result = cmd_board.run("move", { "cccccccc", support.COLUMN_NAME.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("has no size", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
)

testing.test(
    "add scaffolds the v3 headings, fills Problem and keeps a text that has them",
    function()
        -- Refuse a bare description that lacks the other sections
        local backend = fake(sample())
        local result = cmd_board.run(
            "add",
            { "X", "--description", "It breaks.", "--size", "1", "--done-when", "a" },
            backend
        )
        testing.eq(result.code, 2)
        testing.ok(result.message:find(board.TEXT_UNDER .. "Change", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Keep a text that already has the headings
        cmd_board.run(
            "add",
            { "X", "--description", V2, "--size", "1", "--done-when", "a" },
            backend
        )
        testing.eq(backend.calls[1][4], V2)

        -- Keep an Icebox description as typed
        cmd_board.run(
            "add",
            { "X", "--column", support.Column.ICEBOX, "--description", "loose" },
            backend
        )
        testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", nil })

        -- Add an Icebox card with no description
        cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend)
        testing.eq(backend.calls[3], { "add", "X", support.COLUMN_NAME.ICEBOX, nil, nil })
    end
)

testing.test(
    "add composes the three sections from --problem, --change and --out-of-scope",
    function()
        -- Compose the three sections from their flags
        local backend = fake(sample())
        local result = cmd_board.run("add", {
            "X",
            "--problem",
            "It breaks.",
            "--change",
            "- fix it",
            "--out-of-scope",
            "nothing",
            "--size",
            "1",
            "--done-when",
            "a",
        }, backend)
        testing.eq(result.output, "added cccccccc Backlog")
        testing.eq(
            backend.calls[1][4],
            table.concat({
                "## Problem",
                "It breaks.",
                "",
                "## Change",
                "- fix it",
                "",
                "## Out of scope",
                "nothing",
                "",
            }, "\n")
        )

        -- Trim the space around each section
        cmd_board.run("add", {
            "X",
            "--problem",
            "  only  ",
            "--change",
            " x ",
            "--out-of-scope",
            " y ",
            "--size",
            "1",
            "--done-when",
            "a",
        }, backend)
        testing.eq(
            backend.calls[2][4],
            table.concat({
                "## Problem",
                "only",
                "",
                "## Change",
                "- x",
                "",
                "## Out of scope",
                "y",
                "",
            }, "\n")
        )
    end
)

testing.test("add refuses --description together with a section flag", function()
    -- Refuse a description beside each section flag
    local backend = fake(sample())
    for _, flag in ipairs({ "--problem", "--change", "--out-of-scope", "--source" }) do
        local result = cmd_board.run("add", { "X", "--description", "text", flag, "y" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--description", 1, true), result.message)
    end

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("add writes a Source section after Out of scope from --source", function()
    -- Add a card with a padded source
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "p",
        "--change",
        "- c",
        "--out-of-scope",
        "n",
        "--source",
        '  "Ship it." 2026-11-17 https://example.com/c/1  ',
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")

    -- Write the trimmed source after Out of scope
    testing.eq(
        backend.calls[1][4],
        table.concat({
            "## Problem",
            "p",
            "",
            "## Change",
            "- c",
            "",
            "## Out of scope",
            "n",
            "",
            "## Source",
            '"Ship it." 2026-11-17 https://example.com/c/1',
            "",
        }, "\n")
    )
end)

testing.test("add leaves the Source section out when --source is blank", function()
    -- Add a card with a blank source
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "p",
        "--change",
        "c",
        "--out-of-scope",
        "n",
        "--source",
        "  ",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")

    -- Leave the Source section out
    testing.eq(
        backend.calls[1][4],
        table.concat({
            "## Problem",
            "p",
            "",
            "## Change",
            "- c",
            "",
            "## Out of scope",
            "n",
            "",
        }, "\n")
    )
end)

testing.test("add refuses a repeated --source by name", function()
    -- Add a card with --source twice
    local backend = fake(sample())
    local result = cmd_board.run("add", { "X", "--source", "a", "--source", "b" }, backend)

    -- Refuse it and name the flag
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--source", 1, true), result.message)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("a Source section is optional and never required", function()
    -- Accept a text that carries a Source section
    local with = table.concat({
        "## Problem",
        "x",
        "",
        "## Change",
        "y",
        "",
        "## Out of scope",
        "n",
        "",
        "## Source",
        "q 2026-11-17",
        "",
    }, "\n")
    testing.eq(board.missing(with, 3, 0), {})
    testing.eq(board.backlog_missing(with), {})
    testing.eq(board.shapes(with), {})

    -- Miss only the sections that are required
    local without = table.concat({ "## Problem", "x", "", "## Change", "y", "" }, "\n")
    testing.eq(board.backlog_missing(without), { "## Out of scope" })
    local only_source = table.concat({ "## Problem", "x", "", "## Source", "q", "" }, "\n")
    testing.eq(board.missing(only_source, 3, 0), {
        "## Change",
        "## Out of scope",
    })

    -- Flag an empty Source section
    local empty = table.concat({
        "## Problem",
        "x",
        "",
        "## Change",
        "y",
        "",
        "## Out of scope",
        "n",
        "",
        "## Source",
        "",
    }, "\n")
    testing.eq(board.shapes(empty), {
        board.TEXT_UNDER .. "Source",
    })
end)

testing.test("prose_warnings leaves the text under Source alone", function()
    local text = table.concat({
        "## Problem",
        "ok",
        "",
        "## Source",
        '"see a/b.lua and 2af0e003" 2026-11-17',
        "",
        "## Out of scope",
        "src/a.lua",
        "",
    }, "\n")
    testing.eq(board.prose_warnings(text), { "Card prose holds a path: src/a.lua." })
end)

testing.test("add keeps each repeated --change as its own line, in order", function()
    -- Add a card with three --change flags
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "p",
        "--change",
        "- one",
        "--change",
        "- two",
        "--change",
        "- three",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")

    -- Keep each one as its own line, in order
    testing.eq(
        backend.calls[1][4],
        table.concat({
            "## Problem",
            "p",
            "",
            "## Change",
            "- one",
            "- two",
            "- three",
            "",
            "## Out of scope",
            "y",
            "",
        }, "\n")
    )
end)

testing.test("add refuses a repeated --problem or --out-of-scope by name", function()
    -- Refuse each flag given twice and name it
    local backend = fake(sample())
    for _, flag in ipairs({ "--problem", "--out-of-scope" }) do
        local result = cmd_board.run("add", { "X", flag, "a", flag, "b" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find(flag, 1, true), result.message)
    end

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test(
    "add into Backlog without a Problem is refused before the backend is called",
    function()
        -- Refuse a bare name
        local backend = fake(sample())
        local result = cmd_board.run("add", { "X" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("text under ## Problem", 1, true), result.message)

        -- Refuse a Change with no Problem
        result = cmd_board.run("add", { "X", "--change", "- do" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("text under ## Problem", 1, true), result.message)

        -- Refuse an Out of scope with no Problem and send nothing
        result = cmd_board.run(
            "add",
            { "X", "--column", support.Column.BACKLOG, "--out-of-scope", "n" },
            backend
        )
        testing.eq(result.code, 2)
        testing.eq(#backend.calls, 0)
    end
)

testing.test(
    "add outside Icebox refuses a missing size, section or outcome in every column",
    function()
        -- Walk every column outside Icebox
        local backend = fake(sample())
        for _, column in ipairs({
            support.Column.BACKLOG,
            support.Column.PROGRESS,
            support.Column.REVIEW,
            support.Column.BLOCKED,
            support.Column.DONE,
        }) do
            -- Leave out the size, the Problem, the outcome or the real size in turn
            local cases = {
                { { "--problem", "x", "--done-when", "a" }, "a size" },
                { { "--size", "1", "--done-when", "a" }, "text under ## Problem" },
                { { "--size", "1", "--problem", "x" }, "Done when outcomes" },
                { { "--size", "unsized", "--problem", "x", "--done-when", "a" }, "a size" },
            }

            -- Refuse each case and name what is missing
            for _, case in ipairs(cases) do
                local args = { "X", "--column", column }
                for _, word in ipairs(case[1]) do
                    args[#args + 1] = word
                end
                local result = cmd_board.run("add", args, backend)
                testing.eq(result.code, 2, column)
                testing.ok(result.message:find(case[2], 1, true), result.message)
            end
        end

        -- Send nothing
        testing.eq(#backend.calls, 0)
    end
)

testing.test("add into Icebox stays free-form", function()
    -- Add a bare Icebox card
    local backend = fake(sample())
    testing.eq(cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend).code, nil)
    testing.eq(backend.calls[1], { "add", "X", support.COLUMN_NAME.ICEBOX, nil, nil })

    -- Add an Icebox card with a loose description
    testing.eq(
        cmd_board.run(
            "add",
            { "X", "--column", support.Column.ICEBOX, "--description", "loose" },
            backend
        ).code,
        nil
    )
    testing.eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.ICEBOX, "loose", nil })
end)

testing.test("missing and backlog_missing count a heading with text, not an empty one", function()
    -- Accept a full text and a scaffold
    testing.eq(board.backlog_missing(V2), {})
    testing.eq(board.backlog_missing(SCAFFOLD), {})

    -- Count a Problem heading with no text as missing
    local empty_problem = table.concat({
        "## Problem",
        "",
        "## Change",
        "c",
        "## Out of scope",
        "o",
    }, "\n")
    testing.eq(board.backlog_missing(empty_problem), {
        "text under ## Problem",
    })

    -- Name the sections a short text lacks
    testing.eq(
        board.backlog_missing(table.concat({ "## Problem", "x" }, "\n")),
        { "## Change", "## Out of scope" }
    )
    testing.eq(board.backlog_missing(nil), { "## Problem", "## Change", "## Out of scope" })

    -- Count outcomes and name an empty Change or Out of scope
    testing.eq(board.missing(V2, 3, 0), {})
    testing.eq(board.missing(V1, 0, 0), { "3 to 7 Done when outcomes" })
    local empty_change = table.concat({
        "## Problem",
        "x",
        "",
        "## Change",
        "",
        "## Out of scope",
        "n",
    }, "\n")
    testing.eq(board.missing(empty_change, 3, 0), {
        board.TEXT_UNDER .. "Change",
    })
    local empty_scope = table.concat({
        "## Problem",
        "x",
        "",
        "## Change",
        "y",
        "",
        "## Out of scope",
        "",
    }, "\n")
    testing.eq(board.missing(empty_scope, 3, 0), {
        board.TEXT_UNDER .. "Out of scope",
    })
    testing.eq(board.missing(V2, 3, 0), {})
end)

testing.test(
    "shapes flags an empty Change or Out of scope and a Change: or Out of scope: line",
    function()
        -- Accept a full text
        testing.eq(board.shapes(V2), {})

        -- Flag an empty Change and an empty Out of scope
        local both_empty = table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "",
            "## Out of scope",
            "",
        }, "\n")
        testing.eq(board.shapes(both_empty), {
            board.TEXT_UNDER .. "Change",
            board.TEXT_UNDER .. "Out of scope",
        })

        -- Flag a Change: line in the Problem
        local misplaced = table.concat({
            "## Problem",
            "x",
            "Change: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n")
        testing.eq(board.shapes(misplaced), {
            board.MISPLACED,
        })

        -- Leave a word that only starts like Change alone
        local lookalike = table.concat({
            "## Problem",
            "Changed: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n")
        testing.eq(board.shapes(lookalike), {})
    end
)

testing.test(
    "move to Ready refuses an empty Change or Out of scope and accepts all three",
    function()
        -- Refuse a text with an empty or misplaced section
        for _, case in ipairs({
            {
                table.concat({
                    "## Problem",
                    "x",
                    "",
                    "## Change",
                    "",
                    "## Out of scope",
                    "n",
                }, "\n"),
                board.TEXT_UNDER .. "Change",
            },
            {
                table.concat({
                    "## Problem",
                    "x",
                    "",
                    "## Change",
                    "y",
                    "",
                    "## Out of scope",
                    "",
                }, "\n"),
                board.TEXT_UNDER .. "Out of scope",
            },
            {
                table.concat({
                    "## Problem",
                    "x",
                    "Change: y",
                    "",
                    "## Change",
                    "c",
                    "",
                    "## Out of scope",
                    "n",
                }, "\n"),
                board.MISPLACED,
            },
            {
                table.concat({
                    "## Problem",
                    "x",
                    "Out of scope: y",
                    "",
                    "## Change",
                    "c",
                    "",
                    "## Out of scope",
                    "n",
                }, "\n"),
                board.MISPLACED,
            },
        }) do
            local card = colored("green")
            card.description = case[1]
            card.outcomes =
                { { id = "s1", name = "a" }, { id = "s2", name = "b" }, { id = "s3", name = "c" } }
            local backend = fake({ card })
            local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find(case[2], 1, true), result.message)
            testing.eq(#backend.calls, 0)
        end

        -- Accept all three sections
        local card = colored("green")
        card.description = V2
        card.outcomes = {
            { id = "s1", name = "a " .. board.JUDGEMENT },
            { id = "s2", name = "b " .. board.JUDGEMENT },
            { id = "s3", name = "c " .. board.JUDGEMENT },
        }
        testing.eq(
            cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code,
            nil
        )
    end
)

---Card descriptions with an empty section or a misplaced line, each with the refusal text it draws
local SHAPE_CASES = {
    {
        table.concat({
            "## Problem",
            "x",
            "",
            "## Change",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.TEXT_UNDER .. "Change",
    },
    {
        table.concat({
            "## Problem",
            "x",
            "Change: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.MISPLACED,
    },
    {
        table.concat({
            "## Problem",
            "x",
            "Out of scope: y",
            "",
            "## Change",
            "c",
            "",
            "## Out of scope",
            "n",
        }, "\n"),
        board.MISPLACED,
    },
}

testing.test("move into In Progress refuses an empty section or a misplaced line", function()
    for _, case in ipairs(SHAPE_CASES) do
        local card = colored("green")
        card.description = case[1]
        card.outcomes = { { id = "s1", name = "a " .. board.JUDGEMENT } }
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find(case[2], 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add to Backlog refuses an empty section or a misplaced line", function()
    for _, case in ipairs({
        { { "--problem", "x", "--change", "c" }, board.TEXT_UNDER .. "Out of scope" },
        { { "--problem", "x", "--out-of-scope", "n" }, board.TEXT_UNDER .. "Change" },
        { { "--description", SHAPE_CASES[2][1] }, board.MISPLACED },
    }) do
        local args = { "X", "--column", support.Column.BACKLOG, "--size", "1", "--done-when", "a" }
        for _, word in ipairs(case[1]) do
            args[#args + 1] = word
        end
        local backend = fake(sample())
        local result = cmd_board.run("add", args, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find(case[2], 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("discard drops a card with an empty section or a misplaced line", function()
    for _, case in ipairs(SHAPE_CASES) do
        local card = colored("green")
        card.description = case[1]
        local backend = fake({ card })
        local result = cmd_board.run("discard", { "cccccccc" }, backend)
        testing.eq(result.message, nil)
        testing.eq(result.output, "discarded cccccccc")
        testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.DONE })
    end
end)

testing.test(
    "move to Backlog refuses a card without a Problem and names what is missing",
    function()
        -- Refuse a loose idea and name the missing Problem
        local card = colored("green")
        card.description = "loose idea"
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("cannot enter Backlog", 1, true), result.message)
        testing.ok(result.message:find("## Problem", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Refuse a scaffold whose Problem is empty
        card.description = SCAFFOLD:gsub("x\n", "")
        result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, fake({ card }))
        testing.eq(result.code, 1)
        testing.ok(result.message:find("text under ## Problem", 1, true), result.message)

        -- Accept a composed description
        card.description = COMPOSED
        card.outcomes = { { id = "s1", name = "a", done = false } }
        testing.eq(
            cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, fake({ card })).code,
            nil
        )
    end
)

testing.test(
    "add to Ready refuses a description without the headings or a Done when item",
    function()
        -- Refuse a Ready description without the headings
        local backend = fake(sample())
        local result = cmd_board.run(
            "add",
            { "X", "--column", support.Column.READY, "--size", "1", "--description", "why" },
            backend
        )
        testing.eq(result.code, 2)
        testing.ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)

        -- Refuse a Ready card with no description and send nothing
        result =
            cmd_board.run("add", { "X", "--column", support.Column.READY, "--size", "1" }, backend)
        testing.eq(result.code, 2)
        testing.eq(#backend.calls, 0)
    end
)

testing.test("add places a bare epic in Ready", function()
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "Big",
        "--epic",
        "--column",
        support.Column.READY,
        "--size",
        "1",
        "--problem",
        "x",
        "--change",
        "y",
        "--out-of-scope",
        "z",
        "--done-when",
        "a bare outcome",
        "--checks",
        "dev test",
    }, backend)
    testing.eq(result.code, nil, result.message)
    testing.eq(backend.opts.epic, true)
    testing.eq(backend.calls[1][3], support.COLUMN_NAME.READY)
end)

testing.test("add --checks gives the card one row per command", function()
    -- Add a card with two checks flags
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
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
        "--checks",
        "dev lint",
        "--checks",
        "dev test",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")

    -- Give the card one row per command
    testing.eq(backend.opts.checks, { "dev lint", "dev test" })

    -- Refuse a blank command and a missing one
    result = cmd_board.run("add", { "X", "--problem", "x", "--checks", "  " }, backend)
    testing.eq(result.code, 2)
    testing.eq(cmd_board.run("add", { "X", "--checks" }, backend).code, 2)
end)

testing.test(
    "add to Ready without a checks row names the missing row, or the missing field",
    function()
        -- Build a Ready card with three outcomes and no checks
        local backend = fake(sample())
        local args = { "X", "--column", support.Column.READY, "--size", "1", "--description", V2 }
        for _, name in ipairs({ "a", "b", "c" }) do
            args[#args + 1] = "--done-when"
            args[#args + 1] = name .. " " .. board.JUDGEMENT
        end

        -- Name the missing row
        local result = cmd_board.run("add", args, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("checks row", 1, true), result.message)
        testing.ok(result.message:find("--checks", 1, true), result.message)

        -- Name the missing field on a board without one
        backend.nofield = true
        result = cmd_board.run("add", args, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("no checks field", 1, true), result.message)
        testing.ok(result.message:find("dev board init", 1, true), result.message)

        -- Refuse a Backlog card with checks on that board
        result = cmd_board.run("add", {
            "X",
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
            "--checks",
            "dev test",
        }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("no checks field", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Still add an Icebox card
        testing.eq(
            cmd_board.run("add", { "X", "--column", support.Column.ICEBOX }, backend).code,
            nil
        )
    end
)

testing.test("move to Ready counts a card with no checks row as missing them", function()
    -- Refuse a card with an empty checks list
    local card = colored("green")
    card.checks = {}
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("has no checks row", 1, true), result.message)

    -- Name the missing field on a board without one
    backend.nofield = true
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("no checks field", 1, true), result.message)
    testing.ok(result.message:find("dev board init", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Still move the card to Icebox
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
end)

local REQUIRED_CONFIG = table.concat({
    "[board.lint]",
    'required = ["dev --remote lint", "dev --remote test"]',
    "",
}, "\n")

local STRICT_CONFIG = table.concat({ "[board.lint]", "strict = true", "" }, "\n")

local function ready_with(config, checks)
    local card = colored("green")
    card.checks = checks
    local backend = fake({ card })
    backend.root = support.sandbox({
        [".dev/config.toml"] = config,
        ["tests/lua/board_test.lua"] = "x\n",
    }, {})
    return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend), backend
end

testing.test("move to Ready refuses a card missing a required row", function()
    -- Refuse a card that lacks a required row
    local result, backend = ready_with(REQUIRED_CONFIG, { "dev --remote lint" })
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find(
            "lacks the required row dev --remote test and cannot enter Ready.",
            1,
            true
        ),
        result.message
    )
    testing.eq(#backend.calls, 0)

    -- Accept a card with every required row, bare or scoped to a file
    result = ready_with(REQUIRED_CONFIG, { "dev --remote lint", "dev --remote test" })
    testing.eq(result.code, nil)
    result = ready_with(
        REQUIRED_CONFIG,
        { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" }
    )
    testing.eq(result.code, nil)

    -- Refuse a row that only starts like the required one
    result = ready_with(REQUIRED_CONFIG, { "dev --remote lint", "dev --remote tests" })
    testing.eq(result.code, 1)
end)

testing.test("move to Ready accepts a no-change card without a required row", function()
    -- Move a card with the given labels to Ready under the required config
    local function ready_with_labels(labels)
        local card = colored("green")
        card.checks = { "dev --remote lint" }
        card.labels = labels
        local backend = fake({ card })
        backend.root = support.sandbox({ [".dev/config.toml"] = REQUIRED_CONFIG }, {})
        return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    end

    -- Accept a no-change card
    testing.eq(ready_with_labels({ board.NO_CHANGE }).code, nil)

    -- Refuse a card without the label
    local result = ready_with_labels({})
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("lacks the required row dev --remote test", 1, true),
        result.message
    )
end)

testing.test("a repo with no required list keeps today's behaviour", function()
    local result = ready_with(STRICT_CONFIG, support.READY_CHECKS)
    testing.eq(result.code, nil)
    result = ready_with("", support.READY_CHECKS)
    testing.eq(result.code, nil)
end)

testing.test("a required setting that is not a list of commands is refused", function()
    -- Refuse a string and name the setting
    local as_string = table.concat({ "[board.lint]", 'required = "dev --remote test"', "" }, "\n")
    local result = ready_with(as_string, { "dev test" })
    testing.eq(result.code, 1)
    testing.eq(
        result.message,
        "The `required` setting of `[board.lint]` must be a list of commands."
    )

    -- Refuse a list of numbers
    local as_numbers = table.concat({ "[board.lint]", "required = [1]", "" }, "\n")
    result = ready_with(as_numbers, { "dev test" })
    testing.eq(result.code, 1)

    -- Refuse a table
    local as_table = table.concat({ "[board.lint.required]", "lint = true", "" }, "\n")
    result = ready_with(as_table, { "dev test" })
    testing.eq(result.code, 1)
end)

local BARE_CONFIG = table.concat({
    "[board.lint]",
    'bare_rows = ["dev --remote test"]',
    "",
}, "\n")

testing.test("move to Ready refuses a card with no bare row", function()
    -- Refuse a card with no bare row
    local result, backend = ready_with(BARE_CONFIG, { "dev --remote lint" })
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("lacks the bare row dev --remote test and", 1, true),
        result.message
    )
    testing.ok(result.message:find("cannot enter Ready.", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Refuse a scoped row where a bare one is required
    result = ready_with(
        BARE_CONFIG,
        { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" }
    )
    testing.eq(result.code, 1)
    testing.ok(result.message:find("does not count", 1, true), result.message)

    -- Accept a scoped row for a command that is only required
    local mixed = table.concat({
        "[board.lint]",
        'required = ["dev --remote test"]',
        'bare_rows = ["dev --remote lint"]',
        "",
    }, "\n")
    result =
        ready_with(mixed, { "dev --remote lint", "dev --remote test -- tests/lua/board_test.lua" })
    testing.eq(result.code, nil)

    -- Accept a card with the bare row
    result = ready_with(BARE_CONFIG, { "dev --remote lint", "dev --remote test" })
    testing.eq(result.code, nil)
end)

testing.test("an epic with open children is refused a move into Ready", function()
    -- Move an epic with the given children to Ready
    local function epic_to_ready(kids)
        local card = colored("green")
        card.epic = kids
        local backend = fake({ card })
        backend.kin = { children = kids }
        return cmd_board.run("move", { "cccccccc", support.Column.READY }, backend), backend
    end

    -- Refuse an epic with open children and name how many
    local result, backend = epic_to_ready({ done = 1, total = 3 })
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.eq(
        result.message,
        "Card cccccccc is an epic and cannot enter Ready. 2 of 3 children are open."
    )

    -- Send no move
    for _, call in ipairs(backend.calls) do
        testing.ok(call[1] ~= "move", "the refused move was sent")
    end

    -- Accept an epic with no open children
    testing.eq(epic_to_ready({ done = 0, total = 0 }).code, nil)
    testing.eq(epic_to_ready({ done = 3, total = 3 }).code, nil)
end)

testing.test("unchanged without bare rows, for an epic and for a card with children", function()
    -- Accept a card under a config with no bare rows
    local result = ready_with(STRICT_CONFIG, support.READY_CHECKS)
    testing.eq(result.code, nil)

    -- Plan an epic whose children are all done
    local card = planned()
    card.checks = { "dev --remote lint" }
    card.epic = { done = 2, total = 2 }
    card.outcomes = { { id = "s1", name = "a", done = false } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }
    backend.root = support.sandbox({ [".dev/config.toml"] = BARE_CONFIG }, {})

    -- Accept the move without a bare row
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.code, nil)
end)

testing.test("a bare_rows that is not a list is refused", function()
    -- Refuse a string and name the setting
    local want = "The `bare_rows` setting of `[board.lint]` must be a list of commands."
    local as_string = table.concat({ "[board.lint]", 'bare_rows = "dev --remote test"', "" }, "\n")
    local result = ready_with(as_string, { "dev test" })
    testing.eq(result.code, 1)
    testing.eq(result.message, want)

    -- Refuse a list of numbers
    local as_numbers = table.concat({ "[board.lint]", "bare_rows = [1]", "" }, "\n")
    result = ready_with(as_numbers, { "dev test" })
    testing.eq(result.code, 1)

    -- Refuse a table
    local as_table = table.concat({ "[board.lint.bare_rows]", "lint = true", "" }, "\n")
    result = ready_with(as_table, { "dev test" })
    testing.eq(result.code, 1)
end)

testing.test("move to Ready refuses an outcome that names no deciding check", function()
    -- Plan a card whose outcomes name their checks in different ways
    local card = planned()
    card.checks = { "dev --remote test", "dev x y" }
    card.outcomes = {
        { id = "s1", name = "A is refused " .. board.CHECK_OPEN .. "remote test)", done = false },
        { id = "s2", name = "B reads well " .. board.JUDGEMENT, done = false },
        { id = "s3", name = "C works", done = false },
        { id = "s4", name = "D works " .. board.CHECK_OPEN .. "nothing)", done = false },
        { id = "s5", name = "E blank " .. board.CHECK_OPEN .. "  )", done = false },
        {
            id = "s6",
            name = "F parens (x) " .. board.CHECK_OPEN .. "dev x y)",
            done = false,
        },
    }

    -- Refuse the move and list the outcomes that name no deciding check
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    testing.eq(result.code, 1)
    testing.ok(result.message:find("names no deciding check", 1, true), result.message)
    testing.ok(result.message:find("C works, D works", 1, true), result.message)
    testing.ok(
        result.message:find("E blank " .. board.CHECK_OPEN .. "  )", 1, true),
        result.message
    )
    testing.eq(result.message:find("A is refused", 1, true), nil)
    testing.eq(result.message:find("F parens", 1, true), nil)

    -- Accept the move once only the deciding outcomes remain
    card.outcomes = { card.outcomes[1], card.outcomes[2], card.outcomes[6] }
    result = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    testing.eq(result.code, nil)
end)

testing.test("move to Ready lets a card with children in without a checks row", function()
    -- Plan a card with finished children and no checks row
    local card = planned()
    card.checks = {}
    card.epic = { done = 2, total = 2 }
    card.outcomes = { { id = "s1", name = "a", done = false } }
    local backend = fake({ card })
    backend.kin = { children = card.epic }

    -- Move the card to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.output, "moved cccccccc to Ready")

    -- Send the move
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.READY })
end)

testing.test("show prints the checks rows under the description", function()
    -- Show a card with two checks rows
    local card = colored("green")
    card.checks = { "dev lint", "dev test" }
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the rows as a block under the description
    local block = table.concat({ "", "", "checks:", "- dev lint", "- dev test", "", "" }, "\n")
    testing.ok(result.output:find(block, 1, true), result.output)

    -- Leave the block out when there are no rows
    card.checks = {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    testing.eq(result.output:find("checks:", 1, true), nil)
end)

testing.test("show prints the allow, tests and files blocks when set", function()
    -- Show a card with checks, allow, tests and files set
    local card = colored("green")
    card.checks = { "dev lint" }
    card.allow = { "test-edits" }
    card.tests = { "one", "two" }
    card.files = { "src/a.rs" }
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the four blocks in order under the description
    local blocks = table.concat({
        "",
        "",
        "checks:",
        "- dev lint",
        "",
        "allow:",
        "- test-edits",
        "",
        "tests:",
        "- one",
        "- two",
        "",
        "files:",
        "- src/a.rs",
        "",
        "",
    }, "\n")
    testing.ok(result.output:find(blocks, 1, true), result.output)

    -- Leave each block out when it is empty
    card.allow, card.tests, card.files = {}, {}, {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    testing.eq(result.output:find("allow:", 1, true), nil)
    testing.eq(result.output:find("tests:", 1, true), nil)
    testing.eq(result.output:find("files:", 1, true), nil)
end)

testing.test("move to Ready refuses a card missing a heading or a Done when item", function()
    -- List descriptions that lack a heading or a Done when item
    local cases = {
        { nil, "## Problem, ## Change, ## Out of scope, 3 to 7 Done when outcomes" },
        {
            table.concat({
                "## Problem",
                "x",
                "",
                "## Change",
                "y",
                "",
                "## Done when",
                "- [ ] z",
            }, "\n"),
            "## Out of scope",
        },
        {
            table.concat({
                "## Problem",
                "x",
                "",
                "## Change",
                "y",
                "",
                "## Out of scope",
                "n",
                "",
                "## Done when",
                "soon",
            }, "\n"),
            "3 to 7 Done when outcomes",
        },
        {
            table.concat({
                "## Problem",
                "- [ ] a",
                "",
                "## Change",
                "y",
                "",
                "## Out of scope",
                "n",
                "",
                "## Done when",
                "",
            }, "\n"),
            "3 to 7 Done when outcomes",
        },
    }

    -- Refuse each one and name what is missing
    for _, case in ipairs(cases) do
        local card = colored("green")
        card.description = case[1]
        card.outcomes = {}
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find(case[2], 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end

    -- Refuse a text whose only outcomes are ticked boxes in the description
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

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

testing.test("move to Ready counts 3 to 7 outcomes and refuses a card with none", function()
    for _, count in ipairs({ 3, 5, 7 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count, 0, " " .. board.JUDGEMENT)
        testing.eq(
            cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card })).code,
            nil
        )
    end
    for _, count in ipairs({ 0, 2, 8 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("card format v4", 1, true), result.message)
        testing.ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("an epic with 1 to 3 outcomes enters Ready", function()
    for _, count in ipairs({ 1, 2, 3 }) do
        local card = colored("green")
        card.description = V2
        card.epic = { done = 2, total = 2 }
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        testing.eq(
            cmd_board.run("move", { "cccccccc", support.Column.READY }, backend).code,
            nil,
            count
        )
        testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.READY })
    end
end)

testing.test("an epic with no outcomes or more than 3 is refused with the epic rule", function()
    for _, count in ipairs({ 0, 4, 7 }) do
        local card = colored("green")
        card.description = V2
        card.epic = { done = 2, total = 2 }
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("1 to 3 Done when outcomes for an epic", 1, true),
            result.message
        )
        if count > 0 then
            testing.ok(result.message:find("not " .. count, 1, true), result.message)
        end
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the refused move was sent")
        end
    end
end)

testing.test("a card without children is still held to 3 to 7 outcomes at Ready", function()
    for _, count in ipairs({ 1, 2, 8 }) do
        local card = colored("green")
        card.description = V2
        card.outcomes = outcomes(count)
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
        testing.eq(result.message:find("epic", 1, true), nil, result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("add --done-when hands the outcomes to the backend and checks them", function()
    -- Hand two outcomes to the backend
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A works",
        "--done-when",
        "B works",
    }, backend)
    testing.eq(result.output, "added cccccccc Backlog")
    testing.eq(backend.opts.outcomes, { "A works", "B works" })

    -- Refuse a blank outcome, a missing one and eight of them
    testing.eq(cmd_board.run("add", { "X", "--problem", "x", "--done-when", " " }, backend).code, 2)
    testing.eq(cmd_board.run("add", { "X", "--done-when" }, backend).code, 2)
    local many = { "X", "--problem", "x" }
    for i = 1, 8 do
        many[#many + 1] = "--done-when"
        many[#many + 1] = "o" .. i
    end
    testing.eq(cmd_board.run("add", many, backend).code, 2)

    -- Check a Ready card's outcomes for count and a deciding check
    local ready = {
        "X",
        "--column",
        support.Column.READY,
        "--size",
        "1",
        "--description",
        V2,
        "--checks",
        "dev test",
        "--done-when",
        "a " .. board.JUDGEMENT,
        "--done-when",
        "b " .. board.JUDGEMENT,
    }
    result = cmd_board.run("add", ready, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("3 to 7 Done when outcomes", 1, true), result.message)
    ready[#ready + 1] = "--done-when"
    ready[#ready + 1] = "c"
    result = cmd_board.run("add", ready, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("These outcomes lack one: c", 1, true), result.message)
    ready[#ready] = "c " .. board.CHECK_OPEN .. "dev test)"
    testing.eq(cmd_board.run("add", ready, backend).code, nil)

    -- Warn about a path in an outcome and still write
    result = cmd_board.run("add", {
        "X",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "see src/a.lua",
    }, backend)
    testing.eq(
        result.warnings,
        { "Card prose holds a path: src/a.lua. The write still went through." }
    )
end)

testing.test("show lists the outcomes with their ticks, and ls adds a done column", function()
    -- Show a card with one of three outcomes ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    local block = table.concat({
        "",
        "",
        "done when:",
        "- [x] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
        "",
        "",
    }, "\n")
    testing.ok(result.output:find(block, 1, true), result.output)

    -- Add a done column to the listing
    result = cmd_board.run("ls", {}, fake({ card }))
    testing.eq(result.output, "cccccccc  Backlog  x  -  1/3  Card")

    -- Leave the column out for a card with no outcomes
    local plain = colored("green")
    plain.outcomes = {}
    testing.eq(cmd_board.run("ls", {}, fake({ plain })).output, "cccccccc  Backlog  x  -  Card")
end)

testing.test("show prints the done when block once and only when a card has outcomes", function()
    -- Count the matches of a pattern in a text
    local function count(text, needle)
        local n = 0
        for _ in text:gmatch(needle) do
            n = n + 1
        end
        return n
    end

    -- Show a card whose description already holds a checklist
    local checklist = table.concat({
        "## Problem",
        "why",
        "",
        "## Done when",
        "- [ ] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
    }, "\n")
    local card = colored("green")
    card.description = checklist
    card.outcomes = outcomes(3, 1)
    local result = cmd_board.run("show", { "cccccccc" }, fake({ card }))

    -- Print the done when block once, ahead of the ticks
    local ticked = table.concat({ "## Problem", "why", "", "done when:", "- [x] Outcome 1" }, "\n")
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
    testing.eq(count(result.output, "[Dd]one when"), 1, result.output)
    testing.ok(result.output:find(ticked, 1, true), result.output)

    -- Print it once for a description that is only a checklist
    card.description = table.concat({
        "## Done when",
        "- [ ] Outcome 1",
        "- [ ] Outcome 2",
        "- [ ] Outcome 3",
    }, "\n")
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    local bare = table.concat({ "", "", "no description", "", "done when:", "" }, "\n")
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
    testing.ok(result.output:find(bare, 1, true), result.output)

    -- Leave the block out for a card with no outcomes
    card.description = checklist
    card.outcomes = {}
    result = cmd_board.run("show", { "cccccccc" }, fake({ card }))
    testing.eq(count(result.output, "done when:"), 0, result.output)
    testing.eq(count(result.output, "## Done when"), 1, result.output)
    testing.eq(count(result.output, "Outcome 1"), 1, result.output)
end)

testing.test("outcome appends, rewords, ticks and unticks by number", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Append a fourth outcome
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth works" }, backend)
    testing.eq(result.output, "outcome cccccccc 4 added")
    testing.eq(backend.calls[1], { "add_outcome", ID_C, "Fourth works", nil })

    -- Reword the second outcome with a reason
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[2], { "set_outcome", ID_C, "s2", { name = "New words" }, nil })

    -- Tick the second outcome
    result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(result.output, "outcome cccccccc 2 ticked")
    testing.eq(backend.calls[4], { "set_outcome", ID_C, "s2", { done = true }, nil })

    -- Untick the first outcome
    result = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
    testing.eq(result.output, "outcome cccccccc 1 unticked")
    testing.eq(backend.calls[5], { "set_outcome", ID_C, "s1", { done = false }, nil })
end)

testing.test("outcome rename clears its tick", function()
    -- Give a card three outcomes with the first ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Reword the ticked outcome
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.output, "outcome cccccccc 1 reworded, tick cleared")
    testing.eq(
        backend.calls[1],
        { "set_outcome", ID_C, "s1", { name = "New words", done = false }, nil }
    )
    testing.eq(backend.calls[2], {
        "note",
        ID_C,
        "Renamed outcome 1 from: "
            .. outcomes(3, 1)[1].name
            .. " to: New words"
            .. " Reason: it was vague The tick was cleared.",
        { kind = "decision" },
    })

    -- Reword an unticked outcome and leave its tick alone
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "Other words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[3], { "set_outcome", ID_C, "s2", { name = "Other words" }, nil })
end)

testing.test("outcome refuses more than one text argument", function()
    -- Give a card three outcomes with one ticked
    local card = colored("green")
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Refuse an append of two words
    local result = cmd_board.run("outcome", { "cccccccc", "Fourth", "works" }, backend)
    testing.eq(result.code, 2)
    testing.ok(result.message:find("run outcome once per outcome", 1, true), result.message)

    -- Refuse a rename of two words
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New", "words", "--reason", "it was vague" },
        backend
    )
    testing.eq(result.code, 2)
    testing.ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("a plain move from Review to Verify is refused", function()
    -- Give a Review card an open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move and name the verifier's tick
    testing.eq(result.code, 1)
    testing.ok(result.message:find("cannot move to Verify from Review", 1, true), result.message)
    testing.ok(
        result.message:find("verifier's tick of its last open outcome", 1, true),
        result.message
    )
    testing.eq(#backend.calls, 0)
end)

testing.test("move from Review to Verify is allowed when every outcome is ticked", function()
    -- Give a Review card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 2)
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Send the move
    testing.eq(result.message, nil)
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("move to Verify is refused when a card has no outcomes", function()
    -- Give a Review card no outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = {}
    local backend = fake({ card })

    -- Move it to Verify
    local result = cmd_board.run("move", { "cccccccc", support.Column.VERIFY }, backend)

    -- Refuse the move
    testing.eq(result.code, 1)
    testing.ok(result.message:find("lacks Done when outcomes", 1, true), result.message)
end)

testing.test("ticking the last open outcome moves the card to Verify", function()
    -- Give a Review card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Tick the open outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(
        result.output,
        table.concat({ "outcome cccccccc 2 ticked", "moved cccccccc to Verify" }, "\n")
    )

    -- Send the tick and then the move
    testing.eq(backend.calls[1], { "set_outcome", ID_C, "s2", { done = true }, nil })
    testing.eq(backend.calls[2], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("moving an all-ticked card to Review carries it on to Verify", function()
    -- Give an In Progress card every outcome ticked
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 2)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print both moves and send both
    testing.eq(result.message, nil)
    testing.eq(
        result.output,
        table.concat({ "moved cccccccc to Review", "moved cccccccc to Verify" }, "\n")
    )
    testing.eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.REVIEW })
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.VERIFY, nil })
end)

testing.test("moving a card with an open outcome to Review leaves it in Review", function()
    -- Give an In Progress card one open outcome
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 1)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Print one move and send one
    testing.eq(result.message, nil)
    testing.eq(result.output, "moved cccccccc to Review")
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("a refused carry to Verify names the move and leaves the card in Review", function()
    -- Give an In Progress card every outcome ticked and a backend that refuses Verify
    local card = colored("green")
    card.column = support.COLUMN_NAME.PROGRESS
    card.outcomes = outcomes(2, 2)
    card.claimant = "project-run/a"
    local backend = fake({ card })
    local move = backend.move
    function backend:move(id, column, opts)
        if column == support.COLUMN_NAME.VERIFY then
            return false, "The board has no Verify column."
        end
        return move(self, id, column, opts)
    end

    -- Move it to Review
    local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

    -- Refuse with the second move named
    testing.eq(result.code, 1)
    testing.ok(
        result.message:find("Moved cccccccc to Review, but the move to Verify failed.", 1, true),
        result.message
    )
    testing.eq(backend.calls[#backend.calls], { "move", ID_C, support.COLUMN_NAME.REVIEW })
end)

testing.test("a refused move to Verify writes the missing column from its reason", function()
    -- Give a Review card one open outcome and a board with no Verify column
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })
    function backend:move()
        return nil, nil, board.MoveReason.NO_COLUMN
    end

    -- Tick the open outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)

    -- Name the missing column in the message
    testing.eq(
        result.message,
        "Outcome cccccccc 2 ticked, but the move to Verify failed. "
            .. "The board has no Verify column. Run `dev board init`."
    )
end)

testing.test("a tick that leaves an outcome open keeps the card in Review", function()
    -- Give a Review card two open outcomes
    local card = colored("green")
    card.column = support.COLUMN_NAME.REVIEW
    card.outcomes = outcomes(3, 1)
    local backend = fake({ card })

    -- Tick one of them
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "2" }, backend)
    testing.eq(result.output, "outcome cccccccc 2 ticked")

    -- Send only the tick
    testing.eq(#backend.calls, 1)
end)

testing.test(
    "outcome refuses text that holds a flag or is only a number, and accepts a sentence",
    function()
        -- Give a card three open outcomes
        local card = colored("green")
        card.outcomes = outcomes(3)
        local backend = fake({ card })

        -- Refuse text that holds a flag
        local result = cmd_board.run("outcome", { "cccccccc", "1", "--tick" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--tick", 1, true), result.message)
        testing.eq(cmd_board.run("outcome", { "cccccccc", "2", "--untick" }, backend).code, 2)
        testing.eq(cmd_board.run("outcome", { "cccccccc", "Fix", "--convert" }, backend).code, 2)

        -- Refuse text that is only a number and name the tick flag
        result = cmd_board.run("outcome", { "cccccccc", "2" }, backend)
        testing.eq(result.code, 2)
        testing.ok(result.message:find("--tick 2", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Append a sentence that mentions a flag
        result =
            cmd_board.run("outcome", { "cccccccc", "Use --tick 2 to mark an outcome." }, backend)
        testing.eq(result.output, "outcome cccccccc 4 added")
        testing.eq(
            backend.calls[1],
            { "add_outcome", ID_C, "Use --tick 2 to mark an outcome.", nil }
        )
    end
)

testing.test("the outcome hints are full sentences", function()
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })
    for _, args in ipairs({
        { "cccccccc", "1", "--tick" },
        { "cccccccc", "Fix", "--convert" },
        { "cccccccc", "2" },
    }) do
        local message = cmd_board.run("outcome", args, backend).message
        testing.ok(message:find("^%u"), message)
        testing.ok(message:find("%.$"), message)
        testing.eq(message:find(";", 1, true), nil)
    end
end)

testing.test("outcome refuses an append whose first word starts with --", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text that starts with a flag
    local result = cmd_board.run("outcome", { "cccccccc", "--as", "dotfiles/verifier/x" }, backend)

    -- Refuse it and send nothing
    testing.eq(result.code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome appends text that holds -- after its first word", function()
    -- Give a card three open outcomes
    local card = colored("green")
    card.outcomes = outcomes(3)
    local backend = fake({ card })

    -- Append text with -- after its first word
    local result = cmd_board.run("outcome", { "cccccccc", "Pass -- as a word" }, backend)

    -- Keep the whole text
    testing.eq(result.output, "outcome cccccccc 4 added")
    testing.eq(backend.calls[1], { "add_outcome", ID_C, "Pass -- as a word", nil })
end)

testing.test("outcome refuses an N past the last outcome and a bad N", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse an N past the last outcome
    local result = cmd_board.run("outcome", { "cccccccc", "--tick", "3" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("The card has 2 outcomes. There is no outcome 3.", 1, true))
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "9", "x", "--reason", "y" }, backend).code,
        1
    )

    -- Refuse an N that is not a positive whole number
    for _, word in ipairs({ "0", "-1", "x", "1.5" }) do
        testing.eq(cmd_board.run("outcome", { "cccccccc", "--tick", word }, backend).code, 2)
    end

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename without --reason is refused and changes nothing", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a rename with no reason and name the flag
    local result = cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New" }, backend)
    testing.eq(result.code, 2)
    testing.ok(
        result.message:find("The --rename flag needs --reason TEXT.", 1, true),
        result.message
    )

    -- Refuse a reason with no text and a rename with no new words
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason" }, backend).code,
        2
    )
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "--reason", "why" }, backend).code,
        2
    )

    -- Send nothing
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename names --reason when its reason is not quoted", function()
    -- Give a card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Rename one with a reason of two unquoted words
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New", "--reason", "too", "vague" },
        backend
    )

    -- Refuse it, name the flag and send nothing
    testing.eq(result.code, 2)
    testing.ok(result.message:find("--reason flag each take one argument", 1, true), result.message)
    testing.ok(result.message:find("Quote an outcome or a reason", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome --rename ends the new text at the first --reason", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Rename one with a reason that quotes the flag
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "1", "New", "--reason", "use --reason flag" },
        backend
    )

    -- Expect the new text to stop at the flag and the reason to keep it
    testing.eq(result.output, "outcome cccccccc 1 reworded")
    testing.eq(backend.calls[1], { "set_outcome", ID_C, "s1", { name = "New" }, nil })
    testing.ok(backend.calls[2][3]:find("Reason: use --reason flag", 1, true), backend.calls[2][3])
end)

testing.test("outcome --tick with a name writes the dev-tick record as a status note", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Tick the second outcome as a named verifier
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )

    -- Expect a status note that names the verifier and the outcome
    testing.eq(result.code, nil)
    testing.eq(backend.calls[2], {
        "note",
        ID_C,
        "dev-tick: by=dotfiles/verifier outcome=2",
        { kind = "status" },
    })
end)

testing.test("outcome --tick says the outcome was ticked when its record fails", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Tick an outcome and expect the failure to say it was ticked
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.ok(
        result.message:find("was ticked, but its tick record failed", 1, true),
        result.message
    )

    -- Fail the note with a different error and expect the same refusal
    function backend:note()
        return nil, "Pomb answered 500."
    end
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
end)

testing.test("a failed tick record prints the board message once", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Tick an outcome so its record fails
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--tick", "2", "--as", "dotfiles/verifier" },
        backend
    )

    -- Expect the board message to appear once in the refusal
    testing.eq(
        result.message,
        "Outcome "
            .. card.id:sub(1, board.MIN_PREFIX)
            .. " 2 was ticked, but its tick record failed. Board unavailable: cannot reach pomb."
    )
end)

testing.test("outcome --convert writes a dev-tick record for each outcome it ticks", function()
    -- Give a green card a ticked description and a backend that records added outcomes
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    local backend = fake({ card })
    local add = backend.add_outcome
    function backend:add_outcome(id, text, fence)
        card.outcomes[#card.outcomes + 1] = { id = "s" .. (#card.outcomes + 1), name = text }
        return add(self, id, text, fence)
    end

    -- Convert the description into outcomes as a named verifier
    local result =
        cmd_board.run("outcome", { "cccccccc", "--convert", "--as", "dotfiles/verifier" }, backend)
    testing.eq(result.code, nil, result.message)

    -- Collect the notes the conversion wrote and expect one tick record
    local notes = {}
    for _, call in ipairs(backend.calls) do
        if call[1] == "note" then
            notes[#notes + 1] = call[3]
        end
    end
    testing.eq(notes, { "dev-tick: by=dotfiles/verifier outcome=1" })
end)

testing.test("outcome --rename names the old text and the reason when the note fails", function()
    -- Give a green card a backend that cannot write notes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local old = card.outcomes[2].name
    local backend = fake({ card })
    function backend:note()
        return nil, "Board unavailable: cannot reach pomb."
    end

    -- Rename an outcome and expect the failure to name the old text and the reason
    local result =
        cmd_board.run("outcome", { "cccccccc", "--rename", "2", "New", "--reason", "why" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.unqueued, true)
    testing.ok(result.message:find("was renamed, but the note failed", 1, true), result.message)
    testing.ok(
        result.message:find(old, 1, true) and result.message:find("why", 1, true),
        result.message
    )

    -- Refuse a rename whose reason is blank
    result =
        cmd_board.run("outcome", { "cccccccc", "--rename", "1", "New", "--reason", " " }, backend)
    testing.eq(result.code, 2)
end)

testing.test(
    "outcome --rename posts one decision note with the old text, the new text and the reason",
    function()
        -- Give a green card two outcomes
        local card = colored("green")
        card.outcomes = outcomes(2)
        local old = card.outcomes[2].name
        local backend = fake({ card })

        -- Rename one with a reason
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--rename", "2", "New words", "--reason", "it was vague" },
            backend
        )

        -- Expect one decision note that carries the old text, the new text and the reason
        testing.eq(result.output, "outcome cccccccc 2 reworded")
        testing.eq(#backend.calls, 2)
        testing.eq(backend.calls[2], {
            "note",
            ID_C,
            "Renamed outcome 2 from: " .. old .. " to: New words Reason: it was vague",
            { kind = "decision" },
        })
    end
)

testing.test("outcome refuses missing arguments, blank text and a missing card", function()
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })
    testing.eq(cmd_board.run("outcome", { "cccccccc" }, backend).code, 2)
    testing.eq(cmd_board.run("outcome", { "cccccccc", "--tick" }, backend).code, 2)
    testing.eq(cmd_board.run("outcome", { "cccccccc", "--tick", "1", "2" }, backend).code, 2)
    testing.eq(cmd_board.run("outcome", { "cccccccc", "--rename", "1" }, backend).code, 2)
    testing.eq(cmd_board.run("outcome", { "cccccccc", "   " }, backend).code, 2)
    testing.eq(cmd_board.run("outcome", { "deadbeef", "x" }, backend).code, 1)
    testing.eq(#backend.calls, 0)
end)

testing.test(
    "a claimant cannot tick its card's outcome, another name can, and untick stays open",
    function()
        -- Give a green card two outcomes and a claimant
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.claimant = "project-run/a"
        local backend = fake({ card })

        -- Refuse a tick by the claimant
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--as", "project-run/a" },
            backend
        )
        testing.eq(result.code, 1)
        testing.ok(result.message:find("claimed by project-run/a", 1, true), result.message)
        testing.eq(#backend.calls, 0)

        -- Accept a tick by another name
        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--tick", "1", "--as", "project-run/b" },
            backend
        )
        testing.eq(result.output, "outcome cccccccc 1 ticked by project-run/b")
        testing.eq(backend.calls[1], { "set_outcome", ID_C, "s1", { done = true }, nil })

        -- Leave untick open to anyone
        result = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
        testing.eq(result.output, "outcome cccccccc 1 unticked")
    end
)

local function as_agent(name, run)
    local previous = dev_os.getenv("DEV_AGENT") or ""
    dev_os.setenv("DEV_AGENT", name)
    local ok, err = pcall(run)
    dev_os.setenv("DEV_AGENT", previous)
    assert(ok, err)
end

local function writes(backend)
    local calls = {}
    for _, call in ipairs(backend.calls) do
        if call[1] ~= "comments" then
            calls[#calls + 1] = call
        end
    end
    return calls
end

testing.test("size unsized is refused on a needs:human card for an agent", function()
    local cards = sample()
    cards[3].column = support.COLUMN_NAME.ICEBOX
    cards[3].labels = { board.NEEDS_HUMAN }
    local backend = fake(cards)
    as_agent("dotfiles/implementer/95f0e009", function()
        local result = cmd_board.run("size", { "cccccccc", "unsized" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find(board.NEEDS_HUMAN, 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end)
end)

testing.test("size 2 succeeds on a needs:human card in Blocked and Icebox", function()
    for _, column in ipairs({ support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.ICEBOX }) do
        local cards = sample()
        cards[3].column = column
        cards[3].labels = { board.NEEDS_HUMAN }
        local backend = fake(cards)
        as_agent("dotfiles/implementer/95f0e009", function()
            local result = cmd_board.run("size", { "cccccccc", "2" }, backend)
            testing.eq(result.output, "sized cccccccc 2")
            testing.eq(backend.calls[#backend.calls], { "set_size", ID_C, "green", nil })
        end)
    end
end)

testing.test("outcome delete refuses a name that is not a lead", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Try the delete as names that are not leads
    for _, name in ipairs({ "dotfiles/implementer/95f0e009/1", "project-run/a" }) do
        as_agent(name, function()
            local result =
                cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason", "x" }, backend)
            testing.eq(result.code, 1)
            testing.ok(
                result.message:find("Only the lead deletes an outcome", 1, true),
                result.message
            )
            testing.ok(result.message:find(name, 1, true), result.message)
        end)
    end

    -- Expect no write to reach the board
    testing.eq(#backend.calls, 0)
end)

testing.test("outcome delete by a lead notes the reason and the text", function()
    for _, column in ipairs({
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.ICEBOX,
    }) do
        -- Give a card in an open column three outcomes
        local card = colored("green")
        card.column = column
        card.outcomes = outcomes(3)
        local backend = fake({ card })

        -- Delete the middle outcome as a lead
        as_agent(LEAD, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--delete", "2", "--reason", "never", "achievable" },
                backend
            )
            testing.eq(result.output, "outcome cccccccc 2 deleted")
        end)

        -- Expect the delete and a decision note with the reason and the old text
        local calls = writes(backend)
        testing.eq(calls[1], { "delete_outcome", ID_C, "s2", nil })
        testing.eq(
            calls[2][3],
            "Deleted outcome 2: " .. card.outcomes[2].name .. " Reason: never achievable"
        )
        testing.eq(calls[2][4], { kind = "decision" })
    end
end)

testing.test(
    "outcome --delete names the deleted text and the reason when the note fails",
    function()
        local card = colored("green")
        card.column = support.COLUMN_NAME.BACKLOG
        card.outcomes = outcomes(2)
        local deleted = card.outcomes[2].name
        local backend = fake({ card })
        function backend:note()
            return nil, "Board unavailable: cannot reach pomb."
        end
        as_agent(LEAD, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--delete", "2", "--reason", "never achievable" },
                backend
            )
            testing.eq(result.code, 1)
            testing.eq(result.unqueued, true)
            testing.ok(
                result.message:find("was deleted, but the note failed", 1, true),
                result.message
            )
            testing.ok(result.message:find(deleted, 1, true), result.message)
            testing.ok(result.message:find("never achievable", 1, true), result.message)
        end)
    end
)

do
    local function delete_in(backend, id)
        local result
        as_agent(LEAD, function()
            result = cmd_board.run(
                "outcome",
                { id, "--delete", "1", "--reason", "never", "achievable" },
                backend
            )
        end)
        return result
    end

    local function card_in(column)
        local card = colored("green")
        card.column = column
        card.outcomes = outcomes(2)
        return card
    end

    local LOCKED_COLUMNS = {
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
    }

    local function locked_fake(column, locked)
        local backend = fake({ card_in(column) })
        backend.locked = locked or LOCKED_COLUMNS
        return backend
    end

    local function outcome_run(backend, args)
        local result
        as_agent(LEAD, function()
            result = cmd_board.run("outcome", args, backend)
        end)
        return result
    end

    local function refused_in_locked(result, column)
        testing.eq(result.code, 1)
        testing.ok(result.message:find(column, 1, true), result.message)
        testing.ok(result.message:find("locks outcomes", 1, true), result.message)
        testing.ok(result.message:find("Move the card to Backlog first", 1, true), result.message)
        testing.eq(result.unqueued, true)
    end

    testing.test("an outcome add in a locked column is refused with the column named", function()
        for _, column in ipairs(LOCKED_COLUMNS) do
            local backend = locked_fake(column)
            refused_in_locked(outcome_run(backend, { "cccccccc", "A new outcome" }), column)
            testing.eq(#writes(backend), 0)
            backend = locked_fake(column)
            refused_in_locked(outcome_run(backend, { "cccccccc", "--convert" }), column)
            testing.eq(#writes(backend), 0)
        end
    end)

    testing.test("outcome rename and delete in a locked column are refused", function()
        for _, column in ipairs(LOCKED_COLUMNS) do
            -- Lock the column
            local backend = locked_fake(column)

            -- Refuse a rename
            local renamed =
                outcome_run(backend, { "cccccccc", "--rename", "1", "New", "--reason", "why" })
            refused_in_locked(renamed, column)
            testing.ok(renamed.message:find("rename is refused", 1, true), renamed.message)

            -- Refuse a delete and expect no write
            refused_in_locked(delete_in(backend, "cccccccc"), column)
            testing.eq(#writes(backend), 0)
        end
    end)

    testing.test("outcome add rename and delete work in an unlocked column", function()
        for _, column in ipairs({
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.BLOCKED,
            "QA",
        }) do
            -- Put the card in an unlocked column
            local backend = locked_fake(column)

            -- Add an outcome
            testing.eq(
                outcome_run(backend, { "cccccccc", "A new outcome" }).output,
                "outcome cccccccc 3 added"
            )

            -- Rename an outcome
            testing.eq(
                outcome_run(backend, { "cccccccc", "--rename", "1", "New", "--reason", "why" }).output,
                "outcome cccccccc 1 reworded"
            )

            -- Delete an outcome
            testing.eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
        end
    end)

    testing.test("outcome tick and untick work in every column", function()
        for _, column in ipairs({
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.PROGRESS,
            support.COLUMN_NAME.REVIEW,
            support.COLUMN_NAME.VERIFY,
            support.COLUMN_NAME.RELEASE,
        }) do
            -- Put the card in the column
            local backend = locked_fake(column)

            -- Tick an outcome
            local ticked = cmd_board.run("outcome", { "cccccccc", "--tick", "1" }, backend)
            testing.eq(ticked.output, "outcome cccccccc 1 ticked", column)

            -- Untick it again
            local unticked = cmd_board.run("outcome", { "cccccccc", "--untick", "1" }, backend)
            testing.eq(unticked.output, "outcome cccccccc 1 unticked", column)
        end
    end)

    testing.test("outcome change reads the board's lock on its own column names", function()
        -- Name the columns the board locks
        local custom = "Next"
        local cased = "Parked"

        -- Refuse a delete in each locked column, whatever its case
        for _, column in ipairs({ custom, cased:lower(), "QA" }) do
            local backend = locked_fake(column, { custom, cased, "QA" })
            refused_in_locked(delete_in(backend, "cccccccc"), column)
            testing.eq(#writes(backend), 0)
        end

        -- Allow a delete in a column the board does not lock
        local backend = locked_fake(support.COLUMN_NAME.READY, { custom })
        testing.eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
    end)

    testing.test("outcome change refuses when the board's columns cannot be read", function()
        -- Give a Backlog card a board whose columns cannot be read
        local backend = locked_fake(support.COLUMN_NAME.BACKLOG)
        function backend:columns()
            return nil, "pomb is down"
        end

        -- Add an outcome and expect the refusal to carry the board's message
        local result = outcome_run(backend, { "cccccccc", "A new outcome" })
        testing.eq(result.code, 1)
        testing.ok(result.message:find("pomb is down", 1, true), result.message)

        -- Expect no write
        testing.eq(#writes(backend), 0)
    end)

    testing.test("outcome delete is allowed in Blocked and Backlog", function()
        for _, column in ipairs({
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.ICEBOX,
        }) do
            local backend = fake({ card_in(column) })
            testing.eq(delete_in(backend, "cccccccc").output, "outcome cccccccc 1 deleted")
            local calls = writes(backend)
            testing.eq(calls[1], { "delete_outcome", ID_C, "s1", nil })
            testing.eq(calls[2][4], { kind = "decision" })
        end
    end)
end

testing.test("outcome delete by a lead needs a reason", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a lead's delete that has no usable reason
    as_agent(LEAD, function()
        testing.eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1" }, backend).code, 2)
        testing.eq(
            cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason" }, backend).code,
            2
        )
        testing.eq(
            cmd_board.run("outcome", { "cccccccc", "--delete", "1", "--reason", "  " }, backend).code,
            2
        )
    end)

    -- Refuse the same delete from a name that is not a lead
    as_agent("dotfiles/implementer/95f0e009/1", function()
        testing.eq(cmd_board.run("outcome", { "cccccccc", "--delete", "1" }, backend).code, 2)
    end)

    -- Expect no write
    testing.eq(#backend.calls, 0)
end)

testing.test(
    "outcome --delete by a lead needs a number, and a bad number deletes nothing",
    function()
        -- Give a green card two outcomes
        local card = colored("green")
        card.outcomes = outcomes(2)
        local backend = fake({ card })

        -- Refuse a delete with no number, a stray word or a number past the last outcome
        as_agent(LEAD, function()
            testing.eq(cmd_board.run("outcome", { "cccccccc", "--delete" }, backend).code, 2)
            testing.eq(
                cmd_board.run("outcome", { "cccccccc", "--delete", "1", "why" }, backend).code,
                2
            )
            testing.eq(
                cmd_board.run("outcome", { "cccccccc", "--delete", "3", "--reason", "x" }, backend).code,
                1
            )
        end)

        -- Expect nothing deleted
        testing.eq(#writes(backend), 0)
    end
)

testing.test("the claimant cannot delete an outcome under any name it is given", function()
    -- Give a green card two outcomes and a claimant
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Refuse a delete under the claimant's name and accept it under another
    as_agent(LEAD, function()
        local result = cmd_board.run(
            "outcome",
            { "cccccccc", "--delete", "1", "--reason", "x", "--as", "project-run/a" },
            backend
        )
        testing.eq(result.code, 1)
        testing.ok(result.message:find("claimed by project-run/a", 1, true), result.message)
        testing.ok(result.message:find("Pass the change back", 1, true), result.message)
        only_comment_reads(backend)

        result = cmd_board.run(
            "outcome",
            { "cccccccc", "--delete", "1", "--reason", "x", "--as", "project-run/b" },
            backend
        )
        testing.eq(result.output, "outcome cccccccc 1 deleted")
    end)
end)

local PLANNER = "dotfiles/planner"

do
    local function claimed_card()
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.claimant = "dotfiles/implementer/a"
        return card
    end

    testing.test("planner edit on a claimed card is refused", function()
        local backend = fake({ claimed_card() })
        as_agent(PLANNER, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            testing.eq(result.code, 1)
            testing.ok(
                result.message:find("claimed by dotfiles/implementer/a", 1, true),
                result.message
            )
            testing.ok(result.message:find("Move the card to Backlog", 1, true), result.message)
            only_comment_reads(backend)
        end)
    end)

    testing.test("planner checks on a claimed card is refused", function()
        local backend = fake({ claimed_card() })
        as_agent(PLANNER, function()
            local result = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
            testing.eq(result.code, 1)
            testing.ok(
                result.message:find("claimed by dotfiles/implementer/a", 1, true),
                result.message
            )
            only_comment_reads(backend)
        end)
    end)

    ---The allow, tests and files edits, each a subcommand with its card and one argument.
    local GUARD_EDITS = {
        { "allow", { "cccccccc", "ci-edits" } },
        { "tests", { "cccccccc", "one_test" } },
        { "files", { "cccccccc", "src/a.rs" } },
    }

    testing.test("a claimed card refuses allow, tests and files from its claimant", function()
        for _, edit in ipairs(GUARD_EDITS) do
            local backend = fake({ claimed_card() })
            as_agent("dotfiles/implementer/a", function()
                local result = cmd_board.run(edit[1], edit[2], backend)
                testing.eq(result.code, 1)
                testing.ok(
                    result.message:find("claimed by dotfiles/implementer/a", 1, true),
                    result.message
                )
                only_comment_reads(backend)
            end)
        end
    end)

    testing.test("a claimed card refuses allow, tests and files from a non-lead name", function()
        for _, edit in ipairs(GUARD_EDITS) do
            local backend = fake({ claimed_card() })
            as_agent(PLANNER, function()
                local result = cmd_board.run(edit[1], edit[2], backend)
                testing.eq(result.code, 1)
                testing.ok(result.message:find("Only the lead may", 1, true), result.message)
                only_comment_reads(backend)
            end)
        end
    end)

    testing.test("an unclaimed card still takes allow, tests and files edits", function()
        for _, edit in ipairs(GUARD_EDITS) do
            local backend = fake({ colored("green") })
            as_agent(PLANNER, function()
                local result = cmd_board.run(edit[1], edit[2], backend)
                testing.eq(result.code, nil, result.message)
                testing.eq(backend.calls[#backend.calls][1], "set_field")
            end)
        end
    end)

    testing.test("lead edits a claimed card", function()
        local backend = fake({ claimed_card() })
        as_agent(LEAD, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            testing.eq(result.code, nil)
            testing.eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
        end)
    end)

    local function backend_with_released_claim(name, claimant)
        local card = colored("green")
        card.claimant = claimant
        card.outcomes = outcomes(2)
        local backend = fake({ card })
        backend.listed = {
            { id = COMMENT_1, who = "human", body = board.claim_record(name) },
            { id = COMMENT_2, who = "human", body = "Built the change." },
        }
        return backend
    end

    testing.test("a claim released with no work does not make a past claimant", function()
        local backend = backend_with_released_claim("project-run/main")
        backend.listed[2] = nil
        as_agent("project-run/main", function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            testing.eq(result.code, nil)
            testing.eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
        end)
    end)

    testing.test("a later claimant's note does not make an idle claim a past claimant", function()
        local backend = backend_with_released_claim("project-run/main")
        local other = board.claim_record("project-run/a")
        backend.listed[2] = { id = COMMENT_2, who = "human", body = other }
        backend.listed[3] = { id = COMMENT_1, who = "human", body = "Built the change." }
        as_agent("project-run/main", function()
            testing.eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
        end)
    end)

    testing.test("a name that released the card cannot reclaim the finish line", function()
        -- Release a card's claim after work was done
        local released = "project-run/a"
        local backend = backend_with_released_claim(released)

        -- Try every finish-line edit as the name that released it
        as_agent(released, function()
            local runs = {
                { "outcome", { "cccccccc", "A new outcome" } },
                { "outcome", { "cccccccc", "--rename", "1", "New", "--reason", "x" } },
                { "checks", { "cccccccc", "dev test" } },
                { "outcome", { "cccccccc", "--convert" } },
            }
            for _, run in ipairs(runs) do
                local result = cmd_board.run(run[1], run[2], backend)
                testing.eq(result.code, 1, run[2][2])
                testing.ok(
                    result.message:find("was claimed by " .. released, 1, true),
                    result.message
                )
            end
        end)

        -- Expect no write
        only_comment_reads(backend)
    end)

    testing.test("a former lead or planner claimant may still change the finish line", function()
        for _, former in ipairs({ LEAD, PLANNER }) do
            local backend = backend_with_released_claim(former)
            as_agent(former, function()
                local renamed = cmd_board.run(
                    "outcome",
                    { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                    backend
                )
                testing.eq(renamed.code, nil, renamed.message)
                local set = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
                testing.eq(set.code, nil, set.message)
            end)
        end
    end)

    testing.test("an --as name of a former claimant cannot reclaim the finish line", function()
        -- Release a card's claim after work was done
        local released = "project-run/a"
        local backend = backend_with_released_claim(released)

        -- Convert under the released name from another caller
        as_agent("project-run/b", function()
            local result =
                cmd_board.run("outcome", { "cccccccc", "--convert", "--as", released }, backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("was claimed by " .. released, 1, true), result.message)
        end)

        -- Expect no write
        only_comment_reads(backend)
    end)

    testing.test("a failed comments read refuses the reclaim check with its message", function()
        -- Give a released card a board whose comments cannot be read
        local backend = backend_with_released_claim("project-run/a")
        backend.listed_error = "comments are unavailable"

        -- Set checks and expect the refusal to carry the board's message
        as_agent("project-run/b", function()
            local result = cmd_board.run("checks", { "cccccccc", "dev test" }, backend)
            testing.eq(result.code, 1)
            testing.eq(result.message, "Comments are unavailable.")
        end)

        -- Expect no write
        only_comment_reads(backend)
    end)

    testing.test("a failed comments read refuses a move out of Blocked with its message", function()
        -- Give a Blocked card a board whose comments cannot be read
        local card = colored("green")
        card.column = support.COLUMN_NAME.BLOCKED
        local backend = fake({ card })
        backend.listed_error = "comments are unavailable"

        -- Move it out of Blocked and expect the refusal to carry the board's message
        as_agent("project-run/b", function()
            local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
            testing.eq(result.code, 1)
            testing.eq(result.message, "Comments are unavailable.")
        end)

        -- Expect no write and the card unmoved and unclaimed
        only_comment_reads(backend)
        testing.eq(card.column, support.COLUMN_NAME.BLOCKED)
        testing.eq(card.claimant, nil)
    end)

    testing.test("a name that never claimed the card and the lead can still change it", function()
        -- Let a name that never claimed the card set checks
        local backend = backend_with_released_claim("project-run/a")
        as_agent("project-run/b", function()
            testing.eq(cmd_board.run("checks", { "cccccccc", "dev test" }, backend).code, nil)
        end)

        -- Let the lead name rename an outcome
        as_agent("lead", function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            testing.eq(result.code, nil)
        end)

        -- Let the lead rename an outcome on a card it had claimed
        backend = backend_with_released_claim("lead", "lead")
        as_agent(LEAD, function()
            local result = cmd_board.run(
                "outcome",
                { "cccccccc", "--rename", "1", "New", "--reason", "x" },
                backend
            )
            testing.eq(result.code, nil)
        end)
    end)
end

testing.test(
    "review refuses the claimant for every kind and says a reviewer must record it",
    function()
        -- Give a green card a claimant
        local card = colored("green")
        card.claimant = "project-run/a"
        local backend = fake({ card })

        -- Review it as the claimant for every kind and expect the refusal to name a reviewer
        as_agent("", function()
            for _, kind in ipairs({ "code", "style", "recheck" }) do
                local result = cmd_board.run(
                    "review",
                    support.with_of(kind, {
                        "cccccccc",
                        "--kind",
                        kind,
                        "--by",
                        "project-run/a",
                        "--rev",
                        "@",
                        "--verdict",
                        "clean",
                    }),
                    backend
                )
                testing.eq(result.code, 1)
                testing.ok(
                    result.message:find(
                        "is claimed by project-run/a. project-run/a cannot review its own change",
                        1,
                        true
                    ),
                    result.message
                )
                testing.ok(
                    result.message:find(
                        " A reviewer other than project-run/a must record it",
                        1,
                        true
                    ),
                    result.message
                )
            end
        end)

        -- Expect no write
        only_comment_reads(backend)
    end
)

do
    local function review_by(backend, by)
        return cmd_board.run("review", {
            "cccccccc",
            "--kind",
            "code",
            "--by",
            by,
            "--rev",
            "@",
            "--verdict",
            "clean",
        }, backend)
    end

    testing.test("review refuses a --by that is not the caller's name", function()
        local backend = fake({ colored("green") })
        as_agent("dotfiles/reviewer", function()
            local result = review_by(backend, "dotfiles/other")
            testing.eq(result.code, 1)
            testing.ok(result.message:find("cannot record a review by dotfiles/other", 1, true))
        end)
        testing.eq(#backend.calls, 0)
    end)

    testing.test("review records under the caller's own name, or any name with none set", function()
        -- Give a green card a plain backend
        local backend = fake({ colored("green") })

        -- Record a review under the caller's own name
        as_agent("dotfiles/reviewer", function()
            local result = review_by(backend, "dotfiles/reviewer")
            testing.ok(not result.message:find("cannot record a review", 1, true), result.message)
        end)

        -- Record a review under another name when the caller sets none
        as_agent("", function()
            local result = review_by(backend, "dotfiles/other")
            testing.ok(not result.message:find("cannot record a review", 1, true), result.message)
        end)
    end)
end

testing.test("--as in any position leaves the text and the reason alone", function()
    -- Give a green card two outcomes and a claimant
    local card = colored("green")
    card.outcomes = outcomes(2, 1)
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Tick with the flag ahead of the command
    local result =
        cmd_board.run("outcome", { "cccccccc", "--as", "project-run/b", "--tick", "2" }, backend)
    testing.eq(result.output, "outcome cccccccc 2 ticked by project-run/b")

    -- Untick with the flag at the end
    result =
        cmd_board.run("outcome", { "cccccccc", "--untick", "1", "--as", "project-run/b" }, backend)
    testing.eq(result.output, "outcome cccccccc 1 unticked")

    -- Rename with the flag between the text and the reason
    card.claimant = nil
    result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New words", "--as", "project-run/b", "--reason", "why" },
        backend
    )
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[#backend.calls - 1][4], { name = "New words" })

    -- Refuse a flag with no name after it
    testing.eq(cmd_board.run("outcome", { "cccccccc", "--tick", "1", "--as" }, backend).code, 2)
end)

testing.test("a reason that starts with --as stays text", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2, 1)
    local backend = fake({ card })

    -- Rename one with a reason that starts with the flag
    local result = cmd_board.run(
        "outcome",
        { "cccccccc", "--rename", "2", "New words", "--reason", "--as is a flag" },
        backend
    )

    -- Expect the reason to stay in the note
    testing.eq(result.output, "outcome cccccccc 2 reworded")
    testing.eq(backend.calls[#backend.calls - 1][4], { name = "New words" })
    testing.ok(backend.calls[#backend.calls][3]:find("Reason: --as is a flag", 1, true))
end)

testing.test("--as names one word and is text in an added outcome", function()
    -- Give a green card two outcomes
    local card = colored("green")
    card.outcomes = outcomes(2)
    local backend = fake({ card })

    -- Refuse a flag that names two words
    testing.eq(
        cmd_board.run("outcome", { "cccccccc", "--tick", "1", "--as", "two words" }, backend).code,
        2
    )
    testing.eq(#backend.calls, 0)

    -- Add an outcome whose text holds the flag
    local result = cmd_board.run("outcome", { "cccccccc", "Text --as x" }, backend)
    testing.eq(result.output, "outcome cccccccc 3 added")
    testing.eq(backend.calls[1], { "add_outcome", ID_C, "Text --as x", nil })
end)

testing.test("convert refuses a claimant's ticks but moves an unticked checklist", function()
    -- Give a claimed card a ticked checklist
    local card = colored("green")
    card.description = V1:gsub("%[ %]", "[x]")
    card.outcomes = {}
    card.claimant = "project-run/a"
    local backend = fake({ card })

    -- Refuse the claimant's convert
    local result =
        cmd_board.run("outcome", { "cccccccc", "--convert", "--as", "project-run/a" }, backend)
    testing.eq(result.code, 1)
    only_comment_reads(backend)

    -- Swap in an unticked checklist and a backend that records added outcomes
    card.description = V1
    local add = backend.add_outcome
    function backend:add_outcome(id, text, fence)
        card.outcomes[#card.outcomes + 1] = { id = "s" .. (#card.outcomes + 1), name = text }
        return add(self, id, text, fence)
    end

    -- Convert it as the lead and expect the description to move
    as_agent(LEAD, function()
        result = cmd_board.run("outcome", { "cccccccc", "--convert" }, backend)
    end)
    testing.eq(result.output, "outcome cccccccc converted 1 outcome")
    testing.eq(backend.calls[#backend.calls][1], "set_description")
end)

testing.test("outcome warns about a path in the text and still writes", function()
    -- Give a green card a plain backend
    local card = colored("green")
    local backend = fake({ card })

    -- Add an outcome that names a path
    local result = cmd_board.run("outcome", { "cccccccc", "see src/a.lua" }, backend)

    -- Expect a warning and the write
    testing.eq(
        result.warnings,
        { "Card prose holds a path: src/a.lua. The write still went through." }
    )
    testing.eq(#backend.calls, 1)
end)

testing.test("outcome warns about a step after the land and still writes", function()
    -- Give a green card a plain backend
    local card = colored("green")
    local backend = fake({ card })

    -- Add an outcome that names a step after the land
    local result = cmd_board.run("outcome", { "cccccccc", "Holds Once The Lead rolls it" }, backend)

    -- Expect a warning and the write
    testing.eq(result.warnings, {
        "Outcome names a step after the land: once the lead."
            .. " A verifier ticks before the land, so describe the change itself."
            .. " The write still went through.",
    })
    testing.eq(result.output, "outcome cccccccc 4 added")
    testing.eq(#backend.calls, 1)
end)

testing.test("outcome prints no after-the-land warning for a plain outcome", function()
    -- Give a green card a plain backend
    local card = colored("green")
    local backend = fake({ card })

    -- Add a plain outcome
    local result = cmd_board.run("outcome", { "cccccccc", "The command prints its help." }, backend)

    -- Expect no warning
    testing.eq(result.warnings, {})
    testing.eq(board.outcome_warning("The command lands cleanly."), nil)
end)

testing.test("text_warnings appends the after-the-land warning to the prose warnings", function()
    testing.eq(board.text_warnings("The command lands cleanly."), {})
    testing.eq(board.text_warnings("see 2af0e003 once landed"), {
        "Card prose holds a hex id or hash: 2af0e003.",
        "Outcome names a step after the land: once landed."
            .. " A verifier ticks before the land, so describe the change itself.",
    })
end)

testing.test("move into Icebox never checks the description", function()
    local card = colored("white")
    card.description = nil
    local backend = fake({ card })
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
end)

testing.test("move to Ready takes a sized card, and other columns take a planned one", function()
    -- Move a sized card of each color to Ready
    for _, color in ipairs({ "yellow", "green", "blue" }) do
        local backend = fake({ colored(color) })
        testing.eq(
            cmd_board.run("move", { "cccccccc", support.Column.READY }, backend).output,
            "moved cccccccc to Ready"
        )
    end

    -- Move a planned card with every outcome ticked to the other columns
    for _, column in ipairs({
        support.Column.BACKLOG,
        support.Column.REVIEW,
        support.Column.BLOCKED,
        support.Column.DONE,
    }) do
        local card = colored("green")
        for _, outcome in ipairs(card.outcomes) do
            outcome.done = true
        end
        if column == support.Column.REVIEW then
            card.column = support.COLUMN_NAME.VERIFY
        end
        local backend = fake({ card })
        testing.eq(cmd_board.run("move", { "cccccccc", column }, backend).code, nil)
        testing.eq(#backend.calls, column == support.Column.DONE and 2 or 1)
    end

    -- Move an unsized card to Icebox
    local backend = fake({ colored("white") })
    testing.eq(cmd_board.run("move", { "cccccccc", support.Column.ICEBOX }, backend).code, nil)
    testing.eq(#backend.calls, 1)
end)

testing.test(
    "move and edit refuse a needs:human card, and label --remove still frees it",
    function()
        -- Label the first card needs:human
        local cards = sample()
        cards[1].labels = { "needs:human" }
        local backend = fake(cards)

        -- Refuse a move, an edit and a rename
        local result = cmd_board.run("move", { "11111111-a", support.Column.BACKLOG }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("needs:human", 1, true), result.message)
        result = cmd_board.run("edit", { "11111111-a", "text" }, backend)
        testing.eq(result.code, 1)
        result = cmd_board.run("rename", { "11111111-a", "text" }, backend)
        testing.eq(result.code, 1)
        testing.eq(#backend.calls, 0)

        -- Still take a note
        testing.eq(
            cmd_board.run("note", { "11111111-a", "hello" }, backend).output,
            "noted 11111111"
        )

        -- Free the card with label --remove
        result = cmd_board.run("label", { "11111111-a", "--remove", "needs:human" }, backend)
        testing.eq(result.output, "labelled 11111111 -")
    end
)

testing.test("label refuses to add standalone-ok for an agent and still removes it", function()
    -- Label the first card standalone-ok
    local held = sample()
    held[1].labels = { "standalone-ok" }

    -- Remove the label as an agent but refuse to add it
    as_agent("dotfiles/implementer/x", function()
        local result =
            cmd_board.run("label", { "11111111-a", "--remove", "standalone-ok" }, fake(held))
        testing.eq(result.output, "labelled 11111111 -")
        result = cmd_board.run("label", { "11111111-a", "+standalone-ok" }, fake(sample()))
        testing.eq(result.code, 1)
        testing.ok(result.message:find("only by the owner", 1, true), result.message)
    end)

    -- Add the label as the owner
    as_agent("", function()
        local result = cmd_board.run("label", { "11111111-a", "+standalone-ok" }, fake(sample()))
        testing.eq(result.output, "labelled 11111111 docs,standalone-ok")
    end)
end)

testing.test("add refuses the standalone-ok label for an agent", function()
    as_agent("dotfiles/implementer/x", function()
        local backend = fake(sample())
        local result = cmd_board.run("add", {
            "C",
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
            "--label",
            "standalone-ok",
        }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("only by the owner", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end)
end)

local function blocked_cards()
    local cards = sample()
    cards[1].labels = { "needs:human", "docs" }
    cards[1].column = support.COLUMN_NAME.BLOCKED
    return cards
end

testing.test(
    "answer sends the choice and the quote to the backend and touches nothing else",
    function()
        -- Give a blocked card a plain backend
        local backend = fake(blocked_cards())

        -- Answer with a choice and a quote
        local result = cmd_board.run(
            "answer",
            { "11111111-a", "--choice", "2", "--quote", "go", "with", "two" },
            backend
        )

        -- Expect one answer call and nothing else
        testing.eq(result.output, "answered 11111111 with choice 2")
        testing.eq(backend.calls, { { "answer", ID_A, 2, "go with two", nil } })
    end
)

testing.test("answer prints the backend's refusal and exits 1", function()
    -- Give a blocked card a backend that refuses the answer
    local backend = fake(blocked_cards())
    backend.refusal = "pomb answered 409: the question is answered already."

    -- Answer it
    local result =
        cmd_board.run("answer", { "11111111-a", "--choice", "1", "--quote", "yes" }, backend)

    -- Expect the refusal to come back with exit 1
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 409: the question is answered already.")
end)

local function with_taste(args)
    for _, word in ipairs(ASK_TASTE) do
        args[#args + 1] = word
    end
    return args
end

testing.test(
    "ask sends the parts it was given and lets the backend refuse a missing one",
    function()
        -- Give the first card a judgement outcome
        local cards = sample()
        cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
        local backend = fake(cards)

        -- Ask a question with two choices and a recommendation
        local result = cmd_board.run(
            "ask",
            with_taste({
                "11111111-a",
                "--question",
                "Which?",
                "--choice",
                "Ready=Ship it",
                "--choice",
                "Icebox = Park it",
                "--recommend",
                "1",
            }),
            backend
        )

        -- Expect the parts the backend was sent
        testing.eq(result.output, "asked 11111111")
        testing.eq(backend.calls[1], {
            "ask",
            ID_A,
            {
                text = "Which?",
                choices = {
                    { column = support.COLUMN_NAME.READY, label = "Ship it" },
                    { column = support.COLUMN_NAME.ICEBOX, label = "Park it" },
                },
                recommended = 1,
            },
            nil,
        })
    end
)

testing.test("ask refuses a question with neither --list nor --searched", function()
    -- Give the first card a judgement outcome
    local cards = sample()
    cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
    local backend = fake(cards)

    -- Ask with each bad taste flag
    for _, extra in ipairs({
        {},
        { "--list" },
        { "--searched", "   " },
    }) do
        local args = { "11111111-a", "--question", "Which?", "--choice", "Ready=Ship it" }
        for _, word in ipairs(extra) do
            args[#args + 1] = word
        end
        testing.eq(cmd_board.run("ask", args, backend).code, 2, table.concat(extra, " "))
    end

    -- Expect no write
    testing.eq(#backend.calls, 0)
end)

testing.test("ask lists its five --list choices in help and refuses any other", function()
    -- Prepare a temp project and a colorless environment
    local root = support.tempdir()
    local env = { env = { NO_COLOR = "1" } }

    -- Read the help
    local out = support.dev(root, { "board", "ask", "--help" }, env)
    testing.ok(out:find("one of secrets, destroy, spend, restart, taste", 1, true) ~= nil, out)

    -- Ask with a list the spec does not declare
    local refused, code = support.dev(root, { "board", "ask", "x", "--list", "mood" }, env)
    testing.eq(code, 2)
    testing.ok(
        refused:find("takes one of secrets, destroy, spend, restart, taste, not mood.", 1, true)
            ~= nil,
        refused
    )
end)

testing.test(
    "ask sends the question when --list names a key or --searched names a search",
    function()
        for _, extra in ipairs({
            { "--list", "secrets" },
            { "--list", "destroy" },
            { "--list", "spend" },
            { "--list", "restart" },
            ASK_TASTE,
            { "--searched", "the decision notes and the transcripts" },
        }) do
            -- Give the first card a judgement outcome
            local cards = sample()
            cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
            local backend = fake(cards)

            -- Ask with the taste flag
            local args = { "11111111-a", "--question", "Which?", "--choice", "Ready=Ship it" }
            for _, word in ipairs(extra) do
                args[#args + 1] = word
            end
            local result = cmd_board.run("ask", args, backend)

            -- Expect the question sent without the flag
            testing.eq(result.output, "asked 11111111", table.concat(extra, " "))
            testing.eq(backend.calls[1][3].text, "Which?")
            testing.eq(backend.calls[1][3].list, nil)
            testing.eq(backend.calls[1][3].searched, nil)
        end
    end
)

testing.test(
    "ask refuses a bad choice, a bad recommendation, an unknown flag and no card",
    function()
        -- Give a plain backend
        local backend = fake(sample())

        -- Ask with each malformed argument list
        for _, args in ipairs({
            { "11111111-a", "--choice", "no equals sign" },
            { "11111111-a", "--choice", "=label" },
            { "11111111-a", "--recommend", "x" },
            { "11111111-a", "--bogus", "x" },
            { "11111111-a", "--why" },
        }) do
            testing.eq(cmd_board.run("ask", args, backend).code, 2, table.concat(args, " "))
        end

        -- Ask with no card and expect no write
        testing.eq(cmd_board.run("ask", {}, backend).code, 2)
        testing.eq(#backend.calls, 0)
    end
)

do
    local ASK_ARGS = {
        "11111111-a",
        "--searched",
        "the decision notes",
        "--question",
        "Which?",
        "--choice",
        "Ready=Ship it",
        "--recommend",
        "1",
        "--why",
        "w",
    }

    local function ask_was_sent(backend)
        for _, call in ipairs(backend.calls) do
            if call[1] == "ask" then
                return true
            end
        end
        return false
    end

    testing.test(
        "ask refuses a needs:human card when the newest comment is not the owners",
        function()
            for _, listed in ipairs({
                {},
                {
                    { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" },
                    { actor = "agent" },
                },
            }) do
                -- Give a blocked card a comment thread that ends in a non-owner comment
                local backend = fake(blocked_cards())
                backend.listed = listed

                -- Ask and expect a refusal that names the label removal
                local result = cmd_board.run("ask", ASK_ARGS, backend)
                testing.eq(result.code, 1)
                testing.ok(
                    result.message:find("dev board label 11111111 --remove needs:human", 1, true),
                    result.message
                )
                testing.eq(ask_was_sent(backend), false)
            end
        end
    )

    testing.test("ask posts on a needs:human card after the owners comment", function()
        -- Plan a blocked card and end its thread with an owner comment
        local cards = blocked_cards()
        cards[1].size = "2 Pomodori"
        cards[1].color = "green"
        cards[1].description = V2
        cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
        local backend = fake(cards)
        backend.listed = {
            { actor = "agent", at = "2026-11-02T09:00:00Z", body = "q" },
            { actor = "human", at = "2026-11-02T10:00:00Z", body = "more please" },
        }

        -- Ask and expect the question to be sent
        local result = cmd_board.run("ask", ASK_ARGS, backend)
        testing.eq(result.output, "asked 11111111")
        testing.eq(ask_was_sent(backend), true)
    end)
end

testing.test("ask posts the question on a planned Backlog card", function()
    -- Plan the Backlog card
    local cards = sample()
    cards[2].size = "2 Pomodori"
    cards[2].color = "green"
    cards[2].description = V2
    cards[2].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
    local backend = fake(cards)

    -- Ask a question on it
    local result = cmd_board.run(
        "ask",
        with_taste({
            "11111111-b",
            "--question",
            "Which?",
            "--choice",
            "Ready=Ship it",
            "--recommend",
            "1",
            "--why",
            "w",
        }),
        backend
    )

    -- Expect one ask call for that card
    testing.eq(result.output, "asked 11111111")
    testing.eq(backend.calls[1][1], "ask")
    testing.eq(backend.calls[1][2], ID_B)
end)

testing.test("ask refuses an unplanned card, naming what it lacks, and posts nothing", function()
    for _, case in ipairs({
        { id = "11111111-b", lacks = { "a size", "## Problem" } },
        { id = "11111111-a", lacks = { "Done when outcomes" } },
    }) do
        -- Give a plain backend
        local backend = fake(sample())

        -- Ask on a card that is not planned
        local result = cmd_board.run(
            "ask",
            with_taste({
                case.id,
                "--question",
                "Which?",
                "--choice",
                "Ready=Ship it",
                "--recommend",
                "1",
                "--why",
                "w",
            }),
            backend
        )

        -- Expect a refusal that names what the card lacks and no write
        testing.eq(result.code, 1, case.id)
        testing.ok(result.message:find("is not planned", 1, true), result.message)
        for _, item in ipairs(case.lacks) do
            testing.ok(result.message:find(item, 1, true), result.message)
        end
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("answer refuses a card without needs:human and writes nothing", function()
    -- Give a plain backend with no needs:human card
    local cards = sample()
    local backend = fake(cards)

    -- Answer a card
    local result =
        cmd_board.run("answer", { "11111111-a", "--choice", "1", "--quote", "yes" }, backend)

    -- Expect a refusal and no write
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not needs:human", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("answer refuses an empty quote, a bad choice and missing flags", function()
    -- Give a blocked card a plain backend
    local backend = fake(blocked_cards())

    -- Answer with each malformed argument list
    for _, args in ipairs({
        { "11111111-a", "--choice", "1", "--quote" },
        { "11111111-a", "--choice", "1", "--quote", "  " },
        { "11111111-a", "--choice", "0", "--quote", "yes" },
        { "11111111-a", "--choice", "x", "--quote", "yes" },
        { "11111111-a", "--quote", "yes" },
        { "11111111-a" },
    }) do
        testing.eq(cmd_board.run("answer", args, backend).code, 2, table.concat(args, " "))
    end

    -- Expect no write
    testing.eq(#backend.calls, 0)
end)

testing.test("a needs:human card moves within its own column and not out of it", function()
    -- Label an Icebox card needs:human
    local cards = sample()
    cards[1].labels = { "needs:human" }
    cards[1].column = support.COLUMN_NAME.ICEBOX
    local backend = fake(cards)

    -- Move it within its own column
    local result = cmd_board.run("move", { "11111111-a", support.Column.ICEBOX }, backend)
    testing.eq(result.output, "moved 11111111 to Icebox")
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.ICEBOX } })

    -- Refuse a move out of it
    result = cmd_board.run("move", { "11111111-a", support.Column.BACKLOG }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("needs:human", 1, true), result.message)
    testing.eq(#backend.calls, 1)
end)

local function column_of_three()
    local cards = sample()
    cards[2].column = support.COLUMN_NAME.READY
    cards[3].column = support.COLUMN_NAME.READY
    cards[3].labels = { "needs:human" }
    return cards
end

testing.test("order moves the named cards to positions 0, 1, 2 and prints the column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Order two of them
    local result = cmd_board.run("order", { "cccccccc", "11111111-a" }, backend)

    -- Expect the moves and the column as printed
    testing.eq(result.code, nil)
    testing.eq(backend.calls, {
        { "move", ID_C, support.COLUMN_NAME.READY, 0 },
        { "move", ID_A, support.COLUMN_NAME.READY, 1 },
    })
    testing.eq(
        result.output,
        table.concat({
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
            "11111111  Ready  unsized  -  Fix lint",
        }, "\n")
    )
end)

testing.test(
    "order repeats the moves once when the first pass leaves an unnamed card on top",
    function()
        -- Give a board that drops the first two moves
        local backend = fake(column_of_three())
        backend.ignore_moves = 2

        -- Order two cards
        local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

        -- Expect a second pass and the column as printed
        testing.eq(result.code, nil)
        testing.eq(#backend.calls, 4)
        testing.eq(
            result.output,
            table.concat({
                "cccccccc  Ready  unsized  needs:human  Old thing",
                "11111111  Ready  unsized  -  Fix lint",
                "11111111  Ready  1 Pomodoro  docs  Write docs",
            }, "\n")
        )
    end
)

testing.test("order fails when an unnamed card stays on top after the repeat", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order two cards
    local result = cmd_board.run("order", { "cccccccc", "11111111-b" }, backend)

    -- Expect a refusal that names the card and the column
    testing.eq(result.code, 1)
    testing.ok(result.message:find("11111111", 1, true), result.message)
    testing.ok(result.message:find("Ready", 1, true), result.message)
    testing.eq(#backend.calls, 4)
end)

testing.test("order names every misplaced card when the repeat does not fix them", function()
    -- Give a board that drops the moves of both passes
    local backend = fake(column_of_three())
    backend.ignore_moves = 4

    -- Order the two cards that sit below the first
    local result = cmd_board.run("order", { "11111111-b", "cccccccc" }, backend)

    -- Expect one refusal that names both cards the order did not move
    testing.eq(result.code, 1)
    local _, named = result.message:gsub("11111111", "")
    testing.eq(named, 2)
    testing.ok(result.message:find("cards ", 1, true), result.message)
    testing.eq(#backend.calls, 4)
end)

testing.test("order checks the top of the named cards' lane and not of the column", function()
    -- Put the named cards in a lane of their own and drop the first two moves
    local cards = column_of_three()
    cards[1].lane = "lane-one"
    cards[2].lane = "lane-two"
    cards[3].lane = "lane-two"
    local backend = fake(cards)
    backend.ignore_moves = 2

    -- Order the two cards
    local result = cmd_board.run("order", { "11111111-b", "cccccccc" }, backend)

    -- Expect no second pass
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 2)
end)

testing.test("order --last puts one card after every other card of its column", function()
    -- Give a Ready column of three cards
    local backend = fake(column_of_three())

    -- Send the first card to the bottom
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the move to the last place and the column as printed
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 2 } })
    testing.eq(
        result.output,
        table.concat({
            "11111111  Ready  unsized  -  Fix lint",
            "cccccccc  Ready  unsized  needs:human  Old thing",
            "11111111  Ready  1 Pomodoro  docs  Write docs",
        }, "\n")
    )
end)

testing.test("order --last counts the places of the named cards' lane only", function()
    -- Give two cards in each of two lanes
    local cards = column_of_three()
    cards[4] = {
        id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        name = "Fourth",
        column = support.COLUMN_NAME.READY,
        size = "unsized",
        labels = {},
    }
    cards[1].lane, cards[2].lane = "lane-one", "lane-one"
    cards[3].lane, cards[4].lane = "lane-two", "lane-two"
    local backend = fake(cards)

    -- Send the first card of lane one to the bottom of its lane
    local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

    -- Expect the last place among the two cards of that lane, and the lane's last card to be it
    testing.eq(result.code, nil)
    testing.eq(backend.calls, { { "move", ID_A, support.COLUMN_NAME.READY, 1 } })
    local lane_one = {}
    for _, card in ipairs(cards) do
        if card.lane == "lane-one" then
            lane_one[#lane_one + 1] = card.id
        end
    end
    testing.eq(lane_one, { ID_B, ID_A })
end)

testing.test("order --last keeps the order named at the bottom of over 100 cards", function()
    -- Give a Ready column of 120 cards
    local function id_of(n)
        return string.format("%08x-0000-4000-8000-%012x", n, n)
    end
    local cards = {}
    for n = 1, 120 do
        cards[n] = {
            id = id_of(n),
            name = "Card " .. n,
            column = support.COLUMN_NAME.READY,
            size = "unsized",
            labels = {},
        }
    end
    local backend = fake(cards)

    -- Send three cards from the top and the middle to the bottom, in a new order
    local named = { id_of(60), id_of(1), id_of(100) }
    local result = cmd_board.run("order", { "--last", named[1], named[2], named[3] }, backend)

    -- Expect the three last places in the order named, and the others in their old order
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 3)
    testing.eq(backend.calls[1][4], 119)
    testing.eq(backend.calls[3][4], 119)
    local ids = {}
    for _, card in ipairs(cards) do
        ids[#ids + 1] = card.id
    end
    testing.eq({ ids[118], ids[119], ids[120] }, named)
    testing.eq(ids[1], id_of(2))
    testing.eq(ids[117], id_of(120))
end)

testing.test(
    "order --last fails when a card stays among the named cards after the repeat",
    function()
        -- Give a board that drops the moves of both passes
        local backend = fake(column_of_three())
        backend.ignore_moves = 2

        -- Send the first card to the bottom
        local result = cmd_board.run("order", { "--last", "11111111-a" }, backend)

        -- Expect a refusal that names the column
        testing.eq(result.code, 1)
        testing.ok(result.message:find("Ready", 1, true), result.message)
        testing.eq(#backend.calls, 2)
    end
)

testing.test("order makes no second pass when the first is right", function()
    local backend = fake(column_of_three())
    local result = cmd_board.run("order", { "11111111-a", "11111111-b" }, backend)
    testing.eq(result.code, nil)
    testing.eq(#backend.calls, 2)
end)

testing.test(
    "order refuses cards of two columns, an unknown card and a card named twice",
    function()
        -- Refuse cards of two columns
        local cards = sample()
        local backend = fake(cards)
        local result = cmd_board.run("order", { "11111111-a", "11111111-b", "cccccccc" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("one column", 1, true), result.message)

        -- Refuse an unknown card
        result = cmd_board.run("order", { "11111111-a", "deadbeef" }, backend)
        testing.eq(result.code, 1)

        -- Refuse a card named twice
        cards = column_of_three()
        backend = fake(cards)
        result = cmd_board.run("order", { "11111111-a", "11111111-a" }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("twice", 1, true), result.message)

        -- Refuse a missing card list and an unknown flag, and expect no write
        testing.eq(cmd_board.run("order", {}, backend).code, 2)
        testing.eq(cmd_board.run("order", { "--bogus" }, backend).code, 2)
        testing.eq(#backend.calls, 0)
    end
)

testing.test("label refuses to add needs:human in every column and names dev board ask", function()
    -- Refuse the label on a card and point at dev board ask
    local backend = fake(sample())
    local result = cmd_board.run("label", { "11111111-a", "+needs:human" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("dev board ask", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Refuse the label on a new card
    local added = cmd_board.run("add", { "Idea", "--label", "needs:human" }, backend)
    testing.eq(added.code, 2)
    testing.eq(#backend.calls, 0)

    -- Refuse the label in the columns that hold needs:human cards
    for _, column in ipairs({ support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.ICEBOX }) do
        local cards = sample()
        cards[1].column = column
        backend = fake(cards)
        result = cmd_board.run("label", { "11111111-a", "needs:human" }, backend)
        testing.eq(result.code, 1, column)
        testing.ok(result.message:find("dev board ask", 1, true), result.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("ask sends one ask call and no label call", function()
    -- Give the first card a judgement outcome
    local cards = sample()
    cards[1].outcomes = { { id = "o1", name = "a " .. board.JUDGEMENT, done = false } }
    local backend = fake(cards)

    -- Ask a question with two choices
    local result = cmd_board.run(
        "ask",
        with_taste({
            "11111111-a",
            "--question",
            "Which?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        }),
        backend
    )

    -- Expect one ask call and no label call
    testing.eq(result.output, "asked 11111111")
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "ask")
end)

testing.test("move to Ready allows an epic and a card without children", function()
    -- Give a green card two open children
    local backend = fake({ colored("green") })
    backend.kin = { children = { done = 0, total = 2 } }

    -- Move it to Ready
    local result = cmd_board.run("move", { "cccccccc", support.Column.READY }, backend)
    testing.eq(result.output, "moved cccccccc to Ready")

    -- Move it back to Backlog
    result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
    testing.eq(result.output, "moved cccccccc to Backlog")
end)

testing.test("next shows the top card or says none", function()
    local result = cmd_board.run("next", {}, fake(sample()))
    testing.eq(
        result.output,
        "11111111  Ready  1 Pomodoro  docs  Write docs  0 comments, 0 the owner's"
    )
    result = cmd_board.run("next", {}, fake({}))
    testing.eq(result.output, "No ready cards.")
end)

local function hosted(backend)
    function backend:card_url(id)
        return "https://pomb.example/t/" .. id
    end
    return backend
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

testing.test("next prints the card link on a board with a host", function()
    local result = cmd_board.run("next", {}, hosted(fake(sample())))
    testing.eq(
        result.output,
        table.concat({
            "11111111  "
                .. support.COLUMN_NAME.READY
                .. "  1 Pomodoro  docs  Write docs  0 comments, 0 the owner's",
            "link: https://pomb.example/t/" .. ID_A,
        }, "\n")
    )
end)

testing.test("show prints the card link under the card line", function()
    local result = cmd_board.run("show", { "11111111-b" }, hosted(fake(sample())))
    testing.eq(
        result.output,
        "11111111  "
            .. support.COLUMN_NAME.BACKLOG
            .. "  unsized  -  Fix lint\nlink: https://pomb.example/t/"
            .. ID_B
            .. "\n\nno description\n\nno comments"
    )
end)

testing.test("add prints the new card link and --id-only prints the id alone", function()
    local args = new_card_args()
    local result = cmd_board.run("add", args, hosted(fake(sample())))
    testing.eq(
        result.output,
        "added cccccccc "
            .. support.COLUMN_NAME.BACKLOG
            .. "\nlink: https://pomb.example/t/"
            .. ID_C
    )
    args[#args + 1] = "--id-only"
    result = cmd_board.run("add", args, hosted(fake(sample())))
    testing.eq(result.output, ID_C)
end)

testing.test("a board with no host prints no link", function()
    local backend = fake(sample())
    local added = "added cccccccc " .. support.COLUMN_NAME.BACKLOG
    testing.eq(cmd_board.run("add", new_card_args(), backend).output, added)
    testing.eq(cmd_board.run("next", {}, backend).output:find("link:", 1, true), nil)
end)

testing.test("pomb blocked skips the excepted blocker and counts every other open one", function()
    -- Stub the board's detail, its tasks and its links
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    local links = {}
    function backend:__load()
        self.__detail = {
            id = "board-1",
            columns = {
                { id = "col-p", name = support.COLUMN_NAME.PROGRESS },
                { id = "col-r", name = support.COLUMN_NAME.REVIEW },
            },
            swimlanes = {},
        }
        self.__colors, self.__values = {}, {}
        return true
    end
    function backend:__request(_, path)
        if path == "/api/boards" then
            return { { id = "board-1", name = "dotfiles" } }
        elseif path:find("/links", 1, true) then
            return links
        end
        return {
            tasks = {
                { id = ID_A, name = "a", column_id = "col-p", labels = {} },
                { id = ID_B, name = "b", column_id = "col-r", labels = {} },
            },
        }
    end

    -- Skip the excepted blocker when it is the only one
    links = { { kind = "blocked_by", target_id = ID_A } }
    testing.eq({ backend:blocked(ID_C) }, { true, ID_A })
    testing.eq({ backend:blocked(ID_C, ID_A) }, { false })

    -- Count every other open blocker
    links = { { kind = "blocked_by", target_id = ID_A }, { kind = "blocked_by", target_id = ID_B } }
    testing.eq({ backend:blocked(ID_C, ID_A) }, { true, ID_B })
    testing.eq({ backend:blocked(ID_C, ID_D) }, { true, ID_A })
end)

testing.test("pomb card url joins the host and the card id", function()
    local backend = assert(pomb.new({
        url = "https://pomb.example/",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    testing.eq(backend:card_url(ID_A), "https://pomb.example/t/" .. ID_A)
end)

testing.test("pomb new refuses a url that is not http or https with a reason", function()
    local backend, reason =
        pomb.new({ url = "ftp://pomb.example", token = "pass:x", name = "dotfiles" })
    testing.eq(backend, nil)
    testing.eq(reason, pomb.Reason.BAD_URL)
end)

testing.test("next counts the comments of the card and how many are the owner's", function()
    -- Give the top card one agent comment and one owner comment
    local backend = fake(sample())
    backend.listed = {
        {
            id = COMMENT_1,
            who = "worker",
            actor = "agent",
            at = "2026-10-27T09:30:12Z",
            body = "a",
        },
        { id = COMMENT_2, who = "me", actor = "human", at = "2026-10-27T10:00:00Z", body = "b" },
    }

    -- Count both comments and the owner's
    local result = cmd_board.run("next", {}, backend)
    testing.eq(
        result.output,
        "11111111  Ready  1 Pomodoro  docs  Write docs  2 comments, 1 the owner's"
    )

    -- Count a single comment in the singular
    backend.listed = { backend.listed[2] }
    result = cmd_board.run("next", {}, backend)
    testing.eq(
        result.output,
        "11111111  Ready  1 Pomodoro  docs  Write docs  1 comment, 1 the owner's"
    )

    -- Refuse when the comments cannot be read
    function backend:comments()
        return nil, "no comments for you"
    end
    result = cmd_board.run("next", {}, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "No comments for you.")
end)

testing.test("next --column takes Backlog or Icebox and refuses other columns", function()
    local backend = fake(sample())
    testing.eq(cmd_board.run("next", { "--column", support.Column.BACKLOG }, backend).message, nil)
    testing.eq(cmd_board.run("next", { "--column", support.Column.DONE }, backend).code, 2)
    testing.eq(cmd_board.run("next", { "--column" }, backend).code, 2)
    testing.eq(cmd_board.run("next", { "extra" }, backend).code, 2)
    testing.eq(
        cmd_board.run("next", { "--column", support.Column.BACKLOG }, fake({})).output,
        "No cards in Backlog."
    )
end)
testing.test("next --column takes the Review, Verify and Release stage columns", function()
    for _, column in ipairs({
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
    }) do
        local backend = fake({})
        local result = cmd_board.run("next", { "--column", column:lower() }, backend)
        testing.eq(result.output, "No cards in " .. column .. ".")
        testing.eq(backend.calls[#backend.calls], { "next", column, nil })
    end
    testing.eq(cmd_board.run("next", { "--column", support.Column.PROGRESS }, fake({})).code, 2)
end)

local NOW = assert(box.parse_time("2026-10-27T12:00:00Z"))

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

testing.test("audit lists the cards labelled decided-by-agent and no other", function()
    -- Label two of three cards
    local cards, times = aged(
        { support.COLUMN_NAME.READY, support.COLUMN_NAME.DONE, support.COLUMN_NAME.READY },
        { 1, 2, 3 },
        { { "decided-by-agent" }, {}, { "decided-by-agent", "other" } }
    )
    cards[3].size = "2 Pomodori"

    -- List the agent-decided cards
    local result = cmd_board.run("audit", {}, fake(cards, times), NOW)

    -- Expect only the labelled cards, in board order
    testing.eq(
        result.output,
        "00000001  Ready  unsized     Card 1\n00000003  Ready  2 Pomodori  Card 3"
    )
end)

testing.test("audit says so when no card is labelled decided-by-agent", function()
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 1 })
    testing.eq(
        cmd_board.run("audit", {}, fake(cards, times), NOW).output,
        "No agent-decided cards."
    )
end)

testing.test("stale counts whole days, so 6 days is fresh and 7 is stale", function()
    -- Age three Ready cards to 6, 7 and 30 days
    local cards, times = aged(
        { support.COLUMN_NAME.READY, support.COLUMN_NAME.READY, support.COLUMN_NAME.READY },
        { 6, 7, 30 }
    )
    cards[2].size = "2 Pomodori"

    -- List the stale cards
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)

    -- Expect only the cards of 7 days and more, oldest first
    testing.eq(
        result.output,
        "00000003  Ready  30d  unsized     Card 3\n00000002  Ready  7d   2 Pomodori  Card 2"
    )
end)

testing.test("stale counts a card entered just under the limit as fresh", function()
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 7 })
    times[cards[1].id] = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 7 * box.SECONDS_PER_DAY + 1)
    testing.eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
end)

testing.test("stale covers Backlog, Ready, In Progress, Review and Verify only", function()
    -- Age one card in every column past the limit
    local columns = {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    }
    local cards, times = aged(columns, { 5, 40, 40, 40, 40, 40, 40, 40, 40 })

    -- Read the column of each stale line
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    local lines = {}
    local first = result.output:match("^(.-)\n\n") or result.output
    for line in first:gmatch("[^\n]+") do
        lines[#lines + 1] = line:match("^%d+%s+(%a+[ %a]-)%s%s")
    end

    -- Expect only the columns stale covers
    testing.eq(lines, {
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
    })
end)

testing.test("stale skips release cards", function()
    local cards, times = aged(
        { support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.VERIFY },
        { 40, 40 }
    )
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "00000002  Verify  40d  unsized  Card 2"
    )
end)

testing.test("stale still lists a Release card the owner labelled needs:human", function()
    local cards, times = aged({ support.COLUMN_NAME.RELEASE }, { 40 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Release  40d  unsized  Card 1"
    )
end)

testing.test("stale lists a Release card when the owner commented last", function()
    -- Age two Release cards past the limit
    local cards, times = aged(
        { support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.RELEASE },
        { 40, 40 }
    )
    local backend = fake(cards, times)

    -- Give the first an owner comment and the second an agent comment
    local replies = {
        [cards[1].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } },
        [cards[2].id] = { { actor = "agent", at = "2026-01-01T00:00:00Z", body = "wait" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect only the first card listed
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.eq(
        output,
        table.concat({
            "No stale cards.",
            "",
            "newest comment is the owner's:",
            "00000001  Release  40d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test("stale marks a needs:human card whose newest comment is the owner's", function()
    -- Label two Blocked cards needs:human
    local human = { "needs:human" }
    local cards, times = aged(
        { support.COLUMN_NAME.READY, support.COLUMN_NAME.BLOCKED, support.COLUMN_NAME.BLOCKED },
        { 9, 20, 50 },
        { {}, human, human }
    )
    local backend = fake(cards, times)

    -- Give one an owner comment and the other an agent comment
    local replies = {
        [cards[2].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } },
        [cards[3].id] = { { actor = "agent", at = "2026-01-01T00:00:00Z", body = "wait" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect only the answered one marked
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(output:find(cards[2].name .. " (answered, waiting for your move)", 1, true), output)
    testing.ok(not output:find(cards[3].name .. " (answered", 1, true), output)

    -- Warn when the comments cannot be read
    function backend:comments()
        return nil, "pomb is down"
    end
    output = cmd_board.run("stale", {}, backend, NOW).output
    testing.ok(
        output:find(
            "Could not read the comments of " .. cards[2].id .. " " .. cards[2].name .. ".",
            1,
            true
        ),
        output
    )
end)

testing.test("stale reads no comments of a card it already lists or of a Done card", function()
    -- Age a stale Ready card, a fresh one and a fresh Done card
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.DONE,
    }, { 9, 1, 1 })
    local backend = fake(cards, times)

    -- Record every comment read
    local reads = {}
    function backend:comments(id)
        reads[#reads + 1] = id
        return {}
    end

    -- Expect a read only for the fresh Ready card
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "00000001  Ready  9d  unsized  Card 1"
    )
    testing.eq(reads, { cards[2].id })
end)

local function across(column, blocked_in)
    local cards, times = aged({ column }, { 1 })
    local far = aged({ blocked_in }, { 1 })
    local backend = fake(cards, times)
    backend.sibling = fake(far, {})
    backend.held = { { kind = "blocked_by", id = far[1].id, board = "ci" } }
    return backend, cards
end

testing.test("stale lists a card whose cross-board blocker is in progress or review", function()
    for _, started in ipairs({ support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.REVIEW }) do
        for _, waiting in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
            local backend, cards = across(waiting, started)
            local output = cmd_board.run("stale", {}, backend, NOW).output
            local heading = "blocker started on another board:\n"
            testing.ok(output:find(heading, 1, true), output)
            testing.ok(
                output:find(
                    cards[1].name .. " (blocked by ci:00000001 in " .. started .. ")",
                    1,
                    true
                ),
                output
            )
        end
    end
end)

testing.test("stale leaves a card whose cross-board blocker has not started", function()
    for _, idle in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
        local backend = across(support.COLUMN_NAME.BACKLOG, idle)
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(not output:find("blocker started", 1, true), output)
    end
end)

do
    local UMBRELLA_HEADING = "umbrella waiting in Backlog for its children:"

    local function umbrella_board(umbrella_column, child_column)
        local cards, times = aged({ umbrella_column, child_column }, { 1, 1 })
        local backend = fake(cards, times)
        function backend:family(id)
            if id == cards[2].id then
                return { parent = { id = cards[1].id, name = cards[1].name } }
            end
            return {}
        end
        return backend, cards
    end

    testing.test(
        "stale lists a Backlog umbrella whose child is in progress, review or verify",
        function()
            for _, started in ipairs({
                support.COLUMN_NAME.PROGRESS,
                support.COLUMN_NAME.REVIEW,
                support.COLUMN_NAME.VERIFY,
            }) do
                local backend, cards = umbrella_board(support.COLUMN_NAME.BACKLOG, started)
                local output = cmd_board.run("stale", {}, backend, NOW).output
                testing.ok(output:find(UMBRELLA_HEADING .. "\n", 1, true), output)
                testing.ok(
                    output:find(cards[1].name .. " (child 00000002 in " .. started .. ")", 1, true),
                    output
                )
            end
        end
    )

    testing.test("stale lists a Backlog umbrella whose children are done", function()
        local backend, cards = umbrella_board(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.DONE)
        cards[1].epic = { done = 1, total = 2 }
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(output:find(UMBRELLA_HEADING .. "\n", 1, true), output)
        testing.ok(output:find(cards[1].name .. " (1 of 2 children done)", 1, true), output)
    end)

    testing.test("stale leaves an umbrella whose children have not started", function()
        for _, idle in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.READY }) do
            local backend = umbrella_board(support.COLUMN_NAME.BACKLOG, idle)
            local output = cmd_board.run("stale", {}, backend, NOW).output
            testing.ok(not output:find("umbrella", 1, true), output)
        end
    end)

    testing.test("stale leaves an umbrella that is already in progress", function()
        local backend = umbrella_board(support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.PROGRESS)
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(not output:find("umbrella", 1, true), output)
    end)

    testing.test("stale warns when the epic of a started card cannot be read", function()
        local backend, cards =
            umbrella_board(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.PROGRESS)
        function backend:family()
            return nil, "pomb is down"
        end
        local output = cmd_board.run("stale", {}, backend, NOW).output
        testing.ok(
            output:find(
                "Could not read the epic of "
                    .. cards[2].id
                    .. " "
                    .. cards[2].name
                    .. ": pomb is down.",
                1,
                true
            ),
            output
        )
    end)
end

testing.test("stale warns when the other board cannot be read and still finishes", function()
    -- Point the blocker at a board that is gone
    local backend, cards = across(support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.PROGRESS)
    backend.held = { { kind = "blocked_by", id = cards[1].id, board = "gone" } }

    -- Expect a warning and the normal finish
    local result = cmd_board.run("stale", {}, backend, NOW)
    testing.eq(result.code, nil)
    testing.ok(
        result.output:find("Could not read blocker gone:00000001 of " .. cards[1].id, 1, true),
        result.output
    )
    testing.ok(result.output:find("No stale cards.", 1, true), result.output)

    -- Warn the same way for a blocker the other board does not hold
    backend.held =
        { { kind = "blocked_by", id = "ffffffff-aaaa-4aaa-8aaa-aaaaaaaaaaaa", board = "ci" } }
    result = cmd_board.run("stale", {}, backend, NOW)
    testing.ok(result.output:find("Could not read blocker ci:ffffffff", 1, true), result.output)
    testing.ok(result.output:find("%.\n?$"), result.output)
end)

testing.test("stale lists every needs:human card apart at any age, and never as stale", function()
    -- Label four cards of every age needs:human
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.READY,
    }, { 9, 20, 50, 60, 1 }, { {}, human, human, human, human })
    cards[2].color = nil

    -- Expect them listed apart from the stale card
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "00000001  Ready  9d  unsized  Card 1",
            "",
            "for the owner (needs:human):",
            "00000003  Blocked  50d  unsized  Card 3",
            "",
            "moved by the owner, remove needs:human:",
            "00000004  Done     60d  unsized  Card 4",
            "00000002  Backlog  20d  unsized  Card 2",
            "00000005  Ready    1d   unsized  Card 5",
            "",
            "unsized outside Icebox:",
            "00000002  Backlog  Card 2",
        }, "\n")
    )

    -- Expect a stale needs:human card listed apart and not as stale
    cards, times = aged({ support.COLUMN_NAME.READY }, { 9 }, { human })
    result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Ready  9d  unsized  Card 1"
    )
end)

testing.test("stale lists a needs:human card the owner moved to Done", function()
    local cards, times = aged({ support.COLUMN_NAME.DONE }, { 60 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nmoved by the owner, remove needs:human:\n00000001  Done  60d  unsized  Card 1"
    )
end)

testing.test("stale keeps a needs:human card in Blocked out of moved by the owner", function()
    local cards, times = aged({ support.COLUMN_NAME.BLOCKED }, { 50 }, { { "needs:human" } })
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nfor the owner (needs:human):\n00000001  Blocked  50d  unsized  Card 1"
    )
end)

testing.test("stale lists an unlabelled open card whose newest comment is the owner's", function()
    -- Age five cards across the columns
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.READY,
    }, { 1, 0.5, 3, 4, 10 })
    local backend = fake(cards, times)

    -- Give each card a comment thread that ends in the owner or an agent
    local replies = {
        [cards[1].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "1" } },
        [cards[2].id] = {
            { actor = "human", at = "2026-01-01T00:00:00Z", body = "1" },
            { actor = "agent", at = "2026-01-02T00:00:00Z", body = "done" },
        },
        [cards[3].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "2" } },
        [cards[4].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "3" } },
        [cards[5].id] = { { actor = "human", at = "2026-01-01T00:00:00Z", body = "4" } },
    }
    function backend:comments(id)
        return replies[id] or {}
    end

    -- Expect the open cards the owner answered last listed apart
    local output = cmd_board.run("stale", {}, backend, NOW).output
    testing.eq(
        output,
        table.concat({
            "00000005  Ready  10d  unsized  Card 5",
            "",
            "asks nobody, add a needs label:",
            "00000003  Blocked  3d  unsized  Card 3",
            "",
            "newest comment is the owner's:",
            "00000003  Blocked  3d  unsized  Card 3",
            "00000001  Ready    1d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test(
    "stale lists the unsized cards outside Icebox at any age and leaves sized ones out",
    function()
        -- Leave four fresh cards unsized and one white
        local cards, times = aged({
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.BACKLOG,
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.DONE,
        }, { 0, 1, 2, 1, 1, 1 })
        cards[1].color = nil
        cards[3].color = "white"
        cards[4].color = nil
        cards[5].color = nil
        cards[6].color = nil

        -- Expect the unsized cards outside Icebox listed
        testing.eq(
            cmd_board.run("stale", {}, fake(cards, times), NOW).output,
            table.concat({
                "No stale cards.",
                "",
                "unsized outside Icebox:",
                "00000001  Backlog  Card 1",
                "00000003  Backlog  Card 3",
                "00000004  Ready    Card 4",
                "00000006  Done     Card 6",
            }, "\n")
        )

        -- Size them and expect none listed
        cards[1].color = "red"
        cards[3].color = "blue"
        cards[4].color = "green"
        cards[6].color = "green"
        testing.eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
    end
)

testing.test("stale lists a TODO file at the repo root", function()
    local root = support.sandbox({ ["TODO.md"] = "x\n", ["docs/TODO.md"] = "y\n" })
    local backend = fake({}, {})
    backend.root = root
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "No stale cards.\n\ntodo files, move their items onto cards:\nTODO.md\ndocs/TODO.md"
    )
end)

testing.test("stale prints no todo heading without a TODO file", function()
    local backend = fake({}, {})
    backend.root = support.sandbox({})
    testing.eq(cmd_board.run("stale", {}, backend, NOW).output, "No stale cards.")
    backend.root = nil
    testing.eq(cmd_board.run("stale", {}, backend, NOW).output, "No stale cards.")
end)

testing.test("stale names a card it could not date instead of skipping it", function()
    -- Build five cards and drop the entry time of three
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.READY,
    }, { 1, 1, 1, 1, 1 }, { {}, human, human, {}, {} })
    times[cards[1].id] = nil
    times[cards[2].id] = nil
    times[cards[3].id] = nil

    -- Expect each undated card named
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "No stale cards.\n\nCould not date "
            .. cards[1].id
            .. " Card 1.\nCould not date "
            .. cards[2].id
            .. " Card 2.\nCould not date "
            .. cards[3].id
            .. " Card 3."
    )
end)

testing.test("stale --days moves the limit", function()
    -- Age two Ready cards to 2 and 3 days
    local cards, times = aged({ support.COLUMN_NAME.READY, support.COLUMN_NAME.READY }, { 2, 3 })

    -- Raise the limit to 3 days
    local result = cmd_board.run("stale", { "--days", "3" }, fake(cards, times), NOW)
    testing.eq(result.output, "00000002  Ready  3d  unsized  Card 2")

    -- Lower it to 1 day
    result = cmd_board.run("stale", { "--days", "1" }, fake(cards, times), NOW)
    testing.eq(
        result.output,
        "00000002  Ready  3d  unsized  Card 2\n00000001  Ready  2d  unsized  Card 1"
    )
end)

do
    local function lead_cards()
        local lead, human = { "needs:lead" }, { "needs:lead", "needs:human" }
        local cards, times = aged({
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
        }, { 0, 0, 0, 0, 0, 0 }, { lead, lead, human, lead, lead, {} })
        for index, hours in ipairs({ 3, 0.5, 5, 5, 7, 9 }) do
            local at = NOW - hours * box.SECONDS_PER_HOUR
            times[cards[index].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", at)
        end
        return cards, times
    end

    testing.test("stale lists a Blocked needs:lead card past an hour, oldest first", function()
        local cards, times = lead_cards()
        local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
        testing.eq(
            result.output,
            table.concat({
                "No stale cards.",
                "",
                "for the owner (needs:human):",
                "00000003  Blocked  0d  unsized  Card 3",
                "",
                "for a lead (needs:lead):",
                "00000005  Blocked  7h  unsized  Card 5",
                "00000001  Blocked  3h  unsized  Card 1",
                "",
                "asks nobody, add a needs label:",
                "00000006  Blocked  0d  unsized  Card 6",
            }, "\n")
        )
    end)

    testing.test("stale --lead-hours moves the bound and refuses a bad value", function()
        -- Age several Blocked needs:lead cards
        local cards, times = lead_cards()

        -- Raise the bound to 4 hours and expect only the older cards
        local result = cmd_board.run("stale", { "--lead-hours", "4" }, fake(cards, times), NOW)
        testing.ok(
            result.output:find(
                "for a lead (needs:lead):\n00000005  Blocked  7h  unsized  Card 5",
                1,
                true
            )
        )
        testing.ok(not result.output:find("Card 1", 1, true), result.output)

        -- Refuse a bad or missing value
        for _, word in ipairs({ "0", "x", "1.5", "" }) do
            testing.eq(
                cmd_board.run("stale", { "--lead-hours", word }, fake({}), NOW).code,
                2,
                word
            )
        end
        testing.eq(cmd_board.run("stale", { "--lead-hours" }, fake({}), NOW).code, 2)
    end)

    local FLIGHT_HEAD = "in flight, no claim and quiet for "

    local function flight_cards()
        local columns = {
            support.COLUMN_NAME.PROGRESS,
            support.COLUMN_NAME.REVIEW,
            support.COLUMN_NAME.VERIFY,
            support.COLUMN_NAME.READY,
        }
        return aged(columns, { 2, 0.5, 3, 3 })
    end

    testing.test("stale lists an unclaimed in-flight card quiet for a day", function()
        local cards, times = flight_cards()
        local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
        testing.eq(
            result.output,
            table.concat({
                "No stale cards.",
                "",
                FLIGHT_HEAD .. "24 hours:",
                "00000003  Verify       72h  unsized  Card 3",
                "00000001  In Progress  48h  unsized  Card 1",
            }, "\n")
        )
    end)

    testing.test("stale lists a stale in-flight card once", function()
        local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 10 })
        local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
        testing.eq(result.output, "00000001  In Progress  10d  unsized  Card 1")
        testing.ok(not result.output:find(FLIGHT_HEAD, 1, true), result.output)
    end)

    testing.test("stale keeps an undated in-flight card off the flight list", function()
        local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 2 })
        times[cards[1].id] = nil
        local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
        testing.eq(result.output, "No stale cards.\n\nCould not date " .. cards[1].id .. " Card 1.")
        testing.ok(not result.output:find(FLIGHT_HEAD, 1, true), result.output)
    end)

    testing.test("stale keeps a claimed or recently commented card off the flight list", function()
        local cards, times = flight_cards()
        cards[1].claimant = "dotfiles/implementer/a"
        local backend = fake(cards, times)
        backend.listed = { { actor = "agent", at = "2026-10-27T10:00:00Z", body = "status" } }
        local result = cmd_board.run("stale", {}, backend, NOW)
        testing.eq(result.output, "No stale cards.")
    end)

    testing.test("stale --flight-hours moves the bound and refuses a bad value", function()
        -- Age the in-flight cards
        local cards, times = flight_cards()

        -- Raise the bound to 60 hours and expect only the older cards
        local result = cmd_board.run("stale", { "--flight-hours", "60" }, fake(cards, times), NOW)
        testing.ok(result.output:find(FLIGHT_HEAD .. "60 hours:", 1, true), result.output)
        testing.ok(result.output:find("Card 3", 1, true), result.output)
        testing.ok(not result.output:find("Card 1", 1, true), result.output)

        -- Refuse a bad or missing value
        for _, word in ipairs({ "0", "x", "1.5", "" }) do
            testing.eq(
                cmd_board.run("stale", { "--flight-hours", word }, fake({}), NOW).code,
                2,
                word
            )
        end
        testing.eq(cmd_board.run("stale", { "--flight-hours" }, fake({}), NOW).code, 2)
    end)

    local function held_leads()
        -- Build four Blocked lead cards, one of them a run card
        local lead = { board.NEEDS_LEAD }
        local cards, times = aged({
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
        }, { 0, 0, 0, 0 }, { lead, { board.NEEDS_LEAD, board.RUN }, lead, lead })

        -- Date every card five hours back
        for _, card in ipairs(cards) do
            times[card.id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 5 * box.SECONDS_PER_HOUR)
        end

        -- Claim one card and let open cards block two
        cards[4].claimant = "someone"
        local backend = fake(cards, times)
        backend.blockers = { [cards[3].id] = true, [cards[4].id] = true }
        return backend
    end

    testing.test("stale lead rows leave out a run card", function()
        local result = cmd_board.run("stale", {}, held_leads(), NOW)
        testing.ok(not result.output:find("Card 2", 1, true), result.output)
        testing.ok(result.output:find("Card 1", 1, true), result.output)
    end)

    testing.test("stale lead rows leave out a card an open card blocks", function()
        local result = cmd_board.run("stale", {}, held_leads(), NOW)
        testing.ok(not result.output:find("Card 3", 1, true), result.output)
    end)

    testing.test("stale lead rows keep a claimed card that is blocked", function()
        local result = cmd_board.run("stale", {}, held_leads(), NOW)
        testing.ok(result.output:find("Card 4", 1, true), result.output)
    end)

    testing.test("stale lead rows leave out an epic with an open child", function()
        local backend = held_leads()
        local card = backend:cards()[1]
        card.epic = { done = 0, total = 1 }
        local result = cmd_board.run("stale", {}, backend, NOW)
        testing.ok(not result.output:find("Card 1", 1, true), result.output)
    end)

    testing.test("stale planner rows leave out a run card and keep a free one", function()
        -- Build a free planner card and a run planner card
        local cards, times = aged({
            support.COLUMN_NAME.BLOCKED,
            support.COLUMN_NAME.BLOCKED,
        }, { 0, 0 }, { { board.NEEDS_PLANNER }, { board.NEEDS_PLANNER, board.RUN } })

        -- Date both five hours back
        for _, card in ipairs(cards) do
            times[card.id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 5 * box.SECONDS_PER_HOUR)
        end

        -- Expect only the free card listed
        local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
        testing.ok(result.output:find("Card 1", 1, true), result.output)
        testing.ok(not result.output:find("Card 2", 1, true), result.output)
    end)

    testing.test("stale refuses when the blockers of a lead card cannot be read", function()
        local backend = held_leads()
        backend.blocked_error = "pomb is down"
        local result = cmd_board.run("stale", {}, backend, NOW)
        testing.eq(result.code, 1)
    end)
end

testing.test("next --column blocked asks the backend for a needs:lead card", function()
    -- Ask for the Blocked column
    local backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:lead" })

    -- Ask with no column
    backend = fake(sample())
    cmd_board.run("next", {}, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.READY, nil })

    -- Refuse the Done column
    testing.eq(cmd_board.run("next", { "--column", support.Column.DONE }, fake(sample())).code, 2)
end)

testing.test("next --column blocked skips a needs:human card and a claimed one", function()
    -- Build Blocked lead cards, one of them needs:human and one claimed
    local lead = { "needs:lead" }
    local cards = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.BLOCKED,
    }, { 0, 0, 0, 0, 0 }, { { "needs:lead", "needs:human" }, lead, lead, lead, lead })
    cards[2].claimant = "someone"

    -- Expect the first free lead card
    local result = cmd_board.run("next", { "--column", support.Column.BLOCKED }, fake(cards))
    testing.ok(result.output:find("00000003", 1, true), result.output)

    -- Claim it and strip the label of the last and expect none
    cards[3].claimant = "someone"
    cards[5].labels = {}
    testing.eq(
        cmd_board.run("next", { "--column", support.Column.BLOCKED }, fake(cards)).output,
        "No cards in Blocked."
    )
end)

testing.test("stale lists a needs:lead card with an owner comment once", function()
    -- Age a Blocked needs:lead card and let the owner comment last
    local cards, times = aged({ support.COLUMN_NAME.BLOCKED }, { 0 }, { { "needs:lead" } })
    times[cards[1].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - 3 * box.SECONDS_PER_HOUR)
    local backend = fake(cards, times)
    function backend:comments()
        return { { actor = "human", at = "2026-01-01T00:00:00Z", body = "yes" } }
    end

    -- Expect the lead list alone and no owner-comment list
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        "No stale cards.\n\nfor a lead (needs:lead):\n00000001  Blocked  3h  unsized  Card 1"
    )
end)

testing.test("stale lists a Blocked needs:planner card apart from the lead ones", function()
    -- Build planner, lead and needs:human cards
    local planner = { "needs:planner" }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
    }, { 0, 0, 0, 0 }, {
        planner,
        { "needs:lead" },
        { "needs:planner", "needs:human" },
        planner,
    })

    -- Date them several hours back
    for index, hours in ipairs({ 5, 3, 9, 9 }) do
        local at = NOW - hours * box.SECONDS_PER_HOUR
        times[cards[index].id] = os.date("!%Y-%m-%dT%H:%M:%S+00:00", at)
    end

    -- Expect a lead list and a planner list apart
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.ok(
        result.output:find(
            "for a lead (needs:lead):\n00000002  Blocked  3h  unsized  Card 2",
            1,
            true
        ),
        result.output
    )
    testing.ok(
        result.output:find(
            "for a planner (needs:planner):\n00000001  Blocked  5h  unsized  Card 1",
            1,
            true
        ),
        result.output
    )
    testing.ok(not result.output:find("Card 4", 1, true), result.output)

    -- Raise the bound past the planner card's age
    result = cmd_board.run("stale", { "--lead-hours", "6" }, fake(cards, times), NOW)
    testing.ok(not result.output:find("for a planner", 1, true), result.output)
end)

testing.test("stale lists a Blocked card that asks nobody", function()
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.READY,
    }, { 2, 5, 1 }, { {}, {}, {} })
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.eq(
        result.output,
        table.concat({
            "No stale cards.",
            "",
            "asks nobody, add a needs label:",
            "00000002  Blocked  5d  unsized  Card 2",
            "00000001  Blocked  2d  unsized  Card 1",
        }, "\n")
    )
end)

testing.test("stale leaves a labelled Blocked card off the asks nobody list", function()
    local labels = { { "needs:human" }, { "needs:lead" }, { "needs:planner" } }
    local cards, times = aged({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BLOCKED,
    }, { 2, 2, 2 }, labels)
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    testing.ok(not result.output:find("asks nobody", 1, true), result.output)
end)

testing.test("next --column blocked --for planner asks for a needs:planner card", function()
    -- Ask for a planner card
    local backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "planner" }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:planner" })

    -- Ask for a lead card
    backend = fake(sample())
    cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "lead" }, backend)
    testing.eq(backend.calls[1], { "next", support.COLUMN_NAME.BLOCKED, "needs:lead" })

    -- Refuse the flag without the Blocked column and an unknown role
    testing.eq(cmd_board.run("next", { "--for", "planner" }, fake(sample())).code, 2)
    testing.eq(
        cmd_board.run("next", { "--column", support.Column.BLOCKED, "--for", "x" }, fake(sample())).code,
        2
    )
end)

testing.test("time logs the minutes, role and note on the card", function()
    local backend = fake(sample())
    local result = cmd_board.run(
        "time",
        { "11111111-a", "25", "--as", "planner", "--note", "scoped it" },
        backend
    )
    testing.eq(result.output, "logged 25 minutes as planner on 11111111")
    testing.eq(backend.calls, { { "log_time", ID_A, 25, "planner", "scoped it" } })
end)

testing.test("time refuses bad minutes and a missing role with a usage error", function()
    local backend = fake(sample())
    for _, words in ipairs({
        { "11111111-a", "0", "--as", "planner" },
        { "11111111-a", "1441", "--as", "planner" },
        { "11111111-a", "2.5", "--as", "planner" },
        { "11111111-a", "0x19", "--as", "planner" },
        { "11111111-a", "1e1", "--as", "planner" },
        { "11111111-a", "-5", "--as", "planner" },
        { "11111111-a", "soon", "--as", "planner" },
        { "11111111-a", "25" },
        { "11111111-a", "25", "--as", "  " },
        { "11111111-a", "--as", "planner" },
    }) do
        testing.eq(cmd_board.run("time", words, backend).code, 2, table.concat(words, " "))
    end
    testing.eq(#backend.calls, 0)
end)

testing.test("time start refuses a needs:human card and a second clock on one card", function()
    -- Point the clock state at a fresh directory and label the second card needs:human
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local cards = sample()
    cards[2].labels = { "needs:human" }
    local backend = fake(cards)

    -- Start clocks, then stop one twice
    local first = cmd_board.run("time", { "start", "11111111-a", "--as", "planner" }, backend)
    local second = cmd_board.run("time", { "start", "11111111-a", "--as", "reviewer" }, backend)
    local human = cmd_board.run("time", { "start", "11111111-b", "--as", "planner" }, backend)
    local bare = cmd_board.run("time", { "start", "11111111-a" }, backend)
    local stopped = cmd_board.run("time", { "stop", "11111111-a" }, backend)
    local again = cmd_board.run("time", { "stop", "11111111-a" }, backend)
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect one clock per card, none on a needs:human card and a refusal to stop twice
    testing.eq(first.output, "started the planner clock on 11111111")
    testing.eq(second.code, 1)
    testing.eq(human.code, 1)
    testing.eq(bare.code, 2)
    testing.eq(stopped.output, "logged nothing as planner on 11111111, under a minute")
    testing.eq(again.code, 1)
end)

testing.test(
    "a move from In Progress to Review logs the implementer and starts a reviewer",
    function()
        -- Point the clock state at a fresh directory and claim an In Progress card
        local previous = dev_os.getenv("XDG_STATE_HOME") or ""
        dev_os.setenv("XDG_STATE_HOME", support.tempdir())
        local name = "dotfiles/implementer/11111111"
        local card = colored("green")
        card.outcomes = outcomes(2)
        card.column = PROGRESS_NAME
        card.claimant = name
        local backend = fake({ card })

        -- Age the implementer clock to 40 minutes
        local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 40 * 60)

        -- Move the card to Review as its claimant and read the clock that runs after
        local result
        as_agent(name, function()
            result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
        end)
        local ticking = role_clock.read(ID_C)
        restore()
        dev_os.setenv("XDG_STATE_HOME", previous)

        -- Expect the implementer's time logged and a reviewer clock started
        testing.eq(started.code, nil, started.message)
        testing.eq(result.message, nil)
        testing.eq(backend.calls[#backend.calls], { "log_time", ID_C, 40, "implementer", nil })
        testing.eq(ticking.role, support.ROLE.REVIEWER)
        testing.eq(ticking.start, support.CLOCK_START + 40 * 60)
    end
)

testing.test("time prints the refusal of the backend", function()
    local backend = fake(sample())
    backend.refusal = "A local board holds no time entries."
    local result = cmd_board.run("time", { "11111111-a", "5", "--as", "lead" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "A local board holds no time entries.")
end)

testing.test("escalate posts the tier and reason to the endpoint", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner", "docs" }
    local backend = fake(cards)
    local result =
        cmd_board.run("escalate", { "11111111-a", "outcome", "2", "is", "bogus" }, backend)
    testing.eq(result.output, "escalated 11111111 to needs:lead")
    testing.eq(backend.calls, { { "escalate", ID_A, "lead", "outcome 2 is bogus", nil } })
end)

testing.test("escalate refuses a card without needs:planner and an empty reason", function()
    local backend = fake(blocked_cards())
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not needs:planner", 1, true), result.message)
    testing.eq(cmd_board.run("escalate", { "11111111-a" }, backend).code, 2)
    testing.eq(cmd_board.run("escalate", { "11111111-a", "  " }, backend).code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses outside Blocked for a needs:planner card", function()
    local cards = sample()
    cards[1].labels = { "needs:planner" }
    cards[1].column = support.COLUMN_NAME.BACKLOG
    local backend = fake(cards)
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("waits in Blocked", 1, true), result.message)
    testing.ok(result.message:find(support.COLUMN_NAME.BACKLOG, 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses lead on a Blocked card that already carries needs:lead", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:lead" }
    local backend = fake(cards)
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not needs:planner", 1, true), result.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate refuses the ask flags and points to dev board ask", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner" }
    local backend = fake(cards)
    for _, flag in ipairs({ "--question", "--choice", "--recommend", "--why" }) do
        local result = cmd_board.run("escalate", { "11111111-a", flag, "x" }, backend)
        testing.eq(result.code, 2, flag)
        testing.ok(result.message:find(flag, 1, true), result.message)
        testing.ok(result.message:find("dev board ask", 1, true), result.message)
    end
    testing.eq(cmd_board.run("escalate", { "11111111-a", "--why=x" }, backend).code, 2)
    testing.eq(#backend.calls, 0)
end)

testing.test("escalate prints the refusal and writes nothing", function()
    local cards = blocked_cards()
    cards[1].labels = { "needs:planner" }
    local backend = fake(cards)
    backend.refusal = "pomb answered 403: card_locked"
    local result = cmd_board.run("escalate", { "11111111-a", "why" }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, "Pomb answered 403: card_locked.")
    testing.eq(#backend.calls, 1)
    testing.eq(backend.calls[1][1], "escalate")
end)

testing.test("stale refuses a bad --days with a usage error", function()
    for _, word in ipairs({ "0", "-1", "x", "1.5", "" }) do
        local result = cmd_board.run("stale", { "--days", word }, fake({}), NOW)
        testing.eq(result.code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--days" }, fake({}), NOW).code, 2)
    testing.eq(cmd_board.run("stale", { "extra" }, fake({}), NOW).code, 2)
end)

testing.test("stale lists untouched Icebox cards", function()
    -- Age five Icebox cards, one of them needs:human
    local human = { "needs:human" }
    local cards, times = aged({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.READY,
    }, { 45, 31, 29, 90, 60, 1 }, { {}, {}, {}, {}, human, {} })
    local backend = fake(cards, times)

    -- Touch two of them with a recent comment and an old one
    function backend:comments(id)
        if id == cards[2].id then
            return { { at = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 2 * box.SECONDS_PER_DAY) } }
        end
        if id == cards[4].id then
            return { { at = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - 40 * box.SECONDS_PER_DAY) } }
        end
        return {}
    end

    -- Expect the untouched cards past the default window
    testing.eq(
        cmd_board.run("stale", {}, backend, NOW).output,
        table.concat({
            "No stale cards.",
            "",
            "for the owner (needs:human):",
            "00000005  Icebox  60d  unsized  Card 5",
            "",
            "icebox, untouched for 30 days:",
            "00000001  Icebox  45d  unsized  Card 1",
            "00000004  Icebox  40d  unsized  Card 4",
        }, "\n")
    )

    -- Expect a narrower window to list more
    testing.eq(
        cmd_board.run("stale", { "--icebox-days", "10" }, backend, NOW).output,
        table.concat({
            "No stale cards.",
            "",
            "for the owner (needs:human):",
            "00000005  Icebox  60d  unsized  Card 5",
            "",
            "icebox, untouched for 10 days:",
            "00000001  Icebox  45d  unsized  Card 1",
            "00000004  Icebox  40d  unsized  Card 4",
            "00000003  Icebox  29d  unsized  Card 3",
        }, "\n")
    )
end)

testing.test(
    "stale keeps its output when an Icebox card cannot be dated or its comments read",
    function()
        -- Leave one Icebox card undated
        local cards, times = aged({
            support.COLUMN_NAME.READY,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.ICEBOX,
            support.COLUMN_NAME.ICEBOX,
        }, { 9, 50, 50, 50 })
        times[cards[2].id] = nil
        local backend = fake(cards, times)

        -- Fail the comment read of the next one and give the last an undated comment
        function backend:comments(id)
            if id == cards[3].id then
                return nil, "boom"
            end
            return { { at = "later" } }
        end

        -- Expect the stale card listed and the other three named
        testing.eq(
            cmd_board.run("stale", {}, backend, NOW).output,
            "00000001  Ready  9d  unsized  Card 1\n\nCould not date "
                .. cards[2].id
                .. " Card 2.\nCould not read the comments of "
                .. cards[3].id
                .. " Card 3.\nCould not read the comments of "
                .. cards[4].id
                .. " Card 4."
        )
    end
)

testing.test("stale never lists the landing turn card", function()
    local cards, times = aged(
        { support.COLUMN_NAME.ICEBOX, support.COLUMN_NAME.ICEBOX },
        { 60, 60 }
    )
    cards[1].name = "landing turn"
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nicebox, untouched for 30 days:\n00000002  Icebox  60d  unsized  Card 2"
    )
end)

testing.test("stale counts an Icebox card exactly at the limit as untouched", function()
    local cards, times = aged(
        { support.COLUMN_NAME.ICEBOX, support.COLUMN_NAME.ICEBOX },
        { 30, 29 }
    )
    testing.eq(
        cmd_board.run("stale", {}, fake(cards, times), NOW).output,
        "No stale cards.\n\nicebox, untouched for 30 days:\n00000001  Icebox  30d  unsized  Card 1"
    )
end)

testing.test("stale refuses a bad --icebox-days with a usage error", function()
    for _, word in ipairs({ "0", "-1", "x", "1.5", "" }) do
        testing.eq(cmd_board.run("stale", { "--icebox-days", word }, fake({}), NOW).code, 2, word)
    end
    testing.eq(cmd_board.run("stale", { "--icebox-days" }, fake({}), NOW).code, 2)
end)

testing.test("stale says so when nothing is stale", function()
    testing.eq(cmd_board.run("stale", {}, fake({}), NOW).output, "No stale cards.")
    local cards, times = aged({ support.COLUMN_NAME.READY }, { 1 })
    testing.eq(cmd_board.run("stale", {}, fake(cards, times), NOW).output, "No stale cards.")
end)

testing.test("stale fails on a column time it cannot read", function()
    local cards = aged({ support.COLUMN_NAME.READY }, { 9 })
    local result = cmd_board.run("stale", {}, fake(cards, { [cards[1].id] = "yesterday" }), NOW)
    testing.eq(result.code, 1)
end)

local BOARDS = '[{"id":"board-1","name":"dotfiles","archived":false}]'
local DETAIL = '{"id":"board-1","name":"dotfiles","swimlanes":[],"columns":['
    .. '{"id":"col-icebox","name":"Icebox"},{"id":"col-backlog","name":"Backlog"},'
    .. '{"id":"col-ready","name":"Ready"},{"id":"col-progress","name":"In Progress"},'
    .. '{"id":"col-review","name":"Review"},{"id":"col-blocked","name":"Blocked"},'
    .. '{"id":"col-done","name":"Done","is_done":true}]}'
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

---Pick the first request of a log that starts with `start`, with the header lines below it.
local function block(log, start)
    local found
    for line in log:gmatch("[^\n]+") do
        if line:sub(1, #start) == start then
            found = { line }
        elseif found and line:sub(1, 2) == "  " then
            found[#found + 1] = line
        elseif found then
            break
        end
    end
    return found and table.concat(found, "\n")
end

local function base_url(root)
    return SERVERS[root].url
end

---Close the server's port so that a request is refused at the connection, as curl exit 7 was.
local function refuse_connections(root)
    dev_os.run({ "kill", SERVERS[root].pid }, { stderr = "null" })
    dev_os.nap(0.2)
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

---How many POST requests a log holds.
local function post_count(log)
    local _, count = ("\n" .. log):gsub("\nPOST ", "")
    return count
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

    -- Stub the security, sleep and pass commands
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
            "        " .. dev_os.which("sleep") .. " 0.05",
            "    done",
            "fi",
            "exec " .. dev_os.which("sleep") .. ' "$nap"',
            "",
        }, "\n")
    )
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            'printf "pass %s opts=%s\\n" "$*" "$PASSWORD_STORE_GPG_OPTS" >>"$ROOT/calls"',
            'env >"$ROOT/env"',
            opts.locked and "exit 1" or ('echo "' .. TOKEN .. '"'),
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

testing.test("every subcommand without a [board] section says so and exits 1", function()
    -- Give a project with no board section
    local root, home = sandbox({ project = "" })

    -- Run each subcommand and expect the refusal
    for _, args in ipairs({ { "board", "status" }, { "board", "ls" }, { "board", "next" } }) do
        local out, code = dev(root, home, args)
        testing.eq(out, "This project has no board.\n")
        testing.eq(code, 1)
    end

    -- Expect no call to pass and no request
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)

testing.test("status prints the backend and the board without reaching out", function()
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: pomb\nboard: dotfiles\n")
    testing.eq(code, 0)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)

testing.test("boards lists every board the token sees and columns reads one by name", function()
    -- Give the token two boards
    local boards = '[{"id":"board-1","name":"dotfiles","archived":false},'
        .. '{"id":"board-2","name":"General","archived":false}]'
    local root, home = sandbox()
    assert(fs.write(root .. "/boards.json", boards))
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"General","swimlanes":[],"columns":['
                .. '{"id":"c1","name":"Todo"},{"id":"c2","name":"Doing"},'
                .. '{"id":"c3","name":"Finished","is_done":true}]}'
        )
    )

    -- List the boards
    local out, code = dev(root, home, { "board", "boards" })
    testing.eq(code, 0, out)
    testing.eq(out, "dotfiles\nGeneral\n")

    -- Read the columns of the default board and of the other board by name
    local columns = table.concat({
        "Icebox",
        "Backlog",
        "Ready",
        "In Progress",
        "Review",
        "Blocked",
        "Done (done)",
        "",
    }, "\n")
    out, code = dev(root, home, { "board", "columns" })
    testing.eq(code, 0, out)
    testing.eq(out, columns)
    out, code = dev(root, home, { "board", "columns", "General" })
    testing.eq(code, 0, out)
    testing.eq(out, table.concat({ "Todo", "Doing", "Finished (done)", "" }, "\n"))
    out, code = dev(root, home, { "board", "columns", "dotfiles" })
    testing.eq(code, 0, out)
    testing.eq(out, columns)

    -- Refuse an unknown board and a stray argument
    out, code = dev(root, home, { "board", "columns", "nosuch" })
    testing.eq(code, 1, out)
    testing.ok(out:find("no board named nosuch", 1, true), out)
    out, code = dev(root, home, { "board", "columns", "dotfiles", "extra" })
    testing.eq(code, 2, out)
end)

testing.test("columns marks a column that clears blockers or is blocked", function()
    -- Give a second board with a clearing, a blocked and a done column
    local root, home = sandbox()
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-2","name":"General","archived":false}]'
        )
    )
    assert(
        fs.write(
            root .. "/general.json",
            '{"id":"board-2","name":"General","swimlanes":[],"columns":['
                .. '{"id":"c1","name":"Todo"},'
                .. '{"id":"c2","name":"Released","clears_blockers":true},'
                .. '{"id":"c3","name":"Stuck","is_blocked":true},'
                .. '{"id":"c4","name":"Finished","is_done":true,"clears_blockers":true}]}'
        )
    )

    -- Read its columns
    local out, code = dev(root, home, { "board", "columns", "General" })
    testing.eq(code, 0, out)
    testing.eq(
        out,
        table.concat({
            "Todo",
            "Released (clears blockers)",
            "Stuck (blocked)",
            "Finished (done) (clears blockers)",
            "",
        }, "\n")
    )
end)

testing.test("the board name defaults to the project directory", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            "",
        }, "\n"),
    })
    local out = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: pomb\nboard: " .. fs.basename(root) .. "\n")
end)

testing.test("a local board that was never laid out says to run init", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "ls" })
    testing.ok(out:find("Run `dev board init`.\n", 1, true), out)
    testing.eq(code, 1)
    out, code = dev(root, home, { "board", "status" })
    testing.eq(out, "backend: local\nboard: " .. fs.basename(root) .. "\n")
end)

testing.test("an unknown backend is refused", function()
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "jira"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, { "board", "status" })
    testing.ok(out:find('must be "pomb" or "local"', 1, true), out)
    testing.eq(code, 1)
end)

testing.test("ls lists the cards in column order through pass and http", function()
    -- Run ls against the fake server
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the cards in column order
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({
            "cccccccc  Backlog  Unsized     -     Early",
            "11111111  Ready    1 Pomodoro  docs  First",
            "11111111  Ready    unsized     -     Second",
            "",
        }, "\n")
    )

    -- Expect the token read through pass and the export fetched over http
    local calls = read(root, "calls")
    testing.ok(
        calls:find(
            "pass show secrets/worker/token/pomb opts=--pinentry-mode error --batch",
            1,
            true
        ),
        calls
    )
    testing.ok(requests(root):find("GET /api/boards/board-1/export-data", 1, true), requests(root))
end)

---Run `ls` on an export of `extra` more cards and count the requests it made.
---@param extra integer how many cards to add to the export
---@return integer requests the requests the list made
local function ls_cost(extra)
    -- Build the extra cards
    local tasks = {}
    for index = 1, extra do
        tasks[#tasks + 1] = support.pomb_export_task({
            id = string.format("%08x-eeee-4eee-8eee-eeeeeeeeeeee", index),
            name = "Card " .. index,
            column_id = READY_COLUMN,
            position = index + 10,
            color_id = "yellow-id",
            fields = FIRST_CARD.fields,
        })
    end

    -- Run ls on an export that holds them
    local more = #tasks > 0 and (table.concat(tasks, ",") .. ",") or ""
    local root, home = sandbox({ export = (EXPORT:gsub('^{"tasks":%[', '{"tasks":[' .. more, 1)) })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 0, out)

    -- Count the requests it made
    return request_count(requests(root))
end

testing.test("ls makes the same requests for 3 cards as for 60", function()
    local few = ls_cost(0)
    testing.eq(ls_cost(57), few)
end)

testing.test("the token reaches the server in a header and nowhere else", function()
    -- Run ls with the most verbose output
    local root, home = sandbox()
    local out = dev(root, home, { "-vv", "board", "ls" })

    -- Expect the token in the request header and nowhere else
    testing.ok(
        requests(root):find("  Authorization: Bearer " .. TOKEN .. "\n", 1, true),
        requests(root)
    )
    testing.eq(out:find(TOKEN, 1, true), nil)
    testing.eq(read(root, "calls"):find(TOKEN, 1, true), nil)

    -- Expect no token in the output of a move either
    out = dev(root, home, { "-v", "board", "move", "11111111-a", support.Column.DONE })
    testing.eq(out:find(TOKEN, 1, true), nil)
end)

testing.test("the token is not in the environment pass is started with", function()
    local root, home = sandbox()
    dev(root, home, { "board", "ls" })
    testing.eq(read(root, "env"):find(TOKEN, 1, true), nil)
end)

testing.test("a locked store fails at once and no request is sent", function()
    local root, home = sandbox({ locked = true })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable: Pass is locked", 1, true), out)
    testing.eq(requests(root), "")
end)

local BOARD = dev_os.quote(runtime.exe) .. " __board "

local function occurrences(text, word)
    return select(2, text:gsub(word, ""))
end

local function pass_stub(root, lock)
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            'echo "start $$ held=$(flock -n "'
                .. lock
                .. '" true && echo 0 || echo 1)" >>"$ROOT/events"',
            "sleep 1",
            'echo "end $$" >>"$ROOT/events"',
            'echo "' .. TOKEN .. '"',
            "",
        }, "\n")
    )
end

local function shell(root, lock, script, secs)
    return dev_os.capture({ "sh", "-c", script }, {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            ROOT = root,
            DEV_PASS_LOCK = lock,
            DEV_PASS_LOCK_SECS = secs or "60",
        },
        stderr = "stdout",
    })
end

testing.test("concurrent pass reads queue on one lock and none times out", function()
    -- Stub a slow pass that logs when it starts and ends
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Start three readers at once
    local cmd = BOARD .. "passlock Agents/x"
    local out = shell(root, lock, "(" .. cmd .. ") & (" .. cmd .. ") & (" .. cmd .. ") & wait")
    testing.eq(select(2, out:gsub(TOKEN, "")), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    testing.eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    testing.eq(occurrences(read(root, "events"), "held=1"), 3)
end)

local HOLD_THEN_KILL = "( flock 9; exec /bin/sleep 20 ) 9>%s & holder=$!; /bin/sleep 0.5; "
    .. "kill $holder; wait $holder 2>/dev/null; "

testing.test("readers queued after a killed holder never overlap", function()
    -- Stub a slow pass that logs when it starts and ends
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Kill a holder of the lock, then start three readers at once
    local cmd = BOARD .. "passlock Agents/x"
    local out = shell(
        root,
        lock,
        HOLD_THEN_KILL:format(lock) .. "(" .. cmd .. ") & (" .. cmd .. ") & (" .. cmd .. ") & wait",
        "30"
    )
    testing.eq(occurrences(out, TOKEN), 3, out)

    -- Expect the reads one after the other
    local order = {}
    for kind in read(root, "events"):gmatch("(%a+) %d+") do
        order[#order + 1] = kind
    end
    testing.eq(order, { "start", "end", "start", "end", "start", "end" })

    -- Expect each read to have held the lock
    testing.eq(occurrences(read(root, "events"), "held=1"), 3)
end)

testing.test("a lock held by a live process times out with 124", function()
    -- Stub a slow pass
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)

    -- Hold the lock from a live process and read with a one second limit
    local out = shell(
        root,
        lock,
        "( flock 9; exec /bin/sleep 20 ) 9>"
            .. lock
            .. " & holder=$!; /bin/sleep 0.5; "
            .. BOARD
            .. "passlock Agents/x; echo code=$?; kill $holder",
        "1"
    )

    -- Expect the timeout code and no token
    testing.ok(out:find("code=124", 1, true), out)
    testing.eq(out:find(TOKEN, 1, true), nil)
end)

testing.test("a process reads each pass entry once", function()
    -- Write a script that reads the same token twice
    local root, home = sandbox()
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local a = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "local b = pomb.token('pass:secrets/worker/token/pomb'); "
            .. "print(a == b and a ~= nil)"
    )

    -- Run it against the sandbox's stubs
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })

    -- Expect one pass call
    testing.eq(code, 0, out)
    testing.eq(out, "true\n")
    testing.eq(select(2, read(root, "calls"):gsub("pass show", "")), 1)
end)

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

local function passlock_once(root, entry)
    return shell(
        root,
        root .. "/pass.lock",
        BOARD .. "passlock " .. (entry or "Agents/x") .. "; echo code=$?"
    )
end

testing.test("a pass read is stored in the Keychain and the next read skips pass", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read once and expect the token stored
    local out = passlock_once(root)
    testing.eq(out, TOKEN .. "\ncode=0\n")
    testing.eq(read(root, "kc"), TOKEN .. "\n")

    -- Read again and expect the Keychain to answer without pass
    out = passlock_once(root)
    testing.eq(out, TOKEN .. "\nkeychain\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("the token is in no argument list handed to security", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read the token twice
    passlock_once(root)
    passlock_once(root)

    -- Expect the calls to security to hold no token
    local seen = read(root, "seccalls")
    testing.ok(seen:find("security -i", 1, true), seen)
    testing.eq(seen:find(TOKEN, 1, true), nil)
end)

testing.test("each pass entry has its own Keychain item", function()
    -- Stub the Keychain
    local root = sandbox()
    with_security(root)

    -- Read one entry, empty the Keychain and read another
    passlock_once(root, "Agents/x")
    assert(fs.remove(root .. "/kc"))
    passlock_once(root, "Agents/y")

    -- Expect an item put under each entry's own name
    local seen = read(root, "seccalls")
    testing.ok(seen:find("put dev-pomb-token:Agents/x\n", 1, true), seen)
    testing.ok(seen:find("put dev-pomb-token:Agents/y\n", 1, true), seen)
    testing.ok(seen:find(" -s dev-pomb-token:Agents/y -w\n", 1, true), seen)
end)

testing.test("a failing Keychain falls back to pass and never fails the read", function()
    local root = sandbox()
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            "exit 1",
            "",
        }, "\n")
    )
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 2)
end)

testing.test("a Keychain item that is not plain text is ignored", function()
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", "bad token; evil\n"))
    testing.eq(passlock_once(root), TOKEN .. "\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("a read that finds the Keychain filled after the lock releases the lock", function()
    -- Stub a Keychain that is empty at the first look and filled at the second
    local root = sandbox()
    with_security(
        root,
        table.concat({
            "#!/bin/sh",
            'if [ "$1" = find-generic-password ]; then',
            '    if [ -f "$ROOT/seen" ]; then echo "' .. TOKEN .. '"; exit 0; fi',
            '    : >"$ROOT/seen"; exit 44',
            "fi",
            "",
        }, "\n")
    )

    -- Read and expect the Keychain to answer without pass
    testing.eq(passlock_once(root), TOKEN .. "\nkeychain\ncode=0\n")
    testing.eq(occurrences(read(root, "calls"), "pass show"), 0)

    -- Expect the lock released
    testing.eq(
        shell(root, root .. "/pass.lock", "flock -n $DEV_PASS_LOCK true; echo code=$?"),
        "code=0\n"
    )
end)

testing.test(
    "dropping an item that is already gone succeeds and a failing delete does not",
    function()
        -- Drop an item that is already gone
        local root = sandbox()
        local drop = BOARD .. "keychain drop Agents/x; echo code=$?"
        with_security(
            root,
            table.concat({
                "#!/bin/sh",
                "exit 44",
                "",
            }, "\n")
        )
        testing.eq(shell(root, root .. "/pass.lock", drop), "code=0\n")

        -- Drop with a delete that fails
        with_security(
            root,
            table.concat({
                "#!/bin/sh",
                "exit 1",
                "",
            }, "\n")
        )
        testing.eq(shell(root, root .. "/pass.lock", drop), "code=1\n")
    end
)

testing.test("a refused pass read stores nothing", function()
    local root = sandbox({ locked = true })
    with_security(root)
    testing.ok(passlock_once(root):find("code=1", 1, true))
    testing.eq(fs.read(root .. "/kc"), nil)
end)

testing.test("a cached token Pomb refuses is dropped and read again from pass once", function()
    -- Cache an old token that the server refuses
    local root, home = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    override(
        root,
        { { path = "*", status = 401, body = '{"message":"bad"}', contains = OLD_TOKEN } }
    )

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect one fresh pass read and the new token cached
    testing.eq(code, 0, out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
    testing.ok(
        read(root, "seccalls"):find("delete-generic-password", 1, true),
        read(root, "seccalls")
    )
    testing.eq(read(root, "kc"), TOKEN .. "\n")
end)

testing.test("a cached token Pomb refuses stays reported when the delete fails", function()
    -- Cache an old token that the server refuses and make the delete fail
    local root, home = sandbox()
    with_security(root, SECURITY:gsub('rm %-f "%$ROOT/kc"', "exit 1", 1))
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and no pass read
    testing.eq(code, 1)
    testing.ok(out:find("Pomb answered 401", 1, true), out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
end)

testing.test("a token read fresh from pass that Pomb refuses is not retried", function()
    -- Make the server refuse every token
    local root, home = sandbox()
    with_security(root)
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the refusal reported and one pass read
    testing.eq(code, 1)
    testing.ok(out:find("Pomb answered 401", 1, true), out)
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

local function keepalive(root, ticks, tick_time, tokenfile)
    sync(root)
    return BOARD
        .. "keepalive "
        .. root
        .. "/state card 7 "
        .. ticks
        .. " "
        .. base_url(root)
        .. " Agents/x "
        .. tick_time
        .. " dotfiles/x 900"
        .. (tokenfile and " " .. tokenfile or "")
end

testing.test("the keep-alive loop drops a refused cached token", function()
    -- Cache an old token that the server refuses
    local root = sandbox()
    with_security(root)
    assert(fs.write(root .. "/kc", OLD_TOKEN .. "\n"))
    assert(fs.write(root .. "/state", "fence=7\n"))
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

    -- Run the loop for three ticks
    shell(root, root .. "/pass.lock", keepalive(root, 3, 0), "600")

    -- Expect the cached token dropped and one fresh pass read
    testing.ok(
        read(root, "seccalls"):find("delete-generic-password", 1, true),
        read(root, "seccalls")
    )
    testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

testing.test("the keep-alive loop leaves no sleep running after a TERM", function()
    -- Stub a sleep that records its pid and runs long
    local root = sandbox()
    executable(
        root .. "/bin/sleep",
        table.concat({
            "#!/bin/sh",
            'echo $$ >"$ROOT/sleeper"',
            "exec " .. dev_os.which("sleep") .. " 30",
            "",
        }, "\n")
    )
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Start the loop, wait for its sleep, then send TERM
    local out = shell(
        root,
        root .. "/pass.lock",
        "set -m; "
            .. keepalive(root, 3, 300)
            .. " & loop=$!; n=0; "
            .. 'while [ ! -s "$ROOT/sleeper" ] && [ "$n" -lt 100 ]; do '
            .. "n=$((n + 1)); "
            .. dev_os.which("sleep")
            .. " 0.1; done; "
            .. "kill $loop; wait $loop 2>/dev/null; "
            .. dev_os.which("sleep")
            .. ' 0.5; sleeper=$(cat "$ROOT/sleeper"); '
            .. 'if kill -0 "$sleeper" 2>/dev/null; then echo SLEEP_ALIVE; kill "$sleeper"; fi'
    )

    -- Expect the sleep gone
    testing.ok(not out:find("SLEEP_ALIVE", 1, true), out)
    testing.ok(fs.exists(root .. "/sleeper"), "the loop never started its sleep")
end)

testing.test("the keep-alive loop reads the token under the same lock", function()
    -- Stub a slow pass and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for one tick
    local out = shell(root, lock, keepalive(root, 1, 0), "600")

    -- Expect the read to hold the lock
    testing.ok(read(root, "events"):find("held=1", 1, true), out .. read(root, "events"))
end)

testing.test("the keep-alive loop ends after its ticks and removes its state", function()
    -- Stub a slow pass and leave a fenced state file
    local root = sandbox()
    local lock = root .. "/pass.lock"
    pass_stub(root, lock)
    assert(fs.write(root .. "/state", "fence=7\n"))

    -- Run the loop for three ticks
    shell(root, lock, keepalive(root, 3, 0), "600")

    -- Expect the state removed and three renewals
    testing.eq(fs.exists(root .. "/state"), false)
    testing.eq(occurrences(requests(root), "/owner/renew"), 3)
end)

testing.test("a token that is not plain text is refused without echoing it", function()
    -- Stub a pass that prints a token with a quote and a semicolon
    local root, home = sandbox()
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            [[echo 'bad token"; evil']],
            "",
        }, "\n")
    )

    -- Run ls
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect a refusal that does not echo the token
    testing.eq(code, 1)
    testing.ok(out:find("empty or not plain text", 1, true), out)
    testing.eq(out:find("evil", 1, true), nil)
end)

testing.test("a project config cannot choose the server or the token", function()
    -- Let the project config name its own server and token
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "[board.pomb]",
            'url = "https://evil.example"',
            'token = "pass:Other/entry"',
            "",
        }, "\n"),
    })

    -- Run ls
    dev(root, home, { "board", "ls" })

    -- Expect the user's server and token used instead
    local calls = requests(root)
    testing.eq(calls:find("evil", 1, true), nil)
    testing.eq(calls:find("Other/entry", 1, true), nil)
    testing.ok(requests(root):find("GET /api/boards", 1, true), requests(root))
end)

testing.test("a missing user url or token reference is a plain error", function()
    -- Refuse an empty user config
    local root, home = sandbox({ user = "" })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("`[board.pomb]`", 1, true), out)

    -- Refuse a token that is not a pass reference
    root, home = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "$(pass x)"',
            "",
        }, "\n"),
    })
    out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("pass:<entry>", 1, true), out)

    -- Expect no pass call and no request
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
end)

testing.test("an http error reports the server's message", function()
    local root, home = sandbox()
    override(root, { { path = "*", status = 403, body = '{"code":"x","message":"nope"}' } })
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(out:find("Board refused: Pomb answered 403: nope", 1, true), out)
end)

testing.test("an unreachable server reports the curl exit", function()
    local root, home = sandbox()
    refuse_connections(root)
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.ok(
        out:find("Board unavailable: Cannot reach " .. base_url(root) .. " (curl exit 7)", 1, true),
        out
    )
end)

testing.test("pomb refusals are full sentences", function()
    -- Refuse connections to the fake server
    local root, home = sandbox()
    refuse_connections(root)

    -- Write a script that prints the message of a failed whoami
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local b = assert(pomb.new({url = '%s', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local _, message = b:whoami(); print(message)",
        base_url(root)
    )

    -- Run it against the sandbox's stubs
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })

    -- Expect a full sentence that names the curl exit
    testing.eq(code, 0, out)
    testing.eq(out, "Board unavailable: Cannot reach " .. base_url(root) .. " (curl exit 7).\n")
end)

testing.test("unreachable classifies each recorded reason", function()
    local Reason = board.TransportReason
    local function curl(code)
        return { reason = Reason.UNREACHABLE, detail = { url = "https://p", code = code } }
    end
    local function answered(status)
        return { reason = Reason.REFUSED, detail = { status = status, message = "down." } }
    end
    local always = {
        curl(5),
        curl(6),
        curl(7),
        { reason = Reason.PASS_TIMEOUT, detail = {} },
        { reason = Reason.PASS_ENTRY, detail = { entry = "secrets/worker" } },
    }
    local only_idempotent = {
        curl(28),
        answered(502),
        answered(503),
        answered(504),
        { reason = Reason.UNREADABLE, detail = {} },
    }
    local never = {
        curl(35),
        answered(403),
        answered(500),
        answered(429),
        { reason = Reason.DENIED, detail = { status = 403 } },
        { reason = Reason.EXPIRED, detail = { status = 401 } },
        { reason = Reason.PASS_EMPTY, detail = {} },
    }
    for _, failure in ipairs(always) do
        testing.eq(pomb.unreachable(failure, false), true, failure.reason)
        testing.eq(pomb.unreachable(failure, true), true, failure.reason)
    end
    for _, failure in ipairs(only_idempotent) do
        testing.eq(pomb.unreachable(failure, false), false, failure.reason)
        testing.eq(pomb.unreachable(failure, true), true, failure.reason)
    end
    for _, failure in ipairs(never) do
        testing.eq(pomb.unreachable(failure, true), false, failure.reason)
    end
    testing.eq(pomb.unreachable(nil, true), false)
end)

testing.test("a pomb backend records why its latest request failed", function()
    local Reason = board.TransportReason
    local function failed(mode, call, asked, after)
        -- Make the server fail the way the mode says
        local root, home = sandbox()
        if mode == "refuse" then
            refuse_connections(root)
        elseif mode then
            override(root, { { path = "*", status = mode, body = '{"message":"down"}' } })
        end

        -- Write a script that prints the failure the backend recorded
        local script = string.format(
            "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
                .. "local b = assert(pomb.new({url = '%s', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
                .. "local _, m = %s; %s; local f = b:failure(%s); "
                .. "print(json.encode({reason = f and f.reason or false, code = f and f.detail.code, status = f and f.detail.status}))",
            base_url(root),
            call,
            after or "local unused = 0",
            asked or "m"
        )

        -- Run it against the sandbox's stubs
        local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
            env = {
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
        testing.eq(code, 0, out)

        -- Return what it printed
        return assert(json.decode(out), out)
    end
    testing.eq(failed(502, "b:whoami()"), { reason = Reason.REFUSED, status = 502 })
    testing.eq(failed(nil, "b:cards()"), { reason = false })
    testing.eq(
        failed("refuse", "b:whoami()", "'Board unavailable: The board has no Nope column.'"),
        { reason = false }
    )
    testing.eq(
        failed("refuse", "b:whoami()", "'Card was added but outcome 1 was not: ' .. m"),
        { reason = false }
    )
end)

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

testing.test("outcome posts a subtask and patches the Nth by its id", function()
    -- Add an outcome to a card with two
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    local out, code = dev(root, home, { "board", "outcome", "11111111", "C works" })
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 3 added\n")

    -- Tick the first
    out, code = dev(root, home, { "board", "outcome", "11111111", "--tick", "1" })
    testing.eq(out, "outcome 11111111 1 ticked by dotfiles/one\n")

    -- Reword the second
    out = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--rename", "2", "B holds", "--reason", "clearer" }
    )
    testing.eq(out, "outcome 11111111 2 reworded, tick cleared\n")

    -- Untick it
    out = dev(root, home, { "board", "outcome", "11111111", "--untick", "2" })
    testing.eq(out, "outcome 11111111 2 unticked\n")

    -- Expect one POST and a PATCH of the matching subtask for each change
    local calls = requests(root)
    testing.ok(
        calls:find("POST /", 1, true) and calls:find("/api/tasks/" .. ID_A .. "/subtasks", 1, true),
        calls
    )
    testing.ok(calls:find('body={"name":"C works"}', 1, true), calls)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-a", 1, true), calls)
    testing.ok(calls:find('body={"done":true}', 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-b", 1, true), calls)
    testing.ok(calls:find('"name":"B holds"', 1, true), calls)
    testing.ok(calls:find('body={"done":false}', 1, true), calls)
end)

testing.test("a claimed card's tick needs a name other than the claimant's", function()
    -- Give a card a live claim
    local claimed =
        export_with_subtasks_card({ holder = "project-run/a", lease_expires_at = LIVE_LEASE })
    local root, home = sandbox({ export = claimed })

    -- Refuse a tick that names no ticker
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "" }
    )
    testing.eq(code, 2, out)
    testing.ok(out:find("needs the ticker's name", 1, true), out)

    -- Refuse a tick by the claimant
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/a" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)
    testing.eq(requests(root):find('body={"done":true}', 1, true), nil)

    -- Allow an untick without a name
    out, code = dev(root, home, { "board", "outcome", "11111111", "--untick", "2" })
    testing.eq(out, "outcome 11111111 2 unticked\n", out)
    testing.ok(requests(root):find('body={"done":false}', 1, true), out)

    -- Allow a tick by another name
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/b" }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 1 ticked by project-run/b\n", out)
    testing.ok(requests(root):find('body={"done":true}', 1, true), out)
end)

testing.test("the claimant named by DEV_AGENT cannot delete or reword its outcome", function()
    -- Give a Backlog card a live claim
    local claimed = export_with_subtasks_card({
        column_id = BACKLOG_COLUMN,
        holder = "project-run/a",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = claimed, user = LEAD_USER })
    local own = { agent = "project-run/a" }

    -- Refuse a lead's delete that passes the claimant's name
    local out, code = dev(root, home, {
        "board",
        "outcome",
        "11111111",
        "--delete",
        "1",
        "--reason",
        "x",
        "--as",
        "project-run/a",
    }, { agent = LEAD })
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)

    -- Refuse the claimant's own reword and expect no write
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--rename", "1", "New", "--reason", "r" },
        own
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("claimed by project-run/a", 1, true), out)
    testing.eq(requests(root):find("DELETE /", 1, true), nil)
    testing.eq(requests(root):find("PATCH /", 1, true), nil)

    -- Allow the lead's delete under its own name
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 2 deleted\n")
    local calls = requests(root)
    testing.ok(calls:find("DELETE /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/subtasks/sub-b", 1, true), calls)
    testing.ok(calls:find("Deleted outcome 2: B works Reason: never possible", 1, true), calls)
end)

testing.test(
    "a refused outcome delete prints Pomb's reason, writes no note and is not queued",
    function()
        local cases = {
            {
                body = '{"code":"permission_denied","permission":"subtasks.delete","message":"denied"}',
                want = "needs subtasks.delete, which only the lead token holds",
            },
            {
                body = '{"code":"permission_denied","permission":"subtasks.delete","board_id":"board-9","message":"denied"}',
                want = "Set [board.pomb] lead_token",
            },
            {
                body = '{"code":"permission_denied","permission":"subtasks.edit","message":"denied"}',
                want = "lacks the subtasks.edit permission",
            },
            {
                body = '{"code":"card_locked","message":"this task carries a locking label, so only the owner can change it"}',
                want = "Pomb locked this card: this task carries a locking label",
            },
        }
        for _, case in ipairs(cases) do
            local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
            override(root, { { path = "*/subtasks/*", status = 403, body = case.body } })
            local out, code = dev(
                root,
                home,
                { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
                { agent = LEAD }
            )
            testing.eq(code, 1, out)
            testing.ok(out:find(case.want, 1, true), out)
            testing.eq(requests(root):find("POST /", 1, true), nil)
            testing.eq(fs.exists(queue_file(home)), false)
        end
    end
)

local WORK_SECRET = "pomb_WORKtoken0123456789"
local LEAD_SECRET = "pomb_LEADtoken0123456789"
local ISSUED_SECRET = "pomb_ISSUEDtoken0123456789"

local function two_tokens(root)
    executable(
        root .. "/bin/pass",
        table.concat({
            "#!/bin/sh",
            'printf "pass %s\\n" "$*" >>"$ROOT/calls"',
            'case "$*" in',
            "*lead*) echo " .. LEAD_SECRET .. " ;;",
            "*) echo " .. WORK_SECRET .. " ;;",
            "esac",
            "",
        }, "\n")
    )
end

testing.test("outcome delete on a pomb board sends the DELETE with the lead token", function()
    -- Give the board a work token and a lead token
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    two_tokens(root)

    -- Delete an outcome as the lead with an issued token in the environment
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD, env = { DEV_BOARD_TOKEN = ISSUED_SECRET } }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 2 deleted\n")

    -- Expect the DELETE to carry the lead token alone
    local sent = block_with(requests(root), "DELETE ") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the DELETE did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
    testing.eq(sent:find(ISSUED_SECRET, 1, true), nil)
end)

testing.test("board init under DEV_BOARD_TOKEN sends the lead token, not the issued one", function()
    local root, home = sandbox({ user = LEAD_USER })
    two_tokens(root)
    dev(
        root,
        home,
        { "board", "init" },
        { agent = LEAD, env = { DEV_BOARD_TOKEN = ISSUED_SECRET } }
    )
    local sent = requests(root)
    testing.ok(sent:find("Bearer " .. LEAD_SECRET, 1, true), "init did not send the lead token")
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
    testing.eq(sent:find(ISSUED_SECRET, 1, true), nil)
end)

testing.test("outcome delete with no lead token exits 1 naming subtasks.delete", function()
    local root, home = sandbox({ export = BACKLOG_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    testing.ok(out:find("subtasks.delete", 1, true), out)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("a 403 on outcome delete names subtasks.delete and the lead token", function()
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    override(root, {
        {
            path = "*/subtasks/*",
            status = 403,
            body = '{"code":"permission_denied","permission":"subtasks.delete","board_id":"board-1","message":"denied"}',
        },
    })
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("subtasks.delete", 1, true), out)
    testing.ok(out:find("lead token", 1, true), out)
    testing.eq(requests(root):find("POST /", 1, true), nil)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test(
    "outcome delete refuses a non-lead name before any request and a locked column before the DELETE",
    function()
        -- Lock the outcomes of the Ready column
        local locked = DETAIL:gsub('"name":"Ready"', '"name":"Ready","outcomes_locked":true')
        local root, home = sandbox({ export = SUBTASKS_EXPORT, user = LEAD_USER, detail = locked })

        -- Refuse a delete by a name that is not a lead before any request
        local out, code = dev(
            root,
            home,
            { "board", "outcome", "11111111", "--delete", "1", "--reason", "x" },
            { agent = "dotfiles/implementer/82f0e002/1" }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead deletes an outcome", 1, true), out)
        testing.eq(read(root, "calls"), "")
        testing.eq(requests(root), "")

        -- Refuse the lead's delete in the locked column before the DELETE
        out, code = dev(
            root,
            home,
            { "board", "outcome", "11111111", "--delete", "1", "--reason", "x" },
            { agent = LEAD }
        )
        testing.eq(code, 1, out)
        testing.eq(requests(root):find("DELETE /", 1, true), nil)
    end
)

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

testing.test("the lead closes an epic with the lead token", function()
    local root, home = epic_sandbox(2, true)
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Done\n")
    local sent = block_with(requests(root), "/move") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the move did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
end)

testing.test("a worker's move of an epic into Done is refused before the move", function()
    local root, home = epic_sandbox(2, true)
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = "dotfiles/implementer/82f0e002/1" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("Only the lead closes an epic", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

local function epic_on_other_board()
    -- Start from an epic that two tickets close
    local root, home = epic_sandbox(2, true)

    -- Add a second board
    assert(
        fs.write(
            root .. "/boards.json",
            '[{"id":"board-1","name":"dotfiles","archived":false},'
                .. '{"id":"board-2","name":"General","archived":false}]'
        )
    )

    -- Give it the columns of the first
    assert(
        fs.write(
            root .. "/general.json",
            (DETAIL:gsub('"id":"board%-1","name":"dotfiles"', '"id":"board-2","name":"General"'))
        )
    )
    return root, home
end

testing.test("the lead closes an epic given as BOARD:PREFIX with the lead token", function()
    local root, home = epic_on_other_board()
    local out, code = dev(
        root,
        home,
        { "board", "move", "General:11111111", support.Column.DONE },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    local sent = block_with(requests(root), "/move") or ""
    testing.ok(
        sent:find("Bearer " .. LEAD_SECRET, 1, true),
        "the move did not carry the lead token"
    )
    testing.eq(sent:find(WORK_SECRET, 1, true), nil)
end)

testing.test(
    "a worker's move of a BOARD:PREFIX epic into Done is refused before it is sent",
    function()
        local root, home = epic_on_other_board()
        local out, code = dev(
            root,
            home,
            { "board", "move", "General:11111111", support.Column.DONE },
            { agent = "dotfiles/implementer/82f0e002/1" }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead closes an epic", 1, true), out)
        testing.eq(block_with(requests(root), "/move"), nil)
        testing.eq(requests(root):find("/move", 1, true), nil)
    end
)

local function across_sandbox(opts)
    -- Derive the second board's columns from the first's
    opts = opts or {}
    local root, home = sandbox({ export = opts.export })
    local general = DETAIL
        :gsub('"id":"board%-1","name":"dotfiles"', '"id":"board-2","name":"General"')
        :gsub('"id":"col%-', '"id":"g-col-')

    -- Write the files the second board answers from
    for name, body in pairs({
        ["boards.json"] = '[{"id":"board-1","name":"dotfiles","archived":false},'
            .. '{"id":"board-2","name":"General","archived":false}]',
        ["general.json"] = general,
        ["general_colors.json"] = opts.colors or COLORS,
        ["general_fields.json"] = opts.fields or support.FIELDS,
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end

    -- Route the palette and field requests of the second board
    override(root, {
        { path = "*/board-2/colors", body = opts.colors or COLORS },
        { path = "*/board-2/fields", body = opts.fields or support.FIELDS },
    })
    return root, home
end

local function move_across(root, home, column)
    return dev(root, home, { "board", "move", "11111111-a", column, "--to-board", "General" })
end

testing.test("move to board moves a card to the named column of the other board", function()
    -- Give two boards with the same palette and fields
    local root, home = across_sandbox()

    -- Move a card to Backlog on the other board
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Backlog on board General\n")

    -- Expect the move request to name the other board's column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"g-col-backlog"', 1, true), calls)
end)

testing.test("move to board refuses a target with a different palette", function()
    local root, home = across_sandbox({ colors = COLORS:gsub('"Two"', '"Deux"') })
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("Board General has a different palette", 1, true), out)
    testing.ok(out:find("Two (green)", 1, true), out)
    testing.ok(out:find("Deux (green)", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses a target missing a field key", function()
    local root, home = across_sandbox({
        fields = '[{"id":"f1","key":"runner.checks","label":"Checks","kind":"table",'
            .. '"options":[],"columns":[],"required":true}]',
    })
    local out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("Board General lacks the field keys", 1, true), out)
    testing.ok(out:find("runner.allow", 1, true), out)
    testing.ok(out:find("runner.files", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses a missing column and a Done column", function()
    -- Give two boards with the same palette and fields
    local root, home = across_sandbox()

    -- Refuse a column the other board lacks
    local out, code = move_across(root, home, "Nowhere")
    testing.eq(code, 1, out)
    testing.eq(out, "Board General has no Nowhere column.\n")

    -- Refuse a Done column and expect no move request
    out, code = move_across(root, home, "Done")
    testing.eq(code, 1, out)
    testing.ok(out:find("is a Done column", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board moves a Done card to the Done column of the other board", function()
    -- Seed a Done card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = support.column_id(support.Column.DONE) }),
    })

    -- Move the card to the Done column of the other board
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Done on board General\n")

    -- Check the move request named the other board's Done column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"g-col-done"', 1, true), calls)
end)

testing.test("move to board reads no list of either board", function()
    -- Seed a Done card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = support.column_id(support.Column.DONE) }),
    })

    -- Move the card to the other board
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 0, out)

    -- Check no list or export was fetched
    local log = requests(root)
    testing.eq(log:find("export-data", 1, true), nil, log)
    testing.eq(log:find("/tasks?", 1, true), nil, log)
    testing.eq(request_count(log), 11, log)
end)

testing.test("move to board refuses an open card a move into the Done column", function()
    -- Seed an open card on the home board
    local root, home = across_sandbox({
        export = export_with_first_card({ column_id = PROGRESS_COLUMN }),
    })

    -- Try to move the card into the other board's Done column
    local out, code = move_across(root, home, "Done")
    testing.eq(code, 1, out)
    testing.ok(out:find("is a Done column", 1, true), out)

    -- Check nothing moved
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board refuses the flags that only apply to one board", function()
    -- Set up two boards
    local root, home = across_sandbox()

    -- Move across boards with a lane flag
    local out, code = dev(root, home, {
        "board",
        "move",
        "11111111-a",
        "Backlog",
        "--to-board",
        "General",
        "--lane",
        "x",
    })

    -- Check the flags were refused before any move
    testing.eq(code, 2, out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("move to board of a claimed card sends the claim fence", function()
    -- Claim the card, which holds fence 7
    local root, home = across_sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    local taken = #requests(root)

    -- Move the card to the other board
    out, code = move_across(root, home, "Backlog")
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to Backlog on board General\n")

    -- Check the move request carried the fence
    local moved = block_with(requests(root):sub(taken + 1), "/move")
    testing.ok(moved and moved:find("If-Owner-Fence: 7", 1, true), moved)

    -- Give the claim back
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("move to board of a claimed card prints Pomb's stale fence refusal", function()
    -- Claim the card, then make Pomb refuse the move
    local root, home = across_sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    local taken = #requests(root)
    override(root, {
        { path = "*/move", status = 409, body = '{"message":"the fence is stale"}' },
    })

    -- Move the card to the other board
    out, code = move_across(root, home, "Backlog")
    testing.eq(code, 1, out)
    testing.ok(out:find("the fence is stale", 1, true), out)

    -- Check the move carried the fence and the only other write was a renew of the claim
    local log = requests(root):sub(taken + 1)
    testing.ok(block_with(log, "/move"):find("If-Owner-Fence: 7", 1, true), log)
    for line in log:gmatch("[^\n]+") do
        if line:find("^[A-Z]+ ") and not line:find("^GET ") then
            testing.ok(line:find("/move ", 1, true) or line:find("/owner/renew ", 1, true), line)
        end
    end

    -- Give the claim back
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("the lead's close of an epic names the open children", function()
    -- Seed an epic with an open child
    local root, home = epic_sandbox(1, true)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the close was refused and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("1 of 2 children are open", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
end)

testing.test(
    "a full id resolves an epic whose children are closed with its outcomes unticked",
    function()
        -- Seed an epic whose children are closed
        local root, home = epic_sandbox(2, false)

        -- Close the epic by its full id as the lead
        local out, code = dev(
            root,
            home,
            { "board", "move", ID_A, support.Column.DONE },
            { agent = LEAD }
        )

        -- Check the close went through
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to Done\n")
    end
)

testing.test("closed epic moves to Done with its outcomes unticked on Pomb", function()
    -- Seed an epic whose children are closed
    local root, home = epic_sandbox(2, false)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the move reached Pomb
    testing.eq(code, 0, out)
    testing.ok(block_with(requests(root), "/move") ~= nil, "the move was not sent")
end)

testing.test("the lead's close of an epic with no lead token set names epics.manage", function()
    -- Seed an epic with open children
    local root, home = epic_sandbox(2, true)

    -- Configure the board with the worker token only
    assert(fs.write(
        home .. "/.config/dev/config.toml",
        table.concat({
            "[board.pomb]",
            'url = "' .. SERVERS[root].url .. '"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n")
    ))

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the refusal names the permission and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("epics.manage", 1, true), out)
    testing.eq(block_with(requests(root), "/move"), nil)
end)

testing.test("the lead's close of an epic is not queued when Pomb is unreachable", function()
    -- Make every move fail to connect
    local root, home = epic_sandbox(2, true)
    override(root, { { path = "*/move", status = 0 } })

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the failure left no queued write
    testing.eq(code, 1, out)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("outcome past the last subtask exits 1 and changes nothing", function()
    -- Seed a card with two outcomes
    local root, home = sandbox({ export = SUBTASKS_EXPORT })

    -- Tick an outcome past the last one
    local out, code = dev(root, home, { "board", "outcome", "11111111", "--tick", "3" })
    testing.eq(code, 1)
    testing.ok(out:find("The card has 2 outcomes. There is no outcome 3.", 1, true), out)

    -- Check no write was sent
    testing.eq(requests(root):find("PATCH /", 1, true), nil)
end)

testing.test("outcome queues a tick but not an append when the write cannot reach Pomb", function()
    -- Make every subtask write fail
    local root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
    override(root, { { path = "*/subtasks*", status = 502 } })

    -- Append an outcome and check it was not queued
    local out, code = dev(root, home, { "board", "outcome", "11111111", "C works" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)

    -- Delete an outcome as the lead and check it was not queued
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
        { agent = LEAD }
    )
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)

    -- Tick an outcome as a worker and check the tick was queued
    out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "project-run/b" }
    )
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(queued:find('"outcome"', 1, true) and queued:find('"--tick"', 1, true), queued)
    testing.ok(queued:find('"--as"', 1, true) and queued:find('"project-run/b"', 1, true), queued)
end)

testing.test("outcome --rename is never queued when the write cannot reach Pomb", function()
    -- Make every subtask write fail to connect
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { { path = "*/subtasks*", status = 0 } })

    -- Rename an outcome
    local out, code =
        dev(root, home, { "board", "outcome", "11111111", "--rename", "1", "New", "--reason", "r" })

    -- Check the rename was refused and not queued
    testing.eq(code, 1, out)
    testing.ok(out:find("Board unavailable", 1, true), out)
    testing.eq(fs.exists(queue_file(home)), false)
end)

testing.test("an unclaimed card's tick ignores an invalid DEV_AGENT", function()
    -- Seed an unclaimed card with outcomes
    local root, home = sandbox({ export = SUBTASKS_EXPORT })

    -- Tick an outcome under an invalid agent name
    local out, code = dev(
        root,
        home,
        { "board", "outcome", "11111111", "--tick", "1" },
        { agent = "bad name" }
    )

    -- Check the tick went through
    testing.eq(code, 0, out)
    testing.eq(out, "outcome 11111111 1 ticked\n", out)
    testing.ok(requests(root):find('body={"done":true}', 1, true), out)
end)

testing.test("rename is queued while Pomb is unreachable", function()
    -- Make every task write fail
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, { { path = "*/api/tasks/*", status = 502 } })

    -- Rename the card
    local out, code = dev(root, home, { "board", "rename", "11111111", "Better", "title" })
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check the rename was queued
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(queued:find('"rename"', 1, true) and queued:find('"Better"', 1, true), queued)
end)

testing.test("a request the fake resets and stops on reads as a refused connect", function()
    for _ = 1, 20 do
        -- Reset the connection on the task read once the colors are read
        local root, home = sandbox({ export = SUBTASKS_EXPORT })
        override(root, {
            steps = {
                {
                    advance = function(route)
                        return route.path:find("/colors", 1, true) ~= nil
                    end,
                },
                { prepend = { { path = "*/api/tasks/*", status = -1 } } },
            },
        })

        -- Show the card
        local out, code = dev(root, home, { "board", "show", "11111111" })

        -- Check the reset read as a refused connect
        testing.eq(code, 1, out)
        testing.ok(out:find("(curl exit 7)", 1, true), out)
    end
end)

testing.test("discard queues each step it could not take, in order, once", function()
    -- Let the comment through and fail every later task write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path:find("/api/tasks/", 1, true) ~= nil
                end,
            },
            { prepend = { { path = "*/api/tasks/*", status = -1 } } },
        },
    })

    -- Discard the card
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })
    testing.eq(code, 0, out)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check each step that failed was queued in order
    local queued = assert(fs.read(queue_file(home)))
    local note = assert(queued:find('"note"', 1, true), queued)
    local label = assert(queued:find('"label"', note, true), queued)
    local move = assert(queued:find('"discard_move"', label, true), queued)
    testing.ok(queued:find('"Dropped"', 1, true) and move > label, queued)
end)

testing.test("discard does not queue the note again once it has been posted", function()
    -- Let the comment through and fail every later task write
    local root, home = sandbox({ export = SUBTASKS_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path == "*/comments"
                end,
            },
            {
                transform = function(route)
                    if route.path:find("/api/tasks/", 1, true) or route.path == "*" then
                        route.status = 502
                    end
                    return route
                end,
            },
        },
    })

    -- Discard the card
    local out, code = dev(root, home, { "board", "discard", "11111111", "--reason", "Dropped" })
    testing.eq(code, 0)
    testing.eq(out, "queued: Pomb unreachable, will sync\n")

    -- Check the posted note was not queued again
    local queued = assert(fs.read(queue_file(home)))
    testing.ok(not queued:find('"note"', 1, true), queued)
    testing.ok(queued:find('"label"', 1, true) < queued:find('"discard_move"', 1, true), queued)
end)

testing.test(
    "move to Done on a Pomb board names the open outcomes, and discard still closes it",
    function()
        -- Seed a card with an unticked outcome
        local root, home = sandbox({ export = SUBTASKS_EXPORT })

        -- Move the card to Done and check the open outcomes are named
        local out, code = dev(root, home, { "board", "move", "11111111", support.Column.DONE })
        testing.eq(code, 1, out)
        testing.ok(out:find("1 of 2 outcomes are unticked (1. A works)", 1, true), out)
        testing.ok(not requests(root):find("/move", 1, true), requests(root))

        -- Discard the card and check it closed
        out, code = dev(root, home, { "board", "discard", "11111111" })
        testing.eq(code, 0, out)
        testing.eq(out, "discarded 11111111\n")
    end
)

testing.test("move to Done on a Pomb board refuses subtasks dev cannot read", function()
    -- Seed a card whose subtasks are not a list
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = "yellow-id",
            labels = { "docs" },
            description = "Why.",
            subtasks = '"oops"',
        })
        .. "]}"
    local root, home = sandbox({ export = export })

    -- Move the card to Done
    local out, code = dev(root, home, { "board", "move", "11111111", support.Column.DONE })

    -- Check the move was refused and sent nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("cannot be read from Pomb", 1, true), out)
    testing.ok(not requests(root):find("/move", 1, true), requests(root))
end)

testing.test("outcome sends the claim's fence on the subtask call", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)

    -- Tick an outcome as the reviewer
    out, code =
        dev(root, home, { "board", "outcome", "11111111-a", "--tick", "1", "--as", "reviewer" })
    testing.eq(code, 0, out)

    -- Check the subtask call carried the claim's fence
    local patch = block_with(
        requests(root),
        "PATCH /api/tasks/" .. ID_A .. "/subtasks/" .. support.READY_OUTCOMES[1].id
    )
    testing.ok(patch and patch:find("If-Owner-Fence: 7", 1, true), requests(root))
    testing.ok(patch:find('body={"done":true}', 1, true), patch)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a renamed Pomb board is read through the column map and is_done", function()
    -- Rename the Ready column and add an old Done column
    local detail = DETAIL:gsub('"Ready"', '"Next"'):gsub(
        '"Done","is_done":true}',
        '"Shipped","is_done":true},{"id":"col-old","name":"Old","is_done":true}'
    )
    local root, home = sandbox({
        detail = detail,
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "dotfiles"',
            "",
            "[board.columns]",
            'ready = "Next"',
            "",
        }, "\n"),
    })

    -- Ask for the next card through the renamed column
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(
        out,
        table.concat({
            "11111111  Next  1 Pomodoro  docs  First  2 comments, 1 the owner's",
            link_a(root),
            "",
        }, "\n")
    )
    testing.ok(requests(root):find("ready=true&column_id=col-ready", 1, true), requests(root))

    -- List each column by its name or its is_done flag
    out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
    testing.eq(code, 0, out)
    testing.ok(out:find("Next", 1, true), out)
    out, code = dev(root, home, { "board", "ls", "--column", "old" })
    testing.eq(code, 0, out)
    out, code = dev(root, home, { "board", "ls", "--column", support.COLUMN_NAME.PROGRESS })
    testing.eq(code, 0, out)
end)

testing.test(
    "board-columns-collision refuses two stages on one column and loads the rest",
    function()
        -- Refuse Ready mapped onto the Review column
        local root, home = sandbox({
            project = table.concat({
                "[board]",
                'backend = "pomb"',
                'name = "dotfiles"',
                "",
                "[board.columns]",
                'ready = "Review"',
                "",
            }, "\n"),
        })
        local out, code = dev(root, home, { "board", "next" })
        testing.ok(code ~= 0, out)
        testing.ok(out:find("`ready`", 1, true), out)
        testing.ok(out:find("`review`", 1, true), out)
        testing.ok(out:find("`Review`", 1, true), out)

        -- Refuse the same collision when the case differs
        root, home = sandbox({
            project = table.concat({
                "[board]",
                'backend = "pomb"',
                'name = "dotfiles"',
                "",
                "[board.columns]",
                'ready = "review"',
                "",
            }, "\n"),
        })
        out, code = dev(root, home, { "board", "next" })
        testing.ok(code ~= 0, out)
        testing.ok(out:find("both map", 1, true), out)

        -- Load the rest of the board when Ready is mapped to a free column
        root, home = sandbox({
            project = table.concat({
                "[board]",
                'backend = "pomb"',
                'name = "dotfiles"',
                "",
                "[board.columns]",
                'ready = "Next"',
                "",
            }, "\n"),
        })
        out, code = dev(root, home, { "board", "ls" })
        testing.ok(not out:find("both map", 1, true), out)

        -- Load a board with no column map
        root, home = sandbox()
        out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 0, out)
    end
)

testing.test("next never offers the landing turn card on a pomb board", function()
    -- Seed a board whose only card is the landing turn
    local root, home = sandbox({ task = TASK:gsub('"First"', '"landing turn"') })

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })

    -- Check no card is offered
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next asks for the unclaimed unblocked top of Ready", function()
    -- Set up a board with a ready card
    local root, home = sandbox()

    -- Ask for the next card
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({
            "11111111  "
                .. support.COLUMN_NAME.READY
                .. "  1 Pomodoro  docs  First  2 comments, 1 the owner's",
            link_a(root),
            "",
        }, "\n")
    )

    -- Check the request asked for an unclaimed ready card
    testing.ok(
        requests(root):find(
            "/api/boards/board-1/tasks?limit=50&claimed=false&ready=true&column_id=col-ready",
            1,
            true
        ),
        requests(root)
    )
end)

local EPIC_TASK = '{"id":"' .. ID_A .. '","kind":"epic","children_total":3,"children_done":%d}'

testing.test("next skips an epic that has an open child", function()
    -- Seed an epic with an open child
    local root, home = sandbox({ task = EPIC_TASK:format(1) })

    -- Ask for the next card in each column and check the epic is skipped
    for _, args in ipairs({
        { "board", "next" },
        { "board", "next", "--column", support.Column.REVIEW },
    }) do
        local out, code = dev(root, home, args)
        testing.eq(code, 0, out)
        testing.ok(out:find("^No ", 1), out)
    end

    -- Reseed the epic with every child Done and check it is offered
    root, home = sandbox({ task = EPIC_TASK:format(3) })
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("First", 1, true), out)
end)

testing.test("ls marks an epic and its children", function()
    -- Seed an epic with one done child
    local export = EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1) })

    -- List the board and check only the epic is marked
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 0, out)
    testing.ok(out:find("[epic 2 of 3 open] First", 1, true), out)
    testing.eq(out:find("[epic", out:find("Second", 1, true), true), nil)

    -- Show the epic and check its kind and children
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("kind: epic, 2 open\n", 1, true), out)
    testing.ok(out:find("children: 1 of 3 done\n", 1, true), out)
end)

testing.test("an epic move is refused by the board settings", function()
    -- Seed an epic on a board with a WIP-limited Backlog
    local detail = DETAIL:gsub('"name":"Backlog"', '"name":"Backlog","wip_limit":2', 1)
        :gsub('{"id":"col%-blocked"', '{"id":"col-verify","name":"Verify"},%0', 1)
    local export = WORKING_EXPORT:gsub('"done":false', '"done":true'):gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home =
        sandbox({ export = export, task = EPIC_TASK:format(1), detail = detail, user = LEAD_USER })
    two_tokens(root)

    -- Move the epic into the limited and the Done columns
    for _, column in ipairs({ support.Column.BACKLOG, support.Column.DONE }) do
        local out, code = dev(
            root,
            home,
            { "board", "move", "11111111-a", column },
            { agent = LEAD }
        )
        testing.eq(code, 1, out)
        testing.ok(out:find("is an epic and cannot enter", 1, true), out)
        testing.ok(out:find("2 of 3 children are open.", 1, true), out)
    end

    -- Check no move was sent
    testing.eq(requests(root):find("/move", 1, true), nil)

    -- Move the epic into Review and check it went through
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/move", 1, true), requests(root))
end)

testing.test("an epic move reports the refusal Pomb answers", function()
    -- Seed an epic whose task read shows every child done
    local text =
        "the epic still has open children (2), so it cannot enter a WIP-limited or Done column"
    local export = WORKING_EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":3',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3) })

    -- Make Pomb refuse the move with an epic error
    curl_with(
        root,
        table.concat({
            '*/move) body=\'{"code":"epic_has_open_children","message":"'
                .. text
                .. "\"}'; status=409 ;;",
            "*/owner/release) body= ;;",
        }, "\n")
    )

    -- Move the epic into Review
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })

    -- Check dev reports the refusal Pomb gave
    testing.eq(code, 1, out)
    testing.ok(out:find(text, 1, true), out)
end)

testing.test("an epic closes when the task read shows every child Done", function()
    -- Seed an epic whose children are all done
    local export = PLANNED_DONE_EXPORT:gsub('"name":"First"', '"name":"First","kind":"epic"', 1)
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3), user = LEAD_USER })
    two_tokens(root)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the move was sent
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/api/tasks/" .. ID_A .. "/move", 1, true), requests(root))
end)

testing.test("an epic with an open child in the task read is refused", function()
    -- Seed an epic with an open child
    local export = PLANNED_DONE_EXPORT:gsub('"name":"First"', '"name":"First","kind":"epic"', 1)
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1), user = LEAD_USER })
    two_tokens(root)

    -- Close the epic as the lead
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.DONE },
        { agent = LEAD }
    )

    -- Check the close was refused and sent no move
    testing.eq(code, 1, out)
    testing.ok(out:find("is an epic and cannot enter", 1, true), out)
    testing.ok(out:find("2 of 3 children are open.", 1, true), out)
    testing.eq(requests(root):find("/move", 1, true), nil)
end)

testing.test("an epic with open children can be reopened out of Done", function()
    -- Seed an epic with an open child in the Done column
    local export = PLANNED_EXPORT:gsub(
        '"name":"First","column_id":"col%-ready"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1,"column_id":"col-done"',
        1
    )
    local task = EPIC_TASK:format(1):gsub("col%-ready", "col-done", 1)
    local root, home = sandbox({ export = export, task = task })

    -- Move the epic back to Backlog
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BACKLOG })
    testing.eq(code, 0, out)

    -- Check the move request named the Backlog column
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"col-backlog"', 1, true), calls)
end)

testing.test("next skips a card held by a blocker that is not in Done", function()
    -- Seed a card blocked by a card that is not done
    local root, home = sandbox({
        links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]',
    })

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")

    -- Ask for the next ready card
    out, code = dev(root, home, { "board", "next" })
    testing.ok(code == 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next skips a listed Ready card whose task read shows a live claim", function()
    -- Ask a board with an unclaimed top card, which the fake server lists alone
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("First", 1, true), out)

    -- Seed the same card with a live claim the server did not filter out of the list
    local claimed = export_with_first_card({
        holder = "dotfiles/implementer/x",
        lease_expires_at = LIVE_LEASE,
    })
    root, home = sandbox({ export = claimed })

    -- Ask for the next ready card and check the claimed card is not offered
    out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test(
    "next names the head of the first blocked chain when every Ready card is blocked",
    function()
        -- Seed both Ready cards blocked by the open Backlog card Early
        local root, home = sandbox({
            links = '[{"kind":"blocked_by","target_id":"' .. ID_C .. '"}]',
        })

        -- Ask for the next ready card
        local out, code = dev(root, home, { "board", "next" })

        -- Check the head is named and the blocked cards are not
        testing.eq(code, 0, out)
        testing.ok(out:find("Early", 1, true), out)
        testing.ok(out:find("head", 1, true), out)
        testing.ok(not out:find("First", 1, true), out)
        testing.ok(not out:find("Second", 1, true), out)
    end
)

local function chained(columns, links)
    local cards = aged(columns, { 0, 0, 0, 0 })
    local backend = fake(cards)
    function backend:next() end
    function backend:links(id)
        return links[id] or {}
    end
    return backend, cards
end

testing.test(
    "next follows a blocked chain to its unblocked head and skips closed blockers",
    function()
        -- Chain card 1 behind card 2 behind card 3, with a Release card below card 3
        local READY, BACKLOG = support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG
        local ids = {}
        for i = 1, 4 do
            ids[i] = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", i)
        end
        local backend = chained({ READY, BACKLOG, BACKLOG, support.COLUMN_NAME.RELEASE }, {
            [ids[1]] = { { kind = "blocked_by", id = ids[2] } },
            [ids[2]] = { { kind = "blocked_by", id = ids[3] } },
            [ids[3]] = { { kind = "blocked_by", id = ids[4] } },
        })

        -- Ask for the next ready card
        local result = cmd_board.run("next", {}, backend)

        -- Check the head is card 3 and the line says whose chain it is
        testing.ok(result.output:find("is:\n00000003", 1, true), result.output)
        testing.ok(result.output:find("holds up 00000001", 1, true), result.output)
    end
)

local CHAIN_IDS = {}
for i = 1, 2 do
    CHAIN_IDS[i] = string.format("%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", i)
end

local function held_by_second()
    return { [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2] } } }
end

testing.test("next names no head for a blocked_by cycle", function()
    local backend = chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, {
        [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2] } },
        [CHAIN_IDS[2]] = { { kind = "blocked_by", id = CHAIN_IDS[1] } },
    })
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head that a runner already claimed", function()
    local backend, cards =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    cards[2].claimant = "dotfiles/implementer/x"
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head whose only blocker is Done", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.DONE }, held_by_second())
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head in a column a runner may not start from", function()
    for _, column in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
    }) do
        local backend = chained({ support.COLUMN_NAME.READY, column }, held_by_second())
        testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.", column)
    end
end)

testing.test("next names no head labelled needs:human or run, and none that is an epic", function()
    for _, label in ipairs({ "needs:human", "run" }) do
        local backend, cards =
            chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
        cards[2].labels = { label }
        testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.", label)
    end
    local backend, cards =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    cards[2].epic = { done = 0, total = 2 }
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next ignores a blocked_by link to a card on another board", function()
    local backend = chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, {
        [CHAIN_IDS[1]] = { { kind = "blocked_by", id = CHAIN_IDS[2], board = "ci" } },
    })
    testing.eq(cmd_board.run("next", {}, backend).output, "No ready cards.")
end)

testing.test("next names no head under --max-size", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    testing.eq(cmd_board.run("next", { "--max-size", "3" }, backend).output, "No ready cards.")
end)

testing.test("next reports a chain it cannot read", function()
    local backend =
        chained({ support.COLUMN_NAME.READY, support.COLUMN_NAME.BACKLOG }, held_by_second())
    function backend:links()
        return nil, "links are down"
    end
    local result = cmd_board.run("next", {}, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("Links are down", 1, true), result.message)
end)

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

testing.test("next offers a Ready card whose blocker on another board is Done", function()
    -- Seed a card blocked by a Done card on another board
    local root, home = far_sandbox("far-done")

    -- Ask for the next ready card
    local out, code = dev(root, home, { "board", "next" })
    testing.ok(code == 0, out)
    testing.ok(out:find("First", 1, true), out)
    testing.ok(requests(root):find("&ready=true", 1, true), requests(root))

    -- Ask for the next Backlog card
    out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })
    testing.ok(code == 0, out)
    testing.ok(out:find("First", 1, true), out)
end)

testing.test("next skips a backlog card whose blocker on another board cannot be read", function()
    -- Seed a blocker on another board that fails to read
    local root, home = far_sandbox("far-done")
    assert(fs.write(root .. "/far.json", '{"message":"gone"}'))
    assert(fs.write(root .. "/far_gone", ""))

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")
end)

testing.test("next skips a Ready card whose blocker on another board is open", function()
    -- Seed a card blocked by an open card on another board
    local root, home = far_sandbox("far-ready")

    -- Ask for the next ready card
    local out, code = dev(root, home, { "board", "next" })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No ready cards.\n")
end)

testing.test("next skips a backlog card whose blocker on another board is open", function()
    -- Seed a card blocked by an open card on another board
    local root, home = far_sandbox("far-ready")

    -- Ask for the next Backlog card
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.BACKLOG })

    -- Check the card is skipped
    testing.ok(code == 0, out)
    testing.eq(out, "No cards in Backlog.\n")
end)

testing.test("add posts the card to the named column", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card to Ready with its outcomes
    local out, code = dev(root, home, {
        "board",
        "add",
        "New card",
        "--column",
        support.Column.READY,
        "--description",
        V2,
        "--done-when",
        "a " .. board.JUDGEMENT,
        "--done-when",
        "b " .. board.JUDGEMENT,
        "--done-when",
        "c " .. board.JUDGEMENT,
        "--size",
        "1",
        "--checks",
        "dev test",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )

    -- Check the create request carried the checks and the column
    local calls = requests(root)
    testing.ok(calls:find('"fields":{"runner.checks":[{"run":"dev test"}]}', 1, true), calls)
    testing.ok(calls:find("POST /", 1, true), calls)
    testing.ok(
        calls:find('body={"name":"New card","column_id":"col-ready","description":"why"}', 1, true)
            or calls:find('"column_id":"col-ready"', 1, true),
        calls
    )
end)

testing.test("add --done-when posts one subtask per outcome after the card", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card with two outcomes
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A works",
        "--done-when",
        "B works",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )

    -- Count the subtask posts that followed the card
    local calls = requests(root)
    local first = calls:find("/api/tasks --", 1, true) or calls:find("POST /", 1, true)
    testing.ok(first, calls)
    local count, at = 0, 1
    while true do
        local found, stop = calls:find("/api/tasks/" .. ID_A .. "/subtasks", at, true)
        if not found then
            break
        end
        count, at = count + 1, stop + 1
    end
    testing.eq(count, 2)

    -- Check each outcome's name was sent
    testing.ok(calls:find('body={"name":"A works"}', 1, true), calls)
    testing.ok(calls:find('body={"name":"B works"}', 1, true), calls)
end)

testing.test(
    "a failed subtask names the card and what was not added, and is never queued",
    function()
        -- Make the second subtask fail
        local root, home = sandbox()
        assert(fs.write(root .. "/sub_fail", "2"))

        -- Add a card with three outcomes
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--size",
            "1",
            "--done-when",
            "A",
            "--done-when",
            "B",
            "--done-when",
            "C",
        })

        -- Check the failure names the card and was not queued
        testing.eq(code, 1)
        testing.ok(
            out:find("11111111 was added to Backlog but outcome 2 of 3 was not:", 1, true),
            out
        )
        testing.eq(out:find("queued", 1, true), nil)
    end
)

testing.test(
    "add to Ready with outcomes creates in Backlog and moves after the subtasks",
    function()
        -- Set up an empty board
        local root, home = sandbox()

        -- Add a card to Ready with outcomes
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
            "--column",
            support.Column.READY,
            "--size",
            "1",
            "--description",
            V2,
            "--checks",
            "dev test",
            "--done-when",
            "a " .. board.JUDGEMENT,
            "--done-when",
            "b " .. board.JUDGEMENT,
            "--done-when",
            "c " .. board.JUDGEMENT,
        })
        testing.eq(code, 0, out)

        -- Check the card was created in Backlog and moved after its subtasks
        local calls = requests(root)
        testing.ok(calls:find('"column_id":"col-backlog"', 1, true), calls)
        local sub = calls:find("/subtasks", 1, true)
        local move = calls:find("/move", 1, true)
        testing.ok(sub and move and sub < move, calls)
    end
)

testing.test("show and ls read the subtasks from the export", function()
    -- Serve an export whose card holds two subtasks
    local export = EXPORT:gsub(
        '"description":"Why it matters.",',
        '"description":"Why it matters.","subtasks":[{"id":"s1","name":"Docs written","done":true},'
            .. '{"id":"s2","name":"Lint clean","done":false}],'
    )
    local root, home = sandbox({ export = export })

    -- Show the card and check its outcomes
    local out = dev(root, home, { "board", "show", "11111111-a" })
    testing.ok(
        out:find(
            table.concat({ "done when:", "- [x] Docs written", "- [ ] Lint clean", "" }, "\n"),
            1,
            true
        ),
        out
    )

    -- List the board and check the outcome count
    out = dev(root, home, { "board", "ls" })
    testing.ok(out:find("1/2", 1, true), out)
end)

testing.test("add --label needs:human reaches pomb after the card and its outcomes", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a locked card with an outcome
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })
    testing.eq(code, 0)
    testing.ok(out:find("added 11111111", 1, true), out)

    -- Check the label was sent after the card and its outcome
    local calls = requests(root)
    local created = calls:find("/api/tasks body=", 1, true)
    local outcome = calls:find("/subtasks", 1, true)
    local labelled = calls:find('body={"labels":["needs:human"]}', 1, true)
    testing.ok(created and outcome and labelled, calls)
    testing.ok(created < outcome and outcome < labelled, calls)

    -- Check the label was sent once
    local _, hits = calls:gsub("needs:human", "")
    testing.eq(hits, 1)
end)

testing.test("a failed subtask on add --label needs:human still labels the card", function()
    -- Make the only subtask fail
    local root, home = sandbox()
    assert(fs.write(root .. "/sub_fail", "1"))

    -- Add a locked card with an outcome
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })

    -- Check the failure is reported and the label was still sent
    testing.eq(code, 1)
    testing.ok(out:find("outcome 1 of 1 was not", 1, true), out)
    testing.ok(requests(root):find('body={"labels":["needs:human"]}', 1, true))
end)

local function add_locked(root, home)
    return dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "1",
        "--done-when",
        "A",
        "--column",
        support.Column.BLOCKED,
        "--label",
        "needs:human",
    })
end

testing.test("add --label needs:human names the card when its label is refused", function()
    -- Make the label write fail
    local root, home = sandbox()
    assert(fs.write(root .. "/label_fail", ""))

    -- Add a locked card
    local out, code = add_locked(root, home)

    -- Check the card is named in the failure
    testing.eq(code, 1)
    testing.ok(out:find("but its labels were not set. Run `dev board label` on it.", 1, true), out)
end)

testing.test("a failed subtask and a refused label on add --label needs:human say both", function()
    -- Make the subtask and the label write fail
    local root, home = sandbox()
    assert(fs.write(root .. "/sub_fail", "1"))
    assert(fs.write(root .. "/label_fail", ""))

    -- Add a locked card
    local out, code = add_locked(root, home)

    -- Check both failures are reported
    testing.eq(code, 1)
    testing.ok(out:find("outcome 1 of 1 was not", 1, true), out)
    testing.ok(out:find("Its labels were not set either.", 1, true), out)
end)

testing.test("add --size and size reach pomb with the id of the colour, not its label", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card sized 3+ and check it carries the red colour id
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
        "--problem",
        "x",
        "--change",
        "x",
        "--out-of-scope",
        "y",
        "--size",
        "3+",
        "--done-when",
        "a",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )
    local calls = requests(root)
    testing.ok(calls:find('"color_id":"red-id"', 1, true), calls)

    -- Resize the card to 2 and check it carries the green colour id
    out, code = dev(root, home, { "board", "size", "11111111-a", "2" })
    testing.eq(code, 0)
    testing.eq(out, "sized 11111111 2\n")
    calls = requests(root)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
    testing.ok(calls:find('body={"color_id":"green-id"}', 1, true), calls)

    -- Refuse to unsize a card outside the icebox
    out, code = dev(root, home, { "board", "size", "11111111-a", "unsized" })
    testing.eq(code, 1)
    testing.ok(out:find("keeps a size", 1, true), out)
    testing.eq(requests(root):find('{"color_id":"white-id"}', 1, true), nil)

    -- Unsize a card in the icebox
    local iced = EXPORT:gsub('"column_id":"col%-backlog"', '"column_id":"col-icebox"')
    root, home = sandbox({ export = iced })
    out, code = dev(root, home, { "board", "size", "cccccccc", "unsized" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('{"color_id":"white-id"}', 1, true))
end)

testing.test("a board with no colour of the size asked for is reported", function()
    -- Give the board a palette with no yellow
    local root, home = sandbox()
    assert(
        fs.write(root .. "/colors.json", '[{"id":"white-id","value":"white","label":"Unsized"}]')
    )

    -- Size a card with the missing colour
    local out, code = dev(root, home, { "board", "size", "11111111-a", "1" })
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable: The board has no yellow colour", 1, true), out)

    -- Size a card with a size that does not exist
    out, code = dev(root, home, { "board", "size", "11111111-a", "7" })
    testing.eq(code, 2)
end)

testing.test("ls --size reads the colour value from the palette whatever its label", function()
    -- Set up a board with sized and unsized cards
    local root, home = sandbox()

    -- List the cards sized 1
    local out, code = dev(root, home, { "board", "ls", "--size", "1" })
    testing.eq(code, 0)
    testing.eq(out, "11111111  Ready  1 Pomodoro  docs  First\n")

    -- List the unsized cards
    out = dev(root, home, { "board", "ls", "--size", "unsized" })
    testing.eq(
        out,
        table.concat({
            "cccccccc  Backlog  Unsized  -  Early",
            "11111111  Ready    unsized  -  Second",
            "",
        }, "\n")
    )
end)

testing.test("add --label and label reach pomb as the whole list", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card with two labels
    local out, code = dev(root, home, {
        "board",
        "add",
        "New",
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
        "--label",
        "a",
        "--label",
        "b",
    })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({ "added 11111111 " .. support.COLUMN_NAME.READY, link_a(root), "" }, "\n")
    )
    testing.ok(requests(root):find('"labels":["a","b"]', 1, true), requests(root))

    -- Add a label and check the whole list was sent
    out, code = dev(root, home, { "board", "label", "11111111-a", "+needs:lead" })
    testing.eq(code, 0)
    testing.eq(out, "labelled 11111111 docs,needs:lead\n")
    local calls = requests(root)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(calls:find('body={"labels":["docs","needs:lead"]}', 1, true), calls)

    -- Remove a label and check the list emptied
    out, code = dev(root, home, { "board", "label", "11111111-a", "--remove", "docs" })
    testing.eq(code, 0)
    testing.eq(out, "labelled 11111111 -\n")
    testing.ok(requests(root):find('body={"labels":[]}', 1, true))

    -- Refuse a label with a space in it
    out, code = dev(root, home, { "board", "label", "11111111-a", "+two words" })
    testing.eq(code, 2)
end)

testing.test("pomb responsible sends the session object and null to clear", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Set the responsible session
    local out, code = dev(root, home, { "board", "responsible", "11111111-a", "dotfiles/lead" })
    testing.eq(code, 0, out)
    testing.eq(out, "set 11111111 responsible dotfiles/lead\n")
    testing.ok(
        requests(root):find(
            'body={"responsible":{"kind":"session","name":"dotfiles/lead"}}',
            1,
            true
        ),
        requests(root)
    )

    -- Clear the responsible session
    out, code = dev(root, home, { "board", "responsible", "11111111-a", "--clear" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('body={"responsible":null}', 1, true), requests(root))
end)

testing.test("label sends the fence of a claim this machine holds", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Label the card
    local _, code = dev(root, home, { "board", "label", "11111111-a", "+x" })
    testing.eq(code, 0)

    -- Check the patch carried the claim's fence
    local patched = block(requests(root), "PATCH /")
    testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("pomb time posts the minutes, role and note to the time route", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Log time as the implementer
    local out, code = dev(
        root,
        home,
        { "board", "time", "11111111-a", "25", "--as", "implementer", "--note", "built it" }
    )
    testing.eq(out, "logged 25 minutes as implementer on 11111111\n")
    testing.eq(code, 0)

    -- Check the post to the time route
    local calls = requests(root)
    local posted = block_with(calls, "/api/tasks/" .. ID_A .. "/time")
    testing.ok(posted, calls)
    testing.ok(posted:find('"minutes":25', 1, true), calls)
    testing.ok(posted:find('"role":"implementer"', 1, true), calls)
    testing.ok(posted:find('"note":"built it"', 1, true), calls)
end)

testing.test("pomb escalate posts the tier and reason with the fence", function()
    -- Claim a blocked card that needs a planner
    local export = export_with_first_card({
        labels = { "needs:planner" },
        column_id = support.column_id(support.Column.BLOCKED),
    })
    local root, home = sandbox({ export = export })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Escalate the card
    local out, code = dev(root, home, { "board", "escalate", "11111111-a", "pick", "one" })
    testing.eq(out, "escalated 11111111 to needs:lead\n")
    testing.eq(code, 0)

    -- Check the escalate post carried the tier, reason and fence
    local calls = requests(root)
    local posted = block_with(calls, "/api/tasks/" .. ID_A .. "/escalate")
    testing.ok(posted and posted:find("If-Owner-Fence: 7", 1, true), calls)
    testing.ok(posted:find('"tier":"lead"', 1, true), calls)
    testing.ok(posted:find('"reason":"pick one"', 1, true), calls)
    testing.ok(not calls:find("PATCH /", 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("checks patches the task's checks field whole, with the claim's fence", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Set two check rows as the lead
    local out, code = dev(
        root,
        home,
        { "board", "checks", "11111111-a", "dev lint", "dev test" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "set checks 11111111, 2 rows\n")

    -- Check the patch sent the whole field with the claim's fence
    local calls = requests(root)
    testing.ok(
        calls:find(
            'body={"fields":{"runner.checks":[{"run":"dev lint"},{"run":"dev test"}]}}',
            1,
            true
        ),
        calls
    )
    local patched = block(calls, "PATCH /")
    testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("with no field_prefix the checks field key is dev.checks", function()
    -- Claim a card on a board with no field prefix
    local root, home = sandbox({
        export = PLANNED_EXPORT,
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n"),
        fields = '[{"id":"f1","key":"dev.checks","label":"Checks","kind":"table",'
            .. '"options":[],"columns":[],"required":true}]',
    })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Set a check row as the lead
    local out, code = dev(
        root,
        home,
        { "board", "checks", "11111111-a", "dev lint" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)

    -- Check the patch used the dev.checks key
    local calls = requests(root)
    testing.ok(calls:find('body={"fields":{"dev.checks":[{"run":"dev lint"}]}}', 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test(
    "checks on a Pomb board without the checks field is refused before any write",
    function()
        -- Set up a board with no checks field
        local root, home = sandbox({ fields = "[]" })

        -- Set a check row
        local out, code = dev(root, home, { "board", "checks", "11111111-a", "dev lint" })

        -- Check the refusal sent no write
        testing.eq(code, 1)
        testing.ok(out:find("no checks field", 1, true), out)
        testing.eq(requests(root):find("PATCH /", 1, true), nil)
    end
)

testing.test(
    "allow, tests and files patch the task's fields whole, with the claim's fence",
    function()
        -- Claim the card
        local root, home = sandbox({ export = PLANNED_EXPORT })
        dev(root, home, { "board", "take", "11111111-a" })

        -- Set the allow list, the tests and the files as the lead
        local out, code = dev(
            root,
            home,
            { "board", "allow", "11111111-a", "test-edits", "ci-edits" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "set allow 11111111, test-edits ci-edits\n")
        out, code = dev(
            root,
            home,
            { "board", "tests", "11111111-a", "one", "tests::two" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)
        out, code = dev(
            root,
            home,
            { "board", "files", "11111111-a", "src/a.rs", "src/b.rs" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)

        -- Clear the allow list
        out, code = dev(root, home, { "board", "allow", "11111111-a", "none" }, { agent = LEAD })
        testing.eq(code, 0, out)
        testing.eq(out, "cleared allow 11111111\n")

        -- Check each patch sent the whole field
        local calls = requests(root)
        for _, body in ipairs({
            'body={"fields":{"runner.allow":["test-edits","ci-edits"]}}',
            'body={"fields":{"runner.tests":"one\\ntests::two"}}',
            'body={"fields":{"runner.files":"src/a.rs\\nsrc/b.rs"}}',
            'body={"fields":{"runner.allow":null}}',
        }) do
            testing.ok(calls:find(body, 1, true), calls)
        end

        -- Check the patches carried the claim's fence
        local patched = block(calls, "PATCH /")
        testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test(
    "allow, tests and files on a Pomb board without the field are refused before any write",
    function()
        -- Set up a board with none of the fields
        local root, home = sandbox({ fields = "[]" })

        -- Set each field and check the refusal names it
        for _, case in ipairs({
            { "allow", "test-edits", "runner.allow" },
            { "tests", "one", "runner.tests" },
            { "files", "src/a.rs", "runner.files" },
        }) do
            local out, code = dev(root, home, { "board", case[1], "11111111-a", case[2] })
            testing.eq(code, 1)
            testing.ok(out:find("no " .. case[3] .. " field", 1, true), out)
        end

        -- Check no write was sent
        testing.eq(requests(root):find("PATCH /", 1, true), nil)
    end
)

testing.test("show prints the allow, tests and files fields a Pomb card holds", function()
    -- Seed a card with the three fields set
    local root, home = sandbox({
        export = '{"tasks":[' .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = false,
            fields = '{"runner.allow":["ci-edits"],'
                .. '"runner.tests":"one\\ntwo","runner.files":"src/a.rs"}',
        }) .. "]}",
    })

    -- Show the card
    local out, code = dev(root, home, { "board", "show", "11111111-a" })

    -- Check each field is printed as a list
    testing.eq(code, 0, out)
    testing.ok(
        out:find(
            table.concat({
                "allow:",
                "- ci-edits",
                "",
                "tests:",
                "- one",
                "- two",
                "",
                "files:",
                "- src/a.rs",
                "",
            }, "\n"),
            1,
            true
        ),
        out
    )
end)

testing.test("note posts a comment of kind agent and move goes to the top of the column", function()
    -- Seed a working card
    local root, home = sandbox({ export = WORKING_EXPORT })

    -- Post a note and check its kind
    local out = dev(root, home, { "board", "note", "11111111-a", "landed", "it" })
    testing.eq(out, "noted 11111111\n")
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
    testing.ok(calls:find('"kind":"agent"', 1, true), calls)
    testing.ok(not calls:find('"author"', 1, true), calls)

    -- Post a decision as the reviewer and check its author
    out = dev(
        root,
        home,
        { "board", "note", "11111111-a", "--kind", "decision", "--as", "reviewer", "ok" }
    )
    testing.eq(out, "noted 11111111\n")
    calls = requests(root)
    testing.ok(calls:find('"kind":"decision"', 1, true), calls)
    testing.ok(calls:find('"author":"reviewer"', 1, true), calls)

    -- Move the card to Review and check it went to the top
    out = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(out, "moved 11111111 to Review\n")
    calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"col-review"', 1, true), calls)
    testing.ok(calls:find('"position":0', 1, true), calls)
end)

local function owner_card_sandbox()
    local export = EXPORT:gsub(
        '"labels":%["docs"%],"description":"Why it matters',
        '"labels":["docs","needs:human"],"description":"Why it matters',
        1
    )
    return sandbox({ export = export })
end

testing.test("ask posts a structured question", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Ask a question with two choices and a recommendation
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "2",
            "--why",
            "Only he can choose",
        })
    )
    testing.eq(out, "asked 11111111\n")
    testing.eq(code, 0)

    -- Check the comment post carried the question, the choices and the recommendation
    local calls = requests(root)
    testing.ok(calls:find("POST /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
    testing.ok(calls:find('"kind":"question"', 1, true), calls)
    testing.ok(calls:find('"text":"Which way?"', 1, true), calls)
    testing.ok(calls:find('"label":"Ship it"', 1, true), calls)
    testing.ok(calls:find('"column_id":"col-ready"', 1, true), calls)
    testing.ok(calls:find('"column_id":"col-icebox"', 1, true), calls)
    testing.ok(calls:find('"recommended":2', 1, true), calls)
    testing.ok(calls:find('"why":"Only he can choose"', 1, true), calls)
end)

testing.test("ask prints the refusal as worded", function()
    -- Make Pomb refuse the question
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/ask_refusal", '{"message":"question.why is required"}'))

    -- Ask a question with no why
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        })
    )

    -- Check the refusal is printed as worded
    testing.eq(code, 1)
    testing.ok(out:find("question.why is required", 1, true), out)
end)

testing.test("ask names a choice whose column the board lacks and posts nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Ask a question whose choice names a missing column
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--choice",
            "Nowhere=Lost",
        })
    )

    -- Check the refusal names the choice and nothing was posted
    testing.eq(code, 1)
    testing.ok(out:find("Choice 1 names Nowhere, which is no column.", 1, true), out)
    testing.ok(not requests(root):find("POST /", 1, true), requests(root))
end)

local QUESTION_COMMENT = '[{"id":"qqqqqqqq-1111-4111-8111-111111111111","author":"api-token",'
    .. '"actor_kind":"api_token","token_name":"worker","created_at":"2026-10-27T09:30:12Z",'
    .. '"body":"Which way?","kind":"question","question":{"text":"Which way?","choices":['
    .. '{"label":"Ship it","column_id":"col-ready"},{"label":"Park it","column_id":"col-icebox"}],'
    .. '"recommended":1,"why":"w","answer":%s}}]'

testing.test("answer records the choice through Pomb", function()
    -- Seed an open question followed by a plain comment
    local root, home = owner_card_sandbox()
    local plain = '{"id":"pppppppp-2222-4222-8222-222222222222","author":"x","actor_kind":"user",'
        .. '"token_name":null,"created_at":"2026-10-27T10:00:00Z","body":"later","question":null}'
    local listed = QUESTION_COMMENT:format("null")
    assert(fs.write(root .. "/comments.json", listed:sub(1, -2) .. "," .. plain .. "]"))

    -- Answer the question with choice 2
    local out, code = dev(
        root,
        home,
        { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
    )
    testing.eq(out, "answered 11111111 with choice 2\n")
    testing.eq(code, 0)

    -- Check the answer was posted to the question's comment
    local calls = requests(root)
    testing.ok(
        calls:find(
            "/api/tasks/" .. ID_A .. "/comments/qqqqqqqq-1111-4111-8111-111111111111/answer",
            1,
            true
        ),
        calls
    )
    testing.ok(calls:find('"choice":2', 1, true), calls)
    testing.ok(calls:find('"quote":"go with two"', 1, true), calls)
end)

do
    local SHIP_OR_PARK = '[{"label":"Ship it","column_id":"'
        .. READY_COLUMN
        .. '"},{"label":"Park it","column_id":"'
        .. ICEBOX_COLUMN
        .. '"}]'

    local function open_question(id, text, choices)
        return '{"id":"'
            .. id
            .. '","author":"api-token","actor_kind":"api_token","token_name":"worker",'
            .. '"created_at":"2026-10-27T09:30:12Z","body":"'
            .. text
            .. '","kind":"question","question":{"text":"'
            .. text
            .. '","choices":'
            .. choices
            .. ',"recommended":1,"why":"w","answer":null}}'
    end

    testing.test("answer settles every open question on Pomb", function()
        -- Seed two open questions
        local root, home = owner_card_sandbox()
        local second =
            open_question("rrrrrrrr-1111-4111-8111-111111111111", "Which order?", SHIP_OR_PARK)
        local first = QUESTION_COMMENT:format("null"):sub(2, -2)
        assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. second .. "]"))

        -- Answer with choice 2
        local out, code = dev(
            root,
            home,
            { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "answered 11111111 with choice 2\n")

        -- Check both questions were answered in order
        local calls = requests(root)
        local first_answer = calls:find(
            "/api/tasks/" .. ID_A .. "/comments/qqqqqqqq-1111-4111-8111-111111111111/answer",
            1,
            true
        )
        local second_answer = calls:find(
            "/api/tasks/" .. ID_A .. "/comments/rrrrrrrr-1111-4111-8111-111111111111/answer",
            1,
            true
        )
        testing.ok(first_answer and second_answer and first_answer < second_answer, calls)
        testing.ok(calls:find('"quote":"go with two"', 1, true), calls)
    end)

    testing.test("answer refuses open questions with different menus on Pomb", function()
        -- Seed two open questions whose menus differ
        local root, home = owner_card_sandbox()
        local other = open_question(
            "rrrrrrrr-1111-4111-8111-111111111111",
            "Which order?",
            '[{"label":"Ship it","column_id":"'
                .. READY_COLUMN
                .. '"},{"label":"Park it","column_id":"'
                .. READY_COLUMN
                .. '"}]'
        )
        local first = QUESTION_COMMENT:format("null"):sub(2, -2)
        assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. other .. "]"))

        -- Answer with choice 2
        local out, code = dev(
            root,
            home,
            { "board", "answer", "11111111-a", "--choice", "2", "--quote", "go with two" }
        )

        -- Check the answer was refused and sent nothing
        testing.eq(code, 1, out)
        testing.ok(out:find('qqqqqqqq "Which way?", rrrrrrrr "Which order?"', 1, true), out)
        testing.ok(out:find("--question ID", 1, true), out)
        testing.ok(not requests(root):find("/answer", 1, true), requests(root))
    end)

    local function two_menus()
        local root, home = owner_card_sandbox()
        local other = open_question(
            "rrrrrrrr-1111-4111-8111-111111111111",
            "Which order?",
            '[{"label":"Ship it","column_id":"'
                .. READY_COLUMN
                .. '"},{"label":"Park it","column_id":"'
                .. READY_COLUMN
                .. '"}]'
        )
        local first = QUESTION_COMMENT:format("null"):sub(2, -2)
        assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. other .. "]"))
        return root, home
    end

    testing.test("answer --question answers only that question on Pomb", function()
        local root, home = two_menus()
        local out, code = dev(root, home, {
            "board",
            "answer",
            "11111111-a",
            "--choice",
            "2",
            "--quote",
            "go with two",
            "--question",
            "RRRRRRRR",
        })
        testing.eq(code, 0, out)
        local calls = requests(root)
        testing.ok(
            calls:find("/comments/rrrrrrrr-1111-4111-8111-111111111111/answer", 1, true),
            calls
        )
        testing.ok(
            not calls:find("/comments/qqqqqqqq-1111-4111-8111-111111111111/answer", 1, true),
            calls
        )
    end)

    testing.test("answer --question refuses a prefix that matches none or several", function()
        local root, home = two_menus()
        local function attempt(prefix)
            return dev(root, home, {
                "board",
                "answer",
                "11111111-a",
                "--choice",
                "2",
                "--quote",
                "go with two",
                "--question",
                prefix,
            })
        end

        -- Check an unknown prefix lists the open ids
        local out, code = attempt("zzzzzzzz")
        testing.eq(code, 1, out)
        testing.ok(out:find('qqqqqqqq "Which way?", rrrrrrrr "Which order?"', 1, true), out)

        -- Check two ids sharing the prefix are refused as ambiguous
        local twin =
            open_question("qqqqqqqq-2222-4222-8222-222222222222", "Which twin?", SHIP_OR_PARK)
        local first = QUESTION_COMMENT:format("null"):sub(2, -2)
        assert(fs.write(root .. "/comments.json", "[" .. first .. "," .. twin .. "]"))
        out, code = attempt("qqqqqqqq")
        testing.eq(code, 1, out)
        testing.ok(out:find("More than one open question matches qqqqqqqq", 1, true), out)

        -- Check a prefix shorter than a card prefix is a usage error
        out, code = attempt("qqq")
        testing.eq(code, 2, out)
        testing.ok(not requests(root):find("/answer", 1, true), requests(root))
    end)
end

testing.test("show on Pomb names each open choice's column and marks the recommended", function()
    -- Seed an open question
    local root, home = owner_card_sandbox()
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))

    -- Show the card and check each choice's column and the recommended mark
    local out, code = dev(root, home, { "board", "show", "11111111-a" })
    testing.eq(code, 0)
    testing.ok(
        out:find("1. Ship it (" .. support.COLUMN_NAME.READY .. ") [recommended]", 1, true),
        out
    )
    testing.ok(out:find("2. Park it (" .. support.COLUMN_NAME.ICEBOX .. ")", 1, true), out)

    -- Answer the question and check its choices are no longer shown
    assert(
        fs.write(
            root .. "/comments.json",
            QUESTION_COMMENT:format('{"choice":1,"answered_by":"o","answered_at":"x"}')
        )
    )
    out = dev(root, home, { "board", "show", "11111111-a" })
    testing.ok(not out:find("[recommended]", 1, true), out)
    testing.ok(not out:find("2. Park it", 1, true), out)
end)

testing.test("notes on Pomb prints the answered choice and the owner's quote", function()
    -- Seed a question the owner answered with choice 1 and a quote
    local root, home = owner_card_sandbox()
    assert(
        fs.write(
            root .. "/comments.json",
            QUESTION_COMMENT:format(
                '{"choice":1,"quote":"ship it now","answered_by":"o","answered_at":"x"}'
            )
        )
    )

    -- Expect notes to name the choice with its column and print the quote
    local out, code = dev(root, home, { "board", "notes", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("answered: 1. Ship it (" .. support.COLUMN_NAME.READY .. ")", 1, true), out)
    testing.ok(out:find("quote: ship it now", 1, true), out)

    -- Expect an open question to print no answer lines
    assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
    out = dev(root, home, { "board", "notes", "11111111-a" })
    testing.ok(not out:find("answered:", 1, true), out)
    testing.ok(not out:find("quote:", 1, true), out)
end)

testing.test(
    "answer refuses a card whose question is answered already before calling Pomb",
    function()
        -- Seed a question that is answered already
        local root, home = owner_card_sandbox()
        assert(
            fs.write(
                root .. "/comments.json",
                QUESTION_COMMENT:format('{"choice":1,"answered_by":"o","answered_at":"x"}')
            )
        )

        -- Answer the card
        local out, code =
            dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", "yes" })

        -- Check the answer was refused before calling Pomb
        testing.eq(code, 1)
        testing.ok(out:find("no open question", 1, true), out)
        testing.ok(not requests(root):find("/answer", 1, true), requests(root))
    end
)

testing.test("answer refuses an empty quote before calling Pomb", function()
    -- Seed an open question
    local root, home = owner_card_sandbox()

    -- Answer with a blank quote
    local _, code =
        dev(root, home, { "board", "answer", "11111111-a", "--choice", "1", "--quote", " " })

    -- Check the answer was refused before calling Pomb
    testing.eq(code, 2)
    testing.ok(not requests(root):find("POST /", 1, true), requests(root))
end)

testing.test("order sends each position to Pomb and refuses two columns first", function()
    -- Seed two cards in one column
    local root, home = sandbox({ export = export_with_first_card({ position = 3 }) })

    -- Order the second card ahead of the first
    local out, code = dev(root, home, { "board", "order", "11111111-b", "11111111-a" })
    testing.eq(code, 0, out)

    -- Check each position was sent in order
    local calls = requests(root)
    local first = calls:find("/api/tasks/" .. ID_B .. "/move", 1, true)
    local second = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    testing.ok(first and second and first < second, calls)
    testing.ok(calls:find('"position":0', 1, true), calls)
    testing.ok(calls:find('"position":1', 1, true), calls)

    -- Refuse to order cards from two columns
    root, home = sandbox()
    out, code = dev(root, home, { "board", "order", "11111111-a", "cccccccc" })
    testing.eq(code, 1, out)
    testing.ok(out:find("one column", 1, true), out)
    testing.ok(not requests(root):find("/move", 1, true), requests(root))
end)

testing.test(
    "links reads the task's links and names the board of a link to another board",
    function()
        -- Seed a card with a link on each board
        local links = '[{"id":"l1","kind":"blocked_by","target_id":"'
            .. ID_C
            .. '","board_id":"board-1"},'
            .. '{"id":"l2","kind":"blocks","target_id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","board_id":"board-2"},'
            .. '{"id":"l3","kind":"related","target_id":"'
            .. ID_B
            .. '","board_id":null}]'
        local root, home = far_sandbox("far-done", links)

        -- Read the links and check each names its kind and board
        local out, code = dev(root, home, { "board", "links", "11111111-a" })
        testing.eq(code, 0, out)
        testing.eq(
            out,
            table.concat({
                "blocked_by  cccccccc  -   Backlog",
                "blocks      dddddddd  ci  Done",
                "related     11111111  -   Ready",
                "",
            }, "\n")
        )
        testing.ok(requests(root):find("/api/tasks/" .. ID_A .. "/links", 1, true), requests(root))

        -- Read the links of a card that has none
        root, home = sandbox()
        out, code = dev(root, home, { "board", "links", "11111111-a" })
        testing.eq(code, 0, out)
        testing.eq(out, "No links.\n")
    end
)

testing.test(
    "unlink deletes the link the token holds and reports a refused delete plainly",
    function()
        -- Seed a card with one link
        local links = '[{"id":"l1","kind":"blocked_by","target_id":"'
            .. ID_C
            .. '","board_id":"board-1"}]'
        local root, home = sandbox({ links = links })

        -- Unlink the link and check the delete was sent
        local out, code =
            dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
        testing.eq(code, 0, out)
        testing.eq(out, "unlinked 11111111 blocked_by cccccccc\n")
        local calls = requests(root)
        testing.ok(calls:find("DELETE /", 1, true), calls)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/links/l1", 1, true), calls)
        local _, deletes_before = requests(root):gsub("DELETE /", "")

        -- Unlink a link the card does not hold and check no delete was sent
        out, code = dev(root, home, { "board", "unlink", "11111111-a", "related", "cccccccc" })
        testing.eq(code, 1, out)
        testing.ok(
            out:find(
                "The card holds no related link to cccccccc. Its links are listed below.",
                1,
                true
            ),
            out
        )
        local _, deletes_after = requests(root):gsub("DELETE /", "")
        testing.eq(deletes_after, deletes_before)

        -- Make Pomb refuse the delete of a link another token made
        root, home = sandbox({ links = links })
        curl_with(
            root,
            table.concat({
                [[*/links/l1) body='{"code":"permission_denied","permission":"links.delete","message":"m","board_id":null}'; status=403 ;;]],
                "*/owner/release) body= ;;",
            }, "\n")
        )
        out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
        testing.eq(code, 1, out)
        testing.eq(
            out,
            "Pomb kept the link: this token can delete only the links it created, and this one"
                .. " was made by another token or before Pomb 0.5.40.\n"
        )
        testing.ok(
            requests(root):find("/api/tasks/" .. ID_A .. "/links/l1", 1, true),
            requests(root)
        )

        -- Make Pomb refuse the delete for another permission
        root, home = sandbox({ links = links })
        curl_with(
            root,
            table.concat({
                [[*/links/l1) body='{"code":"permission_denied","permission":"tasks.edit","message":"no write","board_id":"board-9"}'; status=403 ;;]],
                "*/owner/release) body= ;;",
            }, "\n")
        )
        out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocked_by", "cccccccc" })
        testing.eq(code, 1, out)
        testing.ok(not out:find("kept the link", 1, true), out)
    end
)

testing.test("unlink of a blocks view deletes the blocked_by link on the holder's task", function()
    -- Seed a blocks link whose holder carries the blocked_by link
    local links = '[{"id":"l1","kind":"blocks","target_id":"' .. ID_C .. '","board_id":"board-1"}]'
    local holder = '[{"id":"l9","kind":"blocked_by","target_id":"'
        .. ID_A
        .. '","board_id":"board-1"}]'
    local root, home = sandbox({ links = links, holder_links = holder })

    -- Unlink the blocks view
    local out, code = dev(root, home, { "board", "unlink", "11111111-a", "blocks", "cccccccc" })
    testing.eq(code, 0, out)
    testing.eq(out, "unlinked 11111111 blocks cccccccc\n")

    -- Check the holder's link was the one deleted
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_C .. "/links/l9", 1, true), calls)
    testing.ok(not calls:find("/api/tasks/" .. ID_A .. "/links/l1", 1, true), calls)
end)

testing.test("notes, note --edit and note --delete reach pomb's comment routes", function()
    -- Set up a board whose card holds two comments
    local root, home = sandbox()

    -- List the card's notes
    local out, code = dev(root, home, { "board", "notes", "11111111-a" })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({
            "aaaaaaaa  worker  -  -  2026-10-27 09:30  first",
            "dddddddd  human   -  x  2026-10-27 10:00  mine? no",
            "",
        }, "\n")
    )

    -- Show the card with its notes
    out, code = dev(root, home, { "board", "show", "11111111-a" })
    testing.eq(code, 0)
    testing.eq(
        out,
        table.concat({
            "11111111  " .. support.COLUMN_NAME.READY .. "  1 Pomodoro  docs  First",
            link_a(root),
            "",
            "Why it matters.",
            "",
            "checks:",
            "- dev test",
            "- dev lint",
            "",
            "aaaaaaaa  worker  -  -  2026-10-27 09:30  first",
            (" "):rep(42) .. "line",
            "dddddddd  human   -  x  2026-10-27 10:00  mine? no",
            "",
        }, "\n")
    )

    -- Edit a note and check the patch
    out, code = dev(root, home, { "board", "note", "11111111-a", "--edit", "aaaaaaaa", "better" })
    testing.eq(code, 0)
    testing.eq(out, "edited 11111111 aaaaaaaa\n")
    local calls = requests(root)
    testing.ok(calls:find("PATCH /", 1, true), calls)
    testing.ok(
        calls:find(
            "/api/tasks/" .. ID_A .. "/comments/aaaaaaaa-1111-4111-8111-111111111111",
            1,
            true
        ),
        calls
    )
    testing.ok(calls:find('body={"body":"better"}', 1, true), calls)

    -- Delete a note and check the delete
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "aaaaaaaa" })
    testing.eq(code, 0)
    testing.eq(out, "deleted 11111111 aaaaaaaa\n")
    testing.ok(requests(root):find("DELETE /", 1, true), requests(root))
end)

do
    local HISTORY = '{"id":"e1","kind":"created","time":"2026-11-17T08:00:00Z",'
        .. '"user":"admin","old_value":"(none)","new_value":"(none)"},'
        .. '{"id":"e2","kind":"moved","time":"2026-11-18T09:30:12Z",'
        .. '"user":"api-token (dotfiles/implementer/x)",'
        .. ('"old_value":"%s","new_value":"%s"},'):format(support.COLUMN_NAME.READY, PROGRESS_NAME)
        .. '{"id":"e3","kind":"moved","time":"2026-11-18T10:00:00Z","user":"admin",'
        .. ('"old_value":"%s","new_value":"%s"}'):format(PROGRESS_NAME, support.COLUMN_NAME.REVIEW)

    local function history_sandbox(rows, more)
        -- Set up an empty board
        local root, home = sandbox()

        -- Build the first page, pointing at a second page when there is one
        local cursor = more and '"c2"' or "null"
        local page = '{"items":[' .. rows .. '],"next_cursor":' .. cursor .. "}"

        -- Write both pages for the fake to serve
        assert(fs.write(root .. "/history.json", page))
        assert(
            fs.write(
                root .. "/history_next.json",
                '{"items":[' .. (more or "") .. '],"next_cursor":null}'
            )
        )

        -- Hand back the sandbox
        return root, home
    end

    testing.test("history prints each entry newest first with its actor and token name", function()
        -- Seed a card with a created event and two moves
        local root, home = history_sandbox(HISTORY)

        -- Print the history and check each entry, newest first
        local out, code = dev(root, home, { "board", "history", "11111111-a" })
        testing.eq(code, 0, out)
        testing.eq(
            out,
            table.concat({
                ("2026-11-18 10:00  moved    %s -> %s  admin      -"):format(
                    PROGRESS_NAME,
                    support.COLUMN_NAME.REVIEW
                ),
                ("2026-11-18 09:30  moved    %s -> %s   api-token  dotfiles/implementer/x"):format(
                    support.COLUMN_NAME.READY,
                    PROGRESS_NAME
                ),
                "2026-11-17 08:00  created  -                      admin      -",
                "",
            }, "\n")
        )

        -- Refuse a call with no card id
        out, code = dev(root, home, { "board", "history" })
        testing.eq(code, 2, out)

        -- Refuse a call with an unknown card id
        out, code = dev(root, home, { "board", "history", "deadbeef" })
        testing.eq(code, 1, out)
    end)

    testing.test(
        "history shows a dash for a browser move and none for a card without events",
        function()
            -- Seed a card with a browser move
            local root, home = history_sandbox(HISTORY)

            -- Check the browser move shows a dash for its token
            local out = dev(root, home, { "board", "history", "11111111-a" })
            local browser = out:match(("[^\n]+%s[^\n]*"):format(support.COLUMN_NAME.REVIEW))
            testing.ok(browser:find("admin      %-$"), browser)

            -- Read the history of a card without events
            root, home = history_sandbox("")
            out = dev(root, home, { "board", "history", "11111111-a" })
            testing.eq(out, "no history\n")
        end
    )

    testing.test("history follows the card route across next_cursor pages", function()
        -- Seed a second page of history
        local second = '{"id":"e4","kind":"comment_added","time":"2026-11-18T10:05:00Z",'
            .. '"user":"admin","old_value":"(none)","new_value":"(none)"},'
            .. '{"id":"e5","kind":"moved","time":"2026-11-18T11:00:00Z","user":"admin",'
            .. ('"old_value":"%s","new_value":"%s"}'):format(
                support.COLUMN_NAME.REVIEW,
                support.COLUMN_NAME.DONE
            )
        local root, home = history_sandbox(HISTORY, second)

        -- Read the history across both pages
        local out, code = dev(root, home, { "board", "history", "11111111-a" })
        testing.eq(code, 0, out)

        -- Check the moves of both pages are listed and the comment is not
        testing.eq(select(2, out:gsub("\n", "")), 4, out)
        testing.ok(
            out:find("2026-11-18 11:00  moved    " .. support.COLUMN_NAME.REVIEW, 1, true) == 1,
            out
        )
        testing.ok(not out:find("comment_added", 1, true), out)

        -- Check each page was requested
        local calls = requests(root)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/history", 1, true), calls)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/history?cursor=c2", 1, true), calls)
    end)

    local function moved_event(at, to)
        return ('{"id":"m","kind":"moved","detail":"Moved","actor":"admin","created_at":"%s","to":"%s"}'):format(
            at,
            to
        )
    end

    testing.test("flow prints the landed count and the median and p90 minutes", function()
        -- Build a card helper that carries a move history
        local done = support.column_id(support.Column.DONE)
        local function card(id, column, events, labels)
            return support.pomb_export_task({
                id = id,
                name = "Card",
                column_id = column,
                labels = labels,
                history = "[" .. table.concat(events, ",") .. "]",
            })
        end

        -- Seed landed, open, discarded and skipped-verify cards
        local verify, landed = support.COLUMN_NAME.VERIFY, support.COLUMN_NAME.DONE
        local export = '{"tasks":['
            .. table.concat({
                card(ID_A, done, {
                    moved_event("2026-11-18T08:00:00Z", verify),
                    moved_event("2026-11-18T10:00:00Z", verify),
                    moved_event("2026-11-18T10:30:00Z", landed),
                }),
                card(ID_B, done, {
                    moved_event("2026-11-18T09:00:00Z", verify),
                    moved_event("2026-11-18T11:00:00Z", landed),
                }),
                card(ID_C, READY_COLUMN, { moved_event("2026-11-18T09:00:00Z", verify) }),
                card("dddddddd-4444-4444-8444-444444444444", done, {
                    moved_event("2026-11-18T09:00:00Z", verify),
                    moved_event("2026-11-18T23:00:00Z", landed),
                }, { "discarded" }),
                card("eeeeeeee-5555-4555-8555-555555555555", done, {
                    moved_event("2026-11-18T09:00:00Z", support.COLUMN_NAME.READY),
                    moved_event("2026-11-18T09:05:00Z", landed),
                }),
            }, ",")
            .. "]}"
        local root, home = sandbox({ export = export })

        -- Read the flow and check the landed count and the minutes
        local out, code = dev(root, home, { "board", "flow" })
        testing.eq(code, 0, out)
        testing.eq(out, table.concat({ "landed 2", "median 30 min", "p90 120 min", "" }, "\n"))

        -- Refuse a stray argument
        out, code = dev(root, home, { "board", "flow", "extra" })
        testing.eq(code, 2, out)
    end)
end

testing.test("flow exits 1 on a local board", function()
    -- Set up a local board
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "mine"',
            "",
        }, "\n"),
    })

    -- Initialise the board
    local out, code = dev(root, home, { "board", "init" })
    testing.eq(code, 0, out)

    -- Read the flow and check the board keeps no history
    out, code = dev(root, home, { "board", "flow" })
    testing.eq(code, 1, out)
    testing.ok(out:find("keeps no history", 1, true), out)
end)

testing.test("a 403 on a comment says it is not yours and exits 1", function()
    -- Set up a board whose comments belong to another author
    local root, home = sandbox()

    -- Edit a comment that is not ours
    local out, code = dev(root, home, { "board", "note", "11111111-a", "--edit", "dddddddd", "x" })
    testing.eq(code, 1)
    testing.eq(out, "That comment is not yours to change.\n")

    -- Delete a comment that is not ours
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "dddddddd" })
    testing.eq(code, 1)
    testing.eq(out, "That comment is not yours to change.\n")

    -- Delete a comment with too short an id
    out, code = dev(root, home, { "board", "note", "11111111-a", "--delete", "eeee" })
    testing.eq(code, 1)
    testing.eq(out, "A comment id needs at least 8 hex characters: eeee.\n")
end)

testing.test("a card_locked 403 on a comment says the card is locked and exits 1", function()
    local root, home = sandbox()
    assert(fs.write(root .. "/locked", ""))
    for _, args in ipairs({
        { "board", "note", "11111111-a", "--edit", "dddddddd", "x" },
        { "board", "note", "11111111-a", "--delete", "dddddddd" },
        { "board", "note", "11111111-a", "a new note" },
    }) do
        local out, code = dev(root, home, args)
        testing.eq(code, 1)
        testing.ok(out:find("Pomb locked this card: locked", 1, true), out)
        testing.eq(out:find("not yours", 1, true), nil)
    end
end)

local function locked_curl(root, method, path)
    override(root, {
        {
            method = method,
            path = path,
            status = 403,
            body = '{"code":"card_locked","message":"this task carries a locking label"}',
        },
    })
end

testing.test("a card_locked 403 on size prints Pomb's reason and exits 1", function()
    -- Make Pomb lock the card on every patch
    local root, home = sandbox()
    locked_curl(root, "PATCH", "*")

    -- Resize the card
    local out, code = dev(root, home, { "board", "size", "11111111-a", "2" })

    -- Check Pomb's reason is printed
    testing.eq(code, 1, out)
    testing.ok(out:find("Pomb locked this card: this task carries a locking label", 1, true), out)
end)

testing.test("a card_locked 403 on order prints Pomb's reason and exits 1", function()
    -- Make Pomb lock the card on every move
    local root, home = sandbox()
    locked_curl(root, "*", "*/move*")

    -- Order the cards
    local out, code = dev(root, home, { "board", "order", "11111111-b", "11111111-a" })

    -- Check Pomb's reason is printed
    testing.eq(code, 1, out)
    testing.ok(out:find("Pomb locked this card: this task carries a locking label", 1, true), out)
end)

testing.test("prose warnings reach standard error and the write still happens", function()
    -- Set up a board and the warning every write must print
    local root, home = sandbox()
    local warning = "Card prose holds a path: src/a.lua. The write still went through.\n"

    -- Define a write that adds a card and one that edits a description
    local cases = {
        {
            args = {
                "board",
                "add",
                "Fresh",
                "--description",
                table.concat({
                    "## Problem",
                    "look in src/a.lua",
                    "",
                    "## Change",
                    "- x",
                    "",
                    "## Out of scope",
                    "none",
                    "",
                }, "\n"),
                "--size",
                "1",
                "--done-when",
                "a",
            },
            marker = "Fresh",
            verb = "POST",
        },
        {
            args = { "board", "edit", "11111111-a" },
            input = table.concat({
                "## Problem",
                "look in src/a.lua",
                "",
                "## Change",
                "- x",
                "",
                "## Out of scope",
                "none",
                "",
            }, "\n"),
            marker = "description",
            verb = "PATCH",
        },
    }

    -- Check each write warns on standard error and still goes through
    for _, case in ipairs(cases) do
        local before = #requests(root)
        local out, code, errors = dev(root, home, case.args, { split = true, input = case.input })
        testing.eq(code, 0)
        testing.eq(errors, warning)
        testing.eq(out:find("warning", 1, true), nil)
        local calls = requests(root):sub(before + 1)
        testing.ok(calls:find(case.verb .. " /", 1, true), calls)
        testing.ok(calls:find(case.marker, 1, true), calls)
    end
end)

testing.test("add prints its prose warning after the added line", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card whose description holds a path
    local out, code = dev(root, home, {
        "board",
        "add",
        "Fresh",
        "--description",
        table.concat({
            "## Problem",
            "look in src/a.lua",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    })
    testing.eq(code, 0, out)

    -- Check the warning follows the added line
    local added, warning = out:match("^(added [^\n]*)\n.*\n(Card prose [^\n]*)\n$")
    testing.ok(added, out)
    testing.eq(warning, "Card prose holds a path: src/a.lua. The write still went through.")
end)

testing.test("a prose warning says the write still went through", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Add a card whose description holds a path and a commit hash
    local _, code, errors = dev(root, home, {
        "board",
        "add",
        "Fresh",
        "--description",
        table.concat({
            "## Problem",
            "look in src/a.lua and 2af0e003",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    }, { split = true })
    testing.eq(code, 0)

    -- Check each warning line says the write went through
    local count = 0
    for line in errors:gmatch("[^\n]+") do
        count = count + 1
        testing.ok(line:find("^Card prose holds .* The write still went through%.$"), line)
    end
    testing.eq(count, 2, errors)
end)

testing.test("edit finds the board from a subdirectory and not from outside the project", function()
    -- Set up a board with a nested directory
    local root, home = sandbox()
    local text = table.concat({
        "## Problem",
        "why",
        "",
        "## Change",
        "- x",
        "",
        "## Out of scope",
        "none",
        "",
    }, "\n")
    local sub = root .. "/src/deep"
    assert(fs.mkdir(sub, { parents = true }))

    -- Edit the card from the root and from the subdirectory
    for _, cwd in ipairs({ root, sub }) do
        local out, code = dev(
            root,
            home,
            { "board", "edit", "11111111-a" },
            { input = text, cwd = cwd }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "edited 11111111\n")
    end

    -- Edit and show the card from outside the project
    for _, word in ipairs({ "edit", "show" }) do
        local out, code = dev(
            root,
            home,
            { "board", word, "11111111-a" },
            { input = text, cwd = home }
        )
        testing.eq(code, 1, out)
        testing.eq(out, "This project has no board.\n")
    end
end)

testing.test("a nonexistent column on the board is reported", function()
    -- Give the board no columns
    local root, home = sandbox()
    assert(fs.write(root .. "/detail.json", '{"id":"board-1","name":"dotfiles","columns":[]}'))

    -- Add a card to the missing Backlog column
    local out, code = dev(root, home, {
        "board",
        "add",
        "x",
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
    })

    -- Check the missing column is named
    testing.eq(code, 1)
    testing.ok(out:find("The board has no Backlog column", 1, true), out)
end)

testing.test("board refuses --remote like the other machine-local parent commands", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Run a board command with --remote
    local out, code = dev(root, home, { "--remote", "--", "board", "ls" })

    -- Check the command is refused
    testing.eq(code, 2)
    testing.eq(out, "dev board ls: runs on this machine only, so --remote does not apply\n")
end)

testing.test("capture_input hands the input to stdin and keeps it out of argv", function()
    -- Pass the input on standard input and read it back
    local out, code = dev_os.capture_input({ "sh", "-c", "cat; echo done" }, "secret\n")
    testing.eq(out, table.concat({ "secret", "done", "" }, "\n"))
    testing.eq(code, 0)

    -- Pass the exit code through
    out, code = dev_os.capture_input({ "sh", "-c", "cat >/dev/null; exit 5" }, "x")
    testing.eq(code, 5)

    -- Refuse a call that sends standard output to null
    testing.raises(function()
        dev_os.capture_input({ "cat" }, "x", { stdout = "null" })
    end, "standard output")
end)

testing.test("capture_input merges standard error into the output when asked", function()
    local out, code = dev_os.capture_input(
        { "sh", "-c", "cat >/dev/null; echo oops >&2" },
        "x",
        { stderr = "stdout" }
    )
    testing.eq(out, "oops\n")
    testing.eq(code, 0)
end)

testing.test("capture_input leaves no temporary file behind", function()
    -- Make a temporary directory
    local dir = support.tempdir()

    -- Build a script that captures input twice
    local script = string.format(
        "local o = require('@dev/os'); o.capture_input({'cat'}, 'x'); o.capture_input({'sh', '-c', 'cat >/dev/null; exit 3'}, 'x')"
    )

    -- Run the script with the temporary directory set
    local _, code = dev_os.capture(support.eval(script), { env = { TMPDIR = dir } })
    testing.eq(code, 0)

    -- Check nothing was left behind
    testing.eq(fs.list(dir), {})
end)

testing.test("a non-JSON answer from the server is reported as unreadable", function()
    -- Make every answer a non-JSON page
    local root, home = sandbox()
    override(root, { { path = "*", status = 502, body = "<html>bad gateway</html>" } })

    -- List the board
    local out, code = dev(root, home, { "board", "ls" })

    -- Check the answer is reported as unreadable
    testing.eq(code, 1)
    testing.ok(out:find("Board unavailable: Pomb sent an answer dev cannot read", 1, true), out)
end)

testing.test("a note may begin with a dash", function()
    -- Set up a fake backend
    local backend = fake(sample())

    -- Post a note that begins with a dash
    local result = cmd_board.run("note", { "cccccccc", "- fixed", "it" }, backend)

    -- Check the note reached the backend whole
    testing.eq(backend.calls[1], { "note", ID_C, "- fixed it", {} })
    testing.eq(result.output, "noted cccccccc")
end)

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
        dev_os.run({ "sleep", "0.1" })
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
        return dev_os
            .capture({ "ps", "-p", pid, "-o", "command=" }, { stderr = "null" })
            :find("keepalive", 1, true) == nil
    end)
end

local function settle(root)
    local before
    repeat
        before = heartbeats(root)
        dev_os.run({ "sleep", "0.6" })
    until heartbeats(root) == before
    return before
end

testing.test(
    "take grabs the owner with the agent name and renews the lease while the loop runs",
    function()
        -- Claim the card
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, { "board", "take", "11111111-a" })
        testing.eq(code, 0)
        testing.ok(
            out:find("took 11111111, fence 7, renewing every 5m for up to 50m", 1, true),
            out
        )

        -- Check the grab carried the agent name and the lease
        local calls = requests(root)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner", 1, true), calls)
        testing.ok(calls:find('"ttl_seconds":900', 1, true), calls)
        testing.ok(calls:find('"name":"dotfiles/one"', 1, true), calls)

        -- Wait for the loop to renew the lease
        testing.ok(wait_until(function()
            return heartbeats(root) >= 3
        end))

        -- Check the renew carried the fence, the name and the lease
        local renewed = block_with(requests(root), "/owner/renew")
        testing.ok(renewed:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true), renewed)
        testing.ok(renewed:find("If-Owner-Fence: 7", 1, true), renewed)
        testing.ok(renewed:find('"name":"dotfiles/one"', 1, true), renewed)
        testing.ok(renewed:find('"ttl_seconds":900', 1, true), renewed)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("take under DEV_AGENT sends the role part of the name with the grab", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Claim the card as a runner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a" },
        { agent = "pomb/runner/abc" }
    )
    testing.eq(code, 0, out)

    -- Check the grab carried the name and the role
    local calls = requests(root)
    testing.ok(calls:find('"name":"pomb/runner/abc"', 1, true), calls)
    testing.ok(calls:find('"role":"runner"', 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "pomb/runner/abc" })
end)

testing.test("a claim renew sends the role part of the name under DEV_AGENT", function()
    -- Claim the card as a runner
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local agent = { agent = "pomb/runner/abc" }
    dev(root, home, { "board", "take", "11111111-a" }, agent)

    -- Stop the renew loop
    local pid = loop_pid(home)
    dev_os.run({ "kill", pid })
    testing.ok(loop_gone(pid))

    -- Take the card again
    local before = #requests(root)
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)

    -- Check the renew carried the name and the role
    local renewed = block_with(requests(root):sub(before), "/owner/renew")
    testing.ok(renewed:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true), renewed)
    testing.ok(renewed:find('"name":"pomb/runner/abc"', 1, true), renewed)
    testing.ok(renewed:find('"role":"runner"', 1, true), renewed)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take with no DEV_AGENT is refused and claims nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Take the card with no agent name
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "" })

    -- Check the take was refused and claimed nothing
    testing.eq(code, 2, out)
    testing.ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("a move to progress with no DEV_AGENT is refused and claims nothing", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Move the card to progress with no agent name
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "" }
    )

    -- Check the move was refused and claimed nothing
    testing.eq(code, 2, out)
    testing.ok(out:find("Set DEV_AGENT to <repo>/<role>[/<card>]", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("the state file holds the card, the fence and the pid at mode 600", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Check the state file holds the card, the fence and the pid but no token
    local state = read(home, "state/dev/board/" .. ID_A)
    testing.ok(state:find("card=" .. ID_A .. "\nfence=7\npid=", 1, true), state)
    testing.ok(state:find("pid=%d+\n$"), state)
    testing.eq(state:find(TOKEN, 1, true), nil)

    -- Check the file and its directory are private
    local mode = dev_os.capture({ "ls", "-l", state_file(home) })
    testing.ok(mode:find("^%-rw%-%-%-%-%-%-%-"), mode)
    mode = dev_os.capture({ "ls", "-ld", home .. "/state/dev/board" })
    testing.ok(mode:find("^drwx%-%-%-%-%-%-"), mode)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("release ends the owner lease and stops the loop", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/hold", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Release the claim while the held loop is still live
    local pid = loop_pid(home)
    local held = fs.exists(state_file(home))
    local alive = dev_os
        .capture({ "ps", "-p", pid, "-o", "command=" }, { stderr = "null" })
        :find("keepalive", 1, true)
    local out, code, errors = dev(
        root,
        home,
        { "board", "release", "11111111-a" },
        { split = true }
    )
    assert(fs.remove(root .. "/hold"))
    testing.eq(held, true)
    testing.ok(alive)
    testing.eq(code, 0, out .. errors)
    testing.eq(out, "released 11111111, fence 7\n")

    -- Check the release carried the fence and the name
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.ok(released:find('"name":"dotfiles/one"', 1, true), released)

    -- Check the state file is gone and the loop stopped renewing
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
    local after = settle(root)
    testing.eq(heartbeats(root), after)
end)

testing.test("take loses to another live owner and leaves no loop running", function()
    -- Make another live owner hold the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take lost and left nothing running
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
    testing.eq(fs.exists(state_file(home)), false)
    testing.eq(requests(root):find("/owner/renew", 1, true), nil)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)
    testing.eq(out:find("To take it over", 1, true), nil, out)
end)

testing.test("take names --from when another agent holds the card", function()
    -- Make another agent hold the card
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "dotfiles/other",
        lease_expires_at = "2999-01-01T00:00:00Z",
    })
    local root, home = sandbox({ export = export })
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the refusal names the holder and --from
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
    testing.ok(
        out:find("To take it over, run dev board take 11111111 --from dotfiles/other.", 1, true),
        out
    )
end)

testing.test("take refuses an epic with an open child and grabs nothing", function()
    -- Seed an epic with an open child
    local export = PLANNED_EXPORT:gsub(
        '"name":"First"',
        '"name":"First","kind":"epic","children_total":3,"children_done":1',
        1
    )
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(1) })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("cannot be taken. 2 of 3 children are open.", 1, true), out)
    testing.eq(requests(root):find("/owner body=", 1, true), nil)
end)

testing.test("a retake renews its fence and grabs again when Pomb answers stale_fence", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Stop the renew loop
    local pid = loop_pid(home)
    dev_os.run({ "kill", pid })
    testing.ok(loop_gone(pid))

    -- Make the renew answer stale_fence and take the card again
    assert(fs.write(root .. "/hb_status", "409"))
    local before = #requests(root)
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)

    -- Check the renew was tried and then the grab was sent again
    local calls = requests(root):sub(before)
    local renewed = calls:find("/api/tasks/" .. ID_A .. "/owner/renew", 1, true)
    testing.ok(renewed, calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", renewed, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a retake against another live owner shows the owner held message", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Make the renew conflict and another live owner hold the card
    assert(fs.write(root .. "/hb_status", "409"))
    assert(fs.write(root .. "/owner_held", ""))

    -- Take the card again
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the owner held message is shown
    testing.eq(code, 1, out)
    testing.ok(out:find("task owned by dotfiles/other until 2999-01-01T00:00:00Z", 1, true), out)
end)

testing.test("release without a taken claim is a plain error", function()
    -- Set up a board with no claim
    local root, home = sandbox()

    -- Release the card
    local out, code = dev(root, home, { "board", "release", "11111111-a" })

    -- Check the release was refused and sent nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("No claim was taken", 1, true), out)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)
end)

testing.test("release refuses a card a person owns", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Give the card to a person
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Release the card and check the refusal names the member
    local out, code = dev(root, home, { "board", "release", "11111111-a" })
    testing.eq(code, 1, out)
    testing.ok(out:find("The card is held by member 7.", 1, true), out)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)

    -- Give the card back and release it
    assert(fs.write(root .. "/task.json", TASK))
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("move out of progress stops the loop and sends the fence", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Move the card to Review
    local pid = loop_pid(home)
    assert(fs.write(root .. "/export.json", WORKING_EXPORT))
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(code, 0)
    testing.eq(out, "moved 11111111 to Review\n")

    -- Check the move carried the fence and released the claim
    local moved = block_with(requests(root), "/move")
    testing.ok(moved:find("If-Owner-Fence: 7", 1, true), moved)
    testing.ok(
        requests(root):find("/api/tasks/" .. ID_A .. "/owner/release", 1, true),
        requests(root)
    )

    -- Check the state file is gone and the loop stopped renewing
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
    local after = settle(root)
    testing.eq(heartbeats(root), after)
end)

testing.test("take of a Backlog card with no checks row is refused", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take lets a planner take an unplanned Backlog card", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })
    local agent = { agent = PLANNER }

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take still refuses an unplanned card for a runner", function()
    -- Seed a Backlog card with no checks row
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })
    local implementer = "dotfiles/implementer/abc"

    -- Take the card as an implementer
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = implementer })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take lets a planner take an unplanned Backlog card but not a Ready one", function()
    -- Seed a Ready card with no checks row
    local export = export_with_first_card({
        column_id = READY_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = PLANNER })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take refuses a Backlog card with an outcome that names no check", function()
    -- Seed a Backlog card whose outcomes name no deciding check
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = '[{"id":"sub-a","name":"a","done":false},'
            .. '{"id":"sub-b","name":"b","done":false},'
            .. '{"id":"sub-c","name":"c","done":false}]',
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("names no deciding check", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take refuses a card with an open blocker and names it", function()
    -- Seed an open blocker on the card
    local backend = fake(sample())
    backend.blockers = { [ID_A] = "bbbbbbbb" }

    -- Take the card and check the blocker is named
    local result = cmd_board.run("take", { "11111111-a", "--as", "dotfiles/implementer" }, backend)
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    testing.eq(#backend.calls, 0)

    -- Fail the blocker lookup and check Pomb's error is shown
    backend.blocked_error = "pomb is down"
    result = cmd_board.run("take", { "11111111-a", "--as", "dotfiles/implementer" }, backend)
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("Pomb is down", 1, true), result.message)
end)

testing.test("take lets a planner take a blocked card", function()
    -- Seed a blocked Backlog card
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]'
    local root, home = sandbox({ export = export, links = links })
    local agent = { agent = PLANNER }

    -- Take the card as a planner
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, agent)
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, agent)
end)

testing.test("take refuses a red Backlog card", function()
    -- Seed a red Backlog card
    local export = export_with_first_card({
        column_id = BACKLOG_COLUMN,
        color_id = "red-id",
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("is red, more than 3 Pomodori", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of an Icebox card is refused for a runner and allowed for a planner", function()
    -- Seed an unsized Icebox card
    local export = export_with_first_card({
        column_id = ICEBOX_COLUMN,
        color_id = false,
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
    })
    local root, home = sandbox({ export = export })
    local implementer = { agent = "dotfiles/implementer/abc" }

    -- Refuse the take for a runner because the card has no size
    local out, code = dev(root, home, { "board", "take", "11111111-a" }, implementer)
    testing.eq(code, 1, out)
    testing.ok(out:find("has no size. It cannot enter Ready.", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)

    -- Refuse the take for a runner when the card is red
    root, home = sandbox({
        export = export_with_first_card({
            column_id = ICEBOX_COLUMN,
            color_id = "red-id",
            description = PLANNED_TEXT,
            subtasks = SUBTASKS,
        }),
    })
    out, code = dev(root, home, { "board", "take", "11111111-a" }, implementer)
    testing.eq(code, 1, out)
    testing.ok(out:find("is red, more than 3 Pomodori", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)

    -- Allow the take for a planner
    root, home = sandbox({ export = export })
    out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = PLANNER })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
    dev(root, home, { "board", "release", "11111111-a" }, { agent = PLANNER })
end)

testing.test("take of an epic with children skips the outcome and checks requirements", function()
    -- Seed an epic with children and no outcomes
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = "[]",
        fields = "{}",
    })
    local root, home = sandbox({ export = export, task = EPIC_TASK:format(3) })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take of a childless epic with no outcomes is refused", function()
    -- Seed an epic with no children and no outcomes
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = "[]",
        fields = "{}",
    })
    local task = EPIC_TASK:format(0):gsub('"children_total":3', '"children_total":0', 1)
    local root, home = sandbox({ export = export, task = task })

    -- Take the epic
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("Done when outcomes for an epic", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of a Ready card with no checks row is refused", function()
    -- Seed a Ready card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.READY),
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take was refused and grabbed nothing
    testing.eq(code, 1, out)
    testing.ok(out:find("has no checks row and cannot enter Ready", 1, true), out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("take of a card in Review is not held to the Ready requirements", function()
    -- Seed a Review card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.REVIEW),
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take went through
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
end)

testing.test("move to In Progress takes a card from Review past an open blocker", function()
    -- Seed a blocked Review card
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.REVIEW),
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = "{}",
    })
    local links = '[{"kind":"blocked_by","target_id":"22222222-0000-0000-0000-000000000000"}]'
    local root, home = sandbox({ export = export, links = links })

    -- Move the card into progress
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    testing.eq(code, 0, out)
    testing.ok(not out:find("blocked by open card", 1, true), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

local RELEASE_DETAIL = DETAIL:gsub(
    '{"id":"col%-done"',
    '{"id":"col-verify","name":"Verify"},{"id":"col-release","name":"Release"},{"id":"col-done"'
)

local function blocker_sandbox(blocker_column)
    local export = '{"tasks":['
        .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = "yellow-id",
            description = PLANNED_TEXT,
            subtasks = SUBTASKS,
            fields = READY_FIELDS,
        })
        .. ","
        .. support.pomb_export_task({
            id = ID_B,
            name = "Second",
            column_id = support.column_id(blocker_column),
            position = 2,
            color_id = false,
        })
        .. "]}"
    return sandbox({
        export = export,
        detail = RELEASE_DETAIL,
        links = '[{"kind":"blocked_by","target_id":"' .. ID_B .. '"}]',
    })
end

testing.test("a blocker in Release does not hold a card", function()
    -- Seed a card blocked by a card in Release
    local root, home = blocker_sandbox(support.Column.RELEASE)

    -- Ask for the next card and check it is offered
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^11111111", 1), out)

    -- Take the card and check the take went through
    out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a blocker in Verify or Ready still holds a card", function()
    for _, column in ipairs({ support.Column.VERIFY, support.Column.READY }) do
        -- Seed a card blocked by a card in this column
        local root, home = blocker_sandbox(column)

        -- Ask for the next card and check none is offered
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.eq(out, "No ready cards.\n")

        -- Take the card and check the blocker is named
        out, code = dev(root, home, { "board", "take", "11111111-a" })
        testing.eq(code, 1, out)
        testing.ok(out:find("blocked by open card", 1, true), out)
    end
end)

testing.test("take of a card in Verify is not held to the Ready requirements", function()
    -- Seed a Verify card with no checks row
    local export = export_with_first_card({
        column_id = support.column_id(support.Column.VERIFY),
        fields = "{}",
    })
    local root, home = sandbox({ export = export })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the take went through
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111"), out)
end)

testing.test("move into progress refuses a card with no checks row as Ready does", function()
    -- Seed a card with no checks row
    local card = colored("green")
    card.checks = {}
    card.outcomes = {
        { id = "s1", name = "a " .. board.JUDGEMENT, done = false },
        { id = "s2", name = "b " .. board.JUDGEMENT, done = false },
        { id = "s3", name = "c " .. board.JUDGEMENT, done = false },
    }

    -- Move toward Ready and keep the refusal
    local toward_ready = cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
    testing.eq(toward_ready.code, 1)

    -- Move into progress and check the same refusal
    local backend = fake({ card })
    local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
    testing.eq(result.code, 1)
    testing.eq(result.message, toward_ready.message)
    testing.eq(#backend.calls, 0)
end)

testing.test("move into progress refuses a Backlog card as Ready does", function()
    for _, origin in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
    }) do
        -- Seed a card whose outcome names no deciding check
        local card = colored("green")
        card.column = origin
        card.outcomes[1].name = "an outcome that names no deciding check"

        -- Move toward Ready and keep the refusal
        local toward_ready =
            cmd_board.run("move", { "cccccccc", support.Column.READY }, fake({ card }))
        testing.eq(toward_ready.code, 1)
        testing.ok(
            toward_ready.message:find("names no deciding check", 1, true),
            toward_ready.message
        )

        -- Move into progress and check the same refusal
        local backend = fake({ card })
        local result = cmd_board.run("move", { "cccccccc", support.Column.PROGRESS }, backend)
        testing.eq(result.code, 1)
        testing.eq(result.message, toward_ready.message)
        testing.eq(#backend.calls, 0)
    end
end)

testing.test("move into progress does not release the claim", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Move the card into progress and check the claim was kept
    dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    testing.eq(requests(root):find("/owner/release", 1, true), nil)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take prints the card with every comment in full after the claim", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^took 11111111, fence 7"), out)

    -- Check the card and its comments are printed in full
    testing.ok(out:find("\n\n11111111  In Progress  1 Pomodoro  docs  First\n", 1, true), out)
    testing.ok(out:find("first\n", 1, true) and out:find("line", 1, true), out)
    testing.ok(out:find("mine? no", 1, true), out)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test(
    "a move into progress that takes the claim prints the card and its comments",
    function()
        -- Seed a planned card
        local root, home = sandbox({ export = PLANNED_EXPORT })

        -- Move the card into progress and check it prints the card and its comments
        local out, code =
            dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
        testing.eq(code, 0, out)
        testing.ok(out:find("^moved 11111111 to In Progress\n\n11111111  In Progress  "), out)
        testing.ok(out:find("mine? no", 1, true), out)

        -- Move it again and check it prints only the move
        out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to In Progress\n")

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("move into progress posts the claim then the move to In Progress", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 0, out)
    testing.ok(out:find("^moved 11111111 to " .. PROGRESS_NAME .. "\n"), out)

    -- Check the claim was posted before the move
    local calls = requests(root)
    local claim = calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true)
    local moved = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    testing.ok(claim and moved and claim < moved, calls)

    -- Check the move named the column and carried the fence
    local move_line = block_with(calls, "/move")
    testing.ok(move_line:find('"column_id":"' .. PROGRESS_COLUMN .. '"', 1, true), move_line)
    testing.ok(move_line:find("If-Owner-Fence: 7", 1, true), move_line)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take keeps the claim and warns when the card cannot be read after it", function()
    -- Make the card unreadable once the grab is sent
    local root, home = sandbox({ export = PLANNED_EXPORT })
    override(root, {
        steps = {
            {
                advance = function(route)
                    return route.path == "*/api/tasks/" .. ID_A
                        or route.path == "/api/tasks/11111111-a"
                end,
            },
            {
                prepend = {
                    { path = "*/api/tasks/" .. ID_A, status = 0 },
                    { path = "/api/tasks/11111111-a", status = 0 },
                },
            },
        },
    })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the claim was kept and the unreadable card was warned about
    testing.eq(code, 0, out)
    testing.ok(out:find("took 11111111, fence 7", 1, true), out)
    testing.ok(out:find("Took card 11111111, but ", 1, true), out)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take names the claimant from --as, then DEV_AGENT, else dev@host", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Take the card under --as and check the name sent
    local out, code = dev(root, home, { "board", "take", "11111111-a", "--as", "project-alt/x" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"name":"project-alt/x"', 1, true), requests(root))
    dev(root, home, { "board", "release", "11111111-a" })

    -- Take the card under DEV_AGENT and check the name sent
    out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "dotfiles/env" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('"name":"dotfiles/env"', 1, true), requests(root))
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take refuses a name that is not one word of the allowed characters", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Refuse each bad --as name
    for _, name in ipairs({ "two words", "semi;colon", "a:b" }) do
        local out, code = dev(root, home, { "board", "take", "11111111-a", "--as", name })
        testing.eq(code, 2, out)
    end
    testing.eq(cmd_board.run("take", { "11111111-a", "--as", "" }, fake(sample())).code, 2)

    -- Refuse a bad DEV_AGENT name and check nothing was claimed
    local _, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = "bad name" })
    testing.eq(code, 2)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("DEV_AGENT shape accepts repo/role and repo/role/card", function()
    for _, name in ipairs({ "dotfiles/lead", "example/runner/39f0e015", "a.b_c/d-e/1" }) do
        local root, home = sandbox({ export = PLANNED_EXPORT })
        local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = name })
        testing.eq(code, 0, out)
        testing.ok(requests(root):find('"name":"' .. name .. '"', 1, true), requests(root))
        dev(root, home, { "board", "release", "11111111-a" })
    end
end)

testing.test(
    "DEV_AGENT shape refuses one part, four parts, a space and an empty segment",
    function()
        local names =
            { "lander", "dotfiles/implementer/38f0e013/1", "a b/c", "a//b", "/a", "a/b/", "a/b c" }
        for _, name in ipairs(names) do
            local root, home = sandbox({ export = PLANNED_EXPORT })
            local out, code = dev(root, home, { "board", "take", "11111111-a" }, { agent = name })
            testing.eq(code, 2, out)
            if not name:find(" ", 1, true) then
                testing.ok(
                    out:find(
                        "An agent name is <repo>/<role>[/<card>], got " .. name .. ".",
                        1,
                        true
                    ),
                    out
                )
            end
            testing.eq(requests(root):find("/owner", 1, true), nil)
            out, code = dev(root, home, { "board", "take", "11111111-a", "--as", name })
            testing.eq(code, 2, out)
        end
    end
)

testing.test("DEV_AGENT shape refuses move into progress of an unclaimed card", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "builder" }
    )
    testing.eq(code, 2, out)
    testing.eq(requests(root):find("/owner", 1, true), nil)
end)

testing.test("an old-shape claimant still moves and lands its claimed card", function()
    local old = "dotfiles/implementer/95f0e009/1"
    local card = colored("green")
    card.column = support.COLUMN_NAME.READY
    card.claimant = old
    local backend = fake({ card })
    as_agent(old, function()
        local result = cmd_board.run("move", { "cccccccc", support.Column.BACKLOG }, backend)
        testing.eq(result.code, nil, result.message)
        testing.eq(result.output, "moved cccccccc to Backlog")
    end)
end)

testing.test(
    "move into progress takes the claim of an unclaimed card under the agent name",
    function()
        -- Seed a planned card
        local root, home = sandbox({ export = PLANNED_EXPORT })

        -- Move the card into progress
        local out, code = dev(
            root,
            home,
            { "board", "move", "11111111-a", support.Column.PROGRESS },
            { agent = "r/one" }
        )
        testing.eq(code, 0, out)

        -- Check the claim named the agent and kept its fence
        local calls = requests(root)
        testing.ok(calls:find('"name":"r/one"', 1, true), calls)
        testing.ok(calls:find("If-Owner-Fence: 7", 1, true), calls)
        testing.eq(fs.exists(state_file(home)), true)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test("an epic whose children are done is claimed like any card", function()
    -- Seed an epic whose children are done
    local root, home = sandbox({
        export = PLANNED_EXPORT,
        task = EPIC_TASK:format(3),
    })

    -- Move the epic into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 0, out)

    -- Check the epic was claimed with its fence
    local calls = requests(root)
    testing.ok(calls:find("/owner", 1, true), calls)
    testing.ok(calls:find("If-Owner-Fence: 7", 1, true), calls)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

local function refusing_moves(root)
    local REFUSED_MOVE =
        '*/move) body=\'{"message":"no room"}\'; status=409 ;;\n*/owner/release) body= ;;'
    curl_with(root, REFUSED_MOVE)
end

local function grab_then_refuse(root, holder)
    -- Build an export where the holder owns the card
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = holder,
        lease_expires_at = LIVE_LEASE,
    })

    -- Pick out the owned card's line
    local owned
    for _, line in ipairs(support.export_lines(export)) do
        if line:find(ID_A, 1, true) == 8 then
            owned = line
        end
    end

    -- Refuse every move, and show the owned card once the grab lands
    local refusal = { path = "*/move", status = 409, body = '{"message":"no room"}' }
    override(root, {
        steps = {
            {
                prepend = { refusal },
                advance = function(route)
                    return route.path == "*/owner"
                end,
            },
            {
                prepend = {
                    refusal,
                    { method = "GET", path = "/api/tasks/" .. ID_A, body = owned },
                },
            },
        },
    })
end

testing.test("epic prints Pomb's already an epic refusal", function()
    -- Make Pomb refuse the epic label
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/label_fail", "1"))
    override(root, {
        {
            method = "PATCH",
            path = "*/api/tasks/" .. ID_A,
            status = 400,
            body = '{"message":"the card is already an epic"}',
        },
    })

    -- Make the card an epic and check Pomb's refusal is printed
    local out, code = dev(root, home, { "board", "epic", "11111111-a" })
    testing.eq(code, 1, out)
    testing.ok(out:find("the card is already an epic", 1, true), out)
end)

testing.test("a move into progress that Pomb refuses releases the claim it just took", function()
    -- Make Pomb refuse the move after the grab
    local root, home = sandbox({ export = PLANNED_EXPORT })
    grab_then_refuse(root, "r/one")

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 1)
    testing.ok(out:find("no room", 1, true), out)

    -- Check the grab and the move carried the fence
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true), calls)
    local moved = block_with(calls, "/move")
    testing.ok(moved:find("If-Owner-Fence: 7", 1, true), moved)

    -- Check the claim was released and the state file is gone
    local released = block_with(calls, "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), calls)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("a move into progress of a card claimed elsewhere takes no claim", function()
    -- Seed a card held by another owner and refuse every move
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "dev@box:42",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })
    refusing_moves(root)

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 1)
    testing.ok(out:find("no room", 1, true), out)

    -- Check no claim was taken
    local calls = requests(root)
    testing.eq(calls:find("/owner", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("move into progress grabs the owner and leaving it ends the lease", function()
    -- Move the card into progress
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 0, out)

    -- Check the owner was grabbed under the agent name and the loop renews
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true), calls)
    local grabbed = block_with(calls, "/owner body=")
    testing.ok(grabbed:find('"name":"r/one"', 1, true), grabbed)
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Move the card out of progress
    local pid = loop_pid(home)
    assert(fs.write(root .. "/export.json", WORKING_EXPORT))
    out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW }, {
        agent = "r/one",
    })
    testing.eq(code, 0, out)

    -- Check the lease ended and the loop stopped
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
end)

testing.test("a release with no claim file sends the owner fence pomb reports", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })
    assert(fs.write(root .. "/owner_name", "r/old"))

    -- Take the card from that owner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "r/old" },
        { agent = "r/one" }
    )
    testing.ok(code == 0, out)

    -- Check the release carried the fence Pomb reports
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "r/one" })
end)

testing.test("a release of an owner with no claim sends the owner fence", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })

    -- Report that owner with fence 9
    local task = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"agent","name":"r/old"},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":9}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", task))

    -- Take the card from that owner
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "r/old" },
        { agent = "r/one" }
    )
    testing.ok(code == 0, out)

    -- Check the release carried the reported fence
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released:find("If-Owner-Fence: 9", 1, true), released)

    -- Restore the card and release the claim
    assert(fs.write(root .. "/task.json", TASK))
    dev(root, home, { "board", "release", "11111111-a" }, { agent = "r/one" })
end)

testing.test("take --from refuses when the holder changed before the release", function()
    -- Seed a card whose holder changes before the release
    local cards = sample()
    cards[1].claimant = "r/old"
    local backend = fake(cards)
    local released = {}
    function backend:release(id, _, expected)
        released[#released + 1] = { id, expected }
        local held = "r/third"
        if expected and expected ~= held then
            return nil,
                "Card " .. id .. " is held by " .. held .. " now, not by " .. expected .. "."
        end
        cards[1].claimant = nil
        return true
    end

    -- Take the card from the old holder
    local result =
        cmd_board.run("take", { "11111111-a", "--from", "r/old", "--as", "r/one" }, backend)

    -- Check the take was refused and left the holder alone
    testing.eq(result.code, 1, result.message)
    testing.ok(result.message:find("is held by r/third now, not by r/old", 1, true), result.message)
    testing.eq(released, { { ID_A, "r/old" } })
    testing.eq(cards[1].claimant, "r/old")
    for _, call in ipairs(backend.calls) do
        testing.ok(
            call[1] ~= "claim" and call[1] ~= "note",
            "the refused take went on: " .. call[1]
        )
    end
end)

testing.test("pomb release sends no owner release when the holder changed", function()
    -- Fake a backend whose card is held by a third owner
    local backend = assert(pomb.new({
        url = "https://pomb.example",
        token = "pass:secrets/worker/token/pomb",
        name = "dotfiles",
    }))
    local sent = {}
    function backend:__request(method, path)
        sent[#sent + 1] = method .. " " .. path
        return {
            owner = {
                holder = { kind = "agent", name = "r/third" },
                lease_expires_at = "2999-01-01T00:00:00Z",
                live = true,
                fence = 9,
            },
        }
    end

    -- Release as the old holder and check only the lookup was sent
    local ok, message = backend:release(ID_A, 9, "r/old")
    testing.eq(ok, nil)
    testing.ok(message:find("is held by r/third now, not by r/old", 1, true), message)
    testing.eq(sent, { "GET /api/tasks/" .. ID_A })

    -- Release as the real holder and check the release was sent
    testing.eq({ backend:release(ID_A, 9, "r/third") }, { true })
    testing.eq(sent[#sent], "POST /api/tasks/" .. ID_A .. "/owner/release")
end)

testing.test("take --from prints the sentence for a card a person holds", function()
    -- Seed a card held by another owner
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
        holder = "r/old",
        lease_expires_at = LIVE_LEASE,
    })
    local root, home = sandbox({ export = export })

    -- Report a person as the holder
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Take the card from the person
    local out, code = dev(
        root,
        home,
        { "board", "take", "11111111-a", "--from", "member 7" },
        { agent = "r/one" }
    )
    assert(fs.write(root .. "/task.json", TASK))

    -- Check the refusal names the member
    testing.eq(code, 1, out)
    testing.ok(
        out:find("The card is held by member 7. Only that member can release it in Pomb.", 1, true),
        out
    )
end)

testing.test("a refused move into progress frees the owner", function()
    -- Make Pomb refuse the move after the grab
    local root, home = sandbox({ export = PLANNED_EXPORT })
    grab_then_refuse(root, "r/one")

    -- Move the card into progress
    local out, code = dev(
        root,
        home,
        { "board", "move", "11111111-a", support.Column.PROGRESS },
        { agent = "r/one" }
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("no room", 1, true), out)

    -- Check the grab, the refused move and the release came in order
    local calls = requests(root)
    local grab = calls:find("/api/tasks/" .. ID_A .. "/owner body=", 1, true)
    local refused = calls:find("/api/tasks/" .. ID_A .. "/move", 1, true)
    local freed = calls:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true)
    testing.ok(grab and refused and freed and grab < refused and refused < freed, calls)
    local released = block_with(calls, "/owner/release")
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.eq(fs.exists(state_file(home)), false)

    -- Check the loop stopped renewing
    local stopped = heartbeats(root)
    dev_os.run({ "sleep", "0.6" })
    testing.eq(heartbeats(root), stopped)
end)

testing.test("ask ends the owner lease and a plain move to blocked keeps it", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/freeze", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    local pid = loop_pid(home)

    -- Ask the question
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
            "--why",
            "Only he can choose",
        })
    )
    testing.eq(code, 0, out)
    testing.eq(out, "asked 11111111\n")

    -- Check the lease ended after the question and the loop stopped
    local calls = requests(root)
    local asked = calls:find('"kind":"question"', 1, true)
    local freed = calls:find("/owner/release", 1, true)
    testing.ok(asked and freed and asked < freed, calls)
    local released = block_with(calls, "/owner/release")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))

    -- Claim a second card and wait for the loop to renew
    local kept_root, kept_home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(kept_root .. "/freeze", ""))
    dev(kept_root, kept_home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(kept_root) >= 1
    end))
    local before = heartbeats(kept_root)

    -- Move it to Blocked and check the claim was kept
    out, code = dev(kept_root, kept_home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    testing.eq(code, 0, out)
    testing.eq(read(kept_root, "calls"):find("/owner/release", 1, true), nil)
    testing.eq(fs.exists(state_file(kept_home)), true)
    testing.ok(wait_until(function()
        return heartbeats(kept_root) > before
    end))
    dev(kept_root, kept_home, { "board", "release", "11111111-a" })
end)

testing.test("ask keeps the owner lease when Pomb refuses the question", function()
    -- Claim the card and make Pomb refuse the question
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    assert(fs.write(root .. "/ask_refusal", '{"message":"question.why is required"}'))

    -- Ask the question
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "1",
        })
    )
    testing.eq(code, 1, out)
    testing.ok(out:find("question.why is required", 1, true), out)

    -- Check the lease was kept
    local calls = requests(root)
    testing.ok(calls:find('"kind":"question"', 1, true), calls)
    testing.eq(calls:find("/owner/release", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a move out of blocked ends the owner lease", function()
    -- Claim the card and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/freeze", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 1
    end))
    local pid = loop_pid(home)

    -- Move the card to Blocked and check the lease was kept
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    testing.eq(code, 0, out)
    testing.eq(requests(root):find("/owner/release", 1, true), nil)
    testing.eq(fs.exists(state_file(home)), true)
    local before = heartbeats(root)
    testing.ok(wait_until(function()
        return heartbeats(root) > before
    end))
    testing.eq(
        fs.exists(state_file(home)),
        true,
        "the keepalive loop lapsed before the second move"
    )

    -- Move the card out of Blocked
    out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BACKLOG })
    testing.eq(code, 0, out)

    -- Check the lease ended and the loop stopped
    local released = block_with(requests(root), "/owner/release")
    testing.ok(released, "no owner release in calls")
    testing.ok(released:find("/api/tasks/" .. ID_A .. "/owner/release", 1, true), released)
    testing.ok(released:find("If-Owner-Fence: 7", 1, true), released)
    testing.eq(fs.exists(state_file(home)), false)
    testing.ok(loop_gone(pid))
    local after = settle(root)
    testing.eq(heartbeats(root), after)
end)

testing.test("take of a card a live owner holds names the owner and the lease end", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.BLOCKED })
    testing.eq(out, "moved 11111111 to Blocked\n")
    testing.eq(code, 0)
    assert(fs.write(root .. "/hb_status", "409"))
    assert(fs.write(root .. "/owner_held", ""))
    out, code = dev(root, home, { "board", "take", "11111111-a" })
    testing.eq(code, 1, out)
    testing.ok(out:find("owned by dotfiles/other", 1, true), out)
    testing.ok(out:find("until 2999-01-01T00:00:00Z", 1, true), out)
end)

testing.test("move to ready takes an epic like any card", function()
    -- Seed a planned epic
    local export = export_with_first_card({
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
        fields = READY_FIELDS,
    })
    local root, home = sandbox({
        export = export,
        task = EPIC_TASK:format(3),
    })

    -- Move the epic to Ready and check the move was sent
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.READY })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find("/move", 1, true), requests(root))
end)

testing.test(
    "a queued change that hits the needs:human refusal is dropped with its reason",
    function()
        -- Seed a needs:human card and a queued move of it
        local export = EXPORT:gsub('"labels":%["docs"%]', '"labels":["needs:human"]', 1)
        local root, home = sandbox({ export = export })
        local queue = queue_file(home)
        assert(fs.mkdir(home .. "/state/dev/boards", { parents = true }))
        assert(
            fs.write(
                queue,
                '[{"sub":"move","args":["11111111-a","review"],"at":"2026-10-30T00:00:00Z"}]\n'
            )
        )

        -- List the board and check the queued change was dropped with its reason
        local out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 0, out)
        testing.ok(
            out:find("dropped move 11111111-a: 11111111 is labelled needs:human", 1, true),
            out
        )
        testing.eq(fs.exists(queue), false)
        testing.eq(requests(root):find("/move", 1, true), nil)
    end
)

testing.test("a release the server refuses after a move warns and the move succeeds", function()
    -- Claim the card and make the server refuse the release
    local root, home = sandbox({ export = PLANNED_DONE_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    curl_with(root, "*/owner/release) body=; status=503 ;;")

    -- Move the card to Done
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.DONE })

    -- Check the move succeeded with a warning and dropped the state
    testing.eq(code, 0)
    testing.ok(out:find("moved 11111111 to Done", 1, true), out)
    testing.ok(out:find("the claim was not released", 1, true), out)
    testing.eq(fs.exists(state_file(home)), false)
end)

testing.test("a release refused for a card a person holds is written from its reason", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_DONE_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Report a person as the holder
    local person = (
        TASK:gsub(
            '"labels":%["docs"%]',
            '"labels":["docs"],"owner":{"holder":{"kind":"human","id":7},'
                .. '"lease_expires_at":"2999-01-01T00:00:00Z","live":true,"fence":7}',
            1
        )
    )
    assert(fs.write(root .. "/task.json", person))

    -- Move the card to Done and check the warning gives the reason
    local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.DONE })
    testing.eq(code, 0, out)
    testing.ok(
        out:find(
            "Moved, but the claim was not released. The card is held by member 7. "
                .. "Only that member can release it in Pomb.",
            1,
            true
        ),
        out
    )
end)

testing.test("move into progress keeps the loop and the state", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Move the card into progress and check the state was kept
    dev(root, home, { "board", "move", "11111111-a", support.Column.PROGRESS })
    testing.eq(fs.exists(state_file(home)), true)

    -- Check the loop keeps renewing
    local seen = heartbeats(root)
    testing.ok(wait_until(function()
        return heartbeats(root) > seen
    end))
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("the loop ends by itself after twice the card's size", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return not fs.exists(state_file(home))
    end))
    testing.eq(settle(root), 10)
end)

testing.test("a renewal the server refuses ends the loop", function()
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/hb_status", "409"))
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return not fs.exists(state_file(home))
    end))
    testing.eq(settle(root), 1)
end)

testing.test("a renewal that cannot reach the server keeps trying", function()
    -- Make every renewal fail with a server error
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/hb_status", "503"))

    -- Claim the card and wait for several renewals
    dev(root, home, { "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 3
    end))

    -- Check the loop is still alive
    testing.eq(fs.exists(state_file(home)), true)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("a second take renews with the stored fence", function()
    -- Take the same card twice
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Check the renewal carried the stored fence
    testing.ok(
        block_with(requests(root), "/api/tasks/" .. ID_A .. "/owner/renew")
            and block_with(requests(root), "/api/tasks/" .. ID_A .. "/owner/renew"):find(
                "If-Owner-Fence: 7",
                1,
                true
            ),
        requests(root)
    )

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("take and release want exactly one card", function()
    local root, home = sandbox()
    for _, sub in ipairs({ "take", "release" }) do
        local _, code = dev(root, home, { "board", sub })
        testing.eq(code, 2)
        _, code = dev(root, home, { "board", sub, "11111111-a", "extra" })
        testing.eq(code, 2)
    end
end)

testing.test("the token never reaches argv, the environment, the state or the output", function()
    -- Claim the card verbosely and wait for the loop to renew
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local out = dev(root, home, { "-vv", "board", "take", "11111111-a" })
    testing.ok(wait_until(function()
        return heartbeats(root) >= 2
    end))

    -- Capture the process list, then release the claim verbosely
    local ps = dev_os.capture({ "ps", "-ax", "-o", "command=" })
    out = out .. dev(root, home, { "-vv", "board", "release", "11111111-a" })

    -- Check the token shows up nowhere
    testing.eq(out:find(TOKEN, 1, true), nil)
    testing.eq(ps:find(TOKEN, 1, true), nil)
    testing.eq(read(home, "state/dev/board/" .. ID_A):find(TOKEN, 1, true), nil)
end)

testing.test("a lapsed owner lease counts as unowned in ls", function()
    -- Seed one card with a live lease and one with a lapsed lease
    local root, home = sandbox()
    assert(fs.write(root .. "/export.json", '{"tasks":[' .. support.pomb_export_task({
        id = ID_A,
        name = "First",
        column_id = READY_COLUMN,
        color_id = false,
        holder = "dev@box:42",
        lease_expires_at = LIVE_LEASE,
    }) .. "," .. support.pomb_export_task({
        id = ID_B,
        name = "Second",
        column_id = READY_COLUMN,
        position = 2,
        color_id = false,
        holder = "dev@old:1",
        lease_expires_at = "2001-01-01T00:00:00Z",
    }) .. "]}"))

    -- List the board and check only the live lease names an owner
    local out = dev(root, home, { "board", "ls" })
    testing.eq(
        out,
        table.concat({
            "11111111  Ready  unsized  -  dev@box:42  First",
            "11111111  Ready  unsized  -  -           Second",
            "",
        }, "\n")
    )
end)

testing.test("next skips live owned cards and takes lapsed ones", function()
    -- Build a card owned until a given stamp
    local function owned(until_stamp)
        return (
            TASK:gsub(
                '"labels":%["docs"%]',
                '"labels":["docs"],"owner":{"holder":{"kind":"agent","name":"dev@box:42"},'
                    .. '"lease_expires_at":"'
                    .. until_stamp
                    .. '","live":true,"fence":3}',
                1
            )
        )
    end

    -- Check a live owner hides the card
    local root, home = sandbox({ task = owned("2999-01-01T00:00:00Z") })
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\n")

    -- Check a lapsed owner offers the card
    root, home = sandbox({ task = owned("2001-01-01T00:00:00Z") })
    out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.ok(out:find("^11111111  Ready  1 Pomodoro  docs  First"), out)
end)

testing.test("a lapsed owner lease counts as unowned in lint", function()
    -- Build an in-progress export held until a given lease
    local function in_progress(lease)
        return export_with_first_card({
            column_id = PROGRESS_COLUMN,
            holder = "dev@box:42",
            lease_expires_at = lease,
        })
    end
    local live = LIVE_LEASE
    local dead = "2001-01-01T00:00:00Z"

    -- Check a live lease raises no unclaimed warning
    local root, home = sandbox({ export = in_progress(live) })
    local out = dev(root, home, { "board", "lint" })
    testing.eq(out:find("in progress with no claimant", 1, true), nil, out)

    -- Check a lapsed lease raises the unclaimed warning
    root, home = sandbox({ export = in_progress(dead) })
    out = dev(root, home, { "board", "lint" })
    testing.ok(out:find("in progress with no claimant", 1, true), out)
end)

do
    local function claimants_at(root, home, now)
        -- Build a script that reads the claimant at a fixed clock
        local script = string.format(
            "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
                .. "require('@dev/board/store').now = function() return %d end; "
                .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
                .. "local held = 'nobody'; "
                .. "for _, card in ipairs(assert(b:cards())) do held = card.claimant or held end; "
                .. "print(json.encode({claimant = held}))",
            now
        )

        -- Run the script
        local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
            env = {
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
        testing.eq(code, 0, out)

        -- Return the claimant it printed
        return assert(json.decode(out), out).claimant
    end

    testing.test("a pomb claim holds until store.now passes its lease", function()
        -- Seed an in-progress card with a lease
        local root, home = sandbox({
            export = export_with_first_card({
                column_id = PROGRESS_COLUMN,
                holder = "dev@box:42",
                lease_expires_at = "2026-01-01T00:00:00Z",
            }),
        })
        local lease = assert(box.parse_time("2026-01-01T00:00:00Z"))

        -- Check the claim holds before the lease ends and lapses after
        testing.eq(claimants_at(root, home, lease - 3600), "dev@box:42")
        testing.eq(claimants_at(root, home, lease + 3600), "nobody")
    end)

    local function card_read(root, home, id)
        -- Build a script that reads one card
        local script = string.format(
            "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
                .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
                .. "local card, message = b:card(%q); "
                .. "print(json.encode({name = card and card.name, done = card and card.done, "
                .. "claimant = card and card.claimant, found = card ~= nil, message = message}))",
            id
        )

        -- Run the script
        local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
            env = {
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
        testing.eq(code, 0, out)

        -- Return what it printed
        return assert(json.decode(out), out)
    end

    testing.test(
        "the pomb card read returns the name, done flag and claimant of one task",
        function()
            -- Seed a done task held by an owner
            local pattern = READY_COLUMN:gsub("%p", "%%%0")
            local done = TASK:gsub(pattern, support.column_id(support.Column.DONE), 1)
            local root, home = sandbox({ export = '{"tasks":[]}', task = done })
            assert(fs.write(root .. "/owner_name", "dev@box:42"))

            -- Read the card and check its fields
            local card = card_read(root, home, ID_A)
            testing.eq(card.name, "First")
            testing.eq(card.done, true)
            testing.eq(card.claimant, "dev@box:42")

            -- Check the read used the task detail, not the export
            local calls = requests(root)
            testing.ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
            testing.eq(calls:find("export-data", 1, true), nil)
        end
    )

    testing.test("the pomb card read of a missing task returns nil and names the task", function()
        -- Make the task missing
        local root, home = sandbox({ export = '{"tasks":[]}' })
        assert(fs.write(root .. "/far.json", '{"message":"task ' .. ID_D .. ' not found"}'))
        assert(fs.write(root .. "/far_gone", ""))

        -- Read the card and check the message names the task
        local card = card_read(root, home, ID_D)
        testing.eq(card.found, false)
        testing.ok(card.message:find("404", 1, true), card.message)
        testing.ok(card.message:find(ID_D, 1, true), card.message)

        -- Check the read made no export request
        testing.eq(requests(root):find("export-data", 1, true), nil)
    end)
end

testing.test("a prefix skips the list and writes with the full id", function()
    -- Add a note by prefix
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "note", "11111111-a", "hello" })
    testing.eq(code, 0, out)

    -- Check the list was skipped and the write used the full id
    local calls = requests(root)
    testing.eq(calls:find("export-data", 1, true), nil)
    testing.eq(calls:find("/tasks?limit=1000", 1, true), nil)
    testing.ok(calls:find("/api/tasks/11111111-a body=", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
end)

testing.test("a prefix 404 falls back to the list and keeps the refusal texts", function()
    -- Add a note by an ambiguous prefix
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "note", "11111111", "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("More than one card starts with 11111111.", 1, true), out)

    -- Add a note by an unknown prefix
    out, code = dev(root, home, { "board", "note", "99999999", "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("No card starts with 99999999.", 1, true), out)

    -- Check the requests fell back to the list and wrote no comment
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/99999999 body=", 1, true), calls)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
    testing.eq(calls:find("/comments", 1, true), nil)
end)

testing.test("a full id skips the list and reads the task detail", function()
    -- Add a note by full id
    local root, home = sandbox({ export = '{"tasks":[]}' })
    local out, code = dev(root, home, { "board", "note", ID_A, "hello" })
    testing.eq(code, 0, out)

    -- Check the list was skipped and the task detail was read
    local calls = requests(root)
    testing.eq(calls:find("export-data", 1, true), nil)
    testing.eq(calls:find("/tasks?limit=1000", 1, true), nil)
    testing.ok(calls:find("/api/tasks/" .. ID_A, 1, true), calls)
end)

testing.test("a full id of a card on another board is refused like an unknown prefix", function()
    -- Seed a card on another board
    local root, home = far_sandbox("far-ready")

    -- Add a note by that card's full id
    local out, code = dev(root, home, { "board", "note", ID_D, "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("No card starts with " .. ID_D, 1, true), out)

    -- Check the lookup fell back to the list and wrote no comment
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_D, 1, true), calls)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
    testing.eq(calls:find("/comments", 1, true), nil)
end)

testing.test("a prefix of a card on another board is refused like an unknown prefix", function()
    -- Seed a card on another board
    local root, home = far_sandbox("far-ready")

    -- Add a note by that card's prefix
    local out, code = dev(root, home, { "board", "note", "dddddddd-d", "hello" })
    testing.eq(code, 1, out)
    testing.ok(out:find("No card starts with dddddddd-d.", 1, true), out)

    -- Check the lookup fell back to the list and wrote no comment
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/dddddddd-d body=", 1, true), calls)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
    testing.eq(calls:find("/comments", 1, true), nil)
end)

testing.test("a short word makes no task request", function()
    -- Add a note by each short word
    local root, home = sandbox()
    for _, word in ipairs({ "1111111", "11111111-z" }) do
        local out, code = dev(root, home, { "board", "note", word, "hello" })
        testing.eq(code, 1, out)
        testing.ok(out:find("A card id needs at least 8 hex characters: " .. word, 1, true), out)
    end

    -- Check no task was requested by those words
    local calls = requests(root)
    testing.eq(calls:find("/api/tasks/1111111", 1, true), nil)
    testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
end)

local function export_fetches(root, home, steps)
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "%s",
        steps
    )
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })
    testing.eq(code, 0, out)
    local _, fetches = requests(root):gsub("export%-data", "")
    return fetches
end

testing.test("one pomb backend reads the export once across cards and dwell", function()
    -- Read cards, dwell and cards again through one backend
    local root, home = sandbox()
    local fetches =
        export_fetches(root, home, "assert(b:cards()); assert(b:dwell()); assert(b:cards())")

    -- Check the export was fetched once
    testing.eq(fetches, 1)
end)

testing.test("a pomb write drops the cached export so the next read fetches it again", function()
    -- Read cards, write a note and read cards again through one backend
    local root, home = sandbox()
    local fetches = export_fetches(
        root,
        home,
        string.format("assert(b:cards()); assert(b:note(%q, 'hello')); assert(b:cards())", ID_A)
    )

    -- Check the export was fetched twice
    testing.eq(fetches, 2)
end)

local function paged_summaries(root)
    local function item(id, name, column)
        return '{"id":"'
            .. id
            .. '","name":"'
            .. name
            .. '","column_id":"'
            .. column
            .. '","swimlane_id":null,"position":1,"labels":["docs"],"claim":null}'
    end
    override(root, {
        {
            path = "*/tasks?limit=1000&cursor=c2",
            body = '{"items":[' .. item(ID_C, "Early", BACKLOG_COLUMN) .. '],"next_cursor":null}',
        },
        {
            path = "*/tasks?limit=1000",
            body = '{"items":[' .. item(ID_A, "First", READY_COLUMN) .. "," .. item(
                ID_B,
                "Second",
                READY_COLUMN
            ) .. '],"next_cursor":"c2"}',
        },
    })
end

testing.test("a summary card list follows the cursor across pages", function()
    -- Serve the summaries over two pages
    local root, home = sandbox()
    paged_summaries(root)

    -- Read the summary cards through one backend
    export_fetches(
        root,
        home,
        "local cards = assert(b:cards({summary = true})); assert(#cards == 3, #cards); "
            .. "assert(cards[1].name == 'Early'); assert(cards[2].column == 'Ready'); "
            .. "assert(cards[2].description == nil)"
    )

    -- Check both pages were requested
    local calls = requests(root)
    testing.ok(calls:find("/tasks?limit=1000 body=", 1, true))
    testing.ok(calls:find("/tasks?limit=1000&cursor=c2", 1, true), calls)
end)

testing.test("summary cards read no export request", function()
    -- Serve the summaries over two pages
    local root, home = sandbox()
    paged_summaries(root)

    -- Read the summary cards through one backend
    local fetches = export_fetches(root, home, "assert(b:cards({summary = true}))")

    -- Check no export was fetched
    testing.eq(fetches, 0)
end)

testing.test("detail cards keep outcomes and the description without the summary flag", function()
    -- Read the detail cards through one backend
    local root, home = sandbox({ export = PLANNED_EXPORT })
    local fetches = export_fetches(
        root,
        home,
        "local cards = assert(b:cards()); local found; "
            .. "for _, card in ipairs(cards) do if card.id == '"
            .. ID_A
            .. "' then found = card end end; "
            .. "assert(#found.outcomes == 3); assert(found.description:find('## Problem', 1, true))"
    )

    -- Check the export was fetched once
    testing.eq(fetches, 1)
end)

testing.test("a pomb export read after a pause with no write fetches it again", function()
    -- Read cards, let the clock pass and read cards again through one backend
    local root, home = sandbox()
    local fetches = export_fetches(
        root,
        home,
        "assert(b:cards()); local now = os.time; os.time = function() return now() + 30 end; assert(b:cards())"
    )

    -- Check the export was fetched twice
    testing.eq(fetches, 2)
end)

testing.test("ls adds no holder column while nobody holds a claim", function()
    -- List cards nobody holds and check there is no holder column
    local cards = sample()
    local result = cmd_board.run("ls", {}, fake(cards))
    testing.eq(result.output:find("dev@", 1, true), nil)

    -- Hold one card and check the holder column appears
    cards[1].claimant = "dev@box:1"
    result = cmd_board.run("ls", {}, fake(cards))
    testing.eq(
        result.output,
        table.concat({
            "11111111  Ready    1 Pomodoro  docs  dev@box:1  Write docs",
            "11111111  Backlog  unsized     -     -          Fix lint",
        }, "\n")
    )
end)

testing.test("a release the server refuses keeps the state so it can be retried", function()
    -- Claim the card and make the server refuse the release
    local root, home = sandbox({ export = PLANNED_EXPORT })
    assert(fs.write(root .. "/freeze", ""))
    dev(root, home, { "board", "take", "11111111-a" })
    curl_with(root, "*/owner/release) body=; status=503 ;;")

    -- Release the card and check the refusal kept the state
    local out, code = dev(root, home, { "board", "release", "11111111-a" })
    testing.eq(code, 1, out)
    testing.ok(out:find("Pomb answered 503", 1, true), out)
    testing.eq(fs.exists(state_file(home)), true)

    -- Release again once the server answers
    override(root, nil)
    local again: string
    again, code, errors = dev(root, home, { "board", "release", "11111111-a" }, { split = true })
    testing.eq(code, 0, again .. errors)
end)

testing.test("stale reads column_entered_at from every page of the tasks view", function()
    -- List the stale cards
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "stale" })
    testing.eq(code, 0)

    -- Check the report names the stale and unsized cards
    testing.ok(
        out:find(table.concat({
            "^11111111  Ready  %d+d  1 Pomodoro  First",
            "11111111  Ready  %d+d  unsized     Second",
            "",
            "newest comment is the owner's:",
            ".-",
            "",
            "unsized outside Icebox:",
            "",
        }, "\n")),
        out
    )
    testing.ok(out:find("unsized outside Icebox:.*cccccccc  Backlog +Early.*Could not date"), out)
    testing.ok(out:find("unsized outside Icebox:.*11111111  Ready +Second.*Could not date"), out)
    testing.ok(out:find("Could not date cccccccc%S+ Early%.\n$"), out)

    -- Check both pages were requested
    local calls = requests(root)
    testing.ok(calls:find("/tasks?limit=500 body=", 1, true), calls)
    testing.ok(calls:find("/tasks?limit=500&cursor=c2", 1, true), calls)

    -- Check a bad --days is refused
    out, code = dev(root, home, { "board", "stale", "--days", "x" })
    testing.eq(code, 2)
end)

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
        transform = function(route)
            route.body = ""
            route.status = 200
            return route
        end,
    })
end

testing.test("a permission_denied with no board says the token lacks it everywhere", function()
    -- Answer every route with a permission refusal that names no board
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":null}\n403' ;;
]]
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: Pomb answered 403. This token lacks the tasks.edit permission "
            .. "on every board. Use a token that has it.\n"
    )
end)

testing.test("a permission_denied with a board says the board is not assigned", function()
    -- Answer every route with a permission refusal that names a board
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":"board-9"}\n403' ;;
]]
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: This token has the tasks.edit permission but is not assigned "
            .. "to board board-9. Add the board to the token.\n"
    )
end)

local function refusing(root, who, status_line)
    answering(
        root,
        table.concat({
            "*/api/v1/auth/whoami) printf '" .. who .. "\\n200' ;;",
            "*) printf '" .. status_line .. "' ;;",
            "",
        }, "\n")
    )
end

testing.test("whoami-preset prints the preset line only when whoami holds one", function()
    for _, case in ipairs({
        { who = '{"name":"n","role_name":"implementer","preset":"work"}', line = "preset: work\n" },
        { who = '{"name":"n","role_name":"implementer","preset":null}', line = nil },
        { who = '{"name":"n","role_name":"implementer"}', line = nil },
    }) do
        local root, home = sandbox()
        answering(root, "*/api/v1/auth/whoami) printf '" .. case.who .. "\\n200' ;;\n")
        local out, code = dev(root, home, { "board", "whoami" })
        testing.eq(code, 0, out)
        if case.line then
            testing.ok(out:find("role: implementer\n" .. case.line, 1, true), out)
        else
            testing.eq(out:find("preset", 1, true), nil, out)
        end
    end
end)

testing.test("role-refusal-denied names the refused permission and the role", function()
    -- Refuse a permission for a named role
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer","permissions":[]}',
        '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":null}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: Pomb answered 403. This token (role implementer) lacks the "
            .. "tasks.edit permission on every board. Use a token that has it.\n"
    )
end)

testing.test("role-refusal-denied-board names the role and the board", function()
    -- Refuse a permission on a named board for a named role
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer","permissions":[]}',
        '{"code":"permission_denied","permission":"tasks.edit","message":"m","board_id":"board-9"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board refused: This token (role implementer) has the tasks.edit permission "
            .. "but is not assigned to board board-9. Add the board to the token.\n"
    )
end)

testing.test("role-refusal-exceeds-grant names the refused action and the role", function()
    -- Refuse an action beyond the role's grant
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":"implementer"}',
        '{"code":"exceeds_grant","action":"tasks.bin","message":"m"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: the implementer role cannot tasks.bin.\n")
end)

testing.test("role-refusal-norole keeps the refusal text with no role named", function()
    -- Refuse an action with no role named
    local root, home = sandbox()
    refusing(
        root,
        '{"role_name":null}',
        '{"code":"exceeds_grant","action":"tasks.bin","message":"too much"}\\n403'
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: too much.\n")
end)

testing.test("role-refusal-expired says the role token expired and to mint it again", function()
    -- Answer every route with an expired token
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"token_expired","message":"whatever"}\n401' ;;
]]
    )

    -- List the board and check the refusal text
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board unavailable: The role token expired. Mint it again from its issuer.\n")
end)

testing.test("an insufficient_scope 403 still reports the server's message", function()
    -- Answer every route with an insufficient scope refusal
    local root, home = sandbox()
    answering(
        root,
        [[*) printf '{"code":"insufficient_scope","message":"insufficient token scope: needs admin"}\n403' ;;
]]
    )

    -- List the board and check the server's message is reported
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(out, "Board refused: Pomb answered 403: insufficient token scope: needs admin.\n")
end)

testing.test("a board missing from a token's assigned boards gets its own message", function()
    -- Assign the token to another board only
    local root, home = sandbox()
    answering(
        root,
        table.concat({
            '*/api/v1/auth/whoami) printf \'{"permissions":["tasks.read"],"boards":[{"id":"b1","name":"Other"}]}\\n200\' ;;',
            '*/api/boards) printf \'[{"id":"b1","name":"Other"}]\\n200\' ;;',
            "",
        }, "\n")
    )

    -- List the board and check the message names the assigned board
    local out, code = dev(root, home, { "board", "ls" })
    testing.eq(code, 1)
    testing.eq(
        out,
        "Board unavailable: Pomb lists no board named dotfiles for this token, which is "
            .. "assigned only to Other. If the board exists, add it to the token.\n"
    )
end)

testing.test("a missing board stays plain on a token that sees every board", function()
    for _, who in ipairs({ '{"scope":"work"}', '{"permissions":["tasks.read"],"boards":"all"}' }) do
        local root, home = sandbox()
        answering(
            root,
            table.concat({
                "*/api/v1/auth/whoami) printf '" .. who .. "\\n200' ;;",
                '*/api/boards) printf \'[{"id":"b1","name":"Other"}]\\n200\' ;;',
                "",
            }, "\n")
        )
        local out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 1)
        testing.eq(out, "Board unavailable: Pomb has no board named dotfiles.\n")
    end
end)

testing.test(
    "add --checks on a Pomb board without the checks field is refused before any write",
    function()
        -- Seed a board without the checks field
        local root, home = sandbox({ fields = "[]" })

        -- Add a card with --checks
        local out, code = dev(root, home, {
            "board",
            "add",
            "New",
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
            "--checks",
            "dev test",
        })

        -- Check the add was refused before any write
        testing.eq(code, 2)
        testing.ok(out:find("no checks field", 1, true), out)
        testing.eq(requests(root):find("POST /", 1, true), nil)
    end
)

testing.test(
    "prose_warnings names each hex id, hash and path outside the Change section",
    function()
        testing.eq(board.prose_warnings("fixed in 2af0e003 and 0ef0e008."), {
            "Card prose holds a hex id or hash: 2af0e003.",
            "Card prose holds a hex id or hash: 0ef0e008.",
        })
        testing.eq(
            board.prose_warnings("see `dotfiles/bin/dev.lua`, ~/notes and ./run, /etc/hosts"),
            {
                "Card prose holds a path: dotfiles/bin/dev.lua.",
                "Card prose holds a path: ~/notes.",
                "Card prose holds a path: ./run.",
                "Card prose holds a path: /etc/hosts.",
            }
        )
        testing.eq(
            board.prose_warnings(table.concat({
                "## Problem",
                "see a/b.lua",
                "",
                "## Change",
                "- a/b.lua 2af0e003",
                "",
            }, "\n")),
            {
                "Card prose holds a path: a/b.lua.",
            }
        )
        testing.eq(
            board.prose_warnings(table.concat({
                "## Done when",
                "- [ ] x",
                "## Change",
                "src/a.lua",
                "## Out of scope",
                "src/a.lua",
            }, "\n")),
            {
                "Card prose holds a path: src/a.lua.",
            }
        )
    end
)

testing.test("prose_warnings leaves a land line alone", function()
    testing.eq(board.prose_warnings("Landed commit 2af0e003 on trunk."), {})
    testing.eq(board.prose_warnings("landed 2af0e003 on dotfiles/main"), {})
    testing.eq(
        board.prose_warnings(table.concat({
            "see 2af0e003",
            "Landed commit 0ef0e008 on trunk.",
            "fixed 3bf0e019",
        }, "\n")),
        {
            "Card prose holds a hex id or hash: 2af0e003.",
            "Card prose holds a hex id or hash: 3bf0e019.",
        }
    )
end)

testing.test("prose_warnings leaves a lone slash command alone", function()
    testing.eq(board.prose_warnings("type /exit or /quit to leave"), {})
    testing.eq(board.prose_warnings("see /etc/hosts, ~/x and /a.lua"), {
        "Card prose holds a path: /etc/hosts.",
        "Card prose holds a path: ~/x.",
        "Card prose holds a path: /a.lua.",
    })
end)

testing.test("prose_warnings leaves clean prose, plain words, numbers and URLs alone", function()
    testing.eq(
        board.prose_warnings("a decade of facade 1234567 and 20261028, and/or I/O, v1.2"),
        {}
    )
    testing.eq(board.prose_warnings("https://example.com/a/b.html deadbeef12 is read"), {
        "Card prose holds a hex id or hash: deadbeef12.",
    })
    testing.eq(board.prose_warnings(nil), {})
    testing.eq(board.prose_warnings(""), {})
end)

testing.test("note and note --edit with a commit id print no warning", function()
    -- Add a note that names a commit id
    local backend = with_comments()
    local result = cmd_board.run(
        "note",
        { "cccccccc", "checked", "at", "commit", "2af0e003", "with", "a", "green", "run" },
        backend
    )
    testing.eq(result.output, "noted cccccccc")
    testing.eq(result.warnings, nil)

    -- Edit that note to name another commit id
    result = cmd_board.run("note", {
        "cccccccc",
        "--edit",
        "bbbbbbbb",
        "checked",
        "at",
        "commit",
        "0ef0e008",
        "with",
        "a",
        "green",
        "run",
    }, backend)
    testing.eq(result.output, "edited cccccccc bbbbbbbb")
    testing.eq(result.warnings, nil)
end)

testing.test("add with a hex id in its Problem still warns", function()
    -- Add a card whose Problem holds a hex id
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--description",
        table.concat({
            "## Problem",
            "broke at 2af0e003",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)

    -- Check the warning was reported and the write went through
    testing.eq(
        result.warnings,
        { "Card prose holds a hex id or hash: 2af0e003. The write still went through." }
    )
end)

testing.test("add and edit report prose warnings and still write", function()
    -- Add a card whose Problem holds a path
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "X",
        "--description",
        table.concat({
            "## Problem",
            "in src/a.lua",
            "",
            "## Change",
            "- x",
            "",
            "## Out of scope",
            "none",
            "",
        }, "\n"),
        "--size",
        "1",
        "--done-when",
        "a",
    }, backend)
    testing.eq(
        result.warnings,
        { "Card prose holds a path: src/a.lua. The write still went through." }
    )

    -- Add a clean card and check it warns of nothing
    result = cmd_board.run(
        "add",
        { "X", "--description", V2, "--size", "1", "--done-when", "a" },
        backend
    )
    testing.eq(result.warnings, {})

    -- Edit a card whose Problem holds a path outside Change
    result = cmd_board.run("edit", {
        "cccccccc",
        table.concat({
            "## Change",
            "- a/b.lua",
            "## Problem",
            "x/y.sh",
            "## Out of scope",
            "n",
        }, "\n"),
    }, backend)
    testing.eq(
        result.warnings,
        { "Card prose holds a path: x/y.sh. The write still went through." }
    )
end)

testing.test("split_checklist takes the Done when items and leaves the rest", function()
    -- Split a description with a Done when section
    local items, rest = board.split_checklist(table.concat({
        "## Problem",
        "P",
        "",
        "",
        "## Done when",
        "* [X] one",
        "  - [ ] two",
        "",
        "## Out of scope",
        "N",
        "",
    }, "\n"))
    testing.eq(items, { { name = "one", done = true }, { name = "two", done = false } })
    testing.eq(
        rest,
        table.concat({
            "## Problem",
            "P",
            "",
            "",
            "## Out of scope",
            "N",
        }, "\n")
    )

    -- Split a description that holds only a Done when section
    items, rest = board.split_checklist(table.concat({ "## Done when", "- [ ] only", "" }, "\n"))
    testing.eq(#items, 1)
    testing.eq(rest, "")

    -- Check a checklist outside the Done when heading is left alone
    testing.eq(
        board.split_checklist(
            table.concat({ "## Problem", "- [ ] not under the heading", "" }, "\n")
        ),
        nil
    )
end)

local WAIT = {}

local function waiting(root, home, call, status)
    -- Stub the wait route and build the script
    override(
        root,
        { { path = "*/events/wait*", body = WAIT[root], status = tonumber(status) or 200 } }
    )
    local script = string.format(
        "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
            .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
            .. "local got, message, oldest, refused = b:wait(%s); "
            .. "print(json.encode({got = got, message = message, oldest = oldest, refused = refused}))",
        call
    )

    -- Run the script against the stubbed server
    local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
            HOME = home,
            ROOT = root,
            WAIT_STATUS = status,
            DEV_PASS_LOCK = root .. "/pass.lock",
        },
        stderr = "stdout",
    })
    testing.eq(code, 0, out)

    -- Decode the printed outcome
    return assert(require("@dev/json").decode(out), out)
end

local function wait_route(root, reply)
    WAIT[root] = reply
end

testing.test("a pomb wait drops the cached export so the next read fetches it again", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"9","events":[]}')

    -- Read the cards on either side of a wait
    local fetches = export_fetches(
        root,
        home,
        "assert(b:cards()); assert(b:wait('7', nil, 1)); assert(b:cards())"
    )

    -- Expect the second read to fetch the export again
    testing.eq(fetches, 2)
end)

testing.test("wait returns the events oldest first with column names and the cursor", function()
    -- Serve two events newest last
    local root, home = sandbox()
    wait_route(
        root,
        '{"cursor":"9","events":['
            .. '{"cursor":"8","kind":"task_added","task_id":"t1","column_id":"col-ready","at":"x","actor_kind":"user","extra":1},'
            .. '{"cursor":"9","kind":"task_moved","task_id":"t2","column_id":"col-progress","from_column_id":"col-blocked","at":"2026-11-08T10:00:00Z","token_name":null}]}'
    )

    -- Wait on both kinds from a known cursor
    local result = waiting(root, home, "'7', {'task_added', 'task_moved'}, 20")

    -- Expect the events decoded with column names and the cursor
    testing.eq(result.got, {
        cursor = "9",
        events = {
            {
                kind = "task_added",
                task_id = "t1",
                column = support.COLUMN_NAME.READY,
                actor = "human",
            },
            {
                kind = "task_moved",
                task_id = "t2",
                column = support.COLUMN_NAME.PROGRESS,
                from_column = support.COLUMN_NAME.BLOCKED,
                at = assert(box.parse_time("2026-11-08T10:00:00Z")),
            },
        },
    })

    -- Expect the request to carry the timeout, cursor and kinds
    local calls = requests(root)
    testing.ok(
        calls:find("/events/wait?timeout=20&after=7&kinds=task_added,task_moved", 1, true),
        calls
    )
end)

testing.test("wait returns an empty list and the cursor to send again", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"7","events":[]}')

    -- Expect an empty list with the cursor to send again
    testing.eq(waiting(root, home, "'7'").got, { cursor = "7", events = {} })

    -- Expect the default timeout on the request
    local calls = requests(root)
    testing.ok(calls:find("/events/wait?timeout=50&after=7 body=", 1, true), calls)
end)

testing.test("wait with no cursor sends none", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"3","events":[]}')

    -- Expect the cursor the server returns
    testing.eq(waiting(root, home, "nil, nil, 0").got.cursor, "3")

    -- Expect no cursor on the request
    local calls = requests(root)
    testing.ok(calls:find("/events/wait?timeout=0 body=", 1, true), calls)
end)

testing.test("wait returns the oldest cursor of a 410", function()
    -- Serve an expired-cursor refusal
    local root, home = sandbox()
    wait_route(root, '{"code":"cursor_expired","message":"too old","oldest_cursor":"41"}')

    -- Wait from a cursor the server has trimmed
    local result = waiting(root, home, "'1'", "410")

    -- Expect no events, the oldest cursor and the refusal text
    testing.eq(result.got, nil)
    testing.eq(result.oldest, "41")
    testing.ok(result.message:find("Pomb answered 410: too old", 1, true), result.message)
end)

testing.test("wait sends the cursor and the timeout as query parameters", function()
    -- Serve a wait reply that carries no events
    local root, home = sandbox()
    wait_route(root, '{"cursor":"7","events":[]}')

    -- Wait with a cursor and a timeout
    waiting(root, home, "'7', nil, 50")

    -- Expect the wait route to be called
    local calls = requests(root)
    testing.ok(calls:find("/events/wait", 1, true), calls)
end)

testing.test("wait surfaces too_many_waits as a 429 and keeps no cursor", function()
    -- Serve a too-many-waits refusal
    local root, home = sandbox()
    wait_route(root, '{"code":"too_many_waits","message":"end one"}')

    -- Wait and get the 429
    local result = waiting(root, home, "'7'", "429")

    -- Expect the refusal flagged with no events and no cursor
    testing.eq(result.got, nil)
    testing.eq(result.oldest, nil)
    testing.ok(result.message:find("Pomb answered 429: end one", 1, true), result.message)
    testing.eq(result.refused, true)
end)

testing.test(
    "wait does not flag a 429 with another code or another status as too many waits",
    function()
        -- Refuse with a 429 that carries another code
        local root, home = sandbox()
        wait_route(root, '{"code":"rate_limited","message":"slow down"}')
        local result = waiting(root, home, "'7'", "429")
        testing.eq(result.refused, nil)

        -- Refuse with the too-many-waits code under another status
        wait_route(root, '{"code":"too_many_waits","message":"end one"}')
        result = waiting(root, home, "'7'", "503")
        testing.eq(result.refused, nil)
    end
)

do
    local function rate_limited(limited, hint, body)
        -- Queue the rate limit refusals ahead of one good reply
        local root, home = sandbox()
        local steps = {}
        for _ = 1, limited do
            steps[#steps + 1] = {
                prepend = {
                    {
                        path = "*",
                        status = 429,
                        headers = { "retry-after: " .. hint },
                        body = body or '{"code":"rate_limited","message":"slow down"}',
                        advance = true,
                    },
                },
            }
        end
        steps[#steps + 1] = { prepend = { { path = "*", body = '{"name":"x"}' } } }
        override(root, { steps = steps })

        -- Build a script that records each nap and prints the outcome
        local script = string.format(
            "local dev_os = require('@dev/os'); local naps = {}; "
                .. "dev_os.nap = function(seconds) naps[#naps + 1] = seconds end; "
                .. "local pomb = require('@dev/board/pomb'); local json = require('@dev/json'); "
                .. "local b = assert(pomb.new({url = 'https://pomb.example', token = 'pass:secrets/worker/token/pomb', name = 'dotfiles'})); "
                .. "local got, message = b:whoami(); "
                .. "print(json.encode({name = got and got.name, message = message, naps = naps}))"
        )

        -- Run the script against the stubbed server
        local out, code = dev_os.capture(support.eval(pomb_script(root, script)), {
            env = {
                PATH = root .. "/bin:" .. dev_os.getenv("PATH"),
                HOME = home,
                ROOT = root,
                DEV_PASS_LOCK = root .. "/pass.lock",
            },
            stderr = "stdout",
        })
        testing.eq(code, 0, out)

        -- Decode the outcome and count the requests made
        local result = assert(require("@dev/json").decode(out), out)
        result.calls = request_count(requests(root))
        return result
    end

    testing.test("a 429 followed by success completes the call after the hinted wait", function()
        local result = rate_limited(1, "2")
        testing.eq(result.name, "x")
        testing.eq(result.naps, { 2 })
        testing.eq(result.calls, 2)
    end)

    testing.test("a 429 past the retry cap fails with the rate limit message", function()
        local result = rate_limited(9, "1")
        testing.eq(result.name, nil)
        testing.eq(result.message, "Board refused: Pomb answered 429: slow down.")
        testing.eq(result.naps, { 1, 1, 1 })
        testing.eq(result.calls, 4)
    end)

    testing.test(
        "a 429 wait follows the Retry-After hint, then the body hint, then one second",
        function()
            testing.eq(rate_limited(1, "3").naps, { 3 })
            testing.eq(rate_limited(1, "", '{"code":"rate_limited","retry_after":2}').naps, { 2 })
            testing.eq(rate_limited(1, "").naps, { 1 })
        end
    )

    testing.test("a 429 wait is capped for each try and in total", function()
        local result = rate_limited(9, "99")
        testing.eq(result.naps, { 5, 5 })
        testing.eq(result.calls, 3)
    end)

    testing.test("a 429 for too many waits is never retried", function()
        local result = rate_limited(9, "1", '{"code":"too_many_waits","message":"end one"}')
        testing.eq(result.naps, {})
        testing.eq(result.calls, 1)
    end)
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
    local result = cmd_board.wait(backend, wait_flags(args), {
        stem = path,
        nap = function(seconds)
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
        notice = function(line)
            seen.notices[#seen.notices + 1] = line
        end,
    })
    return result, seen, path
end

local function got(cursor, ...)
    return { got = { cursor = cursor, events = { ... } } }
end

testing.test(
    "wait --for ready prints the card added to or moved into Ready and ignores the rest",
    function()
        local result, seen, path = waited({
            got("1"),
            got(
                "2",
                { kind = "task_moved", task_id = ID_A, column = support.COLUMN_NAME.PROGRESS }
            ),
            got(
                "3",
                { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.READY },
                { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.READY },
                {
                    kind = "task_moved",
                    task_id = ID_C,
                    column = support.COLUMN_NAME.READY,
                    from_column = support.COLUMN_NAME.BACKLOG,
                }
            ),
        }, { "--for", "ready" }, {
            cards = {
                { id = ID_B, column = support.COLUMN_NAME.READY },
                { id = ID_C, column = support.COLUMN_NAME.READY },
            },
        })
        testing.eq(result.output, "added 11111111 to Ready\nmoved cccccccc to Ready")
        testing.eq(seen.afters, { "none", "1", "2" })
        testing.eq(seen.kinds[1], "task_added,task_moved")
        testing.eq(fs.read(path .. ".ready.cursor"), "3\n")
    end
)

testing.test("wait --for ready skips a move into Ready of a card in another column", function()
    -- Hold a done card, a claimed card and a free card
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.DONE },
        { id = ID_B, column = support.COLUMN_NAME.READY, claimant = "x" },
        { id = ID_C, column = support.COLUMN_NAME.READY },
    }

    -- Wait for Ready through moves and adds of those cards
    local result, seen = waited({
        got("1"),
        got(
            "2",
            { kind = "task_moved", task_id = ID_A, column = support.COLUMN_NAME.READY },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.READY }
        ),
        got("3", { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = cards })

    -- Expect only the free card to wake the wait
    testing.eq(result.output, "moved cccccccc to Ready")
    testing.eq(seen.afters, { "none", "1", "2" })
end)

testing.test("wait --for ready keeps waiting on a trim and wakes for an unclaimed card", function()
    -- Hold one unclaimed Ready card
    local cards = { { id = ID_A, column = support.COLUMN_NAME.READY } }

    -- Wait through a trimmed cursor and then an add of that card
    local result, seen, path = waited({
        { message = "Board refused: pomb answered 410: too old", oldest = "17" },
        got("18", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = cards })

    -- Expect the add to wake the wait from the trimmed cursor
    testing.eq(result.output, "added 11111111 to Ready")
    testing.eq(seen.afters, { "none", "17" })
    testing.eq(fs.read(path .. ".ready.cursor"), "18\n")
end)

testing.test(
    "wait --for human wakes on the owner's move out of Blocked, not an agent's move or comment",
    function()
        local result, seen = waited({
            got("1"),
            got(
                "2",
                { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
                {
                    kind = "task_moved",
                    task_id = ID_B,
                    column = support.COLUMN_NAME.PROGRESS,
                    from_column = support.COLUMN_NAME.READY,
                },
                {
                    kind = "task_moved",
                    task_id = ID_D,
                    column = support.COLUMN_NAME.READY,
                    from_column = support.COLUMN_NAME.BLOCKED,
                    actor = "agent",
                }
            ),
            got("3", {
                kind = "task_moved",
                task_id = ID_C,
                column = support.COLUMN_NAME.READY,
                from_column = support.COLUMN_NAME.BLOCKED,
                actor = "human",
                at = 100,
            }),
            got("4"),
        }, { "--for", "human" }, {
            cards = {
                { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
            },
            comments = {
                [ID_A] = { { actor = "agent", at = "2026-11-02T10:00:00Z", body = "wait" } },
            },
        })
        testing.eq(result.output, "moved cccccccc out of Blocked")
        testing.eq(seen.kinds[1], "task_moved,comment_added")
    end
)

testing.test("wait --for human wakes on the owner's comment newer than its start", function()
    -- Hold four cards with comments from before and after the start
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_C, column = support.COLUMN_NAME.REVIEW, labels = {}, done = false },
        { id = ID_D, column = support.COLUMN_NAME.DONE, labels = {}, done = true },
    }
    local replies = {
        [ID_A] = { { actor = "human", at = "2026-11-02T08:00:00Z", body = "old" } },
        [ID_B] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } },
        [ID_C] = {
            { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" },
            { actor = "agent", at = "2026-11-02T10:05:00Z", body = "ok" },
        },
        [ID_D] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "3" } },
    }

    -- Wait for the owner through comment events on those cards
    local result, seen = waited({
        got("1"),
        got(
            "2",
            { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY },
            { kind = "comment_added", task_id = ID_C, column = support.COLUMN_NAME.REVIEW },
            { kind = "comment_added", task_id = ID_D, column = support.COLUMN_NAME.DONE }
        ),
        got("3", { kind = "comment_added", task_id = ID_B, column = support.COLUMN_NAME.READY }),
        got("4"),
    }, { "--for", "human" }, {
        cards = cards,
        comments = replies,
        now = started,
    })

    -- Expect only the fresh owner comment to wake the wait
    testing.eq(result.output, "the owner commented on 11111111")
    testing.eq(seen.kinds[1], "task_moved,comment_added")
    testing.eq(seen.afters, { "none", "1", "2", "3" })
end)

testing.test("wait --for human settles for 60 seconds and prints one line per card", function()
    -- Hold a Ready card with an owner comment and two Blocked cards
    local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
    local at = "2026-11-02T10:00:00Z"
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
        { id = ID_C, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false },
    }
    local replies = {
        [ID_A] = { { actor = "human", at = at, body = "1" } },
        [ID_C] = { { actor = "agent", at = at, body = "q" } },
    }

    -- Wait through a comment and a later move inside the settle window
    local result, seen = waited({
        got("1"),
        got("2", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
        got("3", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }, {
            kind = "task_moved",
            task_id = ID_B,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = started + 7200,
        }, { kind = "comment_added", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }),
        got("4"),
    }, { "--for", "human" }, { cards = cards, comments = replies, now = started })

    -- Expect one line per card after a 60 second settle
    testing.eq(result.output, "the owner commented on 11111111\nmoved 11111111 out of Blocked")
    testing.eq(seen.afters, { "none", "1", "2", "3" })
    testing.eq(seen.timeouts, { "default", "default", 60, 60 })
end)

testing.test("wait --for human prints the lines it holds when the cursor is trimmed", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false } }

    -- Wait through the owner's move and then a trimmed cursor
    local result = waited({
        got("1"),
        got("2", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = 100,
        }),
        { oldest = "9" },
    }, { "--for", "human" }, { cards = cards })

    -- Expect the held line with the trimmed notice
    testing.eq(result.output, MOVED_A .. TRIMMED_NOTICE)
end)

do
    local function held_move()
        return got("2", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = 100,
        })
    end

    local function blocked_a()
        return { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = {}, done = false } }
    end

    testing.test("wait --for human prints its held lines before a Pomb failure", function()
        local result = waited(
            { got("1"), held_move(), { message = "stop" } },
            { "--for", "human" },
            { cards = blocked_a() }
        )
        testing.eq(result.message, MOVED_A .. "\nStop.")
    end)

    testing.test("wait --for human prints its held lines before a reply with no cursor", function()
        local result = waited(
            { got("1"), held_move(), { got = { events = {} } } },
            { "--for", "human" },
            { cards = blocked_a() }
        )
        testing.eq(result.message, MOVED_A .. "\nPomb answered without a cursor.")
    end)

    testing.test("wait --for human reports a failed cursor save after its held lines", function()
        -- Put a file where the cursor directory should be
        local root = support.tempdir()
        assert(fs.write(root .. "/file", ""))

        -- Wait through a held move with a cursor path that cannot be written
        local result = waited(
            { got("1"), held_move(), got("3") },
            { "--for", "human" },
            { cards = blocked_a(), path = root .. "/file/wait" }
        )

        -- Expect the held line first and then the save failure
        testing.ok(result.message:find(MOVED_A .. "\n", 1, true) == 1)
        testing.ok(result.code ~= nil)
    end)

    testing.test("wait --for human prints held lines again after a kill in the window", function()
        -- Kill the wait while it holds a line in the window
        local path = support.tempdir() .. "/wait"
        local killed = pcall(waited, { got("1"), held_move() }, { "--for", "human" }, {
            cards = blocked_a(),
            path = path,
        })

        -- Expect no cursor saved by the killed run
        testing.eq(killed, false)
        testing.eq((fs.read(path .. ".human.cursor")), nil)

        -- Wait again from the same cursor path
        local result, seen = waited({ got("1"), held_move(), got("3") }, { "--for", "human" }, {
            cards = blocked_a(),
            path = path,
        })

        -- Expect the held line printed again and the cursor saved
        testing.eq(result.output, MOVED_A)
        testing.eq(seen.afters[1], "none")
        testing.eq(fs.read(path .. ".human.cursor"), "3\n")
    end)
end

testing.test("wait --for human ignores a human move older than the wait's start", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }

    -- Wait through a move before the start and a move after it
    local result = waited({
        got("1", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 99,
        }),
        got("2", {
            kind = "task_moved",
            task_id = ID_C,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 101,
        }),
        got("3"),
    }, { "--for", "human" }, { cards = cards, now = 100 })

    -- Expect only the later move to wake the wait
    testing.eq(result.output, "moved cccccccc out of " .. board.DEFAULT_NAMES.blocked)
end)

testing.test("wait --for human keeps waiting on a trimmed stream with no moved card", function()
    -- Hold a Blocked card and an Icebox card
    local cards = {
        { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false },
        { id = ID_B, column = board.DEFAULT_NAMES.icebox, labels = {}, done = false },
    }

    -- Wait through trims with a move of a card the board never held
    local result, seen, path = waited({
        { oldest = "9" },
        got("10", {
            kind = "task_moved",
            task_id = ID_C,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
        }),
        got("11"),
        { oldest = "20" },
        { message = "stop" },
    }, { "--for", "human" }, { cards = cards })

    -- Expect every trim to resume from its oldest cursor
    testing.eq(result.message, "Stop.")
    testing.eq(seen.afters, { "none", "9", "10", "11", "20" })
    testing.eq(fs.read(path .. ".human.cursor"), "20\n")
end)

testing.test("wait --for human names the card that left Blocked on a trimmed stream", function()
    -- Show the card in Blocked on the first read and in Ready after
    local before =
        { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }
    local after = { { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false } }
    local reads = 0
    local replies = { { oldest = "9" } }
    local backend, seen = waiter(replies)
    function backend:cards()
        reads = reads + 1
        return reads == 1 and before or after
    end

    -- Wait through a trimmed cursor
    local path = support.tempdir() .. "/wait"
    local result = cmd_board.wait(backend, { ["for"] = "human" }, {
        stem = path,
        nap = function() end,
        random = function()
            return 0
        end,
        now = function()
            return 0
        end,
        notice = function() end,
    })

    -- Expect the card named as moved and the trimmed cursor saved
    testing.eq(result.output, MOVED_A .. TRIMMED_NOTICE)
    testing.eq(seen.afters, { "none" })
    testing.eq(fs.read(path .. ".human.cursor"), "9\n")
end)

local function trimmed_wait(before, after)
    local reads = 0
    local backend = waiter({ { oldest = "9" } })
    function backend:cards()
        reads = reads + 1
        return reads == 1 and before or after
    end
    return cmd_board.wait(backend, { ["for"] = "human" }, {
        stem = support.tempdir() .. "/wait",
        nap = function() end,
        random = function()
            return 0
        end,
        now = function()
            return 0
        end,
        notice = function() end,
    })
end

testing.test("wait --for human counts a human move in the second the wait started", function()
    -- Hold one Blocked card
    local cards = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }

    -- Wait through a move stamped at the start second
    local result = waited({
        got("1", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = board.DEFAULT_NAMES.blocked,
            actor = "human",
            at = 100,
        }),
        got("2"),
    }, { "--for", "human" }, { cards = cards, now = 100 })

    -- Expect the move to count
    testing.eq(result.output, MOVED_A)
end)

testing.test("wait --for human reports a Blocked card that vanished on a trimmed stream", function()
    local sat = { { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false } }
    local result = trimmed_wait(sat, {})
    testing.eq(result.output, MOVED_A .. TRIMMED_NOTICE)
end)

testing.test("wait --for human reports an Icebox card that left on a trimmed stream", function()
    local before = { { id = ID_B, column = board.DEFAULT_NAMES.icebox, labels = {}, done = false } }
    local after = { { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false } }
    local result = trimmed_wait(before, after)
    testing.eq(result.output, MOVED_B .. TRIMMED_NOTICE)
end)

testing.test(
    "wait --for human ignores the landing turn card leaving Icebox on a trimmed stream",
    function()
        local name = board.TURN_NAME
        local before = {
            { id = ID_A, column = board.DEFAULT_NAMES.blocked, labels = {}, done = false },
            {
                id = ID_B,
                name = name,
                column = board.DEFAULT_NAMES.icebox,
                labels = {},
                done = false,
            },
        }
        local after = {
            { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
            {
                id = ID_B,
                name = name,
                column = support.COLUMN_NAME.READY,
                labels = {},
                done = false,
            },
        }
        local result = trimmed_wait(before, after)
        testing.eq(result.output, MOVED_A .. TRIMMED_NOTICE)
    end
)

testing.test("wait --for lead wakes once on a needs:lead card in Blocked", function()
    -- Hold lead cards that are wanted, owned, claimed or not in Blocked
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } },
        {
            id = ID_B,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:lead", "needs:human" },
        },
        { id = ID_C, column = support.COLUMN_NAME.READY, labels = { "needs:lead" } },
        {
            id = ID_D,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:lead" },
            claimant = "x",
        },
    }

    -- Wait for the lead through events on those cards
    local result, seen, path = waited({
        got("1"),
        got(
            "2",
            { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_updated", task_id = ID_D, column = support.COLUMN_NAME.BLOCKED }
        ),
        got(
            "3",
            { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }
        ),
    }, { "--for", "lead" }, { cards = cards })

    -- Expect the one wanted card named once
    testing.eq(result.output, "11111111 is labelled needs:lead in Blocked")
    testing.eq(seen.kinds[1], "task_added,task_moved,task_updated")
    testing.eq(fs.read(path .. ".lead.cursor"), "3\n")
end)

testing.test("wait --for lead skips a run card and a card an open card blocks", function()
    -- Hold a run card and two lead cards
    local cards = {
        {
            id = ID_A,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { board.NEEDS_LEAD, board.RUN },
        },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
        { id = ID_C, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
    }

    -- Wait for the lead while an open card blocks one of them
    local result = waited({
        got("1"),
        got(
            "2",
            { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED }
        ),
        got("3", { kind = "task_added", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards = cards, blockers = { [ID_B] = true } })

    -- Expect only the unblocked lead card named
    testing.eq(result.output, "cccccccc is labelled needs:lead in Blocked")
end)

local function held_card(label)
    return { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { label } }
end

local function done_event(id)
    return { kind = "task_moved", task_id = id, column = support.COLUMN_NAME.DONE }
end

local function blocked_event(id)
    return { kind = "task_added", task_id = id, column = support.COLUMN_NAME.BLOCKED }
end

local function lead_card(id)
    return { id = id, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } }
end

testing.test("wait --for lead announces a card once its last blocker is Done", function()
    -- Hold a card behind one open blocker
    local blockers = { [ID_A] = true }

    -- Wait for the lead, clearing the blocker before the Done event
    local result, _, path = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "lead" }, {
        cards = { held_card(board.NEEDS_LEAD) },
        blockers = blockers,
        before = {
            [3] = function()
                blockers[ID_A] = nil
            end,
        },
    })

    -- Expect the card named once its last blocker is done
    testing.eq(result.output, "11111111 is labelled needs:lead in Blocked")
    testing.eq(fs.read(path .. ".lead.cursor"), "3\n")
end)

testing.test("wait --for lead keeps quiet while another open blocker holds the card", function()
    local result, seen = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
        got("4", blocked_event(ID_C)),
    }, { "--for", "lead" }, {
        cards = { lead_card(ID_A), lead_card(ID_C) },
        blockers = { [ID_A] = true },
    })
    testing.eq(result.output, "cccccccc is labelled needs:lead in Blocked")
    testing.eq(#seen.afters, 4)
end)

testing.test("wait --for planner announces a held card once its last open child closes", function()
    -- Hold an epic with one child still open
    local epic = held_card(board.NEEDS_PLANNER)
    epic.epic = { done = 1, total = 2 }

    -- Wait for the planner, closing the last child before the Done event
    local result = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "planner" }, {
        cards = { epic },
        before = {
            [3] = function()
                epic.epic.done = 2
            end,
        },
    })

    -- Expect the epic named once its last child closes
    testing.eq(result.output, "11111111 is labelled needs:planner in Blocked")
end)

testing.test(
    "wait --for lead announces a card once when its own event arrives with Done",
    function()
        -- Hold a card behind one open blocker
        local blockers = { [ID_A] = true }

        -- Wait for the lead with the card event and the Done event in one reply
        local result = waited({
            got("1"),
            got("2", blocked_event(ID_A)),
            got("3", blocked_event(ID_A), done_event(ID_B)),
        }, { "--for", "lead" }, {
            cards = { lead_card(ID_A) },
            blockers = blockers,
            before = {
                [3] = function()
                    blockers[ID_A] = nil
                end,
            },
        })

        -- Expect the card named once
        testing.eq(result.output, "11111111 is labelled needs:lead in Blocked")
    end
)

testing.test("wait --for lead announces a card once and not on a later Done event", function()
    -- Hold two lead cards with one of them behind an open blocker
    local blockers = { [ID_A] = true }
    local cards = { lead_card(ID_A), lead_card(ID_C) }

    -- Wait for the lead, clearing the blocker before the Done event
    local first, _, path = waited({
        got("1"),
        got("2", blocked_event(ID_A)),
        got("3", done_event(ID_B)),
    }, { "--for", "lead" }, {
        cards = cards,
        blockers = blockers,
        before = {
            [3] = function()
                blockers[ID_A] = nil
            end,
        },
    })

    -- Expect the first card named
    testing.eq(first.output, "11111111 is labelled needs:lead in Blocked")

    -- Wait again from the saved cursor through a later Done event
    local later = waited({
        got("4", done_event(ID_B)),
        got("5", blocked_event(ID_C)),
    }, { "--for", "lead" }, { cards = cards, blockers = blockers, path = path })

    -- Expect only the next card named
    testing.eq(later.output, "cccccccc is labelled needs:lead in Blocked")
end)

testing.test("wait --for lead fails and keeps the cursor on unreadable blockers", function()
    -- Hold one lead card
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { board.NEEDS_LEAD } },
    }

    -- Wait for the lead while the blocker read fails
    local result, _, path = waited({
        got("1"),
        got("2", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards = cards, blocked_error = "bad links" })

    -- Expect a failure with the cursor left where it was
    testing.eq(result.code, 1)
    testing.eq(fs.read(path .. ".lead.cursor"), "1\n")
end)

testing.test("wait --for planner wakes once on a needs:planner card in Blocked", function()
    local cards = {
        { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:planner" } },
        { id = ID_B, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } },
        {
            id = ID_C,
            column = support.COLUMN_NAME.BLOCKED,
            labels = { "needs:planner", "needs:human" },
        },
    }
    local result, seen, path = waited({
        got("1"),
        got(
            "2",
            { kind = "task_added", task_id = ID_B, column = support.COLUMN_NAME.BLOCKED },
            { kind = "task_updated", task_id = ID_C, column = support.COLUMN_NAME.BLOCKED }
        ),
        got("3", { kind = "task_updated", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "planner" }, { cards = cards })

    -- Expect the one wanted card named once
    testing.eq(result.output, "11111111 is labelled needs:planner in Blocked")
    testing.eq(seen.kinds[1], "task_added,task_moved,task_updated")
    testing.eq(fs.read(path .. ".planner.cursor"), "3\n")
end)

for _, stage in ipairs({
    support.COLUMN_NAME.REVIEW,
    support.COLUMN_NAME.VERIFY,
    support.COLUMN_NAME.RELEASE,
}) do
    testing.test(
        "wait --for " .. stage:lower() .. " prints the unclaimed card that reached " .. stage,
        function()
            -- Hold a free card and a claimed card in the stage and one in Ready
            local cards = {
                { id = ID_A, column = stage },
                { id = ID_B, column = stage, claimant = "x" },
                { id = ID_C, column = support.COLUMN_NAME.READY },
            }

            -- Wait for the stage through moves of those cards
            local result, seen, path = waited({
                got("1"),
                got(
                    "2",
                    { kind = "task_moved", task_id = ID_B, column = stage },
                    { kind = "task_moved", task_id = ID_C, column = support.COLUMN_NAME.READY }
                ),
                got("3", { kind = "task_moved", task_id = ID_A, column = stage }),
            }, { "--for", stage:lower() }, { cards = cards })

            -- Expect the free card named once
            testing.eq(result.output, "moved 11111111 to " .. stage)
            testing.eq(seen.kinds[1], "task_added,task_moved")
            testing.eq(fs.read(path .. "." .. stage:lower() .. ".cursor"), "3\n")
        end
    )
end

testing.test("wait refuses a --for that names no stage", function()
    local result = waited({}, { "--for", "verifier" })
    testing.eq(result.code, 2)
end)

testing.test("wait --for lead leaves the cursor alone when the board cannot be read", function()
    local result, _, path = waited({
        got("1"),
        got("2", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }),
    }, { "--for", "lead" }, { cards_error = "pomb is down" })
    testing.eq(result.code, 1)
    testing.eq(fs.read(path .. ".lead.cursor"), "1\n")
end)

do
    local DOWN = "Board unavailable: cannot reach https://p (curl exit 7)"

    local function lead_added()
        return got(
            "2",
            { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.BLOCKED }
        )
    end

    local function lead_board()
        return { { id = ID_A, column = support.COLUMN_NAME.BLOCKED, labels = { "needs:lead" } } }
    end

    testing.test("wait --for lead retries an unreachable board read", function()
        local result, seen = waited(
            { got("1"), lead_added(), lead_added() },
            { "--for", "lead" },
            { cards = lead_board(), cards_errors = { DOWN } }
        )
        testing.eq(result.output, "11111111 is labelled needs:lead in Blocked")
        testing.eq(seen.naps, { 30 })
    end)

    testing.test(
        "wait --for lead asks again from the same cursor after an unreachable board read",
        function()
            local result, seen, path = waited(
                { got("1"), lead_added(), lead_added() },
                { "--for", "lead" },
                { cards = lead_board(), cards_errors = { DOWN } }
            )
            testing.eq(result.code, nil)
            testing.eq(seen.afters, { "none", "1", "1" })
            testing.eq(fs.read(path .. ".lead.cursor"), "2\n")
        end
    )

    testing.test(
        "wait --for lead gives up after ten unreachable board reads and keeps the cursor",
        function()
            -- Queue ten board reads that fail
            local replies = { got("1") }
            local errors = {}
            for i = 1, 10 do
                replies[#replies + 1] = lead_added()
                errors[i] = DOWN
            end

            -- Wait for the lead until it gives up
            local result, seen, path = waited(
                replies,
                { "--for", "lead" },
                { cards_errors = errors }
            )

            -- Expect a failure, nine naps and the cursor left in place
            testing.eq(result.code, 1)
            testing.ok(result.message:find("curl exit 7", 1, true), result.message)
            testing.eq(#seen.naps, 9)
            testing.eq(fs.read(path .. ".lead.cursor"), "1\n")
        end
    )

    local function comment_added()
        return got(
            "2",
            { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }
        )
    end

    local function human_board()
        return {
            {
                id = ID_A,
                name = "Card A",
                column = support.COLUMN_NAME.READY,
                labels = {},
                done = false,
            },
        }
    end

    testing.test("wait --for human retries an unreachable comment read", function()
        -- Start the wait before the owner's comment
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

        -- Wait for the owner while the second card read is unreachable
        local result, seen = waited({
            got("1"),
            comment_added(),
            comment_added(),
            got("3"),
        }, { "--for", "human" }, {
            cards = human_board(),
            cards_errors = { false, DOWN },
            comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
            now = started,
        })

        -- Expect the owner's comment after one nap
        testing.eq(result.output, "the owner commented on 11111111")
        testing.eq(seen.naps, { 30 })
        testing.eq(seen.afters, { "none", "1", "1", "2" })
    end)

    testing.test("wait --for human retries a failed comment read", function()
        -- Start the wait before the owner's comment
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))

        -- Wait for the owner while the first comment read fails
        local result, seen = waited({
            got("1"),
            comment_added(),
            comment_added(),
            got("3"),
        }, { "--for", "human" }, {
            cards = human_board(),
            comments_errors = { true },
            comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
            now = started,
        })

        -- Expect the owner's comment after one nap
        testing.eq(result.output, "the owner commented on 11111111")
        testing.eq(seen.naps, { 30 })
        testing.eq(seen.afters, { "none", "1", "1", "2" })
    end)

    testing.test("wait --for human gives up after ten failed comment reads", function()
        -- Queue ten comment reads that fail
        local replies = { got("1") }
        local errors = {}
        for _ = 1, 10 do
            replies[#replies + 1] = comment_added()
            errors[#errors + 1] = true
        end

        -- Wait for the owner until it gives up
        local result, seen = waited(replies, { "--for", "human" }, {
            cards = human_board(),
            comments_errors = errors,
            comments = {},
        })

        -- Expect a failure naming the card and nine naps
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("Could not read the comments of " .. ID_A, 1, true),
            result.message
        )
        testing.eq(#seen.naps, 9)
    end)

    testing.test("a card whose comments answer 404 is not an owner comment", function()
        -- Read a card whose comments answer 404
        local card = { id = ID_A, name = "Gone", done = false }
        local gone = {
            comments = function()
                return nil, "Board refused: Pomb answered 404: not found."
            end,
        }
        testing.eq(board_wait.commented(gone, card), false)

        -- Read a card whose comments answer 502
        local down = {
            comments = function()
                return nil, "Board unavailable: Pomb answered 502: bad gateway."
            end,
        }
        local found, why = board_wait.commented(down, card)
        testing.eq(found, nil)
        testing.eq(why, "Could not read the comments of " .. ID_A .. " Gone.")

        -- Wait for the owner across a card that vanished and one that stayed
        local result = waited({
            got("1"),
            got(
                "2",
                { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY },
                { kind = "comment_added", task_id = ID_B, column = support.COLUMN_NAME.READY }
            ),
            got("3"),
        }, { "--for", "human" }, {
            cards = {
                { id = ID_A, name = "Gone", column = support.COLUMN_NAME.READY, labels = {} },
                { id = ID_B, name = "Here", column = support.COLUMN_NAME.READY, labels = {} },
            },
            now = assert(box.parse_time("2026-11-02T09:00:00Z")),
            comments_gone = { [ID_A] = true },
            comments = {
                [ID_B] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } },
            },
        })

        -- Expect only the card that stayed to count
        testing.eq(result.output, "the owner commented on " .. ID_B:sub(1, 8))
    end)

    local function window_board()
        local at = "2026-11-02T10:00:00Z"
        return {
            cards = {
                { id = ID_A, column = support.COLUMN_NAME.READY, labels = {}, done = false },
                { id = ID_B, column = support.COLUMN_NAME.READY, labels = {}, done = false },
                { id = ID_C, column = support.COLUMN_NAME.REVIEW, labels = {}, done = false },
            },
            comments = {
                [ID_A] = { { actor = "human", at = at, body = "1" } },
                [ID_B] = { { actor = "human", at = at, body = "2" } },
                [ID_C] = { { actor = "agent", at = at, body = "3" } },
            },
        }
    end

    local function comment_on(cursor, id, column)
        return got(cursor, { kind = "comment_added", task_id = id, column = column })
    end

    testing.test("wait --for human restarts the settle window on each new owner event", function()
        -- Step the clock so each owner event lands inside the window
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
        local opts = window_board()
        local offsets = { 0, 0, 0, 50, 100, 100 }
        function opts.now(count)
            return started + offsets[count + 1]
        end

        -- Wait for the owner through three comments and a quiet reply
        local result, seen = waited({
            got("1"),
            comment_on("2", ID_A, support.COLUMN_NAME.READY),
            comment_on("3", ID_B, support.COLUMN_NAME.READY),
            comment_on("4", ID_C, support.COLUMN_NAME.REVIEW),
            got("5"),
        }, { "--for", "human" }, opts)

        -- Expect both owner comments in one report after five waits
        testing.eq(
            result.output,
            "the owner commented on 11111111\nthe owner commented on " .. ID_B:sub(1, 8)
        )
        testing.eq(#seen.afters, 5)
    end)

    testing.test("wait --for human closes the window once a non-matching event is late", function()
        -- Step the clock so a late event lands past the window
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
        local opts = window_board()
        local offsets = { 0, 0, 0, 61, 61 }
        function opts.now(count)
            return started + offsets[count + 1]
        end

        -- Wait for the owner through a comment, an agent event and a late comment
        local result, seen = waited({
            got("1"),
            comment_on("2", ID_A, support.COLUMN_NAME.READY),
            comment_on("3", ID_C, support.COLUMN_NAME.REVIEW),
            comment_on("4", ID_B, support.COLUMN_NAME.READY),
        }, { "--for", "human" }, opts)

        -- Expect the window closed on the first comment alone
        testing.eq(result.output, "the owner commented on 11111111")
        testing.eq(#seen.afters, 3)
    end)

    testing.test("wait --for human skips a comment whose time it cannot read", function()
        -- Give the first card a comment with an unreadable time
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
        local opts = window_board()
        opts.now = started
        opts.comments[ID_A] = { { actor = "human", at = "not a time", body = "1" } }

        -- Wait for the owner through comments on both cards
        local result = waited({
            got("1"),
            comment_on("2", ID_A, support.COLUMN_NAME.READY),
            comment_on("3", ID_B, support.COLUMN_NAME.READY),
            got("4"),
        }, { "--for", "human" }, opts)

        -- Expect only the readable comment to count
        testing.eq(result.output, "the owner commented on " .. ID_B:sub(1, 8))
    end)

    testing.test("wait --for human reads no comments of a card it already reported", function()
        -- Record every comment read
        local started = assert(box.parse_time("2026-11-02T09:00:00Z"))
        local reads = {}

        -- Wait for the owner through two comment events on one card
        local result = waited({
            got("1"),
            comment_added(),
            comment_added(),
            got("4"),
        }, { "--for", "human" }, {
            cards = human_board(),
            reads = reads,
            comments = { [ID_A] = { { actor = "human", at = "2026-11-02T10:00:00Z", body = "1" } } },
            now = started,
        })

        -- Expect the card reported once and its comments read once
        testing.eq(result.output, "the owner commented on 11111111")
        testing.eq(reads, { ID_A })
    end)

    testing.test(
        "wait --for human gives up after ten unreachable comment reads and saves no cursor",
        function()
            -- Queue ten card reads that are unreachable
            local replies = { got("1") }
            local errors = { false }
            for _ = 1, 10 do
                replies[#replies + 1] = comment_added()
                errors[#errors + 1] = DOWN
            end

            -- Wait for the owner until it gives up
            local result, seen, path = waited(replies, { "--for", "human" }, {
                cards = human_board(),
                cards_errors = errors,
            })

            -- Expect a failure, nine naps and no cursor saved
            testing.eq(result.code, 1)
            testing.ok(result.message:find("curl exit 7", 1, true), result.message)
            testing.eq(#seen.naps, 9)
            testing.eq((fs.read(path .. ".human.cursor")), nil)
        end
    )
end

testing.test("wait without --for matches every kind", function()
    local result, seen = waited({
        got("1", { kind = "comment_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, {})
    testing.eq(result.output, "commented on 11111111")
    testing.eq(seen.kinds[1], "task_added,task_moved,task_updated,comment_added")
end)

testing.test("wait resumes from the stored cursor", function()
    -- Store a cursor for the ready stage
    local path = support.tempdir() .. "/wait"
    assert(fs.write(path .. ".ready.cursor", "41\n"))

    -- Wait for Ready from the stored cursor
    local result, seen = waited({
        got("42", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, {
        path = path,
        cards = { { id = ID_A, column = support.COLUMN_NAME.READY } },
    })

    -- Expect the wait to start at the stored cursor and save the next one
    testing.eq(result.output, "added 11111111 to Ready")
    testing.eq(seen.afters, { "41" })
    testing.eq(fs.read(path .. ".ready.cursor"), "42\n")

    -- Wait for another stage on the same path
    local _, other = waited({
        got("9"),
        got("10", {
            kind = "task_moved",
            task_id = ID_A,
            column = support.COLUMN_NAME.READY,
            from_column = support.COLUMN_NAME.BLOCKED,
            actor = "human",
            at = 100,
        }),
        got("11"),
    }, { "--for", "human" }, { path = path, cards = {} })

    -- Expect that stage to ignore the ready cursor
    testing.eq(other.afters, { "none", "9", "10" })
end)

testing.test(
    "wait stores the oldest cursor of an expired one and says events were trimmed",
    function()
        local result, _, path = waited({
            { message = "Board refused: pomb answered 410: too old", oldest = "17" },
        }, { "--for", "lead" })
        testing.eq(result.output, "Events were trimmed. Check the board.")
        testing.eq(result.message, nil)
        testing.eq(fs.read(path .. ".lead.cursor"), "17\n")
    end
)

testing.test("wait retries Pomb being unreachable, then gives up after ten in a row", function()
    -- Wait through one unreachable read and expect a single nap
    local result, seen = waited({
        { message = "Board unavailable: cannot reach https://p (curl exit 7)" },
        got("5", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY }),
    }, { "--for", "ready" }, { cards = { { id = ID_A, column = support.COLUMN_NAME.READY } } })
    testing.eq(result.output, "added 11111111 to Ready")
    testing.eq(seen.naps, { 30 })

    -- Queue ten unreachable reads in a row
    local down = {}
    for i = 1, 10 do
        down[i] = { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end

    -- Expect the wait to give up after nine naps
    result, seen = waited(down, {})
    testing.ok(result.message:find("curl exit 6", 1, true), result.message)
    testing.eq(#seen.naps, 9)
end)

testing.test(
    "wait.retry.backs.off by doubling to the bound and resets after a good read",
    function()
        -- Queue six unreachable reads and then a good one
        local down = { message = "Board unavailable: cannot reach https://p (curl exit 7)" }
        local replies = {}
        for i = 1, 6 do
            replies[i] = down
        end
        replies[7] = got("5", { kind = "task_updated", task_id = ID_A })

        -- Expect the pause to double up to the bound
        local result, seen = waited(replies, {})
        testing.eq(result.output, "updated 11111111")
        testing.eq(seen.naps, { 30, 60, 120, 240, 300, 300 })

        -- Queue a good read between unreachable ones
        replies =
            { down, down, got("5"), down, got("6", { kind = "task_updated", task_id = ID_A }) }

        -- Expect the pause to start over after the good read
        result, seen = waited(replies, {})
        testing.eq(seen.naps, { 30, 60, 30 })
    end
)

local function limited()
    return { message = "Board refused: pomb answered 429: end one", refused = true }
end

testing.test(
    "wait keeps waiting through too many open waits, with a pause that grows to 5 minutes",
    function()
        -- Queue fourteen refusals for too many open waits and then an add
        local replies = {}
        for i = 1, 14 do
            replies[i] = limited()
        end
        replies[15] =
            got("5", { kind = "task_added", task_id = ID_A, column = support.COLUMN_NAME.READY })

        -- Wait for Ready through all of them
        local result, seen = waited(replies, { "--for", "ready" }, {
            cards = { { id = ID_A, column = support.COLUMN_NAME.READY } },
        })

        -- Expect the add to wake the wait after pauses capped at five minutes
        testing.eq(result.output, "added 11111111 to Ready")
        testing.eq(
            seen.naps,
            { 30, 60, 120, 240, 300, 300, 300, 300, 300, 300, 300, 300, 300, 300 }
        )
    end
)

testing.test("wait spreads the pause with the random source and never passes the step", function()
    -- Refuse twice for too many open waits and draw random fractions of zero and one
    local backend =
        waiter({ limited(), limited(), got("5", { kind = "task_updated", task_id = ID_A }) })
    local naps = {}
    local fractions = { 0, 1 }

    -- Wait with the random source and the nap recorded
    cmd_board.wait(backend, {}, {
        stem = support.tempdir() .. "/wait",
        nap = function(seconds)
            naps[#naps + 1] = seconds
        end,
        random = function()
            return table.remove(fractions, 1)
        end,
        notice = function() end,
    })

    -- Expect each pause spread within its step
    testing.eq(naps, { 30, 45 })
end)

testing.test("wait reports too many open waits once", function()
    local result, seen = waited({
        limited(),
        limited(),
        got("5", { kind = "task_updated", task_id = ID_A }),
    }, {})
    testing.eq(result.output, "updated 11111111")
    testing.eq(#seen.notices, 1)
    testing.ok(seen.notices[1]:find("too many open waits", 1, true), seen.notices[1])
    testing.eq(seen.naps, { 30, 60 })
end)

testing.test("wait does not count too many open waits toward the ten failures", function()
    -- Queue nine unreachable reads, one refusal, nine more and then a good read
    local replies = {}
    for _ = 1, 9 do
        replies[#replies + 1] =
            { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end
    replies[#replies + 1] = limited()
    for _ = 1, 9 do
        replies[#replies + 1] =
            { message = "Board unavailable: cannot reach https://p (curl exit 6)" }
    end
    replies[#replies + 1] = got("5", { kind = "task_updated", task_id = ID_A })

    -- Wait through all of them
    local result = waited(replies, {})

    -- Expect the wait to survive both runs of failures
    testing.eq(result.output, "updated 11111111")
end)

testing.test("wait treats a 429 without the too_many_waits flag as a plain refusal", function()
    local result, seen = waited({
        { message = "Board refused: pomb answered 429: slow down" },
    }, {})
    testing.eq(result.code, 1)
    testing.eq(#seen.naps, 0)
end)

testing.test("wait fails at once on a refusal", function()
    local result, seen = waited({
        { message = "Board refused: pomb answered 401: bad token" },
    }, {})
    testing.eq(result.code, 1)
    testing.eq(#seen.naps, 0)
end)

testing.test("wait rejects an unknown --for value and a card", function()
    local result = waited({}, { "--for", "everyone" })
    testing.eq(result.code, 2)
    testing.ok(result.message:find("release, human, lead and planner", 1, true), result.message)
    local root, home = sandbox()
    local _, code = dev(root, home, { "board", "wait", "abc" })
    testing.eq(code, 2)
end)

testing.test("delete needs a card and a reason", function()
    -- Build a fake board
    local backend = fake(sample())

    -- Delete with a card or a reason missing
    for _, args in ipairs({
        {},
        { "cccccccc" },
        { "cccccccc", "--reason", " " },
        { "--reason", "x" },
    }) do
        local result = cmd_board.run("delete", args, backend)
        testing.eq(result.code, 2)
        testing.eq(result.message, "Needs a card and --reason TEXT.")
    end

    -- Expect the board never called
    testing.eq(backend.calls, {})
end)

testing.test(
    "delete notes the reason, then moves the card to the bin with the lead token",
    function()
        -- Delete a card with a reason as the lead
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = LEAD }
        )

        -- Expect the card moved to the bin
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to the bin\n")

        -- Expect the note posted before the delete
        local calls = read(root, "calls")
        local sent = requests(root)
        local noted = sent:find("POST /", 1, true)
        local binned = sent:find("DELETE /", 1, true)
        testing.ok(noted and binned and noted < binned, sent)
        testing.ok(sent:find("/api/tasks/" .. ID_A .. "/comments", 1, true), sent)
        testing.ok(sent:find("DELETE /api/tasks/" .. ID_A .. " ", 1, true), sent)

        -- Expect the lead token to be the only one read
        testing.ok(calls:find("pass show secrets/lead/token/pomb", 1, true), calls)
        testing.eq(calls:find("pass show secrets/worker", 1, true), nil)
        testing.ok(sent:find("the lead deletes this card, reason: duplicate", 1, true), sent)
    end
)

testing.test(
    "delete-lead-role deletes a card for a DEV_AGENT whose role segment is lead",
    function()
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = "dotfiles/lead/82f0e002/1" }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "moved 11111111 to the bin\n")
        testing.ok(requests(root):find("DELETE /", 1, true), requests(root))
    end
)

testing.test("delete-runner-role refuses a runner name, with no call and no token read", function()
    for _, name in ipairs({
        "dotfiles/implementer/82f0e002/1",
        "dotfiles/leader/82f0e002/1",
        "lead/implementer/82f0e002/1",
        "project-run/pombbin",
    }) do
        -- Delete a card under a runner name
        local root, home = sandbox({ user = LEAD_USER })
        local out, code = dev(
            root,
            home,
            { "board", "delete", "11111111-a", "--reason", "duplicate" },
            { agent = name }
        )

        -- Expect a refusal that names the caller
        testing.eq(code, 1, out)
        testing.ok(out:find("Only the lead deletes a card", 1, true), out)
        testing.ok(out:find(name, 1, true), out)

        -- Expect no call and no token read
        testing.eq(read(root, "calls"), "")
        testing.eq(requests(root), "")
    end
end)

testing.test(
    "a lead command refuses an empty or slashless name when stdin is no terminal",
    function()
        for _, name in ipairs({ "", "project-lead" }) do
            -- Delete a card under a name with no terminal behind it
            local root, home = sandbox({ user = LEAD_USER })
            local out, code = dev(
                root,
                home,
                { "board", "delete", "11111111-a", "--reason", "x" },
                { agent = name, env = { FAKE_DEV = "1", FAKE_TTY = "0" } }
            )

            -- Expect a refusal with no call
            testing.eq(code, 1, out)
            testing.ok(out:find("Only the lead deletes a card", 1, true), out)
            testing.ok(out:find("only at a terminal", 1, true), out)
            testing.eq(read(root, "calls"), "")
            testing.eq(requests(root), "")

            -- Delete an outcome under the same name
            root, home = sandbox({ export = BACKLOG_EXPORT, user = LEAD_USER })
            out, code = dev(
                root,
                home,
                { "board", "outcome", "11111111", "--delete", "2", "--reason", "never possible" },
                { agent = name, env = { FAKE_DEV = "1", FAKE_TTY = "0" } }
            )

            -- Expect the same refusal with no call
            testing.eq(code, 1, out)
            testing.ok(out:find("Only the lead deletes an outcome", 1, true), out)
            testing.eq(read(root, "calls"), "")
            testing.eq(requests(root), "")
        end
    end
)

testing.test("a lead command accepts an empty name when stdin is a terminal", function()
    -- Delete a card under an empty name with a terminal behind it
    local root, home = sandbox({ user = LEAD_USER })
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "duplicate" },
        { agent = "", env = { FAKE_DEV = "1", FAKE_TTY = "1" } }
    )

    -- Expect the card moved to the bin
    testing.eq(code, 0, out)
    testing.eq(out, "moved 11111111 to the bin\n")
end)

testing.test("lead-name-helper counts a name with no slash or a lead role as the lead", function()
    testing.eq(guards.is_lead("", true), true)
    testing.eq(guards.is_lead("project-lead", true), true)
    testing.eq(guards.is_lead("", false), false)
    testing.eq(guards.is_lead("project-lead", false), false)
    testing.eq(guards.is_lead("dotfiles/lead/82f0e002/1", false), true)
    testing.eq(guards.is_lead("dotfiles/lead/82f0e002/1", true), true)
    testing.eq(guards.is_lead("dotfiles/lead", false), true)
    testing.eq(guards.is_lead("dotfiles/implementer/82f0e002/1"), false)
    testing.eq(guards.is_lead("dotfiles/leader/82f0e002/1"), false)
    testing.eq(guards.is_lead("lead/implementer/82f0e002/1"), false)
    testing.eq(guards.is_lead("project-run/pombbin"), false)
end)

testing.test("delete without a lead token or on a local board does nothing", function()
    -- Delete a card on a board with no lead token
    local root, home = sandbox()
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect a refusal with no call
    testing.eq(code, 1, out)
    testing.ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    testing.eq(read(root, "calls"), "")
    testing.eq(requests(root), "")

    -- Delete a card on a local board
    root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "scratch"',
            "",
        }, "\n"),
    })
    out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect a refusal that says there is no bin
    testing.eq(code, 1, out)
    testing.ok(out:find("keeps no recycle bin", 1, true), out)
end)

testing.test("delete shows Pomb's permission_denied and card_locked as they come", function()
    -- Delete a card that Pomb refuses with permission_denied
    local root, home = sandbox({ user = LEAD_USER })
    assert(
        fs.write(
            root .. "/delete_body",
            '{"code":"permission_denied","permission":"tasks.bin","message":"m","board_id":null}'
        )
    )
    local out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect the refusal to name the permission
    testing.eq(code, 1, out)
    testing.ok(out:find("tasks.bin", 1, true), out)

    -- Delete a card that Pomb locks
    root, home = sandbox({ user = LEAD_USER })
    assert(fs.write(root .. "/locked", ""))
    out, code = dev(
        root,
        home,
        { "board", "delete", "11111111-a", "--reason", "x" },
        { agent = LEAD }
    )

    -- Expect the refusal to say the card is locked and no delete sent
    testing.eq(code, 1, out)
    testing.ok(out:find("Pomb locked this card: locked", 1, true), out)
    testing.eq(requests(root):find("DELETE /", 1, true), nil)
end)

local RESTORED_TEXT = "restored 11111111 to Ready. The links the delete dropped stay dropped."
    .. " Add them again with `dev board link`."

testing.test("restore brings a binned card back and says its links stay dropped", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore it by prefix
    local result = cmd_board.run("restore", { "11111111" }, backend)

    -- Expect the card restored with the notice about its links
    testing.eq(result.output, RESTORED_TEXT)
    testing.eq(backend.calls, { { "binned" }, { "restore", ID_A } })
end)

testing.test("restore refuses a card that is not in the bin", function()
    -- Put a card in the bin of a fake board
    local backend = fake(sample())
    backend.in_bin = { { id = ID_A, name = "Gone", restores_to = "Ready" } }

    -- Restore a card that is not there
    local result = cmd_board.run("restore", { "cccccccc" }, backend)

    -- Expect a refusal after only reading the bin
    testing.eq(result.code, 1)
    testing.eq(result.message, "No card in the bin starts with cccccccc.")
    testing.eq(backend.calls, { { "binned" } })
end)

testing.test("restore needs one card and a backend with a bin", function()
    -- Build a fake board with a bin
    local backend = fake(sample())

    -- Restore with no card or two cards
    testing.eq(cmd_board.run("restore", {}, backend).code, 2)
    testing.eq(cmd_board.run("restore", { "11111111", "x" }, backend).code, 2)

    -- Restore on a board whose backend has no bin
    backend.restore = nil
    local result = cmd_board.run("restore", { "11111111" }, backend)
    testing.eq(result.code, 1)
    testing.ok(result.message:find("keeps no recycle bin", 1, true), result.message)
end)

testing.test("restore reads the bin and posts the restore with the ordinary token", function()
    -- Serve a binned card and a restore reply
    local root, home = sandbox()
    assert(
        fs.write(
            root .. "/bin.json",
            '{"retention_days":30,"permanent_delete":false,"tasks":[{"id":"'
                .. ID_A
                .. '","name":"Gone","location":"Review","restores_to":"Ready"}]}'
        )
    )
    assert(
        fs.write(
            root .. "/restore.json",
            '{"id":"' .. ID_A .. '","column_id":"col-ready","column_name":"Ready"}'
        )
    )

    -- Restore the card from the command line
    local out, code = dev(root, home, { "board", "restore", "11111111-a" })

    -- Expect the card restored with the notice about its links
    testing.eq(code, 0, out)
    testing.eq(out, RESTORED_TEXT .. "\n")

    -- Expect the bin read and the restore posted with the ordinary token
    local sent = requests(root)
    testing.ok(sent:find("/api/boards/board-1/bin", 1, true), sent)
    testing.ok(sent:find("POST /", 1, true), sent)
    testing.ok(sent:find("/api/bin/" .. ID_A .. "/restore", 1, true), sent)
    testing.ok(read(root, "calls"):find("pass show secrets/worker/token/pomb", 1, true))
end)

testing.test("restore on a local board says it has no bin", function()
    -- Open a local board
    local root, home = sandbox({
        project = table.concat({
            "[board]",
            'backend = "local"',
            'name = "scratch"',
            "",
        }, "\n"),
    })

    -- Restore a card from it
    local out, code = dev(root, home, { "board", "restore", "11111111-a" })

    -- Expect a refusal that says there is no bin
    testing.eq(code, 1, out)
    testing.ok(out:find("keeps no recycle bin", 1, true), out)
end)

do
    local ISSUED = "pomb_ISSUEDrole0123456789"

    local function issued_dev(root, home, token)
        return dev(root, home, { "board", "ls" }, { env = { DEV_BOARD_TOKEN = token } })
    end

    testing.test(
        "DEV_BOARD_TOKEN is sent as the bearer token and pass and the Keychain are never read",
        function()
            -- Watch the Keychain as well as pass
            local root, home = sandbox()
            with_security(root)

            -- List the board with an issued token
            local out, code = issued_dev(root, home, ISSUED)

            -- Expect the token as the bearer and no secret store read
            testing.eq(code, 0, out)
            testing.ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
            testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
            testing.eq(read(root, "seccalls"), "")
        end
    )

    testing.test("DEV_BOARD_TOKEN unset or empty reads pass as before", function()
        -- List the board with an empty issued token
        local root, home = sandbox()
        local out, code = issued_dev(root, home, "")

        -- Expect the pass token as the bearer
        testing.eq(code, 0, out)
        testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
        testing.ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))

        -- List the board with no issued token
        root, home = sandbox()
        out, code = dev(root, home, { "board", "ls" })

        -- Expect pass read once again
        testing.eq(code, 0, out)
        testing.eq(occurrences(read(root, "calls"), "pass show"), 1)
    end)

    testing.test(
        "DEV_BOARD_TOKEN refused with 401 names the issued token and never falls back to pass",
        function()
            -- Make Pomb refuse every token
            local root, home = sandbox()
            with_security(root)
            override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

            -- List the board with an issued token
            local out, code = issued_dev(root, home, ISSUED)

            -- Expect a failure that names the issued token and no fallback to pass
            testing.eq(code, 1)
            testing.ok(out:find("issued token", 1, true), out)
            testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
        end
    )

    testing.test(
        "DEV_BOARD_TOKEN refused with 401 on another board names the issued token",
        function()
            -- Make Pomb refuse every token
            local root, home = sandbox()
            with_security(root)
            override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

            -- Add a card on another board with an issued token
            local out, code = dev(
                root,
                home,
                { "board", "add", "Far", "--board", "General", "--size", "1" },
                { env = { DEV_BOARD_TOKEN = ISSUED } }
            )

            -- Expect a failure that names the issued token and no fallback to pass
            testing.eq(code, 1)
            testing.ok(out:find("issued token", 1, true), out)
            testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
        end
    )

    testing.test("DEV_BOARD_TOKEN never reaches the output, the arguments or the log", function()
        local root, home = sandbox()
        local out = issued_dev(root, home, ISSUED)
        testing.eq(out:find(ISSUED, 1, true), nil, out)
        override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })
        out = issued_dev(root, home, ISSUED)
        testing.eq(out:find(ISSUED, 1, true), nil, out)
    end)

    testing.test(
        "the keep-alive loop under DEV_BOARD_TOKEN sends that token and never reads pass",
        function()
            -- Hold a fence for the keep-alive loop
            local root = sandbox()
            assert(fs.write(root .. "/state", "fence=7\n"))

            -- Run one loop pass with an issued token
            shell(
                root,
                root .. "/pass.lock",
                "DEV_BOARD_TOKEN=" .. ISSUED .. " " .. keepalive(root, 1, 0),
                "600"
            )

            -- Expect the token as the bearer and no pass read
            testing.ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
            testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
        end
    )

    local function keepalive_token_file(expires, env)
        -- Write a token file that expires at the given time
        local root = sandbox()
        local file = root .. "/role-token"
        assert(fs.write(file, table.concat({ "pomb_FILEtoken0123456789", expires, "" }, "\n")))
        assert(fs.write(root .. "/state", "fence=7\n"))

        -- Run one loop pass against that file
        shell(root, root .. "/pass.lock", (env or "") .. keepalive(root, 1, 0, file), "600")

        -- Hand back the sandbox to inspect
        return root
    end

    testing.test("keepalive-token-file sends the file token and never reads pass", function()
        local root = keepalive_token_file(0)
        testing.ok(requests(root):find("Bearer pomb_FILEtoken0123456789", 1, true), requests(root))
        testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
        root = keepalive_token_file(os.time() + 3600)
        testing.ok(requests(root):find("Bearer pomb_FILEtoken0123456789", 1, true))
    end)

    testing.test("keepalive-token-file loses to DEV_BOARD_TOKEN", function()
        local root = keepalive_token_file(0, "DEV_BOARD_TOKEN=" .. ISSUED .. " ")
        testing.ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
        testing.eq(requests(root):find("FILEtoken", 1, true), nil)
    end)

    testing.test("keepalive-token-file expired never falls back to pass", function()
        local root = keepalive_token_file(os.time() - 10)
        testing.eq(occurrences(read(root, "calls"), "pass show"), 0)
        testing.eq(requests(root):find("Bearer", 1, true), nil)
        testing.eq(requests(root), "")
    end)
end

testing.test(
    "move to review on a board with a legacy review column and no Review names dev board init",
    function()
        -- Hold a board that has only the legacy review column
        local backend = fake({ planned() })
        backend.limited = { support.COLUMN_NAME.IN_REVIEW }

        -- Move a card to the review stage
        local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

        -- Expect a refusal that points at dev board init
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find(
                "Run `dev board init` to move the board to the stage columns.",
                1,
                true
            ),
            result.message
        )
        testing.ok(result.message:find("no Review column", 1, true), result.message)

        -- Move a card to the legacy column by its own name
        result = cmd_board.run("move", { "cccccccc", support.COLUMN_NAME.IN_REVIEW }, backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("Run `dev board init` to move", 1, true), result.message)
    end
)

testing.test(
    "move to review keeps the plain refusal on a board without a legacy review column",
    function()
        local backend = fake({ planned() })
        local result = cmd_board.run("move", { "cccccccc", support.COLUMN_NAME.IN_REVIEW }, backend)
        testing.eq(result.code, 2)
        testing.ok(
            result.message:find("Unknown column " .. support.COLUMN_NAME.IN_REVIEW, 1, true),
            result.message
        )
    end
)

testing.test(
    "wait on a board with a legacy review column and no Review names dev board init",
    function()
        -- Hold a board that has only the legacy review column
        local backend = waiter({})
        backend.rows = {
            { name = support.COLUMN_NAME.IN_REVIEW, is_done = false },
            { name = support.COLUMN_NAME.DONE, is_done = true },
        }

        -- Wait on that board
        local result = cmd_board.wait(backend, {}, { stem = support.tempdir() .. "/wait" })

        -- Expect a refusal that points at dev board init
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find(
                "Run `dev board init` to move the board to the stage columns.",
                1,
                true
            ),
            result.message
        )
    end
)

do
    local ATTACHED = '[{"id":"abcdef12-0000-4000-8000-000000000001","name":"old.png","size":2048,'
        .. '"mime":"image/png","file_url":"/f"}]'

    local function attach_files(root)
        local dir = support.tempdir()
        assert(fs.write(dir .. "/old.png", "x"))
        assert(fs.write(dir .. "/new.png", "y"))
        assert(fs.write(root .. "/attachments.json", ATTACHED))
        assert(
            fs.write(
                root .. "/upload.json",
                '{"results":[{"name":"new.png","attachment":{"id":"99887766-0000-4000-8000-000000000002",'
                    .. '"name":"new.png","size":1}}]}'
            )
        )
        return dir
    end

    testing.test(
        "attach uploads a new file once and skips a name the card already holds",
        function()
            -- Hold a card that already has old.png
            local root, home = sandbox()
            local dir = attach_files(root)

            -- Attach a new file and the one it holds
            local out, code = dev(
                root,
                home,
                { "board", "attach", "11111111-a", dir .. "/new.png", dir .. "/old.png" }
            )

            -- Expect the new file attached and the held one skipped
            testing.eq(code, 0, out)
            testing.eq(out, "attached 99887766 new.png\nskipped old.png\n")

            -- Expect a single upload of the new file
            local calls = requests(root)
            testing.ok(calls:find("POST /", 1, true), calls)
            testing.ok(calls:find("/api/tasks/" .. ID_A .. "/attachments", 1, true), calls)
            testing.ok(not calls:find("old.png", 1, true), calls)
        end
    )

    testing.test(
        "attach prints Pomb's refusal as Pomb words it and checks no size or type",
        function()
            -- Make Pomb refuse the upload over a quota
            local root, home = sandbox()
            local dir = attach_files(root)
            assert(
                fs.write(
                    root .. "/upload.json",
                    '{"results":[{"name":"new.png","error":{"code":"quota_exceeded","message":"the task holds its most attachments"}}]}'
                )
            )

            -- Attach a file
            local out, code =
                dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

            -- Expect Pomb's own words in the refusal
            testing.eq(code, 1)
            testing.ok(out:find("new.png: the task holds its most attachments", 1, true), out)
        end
    )

    testing.test("attach keeps uploading the other files after Pomb refuses one", function()
        -- Make Pomb refuse the first upload and take the second
        local root, home = sandbox()
        local dir = attach_files(root)
        assert(
            fs.write(
                root .. "/upload_1.json",
                '{"results":[{"name":"new.png","error":{"code":"duplicate_attachment","message":"same bytes"}}]}'
            )
        )
        assert(fs.write(dir .. "/third.png", "z"))
        assert(
            fs.write(
                root .. "/upload.json",
                '{"results":[{"name":"third.png","attachment":{"id":"55443322-0000-4000-8000-000000000003",'
                    .. '"name":"third.png","size":1}}]}'
            )
        )

        -- Attach both files
        local out, code = dev(
            root,
            home,
            { "board", "attach", "11111111-a", dir .. "/new.png", dir .. "/third.png" }
        )

        -- Expect the refusal reported and the second file still uploaded
        testing.eq(code, 1)
        testing.ok(out:find("new.png: same bytes\nattached 55443322 third.png", 1, true), out)
        testing.eq(post_count(requests(root)), 2)
    end)

    testing.test("attach retries a busy answer after a nap and then uploads", function()
        -- Make Pomb answer busy once
        local root, home = sandbox()
        local dir = attach_files(root)
        assert(fs.write(root .. "/busy", "1"))

        -- Attach a file
        local out, code = dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

        -- Expect the file attached on the second try
        testing.eq(code, 0, out)
        testing.eq(out, "attached 99887766 new.png\n")
        testing.eq(post_count(requests(root)), 2)
    end)

    testing.test("attach gives up on a busy answer that stays", function()
        -- Make Pomb answer busy nine times
        local root, home = sandbox()
        local dir = attach_files(root)
        assert(fs.write(root .. "/busy", "9"))

        -- Attach a file
        local out, code = dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

        -- Expect a failure after three tries
        testing.eq(code, 1)
        testing.ok(out:find("Pomb answered 503", 1, true), out)
        testing.eq(post_count(requests(root)), 3)
    end)

    testing.test("attachments lists id prefix, size and name, or says there are none", function()
        -- Hold a card that has one attachment
        local root, home = sandbox()
        attach_files(root)

        -- List its attachments
        local out, code = dev(root, home, { "board", "attachments", "11111111-a" })
        testing.eq(code, 0, out)
        testing.eq(out, "abcdef12  2048  old.png\n")

        -- List them again once the card holds none
        assert(fs.write(root .. "/attachments.json", "[]"))
        out = dev(root, home, { "board", "attachments", "11111111-a" })
        testing.eq(out, "No attachments.\n")
    end)

    testing.test(
        "detach removes an attachment by id prefix and reports a missing permission",
        function()
            -- Detach an attachment by id prefix
            local root, home = sandbox()
            attach_files(root)
            local out, code = dev(root, home, { "board", "detach", "11111111-a", "abcd" })
            testing.eq(code, 0, out)
            testing.eq(out, "detached abcdef12 old.png\n")

            -- Expect a delete of that attachment
            local calls = requests(root)
            testing.ok(calls:find("DELETE /", 1, true), calls)
            testing.ok(
                calls:find(
                    "/api/tasks/" .. ID_A .. "/attachments/abcdef12-0000-4000-8000-000000000001",
                    1,
                    true
                ),
                calls
            )

            -- Detach again once Pomb denies the permission
            assert(
                fs.write(
                    root .. "/detach_body",
                    '{"code":"permission_denied","permission":"attachments.delete","message":"no"}'
                )
            )
            out, code = dev(root, home, { "board", "detach", "11111111-a", "abcd" })
            testing.eq(code, 1)
            testing.ok(out:find("lacks the attachments.delete permission", 1, true), out)

            -- Detach an id the card does not hold
            out, code = dev(root, home, { "board", "detach", "11111111-a", "ffff" })
            testing.eq(code, 1)
            testing.ok(out:find("holds no attachment with the id ffff.", 1, true), out)
        end
    )

    testing.test("download saves the bytes under the name and prints the path", function()
        -- Download an attachment into a given directory
        local root, home = sandbox()
        attach_files(root)
        local out_dir = support.tempdir()
        local out, code =
            dev(root, home, { "board", "download", "11111111-a", "abcd", "--out", out_dir })
        testing.eq(code, 0, out)
        testing.eq(out, out_dir .. "/old.png\n")
        testing.eq(fs.read(out_dir .. "/old.png"), "bytes of the file")

        -- Expect a GET of that attachment's file
        local calls = requests(root)
        testing.ok(calls:find("GET /", 1, true), calls)
        testing.ok(
            calls:find(
                "/api/tasks/" .. ID_A .. "/attachments/abcdef12-0000-4000-8000-000000000001/file",
                1,
                true
            ),
            calls
        )

        -- Download by name into the default directory
        out, code = dev(root, home, { "board", "download", "11111111-a", "old.png" })
        testing.eq(code, 0, out)
        local saved = out:gsub("\n$", "")
        testing.ok(saved:find("/old.png$"), saved)
        testing.eq(fs.read(saved), "bytes of the file")
    end)

    testing.test("download says so when it cannot make a temporary folder", function()
        -- Download into the default folder with a TMPDIR that does not exist
        local root, home = sandbox()
        attach_files(root)
        local out, code = dev(
            root,
            home,
            { "board", "download", "11111111-a", "old.png" },
            { env = { TMPDIR = root .. "/missing" } }
        )
        testing.eq(code, 1)
        testing.ok(out:find("Cannot make a temporary folder for the download.", 1, true), out)
    end)

    testing.test("download refuses an unknown or ambiguous attachment and a bad out dir", function()
        -- Hold a card with two attachments that share an id prefix
        local root, home = sandbox()
        attach_files(root)
        local second = ',{"id":"abcdef12-0000-4000-8000-000000000002","name":"b.png","size":1}]'
        assert(fs.write(root .. "/attachments.json", (ATTACHED:gsub("%]$", second))))

        -- Download by the shared prefix
        local out, code = dev(root, home, { "board", "download", "11111111-a", "abcd" })
        testing.eq(code, 1)
        testing.ok(out:find("matches more than one attachment", 1, true), out)

        -- Download an attachment the card does not hold
        out, code = dev(root, home, { "board", "download", "11111111-a", "ffff" })
        testing.eq(code, 1)
        testing.ok(out:find("holds no attachment with the id or name ffff.", 1, true), out)

        -- Download into a directory that does not exist
        out, code =
            dev(root, home, { "board", "download", "11111111-a", "b.png", "--out", "/no/dir" })
        testing.eq(code, 1)
        testing.ok(out:find("/no/dir is not a directory.", 1, true), out)
    end)

    testing.test("download reports Pomb's refusal and keeps a file already there", function()
        -- Make Pomb refuse the file and leave a file in the target directory
        local root, home = sandbox()
        attach_files(root)
        assert(fs.write(root .. "/file_status", "404"))
        local out_dir = support.tempdir()
        assert(fs.write(out_dir .. "/old.png", "mine"))

        -- Download the attachment into that directory
        local out, code =
            dev(root, home, { "board", "download", "11111111-a", "abcd", "--out", out_dir })

        -- Expect Pomb's refusal and the existing file untouched
        testing.eq(code, 1)
        testing.ok(out:find("Pomb answered 404: no such file", 1, true), out)
        testing.eq(fs.read(out_dir .. "/old.png"), "mine")
        testing.eq(#fs.list(out_dir), 1)
    end)
end

do
    local PLAIN_ADD = {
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

    local function add_args(name, extra)
        local args = { "board", "add", name }
        for _, word in ipairs(PLAIN_ADD) do
            args[#args + 1] = word
        end
        for _, word in ipairs(extra or {}) do
            args[#args + 1] = word
        end
        return args
    end

    local function local_cards()
        -- Open a local board
        local root, home = sandbox({
            project = table.concat({
                "[board]",
                'backend = "local"',
                'name = "mine"',
                "",
            }, "\n"),
        })

        -- Initialise it
        local out, code = dev(root, home, { "board", "init" })
        testing.eq(code, 0, out)

        -- Add three cards and keep their ids
        local ids = {}
        for _, name in ipairs({ "One", "Two", "Three" }) do
            local args = {
                "board",
                "add",
                name,
                "--size",
                "1",
                "--description",
                support.READY_DESCRIPTION,
                "--id-only",
            }
            for _, outcome in ipairs(support.READY_OUTCOMES) do
                args[#args + 1] = "--done-when"
                args[#args + 1] = outcome.name
            end
            for _, row in ipairs(support.READY_CHECKS) do
                args[#args + 1] = "--checks"
                args[#args + 1] = row
            end
            ids[name] = dev(root, home, args):gsub("%s+$", "")
        end

        -- Hand back the board with the ids by name
        return root, home, ids
    end

    local function backlog_names(root, home)
        local names = {}
        for line in
            dev(root, home, { "board", "ls", "--column", support.Column.BACKLOG }):gmatch("[^\n]+")
        do
            names[#names + 1] = line:match("(%S+)$")
        end
        return names
    end

    local function pomb_placed(extra)
        -- Add a Ready card with every field it needs
        local root, home = sandbox()
        local args = {
            "board",
            "add",
            "New",
            "--column",
            support.Column.READY,
            "--size",
            "1",
            "--description",
            V2,
            "--checks",
            "dev test",
            "--done-when",
            "a " .. board.JUDGEMENT,
            "--done-when",
            "b " .. board.JUDGEMENT,
            "--done-when",
            "c " .. board.JUDGEMENT,
        }

        -- Append the placement flags
        for _, word in ipairs(extra) do
            args[#args + 1] = word
        end

        -- Run it and hand back what Pomb saw
        local out, code = dev(root, home, args)
        return out, code, requests(root)
    end

    testing.test("add --top places the card first", function()
        -- Hold a local board with three cards
        local root, home = local_cards()

        -- Add a card at the top and expect it first
        local out, code = dev(root, home, add_args("Top", { "--top" }))
        testing.eq(code, 0, out)
        testing.eq(backlog_names(root, home), { "Top", "One", "Two", "Three" })

        -- Place a card at the top on Pomb and expect position zero
        local _, status, calls = pomb_placed({ "--top" })
        testing.eq(status, 0)
        testing.ok(calls:find('"position":0', 1, true), calls)
        testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    end)

    testing.test("add --before places the card directly above CARD", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Add a card before the third and expect it there
        local out, code = dev(root, home, add_args("Mid", { "--before", ids.Three }))
        testing.eq(code, 0, out)
        testing.eq(backlog_names(root, home), { "One", "Two", "Mid", "Three" })

        -- Place a card before another on Pomb and expect the lookup and position
        local _, status, calls = pomb_placed({ "--before", "11111111-b" })
        testing.eq(status, 0)
        testing.ok(calls:find("/tasks?limit=1000", 1, true), calls)
        testing.ok(calls:find('"position":1', 1, true), calls)
    end)

    testing.test("add --after places the card directly below CARD", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Add a card after the first and expect it there
        local out, code = dev(root, home, add_args("Mid", { "--after", ids.One }))
        testing.eq(code, 0, out)
        testing.eq(backlog_names(root, home), { "One", "Mid", "Two", "Three" })

        -- Place a card after another on Pomb and expect its position
        local _, status, calls = pomb_placed({ "--after", "11111111-a" })
        testing.eq(status, 0)
        testing.ok(calls:find('"position":1', 1, true), calls)
    end)

    testing.test("add refuses two placement flags and a CARD in another column", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Add with two placement flags
        local out, code = dev(root, home, add_args("Bad", { "--top", "--before", ids.One }))
        testing.eq(code, 2, out)
        out, code = dev(root, home, add_args("Bad", { "--before", ids.One, "--after", ids.Two }))
        testing.eq(code, 2, out)

        -- Add into a column other than the one the placement card is in
        out, code = dev(
            root,
            home,
            add_args("Bad", { "--column", support.Column.ICEBOX, "--after", ids.One })
        )
        testing.eq(code, 2, out)
        testing.ok(
            out:find(support.COLUMN_NAME.BACKLOG, 1, true)
                and out:find(support.COLUMN_NAME.ICEBOX, 1, true),
            out
        )
        testing.eq(backlog_names(root, home), { "One", "Two", "Three" })

        -- Add after a card that does not exist
        out, code = dev(root, home, add_args("Bad", { "--after", "zzzzzzzz" }))
        testing.eq(code, 1, out)
        testing.eq(backlog_names(root, home), { "One", "Two", "Three" })

        -- Place on Pomb with two flags and with a card in another column
        local pomb_out, status, calls = pomb_placed({ "--top", "--after", "11111111-a" })
        testing.eq(status, 2, pomb_out)
        testing.eq(calls:find("POST /", 1, true), nil)
        pomb_out, status, calls = pomb_placed({ "--after", "cccccccc" })
        testing.eq(status, 2, pomb_out)
        testing.eq(calls:find("POST /", 1, true), nil)
    end)

    testing.test("add --top --id-only prints the id alone", function()
        -- Hold a local board with three cards
        local root, home = local_cards()

        -- Add a card at the top and expect only its id
        local out, code = dev(root, home, add_args("Top", { "--top", "--id-only" }))
        testing.eq(code, 0, out)
        testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

        -- Place a card at the top on Pomb and expect only its id
        local pomb_out, status = pomb_placed({ "--top", "--id-only" })
        testing.eq(status, 0, pomb_out)
        testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
    end)

    testing.test("add --before --id-only prints the id alone", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Add a card before the third and expect only its id
        local out, code = dev(root, home, add_args("Mid", { "--before", ids.Three, "--id-only" }))
        testing.eq(code, 0, out)
        testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

        -- Place a card before another on Pomb and expect only its id
        local pomb_out, status = pomb_placed({ "--before", "11111111-b", "--id-only" })
        testing.eq(status, 0, pomb_out)
        testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
    end)

    testing.test("add --after --id-only prints the id alone", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Add a card after the first and expect only its id
        local out, code = dev(root, home, add_args("Mid", { "--after", ids.One, "--id-only" }))
        testing.eq(code, 0, out)
        testing.ok(out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), out)

        -- Place a card after another on Pomb and expect only its id
        local pomb_out, status = pomb_placed({ "--after", "11111111-a", "--id-only" })
        testing.eq(status, 0, pomb_out)
        testing.ok(pomb_out:match("^%x%x%x%x%x%x%x%x%-[%x%-]+\n?$"), pomb_out)
    end)

    testing.test("add exits 1 when the move after it fails", function()
        -- Refuse the move that places the added card
        local backend = fake(sample())
        function backend:move()
            return nil, "pomb refused"
        end

        -- Add a card at the top of its column
        local args = new_card_args()
        args[#args + 1] = "--top"
        local result = cmd_board.run("add", args, backend)

        -- Report the card as added but not placed
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("cccccccc was added to Backlog but not placed.", 1, true),
            result.message
        )
        testing.ok(result.unqueued)
    end)

    local function crowded(rooms)
        local mover = planned()
        mover.column = support.COLUMN_NAME.VERIFY
        mover.outcomes = { { id = "s1", name = "a", done = false } }

        -- Hold a card that fills Review
        local held = {
            id = ID_A,
            name = "Held",
            column = support.COLUMN_NAME.REVIEW,
            size = "1 Pomodoro",
            color = "yellow",
            description = V2,
            labels = {},
            checks = {},
            outcomes = {},
        }

        -- Free the room after the given number of tries
        local backend = fake({ mover, held })
        local tries = 0
        function backend:limits()
            tries = tries + 1
            local at = tries <= rooms and 1 or 2
            return { columns = { [support.COLUMN_NAME.REVIEW] = at }, units = {}, groups = {} }
        end
        return backend
    end

    local function ticking(naps)
        local clock = 0
        return {
            random = function()
                return 0
            end,
            nap = function(seconds)
                naps[#naps + 1] = seconds
                clock = clock + seconds
            end,
            now = function()
                return clock
            end,
        }
    end

    testing.test("move names the full column with its count and limit", function()
        -- Move into a column that is full
        local backend = crowded(1)
        local result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

        -- Expect a refusal that names the holder and the limit
        testing.eq(result.code, 3)
        testing.eq(
            result.message,
            support.COLUMN_NAME.REVIEW
                .. " holds 1 card ("
                .. ID_A:sub(1, board.MIN_PREFIX)
                .. "), at its limit of 1. Land one first."
        )

        -- Expect the refused move never sent
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the refused move was sent")
        end

        -- Move again when Pomb itself refuses the move as full
        backend = crowded(0)
        function backend:move()
            return nil, "no room", "full"
        end
        result = cmd_board.run("move", { "cccccccc", support.Column.REVIEW }, backend)
        testing.eq(result.code, 3)
        testing.eq(result.message, "Pomb refused the move: no room")
    end)

    testing.test("move wait retries a full column until room frees", function()
        -- Hold a column that frees up after two tries
        local backend = crowded(2)
        local naps = {}
        local args = { "cccccccc", support.Column.REVIEW, "--wait", "60" }

        -- Move into it with a wait
        local result = cmd_board.move(backend, args, ticking(naps))

        -- Expect the move to land after two pauses
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to " .. support.COLUMN_NAME.REVIEW)
        testing.eq(naps, { 5, 7.5 })

        -- Expect exactly one move sent
        local moves = 0
        for _, call in ipairs(backend.calls) do
            moves = moves + (call[1] == "move" and 1 or 0)
        end
        testing.eq(moves, 1)
    end)

    testing.test("waiting.move.backs.off while the column stays full", function()
        -- Hold a column that stays full
        local backend = crowded(100)
        local naps = {}
        local args = { "cccccccc", support.Column.REVIEW, "--wait", "600" }

        -- Move into it and wait out the whole bound
        cmd_board.move(backend, args, ticking(naps))

        -- Expect the pauses to grow and stop at the bound
        testing.eq(naps[1], 5)
        testing.eq(naps[2], 7.5)
        testing.eq(naps[3], 11.25)
        for i = 2, #naps - 1 do
            testing.ok(naps[i] >= naps[i - 1], "the pause shrank at " .. i)
            testing.ok(naps[i] <= 30, "the pause passed the bound at " .. i)
        end
        testing.eq(naps[#naps - 1], 30)
    end)

    testing.test("move wait gives up at its timeout with the full status", function()
        -- Hold a column that stays full
        local backend = crowded(100)
        local naps = {}
        local args = { "cccccccc", support.Column.REVIEW, "--wait", "40" }

        -- Move into it with a wait of forty seconds
        local result = cmd_board.move(backend, args, ticking(naps))

        -- Expect the full status after the pauses that fit
        testing.eq(result.code, 3)
        testing.eq(naps, { 5, 7.5, 11.25, 16.25 })

        -- Move again with a wait that is no number
        args[4] = "soon"
        result = cmd_board.move(backend, args)

        -- Expect a usage error
        testing.eq(result.code, 2)
    end)

    local function flight_group(rooms)
        -- Hold a card ready to be taken
        local taker = planned()
        taker.column = support.COLUMN_NAME.BLOCKED

        -- Hold a card that fills the in-flight group
        local held = {
            id = ID_A,
            name = "Held",
            column = support.COLUMN_NAME.PROGRESS,
            size = "1 Pomodoro",
            color = "yellow",
            description = V2,
            labels = {},
            checks = {},
            outcomes = {},
        }

        -- Free the room after the given number of tries and stub the claim
        local backend = fake({ taker, held })
        local tries = 0
        function backend:limits()
            tries = tries + 1
            local limit = tries <= rooms and 1 or 2
            local group = { columns = { support.COLUMN_NAME.PROGRESS }, limit = limit }
            return { columns = {}, units = {}, groups = { group } }
        end
        function backend:claim(id)
            backend.calls[#backend.calls + 1] = { "claim", id }
            return nil, "claim stubbed"
        end
        return backend
    end

    local function claim_calls(backend)
        local count = 0
        for _, call in ipairs(backend.calls) do
            count = count + (call[1] == "claim" and 1 or 0)
        end
        return count
    end

    local TAKE_AS = { "cccccccc", "--as", "dotfiles/implementer/cccccccc" }

    local function take_args(...)
        local args = {}
        for _, word in ipairs(TAKE_AS) do
            args[#args + 1] = word
        end
        for _, word in ipairs({ ... }) do
            args[#args + 1] = word
        end
        return args
    end

    testing.test("take.waits.for.room.under.the.in-flight.limit", function()
        -- Hold a group that frees up after two tries
        local backend = flight_group(2)
        local naps = {}

        -- Take a card with a wait
        local result = cmd_board.take(backend, take_args("--wait", "60"), ticking(naps))

        -- Expect two pauses and one claim
        testing.eq(naps, { 5, 7.5 })
        testing.eq(result.message, "Claim stubbed.")
        testing.eq(claim_calls(backend), 1)
    end)

    testing.test("take.wait.gives.up.at.the.bound.with.exit.3", function()
        -- Hold a group that stays full
        local backend = flight_group(100)
        local naps = {}

        -- Take a card with a wait of forty seconds
        local result = cmd_board.take(backend, take_args("--wait", "40"), ticking(naps))

        -- Expect the full status after the pauses that fit and no claim
        testing.eq(result.code, 3)
        testing.eq(naps, { 5, 7.5, 11.25, 16.25 })
        testing.eq(claim_calls(backend), 0)
        testing.ok(
            result.message:find("at the limit of 1. Land one first.", 1, true),
            result.message
        )

        -- Take a card with no wait
        backend = flight_group(100)
        naps = {}
        result = cmd_board.take(backend, take_args(), ticking(naps))

        -- Expect the full status at once
        testing.eq(result.code, 3)
        testing.eq(naps, {})
        testing.eq(claim_calls(backend), 0)
    end)

    testing.test("take.wait.refuses.a.bad.number.of.seconds", function()
        -- Hold a group with room
        local backend = flight_group(0)

        -- Take a card with a wait that is no whole number in range
        for _, seconds in ipairs({ "soon", "1.5", "86401" }) do
            local result = cmd_board.take(backend, take_args("--wait", seconds))
            testing.eq(result.code, 2)
        end

        -- Expect no claim made
        testing.eq(claim_calls(backend), 0)
    end)

    local function local_card_state(home, id)
        local doc = assert(json.decode(assert(fs.read(support.board_file(home, "mine")))))
        for _, card in ipairs(doc.cards) do
            if card.id:sub(1, #id) == id then
                return card
            end
        end
    end

    testing.test("take --from moves the claim and notes both names", function()
        -- Hold a local board with three cards
        local root, home, ids = local_cards()

        -- Take a card as the runner
        local out, code = dev(root, home, { "board", "take", ids.One }, { agent = "r/runner" })
        testing.eq(code, 0, out)

        -- Take it over from the runner as the lead
        out, code = dev(
            root,
            home,
            { "board", "take", ids.One, "--from", "r/runner" },
            { agent = "r/lead" }
        )
        testing.eq(code, 0, out)

        -- Expect the claim to belong to the lead
        local card = local_card_state(home, ids.One)
        testing.eq(card.claim.claimant, "r/lead")

        -- Expect the handoff noted in the comments
        local bodies = {}
        for _, comment in ipairs(card.comments) do
            bodies[#bodies + 1] = comment.body
        end
        local text = table.concat(bodies, "\n")
        testing.ok(
            text:find("handoff: r/runner released the claim and r/lead took it", 1, true),
            text
        )

        -- Release the card
        dev(root, home, { "board", "release", ids.One }, { agent = "r/lead" })
    end)

    testing.test(
        "take --from refuses a name that is not the claimant and changes nothing",
        function()
            -- Hold a local board with a card the runner holds
            local root, home, ids = local_cards()
            dev(root, home, { "board", "take", ids.One }, { agent = "r/runner" })

            -- Take it over from a name that is not the claimant
            local out, code = dev(
                root,
                home,
                { "board", "take", ids.One, "--from", "r/other" },
                { agent = "r/lead" }
            )
            testing.eq(code, 1, out)
            testing.ok(out:find("is claimed by r/runner, not by r/other", 1, true), out)
            testing.eq(local_card_state(home, ids.One).claim.claimant, "r/runner")

            -- Take over a card that has no claim
            out, code = dev(
                root,
                home,
                { "board", "take", ids.Two, "--from", "r/runner" },
                { agent = "r/lead" }
            )
            testing.eq(code, 1, out)
            testing.ok(out:find("has no claim", 1, true), out)
            testing.eq(local_card_state(home, ids.Two).claim, nil)

            -- Release the runner's card
            dev(root, home, { "board", "release", ids.One }, { agent = "r/runner" })
        end
    )
end

do
    local LANES = '"swimlanes":[{"id":"lane-parity","name":"Parity"},'
        .. '{"id":"lane-fixes","name":"Fixes"}]'

    local ARCHIVED_LANES = '"swimlanes":[{"id":"lane-parity","name":"Parity"},'
        .. '{"id":"lane-fixes","name":"Fixes","archived":true}]'

    local function laned(lane_fields, lanes)
        local tasks = {}
        for _, task in ipairs(lane_fields) do
            local column_id = task.column or READY_COLUMN
            tasks[#tasks + 1] = support.pomb_export_task({
                id = task.id,
                name = task.name,
                column_id = column_id,
                swimlane_id = task.lane,
                position = task.position,
                color_id = false,
            })
        end
        return sandbox({
            detail = (DETAIL:gsub('"swimlanes":%[%]', lanes or LANES, 1)),
            export = '{"tasks":[' .. table.concat(tasks, ",") .. "]}",
        })
    end

    local LANED_TASKS = {
        { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
        { id = ID_B, name = "Bravo", lane = "lane-parity", position = 3 },
        { id = ID_C, name = "Charlie", lane = "lane-parity", position = 2 },
    }

    testing.test("pomb orders cards by lane then position", function()
        -- Hold cards in two lanes
        local root, home = laned(LANED_TASKS)

        -- List the Ready column
        local out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
        testing.eq(code, 0, out)

        -- Read each row's lane and name
        local rows = {}
        local pattern = support.COLUMN_NAME.READY .. "%s+(%S+)%s+%S+%s+%S+%s+(%S+)"
        for lane, name in out:gmatch(pattern) do
            rows[#rows + 1] = lane .. " " .. name
        end

        -- Expect the lanes in order and the cards by position
        testing.eq(rows, { "Parity Charlie", "Parity Bravo", "Fixes Alpha" })
    end)

    testing.test("pomb puts column order before lane order", function()
        -- Hold cards in two lanes with one in the Backlog
        local root, home = laned({
            { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
            { id = ID_B, name = "Bravo", lane = "lane-parity", position = 3 },
            {
                id = ID_C,
                name = "Charlie",
                lane = "lane-fixes",
                position = 2,
                column = BACKLOG_COLUMN,
            },
        })

        -- List every column
        local out, code = dev(root, home, { "board", "ls" })
        testing.eq(code, 0, out)

        -- Read each row's name
        local names = {}
        for line in out:gmatch("[^\n]+") do
            names[#names + 1] = line:match("(%S+)$")
        end

        -- Expect the column order to come before the lane order
        testing.eq(names, { "Charlie", "Bravo", "Alpha" })
    end)

    testing.test("pomb sorts a card in an unknown lane last with no lane name", function()
        -- Hold a card in a lane the board lacks beside the laned cards
        local tasks = { { id = ID_D, name = "Delta", lane = "lane-gone", position = 0 } }
        for _, task in ipairs(LANED_TASKS) do
            tasks[#tasks + 1] = task
        end
        local root, home = laned(tasks)

        -- List the Ready column
        local out = dev(root, home, { "board", "ls", "--column", support.Column.READY })

        -- Read each row's lane and name
        local rows = {}
        local pattern = support.COLUMN_NAME.READY .. "%s+(%S+)%s+%S+%s+%S+%s+(%S+)"
        for lane, name in out:gmatch(pattern) do
            rows[#rows + 1] = lane .. " " .. name
        end

        -- Expect the unknown lane last with no lane name
        testing.eq(rows, { "Parity Charlie", "Parity Bravo", "Fixes Alpha", "- Delta" })
    end)

    testing.test("ls and show print the lane of a card", function()
        local root, home = laned(LANED_TASKS)
        local out = dev(root, home, { "board", "show", "11111111-a" })
        testing.ok(out:find(support.COLUMN_NAME.READY .. "  Fixes  ", 1, true), out)
        root, home = sandbox()
        out = dev(root, home, { "board", "ls", "--column", support.Column.READY })
        testing.ok(not out:find("Fixes", 1, true), out)
        testing.ok(not out:find("Parity", 1, true), out)
    end)

    testing.test("add with a lane puts the card in that lane", function()
        -- Hold a laned board
        local root, home = laned(LANED_TASKS)

        -- Build an add with no lane
        local args = {
            "board",
            "add",
            "New",
            "--size",
            "1",
            "--problem",
            "x",
            "--change",
            "x",
            "--out-of-scope",
            "y",
            "--done-when",
            "a",
        }

        -- Add it and expect no lane sent
        local out, code = dev(root, home, args)
        testing.eq(code, 0, out)
        testing.ok(not requests(root):find("swimlane_id", 1, true), requests(root))

        -- Add it again with a lane and expect that lane sent
        table.insert(args, "--lane")
        table.insert(args, "fixes")
        out, code = dev(root, home, args)
        testing.eq(code, 0, out)
        testing.ok(requests(root):find('"swimlane_id":"lane-fixes"', 1, true), requests(root))
    end)

    testing.test("move keeps the lane unless a lane is given", function()
        -- Hold a laned board
        local root, home = laned(LANED_TASKS)

        -- Move a card with no lane given and expect none sent
        local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.ICEBOX })
        testing.eq(code, 0, out)
        testing.ok(requests(root):find("/api/tasks/" .. ID_A .. "/move", 1, true), out)
        testing.ok(not requests(root):find("swimlane_id", 1, true), requests(root))

        -- Move a card with a lane and expect that lane sent
        out, code = dev(
            root,
            home,
            { "board", "move", "11111111-a", support.Column.ICEBOX, "--lane", "Parity" }
        )
        testing.eq(code, 0, out)
        testing.ok(requests(root):find('"swimlane_id":"lane-parity"', 1, true), requests(root))
    end)

    testing.test("ls and next with a lane list only that lane", function()
        -- Hold a laned board
        local root, home = laned(LANED_TASKS)

        -- List a column for one lane
        local out, code =
            dev(root, home, { "board", "ls", "--column", support.Column.READY, "--lane", "parity" })
        testing.eq(code, 0, out)
        testing.ok(out:find("Charlie", 1, true) and out:find("Bravo", 1, true), out)
        testing.ok(not out:find("Alpha", 1, true), out)

        -- Ask for the next card of another lane
        out, code = dev(root, home, { "board", "next", "--lane", "Fixes" })
        testing.eq(code, 0, out)
        testing.ok(requests(root):find("&swimlane_id=lane-fixes", 1, true), requests(root))
    end)

    testing.test("a lane the board lacks is refused", function()
        -- Hold a laned board
        local root, home = laned(LANED_TASKS)

        -- Name a lane it lacks in four commands
        for _, args in ipairs({
            { "board", "ls", "--lane", "Features" },
            { "board", "next", "--lane", "Features" },
            { "board", "move", "11111111-a", support.Column.ICEBOX, "--lane", "Features" },
            { "board", "add", "New", "--lane", "Features" },
        }) do
            local out, code = dev(root, home, args)
            testing.eq(code, 2, out)
            testing.ok(
                out:find("Unknown lane Features. The lanes are Parity, Fixes.", 1, true),
                out
            )
        end

        -- Name a lane on a board with no lanes
        root, home = sandbox()
        local out, code = dev(root, home, { "board", "ls", "--lane", "Parity" })
        testing.eq(code, 2, out)
        testing.ok(out:find("The board has no lanes", 1, true), out)
    end)

    testing.test("pomb next asks each lane in lane order", function()
        local root, home = laned(LANED_TASKS)
        local _, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0)
        local calls = requests(root)
        local parity = calls:find("&swimlane_id=lane-parity", 1, true)
        testing.ok(parity, calls)
        local fixes = calls:find("&swimlane_id=lane-fixes", 1, true)
        testing.ok(fixes == nil or parity < fixes, calls)
    end)

    testing.test("pomb next-last-pass asks each lane, then once with no lane filter", function()
        local root, home = laned(LANED_TASKS)
        override(root, { { path = "*?*swimlane_id=*", body = '{"items":[],"next_cursor":null}' } })
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        local calls = requests(root)
        local parity = calls:find("&swimlane_id=lane-parity", 1, true)
        local fixes = calls:find("&swimlane_id=lane-fixes", 1, true)
        testing.ok(parity and fixes and parity < fixes, calls)
        local last_ready
        for line in calls:gmatch("[^\n]+") do
            if line:find("ready=true", 1, true) then
                last_ready = line
            end
        end
        testing.ok(last_ready and not last_ready:find("swimlane_id", 1, true), calls)
        testing.ok(calls:find(last_ready, 1, true) > fixes, calls)
    end)

    testing.test("pomb next on a one lane board sends no lane filter", function()
        local root, home = sandbox()
        local _, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0)
        testing.eq(requests(root):find("swimlane_id", 1, true), nil)
    end)

    testing.test("board-ls-archived-lane", function()
        local root, home = laned(LANED_TASKS, ARCHIVED_LANES)
        local out, code = dev(root, home, { "board", "ls", "--column", support.Column.READY })
        testing.eq(code, 0, out)
        testing.ok(out:find("Charlie", 1, true) and out:find("Bravo", 1, true), out)
        testing.ok(not out:find("Alpha", 1, true), out)
        out, code =
            dev(root, home, { "board", "ls", "--column", support.Column.READY, "--lane", "Fixes" })
        testing.eq(code, 0, out)
        testing.ok(out:find("Alpha", 1, true), out)
        testing.ok(not out:find("Bravo", 1, true), out)
        out, code = dev(root, home, { "board", "show", "11111111-a" })
        testing.eq(code, 0, out)
        testing.ok(out:find("Alpha", 1, true), out)
    end)

    testing.test("board-next-archived-lane", function()
        local only_archived = {
            { id = ID_A, name = "Alpha", lane = "lane-fixes", position = 1 },
        }
        local root, home = laned(only_archived, ARCHIVED_LANES)
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.ok(not out:find(ID_A:sub(1, 8), 1, true), out)
        testing.ok(not requests(root):find("&swimlane_id=lane-fixes", 1, true), requests(root))
        root, home = laned(LANED_TASKS, ARCHIVED_LANES)
        out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.ok(not out:find(ID_A:sub(1, 8), 1, true), out)
    end)

    testing.test("pomb next skips a Ready card whose question is unanswered", function()
        local root, home = sandbox()
        assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.eq(out, "No ready cards.\n")
    end)

    testing.test("pomb next offers a Ready card whose question is answered", function()
        local root, home = sandbox()
        assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format('{"choice":1}')))
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.ok(out:find("Ready", 1, true), out)
    end)

    testing.test("pomb move to Ready refuses a card with an unanswered question", function()
        local export = export_with_first_card({
            column_id = BACKLOG_COLUMN,
            description = PLANNED_TEXT,
            subtasks = SUBTASKS,
            fields = READY_FIELDS,
        })
        local root, home = sandbox({ export = export })
        assert(fs.write(root .. "/comments.json", QUESTION_COMMENT:format("null")))
        local out, code = dev(root, home, { "board", "move", "11111111-a", support.Column.READY })
        testing.eq(code, 1, out)
        testing.ok(out:find("unanswered question, comment qqqqqqqq", 1, true), out)
        testing.eq(requests(root):find("/move", 1, true), nil)
    end)

    testing.test("pomb next falls through to the next lane when one has no card", function()
        local root, home = laned(LANED_TASKS)
        override(
            root,
            { { path = "*?*swimlane_id=lane-parity*", body = '{"items":[],"next_cursor":null}' } }
        )
        local out, code = dev(root, home, { "board", "next" })
        testing.eq(code, 0, out)
        testing.ok(out:find(ID_A:sub(1, 8), 1, true), out)
        local calls = requests(root)
        testing.ok(calls:find("&swimlane_id=lane-fixes", 1, true), calls)
    end)
end

do
    local PROOF = { commit = "abcdef1234", change = "klmnopqrst" }

    local function proof_backend(parts)
        local card = colored("green")
        card.column = parts.column or support.COLUMN_NAME.VERIFY
        card.labels = parts.labels or card.labels
        card.checks = parts.checks or card.checks
        card.outcomes = outcomes(1, parts.ticked and 1 or 0)
        local backend = fake({ card })
        backend.root = "/proof"
        backend.listed = {}
        if parts.landed then
            backend.listed[#backend.listed + 1] = { body = "Landed commit abcdef1234 on trunk." }
        end
        if parts.check then
            local rows = type(parts.check) == "table" and parts.check
                or {
                    { run = support.READY_CHECKS[1], result = check.Result.PASS, run_id = "ab12" },
                }
            backend.listed[#backend.listed + 1] = { body = check.record(PROOF, rows, false) }
        end
        for _, kind in ipairs(parts.reviews or {}) do
            backend.listed[#backend.listed + 1] = {
                body = review.record(kind, "r/" .. kind, PROOF, "clean"),
            }
        end
        return backend
    end

    local function proof_move(backend, column)
        local opts = {
            state = function()
                return PROOF
            end,
        }
        return cmd_board.move(backend, { "cccccccc", column }, opts)
    end

    testing.test("a move into Release without a passing check is refused", function()
        local backend = proof_backend({ ticked = true, reviews = { "code", "style" } })
        local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("cannot move to Release", 1, true), result.message)
        testing.ok(result.message:find("dev board check", 1, true), result.message)
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the card moved")
        end
    end)

    testing.test("a move into Release without both reviews is refused", function()
        local backend = proof_backend({ ticked = true, check = true, reviews = { "code" } })
        local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("No style review", 1, true), result.message)
    end)

    testing.test("a move into Release with an unticked outcome is refused", function()
        local backend = proof_backend({ check = true, reviews = { "code", "style" } })
        local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
    end)

    testing.test("a fully proven card moves into Release", function()
        local backend =
            proof_backend({ ticked = true, check = true, reviews = { "code", "style" } })
        local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Release")
    end)

    testing.test("a move into Done without a passing check is refused", function()
        local backend = proof_backend({ ticked = true, reviews = { "code", "style" } })
        local result = proof_move(backend, support.COLUMN_NAME.DONE)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("dev board check", 1, true), result.message)
    end)

    local function empty_move(backend, column, holds, extra)
        local opts = {
            holds = holds,
            state = function()
                return nil, "The working-copy commit is empty. There is no change to land."
            end,
            workspace_problem = function()
                return "This is not the card's workspace."
            end,
            clean_up = function()
                error("a workspace was removed")
            end,
        }
        for key, value in pairs(extra or {}) do
            opts[key] = value
        end
        return cmd_board.move(backend, { "cccccccc", column or support.COLUMN_NAME.DONE }, opts)
    end

    local function trunk_holds()
        return true
    end

    local function trunk_lacks()
        return false
    end

    for _, column in ipairs({ support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE }) do
        testing.test(
            "a landed card moves to " .. column .. " with an empty working copy",
            function()
                local backend = proof_backend({ ticked = true, landed = true })
                local result = empty_move(backend, column, trunk_holds)
                testing.eq(result.code, nil)
                testing.eq(result.output, "moved cccccccc to " .. column)
            end
        )
    end

    testing.test("a landed card asks whether trunk holds the commit its note names", function()
        local backend = proof_backend({ ticked = true, landed = true })
        local asked
        local result = empty_move(backend, nil, function(_, commit, rev)
            asked = { commit = commit, rev = rev }
            return true
        end)
        testing.eq(result.code, nil)
        testing.eq(asked.commit, "abcdef1234")
        testing.eq(asked.rev, "trunk()")
    end)

    testing.test(
        "a card whose notes cannot be read is refused with an empty working copy",
        function()
            local backend = proof_backend({ ticked = true, landed = true })
            backend.listed_error = "no notes"
            local result = empty_move(backend, nil, trunk_holds)
            testing.eq(result.code, 1)
        end
    )

    testing.test(
        "a card whose landed commit is not on trunk is refused with an empty working copy",
        function()
            local backend = proof_backend({ ticked = true, landed = true })
            local result = empty_move(backend, nil, trunk_lacks)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("There is no change to land", 1, true), result.message)
        end
    )

    testing.test("a card with no landed note is refused with an empty working copy", function()
        local backend = proof_backend({ ticked = true })
        local result = empty_move(backend, nil, trunk_holds)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("There is no change to land", 1, true), result.message)
        testing.ok(
            result.message:find("dev board label cccccccc +no-change", 1, true),
            result.message
        )
    end)

    testing.test(
        "a landed card with an unticked outcome is refused with an empty working copy",
        function()
            local backend = proof_backend({ landed = true })
            local result = empty_move(backend, nil, trunk_holds)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
        end
    )

    testing.test("a card labelled no-change moves to Done with an empty working copy", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        local result = empty_move(backend)
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("a no-change card moved to Done removes its workspace", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        backend.root = "/w/cccccccc"
        local cleaned = {}
        local result = empty_move(backend, nil, nil, {
            workspace_problem = function()
                return nil
            end,
            clean_up = function(root, short)
                cleaned[#cleaned + 1] = { root, short }
                return table.concat({
                    "",
                    "Deleted bookmark cccccccc",
                    "The workspace is gone.",
                }, "\n")
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(
            result.output,
            "moved cccccccc to Done\nDeleted bookmark cccccccc\nThe workspace is gone."
        )
        testing.eq(cleaned, { { "/w/cccccccc", "cccccccc" } })
    end)

    testing.test("a no-change card keeps a workspace with uncommitted changes", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        backend.root = "/w/cccccccc"
        local kept = "Kept the workspace. /w/cccccccc holds changes not in a commit."
        local result = empty_move(backend, nil, nil, {
            workspace_problem = function()
                return nil
            end,
            clean_up = function()
                return "\n" .. kept
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done\n" .. kept)
        testing.eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.DONE })
    end)

    testing.test("a no-change card moved from a git main checkout keeps workspaces", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        backend.root = "/projects/repo"
        local result = empty_move(backend, nil, nil, {
            workspace_problem = function()
                return nil
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("a no-change card moved from another folder keeps workspaces", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        local result = empty_move(backend)
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    local WORKSPACE = "/w/cccccccc"
    local UNLANDED = { "abc123 feat: x", "uncommitted changes" }

    local function proven_backend()
        return proof_backend({ ticked = true, check = true, reviews = { "code", "style" } })
    end

    local function done_move(backend, extra)
        local opts = {
            state = function()
                return PROOF
            end,
            clean_up = function()
                error("a workspace was removed")
            end,
        }
        for key, value in pairs(extra) do
            opts[key] = value
        end
        return cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.DONE }, opts)
    end

    testing.test("a move to Done refuses a workspace that holds unlanded work", function()
        local backend = proven_backend()
        local result = done_move(backend, {
            workspace_work = function(root, short)
                testing.eq({ root, short }, { "/proof", "cccccccc" })
                return WORKSPACE, UNLANDED
            end,
        })
        testing.eq(result.code, 1)
        testing.eq(
            result.message,
            "Card cccccccc cannot move to Done. Its workspace /w/cccccccc holds unlanded work: "
                .. "abc123 feat: x, uncommitted changes. "
                .. "Land it with `dev board land cccccccc`, which also finishes a land that stopped "
                .. "after its push, or abandon it first."
        )
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the card moved")
        end
    end)

    testing.test("a move to Done refuses a workspace it cannot read", function()
        local result = done_move(proven_backend(), {
            workspace_work = function()
                return WORKSPACE, nil, "no such repo"
            end,
        })
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find(
                "Its workspace /w/cccccccc could not be read: No such repo.",
                1,
                true
            ),
            result.message
        )
    end)

    testing.test("a move to Done removes an empty workspace", function()
        local removed = {}
        local result = done_move(proven_backend(), {
            workspace_work = function()
                return WORKSPACE, {}
            end,
            clean_up = function(root, short)
                removed[#removed + 1] = { root, short }
                return "\nThe workspace is gone."
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done\nThe workspace is gone.")
        testing.eq(removed, { { "/proof", "cccccccc" } })
    end)

    testing.test("a card with no workspace moves to Done as before", function()
        local result = done_move(proven_backend(), {
            workspace_work = function()
                return nil
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("a landed move to Done leaves the workspace to land", function()
        local backend = proof_backend({ ticked = true })
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.DONE }, {
            landed = true,
            workspace_work = function()
                error("the workspace was read")
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("a move among In Progress, Review and Verify never reads the workspace", function()
        local backend = proof_backend({ ticked = true })
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.REVIEW }, {
            workspace_work = function()
                error("the workspace was read")
            end,
            clean_up = function()
                error("a workspace was removed")
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Review")
    end)

    local function leaving(opts)
        opts = opts or {}
        local card = colored("green")
        card.column = opts.from or support.COLUMN_NAME.PROGRESS
        if not opts.planned then
            card.outcomes = outcomes(1, 1)
        end
        local backend = fake({ card })
        backend.root = "/proof"
        return backend
    end

    for _, column in ipairs({
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.ICEBOX,
    }) do
        testing.test("a move to " .. column .. " removes an empty workspace", function()
            local backend = leaving()
            local removed = {}
            local result = cmd_board.move(backend, { "cccccccc", column }, {
                workspace_work = function()
                    return WORKSPACE, {}
                end,
                clean_up = function(root, short)
                    removed[#removed + 1] = { root, short }
                    return "\nThe workspace is gone."
                end,
            })
            testing.eq(result.code, nil)
            testing.eq(result.output, "moved cccccccc to " .. column .. "\nThe workspace is gone.")
            testing.eq(removed, { { "/proof", "cccccccc" } })
        end)

        testing.test("a move to " .. column .. " keeps a workspace that holds work", function()
            local backend = leaving()
            local result = cmd_board.move(backend, { "cccccccc", column }, {
                workspace_work = function()
                    return WORKSPACE, UNLANDED
                end,
                clean_up = function()
                    error("a workspace was removed")
                end,
            })
            testing.eq(result.code, nil)
            testing.eq(
                result.output,
                "moved cccccccc to "
                    .. column
                    .. "\nKept the workspace /w/cccccccc. It holds unlanded work."
            )
            testing.eq(backend.calls[#backend.calls], { "move", ID_C, column })
        end)
    end

    testing.test("a move from In Progress to Ready removes an empty workspace", function()
        local backend = leaving({ planned = true })
        local removed = {}
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.READY }, {
            workspace_work = function()
                return WORKSPACE, {}
            end,
            clean_up = function(root, short)
                removed[#removed + 1] = { root, short }
                return "\nThe workspace is gone."
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Ready\nThe workspace is gone.")
        testing.eq(removed, { { "/proof", "cccccccc" } })
    end)

    testing.test("a move from Icebox to Ready keeps an empty workspace", function()
        local backend = leaving({ from = support.COLUMN_NAME.ICEBOX, planned = true })
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.READY }, {
            workspace_work = function()
                error("the workspace was read")
            end,
            clean_up = function()
                error("a workspace was removed")
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Ready")
    end)

    testing.test("a move to Blocked keeps a workspace it cannot read and says so", function()
        local backend = leaving()
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.BLOCKED }, {
            workspace_work = function()
                return WORKSPACE, nil, "jj broke"
            end,
        })
        testing.eq(result.code, nil)
        testing.eq(
            result.output,
            "moved cccccccc to Blocked\nKept the workspace /w/cccccccc. It could not be read: jj broke."
        )
    end)

    testing.test("a move to Blocked of a card with no workspace prints one line", function()
        local backend = leaving()
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.BLOCKED }, {
            workspace_work = function()
                return nil
            end,
        })
        testing.eq(result.output, "moved cccccccc to Blocked")
    end)

    testing.test(
        "an unlabelled card with an empty working copy is refused with the label route",
        function()
            local backend = proof_backend({ ticked = true })
            local result = empty_move(backend)
            testing.eq(result.code, 1)
            testing.ok(result.message:find("There is no change to land", 1, true), result.message)
            testing.ok(
                result.message:find("dev board label cccccccc +" .. board.NO_CHANGE, 1, true),
                result.message
            )
            testing.ok(result.message:find("then move it to Done", 1, true), result.message)
            for _, call in ipairs(backend.calls) do
                testing.ok(call[1] ~= "move" and call[1] ~= "note", "the card moved or was noted")
            end
        end
    )

    testing.test("a no-change card moved to Done writes the closed note after the move", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
        local result = empty_move(backend)
        testing.eq(result.code, nil)
        local calls = backend.calls
        testing.eq(calls[#calls][1], "note")
        testing.ok(calls[#calls][3]:find("Closed with no change", 1, true))
        testing.eq(calls[#calls - 1], { "move", ID_C, support.COLUMN_NAME.DONE })
    end)

    testing.test("a card labelled no-change is still proven for a move into Release", function()
        local backend = proof_backend({ labels = { board.NO_CHANGE } })
        local opts = {
            state = function()
                return nil, "The working-copy commit is empty. There is no change to land."
            end,
        }
        local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.RELEASE }, opts)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("There is no change to land", 1, true), result.message)
    end)

    local FAILED_ROWS = {
        { run = "dev --remote lint", result = check.Result.PASS, run_id = "ab12" },
        { run = "dev --remote test", result = check.Result.FAIL, run_id = "cd34" },
    }

    testing.test("a no-change card with a failed check row is refused a move into Done", function()
        local backend = proof_backend({
            ticked = true,
            labels = { board.NO_CHANGE },
            check = FAILED_ROWS,
            checks = { "dev --remote lint", "dev --remote test" },
        })
        local result = empty_move(backend)
        testing.eq(result.code, 1)
        testing.ok(
            result.message:find("Row 2, `dev --remote test`, ended with fail (run cd34)", 1, true),
            result.message
        )
        testing.eq(result.message:find("Row 1", 1, true), nil)
        for _, call in ipairs(backend.calls) do
            testing.ok(call[1] ~= "move", "the card moved")
        end
    end)

    testing.test("a no-change card whose check passed every row moves to Done", function()
        local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE }, check = true })
        local result = empty_move(backend)
        testing.eq(result.code, nil)
        testing.eq(result.output, "moved cccccccc to Done")
    end)

    testing.test("a no-change card reads only its newest check record", function()
        local backend = proof_backend({
            ticked = true,
            labels = { board.NO_CHANGE },
            check = FAILED_ROWS,
        })
        local passed =
            { { run = "dev --remote lint", result = check.Result.PASS, run_id = "ef56" } }
        backend.listed[#backend.listed + 1] = { body = check.record(PROOF, passed, false) }
        backend.listed[#backend.listed + 1] = { body = check.record(PROOF, FAILED_ROWS, true) }
        local result = empty_move(backend)
        testing.eq(result.code, nil)
    end)

    testing.test("a discard of a no-change card with a failed check row is not refused", function()
        local backend =
            proof_backend({ ticked = true, labels = { board.NO_CHANGE }, check = FAILED_ROWS })
        local result = empty_move(backend, nil, nil, { drop = true })
        testing.eq(result.code, nil, result.message)
    end)

    testing.test("a card labelled no-change still needs every outcome ticked", function()
        local backend = proof_backend({ labels = { board.NO_CHANGE } })
        local result = empty_move(backend)
        testing.eq(result.code, 1)
        testing.ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
    end)

    testing.test("a card in Release moves to Done without a new proof", function()
        local backend = proof_backend({ ticked = true, column = support.COLUMN_NAME.RELEASE })
        local result = proof_move(backend, support.COLUMN_NAME.DONE)
        testing.eq(result.code, nil)
    end)
end

testing.test("stale lists a running clock", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Start a card's clock and age it past half an hour
    local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 0 })
    cards[1].size = "3 Pomodori"
    local original = role_clock.now
    role_clock.now = function()
        return NOW - 30 * 60
    end
    local started = role_clock.start(cards[1], "implementer")
    role_clock.now = original

    -- List the stale cards and restore the state
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect the running clock listed
    testing.eq(started.code, nil, started.message)
    testing.eq(
        result.output:find("clocks running:\n00000001  implementer  30 min", 1, true) ~= nil,
        true
    )
end)

testing.test("follow returns the dropped reason when the stop is refused", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with an aged implementer clock
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 120)

    -- Follow the card to Review while Pomb refuses the stop
    backend.refusal = "Pomb is down."
    local reason, detail = role_clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    local left = role_clock.read(ID_C)
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect the dropped reason and the next role ticking
    testing.eq(started.code, nil, started.message)
    testing.eq(reason, role_clock.Reason.DROPPED)
    testing.eq(detail, "Pomb is down.")
    testing.eq(left.role, support.ROLE.REVIEWER)
end)

testing.test("follow posts a status note naming the role, minutes and refusal", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with a 42 minute implementer clock
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 42 * 60)

    -- Follow the card to Review while the board refuses only the time entry
    backend.time_refusal = "Limit reached (at most 500 time entries started per day)"
    local reason, detail = role_clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect one status note after the refused log
    testing.eq(started.code, nil, started.message)
    testing.eq(reason, role_clock.Reason.DROPPED)
    testing.eq(detail, backend.time_refusal .. ".")
    testing.eq(#backend.calls, 2)
    testing.eq(backend.calls[2], {
        "note",
        card.id,
        "The implementer clock dropped 42 minutes. The board refused the log: "
            .. backend.time_refusal
            .. ".",
        { kind = board.NoteKind.STATUS },
    })
end)

testing.test("follow posts no note when a refused stop drops under a minute", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card with a 30 second clock and a stop another run already claimed
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 30)
    local claimed = role_clock.stopping_path(card.id)
    fs.write(claimed, "taken")

    -- Follow the card to Review
    local reason = role_clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect the drop and no note
    testing.eq(started.code, nil, started.message)
    testing.eq(reason, role_clock.Reason.DROPPED)
    testing.eq(backend.calls, {})
end)

testing.test("follow posts no note when another stop already claimed the clock", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card with a 42 minute clock and a stop another run already claimed
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 42 * 60)
    fs.write(role_clock.stopping_path(card.id), "taken")

    -- Follow the card to Review
    local reason = role_clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect the drop and no note, since the other stop logs the minutes
    testing.eq(started.code, nil, started.message)
    testing.eq(reason, role_clock.Reason.DROPPED)
    testing.eq(backend.calls, {})
end)

testing.test("follow logs nothing for a stretch under a minute and starts the next role", function()
    -- Point the state at a fresh directory
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with a clock under a minute old
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 30)

    -- Follow the card to Review
    local reason, detail = role_clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    local ticking = role_clock.read(ID_C)
    restore()
    dev_os.setenv("XDG_STATE_HOME", previous)

    -- Expect no time logged and the next role ticking
    testing.eq(started.code, nil, started.message)
    testing.eq(reason, nil, detail)
    testing.eq(backend.calls, {})
    testing.eq(ticking.role, support.ROLE.REVIEWER)
    testing.eq(ticking.start, support.CLOCK_START + 30)
end)

testing.test("count returns the read reason for an unreadable queue", function()
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local pending = queue_store.new("dotfiles")
    assert(fs.mkdir(pending.path, { parents = true }))
    local count, message, reason = pending:count()
    dev_os.setenv("XDG_STATE_HOME", previous)
    testing.eq(count, nil)
    testing.eq(reason, queue_store.Reason.READ)
    testing.ok(message ~= "", "the system's text is kept")
end)

local function claim_counter(fence_of)
    local stub = { notes = 0 }
    function stub:claim(_, _, opts)
        return fence_of(opts)
    end
    function stub:comments()
        return {}
    end
    function stub:note()
        self.notes = self.notes + 1
        return true
    end
    function stub:keepalive()
        return 0
    end
    return stub
end

testing.test("claim_card writes one dev-claim record for a second take under one name", function()
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local stub = claim_counter(function(opts)
        return opts.fence or 1
    end)
    local card = { id = "cccc3333", size = "1 Pomodoro" }
    local _, first = runner.claim_card(stub, card, "dotfiles/a")
    card.claimant = "dotfiles/a"
    local _, second = runner.claim_card(stub, card, "dotfiles/a")
    dev_os.setenv("XDG_STATE_HOME", previous)
    testing.eq(first, 1)
    testing.eq(second, 1)
    testing.eq(stub.notes, 1)
end)

testing.test("claim_card writes a record when the claim lapsed after the fetch", function()
    local previous = dev_os.getenv("XDG_STATE_HOME") or ""
    dev_os.setenv("XDG_STATE_HOME", support.tempdir())
    local stub = claim_counter(function()
        return 4
    end)
    local card = { id = "cccc3333", size = "1 Pomodoro", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local _, fence = runner.claim_card(stub, card, "dotfiles/a")
    dev_os.setenv("XDG_STATE_HOME", previous)
    testing.eq(fence, 4)
    testing.eq(stub.notes, 1)
end)

testing.test("failure capitalizes a single-line message and adds the missing period", function()
    local result = guards.failure("pomb answered 409: task owned by someone")
    testing.eq(result.message, "Pomb answered 409: task owned by someone.")
    testing.eq(result.code, 1)
end)

testing.test("failure keeps a message that starts with new.png lowercase", function()
    testing.eq(guards.failure("new.png is missing").message, "new.png is missing.")
end)

testing.test("failure leaves a multi-line message as written", function()
    local message = table.concat({ "lint failed", "second line without a period" }, "\n")
    testing.eq(guards.failure(message).message, message)
end)

testing.test("failure leaves a message that already ends in punctuation", function()
    testing.eq(guards.failure("Already a sentence.").message, "Already a sentence.")
    testing.eq(guards.failure("Is it done?").message, "Is it done?")
    testing.eq(guards.failure("Stop now!").message, "Stop now!")
end)

testing.test("file_refusal writes one sentence per reason", function()
    local Reason = board.FileReason
    local path = "/state/dev/tokens/abc"
    testing.eq(board.file_refusal(Reason.MAKE_DIR, nil, path), "Cannot make " .. path .. ".")
    testing.eq(board.file_refusal(Reason.WRITE, nil, path), "Cannot write " .. path .. ".")
    testing.eq(
        board.file_refusal(Reason.NOT_TOKEN_FILE, nil, path),
        "The token file " .. path .. " is not a token file."
    )
    testing.eq(board.file_refusal(Reason.DELETE, nil, path), "Cannot delete " .. path .. ".")
    testing.eq(board.file_refusal(Reason.PROTECT, nil, path), "Cannot protect " .. path .. ".")
    testing.eq(board.file_refusal(Reason.LOCK, nil, path), "Cannot lock " .. path .. ".")
    testing.eq(
        board.file_refusal(Reason.LOCK, "Is a directory", path),
        "Cannot lock " .. path .. ": Is a directory."
    )
    testing.eq(
        board.file_refusal(Reason.READ, "Permission denied.", path),
        "Cannot read " .. path .. ": Permission denied."
    )
    testing.eq(board.file_refusal(Reason.NOT_JSON, nil, path), path .. " is not valid JSON.")
    testing.eq(board.file_refusal(nil, "no space left"), "No space left.")
end)

testing.test("transport_refusal writes one sentence per transport reason", function()
    local Reason = board.TransportReason
    local prefix = "Board unavailable: "
    local refused = "Board refused: "
    testing.eq(
        board.transport_refusal(Reason.UNREACHABLE, { url = "https://p.test", code = 7 }),
        prefix .. "Cannot reach https://p.test (curl exit 7)."
    )
    testing.eq(
        board.transport_refusal(Reason.UNREADABLE),
        prefix .. "Pomb sent an answer dev cannot read."
    )
    testing.eq(
        board.transport_refusal(Reason.REFUSED, { status = 502, message = "bad gateway." }),
        prefix .. "Pomb answered 502: bad gateway."
    )
    testing.eq(
        board.transport_refusal(Reason.EXPIRED),
        prefix .. "The role token expired. Mint it again from its issuer."
    )
    testing.eq(
        board.transport_refusal(Reason.DENIED, { permission = "tasks.edit", role = "lead" }),
        refused
            .. "Pomb answered 403. This token (role lead) lacks the tasks.edit permission "
            .. "on every board. Use a token that has it."
    )
    testing.eq(
        board.transport_refusal(Reason.UNASSIGNED, { permission = "tasks.edit", board_id = "b9" }),
        refused
            .. "This token has the tasks.edit permission but is not assigned to board b9. "
            .. "Add the board to the token."
    )
    testing.eq(
        board.transport_refusal(Reason.EXCEEDS, { role = "worker", action = "tasks.bin" }),
        refused .. "Pomb answered 403: the worker role cannot tasks.bin."
    )
    testing.eq(
        board.transport_refusal(Reason.LOCKED, { message = "owner pending" }),
        "Pomb locked this card: owner pending."
    )
    testing.eq(
        board.transport_refusal(Reason.LOCKED, { message = "Owner pending." }),
        "Pomb locked this card: Owner pending."
    )
    testing.eq(
        board.transport_refusal(Reason.EXCEEDS, { role = "worker", action = "Too much." }),
        refused .. "Pomb answered 403: the worker role cannot Too much."
    )
    testing.eq(
        board.transport_refusal(Reason.LOCKED, {}),
        "Pomb locked this card: comments, moves, edits, reorders and resizes are refused "
            .. "until the owner answers and the label that locks it is removed."
    )
    testing.eq(board.transport_refusal(Reason.PASS_TIMEOUT), prefix .. "Pass timed out.")
    testing.eq(
        board.transport_refusal(Reason.PASS_ENTRY, { entry = "pomb/x" }),
        prefix .. "Pass is locked or has no entry pomb/x."
    )
    testing.eq(
        board.transport_refusal(Reason.PASS_EMPTY),
        prefix .. "Pass gave a token that is empty or not plain text."
    )
end)

testing.test("transport_refusal words the comment and delete refusals", function()
    local Reason = board.TransportReason
    testing.eq(board.transport_refusal(Reason.NOT_YOURS), "That comment is not yours to change.")
    testing.eq(
        board.transport_refusal(Reason.NEEDS_LEAD),
        "Pomb refused the delete. It needs subtasks.delete, which only the lead token holds. "
            .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml."
    )
end)

testing.test("transport_refusal writes the layout lookup sentences", function()
    local Reason = board.TransportReason
    local prefix = "Board unavailable: "
    local refused = "Board refused: "
    testing.eq(
        board.transport_refusal(Reason.NO_COLUMN, { name = "Verify" }),
        prefix .. "The board has no Verify column."
    )
    testing.eq(
        board.transport_refusal(Reason.NO_LANE, { name = "Fast" }),
        prefix .. "The board has no Fast lane."
    )
    testing.eq(
        board.transport_refusal(Reason.NO_COLOUR, { name = "blue" }),
        prefix .. "The board has no blue colour."
    )
    testing.eq(
        board.transport_refusal(Reason.NO_BOARD, { name = "dotfiles" }),
        prefix .. "Pomb has no board named dotfiles."
    )
    testing.eq(
        board.transport_refusal(Reason.UNLISTED_BOARD, { name = "dotfiles", names = { "A", "B" } }),
        prefix
            .. "Pomb lists no board named dotfiles for this token, which is assigned only to "
            .. "A, B. If the board exists, add it to the token."
    )
    testing.eq(
        board.transport_refusal(Reason.UNLISTED_BOARD, { name = "dotfiles", names = {} }),
        prefix
            .. "Pomb lists no board named dotfiles for this token, which is assigned only to "
            .. "no boards. If the board exists, add it to the token."
    )
    testing.eq(
        board.transport_refusal(Reason.NO_FENCE),
        prefix .. "Pomb sent an owner with no fence."
    )
    testing.eq(board.transport_refusal(Reason.NO_TOKEN), prefix .. "Pomb sent no usable token.")
    testing.eq(
        board.transport_refusal(Reason.ROLES_NOT_HELD, { role = "lead", name = "demo", id = "b1" }),
        refused
            .. "The token (role lead) does not hold board demo (b1), so it cannot be granted "
            .. "the standard roles. Add the board to the token."
    )
    testing.eq(
        board.transport_refusal(Reason.ROLES_NOT_HELD, { name = "demo", id = "b1" }),
        refused
            .. "The token does not hold board demo (b1), so it cannot be granted "
            .. "the standard roles. Add the board to the token."
    )
    testing.eq(
        board.transport_refusal(Reason.ROLES_NO_BOARD, { name = "demo", message = "gone" }),
        refused
            .. "Board demo does not exist on Pomb. It cannot be granted the standard roles. gone."
    )
    testing.eq(
        board.transport_refusal(Reason.ROLES_QUOTA, { message = "Over." }),
        refused .. "The account is over its quota. The standard roles cannot be created. Over."
    )
end)

for _, kind in ipairs({ "jj", "git" }) do
    if dev_os.which(kind) and dev_os.which("git") then
        local IDENT = { JJ_USER = "t", JJ_EMAIL = "t@example.com" }
        local SHORT = "cccccccc"

        local function quietly(argv, env)
            local code = dev_os.run(argv, { stdout = "null", stderr = "null", env = env })
            assert(code == 0, "failed: " .. table.concat(argv, " "))
        end

        local function project()
            local root = assert(fs.realpath(support.tempdir()))
            local bare = support.tempdir()
            quietly({ "git", "init", "--bare", "-q", "-b", "master", bare })
            if kind == "jj" then
                quietly({ "jj", "git", "init", root }, IDENT)
                quietly({ "jj", "-R", root, "git", "remote", "add", "origin", bare }, IDENT)
                assert(fs.write(root .. "/base", "1"))
                quietly({ "jj", "-R", root, "commit", "-m", "base" }, IDENT)
                quietly({ "jj", "-R", root, "bookmark", "create", "master", "-r", "@-" }, IDENT)
                quietly({
                    "jj",
                    "-R",
                    root,
                    "git",
                    "push",
                    "--remote",
                    "origin",
                    "--bookmark",
                    "master",
                }, IDENT)
            else
                quietly({ "git", "init", "-q", "-b", "master", root })
                assert(fs.write(root .. "/base", "1"))
                support.git(root, "add", "-A")
                support.git(root, "commit", "-q", "-m", "base")
                support.git(root, "remote", "add", "origin", bare)
                support.git(root, "push", "-q", "origin", "master")
            end
            return root
        end

        local function within(run)
            local vars = {
                DEV_WS_ROOT = assert(fs.realpath(support.tempdir())),
                XDG_STATE_HOME = support.tempdir(),
                JJ_FORGE = "",
                JJ_USER = IDENT.JJ_USER,
                JJ_EMAIL = IDENT.JJ_EMAIL,
                GIT_AUTHOR_NAME = "t",
                GIT_AUTHOR_EMAIL = "t@example.com",
                GIT_COMMITTER_NAME = "t",
                GIT_COMMITTER_EMAIL = "t@example.com",
            }
            local previous = {}
            for name, value in pairs(vars) do
                previous[name] = dev_os.getenv(name)
                dev_os.setenv(name, value)
            end
            local ok, err = pcall(run, project())
            for name in pairs(vars) do
                dev_os.setenv(name, previous[name] or "")
            end
            assert(ok, err)
        end

        local function in_progress(root, column)
            local card = colored("green")
            card.column = column or support.COLUMN_NAME.PROGRESS
            card.outcomes = outcomes(1, 1)
            local backend = fake({ card })
            backend.root = root
            return backend
        end

        local function workspace(root)
            local path, why = cmd_board.new_workspace(root, SHORT)
            return assert(path, why)
        end

        testing.test(kind .. " take makes the card's workspace and reuses it", function()
            within(function(root)
                -- Take a Ready card on a board whose project root is the primary checkout
                local card = colored("green")
                card.column = support.COLUMN_NAME.READY
                local backend = fake({ card })
                backend.root = root
                backend.timed = false
                function backend:claim()
                    return 7
                end
                function backend:keepalive()
                    return 0
                end
                local result =
                    cmd_board.take(backend, { SHORT, "--as", "dotfiles/implementer/" .. SHORT })

                -- Expect the workspace named for the card, printed and made
                local path = dev_os.getenv("DEV_WS_ROOT")
                    .. "/"
                    .. fs.basename(root)
                    .. "/"
                    .. SHORT
                testing.eq(result.code, nil, result.message)
                testing.ok(result.output:find("\nworkspace " .. path, 1, true), result.output)
                testing.eq(fs.is_dir(path), true)
                testing.eq(cmd_board.new_workspace(root, SHORT), path)
            end)
        end)

        testing.test(kind .. " move to Blocked removes an empty workspace", function()
            within(function(root)
                local path = workspace(root)
                local result =
                    cmd_board.move(in_progress(root), { SHORT, support.COLUMN_NAME.BLOCKED })
                testing.eq(result.code, nil, result.message)
                testing.ok(result.output:find("The workspace is gone.", 1, true), result.output)
                testing.eq(fs.exists(path), false)
            end)
        end)

        testing.test(kind .. " move to Blocked keeps a workspace that holds work", function()
            within(function(root)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root)
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.BLOCKED })
                testing.eq(result.code, nil, result.message)
                testing.eq(
                    result.output,
                    "moved cccccccc to Blocked\nKept the workspace "
                        .. path
                        .. ". It holds unlanded work."
                )
                testing.eq(fs.exists(path .. "/draft"), true)
            end)
        end)

        testing.test(
            kind .. " move to Done closes a no-change card and removes its workspace",
            function()
                within(function(root)
                    local path = workspace(root)
                    local backend = in_progress(path, support.COLUMN_NAME.VERIFY)
                    backend:cards()[1].labels = { board.NO_CHANGE }
                    backend.listed = {}
                    local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                    testing.eq(result.code, nil, result.message)
                    testing.ok(result.output:find("The workspace is gone.", 1, true), result.output)
                    testing.eq(fs.exists(path), false)
                    local calls = backend.calls
                    testing.eq(calls[#calls][1], "note")
                    testing.ok(calls[#calls][3]:find("Closed with no change", 1, true))
                    testing.eq(calls[#calls - 1][1], "move")
                end)
            end
        )

        testing.test(kind .. " move to Done refuses an unlabelled empty card", function()
            within(function(root)
                local path = workspace(root)
                local backend = in_progress(path, support.COLUMN_NAME.VERIFY)
                backend.listed = {}
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                testing.eq(result.code, 1)
                if kind == "jj" then
                    testing.ok(result.message:find("+" .. board.NO_CHANGE, 1, true), result.message)
                end
                testing.eq(fs.exists(path), true)
                for _, call in ipairs(backend.calls) do
                    testing.ok(call[1] ~= "move" and call[1] ~= "note", "the card was closed")
                end
            end)
        end)

        testing.test(kind .. " move to Done refuses a workspace that holds work", function()
            within(function(root)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root, support.COLUMN_NAME.VERIFY)
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                testing.eq(result.code, 1)
                testing.ok(result.message:find("holds unlanded work", 1, true), result.message)
                testing.ok(result.message:find(path, 1, true), result.message)
                testing.eq(fs.exists(path .. "/draft"), true)
                for _, call in ipairs(backend.calls) do
                    testing.ok(call[1] ~= "move", "the card moved")
                end
            end)
        end)

        testing.test(kind .. " discard refuses a workspace that holds work", function()
            within(function(root)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root)
                local result = cmd_board.run("discard", { SHORT }, backend)
                testing.eq(result.code, 1)
                testing.ok(result.message:find("cannot be discarded", 1, true), result.message)
                testing.ok(result.message:find("holds unlanded work", 1, true), result.message)
                testing.eq(fs.exists(path .. "/draft"), true)
                testing.eq(#backend.calls, 0)
            end)
        end)

        testing.test(kind .. " discard removes an empty workspace", function()
            within(function(root)
                local path = workspace(root)
                local result = cmd_board.run("discard", { SHORT }, in_progress(root))
                testing.eq(result.code, nil, result.message)
                testing.eq(fs.exists(path), false)
            end)
        end)

        testing.test(kind .. " ask removes an empty workspace", function()
            within(function(root)
                local path = workspace(root)
                local result = cmd_board.run("ask", {
                    SHORT,
                    "--question",
                    "Which way?",
                    "--choice",
                    support.COLUMN_NAME.READY .. "=go",
                    "--choice",
                    support.COLUMN_NAME.BACKLOG .. "=stop",
                    "--recommend",
                    "1",
                    "--why",
                    "Both work.",
                    "--searched",
                    "no precedent found",
                }, in_progress(root))
                testing.eq(result.code, nil, result.message)
                testing.ok(result.output:find("The workspace is gone.", 1, true), result.output)
                testing.eq(fs.exists(path), false)
            end)
        end)

        local UNDER = "dddddddd"

        local function commit_in(path, file, text, message)
            assert(fs.write(path .. "/" .. file, text))
            if kind == "jj" then
                quietly({ "jj", "-R", path, "describe", "-m", message }, IDENT)
            else
                support.git(path, "add", "-A")
                support.git(path, "commit", "-q", "-m", message)
            end
        end

        local function rewrite_in(path, file, text)
            assert(fs.write(path .. "/" .. file, text))
            if kind == "jj" then
                quietly({ "jj", "-R", path, "status" }, IDENT)
            else
                support.git(path, "add", "-A")
                support.git(path, "commit", "-q", "--amend", "--no-edit")
            end
        end

        local function stacked(root)
            local a = workspace(root)
            commit_in(a, "a.txt", "one\n", "feat: a")
            local b, why = cmd_board.new_workspace(root, UNDER, SHORT)
            return a, assert(b, why)
        end

        local function run_dev(path)
            local env = {
                JJ_USER = IDENT.JJ_USER,
                JJ_EMAIL = IDENT.JJ_EMAIL,
                GIT_AUTHOR_NAME = "t",
                GIT_AUTHOR_EMAIL = "t@example.com",
                GIT_COMMITTER_NAME = "t",
                GIT_COMMITTER_EMAIL = "t@example.com",
                DEV_WS_ROOT = dev_os.getenv("DEV_WS_ROOT"),
                XDG_STATE_HOME = dev_os.getenv("XDG_STATE_HOME"),
            }
            return support.dev(path, { "ws", "ls" }, { cwd = path, env = env })
        end

        testing.test(
            kind .. " take --on starts the workspace on the other card's change",
            function()
                within(function(root)
                    local a, b = stacked(root)
                    testing.eq(fs.read(b .. "/a.txt"), "one\n")
                    testing.eq(stack.read(b).on, SHORT)
                    testing.eq(fs.read(a .. "/a.txt"), "one\n")
                end)
            end
        )

        testing.test(kind .. " a workspace on a card with no workspace is not made", function()
            within(function(root)
                local path, why = cmd_board.new_workspace(root, UNDER, SHORT)
                testing.eq(path, nil)
                testing.ok(why:find("does not exist", 1, true), why)
                local base = dev_os.getenv("DEV_WS_ROOT") .. "/" .. fs.basename(root)
                testing.eq(fs.exists(base .. "/" .. UNDER), false)
            end)
        end)

        testing.test(
            kind .. " take --on refuses a card with no workspace before it claims",
            function()
                within(function(root)
                    local under = colored("green")
                    under.column = support.COLUMN_NAME.PROGRESS
                    under.outcomes = outcomes(1, 1)
                    local card = colored("green")
                    card.id = ID_D
                    card.column = support.COLUMN_NAME.READY
                    local backend = fake({ under, card })
                    backend.root = root
                    backend.blockers = { [ID_D] = ID_C }
                    function backend:claim()
                        error("the card was claimed")
                    end
                    local result = cmd_board.take(
                        backend,
                        { UNDER, "--on", SHORT, "--as", "dotfiles/implementer/" .. UNDER }
                    )
                    testing.eq(result.code, 1)
                    testing.ok(result.message:find("has no workspace", 1, true), result.message)
                end)
            end
        )

        testing.test(kind .. " a rewrite of the other card leaves the workspace fresh", function()
            within(function(root)
                local a, b = stacked(root)
                rewrite_in(a, "a.txt", "two\n")
                local out, code = run_dev(b)
                testing.eq(code, 0, out)
                testing.eq(fs.read(b .. "/a.txt"), "two\n")
            end)
        end)

        testing.test(
            kind .. " a rewrite that conflicts is reported and the land is refused",
            function()
                within(function(root)
                    local a, b = stacked(root)
                    commit_in(b, "a.txt", "from b\n", "feat: b")
                    local before = support.rev(b, "HEAD")
                    rewrite_in(a, "a.txt", "two\n")
                    local out, code = run_dev(b)
                    if kind == "jj" then
                        testing.eq(code, 0, out)
                        testing.ok(out:find("holds conflicts", 1, true), out)
                        local state, why = land.state(b)
                        testing.eq(state, nil)
                        testing.ok(why:find("has conflicts", 1, true), why)
                    else
                        testing.eq(code, 1, out)
                        testing.ok(out:find("conflicts in a.txt", 1, true), out)
                        testing.eq(support.rev(b, "HEAD"), before)
                        local status = dev_os.capture({ "git", "-C", b, "status", "--porcelain" })
                        testing.eq(status, "")
                        local git_dir = dev_os.capture({ "git", "-C", b, "rev-parse", "--git-dir" })
                        testing.eq(fs.exists(git_dir:gsub("\n$", "") .. "/rebase-merge"), false)
                    end
                end)
            end
        )

        if kind == "git" then
            testing.test(
                "git a stacked worktree follows trunk when the other card landed",
                function()
                    within(function(root)
                        local a, b = stacked(root)
                        commit_in(b, "b.txt", "b\n", "feat: b")
                        assert(fs.write(root .. "/t.txt", "t\n"))
                        support.git(root, "add", "-A")
                        support.git(root, "commit", "-q", "-m", "trunk moves")
                        support.git(root, "push", "-q", "origin", "master")
                        support.git(a, "fetch", "-q", "origin")
                        support.git(a, "rebase", "-q", "origin/master")
                        support.git(a, "push", "-q", "origin", "HEAD:master")
                        support.git(root, "worktree", "remove", "--force", a)
                        support.git(root, "branch", "-D", SHORT)
                        support.git(root, "fetch", "-q", "origin")
                        local refusal, notice = stack.refresh(b)
                        testing.eq(refusal, nil)
                        testing.eq(notice, nil)
                        testing.eq(stack.read(b), nil)
                        testing.eq(fs.read(b .. "/a.txt"), "one\n")
                        testing.eq(fs.read(b .. "/t.txt"), "t\n")
                        local out, code = dev_os.capture({
                            "git",
                            "-C",
                            b,
                            "merge-base",
                            "--is-ancestor",
                            "origin/master",
                            "HEAD",
                        })
                        testing.eq(code, 0, out)
                        local moved, why = land.rebase(b)
                        testing.eq(moved, false, tostring(why))
                    end)
                end
            )

            testing.test(
                "git a stacked worktree with uncommitted changes refuses to follow",
                function()
                    within(function(root)
                        local a, b = stacked(root)
                        rewrite_in(a, "a.txt", "two\n")
                        assert(fs.write(b .. "/a.txt", "dirty\n"))
                        local refusal = stack.refresh(b)
                        testing.ok(refusal:find("uncommitted changes", 1, true), tostring(refusal))
                        testing.eq(fs.read(b .. "/a.txt"), "dirty\n")
                        testing.eq(stack.read(b).on, SHORT)
                    end)
                end
            )

            testing.test(
                "git a stacked worktree keeps its marker in its own git directory",
                function()
                    within(function(root)
                        local _, b = stacked(root)
                        testing.eq(fs.is_dir(b .. "/.git"), false)
                        local out = dev_os.capture({ "git", "-C", b, "rev-parse", "--git-dir" })
                        local git_dir = (out:gsub("\n$", ""))
                        testing.eq(fs.read(git_dir .. "/dev-on"):match("on=([^\n]+)"), SHORT)
                        testing.eq(fs.exists(b .. "/dev-on"), false)
                        testing.eq(stack.read(b).on, SHORT)
                    end)
                end
            )

            testing.test("git a detached stacked worktree is left alone", function()
                within(function(root)
                    local a, b = stacked(root)
                    support.git(b, "checkout", "-q", "--detach")
                    local before = support.rev(b, "HEAD")
                    rewrite_in(a, "a.txt", "two\n")
                    local refusal = stack.refresh(b)
                    testing.ok(refusal:find("detached", 1, true), tostring(refusal))
                    testing.eq(support.rev(b, "HEAD"), before)
                end)
            end)
        end

        testing.test(
            kind .. " land refuses the stacked card while the other has not landed",
            function()
                within(function(root)
                    local _, b = stacked(root)
                    commit_in(b, "b.txt", "b\n", "feat: b")
                    local moved, why = land.rebase(b)
                    testing.eq(moved, nil)
                    testing.ok(tostring(why):find("unlanded parent", 1, true), tostring(why))
                end)
            end
        )
    end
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
        result = cmd_board.take(backend, args, { new_workspace = maker })
    end)
    return result
end

testing.test("take prints the workspace it made", function()
    local asked
    local result = taken(function(root, short)
        asked = { root, short }
        return "/w/cccccccc"
    end)
    testing.eq(result.code, nil, result.message)
    testing.eq(asked, { "/proof", "cccccccc" })
    testing.ok(result.output:find("\nworkspace /w/cccccccc", 1, true), result.output)
end)

testing.test("take keeps the claim when the workspace cannot be made", function()
    local result = taken(function()
        return nil, "the fetch failed"
    end)
    testing.eq(result.code, nil, result.message)
    testing.ok(result.output:find("took cccccccc", 1, true), result.output)
    testing.eq(result.output:find("\nworkspace ", 1, true), nil)
end)

testing.test("take makes no workspace for a project with no version control", function()
    local result = taken(function()
        return nil
    end)
    testing.eq(result.code, nil, result.message)
    testing.eq(result.output:find("\nworkspace ", 1, true), nil)
end)

---@class test.taken_on.Opts
---@field column string the column of the card to start on
---@field blockers table<string, string>? the blockers the board reports, by card id
---@field maker fun(root: string, short: string, on: string?): string?, string?, boolean? the workspace maker
---@field args string[]? the words after the card, `--on cccccccc` when unset

---@param opts test.taken_on.Opts the other card and the maker
local function taken_on(opts)
    local result, backend
    support.with_env("XDG_STATE_HOME", support.tempdir(), function()
        local under = colored("green")
        under.column = opts.column
        under.outcomes = outcomes(1, 1)
        local card = colored("green")
        card.id = ID_D
        card.column = support.COLUMN_NAME.READY
        backend = fake({ under, card })
        backend.root = "/proof"
        backend.timed = false
        backend.blockers = opts.blockers or { [ID_D] = ID_C }
        function backend:claim()
            return 7
        end
        function backend:keepalive()
            return 0
        end
        local args = { "dddddddd", "--as", "dotfiles/implementer/dddddddd" }
        for _, word in ipairs(opts.args or { "--on", "cccccccc" }) do
            args[#args + 1] = word
        end
        result = cmd_board.take(backend, args, { new_workspace = opts.maker })
    end)
    return result, backend
end

local function notes_of(backend)
    local notes = {}
    for _, call in ipairs(backend.calls) do
        if call[1] == "note" and not call[3]:find("dev-claim", 1, true) then
            notes[#notes + 1] = call
        end
    end
    return notes
end

testing.test("take --on starts the workspace on the card and notes both cards", function()
    local asked
    local result, backend = taken_on({
        column = support.COLUMN_NAME.REVIEW,
        maker = function(root, short, on)
            asked = { root, short, on }
            return "/w/dddddddd", nil, true
        end,
    })
    testing.eq(result.code, nil, result.message)
    testing.eq(asked, { "/proof", "dddddddd", "cccccccc" })
    testing.ok(result.output:find("\nworkspace /w/dddddddd", 1, true), result.output)
    testing.ok(result.output:find("\nstacked on cccccccc", 1, true), result.output)
    local notes = notes_of(backend)
    testing.eq(#notes, 2)
    testing.eq(notes[1][2], ID_D)
    testing.eq(notes[1][4], { kind = board.NoteKind.STATUS })
    testing.ok(notes[1][3]:find("starts on card cccccccc", 1, true), notes[1][3])
    testing.eq(notes[2][2], ID_C)
    testing.ok(notes[2][3]:find("--on cccccccc", 1, true), notes[2][3])
end)

testing.test("take --on takes a card whose blocker is in progress or verify", function()
    for _, column in ipairs({ support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.VERIFY }) do
        local result = taken_on({
            column = column,
            maker = function()
                return "/w/dddddddd", nil, true
            end,
        })
        testing.eq(result.code, nil, result.message)
    end
end)

testing.test(
    "take --on for a card that already has a workspace notes it and stacks nothing",
    function()
        local seen = {}
        local original = dev_command.note
        dev_command.note = function(text)
            seen[#seen + 1] = text
        end
        local ok, result, backend = pcall(taken_on, {
            column = support.COLUMN_NAME.REVIEW,
            maker = function()
                return "/w/dddddddd", nil, false
            end,
        })
        dev_command.note = original
        assert(ok, result)
        testing.eq(result.code, nil, result.message)
        testing.ok(result.output:find("\nworkspace /w/dddddddd", 1, true), result.output)
        testing.eq(result.output:find("stacked on", 1, true), nil)
        testing.eq(#notes_of(backend), 0)
        testing.eq(seen, {
            "Card dddddddd already had a workspace, so --on did not stack it on card cccccccc.",
        })
    end
)

testing.test(
    "a gitdir pointer with a relative path resolves against the workspace folder",
    function()
        local base = support.tempdir()
        assert(fs.mkdir(base .. "/ws", { parents = true }))
        assert(fs.mkdir(base .. "/meta", { parents = true }))
        assert(fs.write(base .. "/ws/.git", "gitdir: ../meta\n"))
        stack.write(base .. "/ws", { on = "cccccccc", tip = "abc123" })
        testing.eq(fs.read(base .. "/meta/dev-on"), "on=cccccccc\ntip=abc123\n")
        testing.eq(stack.read(base .. "/ws"), { on = "cccccccc", tip = "abc123" })
    end
)

testing.test(
    "a gitdir pointer with a drive letter is not joined to the workspace folder",
    function()
        local base = support.tempdir()
        assert(fs.mkdir(base .. "/ws/C:/meta", { parents = true }))
        assert(fs.write(base .. "/ws/.git", "gitdir: C:/meta\n"))
        assert(fs.write(base .. "/ws/C:/meta/dev-on", "on=cccccccc\n"))
        testing.eq(stack.read(base .. "/ws"), nil)
    end
)

testing.test("a .git file with no gitdir line holds no marker", function()
    local base = support.tempdir()
    assert(fs.mkdir(base .. "/ws", { parents = true }))
    assert(fs.write(base .. "/ws/.git", "not a pointer\n"))
    stack.write(base .. "/ws", { on = "cccccccc" })
    testing.eq(stack.read(base .. "/ws"), nil)
    testing.eq(fs.exists(base .. "/ws/dev-on"), false)
end)

testing.test("take --on refuses a card that is not in flight and makes no workspace", function()
    for _, column in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.DONE }) do
        local result, backend = taken_on({
            column = column,
            maker = function()
                error("a workspace was made")
            end,
        })
        testing.eq(result.code, 1)
        testing.ok(result.message:find("cannot start on it", 1, true), result.message)
        testing.ok(result.message:find("is in " .. column, 1, true), result.message)
        testing.eq(#notes_of(backend), 0)
    end
end)

testing.test("take --on keeps every other blocker and a card nothing blocks", function()
    local maker = function()
        error("a workspace was made")
    end
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        blockers = { [ID_D] = "bbbbbbbb" },
        maker = maker,
    })
    testing.eq(result.code, 1)
    testing.ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    result = taken_on({ column = support.COLUMN_NAME.PROGRESS, blockers = {}, maker = maker })
    testing.eq(result.code, 1)
    testing.ok(result.message:find("is not blocked by card cccccccc", 1, true), result.message)
end)

testing.test("take --on refuses a card to start on itself", function()
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        args = { "--on", "dddddddd" },
        maker = function()
            error("a workspace was made")
        end,
    })
    testing.eq(result.code, 1)
    testing.ok(result.message:find("cannot start on itself", 1, true), result.message)
end)

testing.test("take without --on still refuses a blocked card", function()
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        args = {},
        maker = function()
            error("a workspace was made")
        end,
    })
    testing.eq(result.code, 1)
    testing.ok(result.message:find("blocked by open card cccccccc", 1, true), result.message)
end)
