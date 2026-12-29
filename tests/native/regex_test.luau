--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local regex = require("@dev/regex")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local DATE = "(?P<year>\\d{4})-(?P<month>\\d{2})-(\\d{2})"

check("is_match handles alternation and counted repetition", function()
    local re = assert(regex.compile("^(cat|dog)s?$"))
    assert(re:is_match("dogs"))
    assert(not re:is_match("bird"))
    local count = assert(regex.compile("^a{2,3}$"))
    assert(count:is_match("aaa"))
    assert(not count:is_match("aaaa"))
end)

check("is_match handles a Unicode class", function()
    local re = assert(regex.compile("^\\p{Greek}+$"))
    assert(re:is_match("αβγ"))
    assert(not re:is_match("abc"))
end)

check("is_match raises on text that is not UTF-8", function()
    local re = assert(regex.compile("a"))
    local ok = pcall(function()
        return re:is_match("\255")
    end)
    assert(not ok)
end)

check("find returns the first and last byte of the first match", function()
    local re = assert(regex.compile("b+"))
    local first, last = re:find("aabbbc")
    assert(first == 3 and last == 5)
end)

check("find counts bytes, not characters", function()
    local re = assert(regex.compile("β"))
    local first, last = re:find("αβ")
    assert(first == 3 and last == 4)
end)

check("find returns nil when nothing matches", function()
    local re = assert(regex.compile("z"))
    local first, last = re:find("abc")
    assert(first == nil and last == nil)
end)

-- Group 0 is the whole match, and a named group is also under its number
check("captures returns named and numbered groups", function()
    local re = assert(regex.compile(DATE))
    local found = assert(re:captures("on 2026-12-10 we shipped"))
    assert(found[0] == "2026-12-10")
    assert(found[1] == "2026")
    assert(found[2] == "12")
    assert(found[3] == "10")
    assert(found.year == "2026")
    assert(found.month == "12")
end)

-- A group that did not take part is absent, never an empty string
check("captures leaves an unmatched group out", function()
    local re = assert(regex.compile("(a)|(b)"))
    local found = assert(re:captures("b"))
    assert(found[1] == nil and found[2] == "b")
end)

check("captures returns nil when nothing matches", function()
    local re = assert(regex.compile(DATE))
    assert(re:captures("no date") == nil)
end)

check("gmatch iterates every match as a captures table", function()
    local re = assert(regex.compile("(\\w)=(\\d)"))
    local seen = {}
    for found in re:gmatch("a=1 b=2 c=3") do
        table.insert(seen, found[1] .. found[2])
    end
    assert(table.concat(seen, ",") == "a1,b2,c3")
end)

check("gmatch ends at once when nothing matches", function()
    local re = assert(regex.compile("z"))
    assert(re:gmatch("abc")() == nil)
end)

check("compile returns nil and a reason with the error position", function()
    local re, reason = regex.compile("ab(c")
    assert(re == nil)
    assert(string.find(reason, "invalid pattern at byte 2:", 1, true), reason)
end)

check("compile names the byte of an unknown Unicode class", function()
    local re, reason = regex.compile("a\\p{Nope}")
    assert(re == nil)
    assert(string.find(reason, "at byte 1:", 1, true), reason)
end)

check("compile refuses look-around", function()
    local re, reason = regex.compile("(?=a)")
    assert(re == nil)
    assert(reason ~= "", reason)
end)

check("compile refuses a backreference", function()
    local re, reason = regex.compile("(a)\\1")
    assert(re == nil)
    assert(reason ~= "", reason)
end)

check("replace expands a template with numbered and named groups", function()
    local re = assert(regex.compile(DATE))
    local out = re:replace("2026-12-10", "${month}/$3/$year ($$)")
    assert(out == "12/10/2026 ($)", out)
end)

check("replace swaps every match, or only the first limit", function()
    local re = assert(regex.compile("a"))
    assert(re:replace("banana", "o") == "bonono")
    assert(re:replace("banana", "o", 2) == "bonona")
end)

check("replace calls a function with each match table", function()
    local re = assert(regex.compile("(?P<n>\\d+)"))
    local out = re:replace("1 and 22", function(found: { [number | string]: string })
        return `<{tonumber(found.n) * 2}>`
    end)
    assert(out == "<2> and <44>", out)
end)

check("replace with a function honours the limit", function()
    local re = assert(regex.compile("\\d"))
    local out = re:replace("1 2 3", function(_found: { [number | string]: string })
        return "#"
    end, 2)
    assert(out == "# # 3", out)
end)

check("replace with a function calls it for an empty match", function()
    local re = assert(regex.compile("x*"))
    local out = re:replace("ab", function(_found: { [number | string]: string })
        return "-"
    end)
    assert(out == "-a-b-", out)
end)

check("replace raises when the function returns a table", function()
    local re = assert(regex.compile("a"))
    local ok = pcall(function()
        return re:replace("a", function()
            return {}
        end)
    end)
    assert(not ok)
end)

check("replace refuses a replacement that is neither string nor function", function()
    local re = assert(regex.compile("a"))
    local ok, err = pcall(function()
        return re:replace("a", 5.5)
    end)
    assert(not ok)
    assert(string.find(tostring(err), "string or function expected", 1, true), tostring(err))
end)

check("replace raises what the replacement function raises", function()
    local re = assert(regex.compile("a"))
    local ok, err = pcall(function()
        return re:replace("a", function()
            error("boom")
        end)
    end)
    assert(not ok)
    assert(string.find(tostring(err), "boom", 1, true), tostring(err))
end)

if failed then
    os.exit(1)
end
