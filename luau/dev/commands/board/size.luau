--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Set a card's size colour",
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "size", help = "The size" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("size", ctx)
    end,
})
