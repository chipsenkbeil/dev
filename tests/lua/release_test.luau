--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local testenv = require("@dev/testenv")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local TAG = "v0.1.0-pre.1"
local LINUX = "dev-" .. TAG .. "-x86_64-unknown-linux-musl"
local MACOS = "dev-" .. TAG .. "-aarch64-apple-darwin"

local function script(root, name, body)
    local path = root .. "/bin/" .. name
    assert(fs.write(path, table.concat({ "#!/bin/sh", body, "" }, "\n")))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function fake_gh(root)
    script(
        root,
        "gh",
        table.concat({
            "printf '%s\\0' \"$*\" >> " .. root .. "/bin/gh.log",
            'case "$2" in',
            "    view)",
            "        if [ -f " .. root .. "/held ]; then",
            "            cat " .. root .. "/held",
            "        else",
            '            echo "release not found"; exit 1',
            "        fi ;;",
            '    create|upload) echo "https://github.com/chipsenkbeil/dev/releases/tag/'
                .. TAG
                .. '" ;;',
            "esac",
        }, "\n")
    )
end

local function project()
    local files = {}
    for _, name in ipairs({ "DESCRIPTION", "build.luau", "test.luau", "publish.luau" }) do
        local path = ".dev/commands/release/" .. name
        files[path] = assert(fs.read(REPO .. "/" .. path))
    end
    local root = support.sandbox(files, {})
    fake_gh(root)
    script(
        root,
        "cargo",
        "printf '%s\\0' \"$* tag=$DEV_RELEASE_TAG\" >> " .. root .. "/bin/cargo.log"
    )
    return root
end

local function release(root, words, env)
    local argv = { "release" }
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    return support.dev(root, argv, { env = env })
end

local function artifacts(root)
    local dir = root .. "/artifacts"
    for _, name in ipairs({ LINUX, MACOS, "dev-v9.9.9-x86_64-unknown-linux-musl" }) do
        assert(fs.mkdir(dir .. "/" .. name, { parents = true }))
        assert(fs.write(dir .. "/" .. name .. "/dev", "binary-" .. name))
    end
    return dir
end

test("build runs the one cargo line with the tag in the environment", function()
    local root = project()
    local out, code = release(root, { "build", "aarch64-apple-darwin", "--tag", TAG })
    eq(code, 0, out)
    eq(
        testenv.calls(root, "cargo"),
        { "build --release --locked --target aarch64-apple-darwin tag=" .. TAG }
    )
    ok(out:find("target/aarch64-apple-darwin/release/dev", 1, true), out)
end)

test("build leaves the tag unset without the flag and zigbuilds on request", function()
    local root = project()
    local out, code = release(root, { "build", "x86_64-unknown-linux-musl", "--zigbuild" })
    eq(code, 0, out)
    eq(
        testenv.calls(root, "cargo"),
        { "zigbuild --release --locked --target x86_64-unknown-linux-musl tag=" }
    )
end)

test("build exits 1 when cargo fails", function()
    local root = project()
    script(root, "cargo", "exit 1")
    local out, code = release(root, { "build", "aarch64-apple-darwin" })
    eq(code, 1)
    ok(out:find("The release build for aarch64-apple-darwin failed.", 1, true), out)
end)

local function fake_binary(root, version, failing_suite)
    script(
        root,
        "fakedev",
        table.concat({
            'case "$1" in',
            "    --version) echo 'dev " .. version .. "' ;;",
            '    -l) echo "$*" >> ' .. root .. "/suite.log",
            '        case "$2" in',
            "            *" .. (failing_suite or "no-such-suite") .. ") exit 1 ;;",
            "        esac ;;",
            "esac",
        }, "\n")
    )
    return root .. "/bin/fakedev"
end

test("test runs --version then the five native suites in order on the binary", function()
    local root = project()
    local binary = fake_binary(root, TAG, nil)
    local out, code = release(root, { "test", binary, "--tag", TAG })
    eq(code, 0, out)
    ok(out:find("dev " .. TAG, 1, true), out)
    eq(
        fs.read(root .. "/suite.log"),
        table.concat({
            "-l tests/native/runtime_test.luau",
            "-l tests/native/os_test.luau",
            "-l tests/native/fs_test.luau",
            "-l tests/native/shell_test.luau",
            "-l tests/native/archive_test.luau",
            "",
        }, "\n")
    )
end)

test("test refuses a binary whose version is not the tag", function()
    local root = project()
    local binary = fake_binary(root, "0.1.0", nil)
    local out, code = release(root, { "test", binary, "--tag", TAG })
    eq(code, 1)
    ok(out:find("prints dev 0.1.0 from --version, not dev " .. TAG, 1, true), out)
    ok(not fs.exists(root .. "/suite.log"))
end)

