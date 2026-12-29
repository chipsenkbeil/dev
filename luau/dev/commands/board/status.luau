--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Print the board's backend and name, or every needs:human card with --all",
    flags = {
        { name = "all", kind = "boolean", help = "List every needs:human card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("status", ctx)
    end,
})
