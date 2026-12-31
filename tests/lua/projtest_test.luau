--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok, raises = testing.test, testing.eq, testing.ok, testing.raises
local testenv = require("@dev/testenv")
local os = require("@dev/os")
local project = require("@dev/project")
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
    'local command = require("@dev/command")',
    "return command({",
    '    summary = "Run the tests",',
    "    run = function(_, _, ctx)",
    '        return require("@dev/testrun").run(ctx.root)',
    "    end,",
    "})",
    "",
}, "\n")
local TEST_HEADER = 'local t = require("@dev/testing")\n'

local function make_project(tests)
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

test("a passing .dev/tests file runs and dev test exits 0", function()
    local root =
        make_project({ ["a_test.luau"] = 't.test("adds", function() t.eq(1 + 1, 2) end)\n' })
    local out, code, err = run(root)
    eq(code, 0, err)
    ok(out:find("ok - adds", 1, true), out)
end)

test("a failing case prints not ok with its message and dev test exits 1", function()
    local root = make_project({
        ["a_test.luau"] = table.concat({
            't.test("breaks", function() error("boom here") end)',
            't.test("fine", function() end)',
            "",
        }, "\n"),
    })
    local out, code = run(root)
    eq(code, 1)
    ok(out:find("not ok - breaks", 1, true), out)
    ok(out:find("boom here", 1, true), out)
    ok(out:find("ok - fine", 1, true), out)
end)

test("a skipped case prints ok with its reason and a table error still fails", function()
    local root = make_project({
        ["a_test.luau"] = table.concat({
            't.test("waits", function() t.skip("no such tool here") end)',
            't.test("breaks", function() error({ code = 1 }) end)',
            "",
        }, "\n"),
    })
    local out, code = run(root)
    eq(code, 1)
    ok(out:find("ok - waits # skip no such tool here", 1, true), out)
    ok(out:find("not ok - breaks", 1, true), out)
end)

test("a test file that fails to load fails the run", function()
    local root = make_project({ ["a_test.luau"] = "this is not lua (\n" })
    local out, code = run(root)
    eq(code, 1)
    ok(out:find("not ok - load a_test.luau", 1, true), out)
end)

test("no .dev/tests prints SKIP and exits 0", function()
    local out, code, err = run(make_project())
    eq(code, 0, err)
    ok(out:find("SKIP .dev/tests (none)", 1, true), out)
end)

test("an unreadable .dev/tests folder fails the run naming the folder", function()
    -- Write a script that uses up every file descriptor, so no folder opens for any user
    local root = make_project({})
    local dir = root .. "/.dev/tests"
    local script = root .. "/exhaust.luau"
    assert(fs.write(
        script,
        table.concat({
            'local fs = require("@dev/fs")',
            'local os = require("@dev/os")',
            'local testrun = require("@dev/testrun")',
            "while fs.open_nofollow('/dev/null') do end",
            "local code = testrun.run(" .. string.format("%q", root) .. ")",
            "os.stdout:flush()",
            "os.exit(code)",
            "",
        }, "\n")
    ))

    -- Run it under a low descriptor limit
    local out, code = os.capture(
        { "sh", "-c", 'ulimit -n 64 && exec "$0" -l "$1"', runtime.exe, script },
        { stderr = "stdout" }
    )

    -- Expect the failure and the sentence naming the folder
    eq(code, 1, out)
    ok(out:find("not ok - list .dev/tests", 1, true), out)
    ok(out:find("Cannot list " .. dir .. ".", 1, true), out)
end)

