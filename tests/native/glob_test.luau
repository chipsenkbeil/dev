--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local function same(got, want)
    assert(got ~= nil, "got nil")
    assert(table.concat(got, "|") == table.concat(want, "|"), table.concat(got, "|"))
end

-- Make a folder holding each file of `files` with its text, and run `body` on it
local function with_tree(files, body)
    local root = assert(fs.mktemp({ prefix = "glob-test", dir = true }))
    for path, text in files do
        local parent = string.match(path, "^(.*)/[^/]*$")
        if parent then
            assert(fs.mkdir(fs.join(root, parent), { parents = true }))
        end
        assert(fs.write(fs.join(root, path), text))
    end
    local ok, err = pcall(body, root)
    fs.remove(root, { recursive = true })
    assert(ok, err)
end

check("a glob with no slash matches a name at any depth", function()
    local matcher = assert(glob.compile({ "*.lua" }))
    assert(matcher:is_match("a.lua"))
    assert(matcher:is_match("x/y/a.lua"))
    assert(not matcher:is_match("a.luau"))
    assert(not matcher:is_match("a.lua/b"))
end)

check("a glob with a slash matches from the root and keeps a star inside one folder", function()
    local matcher = assert(glob.compile({ "src/*.rs" }))
    assert(matcher:is_match("src/a.rs"))
    assert(not matcher:is_match("src/native/a.rs"))
    assert(not matcher:is_match("lib/src/a.rs"))
end)

check("a double star crosses folders", function()
    local matcher = assert(glob.compile({ "src/**/*.rs" }))
    assert(matcher:is_match("src/a.rs"))
    assert(matcher:is_match("src/native/deep/a.rs"))
    assert(not matcher:is_match("other/a.rs"))
end)

check("a matcher matches a path any one of its globs matches", function()
    local matcher = assert(glob.compile({ "*.lua", "*.sh", "Makefile" }))
    assert(matcher:is_match("run.sh"))
    assert(matcher:is_match("a/b.lua"))
    assert(matcher:is_match("Makefile"))
    assert(not matcher:is_match("a.txt"))
end)

check("a matcher of no globs matches nothing", function()
    local matcher = assert(glob.compile({}))
    assert(not matcher:is_match("a.lua"))
end)

check("compile names the glob it refuses", function()
    local matcher, reason = glob.compile({ "*.lua", "[a" })
    assert(matcher == nil)
    assert(string.find(reason, 'invalid glob "[a"', 1, true), reason)
end)

check("walk lists files as relative paths in sorted order", function()
    local files = { ["b.txt"] = "", ["a/z.txt"] = "", ["a/y.txt"] = "", ["c/d/e.txt"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root), { "a/y.txt", "a/z.txt", "b.txt", "c/d/e.txt" })
    end)
end)

check("walk writes a name with a space and non-ASCII letters as it is", function()
    with_tree({ ["a b/é.txt"] = "", ["日本.txt"] = "" }, function(root: string)
        same(glob.walk(root), { "a b/é.txt", "日本.txt" })
    end)
end)

check("walk lists no folder and no link", function()
    with_tree({ ["a/f.txt"] = "" }, function(root: string)
        assert(fs.mkdir(fs.join(root, "empty")))
        assert(fs.symlink(fs.join(root, "a/f.txt"), fs.join(root, "link.txt")))
        same(glob.walk(root), { "a/f.txt" })
    end)
end)

check("walk does not enter a link to a folder", function()
    with_tree({ ["real/f.txt"] = "" }, function(root: string)
        assert(fs.symlink(fs.join(root, "real"), fs.join(root, "linked")))
        same(glob.walk(root), { "real/f.txt" })
    end)
end)

check("walk follows a link given as the root", function()
    with_tree({ ["real/f.txt"] = "" }, function(root: string)
        assert(fs.symlink(fs.join(root, "real"), fs.join(root, "linked")))
        same(glob.walk(fs.join(root, "linked")), { "f.txt" })
    end)
end)

check("walk skips what a gitignore file excludes", function()
    local files = {
        [".gitignore"] = "ignored.txt\nbuild/\n",
        ["ignored.txt"] = "",
        ["build/out.txt"] = "",
        ["kept.txt"] = "",
        ["src/ignored.txt"] = "",
    }
    with_tree(files, function(root: string)
        same(glob.walk(root), { "kept.txt" })
    end)
end)

check("walk honours a gitignore file of a folder below the root", function()
    local files = {
        ["sub/.gitignore"] = "*.log\n",
        ["sub/a.log"] = "",
        ["sub/a.txt"] = "",
        ["b.log"] = "",
    }
    with_tree(files, function(root: string)
        same(glob.walk(root), { "b.log", "sub/a.txt" })
    end)
end)

