--!strict
local command = require("@dev/command")
local follow = require("@dev/cmd/follow")

return command({
    summary = "Move the main checkout onto trunk",
    group = "Share it",
    remote = false,
    requires = { "workspace" },
    run = function(_, _, ctx)
        return follow.run(ctx)
    end,
})
