--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Make a Pomb agent role with the permissions given",
    long = "Posts the name and each `--permission` to Pomb and prints the new role. It sends the `[board.pomb] token` and never `DEV_BOARD_TOKEN` or a role token file, and only a lead runs it. Pomb takes the call from a root token with the all grant, and any other token needs the browser. `dev board role grant` grants the role on boards.",
    flags = {
        {
            name = "permission",
            kind = "string",
            repeatable = true,
            required = true,
            help = "A permission of the role, given once for each",
        },
    },
    args = {
        { name = "name", required = true, help = "The role's name" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx): number
        return require("@dev/cmd/board").invoke("role add", ctx)
    end,
})
