--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local setup = require("@dev/cmd/setup")
local support = require("./support")

local function aliases_of(root)
    return json.decode(assert(fs.read(root .. "/.luaurc"))).aliases
end

test("init writes a .luaurc that aliases lib and dev", function()
    -- Write the file into an empty directory
    local root = support.tempdir()
    eq(setup.write_luaurc(root, false), "created")

    -- Alias lib to ./.dev/lib
    eq(aliases_of(root), { lib = "./.dev/lib", dev = "./.dev/types" })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes nothing on a dry run", function()
    -- Write the file on a dry run
    local root = support.tempdir()
    eq(setup.write_luaurc(root, true), "created")

    -- Leave no file behind
    eq(fs.exists(root .. "/.luaurc"), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init merges the lib and dev aliases into an existing .luaurc", function()
    -- Start from a file with its own globals and aliases
    local root = support.tempdir()
    assert(fs.write(root .. "/.luaurc", '{ "globals": ["arg"], "aliases": { "other": "x" } }\n'))

    -- Write the file
    eq(setup.write_luaurc(root, false), "refreshed")

    -- Keep what was there and add the two aliases
    local doc = json.decode(assert(fs.read(root .. "/.luaurc")))
    eq(doc.globals, { "arg" })
    eq(doc.aliases, { other = "x", lib = "./.dev/lib", dev = "./.dev/types" })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init adds the dev alias beside a lib alias that already has the right value", function()
    -- Start from a file that sets the lib alias to the value init writes
    local root = support.tempdir()
    assert(fs.write(root .. "/.luaurc", '{ "aliases": { "lib": "./.dev/lib" } }\n'))

    -- Write the file
    eq(setup.write_luaurc(root, false), "refreshed")

    -- Keep the lib alias and add dev
    eq(aliases_of(root), { lib = "./.dev/lib", dev = "./.dev/types" })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

---The `.luaurc` files init leaves as they are, with the alias each one clashes on.
local CLASH = {
    { case = "lib", alias = "lib", text = '{ "aliases": { "lib": "src" } }\n' },
    { case = "lib without ./", alias = "lib", text = '{ "aliases": { "lib": ".dev/lib" } }\n' },
    { case = "dev", alias = "dev", text = '{ "aliases": { "dev": "types" } }\n' },
}

for _, clash in CLASH do
    test(`init leaves a .luaurc whose {clash.case} alias is another value and names it`, function()
        -- Start from the file
        local root = support.tempdir()
        assert(fs.write(root .. "/.luaurc", clash.text))

        -- Write the file and leave it
        local outcome, message = setup.write_luaurc(root, false)
        eq(outcome, "left")
        ok(message:find(`the alias {clash.alias} is set to`, 1, true), message)

        -- Add no alias and keep the file as it was
        eq(assert(fs.read(root .. "/.luaurc")), clash.text)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)
end

if os.which("luau-analyze") then
    test("a strict file requiring @lib/x type-checks clean under the init .luaurc", function()
        -- Write the init .luaurc, a library module and a strict file that requires it
        local root = support.tempdir()
        eq(setup.write_luaurc(root, false), "created")
        assert(fs.mkdir(root .. "/.dev/lib", { parents = true }))
        assert(fs.write(root .. "/.dev/lib/x.luau", "return { n = 1 }\n"))
        local source = table.concat({
            "--!strict",
            'local x = require("@lib/x")',
            "local n: number = x.n",
            "return n",
            "",
        }, "\n")
        assert(fs.write(root .. "/a.luau", source))

        -- Expect no finding
        local out, code = os.capture(
            { "luau-analyze", "a.luau" },
            { cwd = root, stderr = "stdout" }
        )
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)
end

test("init keeps a .luaurc that sets both aliases to the values it writes", function()
    -- Start from a file that sets both aliases
    local root = support.tempdir()
    local text = '{ "aliases": { "lib": "./.dev/lib", "dev": "./.dev/types" } }\n'
    assert(fs.write(root .. "/.luaurc", text))

    -- Write the file and keep it
    eq(setup.write_luaurc(root, false), "kept")

    -- Leave the file as it was
    eq(assert(fs.read(root .. "/.luaurc")), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init leaves a .luaurc it cannot read as plain JSON", function()
    -- Start from a file with a comment in it
    local root = support.tempdir()
    local text = table.concat({ "{ // comment", ' "aliases": {} }', "" }, "\n")
    assert(fs.write(root .. "/.luaurc", text))

    -- Write the file and leave it
    local outcome, message = setup.write_luaurc(root, false)
    eq(outcome, "left")
    ok(message:find("holds comments", 1, true), message)

    -- Leave the file as it was
    eq(assert(fs.read(root .. "/.luaurc")), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init dies when the config it would add a board section to does not parse", function()
    -- Start from a jj project whose config is not TOML
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.jj"))
    assert(fs.mkdir(root .. "/.dev"))
    local text = "[board\n"
    assert(fs.write(root .. "/.dev/config.toml", text))

    -- Run init on it
    local script = string.format(
        "require('@dev/cmd/setup').run({ name = 'demo' }, { root = %q, verbose = 0 })",
        root
    )
    local out, code = os.capture(support.eval(script), { stderr = "stdout" })

    -- Expect the failure and a config left as it was
    eq(code, 1)
    ok(out:find("Cannot write .dev/config.toml.", 1, true), out)
    eq(assert(fs.read(root .. "/.dev/config.toml")), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)
