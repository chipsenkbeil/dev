--!strict
local command = require("@dev/command")
local pull = require("@dev/cmd/pull")

return command({
    summary = "Fetch the remote and rebase local work onto it",
    group = "Share it",
    remote = false,
    requires = { "workspace" },
    run = function(_: command.Opts, _: command.Args, ctx: command.Ctx)
        return pull.run(ctx)
    end,
})
