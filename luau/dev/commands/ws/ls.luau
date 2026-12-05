--!strict
local command = require("@dev/command")
local ws = require("@dev/cmd/ws")

return command({
    summary = "List this project's workspaces with their paths",
    group = "Set up a machine or project",
    remote = false,
    run = ws.ls,
})
