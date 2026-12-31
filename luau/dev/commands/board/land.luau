--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Land a card's change on trunk under the landing turn",
    requires = { "workspace", "lead" },
    flags = {
        { name = "wait", kind = "string", help = "Seconds to wait for the landing turn" },
        { name = "ignore-change-run", kind = "string", help = "Why the change run may be ignored" },
        {
            name = "dry-run",
            kind = "boolean",
            help = "List every land condition, take no turn and land nothing",
        },
        { name = "json", kind = "boolean", help = "With --dry-run, print the conditions as JSON" },
    },
    args = {
        {
            name = "card",
            help = "The card, or the one the workspace is named for",
            complete = "board-card",
        },
        {
            name = "rest",
            list = true,
            help = "More cards to land with it",
            complete = "board-card",
        },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("land", ctx)
    end,
})
