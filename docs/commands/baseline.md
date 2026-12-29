# dev baseline

Keep the hits that lint allows in a baseline

## dev baseline adopt

Write the first lint baseline rows of a check

**Usage**

```
dev baseline adopt <check>
```

**Arguments**

- `<check>`: The baselined check to adopt (required)

Runs the project's lint here and writes one row to `.dev/project/lint-baseline.toml` for each file
that has hits of the check, at the count it has now. A new rule that has old hits ships this way.

The check must be registered with `lint:baseline` in the project lint hook. A check that already
has a row is refused with exit 1 and a sentence that names it. Only `dev baseline prune`
changes a row.

See `dev help lint`.

## dev baseline prune

Lower the lint baseline rows to the hits found now

**Usage**

```
dev baseline prune
```

Runs the project's lint here, counts the hits of every baselined check, and lowers each row of
`.dev/project/lint-baseline.toml` to the count of its file. A row at zero is dropped. A row never
rises, so a file with more hits than its row, or a check lint no longer baselines, exits 1 with
the reason and leaves the file as it was.

Lint passes a file whose count fell below its row and prints one line that names this command,
so fixing an old hit edits no shared file. The lead runs it before each `dev board ship`.

See `dev help lint`.
