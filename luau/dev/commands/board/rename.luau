--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Set a card's title to TEXT",
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "title", help = "The new title" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("rename", ctx)
    end,
})
