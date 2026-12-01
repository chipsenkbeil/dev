--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local support = require("./support")
local board_support = require("./board_support")
local V1 = board_support.V1
local SCAFFOLD = board_support.SCAFFOLD
local V2 = board_support.V2
local fake = board_support.fake
local sample = board_support.sample
local colored = board_support.colored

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
