--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local select = require("@dev/board/select")
local support = require("./support")

local LIB = "luau/dev/"

local function sources()
    return {
        [LIB .. "fs.luau"] = "return {}",
        [LIB .. "text.luau"] = "return {}",
        [LIB .. "board/init.luau"] = 'local fs = require("@dev/fs")',
        [LIB .. "cmd/board.luau"] = 'local board = require("@dev/board")',
        [LIB .. "driver.luau"] = 'return require("@dev/drv/" .. name)',
        [LIB .. "drv/apt.luau"] = "return {}",
        [LIB .. "orphan.luau"] = "return {}",
        ["tests/lua/support.luau"] = 'local fs = require("@dev/fs")',
        ["tests/lua/text_test.luau"] = 'local text = require("@dev/text")',
        ["tests/lua/board_test.luau"] = 'local board = require("@dev/board")',
        ["tests/lua/cmd_test.luau"] = 'local cmd = require("@dev/cmd/board")',
        ["tests/lua/driver_test.luau"] = 'local driver = require("@dev/driver")',
        ["tests/lua/ui_test.luau"] = 'local support = require("./support")',
    }
end

local function with_binary_suites()
    local all = sources()
    all["tests/dev/help.bats"] = "run dev help"
    all["tests/dev/dev_test.sh"] = '"$DEV" help'
    all["tests/dev/test-pkg.sh"] = '"$DEV" pkg'
    all["tests/lua/spawn_test.luau"] = 'local runtime = require("@dev/runtime")'
    all["tests/lua/helper_test.luau"] = 'local support = require("./drive")'
    all["tests/lua/drive.luau"] = 'local runtime = require("@dev/runtime")'
    all["tests/native/os_test.luau"] = 'local runtime = require("@dev/runtime")'
    return all
end

