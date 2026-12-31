--!strict
local command = require("@dev/command")
local text = require("@dev/text")
local luautypes = require("@dev/luautypes")

return command({
    summary = "Write the declarations luau-analyze reads for the dev modules",
    group = "Set up a machine or project",
    remote = false,
    run = function(_: command.Opts, _: command.Args, ctx: command.Ctx)
        local folder = luautypes.folder(ctx.root)
        local changed, reason = luautypes.write(`{ctx.root}/{folder}`, ctx.root)
        if not changed then
            command.die(text.sentence(`The declarations were not written: {reason}`))
        end
        if changed == 0 then
            command.say(`The declarations in {folder} are current.`)
        else
            command.say(`Wrote {changed} files to {folder}.`)
        end
        return 0
    end,
})
