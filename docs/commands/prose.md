# dev prose

Check prose against the mechanical voice rules

## dev prose check

Check Markdown and commit text against the mechanical prose rules

**Usage**

```
dev prose check <files...>
```

**Arguments**

- `<files...>`: the files to check (required; list)

It prints `FILE:LINE: RULE "TEXT": ADVICE` for each hit and exits 1 when there is one. A file named `COMMIT_EDITMSG`, or ending in `.commit` or `.jjdescription`, is commit text. Any other file is Markdown.

Code fences, inline code, double-quoted spans, URLs and block quotes are skipped, and so are the comment lines of commit text and everything after its scissors line. The rules are the voice rules that a machine can decide without judgement, and the word lists sit in the checker, in `@dev/prose`. The as reason rule flags a comma followed by as and a clause, which the writer judges.
