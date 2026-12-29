--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local tokens = require("@dev/tokens")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

check("equal returns true alone for two Rust sources that differ in a plain comment", function()
    local equal, reason = tokens.equal("rust", "fn f() {}\n", "// note\nfn f() {}\n")
    assert(equal == true and reason == nil)
end)

check("equal returns false and a reason for two Rust sources that differ in code", function()
    local equal, reason = tokens.equal("rust", "fn f() {}\n", "fn g() {}\n")
    assert(equal == false, "equal")
    assert(reason:find("differs", 1, true), reason)
end)

check("equal returns true alone for two Luau sources that differ in spacing", function()
    local equal, reason = tokens.equal("luau", "local x = 1\n", "local   x=1\n")
    assert(equal == true and reason == nil)
end)

check("equal returns false for a Luau directive that changed", function()
    local equal = tokens.equal("luau", "--!strict\nlocal x = 1\n", "local x = 1\n")
    assert(equal == false)
end)

check("equal returns false and a reason for a source that does not parse", function()
    local equal, reason = tokens.equal("luau", "local = 1\n", "local = 1\n")
    assert(equal == false, "equal")
    assert(reason:find("does not parse", 1, true), reason)
    assert(not reason:find("\n"), reason)
end)

check("equal raises for a kind that is neither rust nor luau", function()
    local ok, err = pcall(tokens.equal, "lua", "x = 1", "x = 1")
    assert(not ok, "raised")
    assert(tostring(err):find("unknown kind", 1, true), tostring(err))
end)

if failed then
    os.exit(1)
end
