--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local claims = require("@dev/board/claims")
local clock = require("@dev/board/clock")
local cmd_board = require("@dev/cmd/board")
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local stack = require("@dev/stack")
local queue = require("@dev/board/queue")
local runner = require("@dev/board/runner")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_C = board_support.ID_C
local ID_D = board_support.ID_D
local LEAD = board_support.LEAD
local PROGRESS_NAME = board_support.PROGRESS_NAME
local fake = board_support.fake
local colored = board_support.colored
local outcomes = board_support.outcomes
local taken = board_sandbox_support.taken

test("follow returns the dropped reason when the stop is refused", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with an aged implementer clock
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 120)

    -- Follow the card to Review while Pomb refuses the stop
    backend.refusal = "Pomb is down."
    local reason, detail = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    local left = clock.read(ID_C)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the dropped reason and the next role ticking
    eq(started.code, nil, started.message)
    eq(reason, clock.Reason.DROPPED)
    eq(detail, "Pomb is down.")
    eq(left.role, support.ROLE.REVIEWER)
end)

test("follow posts a status note naming the role, minutes and refusal", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with a 42 minute implementer clock
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 42 * 60)

    -- Follow the card to Review while the board refuses only the time entry
    backend.time_refusal = "Limit reached (at most 500 time entries started per day)"
    local reason, detail, lost = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect one status note after the refused log and the lost minutes returned
    eq(started.code, nil, started.message)
    eq(reason, clock.Reason.DROPPED)
    eq(lost, 42)
    eq(detail, backend.time_refusal .. ".")
    eq(#backend.calls, 2)
    eq(backend.calls[2], {
        "note",
        card.id,
        "The implementer clock dropped 42 minutes. The board refused the log: "
            .. backend.time_refusal
            .. ".",
        { kind = board.NoteKind.STATUS },
    })
end)

local RIVAL_CLOCKS = {
    { name = "another role and a later start", role = support.ROLE.LEAD, later = true },
    { name = "the same role and a later start", role = support.ROLE.IMPLEMENTER, later = true },
    { name = "another role and the same start", role = support.ROLE.LEAD, later = false },
}

for _, rival in ipairs(RIVAL_CLOCKS) do
    test(
        `follow keeps a clock with {rival.name} that a start wrote while the refused stop logged`,
        function()
            -- Point the state at a fresh directory
            local previous = os.getenv("XDG_STATE_HOME") or ""
            os.setenv("XDG_STATE_HOME", support.tempdir())

            -- Hold a card in progress with a 42 minute implementer clock
            local card = colored("green")
            card.outcomes = outcomes(2)
            card.column = PROGRESS_NAME
            local backend = fake({ card })
            backend.stages = board.stages()
            local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 42 * 60)
            local aged = clock.now

            -- Start the rival clock from inside the log, then refuse the entry with no final period
            backend.time_refusal = "Limit reached (at most 500 time entries started per day)"
            local fake_log = backend.log_time
            local wrote: { code: number?, message: string? }
            function backend:log_time(...)
                local logged, refusal = fake_log(self, ...)
                if not rival.later then
                    clock.now = function()
                        return support.CLOCK_START
                    end
                end
                wrote = clock.start(card, rival.role)
                clock.now = aged
                return logged, refusal
            end

            -- Follow the card to Review
            local reason, detail, lost =
                clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
            local left = clock.read(ID_C)
            restore()
            os.setenv("XDG_STATE_HOME", previous)

            -- Expect the rival clock to keep its role and start and the loss reported in full
            local refusal = backend.time_refusal
                .. ". The clock could not be put back: Another clock was started for the card meanwhile."
            eq(started.code, nil, started.message)
            eq(wrote.code, nil, wrote.message)
            eq(left, {
                card = ID_C,
                role = rival.role,
                start = support.CLOCK_START + (if rival.later then 42 * 60 else 0),
            })
            eq(reason, clock.Reason.DROPPED)
            eq(detail, refusal)
            eq(lost, 42)
            eq(#backend.calls, 2)
            eq(backend.calls[2], {
                "note",
                card.id,
                `The implementer clock dropped 42 minutes. The board refused the log: {refusal:sub(
                    1,
                    -2
                )}.`,
                { kind = board.NoteKind.STATUS },
            })
        end
    )
