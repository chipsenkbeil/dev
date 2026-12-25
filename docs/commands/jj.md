# dev jj

Run the jj helpers that the jj aliases call

## dev jj cheat

Show the jj cheatsheet's mapping tables, or the rows that match a query

**Usage**

```
dev jj cheat [flags] [query...]
```

**Flags**

- `-p, --page`: Show the whole cheatsheet in a pager
- `--complete`: Print the words shell completion offers

**Arguments**

- `[query...]`: Show only the rows that contain these words (list)

## dev jj sync

Fetch every remote, then rebase onto trunk or start a change on it

**Usage**

```
dev jj sync [flags] [rest...]
```

**Flags**

- `--new`: Start a change on trunk and leave the stack in place

**Arguments**

- `[rest...]`: Words for the new change, after --new (list)
