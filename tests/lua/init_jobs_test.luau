--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local pipelines = require("@dev/pipelines")
local setup = require("@dev/cmd/setup")
local support = require("./support")

-- Run init in a fresh project whose files are given, with a user config, and return its output
local function run_init(files, config)
    local root = assert(fs.realpath(support.tempdir()))
    for name, text in pairs(files) do
        assert(fs.write(root .. "/" .. name, text))
    end
    local script = string.format(
        "require('@dev/cmd/setup').run({ name = 'demo' }, { root = %q, verbose = 0 })",
        root
    )
    local out, code
    support.with_user_config(config, function()
        out, code = os.capture(support.eval(script), { stderr = "stdout" })
    end)
    eq(code, 0, out)
    return root, out
end

test("init writes .ci/jobs.lua with the target it is given", function()
    -- Write the base pipeline into an empty directory
    local root = support.tempdir()
    eq(setup.write_jobs(root, false, false, "linux-x86-dev", false), "created")

    -- Expect the target in the file
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), pipelines.jobs(false, "linux-x86-dev"))

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes the rust pipeline for a Rust project", function()
    -- Write the Rust pipeline with no target
    local root = support.tempdir()
    eq(setup.write_jobs(root, false, true, nil, false), "created")

    -- Expect the Rust starter, which differs from the base one
    local text = assert(fs.read(root .. "/.ci/jobs.lua"))
    eq(text, pipelines.jobs(true, nil))
    ok(text ~= pipelines.jobs(false, nil), text)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes no .ci/jobs.lua on a dry run", function()
    -- Write the pipeline on a dry run
    local root = support.tempdir()
    eq(setup.write_jobs(root, true, false, nil, false), "created")

    -- Leave no file behind
    eq(fs.exists(root .. "/.ci"), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init leaves an existing .ci/jobs.lua untouched", function()
    -- Start from a pipeline the owner wrote
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.ci", { parents = true }))
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))

    -- Expect it kept with its reason, and unchanged
    local outcome, reason = setup.write_jobs(root, false, false, "linux-x86-dev", false)
    eq({ outcome, reason }, { "kept", "exists" })
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), "return mine\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init overwrites an existing .ci/jobs.lua with force", function()
    -- Start from a pipeline the owner wrote
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.ci", { parents = true }))
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))

    -- Expect it refreshed to the starter pipeline
    eq(setup.write_jobs(root, false, false, "linux-x86-dev", true), "refreshed")
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), pipelines.jobs(false, "linux-x86-dev"))

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes nothing over an existing .ci/jobs.lua on a dry run with force", function()
    -- Start from a pipeline the owner wrote
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.ci", { parents = true }))
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))

    -- Expect it reported refreshed and unchanged
    eq(setup.write_jobs(root, true, false, nil, true), "refreshed")
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), "return mine\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init leaves the pipeline it cannot write", function()
    -- Start from a project whose .ci is a plain file
    local root = support.tempdir()
    assert(fs.write(root .. "/.ci", "not a folder\n"))

    -- Expect the file left, with the reason
    local outcome, message = setup.write_jobs(root, false, false, nil, false)
    eq(outcome, "left")
    ok(message ~= nil and message ~= "", message)
    eq(fs.exists(root .. "/.ci/jobs.lua"), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes the ci.target from the user config into a plain project", function()
    -- Run init in an empty project with both targets configured
    local root, out = run_init({}, 'ci.target = "plain-target"\nci.rust_target = "rust-target"\n')

    -- Expect the base pipeline on the plain target and the created line
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), pipelines.jobs(false, "plain-target"))
    ok(out:find("created: .ci/jobs.lua", 1, true), out)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init writes the ci.rust_target from the user config into a Rust project", function()
    -- Run init in a Cargo project with both targets configured
    local root = run_init(
        { ["Cargo.toml"] = '[package]\nname = "demo"\n' },
        'ci.target = "plain-target"\nci.rust_target = "rust-target"\n'
    )

    -- Expect the Rust pipeline on the Rust target
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), pipelines.jobs(true, "rust-target"))

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("init keeps an existing .ci/jobs.lua and says why", function()
    -- Run init in a project that has a pipeline already
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.ci", { parents = true }))
    assert(fs.write(root .. "/.ci/jobs.lua", "return mine\n"))
    local script = string.format(
        "require('@dev/cmd/setup').run({ name = 'demo' }, { root = %q, verbose = 0 })",
        root
    )
    local out, code = os.capture(support.eval(script), { stderr = "stdout" })

    -- Expect the file unchanged and the kept line
    eq(code, 0, out)
    eq(assert(fs.read(root .. "/.ci/jobs.lua")), "return mine\n")
    ok(out:find("kept: .ci/jobs.lua (exists)", 1, true), out)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)
