--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List the names of the boards the token sees",
    flags = {},
    args = {},
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("boards", ctx)
    end,
})
