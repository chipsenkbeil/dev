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
    local names = function(group: string?)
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

local function step_probe(pause)
    -- Write a probe that runs a failing step of each kind with a nap that only records
    local dir = assert(fs.realpath(support.tempdir()))
    local probe = table.concat({
        'local lib = require("@dev/pkg/lib")',
        "local naps = {}",
        "local opts = { nap = function(seconds) naps[#naps + 1] = seconds end }",
        'local row = { name = "tool" }',
        'local argv = { "sh", "-c", "echo ran >>" .. arg[1] .. "; exit 7" }',
        "assert(lib.run_step(row, argv, opts, false) == 7)",
        'print("setup naps " .. #naps)',
        "assert(lib.run_step(row, argv, opts, true) == 7)",
        'print("naps " .. table.concat(naps, ","))',
        "",
    }, "\n")
    assert(fs.write(dir .. "/probe.luau", probe))

    -- Run it with the pause variable cleared or set
    local out, code = os.capture(
        { runtime.exe, "-l", dir .. "/probe.luau", dir .. "/ran" },
        { stderr = "stdout", env = { PATH = os.getenv("PATH"), DEV_TOOLS_RETRY_PAUSE = pause } }
    )
    eq(code, 0)
    local ran = fs.read(dir .. "/ran")
    fs.remove(dir, { recursive = true })
    return out, ran
end

test("the install step backs off 5 then 15 seconds and a setup step never retries", function()
    local out, ran = step_probe("")

    -- Expect the setup step to run once with no nap, then the install step to run three times
    eq(
        out,
        table.concat({
            "setup naps 0",
            "Retrying tool (attempt 2 of 3).",
            "Retrying tool (attempt 3 of 3).",
            "naps 5,15",
            "",
        }, "\n")
    )
    eq(ran, string.rep("ran\n", 4))
end)

test("DEV_TOOLS_RETRY_PAUSE replaces both pauses", function()
    local out = step_probe("0")
    ok(out:find("naps 0,0\n", 1, true), out)
end)

local MANAGER_STUB = table.concat({
    "#!/bin/sh",
    'name="$(basename "$0")"',
    'echo "$name $*" >>"$STUB_LOG"',
    'case "$*" in',
    "  update*) exit 0 ;;",
    "  -S*|install*)",
    '    [ -e "$STUB_LOG.$name" ] && exit 0',
    '    : >"$STUB_LOG.$name"',
    "    exit 1",
    "    ;;",
    "esac",
    "exit 1",
    "",
}, "\n")

local function count_lines(text, pattern)
    local count = 0
    for line in text:gmatch("[^\n]+") do
        if line:find(pattern) then
            count += 1
        end
    end
    return count
end

test("pacman, apt and dnf each retry only their install command once it fails", function()
    -- Put a stub of each manager on a private path, each failing its first install
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(dir .. "/stubs"))
    for _, name in ipairs({ "pacman", "apt-get", "dnf", "rpm", "dpkg-query" }) do
        assert(fs.write(dir .. "/stubs/" .. name, MANAGER_STUB))
        assert(os.run({ "chmod", "755", dir .. "/stubs/" .. name }) == 0, "chmod failed")
    end
    assert(fs.write(dir .. "/stubs/sudo", '#!/bin/sh\nexec "$@"\n'))
    assert(os.run({ "chmod", "755", dir .. "/stubs/sudo" }) == 0, "chmod failed")

    -- Write a probe that installs one row with each driver
    local probe = table.concat({
        'for _, name in ipairs({ "pacman", "apt", "dnf" }) do',
        '    local row = { name = name, binary = "zzz-none", package = "p" }',
        '    row.channel, row.repo = "", ""',
        '    local opts = { log_file = "", nap = function() end }',
        '    assert(require("@dev/pkg/" .. name).install(row, opts) == 0)',
        "end",
        "",
    }, "\n")
    assert(fs.write(dir .. "/probe.luau", probe))

    -- Run it
    local out, code = os.capture({ runtime.exe, "-l", dir .. "/probe.luau" }, {
        stderr = "stdout",
        env = { PATH = dir .. "/stubs:" .. os.getenv("PATH"), STUB_LOG = dir .. "/log" },
    })
    ok(code == 0, out)

    -- Expect one retry line per manager, two install runs each and a single apt update
    for _, name in ipairs({ "pacman", "apt", "dnf" }) do
        eq(count_lines(out, "^Retrying " .. name .. " %(attempt 2 of 3%)%.$"), 1, out)
    end
    ok(not out:find("attempt 3", 1, true), out)
    local log = assert(fs.read(dir .. "/log"))
    eq(count_lines(log, "^pacman %-S"), 2, log)
    eq(count_lines(log, "^apt%-get install"), 2, log)
    eq(count_lines(log, "^apt%-get update"), 1, log)
    eq(count_lines(log, "^dnf install"), 2, log)
    fs.remove(dir, { recursive = true })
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
