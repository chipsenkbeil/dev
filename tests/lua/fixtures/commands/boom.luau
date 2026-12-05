--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Raise an error",
    run = function()
        error("boom")
    end,
})
