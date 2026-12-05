--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local text = require("@dev/text")

test("width counts codepoints", function()
    eq(text.width("é●a"), 3)
end)

test("width ignores ANSI escapes", function()
    eq(text.width("\27[32m●\27[0m"), 1)
end)

test("fit cuts with an ellipsis", function()
    eq(text.fit("myproject-k3x", 8), "myproje…")
end)

test("fit leaves a short string alone", function()
    eq(text.fit("short", 8), "short")
end)

test("fit cuts by codepoint and keeps escapes", function()
    eq(text.fit("\27[32mééééé\27[0m", 3), "\27[32méé…\27[0m")
end)

test("fit to width one gives only the ellipsis", function()
    eq(text.fit("abc", 1), "…")
end)

test("fit to width zero gives an empty string and keeps escapes", function()
    eq(text.fit("abc", 0), "")
    eq(text.fit("\27[32mabc\27[0m", 0), "\27[32m\27[0m")
end)

test("words splits on any whitespace", function()
    eq(text.words("  a bb\tc\n"), { "a", "bb", "c" })
end)

test("wrap fills lines up to the width", function()
    eq(text.wrap({ "aa", "bb", "cc" }, 5), { "aa bb", "cc" })
end)

test("wrap gives a word wider than the width its own line", function()
    eq(text.wrap({ "a", "bbbbbbbb", "c" }, 4), { "a", "bbbbbbbb", "c" })
end)

test("wrap counts columns without color escapes", function()
    eq(text.wrap({ "\27[1maa\27[0m", "bb" }, 5), { "\27[1maa\27[0m bb" })
end)

test("wrap of no words is no lines", function()
    eq(text.wrap({}, 5), {})
end)

test("sentence capitalizes and ends with one period", function()
    eq(text.sentence("no tag v1, nothing was pushed"), "No tag v1, nothing was pushed.")
    eq(text.sentence("Already a sentence.\n"), "Already a sentence.")
    eq(text.sentence("/tmp/x is dirty"), "/tmp/x is dirty.")
end)

test("sentence keeps an identifier at the start lowercase", function()
    eq(text.sentence("new.png is missing"), "new.png is missing.")
    eq(text.sentence("--force is not allowed"), "--force is not allowed.")
    eq(text.sentence("`dev` is absent"), "`dev` is absent.")
    eq(text.sentence("my_var is unset"), "my_var is unset.")
    eq(text.sentence("plain words here"), "Plain words here.")
end)

test("count keeps the singular for one and pluralises the rest", function()
    eq(text.count(1, "card"), "1 card")
    eq(text.count(2, "card"), "2 cards")
    eq(text.count(0, "row"), "0 rows")
end)

test("index_of finds the first place of a word and nil when it is absent", function()
    eq(text.index_of({ "a", "b", "a" }, "a"), 1)
    eq(text.index_of({ "a", "b", "a" }, "b"), 2)
    eq(text.index_of({ "a", "b" }, "c"), nil)
    eq(text.index_of({}, "a"), nil)
end)
