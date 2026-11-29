--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")

return dev_command({
    group = "Share it",
    remote = false,
    summary = "Show the Pomb credential dev board uses",
    flags = {
        {
            name = "credential",
            kind = "string",
            help = "Show one credential, worker, lead, reviewer or verifier, from its setting",
        },
    },
    args = {},
    run = function(_opts, _args, ctx)
        return require("@dev/cmd/board").invoke("whoami", ctx)
    end,
})
