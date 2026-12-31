--!strict
local command = require("@dev/command")
local tools = require("@dev/cmd/tools")

return command({
    summary = "Report which of the manifest's tools are missing from PATH",
    remote = false,
    flags = {
        { name = "group", kind = "string", help = "Keep only this group" },
    },
    run = function(opts: command.Opts, _: command.Args, ctx: command.Ctx)
        return tools.check(opts, ctx)
    end,
})
