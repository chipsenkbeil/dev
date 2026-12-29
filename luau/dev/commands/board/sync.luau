--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Replay the changes queued while Pomb was unreachable",
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("sync", ctx)
    end,
})
