--!strict
local box = require("@dev/cmd/box")
local command = require("@dev/command")

return command({
    summary = "Reinstall a running box's tools",
    group = "Boxes",
    remote = false,
    args = {
        { name = "box", complete = "box" },
        { name = "rest", list = true },
    },
    run = box.tools_install,
})
