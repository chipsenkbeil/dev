--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Show one box as key: value lines",
    group = "Machines",
    remote = false,
    flags = {
        { name = "json", kind = "boolean", help = "Print the ci document" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = box.show,
})
