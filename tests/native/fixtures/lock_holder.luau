--!nonstrict
-- Strict typing is adopted folder by folder.
local lock = require("@dev/lock")
local os = require("@dev/os")

local held, reason = lock.try_lock(arg[1])
if not held then
    os.stdout:write(`failed {reason}\n`)
    os.stdout:flush()
    os.exit(1)
end
os.on_exit(function()
    os.stdout:write("cleanup\n")
end)
os.stdout:write("LOCK-READY\n")
os.stdout:flush()
os.nap(60)
