--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local testenv = require("@dev/testenv")
local dev_os = require("@dev/os")
local dev_project = require("@dev/project")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")

local ENV = { CI = "true", DEV_REMOTE = "0" }
local VARS_PROBE = table.concat({
    "        local names = {}",
    '        for name in pairs(require("@dev/os").vars()) do',
    "            names[#names + 1] = name",
    "        end",
    "        table.sort(names)",
    '        print(table.concat(names, " "))',
    "        return 0",
}, "\n")
local TEST_COMMAND = table.concat({
    'local dev_command = require("@dev/command")',
    "return dev_command({",
    '    summary = "Run the tests",',
    "    run = function(_, _, ctx)",
    '        return require("@dev/testrun").run(ctx.root)',
    "    end,",
    "})",
    "",
}, "\n")
local TEST_HEADER = 'local t = require("@dev/testing")\n'

local function project(tests)
    local root = assert(fs.realpath(testenv.project()))
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    assert(fs.write(root .. "/.dev/commands/test.luau", TEST_COMMAND))
    if tests then
        assert(fs.mkdir(root .. "/.dev/tests", { parents = true }))
        for name, body in pairs(tests) do
            assert(fs.write(root .. "/.dev/tests/" .. name, TEST_HEADER .. body))
        end
    end
    return root
end

local function run(root)
    return testenv.command(root, { "test" }, { env = ENV })
end

testing.test("a passing .dev/tests file runs and dev test exits 0", function()
    local root = project({ ["a_test.luau"] = 't.test("adds", function() t.eq(1 + 1, 2) end)\n' })
    local out, code, err = run(root)
    testing.eq(code, 0, err)
    testing.ok(out:find("ok - adds", 1, true), out)
end)

testing.test("a failing case prints not ok with its message and dev test exits 1", function()
    local root = project({
        ["a_test.luau"] = table.concat({
            't.test("breaks", function() error("boom here") end)',
            't.test("fine", function() end)',
            "",
        }, "\n"),
    })
    local out, code = run(root)
    testing.eq(code, 1)
    testing.ok(out:find("not ok - breaks", 1, true), out)
    testing.ok(out:find("boom here", 1, true), out)
    testing.ok(out:find("ok - fine", 1, true), out)
end)

testing.test("a skipped case prints ok with its reason and a table error still fails", function()
    local root = project({
        ["a_test.luau"] = table.concat({
            't.test("waits", function() t.skip("no such tool here") end)',
            't.test("breaks", function() error({ code = 1 }) end)',
            "",
        }, "\n"),
    })
    local out, code = run(root)
    testing.eq(code, 1)
    testing.ok(out:find("ok - waits # skip no such tool here", 1, true), out)
    testing.ok(out:find("not ok - breaks", 1, true), out)
end)

testing.test("a test file that fails to load fails the run", function()
    local root = project({ ["a_test.luau"] = "this is not lua (\n" })
    local out, code = run(root)
    testing.eq(code, 1)
    testing.ok(out:find("not ok - load a_test.luau", 1, true), out)
end)

testing.test("no .dev/tests prints SKIP and exits 0", function()
    local out, code, err = run(project())
    testing.eq(code, 0, err)
    testing.ok(out:find("SKIP .dev/tests (none)", 1, true), out)
end)

testing.test(
    "testenv.fake puts a command on PATH and command returns its exit code and stderr",
    function()
        -- Fake a failing tool and a command that runs it
        local root = project()
        testenv.fake(root, "tool", { code = 3, out = "hello", err = "oops" })
        local probe = table.concat({
            'local dev_command = require("@dev/command")',
            "return dev_command({",
            '    summary = "Run the tool",',
            "    run = function()",
            '        return require("@dev/os").run({ "tool", "a", "b" })',
            "    end,",
            "})",
            "",
        }, "\n")
        assert(fs.write(root .. "/.dev/commands/probe.luau", probe))

        -- Run the command
        local out, code, err = testenv.command(root, { "probe" }, { env = ENV })

        -- Check the exit code, the output streams and the recorded call
        testing.eq(code, 3)
        testing.ok(out:find("hello", 1, true), out)
        testing.ok(err:find("oops", 1, true), err)
        testing.eq(testenv.calls(root, "tool"), { "a b" })
    end
)

