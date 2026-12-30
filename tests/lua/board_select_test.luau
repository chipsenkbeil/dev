--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local luautypes = require("@dev/luautypes")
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

test("pick leaves the row whole for a touched native suite", function()
    -- Touch a native suite alone, then beside a module
    local all = with_binary_suites()
    local alone = select.pick(all, { "tests/native/os_test.luau" })
    local beside = select.pick(all, { LIB .. "text.luau", "tests/native/os_test.luau" })

    -- Expect the whole row in both cases
    eq(alone, nil)
    eq(beside, nil)
end)

test("a module and a suite pick both", function()
    local got = select.pick(sources(), { LIB .. "text.luau", "tests/lua/board_test.luau" })
    eq(got, { "tests/lua/board_test.luau", "tests/lua/text_test.luau" })
end)

test("pick counts a suite that requires testenv as driving the binary", function()
    -- Add a suite that requires the test environment and one that requires it through a helper
    local all = sources()
    all["tests/lua/env_test.luau"] = 'local env = require("@dev/testenv")'
    all["tests/lua/via_test.luau"] = 'local env = require("./env_test")'

    -- Pick both beside the require walk's suite for an embedded module, and report none as added
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/env_test.luau", "tests/lua/text_test.luau", "tests/lua/via_test.luau" })
    eq(added, {})
end)

test("pick leaves out a testenv suite for a change outside the embedded folder", function()
    -- Add a testenv suite and a module outside luau/dev with its own suite
    local all = sources()
    all["tests/lua/env_test.luau"] = 'local env = require("@dev/testenv")'
    all["lua/dev/text.lua"] = "return {}"
    all["tests/lua/dotted_test.luau"] = 'local text = require("dev.text")'

    -- Pick only the suite that requires the module
    eq(select.pick(all, { "lua/dev/text.lua" }), { "tests/lua/dotted_test.luau" })
end)

test("pick leaves out a native testenv suite for an embedded module", function()
    -- Add a testenv suite under tests/native
    local all = sources()
    all["tests/native/env_test.luau"] = 'local env = require("@dev/testenv")'

    -- Pick only the suite that requires the module
    eq(select.pick(all, { LIB .. "text.luau" }), { "tests/lua/text_test.luau" })
end)

test("a changed module picks a suite that reads its source by path and reports it", function()
    -- Add a suite that names the file, and one that names another
    local all = sources()
    all["tests/lua/reads_test.luau"] = 'local text = fs.read(dir .. "/text.luau")'
    all["tests/lua/other_test.luau"] = 'local text = fs.read(dir .. "/fs.luau")'

    -- Expect the suite that names the file picked beside the require walk's suite
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/reads_test.luau", "tests/lua/text_test.luau" })
    eq(added, { "tests/lua/reads_test.luau" })
end)

test("the file name match picks a bats suite that names a module outside luau/dev", function()
    -- Add a bats suite that names the Lua module file
    local all = {
        ["lua/dev/fs.lua"] = "return {}",
        ["tests/lua/fs_test.lua"] = 'local fs = require("dev.fs")',
        ["tests/dev/fs.bats"] = "cat lua/dev/fs.lua",
    }

    -- Expect it added, and the binary suites not involved
    local got, added = select.pick(all, { "lua/dev/fs.lua" })
    eq(got, { "tests/dev/fs.bats", "tests/lua/fs_test.lua" })
    eq(added, { "tests/dev/fs.bats" })
end)

test("a suite the binary walk picks is not reported as added by the file name match", function()
    -- Name the file in a binary suite
    local all = with_binary_suites()
    all["tests/dev/help.bats"] = "cat luau/dev/text.luau"

    -- Expect the bats suite picked and no suite reported
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, {
        "tests/dev/dev_test.sh",
        "tests/dev/help.bats",
        "tests/dev/test-pkg.sh",
        "tests/lua/helper_test.luau",
        "tests/lua/spawn_test.luau",
        "tests/lua/text_test.luau",
    })
    eq(added, {})
end)

