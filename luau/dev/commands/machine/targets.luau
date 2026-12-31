--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Show the targets a box can run, grouped by machine",
    group = "Machines",
    remote = false,
    flags = {
        { name = "json", kind = "boolean", help = "Print the ci document" },
    },
    run = box.targets,
})
