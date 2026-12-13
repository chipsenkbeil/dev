--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local term = require("@dev/term")

local Key = term.Key

test("decode names the arrow keys from both escape forms and the emacs keys", function()
    eq(term.decode("\27[A"), { Key.UP })
    eq(term.decode("\27OA"), { Key.UP })
    eq(term.decode("\16"), { Key.UP })
    eq(term.decode("\27[B"), { Key.DOWN })
    eq(term.decode("\27OB"), { Key.DOWN })
    eq(term.decode("\14"), { Key.DOWN })
end)

test("decode leaves j and k as plain letters", function()
    eq(term.decode("kj"), { "k", "j" })
end)

test("decode names page, home and end keys in each common form", function()
    eq(term.decode("\27[5~"), { Key.PGUP })
    eq(term.decode("\27[6~"), { Key.PGDN })
    eq(term.decode("\27[H"), { Key.HOME })
    eq(term.decode("\27OH"), { Key.HOME })
    eq(term.decode("\27[1~"), { Key.HOME })
    eq(term.decode("\27[F"), { Key.END })
    eq(term.decode("\27OF"), { Key.END })
    eq(term.decode("\27[4~"), { Key.END })
end)

test("decode names enter, esc, ctrl-c and space", function()
    eq(term.decode("\r"), { Key.ENTER })
    eq(term.decode("\n"), { Key.ENTER })
    eq(term.decode("\27"), { Key.ESC })
    eq(term.decode("\3"), { Key.CTRL_C })
    eq(term.decode(" "), { Key.SPACE })
end)

test("decode passes any other printable byte through", function()
    eq(term.decode("q"), { "q" })
    eq(term.decode("7"), { "7" })
end)

test("decode reads a run of keys in order", function()
    eq(term.decode("\27[A\27[Bq"), { Key.UP, Key.DOWN, "q" })
end)

test("decode skips an escape sequence it does not know", function()
    eq(term.decode("\27[3~q"), { "q" })
end)

test("size returns a positive row and column count", function()
    local rows, cols = term.size()
    ok(rows > 0 and cols > 0)
end)
