# dev lint

Check style and formatting for the project type

**Usage**

```
dev lint [flags] [rest...]
```

**Flags**

- `--only <string>`: Run only the steps of this word or category, dev or project (repeatable)
- `--skip <string>`: Leave out the steps of this word or category, even one that --only names (repeatable)
- `--list`: Print the picked steps with their categories and run none
- `--explain`: Print what each picked step is, needs and runs, and run none

**Arguments**

- `[rest...]`: Words for the last step (list)
