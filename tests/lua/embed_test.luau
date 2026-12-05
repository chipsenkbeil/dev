--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local embed_cmd = require("@dev/cmd/embed")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local releasefile = require("@dev/releasefile")
local runtime = require("@dev/runtime")
local testing = require("@dev/testing")
local support = require("./support")

local TAG = "v99.0.0"
local WORLD_WRITABLE = 511
local GROUP_WRITABLE = 504
local GROUP_WRITABLE_OTHERS_READ = 509
local PRIVATE = 448
local READ_WRITE = 420

local function lines(...)
    return table.concat({ ... }, "\n")
end

local function embed(...)
    return dev_os.capture({ support.DEV, "embed", ... }, {
        cwd = support.tempdir(),
        stderr = "stdout",
        env = { DEV_BOARD_TOKEN = "", XDG_CONFIG_HOME = support.tempdir() },
    })
end

local function embedded(tag)
    local project = support.tempdir()
    local out, code = embed(project, "--tag", tag or TAG)
    testing.eq(code, 0, out)
    return project, `{project}/vendor/dev/bin/dev`
end

---Make a release folder holding a fake binary and a SHA256SUMS that lists a digest for it.
local function release(opts)
    opts = opts or {}
    local dir = support.tempdir()
    local body = lines("#!/bin/sh", `echo ran "$@" >> '{dir}/ran'`, "")
    local name = releasefile.asset_name(TAG)
    if not opts.no_asset then
        assert(fs.write(`{dir}/{name}`, opts.served or body))
    end
    assert(fs.write(`{dir}/SHA256SUMS`, `{opts.digest or hash.sha256(body)}  {name}\n`))
    return dir
end

local function launch(bin, dir, cache, ...)
    return dev_os.capture({ bin, ... }, {
        cwd = support.tempdir(),
        stderr = "stdout",
        env = { DEV_RELEASE_URL = `file://{dir}`, XDG_CACHE_HOME = cache },
    })
end

local function cached(cache)
    return `{cache}/dev/embed/{TAG}/dev`
end

---Plant a binary in the cache that records a run in the release folder.
local function plant(rel, cache)
    local dir = `{cache}/dev/embed/{TAG}`
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(`{dir}/dev`, lines("#!/bin/sh", `echo planted > '{rel}/ran'`, "")))
    assert(fs.chmod(`{dir}/dev`, releasefile.EXECUTABLE_MODE))
    assert(fs.chmod(dir, PRIVATE))
    return dir
end

-- Check the verb writes an executable launcher and a pin that names the tag
testing.test("embed writes the embedded launcher and a VERSION naming the tag", function()
    local project, bin = embedded()
    testing.ok(fs.is_exec(bin))
    testing.eq(fs.read(`{project}/vendor/dev/VERSION`), TAG .. "\n")
    testing.eq(fs.read(bin), runtime.asset("init/embed-launcher.sh"))
end)

-- Check a rerun replaces both files and makes the launcher executable again
testing.test("embed rewrites both files on a second run", function()
    local project = embedded()
    local bin = `{project}/vendor/dev/bin/dev`
    assert(fs.write(bin, "stale"))
    assert(fs.chmod(bin, READ_WRITE))
    local out, code = embed(project, "--tag", "v98.1.2")
    testing.eq(code, 0, out)
    testing.eq(fs.read(`{project}/vendor/dev/VERSION`), "v98.1.2\n")
    testing.eq(fs.read(bin), runtime.asset("init/embed-launcher.sh"))
    testing.ok(fs.is_exec(bin))
end)

-- Check a file and a missing folder are both refused with a sentence
testing.test("embed refuses a DIR that is not a directory", function()
    local file = support.tempdir() .. "/plain"
    assert(fs.write(file, "x"))
    local out, code = embed(file, "--tag", TAG)
    testing.eq(code, 1)
    testing.ok(out:find(`{file} is not a directory.`, 1, true), out)
    local missing = support.tempdir() .. "/none"
    out, code = embed(missing, "--tag", TAG)
    testing.eq(code, 1)
    testing.ok(out:find(`{missing} is not a directory.`, 1, true), out)
    testing.ok(not fs.exists(`{missing}/vendor`))
end)

-- Check a pin the launcher could not use is refused before anything is written
testing.test("embed refuses a tag that is not a release tag", function()
    local project = support.tempdir()
    local out, code = embed(project, "--tag", "../x")
    testing.eq(code, 1)
    testing.ok(out:find("is not a release tag", 1, true), out)
    testing.ok(not fs.exists(`{project}/vendor`))
end)

-- Check the running dev's own version is pinned, or --tag is asked for when it has no release tag
testing.test("embed without --tag pins the running release or asks for --tag", function()
    local printed = dev_os.capture({ support.DEV, "--version" })
    local want = embed_cmd.release_tag(printed)
    local project = support.tempdir()
    local out, code = embed(project)
    if want then
        testing.eq(code, 0, out)
        testing.eq(fs.read(`{project}/vendor/dev/VERSION`), want .. "\n")
    else
        testing.eq(code, 1)
        testing.ok(out:find("--tag", 1, true), out)
        testing.ok(not fs.exists(`{project}/vendor`))
    end
end)

