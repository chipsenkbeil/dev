--!strict
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local open = require("@dev/board/open")
local review = require("@dev/board/review")
local shape = require("@dev/shape")

---Say why the review is refused for the round cap, reading the board as `review` does.
---
---Anything it cannot read is left for `review` to report.
---@param root the project root
---@param card_word the card word
---@param rev_word the revision the review names
---@return the refusal sentence, nil when the review may go on
local function round_refusal(root: string, card_word: string, rev_word: string): string?
    local backend = open.backend_at(root)
    if not backend then
        return nil
    end
    local card = common.find_card(backend, card_word)
    local rev = review.resolve(root, rev_word)
    local past = if card then backend:comments(card.id) else nil
    if not card or not rev or not past then
        return nil
    end
    return review.cap_refusal(
        card.id:sub(1, core.MIN_PREFIX),
        past,
        rev.commit,
        review.round_cap(root)
    )
end

return command({
    group = "Share it",
    remote = false,
    summary = "Record that NAME reviewed a commit of the card",
    flags = {
        { name = "kind", kind = "string", help = "code, style, test or recheck" },
        { name = "by", kind = "string", help = "The reviewer" },
        { name = "rev", kind = "string", help = "The revision reviewed" },
        { name = "verdict", kind = "string", help = "clean, minor or needs-work" },
        { name = "of", kind = "string", help = "code, style or test, for a recheck" },
    },
    args = {
        { name = "card", help = "The card", complete = "board-card" },
    },
    run = function(opts: command.Opts, args: command.Args, ctx: command.Ctx)
        local card_word, rev_word = shape.text(args.card), shape.text(opts.rev)
        if card_word and rev_word then
            local refusal = round_refusal(ctx.root, card_word, rev_word)
            if refusal then
                command.die(refusal)
            end
        end
        return require("@dev/cmd/board").invoke("review", ctx)
    end,
})
