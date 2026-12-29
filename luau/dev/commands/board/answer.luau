--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Record an answer to the card's open question",
    flags = {
        { name = "choice", kind = "string", help = "The number of the chosen choice" },
        {
            name = "quote",
            kind = "string",
            help = "The owner's words, required only for an owner question",
        },
        {
            name = "via",
            kind = "string",
            help = "Where the quote came from, --via typed or --via relay:NAME, required with --quote",
        },
        {
            name = "other",
            kind = "string",
            help = "An answer outside the choices, in place of --choice",
        },
        {
            name = "decided-by",
            kind = "string",
            help = "Who chose in the owner's place, for a question put to a role or a member. Labels the card decided",
        },
        {
            name = "source",
            kind = "string",
            help = "The id of what the choice rests on, required with --decided-by",
        },
        { name = "question", kind = "string", help = "An open question's id prefix" },
        {
            name = "file",
            kind = "string",
            help = "The description the answer settles, written once the card is freed",
        },
        {
            name = "unchanged",
            kind = "string",
            help = "Why the description stands, posted as a decision note once the card is freed",
        },
        {
            name = "seen",
            kind = "string",
            help = "The start of the current description's sha256, for a card changed since the question",
        },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "rest", help = "More words of the quote", list = true },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("answer", ctx)
    end,
})
