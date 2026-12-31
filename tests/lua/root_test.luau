--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local fs = require("@dev/fs")
local root = require("@dev/root")
local support = require("./support")
local tools = require("@dev/cmd/tools")
local command = require("@dev/command")

local MAIN = runtime.exe
local MAX = 262144
local MACOS_LINK_MODE = 493

local function line_of(length)
    return "#" .. string.rep("x", length - 1) .. "\n"
end

local function trusting(fn, link_mode)
    -- Make root own every path the body stats, and give a link the mode macOS reports
    local stat, fstat = fs.stat, fs.fstat
    fs.stat = function(path: string)
        local real = stat(path)
        if real then
            real.uid = 0
            if link_mode and real.kind == fs.Kind.LINK then
                real.mode = link_mode
            end
        end
        return real
    end
    fs.fstat = function(fd: number)
        local real = fstat(fd)
        if real then
            real.uid = 0
        end
        return real
    end

    -- Run the body without letting a failure skip the restore
    local passed, err = pcall(fn)

    -- Restore the real stat functions and re-raise a failure
    fs.stat, fs.fstat = stat, fstat
    if not passed then
        error(err, 0)
    end
end

local function project(base, name, manifest)
    -- Make the project folders private to the owner
    local dir = base .. "/" .. name
    assert(fs.mkdir(dir .. "/.dev", { parents = true }))
    assert(os.run({ "chmod", "755", dir, dir .. "/.dev" }) == 0, "chmod failed")

    -- Write the manifest when the caller gives one
    if manifest then
        assert(fs.write(dir .. "/.dev/tools.tsv", manifest))
    end

    -- Hand back the project and its manifest path
    return dir, dir .. "/.dev/tools.tsv"
end

local function copy_of(dir, manifest)
    local copy, message, reason, detail
    trusting(function()
        copy, message, reason, detail = root.manifest_copy(dir, manifest)
    end)
    return copy, message, reason, detail
end

local function discard(copy)
    fs.remove(fs.dirname(copy), { recursive = true })
end

local function temp_count()
    local out = os.capture({ "sh", "-c", "ls /tmp | grep -c '^dev-tools[.]' || true" })
    return tonumber(out)
end

test(
    "allowed accepts only project tools install, project tools check and a __pkg driver",
    function()
        ok(root.allowed({ "project", "tools", "install" }))
        ok(root.allowed({ "project", "tools", "check" }))
        ok(not root.allowed({ "tools", "install" }))
        ok(not root.allowed({ "tools", "check" }))
        ok(not root.allowed({ "project", "init" }))
        ok(not root.allowed({ "project", "tools" }))
        ok(not root.allowed({ "__pkg", "check" }))
        ok(not root.allowed({ "__pkg", "check", "--manifest", "/nonexistent-zzz" }))
        ok(not root.allowed({ "__pkg", "install" }))
        ok(root.allowed({ "__pkg" }))
        ok(not root.allowed({ "project", "tools", "extra" }))
        ok(not root.allowed({ "tools" }))
        ok(not root.allowed({ "lint" }))
        ok(not root.allowed({ "install", "check" }))
    end
)

test("a hostile project name and manifest cell are read as text and run nothing", function()
    -- Write a manifest whose cells look like shell code under a hostile project name
    local base = assert(fs.realpath(support.tempdir()))
    local manifest_text = table.concat({
        "name binary pacman",
        "$(touch PWNED) x y",
        "",
    }, "\n")
    local dir, manifest = project(base, "x'$(touch PWNED)", manifest_text)
    local copy = assert(copy_of(dir, manifest))

    -- Expect the copy to hold the text verbatim and nothing to have run
    eq(fs.read(copy), manifest_text)
    ok(not fs.exists(dir .. "/PWNED") and not fs.exists(base .. "/PWNED"), "nothing may run")

    -- Remove the copy and the sandbox
    discard(copy)
    fs.remove(base, { recursive = true })
end)

