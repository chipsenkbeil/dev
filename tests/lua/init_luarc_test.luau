--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local setup = require("@dev/cmd/setup")
local support = require("./support")

local LUALS = ".dev/types/luals"
local LIB = ".dev/lib"

local function doc_of(root)
    return json.decode(assert(fs.read(root .. "/.luarc.json")))
end

test("init writes a .luarc.json whose library holds the luals folder and .dev/lib", function()
    -- Write the file into an empty directory
    local root = support.tempdir()
    eq(setup.write_luarc(root, false), "created")

    -- Expect both folders in workspace.library
    eq(doc_of(root), { workspace = { library = { LUALS, LIB } } })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes no .luarc.json on a dry run", function()
    -- Write the file on a dry run
    local root = support.tempdir()
    eq(setup.write_luarc(root, true), "created")

    -- Leave no file behind
    eq(fs.exists(root .. "/.luarc.json"), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init skips a second write and leaves the file byte-identical", function()
    -- Write the file once
    local root = support.tempdir()
    eq(setup.write_luarc(root, false), "created")
    local text = assert(fs.read(root .. "/.luarc.json"))

    -- Write it again and keep it
    eq(setup.write_luarc(root, false), "kept")
    eq(assert(fs.read(root .. "/.luarc.json")), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init merges the two folders into an existing .luarc.json", function()
    -- Start from a file with its own keys and library entry
    local root = support.tempdir()
    local text = table.concat({
        '{ "runtime": { "version": "Lua 5.4" },',
        ' "workspace": { "library": ["/opt/x"], "checkThirdParty": false } }',
        "",
    }, "\n")
    assert(fs.write(root .. "/.luarc.json", text))

    -- Write the file
    eq(setup.write_luarc(root, false), "refreshed")

    -- Keep what was there and add the two folders
    local doc = doc_of(root)
    eq(doc.runtime, { version = "Lua 5.4" })
    eq(doc.workspace.checkThirdParty, false)
    eq(doc.workspace.library, { "/opt/x", LUALS, LIB })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init adds a workspace to a file that has none", function()
    -- Start from a file with another key only
    local root = support.tempdir()
    assert(fs.write(root .. "/.luarc.json", '{ "runtime": { "version": "Lua 5.4" } }\n'))

    -- Write the file
    eq(setup.write_luarc(root, false), "refreshed")

    -- Keep the key and add the library
    local doc = doc_of(root)
    eq(doc.runtime, { version = "Lua 5.4" })
    eq(doc.workspace, { library = { LUALS, LIB } })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init reads a leading ./ as the same library entry", function()
    -- Start from a file that lists the luals folder with a leading ./
    local root = support.tempdir()
    local text = '{ "workspace": { "library": ["./.dev/types/luals"] } }\n'
    assert(fs.write(root .. "/.luarc.json", text))

    -- Write the file
    eq(setup.write_luarc(root, false), "refreshed")

    -- Keep the entry as written and add .dev/lib
    eq(doc_of(root).workspace.library, { "./.dev/types/luals", LIB })

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init skips a .luarc.json that lists both folders and keeps it as it is", function()
    -- Start from a file that lists both folders in its own layout
    local root = support.tempdir()
    local text = table.concat({
        "{",
        '  "workspace": { "library": [".dev/lib", "./.dev/types/luals"] }',
        "}",
        "",
    }, "\n")
    assert(fs.write(root .. "/.luarc.json", text))

    -- Write the file and keep it
    eq(setup.write_luarc(root, false), "kept")

    -- Leave the file as it was
    eq(assert(fs.read(root .. "/.luarc.json")), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

---The files init leaves as they are, by case name.
local LEFT = {
    ["a comment"] = table.concat({ "{ // comment", ' "workspace": {} }', "" }, "\n"),
    ["an array root"] = '["a"]\n',
    ["a string root"] = '"a"\n',
    ["a workspace that is not an object"] = '{ "workspace": 1 }\n',
    ["a library that is not a list"] = '{ "workspace": { "library": "x" } }\n',
    ["a library that is an object"] = '{ "workspace": { "library": {} } }\n',
    ["a library that is null"] = '{ "workspace": { "library": null } }\n',
}

for name, text in LEFT do
    test(`init leaves a .luarc.json with {name} as it is`, function()
        -- Start from the file
        local root = support.tempdir()
        assert(fs.write(root .. "/.luarc.json", text))

        -- Write the file and leave it
        local outcome, message = setup.write_luarc(root, false)
        eq(outcome, "left")
        ok(message:find("workspace.library", 1, true), message)

        -- Leave the file as it was
        eq(assert(fs.read(root .. "/.luarc.json")), text)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)
end

test("init run writes .luarc.json, keeps it on a rerun and prints a left file's entries", function()
    -- Run init on a fresh project
    local root = assert(fs.realpath(support.tempdir()))
    local script = string.format(
        "require('@dev/cmd/setup').run({ name = 'demo' }, { root = %q, verbose = 0 })",
        root
    )
    local function run_init()
        local out, code
        support.with_user_config("", function()
            out, code = os.capture(support.eval(script), { stderr = "stdout" })
        end)
        eq(code, 0, out)
        return out
    end
    ok(run_init():find("created: .luarc.json", 1, true))
    local text = assert(fs.read(root .. "/.luarc.json"))

    -- Rerun it and keep the file
    ok(run_init():find("kept: .luarc.json (workspace.library holds", 1, true))
    eq(assert(fs.read(root .. "/.luarc.json")), text)

    -- Start from a file with a comment and rerun
    local held = table.concat({ "{ // comment", "}", "" }, "\n")
    assert(fs.write(root .. "/.luarc.json", held))
    local out = run_init()
    local entry = "add .dev/types/luals and .dev/lib to workspace.library in .luarc.json"
    ok(out:find(entry, 1, true), out)
    eq(assert(fs.read(root .. "/.luarc.json")), held)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)
