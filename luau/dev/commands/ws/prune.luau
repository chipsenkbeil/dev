--!strict
local command = require("@dev/command")
local ws = require("@dev/cmd/ws")

return command({
    summary = "Forget finished workspaces, abandon empty heads and purge trash over seven days old",
    group = "Set up a machine or project",
    remote = false,
    flags = {
        { name = "dry-run", kind = "boolean", help = "Print the plan and remove nothing" },
        {
            name = "idle",
            kind = "boolean",
            help = "Also remove a workspace that holds no change and is in trunk",
        },
    },
    run = ws.prune,
})
