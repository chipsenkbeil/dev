--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local ON_CI = { CI = "true", CI_CPUS = "" }

local function project(bats_body)
    local root = support.sandbox({
        [".dev/commands/soak.luau"] = assert(fs.read(REPO .. "/.dev/commands/soak.luau")),
        ["tests/lua/run.luau"] = 'print("ok - a case")\n',
        ["bin/nproc"] = table.concat({ "#!/bin/sh", "echo 1", "" }, "\n"),
        ["bin/bats"] = table.concat({ "#!/bin/sh", bats_body, "" }, "\n"),
    }, {})
    for _, tool in ipairs({ "nproc", "bats" }) do
        assert(os.run({ "chmod", "755", root .. "/bin/" .. tool }) == 0, "chmod failed")
    end
    return root
end

test("soak refuses to run off a ci host", function()
    local root = project("exit 0")
    local out, code = support.dev(
        root,
        { "soak" },
        { env = { CI = "", DEV_BOX_MARKER = root .. "/no-box" } }
    )
    eq(code, 1)
    ok(out:find("dev --remote soak", 1, true), out)
end)

test("soak rejects a runs count that is not a whole number of 1 or more", function()
    local root = project("exit 0")
    for _, args in ipairs({
        { "--runs", "0" },
        { "--runs", "x" },
        { "--runs" },
        { "-" },
        { "--runs=1", "junk" },
    }) do
        local argv = { "soak", table.unpack(args) }
        local out, code = support.dev(root, argv, { env = ON_CI })
        ok(code == 2, table.concat(args, " ") .. ": " .. out)
    end
end)

test("soak loops every case and reports the load of each run", function()
    local root = project('echo "ok 1 case"')
    local out, code = support.dev(root, { "soak", "--runs", "2" }, { env = ON_CI })
    eq(code, 0, out)
    ok(out:find("PASS pkg_script TERM 2/2 (1 cases) load: 2 burners, 1 cores", 1, true), out)
    ok(out:find("confirm and spin ctrl-c: 2 of 2 runs passed", 1, true), out)
    ok(out:find("0 runs failed", 1, true), out)
end)

test("soak sizes its burners from CI_CPUS when it is a whole number of 1 or more", function()
    local root = project('echo "ok 1 case"')
    local out, code = support.dev(
        root,
        { "soak", "--runs", "1" },
        { env = { CI = "true", CI_CPUS = "3" } }
    )
    eq(code, 0, out)
    ok(out:find("PASS pkg_script TERM 1/1 (1 cases) load: 6 burners, 3 cores", 1, true), out)
end)

test("soak falls back to the core count when CI_CPUS is not a whole number of 1 or more", function()
    local root = project('echo "ok 1 case"')
    for _, width in ipairs({ "0", "x", "1.5", "-2", "" }) do
        local env = { CI = "true", CI_CPUS = width }
        local out, code = support.dev(root, { "soak", "--runs", "1" }, { env = env })
        eq(code, 0, out)
        ok(out:find("load: 2 burners, 1 cores", 1, true), "CI_CPUS=" .. width .. ": " .. out)
    end
end)

test("soak fails a run whose case exits non-zero and keeps its output", function()
    local root = project('echo "not ok 1 case"; exit 1')
    local out, code = support.dev(root, { "soak", "--runs=1" }, { env = ON_CI })
    eq(code, 1)
    ok(out:find("FAIL confirm and spin ctrl-c 1/1", 1, true), out)
    ok(out:find("not ok 1 case", 1, true), out)
    ok(out:find("PASS pkg_script TERM 1/1", 1, true), out)
    ok(out:find("1 runs failed", 1, true), out)
end)

test("soak fails a run in which no case ran", function()
    local root = project("echo 1..0")
    local out, code = support.dev(root, { "soak", "--runs", "1" }, { env = ON_CI })
    eq(code, 1)
    ok(out:find("FAIL confirm and spin ctrl-c 1/1 (0 cases)", 1, true), out)
end)

local MAIN = runtime.exe

local DRIVER = table.concat({
    "set -m",
    '"$MAIN" soak --runs 1 >/dev/null 2>&1 &',
    "soak=$!",
    "n=0",
    'while [ ! -s "$GROUP" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done',
    '[ -s "$GROUP" ] || exit 2',
    'kill -TERM "$soak"',
    'wait "$soak"',
    "group=$(tr -d ' \\n' <\"$GROUP\")",
    "alive() {",
    "    ps -A -o pgid= -o stat= | awk -v g=\"$group\" '$1 == g && $2 !~ /^Z/ { found = 1 } END { exit !found }'",
    "}",
    "n=0",
    'while alive && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done',
    "if alive; then",
    '    kill -KILL -- "-$group"',
    "    exit 1",
    "fi",
    "",
}, "\n")

test("a TERM to dev alone stops the case and its busy loops", function()
    -- Make a case that records its process group and sleeps
    local root = project("")
    local group = root .. "/group"
    local case = table.concat({
        "#!/bin/sh",
        "ps -o pgid= -p $$ >%s",
        "sleep 60",
        "",
    }, "\n")
    assert(fs.write(root .. "/bin/bats", case:format(group)))

    -- Write a driver that sends TERM to dev alone and waits for the group to die
    assert(fs.write(root .. "/driver.sh", DRIVER))

    -- Run the driver
    local code = os.run({ "bash", root .. "/driver.sh" }, {
        cwd = root,
        env = {
            CI = "true",
            MAIN = MAIN,
            GROUP = group,
            DEV_SELF = runtime.exe,
            DEV_BOARD_TOKEN = "",
            PATH = root .. "/bin:" .. os.getenv("PATH"),
        },
    })
    eq(code, 0)
end)
