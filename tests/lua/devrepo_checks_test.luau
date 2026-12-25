--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local fs = require("@dev/fs")
local os = require("@dev/os")
local checks = require("@lib/devrepo/checks")
local lintset = require("@dev/lintset")
local support = require("./support")

local function project(files)
    local root = support.tempdir()
    for rel, text in pairs(files) do
        assert(fs.mkdir(fs.dirname(root .. "/" .. rel), { parents = true }), "mkdir failed")
        assert(fs.write(root .. "/" .. rel, text), "fixture setup failed")
    end
    return root
end

test("find lists hidden and gitignored regular files sorted bytewise", function()
    local root = project({
        ["tests/.gitignore"] = "skipped.sh\n",
        ["tests/b_test.sh"] = "",
        ["tests/a_test.sh"] = "",
        ["tests/.hidden_test.sh"] = "",
        ["tests/skipped.sh"] = "",
        ["tests/.dot/inner_test.sh"] = "",
        ["tests/sub/c.txt"] = "",
    })
    eq(checks.find(root, { "tests" }, {}), {
        "tests/.dot/inner_test.sh",
        "tests/.gitignore",
        "tests/.hidden_test.sh",
        "tests/a_test.sh",
        "tests/b_test.sh",
        "tests/skipped.sh",
        "tests/sub/c.txt",
    })
    fs.remove(root, { recursive = true })
end)

test("find keeps the files that match a name glob at any depth", function()
    local root = project({
        ["tests/a_test.sh"] = "",
        ["tests/test-b.sh"] = "",
        ["tests/deep/c_test.sh"] = "",
        ["tests/helper.sh"] = "",
        ["tests/a_test.sh.bak"] = "",
    })
    eq(checks.find(root, { "tests" }, { "*_test.sh", "test-*.sh" }), {
        "tests/a_test.sh",
        "tests/deep/c_test.sh",
        "tests/test-b.sh",
    })
    fs.remove(root, { recursive = true })
end)

test("find leaves out the files an exclude glob names", function()
    local root = project({
        ["bin/run.sh"] = "",
        ["bin/notes.md"] = "",
        ["tests/x.bats"] = "",
        ["tests/y.sh"] = "",
    })
    eq(checks.find(root, { "bin", "tests" }, {}, { "*.bats", "*.md" }), {
        "bin/run.sh",
        "tests/y.sh",
    })
    fs.remove(root, { recursive = true })
end)

test("find skips a missing root and sorts across roots", function()
    local root = project({ ["z/one.md"] = "", ["a/two.md"] = "" })
    eq(checks.find(root, { "z", "absent", "a" }, { "*.md" }), { "a/two.md", "z/one.md" })
    eq(checks.find(root, { "absent" }, {}), {})
    fs.remove(root, { recursive = true })
end)

test("find lists no symlink", function()
    local root = project({ ["tests/real.sh"] = "" })
    assert(fs.symlink(root .. "/tests/real.sh", root .. "/tests/link.sh"), "symlink failed")
    eq(checks.find(root, { "tests" }, {}), { "tests/real.sh" })
    fs.remove(root, { recursive = true })
end)

test("fix_summary_periods adds the period outside hidden folders and keeps hidden ones", function()
    local bare = "---Add a thing\nfunction M.a() end\n"
    local fixed = "---Add a thing.\nfunction M.a() end\n"
    local root = project({
        ["tests/lua/bad.luau"] = bare,
        [".dev/bad.luau"] = bare,
        [".hidden/bad.luau"] = bare,
    })

    local run = lintset.new({ root = root, verbose = 0 })
    eq(checks.fix_summary_periods(run, root), true)
    eq(run.skip_hidden, false)
    eq(fs.read(root .. "/tests/lua/bad.luau"), fixed)
    eq(fs.read(root .. "/.dev/bad.luau"), fixed)
    eq(fs.read(root .. "/.hidden/bad.luau"), bare)
    fs.remove(root, { recursive = true })
end)

test("fix_summary_periods gives the reason when a file cannot be read", function()
    local uid = os.capture({ "id", "-u" })
    if uid:match("^0") then
        print("skip - root reads every file")
        return
    end
    local root = project({ ["tests/lua/bad.luau"] = "---Add a thing\n" })
    assert(os.run({ "chmod", "000", root .. "/tests/lua/bad.luau" }) == 0, "chmod failed")

    local ok, err = checks.fix_summary_periods(lintset.new({ root = root, verbose = 0 }), root)
    eq(ok, nil)
    eq(type(err), "string")
    eq(#err > 0, true)
    fs.remove(root, { recursive = true })
end)

test("lists_crate finds a crate by name and version and not a longer name", function()
    eq(checks.lists_crate("dev v0.1.0 (/repo)\nsyntect v5.3.0\n", "syntect"), true)
    eq(checks.lists_crate("dev v0.1.0 (/repo)\nsyntect-extra v1.0.0\n", "syntect"), false)
    eq(checks.lists_crate("dev v0.1.0 (/repo)\nsyntect v5.3.0", "syntect"), true)
    eq(checks.lists_crate("", "syntect"), false)
end)
