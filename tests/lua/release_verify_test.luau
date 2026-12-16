--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local support = require("./support")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local TAG = "v0.1.0-pre.1"
local TRIPLES = {
    Linux = "x86_64-unknown-linux-musl",
    Darwin = os.arch() .. "-apple-darwin",
    freebsd = "x86_64-unknown-freebsd",
}
local NAME = "dev-" .. TAG .. "-" .. TRIPLES[os.name()]
local OLD = "v0.1.1"
local NEW = "v0.1.2"

local function project()
    local files = {}
    for _, name in ipairs({ "DESCRIPTION", "verify.luau" }) do
        local path = ".dev/commands/release/" .. name
        files[path] = assert(fs.read(REPO .. "/" .. path))
    end
    return support.sandbox(files, {})
end

local function binary(root, version)
    return table.concat({
        "#!/bin/sh",
        'echo "$*" >> ' .. root .. "/run.log",
        'case "$1" in',
        "    --version) echo 'dev " .. version .. "' ;;",
        "esac",
        "",
    }, "\n")
end

local function serve(root, opts)
    local body = binary(root, opts.version or TAG)
    local digest = opts.digest or hash.sha256(body)
    local sums = if opts.unlisted then "" else digest .. "  " .. NAME .. "\n"
    return support.fake_http({
        { path = "/dl/SHA256SUMS", body = sums },
        { path = "/dl/" .. NAME, body = body },
    })
end

local function verify(root, server)
    return support.dev(
        root,
        { "release", "verify", TAG },
        { env = { DEV_RELEASE_URL = server.url .. "/dl" } }
    )
end

test("verify checks the asset against SHA256SUMS and runs --version and help", function()
    local root = project()
    local out, code = verify(root, serve(root, {}))
    eq(code, 0, out)
    ok(out:find("dev " .. TAG, 1, true), out)
    ok(out:find("help ran", 1, true), out)
    eq(fs.read(root .. "/run.log"), table.concat({ "--version", "help", "" }, "\n"))
end)

test("verify refuses an asset that does not match SHA256SUMS and never runs it", function()
    local root = project()
    local wrong = hash.sha256("another binary")
    local out, code = verify(root, serve(root, { digest = wrong }))
    eq(code, 1)
    ok(out:find("The asset " .. NAME .. " does not match SHA256SUMS", 1, true), out)
    ok(out:find(wrong, 1, true), out)
    ok(not fs.exists(root .. "/run.log"))
end)

test("verify refuses an asset that SHA256SUMS does not list", function()
    local root = project()
    local out, code = verify(root, serve(root, { unlisted = true }))
    eq(code, 1)
    ok(out:find("SHA256SUMS does not list " .. NAME, 1, true), out)
    ok(not fs.exists(root .. "/run.log"))
end)

test("verify refuses a binary whose version is not the tag", function()
    local root = project()
    local out, code = verify(root, serve(root, { version = "0.1.0" }))
    eq(code, 1)
    ok(out:find("prints dev 0.1.0 from --version, not dev " .. TAG, 1, true), out)
end)

test("verify fails when the release holds no asset", function()
    local root = project()
    local server = support.fake_http({})
    local out, code = verify(root, server)
    eq(code, 1)
    ok(out:find("Could not download", 1, true), out)
end)

local function asset(tag)
    return NAME:gsub(TAG:gsub("%p", "%%%0"), tag)
end

local PINNED_API = "https://api.github.com/repos/someone/thing/releases/tags/"

local function upgradable(root, after, latest)
    local state = root .. "/upgraded"
    local old = table.concat({
        "#!/bin/sh",
        'echo "$*" >> ' .. root .. "/run.log",
        'case "$1" in',
        "    upgrade)",
        '        case "$DEV_RELEASE_API" in',
        "            " .. PINNED_API .. NEW .. ") echo 'dev " .. after .. "' > " .. state .. " ;;",
        "            *) echo 'dev " .. (latest or after) .. "' > " .. state .. " ;;",
        "        esac",
        '        echo "$DEV_RELEASE_API" > ' .. root .. "/api",
        "        ;;",
        "    --version) if [ -f "
            .. root
            .. "/upgraded ]; then cat "
            .. root
            .. "/upgraded; else echo 'dev "
            .. OLD
            .. "'; fi ;;",
        "esac",
        "",
    }, "\n")
    local new = binary(root, NEW)
    return support.fake_http({
        {
            path = "/dl/SHA256SUMS",
            body = hash.sha256(old)
                .. "  "
                .. asset(OLD)
                .. "\n"
                .. hash.sha256(new)
                .. "  "
                .. asset(NEW)
                .. "\n",
        },
        { path = "/dl/" .. asset(OLD), body = old },
        { path = "/dl/" .. asset(NEW), body = new },
    })
