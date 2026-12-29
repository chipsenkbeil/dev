--!strict
local command = require("@dev/command")
local tag = require("@dev/cmd/tag")

return command({
    summary = "Delete a tag on every remote that holds it",
    group = "Share it",
    remote = false,
    requires = { "workspace" },
    args = { { name = "name", required = true, help = "The tag to delete" } },
    run = function(_: command.Opts, args: { name: string }, ctx: command.Ctx)
        return tag.rm(args.name, ctx)
    end,
})
