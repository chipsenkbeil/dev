--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local toml = require("@dev/toml")
local setup = require("@dev/board/setup")
local support = require("./support")

-- Run init in a project with the given flags and return its output
local function run_init(root, flags)
    local script =
        string.format("require('@dev/cmd/setup').run(%s, { root = %q, verbose = 0 })", flags, root)
    local out, code
    support.with_user_config("", function()
        out, code = os.capture(support.eval(script), { stderr = "stdout" })
    end)
    eq(code, 0, out)
    return out
end

local function read(root, name)
    return assert(fs.read(root .. "/" .. name))
end

local CONFIG = table.concat({
    "[ci]",
    'target = "box"',
    "",
    "[board]",
    'backend = "pomb"',
    'name = "old"',
    'lanes = ["a", "b"]',
    "",
    "[board.limits]",
    'stages = ["progress"]',
    "",
    "[tools]",
    "x = 2",
    "",
}, "\n")

test("init keeps every file it owns on a rerun and says why", function()
    -- Run init twice in a fresh project
    local root = assert(fs.realpath(support.tempdir()))
    run_init(root, "{ name = 'demo' }")
    local jobs, config = read(root, ".ci/jobs.lua"), read(root, ".dev/config.toml")
    local out = run_init(root, "{ name = 'demo' }")

    -- Expect a kept line for each file, with its reason, and no file changed
    ok(out:find("kept: .ci/jobs.lua (exists)", 1, true), out)
    ok(out:find("kept: .dev/config.toml [board] (exists)", 1, true), out)
    ok(out:find("kept: .luaurc (aliases lib and dev exist)", 1, true), out)
    eq(read(root, ".ci/jobs.lua"), jobs)
    eq(read(root, ".dev/config.toml"), config)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init with force rewrites the pipeline and the board keys it owns", function()
    -- Start from a pipeline and a board the owner changed
    local root = assert(fs.realpath(support.tempdir()))
    run_init(root, "{ name = 'demo' }")
    local jobs = read(root, ".ci/jobs.lua")
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))
    assert(fs.write(root .. "/.dev/config.toml", CONFIG))

    -- Run init with force
    local out = run_init(root, "{ name = 'demo', force = true }")

    -- Expect both refreshed, the starter pipeline back and the board named for the project
    ok(out:find("refreshed: .ci/jobs.lua", 1, true), out)
    ok(out:find("refreshed: .dev/config.toml [board]", 1, true), out)
    eq(read(root, ".ci/jobs.lua"), jobs)
    eq(toml.parse(read(root, ".dev/config.toml")).board.name, "demo")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init with force keeps every other table and key of the config", function()
    -- Start from a config with other tables and keys around the board
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.dev"))
    assert(fs.write(root .. "/.dev/config.toml", CONFIG))

    -- Run init with force
    run_init(root, "{ name = 'demo', force = true }")

    -- Expect the other tables, the subtable and the other board key to survive
    local tree = toml.parse(read(root, ".dev/config.toml"))
    eq(tree.ci, { target = "box" })
    eq(tree.tools, { x = 2 })
    eq(tree.board.limits, { stages = { "progress" } })
    eq(tree.board.lanes, { "a", "b" })
    eq({ tree.board.backend, tree.board.name }, { "pomb", "demo" })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init with force never rewrites a shared file", function()
    -- Start from a .luaurc and a .luarc.json init leaves as they are
    local root = assert(fs.realpath(support.tempdir()))
    local luaurc = '{ "aliases": { "lib": "src" } }\n'
    local luarc = table.concat({ "{ // comment", "}", "" }, "\n")
    assert(fs.write(root .. "/.luaurc", luaurc))
    assert(fs.write(root .. "/.luarc.json", luarc))

    -- Run init with force
    local out = run_init(root, "{ name = 'demo', force = true }")

    -- Expect both files unchanged and named with the reason
    eq(read(root, ".luaurc"), luaurc)
    eq(read(root, ".luarc.json"), luarc)
    ok(out:find("kept: .luaurc (the alias lib is set to src)", 1, true), out)
    ok(out:find("kept: .luarc.json (it is not plain JSON", 1, true), out)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init with force on a dry run prints the same lines and writes nothing", function()
    -- Start from a pipeline and a board the owner changed
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.ci"))
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))
    assert(fs.mkdir(root .. "/.dev"))
    assert(fs.write(root .. "/.dev/config.toml", CONFIG))

    -- Run init with force on a dry run
    local out = run_init(root, "{ name = 'demo', force = true, dry_run = true }")

    -- Expect the refreshed lines and every file as it was
    ok(out:find("refreshed: .ci/jobs.lua", 1, true), out)
    ok(out:find("refreshed: .dev/config.toml [board]", 1, true), out)
    eq(read(root, ".ci/jobs.lua"), "return mine\n")
    eq(read(root, ".dev/config.toml"), CONFIG)
    eq(fs.exists(root .. "/.luaurc"), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("rewrite_section refuses a config whose board table has no plain header", function()
    -- Start from a board written as an inline table
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev"))
    local text = 'board = { backend = "pomb", name = "old" }\n'
    assert(fs.write(root .. "/.dev/config.toml", text))

    -- Expect the refusal and the file as it was
    local wrote, message = setup.rewrite_section(root, "demo", false)
    eq(wrote, nil)
    ok(message:find("[board] table header", 1, true), message)
    eq(read(root, ".dev/config.toml"), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test(
    "init with force on a dry run keeps a board table it cannot rewrite, as a real run does",
    function()
        -- Start from a board written as an inline table
        local root = assert(fs.realpath(support.tempdir()))
        assert(fs.mkdir(root .. "/.dev"))
        local text = 'board = { backend = "pomb", name = "old" }\n'
        assert(fs.write(root .. "/.dev/config.toml", text))

        -- Run init with force on a dry run
        local out = run_init(root, "{ name = 'demo', force = true, dry_run = true }")

        -- Expect the kept line with its reason and the file as it was
        ok(out:find("kept: .dev/config.toml [board] (the file has no plain", 1, true), out)
        eq(read(root, ".dev/config.toml"), text)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end
)

test("init with force leaves a name key in a table with a quoted header after the board", function()
    -- Start from a board followed by a table whose header holds a slash
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.dev"))
    local text = table.concat({
        "[board]",
        'name = "old"',
        "",
        '[tools."org/repo"]',
        'name = "keep"',
        "",
    }, "\n")
    assert(fs.write(root .. "/.dev/config.toml", text))

    -- Rewrite the board table
    eq(setup.rewrite_section(root, "demo", false), true)

    -- Expect the other table to keep its name key
    local tree = toml.parse(read(root, ".dev/config.toml"))
    eq(tree.board.name, "demo")
    eq(tree.tools["org/repo"].name, "keep")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)
