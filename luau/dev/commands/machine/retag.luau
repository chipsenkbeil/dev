--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Move a box to another target its machine offers",
    group = "Machines",
    remote = false,
    flags = {
        { name = "target", kind = "string", help = "The target to move to" },
    },
    args = {
        { name = "box", complete = "box" },
    },
    run = box.retag,
})