-- Check a version line gives a release tag only when a release tag stands behind it
testing.test("release_tag reads a release and refuses a build without one", function()
    testing.eq(embed_cmd.release_tag("dev v0.2.0\n"), "v0.2.0")
    testing.eq(embed_cmd.release_tag("dev v0.2.0-pre.1"), "v0.2.0-pre.1")
    testing.eq(embed_cmd.release_tag("dev 0.2.0+untagged"), nil)
    testing.eq(embed_cmd.release_tag("dev 0.1.29+3.gabc1234"), nil)
end)

-- Check the launcher needs no dev and its second run never reads the release again
testing.test("the launcher fetches checks caches and runs the release", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    local out, code = launch(bin, rel, cache, "one", "two")
    testing.eq(code, 0, out)
    testing.eq(fs.read(`{rel}/ran`), "ran one two\n")
    testing.ok(fs.is_exec(cached(cache)))
    testing.eq(fs.list(`{cache}/dev/embed`), { TAG })
    assert(fs.remove(`{rel}/SHA256SUMS`))
    assert(fs.remove(`{rel}/{releasefile.asset_name(TAG)}`))
    out, code = launch(bin, rel, cache, "three")
    testing.eq(code, 0, out)
    testing.eq(fs.read(`{rel}/ran`), lines("ran one two", "ran three", ""))
end)

