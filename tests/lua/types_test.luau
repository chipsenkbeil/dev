--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local project = require("@dev/project")
local support = require("./support")
local types = require("@dev/cmd/types")

local function tree(files)
    local root = support.tempdir()
    for name, text in pairs(files) do
        assert(fs.write(root .. "/" .. name, text))
    end
    return root
end

local function lines_for(root, command)
    return types.commands(root, project.detect_type(root) or "none", command)
end

local function git(root, ...)
    local argv = { "git", "-C", root, ... }
    assert(os.run(argv, { stdout = "null", stderr = "null" }) == 0, "git failed in " .. root)
end

test("a project with Cargo.toml and package.json is rust", function()
    local root = tree({ ["Cargo.toml"] = "", ["package.json"] = '{"scripts":{"test":"x"}}' })
    eq(project.detect_type(root), project.Kind.RUST)
    eq(lines_for(root, types.Command.TEST), {
        "cargo nextest run --all-features",
        "cargo test --doc --all-features",
    })
    fs.remove(root, { recursive = true })
end)

test("a Makefile target is preferred for a lua project and named when it is missing", function()
    local root = tree({
        ["x.lua"] = "return 1\n",
        Makefile = table.concat({ "test:", "\ttrue", "lint :", "\ttrue", "" }, "\n"),
    })
    eq(project.detect_type(root), project.Kind.LUA)
    eq(lines_for(root, types.Command.TEST), { "make -C " .. root .. " test" })
    eq(lines_for(root, types.Command.LINT), { "make -C " .. root .. " lint" })
    eq(lines_for(root, types.Command.BUILD), { "The Makefile has no build target." })
    eq(lines_for(root, types.Command.FMT), { "stylua (built in) " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
end)

test("lua fmt gives .dev its own stylua line and skips .git and .jj", function()
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.mkdir(root .. "/.git", { parents = true }))
    assert(fs.mkdir(root .. "/.jj", { parents = true }))
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    assert(fs.write(root .. "/.dev/y.lua", "return 1\n"))
    assert(fs.write(root .. "/.git/z.lua", "return 1\n"))
    assert(fs.write(root .. "/.jj/w.lua", "return 1\n"))
    eq(lines_for(root, types.Command.FMT), {
        "stylua (built in) .dev/y.lua",
        "stylua (built in) " .. root .. "/x.lua",
    })
    fs.remove(root, { recursive = true })
end)

test("lua fmt skips a gitignored .lua file in a git checkout", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/.gitignore", "vendor/\n"))
    assert(fs.mkdir(root .. "/vendor", { parents = true }))
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    assert(fs.write(root .. "/vendor/c.lua", "return 1\n"))
    eq(lines_for(root, types.Command.FMT), { "stylua (built in) " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
end)

test("lua fmt skips a tracked .lua file that was removed from disk", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/b.lua", "return 1\n"))
    git(root, "add", "b.lua")
    fs.remove(root .. "/b.lua")
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    eq(lines_for(root, types.Command.FMT), { "stylua (built in) " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
end)

test("lua fmt exits 0 when git excludes every .lua file", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/.gitignore", "build/\n"))
    assert(fs.mkdir(root .. "/build", { parents = true }))
    assert(fs.write(root .. "/build/gen.lua", "return 1\n"))
    eq(types.run({ root = root, args = {} }, types.Command.FMT), 0)
    fs.remove(root, { recursive = true })
end)

test("lua fmt skips a tracked symlink to a .lua file outside the project", function()
    local root = support.tempdir()
    local outside = support.tempdir()
    assert(fs.write(outside .. "/outside.lua", "return 1\n"))
    git(root, "init", "-q")
    assert(fs.symlink(outside .. "/outside.lua", root .. "/link.lua"))
    git(root, "add", "link.lua")
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    eq(lines_for(root, types.Command.FMT), { "stylua (built in) " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
    fs.remove(outside, { recursive = true })
end)

test("lua fmt says when a project has no .lua file to format", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/notes.txt", "x\n"))
    eq(
        types.commands(root, project.Kind.LUA, types.Command.FMT),
        { "No .lua file lies under the project root. Nothing to format." }
    )
    fs.remove(root, { recursive = true })
end)

test("a love2d project runs love and has make targets only for test and lint", function()
    local root = tree({
        ["main.lua"] = "",
        ["conf.lua"] = "",
        Makefile = table.concat({ "lint:", "\ttrue", "" }, "\n"),
    })
    eq(lines_for(root, types.Command.RUN), { "love " .. root })
    eq(lines_for(root, types.Command.LINT), { "make -C " .. root .. " lint" })
    eq(lines_for(root, types.Command.TEST), { "The Makefile has no test target." })
    eq(lines_for(root, types.Command.BUILD), { "There is no built-in build for love2d projects." })
    fs.remove(root, { recursive = true })
end)

test("a node project names the package.json scripts it has", function()
    local root = tree({ ["package.json"] = '{"scripts":{"test":"echo hi","lint":null}}' })
    eq(lines_for(root, types.Command.TEST), { "npm --prefix " .. root .. " run test" })
    eq(lines_for(root, types.Command.LINT), { "The package.json has no lint script." })
    eq(lines_for(root, types.Command.BUILD), { "The package.json has no build script." })
    fs.remove(root, { recursive = true })
end)

test("the rust lint help quotes the glob the shell would expand", function()
    local root = tree({ ["Cargo.toml"] = "", ["sgconfig.yml"] = "" })
    eq(lines_for(root, types.Command.LINT), {
        "cargo +nightly fmt --check",
        "cargo clippy --all-targets --all-features -- -D warnings",
        "ast-grep scan --globs '!target/**'",
    })
    fs.remove(root, { recursive = true })
end)

test("rust fetch adds cargo deny only with a deny.toml", function()
    local root = tree({ ["Cargo.toml"] = "" })
    eq(lines_for(root, types.Command.FETCH), { "env CARGO_NET_OFFLINE=false cargo fetch --locked" })
    assert(fs.write(root .. "/deny.toml", ""))
    eq(lines_for(root, types.Command.FETCH), {
        "env CARGO_NET_OFFLINE=false cargo fetch --locked",
        "env CARGO_NET_OFFLINE=false cargo deny fetch",
    })
    fs.remove(root, { recursive = true })
end)

test("an undetected project has no built-in", function()
    local root = tree({})
    eq(
        lines_for(root, types.Command.LINT),
        { "There is no built-in lint for an undetected project." }
    )
    fs.remove(root, { recursive = true })
end)

test("a failing make target ends dev with make's exit code after showing the command", function()
    -- Run the test command against a make target that exits 3
    local root = support.sandbox({
        ["x.lua"] = "return 1\n",
        Makefile = table.concat({ "test:", "\ttrue", "" }, "\n"),
    })
    local out, code = support.dev(root, { "-v", types.Command.TEST, "a", "b" }, { code = "3" })
    eq(code, 3)

    -- Check the output shows the command and its arguments
    ok(out:find("+ make -C " .. root .. " test a b\n", 1, true), out)
    ok(out:find("make -C " .. root .. " test a b cwd=", 1, true), out)
    ok(not out:find("no built-in", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("a make project with no make on PATH names make and a neutral install line", function()
    -- Run the test command with a PATH that holds no make
    local root = support.sandbox({ Makefile = table.concat({ "test:", "\ttrue", "" }, "\n") }, {})
    local _, code, errors = support.dev(root, { types.Command.TEST }, {
        env = { PATH = `{root}/bin` },
        split = true,
    })

    -- Refuse with a sentence that names make and how to get it on any platform
    eq(code, 1)
    eq(errors, "Tool make not found. Install make and put it on PATH.\n")
    fs.remove(root, { recursive = true })
end)

test("arguments reach npm after a --, and no -- without arguments", function()
    -- Run the test command with arguments
    local root = support.sandbox({ ["package.json"] = '{"scripts":{"test":"x"}}' })
    local out, code = support.dev(root, { types.Command.TEST, "--watch", "a" })
    eq(code, 0)
    ok(out:find("npm --prefix " .. root .. " run test -- --watch a cwd=", 1, true), out)

    -- Run it with none and see no --
    out = support.dev(root, { types.Command.TEST })
    ok(out:find("npm --prefix " .. root .. " run test cwd=", 1, true), out)
    ok(not out:find(" -- ", 1, true), out)
    fs.remove(root, { recursive = true })
end)

local LOOSE = "local   x   =    1\n"
local TIGHT = "local x = 1\n"

local function stylua_tree(files)
    return support.sandbox(files, { "stylua" })
end

local function fmt(root, args, cwd)
    return support.dev(root, args, { code = "1", cwd = cwd })
end

test("fmt formats the .dev Luau and Lua and a lua project's Lua, and runs no stylua", function()
    -- Format a tree whose stylua stub would fail the run
    local root = stylua_tree({
        ["x.lua"] = LOOSE,
        [".dev/commands/a.luau"] = LOOSE,
        [".dev/b.lua"] = LOOSE,
    })
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 0, out)

    -- Check every file is formatted and no stylua ran
    eq(fs.read(root .. "/x.lua"), TIGHT)
    eq(fs.read(root .. "/.dev/commands/a.luau"), TIGHT)
    eq(fs.read(root .. "/.dev/b.lua"), TIGHT)
    ok(not out:find("stylua", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("fmt writes no file that is already formatted, so a read-only one passes", function()
    if os.capture({ "id", "-u" }):find("^0") then
        return
    end
    local root = stylua_tree({ ["x.lua"] = TIGHT })
    assert(os.run({ "chmod", "444", root .. "/x.lua" }) == 0, "chmod failed")
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 0, out)
    fs.remove(root, { recursive = true })
end)

test(
    "fmt --check writes no file, shows each diff and exits 1, then exits 0 on a clean tree",
    function()
        -- Check a tree with a file in each scope that would change
        local root = stylua_tree({ ["x.lua"] = LOOSE, [".dev/commands/a.luau"] = LOOSE })
        local out, code = fmt(root, { types.Command.FMT, "--check" })
        eq(code, 1, out)
        eq(fs.read(root .. "/x.lua"), LOOSE)
        eq(fs.read(root .. "/.dev/commands/a.luau"), LOOSE)
        ok(out:find("-local   x   =    1", 1, true), out)
        ok(out:find("+local x = 1", 1, true), out)
        ok(out:find(".dev/commands/a.luau", 1, true), out)
        ok(out:find(root .. "/x.lua", 1, true), out)

        -- Format the tree and check it again
        out, code = fmt(root, { types.Command.FMT })
        eq(code, 0, out)
        out, code = fmt(root, { types.Command.FMT, "--check" })
        eq(code, 0, out)
        fs.remove(root, { recursive = true })
    end
)

test("fmt --check names each file that would change, in the dev scope and the project's", function()
    local root = stylua_tree({ ["x.lua"] = LOOSE, [".dev/commands/a.luau"] = LOOSE })

    -- Check one scope at a time
    local out, code = fmt(root, { types.Command.FMT, "--check", "--only", "dev" })
    eq(code, 1, out)
    ok(out:find(".dev/commands/a.luau", 1, true), out)
    ok(not out:find(root .. "/x.lua", 1, true), out)
    out, code = fmt(root, { types.Command.FMT, "--check", "--only", "project" })
    eq(code, 1, out)
    ok(out:find(root .. "/x.lua", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("fmt --check still reaches cargo fmt, which gets the word as its last argument", function()
    local root = support.sandbox({ ["Cargo.toml"] = "" })
    local out, code = support.dev(root, { types.Command.FMT, "--check" })
    eq(code, 0, out)
    ok(out:find("cargo +nightly fmt --check cwd=" .. root .. "\n", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test(
    "fmt exits 2 for a word that no command step takes, and a rust project still takes it",
    function()
        -- Give a lua project a stray word
        local root = stylua_tree({ ["x.lua"] = LOOSE })
        local out, code = fmt(root, { types.Command.FMT, "stray" })
        eq(code, 2, out)
        ok(out:find("stray", 1, true), out)
        eq(fs.read(root .. "/x.lua"), LOOSE)
        fs.remove(root, { recursive = true })

        -- Give a rust project the same word
        root = support.sandbox({ ["Cargo.toml"] = "" })
        out, code = support.dev(root, { types.Command.FMT, "stray" })
        eq(code, 0, out)
        ok(out:find("cargo +nightly fmt stray cwd=" .. root .. "\n", 1, true), out)
        fs.remove(root, { recursive = true })
    end
)

test("fmt takes the nearest stylua.toml from the root and from a subfolder", function()
    -- Lay out one config per folder, a dotted one and a folder with both names
    local files = {
        ["stylua.toml"] = 'quote_style = "ForceSingle"\n',
        ["x.lua"] = 'local s = "a"\n',
        ["sub/stylua.toml"] = 'quote_style = "ForceDouble"\n',
        ["sub/y.lua"] = "local s = 'a'\n",
        ["sub/deep/z.lua"] = "local s = 'a'\n",
        ["dot/.stylua.toml"] = 'quote_style = "ForceDouble"\n',
        ["dot/w.lua"] = "local s = 'a'\n",
        ["both/stylua.toml"] = 'quote_style = "ForceDouble"\n',
        ["both/.stylua.toml"] = 'quote_style = "ForceSingle"\n',
        ["both/v.lua"] = "local s = 'a'\n",
    }

    -- Format from the root
    local root = stylua_tree(files)
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 0, out)
    eq(fs.read(root .. "/x.lua"), "local s = 'a'\n")
    eq(fs.read(root .. "/sub/y.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/sub/deep/z.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/dot/w.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/both/v.lua"), 'local s = "a"\n')
    fs.remove(root, { recursive = true })

    -- Format from a subfolder, which finds the same configs
    root = stylua_tree(files)
    out, code = fmt(root, { types.Command.FMT }, root .. "/sub/deep")
    eq(code, 0, out)
    eq(fs.read(root .. "/x.lua"), "local s = 'a'\n")
    eq(fs.read(root .. "/sub/y.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/sub/deep/z.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/dot/w.lua"), 'local s = "a"\n')
    eq(fs.read(root .. "/both/v.lua"), 'local s = "a"\n')
    fs.remove(root, { recursive = true })
end)

test("fmt reads no stylua.toml above the project root", function()
    -- Put a config in the folder that holds the project
    local outer = assert(fs.realpath(support.tempdir()))
    assert(fs.write(outer .. "/stylua.toml", 'quote_style = "ForceSingle"\n'))
    local root = outer .. "/proj"
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.write(root .. "/x.lua", "local s = 'a'\n"))

    -- Format the project, which takes the defaults
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 0, out)
    eq(fs.read(root .. "/x.lua"), 'local s = "a"\n')
    fs.remove(outer, { recursive = true })
end)

test("fmt formats a file with no stylua.toml under the StyLua defaults", function()
    local root = stylua_tree({ ["x.lua"] = "local s = 'a'\n" })
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 0, out)
    eq(fs.read(root .. "/x.lua"), 'local s = "a"\n')
    fs.remove(root, { recursive = true })
end)

test("fmt names a file that does not parse, leaves it, and formats the rest", function()
    local root = stylua_tree({ ["a.lua"] = "local = 1\n", ["b.lua"] = LOOSE })
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 1, out)
    ok(out:find(root .. "/a.lua", 1, true), out)
    eq(fs.read(root .. "/a.lua"), "local = 1\n")
    eq(fs.read(root .. "/b.lua"), TIGHT)
    fs.remove(root, { recursive = true })
end)

test("fmt names a .dev file that does not parse and still formats the project's files", function()
    local root = stylua_tree({ [".dev/bad.lua"] = "local = 1\n", ["x.lua"] = LOOSE })
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 1, out)
    ok(out:find(".dev/bad.lua", 1, true), out)
    eq(fs.read(root .. "/x.lua"), TIGHT)
    fs.remove(root, { recursive = true })
end)

test("fmt fails with the path of a config StyLua refuses before it writes a file", function()
    local root = stylua_tree({
        ["a.lua"] = LOOSE,
        [".dev/commands/c.luau"] = LOOSE,
        ["sub/stylua.toml"] = "colour = 1\n",
        ["sub/b.lua"] = LOOSE,
    })
    local out, code = fmt(root, { types.Command.FMT })
    eq(code, 1, out)
    ok(out:find(root .. "/sub/stylua.toml", 1, true), out)
    ok(out:find("colour", 1, true), out)
    eq(fs.read(root .. "/a.lua"), LOOSE)
    eq(fs.read(root .. "/.dev/commands/c.luau"), LOOSE)
    eq(fs.read(root .. "/sub/b.lua"), LOOSE)
    fs.remove(root, { recursive = true })
end)

test("ast-grep and cargo fetch run in the project root, cargo fmt where dev was run", function()
    -- Lint from a subdirectory of a rust project
    local root = support.sandbox({ ["Cargo.toml"] = "", ["sgconfig.yml"] = "", ["deny.toml"] = "" })
    assert(fs.mkdir(root .. "/sub", { parents = true }))
    local out, code = support.dev(root, { types.Command.LINT }, { cwd = root .. "/sub" })
    eq(code, 0)
    ok(out:find("ast-grep scan --globs !target/** cwd=" .. root .. "\n", 1, true), out)
    ok(out:find("cargo +nightly fmt --check cwd=" .. root .. "/sub\n", 1, true), out)

    -- Fetch from the same subdirectory
    out, code = support.dev(root, { types.Command.FETCH }, { cwd = root .. "/sub" })
    eq(code, 0)
    ok(out:find("cargo fetch --locked cwd=" .. root .. "\n", 1, true), out)
    ok(out:find("cargo deny fetch cwd=" .. root .. "\n", 1, true), out)
    fs.remove(root, { recursive = true })
end)

local DEV_LUAU = "local M = {}\n\nreturn M\n"
local LINT_TOOLS = { "cargo", "ast-grep", "stylua", "luau-analyze" }

local function rust_dev_tree()
    return support.sandbox({
        ["Cargo.toml"] = "",
        ["sgconfig.yml"] = "",
        [".dev/commands/a.luau"] = DEV_LUAU,
        [".dev/b.lua"] = DEV_LUAU,
    }, LINT_TOOLS)
end

test("the built in lint runs one step by its word", function()
    -- Lay out a rust project with Luau and Lua under .dev
    local root = rust_dev_tree()

    -- Run the clippy step alone
    local out, code = support.dev(root, { types.Command.LINT, "--only", "clippy" })
    eq(code, 0, out)
    ok(out:find("cargo clippy --all-targets", 1, true), out)
    ok(not out:find("fmt --check", 1, true), out)
    ok(not out:find("ast-grep", 1, true), out)
    ok(not out:find("luau-analyze", 1, true), out)

    -- Run two steps by two flags, in the order of the table
    out, code = support.dev(root, { types.Command.LINT, "--only", "ast-grep", "--only", "rustfmt" })
    eq(code, 0, out)
    ok(out:find("fmt --check", 1, true) < out:find("ast-grep scan", 1, true), out)
    ok(not out:find("cargo clippy", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("dev and project are categories of the built in steps", function()
    -- Lay out a rust project with Luau and Lua under .dev
    local root = rust_dev_tree()

    -- Run each category of lint alone
    local out, code = support.dev(root, { types.Command.LINT, "--only", "dev" })
    eq(code, 0, out)
    ok(out:find("luau-analyze", 1, true), out)
    ok(not out:find("cargo", 1, true), out)
    out, code = support.dev(root, { types.Command.LINT, "--only", "project" })
    eq(code, 0, out)
    ok(out:find("cargo clippy", 1, true), out)
    ok(not out:find("luau-analyze", 1, true), out)

    -- Run each category of fmt alone
    out, code = support.dev(root, { types.Command.FMT, "--only", "dev" })
    eq(code, 0, out)
    ok(not out:find("cargo", 1, true), out)
    out, code = support.dev(root, { types.Command.FMT, "--only", "project" })
    eq(code, 0, out)
    ok(out:find("cargo +nightly fmt", 1, true), out)

    -- Refuse a word that is no step and no category
    _, code = support.dev(root, { types.Command.LINT, "--only", "both" })
    eq(code, 2)
    _, code = support.dev(root, { types.Command.FMT, "--skip", "both" })
    eq(code, 2)
    fs.remove(root, { recursive = true })

    -- Name an empty category and exit 0 where the project has no step of it
    root = support.sandbox({ [".dev/commands/a.luau"] = DEV_LUAU }, LINT_TOOLS)
    out, code = support.dev(root, { types.Command.LINT, "--only", "project" })
    eq(code, 0, out)
    ok(out:find("The category project holds no check here.", 1, true), out)
    ok(out:find("There is no built-in lint for an undetected project.", 1, true), out)

    -- Name the empty category beside a real one, which still runs
    out, code = support.dev(root, { types.Command.LINT, "--only", "project", "--only", "dev" })
    eq(code, 0, out)
    ok(out:find("The category project holds no check here.", 1, true), out)
    ok(out:find("luau-analyze", 1, true), out)

    -- Skip the empty category in silence, and list nothing of it
    out, code = support.dev(root, { types.Command.LINT, "--skip", "project" })
    eq(code, 0, out)
    ok(not out:find("holds no check", 1, true), out)
    ok(out:find("luau-analyze", 1, true), out)
    out, code = support.dev(root, { types.Command.LINT, "--list", "--only", "project" })
    eq(code, 0, out)
    ok(not out:find("dev-stylua", 1, true), out)
    fs.remove(root, { recursive = true })
    root = support.sandbox({ ["Cargo.toml"] = "" }, LINT_TOOLS)
    out, code = support.dev(root, { types.Command.FMT, "--only", "dev" })
    eq(code, 0, out)
    ok(out:find("The category dev holds no check here.", 1, true), out)
    ok(not out:find("cargo", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("the built in lint leaves a skipped step out", function()
    -- Lay out a rust project with Luau and Lua under .dev
    local root = rust_dev_tree()

    -- Skip one step and see the others run
    local out, code = support.dev(root, { types.Command.LINT, "--skip", "clippy" })
    eq(code, 0, out)
    ok(out:find("fmt --check", 1, true), out)
    ok(out:find("ast-grep scan", 1, true), out)
    ok(out:find("luau-analyze", 1, true), out)
    ok(not out:find("cargo clippy", 1, true), out)

    -- Skip a category, and let a skip beat an only that names the same step
    out, code = support.dev(root, { types.Command.LINT, "--skip", "dev" })
    eq(code, 0, out)
    ok(not out:find("luau-analyze", 1, true), out)
    ok(out:find("cargo clippy", 1, true), out)
    out, code = support.dev(root, { types.Command.LINT, "--only", "clippy", "--skip", "clippy" })
    eq(code, 2)
    ok(out:find("The selection leaves no check to run.", 1, true), out)
    ok(not out:find("cargo clippy", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("the built in lint lists its steps", function()
    -- List every step of a rust project with Luau and Lua under .dev
    local root = rust_dev_tree()
    local out, code = support.dev(root, { types.Command.LINT, "--list" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            "dev-stylua        dev",
            "dev-luau-analyze  dev",
            "dev-selene        dev",
            "dev-comments      dev",
            "rustfmt           project",
            "clippy            project",
            "ast-grep          project",
            "",
        }, "\n")
    )

    -- List only the steps a word picks, and run none of them
    out, code = support.dev(root, { types.Command.LINT, "--list", "--only", "project" })
    eq(code, 0, out)
    eq(out, "rustfmt   project\nclippy    project\nast-grep  project\n")
    fs.remove(root, { recursive = true })
end)

test("the built in steps declare their needs", function()
    -- Explain every step of a rust project that also holds Luau and Lua under .dev
    local root = rust_dev_tree()
    local out, code = support.dev(root, { types.Command.LINT, "--explain" })
    eq(code, 0, out)

    -- Check each step names its tools and is light, except clippy
    local lines = {}
    for line in out:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    eq(#lines, 7)
    for _, line in ipairs(lines) do
        ok(line:find(", needs ", 1, true), line)
        local weight = if line:find("^clippy ") then ", heavy, " else ", light, "
        ok(line:find(weight, 1, true), line)
    end
    ok(out:find("dev-stylua        dev, light, needs stylua, runs stylua --check", 1, true), out)
    ok(out:find("dev-selene        dev, light, needs no tool, runs selene", 1, true), out)
    ok(out:find("clippy            project, heavy, needs cargo, runs cargo clippy", 1, true), out)
    ok(
        out:find("ast-grep          project, light, needs ast-grep, runs ast-grep scan", 1, true),
        out
    )
    fs.remove(root, { recursive = true })
end)
