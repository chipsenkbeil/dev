--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local kinds = require("@dev/pkg/kinds")
local manifest = require("@dev/manifest")
local lib = require("@dev/pkg/lib")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local VARS = assert(fs.read(REPO .. "/tests/pkg/fixtures/vars.tsv"))

local function cell_of(selected, name)
    for _, row in ipairs(selected) do
        if row.name == name then
            return row.cell
        end
    end
end

local PROBE = table.concat({
    'local os = require("@dev/os")',
    'local manifest = require("@dev/manifest")',
    "local selected, err = manifest.select(manifest.parse(arg[1]), { column = tonumber(arg[2]) })",
    "if not selected then",
    '    os.stdout:write("ERR\\t", err)',
    "    return",
    "end",
    "for _, row in ipairs(selected) do",
    '    os.stdout:write(row.name, "\\t", row.cell, "\\n")',
    "end",
    "",
}, "\n")

local function select_with_env(text, column, env)
    -- Write the probe and name the variables the caller left unset
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.write(dir .. "/probe.luau", PROBE))
    local unset = {}
    for _, name in ipairs({ "FOO", "SP", "NOPE" }) do
        if env[name] == nil then
            unset[#unset + 1] = name
        end
    end

    -- Run it under the given environment
    local out = os.capture(
        { runtime.exe, "-l", dir .. "/probe.luau", text, tostring(column) },
        { env = env, unset = unset }
    )
    fs.remove(dir, { recursive = true })

    -- Return the error it reported
    local err = out:match("^ERR\t(.*)$")
    if err then
        return nil, err
    end

    -- Return the cells it printed
    local cells = {}
    for name, cell in out:gmatch("([^\t\n]*)\t([^\n]*)\n") do
        cells[name] = cell
    end
    return cells
end

local function select_all(rows, column, group)
    return manifest.select(rows, { column = column, group = group })
end

test("the driver refuses a run without --manifest", function()
    for _, sub in ipairs({ "check", "install" }) do
        local out, code = os.capture({ runtime.exe, "__pkg", sub }, { stderr = "stdout" })
        eq(code, 2)
        ok(out:find("--manifest", 1, true), out)
    end
end)

test("a quoted cell with spaces is one cell and unquoted cells split on runs of blanks", function()
    local rows = manifest.parse(table.concat({
        "name\tbinary  brew",
        "plain\tpl\tripgrep",
        'args zzz "script:/tmp/x.sh --flag value"',
        "",
    }, "\n"))
    local column = assert(manifest.column(rows, "brew"))
    local selected = assert(select_all(rows, column))
    eq(cell_of(selected, "plain"), "ripgrep")
    eq(cell_of(selected, "args"), "script:/tmp/x.sh --flag value")
end)

test("select expands variables from the environment, then the @env default", function()
    local cells = assert(select_with_env(VARS, 3, {}))
    eq(cells["bare-foo"], "bar_value")
    eq(cells["braced-foo"], "bar_value")
    eq(cells["quoted-sp"], "asdf asdf")
    eq(cells["braced-sp"], "asdf asdf")
    eq(cells["quoted-lit"], "/x --y")
    eq(cells["mid-script"], "script:bar_value")
    eq(cells["mid-copr"], "copr:p,repo:bar_value")
    eq(cells["escape"], "price$5")
    eq(cells["escape-name"], "$FOO")
    local override = assert(select_with_env(VARS, 3, { FOO = "env_wins" }))
    eq(override["bare-foo"], "env_wins")
end)

test("an undefined variable fails the whole selection and names the variable and row", function()
    local text = table.concat({
        "name binary brew",
        "nope-row x ${NOPE}",
        "fine y ripgrep",
        "",
    }, "\n")
    local selected, err = select_with_env(text, 3, {})
    eq(selected, nil)
    eq(err, "Variable ${NOPE} is undefined in row nope-row.")
end)

test("a variable in another manager's column does not fail the selection", function()
    local text = table.concat({ "name binary brew pacman", "x y ripgrep ${NOPE}", "" }, "\n")
    eq(select_with_env(text, 3, {}), { x = "ripgrep" })
    eq(select_with_env(text, 4, {}), nil)
end)

test("select keeps the rows of one group, comma lists included", function()
    local rows = manifest.parse(table.concat({
        "name binary brew groups",
        "aa a aa-f base",
        "bb b bb-f rust",
        "cc c cc-f base,rust",
        "dd d dd-f -",
        "",
    }, "\n"))
    local names = function(group)
        local out = {}
        for _, row in ipairs(assert(select_all(rows, 3, group))) do
            out[#out + 1] = row.name
        end
        return out
    end
    eq(names("base"), { "aa", "cc" })
    eq(names("rust"), { "bb", "cc" })
    eq(names("nope"), {})
    eq(names(nil), { "aa", "bb", "cc", "dd" })
end)

test("a manifest with no groups column has no groups", function()
    local rows = manifest.parse(table.concat({ "name binary brew", "aa a aa-f", "" }, "\n"))
    eq(#assert(select_all(rows, 3, "base")), 0)
end)

test(
    "route sends script, cargo and flatpak to the user and aur, copr and luarocks to third parties",
    function()
        local manager = kinds.Manager.PACMAN
        local function route(channel)
            local scope, driver = kinds.route(channel, manager)
            return { scope, driver }
        end
        eq(route("script"), { kinds.Scope.USER, "script" })
        eq(route("cargo"), { kinds.Scope.USER, "cargo" })
        eq(route("flatpak"), { kinds.Scope.USER, "flatpak" })
        eq(route("luarocks"), { kinds.Scope.THIRD_PARTY, "luarocks" })
        eq(route("aur"), { kinds.Scope.THIRD_PARTY, "pacman" })
        eq(route("copr"), { kinds.Scope.THIRD_PARTY, "pacman" })
        eq(route(""), { kinds.Scope.SYSTEM, "pacman" })
        eq(route("cask"), { kinds.Scope.SYSTEM, "pacman" })
    end
)

test("parse_cell splits the channel, package, repo and binary", function()
    local function parts(cell)
        local parsed = assert(lib.parse_cell(cell))
        return { parsed.channel, parsed.package, parsed.repo, parsed.bin }
    end
    eq(parts("ripgrep"), { "", "ripgrep", "", "" })
    eq(parts("cask:ghostty"), { "cask", "ghostty", "", "" })
    eq(parts("fd-find,bin:fdfind"), { "", "fd-find", "", "fdfind" })
    eq(
        parts("tap:browserpass,repo:amar1729/formulae"),
        { "tap", "browserpass", "amar1729/formulae", "" }
    )
    eq(parts("copr:ghostty,repo:pgdev/ghostty"), { "copr", "ghostty", "pgdev/ghostty", "" })
    eq(
        parts("tap:browserpass,repo:amar1729/formulae,bin:bpass"),
        { "tap", "browserpass", "amar1729/formulae", "bpass" }
    )
    eq(parts("aur:jjui-bin"), { "aur", "jjui-bin", "", "" })
    eq(parts("script:/tmp/x.sh --flag value"), { "script", "/tmp/x.sh --flag value", "", "" })
    eq(lib.parse_cell("-"), nil)
end)

test("valid_package accepts plain words and refuses anything that could be an option", function()
    local function valid(channel, package, repo)
        return lib.valid_package({
            channel = channel,
            package = package,
            repo = repo or "",
            bin = "",
        })
    end
    for _, good in ipairs({ "ripgrep", "fd-find", "c++", "python3.12", "@scope.pkg", "a_b" }) do
        ok(valid("", good), good)
    end
    for _, bad in ipairs({
        "-U",
        "--config=/x",
        "a b",
        "-U http://evil/x",
        "a;b",
        "$(x)",
        "",
        "a/b",
    }) do
        ok(not valid("", bad), bad)
    end
    ok(valid("copr", "ok", "pgdev/ghostty"))
    ok(not valid("copr", "ok", "a/b/c"))
    ok(valid("script", "/x/y.sh --flag"))
end)

test("route names who installs a channel and which driver handles it", function()
    local scope, driver = kinds.route("", kinds.Manager.BREW)
    eq({ scope, driver }, { kinds.Scope.SYSTEM, "brew" })
    scope, driver = kinds.route("cargo", kinds.Manager.BREW)
    eq({ scope, driver }, { kinds.Scope.USER, "cargo" })
    ok(kinds.DRIVERS.script and kinds.DRIVERS.brew and not kinds.DRIVERS.flatpak)
end)

test("groups is never a manager column and a group name never lands in a cell", function()
    -- Parse a manifest that has a groups column
    local rows = manifest.parse(table.concat({
        "name binary brew groups",
        "aa a aa-f base",
        "bb b bb-f rust",
        "cc c cc-f base,rust",
        "dd d dd-f -",
        "",
    }, "\n"))

    -- Look for manager columns
    eq(manifest.column(rows, "groups"), nil)
    eq(manifest.column(rows, "brew"), 3)

    -- Select every row and check no group name leaks into a cell
    local selected = assert(select_all(rows, 3))
    eq(#selected, 4)
    for _, row in ipairs(selected) do
        ok(not row.cell:find("base", 1, true), row.cell)
    end
end)

test("a failed logged command prints the last 20 lines of its output under the failure", function()
    -- Write a probe that logs a failing command and flushes the failure
    local dir = assert(fs.realpath(support.tempdir()))
    local probe = table.concat({
        'local lib = require("@dev/pkg/lib")',
        "local opts = { log_file = arg[1] }",
        'assert(lib.run({ "echo", "earlier" }, opts) == 0)',
        'local code = lib.run({ "sh", "-c", "seq 1 30; echo broke >&2; exit 3" }, opts)',
        "assert(code == 3)",
        'lib.failed({ name = "tool" }, "sh -c x")',
        'assert(lib.run({ "true" }, opts) == 0)',
        "lib.flush_failure()",
        "",
    }, "\n")
    assert(fs.write(dir .. "/probe.luau", probe))

    -- Run it
    local out, code = os.capture(
        { runtime.exe, "-l", dir .. "/probe.luau", dir .. "/log" },
        { stderr = "stdout" }
    )
    eq(code, 0)

    -- Expect the failure and the last 20 lines of its output
    local expected = { '  ! tool: "sh -c x" failed' }
    for i = 12, 30 do
        expected[#expected + 1] = "      " .. i
    end
    expected[#expected + 1] = "      broke"
    expected[#expected + 1] = ""
    eq(out, table.concat(expected, "\n"))
    fs.remove(dir, { recursive = true })
end)
