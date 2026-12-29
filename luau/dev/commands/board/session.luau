--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Keep a session's run on the board as one card",
    flags = {
        { name = "orders", kind = "string", help = "The run card orders", repeatable = true },
        { name = "end", kind = "boolean", help = "End the run" },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("session", ctx)
    end,
})
