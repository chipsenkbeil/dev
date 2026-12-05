--!strict
local dev_command = require("@dev/command")
local dev_os = require("@dev/os")
local scripts = require("@dev/complete/scripts")

return dev_command({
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
    run = function(_, args, ctx): number
        local shell = args.shell
        local script: string? = if type(shell) == "string" then scripts.for_shell(shell) else nil
        if not script then
            return dev_command.usage_error(
                ctx,
                "Unknown shell "
                    .. tostring(shell)
                    .. ". The shells are "
                    .. table.concat(scripts.SHELLS, ", ")
                    .. "."
            )
        end

        -- Raw write: the shell must receive the script bytes exactly.
        dev_os.stdout:write(script)
        return 0
    end,
})
