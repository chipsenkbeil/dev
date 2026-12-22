--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Approve an outside model's device pairing as an agent role",
    long = "Reads `dev board whoami` first and, when the token lacks the `issues_roots` opt-in, exits 1 and sends nothing. Only the browser sets that opt-in, so the approval stays in the browser until a token holds it. It sends the `[board.pomb] token`, and only a lead runs it. `dev board role add` makes the role.",
    flags = {
        {
            name = "role",
            kind = "string",
            required = true,
            help = "The agent role the paired token carries",
        },
    },
    args = {
        { name = "code", required = true, help = "The code the device shows" },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx): number
        return require("@dev/cmd/board").invoke("device approve", ctx)
    end,
})