end

test("follow words one dropped minute in the singular", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with a one minute implementer clock
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore = support.start_aged(card, support.ROLE.IMPLEMENTER, 60)

    -- Follow the card to Review while the board refuses only the time entry
    backend.time_refusal = "Limit reached (at most 500 time entries started per day)"
    local _, _, lost = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the note to say one minute
    eq(lost, 1)
    eq(
        backend.calls[2][3],
        "The implementer clock dropped 1 minute. The board refused the log: "
            .. backend.time_refusal
            .. "."
    )
end)

test("follow posts no note when a refused stop drops under a minute", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card with a 30 second clock and a stop another run already claimed
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 30)
    local claimed = clock.stopping_path(card.id)
    fs.write(claimed, "taken")

    -- Follow the card to Review
    local reason = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the drop and no note
    eq(started.code, nil, started.message)
    eq(reason, clock.Reason.DROPPED)
    eq(backend.calls, {})
end)

test("follow posts no note when another stop already claimed the clock", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card with a 42 minute clock and a stop another run already claimed
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 42 * 60)
    fs.write(clock.stopping_path(card.id), "taken")

    -- Follow the card to Review
    local reason = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the drop and no note, since the other stop logs the minutes
    eq(started.code, nil, started.message)
    eq(reason, clock.Reason.DROPPED)
    eq(backend.calls, {})
end)

test("follow logs nothing for a stretch under a minute and starts the next role", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a card in progress with a clock under a minute old
    local card = colored("green")
    card.outcomes = outcomes(2)
    card.column = PROGRESS_NAME
    local backend = fake({ card })
    backend.stages = board.stages()
    local restore, started = support.start_aged(card, support.ROLE.IMPLEMENTER, 30)

    -- Follow the card to Review
    local reason, detail = clock.follow(backend, card, support.COLUMN_NAME.REVIEW, LEAD)
    local ticking = clock.read(ID_C)
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect no time logged and the next role ticking
    eq(started.code, nil, started.message)
    eq(reason, nil, detail)
    eq(backend.calls, {})
    eq(ticking.role, support.ROLE.REVIEWER)
    eq(ticking.start, support.CLOCK_START + 30)
end)

test("take prints the minutes a refused clock log dropped", function()
    -- Point the state at a fresh directory
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())

    -- Hold a Ready card with a 40 minute reviewer clock that the take must stop
    local card = colored("green")
    card.column = support.COLUMN_NAME.READY
    local backend = fake({ card })
    backend.time_refusal = "Limit reached (at most 500 time entries started per day)"
    function backend:claim()
        return 7
    end
    function backend:keepalive()
        return 0
    end
    local restore, started = support.start_aged(card, support.ROLE.REVIEWER, 40 * 60)

    -- Take the card while the board refuses the time entry
    local result = cmd_board.take(backend, { "cccccccc", "--as", "dotfiles/implementer/cccccccc" })
    restore()
    os.setenv("XDG_STATE_HOME", previous)

    -- Expect the take to succeed and print the dropped line
    eq(started.code, nil, started.message)
    eq(result.code, nil, result.message)
    ok(
        result.output:find(
            "\nThe clock dropped 40 minutes on cccccccc. " .. backend.time_refusal .. ".",
            1,
            true
        ),
        result.output
    )
end)

test("count returns the read reason for an unreadable queue", function()
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())
    local pending = queue.new("dotfiles")
    assert(fs.mkdir(pending.path, { parents = true }))
    local count, message, reason = pending:count()
    os.setenv("XDG_STATE_HOME", previous)
    eq(count, nil)
    eq(reason, queue.Reason.READ)
    ok(message ~= "", "the system's text is kept")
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

test("claim_card writes one dev-claim record for a second take under one name", function()
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())
    local stub = claim_counter(function(opts: board.ClaimOpts)
        return opts.fence or 1
    end)
    local card = { id = "cccc3333", size = "1 Pomodoro" }
    local _, first = runner.claim_card(stub, card, "dotfiles/a")
    card.claimant = "dotfiles/a"
    local _, second = runner.claim_card(stub, card, "dotfiles/a")
    os.setenv("XDG_STATE_HOME", previous)
    eq(first, 1)
    eq(second, 1)
    eq(stub.notes, 1)
