--!strict
local command = require("@dev/command")
local jj = require("@dev/cmd/jj")

return command({
    summary = "Fetch every remote, then rebase onto trunk or start a change on it",
    group = "Set up a machine or project",
    remote = false,
    flags = {
        {
            name = "new",
            kind = "boolean",
            help = "Start a change on trunk and leave the stack in place",
        },
    },
    args = { { name = "rest", list = true, help = "Words for the new change, after --new" } },
    pass_unknown = true,
    run = jj.sync,
})
