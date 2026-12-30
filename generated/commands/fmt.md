# dev fmt

Format the source for the project type

**Usage**

```
dev fmt [flags] [rest...]
```

**Flags**

- `--only <string>`: Run only the steps of this word or category, dev or project (repeatable)
- `--skip <string>`: Leave out the steps of this word or category, even one that --only names (repeatable)
- `--check`: Write no file, show each change as a diff and exit 1 when a file would change

**Arguments**

- `[rest...]`: Words for the last step (list)
