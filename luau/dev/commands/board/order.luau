--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Put cards of one column first, or last with --last, in the order named",
    flags = {
        { name = "last", kind = "boolean", help = "Put the cards at the bottom of their lane" },
    },
    args = {
        { name = "cards", help = "The cards, in order", complete = "board-card", list = true },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("order", ctx)
    end,
})
