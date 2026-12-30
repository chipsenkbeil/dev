--!strict
local command = require("@dev/command")
local types = require("@dev/cmd/types")

return command({
    summary = "Check style and formatting for the project type",
    group = "Check your work",
    flags = { types.pick_only, types.pick_skip, types.pick_list, types.pick_explain },
    args = { { name = "rest", list = true, help = "Words for the last step" } },
    pass_unknown = true,
    passthrough = true,
    run = types.runner("lint"),
})
