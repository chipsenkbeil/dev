--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Lift the review round cap of a card",
    flags = {
        { name = "reason", kind = "string", help = "Why the cap is lifted" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("lift", ctx)
    end,
})
