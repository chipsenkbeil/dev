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
