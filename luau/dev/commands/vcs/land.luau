--!strict
local command = require("@dev/command")
local land = require("@dev/cmd/land")

return command({
    summary = "Land the workspace's change on trunk, in a repo with no board",
    group = "Share it",
    remote = false,
    requires = { "workspace", "lead" },
    flags = {
        {
            name = "dry-run",
            kind = "boolean",
            help = "Print what the land would do and land nothing",
        },
        { name = "undo", kind = "boolean", help = "Undo the last land" },
    },
    run = function(opts: command.Opts, _: command.Args, ctx: command.Ctx)
        return land.run(opts, ctx)
    end,
})
