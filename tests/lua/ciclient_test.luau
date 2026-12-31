--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local ciclient = require("@dev/ciclient")

test("duration puts seconds after a bare number and leaves any other value alone", function()
    eq(ciclient.duration("3600"), "3600s")
    eq(ciclient.duration("0"), "0s")
    eq(ciclient.duration("90m"), "90m")
    eq(ciclient.duration("1h30m"), "1h30m")
end)

test("ttl hands a whole number of hours over with an h and any other duration as given", function()
    eq({ ciclient.ttl("8") }, { "8h" })
    eq({ ciclient.ttl("24") }, { "24h" })
    eq({ ciclient.ttl("90m") }, { "90m" })
    eq({ ciclient.ttl("1h30m") }, { "1h30m" })
    eq({ ciclient.ttl("2h") }, { "2h" })
    eq({ ciclient.ttl("1d") }, { "1d" })
    eq({ ciclient.ttl("30s") }, { "30s" })
end)

test(
    "ttl refuses what ci refuses, so zero, a sign, a fraction, an unknown unit and a word",
    function()
        local refusal = "The `--ttl` value must be whole hours or terms such as 1h30m, not "
        for _, given in ipairs({ "0", "0m", "-3", "1.5h", "5x", "5x5", "soon" }) do
            eq({ ciclient.ttl(given) }, { nil, refusal .. given .. "." })
        end
    end
)
