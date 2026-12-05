--!strict
local check = require("@dev/cmd/check")
local command = require("@dev/command")

return command({
    summary = "Type-check the project's Luau files with luau-lsp",
    group = "Check your work",
    run = function(_, _, ctx)
        return check.run(ctx)
    end,
})
