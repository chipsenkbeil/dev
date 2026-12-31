--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Add labels to a card or remove them with --remove",
    flags = {
        {
            name = "remove",
            kind = "string",
            help = "A label to take off the card",
            list = true,
        },
        { name = "reason", kind = "string", help = "Why a lead sets the trunk-blocker label" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "rest", help = "Labels to add, with an optional + in front", list = true },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("label", ctx)
    end,
})