local function probe_tool(root, words, calls)
    local probe = table.concat({
        'local dev_command = require("@dev/command")',
        "return dev_command({",
        '    summary = "Run the tool",',
        "    run = function()",
        '        return require("@dev/os").run({ "tool" })',
        "    end,",
        "})",
        "",
    }, "\n")
    assert(fs.write(root .. "/.dev/commands/probe.luau", probe))
    local seen = {}
    for _ = 1, calls or 3 do
        local out, code, err = testenv.command(root, words, { env = ENV })
        seen[#seen + 1] = { out = out, code = code, err = err }
    end
    return seen
end

testing.test("testenv.fake with an out list prints each entry then repeats the last", function()
    -- Fake a tool that reports running, then finished
    local root = project()
    testenv.fake(root, "tool", { out = { "running", "finished" } })

    -- Call it three times
    local seen = probe_tool(root, { "probe" })

    -- Check the Nth call printed the Nth entry and the last repeated
    testing.eq({ seen[1].out, seen[2].out, seen[3].out }, { "running", "finished", "finished" })
    testing.eq(#testenv.calls(root, "tool"), 3)
end)

testing.test("testenv.fake with a code list exits with each entry then repeats the last", function()
    local root = project()

    -- Fake a tool that fails once, then succeeds
    testenv.fake(root, "tool", { code = { 1, 0 } })
    local seen = probe_tool(root, { "probe" })
    testing.eq({ seen[1].code, seen[2].code, seen[3].code }, { 1, 0, 0 })
end)

testing.test("testenv.fake with an err list prints each entry on standard error", function()
    local root = project()

    -- Fake a tool that complains differently on each call
    testenv.fake(root, "tool", { err = { "first", "second" } })
    local seen = probe_tool(root, { "probe" })
    testing.eq({ seen[1].err, seen[2].err, seen[3].err }, { "first", "second", "second" })
end)

testing.test("testenv.fake with a three-entry list answers each call in turn", function()
    local root = project()

    -- Fake a tool that answers three different texts
    testenv.fake(root, "tool", { out = { "a", "b", "c" } })
    local seen = probe_tool(root, { "probe" }, 4)
    testing.eq({ seen[1].out, seen[2].out, seen[3].out, seen[4].out }, { "a", "b", "c", "c" })
end)

testing.test("testenv.fake with a one-entry list answers like a plain value", function()
    local root = project()

    -- Fake a tool with one-entry lists
    testenv.fake(root, "tool", { out = { "same" }, code = { 2 } })
    local seen = probe_tool(root, { "probe" })
    testing.eq({ seen[1].out, seen[3].out }, { "same", "same" })
    testing.eq({ seen[1].code, seen[3].code }, { 2, 2 })
end)

testing.test("testenv.fake with an empty list fails", function()
    testing.raises(function()
        -- Fake a tool with an empty list
        testenv.fake(project(), "tool", { out = {} })
    end, "at least one entry")
end)

testing.test("testenv.command returns a number code for a passing and a failing run", function()
    local _, passed = run(project())
    local _, failed =
        run(project({ ["a_test.luau"] = 't.test("breaks", function() error("x") end)\n' }))
    testing.eq({ type(passed), passed }, { "number", 0 })
    testing.eq({ type(failed), failed }, { "number", 1 })
end)

testing.test("the files run in sorted order", function()
    local root = project({
        ["b_test.luau"] = 't.test("second", function() end)\n',
        ["a_test.luau"] = 't.test("first", function() end)\n',
    })
    local out, code, err = run(root)
    testing.eq(code, 0, err)
    testing.ok(out:find(table.concat({ "ok - first", "ok - second", "" }, "\n"), 1, true), out)
end)

testing.test("testenv.project makes an @lib require resolve", function()
    local root = assert(fs.realpath(testenv.project()))
    assert(fs.mkdir(root .. "/.dev/lib", { parents = true }))
    assert(fs.write(root .. "/.dev/lib/answer.luau", "return 42\n"))
    local script = root .. "/probe.luau"
    assert(fs.write(script, 'print(require("@lib/answer"))\n'))
    local out, code, err = dev_os.capture({ runtime.exe, "-l", script }, { cwd = root })
    testing.eq(code, 0, err)
    testing.eq(out, "42\n")
end)

testing.test("testenv.project copies the project root's .luaurc", function()
    local root = assert(fs.realpath(testenv.project()))
    local expected = assert(fs.read(dev_project.root() .. "/.luaurc"))
    testing.eq(fs.read(root .. "/.luaurc"), expected)
end)

testing.test("testenv.project with a dir lays the .luaurc into it and returns it", function()
    local dir = testenv.tempdir()
    testing.eq(testenv.project({ dir = dir }), dir)
    testing.eq(fs.read(dir .. "/.luaurc"), fs.read(dev_project.root() .. "/.luaurc"))
end)

testing.test("testenv.project with a missing dir fails and names the path", function()
    local missing = testenv.tempdir() .. "/absent"
    testing.raises(function()
        testenv.project({ dir = missing })
    end, (missing:gsub("%W", "%%%0")))
end)

testing.test("a dev -l script that ran its own cases is not run a second time", function()
    -- Write a script that registers a case and runs its own cases
    local dir = assert(fs.realpath(testenv.tempdir()))
    local script = dir .. "/own_run.luau"
    assert(fs.write(
        script,
        table.concat({
            'local t = require("@dev/testing")',
            't.test("once", function() print("body ran") end)',
            'require("@dev/testrun").execute(0)',
            "",
        }, "\n")
    ))

    -- Run it
    local out, code = dev_os.capture({ runtime.exe, "-l", script })
    testing.eq(code, 0)

    -- Check the case body ran once
    testing.eq(out, table.concat({ "body ran", "ok - once", "" }, "\n"))
end)

local function write_probe(root, body)
    local probe = table.concat({
        'local dev_command = require("@dev/command")',
        "return dev_command({",
        '    summary = "Probe",',
        "    run = function()",
        body,
        "    end,",
        "})",
        "",
    }, "\n")
    assert(fs.write(root .. "/.dev/commands/probe.luau", probe))
end

local function write_reader(root)
    assert(fs.mkdir(root .. "/bin", { parents = true }))
    assert(fs.write(root .. "/bin/reader", table.concat({ "#!/bin/sh", "cat", "" }, "\n")))
    assert(dev_os.run({ "chmod", "755", root .. "/bin/reader" }) == 0)
end

testing.test("testenv.command passes stdin text to dev and the tool it runs", function()
    -- Write a tool that echoes its input and a command that runs it
    local root = project()
    write_reader(root)
    write_probe(root, '        return require("@dev/os").run({ "reader" })')

    -- Run it with stdin text
    local out, code, err = testenv.command(
        root,
        { "probe" },
        { env = ENV, stdin = "hello\nthere\n" }
    )

    -- Check the tool read the text
    testing.eq(code, 0, err)
    testing.eq(out, "hello\nthere\n")
end)

testing.test("testenv.command takes a stdin file", function()
    -- Write the input file beside a tool that echoes it
    local root = project()
    write_reader(root)
    write_probe(root, '        return require("@dev/os").run({ "reader" })')
    assert(fs.write(root .. "/input", "from a file\n"))

    -- Run it with that file
    local out, code, err = testenv.command(
        root,
        { "probe" },
        { env = ENV, stdin = { file = root .. "/input" } }
    )

    -- Check the tool read the file
    testing.eq(code, 0, err)
    testing.eq(out, "from a file\n")
end)

local function names_of(out)
    local names = {}
    for name in out:gmatch("%S+") do
        names[name] = true
    end
    return names
end

testing.test("testenv.command with clean_env drops every variable but PATH and env", function()
    -- Set a variable in dev's own environment and in the defaults
    local root = project()
    write_probe(root, VARS_PROBE)
    dev_os.setenv("TESTENV_OWN", "1")
    dev_os.defaults.env.TESTENV_DEFAULT = "1"

    -- Run clean and not clean
    local ok, clean, clean_code, clean_err, plain = pcall(function()
        local out, code, err = testenv.command(root, { "probe" }, { env = ENV, clean_env = true })
        return out, code, err, testenv.command(root, { "probe" }, { env = ENV })
    end)
    dev_os.setenv("TESTENV_OWN", nil)
    dev_os.defaults.env.TESTENV_DEFAULT = nil
    assert(ok, clean)

    -- Check the clean run saw the given variables and none of the others
    testing.eq(clean_code, 0, clean_err)
    local seen = names_of(clean)
    testing.ok(seen.PATH and seen.CI and seen.DEV_REMOTE, clean)
    testing.ok(not seen.TESTENV_OWN and not seen.TESTENV_DEFAULT and not seen.HOME, clean)
    testing.ok(names_of(plain).TESTENV_OWN, plain)
end)

testing.test("testenv.command with unset removes the named variables", function()
    -- Set a variable in dev's own environment
    local root = project()
    write_probe(root, VARS_PROBE)
    dev_os.setenv("TESTENV_OWN", "1")

    -- Run with it unset
    local ok, out = pcall(
        testenv.command,
        root,
        { "probe" },
        { env = ENV, unset = { "TESTENV_OWN" } }
    )
    dev_os.setenv("TESTENV_OWN", nil)
    assert(ok, out)

    -- Check it is gone and PATH stays
    local seen = names_of(out)
    testing.ok(seen.PATH and not seen.TESTENV_OWN, out)
end)
