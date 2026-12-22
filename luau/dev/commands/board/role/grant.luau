--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Grant an agent role on boards, each found by name",
    long = "Finds the role and every board by name, then sends one grant for each board. An unknown name exits 1 before the first write. It sends the `[board.pomb] token`, which needs the `roles.grant` permission on each board, and only a lead runs it. `dev board role add` makes the role.",
    args = {
        { name = "name", required = true, help = "The role's name" },
        { name = "boards", required = true, list = true, help = "The boards to grant it on" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx): number
        return require("@dev/cmd/board").invoke("role grant", ctx)
    end,
})
