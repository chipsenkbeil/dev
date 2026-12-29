--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Say which reviewer seats a commit of the card still needs",
    flags = {
        {
            name = "seat",
            kind = "string",
            help = "Answer for one seat by exit code: 0 dispatch allowed, 3 already counts or past the cap, 1 or 2 an error",
        },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx): number
        return require("@dev/cmd/board").invoke("seat need", ctx)
    end,
})