test("the file name match takes the name whole and leaves out a longer name holding it", function()
    -- Name only longer names that hold the file name
    local all = sources()
    local longer = {
        "context.luau",
        "my-text.luau",
        "my_text.luau",
        "x.text.luau",
        "text.luaux",
        "text.luau_old",
    }
    for i, name in ipairs(longer) do
        all["tests/lua/longer" .. i .. "_test.luau"] = 'local p = "' .. name .. '"'
    end

    -- Expect none of them picked
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau" })
    eq(added, {})

    -- Name the file at the start of the text, after a quote, a slash, a space and a bracket
    all["tests/lua/start_test.luau"] = "text.luau is read"
    all["tests/lua/quote_test.luau"] = "'text.luau'"
    all["tests/lua/space_test.luau"] = "cat text.luau."
    all["tests/lua/bracket_test.luau"] = "{text.luau}"
    all["tests/lua/later_test.luau"] = "context.luau text.luau"
    got, added = select.pick(all, { LIB .. "text.luau" })
    eq(added, {
        "tests/lua/bracket_test.luau",
        "tests/lua/later_test.luau",
        "tests/lua/quote_test.luau",
        "tests/lua/space_test.luau",
        "tests/lua/start_test.luau",
    })
end)

test("pick adds a suite that quotes a folder holding the touched module", function()
    -- Quote each folder on the module's path in its own suite
    local all = sources()
    all["tests/lua/top_test.luau"] = 'local dirs = { "luau" }'
    all["tests/lua/mid_test.luau"] = 'local dirs = { "luau/dev" }'
    all["tests/lua/deep_test.luau"] = 'local dirs = { "luau/dev/board" }'
    all["tests/lua/twice_test.luau"] = 'local dirs = { "luau", "luau/dev/board" }; "init.luau"'

    -- Expect each added once beside the require walk's suite, for a module in the deepest folder
    local got, added = select.pick(all, { LIB .. "board/init.luau" })
    eq(got, {
        "tests/lua/board_test.luau",
        "tests/lua/cmd_test.luau",
        "tests/lua/deep_test.luau",
        "tests/lua/mid_test.luau",
        "tests/lua/top_test.luau",
        "tests/lua/twice_test.luau",
    })
    eq(added, {
        "tests/lua/deep_test.luau",
        "tests/lua/mid_test.luau",
        "tests/lua/top_test.luau",
        "tests/lua/twice_test.luau",
    })
end)

test("pick does not add a suite that quotes only the root or another folder", function()
    -- Quote the root, a sibling folder, a longer folder name, a deeper folder and a bare word
    local all = sources()
    all["tests/lua/root_test.luau"] = 'local dirs = { ".", "", "/", "./" }'
    all["tests/lua/tests_test.luau"] = 'local dirs = { "tests", "tests/lua", "lua" }'
    all["tests/lua/sibling_test.luau"] = 'local dirs = { "luau/dev/board", "luau/other" }'
    all["tests/lua/longer_test.luau"] = 'local dirs = { "luau/devs", "luaus", "luau/dev/boards" }'
    all["tests/lua/bare_test.luau"] = "local lang = luau and luau/dev/ and the luau folder"
    all["tests/lua/open_test.luau"] = 'local dirs = { "xluau/dev", "luau/dev/x" }'

    -- Expect only the require walk's suite for a module in luau/dev
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau" })
    eq(added, {})
end)

test("pick matches a folder in single quotes or with a trailing slash", function()
    -- Quote the folder in each string form the rule sees
    local all = sources()
    all["tests/lua/single_test.luau"] = "local d = 'luau'"
    all["tests/lua/trail_test.luau"] = 'local d = "luau/"'
    all["tests/lua/lead_test.luau"] = 'local d = "/luau"'
    all["tests/lua/both_test.luau"] = "local d = '/luau/dev/'"

    -- Name the forms the rule does not see
    all["tests/lua/concat_test.luau"] = 'local d = "lua" .. "u/dev"'
    all["tests/lua/long_test.luau"] = "local d = [[luau/dev]]"
    all["tests/lua/mixed_test.luau"] = "local d = \"luau'"
    all["tests/lua/list_test.luau"] = 'local d = "luau/dev text"'

    -- Expect the four quoted forms added, and none of the others
    local _, added = select.pick(all, { LIB .. "text.luau" })
    eq(added, {
        "tests/lua/both_test.luau",
        "tests/lua/lead_test.luau",
        "tests/lua/single_test.luau",
        "tests/lua/trail_test.luau",
    })
end)

