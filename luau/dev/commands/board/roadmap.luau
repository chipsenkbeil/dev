--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Print each ranked epic of the roadmap board with its progress",
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("roadmap", ctx)
    end,
})
