--!nonstrict
-- Strict typing is adopted folder by folder.
local base64 = require("@dev/base64")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local function every_byte()
    local bytes = {}
    for value = 0, 255 do
        table.insert(bytes, string.char(value))
    end
    return table.concat(bytes)
end

check("encode writes the RFC 4648 test vectors with padding", function()
    assert(base64.encode("") == "")
    assert(base64.encode("f") == "Zg==")
    assert(base64.encode("fo") == "Zm8=")
    assert(base64.encode("foo") == "Zm9v")
    assert(base64.encode("foobar") == "Zm9vYmFy")
end)

check("decode round-trips binary data in the standard alphabet", function()
    local data = every_byte()
    local encoded = base64.encode(data)
    assert(string.find(encoded, "+", 1, true) and string.find(encoded, "/", 1, true), encoded)
    assert(base64.decode(encoded) == data)
end)

check("encode_url round-trips binary data without plus, slash or padding", function()
    local data = every_byte() .. "x"
    local encoded = base64.encode_url(data)
    assert(not string.find(encoded, "[+/=]"), encoded)
    assert(string.find(encoded, "-", 1, true) and string.find(encoded, "_", 1, true), encoded)
    assert(base64.decode_url(encoded) == data)
end)

check("decode_url accepts padded text as well as unpadded", function()
    assert(base64.decode_url("Zg==") == "f")
    assert(base64.decode_url("Zg") == "f")
end)

check("decode keeps a NUL byte", function()
    assert(base64.decode(base64.encode("a\0b")) == "a\0b")
end)

check("decode returns nil and a reason for text outside the alphabet", function()
    local data, reason = base64.decode("!!!!")
    assert(data == nil)
    assert(string.find(reason, "invalid base64", 1, true), reason)
end)

check("decode refuses the URL-safe alphabet and decode_url refuses the standard one", function()
    assert(base64.decode("_-8=") == nil)
    assert(base64.decode_url("/+8") == nil)
end)

check("decode refuses text that lost its padding", function()
    assert(base64.decode("Zg") == nil)
end)

if failed then
    os.exit(1)
end
