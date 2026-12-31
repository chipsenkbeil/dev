--!strict
local branch = require("@dev/cmd/branch")
local command = require("@dev/command")

return command({
    summary = "Delete a branch that is landed by content or archived everywhere",
    remote = false,
    requires = { "workspace" },
    args = { { name = "name", required = true, help = "The branch to delete" } },
    run = function(_: command.Opts, args: { name: string }, ctx: command.Ctx)
        return branch.prune(args.name, ctx)
    end,
})
