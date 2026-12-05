--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local function scratch()
    local dir = assert(fs.mktemp({ prefix = "fs-test", dir = true }))
    return dir
end

test("mktemp makes a directory in directory mode and a file otherwise", function()
    -- Make one temporary directory and one temporary file
    local dir = assert(fs.mktemp({ prefix = "fs-test", dir = true }))
    local file = assert(fs.mktemp({ prefix = "fs-test" }))

    -- Check the kind and the prefix of each
    ok(fs.is_dir(dir), "directory mode should make a directory")
    ok(fs.is_file(file), "default mode should make a file")
    ok(fs.basename(dir):find("^fs%-test%."), "prefix should lead the name")

    -- Remove both
    fs.remove(dir, { recursive = true })
    fs.remove(file)
end)

test("list returns names with newlines and quotes, sorted", function()
    -- Make files named with a newline and a quote
    local dir = scratch()
    for _, name in ipairs({ "a\nb", "it's", "z" }) do
        assert(fs.write(dir .. "/" .. name, ""))
    end

    -- List them sorted
    eq(fs.list(dir), { "a\nb", "it's", "z" })

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("list fails for a missing directory", function()
    eq((fs.list("/no/such/dir-xyz")), nil)
end)

test("stat reports uid, size and kind", function()
    -- Stat a directory
    local dir = scratch()
    eq(fs.stat(dir).uid, tonumber((os.capture({ "id", "-u" }))))
    eq(fs.stat(dir).kind, "dir")

    -- Stat a file
    assert(fs.write(dir .. "/f", "hello"))
    local st = fs.stat(dir .. "/f")
    eq(st.size, 5)
    eq(st.kind, "file")
    eq(bit32.band(st.mode, 511) > 0, true)

    -- Stat a link and a missing path
    assert(fs.symlink("f", dir .. "/l"))
    eq(fs.stat(dir .. "/l").kind, "link")
    eq(fs.stat(dir .. "/missing"), nil)

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("read and write round-trip binary text", function()
    -- Write and read back text with a NUL
    local dir = scratch()
    assert(fs.write(dir .. "/f", "a\0b\n"))
    eq(fs.read(dir .. "/f"), "a\0b\n")

    -- Fail to read a missing file with a reason
    local text, err = fs.read(dir .. "/missing")
    eq(text, nil)
    ok(type(err) == "string", "a failed read should say why")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("predicates tell files, directories, links and executables apart", function()
    -- Make a file and a broken link
    local dir = scratch()
    assert(fs.write(dir .. "/f", ""))
    assert(fs.symlink("nowhere", dir .. "/broken"))

    -- Tell the file from the broken link
    ok(fs.exists(dir .. "/f") and not fs.exists(dir .. "/broken"), "exists follows links")
    ok(fs.is_link(dir .. "/broken"), "a broken link is still a link")

    -- Tell the file before and after it is made executable
    ok(not fs.is_exec(dir .. "/f"), "a new file is not executable")
    os.run({ "chmod", "+x", dir .. "/f" })
    ok(fs.is_exec(dir .. "/f"), "chmod +x makes it executable")

    -- Tell the directory from a file
    ok(fs.is_dir(dir) and not fs.is_file(dir), "a directory is not a file")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("mkdir, remove, readlink and realpath", function()
    -- Make nested directories only with parents and remove only a leaf
    local dir = scratch()
    eq((fs.mkdir(dir .. "/a/b")), nil)
    eq(fs.mkdir(dir .. "/a/b", { parents = true }), true)
    eq(fs.mkdir(dir .. "/a/b", { parents = true }), true)
    eq((fs.remove(dir .. "/a")), nil)

    -- Read a link and resolve it
    assert(fs.symlink("a/b", dir .. "/l"))
    eq(fs.readlink(dir .. "/l"), "a/b")
    eq(fs.readlink(dir .. "/a"), nil)
    eq(fs.realpath(dir .. "/l"), fs.realpath(dir .. "/a/b"))

    -- Remove the tree
    eq(fs.remove(dir, { recursive = true }), true)
    ok(not fs.exists(dir), "recursive remove deletes the tree")
end)

test("move renames to a free path and refuses a taken one", function()
    -- Make a directory to move and a path that is taken
    local dir = scratch()
    assert(fs.mkdir(dir .. "/a"))
    assert(fs.write(dir .. "/a/f", "x"))
    assert(fs.mkdir(dir .. "/taken"))

    -- Refuse the taken path
    eq((fs.move(dir .. "/a", dir .. "/taken")), nil)

    -- Move to a free path
    eq(fs.move(dir .. "/a", dir .. "/b"), true)
    eq(fs.read(dir .. "/b/f"), "x")
    ok(not fs.exists(dir .. "/a"), "the old path is gone")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("join, dirname and basename are pure", function()
    eq(fs.join("/a/", "b", "c"), "/a/b/c")
    eq(fs.dirname("/a/b"), "/a")
    eq(fs.dirname("/a"), "/")
    eq(fs.dirname("a"), ".")
    eq(fs.dirname("a/b/"), "a")
    eq(fs.basename("/a/b/"), "b")
    eq(fs.basename("/"), "/")
end)

test("list follows a symlinked start directory", function()
    -- Link to a directory that holds a file
    local dir = scratch()
    assert(fs.mkdir(dir .. "/real"))
    assert(fs.write(dir .. "/real/a", ""))
    assert(fs.symlink("real", dir .. "/link"))

    -- List through the link
    eq(fs.list(dir .. "/link"), { "a" })

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("a relative path that starts with a dash works everywhere", function()
    -- Build a script that uses dash-led relative paths
    local dir = scratch()
    local snippet = "local fs = require('@dev/fs'); "
        .. "assert(fs.write('-x', 'abc')); assert(fs.mkdir('-d')); assert(fs.write('-d/in', ''))"
        .. "; require('@dev/os').stdout:write(tostring(fs.exists('-x')), tostring(fs.is_file('-x')), tostring(fs.is_dir('-d')), "
        .. "fs.stat('-x').size, table.concat(fs.list('-d'), ','))"

    -- Run it inside the directory and read its answers
    local out = os.capture(support.eval(snippet), { cwd = dir })
    eq(out, "truetruetrue3in")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("read of a directory fails with a message", function()
    -- Read a directory
    local dir = scratch()
    local text, err = fs.read(dir)

    -- Get a message and no text
    eq(text, nil)
    ok(type(err) == "string" and err ~= "", "expected a message")

    -- Remove the directory
    fs.remove(dir, { recursive = true })
end)

test("an empty path is never the current directory", function()
    eq(fs.exists(""), false)
    eq(fs.is_dir(""), false)
    eq(fs.list(""), nil)
    eq(fs.stat(""), nil)
end)

test("hardlink shares the file and names the link when it fails", function()
    -- Link a file and read it through the link
    local dir = scratch()
    assert(fs.write(`{dir}/target`, "x"))
    eq(fs.hardlink(`{dir}/target`, `{dir}/link`), true)
    eq(fs.is_link(`{dir}/link`), false)
    assert(fs.write(`{dir}/target`, "y"))
    eq(fs.read(`{dir}/link`), "y")

    -- A link that exists, and a target that does not, give a reason naming the link
    local made, reason = fs.hardlink(`{dir}/target`, `{dir}/link`)
    eq(made, nil)
    ok(tostring(reason):find(`{dir}/link`, 1, true), tostring(reason))
    made, reason = fs.hardlink(`{dir}/missing`, `{dir}/other`)
    eq(made, nil)
    ok(tostring(reason):find(`{dir}/other`, 1, true), tostring(reason))
    fs.remove(dir, { recursive = true })
end)
