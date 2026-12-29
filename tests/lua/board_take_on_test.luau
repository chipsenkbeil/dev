--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local command = require("@dev/command")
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

test("take makes no workspace for a project with no version control", function()
    local result = taken(function()
        return nil
    end)
    eq(result.code, nil, result.message)
    eq(result.output:find("\nworkspace ", 1, true), nil)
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

test("take --on starts the workspace on the card and notes both cards", function()
    local asked
    local result, backend = taken_on({
        column = support.COLUMN_NAME.REVIEW,
        maker = function(root: string, short: string, on: string?)
            asked = { root, short, on }
            return "/w/dddddddd", nil, true
        end,
    })
    eq(result.code, nil, result.message)
    eq(asked, { "/proof", "dddddddd", "cccccccc" })
    ok(result.output:find("\nworkspace /w/dddddddd", 1, true), result.output)
    ok(result.output:find("\nstacked on cccccccc", 1, true), result.output)
    local notes = notes_of(backend)
    eq(#notes, 2)
    eq(notes[1][2], ID_D)
    eq(notes[1][4], { kind = board.NoteKind.STATUS })
    ok(notes[1][3]:find("starts on card cccccccc", 1, true), notes[1][3])
    eq(notes[2][2], ID_C)
    ok(notes[2][3]:find("--on cccccccc", 1, true), notes[2][3])
end)

test("take --on takes a card whose blocker is in progress or verify", function()
    for _, column in ipairs({ support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.VERIFY }) do
        local result = taken_on({
            column = column,
            maker = function()
                return "/w/dddddddd", nil, true
            end,
        })
        eq(result.code, nil, result.message)
    end
end)

test("take --on for a card that already has a workspace notes it and stacks nothing", function()
    local seen = {}
    local original = command.note
    command.note = function(text: string)
        seen[#seen + 1] = text
    end
    local passed, result, backend = pcall(taken_on, {
        column = support.COLUMN_NAME.REVIEW,
        maker = function()
            return "/w/dddddddd", nil, false
        end,
    })
    command.note = original
    assert(passed, result)
    eq(result.code, nil, result.message)
    ok(result.output:find("\nworkspace /w/dddddddd", 1, true), result.output)
    eq(result.output:find("stacked on", 1, true), nil)
    eq(#notes_of(backend), 0)
    eq(seen, {
        "Card dddddddd already had a workspace, so --on did not stack it on card cccccccc.",
    })
end)

test("a gitdir pointer with a relative path resolves against the workspace folder", function()
    local base = support.tempdir()
    assert(fs.mkdir(base .. "/ws", { parents = true }))
    assert(fs.mkdir(base .. "/meta", { parents = true }))
    assert(fs.write(base .. "/ws/.git", "gitdir: ../meta\n"))
    stack.write(base .. "/ws", { on = "cccccccc", tip = "abc123" })
    eq(fs.read(base .. "/meta/dev-on"), "on=cccccccc\ntip=abc123\n")
    eq(stack.read(base .. "/ws"), { on = "cccccccc", tip = "abc123" })
end)

test("a gitdir pointer with a drive letter is not joined to the workspace folder", function()
    local base = support.tempdir()
    assert(fs.mkdir(base .. "/ws/C:/meta", { parents = true }))
    assert(fs.write(base .. "/ws/.git", "gitdir: C:/meta\n"))
    assert(fs.write(base .. "/ws/C:/meta/dev-on", "on=cccccccc\n"))
    eq(stack.read(base .. "/ws"), nil)
end)

test("a .git file with no gitdir line holds no marker", function()
    local base = support.tempdir()
    assert(fs.mkdir(base .. "/ws", { parents = true }))
    assert(fs.write(base .. "/ws/.git", "not a pointer\n"))
    stack.write(base .. "/ws", { on = "cccccccc" })
    eq(stack.read(base .. "/ws"), nil)
    eq(fs.exists(base .. "/ws/dev-on"), false)
end)

test("take --on refuses a card that is not in flight and makes no workspace", function()
    for _, column in ipairs({ support.COLUMN_NAME.BACKLOG, support.COLUMN_NAME.DONE }) do
        local result, backend = taken_on({
            column = column,
            maker = function()
                error("a workspace was made")
            end,
        })
        eq(result.code, 1)
        ok(result.message:find("cannot start on it", 1, true), result.message)
        ok(result.message:find("is in " .. column, 1, true), result.message)
        eq(#notes_of(backend), 0)
    end
end)

test("take --on keeps every other blocker and a card nothing blocks", function()
    local maker = function()
        error("a workspace was made")
    end
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        blockers = { [ID_D] = "bbbbbbbb" },
        maker = maker,
    })
    eq(result.code, 1)
    ok(result.message:find("blocked by open card bbbbbbbb", 1, true), result.message)
    result = taken_on({ column = support.COLUMN_NAME.PROGRESS, blockers = {}, maker = maker })
    eq(result.code, 1)
    ok(result.message:find("is not blocked by card cccccccc", 1, true), result.message)
end)

test("take --on refuses a card to start on itself", function()
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        args = { "--on", "dddddddd" },
        maker = function()
            error("a workspace was made")
        end,
    })
    eq(result.code, 1)
    ok(result.message:find("cannot start on itself", 1, true), result.message)
end)

test("take without --on still refuses a blocked card", function()
    local result = taken_on({
        column = support.COLUMN_NAME.PROGRESS,
        args = {},
        maker = function()
            error("a workspace was made")
        end,
    })
    eq(result.code, 1)
    ok(result.message:find("blocked by open card cccccccc", 1, true), result.message)
end)