-- Check a digest that differs stops the launcher before the binary runs
testing.test("the launcher exits 1 without running a release whose checksum differs", function()
    local _, bin = embedded()
    local rel, cache = release({ digest = string.rep("0", 64) }), support.tempdir()
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("does not match SHA256SUMS", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
    testing.ok(not fs.exists(cached(cache)))
end)

-- Check a download cut short is caught by the digest and leaves no cache entry or temp folder
testing.test("the launcher refuses a truncated download and caches nothing", function()
    local _, bin = embedded()
    local rel, cache = release({ served = "#!/bin/sh\n" }), support.tempdir()
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("The asset", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
    testing.ok(not fs.exists(cached(cache)))
    testing.eq(fs.list(`{cache}/dev/embed`), {})
end)

-- Check a missing asset and a missing checksum list each name the file that failed
testing.test("the launcher exits 1 when the asset or SHA256SUMS cannot be fetched", function()
    local _, bin = embedded()
    local cache = support.tempdir()
    local out, code = launch(bin, release({ no_asset = true }), cache)
    testing.eq(code, 1)
    testing.ok(out:find(`Could not download file://`, 1, true), out)
    testing.ok(out:find(releasefile.asset_name(TAG), 1, true), out)
    out, code = launch(bin, support.tempdir(), cache)
    testing.eq(code, 1)
    testing.ok(out:find("SHA256SUMS", 1, true), out)
    testing.ok(not fs.exists(cached(cache)))
end)

-- Check a checksum list without the asset gives nothing to check against
testing.test("the launcher exits 1 when SHA256SUMS does not list the asset", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    assert(fs.write(`{rel}/SHA256SUMS`, `{string.rep("a", 64)}  other\n`))
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("has no digest", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a digest that is not 64 hex digits is refused before the download is hashed
testing.test("the launcher exits 1 on a malformed digest", function()
    local _, bin = embedded()
    local rel, cache = release({ digest = "abc123" }), support.tempdir()
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("is malformed", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a pin file that is gone or holds no release tag stops the launcher before any fetch
testing.test("the launcher refuses a missing or malformed VERSION", function()
    local project, bin = embedded()
    local rel, cache = release(), support.tempdir()
    assert(fs.write(`{project}/vendor/dev/VERSION`, "../../etc\n"))
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("does not hold a release tag", 1, true), out)
    assert(fs.remove(`{project}/vendor/dev/VERSION`))
    out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("is missing", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
    testing.ok(not fs.exists(`{cache}/dev`))
end)

-- Check the default download comes from dev's own release, whatever GITHUB_REPOSITORY says
testing.test("the launcher fetches from the dev release and ignores GITHUB_REPOSITORY", function()
    local _, bin = embedded()
    local tools, cache = support.tempdir(), support.tempdir()
    assert(
        fs.write(`{tools}/curl`, lines("#!/bin/sh", `echo "$@" >> '{tools}/urls'`, "exit 22", ""))
    )
    assert(fs.chmod(`{tools}/curl`, releasefile.EXECUTABLE_MODE))
    local out, code = dev_os.capture({ bin }, {
        cwd = support.tempdir(),
        stderr = "stdout",
        env = {
            DEV_RELEASE_URL = "",
            GITHUB_REPOSITORY = "acme/app",
            XDG_CACHE_HOME = cache,
            PATH = `{tools}:{dev_os.getenv("PATH")}`,
        },
    })
    testing.eq(code, 1)
    testing.ok(
        out:find(`https://github.com/chipsenkbeil/dev/releases/download/{TAG}/SHA256SUMS`, 1, true),
        out
    )
    local urls = fs.read(`{tools}/urls`)
    testing.ok(urls:find("--proto =https", 1, true), urls)
    testing.ok(not urls:find("acme", 1, true), urls)
end)

-- Check a 002 umask does not make the launcher refuse its own folders or dev's cache folder
testing.test("the launcher runs twice under a group-writable umask", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    assert(fs.mkdir(`{cache}/dev`))
    assert(fs.chmod(`{cache}/dev`, GROUP_WRITABLE_OTHERS_READ))
    local run = function()
        return dev_os.capture({ "sh", "-c", 'umask 002; exec "$0" "$@"', bin, "go" }, {
            cwd = support.tempdir(),
            stderr = "stdout",
            env = { DEV_RELEASE_URL = `file://{rel}`, XDG_CACHE_HOME = cache },
        })
    end
    local out, code = run()
    testing.eq(code, 0, out)
    out, code = run()
    testing.eq(code, 0, out)
    testing.eq(fs.read(`{rel}/ran`), lines("ran go", "ran go", ""))
end)

-- Check the launcher hands the caller's umask to the binary it runs, not its own tight one
testing.test("the launcher runs the binary under the umask it was started with", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    local body = lines("#!/bin/sh", "umask", "")
    assert(fs.write(`{rel}/{releasefile.asset_name(TAG)}`, body))
    assert(fs.write(`{rel}/SHA256SUMS`, `{hash.sha256(body)}  {releasefile.asset_name(TAG)}\n`))
    local out, code = dev_os.capture({ "sh", "-c", 'umask 022; exec "$0"', bin }, {
        cwd = support.tempdir(),
        stderr = "stdout",
        env = { DEV_RELEASE_URL = `file://{rel}`, XDG_CACHE_HOME = cache },
    })
    testing.eq(code, 0, out)
    testing.eq(out, "0022\n")
end)

-- Check the launcher fetches from the repository the dev module names
testing.test("the launcher names the repository that dev upgrade reads", function()
    testing.ok(
        runtime
            .asset("init/embed-launcher.sh")
            :find(`https://github.com/{releasefile.REPO}/releases/download/`, 1, true)
    )
end)

-- Check a link left where the verb writes is replaced and its target is left alone
testing.test("embed replaces a symbolic link and leaves its target alone", function()
    local project = support.tempdir()
    local target = support.tempdir() .. "/target"
    assert(fs.write(target, "keep"))
    assert(fs.mkdir(`{project}/vendor/dev/bin`, { parents = true }))
    assert(dev_os.run({ "ln", "-s", target, `{project}/vendor/dev/bin/dev` }) == 0)
    assert(dev_os.run({ "ln", "-s", target, `{project}/vendor/dev/VERSION` }) == 0)
    local out, code = embed(project, "--tag", TAG)
    testing.eq(code, 0, out)
    testing.eq(fs.read(target), "keep")
    testing.eq(fs.read(`{project}/vendor/dev/VERSION`), TAG .. "\n")
    testing.eq(fs.read(`{project}/vendor/dev/bin/dev`), runtime.asset("init/embed-launcher.sh"))
end)

-- Check a tag folder that others can write may hold a planted binary, so it is not run
testing.test("the launcher refuses a cache folder that others can write", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    assert(fs.chmod(plant(rel, cache), WORLD_WRITABLE))
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("others can write", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a tag folder that the group can write is refused the same way
testing.test("the launcher refuses a cache folder that the group can write", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    assert(fs.chmod(plant(rel, cache), GROUP_WRITABLE))
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("others can write", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a parent folder that others can write is refused, since it could swap the tag folder
testing.test("the launcher refuses a cache ancestor that others can write", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    plant(rel, cache)
    assert(fs.chmod(`{cache}/dev/embed`, WORLD_WRITABLE))
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find(`{cache}/dev/embed is owned`, 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a cached binary that others can write is run by no one
testing.test("the launcher refuses a cached binary that others can write", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 0, out)
    assert(fs.remove(`{rel}/ran`))
    assert(fs.chmod(cached(cache), WORLD_WRITABLE))
    out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("others can write", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)

-- Check a tag folder that is a link is refused and its target is left alone
testing.test("the launcher refuses a cache folder that is a symbolic link", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    local elsewhere = support.tempdir()
    assert(fs.mkdir(`{cache}/dev/embed`, { parents = true }))
    assert(dev_os.run({ "ln", "-s", elsewhere, `{cache}/dev/embed/{TAG}` }) == 0)
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("symbolic link", 1, true), out)
    testing.eq(fs.list(elsewhere), {})
end)

-- Check a cached binary that is a link to another file is refused and never run
testing.test("the launcher refuses a cached binary that is a symbolic link", function()
    local _, bin = embedded()
    local rel, cache = release(), support.tempdir()
    local dir = plant(rel, cache)
    assert(fs.remove(`{dir}/dev`))
    assert(dev_os.run({ "ln", "-s", `{rel}/{releasefile.asset_name(TAG)}`, `{dir}/dev` }) == 0)
    local out, code = launch(bin, rel, cache)
    testing.eq(code, 1)
    testing.ok(out:find("symbolic link", 1, true), out)
    testing.ok(not fs.exists(`{rel}/ran`))
end)
