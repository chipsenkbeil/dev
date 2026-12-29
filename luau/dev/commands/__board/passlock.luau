--!strict
local command = require("@dev/command")
local passlock = require("@dev/board/passlock")

return command({
    summary = "Read a pass entry under the shared lock, the Keychain first",
    hidden = true,
    remote = false,
    args = { { name = "entry", required = true } },
    run = function(_: command.Opts, args: { entry: string })
        return passlock.main(args.entry)
    end,
})
