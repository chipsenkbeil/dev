--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local json = require("@dev/json")

local TARGET = "linux-x86-base"
local JOBS = '{"jobs":[{"name":"lint","targets":["' .. TARGET .. '"]}],"pipeline":"./.ci/jobs.lua"}'
local BOX = '{"name":"myproject-k3x","state":"running","profile":"medium","cpu":8,"memory_gib":16,'
    .. '"projects":[{"name":"myproject","path":"/srv/projects/myproject"}],"tailnet_name":"box-myproject-k3x",'
    .. '"created_at":"2026-10-19T14:03:11Z","ttl_hours":4,"expires_at":"2026-10-19T18:03:11Z","stopped_at":null,'
    .. '"delete_after":null,"tmux_sessions":null,"archive":null,"error":null}'

test("decode reads ci's jobs document", function()
    local doc = assert(json.decode(JOBS))
    eq(doc.pipeline, "./.ci/jobs.lua")
    eq(doc.jobs[1].name, "lint")
    eq(doc.jobs[1].targets, { TARGET })
end)

test("decode reads a box document with null fields", function()
    local box = assert(json.decode(BOX))
    eq(box.tmux_sessions, json.null)
    eq(box.stopped_at, json.null)
    eq(box.cpu, 8)
    eq(box.projects[1].path, "/srv/projects/myproject")
end)