end)

test("claim_card writes a record when the claim lapsed after the fetch", function()
    local previous = os.getenv("XDG_STATE_HOME") or ""
    os.setenv("XDG_STATE_HOME", support.tempdir())
    local stub = claim_counter(function()
        return 4
    end)
    local card = { id = "cccc3333", size = "1 Pomodoro", claimant = "dotfiles/a" }
    assert(claims.write({ card = card.id, fence = 3 }))
    local _, fence = runner.claim_card(stub, card, "dotfiles/a")
    os.setenv("XDG_STATE_HOME", previous)
    eq(fence, 4)
    eq(stub.notes, 1)
end)

test("failure capitalizes a single-line message and adds the missing period", function()
    local result = guards.failure("pomb answered 409: task owned by someone")
    eq(result.message, "Pomb answered 409: task owned by someone.")
    eq(result.code, 1)
end)

test("failure keeps a message that starts with new.png lowercase", function()
    eq(guards.failure("new.png is missing").message, "new.png is missing.")
end)

test("failure leaves a multi-line message as written", function()
    local message = table.concat({ "lint failed", "second line without a period" }, "\n")
    eq(guards.failure(message).message, message)
end)

test("failure leaves a message that already ends in punctuation", function()
    eq(guards.failure("Already a sentence.").message, "Already a sentence.")
    eq(guards.failure("Is it done?").message, "Is it done?")
    eq(guards.failure("Stop now!").message, "Stop now!")
end)

test("file_refusal writes one sentence per reason", function()
    local Reason = board.FileReason
    local path = "/state/dev/tokens/abc"
    eq(board.file_refusal(Reason.MAKE_DIR, nil, path), "Cannot make " .. path .. ".")
    eq(board.file_refusal(Reason.WRITE, nil, path), "Cannot write " .. path .. ".")
    eq(
        board.file_refusal(Reason.NOT_TOKEN_FILE, nil, path),
        "The token file " .. path .. " is not a token file."
    )
    eq(board.file_refusal(Reason.DELETE, nil, path), "Cannot delete " .. path .. ".")
    eq(board.file_refusal(Reason.PROTECT, nil, path), "Cannot protect " .. path .. ".")
    eq(board.file_refusal(Reason.LOCK, nil, path), "Cannot lock " .. path .. ".")
    eq(
        board.file_refusal(Reason.LOCK, "Is a directory", path),
        "Cannot lock " .. path .. ": Is a directory."
    )
    eq(
        board.file_refusal(Reason.READ, "Permission denied.", path),
        "Cannot read " .. path .. ": Permission denied."
    )
    eq(board.file_refusal(Reason.NOT_JSON, nil, path), path .. " is not valid JSON.")
    eq(board.file_refusal(nil, "no space left"), "No space left.")
end)

