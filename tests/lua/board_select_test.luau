--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local select = require("@dev/board/select")
local support = require("./support")

local LIB = "lua/dev/"

local function sources()
    return {
        [LIB .. "fs.lua"] = "return {}",
        [LIB .. "text.lua"] = "return {}",
        [LIB .. "board.lua"] = 'local fs = require("dev.fs")',
        [LIB .. "cmd/board.lua"] = 'local board = require("dev.board")',
        [LIB .. "driver.lua"] = 'return require("dev.drv." .. name)',
        [LIB .. "drv/apt.lua"] = "return {}",
        [LIB .. "orphan.lua"] = "return {}",
        ["tests/lua/support.lua"] = 'local fs = require("dev.fs")',
        ["tests/lua/text_test.lua"] = 'local text = require("dev.text")',
        ["tests/lua/board_test.lua"] = 'local board = require("dev.board")',
        ["tests/lua/cmd_test.lua"] = 'local cmd = require("dev.cmd.board")',
        ["tests/lua/driver_test.lua"] = 'local driver = require("dev.driver")',
        ["tests/lua/ui_test.lua"] = 'local support = require("support")',
        ["tests/dev/help.bats"] = "run dev help",
        ["tests/dev/other.bats"] = "run dev other",
    }
end

test("a changed module picks the Lua suites that require it", function()
    local got = select.pick(sources(), { LIB .. "text.lua" })
    eq(got, { "tests/lua/text_test.lua" })
end)

test("a changed module picks the suites that require it through another module", function()
    local got = select.pick(sources(), { LIB .. "fs.lua" })
    eq(got, { "tests/lua/board_test.lua", "tests/lua/cmd_test.lua", "tests/lua/ui_test.lua" })
end)

test("a changed module picks the suites that load it through a concatenated require", function()
    local got = select.pick(sources(), { LIB .. "drv/apt.lua" })
    eq(got, { "tests/lua/driver_test.lua" })
end)

