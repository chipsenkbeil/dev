--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

os.on_exit(function()
    os.stdout:write("cleanup\n")
end)
os.stdout:write("ready\n")
os.stdout:flush()
os.nap(30)
os.stdout:write("not interrupted\n")
