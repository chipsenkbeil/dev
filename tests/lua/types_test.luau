--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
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
    assert(dev_os.run(argv, { stdout = "null", stderr = "null" }) == 0, "git failed in " .. root)
end

testing.test("a project with Cargo.toml and package.json is rust", function()
    local root = tree({ ["Cargo.toml"] = "", ["package.json"] = '{"scripts":{"test":"x"}}' })
    testing.eq(project.detect_type(root), project.Kind.RUST)
    testing.eq(lines_for(root, types.Command.TEST), {
        "cargo nextest run --all-features",
        "cargo test --doc --all-features",
    })
    fs.remove(root, { recursive = true })
end)

testing.test(
    "a Makefile target is preferred for a lua project and named when it is missing",
    function()
        local root = tree({
            ["x.lua"] = "return 1\n",
            Makefile = table.concat({ "test:", "\ttrue", "lint :", "\ttrue", "" }, "\n"),
        })
        testing.eq(project.detect_type(root), project.Kind.LUA)
        testing.eq(lines_for(root, types.Command.TEST), { "make -C " .. root .. " test" })
        testing.eq(lines_for(root, types.Command.LINT), { "make -C " .. root .. " lint" })
        testing.eq(lines_for(root, types.Command.BUILD), { "The Makefile has no build target." })
        testing.eq(lines_for(root, types.Command.FMT), { "stylua " .. root .. "/x.lua" })
        fs.remove(root, { recursive = true })
    end
)

testing.test("lua fmt gives .dev its own stylua line and skips .git and .jj", function()
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.mkdir(root .. "/.git", { parents = true }))
    assert(fs.mkdir(root .. "/.jj", { parents = true }))
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    assert(fs.write(root .. "/.dev/y.lua", "return 1\n"))
    assert(fs.write(root .. "/.git/z.lua", "return 1\n"))
    assert(fs.write(root .. "/.jj/w.lua", "return 1\n"))
    testing.eq(
        lines_for(root, types.Command.FMT),
        { "stylua .dev/y.lua", "stylua " .. root .. "/x.lua" }
    )
    fs.remove(root, { recursive = true })
end)