end

local function upgrade(root, server, tag, from)
    return support.dev(
        root,
        { "release", "verify", tag, "--upgrade-from", from },
        { env = { DEV_RELEASE_URL = server.url .. "/dl", GITHUB_REPOSITORY = "someone/thing" } }
    )
end

test("verify upgrades to the tag when a newer release exists", function()
    local root = project()
    local out, code = upgrade(root, upgradable(root, NEW, "v0.1.3"), NEW, OLD)
    eq(code, 0, out)
    ok(out:find("upgraded " .. OLD .. " to dev " .. NEW, 1, true), out)
    eq(fs.read(root .. "/api"), PINNED_API .. NEW .. "\n")
end)

test("verify runs the older release's upgrade and checks --version prints the tag", function()
    local root = project()
    local out, code = upgrade(root, upgradable(root, NEW), NEW, OLD)
    eq(code, 0, out)
    ok(out:find("upgraded " .. OLD .. " to dev " .. NEW, 1, true), out)
    ok(fs.exists(root .. "/upgraded"))
end)

test("verify refuses an upgrade that leaves a binary that is not the tag", function()
    local root = project()
    local out, code = upgrade(root, upgradable(root, OLD), NEW, OLD)
    eq(code, 1)
    ok(
        out:find(
            "After upgrade from " .. OLD .. " the binary prints dev " .. OLD .. ", not dev " .. NEW,
            1,
            true
        ),
        out
    )
end)

local REQUIRE_RELEASEFILE = 'local releasefile = require("@dev/releasefile")'

-- The exports and run_binary arguments of dev v0.1.57's releasefile module
local V0_1_57_SURFACE = table.concat({
    'local real = require("@dev/releasefile")',
    "local releasefile = {}",
    'for _, name in ipairs({ "EXECUTABLE_MODE", "REPO", "api_url" }) do',
    "    releasefile[name] = real[name]",
    "end",
    'for _, name in ipairs({ "asset_name", "download", "make_runnable" }) do',
    "    releasefile[name] = real[name]",
    "end",
    "function releasefile.run_binary(binary, argv, what, cwd, extra)",
    '    assert(extra == nil, "run_binary takes four arguments in v0.1.57")',
    "    return real.run_binary(binary, argv, what, cwd)",
    "end",
}, "\n")

local function older_dev_project()
    local path = ".dev/commands/release/verify.luau"
    local source = assert(fs.read(REPO .. "/" .. path))
    local from, to = source:find(REQUIRE_RELEASEFILE, 1, true)
    assert(from, "verify.luau no longer requires @dev/releasefile")
    local older = source:sub(1, from - 1) .. V0_1_57_SURFACE .. source:sub(to + 1)
    return support.sandbox({
        [".dev/commands/release/DESCRIPTION"] = assert(
            fs.read(REPO .. "/.dev/commands/release/DESCRIPTION")
        ),
        [path] = older,
    }, {})
end

test("verify runs its upgrade against only what dev v0.1.57's releasefile has", function()
    local root = older_dev_project()
    local out, code = upgrade(root, upgradable(root, NEW, "v0.1.3"), NEW, OLD)
    eq(code, 0, out)
    ok(out:find("upgraded " .. OLD .. " to dev " .. NEW, 1, true), out)
    eq(fs.read(root .. "/api"), PINNED_API .. NEW .. "\n")
end)

test("verify help no longer says the tag must be the latest", function()
    local out, code = support.dev(project(), { "release", "verify", "--help" }, {})
    eq(code, 0, out)
    ok(out:find("--upgrade-from", 1, true), out)
    ok(not out:find("must be the latest", 1, true), out)
end)

test("verify skips the upgrade when no release before the tag has it", function()
    local root = project()
    local out, code = upgrade(root, upgradable(root, NEW), NEW, NEW)
    eq(code, 0, out)
    ok(out:find("upgrade skipped: no release before " .. NEW .. " has `dev upgrade`", 1, true), out)
    ok(not fs.exists(root .. "/upgraded"))
end)

test("verify skips the upgrade for a pre-release tag", function()
    local root = project()
    local out, code = upgrade(root, serve(root, {}), TAG, OLD)
    eq(code, 0, out)
    ok(out:find("upgrade skipped: " .. TAG .. " is a pre-release", 1, true), out)
end)