test("a manifest of 262145 bytes returns the too_large reason and 262144 is read", function()
    -- Build a manifest of exactly the size limit
    local base = assert(fs.realpath(support.tempdir()))
    local lines = string.rep(line_of(1023), 256)
    eq(#lines, MAX)
    local dir, manifest = project(base, "p", lines)

    -- Read it whole
    local copy = assert(copy_of(dir, manifest))
    eq(#fs.read(copy), MAX)
    discard(copy)

    -- Refuse it one byte larger
    assert(fs.write(manifest, lines .. "x"))
    local none, message, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(message, nil)
    eq(reason, root.Reason.TOO_LARGE)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a line of 4097 bytes is refused and 4096 is read", function()
    -- Read a manifest whose longest line is at the limit
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", line_of(4096) .. "ok\n")
    local copy = assert(copy_of(dir, manifest))
    discard(copy)

    -- Refuse a line one byte over the limit
    assert(fs.write(manifest, "ok\n" .. line_of(4097)))
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.LONG_LINE)
    eq(detail, manifest)

    -- Refuse an over-long last line that has no terminator
    assert(fs.write(manifest, "ok\n" .. string.rep("y", 4097)))
    none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.LONG_LINE)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a symlinked manifest is refused with the ownership text", function()
    -- Point the manifest at a file outside the project
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p")
    assert(fs.write(base .. "/outside", "SECRET\n"))
    assert(fs.symlink(base .. "/outside", manifest))

    -- Expect an ownership refusal that names the manifest
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.OWNERSHIP)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a group-writable .dev is refused and names the directory", function()
    -- Let the group write to the project's .dev folder
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "chmod", "g+w", dir .. "/.dev" }) == 0, "chmod failed")

    -- Expect an ownership refusal that names the folder
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.OWNERSHIP)
    eq(detail, dir .. "/.dev")

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a user-owned chain is refused", function()
    -- Skip when root already owns every path
    if os.getuid() == 0 then
        return
    end

    -- Make a project owned by the current user
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")

    -- Expect an ownership refusal without the trusting stub
    local none, _, reason, detail = root.manifest_copy(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.OWNERSHIP)
    eq(type(detail), "string")

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a manifest swapped for a symlink after the directory checks is refused", function()
    -- Make a project and a secret outside it
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "good\n")
    assert(fs.write(base .. "/outside", "SECRET\n"))
    local before = temp_count()

    -- Swap the manifest for a symlink once the directory checks have passed
    local stat = fs.stat
    local none, message, reason, detail
    trusting(function()
        local trusted_stat = fs.stat
        fs.stat = function(path: string)
            local result = trusted_stat(path)
            if path == "/" then
                assert(fs.remove(manifest))
                assert(fs.symlink(base .. "/outside", manifest))
            end
            return result
        end
        none, message, reason, detail = root.manifest_copy(dir, manifest)
        fs.stat = trusted_stat
    end)
    fs.stat = stat

    -- Expect an open refusal and no copy left behind
    eq(none, nil)
    eq(message, nil)
    eq(reason, root.Reason.OPEN)
    eq(detail, manifest)
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a FIFO manifest returns the not_regular reason without blocking", function()
    -- Make the manifest a FIFO
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p")
    assert(os.run({ "mkfifo", manifest }) == 0, "mkfifo failed")
    assert(os.run({ "chmod", "600", manifest }) == 0, "chmod failed")

    -- Expect a not-regular refusal that names the manifest
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.NOT_REGULAR)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a directory manifest returns the not_regular reason", function()
    -- Make the manifest a directory
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p")
    assert(fs.mkdir(manifest))
    assert(os.run({ "chmod", "755", manifest }) == 0, "chmod failed")

    -- Expect a not-regular refusal that names the manifest
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.NOT_REGULAR)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

local FIXED_ENV = {
    "env",
    "-i",
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    "HOME=/root",
    "LANG=C.UTF-8",
}
local WRAPPER = 5
local INTERPRETER = runtime.exe

local function is_wrapper(argv)
    return argv[1] == "sh" and argv[2] == "-c" and argv[3]:find("trap", 1, true) ~= nil
end

type Opts = {
    ---the verbosity, 0 by default
    verbose: number?,
    ---replaces running the wrapper
    hook: ((argv: { string }, opts: { [any]: any }, run: (...any) -> ...any) -> number)?,
}

local function run_as_root(dir, handler, opts)
    -- Pretend to be root and capture the wrapper call
    opts = opts or {}
    local getuid, run = os.getuid, os.run
    local seen
    os.getuid = function()
        return 0
    end
    os.run = function(argv: { string }, run_opts: os.RunOpts?)
        if not is_wrapper(argv) then
            return run(argv, run_opts)
        end
        seen = { argv = argv, opts = run_opts }
        return opts.hook and opts.hook(argv, run_opts, run) or 0
    end

    -- Run the tools check on the project
    local code
    local passed, err = pcall(function()
        trusting(function()
            code = tools.check({}, {
                name = handler,
                args = {},
                root = dir,
                vars = {},
                verbose = opts.verbose or 0,
            })
        end)
    end)

    -- Restore the real functions and re-raise a failure
    os.getuid, os.run = getuid, run
    if not passed then
        error(err, 0)
    end

    -- Hand back the exit code and the captured wrapper call
    return code, seen
