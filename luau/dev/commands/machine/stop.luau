--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Stop a box, which ci deletes later unless it is resumed",
    group = "Machines",
    remote = false,
    args = {
        { name = "box", complete = "box" },
    },
    run = box.stop,
})
