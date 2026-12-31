--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok, raises = testing.test, testing.eq, testing.ok, testing.raises
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local turn = require("@dev/board/turn")

local runtime = require("@dev/runtime")
local WAIT_TICKS = 100
local COMMAND_WAIT_TICKS = 300
local COMMAND_POLL_SECS = 0.1
local WAIT_POLL_SECS = "0.1"
local CLEANUP_COMMAND = table.concat({
    "-- Register a cleanup.",
    'local dev_os = require("@dev/os")',
    'local dir = dev_os.getenv("CLEANUP_DIR")',
    "dev_os.on_exit(function()",
    '    assert(require("@dev/fs").append(dir .. "/ran", "cleanup\\n"))',
    "end)",
    "",
}, "\n")
local WAIT_COMMAND = CLEANUP_COMMAND
    .. string.format(
        table.concat({
            'assert(require("@dev/fs").write(dir .. "/ready", ""))',
            "for _ = 1, %d do",
            "    dev_os.nap(%s)",
            "end",
            "return 0",
            "",
        }, "\n"),
        COMMAND_WAIT_TICKS,
        COMMAND_POLL_SECS
    )
local SIGNAL_SCRIPT = table.concat({
    'cd "$1" || exit 97',
    "set -m",
    '"$3" term >"$1/out" 2>&1 &',
    "pid=$!",
    "i=0",
    'while [ ! -e "$1/ready" ] && [ "$i" -lt "$4" ]; do sleep $5; i=$((i + 1)); done',
    'if [ ! -e "$1/ready" ]; then kill -KILL "$pid"; wait "$pid"; exit 99; fi',
    'kill -"$2" "$pid"',
    "i=0",
    'while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$4" ]; do sleep $5; i=$((i + 1)); done',
    'if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; wait "$pid"; exit 98; fi',
    'wait "$pid"',
    "",
}, "\n")

