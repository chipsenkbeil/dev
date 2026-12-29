--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List the cards that sat too long in a column",
    flags = {
        { name = "days", kind = "string", help = "Days a card may sit" },
        { name = "icebox-days", kind = "string", help = "Days a card may sit in Icebox" },
        { name = "lead-hours", kind = "string", help = "Hours a lead card may sit" },
        { name = "flight-hours", kind = "string", help = "Hours an in-flight card may sit" },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("stale", ctx)
    end,
})
