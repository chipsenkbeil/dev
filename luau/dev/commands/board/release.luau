--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Release the claim taken with dev board take and stop its loop",
    flags = {},
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("release", ctx)
    end,
})
