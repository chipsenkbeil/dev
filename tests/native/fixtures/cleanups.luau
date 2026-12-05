--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
os.on_exit(function()
    print("first")
end)
os.on_exit(function()
    error("cleanup broke", 0)
end)
os.on_exit(function()
    print("second")
end)
print("body")
os.exit(3)
