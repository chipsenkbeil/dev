--!strict
local connect = require("@dev/cmd/connect")
local command = require("@dev/command")

return command({
    summary = "Same as dev connect",
    group = "Boxes",
    remote = false,
    flags = {
        { name = "ssh", kind = "boolean", help = "Go through ci ssh instead of et" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = connect.run,
})