test("transport_refusal writes one sentence per transport reason", function()
    local Reason = board.TransportReason
    local prefix = "Board unavailable: "
    local refused = "Board refused: "
    eq(
        board.transport_refusal(Reason.UNREACHABLE, { url = "https://p.test", code = 7 }),
        prefix .. "Cannot reach https://p.test (curl exit 7)."
    )
    eq(board.transport_refusal(Reason.UNREADABLE), prefix .. "Pomb sent an answer dev cannot read.")
    eq(
        board.transport_refusal(Reason.REFUSED, { status = 502, message = "bad gateway." }),
        prefix .. "Pomb answered 502: bad gateway."
    )
    eq(
        board.transport_refusal(Reason.EXPIRED),
        prefix .. "The role token expired. Mint it again from its issuer."
    )
    eq(
        board.transport_refusal(Reason.DENIED, { permission = "tasks.edit", role = "lead" }),
        refused
            .. "Pomb answered 403. This token (role lead) lacks the tasks.edit permission "
            .. "on every board. Use a token that has it."
    )
    eq(
        board.transport_refusal(Reason.UNASSIGNED, { permission = "tasks.edit", board_id = "b9" }),
        refused
            .. "This token has the tasks.edit permission but is not assigned to board b9. "
            .. "Add the board to the token."
    )
    eq(
        board.transport_refusal(Reason.EXCEEDS, { role = "worker", action = "tasks.bin" }),
        refused .. "Pomb answered 403: the worker role cannot tasks.bin."
    )
    eq(
        board.transport_refusal(Reason.LOCKED, { message = "owner pending" }),
        "Pomb locked this card: owner pending."
    )
    eq(
        board.transport_refusal(Reason.LOCKED, { message = "Owner pending." }),
        "Pomb locked this card: Owner pending."
    )
    eq(
        board.transport_refusal(Reason.EXCEEDS, { role = "worker", action = "Too much." }),
        refused .. "Pomb answered 403: the worker role cannot Too much."
    )
    eq(
        board.transport_refusal(Reason.LOCKED, {}),
        "Pomb locked this card: comments, moves, edits, reorders and resizes are refused "
            .. "until the owner answers and the label that locks it is removed."
    )
    eq(board.transport_refusal(Reason.PASS_TIMEOUT), prefix .. "The password store timed out.")
    eq(
        board.transport_refusal(Reason.PASS_ENTRY, { entry = "pomb/x" }),
        prefix .. "The password store is locked or has no entry pomb/x."
    )
    eq(
        board.transport_refusal(Reason.PASS_EMPTY),
        prefix .. "The token is empty or not plain text."
    )
    eq(
        board.transport_refusal(
            Reason.SECRET,
            { reference = "env:POMB_TOKEN", message = "variable POMB_TOKEN is not set" }
        ),
        prefix .. "Cannot read the Pomb token from env:POMB_TOKEN: variable POMB_TOKEN is not set."
    )
end)

test("transport_refusal words the comment and delete refusals", function()
    local Reason = board.TransportReason
    eq(board.transport_refusal(Reason.NOT_YOURS), "That comment is not yours to change.")
    eq(
        board.transport_refusal(Reason.NEEDS_LEAD),
        "Pomb refused the delete. It needs subtasks.delete, which only the lead token holds. "
            .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml."
    )
end)

test("transport_refusal writes the layout lookup sentences", function()
    local Reason = board.TransportReason
    local prefix = "Board unavailable: "
    local refused = "Board refused: "
    eq(
        board.transport_refusal(Reason.NO_COLUMN, { name = "Verify" }),
        prefix .. "The board has no Verify column."
    )
    eq(
        board.transport_refusal(Reason.NO_LANE, { name = "Fast" }),
        prefix .. "The board has no Fast lane."
    )
    eq(
        board.transport_refusal(Reason.NO_COLOUR, { name = "blue" }),
        prefix .. "The board has no blue colour."
    )
    eq(
        board.transport_refusal(Reason.NO_BOARD, { name = "dotfiles" }),
        prefix .. "Pomb has no board named dotfiles."
    )
    eq(
        board.transport_refusal(Reason.UNLISTED_BOARD, { name = "dotfiles", names = { "A", "B" } }),
        prefix
            .. "Pomb lists no board named dotfiles for this token, which is assigned only to "
            .. "A, B. If the board exists, add it to the token."
    )
    eq(
        board.transport_refusal(Reason.UNLISTED_BOARD, { name = "dotfiles", names = {} }),
        prefix
            .. "Pomb lists no board named dotfiles for this token, which is assigned only to "
            .. "no boards. If the board exists, add it to the token."
    )
    eq(board.transport_refusal(Reason.NO_FENCE), prefix .. "Pomb sent an owner with no fence.")
    eq(board.transport_refusal(Reason.NO_TOKEN), prefix .. "Pomb sent no usable token.")
    eq(
        board.transport_refusal(Reason.ROLES_NOT_HELD, { role = "lead", name = "demo", id = "b1" }),
        refused
            .. "The token (role lead) does not hold board demo (b1), so it cannot be granted "
            .. "the standard roles. Add the board to the token."
    )
    eq(
        board.transport_refusal(Reason.ROLES_NOT_HELD, { name = "demo", id = "b1" }),
        refused
            .. "The token does not hold board demo (b1), so it cannot be granted "
            .. "the standard roles. Add the board to the token."
    )
    eq(
        board.transport_refusal(Reason.ROLES_NO_BOARD, { name = "demo", message = "gone" }),
        refused
            .. "Board demo does not exist on Pomb. It cannot be granted the standard roles. gone."
    )
    eq(
        board.transport_refusal(Reason.ROLES_QUOTA, { message = "Over." }),
        refused .. "The account is over its quota. The standard roles cannot be created. Over."
    )
end)

