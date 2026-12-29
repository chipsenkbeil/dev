--!strict
local command = require("@dev/command")
local board_card = require("@dev/complete/board_card")
local complete = require("@dev/complete")
local registry = require("@dev/registry")
local shape = require("@dev/shape")

return command({
    summary = "List what the last word can complete to, for shell completion",
    hidden = true,
    remote = false,
    passthrough = true,
    flags = {
        {
            name = "refresh-cards",
            kind = "string",
            help = "Rewrite the card cache file from the card list, the detached step",
        },
        {
            name = "cur",
            kind = "string",
            help = "The word being completed, which a shell cannot pass empty",
        },
    },
    args = {
        {
            name = "words",
            list = true,
            help = "The words typed after dev, the last being completed",
        },
    },
    run = function(opts: command.Opts, args: command.Args, ctx: command.Ctx)
        local refresh = opts.refresh_cards
        if type(refresh) == "string" then
            return if board_card.refresh(ctx.root, refresh) then 0 else 1
        end
        local words: { string } = {}
        for _, word in ipairs(shape.items(args.words)) do
            if type(word) == "string" then
                words[#words + 1] = word
            end
        end
        local passthrough: { string } = ctx.passthrough or {}
        for _, word in ipairs(passthrough) do
            words[#words + 1] = word
        end
        local cur = opts.cur
        if type(cur) == "string" then
            words[#words + 1] = cur
        end
        return complete.run(ctx.root, registry.load(ctx.root, { warn = function() end }), words)
    end,
})
