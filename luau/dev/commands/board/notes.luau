--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List a card's comments",
    flags = {
        { name = "json", kind = "boolean", help = "Print the comments as JSON" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("notes", ctx)
    end,
})