test("a changed module picks the Luau suites that require it", function()
    local got = select.pick(sources(), { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau" })
end)

test("a changed module picks the suites that require it through another module", function()
    local got = select.pick(sources(), { LIB .. "fs.luau" })
    eq(got, { "tests/lua/board_test.luau", "tests/lua/cmd_test.luau", "tests/lua/ui_test.luau" })
end)

test("a changed init module picks the suites that require its folder", function()
    local got = select.pick(sources(), { LIB .. "board/init.luau" })
    eq(got, { "tests/lua/board_test.luau", "tests/lua/cmd_test.luau" })
end)

test("a changed module picks a suite that loads it through a relative helper", function()
    local all = sources()
    all["tests/lua/only_test.luau"] = 'local helper = require("./helper/init")'
    all["tests/lua/helper/init.luau"] = 'local text = require("@dev/text")'
    local got = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/only_test.luau", "tests/lua/text_test.luau" })
end)

test("a changed module picks a suite that loads it through a parent folder helper", function()
    local all = sources()
    all["tests/lua/deep/deep_test.luau"] = 'local shared = require("../shared")'
    all["tests/lua/shared.luau"] = 'local text = require("@dev/text")'
    local got = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/deep/deep_test.luau", "tests/lua/text_test.luau" })
end)

test("a changed module picks the suites of a module that requires it by a relative path", function()
    local all = sources()
    all[LIB .. "wrap.luau"] = 'local text = require("./text")'
    all["tests/lua/wrap_test.luau"] = 'local wrap = require("@dev/wrap")'
    local got = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau", "tests/lua/wrap_test.luau" })
end)

test("a changed module picks the suites of an init module that requires it relatively", function()
    local all = sources()
    all[LIB .. "wrapdir/init.luau"] = 'local text = require("./text")'
    all["tests/lua/wrapdir_test.luau"] = 'local wrapdir = require("@dev/wrapdir")'
    local got = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau", "tests/lua/wrapdir_test.luau" })
end)

test("a relative require in an init module names the sibling of its folder", function()
    eq(select.relative("a/b/init.luau", "./y"), { "a/y.luau", "a/y/init.luau" })
    eq(select.relative("init.luau", "./y"), { "y.luau", "y/init.luau" })
    eq(select.relative("a/b/x.luau", "./y"), { "a/b/y.luau", "a/b/y/init.luau" })
end)

test("a changed module picks the suites that load it through a concatenated require", function()
    local got = select.pick(sources(), { LIB .. "drv/apt.luau" })
    eq(got, { "tests/lua/driver_test.luau" })
end)

test("a changed Lua module picks the suites that require its dotted name", function()
    local all = {
        ["lua/dev/fs.lua"] = "return {}",
        ["lua/dev/board/init.lua"] = 'local fs = require("dev.fs")',
        ["tests/lua/board_test.lua"] = 'local board = require("dev.board")',
    }
    eq(select.pick(all, { "lua/dev/fs.lua" }), { "tests/lua/board_test.lua" })
end)

test("a changed module picks only the suites that load it", function()
    -- Add fifty suites that never load the module
    local all = sources()
    for i = 1, 50 do
        all["tests/lua/cli" .. i .. "_test.luau"] = 'local support = require("./other")'
    end

    -- Pick the suites for the module
    local got = select.pick(all, { LIB .. "text.luau" })

    -- Leave the added suites out
    ok(#got < 40)
    eq(got, { "tests/lua/text_test.luau" })
end)

test("a changed suite alone picks only itself", function()
    local got = select.pick(sources(), { "tests/lua/text_test.luau" })
    eq(got, { "tests/lua/text_test.luau" })
end)

test("a module and a suite pick both", function()
    local got = select.pick(sources(), { LIB .. "text.luau", "tests/lua/board_test.luau" })
    eq(got, { "tests/lua/board_test.luau", "tests/lua/text_test.luau" })
end)

test("a changed module leaves out a suite that only fakes dev or reads its source", function()
    -- Add a suite that fakes dev and one that reads a source
    local all = sources()
    all["tests/lua/env_test.luau"] = 'local env = require("@dev/testenv")'
    all["tests/lua/reads_test.luau"] = 'local text = fs.read(dir .. "/text.luau")'

    -- Pick the suites for the module
    local got = select.pick(all, { LIB .. "text.luau" })

    -- Leave both added suites out
    eq(got, { "tests/lua/text_test.luau" })
end)

test("a changed luau/dev module also picks the bats, shell and Luau suites that run dev", function()
    local got = select.pick(with_binary_suites(), { LIB .. "text.luau" })
    eq(got, {
        "tests/dev/dev_test.sh",
        "tests/dev/help.bats",
        "tests/dev/test-pkg.sh",
        "tests/lua/helper_test.luau",
        "tests/lua/spawn_test.luau",
        "tests/lua/text_test.luau",
    })
end)

test("a change outside luau/dev picks no suite that only runs dev", function()
    local all = with_binary_suites()
    all["lua/dev/fs.lua"] = "return {}"
    all["tests/lua/fs_test.lua"] = 'local fs = require("dev.fs")'
    eq(select.pick(all, { "lua/dev/fs.lua" }), { "tests/lua/fs_test.lua" })
end)

test("a file that is not a Luau module leaves the map unsure", function()
    eq(select.pick(sources(), { LIB .. "text.luau", "docs/dev/modules.md" }), nil)
end)

test("a change that touches a non-Luau file runs the whole suite", function()
    local paths = { "src/main.rs", "Cargo.toml", ".dev/command.luau", ".dev/__helper.sh" }
    for _, path in ipairs(paths) do
        eq(select.pick(sources(), { LIB .. "text.luau", path }), nil)
        eq(select.pick(sources(), { path }), nil)
    end
end)

test("a module a command loads leaves the map unsure, directly or through another", function()
    -- Doubt the map when a command loads the module directly
    local all = sources()
    all[".dev/bump.luau"] = 'local fs = require("@dev/fs")'
    eq(select.pick(all, { LIB .. "fs.luau" }), nil)

    -- Doubt it when a command loads the module through another
    all[".dev/bump.luau"] = 'local board = require("@dev/board")'
    eq(select.pick(all, { LIB .. "fs.luau" }), nil)
    eq(select.pick(all, { LIB .. "board/init.luau" }), nil)
end)

test("a module a command does not reach still picks its suites", function()
    local all = sources()
    all[".dev/bump.luau"] = 'local fs = require("@dev/fs")'
    eq(select.pick(all, { LIB .. "text.luau" }), { "tests/lua/text_test.luau" })
end)

test("a test helper leaves the map unsure", function()
    eq(select.pick(sources(), { "tests/lua/support.luau" }), nil)
end)

test("a module no Luau suite reaches leaves the map unsure", function()
    eq(select.pick(sources(), { LIB .. "orphan.luau" }), nil)
end)

test("one module no suite reaches leaves the map unsure beside a covered one", function()
    eq(select.pick(sources(), { LIB .. "text.luau", LIB .. "orphan.luau" }), nil)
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
        return { "tests/lua/text_test.luau" }
    end)
    select.sources = original

    -- Name the picked suite on the row
    eq(argv, { "dev", "--remote", "test", "--", "tests/lua/text_test.luau" })
    eq(count, 1)
end)

test("a row that names suites or runs another command is left whole", function()
    -- Watch whether the change is ever read
    local called = false
    local function touched()
        called = true
        return { "tests/lua/text_test.luau" }
    end

    -- Narrow each row and keep it whole
    for _, row in ipairs({
        { "dev", "--remote", "test", "--", "tests/lua/a_test.luau" },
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
        return { "tests/lua/text_test.luau" }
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
            return { "tests/lua/text_test.luau" }
        end,
        function(row, count)
            told[#told + 1] = { row, count }
        end
    )
    select.sources = original

    -- Narrow only the plain test row and report it
    eq(got[1], lint)
    eq(got[2], { "dev", "--remote", "test", "--", "tests/lua/text_test.luau" })
    eq(got[3], negated)
    eq(told, { { 2, 1 } })
end)

test("sources reads the Lua and Luau files and suites under a root", function()
    -- Lay out a Lua file, a Luau file, two suites and a stray script
    local root = support.sandbox({
        ["a/lua/m.lua"] = "return 1",
        ["a/luau/dev/n.luau"] = "return 2",
        ["tests/x_test.sh"] = "echo",
        ["tests/y.bats"] = "echo",
        ["other/z.sh"] = "echo",
    }, {})

    -- Read the sources under the root
    local got = select.sources(root)

    -- Keep the Lua files and the suites and drop the script
    eq(got["a/lua/m.lua"], "return 1")
    eq(got["a/luau/dev/n.luau"], "return 2")
    ok(got["tests/x_test.sh"])
    ok(got["tests/y.bats"])
    eq(got["other/z.sh"], nil)
end)
