--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local prose = require("@dev/prose")

local LONG = [[
It prints `FILE:LINE: RULE "TEXT": ADVICE` for each hit and exits 1 when there is one. A file named `COMMIT_EDITMSG`, or ending in `.commit` or `.jjdescription`, is commit text. Any other file is Markdown.

Code fences, inline code, double-quoted spans, URLs and block quotes are skipped, and so are the comment lines of commit text and everything after its scissors line. The rules are the voice rules that a machine can decide without judgement, and the word lists sit in the checker, in `@dev/prose`. The as reason rule flags a comma followed by as and a clause, which the writer judges.]]

return command({
    summary = "Check Markdown and commit text against the mechanical prose rules",
    long = LONG,
    group = "Check your work",
    remote = false,
    args = { { name = "files", required = true, list = true, help = "the files to check" } },
    run = function(_opts: command.Opts, args: command.Args, _ctx: command.Ctx): number
        local hit_count = 0
        for _, path in args.files :: { string } do
            local text, reason = fs.read(path)
            if text == nil then
                command.note(`Cannot read {path}: {reason}.`)
                return 2
            end
            for _, hit in prose.check(text, prose.kind_of(path)) do
                command.say(`{path}:{hit.line}: {hit.rule} "{hit.text}": {prose.advice(hit.rule)}`)
                hit_count += 1
            end
        end
        if hit_count > 0 then
            return 1
        end
        return 0
    end,
})
