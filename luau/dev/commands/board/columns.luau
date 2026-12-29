--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List the columns of a board in board order",
    flags = {},
    args = {
        { name = "board", help = "The board name" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("columns", ctx)
    end,
})
