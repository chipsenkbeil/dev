--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local testenv = require("@dev/testenv")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local support = require("./support")
local tagwait = require("@lib/devrepo/tagwait")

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
            "    repos/*)",
            "        if [ -f " .. root .. "/api_error ]; then",
            "            cat " .. root .. "/api_error; exit 1",
            "        fi",
            "        looks=$(cat " .. root .. "/looks 2>/dev/null || echo 0)",
            "        echo $((looks + 1)) > " .. root .. "/looks",
            '        if [ "$looks" -lt "$(cat ' .. root .. '/lacks 2>/dev/null || echo 0)" ]; then',
            '            echo "gh: Not Found (HTTP 404)"; exit 1',
            "        fi",
            '        echo \'{"ref":"refs/tags/x"}\' ;;',
            "esac",
        }, "\n")
    )
end

local function project()
    local files = {
        [".luaurc"] = assert(fs.read(REPO .. "/.luaurc")),
        [".dev/lib/devrepo/tagwait.luau"] = assert(
            fs.read(REPO .. "/.dev/lib/devrepo/tagwait.luau")
        ),
    }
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
    local create = testenv.calls(root, "gh")[3]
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
    ok(not testenv.calls(root, "gh")[3]:find("--prerelease", 1, true))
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
    ok(not fs.exists(root .. "/looks"), "an upload looked for the tag")
end)

test("publish waits for the tag before it creates the release", function()
    -- Publish with a GitHub that lacks the tag on the first look
    local root = project()
    local dir = artifacts(root)
    assert(fs.write(root .. "/lacks", "1"))
    local out, code = release(root, { "publish", TAG, "--dir", dir })
    eq(code, 0, out)

    -- Expect two looks, both before the create
    local calls = testenv.calls(root, "gh")
    eq(#calls, 4)
    local ref = `api repos/chipsenkbeil/dev/git/ref/tags/{TAG}`
    eq(calls[2], ref)
    eq(calls[3], ref)
    ok(calls[4]:find(`release create {TAG} `, 1, true) == 1, calls[4])
end)

test("publish stops at once on a gh error that is not Not Found", function()
    local root = project()
    local dir = artifacts(root)
    assert(fs.write(root .. "/api_error", "gh: Bad credentials (HTTP 401)\n"))
    local out, code = release(root, { "publish", TAG, "--dir", dir })
    eq(code, 1, out)
    ok(out:find("Bad credentials (HTTP 401)", 1, true), out)
    eq(#testenv.calls(root, "gh"), 2)
end)

test("the tag wait finds the tag on the first look without a nap", function()
    local naps = {}
    local found, problem = tagwait.wait(function()
        return tagwait.Look.FOUND
    end, {
        nap = function(seconds: number)
            naps[#naps + 1] = seconds
        end,
        clock = function()
            return 0
        end,
    })
    eq(found, true)
    eq(problem, nil)
    eq(naps, {})
end)

test("the tag wait looks again after a pause and stops at a failed look", function()
    -- Miss twice, then answer with gh's text
    local answers = { tagwait.Look.MISSING, tagwait.Look.MISSING }
    local looks, naps = 0, {}
    local found, problem = tagwait.wait(function()
        looks += 1
        return answers[looks], "HTTP 401"
    end, {
        nap = function(seconds: number)
            naps[#naps + 1] = seconds
        end,
        clock = function()
            return 0
        end,
    })

    -- Expect gh's text after three looks and two full pauses
    eq(found, false)
    eq(problem, "HTTP 401")
    eq(looks, 3)
    eq(naps, { tagwait.PAUSE_SECONDS, tagwait.PAUSE_SECONDS })
end)

test("the tag wait runs out at its bound without sleeping through it", function()
    -- Miss every look on a clock that only the naps advance
    local now, naps = 0, {}
    local found, problem = tagwait.wait(function()
        return tagwait.Look.MISSING
    end, {
        seconds = 12,
        nap = function(seconds: number)
            naps[#naps + 1] = seconds
            now += seconds
        end,
        clock = function()
            return now
        end,
    })

    -- Expect two full pauses and a last one cut to the time left
    eq(found, false)
    eq(problem, nil)
    eq(naps, { 5, 5, 2 })
    eq(now, 12)
end)

test("the tag wait words the give-up sentence after 300 seconds", function()
    -- Miss every look on a clock that only the naps advance
    local now = 0
    local sentence = tagwait.await(TAG, "artifacts", function()
        return tagwait.Look.MISSING
    end, {
        nap = function(seconds: number)
            now += seconds
        end,
        clock = function()
            return now
        end,
    })

    -- Expect the tag, the 300 seconds and the rerun line
    eq(now, 300)
    ok(sentence:find(`The tag {TAG} did not reach GitHub in 300 seconds`, 1, true), sentence)
    ok(sentence:find(`\`dev release publish {TAG} --dir artifacts\``, 1, true), sentence)
end)

test("the tag wait names the bound it was given in the give-up sentence", function()
    -- Miss every look against a bound of 12 seconds
    local now = 0
    local sentence = tagwait.await(TAG, "artifacts", function()
        return tagwait.Look.MISSING
    end, {
        seconds = 12,
        nap = function(seconds: number)
            now += seconds
        end,
        clock = function()
            return now
        end,
    })

    -- Expect the sentence to say 12 seconds
    ok(sentence:find(`The tag {TAG} did not reach GitHub in 12 seconds`, 1, true), sentence)
end)

test("the tag wait words gh's text when a look fails", function()
    -- Fail the first look with gh's text
    local sentence = tagwait.await(TAG, "artifacts", function()
        return nil, "HTTP 401"
    end)

    -- Expect the tag and gh's text
    eq(sentence, `The gh client could not look for the tag {TAG}: HTTP 401`)
end)

test("the tag wait returns no sentence once the tag is found", function()
    -- Find the tag on the first look
    local sentence = tagwait.await(TAG, "artifacts", function()
        return tagwait.Look.FOUND
    end)
    eq(sentence, nil)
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
