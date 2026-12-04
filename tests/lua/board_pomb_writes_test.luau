--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local pomb = require("@dev/board/pomb")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local READY_COLUMN = board_support.READY_COLUMN
local with_taste = board_support.with_taste
local export_with_first_card = board_sandbox_support.export_with_first_card
local PLANNED_EXPORT = board_sandbox_support.PLANNED_EXPORT
local WORKING_EXPORT = board_sandbox_support.WORKING_EXPORT
local requests = board_sandbox_support.requests
local block_with = board_sandbox_support.block_with
local sandbox = board_sandbox_support.sandbox
local override = board_sandbox_support.override
local dev = board_sandbox_support.dev

---Pick the first request of a log that starts with `start`, with the header lines below it.
local function block(log, start)
    local found
    for line in log:gmatch("[^\n]+") do
        if line:sub(1, #start) == start then
            found = { line }
        elseif found and line:sub(1, 2) == "  " then
            found[#found + 1] = line
        elseif found then
            break
        end
    end
    return found and table.concat(found, "\n")
end

testing.test("pomb responsible sends the session object and null to clear", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Set the responsible session
    local out, code = dev(root, home, { "board", "responsible", "11111111-a", "dotfiles/lead" })
    testing.eq(code, 0, out)
    testing.eq(out, "set 11111111 responsible dotfiles/lead\n")
    testing.ok(
        requests(root):find(
            'body={"responsible":{"kind":"session","name":"dotfiles/lead"}}',
            1,
            true
        ),
        requests(root)
    )

    -- Clear the responsible session
    out, code = dev(root, home, { "board", "responsible", "11111111-a", "--clear" })
    testing.eq(code, 0, out)
    testing.ok(requests(root):find('body={"responsible":null}', 1, true), requests(root))
end)

testing.test("label sends the fence of a claim this machine holds", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Label the card
    local _, code = dev(root, home, { "board", "label", "11111111-a", "+x" })
    testing.eq(code, 0)

    -- Check the patch carried the claim's fence
    local patched = block(requests(root), "PATCH /")
    testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("pomb time posts the minutes, role and note to the time route", function()
    -- Set up an empty board
    local root, home = sandbox()

    -- Log time as the implementer
    local out, code = dev(
        root,
        home,
        { "board", "time", "11111111-a", "25", "--as", "implementer", "--note", "built it" }
    )
    testing.eq(out, "logged 25 minutes as implementer on 11111111\n")
    testing.eq(code, 0)

    -- Check the post to the time route
    local calls = requests(root)
    local posted = block_with(calls, "/api/tasks/" .. ID_A .. "/time")
    testing.ok(posted, calls)
    testing.ok(posted:find('"minutes":25', 1, true), calls)
    testing.ok(posted:find('"role":"implementer"', 1, true), calls)
    testing.ok(posted:find('"note":"built it"', 1, true), calls)
end)

testing.test("pomb escalate posts the tier and reason with the fence", function()
    -- Claim a blocked card that needs a planner
    local export = export_with_first_card({
        labels = { "needs:planner" },
        column_id = support.column_id(support.Column.BLOCKED),
    })
    local root, home = sandbox({ export = export })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Escalate the card
    local out, code = dev(root, home, { "board", "escalate", "11111111-a", "pick", "one" })
    testing.eq(out, "escalated 11111111 to needs:lead\n")
    testing.eq(code, 0)

    -- Check the escalate post carried the tier, reason and fence
    local calls = requests(root)
    local posted = block_with(calls, "/api/tasks/" .. ID_A .. "/escalate")
    testing.ok(posted and posted:find("If-Owner-Fence: 7", 1, true), calls)
    testing.ok(posted:find('"tier":"lead"', 1, true), calls)
    testing.ok(posted:find('"reason":"pick one"', 1, true), calls)
    testing.ok(not calls:find("PATCH /", 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("checks patches the task's checks field whole, with the claim's fence", function()
    -- Claim the card
    local root, home = sandbox({ export = PLANNED_EXPORT })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Set two check rows as the lead
    local out, code = dev(
        root,
        home,
        { "board", "checks", "11111111-a", "dev lint", "dev test" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)
    testing.eq(out, "set checks 11111111, 2 rows\n")

    -- Check the patch sent the whole field with the claim's fence
    local calls = requests(root)
    testing.ok(
        calls:find(
            'body={"fields":{"runner.checks":[{"run":"dev lint"},{"run":"dev test"}]}}',
            1,
            true
        ),
        calls
    )
    local patched = block(calls, "PATCH /")
    testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test("with no field_prefix the checks field key is dev.checks", function()
    -- Claim a card on a board with no field prefix
    local root, home = sandbox({
        export = PLANNED_EXPORT,
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'token = "pass:secrets/worker/token/pomb"',
            "",
        }, "\n"),
        fields = '[{"id":"f1","key":"dev.checks","label":"Checks","kind":"table",'
            .. '"options":[],"columns":[],"required":true}]',
    })
    dev(root, home, { "board", "take", "11111111-a" })

    -- Set a check row as the lead
    local out, code = dev(
        root,
        home,
        { "board", "checks", "11111111-a", "dev lint" },
        { agent = LEAD }
    )
    testing.eq(code, 0, out)

    -- Check the patch used the dev.checks key
    local calls = requests(root)
    testing.ok(calls:find('body={"fields":{"dev.checks":[{"run":"dev lint"}]}}', 1, true), calls)

    -- Release the claim
    dev(root, home, { "board", "release", "11111111-a" })
end)

testing.test(
    "checks on a Pomb board without the checks field is refused before any write",
    function()
        -- Set up a board with no checks field
        local root, home = sandbox({ fields = "[]" })

        -- Set a check row
        local out, code = dev(root, home, { "board", "checks", "11111111-a", "dev lint" })

        -- Check the refusal sent no write
        testing.eq(code, 1)
        testing.ok(out:find("no checks field", 1, true), out)
        testing.eq(requests(root):find("PATCH /", 1, true), nil)
    end
)

testing.test(
    "allow, tests and files patch the task's fields whole, with the claim's fence",
    function()
        -- Claim the card
        local root, home = sandbox({ export = PLANNED_EXPORT })
        dev(root, home, { "board", "take", "11111111-a" })

        -- Set the allow list, the tests and the files as the lead
        local out, code = dev(
            root,
            home,
            { "board", "allow", "11111111-a", "test-edits", "ci-edits" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)
        testing.eq(out, "set allow 11111111, test-edits ci-edits\n")
        out, code = dev(
            root,
            home,
            { "board", "tests", "11111111-a", "one", "tests::two" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)
        out, code = dev(
            root,
            home,
            { "board", "files", "11111111-a", "src/a.rs", "src/b.rs" },
            { agent = LEAD }
        )
        testing.eq(code, 0, out)

        -- Clear the allow list
        out, code = dev(root, home, { "board", "allow", "11111111-a", "none" }, { agent = LEAD })
        testing.eq(code, 0, out)
        testing.eq(out, "cleared allow 11111111\n")

        -- Check each patch sent the whole field
        local calls = requests(root)
        for _, body in ipairs({
            'body={"fields":{"runner.allow":["test-edits","ci-edits"]}}',
            'body={"fields":{"runner.tests":"one\\ntests::two"}}',
            'body={"fields":{"runner.files":"src/a.rs\\nsrc/b.rs"}}',
            'body={"fields":{"runner.allow":null}}',
        }) do
            testing.ok(calls:find(body, 1, true), calls)
        end

        -- Check the patches carried the claim's fence
        local patched = block(calls, "PATCH /")
        testing.ok(patched and patched:find("If-Owner-Fence: 7", 1, true), patched)

        -- Release the claim
        dev(root, home, { "board", "release", "11111111-a" })
    end
)

testing.test(
    "allow, tests and files on a Pomb board without the field are refused before any write",
    function()
        -- Set up a board with none of the fields
        local root, home = sandbox({ fields = "[]" })

        -- Set each field and check the refusal names it
        for _, case in ipairs({
            { "allow", "test-edits", "runner.allow" },
            { "tests", "one", "runner.tests" },
            { "files", "src/a.rs", "runner.files" },
        }) do
            local out, code = dev(root, home, { "board", case[1], "11111111-a", case[2] })
            testing.eq(code, 1)
            testing.ok(out:find("no " .. case[3] .. " field", 1, true), out)
        end

        -- Check no write was sent
        testing.eq(requests(root):find("PATCH /", 1, true), nil)
    end
)

testing.test("show prints the allow, tests and files fields a Pomb card holds", function()
    -- Seed a card with the three fields set
    local root, home = sandbox({
        export = '{"tasks":[' .. support.pomb_export_task({
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = false,
            fields = '{"runner.allow":["ci-edits"],'
                .. '"runner.tests":"one\\ntwo","runner.files":"src/a.rs"}',
        }) .. "]}",
    })

    -- Show the card
    local out, code = dev(root, home, { "board", "show", "11111111-a" })

    -- Check each field is printed as a list
    testing.eq(code, 0, out)
    testing.ok(
        out:find(
            table.concat({
                "allow:",
                "- ci-edits",
                "",
                "tests:",
                "- one",
                "- two",
                "",
                "files:",
                "- src/a.rs",
                "",
            }, "\n"),
            1,
            true
        ),
        out
    )
end)

testing.test("note posts a comment of kind agent and move goes to the top of the column", function()
    -- Seed a working card
    local root, home = sandbox({ export = WORKING_EXPORT })

    -- Post a note and check its kind
    local out = dev(root, home, { "board", "note", "11111111-a", "landed", "it" })
    testing.eq(out, "noted 11111111\n")
    local calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
    testing.ok(calls:find('"kind":"agent"', 1, true), calls)
    testing.ok(not calls:find('"author"', 1, true), calls)

    -- Post a decision as the reviewer and check its author
    out = dev(
        root,
        home,
        { "board", "note", "11111111-a", "--kind", "decision", "--as", "reviewer", "ok" }
    )
    testing.eq(out, "noted 11111111\n")
    calls = requests(root)
    testing.ok(calls:find('"kind":"decision"', 1, true), calls)
    testing.ok(calls:find('"author":"reviewer"', 1, true), calls)

    -- Move the card to Review and check it went to the top
    out = dev(root, home, { "board", "move", "11111111-a", support.Column.REVIEW })
    testing.eq(out, "moved 11111111 to Review\n")
    calls = requests(root)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/move", 1, true), calls)
    testing.ok(calls:find('"column_id":"col-review"', 1, true), calls)
    testing.ok(calls:find('"position":0', 1, true), calls)
end)

testing.test("ask posts a structured question", function()
    -- Seed a planned card
    local root, home = sandbox({ export = PLANNED_EXPORT })

    -- Ask a question with two choices and a recommendation
    local out, code = dev(
        root,
        home,
        with_taste({
            "board",
            "ask",
            "11111111-a",
            "--question",
            "Which way?",
            "--choice",
            "Ready=Ship it",
            "--choice",
            "Icebox=Park it",
            "--recommend",
            "2",
            "--why",
            "Only he can choose",
        })
    )
    testing.eq(out, "asked 11111111\n")
    testing.eq(code, 0)

    -- Check the comment post carried the question, the choices and the recommendation
    local calls = requests(root)
    testing.ok(calls:find("POST /", 1, true), calls)
    testing.ok(calls:find("/api/tasks/" .. ID_A .. "/comments", 1, true), calls)
    testing.ok(calls:find('"kind":"question"', 1, true), calls)
    testing.ok(calls:find('"text":"Which way?"', 1, true), calls)
    testing.ok(calls:find('"label":"Ship it"', 1, true), calls)
    testing.ok(calls:find('"column_id":"col-ready"', 1, true), calls)
    testing.ok(calls:find('"column_id":"col-icebox"', 1, true), calls)
    testing.ok(calls:find('"recommended":2', 1, true), calls)
    testing.ok(calls:find('"why":"Only he can choose"', 1, true), calls)
end)

testing.test("time --day reads the board's log pages and counts only the UTC day", function()
    -- Answer two log pages with entries of the day, of its neighbours, and odd ones
    local root, home = sandbox()
    local reviewer = pomb.STANDARD_ROLE_KEYS[3]
    local lead = pomb.STANDARD_ROLE_KEYS[6]
    local base = "/api/timer/log?board_id=board-1&from=2026-11-23&to=2026-11-25&limit=200&offset="
    override(root, {
        {
            method = "GET",
            path = base .. "0",
            body = '{"has_more":true,"total":8,"entries":['
                .. '{"started_at":"2026-11-23T23:59:59Z","minutes":1,"role":"'
                .. reviewer
                .. '"},'
                .. '{"started_at":"2026-11-24T00:00:00Z","minutes":1,"role":"'
                .. reviewer
                .. '"},'
                .. '{"started_at":"2026-11-24T23:30:00-05:00","minutes":2,"role":"'
                .. lead
                .. '"},'
                .. '{"started_at":"2026-11-23T20:00:00-05:00","minutes":3,"role":"'
                .. lead
                .. '"}]}',
        },
        {
            method = "GET",
            path = base .. "200",
            body = '{"has_more":false,"total":8,"entries":['
                .. '{"started_at":"2026-11-24T23:59:59Z","minutes":12,"role":null},'
                .. '{"minutes":5,"role":"'
                .. reviewer
                .. '"},'
                .. '{"started_at":"2026-11-24T10:00:00.123+00:00","minutes":4,"role":7},'
                .. '{"started_at":"2026-11-25T00:00:00Z","minutes":3,"role":"'
                .. lead
                .. '"}]}',
        },
    })

    -- Count the day, which an offset entry joins and leaves by its UTC date
    local out, code = dev(root, home, { "board", "time", "--day", "2026-11-24" })
    testing.eq(code, 0, out)
    testing.eq(
        out,
        table.concat({
            "2026-11-24: 4 entries",
            "by length:",
            "  1 minute or less: 1",
            "  2 to 9 minutes: 2",
            "  10 minutes or more: 1",
            "by role:",
            "  none: 2",
            "  " .. lead .. ": 1",
            "  " .. reviewer .. ": 1",
            "",
        }, "\n")
    )
end)

testing.test("time --day exits 1 with Pomb's refusal when a log page fails", function()
    -- Fail the first log page
    local root, home = sandbox()
    override(root, {
        {
            method = "GET",
            path = "/api/timer/log?*",
            status = 500,
            body = '{"message":"log is down"}',
        },
    })

    -- Run the count and read the refusal
    local out, code = dev(root, home, { "board", "time", "--day", "2026-11-24" })
    testing.eq(code, 1, out)
    testing.ok(out:find("log is down", 1, true), out)
end)
