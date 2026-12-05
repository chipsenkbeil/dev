--!strict
local testing = require("@dev/testing")
local fs = require("@dev/fs")
local support = require("./support")
local vcs = require("@dev/vcs")

local test, eq = testing.test, testing.eq

local function git_base(root: string): { string }?
    local backend = vcs.require(root)
    if backend == vcs.GIT then
        return vcs.base(root, backend)
    end
    return nil
end

test("comparing a required backend with vcs.GIT narrows it for vcs.base", function()
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(root .. "/.git"))
    eq(git_base(root), { "git", "-C", root })
    fs.remove(root, { recursive = true })
end)
