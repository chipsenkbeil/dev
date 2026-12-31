--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local scripts = require("@dev/complete/scripts")

return command({
    summary = "Print the shell completion script for bash, zsh, fish or powershell",
    group = "Set up a machine or project",
    remote = false,
    args = {
        {
            name = "shell",
            required = true,
            help = "bash, zsh, fish or powershell",
            complete = scripts.SHELLS,
        },
    },
    run = function(_: command.Opts, args: command.Args, ctx: command.Ctx): number
        local shell = args.shell
        local script: string? = if type(shell) == "string" then scripts.for_shell(shell) else nil
        if not script then
            return command.usage_error(
                ctx,
                "Unknown shell "
                    .. tostring(shell)
                    .. ". The shells are "
                    .. table.concat(scripts.SHELLS, ", ")
                    .. "."
            )
        end

        -- Raw write: the shell must receive the script bytes exactly.
        os.stdout:write(script)
        return 0
    end,
})
