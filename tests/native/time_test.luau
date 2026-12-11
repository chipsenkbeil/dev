--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local time = require("@dev/time")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local TIMEOUT_FORMS = { { "90", 90 }, { "90s", 90 }, { "20m", 1200 }, { "2h", 7200 }, { "1h", 3600 } }

check("parse then format round-trips a stamp with an offset", function()
    for _, stamp in { "2026-11-02T09:00:00+05:30", "2026-11-02T09:00:00-08:00" } do
        local parsed = assert(time.parse(stamp))
        assert(time.format(parsed) == stamp, stamp)
    end
end)

check("parse then format round-trips a UTC stamp with fractional seconds", function()
    local stamp = "2026-11-02T09:00:00.25Z"
    local parsed = assert(time.parse(stamp))
    assert(parsed.nanos == 250000000, parsed.nanos)
    assert(time.format(parsed) == stamp)
end)

check("parse puts a stamp at the same instant whatever offset it carries", function()
    local east = assert(time.parse("2026-11-02T09:00:00+05:30"))
    local utc = assert(time.parse("2026-11-02T03:30:00Z"))
    assert(east.seconds == utc.seconds)
    assert(east.offset == 19800 and utc.offset == 0)
    assert(utc.seconds == 1793590200, utc.seconds)
end)

check("parse returns nil and a reason for text that is no stamp", function()
    local parsed, reason = time.parse("not a stamp")
    assert(parsed == nil and type(reason) == "string")
    assert(time.parse("2026-11-02T09:00:00") == nil)
end)

check("format writes the stamp in a zone with its offset then", function()
    local parsed = assert(time.parse("2026-01-15T12:00:00Z"))
    assert(time.format(parsed, "UTC") == "2026-01-15T12:00:00Z")
    local zone = time.format(parsed, "America/New_York")
    assert(zone == "2026-01-15T07:00:00-05:00", zone)
end)

check("format returns nil and a reason for an unknown zone", function()
    local parsed = assert(time.parse("2026-01-15T12:00:00Z"))
    local out, reason = time.format(parsed, "Nowhere/Land")
    assert(out == nil and type(reason) == "string")
end)

check("convert keeps the instant and takes the offset of the zone then", function()
    local winter = assert(time.parse("2026-01-15T12:00:00Z"))
    local summer = assert(time.parse("2026-07-15T12:00:00Z"))
    local in_winter = assert(time.convert(winter, "America/New_York"))
    local in_summer = assert(time.convert(summer, "America/New_York"))
    assert(in_winter.seconds == winter.seconds and in_winter.offset == -18000)
    assert(in_summer.seconds == summer.seconds and in_summer.offset == -14400)
end)

check("convert returns nil and a reason for an unknown zone", function()
    local parsed = assert(time.parse("2026-01-15T12:00:00Z"))
    local out, reason = time.convert(parsed, "Nowhere/Land")
    assert(out == nil and type(reason) == "string")
end)

check("add and sub return nil and a reason for a span that is NaN or too large", function()
    local parsed = assert(time.parse("2026-01-15T12:00:00Z"))
    for _, seconds in { 0 / 0, 1e30 } do
        local added, add_reason = time.add(parsed, seconds)
        assert(added == nil and type(add_reason) == "string", seconds)
        local subbed, sub_reason = time.sub(parsed, seconds)
        assert(subbed == nil and type(sub_reason) == "string", seconds)
    end
end)

check("add and sub move a time by seconds and keep its offset", function()
    local start = assert(time.parse("2026-11-02T09:00:00+05:30"))
    local later = assert(time.add(start, 90 * 60))
    assert(time.format(later) == "2026-11-02T10:30:00+05:30", time.format(later))
    local back = assert(time.sub(later, 90 * 60))
    assert(back.seconds == start.seconds and back.nanos == start.nanos)
end)

check("now is a UTC time near the clock of os.time", function()
    local now = time.now()
    assert(now.offset == 0)
    assert(math.abs(now.seconds - os.time()) <= 2)
end)

for _, form in TIMEOUT_FORMS do
    check(`duration reads {form[1]} as {form[2]} seconds`, function()
        assert(time.duration(form[1]) == form[2], form[1])
    end)
end

check("duration reads a span of several units", function()
    assert(time.duration("1h30m") == 5400)
end)

check("duration returns nil and a reason for garbage", function()
    for _, text in { "soon", "", "m", "5x", "-5", "99999999999999999999" } do
        local seconds, reason = time.duration(text)
        assert(seconds == nil and type(reason) == "string", text)
    end
end)

if failed then
    dev_os.exit(1)
end
