--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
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