test("testenv.fake puts a command on PATH and command returns its exit code and stderr", function()
    -- Fake a failing tool and a command that runs it
    local root = make_project()
    testenv.fake(root, "tool", { code = 3, out = "hello", err = "oops" })
    local probe = table.concat({
        'local command = require("@dev/command")',
        "return command({",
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
    eq(code, 3)
    ok(out:find("hello", 1, true), out)
    ok(err:find("oops", 1, true), err)
    eq(testenv.calls(root, "tool"), { "a b" })
end)

local function probe_tool(root, words, calls)
    local probe = table.concat({
        'local command = require("@dev/command")',
        "return command({",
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

test("testenv.fake with an out list prints each entry then repeats the last", function()
    -- Fake a tool that reports running, then finished
    local root = make_project()
    testenv.fake(root, "tool", { out = { "running", "finished" } })

    -- Call it three times
    local seen = probe_tool(root, { "probe" })

    -- Check the Nth call printed the Nth entry and the last repeated
    eq({ seen[1].out, seen[2].out, seen[3].out }, { "running", "finished", "finished" })
    eq(#testenv.calls(root, "tool"), 3)
end)

test("testenv.fake with a code list exits with each entry then repeats the last", function()
    local root = make_project()

    -- Fake a tool that fails once, then succeeds
    testenv.fake(root, "tool", { code = { 1, 0 } })
    local seen = probe_tool(root, { "probe" })
    eq({ seen[1].code, seen[2].code, seen[3].code }, { 1, 0, 0 })
end)

test("testenv.fake with an err list prints each entry on standard error", function()
    local root = make_project()

    -- Fake a tool that complains differently on each call
    testenv.fake(root, "tool", { err = { "first", "second" } })
    local seen = probe_tool(root, { "probe" })
    eq({ seen[1].err, seen[2].err, seen[3].err }, { "first", "second", "second" })
end)

test("testenv.fake with a three-entry list answers each call in turn", function()
    local root = make_project()

    -- Fake a tool that answers three different texts
    testenv.fake(root, "tool", { out = { "a", "b", "c" } })
    local seen = probe_tool(root, { "probe" }, 4)
    eq({ seen[1].out, seen[2].out, seen[3].out, seen[4].out }, { "a", "b", "c", "c" })
end)

test("testenv.fake with a one-entry list answers like a plain value", function()
    local root = make_project()

    -- Fake a tool with one-entry lists
    testenv.fake(root, "tool", { out = { "same" }, code = { 2 } })
    local seen = probe_tool(root, { "probe" })
    eq({ seen[1].out, seen[3].out }, { "same", "same" })
    eq({ seen[1].code, seen[3].code }, { 2, 2 })
end)

test("testenv.fake logs a call whose argument holds a newline as one entry", function()
    -- Fake a tool and call it with a newline inside one argument
    local root = make_project()
    testenv.fake(root, "tool", {})
    eq(os.run({ root .. "/bin/tool", "first\nsecond", "third" }), 0)

    -- Check calls returns one entry holding the whole argument text
    eq(testenv.calls(root, "tool"), { "first\nsecond third" })
end)

test("testenv.fake picks the second answer on the second call after a newline argument", function()
    -- Fake a tool with a list answer and call it twice, the first time with a newline
    local root = make_project()
    testenv.fake(root, "tool", { out = { "one", "two", "three" } })
    local first = os.capture({ root .. "/bin/tool", "a\nb\nc" })
    local second = os.capture({ root .. "/bin/tool", "plain" })

    -- Check each call counted once and the log holds both records
    eq({ first, second }, { "one", "two" })
    eq(testenv.calls(root, "tool"), { "a\nb\nc", "plain" })
end)

test("testenv.calls returns an empty list for a fake that never ran", function()
    local root = make_project()
    testenv.fake(root, "tool", {})
    eq(testenv.calls(root, "tool"), {})
end)

test("testenv.calls fails on a log of lines and names the printf fix", function()
    -- Write a log the way an old hand-rolled fake did, one line per call
    local root = make_project()
    assert(fs.mkdir(root .. "/bin", { parents = true }))
    assert(fs.write(root .. "/bin/tool.log", "a b\n"))

    -- Expect a failure that names the log and the NUL write
    raises(function()
        testenv.calls(root, "tool")
    end, "tool%.log holds text with no NUL end%. Write each call with printf")
end)

test("testenv.fake with an empty list fails", function()
    raises(function()
        -- Fake a tool with an empty list
        testenv.fake(make_project(), "tool", { out = {} })
    end, "at least one entry")
end)

test("testenv.command returns a number code for a passing and a failing run", function()
    local _, passed = run(make_project())
    local _, failed =
        run(make_project({ ["a_test.luau"] = 't.test("breaks", function() error("x") end)\n' }))
    eq({ type(passed), passed }, { "number", 0 })
    eq({ type(failed), failed }, { "number", 1 })
end)

test("the files run in sorted order", function()
    local root = make_project({
        ["b_test.luau"] = 't.test("second", function() end)\n',
        ["a_test.luau"] = 't.test("first", function() end)\n',
    })
    local out, code, err = run(root)
    eq(code, 0, err)
    ok(out:find(table.concat({ "ok - first", "ok - second", "" }, "\n"), 1, true), out)
end)

test("testenv.project makes an @lib require resolve", function()
    local root = assert(fs.realpath(testenv.project()))
    assert(fs.mkdir(root .. "/.dev/lib", { parents = true }))
    assert(fs.write(root .. "/.dev/lib/answer.luau", "return 42\n"))
    local script = root .. "/probe.luau"
    assert(fs.write(script, 'print(require("@lib/answer"))\n'))
    local out, code, err = os.capture({ runtime.exe, "-l", script }, { cwd = root })
    eq(code, 0, err)
    eq(out, "42\n")
end)

test("testenv.project copies the project root's .luaurc", function()
    local root = assert(fs.realpath(testenv.project()))
    local expected = assert(fs.read(project.root() .. "/.luaurc"))
    eq(fs.read(root .. "/.luaurc"), expected)
end)

test("testenv.project with a dir lays the .luaurc into it and returns it", function()
    local dir = testenv.tempdir()
    eq(testenv.project({ dir = dir }), dir)
    eq(fs.read(dir .. "/.luaurc"), fs.read(project.root() .. "/.luaurc"))
end)

test("testenv.project with a missing dir fails and names the path", function()
    local missing = testenv.tempdir() .. "/absent"
    raises(function()
        testenv.project({ dir = missing })
    end, (missing:gsub("%W", "%%%0")))
end)

test("a dev -l script that ran its own cases is not run a second time", function()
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
    local out, code = os.capture({ runtime.exe, "-l", script })
    eq(code, 0)

    -- Check the case body ran once
    eq(out, table.concat({ "body ran", "ok - once", "" }, "\n"))
end)

local function write_probe(root, body)
    local probe = table.concat({
        'local command = require("@dev/command")',
        "return command({",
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
    assert(os.run({ "chmod", "755", root .. "/bin/reader" }) == 0)
end

test("testenv.command passes stdin text to dev and the tool it runs", function()
    -- Write a tool that echoes its input and a command that runs it
    local root = make_project()
    write_reader(root)
    write_probe(root, '        return require("@dev/os").run({ "reader" })')

    -- Run it with stdin text
    local out, code, err = testenv.command(
        root,
        { "probe" },
        { env = ENV, stdin = "hello\nthere\n" }
    )

    -- Check the tool read the text
    eq(code, 0, err)
    eq(out, "hello\nthere\n")
end)

test("testenv.command takes a stdin file", function()
    -- Write the input file beside a tool that echoes it
    local root = make_project()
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
    eq(code, 0, err)
    eq(out, "from a file\n")
end)

local function names_of(out)
    local names = {}
    for name in out:gmatch("%S+") do
        names[name] = true
    end
    return names
end

test("testenv.command with clean_env drops every variable but PATH and env", function()
    -- Set a variable in dev's own environment and in the defaults
    local root = make_project()
    write_probe(root, VARS_PROBE)
    os.setenv("TESTENV_OWN", "1")
    os.defaults.env.TESTENV_DEFAULT = "1"

    -- Run clean and not clean
    local passed, clean, clean_code, clean_err, plain = pcall(function()
        local out, code, err = testenv.command(root, { "probe" }, { env = ENV, clean_env = true })
        return out, code, err, testenv.command(root, { "probe" }, { env = ENV })
    end)
    os.setenv("TESTENV_OWN", nil)
    os.defaults.env.TESTENV_DEFAULT = nil
    assert(passed, clean)

    -- Check the clean run saw the given variables and none of the others
    eq(clean_code, 0, clean_err)
    local seen = names_of(clean)
    ok(seen.PATH and seen.CI and seen.DEV_REMOTE, clean)
    ok(not seen.TESTENV_OWN and not seen.TESTENV_DEFAULT and not seen.HOME, clean)
    ok(names_of(plain).TESTENV_OWN, plain)
end)

test(
    "testenv.command with clean_env copes with a function-export name in the environment",
    function()
        -- Put a function-export name in dev's own environment and run clean
        local root = make_project()
        write_probe(root, VARS_PROBE)
        os.setenv("BASH_FUNC_x%%", "() { :; }")
        local passed, out, code, err = pcall(function()
            return testenv.command(root, { "probe" }, { env = ENV, clean_env = true })
        end)
        os.setenv("BASH_FUNC_x%%", nil)
        assert(passed, out)

        -- Check the probe ran and did not see the name
        eq(code, 0, err)
        ok(not out:find("BASH_FUNC_x%%", 1, true), out)
    end
)

test("testenv.command with unset removes the named variables", function()
    -- Set a variable in dev's own environment
    local root = make_project()
    write_probe(root, VARS_PROBE)
    os.setenv("TESTENV_OWN", "1")

    -- Run with it unset
    local passed, out = pcall(
        testenv.command,
        root,
        { "probe" },
        { env = ENV, unset = { "TESTENV_OWN" } }
    )
    os.setenv("TESTENV_OWN", nil)
    assert(passed, out)

    -- Check it is gone and PATH stays
    local seen = names_of(out)
    ok(seen.PATH and not seen.TESTENV_OWN, out)
end)

test("testenv.command with wrap runs dev under the wrapper", function()
    -- Write a probe that lists its variables
    local root = make_project()
    write_probe(root, VARS_PROBE)

    -- Run it under env, which sets a name before it runs dev
    local out, code, err = testenv.command(
        root,
        { "probe" },
        { env = ENV, wrap = { "env", "TESTENV_WRAPPED=1" } }
    )

    -- Check dev ran and saw the name the wrapper set
    eq(code, 0, err)
    ok(names_of(out).TESTENV_WRAPPED, out)
end)

test("testenv.command with wrap puts the wrap words, dev and the words in order", function()
    -- Fake a wrapper by its absolute path
    local root = make_project()
    testenv.fake(root, "wrapper", {})
    local wrap = { root .. "/bin/wrapper", "-p", "PROFILE" }
    local opts = { env = ENV, wrap = wrap }

    -- Run twice with the one opts table
    testenv.command(root, { "probe", "x" }, opts)
    testenv.command(root, { "probe", "x" }, opts)

    -- Check each call logged the same words in order and the list is unchanged
    local logged = `-p PROFILE {runtime.exe} probe x`
    eq(testenv.calls(root, "wrapper"), { logged, logged })
    eq(wrap, { root .. "/bin/wrapper", "-p", "PROFILE" })
end)

test("testenv.command with an empty wrap runs like no wrap", function()
    -- Write a probe that prints and fails
    local root = make_project()
    write_probe(root, table.concat({ '        print("seen")', "        return 3" }, "\n"))

    -- Run it with an empty list and with none
    local out, code, err = testenv.command(root, { "probe" }, { env = ENV, wrap = {} })
    local plain_out, plain_code, plain_err = testenv.command(root, { "probe" }, { env = ENV })

    -- Check the two runs match
    eq({ out, code, err }, { plain_out, plain_code, plain_err })
    eq({ out, code }, { "seen\n", 3 })
end)
