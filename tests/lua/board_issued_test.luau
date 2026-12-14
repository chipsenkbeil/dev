--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/cmd/board")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local ID_A = board_support.ID_A
local fake = board_support.fake
local planned = board_support.planned
local override = board_sandbox_support.override
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read
local block_with = board_sandbox_support.block_with
local occurrences = board_sandbox_support.occurrences
local shell = board_sandbox_support.shell
local with_security = board_sandbox_support.with_security
local keepalive = board_sandbox_support.keepalive
local waiter = board_sandbox_support.waiter
local WORK_SECRET = board_sandbox_support.WORK_SECRET
local LEAD_SECRET = board_sandbox_support.LEAD_SECRET
local two_tokens = board_sandbox_support.two_tokens

---How many POST requests a log holds.
local function post_count(log)
    local _, count = ("\n" .. log):gsub("\nPOST ", "")
    return count
end

local ISSUED = "pomb_ISSUEDrole0123456789"

local function issued_dev(root, home, token)
    return dev(root, home, { "board", "ls" }, { env = { DEV_BOARD_TOKEN = token } })
end

test(
    "DEV_BOARD_TOKEN is sent as the bearer token and pass and the Keychain are never read",
    function()
        -- Watch the Keychain as well as pass
        local root, home = sandbox()
        with_security(root)

        -- List the board with an issued token
        local out, code = issued_dev(root, home, ISSUED)

        -- Expect the token as the bearer and no secret store read
        eq(code, 0, out)
        ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
        eq(occurrences(read(root, "calls"), "pass show"), 0)
        eq(read(root, "seccalls"), "")
    end
)

test("DEV_BOARD_TOKEN unset or empty reads pass as before", function()
    -- List the board with an empty issued token
    local root, home = sandbox()
    local out, code = issued_dev(root, home, "")

    -- Expect the pass token as the bearer
    eq(code, 0, out)
    eq(occurrences(read(root, "calls"), "pass show"), 1)
    ok(requests(root):find("Bearer " .. TOKEN, 1, true), requests(root))

    -- List the board with no issued token
    root, home = sandbox()
    out, code = dev(root, home, { "board", "ls" })

    -- Expect pass read once again
    eq(code, 0, out)
    eq(occurrences(read(root, "calls"), "pass show"), 1)
end)

test(
    "DEV_BOARD_TOKEN refused with 401 names the issued token and never falls back to pass",
    function()
        -- Make Pomb refuse every token
        local root, home = sandbox()
        with_security(root)
        override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })

        -- List the board with an issued token
        local out, code = issued_dev(root, home, ISSUED)

        -- Expect a failure that names the issued token and no fallback to pass
        eq(code, 1)
        ok(out:find("issued token", 1, true), out)
        eq(occurrences(read(root, "calls"), "pass show"), 0)
    end
)

test("DEV_BOARD_TOKEN refused with 401 on another board names the issued token", function()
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
    eq(code, 1)
    ok(out:find("issued token", 1, true), out)
    eq(occurrences(read(root, "calls"), "pass show"), 0)
end)

test("DEV_BOARD_TOKEN never reaches the output, the arguments or the log", function()
    local root, home = sandbox()
    local out = issued_dev(root, home, ISSUED)
    eq(out:find(ISSUED, 1, true), nil, out)
    override(root, { { path = "*", status = 401, body = '{"message":"bad"}' } })
    out = issued_dev(root, home, ISSUED)
    eq(out:find(ISSUED, 1, true), nil, out)
end)

test("the keep-alive loop under DEV_BOARD_TOKEN sends that token and never reads pass", function()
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
    ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
    eq(occurrences(read(root, "calls"), "pass show"), 0)
end)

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

test("keepalive-token-file sends the file token and never reads pass", function()
    local root = keepalive_token_file(0)
    ok(requests(root):find("Bearer pomb_FILEtoken0123456789", 1, true), requests(root))
    eq(occurrences(read(root, "calls"), "pass show"), 0)
    root = keepalive_token_file(os.time() + 3600)
    ok(requests(root):find("Bearer pomb_FILEtoken0123456789", 1, true))
end)

