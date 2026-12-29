--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Drop a seat and add it back open, for a token with seats.manage",
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "seat", help = "The seat, such as code, style, test or recheck-code" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("seat reset", ctx)
    end,
})