test("quote wraps in single quotes and escapes embedded ones", function()
    eq(dev_os.quote("it's"), [['it'\''s']])
    eq(dev_os.quote(""), "''")
end)

test("quote refuses a NUL byte", function()
    raises(function()
        dev_os.quote("a\0b")
    end, "NUL")
end)

test("command joins the quoted words", function()
    eq(dev_os.command({ "echo", "a b", "it's" }), [['echo' 'a b' 'it'\''s']])
end)

test("capture passes hostile text through unchanged", function()
    local out, code = dev_os.capture({ "printf", "%s", "a b;$(id)'\"`" })
    eq(out, "a b;$(id)'\"`")
    eq(code, 0)
end)

test("capture keeps trailing newlines", function()
    local out = dev_os.capture({ "printf", "a\n\n" })
    eq(out, "a\n\n")
end)

test("capture returns the exit code", function()
    eq(select(2, dev_os.capture({ "sh", "-c", "exit 3" })), 3)
end)

test("run returns the exit code", function()
    eq(dev_os.run({ "sh", "-c", "exit 7" }), 7)
    eq(dev_os.run({ "true" }), 0)
end)

test("run reports a signal death as 128 plus the signal", function()
    eq(dev_os.run({ "sh", "-c", "kill -TERM $$" }), 143)
end)

test("which finds a tool or returns nil", function()
    local path = dev_os.which("sh")
    ok(path and path:sub(1, 1) == "/", "sh should resolve to an absolute path")
    eq(dev_os.which("no-such-tool-xyz"), nil)
end)

test("with_tools answers the named tools and restores the lookup after a failing body", function()
    local real = dev_os.which
    local real_sh = real("sh")
    local passed = pcall(support.with_tools, { jj = "/bin/jj", git = false }, function()
        eq(dev_os.which("jj"), "/bin/jj")
        eq(dev_os.which("git"), nil)
        eq(dev_os.which("sh"), real_sh)
        error("body failed")
    end)
    eq(passed, false)
    eq(dev_os.which, real)
end)

test("getuid matches id -u", function()
    local out = dev_os.capture({ "id", "-u" })
    eq(dev_os.getuid(), tonumber(out))
end)

test("isatty is false for stdin from /dev/null", function()
    -- Write a script that reports whether stdin is a terminal
    local snippet = 'require("@dev/os").stdout:write(tostring(require("@dev/os").isatty(0)))'

    -- Run it with stdin from the null device
    local out = dev_os.capture({
        "sh",
        "-c",
        [["$1" -l "$2" </dev/null]],
        "sh",
        runtime.exe,
        support.script(snippet),
    })

    -- Check it saw no terminal
    eq(out, "false")
end)

test("exec returns nil and a message on failure", function()
    local res, err = dev_os.exec({ "no-such-tool-xyz" })
    eq(res, nil)
    ok(type(err) == "string" and err ~= "", "expected an error message")
end)

local function feed_after_failed_execs(count)
    -- Fail the execs, then feed a large input to a command that quits without reading it
    local snippet = "local dev_os = require('@dev/os'); "
        .. ("for _ = 1, %d do dev_os.exec({ 'no-such-tool-xyz' }) end; "):format(count)
        .. "local input = string.rep('x', 1048576); "
        .. "local _, code = dev_os.capture_timed({ 'true' }, 10, { input = input }); "
        .. "dev_os.stdout:write('alive ', code)"
    return dev_os.capture(support.eval(snippet))
end

test("a failed exec leaves dev getting EPIPE from a closed pipe", function()
    eq(feed_after_failed_execs(1), "alive 0")
end)

test("a second failed exec still leaves dev getting EPIPE from a closed pipe", function()
    eq(feed_after_failed_execs(2), "alive 0")
end)

test("an exec after a failed one runs its command and exits with its status", function()
    -- Fail an exec, then exec a command that exits with a status
    local snippet = "local dev_os = require('@dev/os'); dev_os.exec({ 'no-such-tool-xyz' }); "
        .. "dev_os.exec({ 'sh', '-c', 'echo hi; exit 7' })"
    local out, code = dev_os.capture_timed(support.eval(snippet), 10)

    -- Check the command's output and status came through
    eq(out, "hi\n")
    eq(code, 7)
end)

test("run returns 127 for a missing tool", function()
    eq(dev_os.run({ "no-such-tool-xyz" }), 127)
end)

test("capture passes a newline and a leading dash through", function()
    local out = dev_os.capture({ "printf", "%s", "-x\ny" })
    eq(out, "-x\ny")
end)

test("run and capture flush Lua output before the child writes", function()
    -- Write a script that interleaves its own output with its children's
    local snippet = "local o = require('@dev/os'); "
        .. "o.stdout:write('a'); o.run({'printf', 'b'}); o.stdout:write('c'); "
        .. "local out = o.capture({'printf', 'd'}); o.stdout:write(out)"

    -- Run it with stdout piped
    local out = dev_os.capture({
        "sh",
        "-c",
        [["$1" -l "$2" | cat]],
        "sh",
        runtime.exe,
        support.script(snippet),
    })

    -- Check the output arrived in order
    eq(out, "abcd")
end)

test("env passes hostile text to the child unchanged", function()
    local out = dev_os.capture({ "sh", "-c", [[printf %s "$X"]] }, { env = { X = "a b;$(id)" } })
    eq(out, "a b;$(id)")
end)

test("env refuses a name that is not a variable name", function()
    raises(function()
        dev_os.run({ "true" }, { env = { ["A B"] = "x" } })
    end, "variable name")
end)

test("defaults.env sits under opts.env", function()
    -- Run with a default env that the call's own env partly overrides
    dev_os.defaults.env = { A = "default", B = "default" }
    local out = dev_os.capture({ "sh", "-c", [[printf %s-%s "$A" "$B"]] }, { env = { B = "own" } })

    -- Restore the defaults for later tests
    dev_os.defaults.env = {}

    -- Check the call's value wins and the default fills the rest
    eq(out, "default-own")
end)

test("cwd runs the command in a directory with a quote and a space", function()
    -- Make a directory whose name holds a quote and a space
    local dir = support.tempdir() .. "/os test's"
    eq(dev_os.run({ "mkdir", "--", dir }), 0)

    -- Print the working directory from the option and from the shell
    local out = dev_os.capture({ "sh", "-c", [[cd -P . && pwd -P]] }, { cwd = dir })
    local real = dev_os.capture({ "sh", "-c", [[cd -P "$1" && pwd -P]], "sh", dir })

    -- Remove the directory
    dev_os.run({ "rm", "-rf", "--", dir })

    -- Check both name the directory asked for
    eq(out, real)
    ok(out:find("os test's", 1, true), "the directory should be the one asked for")
end)

test("stdin null gives the child an empty input", function()
    local out = dev_os.capture({ "sh", "-c", [[cat; printf end]] }, { stdin = "null" })
    eq(out, "end")
end)

test("stdin refuses any other value", function()
    raises(function()
        dev_os.run({ "true" }, { stdin = "tty" })
    end, "stdin")
    raises(function()
        dev_os.run({ "true" }, { stdin = {} })
    end, "stdin")
end)

test("stdin file feeds the file to capture and run", function()
    -- Write a file to read
    local dir = assert(fs.mktemp({ prefix = "stdin", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "from a file\n"))

    -- Read it through capture, and through run into a file
    local out, code = dev_os.capture({ "cat" }, { stdin = { file = path } })
    local copy = dir .. "/copy"
    local status = dev_os.run({ "cat" }, { stdin = { file = path }, stdout = copy })

    -- Check both children saw the text
    eq({ out, code }, { "from a file\n", 0 })
    eq(status, 0)
    eq(fs.read(copy), "from a file\n")
    fs.remove(dir, { recursive = true })
end)

test("stdin seek set rewinds a file so a second read returns the same bytes", function()
    -- Write a script that reads all of stdin, rewinds it and reads again
    local snippet = table.concat({
        'local os = require("@dev/os")',
        'local first = os.stdin:read("*a")',
        'local offset = os.stdin:seek("set", 0)',
        'local second = os.stdin:read("*a")',
        'os.stdout:write(first, "|", offset, "|", second)',
    }, "\n")
    local dir = assert(fs.mktemp({ prefix = "seek", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "abc\ndef\n"))

    -- Run it with the file as stdin
    local out = dev_os.capture(
        { runtime.exe, "-l", support.script(snippet) },
        { stdin = { file = path } }
    )

    -- Check both reads saw every byte
    eq(out, "abc\ndef\n|0|abc\ndef\n")
    fs.remove(dir, { recursive = true })
end)

test("stdin seek cur counts the input dev read ahead and end counts from the end", function()
    -- Write a script that reads one line, then seeks relative to the offset and the end
    local snippet = table.concat({
        'local os = require("@dev/os")',
        'local line = os.stdin:read("*l")',
        'local here = os.stdin:seek("cur")',
        'local moved = os.stdin:seek("cur", 1)',
        'local last = os.stdin:seek("end", -4)',
        'os.stdout:write(line, "|", here, "|", moved, "|", last, "|", os.stdin:read("*a"))',
    }, "\n")
    local dir = assert(fs.mktemp({ prefix = "seek", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "abc\ndef\n"))

    -- Run it with the file as stdin
    local out = dev_os.capture(
        { runtime.exe, "-l", support.script(snippet) },
        { stdin = { file = path } }
    )

    -- Check the offsets and the text read after the last seek
    eq(out, "abc|4|5|4|def\n")
    fs.remove(dir, { recursive = true })
end)

test("stdin seek refuses an unknown whence and a negative set offset", function()
    -- Write a script that seeks file input to a negative offset and reports the refusal
    local snippet = table.concat({
        'local os = require("@dev/os")',
        'local offset, message = os.stdin:seek("set", -1)',
        'local ok = pcall(os.stdin.seek, os.stdin, "bad")',
        'os.stdout:write(tostring(offset), "|", message, "|", tostring(ok))',
    }, "\n")
    local dir = assert(fs.mktemp({ prefix = "seek", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "abc\n"))

    -- Run it with the file as stdin
    local out = dev_os.capture(
        { runtime.exe, "-l", support.script(snippet) },
        { stdin = { file = path } }
    )

    -- Check the negative offset returned the message and the unknown whence raised
    eq(out, "nil|Invalid argument|false")
    fs.remove(dir, { recursive = true })
end)

test("stdout seek flushes the output and writes at the new offset", function()
    -- Write a script that writes, seeks back into its own output and writes again
    local snippet = table.concat({
        'local os = require("@dev/os")',
        'os.stdout:write("hello world")',
        'local offset = os.stdout:seek("set", 6)',
        "os.stdout:write(tostring(offset))",
    }, "\n")
    local dir = assert(fs.mktemp({ prefix = "seek", dir = true }))
    local path = dir .. "/output"

    -- Run it with a file as stdout
    local status = dev_os.run({
        "sh",
        "-c",
        [["$1" -l "$2" >"$3"]],
        "sh",
        runtime.exe,
        support.script(snippet),
        path,
    })

    -- Check the second write replaced the text from offset 6
    eq(status, 0)
    eq(fs.read(path), "hello 6orld")
    fs.remove(dir, { recursive = true })
end)

test("stdin seek on a pipe returns nil and a message", function()
    -- Write a script that seeks piped input and reports what it got
    local snippet = table.concat({
        'local os = require("@dev/os")',
        'local offset, message = os.stdin:seek("set", 0)',
        'os.stdout:write(tostring(offset), "|", type(message), "|", os.stdin:read("*a"))',
    }, "\n")

    -- Run it with a pipe as stdin
    local out = dev_os.capture({
        "sh",
        "-c",
        [[printf piped | "$1" -l "$2"]],
        "sh",
        runtime.exe,
        support.script(snippet),
    })

    -- Check the seek failed and the input stayed readable
    eq(out, "nil|string|piped")
end)

test("stdin file feeds the file to a spawned child", function()
    -- Spawn a child that copies its input
    local dir = assert(fs.mktemp({ prefix = "stdin", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "spawned\n"))
    local child =
        assert(dev_os.spawn({ "cat" }, { stdin = { file = path }, stdout = dir .. "/copy" }))

    -- Wait for it and check the copy
    eq(child:wait(), 0)
    eq(fs.read(dir .. "/copy"), "spawned\n")
    fs.remove(dir, { recursive = true })
end)

test("stdin file feeds the file to a detached child", function()
    -- Spawn a detached child that copies its input
    local dir = assert(fs.mktemp({ prefix = "stdin", dir = true }))
    local path = dir .. "/input"
    assert(fs.write(path, "detached\n"))
    local child = assert(
        dev_os.spawn({ "cat" }, { detach = true, stdin = { file = path }, stdout = dir .. "/copy" })
    )

    -- Wait until the copy holds the text
    local copy = nil
    for _ = 1, WAIT_TICKS do
        copy = fs.read(dir .. "/copy")
        if copy == "detached\n" then
            break
        end
        dev_os.nap(COMMAND_POLL_SECS)
    end
    eq(copy, "detached\n")
    eq(child:wait(), 0)
    fs.remove(dir, { recursive = true })
end)

test("lines gives a spawned child's output while the child still runs", function()
    -- Spawn a child that prints, waits for a go file, then prints again
    local dir = assert(fs.mktemp({ prefix = "lines", dir = true }))
    local script = 'echo one; while [ ! -e "$1/go" ]; do sleep 0.05; done; echo two'
    local child = assert(dev_os.spawn({ "sh", "-c", script, "sh", dir }, { stdout = "pipe" }))
    local lines = child:lines()

    -- Read the first line while the child has not finished
    eq(lines(), "one")
    eq(child:wait(0), nil)

    -- Let the child go on and read the rest
    assert(fs.write(dir .. "/go", ""))
    eq(lines(), "two")
    eq(lines(), nil)
    eq(child:wait(), 0)
    fs.remove(dir, { recursive = true })
end)

test("lines returns a last line that has no newline", function()
    local child = assert(dev_os.spawn({ "printf", "a\\nb" }, { stdout = "pipe" }))
    local got = {}
    for line in child:lines() do
        table.insert(got, line)
    end
    eq(got, { "a", "b" })
    eq(child:wait(), 0)
end)

test("stderr stdout sends a spawned child's errors into its lines", function()
    local child =
        assert(dev_os.spawn({ "sh", "-c", "echo err >&2" }, { stdout = "pipe", stderr = "stdout" }))
    eq(child:lines()(), "err")
    eq(child:wait(), 0)
end)

test("lines raises for a child spawned without a stdout pipe", function()
    local child = assert(dev_os.spawn({ "true" }))
    raises(function()
        child:lines()
    end, "lines needs a process spawned with stdout")
    eq(child:wait(), 0)
end)

test("run, capture and exec refuse a stdin or stdout pipe, which only spawn opens", function()
    raises(function()
        dev_os.run({ "true" }, { stdin = "pipe" })
    end, "cannot pipe stdin or stdout")
    raises(function()
        dev_os.capture({ "true" }, { stdout = "pipe" })
    end, "cannot pipe stdin or stdout")
    raises(function()
        dev_os.exec({ "true" }, { stdin = "pipe" })
    end, "cannot pipe stdin or stdout")
end)

test("stdin pipe gives a spawned child the bytes, then the end of its input", function()
    -- Spawn a child that copies its input to its output
    local child = assert(dev_os.spawn({ "cat" }, { stdin = "pipe", stdout = "pipe" }))
    local input = child.stdin

    -- Write in pieces, then close twice
    eq(input:write("hello\n", 2, "\nworld"), input)
    input:close()
    input:close()

    -- Check the child saw every byte and then the end
    local got = {}
    for line in child:lines() do
        table.insert(got, line)
    end
    eq(got, { "hello", "2", "world" })
    eq(child:wait(), 0)
end)

test("a write to a child that exited returns the reason and leaves dev running", function()
    -- Spawn a child with a stdin pipe and let it exit
    local child = assert(dev_os.spawn({ "true" }, { stdin = "pipe" }))
    eq(child:wait(), 0)

    -- Write to it, then close and write again
    local result, reason = child.stdin:write("late")
    eq({ result, reason }, { nil, "Broken pipe" })
    child.stdin:close()
    local closed, why = child.stdin:write("later")
    eq({ closed, why }, { nil, "the input is closed" })
end)

test("a detached child keeps its stdin and stdout pipes", function()
    -- Spawn a detached child that copies its input to its output
    local child =
        assert(dev_os.spawn({ "cat" }, { detach = true, stdin = "pipe", stdout = "pipe" }))

    -- Write, close and read back
    assert(child.stdin:write("kept\n"))
    child.stdin:close()
    eq(child:lines()(), "kept")
    eq(child:wait(), 0)
end)

test("a child finishes before its output is read, however much it printed", function()
    -- Spawn a child that prints far more than a pipe holds
    local child =
        assert(dev_os.spawn({ "sh", "-c", "yes line | head -n 200000" }, { stdout = "pipe" }))

    -- Wait for it without reading, then read every line
    eq(child:wait(), 0)
    local count = 0
    for line in child:lines() do
        count += 1
        eq(line, "line")
    end
    eq(count, 200000)
end)

test("a write raises for a value that is not text", function()
    local child = assert(dev_os.spawn({ "cat" }, { stdin = "pipe" }))
    raises(function()
        child.stdin:write({})
    end, "string expected")
    child.stdin:close()
    eq(child:wait(), 0)
end)

test("stdin file that is missing gives the not-started status", function()
    local missing = { file = "/no/such/input" }
    local out, code = dev_os.capture({ "cat" }, { stdin = missing, stderr = "null" })
    eq({ out, code }, { "", 127 })
end)

test("stderr stdout merges the streams into capture", function()
    local out = dev_os.capture({ "sh", "-c", "echo out; echo err >&2" }, { stderr = "stdout" })
    eq(out, "out\nerr\n")
end)

test("stdout and stderr null drop the streams", function()
    local out = dev_os.capture(
        { "sh", "-c", "echo out; echo err >&2" },
        { stdout = "null", stderr = "null" }
    )
    eq(out, "")
end)

test("stdout and stderr append to a file", function()
    -- Make a log file to append to
    local file = assert(require("@dev/fs").mktemp({ prefix = "os-log" }))

    -- Run two commands that write to it
    dev_os.run({ "sh", "-c", "echo out; echo err >&2" }, { stdout = file, stderr = file })
    dev_os.run({ "sh", "-c", "echo more" }, { stdout = file })

    -- Read the log and remove it
    local text = fs.read(file)
    dev_os.run({ "rm", "-f", "--", file })

    -- Check both runs appended
    eq(text, "out\nerr\nmore\n")
end)

test("show writes the quoted command to stderr first", function()
    -- Write a script that runs two commands with show on
    local snippet = "local o = require('@dev/os'); "
        .. "o.defaults.show = true; o.run({'printf', '%s', 'x'}); o.capture({'true'})"

    -- Run it with stderr merged into stdout
    local out = dev_os.capture({
        "sh",
        "-c",
        [["$1" -l "$2" 2>&1]],
        "sh",
        runtime.exe,
        support.script(snippet),
    })

    -- Check each command was echoed before its output
    eq(out, "+ 'printf' '%s' 'x'\nx+ 'true'\n")
end)

test("exec honours env, cwd and stdin null", function()
    -- Write a script that execs a command with env, cwd and a null stdin
    local snippet = [[require('@dev/os').exec({'sh', '-c', 'printf "%s|%s|" "$X" "$(pwd -P)"; cat'}, ]]
        .. [[{env = {X = 'a b'}, cwd = '/', stdin = 'null'})]]

    -- Run the script
    local out =
        dev_os.capture({ "sh", "-c", [["$1" -l "$2"]], "sh", runtime.exe, support.script(snippet) })

    -- Check all three options took effect
    eq(out, "a b|/|")
end)

test("exec appends output to a file", function()
    -- Make a log file for the exec to write to
    local file = assert(require("@dev/fs").mktemp({ prefix = "os-log" }))
    local snippet = ("require('@dev/os').exec({'printf', 'hi'}, {stdout = %q})"):format(file)

    -- Run the exec
    dev_os.run(support.eval(snippet))

    -- Read the log and remove it
    local text = fs.read(file)
    dev_os.run({ "rm", "-f", "--", file })

    -- Check the output reached the file
    eq(text, "hi")
end)

test("name is Darwin, Linux or Windows", function()
    local name = dev_os.name()
    ok(name == "Darwin" or name == "Linux" or name == "Windows", "unexpected name " .. name)
end)

test("fake_env fakes the uid and the OS from the environment", function()
    -- Write a script that loads the fake and reports the uid and the OS
    local root = arg[0]:match("^(.*)/tests/lua/") or "."
    local FAKE_ENV = root .. "/tests/lua/fake_env.luau"
    local snippet = ("require('@dev/runtime').dofile(%q); local o = require('@dev/os'); "):format(
        FAKE_ENV
    ) .. "o.stdout:write(o.getuid(), o.name())"

    -- Run it with the fake values in the environment
    local out = dev_os.capture(support.eval(snippet), {
        env = {
            FAKE_UID = "0",
            FAKE_OS = "Linux",
        },
    })

    -- Check the fake values came back
    eq(out, "0Linux")
end)

local function child(snippet, opts)
    local code = "local o = require('@dev/os'); " .. snippet
    return dev_os.capture(support.eval(code), opts)
end

test("cwd may start with a dash, and a lone dash is a directory name", function()
    -- Make directories named with a dash
    local dir = support.tempdir()
    eq(dev_os.run({ "mkdir", "--", dir .. "/-x", dir .. "/-" }), 0)

    -- Capture with each dashed directory as the cwd
    local out = child(
        "o.stdout:write((o.capture({'basename', '.'}, {cwd = '-x'})), (o.capture({'sh', '-c', 'basename \"$(pwd)\"'}, {cwd = '-'})))",
        { cwd = dir }
    )
    eq(out, ".\n-\n")

    -- Exec with a dashed directory as the cwd
    out = child("o.exec({'sh','-c','basename \"$(pwd)\"'}, {cwd = '-x'})", { cwd = dir })
    eq(out, "-x\n")

    -- Remove the directories
    dev_os.run({ "rm", "-rf", "--", dir })
end)

test("a command word that looks like an env option or assignment is safe", function()
    local out, code = dev_os.capture({ "-i" }, { env = { X = "1" }, stderr = "null" })
    eq(out, "")
    eq(code, 127)
    local _, assignment = dev_os.capture({ "A=b" }, { env = { X = "1" }, stderr = "null" })
    eq(assignment, 127)
end)

test("a command path with = in it runs through env, exec included", function()
    -- Write an executable script whose path holds an equals sign
    local dir = assert(fs.mktemp({ dir = true }))
    local script = dir .. "/a=b"
    assert(fs.write(script, table.concat({ "#!/bin/sh", "printf '%s' \"$X\"", "" }, "\n")))
    assert(dev_os.run({ "chmod", "755", script }) == 0, "chmod failed")

    -- Run it through capture and through exec
    eq(dev_os.capture({ script }, { env = { X = "1" } }), "1")
    eq(child(("o.exec({ %q }, { env = { X = '2' } })"):format(script)), "2")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("a bad env name reports the variable-name error from run, capture and exec", function()
    for _, call in ipairs({ dev_os.run, dev_os.capture, dev_os.exec }) do
        local passed, err = pcall(function()
            call({ "true" }, { env = { ["A B"] = "x" } })
        end)
        ok(not passed and tostring(err):find("variable name", 1, true), tostring(err))
    end
    raises(function()
        dev_os.run({ "true" }, { env = { [1] = "a" } })
    end, "variable name")
end)

test("unset takes a name that only os.setenv could put in the environment", function()
    -- Put a function-export name in dev's environment
    dev_os.setenv("BASH_FUNC_x%%", "() { :; }")
    local probe = { "env" }
    local passed, plain, unset = pcall(function()
        return dev_os.capture(probe), dev_os.capture(probe, { unset = { "BASH_FUNC_x%%" } })
    end)
    dev_os.setenv("BASH_FUNC_x%%", nil)
    assert(passed, plain)

    -- Check the child sees it without the unset and not with it
    ok(plain:find("BASH_FUNC_x%%=", 1, true), plain)
    ok(not unset:find("BASH_FUNC_x%%", 1, true), unset)
end)

test("an unset name that is empty or holds = or NUL raises from run, capture and exec", function()
    for _, call in ipairs({ dev_os.run, dev_os.capture, dev_os.exec }) do
        for _, case in ipairs({ { "", '""' }, { "A=B", '"A=B"' }, { "A\0B", '"A\\0B"' } }) do
            local passed, err = pcall(function()
                call({ "true" }, { unset = { case[1] } })
            end)
            ok(not passed and tostring(err):find("variable name", 1, true), tostring(err))
            ok(tostring(err):find(case[2], 1, true), tostring(err))
        end
    end
end)

test("an env name keeps the identifier rule while unset takes a looser one", function()
    -- Refuse a dash and a space in env
    for _, name in ipairs({ "A-B", "A B" }) do
        raises(function()
            dev_os.capture({ "true" }, { env = { [name] = "x" } })
        end, "variable name")
    end

    -- Take the same names in unset
    eq(dev_os.run({ "true" }, { unset = { "A-B", "A B" } }), 0)
end)

test("a relative stdout path resolves against the caller, not cwd", function()
    -- Make a directory with a subdirectory to use as the cwd
    local dir = support.tempdir()
    eq(dev_os.run({ "mkdir", "--", dir .. "/sub" }), 0)

    -- Redirect a run's stdout to a relative path
    child("o.run({'echo', 'hi'}, {cwd = 'sub', stdout = 'out.txt'})", { cwd = dir })
    eq(fs.read(dir .. "/out.txt"), "hi\n")
    ok(not fs.exists(dir .. "/sub/out.txt"), "the file must not land in cwd")

    -- Redirect an exec's stdout to a relative path
    child("o.exec({'echo', 'yo'}, {cwd = 'sub', stdout = 'out2.txt'})", { cwd = dir })
    eq(fs.read(dir .. "/out2.txt"), "yo\n")

    -- Remove the directory
    dev_os.run({ "rm", "-rf", "--", dir })
end)

test("a stdout path with spaces and quotes is appended to", function()
    -- Name a log file with spaces and a quote
    local dir = support.tempdir()
    local file = dir .. "/it's a log"

    -- Write to it twice
    dev_os.run({ "echo", "a" }, { stdout = file })
    dev_os.run({ "echo", "b" }, { stdout = file })

    -- Check the second write appended
    eq(fs.read(file), "a\nb\n")

    -- Remove the directory
    dev_os.run({ "rm", "-rf", "--", dir })
end)

test("exec merges stderr into stdout", function()
    local out = child("o.exec({'sh', '-c', 'echo out; echo err >&2'}, {stderr = 'stdout'})")
    eq(out, "out\nerr\n")
end)

test("unset removes a variable from the child, over the defaults too", function()
    -- Unset a variable named in the call's own options
    local probe = { "sh", "-c", 'printf %s "${A-unset}${B-unset}"' }
    eq(dev_os.capture(probe, { env = { A = "a", B = "b" }, unset = { "A" } }), "unsetb")

    -- Unset a variable named in the defaults
    dev_os.defaults.unset = { "B" }
    local out = dev_os.capture(probe, { env = { A = "a" } })

    -- Restore the defaults for later tests
    dev_os.defaults.unset = {}

    -- Check the default unset took effect
    eq(out, "aunset")
end)

test("open_nofollow, fstat and read_fd read a regular file through one descriptor", function()
    -- Open a file and stat it through one descriptor
    local dir = support.tempdir()
    assert(fs.write(dir .. "/f", "hello world"))
    local fd = assert(fs.open_nofollow(dir .. "/f"))
    local stat = assert(fs.fstat(fd))

    -- Check the stat names a regular file of this user
    eq(stat.kind, "file")
    eq(stat.size, 11)
    eq(stat.uid, tonumber((dev_os.capture({ "id", "-u" }))))

    -- Read the file in two parts through the same descriptor
    eq(fs.read_fd(fd, 5), "hello")
    eq(fs.read_fd(fd, 100), " world")

    -- Close the descriptor and remove the directory
    fs.close(fd)
    fs.remove(dir, { recursive = true })
end)

test("open_nofollow refuses a symbolic link and a missing file", function()
    -- Link to a real file
    local dir = support.tempdir()
    assert(fs.write(dir .. "/real", "x"))
    assert(fs.symlink(dir .. "/real", dir .. "/link"))

    -- Check the link is refused with a message
    local fd, message = fs.open_nofollow(dir .. "/link")
    eq(fd, nil)
    ok(type(message) == "string" and message ~= "", "expected a message")

    -- Check a missing file is refused
    eq((fs.open_nofollow(dir .. "/missing")), nil)

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("fstat names a directory and a FIFO, and opening a FIFO does not block", function()
    -- Make a directory and a FIFO
    local dir = support.tempdir()
    assert(fs.mkdir(dir .. "/d"))
    assert(dev_os.run({ "mkfifo", dir .. "/p" }) == 0, "mkfifo failed")

    -- Open and stat the directory
    local fd = assert(fs.open_nofollow(dir .. "/d"))
    eq(fs.fstat(fd).kind, "dir")
    fs.close(fd)

    -- Open and stat the FIFO without blocking
    fd = assert(fs.open_nofollow(dir .. "/p"))
    eq(fs.fstat(fd).kind, "other")
    fs.close(fd)

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("open_nofollow refuses a path with a NUL byte", function()
    eq((fs.open_nofollow("/tmp/a\0b")), nil)
end)

test("capture_timed collects output and the exit code with no stdin", function()
    local out, code = dev_os.capture_timed({ "sh", "-c", "cat; echo out; exit 3" }, 10)
    eq(out, "out\n")
    eq(code, 3)
    out = dev_os.capture_timed({ "sh", "-c", "echo out; echo err >&2" }, 10, { merge = true })
    eq(out, "out\nerr\n")
end)

test("capture_timed hands output to on_text while the command runs", function()
    -- Prepare a directory for the command's marker and a list for the chunks
    local dir = support.tempdir()
    local chunks = {}

    -- Run a command that waits for a marker the callback writes
    local out, code = dev_os.capture_timed(
        {
            "sh",
            "-c",
            "echo first; while [ ! -e seen ]; do sleep 0.1; done; echo second",
        },
        30,
        {
            cwd = dir,
            on_text = function(text: string)
                chunks[#chunks + 1] = text
                assert(fs.write(dir .. "/seen", "x"))
            end,
        }
    )

    -- Check the output arrived in pieces before the command ended
    eq(code, 0)
    eq(out, "first\nsecond\n")
    eq(table.concat(chunks), out)
    ok(#chunks >= 2, "the first line should arrive before the command ends")
end)

test("capture_timed leaves no defunct child under this process while the command runs", function()
    -- List the defunct children of this process
    local zombies
    local function defunct()
        local rows = dev_os.capture({ "ps", "-A", "-o", "ppid=,stat=" })
        local mine = tostring(dev_os.getpid())
        local found = {}
        for ppid, stat in rows:gmatch("(%d+)%s+(%S+)") do
            if ppid == mine and stat:sub(1, 1) == "Z" then
                found[#found + 1] = stat
            end
        end
        return found
    end

    -- Look for defunct children from inside a running command's callback
    dev_os.capture_timed({ "sh", "-c", "echo go; sleep 2" }, 30, {
        on_text = function()
            dev_os.nap(1)
            zombies = defunct()
        end,
    })

    -- Check none was found
    eq(zombies, {})
end)

test("capture_timed hands the input to the command", function()
    local out, code = dev_os.capture_timed({ "cat" }, 10, { input = "a b\n" })
    eq(out, "a b\n")
    eq(code, 0)
end)

test("capture_timed passes hostile words through unchanged", function()
    local out = dev_os.capture_timed({ "printf", "%s", "a b;$(id)'\"`" }, 10)
    eq(out, "a b;$(id)'\"`")
end)

local LEFT_RUNNING_TRIES = 20

local function left_running(pattern)
    local left = ""
    for _ = 1, LEFT_RUNNING_TRIES do
        left = dev_os.capture({ "pgrep", "-f", pattern }, { stderr = "null" })
        if left == "" then
            break
        end
        dev_os.run({ "sleep", WAIT_POLL_SECS })
    end
    return left
end

test("capture_timed stops a command and its children after the limit", function()
    -- Pick sleep lengths no other process shares
    local started = os.time()
    local pid = dev_os.capture({ "sh", "-c", "echo $$" }):match("%d+")
    local unique_secs = 1000000 + 2 * tonumber(pid)
    local first, second = unique_secs, unique_secs + 1

    -- Run a command with two sleeping children past a one-second limit
    local out, code = dev_os.capture_timed({
        "sh",
        "-c",
        ("echo before; sleep %d >/dev/null 2>&1 & sleep %d >/dev/null 2>&1; wait"):format(
            first,
            second
        ),
    }, 1, { merge = true })

    -- Check the limit stopped it promptly
    eq(code, 124)
    eq(out, "before\n")
    ok(os.time() - started < 30, "the limit should not take long")

    -- Check no child outlived it
    local left = left_running(("^sleep (%d|%d)$"):format(first, second))
    eq(left, "")
end)

test("capture_timed with reap kills what a finished command left running", function()
    -- Pick a sleep length no other process shares
    local pid = dev_os.capture({ "sh", "-c", "echo $$" }):match("%d+")
    local unique_secs = 1000000 + 4 * tonumber(pid)

    -- Run a command that exits and leaves a sleeper running
    local out, code = dev_os.capture_timed(
        { "sh", "-c", ("sleep %d & echo done"):format(unique_secs) },
        10,
        { merge = true, reap = true }
    )

    -- Check the command finished normally
    eq(code, 0)
    eq(out, "done\n")

    -- Check the sleeper was killed
    local left = left_running(("^sleep %d$"):format(unique_secs))
    eq(left, "")
end)

test("capture_timed survives a watcher that ended before its release", function()
    -- Have the command kill the watcher that leads its group and wait until it is defunct
    local command = 'w=$(ps -o pgid= -p $$ | tr -d " "); [ "$w" != "$$" ] || exit 3; '
        .. 'kill -KILL "$w"; until ps -o stat= -p "$w" | grep -q Z; do sleep 0.05; done; '
        .. "echo done"

    -- Run it in a dev whose failed exec left SIGPIPE at its default
    local snippet = "local dev_os = require('@dev/os'); dev_os.exec({ 'no-such-tool-xyz' }); "
        .. ("local out, code = dev_os.capture_timed({ 'sh', '-c', %q }, 10); "):format(command)
        .. "dev_os.stdout:write(out, code)"
    local out, code = dev_os.capture(support.eval(snippet))

    -- Check dev returned the command's output and status
    eq(code, 0)
    eq(out, "done\n0")
end)

test("capture_timed reports a command killed by a signal as 124", function()
    local _, code = dev_os.capture_timed({ "sh", "-c", "exec kill -TERM $$" }, 10)
    eq(code, 124)
end)

local CAPTURE_TIMED_LIMIT_SECS = 600

local function launch_capture_timed(command, tmp)
    local snippet = ("require('@dev/os').capture_timed({ 'sh', '-c', %q }, %d)"):format(
        command,
        CAPTURE_TIMED_LIMIT_SECS
    )
    local pid = dev_os.capture({
        "sh",
        "-c",
        [[TMPDIR="$3" "$1" -l "$2" </dev/null >/dev/null 2>&1 & echo $!]],
        "sh",
        runtime.exe,
        support.script(snippet),
        tmp,
    })
    return (pid:gsub("%s+$", ""))
end

local function process_listed(needle)
    local out = dev_os.capture({ "sh", "-c", "ps -axo args=" })
    return ("\n" .. out):find("\n" .. needle .. "\n", 1, true) ~= nil
end

local function wait_until(predicate)
    local WAIT_POLLS = 50
    for _ = 1, WAIT_POLLS do
        if predicate() then
            return true
        end
        dev_os.run({ "sleep", WAIT_POLL_SECS })
    end
    return predicate()
end

local function dir_empty(dir)
    return dev_os.capture({ "ls", dir }) == ""
end

local function unique_secs(factor)
    local pid = dev_os.capture({ "sh", "-c", "echo $$" }):match("%d+")
    return 1000000 + factor * tonumber(pid)
end

local function cleans_up_after(signal, factor)
    -- Launch a command with two sleeping children in a private temporary directory
    local first = unique_secs(factor)
    local second = first + 1
    local tmp = assert(fs.mktemp({ dir = true }))
    local pid = launch_capture_timed(("sleep %d & sleep %d; wait"):format(first, second), tmp)

    -- Wait until the command is running
    ok(
        wait_until(function()
            return process_listed("sleep " .. first)
        end),
        "the command should be running"
    )

    -- Signal the launcher and wait for the children and the directory to go
    dev_os.run({ "kill", signal, pid })
    local gone = wait_until(function()
        return not process_listed("sleep " .. first) and not process_listed("sleep " .. second)
    end)
    local removed = wait_until(function()
        return dir_empty(tmp)
    end)

    -- Remove the directory and check the cleanup happened
    fs.remove(tmp, { recursive = true })
    ok(gone, "the command and its children should be killed")
    ok(removed, "the temporary directory should be removed")
end

test("capture_timed cleans up when its process is terminated", function()
    cleans_up_after("-TERM", 6)
end)

test("capture_timed cleans up when its process is killed", function()
    cleans_up_after("-KILL", 8)
end)

local function children_of(dev_pid, marker)
    -- Name the text that opens the watcher script
    local WATCHER_TRAP = "trap '' INT TERM HUP"

    -- List every process with its parent, untruncated
    local out = dev_os.capture({ "sh", "-c", "ps -ax -ww -o pid=,ppid=,args=" })
    local rows = {}
    for pid, ppid, args in out:gmatch("(%d+)%s+(%d+)%s+([^\n]*)") do
        rows[#rows + 1] = { pid = pid, ppid = ppid, args = args }
    end

    -- Find the watcher and the command among the children of dev
    local watcher, command
    local found = {}
    for _, row in ipairs(rows) do
        if row.ppid == dev_pid then
            if not watcher and row.args:find(WATCHER_TRAP, 1, true) then
                watcher = row.pid
            elseif not command and row.args:find(marker, 1, true) then
                command = row.pid
            else
                found[#found + 1] = row.args
            end
        end
    end

    -- Keep every child of the watcher, which has none of its own
    for _, row in ipairs(rows) do
        if watcher and row.ppid == watcher then
            found[#found + 1] = row.args
        end
    end

    -- Report the stray rows and whether both expected children were seen
    return found, watcher ~= nil and command ~= nil
end

test("capture_timed starts no process while its command runs", function()
    -- Launch a command that sleeps under a marker
    local tmp = assert(fs.mktemp({ dir = true }))
    local marker = "sleep " .. unique_secs(10)
    local pid = launch_capture_timed(marker .. "; :", tmp)

    -- Wait until the command is running
    ok(
        wait_until(function()
            return process_listed(marker)
        end),
        "the command should be running"
    )

    -- Watch dev and its watcher for any child process while the command runs
    local WATCH_POLLS = 15
    local seen, saw_both = {}, false
    for poll = 1, WATCH_POLLS do
        local found, both = children_of(pid, marker)
        for _, args in ipairs(found) do
            seen[#seen + 1] = ("poll %d: %s"):format(poll, args)
        end
        saw_both = saw_both or both
        dev_os.run({ "sleep", WAIT_POLL_SECS })
    end

    -- Stop the command and remove its directory
    dev_os.run({ "kill", "-KILL", pid }, { stderr = "null" })
    wait_until(function()
        return not process_listed(marker)
    end)
    fs.remove(tmp, { recursive = true })

    -- Check some poll saw the watcher and the command under dev, with no other row
    ok(saw_both, "the probe should see the watcher and the command under dev")
    eq(table.concat(seen, "\n"), "")
end)

local function capture_timed_in(tmp, body, bin)
    -- Build the script and an env with the private temporary directory
    local snippet = "local dev_os = require('@dev/os'); " .. body
    local env = { TMPDIR = tmp }

    -- Put the stub directory first on the path when given one
    if bin then
        env.PATH = bin .. ":" .. dev_os.getenv("PATH")
    end

    -- Run the script in that env
    return dev_os.capture(support.eval(snippet), { env = env })
end

local function timed_dirs_gone(tmp)
    return wait_until(function()
        return dev_os.capture({ "ls", tmp }) == ""
    end)
end

local function stderr_of_capture_timed(body)
    local snippet = "local dev_os = require('@dev/os'); " .. body
    return dev_os.capture({
        "sh",
        "-c",
        [["$1" -l "$2" 2>&1 >/dev/null </dev/null]],
        "sh",
        runtime.exe,
        support.script(snippet),
    })
end

test("capture_timed writes no job-control lines to stderr", function()
    eq(stderr_of_capture_timed("dev_os.capture_timed({ 'true' }, 10)"), "")
    eq(stderr_of_capture_timed("dev_os.capture_timed({ 'sh', '-c', 'exit 3' }, 10)"), "")
end)

test("capture_timed still passes the command's own stderr through", function()
    local got = stderr_of_capture_timed("dev_os.capture_timed({ 'sh', '-c', 'echo err >&2' }, 10)")
    eq(got, "err\n")
end)

test("capture_timed leaves no defunct child once it returns", function()
    -- Write a script that counts defunct children after a run
    local body = "dev_os.capture_timed({ 'true' }, 10); "
        .. "local mine = tostring(dev_os.getpid()); local n = 0; "
        .. "for ppid, stat in dev_os.capture({ 'ps', '-A', '-o', 'ppid=,stat=' })"
        .. ":gmatch('(%d+)%s+(%S+)') do "
        .. "if ppid == mine and stat:sub(1, 1) == 'Z' then n = n + 1 end end; "
        .. "dev_os.stdout:write(n)"

    -- Run it in a private temporary directory, then remove the directory
    local tmp = assert(fs.mktemp({ dir = true }))
    local got = capture_timed_in(tmp, body)
    fs.remove(tmp, { recursive = true })

    -- Check no defunct child was left
    eq(got, "0")
end)

test("capture_timed leaves no temporary directory after a normal return", function()
    -- Give the run a private temporary directory so only its own directories show
    local tmp = assert(fs.mktemp({ dir = true }))

    -- Run a command that returns normally
    local out =
        capture_timed_in(tmp, "dev_os.stdout:write((dev_os.capture_timed({ 'echo', 'done' }, 10)))")
    local gone = timed_dirs_gone(tmp)
    fs.remove(tmp, { recursive = true })

    -- Check the output and that the directory is gone
    eq(out, "done\n")
    ok(gone, "the temporary directory should be removed")
end)

test("capture_timed returns 127 and no output for a program that is missing", function()
    local out, code = dev_os.capture_timed({ "dev-no-such-program" }, 10)
    eq(out, "")
    eq(code, 127)
end)

test("capture_timed with no seconds sets no limit and runs to completion", function()
    local started = os.time()
    local out, code = dev_os.capture_timed({ "sh", "-c", "sleep 2; echo done" }, 0)
    eq(out, "done\n")
    eq(code, 0)
    ok(os.time() - started >= 2, "the command should have been waited for")
end)

local function command(body)
    return table.concat({
        'local command = require("@dev/command")',
        "return command({",
        '    summary = "Register a cleanup.",',
        "    run = function()",
        (body:gsub("\n$", "")),
        "    end,",
        "})",
        "",
    }, "\n")
end

local function cleanup_project(source)
    local root = support.sandbox({ [".dev/commands/term.luau"] = command(source) }, {})
    assert(dev_os.run({ "chmod", "755", root .. "/.dev/commands/term.luau" }) == 0, "chmod failed")
    return root
end

local SURVIVE_SCRIPT = table.concat({
    'cd "$1" || exit 97',
    "trap '' HUP",
    '"$2" term >"$1/out" 2>&1 &',
    "pid=$!",
    "i=0",
    'while [ ! -e "$1/ready" ] && [ "$i" -lt "$3" ]; do sleep $4; i=$((i + 1)); done',
    'if [ ! -e "$1/ready" ]; then kill -KILL "$pid"; wait "$pid"; exit 99; fi',
    'kill -HUP "$pid"',
    "sleep 1",
    'if ! kill -0 "$pid" 2>/dev/null; then wait "$pid"; exit 96; fi',
    'kill -TERM "$pid"',
    "i=0",
    'while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$3" ]; do sleep $4; i=$((i + 1)); done',
    'if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; wait "$pid"; exit 98; fi',
    'wait "$pid"',
    "",
}, "\n")
local function child_env(root)
    return { CLEANUP_DIR = root, DEV_SELF = runtime.exe }
end

local function ran(root)
    return fs.read(root .. "/ran")
end

local function kill_child(root, signal)
    local code = dev_os.run({
        "sh",
        "-c",
        SIGNAL_SCRIPT,
        "sh",
        root,
        signal,
        runtime.exe,
        tostring(WAIT_TICKS),
        WAIT_POLL_SECS,
    }, { env = child_env(root) })
    return code
end

test("a command killed by SIGTERM runs its cleanup once and exits 143", function()
    -- Set up a command that registers a cleanup and waits
    local root = cleanup_project(WAIT_COMMAND)

    -- Signal it and check its exit and the cleanup it ran
    eq(kill_child(root, "TERM"), 143)
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a command killed by SIGHUP runs its cleanup once and exits 129", function()
    -- Set up a command that registers a cleanup and waits
    local root = cleanup_project(WAIT_COMMAND)

    -- Signal it and check its exit and the cleanup it ran
    eq(kill_child(root, "HUP"), 129)
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a command interrupted by SIGINT runs its cleanup once and exits 130", function()
    -- Set up a command that registers a cleanup and waits
    local root = cleanup_project(WAIT_COMMAND)

    -- Signal it and check its exit and the cleanup it ran
    eq(kill_child(root, "INT"), 130)
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

local READ_COMMAND = CLEANUP_COMMAND
    .. table.concat({
        'local fs = require("@dev/fs")',
        "local child = assert(dev_os.spawn({",
        [[    "sh", "-c", 'echo $$ >"$1/child"; echo first; exec sleep 30', "sh", dir,]],
        [[}, { stdout = "pipe" }))]],
        "local lines = child:lines()",
        'assert(lines() == "first")',
        'assert(fs.write(dir .. "/ready", ""))',
        "lines()",
        "return 0",
        "",
    }, "\n")

local WRITE_COMMAND = CLEANUP_COMMAND
    .. table.concat({
        'local fs = require("@dev/fs")',
        [[local child = assert(dev_os.spawn({ "sleep", "30" }, { stdin = "pipe" }))]],
        'assert(fs.write(dir .. "/child", tostring(child.pid)))',
        'assert(fs.write(dir .. "/ready", ""))',
        [[child.stdin:write(string.rep("x", 1048576))]],
        "return 0",
        "",
    }, "\n")

local function child_is_gone(root)
    local pid = (assert(fs.read(root .. "/child")):gsub("%s+$", ""))
    return dev_os.run({ "kill", "-0", pid }, { stderr = "null" }) ~= 0
end

test("a SIGINT while reading lines stops the child and exits 130", function()
    -- Set up a command that reads a child's lines and blocks on the second
    local root = cleanup_project(READ_COMMAND)

    -- Interrupt it and check its exit, its cleanup and that the child is gone
    eq(kill_child(root, "INT"), 130)
    eq(ran(root), "cleanup\n")
    ok(child_is_gone(root), "the child should have been stopped")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a SIGINT while a write waits on a full pipe stops the child and exits 130", function()
    -- Set up a command that writes more than a pipe holds to a child that never reads
    local root = cleanup_project(WRITE_COMMAND)

    -- Interrupt it and check its exit, its cleanup and that the child is gone
    eq(kill_child(root, "INT"), 130)
    eq(ran(root), "cleanup\n")
    ok(child_is_gone(root), "the child should have been stopped")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a SIGTERM or SIGHUP during a pipe wait stops the child and exits 143 or 129", function()
    for _, source in { READ_COMMAND, WRITE_COMMAND } do
        for signal, status in { TERM = 143, HUP = 129 } do
            -- Set up a command that waits on a pipe
            local root = cleanup_project(source)

            -- Signal it and check its exit, its cleanup and that the child is gone
            eq(kill_child(root, signal), status)
            eq(ran(root), "cleanup\n")
            ok(child_is_gone(root), "the child should have been stopped")

            -- Remove the sandbox
            fs.remove(root, { recursive = true })
        end
    end
end)

test("a nohup'd command survives SIGHUP and still stops on SIGTERM", function()
    -- Skip hosts without a procfs
    if not fs.exists("/proc/self/status") then
        return
    end

    -- Set up a command that registers a cleanup and waits
    local root = cleanup_project(WAIT_COMMAND)

    -- Hang it up, then terminate it
    local code = dev_os.run({
        "sh",
        "-c",
        SURVIVE_SCRIPT,
        "sh",
        root,
        runtime.exe,
        tostring(WAIT_TICKS),
        WAIT_POLL_SECS,
    }, { env = child_env(root) })

    -- Check its exit and the cleanup it ran
    eq(code, 143)
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a Lua error runs the cleanup once", function()
    -- Set up a command that registers a cleanup, then raises
    local root = cleanup_project(CLEANUP_COMMAND .. 'error("boom")\n')

    -- Run it
    local _, code = dev_os.capture({ runtime.exe, "term" }, {
        cwd = root,
        stderr = "stdout",
        env = child_env(root),
    })

    -- Check it failed and the cleanup ran
    eq(code, 1)
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("a normal exit runs the cleanup once", function()
    -- Set up a command that registers a cleanup, then returns 4
    local root = cleanup_project(CLEANUP_COMMAND .. "return 4\n")

    -- Run it
    local out, code = dev_os.capture({ runtime.exe, "term" }, {
        cwd = root,
        stderr = "stdout",
        env = child_env(root),
    })

    -- Check its exit and output and that the cleanup ran
    eq(code, 4)
    eq(out, "")
    eq(ran(root), "cleanup\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

test("cleanups run newest first and one that raises does not stop the rest", function()
    -- Register three cleanups, the middle one raising
    local root = cleanup_project(table.concat({
        "-- Register cleanups.",
        'local dev_os = require("@dev/os")',
        'local dir = dev_os.getenv("CLEANUP_DIR")',
        "local function note(text)",
        '    assert(require("@dev/fs").append(dir .. "/ran", text .. "\\n"))',
        "end",
        "dev_os.on_exit(function()",
        '    note("first")',
        "end)",
        "dev_os.on_exit(function()",
        '    error("bad")',
        "end)",
        "dev_os.on_exit(function()",
        '    note("third")',
        "end)",
        "return 0",
        "",
    }, "\n"))

    -- Run the command to a normal exit
    local _, code = dev_os.capture({ runtime.exe, "term" }, {
        cwd = root,
        stderr = "null",
        env = child_env(root),
    })

    -- Check the exit and that the cleanups ran newest first
    eq(code, 0)
    eq(ran(root), "third\nfirst\n")

    -- Remove the sandbox
    fs.remove(root, { recursive = true })
end)

local RANDOM_COUNTS = { 1, 4, 16 }
local ENTROPY_DRAWS = 1000

test("random_bytes returns the count asked for and entropy stays in range", function()
    for _, count in ipairs(RANDOM_COUNTS) do
        eq(#assert(dev_os.random_bytes(count)), count)
    end
    for _ = 1, ENTROPY_DRAWS do
        local fraction = turn.entropy()
        ok(fraction >= 0 and fraction < 1, tostring(fraction))
    end
end)
