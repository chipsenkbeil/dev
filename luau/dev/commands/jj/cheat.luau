--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")
local jj = require("@dev/cmd/jj")

return dev_command({
    summary = "Show the jj cheatsheet's mapping tables, or the rows that match a query",
    group = "Set up a machine or project",
    remote = false,
    flags = {
        {
            name = jj.PAGE_FLAG,
            short = jj.PAGE_SHORT,
            kind = "boolean",
            help = "Show the whole cheatsheet in a pager",
        },
        {
            name = "complete",
            kind = "boolean",
            hidden = true,
            help = "Print the words shell completion offers",
        },
    },
    args = {
        { name = "query", list = true, help = "Show only the rows that contain these words" },
    },
    run = jj.cheat,
})
