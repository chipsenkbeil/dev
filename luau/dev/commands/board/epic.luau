--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Turn a card into an epic",
    flags = {},
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("epic", ctx)
    end,
})
