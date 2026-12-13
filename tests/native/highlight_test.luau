--!nonstrict
-- Strict typing is adopted folder by folder.
local markdown = require("@dev/ui/markdown")
local os = require("@dev/os")

local loaded, highlight = pcall(require, "@dev/highlight")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local LUA_FENCE = "```lua\nlocal x = 1\n```\n"
local PLAIN_LUA = "  \27[36mlocal x = 1\27[0m\n"
local COLORED_LUA = "  \27[35mlocal\27[0m x = \27[33m1\27[0m\n"

-- Run in both builds: a fence the highlighter cannot colour stays a plain cyan fence
check("render leaves a fence of an unknown language plain", function()
    local out = markdown("```nosuchlang\nx = 1\n```\n", { color = true })
    assert(out == "  \27[36mx = 1\27[0m\n", out)
end)

check("render leaves a fence with no language plain", function()
    local out = markdown("```\nx = 1\n```\n", { color = true })
    assert(out == "  \27[36mx = 1\27[0m\n", out)
end)

check("render paints no colour when colour is off, whatever the language", function()
    local out = markdown(LUA_FENCE, { color = false })
    assert(out == "  local x = 1\n", out)
end)

if loaded then
    check("lines gives each line its spans tagged by class", function()
        local lines = highlight.lines("lua", 'local s = "a" -- note\nreturn')
        assert(#lines == 2, tostring(#lines))
        local first = lines[1]
        assert(first[1].text == "local" and first[1].class == "keyword", first[1].text)
        assert(first[2].text == " s = " and first[2].class == nil, first[2].text)
        assert(first[3].text == '"a"' and first[3].class == "string", first[3].text)
        assert(first[#first].text == "-- note" and first[#first].class == "comment")
        assert(lines[2][1].text == "return" and lines[2][1].class == "keyword")
    end)

    check("lines is nil for a language that is not built in", function()
        assert(highlight.lines("cobol", "x") == nil)
    end)

    check("render colours a lua fence by class", function()
        local out = markdown(LUA_FENCE, { color = true })
        assert(out == COLORED_LUA, out)
    end)

    check("render reads only the first word of a fence's info string as its language", function()
        local out = markdown("```lua title\nlocal x = 1\n```\n", { color = true })
        assert(out == COLORED_LUA, out)
    end)

    check("render paints strings green, comments dim and constants yellow, line by line", function()
        local out = markdown('```lua\nlocal s = "a" -- hi\nreturn nil\n```\n', { color = true })
        local want = '  \27[35mlocal\27[0m s = \27[32m"a"\27[0m \27[2m-- hi\27[0m\n'
            .. "  \27[35mreturn\27[0m \27[33mnil\27[0m\n"
        assert(out == want, out)
    end)

    check("render paints a type name blue in a rust fence", function()
        local out = markdown("```rust\nlet n: u8\n```\n", { color = true })
        assert(out == "  \27[35mlet\27[0m n: \27[34mu8\27[0m\n", out)
    end)
else
    check("require finds no highlight module in a build without the feature", function()
        assert(not loaded)
    end)

    check("render leaves a lua fence plain in a build without the feature", function()
        local out = markdown(LUA_FENCE, { color = true })
        assert(out == PLAIN_LUA, out)
    end)
end

if failed then
    os.exit(1)
end