testing.test("lua fmt skips a gitignored .lua file in a git checkout", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/.gitignore", "vendor/\n"))
    assert(fs.mkdir(root .. "/vendor", { parents = true }))
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    assert(fs.write(root .. "/vendor/c.lua", "return 1\n"))
    testing.eq(lines_for(root, types.Command.FMT), { "stylua " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
end)

testing.test("lua fmt skips a tracked .lua file that was removed from disk", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/b.lua", "return 1\n"))
    git(root, "add", "b.lua")
    fs.remove(root .. "/b.lua")
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    testing.eq(lines_for(root, types.Command.FMT), { "stylua " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
end)

testing.test("lua fmt exits 0 when git excludes every .lua file", function()
    local root = support.tempdir()
    git(root, "init", "-q")
    assert(fs.write(root .. "/.gitignore", "build/\n"))
    assert(fs.mkdir(root .. "/build", { parents = true }))
    assert(fs.write(root .. "/build/gen.lua", "return 1\n"))
    testing.eq(types.run({ root = root, args = {} }, types.Command.FMT), 0)
    fs.remove(root, { recursive = true })
end)

testing.test("lua fmt skips a tracked symlink to a .lua file outside the project", function()
    local root = support.tempdir()
    local outside = support.tempdir()
    assert(fs.write(outside .. "/outside.lua", "return 1\n"))
    git(root, "init", "-q")
    assert(fs.symlink(outside .. "/outside.lua", root .. "/link.lua"))
    git(root, "add", "link.lua")
    assert(fs.write(root .. "/x.lua", "return 1\n"))
    testing.eq(lines_for(root, types.Command.FMT), { "stylua " .. root .. "/x.lua" })
    fs.remove(root, { recursive = true })
    fs.remove(outside, { recursive = true })
end)

testing.test("lua fmt says when a project has no .lua file to format", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/notes.txt", "x\n"))
    testing.eq(
        types.commands(root, project.Kind.LUA, types.Command.FMT),
        { "No .lua file lies under the project root. Nothing to format." }
    )
    fs.remove(root, { recursive = true })
end)

testing.test("a love2d project runs love and has make targets only for test and lint", function()
    local root = tree({
        ["main.lua"] = "",
        ["conf.lua"] = "",
        Makefile = table.concat({ "lint:", "\ttrue", "" }, "\n"),
    })
    testing.eq(lines_for(root, types.Command.RUN), { "love " .. root })
    testing.eq(lines_for(root, types.Command.LINT), { "make -C " .. root .. " lint" })
    testing.eq(lines_for(root, types.Command.TEST), { "The Makefile has no test target." })
    testing.eq(
        lines_for(root, types.Command.BUILD),
        { "There is no built-in build for love2d projects." }
    )
    fs.remove(root, { recursive = true })
end)

testing.test("a node project names the package.json scripts it has", function()
    local root = tree({ ["package.json"] = '{"scripts":{"test":"echo hi","lint":null}}' })
    testing.eq(lines_for(root, types.Command.TEST), { "npm --prefix " .. root .. " run test" })
    testing.eq(lines_for(root, types.Command.LINT), { "The package.json has no lint script." })
    testing.eq(lines_for(root, types.Command.BUILD), { "The package.json has no build script." })
    fs.remove(root, { recursive = true })
end)

testing.test("the rust lint help quotes the glob the shell would expand", function()
    local root = tree({ ["Cargo.toml"] = "", ["sgconfig.yml"] = "" })
    testing.eq(lines_for(root, types.Command.LINT), {
        "cargo +nightly fmt --check",
        "cargo clippy --all-targets --all-features -- -D warnings",
        "ast-grep scan --globs '!target/**'",
    })
    fs.remove(root, { recursive = true })
end)

testing.test("rust fetch adds cargo deny only with a deny.toml", function()
    local root = tree({ ["Cargo.toml"] = "" })
    testing.eq(
        lines_for(root, types.Command.FETCH),
        { "env CARGO_NET_OFFLINE=false cargo fetch --locked" }
    )
    assert(fs.write(root .. "/deny.toml", ""))
    testing.eq(lines_for(root, types.Command.FETCH), {
        "env CARGO_NET_OFFLINE=false cargo fetch --locked",
        "env CARGO_NET_OFFLINE=false cargo deny fetch",
    })
    fs.remove(root, { recursive = true })
end)

testing.test("an undetected project has no built-in", function()
    local root = tree({})
    testing.eq(
        lines_for(root, types.Command.LINT),
        { "There is no built-in lint for an undetected project." }
    )
    fs.remove(root, { recursive = true })
end)

testing.test(
    "a failing make target ends dev with make's exit code after showing the command",
    function()
        -- Run the test command against a make target that exits 3
        local root = support.sandbox({
            ["x.lua"] = "return 1\n",
            Makefile = table.concat({ "test:", "\ttrue", "" }, "\n"),
        })
        local out, code = support.dev(root, { "-v", types.Command.TEST, "a", "b" }, { code = "3" })
        testing.eq(code, 3)

        -- Check the output shows the command and its arguments
        testing.ok(out:find("+ make -C " .. root .. " test a b\n", 1, true), out)
        testing.ok(out:find("make -C " .. root .. " test a b cwd=", 1, true), out)
        testing.ok(not out:find("no built-in", 1, true), out)
        fs.remove(root, { recursive = true })
    end
)

testing.test("arguments reach npm after a --, and no -- without arguments", function()
    -- Run the test command with arguments
    local root = support.sandbox({ ["package.json"] = '{"scripts":{"test":"x"}}' })
    local out, code = support.dev(root, { types.Command.TEST, "--watch", "a" })
    testing.eq(code, 0)
    testing.ok(out:find("npm --prefix " .. root .. " run test -- --watch a cwd=", 1, true), out)

    -- Run it with none and see no --
    out = support.dev(root, { types.Command.TEST })
    testing.ok(out:find("npm --prefix " .. root .. " run test cwd=", 1, true), out)
    testing.ok(not out:find(" -- ", 1, true), out)
    fs.remove(root, { recursive = true })
end)

testing.test(
    "ast-grep and cargo fetch run in the project root, cargo fmt where dev was run",
    function()
        -- Lint from a subdirectory of a rust project
        local root =
            support.sandbox({ ["Cargo.toml"] = "", ["sgconfig.yml"] = "", ["deny.toml"] = "" })
        assert(fs.mkdir(root .. "/sub", { parents = true }))
        local out, code = support.dev(root, { types.Command.LINT }, { cwd = root .. "/sub" })
        testing.eq(code, 0)
        testing.ok(out:find("ast-grep scan --globs !target/** cwd=" .. root .. "\n", 1, true), out)
        testing.ok(out:find("cargo +nightly fmt --check cwd=" .. root .. "/sub\n", 1, true), out)

        -- Fetch from the same subdirectory
        out, code = support.dev(root, { types.Command.FETCH }, { cwd = root .. "/sub" })
        testing.eq(code, 0)
        testing.ok(out:find("cargo fetch --locked cwd=" .. root .. "\n", 1, true), out)
        testing.ok(out:find("cargo deny fetch cwd=" .. root .. "\n", 1, true), out)
        fs.remove(root, { recursive = true })
    end
)
