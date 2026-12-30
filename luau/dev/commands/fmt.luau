--!strict
local command = require("@dev/command")
local types = require("@dev/cmd/types")

return command({
    summary = "Format the source for the project type",
    group = "Check your work",
    remote = false,
    requires = { "workspace", "lead" },
    flags = { types.pick_only, types.pick_skip, types.check_flag },
    args = { { name = "rest", list = true, help = "Words for the last step" } },
    pass_unknown = true,
    passthrough = true,
    run = types.runner("fmt"),
})