check("walk reads no gitignore file above its root", function()
    with_tree({ [".gitignore"] = "*.txt\n", ["sub/a.txt"] = "" }, function(root: string)
        same(glob.walk(fs.join(root, "sub")), { "a.txt" })
    end)
end)

check("walk reads no ignore file that is not a gitignore file", function()
    with_tree({ [".ignore"] = "a.txt\n", ["a.txt"] = "" }, function(root: string)
        same(glob.walk(root), { "a.txt" })
    end)
end)

check("walk lists what a gitignore file excludes when asked not to read it", function()
    local files = { [".gitignore"] = "ignored.txt\n", ["ignored.txt"] = "", ["kept.txt"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root, { gitignore = false }), { "ignored.txt", "kept.txt" })
    end)
end)

check("walk leaves hidden files and folders out until asked", function()
    local files = { [".env"] = "", [".cache/a.txt"] = "", ["a.txt"] = "", ["sub/.hidden"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root), { "a.txt" })
        same(glob.walk(root, { hidden = false }), { "a.txt" })
        same(glob.walk(root, { hidden = true }), { ".cache/a.txt", ".env", "a.txt", "sub/.hidden" })
    end)
end)

check("walk applies a gitignore file to hidden entries it lists", function()
    local files = { [".gitignore"] = ".secret\n", [".secret"] = "", [".env"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root, { hidden = true }), { ".env", ".gitignore" })
    end)
end)

check("walk stops at max_depth, 1 being the entries of the root", function()
    with_tree({ ["a.txt"] = "", ["x/b.txt"] = "", ["x/y/c.txt"] = "" }, function(root: string)
        same(glob.walk(root, { max_depth = 1 }), { "a.txt" })
        same(glob.walk(root, { max_depth = 2 }), { "a.txt", "x/b.txt" })
        same(glob.walk(root, { max_depth = 3 }), { "a.txt", "x/b.txt", "x/y/c.txt" })
    end)
end)

check("walk keeps only the files an include glob matches", function()
    local files = { ["a.lua"] = "", ["b.sh"] = "", ["c.txt"] = "", ["d/e.lua"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root, { include = { "*.lua", "*.sh" } }), { "a.lua", "b.sh", "d/e.lua" })
        same(glob.walk(root, { include = { "d/*.lua" } }), { "d/e.lua" })
        same(glob.walk(root, { include = {} }), { "a.lua", "b.sh", "c.txt", "d/e.lua" })
    end)
end)

check("walk skips a folder an exclude glob matches with all it holds", function()
    local files = {
        ["a.lua"] = "",
        ["vendor/b.lua"] = "",
        ["x/vendor/c.lua"] = "",
        ["x/d.lua"] = "",
    }
    with_tree(files, function(root: string)
        same(glob.walk(root, { exclude = { "vendor" } }), { "a.lua", "x/d.lua" })
    end)
end)

check("walk matches an exclude glob with a slash from the root only", function()
    local files = { ["x/vendor/c.lua"] = "", ["y/x/vendor/d.lua"] = "", ["x/e.lua"] = "" }
    with_tree(files, function(root: string)
        same(glob.walk(root, { exclude = { "x/vendor" } }), { "x/e.lua", "y/x/vendor/d.lua" })
    end)
end)

check("walk skips a file an exclude glob matches", function()
    with_tree({ ["a.lua"] = "", ["b.sh"] = "" }, function(root: string)
        same(glob.walk(root, { exclude = { "*.sh" } }), { "a.lua" })
    end)
end)

check("walk applies include and exclude together, with hidden folders pruned by name", function()
    local files = { [".git/config.lua"] = "", [".dev/c.lua"] = "", ["a.lua"] = "", ["b.txt"] = "" }
    with_tree(files, function(root: string)
        local opts = { hidden = true, include = { "*.lua" }, exclude = { ".git" } }
        same(glob.walk(root, opts), { ".dev/c.lua", "a.lua" })
    end)
end)

check("walk refuses a root that is no folder", function()
    local paths, reason = glob.walk("/no/such/folder/for/glob")
    assert(paths == nil)
    assert(string.find(reason, "not a folder", 1, true), reason)
end)

check("walk names the glob it refuses", function()
    with_tree({ ["a.txt"] = "" }, function(root: string)
        local paths, reason = glob.walk(root, { include = { "[a" } })
        assert(paths == nil)
        assert(string.find(reason, 'invalid glob "[a"', 1, true), reason)
    end)
end)

if failed then
    os.exit(1)
end
