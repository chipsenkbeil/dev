--!nonstrict
-- Strict typing is adopted folder by folder.
local host = require("@dev/host")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

-- Run `body` with the two override variables set to `kernel` and `arch`
local function with_overrides(kernel, arch, body)
    local old_kernel, old_arch = os.getenv("DEV_HOST_KERNEL"), os.getenv("DEV_HOST_ARCH")
    os.setenv("DEV_HOST_KERNEL", kernel)
    os.setenv("DEV_HOST_ARCH", arch)
    local ok, err = pcall(body)
    os.setenv("DEV_HOST_KERNEL", old_kernel)
    os.setenv("DEV_HOST_ARCH", old_arch)
    assert(ok, err)
end

check("unset variables give the kernel and architecture of this host", function()
    with_overrides(nil, nil, function()
        assert(host.kernel() == os.name(), host.kernel())
        assert(host.arch() == os.arch(), host.arch())
    end)
end)

check("empty variables count as unset", function()
    with_overrides("", "", function()
        assert(host.kernel() == os.name(), host.kernel())
        assert(host.arch() == os.arch(), host.arch())
    end)
end)

check("a set variable wins over this host", function()
    with_overrides("Darwin", "aarch64", function()
        assert(host.kernel() == "Darwin", host.kernel())
        assert(host.arch() == "aarch64", host.arch())
    end)
end)

if failed then
    os.exit(1)
end
