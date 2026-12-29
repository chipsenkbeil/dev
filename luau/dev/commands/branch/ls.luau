--!strict
local branch = require("@dev/cmd/branch")
local command = require("@dev/command")

return command({
    summary = "List branches, remote branches and anonymous jj heads as landed or unlanded",
    group = "Share it",
    remote = false,
    run = function(_: command.Opts, _: command.Args, ctx: command.Ctx)
        return branch.ls(ctx)
    end,
})
