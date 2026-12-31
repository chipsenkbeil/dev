--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Move a card to the top of a column, of another Pomb board with --to-board",
    flags = {
        { name = "board", kind = "string", help = "The board the card is on" },
        { name = "lane", kind = "string", help = "Put the card in this lane" },
        {
            name = "landed-with",
            kind = "string",
            help = "Close the card as landed in the commit of this other card, into Release or Done",
        },
        { name = "max-size", kind = "string", help = "Refuse a card larger than this size" },
        {
            name = "no-change",
            kind = "boolean",
            help = "Close the card into Done as no-change, labelling it after the move",
        },
        {
            name = "reason",
            kind = "string",
            help = "Close an Icebox card with no change on its size alone, naming why in the done note",
        },
        {
            name = "source",
            kind = "string",
            help = "The owner's words for a lead's move on the roadmap board, "
                .. "posted as a decision note",
        },
        {
            name = "to-board",
            kind = "string",
            help = "Move the card to a column of this other board",
        },
        {
            name = "wait",
            kind = "string",
            help = "Seconds to keep trying while the column is full",
        },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "column", list = true, help = "The column", complete = "board-column" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("move", ctx)
    end,
})
