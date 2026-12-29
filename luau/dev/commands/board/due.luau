--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Show, set or clear a card's due date",
    flags = {
        { name = "clear", kind = "boolean", help = "Clear the date" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "date", help = "The date, YYYY-MM-DD" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("due", ctx)
    end,
})
