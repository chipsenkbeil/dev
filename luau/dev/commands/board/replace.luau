--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Swap a card attachment's file in place",
    flags = {},
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "attachment", help = "The attachment id" },
        { name = "file", help = "The file whose bytes replace the attachment's" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("replace", ctx)
    end,
})
