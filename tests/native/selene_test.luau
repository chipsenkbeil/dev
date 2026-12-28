--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")
local selene = require("@dev/selene")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

-- Make a project folder holding the files, given by name and text, and give its path
local function project(files)
    local dir = assert(fs.mktemp({ prefix = "selene-test", dir = true }))
    assert(fs.mkdir(`{dir}/conf`))
    for name, text in files do
        assert(fs.write(`{dir}/{name}`, text))
    end
    return dir
end

-- Check the files of a project, then remove it
local function run(files, listed, opts)
    local dir = project(files)
    local findings, reason = selene.check(dir, listed, opts)
    fs.remove(dir, { recursive = true })
    return findings, reason
end

local UNUSED = table.concat({ "local used = 1", "local unused = 2", "return used", "" }, "\n")
local ALLOW_UNUSED = table.concat({ "[lints]", 'unused_variable = "allow"', "" }, "\n")
local PRINT_GADGET = table.concat({ "print(gadget)", "" }, "\n")

check("check reports an unused local with its line, column, rule and message", function()
    local findings = run({ ["a.lua"] = UNUSED }, { "a.lua" })
    assert(findings and #findings == 1)
    local found = findings[1]
    assert(found.file == "a.lua" and found.line == 2 and found.column == 7, found.line)
    assert(found.rule == "unused_variable")
    assert(found.message == "unused is assigned a value, but never used", found.message)
end)

check("check reports nothing for a clean file", function()
    local clean = table.concat({ "local used = 1", "return used", "" }, "\n")
    local findings = run({ ["a.lua"] = clean }, { "a.lua" })
    assert(findings and #findings == 0)
end)

check("check reports nothing when no file is listed", function()
    local findings = run({ ["a.lua"] = UNUSED }, {})
    assert(findings and #findings == 0)
end)

check("check reports each listed file under its own name", function()
    local files = { ["a.lua"] = UNUSED, ["b.lua"] = table.concat({ "local x = 1", "" }, "\n") }
    local findings = run(files, { "a.lua", "b.lua" })
    assert(findings and #findings == 2)
    assert(findings[1].file == "a.lua" and findings[2].file == "b.lua")
end)

check("check reads selene.toml at the root, where a lint set to allow reports nothing", function()
    local findings = run({ ["a.lua"] = UNUSED, ["selene.toml"] = ALLOW_UNUSED }, { "a.lua" })
    assert(findings and #findings == 0)
end)

check("check checks a listed file that an exclude glob in selene.toml matches", function()
    local exclude = table.concat({ 'exclude = ["*.lua"]', "" }, "\n")
    local findings = run({ ["a.lua"] = UNUSED, ["selene.toml"] = exclude }, { "a.lua" })
    assert(findings and #findings == 1)
end)

check("check reports a global outside Lua 5.1 as undefined with no selene.toml", function()
    local findings = run({ ["a.lua"] = table.concat({ "print(bit32)", "" }, "\n") }, { "a.lua" })
    assert(findings and #findings == 1)
    assert(findings[1].rule == "undefined_variable", findings[1].rule)
end)

check("check reads the config path it is given, which selene.toml at the root is not", function()
    local files = { ["a.lua"] = UNUSED, ["conf/lint.toml"] = ALLOW_UNUSED }
    local findings = run(files, { "a.lua" }, { config = "conf/lint.toml" })
    assert(findings and #findings == 0)
    local plain = run({ ["a.lua"] = UNUSED }, { "a.lua" })
    assert(plain and #plain == 1)
end)

check("check reads the std files of a given config from its folder and not the root", function()
    local std = table.concat({ "base: lua51", "globals:", "  gadget:", "    any: true", "" }, "\n")
    local files = {
        ["a.lua"] = PRINT_GADGET,
        ["conf/lint.toml"] = table.concat({ 'std = "x"', "" }, "\n"),
        ["conf/x.yml"] = std,
    }
    local findings = run(files, { "a.lua" }, { config = "conf/lint.toml" })
    assert(findings and #findings == 0, findings and findings[1] and findings[1].message)
    files["x.yml"] = std
    files["conf/x.yml"] = nil
    local root_only, reason = run(files, { "a.lua" }, { config = "conf/lint.toml" })
    assert(root_only == nil and reason:find("std x", 1, true), reason)
end)

check("check chains std files by their base, so love declares love, jit and print", function()
    local files = {
        ["a.lua"] = table.concat({ "print(love, jit)", "" }, "\n"),
        ["selene.toml"] = table.concat({ 'std = "love"', "" }, "\n"),
        ["love.yml"] = table.concat(
            { "base: luajit", "globals:", "  love:", "    any: true", "" },
            "\n"
        ),
        ["luajit.yml"] = table.concat(
            { "base: lua51", "globals:", "  jit:", "    any: true", "" },
            "\n"
        ),
    }
    local findings = run(files, { "a.lua" })
    assert(findings and #findings == 0, findings and findings[1] and findings[1].message)
end)

check("check lets a std file remove a global its base declares", function()
    local files = {
        ["a.lua"] = table.concat({ "print(1)", "" }, "\n"),
        ["selene.toml"] = table.concat({ 'std = "strict"', "" }, "\n"),
        ["strict.yml"] = table.concat(
            { "base: lua51", "globals:", "  print:", "    removed: true", "" },
            "\n"
        ),
    }
    local findings = run(files, { "a.lua" })
    assert(findings and #findings == 1)
    assert(findings[1].rule == "undefined_variable", findings[1].rule)
end)

check("check reads a std file in place of a built-in of the same name", function()
    local shadow = table.concat({ "print(shadow)", "" }, "\n")
    local files = {
        ["a.lua"] = shadow,
        ["selene.toml"] = table.concat({ 'std = "lua51"', "" }, "\n"),
        ["lua51.yml"] = table.concat({
            "globals:",
            "  shadow:",
            "    any: true",
            "  print:",
            "    any: true",
            "",
        }, "\n"),
    }
    local findings = run(files, { "a.lua" })
    assert(findings and #findings == 0, findings and findings[1] and findings[1].message)
    local built_in = run({ ["a.lua"] = shadow }, { "a.lua" })
    assert(built_in and #built_in == 1)
end)

check("check splits std on + and reads a yaml extension", function()
    local files = {
        ["a.lua"] = table.concat({ "print(extra)", "" }, "\n"),
        ["selene.toml"] = table.concat({ 'std = "lua51+extra"', "" }, "\n"),
        ["extra.yaml"] = table.concat({ "globals:", "  extra:", "    any: true", "" }, "\n"),
    }
    local findings = run(files, { "a.lua" })
    assert(findings and #findings == 0)
end)

check("check orders findings by position", function()
    local files = { ["a.lua"] = table.concat({ "local x = 1", "print(nope)", "" }, "\n") }
    local findings = run(files, { "a.lua" })
    assert(findings and #findings == 2)
    assert(findings[1].line == 1 and findings[2].line == 2)
end)

-- Expect nil and one line that holds the word
local function fails_naming(files, word, opts)
    local findings, reason = run(files, { "a.lua" }, opts)
    assert(findings == nil, "findings came back")
    assert(type(reason) == "string" and reason:find(word, 1, true), reason)
    assert(not reason:find("\n"), reason)
end

check("check fails with one line for a selene.toml that does not parse", function()
    fails_naming({ ["a.lua"] = UNUSED, ["selene.toml"] = "std = [" }, "selene.toml")
end)

check("check fails with one line for a config path that is missing", function()
    fails_naming({ ["a.lua"] = UNUSED }, "gone.toml", { config = "conf/gone.toml" })
end)

check("check fails with one line for a std file that does not parse", function()
    local files = {
        ["a.lua"] = UNUSED,
        ["selene.toml"] = table.concat({ 'std = "bad"', "" }, "\n"),
        ["bad.yml"] = "globals: [",
    }
    fails_naming(files, "bad.yml")
end)

check("check fails with one line for a std part with no file and no built-in", function()
    local config = table.concat({ 'std = "lua51+nowhere"', "" }, "\n")
    fails_naming({ ["a.lua"] = UNUSED, ["selene.toml"] = config }, "nowhere")
end)

check("check fails with one line for a base chain that loops", function()
    local files = {
        ["a.lua"] = UNUSED,
        ["selene.toml"] = table.concat({ 'std = "one"', "" }, "\n"),
        ["one.yml"] = table.concat({ "base: two", "" }, "\n"),
        ["two.yml"] = table.concat({ "base: one", "" }, "\n"),
    }
    fails_naming(files, "loops")
end)

check("check fails with one line for a std that names a struct it lacks", function()
    local files = {
        ["a.lua"] = table.concat({ "print(foo.x)", "" }, "\n"),
        ["selene.toml"] = table.concat({ 'std = "s"', "" }, "\n"),
        ["s.yml"] = table.concat(
            { "base: lua51", "globals:", "  foo:", "    struct: Foo", "" },
            "\n"
        ),
    }
    fails_naming(files, "struct Foo")
end)

check("check reports a .lua file that does not parse as a finding on its line", function()
    local broken = table.concat({ "local x = 1", "local = 2", "" }, "\n")
    local findings = run({ ["a.lua"] = broken }, { "a.lua" })
    assert(findings and #findings == 1)
    assert(findings[1].file == "a.lua" and findings[1].rule == "parse_error")
    assert(findings[1].line == 2, findings[1].line)
    assert(not findings[1].message:find("\n"))
end)

check("check fails with one line for a listed file that is missing", function()
    fails_naming({}, "a.lua")
end)

if failed then
    os.exit(1)
end
