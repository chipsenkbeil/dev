--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local open = require("@dev/board/open")
local ui = require("@dev/ui")
local support = require("./support")
local board_support = require("./board_support")
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local COMPOSED = board_support.COMPOSED
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample

test("column takes the names and the short forms in any case", function()
    local stages = board.stages()
    eq(stages:column(support.Column.READY), support.COLUMN_NAME.READY)
    eq(stages:column("PROGRESS"), support.COLUMN_NAME.PROGRESS)
    eq(stages:column(support.Column.REVIEW), support.COLUMN_NAME.REVIEW)
    for _, short in ipairs({
        support.Column.BLOCKED,
        support.Column.DONE,
        support.Column.BACKLOG,
        support.Column.ICEBOX,
    }) do
        eq(stages:column(short):lower(), short)
    end
    eq(stages:column("doing"), nil)
end)

test("stages take the mapped names, the stage words and the finished columns", function()
    local stages = board.stages(
        { ready = "Next", progress = "Doing", done = "Shipped" },
        { "Old", "Shipped" }
    )
    eq(stages:column(support.Column.READY), "Next")
    eq(stages:column("PROGRESS"), "Doing")
    eq(stages:column("in progress"), nil)
    eq(stages:column(support.Column.DONE), "Shipped")
    eq(stages:column("old"), "Old")
    eq(stages.list, {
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
    eq(board.stages(nil, { "Old", "Shipped" }):done_column(), "Old")
    eq(board.stages():done_column(), support.COLUMN_NAME.DONE)
end)

test("stages hold the waiting column left of Ready only when the board has one", function()
    -- Leave Stages.waiting nil when the board has no such column
    local plain = board.stages()
    eq(plain.waiting, nil)
    eq(plain:column(board.WAITING_STAGE), nil)
    eq(plain.stale[board.DEFAULT_NAMES.waiting], nil)

    -- Name the column the board's stage found, whatever it is called
    local stages = board.stages(nil, nil, "Parked")
    eq(stages.waiting, "Parked")
    eq(stages:column(board.WAITING_STAGE), "Parked")
    eq(stages:column("PARKED"), "Parked")
    eq(stages.list, {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        "Parked",
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    })
    ok(stages.stale["Parked"])

    -- Take no column named Waiting for the stage when the board holds no waiting stage
    eq(board.stages({ [board.WAITING_STAGE] = board.DEFAULT_NAMES.waiting }).waiting, nil)
end)

test("the gate column becomes the release stage whatever the config names it", function()
    -- Leave Stages.gate nil and the release name alone when the board flags none
    local plain = board.stages({ release = "Shipped" })
    eq(plain.gate, nil)
    eq(plain.release, "Shipped")

    -- Name the flagged column as the release stage and keep its place in the list
    local stages = board.stages({ release = "Shipped" }, nil, nil, "Landed")
    eq(stages.gate, "Landed")
    eq(stages.release, "Landed")
    eq(stages:column(board.DEFAULT_NAMES.release:lower()), "Landed")
    eq(stages.list, {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        "Landed",
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    })
end)

test("a waiting key in [board.columns] is ignored and never collides with a stage", function()
    -- Read a column map that names the Waiting stage and Ready
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board.columns]",
            'waiting = "Parked"',
            'ready = "Next"',
            "",
        }, "\n"),
    }, {})
    local map = open.column_map(root)
    eq(map, { ready = "Next" })
    eq(board.stages(map).waiting, nil)

    -- Let a stage take the default name of the Waiting column without a collision
    eq(board.column_collision({ blocked = board.DEFAULT_NAMES.waiting }), nil)
end)

