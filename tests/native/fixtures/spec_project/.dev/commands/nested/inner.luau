local command = require("@dev/command")

return command({
    summary = "Inner command",
    group = "Nested group",
    run = function() end,
})
