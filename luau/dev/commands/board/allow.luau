--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Replace a card's allow field with the guard rails it lifts, as a lead",
    flags = {
        { name = "reason", kind = "string", help = "Why the allow field changes" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        { name = "words", list = true, help = "test-edits, ci-edits or none" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("allow", ctx)
    end,
})
