--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local registry = require("@dev/registry")
local support = require("./support")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

local function source(path)
    return assert(fs.read(path), path)
end

local function without(flags, skip)
    local out = {}
    for _, flag in ipairs(flags) do
        if not skip[flag] then
            out[#out + 1] = flag
        end
    end
    return out
end

local function project(files)
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    for name, text in pairs(files) do
        assert(fs.write(root .. "/.dev/commands/" .. name, text))
    end
    return root
end

local function run(root, args)
    local argv = { support.DEV }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return os.capture(argv, {
        cwd = root,
        stderr = "stdout",
        env = { CI = "", DEV_REMOTE = "0", XDG_CONFIG_HOME = root .. "/config" },
        unset = { "DEV_LOCAL" },
    })
end

test("--local exports DEV_LOCAL to a command and no flag leaves it unset", function()
    -- Make a command that prints DEV_LOCAL
    local root = project({
        ["probe.luau"] = table.concat({
            'local command = require("@dev/command")',
            'local os = require("@dev/os")',
            'return command({ summary = "Probe", run = function()',
            '    print("DEV_LOCAL=" .. tostring(os.getenv("DEV_LOCAL")))',
            "end })",
            "",
        }, "\n"),
    })

    -- Run it with and without the flag
    eq(run(root, { "--local", "probe" }), "DEV_LOCAL=1\n")
    eq(run(root, { "probe" }), "DEV_LOCAL=nil\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("the binary takes each global flag the registry lists before the command", function()
    -- Try each flag that takes no value
    local root = project({})
    local skip =
        { ["-C"] = true, ["--agent"] = true, ["--agent-key"] = true, ["--job-timeout"] = true }
    for _, flag in ipairs(without(registry.GLOBAL_FLAGS, skip)) do
        local out = run(root, { flag, "help" })
        ok(not out:find("is not a global flag", 1, true), flag .. ": " .. out)
    end

    -- Try the flags that take a value
    local out = run(root, { "--agent", "x/y", "help" })
    ok(not out:find("is not a global flag", 1, true), out)
    out = run(root, { "--agent-key", "0123abcd", "help" })
    ok(not out:find("is not a global flag", 1, true), out)
    out = run(root, { "-C", root, "help" })
    ok(not out:find("is not a global flag", 1, true), out)
    out = run(root, { "--job-timeout", "5m", "help" })
    ok(not out:find("is not a global flag", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a word that is not a global flag before the command is a usage error", function()
    -- Run help with an unknown flag before it
    local root = project({})
    local out, code = run(root, { "--nope", "help" })

    -- Refuse the flag by name
    eq(code, 2)
    ok(out:find("The flag `--nope` is not a global flag of dev.", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

local function command_file(body)
    return table.concat({
        'local command = require("@dev/command")',
        'local os = require("@dev/os")',
        'return command({ summary = "Probe", run = function(_opts, _args, ctx)',
        body,
        "end })",
        "",
    }, "\n")
end

---The commands that each speak at one level, one file apiece.
local VOICES = {
    ["dies.luau"] = command_file(table.concat({
        'command.note("hidden")',
        'command.die("fatal")',
    }, "\n")),
    ["misuse.luau"] = command_file(table.concat({
        'command.note("hidden")',
        'command.usage_error(ctx, "bad words")',
    }, "\n")),
    ["chatty.luau"] = command_file(table.concat({
        'command.note("n1")',
        'command.warn("w1")',
        'command.say("out")',
    }, "\n")),
    ["refuse.luau"] = command_file(table.concat({
        'command.note("held a")',
        'command.warn("held b")',
        "return 1",
    }, "\n")),
    ["fail.luau"] = command_file(table.concat({
        'command.note("hidden")',
        'command.error("boom")',
        "return 1",
    }, "\n")),
    ["flood.luau"] = command_file(table.concat({
        "for number = 1, 45 do",
        '    command.note("n" .. number)',
        "end",
        "return 1",
    }, "\n")),
    ["child.luau"] = command_file(table.concat({
        'command.say("out")',
        'os.run({ "sh", "-c", "echo childout; echo childerr >&2" })',
    }, "\n")),
}

local function voices(words, env, root)
    local own = root or project(VOICES)
    local out, code, err = support.dev(own, words, { split = true, env = env })
    if not root then
        fs.remove(own, { recursive = true })
    end
    return out, code, err
end

test("quiet hides every note of a command that succeeds", function()
    -- Run a command that notes, warns and says under -q
    local out, code, err = voices({ "-q", "chatty" })
    eq({ out, code, err }, { "out\n", 0, "" })

    -- Check the default level shows the same notes
    out, code, err = voices({ "chatty" })
    eq({ out, code, err }, { "out\n", 0, "n1\nw1\n" })
end)

test("quiet prints the held lines only when a failure wrote no error", function()
    -- Fail with notes and no error line
    local out, code, err = voices({ "-q", "refuse" })
    eq({ out, code, err }, { "", 1, "held a\nheld b\n" })

    -- Fail after an error line, which prints alone
    out, code, err = voices({ "-q", "fail" })
    eq({ out, code, err }, { "", 1, "boom\n" })

    -- Fail after more notes than dev holds, so it counts the older ones dropped
    out, code, err = voices({ "-q", "flood" })
    eq(code, 1)
    local lines = {}
    for line in err:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    eq(#lines, 41)
    eq(lines[1], "Dev dropped 5 older lines that -q held back.")
    eq(lines[2], "n6")
    eq(lines[41], "n45")
end)

test("quiet shows the error line of die and usage_error and holds the notes", function()
    -- Die after a note
    local out, code, err = voices({ "-q", "dies" })
    eq({ out, code, err }, { "", 1, "fatal\n" })

    -- Misuse after a note
    out, code, err = voices({ "-q", "misuse" })
    eq({ out, code, err }, { "", 2, "dev misuse: bad words\nusage: dev misuse\n" })
end)

test("silent writes no byte on either stream and keeps the exit code", function()
    -- Check the default level writes on both streams
    local root = project(VOICES)
    local out, _, err = voices({ "child" }, nil, root)
    eq({ out, err }, { "out\nchildout\n", "childerr\n" })

    -- Run each command under every spelling of silence, over -v and VERBOSE
    local spellings = {
        { "-qq" },
        { "-q", "-q" },
        { "--silent" },
        { "-vvvv", "--silent" },
        { "-qq", "-vvvv" },
    }
    local expected = { chatty = 0, refuse = 1, fail = 1, child = 0, help = 0 }
    for _, words in ipairs(spellings) do
        for name, want in pairs(expected) do
            local argv = { table.unpack(words) }
            argv[#argv + 1] = name
            local seen_out, code, seen_err = voices(argv, { VERBOSE = "4" }, root)
            eq({ name, seen_out, code, seen_err }, { name, "", want, "" })
        end
    end

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("standard output holds the same bytes from q to four v", function()
    -- Run a command that says one line at each verbosity
    for _, words in ipairs({ { "-q" }, {}, { "-v" }, { "-vv" }, { "-vvv" }, { "-vvvv" } }) do
        local argv = { table.unpack(words) }
        argv[#argv + 1] = "chatty"
        local out, code = voices(argv)
        eq({ table.concat(words, " "), out, code }, { table.concat(words, " "), "out\n", 0 })
    end
end)

test("the help table lists q quiet qq and silent", function()
    -- Read the global flags table of a help page
    local out = voices({ "help", "help" })

    -- Find each flag as a row of its own
    for _, flag in ipairs({ "-q", "--quiet", "-qq", "--silent" }) do
        ok(out:find("\n  " .. flag:gsub("%p", "%%%0") .. " +%S"), `{flag}\n{out}`)
    end
end)

local function escaped(flag)
    return (flag:gsub("%p", "%%%0"))
end

local function unmatched(text, flags, before, after)
    local out = {}
    for _, flag in ipairs(flags) do
        if not text:find(before .. escaped(flag) .. after) then
            out[#out + 1] = flag
        end
    end
    return out
end

test("help names each global flag as a table row", function()
    local help = source(REPO .. "/luau/dev/help.luau")
    local flags = without(registry.GLOBAL_FLAGS, { ["--verbose"] = true })
    eq(unmatched(help, flags, '{%s*"', '[ "]'), {})
end)

test("flags.md lists each global flag as a bullet", function()
    -- Collect the flags the doc lists as bullets
    local docs = source(REPO .. "/docs/flags.md")
    local listed = {}
    for head in docs:gmatch("\n%- ([^\n]-):") do
        for flag in head:gmatch("`(%-[%w%-]+)") do
            listed[flag] = true
        end
    end

    -- Find each registry flag the doc misses
    local out = {}
    for _, flag in ipairs(registry.GLOBAL_FLAGS) do
        if not listed[flag] then
            out[#out + 1] = flag
        end
    end

    -- Miss none
    eq(out, {})
end)