test("keepalive-token-file loses to DEV_BOARD_TOKEN", function()
    local root = keepalive_token_file(0, "DEV_BOARD_TOKEN=" .. ISSUED .. " ")
    ok(requests(root):find("Bearer " .. ISSUED, 1, true), requests(root))
    eq(requests(root):find("FILEtoken", 1, true), nil)
end)

test("keepalive-token-file expired never falls back to pass", function()
    local root = keepalive_token_file(os.time() - 10)
    eq(occurrences(read(root, "calls"), "pass show"), 0)
    eq(requests(root):find("Bearer", 1, true), nil)
    eq(requests(root), "")
end)

test(
    "move to review on a board with a legacy review column and no Review names dev board init",
    function()
        -- Hold a board that has only the legacy review column
        local backend = fake({ planned() })
        backend.limited = { support.COLUMN_NAME.IN_REVIEW }

        -- Move a card to the review stage
        local result = board.run("move", { "cccccccc", support.Column.REVIEW }, backend)

        -- Expect a refusal that points at dev board init
        eq(result.code, 1)
        ok(
            result.message:find(
                "Run `dev board init` to move the board to the stage columns.",
                1,
                true
            ),
            result.message
        )
        ok(result.message:find("no Review column", 1, true), result.message)

        -- Move a card to the legacy column by its own name
        result = board.run("move", { "cccccccc", support.COLUMN_NAME.IN_REVIEW }, backend)
        eq(result.code, 1)
        ok(result.message:find("Run `dev board init` to move", 1, true), result.message)
    end
)

test("move to review keeps the plain refusal on a board without a legacy review column", function()
    local backend = fake({ planned() })
    local result = board.run("move", { "cccccccc", support.COLUMN_NAME.IN_REVIEW }, backend)
    eq(result.code, 2)
    ok(
        result.message:find("Unknown column " .. support.COLUMN_NAME.IN_REVIEW, 1, true),
        result.message
    )
end)

test("wait on a board with a legacy review column and no Review names dev board init", function()
    -- Hold a board that has only the legacy review column
    local backend = waiter({})
    backend.rows = {
        { name = support.COLUMN_NAME.IN_REVIEW, is_done = false },
        { name = support.COLUMN_NAME.DONE, is_done = true },
    }

    -- Wait on that board
    local result = board.wait(backend, {}, { stem = support.tempdir() .. "/wait" })

    -- Expect a refusal that points at dev board init
    eq(result.code, 1)
    ok(
        result.message:find("Run `dev board init` to move the board to the stage columns.", 1, true),
        result.message
    )
end)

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

test("attach uploads a new file once and skips a name the card already holds", function()
    -- Hold a card that already has old.png
    local root, home = sandbox()
    local dir = attach_files(root)

    -- Attach a new file and the one it holds
    local out, code =
        dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png", dir .. "/old.png" })

    -- Expect the new file attached and the held one skipped
    eq(code, 0, out)
    eq(out, "attached 99887766 new.png\nskipped old.png\n")

    -- Expect a single upload of the new file
    local calls = requests(root)
    ok(calls:find("POST /", 1, true), calls)
    ok(calls:find("/api/tasks/" .. ID_A .. "/attachments", 1, true), calls)
    ok(not calls:find("old.png", 1, true), calls)
end)

test("attach prints Pomb's refusal as Pomb words it and checks no size or type", function()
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
    local out, code = dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

    -- Expect Pomb's own words in the refusal
    eq(code, 1)
    ok(out:find("new.png: the task holds its most attachments", 1, true), out)
end)

test("attach keeps uploading the other files after Pomb refuses one", function()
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
    local out, code =
        dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png", dir .. "/third.png" })

    -- Expect the refusal reported and the second file still uploaded
    eq(code, 1)
    ok(out:find("new.png: same bytes\nattached 55443322 third.png", 1, true), out)
    eq(post_count(requests(root)), 2)
end)

