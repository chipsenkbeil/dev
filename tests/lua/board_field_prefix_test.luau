--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local os = require("@dev/os")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local ID_A = board_support.ID_A
local LEAD = board_support.LEAD
local READY_COLUMN = board_support.READY_COLUMN
local BACKLOG_COLUMN = board_support.BACKLOG_COLUMN
local PLANNED_TEXT = board_sandbox_support.PLANNED_TEXT
local SUBTASKS = board_sandbox_support.SUBTASKS
local requests = board_sandbox_support.requests
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev

local REPO = os.capture({ "pwd" }):gsub("\n$", "")

local CARD_FIELDS = assert(fs.read(REPO .. "/tests/lua/fixtures/card_fields.json")):gsub("\n$", "")

local INSTALLED_USER = table.concat({
    "[board.pomb]",
    'url = "https://pomb.example"',
    'field_prefix = "shared"',
    'token = "pass:secrets/worker/token/pomb"',
    "",
}, "\n")

local INSTALLED_FIELDS = support.FIELDS:gsub("runner%.", "shared.")

---Build the sentence that names `other` as the prefix a card's checks sit under.
local function mismatch(other)
    return `The card's checks sit under the prefix "{other}", but dev reads the prefix "shared", `
        .. "so set board.pomb.field_prefix to the one the other tool on the board uses."
end

---Seed a sandbox with the installed prefix and a card whose fields are `fields`.
local function installed(fields: string?, extra)
    local task = CARD_FIELDS
    if fields then
        local card = {
            id = ID_A,
            name = "First",
            column_id = READY_COLUMN,
            color_id = false,
            fields = fields,
        }
        for key, value in pairs(extra or {}) do
            card[key] = value
        end
        task = support.pomb_export_task(card)
    end
    return sandbox({
        export = '{"tasks":[' .. task .. "]}",
        user = INSTALLED_USER,
        fields = INSTALLED_FIELDS,
    })
end

test(
    "the shared fixture card gives the installed prefix's checks, allow, tests and files",
    function()
        -- Show the fixture card under the installed prefix
        local root, home = installed()
        local out, code = dev(root, home, { "board", "show", "11111111-a" })

        -- Check each of the four fields is read
        eq(code, 0, out)
        for _, lines in ipairs({
            { "checks:", "- dev --remote lint", "- dev --remote test", "" },
            { "allow:", "- test-edits", "" },
            { "tests:", "- tests/lua/one_test.luau", "- tests/lua/two_test.luau", "" },
            { "files:", "- luau/dev/one.luau", "- docs/two.md", "" },
        }) do
            ok(out:find(table.concat(lines, "\n"), 1, true), out)
        end
        ok(not out:find("prefix", 1, true), out)
    end
)

test("a checks write on the installed prefix sends shared.checks", function()
    -- Set a check row on the fixture card as the lead
    local root, home = installed()
    local out, code = dev(
        root,
        home,
        { "board", "checks", "11111111-a", "dev lint" },
        { agent = LEAD }
    )

    -- Check the patch used the shared key
    eq(code, 0, out)
    local calls = requests(root)
    ok(calls:find('body={"fields":{"shared.checks":[{"run":"dev lint"}]}}', 1, true), calls)
end)

test("a card with another prefix's checks key is refused with a sentence naming both", function()
    -- Seed a card whose checks sit under runner while dev reads shared
    local root, home = installed('{"runner.checks":[{"run":"dev lint"}]}')

    -- Check the card
    local out, code = dev(root, home, { "board", "check", "11111111-a", "--expect-fail" })

    -- Check the one sentence names both prefixes and is no empty-plan refusal
    eq(code, 1, out)
    ok(out:find(mismatch("runner"), 1, true), out)
    ok(not out:find("has no checks rows", 1, true), out)
end)

test("a Backlog card with another prefix's checks key cannot enter Ready, and says why", function()
    -- Seed a planned Backlog card whose checks sit under runner while dev reads shared
    local root, home = installed('{"runner.checks":[{"run":"dev lint"}]}', {
        column_id = BACKLOG_COLUMN,
        color_id = "yellow-id",
        description = PLANNED_TEXT,
        subtasks = SUBTASKS,
    })

    -- Take the card
    local out, code = dev(root, home, { "board", "take", "11111111-a" })

    -- Check the refusal names both prefixes in place of the checkless one
    eq(code, 1, out)
    ok(out:find(mismatch("runner"), 1, true), out)
    ok(not out:find("has no checks row", 1, true), out)
end)

test("a card with several other prefixes names the first in order", function()
    -- Seed a card whose checks sit under two other prefixes
    local root, home = installed('{"zeta.checks":[{"run":"a"}],"runner.checks":[{"run":"b"}]}')

    -- Check the card
    local out, code = dev(root, home, { "board", "check", "11111111-a", "--expect-fail" })

    -- Check the sentence names runner, which sorts before zeta
    eq(code, 1, out)
    ok(out:find(mismatch("runner"), 1, true), out)
end)

test("a card with no checks key under any prefix still reads as no checks rows", function()
    -- Seed a card with a files field only
    local root, home = installed('{"runner.files":"src/a.rs"}')

    -- Check the card
    local out, code = dev(root, home, { "board", "check", "11111111-a", "--expect-fail" })

    -- Check it is an empty plan with no mismatch message
    eq(code, 1, out)
    ok(out:find("has no checks rows", 1, true), out)
    ok(not out:find("prefix", 1, true), out)
end)
