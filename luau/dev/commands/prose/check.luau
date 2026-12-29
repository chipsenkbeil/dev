--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local prose = require("@dev/prose")

local Rule = prose.Rule

local LONG = [[
It prints `FILE:LINE: RULE "TEXT": ADVICE` for each hit and exits 1 when there is one. A file named `COMMIT_EDITMSG`, or ending in `.commit` or `.jjdescription`, is commit text. Any other file is Markdown.

Code fences, inline code, double-quoted spans, URLs and block quotes are skipped, and so are the comment lines of commit text and everything after its scissors line. The rules are the voice rules that a machine can decide without judgement, and the word lists sit in the checker, in `@dev/prose`. The as reason rule flags a comma followed by as and a clause, which the writer judges.]]

---What to write in place of the text each rule matched.
local ADVICE: { [prose.RuleName]: string } = {
    [Rule.EM_DASH] = "Put the aside in parentheses, or use a double hyphen for an attribution.",
    [Rule.SEMICOLON] = "End the sentence, or chain the clauses with and, or or otherwise.",
    [Rule.BANNED_PHRASE] = "Cut it and state the fact.",
    [Rule.GATE_WORD] = "Write behind, requires, guards or blocks, or name the condition.",
    [Rule.REASON_WORD] = "Attach the reason as a purpose infinitive in the same sentence.",
    [Rule.AS_REASON] = "Drop the reason, or use a purpose infinitive, or write plain so for a consequence.",
    [Rule.VAGUE_RECENCY] = "Name the version, date or number.",
    [Rule.CONTRAST_FRAME] = "Assert the second half on its own.",
    [Rule.BOLD_HEADER] = "Write a plain bullet with no bolded lead-in.",
    [Rule.FENCE_GLOSS] = "Delete the line or move it into the intro above the fence.",
    [Rule.ATTRIBUTION] = "Remove it. A commit carries no attribution.",
    [Rule.SUBJECT_PERIOD] = "End the subject on its last word.",
    [Rule.SUBJECT_TENSE] = "Start with the bare imperative, as in add or fix.",
    [Rule.SUBJECT_CASE] = "Start the text after the type(scope) prefix with a lowercase letter.",
}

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
                command.say(`{path}:{hit.line}: {hit.rule} "{hit.text}": {ADVICE[hit.rule]}`)
                hit_count += 1
            end
        end
        if hit_count > 0 then
            return 1
        end
        return 0
    end,
})
