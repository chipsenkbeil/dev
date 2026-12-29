--!strict
local command = require("@dev/command")

return command({
    group = "Share it",
    remote = false,
    summary = "Run a card's checks rows, print each ci run id and record the results",
    flags = {
        { name = "expect-fail", kind = "boolean", help = "Expect the checks to fail" },
        { name = "hold", kind = "boolean", help = "Hold the next landing while the checks run" },
        {
            name = "timeout",
            kind = "string",
            help = "Time to wait for each row, in seconds or as 20m",
        },
        { name = "run", kind = "string", help = "A ci run id to record" },
        { name = "row", kind = "string", help = "The timed-out row that --run replaces" },
        { name = "rows", kind = "string", help = "Run only these rows, as in 1,3" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
        {
            name = "rest",
            list = true,
            help = "More cards the same change carries",
            complete = "board-card",
        },
    },
    run = function(_opts: command.Opts, _args: command.Args, ctx: command.Ctx)
        return require("@dev/cmd/board").invoke("check", ctx)
    end,
})
