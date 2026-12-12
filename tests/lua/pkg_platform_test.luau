--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local SHA = string.rep("a", 64)

local BREW = table.concat({
    "#!/bin/sh",
    'echo "$*" >>"$BREW_LOG"',
    "exit 1",
    "",
}, "\n")

local MANIFEST = table.concat({
    "name binary brew pacman darwin-x86_64 groups",
    "dropped dropped-zzz brew-pkg pacman-pkg - base",
    "shipped sh brew-ship pacman-ship system:sh base",
    "missing missing-zzz brew-miss pacman-miss system:missing-zzz base",
    "pinned pinned-zzz brew-pin pacman-pin release:pinned base",
    "",
}, "\n")

local function executable(path, text)
    assert(fs.write(path, text))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox(manifest)
    -- Put the stub package tools on a private path
    local dir = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(dir .. "/stubs"))
    executable(dir .. "/stubs/brew", BREW)
    executable(dir .. "/stubs/pacman", table.concat({ "#!/bin/sh", "exit 1", "" }, "\n"))

    -- Write the manifest and the pinned release
    assert(fs.write(dir .. "/tools.tsv", manifest or MANIFEST))
    assert(fs.write(
        dir .. "/releases.tsv",
        table.concat({
            "name version sha256 url path",
            "pinned 1.0 " .. SHA .. " https://example.test/pinned-${version} -",
            "",
        }, "\n")
    ))
    return dir
end

