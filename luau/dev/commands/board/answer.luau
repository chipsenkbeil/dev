--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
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
            name = "other",
            kind = "string",
            help = "An answer outside the choices, in place of --choice",
        },
        { name = "question", kind = "string", help = "An open question's id prefix" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "rest", help = "More words of the quote", list = true },
    },
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("answer", ctx)
    end,
})
