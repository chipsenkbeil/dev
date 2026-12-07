--!strict
local command = require("@dev/command")
local lintset = require("@dev/lintset")
local runtime = require("@dev/runtime")

type Ctx = {
    ---the project root directory
    root: string,
    ---the verbosity level
    verbose: number,
}

return command({
    summary = "Run only the project lint module",
    run = function(_: unknown, _: unknown, ctx: Ctx): number
        local lint = lintset.new(ctx)
        local run_project: (lint: lintset.Lint, ctx: Ctx) -> () =
            runtime.dofile(`{ctx.root}/.dev/project/lint.luau`)
        run_project(lint, ctx)
        return lint:finish()
    end,
})
