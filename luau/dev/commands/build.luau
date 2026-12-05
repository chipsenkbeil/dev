--!strict
local command = require("@dev/command")
local types = require("@dev/cmd/types")

return command({
    summary = "Build the project",
    group = "Check your work",
    args = { { name = "rest", list = true, help = "Words for the last step" } },
    pass_unknown = true,
    passthrough = true,
    run = types.runner("build"),
})
