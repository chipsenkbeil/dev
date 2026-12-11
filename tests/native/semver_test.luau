--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local semver = require("@dev/semver")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

check("compare orders 0.9.0, 0.10.0 and 1.0.0-rc.1 by number, not by text", function()
    assert(semver.compare("0.9.0", "0.10.0") == -1)
    assert(semver.compare("0.10.0", "0.9.0") == 1)
    assert(semver.compare("0.10.0", "1.0.0-rc.1") == -1)
    assert(semver.compare("1.0.0-rc.1", "0.10.0") == 1)
    assert(semver.compare("0.9.0", "1.0.0-rc.1") == -1)
end)

check("compare puts a pre-release before its release and orders pre-releases", function()
    assert(semver.compare("1.0.0-rc.1", "1.0.0") == -1)
    assert(semver.compare("1.0.0-rc.1", "1.0.0-rc.2") == -1)
    assert(semver.compare("1.0.0-rc.2", "1.0.0-rc.10") == -1)
    assert(semver.compare("1.0.0-alpha", "1.0.0-alpha.1") == -1)
end)

check("compare returns 0 for equal versions and ignores build metadata", function()
    assert(semver.compare("1.2.3", "1.2.3") == 0)
    assert(semver.compare("1.2.3+a", "1.2.3+b") == 0)
end)

check("compare returns nil and a reason that names a refused version", function()
    local order, reason = semver.compare("1.2", "1.0.0")
    assert(order == nil)
    assert(string.find(reason, 'invalid version "1.2"', 1, true), reason)
    local second, second_reason = semver.compare("1.0.0", "x.y.z")
    assert(second == nil)
    assert(string.find(second_reason, 'invalid version "x.y.z"', 1, true), second_reason)
end)

check("parse splits a version into its parts", function()
    local parsed = assert(semver.parse("1.2.3-rc.1+build.5"))
    assert(parsed.major == 1 and parsed.minor == 2 and parsed.patch == 3)
    assert(parsed.pre == "rc.1" and parsed.build == "build.5")
end)

check("parse leaves pre and build nil on a plain version", function()
    local parsed = assert(semver.parse("0.10.0"))
    assert(parsed.major == 0 and parsed.minor == 10 and parsed.patch == 0)
    assert(parsed.pre == nil and parsed.build == nil)
end)

check("parse returns nil and a reason for text that is no version", function()
    local parsed, reason = semver.parse("01.2.3")
    assert(parsed == nil)
    assert(string.find(reason, 'invalid version "01.2.3"', 1, true), reason)
end)

check("satisfies answers caret, tilde and comparison ranges", function()
    assert(semver.satisfies("1.4.0", "^1.2") == true)
    assert(semver.satisfies("2.0.0", "^1.2") == false)
    assert(semver.satisfies("1.2.9", "~1.2.3") == true)
    assert(semver.satisfies("1.3.0", "~1.2.3") == false)
    assert(semver.satisfies("1.4.0", ">=1.2, <1.5") == true)
    assert(semver.satisfies("1.5.0", ">=1.2, <1.5") == false)
    assert(semver.satisfies("0.10.0", ">=0.9.0") == true)
end)

check("satisfies keeps a pre-release out of a range that names none", function()
    assert(semver.satisfies("1.3.0-rc.1", "^1.2") == false)
    assert(semver.satisfies("1.3.0-rc.1", ">=1.3.0-rc.0") == true)
end)

check("satisfies returns nil and a reason for a bad version or range", function()
    local answer, reason = semver.satisfies("1.0.0", "not a range")
    assert(answer == nil)
    assert(string.find(reason, 'invalid range "not a range"', 1, true), reason)
    local bad, bad_reason = semver.satisfies("1", "^1")
    assert(bad == nil)
    assert(string.find(bad_reason, 'invalid version "1"', 1, true), bad_reason)
end)

if failed then
    os.exit(1)
end
