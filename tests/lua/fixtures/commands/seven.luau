--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Return seven",
    run = function()
        return 7
    end,
})
