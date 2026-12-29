--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Print the context",
    args = { { name = "words", list = true } },
    run = function(_: command.Opts, args: command.Args, ctx: command.Ctx)
        local vars = {}
        for key, value in pairs(ctx.vars) do
            vars[#vars + 1] = key .. "=" .. value
        end
        table.sort(vars)
        print(ctx.name, ctx.root ~= nil, ctx.verbose)
        print("args", table.concat(args.words, ","))
        print("vars", table.concat(vars, ","))
    end,
})
