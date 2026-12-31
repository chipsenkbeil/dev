--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Start a stopped box again",
    group = "Machines",
    remote = false,
    flags = {
        { name = "ttl", kind = "string", help = "Hours to live, or a duration on a new ci" },
        { name = "keep", kind = "boolean", help = "Keep the box with no expiry" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = box.resume,
})
