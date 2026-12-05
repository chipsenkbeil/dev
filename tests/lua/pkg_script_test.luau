--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local runtime = require("@dev/runtime")
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local MODULES = REPO .. "/luau"

local DRIVE = table.concat({
    'local os = require("@dev/os")',
    'local driver = require("@dev/pkg/" .. arg[2])',
    "local row = { name = arg[3], binary = arg[4], package = arg[5], channel = arg[6], repo = arg[7] }",
    'local opts = { dry_run = arg[8] == "1", force = arg[9] == "1", log_file = "" }',
    "os.stdout:flush()",
    "os.exit(driver[arg[10]](row, opts))",
    "",
}, "\n")

local function sandbox()
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.write(dir .. "/drive.luau", DRIVE))
    return dir
end

local function drive(dir, spec)
    local argv = {
        runtime.exe,
        "-l",
        dir .. "/drive.luau",
        MODULES,
        spec.driver,
        spec.name or "tool",
        spec.binary or "zzz-no-such-binary",
        spec.package,
        spec.channel or "",
        spec.repo or "",
        spec.dry_run and "1" or "0",
        spec.force and "1" or "0",
        spec.fn or "install",
    }
    return os.capture(argv, { stderr = "stdout", env = spec.env })
end

local function script_row(dir, source, args, extra)
    local spec = { driver = "script", channel = "script", package = source .. (args or "") }
    for key, value in pairs(extra or {}) do
        spec[key] = value
    end
    return drive(dir, spec)
end

local function write_executable(path, text)
    assert(fs.write(path, text))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

test("a script argument that looks like a command substitution is one argv word", function()
    local dir = sandbox()
    local out = dir .. "/out"
    write_executable(dir .. "/args.sh", 'printf "%s|" "$#" "$@" >"' .. out .. '"\n')
    local hostile = "$(>" .. dir .. "/PWNED)"
    local _, code = script_row(dir, dir .. "/args.sh", " " .. hostile)
    eq(code, 0)
    ok(not fs.exists(dir .. "/PWNED"), "the argument must not run")
    eq(fs.read(out), "1|" .. hostile .. "|")
    fs.remove(dir, { recursive = true })
end)

test("a script argument with a space splits into words and still runs nothing", function()
    local dir = sandbox()
    local out = dir .. "/out"
    write_executable(dir .. "/args.sh", 'printf "%s|" "$#" "$@" >"' .. out .. '"\n')
    local _, code = script_row(dir, dir .. "/args.sh", " $(touch " .. dir .. "/PWNED)")
    eq(code, 0)
    ok(not fs.exists(dir .. "/PWNED"), "the argument must not run")
    eq(fs.read(out), "2|$(touch|" .. dir .. "/PWNED)|")
    fs.remove(dir, { recursive = true })
end)

test("a .lua source runs under dev -l with dev's modules available", function()
    local dir = sandbox()
    local out = dir .. "/out"
    assert(fs.write(
        dir .. "/x.lua",
        table.concat({
            'local lib = require("@dev/pkg/lib")',
            'local os = require("@dev/os")',
            'assert(require("@dev/fs").write("'
                .. out
                .. '", type(lib.parse_cell) .. "|" .. table.concat(arg, ",") .. "|" .. os.getenv("PKG_FORCE")))',
            "",
        }, "\n")
    ))
    local _, code = script_row(dir, dir .. "/x.lua", " a b")
    eq(code, 0)
    eq(fs.read(out), "function|a,b|0")
    fs.remove(dir, { recursive = true })
end)

test("any other source runs under bash", function()
    local dir = sandbox()
    local out = dir .. "/out"
    assert(fs.write(dir .. "/x.sh", 'printf "%s|%s" "$0" "$*" >"' .. out .. '"\n'))
    local _, code = script_row(dir, dir .. "/x.sh", " a b")
    eq(code, 0)
    eq(fs.read(out), dir .. "/x.sh|a b")
    fs.remove(dir, { recursive = true })
end)

test("a file:// source is copied and runs like a downloaded one", function()
    -- Write a script that records its arguments
    local dir = sandbox()
    local out = dir .. "/out"
    assert(fs.write(dir .. "/x.sh", 'printf "%s" "$*" >"' .. out .. '"\n'))

    -- Run a file:// source and see its arguments arrive
    local _, code = script_row(dir, "file://" .. dir .. "/x.sh", " a b")
    eq(code, 0)
    eq(fs.read(out), "a b")

    -- Run a file:// source that does not exist and see the failure
    local missing = script_row(dir, "file://" .. dir .. "/none.sh")
    ok(missing:find("failed to download file://" .. dir .. "/none.sh", 1, true), missing)
    fs.remove(dir, { recursive = true })
end)

