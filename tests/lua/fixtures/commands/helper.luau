--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Use a library module",
    run = function()
        print(require("@lib/tools/shout").shout("hi"))
    end,
})
