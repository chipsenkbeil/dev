--!strict
local command = require("@dev/command")
local runtime = require("@dev/runtime")

type Ctx = {
    ---the project root directory
    root: string,
}

return command({
    summary = "Run only the project test module",
    args = { { name = "nextest", list = true, rest = true } },
    run = function(_: unknown, args: { nextest: { string }? }, ctx: Ctx): number
        local run_project: (ctx: Ctx, args: { string }) -> number? =
            runtime.dofile(`{ctx.root}/.dev/project/test.luau`)
        return run_project(ctx, args.nextest or {}) or 0
    end,
})