test("the dry run prints dev -l for a .lua source and bash for the rest", function()
    -- Print the plan for a local lua source
    local dir = sandbox()
    local lua = script_row(dir, "/x/y.lua", " --flag", { dry_run = true })
    eq(lua, table.concat({ "  + tool (dry-run):", "      dev -l /x/y.lua --flag", "" }, "\n"))

    -- Print the plan for a local shell source
    local sh = script_row(dir, "/x/y.sh", " --flag", { dry_run = true })
    eq(sh, table.concat({ "  + tool (dry-run):", "      bash /x/y.sh --flag", "" }, "\n"))

    -- Print the plan for a remote lua source
    local remote = script_row(dir, "https://h/x.lua", " --flag", { dry_run = true })
    eq(
        remote,
        table.concat({
            "  + tool (dry-run):",
            "      download https://h/x.lua to /tmp/tool-install.lua && dev -l /tmp/tool-install.lua --flag",
            "",
        }, "\n")
    )

    -- Print the plan for a remote shell source
    local shell_remote = script_row(dir, "https://h/x.sh", nil, { dry_run = true })
    eq(
        shell_remote,
        table.concat({
            "  + tool (dry-run):",
            "      download https://h/x.sh to /tmp/tool-install.sh && bash /tmp/tool-install.sh",
            "",
        }, "\n")
    )
    fs.remove(dir, { recursive = true })
end)

test("a script whose binary is on PATH is skipped unless forced", function()
    -- Write a script that records the force flag
    local dir = sandbox()
    local out = dir .. "/out"
    assert(fs.write(dir .. "/x.sh", 'printf "%s" "$PKG_FORCE" >"' .. out .. '"\n'))

    -- Run it unforced and see it skipped
    local skipped = script_row(dir, dir .. "/x.sh", nil, { binary = "sh" })
    eq(skipped, "  = tool already on PATH, skipping\n")
    ok(not fs.exists(out))

    -- Run it forced and see it run
    script_row(dir, dir .. "/x.sh", nil, { binary = "sh", force = true })
    eq(fs.read(out), "1")
    fs.remove(dir, { recursive = true })
end)

test("the pacman driver renders an aur install and refuses an unknown channel", function()
    -- Plan an aur package in a dry run
    local dir = sandbox()
    local spec = { driver = "pacman", package = "zzz-no-aur", dry_run = true, channel = "aur" }

    -- Render an aur install
    local out, code = drive(dir, spec)
    eq(code, 0)
    ok(out:find("aur.archlinux.org/zzz-no-aur.git", 1, true), out)
    ok(out:find("makepkg -si --noconfirm", 1, true), out)

    -- Refuse an unknown channel
    spec.channel = "bogus"
    out, code = drive(dir, spec)
    eq(code, 1)
    ok(out:find('unknown pacman channel "bogus"', 1, true), out)
    fs.remove(dir, { recursive = true })
end)

local LINE = "aurbuild ALL=(root) NOPASSWD: /usr/bin/pacman"

local function guarded(dir, build)
    local pacman = require("@dev/pkg/pacman")
    return pacman.guarded_build(dir .. "/99-aurbuild", LINE, build)
end

test(
    "the sudoers drop-in exists, mode 0440, only while the build runs and is gone after success",
    function()
        local dir = sandbox()
        local seen = dir .. "/seen"
        local build = {
            "sh",
            "-c",
            'cat "$1" >"$2"; ls -l "$1" | cut -c1-10 >>"$2"',
            "sh",
            dir .. "/99-aurbuild",
            seen,
        }
        eq(os.run(guarded(dir, build)), 0)
        eq(fs.read(seen), table.concat({ LINE, "-r--r-----", "" }, "\n"))
        ok(not fs.exists(dir .. "/99-aurbuild"), "the drop-in must be removed")
        fs.remove(dir, { recursive = true })
    end
)

test("the sudoers drop-in is gone and the build's status is kept after a failed build", function()
    local dir = sandbox()
    eq(os.run(guarded(dir, { "sh", "-c", "exit 7" })), 7)
    ok(not fs.exists(dir .. "/99-aurbuild"), "the drop-in must be removed")
    fs.remove(dir, { recursive = true })
end)

test("the sudoers drop-in is gone and the build stops when the wrapper gets TERM", function()
    -- Write a driver that starts the guarded build and sends it TERM
    local dir = sandbox()
    local pid = dir .. "/pid"
    local build = { "sh", "-c", 'echo $$ >"$1"; exec sleep 30', "sh", pid }
    local driver = table.concat({
        'wrapper_pid=; "$@" & wrapper_pid=$!',
        'n=0; while [ ! -s "$PIDFILE" ] && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done',
        "kill -TERM $wrapper_pid",
        "wait $wrapper_pid",
        "",
    }, "\n")
    assert(fs.write(dir .. "/driver.sh", driver))

    -- Run it and see the wrapper die of TERM and clean up
    local argv = { "bash", dir .. "/driver.sh", table.unpack(guarded(dir, build)) }
    local code = os.run(argv, { env = { PIDFILE = pid } })
    eq(code, 143)
    ok(not fs.exists(dir .. "/99-aurbuild"), "the drop-in must be removed")

    -- Check the build process stopped
    local child = assert(fs.read(pid)):gsub("%s+", "")
    ok(os.run({ "sh", "-c", 'kill -0 "$1" 2>/dev/null', "sh", child }) ~= 0, "the build must stop")
    fs.remove(dir, { recursive = true })
end)

test("the sudoers path and line reach the wrapper as arguments, not script text", function()
    local dir = sandbox()
    local hostile = dir .. "/x'; touch " .. dir .. "/PWNED; '"
    local pacman = require("@dev/pkg/pacman")
    local argv = pacman.guarded_build(hostile, "$(touch " .. dir .. "/PWNED2)", { "true" })
    eq(os.run(argv, { stderr = "null" }), 1)
    ok(not fs.exists(dir .. "/PWNED") and not fs.exists(dir .. "/PWNED2"), "nothing may run")
    fs.remove(dir, { recursive = true })
end)
