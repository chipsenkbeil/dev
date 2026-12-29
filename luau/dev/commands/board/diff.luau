--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Print the diff of a card's change from its workspace",
    flags = {
        {
            name = "from",
            kind = "string",
            help = "Print the interdiff from this earlier commit of the change",
        },
        { name = "stat", kind = "boolean", help = "Print the file list and counts only" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "path", help = "A path from the workspace root, read literally", list = true },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx): number
        return require("@dev/cmd/board").invoke("diff", ctx)
    end,
})
