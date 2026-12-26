--!strict
local command = require("@dev/command")
local runtime = require("@dev/runtime")

type Ctx = {
    ---the project root directory
    root: string,
    ---the verbosity level
    verbose: number,
}

return command({
    summary = "Run only the project fmt module",
    run = function(_: unknown, _: unknown, ctx: Ctx): number
        local run_project: (ctx: Ctx) -> number? =
            runtime.dofile(`{ctx.root}/.dev/project/fmt.luau`)
        return run_project(ctx) or 0
    end,
})
