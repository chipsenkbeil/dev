--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Show the room on each machine and the boxes",
    group = "Machines",
    remote = false,
    flags = {
        { name = "all", kind = "boolean", help = "Include every box" },
        { name = "json", kind = "boolean", help = "Print the ci document" },
    },
    run = box.ls,
})
