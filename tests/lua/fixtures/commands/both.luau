--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Print which language ran",
    run = function()
        print("luau ran")
    end,
})
