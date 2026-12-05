--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local unique = tonumber(os.getenv("DEV_TEST_UNIQUE"))
os.stdout:write("ready\n")
os.stdout:flush()
os.capture_timed({
    "sh",
    "-c",
    ("sleep %d & sleep %d; wait"):format(unique, unique + 1),
}, 60)
os.stdout:write("not interrupted\n")
