--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Move the Ready cards that wait on an open blocker to Waiting",
    flags = {
        {
            name = "dry-run",
            kind = "boolean",
            help = "List the cards that would move and change nothing",
        },
        {
            name = "rollback",
            kind = "string",
            help = "Move the cards of the receipt PATH back to Ready",
        },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("migrate waiting", ctx)
    end,
})