test("test stops at the first failing suite and names it", function()
    local root = project()
    local binary = fake_binary(root, TAG, "os_test.luau")
    local out, code = release(root, { "test", binary })
    eq(code, 1)
    ok(out:find("The native suite tests/native/os_test.luau failed", 1, true), out)
    eq(
        fs.read(root .. "/suite.log"),
        "-l tests/native/runtime_test.luau\n-l tests/native/os_test.luau\n"
    )
end)

test("test stops after a failing first suite without running the rest", function()
    local root = project()
    local binary = fake_binary(root, TAG, "runtime_test.luau")
    local out, code = release(root, { "test", binary })
    eq(code, 1)
    ok(out:find("The native suite tests/native/runtime_test.luau failed", 1, true), out)
    eq(fs.read(root .. "/suite.log"), "-l tests/native/runtime_test.luau\n")
end)

test("test help names the five native suites in order", function()
    local root = project()
    local out, code = release(root, { "test", "--help" })
    eq(code, 0, out)
    local last = 0
    for _, suite in ipairs({ "runtime_test", "os_test", "fs_test", "shell_test", "archive_test" }) do
        local at = out:find("tests/native/" .. suite .. ".luau", 1, true)
        ok(at, out)
        ok(at > last, out)
        last = at
    end
end)

test("publish creates a pre-release with SHA256SUMS over the tag's assets", function()
    -- Publish the tag's artifacts
    local root = project()
    local dir = artifacts(root)
    local out, code = release(root, { "publish", TAG, "--dir", dir })
    eq(code, 0, out)

    -- Check the release create call names the staged assets
    local create = testenv.calls(root, "gh")[2]
    local stage = create:match("^release create %S+ (%S+)/" .. MACOS:gsub("%p", "%%%0") .. " ")
    ok(stage, create)
    eq(
        create,
        table.concat({
            "release create " .. TAG,
            stage .. "/" .. MACOS,
            stage .. "/" .. LINUX,
            stage .. "/SHA256SUMS",
            "--repo chipsenkbeil/dev --verify-tag --title " .. TAG,
            "--notes Builds of dev at " .. TAG .. ". --prerelease",
        }, " ")
    )

    -- Check the checksum file covers both assets
    local want = table.concat({
        hash.sha256("binary-" .. MACOS) .. "  " .. MACOS,
        hash.sha256("binary-" .. LINUX) .. "  " .. LINUX,
        "",
    }, "\n")
    eq(fs.read(stage .. "/SHA256SUMS"), want)

    -- Check the output links the release
    ok(out:find("releases/tag/" .. TAG, 1, true), out)
end)

test("publish marks no pre-release for a plain tag", function()
    local root = project()
    local dir = root .. "/artifacts"
    assert(fs.mkdir(dir .. "/dev-v1.0.0-x", { parents = true }))
    assert(fs.write(dir .. "/dev-v1.0.0-x/dev", "bin"))
    local out, code = release(root, { "publish", "v1.0.0", "--dir", dir })
    eq(code, 0, out)
    ok(not testenv.calls(root, "gh")[2]:find("--prerelease", 1, true))
end)

test("publish uploads to a release that exists and refuses a held asset", function()
    local root = project()
    local dir = artifacts(root)
    assert(fs.write(root .. "/held", '{"assets":[{"name":"other"}]}'))
    local out, code = release(root, { "publish", TAG, "--dir", dir })
    eq(code, 0, out)
    ok(testenv.calls(root, "gh")[2]:find("release upload " .. TAG .. " ", 1, true) == 1, out)

    assert(fs.write(root .. "/held", '{"assets":[{"name":"' .. MACOS .. '"}]}'))
    out, code = release(root, { "publish", TAG, "--dir", dir })
    eq(code, 1)
    ok(out:find("already holds the asset " .. MACOS, 1, true), out)
    eq(#testenv.calls(root, "gh"), 3)
end)

test("publish refuses a folder with no artifact of the tag", function()
    local root = project()
    local dir = artifacts(root)
    local out, code = release(root, { "publish", "v0.2.0", "--dir", dir })
    eq(code, 1)
    ok(out:find("holds no dev-v0.2.0-TRIPLE artifact", 1, true), out)
    eq(#testenv.calls(root, "gh"), 0)
end)

test("publish refuses when gh is missing", function()
    local root = project()
    local dir = artifacts(root)
    local out, code = release(
        root,
        { "publish", TAG, "--dir", dir },
        { FAKE_DEV = "1", FAKE_HIDE = "gh" }
    )
    eq(code, 1)
    ok(out:find("The gh client is not on PATH.", 1, true), out)
end)