test("decode keeps null inside arrays so lengths hold", function()
    local list = assert(json.decode("[1,null,3]"))
    eq(#list, 3)
    eq(list[2], json.null)
end)

test("decode turns escapes and surrogate pairs into UTF-8", function()
    eq(json.decode('"\\u00e9"'), "é")
    eq(json.decode('"\\ud83d\\ude00"'), "😀")
    eq(json.decode('"é😀"'), "é😀")
    eq(json.decode('"a\\n\\t\\"\\\\\\/b"'), 'a\n\t"\\/b')
end)

test("decode rejects an unpaired surrogate", function()
    local value, err = json.decode('"\\ud83d"')
    eq(value, nil)
    ok(err:find("surrogate"), err)
    eq((json.decode('"\\ude00"')), nil)
end)

test("decode reads numbers", function()
    eq(json.decode("1e3"), 1000)
    eq(json.decode("-0.5"), -0.5)
    eq(json.decode("0"), 0)
    eq(json.decode("[1.5E-1]"), { 0.15 })
end)

test("decode rejects malformed numbers", function()
    for _, bad in ipairs({ "01", "-", "1.", "1e", ".5", "+1", "--1" }) do
        eq((json.decode(bad)), nil)
    end
end)

test("decode names the byte offset of trailing data", function()
    local value, err = json.decode('{"a":1} x')
    eq(value, nil)
    eq(err, "unexpected trailing data at offset 9")
end)

test("decode names the offset of other errors", function()
    local _, err = json.decode('{"a":}')
    eq(err, "unexpected character at offset 6")
    _, err = json.decode('{"a":1')
    eq(err, "expected , or } at offset 7")
    _, err = json.decode("")
    eq(err, "unexpected end at offset 1")
    _, err = json.decode('"abc')
    ok(err:find("unterminated string"), err)
end)

test("decode rejects raw control characters in strings", function()
    eq((json.decode('"a\nb"')), nil)
end)

test("decode refuses nesting deeper than 200 without overflowing", function()
    -- Decode 200 levels
    local decoded = assert(json.decode(string.rep("[", 200) .. string.rep("]", 200)))
    ok(type(decoded) == "table", "200 levels should decode")

    -- Refuse 201 levels
    local value, err = json.decode(string.rep("[", 201) .. string.rep("]", 201))
    eq(value, nil)
    ok(err:find("nesting too deep"), err)

    -- Refuse a hundred thousand unclosed levels
    value = json.decode(string.rep("[", 100000))
    eq(value, nil)
end)

test("decode accepts literals and whitespace", function()
    eq(json.decode(" \n[true , false,\tnull ] "), { true, false, json.null })
end)

test("encode writes scalars", function()
    eq(json.encode(1), "1")
    eq(json.encode(-0.5), "-0.5")
    eq(json.encode(1e300), "1e+300")
    eq(json.encode(true), "true")
    eq(json.encode(json.null), "null")
    eq(json.encode("x"), '"x"')
end)

test("encode escapes quotes, backslashes and control characters", function()
    eq(json.encode('a"b\\c\n\t\r\8\12\1\31'), '"a\\"b\\\\c\\n\\t\\r\\b\\f\\u0001\\u001f"')
    eq(json.encode("é😀"), '"é😀"')
end)

test("encode tells arrays from objects", function()
    eq(json.encode({ 1, 2, 3 }), "[1,2,3]")
    eq(json.encode({}), "[]")
    eq(json.encode(json.object()), "{}")
    eq(json.encode({ a = 1 }), '{"a":1}')
    eq((json.encode({ [1] = "x", [3] = "z" })), nil)
    eq(json.encode({ 1, json.null, 3 }), "[1,null,3]")
end)

test("encode orders keys: opts.order first, the rest sorted", function()
    -- Build a document with nested keys
    local doc =
        { zeta = 1, alpha = 2, model = "m", messages = { { role = "user", content = "hi" } } }

    -- Sort every key with no order given
    eq(
        json.encode(doc),
        '{"alpha":2,"messages":[{"content":"hi","role":"user"}],"model":"m","zeta":1}'
    )

    -- Put the ordered keys first at every level
    eq(
        json.encode(doc, { order = { "model", "messages", "role", "content", "absent" } }),
        '{"model":"m","messages":[{"role":"user","content":"hi"}],"alpha":2,"zeta":1}'
    )
end)

test("encode round-trips what decode reads", function()
    local doc = assert(json.decode(BOX))
    eq(json.decode(assert(json.encode(doc))), doc)
end)

test("encode fails on values it cannot write", function()
    -- Refuse a function and name its type
    local text, err = json.encode({ f = print })
    eq(text, nil)
    ok(err:find("function"), err)

    -- Refuse a NaN, an infinity and a key that is no string
    eq((json.encode(0 / 0)), nil)
    eq((json.encode(math.huge)), nil)
    eq((json.encode({ [true] = 1 })), nil)

    -- Refuse a table that holds itself
    local loop = {}
    loop.self = loop
    eq((json.encode(loop)), nil)
end)

test("decode and encode round-trip empty objects and arrays, nested", function()
    for _, text in ipairs({
        '{"a":{}}',
        '{"a":[]}',
        "[{},[]]",
        '{"a":{"b":{},"c":[[]]}}',
        "{}",
        "[]",
    }) do
        eq(json.encode(assert(json.decode(text))), text)
    end
end)

test("decode accepts a raw DEL in a string", function()
    eq(json.decode('"a\127b"'), "a\127b")
    eq(json.encode("a\127b"), '"a\\u007fb"')
end)

test("decode keeps the last value of a repeated key", function()
    eq(json.decode('{"a":1,"a":2}'), { a = 2 })
end)

test("decode rejects a number that overflows", function()
    local value, err = json.decode("[1e999]")
    eq(value, nil)
    eq(err, "number out of range at offset 2")
    eq((json.decode("-1e999")), nil)
end)

test("encode refuses nesting deeper than 200", function()
    -- Refuse 201 levels
    local deep = {}
    for _ = 1, 201 do
        deep = { deep }
    end
    local text, err = json.encode(deep)
    eq(text, nil)
    eq(err, "nesting too deep")

    -- Encode 199 levels
    local nested = {}
    for _ = 1, 199 do
        nested = { nested }
    end
    ok(json.encode(nested), "199 levels should encode")
end)

test("is_object is true for decoded and built objects, empty ones included", function()
    eq(json.is_object(assert(json.decode('{"a":1}'))), true)
    eq(json.is_object(assert(json.decode("{}"))), true)
    eq(json.is_object(json.object()), true)
end)

test("is_object is false for arrays, null and non-tables", function()
    eq(json.is_object(assert(json.decode("[1,2]"))), false)
    eq(json.is_object(assert(json.decode("[]"))), false)
    eq(json.is_object({}), false)
    eq(json.is_object(json.null), false)
    eq(json.is_object("x"), false)
    eq(json.is_object(nil), false)
end)

test("present turns the null sentinel into nil and keeps other values", function()
    eq(json.present(json.null), nil)
    eq(json.present("x"), "x")
    eq(json.present(false), false)
end)
