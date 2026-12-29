--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "List the cards with an outside comment no later comment answers",
    flags = {
        { name = "all-boards", kind = "boolean", help = "Walk every board the token sees" },
        { name = "json", kind = "boolean", help = "Print the cards as JSON" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("unanswered", ctx)
    end,
})
