--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local os = require("@dev/os")
local fs = require("@dev/fs")
local remote = require("@dev/remote")
local support = require("./support")

test("default_jobs lists nothing when the ci client gives no protocol", function()
    -- Put a ci on the path that fails every call
    local root = assert(fs.realpath(support.tempdir()))
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", "#!/bin/sh\nexit 127\n"))
    assert(os.run({ "chmod", "755", bin .. "/ci" }) == 0, "chmod failed")
    local saved = os.defaults.env
    os.defaults.env = { PATH = bin .. ":" .. os.getenv("PATH") }

    -- Ask for the jobs
    local jobs = remote.default_jobs(root)
    os.defaults.env = saved

    -- Expect no list and no end to the process
    eq(jobs, nil)
end)
