--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local luautypes = require("@dev/luautypes")
local support = require("./support")

---The synced Rust lint template, which every repo that syncs it runs as `.dev/commands/lint.luau`.
local TEMPLATE = ".dev/sync-base/.dev/commands/lint.luau.base"

---The Rust set the template calls, which builds the context its project hook receives.
local MODULE = "luau/dev/lintset/rust.luau"

test("the Rust lint set builds the project hook context without skip", function()
    -- Expect the hook context literal to hold the fields of the type and no more
    local text = assert(fs.read(MODULE))
    local literal = assert(text:match("local hook_ctx: lintset%.LintProjectCtx =%s*(%b{})"))
    eq(literal:find("skip", 1, true), nil, literal)
end)

test("the lint template type-checks clean against the dev declarations of this tree", function()
    -- Skip on a machine without the analyzer
    if not os.which("luau-analyze") then
        testing.skip("the type check needs luau-analyze on PATH")
    end

    -- Put the template in a project that holds the dev declarations of this tree
    local root = support.tempdir()
    local luaurc = '{ "aliases": { "dev": "./.dev/types" }, "lint": { "*": false } }\n'
    assert(fs.write(root .. "/.luaurc", luaurc))
    assert(luautypes.write(root .. "/.dev/types"))
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    assert(fs.write(root .. "/.dev/commands/lint.luau", assert(fs.read(TEMPLATE))))

    -- Expect no finding from the strict type check
    local out, code = os.capture(
        { "luau-analyze", ".dev/commands/lint.luau" },
        { cwd = root, stderr = "stdout" }
    )
    eq({ out, code }, { "", 0 })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)
