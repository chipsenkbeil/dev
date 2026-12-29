--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Print the median and p90 minutes cards wait from Verify to Done",
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("flow", ctx)
    end,
})
