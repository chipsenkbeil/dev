--!strict
local command = require("@dev/command")
local baseline = require("@dev/cmd/baseline")

return command({
    summary = "Write the first lint baseline rows of a check",
    group = "Check your work",
    remote = false,
    args = { { name = "check", required = true, help = "The baselined check to adopt" } },
    long = [[
Runs the project's lint here and writes one row to `.dev/project/lint-baseline.toml` for each file
that has hits of the check, at the count it has now. A new rule that has old hits ships this way.

The check must be registered with `lint:baseline` in the project lint hook. A check that already
has a row is refused with exit 1 and a sentence that names it. Only `dev baseline prune`
changes a row.]],
    see_also = { "lint" },
    run = function(_: command.Opts, args: { check: string }, ctx: command.Ctx): number
        return baseline.adopt(ctx.root, args.check, baseline.count)
    end,
})
