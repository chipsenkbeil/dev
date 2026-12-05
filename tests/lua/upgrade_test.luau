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
    local with = function(path)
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

test("upgrade leaves the install alone when the old one cannot be moved aside", function()
    local dir = support.tempdir() .. "/bin"
    local path = install(dir)
    assert(fs.mkdir(dir .. "/dev.old", { parents = true }))
    assert(fs.write(dir .. "/dev.old/keep", "x"))
    local before = hash.sha256_file(path)
    local out, code = run_upgrade(path, serve({}))
    eq(code, 1)
    ok(out:find("aside", 1, true), out)
    runs_as_before(path, before)
    eq(fs.list(dir), { "dev", "dev.old" })
end)

local function swap_fixture()
    local dir = support.tempdir() .. "/bin"
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(dir .. "/dev", "old"))
    assert(fs.write(dir .. "/new", "new"))
    return dir
end

local function refuse_placing(dir, also_back)
    return function(from, to)
        if from == dir .. "/dev.new" and to == dir .. "/dev" then
            return nil, "placing refused"
        end
        if also_back and from == dir .. "/dev.old" then
            return nil, "moving back refused"
        end
        return fs.move(from, to)
    end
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
    local problem = upgrade.swap(dir .. "/new", dir .. "/dev", refuse_placing(dir, true))
    ok(problem:find("moving back refused", 1, true), problem)
    ok(problem:find("Restore it by hand from " .. dir .. "/dev.old", 1, true), problem)
    ok(not problem:find("The old binary stays", 1, true), problem)
    eq(fs.read(dir .. "/dev.old"), "old")
    eq(fs.exists(dir .. "/dev"), false)
end)