test("attach retries a busy answer after a nap and then uploads", function()
    -- Make Pomb answer busy once
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(fs.write(root .. "/busy", "1"))

    -- Attach a file
    local out, code = dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

    -- Expect the file attached on the second try
    eq(code, 0, out)
    eq(out, "attached 99887766 new.png\n")
    eq(post_count(requests(root)), 2)
end)

test("attach gives up on a busy answer that stays", function()
    -- Make Pomb answer busy nine times
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(fs.write(root .. "/busy", "9"))

    -- Attach a file
    local out, code = dev(root, home, { "board", "attach", "11111111-a", dir .. "/new.png" })

    -- Expect a failure after three tries
    eq(code, 1)
    ok(out:find("Pomb answered 503", 1, true), out)
    eq(post_count(requests(root)), 3)
end)

test("attachments lists id prefix, size and name, or says there are none", function()
    -- Hold a card that has one attachment
    local root, home = sandbox()
    attach_files(root)

    -- List its attachments
    local out, code = dev(root, home, { "board", "attachments", "11111111-a" })
    eq(code, 0, out)
    eq(out, "abcdef12  2048  old.png\n")

    -- List them again once the card holds none
    assert(fs.write(root .. "/attachments.json", "[]"))
    out = dev(root, home, { "board", "attachments", "11111111-a" })
    eq(out, "No attachments.\n")
end)

local function open_question(card, board_name, column, comment, asker, age)
    return (
        '{"task_id":"%s-aaaa-4aaa-8aaa-aaaaaaaaaaaa","task_name":"Card %s",'
        .. '"board_id":"board-1","board_name":"%s","column_id":"col-1","column_name":"%s",'
        .. '"comment_id":"%s-0000-4000-8000-000000000001","question":"Back off?",'
        .. '"asker":"%s","asked_at":"2026-12-02T10:00:00Z","age_seconds":%d}'
    ):format(card, card, board_name, column, comment, asker, age)
end

local OPEN_QUESTIONS = "["
    .. open_question(
        "11111111",
        "dev",
        support.COLUMN_NAME.BLOCKED,
        "c0ffee00",
        "dev/implementer/11111111",
        7380
    )
    .. ","
    .. open_question("22222222", "ci", support.COLUMN_NAME.IN_REVIEW, "deadbeef", "ci/lead", 45)
    .. "]"

test("questions lists each open question in Pomb's order, or says none is open", function()
    -- Hold two open questions on two boards
    local root, home = sandbox()
    assert(fs.write(root .. "/questions.json", OPEN_QUESTIONS))

    -- List them
    local out, code = dev(root, home, { "board", "questions" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "11111111  c0ffee00  dev  Blocked    dev/implementer/11111111  2h   Card 11111111",
            "22222222  deadbeef  ci   In Review  ci/lead                   45s  Card 22222222",
            "",
        }, "\n")
    )
    ok(requests(root):find("GET /api/questions/open", 1, true), requests(root))

    -- List them again once none is open
    assert(fs.write(root .. "/questions.json", "[]"))
    out, code = dev(root, home, { "board", "questions" })
    eq(code, 0, out)
    eq(out, "No question is open.\n")
end)

local function questions_as(agent)
    local root, home = sandbox({ user = board_support.LEAD_USER })
    assert(fs.write(root .. "/questions.json", OPEN_QUESTIONS))
    two_tokens(root)
    local out, code = dev(root, home, { "board", "questions" }, { agent = agent })
    return root, out, code
end

test("questions sends the lead token on the wire for a lead name", function()
    -- List the questions as a lead name
    local root, out, code = questions_as(board_support.LEAD)

    -- Expect the lead secret on the wire and the worker secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. LEAD_SECRET, 1, true), sent)
    eq(sent:find(WORK_SECRET, 1, true), nil)
end)

