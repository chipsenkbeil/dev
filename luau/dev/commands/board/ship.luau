--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Move tested Release cards to Done after the release command",
    passthrough = true,
    flags = {
        { name = "rev", kind = "string", help = "The revision to ship" },
    },
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("ship", ctx)
    end,
})
