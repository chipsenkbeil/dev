--!strict
local branch = require("@dev/cmd/branch")
local command = require("@dev/command")

return command({
    summary = "Push a revision to refs/archive/DATE/NAME on every remote",
    remote = false,
    requires = { "workspace" },
    flags = {
        { name = "to", kind = "string", help = "Archive to this one remote" },
    },
    args = { { name = "rev", required = true, help = "The revision to archive" } },
    run = function(opts: { to: string? }, args: { rev: string }, ctx: command.Ctx)
        return branch.archive(args.rev, opts.to, ctx)
    end,
})
