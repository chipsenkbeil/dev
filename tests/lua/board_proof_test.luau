--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local check = require("@dev/board/check")
local clock = require("@dev/board/clock")
local land = require("@dev/board/land")
local review = require("@dev/board/review")
local cmd_board = require("@dev/cmd/board")
local ws = require("@dev/cmd/ws")
local os = require("@dev/os")
local support = require("./support")
local board_support = require("./board_support")
local ID_C = board_support.ID_C
local fake = board_support.fake
local colored = board_support.colored
local outcomes = board_support.outcomes
local NOW = board_support.NOW
local aged = board_support.aged

local AGENT = "dev/implementer/cccccccc"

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

test("a move into Release without a passing check is refused", function()
    local backend = proof_backend({ ticked = true, reviews = { "code", "style" } })
    local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
    eq(result.code, 1)
    ok(result.message:find("cannot move to Release", 1, true), result.message)
    ok(result.message:find("dev board check", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move", "the card moved")
    end
end)

test("a move into Release without both reviews is refused", function()
    local backend = proof_backend({ ticked = true, check = true, reviews = { "code" } })
    local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
    eq(result.code, 1)
    ok(result.message:find("No style review", 1, true), result.message)
end)

test("a move into Release with an unticked outcome is refused", function()
    local backend = proof_backend({ check = true, reviews = { "code", "style" } })
    local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
end)

test("a fully proven card moves into Release", function()
    local backend = proof_backend({ ticked = true, check = true, reviews = { "code", "style" } })
    local result = proof_move(backend, support.COLUMN_NAME.RELEASE)
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Release")
end)

test("a move into Done without a passing check is refused", function()
    local backend = proof_backend({ ticked = true, reviews = { "code", "style" } })
    local result = proof_move(backend, support.COLUMN_NAME.DONE)
    eq(result.code, 1)
    ok(result.message:find("dev board check", 1, true), result.message)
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

local NO_CHANGE_SENTENCE =
    `To close a card that lands nothing, run \`dev board label %s +{board.NO_CHANGE}\`, then move it to Done. `

local LANDED_WITH_SENTENCE =
    "To close a card whose change landed in the commit of another card, run `dev board move %s %s --landed-with OTHER`."

local function trunk_holds()
    return true
end

local function trunk_lacks()
    return false
end

for _, column in ipairs({ support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE }) do
    test("a landed card moves to " .. column .. " with an empty working copy", function()
        local backend = proof_backend({ ticked = true, landed = true })
        local result = empty_move(backend, column, trunk_holds)
        eq(result.code, nil)
        eq(result.output, "moved cccccccc to " .. column)
    end)
end

test("a landed card asks whether trunk holds the commit its note names", function()
    local backend = proof_backend({ ticked = true, landed = true })
    local asked
    local result = empty_move(backend, nil, function(_: string, commit: string, rev: string)
        asked = { commit = commit, rev = rev }
        return true
    end)
    eq(result.code, nil)
    eq(asked.commit, "abcdef1234")
    eq(asked.rev, "trunk()")
end)

test("a card whose notes cannot be read is refused with an empty working copy", function()
    local backend = proof_backend({ ticked = true, landed = true })
    backend.listed_error = "no notes"
    local result = empty_move(backend, nil, trunk_holds)
    eq(result.code, 1)
end)

test("a card whose landed commit is not on trunk is refused with an empty working copy", function()
    local backend = proof_backend({ ticked = true, landed = true })
    local result = empty_move(backend, nil, trunk_lacks)
    eq(result.code, 1)
    ok(result.message:find("There is no change to land", 1, true), result.message)
end)

test("a card with no landed note is refused with an empty working copy", function()
    local backend = proof_backend({ ticked = true })
    local result = empty_move(backend, nil, trunk_holds)
    eq(result.code, 1)
    ok(result.message:find("There is no change to land", 1, true), result.message)
    ok(result.message:find(NO_CHANGE_SENTENCE:format("cccccccc"), 1, true), result.message)
end)

test("a hand note naming a trunk commit is refused and posts nothing", function()
    -- Try to post a hand note that names a commit trunk holds
    local backend = proof_backend({ ticked = true })
    local forged =
        cmd_board.run("note", { "cccccccc", "Landed commit abcdef1234 on trunk." }, backend)

    -- Check the note was refused, names the writers of a land note and posted nothing
    eq(forged.code, 1)
    ok(forged.message:find("land note", 1, true), forged.message)
    ok(forged.message:find("dev board move --landed-with", 1, true), forged.message)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "note", "the forged note was posted")
    end
end)

for _, column in ipairs({ support.COLUMN_NAME.DONE, support.COLUMN_NAME.RELEASE }) do
    test(`an empty working copy refusal into {column} offers the landed-with route`, function()
        -- Refuse a card with no landed note
        local backend = proof_backend({ ticked = true })
        local result = empty_move(backend, column, trunk_holds)

        -- Expect the landed-with route after the no-change sentence, naming the column
        eq(result.code, 1)
        ok(
            result.message:find(
                NO_CHANGE_SENTENCE:format("cccccccc")
                    .. LANDED_WITH_SENTENCE:format("cccccccc", column),
                1,
                true
            ),
            result.message
        )
    end)
end

test("a landed card with an unticked outcome is refused with an empty working copy", function()
    local backend = proof_backend({ landed = true })
    local result = empty_move(backend, nil, trunk_holds)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
end)

test("a card labelled no-change moves to Done with an empty working copy", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result = empty_move(backend)
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
end)

test("a no-change card moved to Done removes its workspace", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    backend.root = "/w/cccccccc"
    local cleaned = {}
    local result = empty_move(backend, nil, nil, {
        workspace_problem = function()
            return nil
        end,
        clean_up = function(root: string, short: string)
            cleaned[#cleaned + 1] = { root, short }
            return table.concat({
                "",
                "Deleted bookmark cccccccc",
                "The workspace is gone.",
            }, "\n")
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done\nDeleted bookmark cccccccc\nThe workspace is gone.")
    eq(cleaned, { { "/w/cccccccc", "cccccccc" } })
end)

test("a no-change card keeps a workspace with uncommitted changes", function()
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
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done\n" .. kept)
    eq(backend.calls[#backend.calls - 1], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

test("a no-change card moved from a git main checkout keeps workspaces", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    backend.root = "/projects/repo"
    local result = empty_move(backend, nil, nil, {
        workspace_problem = function()
            return nil
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
end)

test("a no-change card moved from another folder keeps workspaces", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result = empty_move(backend)
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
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

test("a move to Done refuses a workspace that holds unlanded work", function()
    local backend = proven_backend()
    local result = done_move(backend, {
        workspace_work = function(root: string, short: string)
            eq({ root, short }, { "/proof", "cccccccc" })
            return { path = WORKSPACE, work = UNLANDED }
        end,
    })
    eq(result.code, 1)
    eq(
        result.message,
        "Card cccccccc cannot move to Done. Its workspace /w/cccccccc holds unlanded work: "
            .. "abc123 feat: x, uncommitted changes. "
            .. "Land it with `dev board land cccccccc`, which also finishes a land that stopped "
            .. "after its push, or abandon it first."
    )
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move", "the card moved")
    end
end)

test("a move to Done refuses a workspace it cannot read", function()
    local result = done_move(proven_backend(), {
        workspace_work = function()
            return {
                path = WORKSPACE,
                why = { reason = ws.WorkReason.JJ_LIST, detail = "no such repo" },
            }
        end,
    })
    eq(result.code, 1)
    ok(
        result.message:find("Its workspace /w/cccccccc could not be read: No such repo.", 1, true),
        result.message
    )
end)

for reason, sentence in pairs({
    [ws.WorkReason.JJ_REFRESH] = "Jj could not refresh the workspace.",
    [ws.WorkReason.JJ_LIST] = "Jj could not list the commits.",
    [ws.WorkReason.GIT_STATUS] = "Git could not read the status.",
    [ws.WorkReason.GIT_LIST] = "Git could not list the commits.",
}) do
    test(
        "a move to Done words the " .. reason .. " reason when the command printed nothing",
        function()
            local result = done_move(proven_backend(), {
                workspace_work = function()
                    return { path = WORKSPACE, why = { reason = reason } }
                end,
            })
            eq(result.code, 1)
            ok(
                result.message:find(
                    "Its workspace /w/cccccccc could not be read: " .. sentence,
                    1,
                    true
                ),
                result.message
            )
        end
    )
end

test("a move to Done words a workspace with no recorded reason as unknown", function()
    local result = done_move(proven_backend(), {
        workspace_work = function()
            return { path = WORKSPACE }
        end,
    })
    eq(result.code, 1)
    ok(
        result.message:find("Its workspace /w/cccccccc could not be read: Unknown error.", 1, true),
        result.message
    )
end)

test("a move to Done removes an empty workspace", function()
    local removed = {}
    local result = done_move(proven_backend(), {
        workspace_work = function()
            return { path = WORKSPACE, work = {} }
        end,
        clean_up = function(root: string, short: string)
            removed[#removed + 1] = { root, short }
            return "\nThe workspace is gone."
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done\nThe workspace is gone.")
    eq(removed, { { "/proof", "cccccccc" } })
end)

test("a card with no workspace moves to Done as before", function()
    local result = done_move(proven_backend(), {
        workspace_work = function()
            return nil
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
end)

test("a landed move to Done leaves the workspace to land", function()
    local backend = proof_backend({ ticked = true })
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.DONE }, {
        landed = true,
        workspace_work = function()
            error("the workspace was read")
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
end)

test("a move among In Progress, Review and Verify never reads the workspace", function()
    local backend = proof_backend({ ticked = true })
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.REVIEW }, {
        workspace_work = function()
            error("the workspace was read")
        end,
        clean_up = function()
            error("a workspace was removed")
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Review")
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
    test("a move to " .. column .. " removes an empty workspace", function()
        local backend = leaving()
        local removed = {}
        local result = cmd_board.move(backend, { "cccccccc", column }, {
            workspace_work = function()
                return { path = WORKSPACE, work = {} }
            end,
            clean_up = function(root: string, short: string)
                removed[#removed + 1] = { root, short }
                return "\nThe workspace is gone."
            end,
        })
        eq(result.code, nil)
        eq(result.output, "moved cccccccc to " .. column .. "\nThe workspace is gone.")
        eq(removed, { { "/proof", "cccccccc" } })
    end)

    test("a move to " .. column .. " keeps a workspace that holds work", function()
        local backend = leaving()
        local result = cmd_board.move(backend, { "cccccccc", column }, {
            workspace_work = function()
                return { path = WORKSPACE, work = UNLANDED }
            end,
            clean_up = function()
                error("a workspace was removed")
            end,
        })
        eq(result.code, nil)
        eq(
            result.output,
            "moved cccccccc to "
                .. column
                .. "\nKept the workspace /w/cccccccc. It holds unlanded work."
        )
        eq(backend.calls[#backend.calls], { "move", ID_C, column })
    end)
end

test("a move from In Progress to Ready removes an empty workspace", function()
    local backend = leaving({ planned = true })
    local removed = {}
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.READY }, {
        workspace_work = function()
            return { path = WORKSPACE, work = {} }
        end,
        clean_up = function(root: string, short: string)
            removed[#removed + 1] = { root, short }
            return "\nThe workspace is gone."
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Ready\nThe workspace is gone.")
    eq(removed, { { "/proof", "cccccccc" } })
end)

test("a move from Icebox to Ready keeps an empty workspace", function()
    local backend = leaving({ from = support.COLUMN_NAME.ICEBOX, planned = true })
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.READY }, {
        workspace_work = function()
            error("the workspace was read")
        end,
        clean_up = function()
            error("a workspace was removed")
        end,
    })
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Ready")
end)

test("a move to Blocked keeps a workspace it cannot read and says so", function()
    local backend = leaving()
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.BLOCKED }, {
        workspace_work = function()
            return {
                path = WORKSPACE,
                why = { reason = ws.WorkReason.JJ_LIST, detail = "jj broke" },
            }
        end,
    })
    eq(result.code, nil)
    eq(
        result.output,
        "moved cccccccc to Blocked\nKept the workspace /w/cccccccc. It could not be read: jj broke."
    )
end)

test("a move to Blocked of a card with no workspace prints one line", function()
    local backend = leaving()
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.BLOCKED }, {
        workspace_work = function()
            return nil
        end,
    })
    eq(result.output, "moved cccccccc to Blocked")
end)

test("an unlabelled card with an empty working copy is refused with the label route", function()
    local backend = proof_backend({ ticked = true })
    local result = empty_move(backend)
    eq(result.code, 1)
    ok(result.message:find("There is no change to land", 1, true), result.message)
    ok(
        result.message:find("dev board label cccccccc +" .. board.NO_CHANGE, 1, true),
        result.message
    )
    ok(result.message:find("then move it to Done", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move" and call[1] ~= "note", "the card moved or was noted")
    end
end)

test("a no-change card moved to Done writes the closed note after the move", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result = empty_move(backend)
    eq(result.code, nil)
    local calls = backend.calls
    eq(calls[#calls][1], "note")
    ok(calls[#calls][3]:find("Closed with no change", 1, true))
    eq(calls[#calls - 1], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

local function no_change_flag_move(backend, extra)
    local opts = {
        state = function()
            return nil, "The working-copy commit is empty. There is no change to land."
        end,
        workspace_problem = function()
            return nil
        end,
        clean_up = function()
            return "\nThe workspace is gone."
        end,
    }
    for key, value in pairs(extra or {}) do
        opts[key] = value
    end
    return cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.DONE, "--no-change" }, opts)
end

test("a --no-change move of an unlabelled card moves, labels, notes and cleans up", function()
    local backend = proof_backend({ ticked = true, labels = { "docs" } })
    backend.root = "/w/cccccccc"
    local result = no_change_flag_move(backend)
    eq(result.code, nil, result.message)
    eq(result.output, "moved cccccccc to Done\nThe workspace is gone.")
    local calls = backend.calls
    eq(calls[#calls][1], "note")
    ok(calls[#calls][3]:find("Closed with no change", 1, true))
    eq(calls[#calls - 1][1], "set_labels")
    eq(calls[#calls - 1][3], { "docs", board.NO_CHANGE })
    eq(calls[#calls - 2], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

test("a --no-change move that cannot write the label still moves and skips the note", function()
    local backend = proof_backend({ ticked = true })
    backend.root = "/w/cccccccc"
    function backend:set_labels(id, labels)
        backend.calls[#backend.calls + 1] = { "set_labels", id, labels }
        return false, "Pomb answered 409: at most 1048576 bytes in one task"
    end
    local result = no_change_flag_move(backend, {
        clean_up = function()
            error("a workspace was removed")
        end,
        workspace_work = function()
            return nil
        end,
    })
    eq(result.code, nil, result.message)
    eq(result.output, "moved cccccccc to Done")
    local calls = backend.calls
    eq(calls[#calls][1], "set_labels")
    for _, call in ipairs(calls) do
        ok(call[1] ~= "note", "the card was noted")
    end
end)

test("a --no-change move of a card that holds the label writes no second label", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result = no_change_flag_move(backend)
    eq(result.code, nil, result.message)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "set_labels", "the label was written twice")
    end
end)

test("a --no-change move into a column other than Done is refused", function()
    local backend = proof_backend({ ticked = true })
    local result =
        cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.READY, "--no-change" }, nil)
    ok(
        result.message:find("The --no-change flag goes with a move into Done.", 1, true),
        result.message
    )
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move" and call[1] ~= "set_labels", "the card moved or was labelled")
    end
end)

test("a --no-change move still needs every outcome ticked and moves nothing", function()
    local backend = proof_backend({})
    local result = no_change_flag_move(backend)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move" and call[1] ~= "set_labels", "the card moved or was labelled")
    end
end)

test("a card labelled no-change is still proven for a move into Release", function()
    local backend = proof_backend({ labels = { board.NO_CHANGE } })
    local opts = {
        state = function()
            return nil, "The working-copy commit is empty. There is no change to land."
        end,
    }
    local result = cmd_board.move(backend, { "cccccccc", support.COLUMN_NAME.RELEASE }, opts)
    eq(result.code, 1)
    ok(result.message:find("There is no change to land", 1, true), result.message)
end)

local FAILED_ROWS = {
    { run = "dev --remote lint", result = check.Result.PASS, run_id = "ab12" },
    { run = "dev --remote test", result = check.Result.FAIL, run_id = "cd34" },
}

test("a no-change card with a failed check row is refused a move into Done", function()
    local backend = proof_backend({
        ticked = true,
        labels = { board.NO_CHANGE },
        check = FAILED_ROWS,
        checks = { "dev --remote lint", "dev --remote test" },
    })
    local result = empty_move(backend)
    eq(result.code, 1)
    ok(
        result.message:find("Row 2, `dev --remote test`, ended with fail (run cd34)", 1, true),
        result.message
    )
    eq(result.message:find("Row 1", 1, true), nil)
    for _, call in ipairs(backend.calls) do
        ok(call[1] ~= "move", "the card moved")
    end
end)

test("a no-change card whose check passed every row moves to Done", function()
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE }, check = true })
    local result = empty_move(backend)
    eq(result.code, nil)
    eq(result.output, "moved cccccccc to Done")
end)

test("a no-change card reads only its newest check record", function()
    local backend = proof_backend({
        ticked = true,
        labels = { board.NO_CHANGE },
        check = FAILED_ROWS,
    })
    local passed = { { run = "dev --remote lint", result = check.Result.PASS, run_id = "ef56" } }
    backend.listed[#backend.listed + 1] = { body = check.record(PROOF, passed, false) }
    backend.listed[#backend.listed + 1] = { body = check.record(PROOF, FAILED_ROWS, true) }
    local result = empty_move(backend)
    eq(result.code, nil)
end)

test("a discard of a no-change card with a failed check row is not refused", function()
    local backend =
        proof_backend({ ticked = true, labels = { board.NO_CHANGE }, check = FAILED_ROWS })
    local result = empty_move(backend, nil, nil, { drop = true })
    eq(result.code, nil, result.message)
end)

test("a card labelled no-change still needs every outcome ticked", function()
    local backend = proof_backend({ labels = { board.NO_CHANGE } })
    local result = empty_move(backend)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
end)

local function reasoned_backend(parts)
    local backend = proof_backend({
        column = parts.column or support.COLUMN_NAME.ICEBOX,
        ticked = true,
        check = parts.check,
        checks = parts.checks,
    })
    backend.root = "/w/cccccccc"
    local card = backend:cards()[1]
    card.description = "keep"
    if parts.unsized then
        card.color = nil
    end
    if parts.bare then
        card.outcomes = {}
    end
    return backend
end

local function reasoned_move(backend, args, extra)
    local opts = {
        state = function()
            return nil, "The working-copy commit is empty. There is no change to land."
        end,
        workspace_problem = function()
            return nil
        end,
        workspace_work = function()
            return nil
        end,
        clean_up = function()
            return ""
        end,
    }
    for key, value in pairs(extra or {}) do
        opts[key] = value
    end
    local words = { "cccccccc", support.COLUMN_NAME.DONE, "--no-change" }
    for _, word in ipairs(args or { "--reason", "Done in the other repo" }) do
        words[#words + 1] = word
    end
    return cmd_board.move(backend, words, opts)
end

local function wrote_nothing(backend)
    for _, call in ipairs(backend.calls) do
        ok(
            call[1] ~= "move" and call[1] ~= "set_labels" and call[1] ~= "note",
            `the card was written: {call[1]}`
        )
    end
end

test("a --no-change --reason move closes a sized Icebox card that has no plan", function()
    -- Close a card with no sections and no outcome under a named agent
    local backend = reasoned_backend({ bare = true })
    local result
    support.with_env("DEV_AGENT", AGENT, function()
        result = reasoned_move(backend)
    end)

    -- Expect it in Done, labelled, with the note naming the closer and the reason
    eq(result.code, nil, result.message)
    local calls = backend.calls
    eq(calls[#calls][1], "note")
    eq(
        calls[#calls][3],
        "Closed with no change, run by dev/implementer/cccccccc. "
            .. "The card carries the no-change label. Reason: Done in the other repo"
    )
    eq(calls[#calls - 1][3], { board.NO_CHANGE })
    eq(calls[#calls - 2], { "move", ID_C, support.COLUMN_NAME.DONE })
end)

test("a no-change done note drops the run-by clause when DEV_AGENT is unset", function()
    -- Close a labelled card with no agent in the environment
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result
    support.with_env("DEV_AGENT", nil, function()
        result = empty_move(backend)
    end)

    -- Expect the plain opening
    eq(result.code, nil, result.message)
    local calls = backend.calls
    eq(calls[#calls][3], "Closed with no change. The card carries the no-change label.")
end)

test("a no-change done note under DEV_AGENT names the closing agent", function()
    -- Close a labelled card under a named agent
    local backend = proof_backend({ ticked = true, labels = { board.NO_CHANGE } })
    local result
    support.with_env("DEV_AGENT", AGENT, function()
        result = empty_move(backend)
    end)

    -- Expect the run-by clause and no reason
    eq(result.code, nil, result.message)
    local calls = backend.calls
    eq(
        calls[#calls][3],
        "Closed with no change, run by dev/implementer/cccccccc. "
            .. "The card carries the no-change label."
    )
end)

test("a --no-change --reason move of an unsized Icebox card is refused for its size", function()
    local backend = reasoned_backend({ bare = true, unsized = true })
    local result = reasoned_move(backend)
    eq(result.code, 1)
    ok(result.message:find("It lacks a size.", 1, true), result.message)
    wrote_nothing(backend)
end)

test("a --no-change move of an unplanned Icebox card without a reason names --reason", function()
    local backend = reasoned_backend({ bare = true })
    local result = reasoned_move(backend, {})
    eq(result.code, 1)
    ok(result.message:find("is not planned and cannot enter Done", 1, true), result.message)
    ok(result.message:find("`--no-change --reason TEXT`", 1, true), result.message)
    wrote_nothing(backend)
end)

test(
    "a --no-change move of an unsized Icebox card that only lacks a size names no --reason",
    function()
        local backend = reasoned_backend({ unsized = true })
        backend:cards()[1].description = support.READY_DESCRIPTION
        local result = reasoned_move(backend, {})
        eq(result.code, 1)
        eq(result.message:find("--reason", 1, true), nil)
        wrote_nothing(backend)
    end
)

test("a --no-change --reason move still needs every outcome ticked", function()
    local backend = reasoned_backend({})
    backend:cards()[1].outcomes = outcomes(1, 0)
    local result = reasoned_move(backend)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
    wrote_nothing(backend)
end)

test("a --no-change --reason move still refuses a workspace that holds unlanded work", function()
    local backend = reasoned_backend({ bare = true })
    local result = reasoned_move(backend, nil, {
        workspace_work = function()
            return { path = "/w/cccccccc", work = { "abc123 feat: x" } }
        end,
    })
    eq(result.code, 1)
    ok(result.message:find("holds unlanded work", 1, true), result.message)
    wrote_nothing(backend)
end)

test("a --no-change --reason move still refuses a failed check row", function()
    local backend = reasoned_backend({
        bare = true,
        check = FAILED_ROWS,
        checks = { "dev --remote lint", "dev --remote test" },
    })
    local result = reasoned_move(backend)
    eq(result.code, 1)
    ok(result.message:find("Row 2, `dev --remote test`, ended with fail", 1, true), result.message)
    wrote_nothing(backend)
end)

test("a --no-change --reason move of a needs:human card is still refused", function()
    local backend = reasoned_backend({ bare = true })
    backend:cards()[1].labels = { board.NEEDS_HUMAN }
    local result = reasoned_move(backend)
    eq(result.code, 1)
    ok(result.message:find(board.NEEDS_HUMAN, 1, true), result.message)
    wrote_nothing(backend)
end)

test("a --no-change --reason move of an unplanned Backlog card is still refused", function()
    local backend = reasoned_backend({ column = support.COLUMN_NAME.BACKLOG })
    local result = reasoned_move(backend)
    eq(result.code, 1)
    ok(result.message:find("is not planned and cannot enter Done", 1, true), result.message)
    wrote_nothing(backend)
end)

for name, args in pairs({
    ["without --no-change"] = { "cccccccc", support.COLUMN_NAME.DONE, "--reason", "Done" },
    ["with blank text"] = { "cccccccc", support.COLUMN_NAME.DONE, "--no-change", "--reason", "  " },
    ["with --to-board"] = {
        "cccccccc",
        support.COLUMN_NAME.DONE,
        "--to-board",
        "other",
        "--reason",
        "Done",
    },
}) do
    test(`a --reason {name} is a usage error and writes nothing`, function()
        local backend = reasoned_backend({ bare = true })
        local result = cmd_board.move(backend, args, nil)
        eq(result.code, 2)
        wrote_nothing(backend)
    end)
end

local PARTNER_NOTE = "Landed commit abcdef1234 on trunk, run by x."

local function partner_backend(parts)
    local backend = proof_backend({ ticked = parts.ticked ~= false })
    local other = colored("green")
    other.id = board_support.ID_D
    other.column = parts.column or support.COLUMN_NAME.RELEASE
    other.done = other.column == support.COLUMN_NAME.DONE
    table.insert(backend:cards(), other)
    function backend:comments(id)
        backend.calls[#backend.calls + 1] = { "comments", id }
        if id == board_support.ID_D and parts.landed ~= false then
            return { { body = PARTNER_NOTE } }
        end
        if id == ID_C and parts.own then
            return { { body = `Landed commit {parts.own} on trunk.` } }
        end
        return {}
    end
    return backend
end

local function partner_move(backend, args, holds)
    local words = { "cccccccc", support.COLUMN_NAME.RELEASE, "--landed-with", "dddddddd" }
    for key, value in pairs(args or {}) do
        words[key] = value
    end
    local opts = {
        holds = holds or trunk_holds,
        state = function()
            return nil, "The working-copy commit is empty. There is no change to land."
        end,
        workspace_work = function()
            return nil
        end,
    }
    return cmd_board.move(backend, words, opts)
end

local function moved(backend)
    for _, call in ipairs(backend.calls) do
        if call[1] == "move" or call[1] == "note" then
            return true
        end
    end
    return false
end

for _, column in ipairs({ support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.DONE }) do
    test(`a --landed-with move into {column} notes the other card's commit`, function()
        local backend = partner_backend({})
        local asked
        local result
        support.with_env("DEV_AGENT", nil, function()
            result = partner_move(
                backend,
                { [2] = column },
                function(_: string, commit: string, rev: string)
                    asked = { commit = commit, rev = rev }
                    return true
                end
            )
        end)
        eq(result.code, nil, result.message)
        eq(result.output, `moved cccccccc to {column}`)
        eq(asked, { commit = "abcdef1234", rev = "trunk()" })
        local calls = backend.calls
        eq(calls[#calls][1], "note")
        eq(calls[#calls][2], ID_C)
        eq(calls[#calls][3], "Landed commit abcdef1234 on trunk, in the commit of card dddddddd.")
        eq(calls[#calls][4].kind, board.NoteKind.DONE)
        eq(calls[#calls - 1], { "move", ID_C, column })
    end)
end

test("a --landed-with done note under DEV_AGENT names the closing agent", function()
    -- Close the card under a named agent
    local backend = partner_backend({})
    local result
    support.with_env("DEV_AGENT", AGENT, function()
        result = partner_move(backend)
    end)

    -- Expect the run-by clause at the end of the note
    eq(result.code, nil, result.message)
    local calls = backend.calls
    eq(
        calls[#calls][3],
        "Landed commit abcdef1234 on trunk, in the commit of card dddddddd, run by " .. AGENT .. "."
    )
end)

test("a --landed-with done note with the run-by clause still reads as a land note", function()
    -- Close the card under a named agent
    local backend = partner_backend({})
    support.with_env("DEV_AGENT", AGENT, function()
        partner_move(backend)
    end)

    -- Expect the land reader to find the commit, so ship counts the card
    local calls = backend.calls
    eq(land.landed_commit({ { body = calls[#calls][3] } }), "abcdef1234")
end)

test("a --landed-with move accepts another card that is already in Done", function()
    local backend = partner_backend({ column = support.COLUMN_NAME.DONE })
    local result = partner_move(backend)
    eq(result.code, nil, result.message)
end)

test("a --landed-with move is refused when the other card is not in Release or Done", function()
    local backend = partner_backend({ column = support.COLUMN_NAME.VERIFY })
    local result = partner_move(backend)
    eq(result.code, 1)
    ok(result.message:find("dddddddd is in Verify, not Release or Done.", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move is refused when trunk lacks the other card's commit", function()
    local backend = partner_backend({})
    local result = partner_move(backend, nil, trunk_lacks)
    eq(result.code, 1)
    ok(
        result.message:find("Trunk does not hold its landed commit abcdef1234.", 1, true),
        result.message
    )
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move is refused when the other card has no land note", function()
    local backend = partner_backend({ landed = false })
    local result = partner_move(backend)
    eq(result.code, 1)
    ok(result.message:find("names no commit", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

for _, column in ipairs({ support.COLUMN_NAME.RELEASE, support.COLUMN_NAME.DONE }) do
    test(`a --landed-with move into {column} is refused when its own commit is not held`, function()
        -- Name an own landed commit that the commit of the other card does not hold
        local backend = partner_backend({ own = "1234567890" })
        local asked
        local result = partner_move(
            backend,
            { [2] = column },
            function(_: string, commit: string, rev: string)
                asked = asked or { commit = commit, rev = rev }
                return rev == "trunk()"
            end
        )

        -- Expect the refusal to name both commits, to read the ancestry at the other commit
        -- and to write nothing
        eq(result.code, 1)
        ok(result.message:find("Its own landed commit 1234567890", 1, true), result.message)
        ok(result.message:find("commit abcdef1234 of dddddddd", 1, true), result.message)
        ok(not moved(backend), "the card moved or was noted")
        eq(asked, { commit = "abcdef1234", rev = "trunk()" })
    end)

    test(`a --landed-with move into {column} passes when the other commit holds its own`, function()
        -- Name an own landed commit that the commit of the other card holds
        local backend = partner_backend({ own = "1234567890" })
        local seen = {}
        local result = partner_move(
            backend,
            { [2] = column },
            function(_: string, commit: string, rev: string)
                seen[#seen + 1] = { commit = commit, rev = rev }
                return true
            end
        )

        -- Expect the move and the ancestry read of the own commit at the other commit
        eq(result.code, nil, result.message)
        eq(seen[#seen], { commit = "1234567890", rev = "abcdef1234" })
        ok(moved(backend), "the card did not move")
    end)
end

test("a --landed-with move passes when its own commit equals the other commit", function()
    local backend = partner_backend({ own = "abcdef1234" })
    local result = partner_move(backend, nil, function(_: string, commit: string, rev: string)
        return rev == "trunk()" or commit == rev
    end)
    eq(result.code, nil, result.message)
end)

test("a --landed-with move is refused when the card's own notes cannot be read", function()
    local backend = partner_backend({})
    local comments = backend.comments
    function backend:comments(id)
        if id == ID_C then
            return nil, "notes are down"
        end
        return comments(self, id)
    end
    local result = partner_move(backend)
    eq(result.code, 1)
    ok(result.message:find("Notes are down.", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move is refused when the card names itself", function()
    local backend = partner_backend({})
    local result = partner_move(backend, { [4] = "cccccccc" })
    eq(result.code, 1)
    ok(result.message:find("cannot be landed with itself", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move still needs every outcome ticked", function()
    local backend = partner_backend({ ticked = false })
    local result = partner_move(backend)
    eq(result.code, 1)
    ok(result.message:find("1 of 1 outcomes are unticked", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move into a column other than Release or Done is a usage error", function()
    local backend = partner_backend({})
    local result = partner_move(backend, { [2] = support.COLUMN_NAME.READY })
    eq(result.code, 2)
    ok(
        result.message:find(
            "The --landed-with flag goes with a move into Release or Done.",
            1,
            true
        ),
        result.message
    )
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move cannot go with --no-change", function()
    local backend = partner_backend({})
    local words =
        { "cccccccc", support.COLUMN_NAME.DONE, "--landed-with", "dddddddd", "--no-change" }
    local result = cmd_board.move(backend, words, nil)
    eq(result.code, 2)
    ok(
        result.message:find("The --landed-with flag cannot go with --no-change.", 1, true),
        result.message
    )
    ok(not moved(backend), "the card moved or was noted")
end)

test("a --landed-with move cannot go with --to-board", function()
    local backend = partner_backend({})
    local words = {
        "cccccccc",
        support.COLUMN_NAME.DONE,
        "--landed-with",
        "dddddddd",
        "--to-board",
        "other",
    }
    local result = cmd_board.move(backend, words, nil)
    eq(result.code, 2)
    ok(result.message:find("--landed-with", 1, true), result.message)
    ok(not moved(backend), "the card moved or was noted")
end)

test("a card in Release moves to Done without a new proof", function()
    local backend = proof_backend({ ticked = true, column = support.COLUMN_NAME.RELEASE })
    local result = proof_move(backend, support.COLUMN_NAME.DONE)
    eq(result.code, nil)
end)

test("stale lists a running clock", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Start a card's clock and age it past half an hour
    local cards, times = aged({ support.COLUMN_NAME.PROGRESS }, { 0 })
    cards[1].size = "3 Pomodori"
    local original = clock.now
    clock.now = function()
        return NOW - 30 * 60
    end
    local started = clock.start(cards[1], "implementer")
    clock.now = original

    -- List the stale cards and restore the state
    local result = cmd_board.run("stale", {}, fake(cards, times), NOW)
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the running clock listed
    eq(started.code, nil, started.message)
    eq(result.output:find("clocks running:\n00000001  implementer  30 min", 1, true) ~= nil, true)
end)
