--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
    group = "Share it",
    remote = false,
    summary = "List the open questions addressed to you",
    long = "Lists the open questions that Pomb addresses to the calling token, oldest first. The owner sees the questions with no addressee, and a role token sees its role's. `dev board ask` asks one and `dev board answer` answers one.",
    flags = {},
    args = {},
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("questions", ctx)
    end,
})