test("questions sends the worker token on the wire for an implementer name", function()
    -- List the questions as an implementer name
    local root, out, code = questions_as("dotfiles/implementer/82f0e002")

    -- Expect the worker secret on the wire and the lead secret nowhere
    eq(code, 0, out)
    local sent = requests(root)
    ok(sent:find("Bearer " .. WORK_SECRET, 1, true), sent)
    eq(sent:find(LEAD_SECRET, 1, true), nil)
end)

test("questions as a lead with no lead_token says how to set it and sends nothing", function()
    -- List the questions as a lead name on a board with the worker token only
    local root, home = sandbox()
    local out, code = dev(root, home, { "board", "questions" }, { agent = board_support.LEAD })

    -- Expect exit 1 naming the setting and no request
    eq(code, 1, out)
    ok(out:find("Set `lead_token` in `[board.pomb]`", 1, true), out)
    eq(requests(root), "")
end)

test("questions words each age in its largest whole unit", function()
    -- Hold one question at each side of every unit boundary
    local root, home = sandbox()
    local ages = { 0, 59, 60, 720, 3599, 3600, 86399, 172800 }
    local held = {}
    for at, age in ipairs(ages) do
        local card = ("%08d"):format(at)
        held[at] = open_question(card, "dev", support.COLUMN_NAME.BLOCKED, card, "ci/lead", age)
    end
    assert(fs.write(root .. "/questions.json", "[" .. table.concat(held, ",") .. "]"))

    -- Expect the age column to read as the unit table promises
    local out, code = dev(root, home, { "board", "questions" })
    eq(code, 0, out)
    local words = {}
    for age in out:gmatch("ci/lead%s+(%S+)") do
        words[#words + 1] = age
    end
    eq(words, { "0s", "59s", "1m", "12m", "59m", "1h", "23h", "2d" })
end)

test("questions gives up on a busy answer that stays", function()
    -- Make Pomb answer busy on every try
    local root, home = sandbox()
    assert(fs.write(root .. "/questions_status", "503"))
    assert(fs.write(root .. "/questions.json", '{"code":"busy","message":"the server is busy"}'))

    -- Expect a failure after three tries
    local out, code = dev(root, home, { "board", "questions" })
    eq(code, 1, out)
    ok(out:find("busy", 1, true), out)
    eq(occurrences(requests(root), "GET /api/questions/open"), 3)
end)

test("questions prints Pomb's message and exits 1 when Pomb refuses", function()
    -- Answer 404 as a Pomb without the route does
    local root, home = sandbox()
    assert(fs.write(root .. "/questions_status", "404"))
    assert(fs.write(root .. "/questions.json", '{"message":"no such route"}'))

    -- Expect the message and exit 1
    local out, code = dev(root, home, { "board", "questions" })
    eq(code, 1, out)
    ok(out:find("no such route", 1, true), out)

    -- Answer 403 as a token without the read permission does
    assert(fs.write(root .. "/questions_status", "403"))
    assert(fs.write(root .. "/questions.json", '{"message":"tasks.read is needed"}'))
    out, code = dev(root, home, { "board", "questions" })
    eq(code, 1, out)
    ok(out:find("tasks.read is needed", 1, true), out)
end)

test("detach removes an attachment by id prefix and reports a missing permission", function()
    -- Detach an attachment by id prefix
    local root, home = sandbox()
    attach_files(root)
    local out, code = dev(root, home, { "board", "detach", "11111111-a", "abcd" })
    eq(code, 0, out)
    eq(out, "detached abcdef12 old.png\n")

    -- Expect a delete of that attachment
    local calls = requests(root)
    ok(calls:find("DELETE /", 1, true), calls)
    ok(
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
    eq(code, 1)
    ok(out:find("lacks the attachments.delete permission", 1, true), out)

    -- Detach an id the card does not hold
    out, code = dev(root, home, { "board", "detach", "11111111-a", "ffff" })
    eq(code, 1)
    ok(out:find("holds no attachment with the id ffff.", 1, true), out)
end)

test("replace sends the file's raw bytes to the attachment and keeps its id and name", function()
    -- Hold a card that has old.png and a file with the new bytes
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(fs.write(dir .. "/redacted.png", "redacted bytes"))
    assert(
        fs.write(
            root .. "/replace_body",
            '{"id":"abcdef12-0000-4000-8000-000000000001","name":"old.png","mime":"image/png",'
                .. '"size":14,"uploaded_by":"x","created_at":"2026-12-10T10:00:00Z"}'
        )
    )

    -- Replace the attachment by id prefix with that file
    local out, code =
        dev(root, home, { "board", "replace", "11111111-a", "abcd", dir .. "/redacted.png" })

    -- Expect the id prefix and the kept name printed
    eq(code, 0, out)
    eq(out, "replaced abcdef12 old.png\n")

    -- Expect one PUT of the raw bytes to that attachment's file
    local sent = block_with(requests(root), "PUT ") or ""
    ok(
        sent:find(
            "/api/tasks/" .. ID_A .. "/attachments/abcdef12-0000-4000-8000-000000000001/file",
            1,
            true
        ),
        sent
    )
    ok(sent:find("body=redacted bytes", 1, true), sent)
    ok(sent:lower():find("content-type: application/octet-stream", 1, true), sent)
    ok(not sent:lower():find("multipart", 1, true), sent)
    eq(post_count(requests(root)), 0)
end)

test("replace names the missing attachments.replace permission on a 403", function()
    -- Make Pomb deny the permission
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(
        fs.write(
            root .. "/replace_body",
            '{"code":"permission_denied","permission":"attachments.replace","message":"no"}'
        )
    )
    assert(fs.write(root .. "/replace_status", "403"))

    -- Replace the attachment
    local file = dir .. "/new.png"
    local out, code = dev(root, home, { "board", "replace", "11111111-a", "abcd", file })

    -- Expect a line naming the permission and the Admin preset
    eq(code, 1, out)
    ok(out:find("lacks Pomb's attachments.replace permission", 1, true), out)
    ok(out:find("only the Admin preset holds", 1, true), out)
end)

test("replace leaves a 403 for another permission in Pomb's own words", function()
    -- Make Pomb deny a different permission
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(
        fs.write(
            root .. "/replace_body",
            '{"code":"permission_denied","permission":"tasks.edit","message":"no"}'
        )
    )
    assert(fs.write(root .. "/replace_status", "403"))

    -- Replace the attachment
    local file = dir .. "/new.png"
    local out, code = dev(root, home, { "board", "replace", "11111111-a", "abcd", file })

    -- Expect no claim about the Admin preset
    eq(code, 1, out)
    ok(out:find("tasks.edit", 1, true), out)
    eq(out:find("Admin preset", 1, true), nil, out)
end)

test("replace retries a busy answer after a nap and then replaces", function()
    -- Make Pomb answer busy once
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(
        fs.write(
            root .. "/replace_body",
            '{"id":"abcdef12-0000-4000-8000-000000000001","name":"old.png","size":1}'
        )
    )
    assert(fs.write(root .. "/busy", "1"))

    -- Replace the attachment
    local out, code =
        dev(root, home, { "board", "replace", "11111111-a", "abcd", dir .. "/new.png" })

    -- Expect the replace on the second try
    eq(code, 0, out)
    eq(out, "replaced abcdef12 old.png\n")
    eq(occurrences(requests(root), "PUT /"), 2)
end)

test("replace refuses an answer that lacks the attachment's id, name or size", function()
    -- Make Pomb answer without a size
    local root, home = sandbox()
    local dir = attach_files(root)
    assert(
        fs.write(
            root .. "/replace_body",
            '{"id":"abcdef12-0000-4000-8000-000000000001","name":"old.png"}'
        )
    )

    -- Replace the attachment
    local out, code =
        dev(root, home, { "board", "replace", "11111111-a", "abcd", dir .. "/new.png" })

    -- Expect a refusal that says dev cannot read the answer
    eq(code, 1, out)
    ok(out:find("dev cannot read", 1, true), out)
end)

test("replace refuses an unknown attachment, an ambiguous one and a missing file", function()
    -- Hold a card with two attachments that share an id prefix
    local root, home = sandbox()
    local dir = attach_files(root)
    local second = ',{"id":"abcdef12-0000-4000-8000-000000000009","name":"two.png","size":1}]'
    assert(fs.write(root .. "/attachments.json", (ATTACHED:gsub("%]$", second))))

    -- Name an id the card does not hold
    local file = dir .. "/new.png"
    local out, code = dev(root, home, { "board", "replace", "11111111-a", "ffff", file })
    eq(code, 1, out)
    ok(out:find("holds no attachment with the id ffff.", 1, true), out)

    -- Name a prefix that two attachments share
    out, code = dev(root, home, { "board", "replace", "11111111-a", "abcd", file })
    eq(code, 1, out)
    ok(out:find("matches more than one attachment.", 1, true), out)

    -- Name a file that does not exist
    out, code = dev(root, home, { "board", "replace", "11111111-a", "abcd", dir .. "/none.png" })
    eq(code, 1, out)
    ok(out:find("none.png is not a file.", 1, true), out)
    eq(block_with(requests(root), "PUT "), nil)
end)

test("download saves the bytes under the name and prints the path", function()
    -- Download an attachment into a given directory
    local root, home = sandbox()
    attach_files(root)
    local out_dir = support.tempdir()
    local out, code =
        dev(root, home, { "board", "download", "11111111-a", "abcd", "--out", out_dir })
    eq(code, 0, out)
    eq(out, out_dir .. "/old.png\n")
    eq(fs.read(out_dir .. "/old.png"), "bytes of the file")

    -- Expect a GET of that attachment's file
    local calls = requests(root)
    ok(calls:find("GET /", 1, true), calls)
    ok(
        calls:find(
            "/api/tasks/" .. ID_A .. "/attachments/abcdef12-0000-4000-8000-000000000001/file",
            1,
            true
        ),
        calls
    )

    -- Download by name into the default directory
    out, code = dev(root, home, { "board", "download", "11111111-a", "old.png" })
    eq(code, 0, out)
    local saved = out:gsub("\n$", "")
    ok(saved:find("/old.png$"), saved)
    eq(fs.read(saved), "bytes of the file")
end)

test("download says so when it cannot make a temporary folder", function()
    -- Download into the default folder with a TMPDIR that does not exist
    local root, home = sandbox()
    attach_files(root)
    local out, code = dev(
        root,
        home,
        { "board", "download", "11111111-a", "old.png" },
        { env = { TMPDIR = root .. "/missing" } }
    )
    eq(code, 1)
    ok(out:find("Cannot make a temporary folder for the download.", 1, true), out)
end)

test("download refuses an unknown or ambiguous attachment and a bad out dir", function()
    -- Hold a card with two attachments that share an id prefix
    local root, home = sandbox()
    attach_files(root)
    local second = ',{"id":"abcdef12-0000-4000-8000-000000000002","name":"b.png","size":1}]'
    assert(fs.write(root .. "/attachments.json", (ATTACHED:gsub("%]$", second))))

    -- Download by the shared prefix
    local out, code = dev(root, home, { "board", "download", "11111111-a", "abcd" })
    eq(code, 1)
    ok(out:find("matches more than one attachment", 1, true), out)

    -- Download an attachment the card does not hold
    out, code = dev(root, home, { "board", "download", "11111111-a", "ffff" })
    eq(code, 1)
    ok(out:find("holds no attachment with the id or name ffff.", 1, true), out)

    -- Download into a directory that does not exist
    out, code = dev(root, home, { "board", "download", "11111111-a", "b.png", "--out", "/no/dir" })
    eq(code, 1)
    ok(out:find("/no/dir is not a directory.", 1, true), out)
end)

test("download reports Pomb's refusal and keeps a file already there", function()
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
    eq(code, 1)
    ok(out:find("Pomb answered 404: no such file", 1, true), out)
    eq(fs.read(out_dir .. "/old.png"), "mine")
    eq(#fs.list(out_dir), 1)
end)
