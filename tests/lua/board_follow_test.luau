--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local board = require("@dev/board")
local claims = require("@dev/board/claims")
local role_clock = require("@dev/board/clock")
local cmd_board = require("@dev/cmd/board")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local stack = require("@dev/stack")
local queue_store = require("@dev/board/queue")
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
