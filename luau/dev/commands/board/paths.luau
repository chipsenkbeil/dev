--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Replace a card's files field with the paths, or append with --add",
    flags = {
        {
            name = "add",
            kind = "boolean",
            help = "Append the paths, which a claimant may do, with --reason",
        },
        { name = "reason", kind = "string", help = "Why the paths are added, for --add" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "names", list = true, help = "The paths" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("paths", ctx)
    end,
})
