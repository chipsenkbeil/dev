--!strict
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local testing = require("@dev/testing")
local support = require("./support")

local BAD = table.concat({ 'local x: number = "text"', "return x", "" }, "\n")
local CLEAN = table.concat({ "local x: number = 1", "return x", "" }, "\n")

local function stub(root: string, lines: { string })
    local path = `{root}/bin/luau-lsp`
    local script = { "#!/bin/sh", 'echo "$*" > "$0.args"', table.unpack(lines) }
    table.insert(script, "")
    assert(fs.write(path, table.concat(script, "\n")))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function stub_path(root: string): string
    return `{root}/bin:{dev_os.getenv("PATH")}`
end

testing.test(
    "check names luau-lsp and its install line and exits 1 when it is not on PATH",
    function()
        -- Run with a PATH that holds no luau-lsp
        local root = support.sandbox({ ["a.luau"] = CLEAN }, {})
        local _, code, errors = support.dev(root, { "check" }, {
            env = { PATH = `{root}/bin` },
            split = true,
        })

        -- Refuse with a sentence that names the tool and how to install it
        testing.eq(code, 1)
        testing.eq(
            errors,
            "Tool luau-lsp not found. Install it with `dev tools install luau-lsp`.\n"
        )
        fs.remove(root, { recursive = true })
    end
)

testing.test("check passes the findings and the exit code of luau-lsp through", function()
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
    testing.eq(code, 1)
    testing.eq(out, "a.luau(1,1): TypeError: Expected this to be number\n")

    -- Hand luau-lsp the analyze command and every .luau file of the project
    local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
    testing.eq(args, "analyze --platform=standard a.luau sub/b.luau\n")
    fs.remove(root, { recursive = true })
end)

testing.test("check exits 0 and prints nothing when luau-lsp finds nothing", function()
    -- Fake a luau-lsp that only logs
    local root = support.sandbox({ ["a.luau"] = CLEAN }, {})
    stub(root, { 'echo "[INFO] Loading Luau configuration from x" >&2', "exit 0" })
    local out, code = support.dev(
        root,
        { "check" },
        { env = { PATH = stub_path(root) }, split = true }
    )

    -- Pass with no output
    testing.eq(code, 0)
    testing.eq(out, "")
    fs.remove(root, { recursive = true })
end)

testing.test("check leaves a path of lint-ignore out of the files it hands luau-lsp", function()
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
    testing.eq(code, 0)
    local args = assert(fs.read(`{root}/bin/luau-lsp.args`))
    testing.eq(args, "analyze --platform=standard a.luau\n")
    fs.remove(root, { recursive = true })
end)

testing.test(
    "check says there is nothing to check and runs no luau-lsp without a .luau file",
    function()
        -- Run in a project that holds Lua and no Luau
        local root = support.sandbox({ ["a.lua"] = "return 1\n" }, {})
        stub(root, { "exit 1" })
        local out, code = support.dev(
            root,
            { "check" },
            { env = { PATH = stub_path(root) }, split = true }
        )

        -- Pass without starting the analyzer
        testing.eq(code, 0)
        testing.eq(out, "No .luau file lies under the project root. Nothing to check.\n")
        testing.eq(fs.exists(`{root}/bin/luau-lsp.args`), false)
        fs.remove(root, { recursive = true })
    end
)

testing.test("check reports a type error of a real luau-lsp and exits 1", function()
    -- Skip on a machine without the analyzer
    if not dev_os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Check a file whose annotation its value breaks
    local root = support.sandbox({ ["bad.luau"] = BAD }, {})
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{dev_os.getenv("PATH")}` },
    })

    -- Name the file and the mismatch
    testing.eq(code, 1, out)
    testing.ok(out:find("bad.luau(1,", 1, true), out)
    testing.ok(out:find("TypeError", 1, true), out)
    fs.remove(root, { recursive = true })
end)

testing.test("check exits 0 on a clean project with a real luau-lsp", function()
    -- Skip on a machine without the analyzer
    if not dev_os.which("luau-lsp") then
        testing.skip("the real analysis needs luau-lsp on PATH")
    end

    -- Check a file that types
    local root = support.sandbox({ ["ok.luau"] = CLEAN }, {})
    local out, code = support.dev(root, { "check" }, {
        env = { PATH = `{root}/bin:{dev_os.getenv("PATH")}` },
    })

    -- Pass with no findings
    testing.eq(code, 0, out)
    testing.eq(out, "")
    fs.remove(root, { recursive = true })
end)
