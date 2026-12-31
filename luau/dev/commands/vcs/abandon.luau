--!strict
local abandon = require("@dev/cmd/abandon")
local command = require("@dev/command")

return command({
    summary = "Abandon an open Gerrit change by its number or Change-Id",
    group = "Share it",
    requires = { "workspace", "lead" },
    flags = {
        { name = "reason", kind = "string", help = "The message to abandon with" },
    },
    args = { { name = "change", required = true, help = "Change number or Change-Id" } },
    run = function(opts: { reason: string? }, args: { change: string }, ctx: command.Ctx)
        return abandon.run(args.change, opts.reason, ctx)
    end,
})