end

local function driver_of(argv)
    return { table.unpack(argv, WRAPPER + 1) }
end

test("the driver runs under env -i with only the fixed variables, from the copy", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")
    local before = temp_count()

    -- Run the check as root
    local code, seen = run_as_root(dir, "tools check")
    eq(code, 0)

    -- Expect the driver to run from the copy under the fixed environment
    local argv = seen.argv
    local copy = argv[WRAPPER]
    ok(copy:find("^/tmp/dev%-tools%."), copy)
    local driver = driver_of(argv)
    eq({ table.unpack(driver, 1, 5) }, FIXED_ENV)
    eq(driver[6], INTERPRETER)
    eq(driver[7], "__pkg")
    eq({ driver[8], driver[9], driver[10] }, { "check", "--manifest", copy })
    eq(#driver, 10)
    eq(seen.opts.cwd, dir)

    -- Expect the copy and its private folder to be gone
    ok(not fs.exists(copy), "the copy should be removed")
    ok(not fs.exists(fs.dirname(copy)), "the private folder should be removed")
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the wrapper is a constant script and gets the copy and driver as arguments", function()
    -- Run the check on a project with a hostile name
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "x'$(touch PWNED)", "name binary pacman\n")
    local _, seen = run_as_root(dir, "tools check")

    -- Expect the script to hold no project data and no copy path
    eq({ seen.argv[1], seen.argv[2], seen.argv[4] }, { "sh", "-c", "sh" })
    ok(not seen.argv[3]:find(dir, 1, true), "the script must not hold project data")
    ok(not seen.argv[3]:find(seen.argv[WRAPPER], 1, true), "the script must not hold the copy")

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("verbose adds VERBOSE to the driver environment and nothing else", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")

    -- Run the check at -v
    local _, seen = run_as_root(dir, "tools check", { verbose = 1 })

    -- Expect VERBOSE=1 after the fixed variables and before the interpreter
    local driver = driver_of(seen.argv)
    eq({ table.unpack(driver, 1, 5) }, FIXED_ENV)
    eq(driver[6], "VERBOSE=1")
    eq(driver[7], INTERPRETER)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("at -vv the driver gets VERBOSE=2 and none of the caller's trace settings", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")

    -- Plant trace settings in the caller's environment
    os.defaults.env.BASH_ENV = "/tmp/evil-bash-env"
    os.defaults.env.PS4 = "evil-ps4"

    -- Run the check at -vv and clear the planted settings
    local _, seen = run_as_root(dir, "tools check", { verbose = 2 })
    os.defaults.env = {}

    -- Expect VERBOSE=2 after the fixed variables and none of the planted ones
    local driver = driver_of(seen.argv)
    eq({ table.unpack(driver, 1, 5) }, FIXED_ENV)
    eq(driver[6], "VERBOSE=2")
    eq(driver[7], INTERPRETER)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the copy is gone after the driver exits nonzero or is terminated", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")
    local before = temp_count()

    -- Run the check with a driver that exits nonzero and one that is terminated
    for _, script in ipairs({ "exit 3", "kill -TERM $PPID; sleep 1" }) do
        local gone, copy
        local code = run_as_root(dir, "tools check", {
            hook = function(
                argv: { string },
                opts: os.RunOpts?,
                run: (argv: { string }, opts: os.RunOpts?) -> number
            )
                -- Remember where the wrapper put the copy
                copy = argv[WRAPPER]

                -- Swap the driver for the failing script
                local real = { table.unpack(argv, 1, WRAPPER) }
                for _, word in ipairs({ "sh", "-c", script }) do
                    real[#real + 1] = word
                end

                -- Record whether the wrapper removed the copy
                local result = run(real, opts)
                gone = not fs.exists(copy)
                return result
            end,
        })
        ok(code ~= 0, "the driver's failure should reach the caller")
        ok(gone, "the wrapper should remove the copy for " .. script)
    end

    -- Expect no temp folder left behind
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a failing fstat is a refusal, not a traceback", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")

    -- Make fstat fail
    local fstat = fs.fstat
    fs.fstat = function()
        return nil, "no fstat"
    end

    -- Copy the manifest under the failing fstat, then restore it
    local none, message, reason, detail
    local passed, err = pcall(function()
        none, message, reason, detail = copy_of(dir, manifest)
    end)
    fs.fstat = fstat
    assert(passed, err)

    -- Expect an open refusal that names the manifest
    eq(none, nil)
    eq(message, nil)
    eq(reason, root.Reason.OPEN)
    eq(detail, manifest)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

local function with_mktemp(stub, fn)
    -- Route mktemp to the stub and everything else to the real capture
    local capture = os.capture
    os.capture = function(argv: { string }, ...: os.RunOpts?)
        if argv[1] == "mktemp" then
            return stub()
        end
        return capture(argv, ...)
    end

    -- Run the body without letting a failure skip the restore
    local passed, err = pcall(fn)

    -- Restore the real capture and re-raise a failure
    os.capture = capture
    if not passed then
        error(err, 0)
    end
end

local function failing_mktemp()
    return "", 1
end

local function missing_mktemp(base)
    return function()
        return base .. "/missing/copy\n", 0
    end
end

local function noting(fn)
    -- Collect the notes the body writes
    local note = command.note
    local lines = {}
    command.note = function(text: string)
        lines[#lines + 1] = text
    end

    -- Run the body without letting a failure skip the restore
    local passed, err = pcall(fn)

    -- Restore the real note and re-raise a failure
    command.note = note
    if not passed then
        error(err, 0)
    end

    -- Hand back the collected notes
    return lines
end

test("manifest_copy returns the temp reason when mktemp fails", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")

    -- Copy the manifest while mktemp fails
    local none, message, reason, detail
    with_mktemp(failing_mktemp, function()
        none, message, reason, detail = copy_of(dir, manifest)
    end)

    -- Expect the temp reason with no detail
    eq(none, nil)
    eq(message, nil)
    eq(reason, root.Reason.TEMP)
    eq(detail, nil)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("manifest_copy returns the write reason with the copy path", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    local before = temp_count()

    -- Copy the manifest while mktemp names a path in a missing folder
    local none, message, reason, detail
    with_mktemp(missing_mktemp(base), function()
        none, message, reason, detail = copy_of(dir, manifest)
    end)

    -- Expect the write reason with the copy path and nothing left behind
    eq(none, nil)
    eq(message, nil)
    eq(reason, root.Reason.WRITE)
    eq(detail, base .. "/missing/copy")
    ok(not fs.exists(base .. "/missing/copy"), "no copy should be left")
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("tools check writes the temp file sentence when mktemp fails", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")

    -- Run the check as root while mktemp fails
    local code, seen
    local lines = noting(function()
        with_mktemp(failing_mktemp, function()
            code, seen = run_as_root(dir, "tools check")
        end)
    end)

    -- Expect a failure, no driver run and the temp file sentence
    eq(code, 1)
    eq(seen, nil)
    eq(lines, { "Cannot make a temp file." })

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("tools check writes the cannot write sentence with the copy path", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")

    -- Run the check as root while mktemp names a path in a missing folder
    local code, seen
    local lines = noting(function()
        with_mktemp(missing_mktemp(base), function()
            code, seen = run_as_root(dir, "tools check")
        end)
    end)

    -- Expect a failure, no driver run and the cannot write sentence
    eq(code, 1)
    eq(seen, nil)
    eq(lines, { "Cannot write " .. base .. "/missing/copy." })

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a refused manifest never reaches the driver and leaves no copy", function()
    -- Let the group write to the project's .dev folder
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "x\n")
    assert(os.run({ "chmod", "g+w", dir .. "/.dev" }) == 0, "chmod failed")
    local before = temp_count()

    -- Run the check as root
    local code, seen = run_as_root(dir, "tools check")

    -- Expect a failure, no driver run and no copy
    eq(code, 1)
    eq(seen, nil)
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a removed working directory exits 1 instead of hanging and names it", function()
    -- Make a working directory
    local base = assert(fs.realpath(support.tempdir()))
    local dir = base .. "/gone"
    assert(fs.mkdir(dir))

    -- Run dev from the directory after removing it
    local out, code = os.capture_timed({
        "sh",
        "-c",
        'cd "$1" && rmdir "$1" && exec "$2" help',
        "sh",
        dir,
        MAIN,
    }, 10, { merge = true, env = { CI = "", DEV_REMOTE = "0" } })

    -- Expect a failure that names the directory
    eq(code, 1)
    ok(out:find("The working directory " .. dir .. " cannot be read.\n", 1, true), out)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses a repeated --manifest and accepts one root-owned manifest", function()
    -- Make two private projects
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    local other_dir, other = project(base, "q", "y\n")
    assert(os.run({ "chmod", "700", dir .. "/.dev", other_dir .. "/.dev" }) == 0)

    -- Accept one root-owned manifest and refuse a repeated flag
    trusting(function()
        ok(root.allowed({ "__pkg", "check", "--manifest", manifest }))
        ok(not root.allowed({ "__pkg", "check", "--manifest", manifest, "--manifest", other }))
        ok(not root.allowed({ "__pkg", "check", "--manifest", other, "--manifest", manifest }))
    end)

    -- Refuse the same manifest when the user owns it
    ok(not root.allowed({ "__pkg", "check", "--manifest", manifest }))

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses a manifest in a folder anyone else can enter", function()
    -- Make a project with a manifest
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")

    -- Refuse the manifest under each mode that lets others in
    for _, mode in ipairs({ "777", "755", "750", "710" }) do
        assert(os.run({ "chmod", mode, dir .. "/.dev" }) == 0, "chmod failed")
        trusting(function()
            ok(not root.allowed({ "__pkg", "check", "--manifest", manifest }), mode)
        end)
    end

    -- Accept it once the folder is private
    assert(os.run({ "chmod", "700", dir .. "/.dev" }) == 0, "chmod failed")
    trusting(function()
        ok(root.allowed({ "__pkg", "check", "--manifest", manifest }))
    end)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses a link or a writable folder above the manifest", function()
    -- Make a private project and a link to its folder
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "chmod", "700", dir .. "/.dev" }) == 0, "chmod failed")
    assert(os.run({ "ln", "-s", dir .. "/.dev", base .. "/lnk" }) == 0, "ln failed")

    -- Refuse the link and then the manifest once the project folder is writable
    trusting(function()
        ok(root.allowed({ "__pkg", "check", "--manifest", manifest }))
        ok(not root.allowed({ "__pkg", "check", "--manifest", base .. "/lnk/tools.tsv" }))
        assert(os.run({ "chmod", "777", dir }) == 0, "chmod failed")
        ok(not root.allowed({ "__pkg", "check", "--manifest", manifest }))
    end)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate accepts a root-owned link above the manifest folder", function()
    -- Make a private project and a link to the folder that holds it
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "chmod", "700", dir .. "/.dev" }) == 0, "chmod failed")
    assert(os.run({ "ln", "-s", base, base .. "-link" }) == 0, "ln failed")

    -- Expect the manifest to pass by way of the link
    trusting(function()
        local via_link = base .. "-link" .. manifest:sub(#base + 1)
        ok(root.allowed({ "__pkg", "check", "--manifest", via_link }))
    end, MACOS_LINK_MODE)

    -- Remove the sandbox and the link
    fs.remove(base .. "-link")
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses a link whose target sits under a writable folder", function()
    -- Make a private project under a folder anyone can write, with a link to that folder
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "chmod", "700", dir .. "/.dev" }) == 0, "chmod failed")
    assert(os.run({ "chmod", "777", base }) == 0, "chmod failed")
    assert(os.run({ "ln", "-s", base, base .. "-link" }) == 0, "ln failed")

    -- Expect the resolved chain to refuse what the link walk accepts
    trusting(function()
        local via_link = base .. "-link" .. manifest:sub(#base + 1)
        ok(not root.allowed({ "__pkg", "check", "--manifest", via_link }))
    end, MACOS_LINK_MODE)

    -- Remove the sandbox and the link
    fs.remove(base .. "-link")
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses --log-file and the --manifest=X form", function()
    -- Make a private project
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "chmod", "700", dir .. "/.dev" }) == 0, "chmod failed")

    -- Refuse a log file and the joined flag form
    trusting(function()
        ok(not root.allowed({ "__pkg", "install", "--manifest", manifest, "--log-file", "/etc/x" }))
        ok(not root.allowed({ "__pkg", "check", "--manifest=" .. manifest }))
    end)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("manifest_copy puts the manifest and the pins file in one 0700 folder", function()
    -- Write a manifest and a pins file
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "name binary pacman\n")
    assert(fs.write(dir .. "/.dev/releases.tsv", "name version sha256 url path\n"))

    -- Copy them
    local copy = assert(copy_of(dir, manifest))
    local folder = fs.dirname(copy)

    -- Expect both files in a private folder that the gate accepts
    eq(fs.read(copy), "name binary pacman\n")
    eq(fs.read(folder .. "/releases.tsv"), "name version sha256 url path\n")
    eq(bit32.band(fs.stat(folder).mode, 511), 448)
    trusting(function()
        ok(root.allowed({ "__pkg", "install", "--manifest", copy }))
    end)

    -- Discard the copy and expect its folder to go with it
    discard(copy)
    ok(not fs.exists(folder), "the private folder should be removed")

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("manifest_copy refuses a pins file that is a link", function()
    -- Link the pins file to a planted file
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "name binary pacman\n")
    assert(fs.write(base .. "/elsewhere.tsv", "planted\n"))
    assert(os.run({ "ln", "-s", base .. "/elsewhere.tsv", dir .. "/.dev/releases.tsv" }) == 0)
    local before = temp_count()

    -- Expect an open refusal that names the pins file and no copy left behind
    local none, _, reason, detail = copy_of(dir, manifest)
    eq(none, nil)
    eq(reason, root.Reason.OPEN)
    eq(detail, dir .. "/.dev/releases.tsv")
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("manifest_copy refuses an oversize or long-lined pins file", function()
    -- Make a project and the two bad pins files
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "name binary pacman\n")
    local before = temp_count()
    local cases = {
        { string.rep("x", MAX + 1), root.Reason.TOO_LARGE },
        { line_of(root.MAX_LINE_BYTES + 1), root.Reason.LONG_LINE },
    }

    -- Refuse each with its own reason
    for _, case in ipairs(cases) do
        assert(fs.write(dir .. "/.dev/releases.tsv", case[1]))
        local none, _, reason, detail = copy_of(dir, manifest)
        eq(none, nil)
        eq(reason, case[2])
        eq(detail, dir .. "/.dev/releases.tsv")
    end

    -- Expect no copy left behind
    eq(temp_count(), before)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("a root run hands the driver the pins file beside the manifest copy", function()
    -- Write a manifest and a pins file
    local base = assert(fs.realpath(support.tempdir()))
    local dir = project(base, "p", "name binary pacman\n")
    assert(fs.write(dir .. "/.dev/releases.tsv", "pinned-text\n"))

    -- Run the check with a driver that prints the pins file beside the copy
    local seen_pins, mode
    local code = run_as_root(dir, "tools check", {
        hook = function(
            argv: { string },
            opts: os.RunOpts?,
            run: (argv: { string }, opts: os.RunOpts?) -> number
        )
            -- Replace the driver with a script that prints the pins file
            local copy = argv[WRAPPER]
            local real = { table.unpack(argv, 1, WRAPPER) }
            for _, word in ipairs({ "sh", "-c", 'cat "${1%/*}/releases.tsv"', "sh", copy }) do
                real[#real + 1] = word
            end

            -- Record the private folder's mode
            mode = bit32.band(fs.stat(fs.dirname(copy)).mode, 511)

            -- Capture what the script printed
            local out = os.capture(real, opts)
            seen_pins = out
            return 0
        end,
    })

    -- Expect the pins text and the private mode
    eq(code, 0)
    eq(seen_pins, "pinned-text\n")
    eq(mode, 448)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the __pkg gate refuses a manifest that is a link or a folder", function()
    -- Link a second manifest name to the real one
    local base = assert(fs.realpath(support.tempdir()))
    local dir, manifest = project(base, "p", "x\n")
    assert(os.run({ "ln", "-s", manifest, dir .. "/.dev/link.tsv" }) == 0, "ln failed")

    -- Refuse the link and the folder
    trusting(function()
        ok(not root.allowed({ "__pkg", "check", "--manifest", dir .. "/.dev/link.tsv" }))
        ok(not root.allowed({ "__pkg", "check", "--manifest", dir .. "/.dev" }))
    end)

    -- Remove the sandbox
    fs.remove(base, { recursive = true })
end)

test("the driver refuses a repeated --manifest in check and install", function()
    for _, sub in ipairs({ "check", "install" }) do
        local out, code = os.capture(
            { runtime.exe, "__pkg", sub, "--manifest", "/a.tsv", "--manifest", "/b.tsv" },
            { stderr = "stdout" }
        )
        eq(code, 2)
        ok(out:find("`--manifest` was given more than once", 1, true), out)
    end
end)
