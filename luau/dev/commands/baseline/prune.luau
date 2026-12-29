--!strict
local command = require("@dev/command")
local baseline = require("@dev/cmd/baseline")

return command({
    summary = "Lower the lint baseline rows to the hits found now",
    group = "Check your work",
    remote = false,
    long = [[
Runs the project's lint here, counts the hits of every baselined check, and lowers each row of
`.dev/project/lint-baseline.toml` to the count of its file. A row at zero is dropped. A row never
rises, so a file with more hits than its row, or a check lint no longer baselines, exits 1 with
the reason and leaves the file as it was.

Lint passes a file whose count fell below its row and prints one line that names this command,
so fixing an old hit edits no shared file. The lead runs it before each `dev board ship`.]],
    see_also = { "lint" },
    run = function(_: command.Opts, _: command.Args, ctx: command.Ctx): number
        return baseline.prune(ctx.root, baseline.count)
    end,
})
