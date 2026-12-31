--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Archive a box's projects and delete it",
    group = "Machines",
    remote = false,
    flags = {
        { name = "yes", short = "y", kind = "boolean", help = "Do not ask first" },
        { name = "no-archive", kind = "boolean", help = "Delete without archiving projects" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = box.delete,
})