local function run(dir, kernel, arch, args)
    local argv = { runtime.exe, "__pkg", table.unpack(args) }
    argv[#argv + 1] = "--manifest"
    argv[#argv + 1] = dir .. "/tools.tsv"
    return os.capture(argv, {
        stderr = "stdout",
        env = {
            PATH = dir .. "/stubs:" .. os.getenv("PATH"),
            DEV_HOST_KERNEL = kernel,
            DEV_HOST_ARCH = arch,
            BREW_LOG = dir .. "/brew.log",
            DEV_TOOLS_BIN = dir .. "/bin",
            DEV_TOOLS_RETRY_PAUSE = "0",
        },
    })
end

test("Darwin x86_64 reads its own column and never calls brew", function()
    local dir = sandbox()
    local out, code = run(dir, "Darwin", "x86_64", { "install", "--dry-run" })
    eq(code, 0)
    ok(out:find("shipped installed outside dev tools", 1, true), out)
    ok(out:find("pinned (dry-run)", 1, true), out)
    ok(not out:find("brew-", 1, true), out)
    ok(not fs.exists(dir .. "/brew.log"), "brew must not run")
    fs.remove(dir, { recursive = true })
end)

test("a dash cell is skipped by install and check, and a system cell is only probed", function()
    local dir = sandbox()
    local out, code = run(dir, "Darwin", "x86_64", { "check" })
    eq(code, 1)
    ok(out:find("[x] shipped", 1, true), out)
    ok(out:find("[ ] missing", 1, true), out)
    ok(not out:find("dropped", 1, true), out)
    out, code = run(dir, "Darwin", "x86_64", { "install", "--dry-run" })
    ok(not out:find("dropped", 1, true), out)
    ok(out:find("= missing installed outside dev tools", 1, true), out)
    fs.remove(dir, { recursive = true })
end)

test("a bare package in the darwin-x86_64 column is an error naming the row", function()
    -- Install from a manifest whose darwin cell is a bare package
    local dir = sandbox(table.concat({
        "name binary brew darwin-x86_64 groups",
        "bare-row bare-zzz brew-bare ripgrep base",
        "",
    }, "\n"))
    local out, code = run(dir, "Darwin", "x86_64", { "install", "--dry-run" })
    eq(code, 1)
    ok(out:find("! bare-row: a darwin-x86_64 cell takes", 1, true), out)

    -- Check the same manifest
    out, code = run(dir, "Darwin", "x86_64", { "check" })
    eq(code, 1)
    ok(out:find("[ ] bare-row", 1, true), out)

    -- Confirm brew never ran
    ok(not fs.exists(dir .. "/brew.log"), "brew must not run")
    fs.remove(dir, { recursive = true })
end)

local TAP_MANIFEST = table.concat({
    "name binary brew groups",
    "tapped tapped-zzz tap:tapped-pkg,repo:owner/formulae base",
    "bare bare-zzz bare-pkg base",
    "casked casked-zzz cask:casked-pkg base",
    "",
}, "\n")

local function tap_sandbox(present, trust_fails)
    -- Stub a brew that logs the commands that change state with the ask setting
    local dir = sandbox(TAP_MANIFEST)
    executable(
        dir .. "/stubs/brew",
        table.concat({
            "#!/bin/sh",
            'case "$1" in',
            '  list) [ -e "$BREW_LOG.present" ]; exit $? ;;',
            "  info) exit 1 ;;",
            "esac",
            'echo "$* ask=$HOMEBREW_NO_ASK" >>"$BREW_LOG"',
            '[ "$1" = trust ] && [ -e "$BREW_LOG.trustfail" ] && exit 1',
            "exit 0",
            "",
        }, "\n")
    )
    if present then
        assert(fs.write(dir .. "/brew.log.present", ""))
    end
    if trust_fails then
        assert(fs.write(dir .. "/brew.log.trustfail", ""))
    end
    return dir
end

test("a tap row trusts its formula between the tap and the install", function()
    -- Install the three rows with brew listing nothing
    local dir = tap_sandbox(false)
    local _, code = run(dir, "Darwin", "arm64", { "install" })
    eq(code, 0)

    -- Check only the tap row runs a trust and every spawn carries the ask setting
    eq(
        fs.read(dir .. "/brew.log"),
        table.concat({
            "tap owner/formulae ask=1",
            "trust --formula owner/formulae/tapped-pkg ask=1",
            "install tapped-pkg ask=1",
            "install bare-pkg ask=1",
            "install --cask casked-pkg ask=1",
            "",
        }, "\n")
    )
    fs.remove(dir, { recursive = true })
end)

test("a forced reinstall of a tap row trusts before it reinstalls", function()
    -- Reinstall the three rows with brew listing every package
    local dir = tap_sandbox(true)
    local _, code =
        run(dir, "Darwin", "arm64", { "install", "--force", "tapped", "bare", "casked" })
    eq(code, 0)

    -- Check the trust still follows the tap and precedes the reinstall
    eq(
        fs.read(dir .. "/brew.log"),
        table.concat({
            "tap owner/formulae ask=1",
            "trust --formula owner/formulae/tapped-pkg ask=1",
            "reinstall tapped-pkg ask=1",
            "reinstall bare-pkg ask=1",
            "reinstall --cask casked-pkg ask=1",
            "",
        }, "\n")
    )
    fs.remove(dir, { recursive = true })
end)

test("a failed trust stops the tap row before its install", function()
    -- Install the tap row with a brew that refuses the trust
    local dir = tap_sandbox(false, true)
    local out, code = run(dir, "Darwin", "arm64", { "install", "tapped" })
    eq(code, 1)

    -- Check the row is reported failed and the install never ran
    ok(out:find("brew trust --formula owner/formulae/tapped-pkg", 1, true), out)
    eq(
        fs.read(dir .. "/brew.log"),
        "tap owner/formulae ask=1\ntrust --formula owner/formulae/tapped-pkg ask=1\n"
    )
    fs.remove(dir, { recursive = true })
end)

local FLAKY_MANIFEST = table.concat({
    "name binary brew groups",
    "flaky flaky-zzz flaky-pkg base",
    "",
}, "\n")

local function flaky_sandbox(failures)
    -- Stub a brew whose install fails for its first runs, as many as the fails file says
    local dir = sandbox(FLAKY_MANIFEST)
    executable(
        dir .. "/stubs/brew",
        table.concat({
            "#!/bin/sh",
            '[ "$1" != list ] || exit 1',
            'echo "$*" >>"$BREW_LOG"',
            '[ "$(wc -l <"$BREW_LOG")" -gt "$(cat "$BREW_LOG.fails")" ]',
            "",
        }, "\n")
    )
    assert(fs.write(dir .. "/brew.log.fails", tostring(failures)))
    return dir
end

test("an install that fails once is retried, prints one Retrying line and succeeds", function()
    -- Install a row whose first install fails
    local dir = flaky_sandbox(1)
    local out, code = run(dir, "Darwin", "arm64", { "install" })
    eq(code, 0)

    -- Check the one retry line and that the install ran twice
    ok(out:find("Retrying flaky (attempt 2 of 3).\n", 1, true), out)
    ok(not out:find("attempt 3", 1, true), out)
    ok(not out:find("install failed", 1, true), out)
    eq(fs.read(dir .. "/brew.log"), "install flaky-pkg\ninstall flaky-pkg\n")
    fs.remove(dir, { recursive = true })
end)

test("an install that fails every try runs three times and then reports install failed", function()
    local dir = flaky_sandbox(99)
    local out, code = run(dir, "Darwin", "arm64", { "install" })
    eq(code, 1)

    -- Check both retry lines, the failure report and the three runs
    ok(out:find("Retrying flaky (attempt 2 of 3).\n", 1, true), out)
    ok(out:find("Retrying flaky (attempt 3 of 3).\n", 1, true), out)
    ok(out:find('! flaky: "brew install flaky-pkg" failed', 1, true), out)
    ok(out:find("install failed: flaky", 1, true), out)
    eq(fs.read(dir .. "/brew.log"), string.rep("install flaky-pkg\n", 3))
    fs.remove(dir, { recursive = true })
end)

test("a dry run lists the trust line between the tap and the install", function()
    -- Dry run the tap row only
    local dir = tap_sandbox(false)
    local out, code = run(dir, "Darwin", "arm64", { "install", "--dry-run", "tapped" })
    eq(code, 0)

    -- Check the order of the printed lines and that brew never ran
    local tap = assert(out:find("brew tap owner/formulae", 1, true), out)
    local trust = assert(out:find("brew trust --formula owner/formulae/tapped-pkg", 1, true), out)
    local install = assert(out:find("brew install tapped-pkg", 1, true), out)
    ok(tap < trust and trust < install, out)
    ok(not fs.exists(dir .. "/brew.log"), "brew must not run")
    fs.remove(dir, { recursive = true })
end)

test("Apple Silicon still reads the brew column", function()
    local dir = sandbox()
    local out, code = run(dir, "Darwin", "arm64", { "check" })
    eq(code, 1)
    ok(fs.exists(dir .. "/brew.log"), "brew must run")
    ok(out:find("[ ] dropped", 1, true), out)
    fs.remove(dir, { recursive = true })
end)

test("Linux still reads its own manager column", function()
    local dir = sandbox()
    local out = run(dir, "Linux", "x86_64", { "install", "--dry-run" })
    ok(out:find("pacman-pkg", 1, true), out)
    ok(not out:find("brew-", 1, true), out)
    ok(not fs.exists(dir .. "/brew.log"), "brew must not run")
    fs.remove(dir, { recursive = true })
end)

test("Linux with only apt-get reads the apt column", function()
    -- Make a manifest with an apt column
    local dir = sandbox(table.concat({
        "name binary apt pacman groups",
        "fresh fresh-zzz apt-fresh pacman-fresh base",
        "present present-zzz apt-present pacman-present base",
        "pinned pinned-zzz release:pinned pacman-pin base",
        "dropped dropped-zzz - pacman-drop base",
        "",
    }, "\n"))

    -- Leave apt-get as the only package manager
    assert(os.run({ "rm", dir .. "/stubs/pacman", dir .. "/stubs/brew" }) == 0, "rm failed")
    executable(
        dir .. "/stubs/dpkg-query",
        table.concat({
            "#!/bin/sh",
            'case "$4" in apt-present) echo "install ok installed" ;; *) exit 1 ;; esac',
            "",
        }, "\n")
    )
    executable(dir .. "/stubs/apt-get", table.concat({ "#!/bin/sh", "exit 0", "" }, "\n"))
    assert(fs.mkdir(dir .. "/sys"))
    assert(os.run({ "ln", "-s", "/bin/sh", dir .. "/sys/sh" }) == 0, "ln failed")

    -- Install in a dry run on Linux
    local out, code = os.capture({
        runtime.exe,
        "__pkg",
        "install",
        "--dry-run",
        "--manifest",
        dir .. "/tools.tsv",
    }, {
        stderr = "stdout",
        env = {
            PATH = dir .. "/stubs:" .. dir .. "/sys",
            DEV_HOST_KERNEL = "Linux",
            DEV_HOST_ARCH = "x86_64",
            DEV_TOOLS_BIN = dir .. "/bin",
        },
    })
    eq(code, 0)

    -- Check the plan updates once and installs only the missing package
    local _, updates = out:gsub("apt%-get update", "")
    eq(updates, 1)
    ok(out:find("apt-get install -y -- apt-fresh", 1, true), out)
    ok(out:find("present already installed via apt", 1, true), out)
    ok(not out:find("pacman", 1, true), out)
    ok(out:find("pinned (dry-run):", 1, true), out)
    fs.remove(dir, { recursive = true })
end)

test("an unknown kernel has no package manager to use", function()
    local dir = sandbox()
    for _, command in ipairs({ "check", "install" }) do
        local out, code = run(dir, "Plan9", "x86_64", { command })
        eq(code, 1)
        eq(out, "No supported package manager is detected on this OS.\n")
    end
    fs.remove(dir, { recursive = true })
end)

test("a manifest without the manager column names the column", function()
    local dir = sandbox(table.concat({ "name binary groups", "sh sh base", "" }, "\n"))
    local out, code = run(dir, "Darwin", "arm64", { "check" })
    eq(code, 1)
    eq(out, 'Manager column "brew" not found in ' .. dir .. "/tools.tsv header.\n")
    fs.remove(dir, { recursive = true })
end)

test("a malformed manifest stops check and install with the reason and the path", function()
    local cases = {
        {
            table.concat({ "name binary brew", "a a a", "b b", "" }, "\n"),
            "line 3: the row has 2 cells and the header has 3",
        },
        {
            table.concat({ "name binary brew", "a a a extra", "" }, "\n"),
            "line 2: the row has 4 cells and the header has 3",
        },
        {
            table.concat({ "name binary brew brew", "a a a a", "" }, "\n"),
            'line 1: the header names column "brew" twice',
        },
    }
    for _, case in ipairs(cases) do
        local dir = sandbox(case[1])
        for _, command in ipairs({ "check", "install" }) do
            local out, code = run(dir, "Darwin", "arm64", { command })
            eq(code, 1)
            eq(out, dir .. "/tools.tsv: " .. case[2] .. "\n")
        end
        fs.remove(dir, { recursive = true })
    end
end)

test("a channel with no driver module fails its row", function()
    local dir = sandbox(table.concat({
        "name binary brew groups",
        "widget widget-zzz flatpak:org.widget base",
        "",
    }, "\n"))
    local out, code = run(dir, "Darwin", "arm64", { "install", "--scope", "user" })
    eq(code, 1)
    ok(out:find("No driver named flatpak.\n", 1, true), out)
    fs.remove(dir, { recursive = true })
end)
