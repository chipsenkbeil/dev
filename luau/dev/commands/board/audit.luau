--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List the cards an agent decided, or the ticks a lead made",
    flags = {
        {
            name = "ticks",
            kind = "boolean",
            help = "List every outcome a lead ticked, with its reason",
        },
        { name = "since", kind = "string", help = "With --ticks, only the last DAYS days" },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("audit", ctx)
    end,
})
