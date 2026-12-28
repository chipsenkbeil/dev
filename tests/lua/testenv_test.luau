--!nonstrict
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local testenv = require("@dev/testenv")
local os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")

local PRELUDE = table.concat({
    'local t = require("@dev/testing")',
    'local testenv = require("@dev/testenv")',
    'local fs = require("@dev/fs")',
    "local function make(opts)",
    "    local dir = testenv.tempdir(opts)",
    '    assert(fs.mkdir(dir .. "/sub/deep", { parents = true }))',
    '    assert(fs.write(dir .. "/sub/deep/file", "x"))',
    '    print("DIR " .. dir)',
    "    return dir",
    "end",
}, "\n")

local function run_script(lines, env)
    local dir = assert(fs.realpath(testenv.tempdir()))
    local script = dir .. "/cases.luau"
    local errfile = dir .. "/stderr"
    local text = table.concat({
        PRELUDE,
        table.concat(lines, "\n"),
        'local failed = require("@dev/testrun").execute(0)',
        'require("@dev/os").exit(failed == 0 and 0 or 1)',
        "",
    }, "\n")
    assert(fs.write(script, text))
    local unset = if env and env.DEV_TEST_KEEP then {} else { "DEV_TEST_KEEP" }
    local out, code = os.capture(
        { runtime.exe, "-l", script },
        { env = env, unset = unset, stderr = errfile }
    )
    local made = {}
    for path in out:gmatch("DIR (%S+)") do
        made[#made + 1] = path
    end
    return made, code, fs.read(errfile) or "", out
end

test("tempdir dirs are removed after a passing and a failing case", function()
    -- Run one passing and one failing case that each fill a dir
    local made, code = run_script({
        't.test("passes", function() make() end)',
        't.test("fails", function() make(); error("boom") end)',
    })

    -- Check both dirs were made and are gone
    eq(code, 1)
    eq(#made, 2)
    for _, path in ipairs(made) do
        ok(not fs.is_dir(path), `{path} was left behind`)
    end
end)

test("dev test keep keeps the dirs and names them on stderr when set to 1", function()
    -- Run a case that fills a dir with the variable set
    local made, code, err = run_script({
        't.test("passes", function() make() end)',
    }, { DEV_TEST_KEEP = "1" })

    -- Read the outcome, then remove the kept dir before asserting
    local kept = #made == 1 and fs.is_dir(made[1])
    local named = #made == 1 and err:find(made[1], 1, true) ~= nil
    for _, path in ipairs(made) do
        fs.remove(path, { recursive = true })
    end

    -- Check the dir stayed and its path was printed
    eq(code, 0)
    ok(kept, "the kept dir was removed")
    ok(named, `stderr names no kept path: {err}`)
end)

test("dev test keep set to 0 still removes the dirs", function()
    -- Run a case that fills a dir with the variable set to 0
    local made, code = run_script({
        't.test("passes", function() make() end)',
    }, { DEV_TEST_KEEP = "0" })

    -- Check the dir is gone
    eq(code, 0)
    eq(#made, 1)
    ok(not fs.is_dir(made[1]), `{made[1]} was left behind`)
end)

test("a suite dir outlives the case that made it and is removed when the suite ends", function()
    -- Make a suite dir in a case that fails, then look for it in a later case
    local made, code, _, out = run_script({
        "local shared",
        't.test("makes", function() shared = make({ suite = true }); error("boom") end)',
        't.test("reads", function() print("ALIVE " .. tostring(fs.is_dir(shared))) end)',
    })

    -- Check the later case saw the dir and the suite end removed it
    eq(code, 1)
    eq(#made, 1)
    ok(out:find("ALIVE true", 1, true) ~= nil, `the suite dir was gone in a later case: {out}`)
    ok(not fs.is_dir(made[1]), `{made[1]} was left behind`)
end)

test("a suite dir stays when dev test keep is 1", function()
    -- Make a suite dir with the variable set
    local made, code, err = run_script({
        't.test("makes", function() make({ suite = true }) end)',
    }, { DEV_TEST_KEEP = "1" })

    -- Read the outcome, then remove the kept dir before asserting
    local kept = #made == 1 and fs.is_dir(made[1])
    local named = #made == 1 and err:find(made[1], 1, true) ~= nil
    for _, path in ipairs(made) do
        fs.remove(path, { recursive = true })
    end

    -- Check the dir stayed and its path was printed
    eq(code, 0)
    ok(kept, "the kept suite dir was removed")
    ok(named, `stderr names no kept path: {err}`)
end)

test("a dir made at module load lives until the suite ends", function()
    -- Make a dir at load time and look for it in two cases
    local made, code, _, out = run_script({
        "local loaded = make()",
        't.test("first", function() print("ALIVE " .. tostring(fs.is_dir(loaded))) end)',
        't.test("second", function() print("ALIVE " .. tostring(fs.is_dir(loaded))) end)',
    })

    -- Check both cases saw it and the suite end removed it
    eq(code, 0)
    eq(#made, 1)
    local _, alive = out:gsub("ALIVE true", "")
    eq(alive, 2)
    ok(not fs.is_dir(made[1]), `{made[1]} was left behind`)
end)

test("a dir already gone is not an error", function()
    -- Run a case that makes a dir and removes it itself
    local made, code = run_script({
        't.test("removes its own", function()',
        "    local dir = make()",
        "    assert(fs.remove(dir, { recursive = true }))",
        "end)",
        't.test("runs after", function() make() end)',
    })

    -- Check the suite passed and the later case's dir is gone too
    eq(code, 0)
    eq(#made, 2)
    ok(not fs.is_dir(made[2]), `{made[2]} was left behind`)
end)
