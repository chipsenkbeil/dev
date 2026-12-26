--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local link = require("@dev/link")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

if os.name() == "Windows" then
    print("skip link: it needs the privilege to make symbolic links, which this account lacks")
    os.exit(0)
end

local root = assert(fs.realpath(assert(fs.mktemp({ prefix = "link-test", dir = true }))))

local function put(rel)
    local path = `{root}/{rel}`
    assert(fs.mkdir(fs.dirname(path), { parents = true }))
    assert(fs.write(path, rel))
end

local function fresh(name)
    local base = `{root}/{name}`
    assert(fs.mkdir(`{base}/stow/a`, { parents = true }))
    assert(fs.mkdir(`{base}/stow/b`))
    assert(fs.mkdir(`{base}/home`))
    return base
end

local function names(plan)
    local out = {}
    for _, step in plan.steps do
        table.insert(out, `{step.kind} {string.sub(step.path, #root + 1)}`)
    end
    return out
end

check("plan and link make one link per top-level entry and plan nothing again", function()
    local base = fresh("one")
    put("one/stow/a/dir/file")
    put("one/stow/a/top")
    local plan = assert(link.plan(`{base}/stow/a`, `{base}/home`))
    assert(#plan.steps == 2, #plan.steps)
    assert(plan.steps[1].kind == "link" and plan.steps[1].to == "../stow/a/dir", plan.steps[1].to)
    assert(link.link(plan))
    assert(fs.read(`{base}/home/dir/file`) == "one/stow/a/dir/file")
    assert(#assert(link.plan(`{base}/stow/a`, `{base}/home`)).steps == 0)
end)

check("a second package unfolds a shared folder", function()
    local base = fresh("two")
    put("two/stow/a/d/x")
    put("two/stow/b/d/y")
    assert(link.link(assert(link.plan(`{base}/stow/a`, `{base}/home`))))
    local plan = assert(link.plan(`{base}/stow/b`, `{base}/home`))
    local listed = table.concat(names(plan), ",")
    local expected = "unlink /two/home/d,mkdir /two/home/d,link /two/home/d/x,link /two/home/d/y"
    assert(listed:find(expected, 1, true), listed)
    assert(link.link(plan))
    assert(fs.read(`{base}/home/d/y`) == "two/stow/b/d/y")
end)

check("unlink removes its links and folds the folder it leaves", function()
    local base = fresh("three")
    put("three/stow/a/d/x")
    put("three/stow/b/d/y")
    assert(link.link(assert(link.plan(`{base}/stow/a`, `{base}/home`))))
    assert(link.link(assert(link.plan(`{base}/stow/b`, `{base}/home`))))
    assert(link.unlink(`{base}/stow/b`, `{base}/home`))
    assert(fs.is_link(`{base}/home/d`))
    assert(fs.read(`{base}/home/d/x`) == "three/stow/a/d/x")
    assert(link.unlink(`{base}/stow/a`, `{base}/home`))
    assert(not fs.exists(`{base}/home/d`))
end)

check("plan returns nil and a reason naming a real file in the way", function()
    local base = fresh("four")
    put("four/stow/a/f")
    put("four/home/f")
    local plan, reason = link.plan(`{base}/stow/a`, `{base}/home`)
    assert(plan == nil)
    assert(reason:find(`{base}/home/f`, 1, true), reason)
end)

check("link stops at the first failed step and names its path", function()
    local base = fresh("five")
    local steps = {}
    for _, name in { "first", "absent/second", "third" } do
        table.insert(steps, { kind = "link", path = `{base}/home/{name}`, to = "../stow/a" })
    end
    local ok, reason = link.link({ steps = steps })
    assert(ok == nil)
    assert(reason:find(`{base}/home/absent/second`, 1, true), reason)
    assert(fs.is_link(`{base}/home/first`))
    assert(not fs.is_link(`{base}/home/third`))
end)

fs.remove(root, { recursive = true })
if failed then
    os.exit(1)
end
