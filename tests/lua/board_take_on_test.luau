--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local dev_command = require("@dev/command")
local cmd_board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local stack = require("@dev/stack")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local fake = board_support.fake
local colored = board_support.colored
local outcomes = board_support.outcomes
local taken = board_sandbox_support.taken

testing.test("take makes no workspace for a project with no version control", function()
    local result = taken(function()
        return nil
    end)
    testing.eq(result.code, nil, result.message)
    testing.eq(result.output:find("\nworkspace ", 1, true), nil)
end)

type TakenOnOpts = {
    ---the column of the card to start on
    column: string,
    ---the blockers the board reports, by card id
    blockers: { [string]: string }?,
    ---the workspace maker
    maker: (root: string, short: string, on: string?) -> (string?, string?, boolean?),
    ---the words after the card, `--on cccccccc` when unset
    args: { string }?,
}

---@param opts the other card and the maker
local function taken_on(opts: TakenOnOpts)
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
