--!strict
local backup = require("@dev/cmd/backup")
local command = require("@dev/command")

return command({
    summary = "List the finished backups, newest first",
    group = "Set up a machine or project",
    remote = false,
    long = table.concat({
        "Prints each finished copy as its stamp, a tab and the repositories it holds. ",
        "A `.partial` folder and a folder with no `manifest.json` are not finished and ",
        "are left out. `dev vcs backup new` makes a copy.",
    }, "\n"),
    run = backup.ls,
})
