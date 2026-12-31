--!strict
local command = require("@dev/command")
local types = require("@dev/cmd/types")

return command({
    summary = "Download the crates and advisory data for offline lint and test",
    group = "Check your work",
    hidden = true,
    remote = false,
    args = { { name = "rest", list = true, help = "Words for the last step" } },
    pass_unknown = true,
    passthrough = true,
    run = types.runner("fetch"),
})
