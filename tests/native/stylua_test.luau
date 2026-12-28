--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local stylua = require("@dev/stylua")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

check("format returns the formatted text under the defaults when no config is given", function()
    local text, why, reason = stylua.format("local   x   =    1")
    assert(text == "local x = 1\n", text)
    assert(why == nil and reason == nil)
end)

check("format reads the settings of a config text", function()
    local config = table.concat({ 'quote_style = "ForceSingle"', "" }, "\n")
    local text = stylua.format('local s = "a"\n', config)
    assert(text == "local s = 'a'\n", text)
end)

check("format uses the defaults for a config that sets nothing", function()
    local text = stylua.format("local s = 'a'\n", "")
    assert(text == 'local s = "a"\n', text)
end)

check("format reads the syntax a config names", function()
    local source = "local x = y :: number\n"
    local text, why, reason = stylua.format(source, 'syntax = "Lua51"\n')
    assert(text == nil and reason == stylua.Reason.SYNTAX, why)
    text = stylua.format(source, 'syntax = "Luau"\n')
    assert(text == "local x = y :: number\n", text)
end)

check("format returns nil, the text and CONFIG for a config key StyLua refuses", function()
    local text, why, reason = stylua.format("x = 1\n", "colour = 1\n")
    assert(text == nil and reason == stylua.Reason.CONFIG, reason)
    assert(why:find("colour", 1, true), why)
    assert(not why:find("\n"), why)
end)

check("format returns CONFIG for a config that is not TOML", function()
    local text, _, reason = stylua.format("x = 1\n", "column_width = \n")
    assert(text == nil and reason == stylua.Reason.CONFIG, reason)
end)

check("format returns nil, one line and SYNTAX for source that does not parse", function()
    local text, why, reason = stylua.format("local x = 1\nlocal = 2\n")
    assert(text == nil and reason == stylua.Reason.SYNTAX, reason)
    assert(why:find("2:", 1, true), why)
    assert(not why:find("\n"), why)
end)

check("format reads Lua 5.4 syntax under the config that names it", function()
    local source = "local x <const> = 1\n"
    local text = stylua.format(source, 'syntax = "Lua54"\n')
    assert(text == source, text)
end)

check("Reason names the two reasons a failure returns", function()
    assert(stylua.Reason.CONFIG ~= stylua.Reason.SYNTAX)
    assert(type(stylua.Reason.CONFIG) == "string" and type(stylua.Reason.SYNTAX) == "string")
end)

if failed then
    os.exit(1)
end
