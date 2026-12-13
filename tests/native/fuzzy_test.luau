--!nonstrict
-- Strict typing is adopted folder by folder.
local fuzzy = require("@dev/fuzzy")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

check("rank puts an exact prefix above a scattered match", function()
    local ranked = fuzzy.rank("fo", { "a-f-x-o", "foo" })
    assert(#ranked == 2, `{#ranked} matches`)
    assert(ranked[1].index == 2 and ranked[2].index == 1, `{ranked[1].index},{ranked[2].index}`)
    assert(ranked[1].score > ranked[2].score)
end)

check("rank gives the 1-based positions of the matched characters", function()
    local ranked = fuzzy.rank("fx", { "a-f-x" })
    local positions = ranked[1].positions
    local got = table.concat(positions, ",")
    assert(#positions == 2 and positions[1] == 3 and positions[2] == 5, got)
end)

check("rank counts positions in code points past a multibyte character", function()
    local ranked = fuzzy.rank("b", { "éèb" })
    assert(ranked[1].positions[1] == 3, tostring(ranked[1].positions[1]))
end)

check("rank leaves out a candidate that does not match", function()
    local ranked = fuzzy.rank("zq", { "foo", "bar" })
    assert(#ranked == 0)
end)

check("rank returns every candidate in order for an empty query", function()
    local ranked = fuzzy.rank("", { "c", "a", "b" })
    assert(#ranked == 3)
    for at, match in ranked do
        assert(match.index == at and #match.positions == 0, `match {at}`)
    end
end)

check("rank reads a lowercase query in any case and an uppercase one exactly", function()
    assert(#fuzzy.rank("foo", { "Foo", "foo" }) == 2)
    local ranked = fuzzy.rank("Foo", { "Foo", "foo" })
    assert(#ranked == 1 and ranked[1].index == 1)
end)

check("rank raises on text that is not UTF-8", function()
    assert(not pcall(fuzzy.rank, "a", { "\255" }))
    assert(not pcall(fuzzy.rank, "\255", { "a" }))
end)

if failed then
    os.exit(1)
end