test("a changed module picks only the suites that load it", function()
    -- Add fifty suites that never load the module
    local all = sources()
    for i = 1, 50 do
        all["tests/dev/cli" .. i .. ".bats"] = "run dev help"
        all["tests/lua/cli" .. i .. "_test.lua"] = 'local support = require("support")'
    end

    -- Pick the suites for the module
    local got = select.pick(all, { LIB .. "text.lua" })

    -- Leave the added suites out
    ok(#got < 40)
    eq(got, { "tests/lua/text_test.lua" })
end)

test("a changed suite alone picks only itself", function()
    local got = select.pick(sources(), { "tests/lua/text_test.lua" })
    eq(got, { "tests/lua/text_test.lua" })
end)

test("a module and a suite pick both", function()
    local got = select.pick(sources(), { LIB .. "text.lua", "tests/lua/board_test.lua" })
    eq(got, { "tests/lua/board_test.lua", "tests/lua/text_test.lua" })
end)

test("a changed module leaves out a suite that only runs dev or reads its source", function()
    -- Add a suite that runs dev and one that reads a source
    local all = sources()
    all["tests/lua/env_test.lua"] = 'local env = require("dev.testenv")'
    all["tests/lua/reads_test.lua"] = 'local text = fs.read(dir .. "/text.lua")'

    -- Pick the suites for the module
    local got = select.pick(all, { LIB .. "text.lua" })

    -- Leave both added suites out
    eq(got, { "tests/lua/text_test.lua" })
end)

test("a file that is not a Lua module leaves the map unsure", function()
    eq(select.pick(sources(), { LIB .. "text.lua", "docs/dev/modules.md" }), nil)
end)

test("a change that touches a non-Lua file runs the whole suite", function()
    local paths = { "src/main.rs", "Cargo.toml", ".dev/command.lua", ".dev/__helper.sh" }
    for _, path in ipairs(paths) do
        eq(select.pick(sources(), { LIB .. "text.lua", path }), nil)
        eq(select.pick(sources(), { path }), nil)
    end
end)

test("a module a command loads leaves the map unsure, directly or through another", function()
    -- Doubt the map when a command loads the module directly
    local all = sources()
    all[".dev/bump.lua"] = 'local fs = require("dev.fs")'
    eq(select.pick(all, { LIB .. "fs.lua" }), nil)

    -- Doubt it when a command loads the module through another
    all[".dev/bump.lua"] = 'local board = require("dev.board")'
    eq(select.pick(all, { LIB .. "fs.lua" }), nil)
    eq(select.pick(all, { LIB .. "board.lua" }), nil)
end)

test("a module a command does not reach still picks its suites", function()
    local all = sources()
    all[".dev/bump.lua"] = 'local fs = require("dev.fs")'
    eq(select.pick(all, { LIB .. "text.lua" }), { "tests/lua/text_test.lua" })
end)

test("a test helper leaves the map unsure", function()
    eq(select.pick(sources(), { "tests/lua/support.lua" }), nil)
end)

test("a module no Lua suite reaches leaves the map unsure", function()
    eq(select.pick(sources(), { LIB .. "orphan.lua" }), nil)
end)

test("one module no suite reaches leaves the map unsure beside a covered one", function()
    eq(select.pick(sources(), { LIB .. "text.lua", LIB .. "orphan.lua" }), nil)
end)

test("an empty change leaves the map unsure", function()
    eq(select.pick(sources(), {}), nil)
end)

test("a plain remote test row is narrowed to the picked suites", function()
    -- Stand in for the source reader
    local all = sources()
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Narrow the plain row
    local argv, count = select.narrow("/x", { "dev", "--remote", "test" }, function()
        return { "tests/lua/text_test.lua" }
    end)
    select.sources = original

    -- Name the picked suite on the row
    eq(argv, { "dev", "--remote", "test", "--", "tests/lua/text_test.lua" })
    eq(count, 1)
end)

test("a row that names suites or runs another command is left whole", function()
    -- Watch whether the change is ever read
    local called = false
    local function touched()
        called = true
        return { "tests/lua/text_test.lua" }
    end

    -- Narrow each row and keep it whole
    for _, row in ipairs({
        { "dev", "--remote", "test", "--", "tests/lua/a_test.lua" },
        { "dev", "--remote", "lint" },
        { "dev", "test" },
    }) do
        local argv, count = select.narrow("/x", row, touched)
        eq(argv, row)
        eq(count, 0)
    end

    -- Leave the change unread
    eq(called, false)
end)

test("a plain row stays whole when the change cannot be read or placed", function()
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow("/x", row, function()
        return nil
    end)
    eq(argv, row)
    eq(count, 0)
end)

test("a plain row stays whole when the project turns narrowing off", function()
    -- Turn narrowing off in a project config
    local config = table.concat({ "[board.check]", "narrow = false", "" }, "\n")
    local root = support.sandbox({ [".dev/config.toml"] = config }, {})
    eq(select.enabled(root), false)

    -- Leave the change unread and the row whole
    local called = false
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow(root, row, function()
        called = true
        return { "tests/lua/text_test.lua" }
    end)
    eq(argv, row)
    eq(count, 0)
    eq(called, false)
end)

test("narrowing is on when the setting is unset", function()
    local root = support.sandbox({ [".dev/config.toml"] = "" }, {})
    eq(select.enabled(root), true)
end)

test("narrow_rows narrows each plain test row and reports it", function()
    -- Stand in for the source reader
    local all = sources()
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Narrow a lint row, a plain test row and a negated test row
    local lint = { "dev", "--remote", "lint" }
    local plain = { "dev", "--remote", "test" }
    local negated = { "dev", "--remote", "test" }
    local told = {}
    local got = select.narrow_rows(
        "/x",
        { "dev --remote lint", "dev --remote test", "! dev --remote test" },
        { lint, plain, negated },
        function()
            return { "tests/lua/text_test.lua" }
        end,
        function(row, count)
            told[#told + 1] = { row, count }
        end
    )
    select.sources = original

    -- Narrow only the plain test row and report it
    eq(got[1], lint)
    eq(got[2], { "dev", "--remote", "test", "--", "tests/lua/text_test.lua" })
    eq(got[3], negated)
    eq(told, { { 2, 1 } })
end)

test("sources reads the Lua files and suites under a root", function()
    -- Lay out a Lua file, two suites and a stray script
    local root = support.sandbox({
        ["a/lua/m.lua"] = "return 1",
        ["tests/x_test.sh"] = "echo",
        ["tests/y.bats"] = "echo",
        ["other/z.sh"] = "echo",
    }, {})

    -- Read the sources under the root
    local got = select.sources(root)

    -- Keep the Lua file and the suites and drop the script
    eq(got["a/lua/m.lua"], "return 1")
    ok(got["tests/x_test.sh"])
    ok(got["tests/y.bats"])
    eq(got["other/z.sh"], nil)
end)
