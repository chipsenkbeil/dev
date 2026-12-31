--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local support = require("./support")

local function eval(code)
    return os.capture(support.eval(code), { stderr = "stdout" })
end

test("note writes the message and a newline to standard error", function()
    local out, code = eval("require('@dev/command').note('dev sync: nothing to pull')")
    eq(code, 0)
    eq(out, "dev sync: nothing to pull\n")
end)

test("relay writes nothing for an empty text", function()
    local out, code = eval("require('@dev/command').relay('')")
    eq(code, 0)
    eq(out, "")
end)

test("relay drops one trailing newline and adds the newline say writes", function()
    eq((eval("require('@dev/command').relay('one\\n')")), "one\n")
    eq((eval("require('@dev/command').relay('plain')")), "plain\n")
end)

test("relay keeps the second of two trailing newlines", function()
    eq((eval("require('@dev/command').relay('two\\n\\n')")), "two\n\n")
end)

test("no_args refuses a stray argument with one message", function()
    local out, code = eval("require('@dev/command').no_args({ name = 'lint', argv = { 'extra' } })")
    eq(code, 2)
    eq(out, "dev lint: Unknown argument extra. This command takes no positional arguments.\n")
end)

test("say writes the message and a newline to standard output", function()
    local out, code = eval("require('@dev/command').say('dev sync: nothing to pull')")
    eq(code, 0)
    eq(out, "dev sync: nothing to pull\n")
end)

test("usage_line prints a required flag bare and an optional flag in brackets", function()
    -- Build the usage line of a spec with one flag of each kind and both argument kinds
    local command = require("@dev/command")
    local line = command.usage_line("demo run", {
        flags = {
            { name = "reason", kind = "string", required = true },
            { name = "force", kind = "boolean" },
            { name = "limit", kind = "integer", required = false },
        },
        args = { { name = "card", required = true }, { name = "extra" } },
    })

    -- Expect only the optional flags and the optional argument bracketed
    eq(line, "usage: dev demo run --reason NAME [--force] [--limit N] <card> [extra]")
end)

test("calling dev.command checks the spec and names a wrong field", function()
    local out, code = eval("require('@dev/command')({ colour = 1, run = function() end })")
    ok(code ~= 0)
    ok(out:find("`colour`", 1, true), out)
end)

test("load returns the reserved flag code for a spec that declares -h", function()
    -- Load the modules the spec check needs
    local fs = require("@dev/fs")
    local testenv = require("@dev/testenv")
    local command = require("@dev/command")
    local spec = require("@dev/spec")

    -- Write a spec that declares -h as a short flag
    local path = testenv.tempdir() .. "/a.luau"
    assert(fs.write(
        path,
        table.concat({
            'local command = require("@dev/command")',
            "return command({",
            '    summary = "Do a thing",',
            '    flags = { { name = "x", short = "h", kind = "boolean", help = "X" } },',
            "    run = function() end,",
            "})",
            "",
        }, "\n")
    ))

    -- Load it and see the reserved flag code
    local loaded, reason, code = command.load(path)
    eq(loaded, nil)
    ok(reason, "load names why the spec is refused")
    eq(code, spec.Reason.RESERVED_FLAG)
end)
