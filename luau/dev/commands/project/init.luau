--!strict
local command = require("@dev/command")
local setup = require("@dev/cmd/setup")

return command({
    summary = "Set up a project's version control and remotes",
    group = "Set up a machine or project",
    remote = false,
    requires = { "workspace" },
    flags = {
        { name = "name", kind = "string", help = "The project's name" },
        { name = "dry-run", kind = "boolean", help = "Print each file's line and write nothing" },
        {
            name = "force",
            kind = "boolean",
            help = "Overwrite the files init owns, never a shared file or the version control",
        },
    },
    run = function(opts: command.Opts, _: command.Args, ctx: command.Ctx)
        return setup.run(opts, ctx)
    end,
})
