--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
    group = "Share it",
    remote = false,
    summary = "List the cards an agent decided",
    flags = {},
    args = {},
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("audit", ctx)
    end,
})