test("the file name match skips tests/native and adds only suites", function()
    -- Name the file in a native suite, in a test helper and in a file that is no suite
    local all = sources()
    all["tests/native/reads_test.luau"] = '"text.luau"'
    all["tests/lua/helper.luau"] = '"text.luau"'
    all["notes/text.luau.md"] = "text.luau"

    -- Expect only the require walk's suite
    local got, added = select.pick(all, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau" })
    eq(added, {})
end)

test("the file name match leaves the map unsure for a module no suite requires", function()
    -- Name an orphan module and a command-loaded module in a suite
    local all = sources()
    all["tests/lua/reads_test.luau"] = '"orphan.luau" "fs.luau"'
    eq(select.pick(all, { LIB .. "orphan.luau" }), nil)
    all[".dev/bump.luau"] = 'local fs = require("@dev/fs")'
    eq(select.pick(all, { LIB .. "fs.luau" }), nil)
end)

test("the file name match adds a suite for each touched module", function()
    -- Name each module in its own suite
    local all = sources()
    all["tests/lua/reads_text_test.luau"] = '"text.luau"'
    all["tests/lua/reads_apt_test.luau"] = '"apt.luau"'

    -- Expect both suites reported
    local got, added = select.pick(all, { LIB .. "text.luau", LIB .. "drv/apt.luau" })
    eq(got, {
        "tests/lua/driver_test.luau",
        "tests/lua/reads_apt_test.luau",
        "tests/lua/reads_text_test.luau",
        "tests/lua/text_test.luau",
    })
    eq(added, { "tests/lua/reads_apt_test.luau", "tests/lua/reads_text_test.luau" })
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
    eq(select.pick(sources(), { LIB .. "text.luau", "notes/modules.md" }), nil)
end)

test("pick places a touched docs page on the binary suites and the suites that read it", function()
    -- Add a suite that walks the docs folder, one that names a page, and one that reads neither
    local all = with_binary_suites()
    all["tests/lua/walk_test.luau"] = 'local files = glob.walk(REPO .. "/docs")'
    all["tests/lua/names_test.luau"] = 'local text = fs.read(dir .. "/boards.md")'
    all["tests/lua/deep_test.luau"] = 'local files = glob.walk(REPO .. "/docs/commands/")'
    all["tests/lua/other_test.luau"] = 'local text = fs.read("notes/x.md")'

    -- Expect every binary suite, the folder walk and the file name match for a top-level page
    local got, added = select.pick(all, { "docs/boards.md" })
    eq(got, {
        "tests/dev/dev_test.sh",
        "tests/dev/help.bats",
        "tests/dev/test-pkg.sh",
        "tests/lua/helper_test.luau",
        "tests/lua/names_test.luau",
        "tests/lua/spawn_test.luau",
        "tests/lua/walk_test.luau",
    })
    eq(added, { "tests/lua/names_test.luau", "tests/lua/walk_test.luau" })

    -- Expect a page in a docs subfolder to add the suite that quotes that folder as well
    got, added = select.pick(all, { "docs/commands/run.md" })
    eq(got, {
        "tests/dev/dev_test.sh",
        "tests/dev/help.bats",
        "tests/dev/test-pkg.sh",
        "tests/lua/deep_test.luau",
        "tests/lua/helper_test.luau",
        "tests/lua/spawn_test.luau",
        "tests/lua/walk_test.luau",
    })
    eq(added, { "tests/lua/deep_test.luau", "tests/lua/walk_test.luau" })
end)

test("pick places a docs page beside a module and a suite", function()
    local got = select.pick(with_binary_suites(), { LIB .. "text.luau", "docs/boards.md" })
    eq(got, {
        "tests/dev/dev_test.sh",
        "tests/dev/help.bats",
        "tests/dev/test-pkg.sh",
        "tests/lua/helper_test.luau",
        "tests/lua/spawn_test.luau",
        "tests/lua/text_test.luau",
    })
end)

test("pick leaves the row whole when no suite drives the binary or reads a docs page", function()
    eq(select.pick(sources(), { "docs/boards.md" }), nil)
end)

test("pick leaves the row whole for a non lua file outside docs", function()
    local paths = { "README.md", "notes/boards.md", "docs/flags.txt", "Cargo.toml", "docs" }
    for _, path in ipairs(paths) do
        eq(select.pick(with_binary_suites(), { path }), nil)
        eq(select.pick(with_binary_suites(), { "docs/boards.md", path }), nil)
    end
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

test("a narrowed row names the manifest first in a project with native suites", function()
    -- Stand in for the source reader, with a suite under tests/native
    local all = sources()
    all["tests/native/probe_test.luau"] = "return {}"
    local original = select.sources
    select.sources = function()
        return all
    end
    local touched = function(): { string }
        return { "tests/lua/text_test.luau" }
    end

    -- Narrow the row alone, and as one of the card's rows
    local argv, count = select.narrow("/x", { "dev", "--remote", "test" }, touched)
    local rows = select.narrow_rows(
        "/x",
        { "dev --remote test" },
        { { "dev", "--remote", "test" } },
        touched,
        function() end
    )
    select.sources = original

    -- Expect the manifest word ahead of the suite and the count of suites only
    eq(argv, { "dev", "--remote", "test", "--", "Cargo.toml", "tests/lua/text_test.luau" })
    eq(count, 1)
    eq(rows[1], argv)
end)

test("a row reaching too many suites runs whole", function()
    -- Stand in for the source reader, with 200 suites that all require the touched module
    local all = sources()
    for i = 1, 200 do
        all[string.format("tests/lua/many_%03d_test.luau", i)] = 'local text = require("@dev/text")'
    end
    local original = select.sources
    select.sources = function()
        return all
    end
    local plain = { "dev", "--remote", "test" }
    local touched = function(): { string }
        return { LIB .. "text.luau" }
    end

    -- Narrow the row alone and as a card row, and keep the reach it reports
    local argv, count, _, reached = select.narrow("/x", plain, touched)
    local told, whole = {}, {}
    local rows = select.narrow_rows("/x", { "dev --remote test" }, { plain }, touched, function()
        told[#told + 1] = true
    end, function(row: number, suites: number)
        whole[#whole + 1] = { row, suites }
    end)
    select.sources = original

    -- Expect the row as written, no narrowing note and the reach in the whole note
    eq(argv, plain)
    eq(count, 0)
    ok(reached >= 200, reached)
    eq(rows[1], plain)
    eq(told, {})
    eq(whole, { { 1, reached } })
end)

test("a row reaching too many suites runs whole in the land recheck", function()
    -- Stand in for the source reader, with 200 suites that all require the touched module
    local all = sources()
    for i = 1, 200 do
        all[string.format("tests/lua/many_%03d_test.luau", i)] = 'local text = require("@dev/text")'
    end
    local original = select.sources
    select.sources = function()
        return all
    end
    local plain = { "dev", "--remote", "test" }

    -- Narrow the row by two sets that both reach every one of them
    local argv, count = select.narrow_common("/x", plain, function()
        return { LIB .. "text.luau" }
    end, function()
        return { LIB .. "text.luau" }
    end)
    select.sources = original

    -- Expect the row as written
    eq(argv, plain)
    eq(count, 0)
end)

test("a native suite that requires a changed module stays out of the narrowed row", function()
    -- Stand in for the source reader, with a native suite that requires the touched module
    local all = sources()
    all["tests/native/probe_test.luau"] = 'local text = require("@dev/text")'
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Touch the module beside the Luau suite that requires it
    local argv, count = select.narrow("/x", { "dev", "--remote", "test" }, function(): { string }
        return { LIB .. "text.luau" }
    end)
    select.sources = original

    -- Expect the manifest word and the Luau suite, and no native path
    eq(argv, { "dev", "--remote", "test", "--", "Cargo.toml", "tests/lua/text_test.luau" })
    eq(count, 1)
end)

test("a row that pick leaves whole stays whole in a project with native suites", function()
    -- Stand in for the source reader, with a suite under tests/native
    local all = sources()
    all["tests/native/probe_test.luau"] = "return {}"
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Touch a file the map cannot place
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow("/x", row, function(): { string }
        return { "src/main.rs" }
    end)
    select.sources = original

    -- Expect the row unchanged with no manifest word
    eq(argv, row)
    eq(count, 0)
end)

test("narrow and narrow_rows pass on the suites only the file name match added", function()
    -- Stand in for the source reader, with a suite that reads the module by path
    local all = sources()
    all["tests/lua/reads_test.luau"] = 'local text = fs.read(dir .. "/text.luau")'
    local original = select.sources
    select.sources = function()
        return all
    end
    local function touched()
        return { LIB .. "text.luau" }
    end

    -- Narrow the row alone, and as one of the card's rows
    local argv, count, added = select.narrow("/x", { "dev", "--remote", "test" }, touched)
    local told = {}
    select.narrow_rows(
        "/x",
        { "dev --remote test" },
        { { "dev", "--remote", "test" } },
        touched,
        function(row: number, total: number, names: { string })
            told[#told + 1] = { row, total, names }
        end
    )
    select.sources = original

    -- Expect both suites on the row and the added one reported both ways
    eq(
        argv,
        { "dev", "--remote", "test", "--", "tests/lua/reads_test.luau", "tests/lua/text_test.luau" }
    )
    eq(count, 2)
    eq(added, { "tests/lua/reads_test.luau" })
    eq(told, { { 1, 2, { "tests/lua/reads_test.luau" } } })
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

local function two_modules()
    local all = sources()
    all["tests/lua/shared_test.luau"] = 'require("@dev/fs")\nrequire("@dev/text")'
    return all
end

test("common keeps the suites that both sets reach", function()
    -- fs.luau reaches the board, cmd, ui and shared suites, text.luau the text and shared suites
    local got = select.common(two_modules(), { LIB .. "fs.luau" }, { LIB .. "text.luau" })
    eq(got, { "tests/lua/shared_test.luau" })
end)

test("common is empty when the sets share no suite", function()
    local got = select.common(sources(), { LIB .. "text.luau" }, { LIB .. "drv/apt.luau" })
    eq(got, {})
end)

test("common takes the suites of the other set when one set cannot be placed", function()
    -- A markdown file at the root is outside the map
    local got = select.common(sources(), { "README.md" }, { LIB .. "text.luau" })
    eq(got, { "tests/lua/text_test.luau" })
    got = select.common(sources(), { LIB .. "text.luau" }, { "README.md" })
    eq(got, { "tests/lua/text_test.luau" })
end)

test("common is unsure when neither set can be placed", function()
    eq(select.common(sources(), { "README.md" }, { "notes.txt" }), nil)
end)

test("common counts an empty set as reaching no suite", function()
    eq(select.common(sources(), {}, { LIB .. "text.luau" }), {})
    eq(select.common(sources(), {}, { "README.md" }), {})
end)

test("narrow_common names the common suites on a plain test row", function()
    -- Stand in for the source reader
    local all = two_modules()
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Narrow the row by two sets of files
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow_common("/x", row, function()
        return { LIB .. "fs.luau" }
    end, function()
        return { LIB .. "text.luau" }
    end)

    -- Narrow a lint row, which stays as it is
    local lint = { "dev", "--remote", "lint" }
    local lint_argv, lint_count = select.narrow_common("/x", lint, function()
        error("a lint row reads no file set")
    end, function()
        error("a lint row reads no file set")
    end)
    select.sources = original

    -- Expect the shared suite and the lint row unchanged
    eq(argv, { "dev", "--remote", "test", "--", "tests/lua/shared_test.luau" })
    eq(count, 1)
    eq(lint_argv, lint)
    eq(lint_count, 0)
end)

test("narrow_common skips a test row whose sets share no suite", function()
    -- Stand in for the source reader
    local all = sources()
    local original = select.sources
    select.sources = function()
        return all
    end

    -- Narrow the row by sets that share nothing
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow_common("/x", row, function()
        return { LIB .. "text.luau" }
    end, function()
        return { LIB .. "drv/apt.luau" }
    end)
    select.sources = original

    -- Expect no row to run and no suite
    eq(argv, nil)
    eq(count, 0)
end)

test("narrow_common leaves the row whole when a set cannot be read", function()
    -- Narrow the row with the second set unread
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow_common("/x", row, function()
        return { LIB .. "text.luau" }
    end, function()
        return nil
    end)
    eq(argv, row)
    eq(count, 0)
end)

test("narrow_common leaves the row whole when the project turns narrowing off", function()
    -- Turn narrowing off in a project config
    local config = table.concat({ "[board.check]", "narrow = false", "" }, "\n")
    local root = support.sandbox({ [".dev/config.toml"] = config }, {})

    -- Leave both sets unread and the row whole
    local row = { "dev", "--remote", "test" }
    local argv, count = select.narrow_common(root, row, function()
        error("narrowing is off")
    end, function()
        error("narrowing is off")
    end)
    eq(argv, row)
    eq(count, 0)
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
        function(row: number, count: number)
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

test("pick narrows a module change with the generated declarations in the tree", function()
    -- Lay out a board module, its suite and a declaration file that requires the module
    local root = support.sandbox({
        ["luau/dev/board/cli/write.luau"] = "return {}",
        ["tests/lua/write_test.luau"] = 'local write = require("@dev/board/cli/write")',
        [`{luautypes.FOLDER}/cmd/board.luau`] = 'local write = require("@dev/board/cli/write")',
    }, {})

    -- Read the sources, which leave the declaration file out
    local all = assert(select.sources(root))
    eq(all[`{luautypes.FOLDER}/cmd/board.luau`], nil)

    -- Narrow the change to the module's suite instead of leaving the row whole
    eq(select.pick(all, { "luau/dev/board/cli/write.luau" }), { "tests/lua/write_test.luau" })
end)

test("pick leaves the row whole when a real command file loads the module", function()
    -- Lay out a tree whose declaration file loads nothing and whose command file loads the module
    local root = support.sandbox({
        ["luau/dev/board/cli/write.luau"] = "return {}",
        ["tests/lua/write_test.luau"] = 'local write = require("@dev/board/cli/write")',
        [`{luautypes.FOLDER}/cmd/board.luau`] = "return {}",
        [".dev/bump.luau"] = 'local write = require("@dev/board/cli/write")',
    }, {})

    -- Keep the command file in the sources and leave the row whole
    local all = assert(select.sources(root))
    ok(all[".dev/bump.luau"])
    eq(select.pick(all, { "luau/dev/board/cli/write.luau" }), nil)
end)

test("sources leaves out the folder the dev alias names and keeps the rest", function()
    -- Point the dev alias at a folder and put files in it and beside it
    local root = support.sandbox({
        [".luaurc"] = '{ "aliases": { "dev": "./gen/types/" } }',
        ["gen/types/a.luau"] = "return 1",
        ["gen/types_extra/c.luau"] = "return 4",
        ["gen/other.luau"] = "return 2",
        [`{luautypes.FOLDER}/b.luau`] = "return 3",
    }, {})

    -- Drop only the named folder
    local got = assert(select.sources(root))
    eq(got["gen/types/a.luau"], nil)
    eq(got["gen/other.luau"], "return 2")
    eq(got["gen/types_extra/c.luau"], "return 4")
    eq(got[`{luautypes.FOLDER}/b.luau`], "return 3")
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
