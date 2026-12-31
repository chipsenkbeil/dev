--!strict
local connect = require("@dev/cmd/connect")
local command = require("@dev/command")

return command({
    summary = "Attach to a box or machine, creating a box if needed",
    group = "Machines",
    remote = false,
    flags = {
        { name = "ssh", kind = "boolean", help = "Go through ci ssh instead of et" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = connect.run,
})
