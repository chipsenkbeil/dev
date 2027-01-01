--!strict
local command = require("@dev/command")
local lintset = require("@dev/lintset")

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
        local module = lintset.lint_module(ctx.root)
        if typeof(module) == "function" then
            module(lint, ctx)
        elseif module ~= nil then
            for _, entry in ipairs(module :: { lintset.ProjectCheck }) do
                entry.run(lint, ctx)
            end
        end
        return lint:finish()
    end,
})
