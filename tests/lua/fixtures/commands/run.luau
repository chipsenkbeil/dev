--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")

return command({
    summary = "Print the arguments",
    args = { { name = "words", list = true } },
    run = function(_: command.Opts, args: command.Args)
        print("run got", table.concat(args.words, ","))
    end,
})
