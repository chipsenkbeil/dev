--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
    group = "Share it",
    remote = false,
    summary = "List a board's reviewer seats with their roles",
    flags = {
        { name = "board", kind = "string", help = "The board to read, when not this one" },
    },
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("seat ls", ctx)
    end,
})