for _, kind in ipairs({ "jj", "git" }) do
    if os.which(kind) and os.which("git") then
        local IDENT = support.JJ_IDENT
        local SHORT = "cccccccc"
        local quietly = support.quietly
        local project = kind == "jj" and support.jj_project or support.git_project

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
            support.with_vars(vars, function()
                run(project())
            end)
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

        test(kind .. " take makes the card's workspace and reuses it", function()
            within(function(root: string)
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
                local path = os.getenv("DEV_WS_ROOT") .. "/" .. fs.basename(root) .. "/" .. SHORT
                eq(result.code, nil, result.message)
                ok(result.output:find("\nworkspace " .. path, 1, true), result.output)
                eq(fs.is_dir(path), true)
                eq(cmd_board.new_workspace(root, SHORT), path)
            end)
        end)

        test(kind .. " move to Blocked removes an empty workspace", function()
            within(function(root: string)
                local path = workspace(root)
                local result =
                    cmd_board.move(in_progress(root), { SHORT, support.COLUMN_NAME.BLOCKED })
                eq(result.code, nil, result.message)
                ok(result.output:find("The workspace is gone.", 1, true), result.output)
                eq(fs.exists(path), false)
            end)
        end)

        test(kind .. " move to Blocked keeps a workspace that holds work", function()
            within(function(root: string)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root)
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.BLOCKED })
                eq(result.code, nil, result.message)
                eq(
                    result.output,
                    "moved cccccccc to Blocked\nKept the workspace "
                        .. path
                        .. ". It holds unlanded work."
                )
                eq(fs.exists(path .. "/draft"), true)
            end)
        end)

        test(kind .. " move to Done closes a no-change card and removes its workspace", function()
            within(function(root: string)
                local path = workspace(root)
                local backend = in_progress(path, support.COLUMN_NAME.VERIFY)
                backend:cards()[1].labels = { board.NO_CHANGE }
                backend.listed = {}
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                eq(result.code, nil, result.message)
                ok(result.output:find("The workspace is gone.", 1, true), result.output)
                eq(fs.exists(path), false)
                local calls = backend.calls
                eq(calls[#calls][1], "note")
                ok(calls[#calls][3]:find("Closed with no change", 1, true))
                eq(calls[#calls - 1][1], "move")
            end)
        end)

        test(kind .. " move to Done refuses an unlabelled empty card", function()
            within(function(root: string)
                local path = workspace(root)
                local backend = in_progress(path, support.COLUMN_NAME.VERIFY)
                backend.listed = {}
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                eq(result.code, 1)
                if kind == "jj" then
                    ok(result.message:find("+" .. board.NO_CHANGE, 1, true), result.message)
                end
                eq(fs.exists(path), true)
                for _, call in ipairs(backend.calls) do
                    ok(call[1] ~= "move" and call[1] ~= "note", "the card was closed")
                end
            end)
        end)

        test(kind .. " move to Done refuses a workspace that holds work", function()
            within(function(root: string)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root, support.COLUMN_NAME.VERIFY)
                local result = cmd_board.move(backend, { SHORT, support.COLUMN_NAME.DONE })
                eq(result.code, 1)
                ok(result.message:find("holds unlanded work", 1, true), result.message)
                ok(result.message:find(path, 1, true), result.message)
                eq(fs.exists(path .. "/draft"), true)
                for _, call in ipairs(backend.calls) do
                    ok(call[1] ~= "move", "the card moved")
                end
            end)
        end)

        test(kind .. " discard refuses a workspace that holds work", function()
            within(function(root: string)
                local path = workspace(root)
                assert(fs.write(path .. "/draft", "x"))
                local backend = in_progress(root)
                local result = cmd_board.run("discard", { SHORT }, backend)
                eq(result.code, 1)
                ok(result.message:find("cannot be discarded", 1, true), result.message)
                ok(result.message:find("holds unlanded work", 1, true), result.message)
                eq(fs.exists(path .. "/draft"), true)
                eq(#backend.calls, 0)
            end)
        end)

        test(kind .. " discard removes an empty workspace", function()
            within(function(root: string)
                local path = workspace(root)
                local result = cmd_board.run("discard", { SHORT }, in_progress(root))
                eq(result.code, nil, result.message)
                eq(fs.exists(path), false)
            end)
        end)

        test(kind .. " ask removes an empty workspace", function()
            within(function(root: string)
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
                eq(result.code, nil, result.message)
                ok(result.output:find("The workspace is gone.", 1, true), result.output)
                eq(fs.exists(path), false)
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
                DEV_WS_ROOT = os.getenv("DEV_WS_ROOT"),
                XDG_STATE_HOME = os.getenv("XDG_STATE_HOME"),
            }
            return support.dev(path, { "vcs", "ws", "ls" }, { cwd = path, env = env })
        end

        test(kind .. " take --on starts the workspace on the other card's change", function()
            within(function(root: string)
                local a, b = stacked(root)
                eq(fs.read(b .. "/a.txt"), "one\n")
                eq(stack.read(b).on, SHORT)
                eq(fs.read(a .. "/a.txt"), "one\n")
            end)
        end)

        local function break_remote(root)
            if kind == "jj" then
                quietly(
                    { "jj", "-R", root, "git", "remote", "set-url", "origin", "/nonexistent" },
                    IDENT
                )
            else
                support.git(root, "remote", "set-url", "origin", "/nonexistent")
            end
        end

        local function noted(run)
            local seen = {}
            local original = command.note
            command.note = function(text: string)
                seen[#seen + 1] = text
            end
            local passed, err = pcall(run)
            command.note = original
            assert(passed, err)
            return seen
        end

        test(kind .. " take prints the local trunk notice when the fetch fails", function()
            within(function(root: string)
                -- Take a Ready card while the fetch of the remote of record fails
                break_remote(root)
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
                local result
                local seen = noted(function()
                    result =
                        cmd_board.take(backend, { SHORT, "--as", "dotfiles/implementer/" .. SHORT })
                end)

                -- Expect the workspace made and the notice of dev vcs ws new printed
                local path = os.getenv("DEV_WS_ROOT") .. "/" .. fs.basename(root) .. "/" .. SHORT
                eq(result.code, nil, result.message)
                ok(result.output:find("\nworkspace " .. path, 1, true), result.output)
                eq(fs.is_dir(path), true)
                eq(#seen, 1)
                ok(seen[1]:find("The fetch from origin failed: ", 1, true) == 1, seen[1])
                ok(seen[1]:find("The workspace starts on the local trunk ", 1, true), seen[1])
            end)
        end)

        test(
            kind .. " take --on makes the workspace despite a failed fetch with no notice",
            function()
                within(function(root: string)
                    -- Make the workspace to start on, then break the remote
                    workspace(root)
                    break_remote(root)

                    -- Make the stacked workspace while the fetch fails
                    local path, why
                    local seen = noted(function()
                        path, why = cmd_board.new_workspace(root, UNDER, SHORT)
                    end)

                    -- Expect it made with no notice
                    eq(why, nil)
                    eq(stack.read(assert(path)).on, SHORT)
                    eq(seen, {})
                end)
            end
        )

        test(kind .. " a workspace on a card with no workspace is not made", function()
            within(function(root: string)
                local path, why = cmd_board.new_workspace(root, UNDER, SHORT)
                eq(path, nil)
                ok(why:find("does not exist", 1, true), why)
                local base = os.getenv("DEV_WS_ROOT") .. "/" .. fs.basename(root)
                eq(fs.exists(base .. "/" .. UNDER), false)
            end)
        end)

        test(kind .. " take --on refuses a card with no workspace before it claims", function()
            within(function(root: string)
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
                eq(result.code, 1)
                ok(result.message:find("has no workspace", 1, true), result.message)
            end)
        end)

        test(kind .. " a rewrite of the other card leaves the workspace fresh", function()
            within(function(root: string)
                local a, b = stacked(root)
                rewrite_in(a, "a.txt", "two\n")
                local out, code = run_dev(b)
                eq(code, 0, out)
                eq(fs.read(b .. "/a.txt"), "two\n")
            end)
        end)

        test(kind .. " a rewrite that conflicts is reported and the land is refused", function()
            within(function(root: string)
                local a, b = stacked(root)
                commit_in(b, "a.txt", "from b\n", "feat: b")
                local before = support.rev(b, "HEAD")
                rewrite_in(a, "a.txt", "two\n")
                local out, code = run_dev(b)
                if kind == "jj" then
                    eq(code, 0, out)
                    ok(out:find("holds conflicts", 1, true), out)
                    local state, why = land.state(b)
                    eq(state, nil)
                    ok(why:find("has conflicts", 1, true), why)
                else
                    eq(code, 1, out)
                    ok(out:find("conflicts in a.txt", 1, true), out)
                    eq(support.rev(b, "HEAD"), before)
                    local status = os.capture({ "git", "-C", b, "status", "--porcelain" })
                    eq(status, "")
                    local git_dir = os.capture({ "git", "-C", b, "rev-parse", "--git-dir" })
                    eq(fs.exists(git_dir:gsub("\n$", "") .. "/rebase-merge"), false)
                end
            end)
        end)

        if kind == "git" then
            test("git a stacked worktree follows trunk when the other card landed", function()
                within(function(root: string)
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
                    eq(refusal, nil)
                    eq(notice, nil)
                    eq(stack.read(b), nil)
                    eq(fs.read(b .. "/a.txt"), "one\n")
                    eq(fs.read(b .. "/t.txt"), "t\n")
                    local out, code = os.capture({
                        "git",
                        "-C",
                        b,
                        "merge-base",
                        "--is-ancestor",
                        "origin/master",
                        "HEAD",
                    })
                    eq(code, 0, out)
                    local moved, why = land.rebase(b)
                    eq(moved, false, tostring(why))
                end)
            end)

            test("git a stacked worktree with uncommitted changes refuses to follow", function()
                within(function(root: string)
                    local a, b = stacked(root)
                    rewrite_in(a, "a.txt", "two\n")
                    assert(fs.write(b .. "/a.txt", "dirty\n"))
                    local refusal = stack.refresh(b)
                    ok(refusal:find("uncommitted changes", 1, true), tostring(refusal))
                    eq(fs.read(b .. "/a.txt"), "dirty\n")
                    eq(stack.read(b).on, SHORT)
                end)
            end)

            test("git a stacked worktree keeps its marker in its own git directory", function()
                within(function(root: string)
                    local _, b = stacked(root)
                    eq(fs.is_dir(b .. "/.git"), false)
                    local out = os.capture({ "git", "-C", b, "rev-parse", "--git-dir" })
                    local git_dir = (out:gsub("\n$", ""))
                    eq(fs.read(git_dir .. "/dev-on"):match("on=([^\n]+)"), SHORT)
                    eq(fs.exists(b .. "/dev-on"), false)
                    eq(stack.read(b).on, SHORT)
                end)
            end)

            test("git a detached stacked worktree is left alone", function()
                within(function(root: string)
                    local a, b = stacked(root)
                    support.git(b, "checkout", "-q", "--detach")
                    local before = support.rev(b, "HEAD")
                    rewrite_in(a, "a.txt", "two\n")
                    local refusal = stack.refresh(b)
                    ok(refusal:find("detached", 1, true), tostring(refusal))
                    eq(support.rev(b, "HEAD"), before)
                end)
            end)
        end

        test(kind .. " land refuses the stacked card while the other has not landed", function()
            within(function(root: string)
                local _, b = stacked(root)
                commit_in(b, "b.txt", "b\n", "feat: b")
                local moved, why = land.rebase(b)
                eq(moved, nil)
                ok(tostring(why):find("unlanded parent", 1, true), tostring(why))
            end)
        end)
    end
end

test("take prints the workspace it made", function()
    local asked
    local result = taken(function(root: string, short: string)
        asked = { root, short }
        return "/w/cccccccc"
    end)
    eq(result.code, nil, result.message)
    eq(asked, { "/proof", "cccccccc" })
    ok(result.output:find("\nworkspace /w/cccccccc", 1, true), result.output)
end)

test("take keeps the claim when the workspace cannot be made", function()
    local result = taken(function()
        return nil, "the fetch failed"
    end)
    eq(result.code, nil, result.message)
    ok(result.output:find("took cccccccc", 1, true), result.output)
    eq(result.output:find("\nworkspace ", 1, true), nil)
end)
