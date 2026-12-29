--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Show the Pomb credential dev board uses",
    flags = {
        {
            name = "credential",
            kind = "string",
            help = "Show one credential, worker, lead, reviewer or verifier, from its setting",
        },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("whoami", ctx)
    end,
})
