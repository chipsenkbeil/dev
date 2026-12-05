--!strict
local config = require("@dev/cmd/config")
local command = require("@dev/command")

return command({
    summary = "Ask for the user config keys that are unset and write them",
    group = "Set up a machine or project",
    remote = false,
    run = function()
        return config.run()
    end,
})
