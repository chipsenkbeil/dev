--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
    group = "Share it",
    remote = false,
    summary = "Show the limits of a board and the cards in flight, or set the group limit",
    flags = {
        { name = "set", kind = "string", help = "Set the group limit to N" },
        { name = "mode", kind = "string", help = "Set the limit mode to refuse or warn" },
    },
    args = {
        { name = "board", help = "The board name" },
    },
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("limits", ctx)
    end,
})
