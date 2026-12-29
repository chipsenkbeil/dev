--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local releasefile = require("@dev/releasefile")
local runtime = require("@dev/runtime")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local upgrade = require("@dev/cmd/upgrade")
local support = require("./support")

local TAG = "v99.0.0"

local function release_binary(printed)
    return table.concat({
        "#!/bin/sh",
        'case "$1" in',
        `    --version) echo 'dev {printed}' ;;`,
        "esac",
        "",
    }, "\n")
end

local function install(dir)
    assert(fs.mkdir(dir, { parents = true }))
    local path = dir .. "/dev"
    assert(os.run({ "cp", runtime.exe, path }) == 0, "cp failed")
    assert(fs.chmod(path, releasefile.EXECUTABLE_MODE))
    return path
end

local function serve(opts)
    local tag = opts.tag or TAG
    local body = release_binary(opts.printed or tag)
    local name = releasefile.asset_name(tag)
    local sums = `{opts.digest or hash.sha256(body)}  {name}\n`
    local routes = { { path = "/api", body = '{"tag_name":"' .. tag .. '"}' } }
    if not opts.no_assets then
        routes[#routes + 1] = { path = "/dl/SHA256SUMS", body = sums }
        routes[#routes + 1] = { path = "/dl/" .. name, body = body }
    end
    return support.fake_http(routes)
end

local function run_upgrade(path, server)
    return os.capture({ path, "upgrade" }, {
        cwd = support.tempdir(),
        stderr = "stdout",
        env = {
            DEV_BOARD_TOKEN = "",
            DEV_RELEASE_API = server.url .. "/api",
            DEV_RELEASE_URL = server.url .. "/dl",
            XDG_CONFIG_HOME = support.tempdir(),
        },
    })
end

local function runs_as_before(path, before)
    eq(hash.sha256_file(path), before)
    eq(os.capture({ path, "--version" }), os.capture({ runtime.exe, "--version" }))
end

test("upgrade replaces an older install with the latest release", function()
    local dir = support.tempdir() .. "/bin"
    local path = install(dir)
    local out, code = run_upgrade(path, serve({}))
    eq(code, 0, out)
    ok(out:find("upgraded to dev " .. TAG, 1, true), out)
    eq(fs.read(path), release_binary(TAG))
    ok(fs.is_exec(path))
    eq(fs.list(dir), { "dev" })
end)

test("upgrade says so and changes nothing when the install is current", function()
    local path = install(support.tempdir() .. "/bin")
    local before = hash.sha256_file(path)
    local server = serve({ tag = "v" .. runtime.version })
    local out, code = run_upgrade(path, server)
    eq(code, 0, out)
    ok(out:find("is current", 1, true), out)
    runs_as_before(path, before)
    ok(not server:requests():find("/dl/", 1, true), server:requests())
end)

test("upgrade refuses a dev built under a cargo target folder and names it", function()
    local root = support.tempdir()
    assert(fs.write(root .. "/Cargo.toml", ""))
    local path = install(root .. "/target/debug")
    local before = hash.sha256_file(path)
    local server = serve({})
    local out, code = run_upgrade(path, server)
    eq(code, 1)
    ok(out:find(fs.realpath(path), 1, true), out)
    ok(out:find("cargo build", 1, true), out)
    eq(server:requests(), "")
    runs_as_before(path, before)
end)

test("cargo_build reads a Windows path and needs the Cargo.toml beside target", function()
    local with = function(path: string)
        return path == "C:/src/dev/Cargo.toml"
    end
    ok(upgrade.cargo_build("C:\\src\\dev\\target\\release\\dev.exe", with))
    ok(upgrade.cargo_build("C:/src/dev/target/x86_64-pc-windows-msvc/release/dev.exe", with))
    ok(not upgrade.cargo_build("C:\\Users\\me\\bin\\dev.exe", with))
    ok(not upgrade.cargo_build("C:\\src\\other\\target\\release\\dev.exe", with))
end)

test("is_current counts a pre-release of the latest release as older", function()
    eq(upgrade.is_current("dev v0.2.0", "0.2.0"), true)
    eq(upgrade.is_current("dev 0.3.1", "0.2.0"), true)
    eq(upgrade.is_current("dev v0.1.9", "0.2.0"), false)
    eq(upgrade.is_current("dev v0.2.0-pre.1", "0.2.0"), false)
    eq(upgrade.is_current("dev v0.2.0-pre.1", "0.1.9"), true)
    local current, reason = upgrade.is_current("dev unknown", "0.2.0")
    eq(current, nil)
    ok(reason:find("Could not compare the version unknown", 1, true), reason)
end)

-- A source build names its commit after a plus, which says nothing about its age
test("is_current compares only the core of a version with build metadata", function()
    eq(upgrade.is_current("dev 0.2.0+3.gabc1234", "0.2.0"), true)
    eq(upgrade.is_current("dev 0.2.0+3.gabc1234", "0.3.0"), false)
    eq(upgrade.is_current("dev 0.1.0+untagged", "0.1.9"), false)
end)

test("upgrade leaves the install alone when the download fails", function()
    local path = install(support.tempdir() .. "/bin")
    local before = hash.sha256_file(path)
    local out, code = run_upgrade(path, serve({ no_assets = true }))
    eq(code, 1)
    ok(out:find("Could not download", 1, true), out)
    runs_as_before(path, before)
end)

test("upgrade leaves the install alone on a checksum mismatch", function()
    local dir = support.tempdir() .. "/bin"
    local path = install(dir)
    local before = hash.sha256_file(path)
    local out, code = run_upgrade(path, serve({ digest = hash.sha256("another binary") }))
    eq(code, 1)
    ok(out:find("does not match SHA256SUMS", 1, true), out)
    runs_as_before(path, before)
    eq(fs.list(dir), { "dev" })
end)

test("upgrade leaves the install alone when the new binary prints another version", function()
    local path = install(support.tempdir() .. "/bin")
    local before = hash.sha256_file(path)
    local out, code = run_upgrade(path, serve({ printed = "v98.0.0" }))
    eq(code, 1)
    ok(out:find("prints dev v98.0.0 from --version, not dev " .. TAG, 1, true), out)
    runs_as_before(path, before)
end)

-- A folder at dev.old stands in for a file Windows will not let go of
test("upgrade succeeds past a dev.old it cannot remove", function()
    local dir = support.tempdir() .. "/bin"
    local path = install(dir)
    assert(fs.mkdir(dir .. "/dev.old", { parents = true }))
    assert(fs.write(dir .. "/dev.old/keep", "x"))
    local out, code = run_upgrade(path, serve({}))
    eq(code, 0, out)
    ok(out:find("upgraded to dev " .. TAG, 1, true), out)
    eq(fs.read(path), release_binary(TAG))
    eq(fs.read(dir .. "/dev.old/keep"), "x")
    eq(fs.list(dir), { "dev", "dev.old" })
end)

local function swap_fixture()
    local dir = support.tempdir() .. "/bin"
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(dir .. "/dev", "old"))
    assert(fs.write(dir .. "/new", "new"))
    return dir
end

local function refuse_placing(dir, back_from)
    return function(from: string, to: string)
        if from == dir .. "/dev.new" and to == dir .. "/dev" then
            return nil, "placing refused"
        end
        if back_from and from == back_from then
            return nil, "moving back refused"
        end
        return fs.move(from, to)
    end
end

local function hold(dir, name)
    assert(fs.mkdir(`{dir}/{name}`, { parents = true }))
    assert(fs.write(`{dir}/{name}/keep`, "x"))
end

test("swap moves the old binary back when the new one cannot be placed", function()
    local dir = swap_fixture()
    local problem = upgrade.swap(dir .. "/new", dir .. "/dev", refuse_placing(dir, false))
    ok(problem:find("The old binary stays", 1, true), problem)
    ok(problem:find("placing refused", 1, true), problem)
    eq(fs.read(dir .. "/dev"), "old")
    eq(fs.list(dir), { "dev" })
end)

test("swap names the .old path when moving the old binary back fails too", function()
    local dir = swap_fixture()
    local problem =
        upgrade.swap(dir .. "/new", dir .. "/dev", refuse_placing(dir, dir .. "/dev.old"))
    ok(problem:find("moving back refused", 1, true), problem)
    ok(problem:find("Restore it by hand from " .. dir .. "/dev.old", 1, true), problem)
    ok(not problem:find("The old binary stays", 1, true), problem)
    eq(fs.read(dir .. "/dev.old"), "old")
    eq(fs.exists(dir .. "/dev"), false)
end)

-- The rollback runs from the aside name swap chose, so a held dev.old moves it to dev.old.1
test("swap names the dev.old.N it chose when moving the old binary back fails", function()
    local dir = swap_fixture()
    hold(dir, "dev.old")
    local move = refuse_placing(dir, dir .. "/dev.old.1")
    local problem = upgrade.swap(dir .. "/new", dir .. "/dev", move)
    ok(problem:find("Restore it by hand from " .. dir .. "/dev.old.1", 1, true), problem)
    eq(fs.read(dir .. "/dev.old.1"), "old")
    eq(fs.read(dir .. "/dev.old/keep"), "x")
end)

-- The old binary returns from dev.old.1 and the held dev.old stays
test("swap moves the old binary back from dev.old.N when the new one cannot be placed", function()
    local dir = swap_fixture()
    hold(dir, "dev.old")
    local problem = upgrade.swap(dir .. "/new", dir .. "/dev", refuse_placing(dir))
    ok(problem:find("The old binary stays", 1, true), problem)
    eq(fs.read(dir .. "/dev"), "old")
    eq(fs.list(dir), { "dev", "dev.old" })
end)

local function record_aside(dir, asides)
    return function(from: string, to: string)
        if from == dir .. "/dev" then
            asides[#asides + 1] = to
        end
        return fs.move(from, to)
    end
end

-- A folder stands in for each aside binary that cannot be removed, and the sweep skips it
test("swap puts the old binary aside as the lowest free dev.old.N past held ones", function()
    local dir = swap_fixture()
    hold(dir, "dev.old")
    hold(dir, "dev.old.1")
    hold(dir, "dev.old.3")
    local asides = {}
    eq(upgrade.swap(dir .. "/new", dir .. "/dev", record_aside(dir, asides)), nil)
    eq(asides, { dir .. "/dev.old.2" })
    eq(fs.read(dir .. "/dev"), "new")
    eq(fs.list(dir), { "dev", "dev.old", "dev.old.1", "dev.old.3" })
end)

-- A stale dev.old.1 file is swept first, so the name is free again
test("swap reuses a dev.old.N name whose stale file the sweep removed", function()
    local dir = swap_fixture()
    hold(dir, "dev.old")
    assert(fs.write(dir .. "/dev.old.1", "stale"))
    local asides = {}
    eq(upgrade.swap(dir .. "/new", dir .. "/dev", record_aside(dir, asides)), nil)
    eq(asides, { dir .. "/dev.old.1" })
    eq(fs.list(dir), { "dev", "dev.old" })
end)

-- Only the exact names dev.old and dev.old.N go, whatever else sits in the folder
test("swap removes the aside binaries an earlier upgrade left and no other file", function()
    local dir = swap_fixture()
    local names = { "dev.old", "dev.old.1", "dev.old.12", "dev.old.1x", "dev.old.x", "dev.older" }
    for _, name in names do
        assert(fs.write(`{dir}/{name}`, "stale"))
    end
    assert(fs.write(dir .. "/other.old", "stale"))
    assert(fs.write(dir .. "/dev.new", "stale"))
    eq(upgrade.swap(dir .. "/new", dir .. "/dev", nil), nil)
    eq(fs.list(dir), { "dev", "dev.old.1x", "dev.old.x", "dev.older", "other.old" })
    eq(fs.read(dir .. "/dev"), "new")
end)

-- The injected move refuses the old binary, as Windows does for a binary it holds
test("swap leaves the install as it was when the old binary cannot be moved aside", function()
    local dir = swap_fixture()
    local function move(from, to)
        if from == dir .. "/dev" then
            return nil, "aside refused"
        end
        return fs.move(from, to)
    end
    local problem = upgrade.swap(dir .. "/new", dir .. "/dev", move)
    ok(problem:find("Could not move " .. dir .. "/dev aside: aside refused", 1, true), problem)
    eq(fs.read(dir .. "/dev"), "old")
    eq(fs.list(dir), { "dev" })
end)
