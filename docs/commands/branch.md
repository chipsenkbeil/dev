# dev branch

List, archive and prune branches by content

## dev branch archive

Push a revision to refs/archive/DATE/NAME on every remote

**Usage**

```
dev branch archive [flags] <rev>
```

**Flags**

- `--to <string>`: Archive to this one remote

**Arguments**

- `<rev>`: The revision to archive (required)

## dev branch ls

List branches, remote branches and anonymous jj heads as landed or unlanded

**Usage**

```
dev branch ls
```

## dev branch prune

Delete a branch that is landed by content or archived everywhere

**Usage**

```
dev branch prune <name>
```

**Arguments**

- `<name>`: The branch to delete (required)
