--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Set the clears-blockers, blocked or gate-pending flag of a Pomb column",
    flags = {
        { name = "clears-blockers", kind = "string", help = "on or off" },
        { name = "blocked", kind = "string", help = "on or off" },
        { name = "gate-pending", kind = "string", help = "on or off" },
    },
    args = {
        { name = "name", help = "The column", complete = "board-column" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("column", ctx)
    end,
})