test("a renamed board runs through the column map", function()
    local backend = fake({
        { id = ID_A, name = "A", column = "Next", size = "1 Pomodoro", labels = {}, checks = {} },
        { id = ID_B, name = "B", column = "Inbox", size = "unsized", labels = {}, checks = {} },
    }, nil, { "Shipped" })
    backend.column_map = { backlog = "Inbox", ready = "Next", done = "Shipped" }
    eq(
        cmd_board.run("ls", { "--column", support.Column.READY }, backend).output,
        "11111111  Next  1 Pomodoro  -  A"
    )
    eq(
        cmd_board.run("ls", { "--column", support.Column.BACKLOG }, backend).output,
        "11111111  Inbox  unsized  -  B"
    )
    eq(cmd_board.run("ls", { "--column", "doing" }, backend).code, 2)
    eq(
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

test("ls hides every finished column and discard picks the mapped one, else the first", function()
    -- Hide every finished column from the listing but still accept it as a filter
    local cards = sample()
    cards[2].column = "Archive"
    local backend = fake(cards, nil, { support.COLUMN_NAME.DONE, "Archive" })
    eq(cmd_board.run("ls", {}, backend).output, "11111111  Ready  1 Pomodoro  docs  Write docs")
    eq(cmd_board.run("ls", { "--column", "archive" }, backend).message, nil)

    -- Discard into the first finished column
    cmd_board.run("discard", { "11111111-a" }, backend)
    eq(backend.calls[#backend.calls - 1], { "move", ID_A, support.COLUMN_NAME.DONE })

    -- Discard into the mapped finished column ahead of the first one
    backend = fake(sample(), nil, { "Archive", support.COLUMN_NAME.DONE })
    backend.column_map = { done = support.COLUMN_NAME.DONE }
    cmd_board.run("discard", { "11111111-a" }, backend)
    eq(backend.calls[#backend.calls - 1], { "move", ID_A, support.COLUMN_NAME.DONE })

    -- Fall back to the first finished column when none is mapped
    backend = fake(sample(), nil, { "Archive", support.COLUMN_NAME.DONE })
    cmd_board.run("discard", { "11111111-a" }, backend)
    eq(backend.calls[#backend.calls - 1], { "move", ID_A, "Archive" })
end)

test("resolve takes a unique prefix of at least 8 characters", function()
    local cards = sample()
    eq(board.resolve(cards, "11111111-a").id, ID_A)
    eq(board.resolve(cards, ID_B).id, ID_B)
    eq(board.resolve(cards, "CCCCCCCC").id, ID_C)
end)

test("is_card_prefix wants 8 or more hex digits and hyphens", function()
    ok(board.is_card_prefix("11111111"))
    ok(board.is_card_prefix("11111111-a"))
    ok(board.is_card_prefix("CCCCCCCC"))
    ok(not board.is_card_prefix("1111111"))
    ok(not board.is_card_prefix("zzzzzzzz"))
    ok(not board.is_card_prefix("1111 1111"))
    ok(not board.is_card_prefix(""))
end)

test("resolve refuses a short, unknown or ambiguous prefix", function()
    -- Refuse a prefix shorter than eight characters
    local cards = sample()
    local card, message = board.resolve(cards, "1111111")
    eq(card, nil)
    ok(message:find("at least 8", 1, true), message)

    -- Refuse a prefix that several cards share
    card, message = board.resolve(cards, "11111111")
    eq(card, nil)
    eq(message, "More than one card starts with 11111111. Give more characters.")

    -- Refuse a prefix no card starts with
    card, message = board.resolve(cards, "deadbeef")
    eq(card, nil)
    eq(message, "No card starts with deadbeef.")

    -- Refuse a prefix with characters that are not hex
    card, message = board.resolve(cards, "zzzzzzzz")
    eq(card, nil)
    ok(message:find("hex", 1, true), message)
end)

test("ls hides Done and aligns the columns", function()
    local result = cmd_board.run("ls", {}, fake(sample()))
    eq(
        result.output,
        table.concat({
            "11111111  Ready    1 Pomodoro  docs  Write docs",
            "11111111  Backlog  unsized     -     Fix lint",
        }, "\n")
    )
end)

test("ls filters by column and label", function()
    -- List the cards of one column
    local result = cmd_board.run("ls", { "--column", support.Column.DONE }, fake(sample()))
    eq(result.output, "cccccccc  Done  unsized  -  Old thing")

    -- List the cards that carry a label
    result = cmd_board.run("ls", { "--label", "docs" }, fake(sample()))
    eq(result.output, "11111111  Ready  1 Pomodoro  docs  Write docs")

    -- Say so when no card carries the label
    result = cmd_board.run("ls", { "--label", "none" }, fake(sample()))
    eq(result.output, "No cards.")
end)

local function coloured(cards, args, backend)
    local screen = ui.context({ color = true, interactive = true, width = 100 })
    return cmd_board.run("ls", args or {}, backend or fake(cards), nil, screen)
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

test("ls counts the Waiting column beside the others and a board with none shows none", function()
    -- Hold one card in the Waiting column and one in Ready
    local cards = sample()
    cards[2].column = "Parked"
    cards[2].claimant = nil
    local backend = fake(cards)
    function backend.waiting_column()
        return "Parked"
    end
    local lines = split(strip(coloured(cards, {}, backend).output))
    eq(lines[1], "2 cards · 1 parked · 1 ready")

    -- Count no column the board's stages do not name
    lines = split(strip(coloured(cards).output))
    eq(lines[1], "2 cards · 1 ready")
end)

test("ls on a colour terminal draws the summary, legend, dots and meter", function()
    -- Render the board on a colour terminal
    local result = coloured(progress_sample())
    ok(result.page, "output goes through the pager")

    -- Read the summary, the legend and each row without the colour codes
    local lines = split(strip(result.output))
    eq(lines[1], "2 cards · 1 ready · 1 blocked")
    eq(lines[2], "size  ● 1  ●● 2  ●●● 3  ●●●● >3  ○○○ unsized")
    eq(lines[3], "")
    ok(lines[4]:find("^ID +COLUMN +SIZE +LABELS +DONE +NAME$"), lines[4])
    ok(lines[5]:find("^11111111  Ready +● +docs +▰▰▱▱ 2/4 +Write docs$"), lines[5])
    ok(lines[6]:find("^11111111  Blocked +○○○ +%- +%- +Fix lint$"), lines[6])

    -- Paint the card colour into the output
    ok(result.output:find("\27[33m", 1, true), "yellow is painted")
end)

test("ls on a colour terminal paints no empty colour code in the meter", function()
    -- Give one card no finished outcome and the other all of them
    local empty_code = "\27%[[%d;]*m\27%[0m"
    local cards = progress_sample()
    cards[1].outcomes = { { done = false }, { done = false } }
    cards[2].outcomes = { { done = true }, { done = true } }

    -- Render the board and look for an empty colour code
    local result = coloured(cards)
    eq(result.output:find(empty_code), nil, result.output)

    -- Draw the empty and the full meter, painting only the full one
    ok(strip(result.output):find("▱▱▱▱ 0/2", 1, true), result.output)
    ok(strip(result.output):find("▰▰▰▰ 2/2", 1, true), result.output)
    ok(result.output:find("\27[32m▰▰▰▰\27[0m", 1, true), result.output)
end)

test("ls shows the held by column only when a listed card is claimed", function()
    -- Claim one of the listed cards
    local cards = progress_sample()
    cards[1].claimant = "dev@host:1"

    -- Render the board on a colour terminal
    local result = coloured(cards)

    -- Show the held by column with the claimant
    ok(strip(result.output):find("HELD BY", 1, true), result.output)
    ok(strip(result.output):find("dev@host:1", 1, true), result.output)
end)

test(
    "ls names the last holder in parentheses for a Review or Verify card with no live claim",
    function()
        -- Give a Review and a Verify card a last holder and no live claim
        local cards = sample()
        cards[1].column = support.COLUMN_NAME.REVIEW
        cards[1].last_holder = "dev/implementer/aaaa"
        cards[2].column = support.COLUMN_NAME.VERIFY
        cards[2].last_holder = "dev/implementer/bbbb"

        -- Show each last holder in the plain lines, which draw the held by cell on its own
        local result = cmd_board.run("ls", {}, fake(cards))
        eq(
            result.output,
            table.concat({
                "11111111  Review  1 Pomodoro  docs  (dev/implementer/aaaa)  Write docs",
                "11111111  Verify  unsized     -     (dev/implementer/bbbb)  Fix lint",
            }, "\n")
        )

        -- Draw the column on a colour terminal and paint the parenthesised name dim
        result = coloured(cards)
        ok(strip(result.output):find("HELD BY", 1, true), result.output)
        ok(result.output:find("\27[2m(dev/implementer/aaaa)\27[0m", 1, true), result.output)
    end
)

test("ls prints a dash for every card with no holder to show", function()
    -- Give Ready and Backlog cards a last holder and a lapsed In Progress card one too
    local cards = sample()
    cards[1].last_holder = "dev/implementer/aaaa"
    cards[2].last_holder = "dev/implementer/bbbb"
    cards[3].last_holder = "dev/implementer/cccc"
    cards[3].column = support.COLUMN_NAME.PROGRESS

    -- List them all and check no held by cell appears
    local result = cmd_board.run("ls", {}, fake(cards))
    eq(result.output:find("dev/implementer", 1, true), nil, result.output)
    eq(result.output:find("%("), nil, result.output)

    -- Hold the lapsed In Progress card's neighbour and check the lapsed card prints a dash
    cards[1].claimant = "dev/implementer/live"
    result = cmd_board.run("ls", {}, fake(cards))
    ok(result.output:find("dev/implementer/live  Write docs", 1, true), result.output)
    ok(result.output:find("In Progress +unsized +%- +%- +Old thing"), result.output)
end)

test("ls prints a live claim bare in a Review card that also has a last holder", function()
    -- Hold a Review card live and give it another last holder
    local cards = sample()
    cards[1].column = support.COLUMN_NAME.REVIEW
    cards[1].claimant = "dev/reviewer/live"
    cards[1].last_holder = "dev/implementer/aaaa"

    -- Check the live name prints bare and the last holder stays out
    local result = cmd_board.run("ls", {}, fake(cards))
    ok(result.output:find("dev/reviewer/live  Write docs", 1, true), result.output)
    eq(result.output:find("aaaa", 1, true), nil, result.output)
end)

test("ls --group lists the cards under a heading and count per column", function()
    -- Render the board grouped by column
    local result = coloured(progress_sample(), { "--group" })
    local lines = split(strip(result.output))

    -- Give each column a heading with its card count
    eq(lines[3], "")
    eq(lines[4], "Ready  1 card")
    ok(lines[5]:find("^  11111111 +● +docs +▰▰▱▱ 2/4 +Write docs$"), lines[5])
    eq(lines[6], "")
    eq(lines[7], "Blocked  1 card")

    -- Note the left-out Done column unless it is the one asked for
    eq(lines[#lines], "Done is left out unless --column done")
    local filtered =
        strip(coloured(progress_sample(), { "--group", "--column", support.Column.BLOCKED }).output)
    ok(filtered:find("Done is left out unless --column done", 1, true), filtered)
    eq(
        coloured(sample(), { "--group", "--column", support.Column.DONE }).output:find(
            "left out",
            1,
            true
        ),
        nil
    )
end)

test("ls filters by column, label and size in both layouts", function()
    for _, group in ipairs({ {}, { "--group" } }) do
        local function run(...)
            local args = { ... }
            for _, word in ipairs(group) do
                args[#args + 1] = word
            end
            return strip(coloured(progress_sample(), args).output)
        end
        ok(run("--column", support.Column.BLOCKED):find("Fix lint", 1, true))
        eq(run("--column", support.Column.BLOCKED):find("Write docs", 1, true), nil)
        ok(run("--label", "docs"):find("Write docs", 1, true))
        eq(run("--label", "docs"):find("Fix lint", 1, true), nil)
        ok(run("--size", "1"):find("Write docs", 1, true))
        eq(run("--size", "1"):find("Fix lint", 1, true), nil)
        eq(coloured(progress_sample(), { "--label", "none" }).output, "No cards.")
    end
end)

test("ls without colour is the plain lines, --group included", function()
    local plain = ui.context({ color = false, interactive = false, width = 100 })
    local expected = table.concat({
        "11111111  Ready    1 Pomodoro  docs  Write docs",
        "11111111  Backlog  unsized     -     Fix lint",
    }, "\n")
    for _, args in ipairs({ {}, { "--group" } }) do
        local result = cmd_board.run("ls", args, fake(sample()), nil, plain)
        eq(result.output, expected)
        eq(result.page, nil)
    end
end)

test("ls refuses an unknown column and an unknown flag with a usage error", function()
    -- Refuse a column the board does not have
    local result = cmd_board.run("ls", { "--column", "doing" }, fake(sample()))
    eq(result.code, 2)
    ok(result.message:find("Unknown column doing", 1, true), result.message)

    -- Refuse a flag the command does not know
    result = cmd_board.run("ls", { "--bogus" }, fake(sample()))
    eq(result.code, 2)
    ok(result.message:find("Unknown flag --bogus.", 1, true), result.message)

    -- Refuse a column flag with no value
    result = cmd_board.run("ls", { "--column" }, fake(sample()))
    eq(result.code, 2)
end)

test("add defaults to Backlog and keeps the name as given", function()
    -- Add a card with a multi-word name and no column
    local backend = fake(sample())
    local result = cmd_board.run("add", {
        "A new card",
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
    eq(result.output, "added cccccccc Backlog")
    eq(backend.calls[1], { "add", "A new card", support.COLUMN_NAME.BACKLOG, COMPOSED, "yellow" })

    -- Add a card to a named column with a ready-made description
    result = board_support.add_as_planner({
        "X",
        "--column",
        support.Column.READY,
        "--description",
        V2,
        "--done-when",
        "a " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "b " .. board.CHECK_OPEN .. "dev test)",
        "--done-when",
        "c " .. board.JUDGEMENT,
        "--size",
        "2",
        "--checks",
        "dev test",
    }, backend)
    eq(backend.calls[2], { "add", "X", support.COLUMN_NAME.READY, V2, "green" })

    -- Refuse an add that names nothing
    eq(cmd_board.run("add", {}, backend).code, 2)
end)

test("add warns that a needs:human card has no question and names dev board ask", function()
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
    eq(result.code, nil)
    eq(#result.warnings, 1)
    ok(result.warnings[1]:find("needs:human", 1, true), result.warnings[1])
    ok(result.warnings[1]:find("dev board ask", 1, true), result.warnings[1])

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
    eq(#result.warnings, 0)
end)
