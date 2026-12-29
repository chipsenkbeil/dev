--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local support = require("./support")

local BAD = table.concat({ 'local x: number = "text"', "return x", "" }, "\n")
local CLEAN = table.concat({ "local x: number = 1", "return x", "" }, "\n")

local function stub(root: string, lines: { string })
    local path = `{root}/bin/luau-lsp`
    local script = { "#!/bin/sh", 'echo "$*" > "$0.args"', table.unpack(lines) }
    table.insert(script, "")
    assert(fs.write(path, table.concat(script, "\n")))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function stub_path(root: string): string
    return `{root}/bin:{os.getenv("PATH")}`
end

test("check names luau-lsp and its install line and exits 1 when it is not on PATH", function()
    -- Run with a PATH that holds no luau-lsp
    local root = support.sandbox({ ["a.luau"] = CLEAN }, {})
    local _, code, errors = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin` },
        split = true,
    })

    -- Refuse with a sentence that names the tool and how to install it
    eq(code, 1)
    eq(errors, "Tool luau-lsp not found. Install it with `dev tools install luau-lsp`.\n")
    fs.remove(root, { recursive = true })
end)

test("check passes the findings and the exit code of luau-lsp through", function()
    -- Fake a luau-lsp that logs, then reports one type error
    local root = support.sandbox({ ["a.luau"] = BAD, ["sub/b.luau"] = CLEAN }, {})
    stub(root, {
        'echo "[WARN] No definitions file provided by client" >&2',
        'echo "[INFO] Loading Luau configuration from x" >&2',
        'echo "a.luau(1,1): TypeError: Expected this to be number" >&2',
        "exit 1",
    })
    local out, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Keep the finding, drop the log lines and keep the exit code
    eq(code, 1)
    eq(out, "a.luau(1,1): TypeError: Expected this to be number\n")

    -- Hand luau-lsp the analyze command and every .luau file of the project
    local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
    eq(args, "analyze --platform=standard a.luau sub/b.luau\n")
    fs.remove(root, { recursive = true })
end)

test("check exits 0 and prints nothing when luau-lsp finds nothing", function()
    -- Fake a luau-lsp that only logs
    local root = support.sandbox({ ["a.luau"] = CLEAN }, {})
    stub(root, { 'echo "[INFO] Loading Luau configuration from x" >&2', "exit 0" })
    local out, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Pass with no output
    eq(code, 0)
    eq(out, "")
    fs.remove(root, { recursive = true })
end)

test("check leaves a path of lint-ignore out of the files it hands luau-lsp", function()
    -- Ignore the folder that holds a broken file
    local root = support.sandbox({
        ["a.luau"] = CLEAN,
        ["gen/b.luau"] = BAD,
        [".dev/lint-ignore"] = "gen/**\n",
    }, {})
    stub(root, { "exit 0" })
    local _, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Pass only the file outside it
    eq(code, 0)
    local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
    eq(args, "analyze --platform=standard a.luau\n")
    fs.remove(root, { recursive = true })
end)

test(
    "check ignores the folder of the dev alias, named in the .luaurc, when it hands files over",
    function()
        -- Fake a luau-lsp in a project whose alias is the default folder
        local root = support.sandbox({
            ["a.luau"] = CLEAN,
            [".luaurc"] = '{ "aliases": { "dev": "./.dev/types" } }',
        }, {})
        stub(root, { "exit 0" })
        local _, code = support.dev(
            root,
            { "check" },
            { env = { PATH = stub_path(root) }, split = true }
        )

        -- Hand luau-lsp the folder's glob before the files
        eq(code, 0)
        local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
        eq(args, "analyze --platform=standard --ignore .dev/types/** a.luau\n")
        fs.remove(root, { recursive = true })
    end
)

test("check ignores the folder of another dev alias without its leading dot slash", function()
    -- Fake a luau-lsp in a project whose alias names another folder
    local root = support.sandbox({
        ["a.luau"] = CLEAN,
        [".luaurc"] = '{ "aliases": { "dev": "vendor/dev" } }',
    }, {})
    stub(root, { "exit 0" })
    local _, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Hand luau-lsp that folder's glob
    eq(code, 0)
    local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
    eq(args, "analyze --platform=standard --ignore vendor/dev/** a.luau\n")
    fs.remove(root, { recursive = true })
end)

test("check says there is nothing to check and runs no luau-lsp without a .luau file", function()
    -- Run in a project that holds Lua and no Luau
    local root = support.sandbox({ ["a.lua"] = "return 1\n" }, {})
    stub(root, { "exit 1" })
    local out, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Pass without starting the analyzer
    eq(code, 0)
    eq(out, "No .luau file lies under the project root. Nothing to check.\n")
    eq(fs.exists(`{root}/bin/luau-lsp.args`), false)
    fs.remove(root, { recursive = true })
end)

test("check reports a type error of a real luau-lsp and exits 1", function()
    -- Skip on a machine without the analyzer
    if not os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Check a file whose annotation its value breaks
    local root = support.sandbox({ ["bad.luau"] = BAD }, {})
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{os.getenv("PATH")}` },
    })

    -- Name the file and the mismatch
    eq(code, 1, out)
    ok(out:find("bad.luau(1,", 1, true), out)
    ok(out:find("TypeError", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("check exits 0 on a clean project with a real luau-lsp", function()
    -- Skip on a machine without the analyzer
    if not os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Check a file that types
    local root = support.sandbox({ ["ok.luau"] = CLEAN }, {})
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{os.getenv("PATH")}` },
    })

    -- Pass with no findings
    eq(code, 0, out)
    eq(out, "")
    fs.remove(root, { recursive = true })
end)

local function consumer(source: string): string
    -- Write the dev declarations into a project that keeps them out of its file list
    local root = support.sandbox({
        [".luaurc"] = '{ "aliases": { "dev": "./.dev/types" } }',
        [".dev/lint-ignore"] = ".dev/types/**\n",
        ["use.luau"] = source,
    }, {})
    assert(require("@dev/luautypes").write(`{root}/.dev/types`))
    return root
end

test("check passes a consumer that requires dev modules with a real luau-lsp", function()
    -- Skip on a machine without the analyzer
    if not os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Require the modules whose own findings could fail the consumer
    local root = consumer(table.concat({
        'local vcs = require("@dev/vcs")',
        'local command = require("@dev/command")',
        'local standalone = require("@dev/standalone")',
        'local testing = require("@dev/testing")',
        'local testrun = require("@dev/testrun")',
        "return { vcs, command, standalone, testing, testrun }",
        "",
    }, "\n"))
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{os.getenv("PATH")}` },
    })

    -- Pass with no findings from the dev folder
    eq(code, 0, out)
    eq(out, "")
    fs.remove(root, { recursive = true })
end)

test("check names the consumer file and no dev module when a dev call is wrong", function()
    -- Skip on a machine without the analyzer
    if not os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Call os.run with a number through the dev module
    local root = consumer(table.concat({
        'local os = require("@dev/os")',
        "os.run(42)",
        "",
    }, "\n"))
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{os.getenv("PATH")}` },
    })

    -- Report the consumer file and nothing under the dev folder
    eq(code, 1, out)
    ok(out:find("use.luau(", 1, true), out)
    eq(out:find(".dev/types", 1, true), nil, out)
    fs.remove(root, { recursive = true })
end)
