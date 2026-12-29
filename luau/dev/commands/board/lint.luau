--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Report every card, or just CARD, that breaks the board's rules",
    flags = {
        { name = "strict", kind = "boolean", help = "Count every rule as a finding" },
        { name = "open", kind = "boolean", help = "Skip cards in a done column" },
        { name = "rule", kind = "string", help = "Report only this rule", repeatable = true },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("lint", ctx)
    end,
})
