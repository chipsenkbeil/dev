--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local box = require("@dev/cmd/box")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local pomb = require("@dev/board/pomb")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local dev = board_sandbox_support.dev
local ID_A = board_support.ID_A
local ID_B = board_support.ID_B
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local fake = board_support.fake
local sample = board_support.sample
local COMMENT_1 = board_support.COMMENT_1
local COMMENT_2 = board_support.COMMENT_2
local new_card_args = board_support.new_card_args
local NOW = board_support.NOW
local aged = board_support.aged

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

testing.test("next files one Icebox card for a failed trunk run and never a second", function()
    -- Fail the newest trunk run on ci
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)

    -- Run next twice
    local first, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, first)
    local second = dev(root, home, { "board", "next" })

    -- Expect the card named both times after the usual answer
    local id = first:match("card (%x+)\n$")
    testing.ok(id, first)
    testing.eq(first, `No ready cards.\ntrunk: run f52f00 failed at bfc52869, card {id}\n`)
    testing.eq(second, first)

    -- Expect one card on the board
    local listed = dev(root, home, { "board", "ls" })
    testing.eq(select(2, listed:gsub("Trunk run", "")), 1, listed)
end)

testing.test("next prints nothing for a passed trunk run and one line when ci is down", function()
    -- Pass the newest trunk run
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.PASSED)
    testing.eq(dev(root, home, { "board", "next" }), "No ready cards.\n")

    -- Make ci fail and expect the command to carry on
    assert(fs.write(root .. "/ci_down", ""))
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 0, out)
    testing.eq(out, "No ready cards.\ntrunk: verdict unknown, ci could not be read\n")
end)

testing.test("next prints its card before the trunk line", function()
    -- Fail the newest trunk run on a board whose Icebox holds a card
    local root, home = board_sandbox_support.local_sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)

    -- Take the top Icebox card and expect it first
    local added, added_code =
        dev(root, home, { "board", "add", "An idea", "--column", support.Column.ICEBOX })
    testing.eq(added_code, 0, added)
    local out, code = dev(root, home, { "board", "next", "--column", support.Column.ICEBOX })
    testing.eq(code, 0, out)
    testing.ok(out:find("^%x+  " .. support.COLUMN_NAME.ICEBOX), out)
    testing.ok(out:find("\ntrunk: run f52f00 failed at bfc52869, card %x+\n$"), out)
end)

testing.test("next reads no trunk verdict when its own read of the board failed", function()
    -- Fail the newest trunk run and take the board server down
    local root, home = board_sandbox_support.sandbox()
    board_sandbox_support.trunk_run(root, board_sandbox_support.TRUNK.FAILED)
    board_sandbox_support.refuse_connections(root)

    -- Expect the refusal and no call to ci
    local out, code = dev(root, home, { "board", "next" })
    testing.eq(code, 1, out)
    testing.eq(out:find("trunk:", 1, true), nil)
    testing.eq(board_sandbox_support.read(root, "ci_calls"), "")
end)
