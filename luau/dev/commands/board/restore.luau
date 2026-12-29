--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Bring a card back from Pomb's recycle bin",
    flags = {},
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("restore", ctx)
    end,
})
