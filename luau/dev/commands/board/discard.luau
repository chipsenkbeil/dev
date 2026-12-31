--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Drop a card, labelled discarded, into Done",
    flags = {
        { name = "board", kind = "string", help = "The board the card is on" },
        { name = "reason", kind = "string", help = "Why the card is dropped" },
        {
            name = "source",
            kind = "string",
            help = "The owner's words for a lead's discard on the roadmap board, "
                .. "posted as a decision note",
        },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("discard", ctx)
    end,
})
