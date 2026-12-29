--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Bring the board to the standard",
    flags = {
        { name = "name", kind = "string", help = "Name of the board to make" },
        {
            name = "admin",
            kind = "boolean",
            help = "Sign in as an admin instead of using the lead token",
        },
        {
            name = "dry-run",
            kind = "boolean",
            help = "List the changes without writing them, reading with the lead token",
        },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("init", ctx)
    end,
})
