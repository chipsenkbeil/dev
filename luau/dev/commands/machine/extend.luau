--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Replace a running box's lifetime, counted from now",
    group = "Machines",
    remote = false,
    flags = {
        { name = "ttl", kind = "string", help = "Hours to live, or a duration on a new ci" },
        { name = "keep", kind = "boolean", help = "Keep the box with no expiry" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = box.extend,
})
