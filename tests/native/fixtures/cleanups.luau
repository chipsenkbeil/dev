--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
dev_os.on_exit(function()
    print("first")
end)
dev_os.on_exit(function()
    error("cleanup broke", 0)
end)
dev_os.on_exit(function()
    print("second")
end)
print("body")
dev_os.exit(3)
