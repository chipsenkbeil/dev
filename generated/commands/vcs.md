# dev vcs

Pull, push, follow, land, abandon, make workspaces and clean up branches and tags

## dev vcs abandon

Abandon an open Gerrit change by its number or Change-Id

**Usage**

```
dev vcs abandon [flags] <change>
```

**Flags**

- `--reason <string>`: The message to abandon with

**Arguments**

- `<change>`: Change number or Change-Id (required)

## dev vcs follow

Move the main checkout onto trunk

**Usage**

```
dev vcs follow
```

## dev vcs land

Land the workspace's change on trunk, in a repo with no board

**Usage**

```
dev vcs land [flags]
```

**Flags**

- `--dry-run`: Print what the land would do and land nothing
- `--undo`: Undo the last land

## dev vcs pull

Fetch the remote and rebase local work onto it

**Usage**

```
dev vcs pull
```

## dev vcs push

Push the trunk or current branch to the remote of record

**Usage**

```
dev vcs push [flags] [remote...]
```

**Flags**

- `--tag <string>`: Push only this tag (repeatable)

**Arguments**

- `[remote...]`: Remotes to push to (list)

## dev vcs branch

List, archive and prune branches by content

### dev vcs branch archive

Push a revision to refs/archive/DATE/NAME on every remote

**Usage**

```
dev vcs branch archive [flags] <rev>
```

**Flags**

- `--to <string>`: Archive to this one remote

**Arguments**

- `<rev>`: The revision to archive (required)

### dev vcs branch ls

List branches, remote branches and anonymous jj heads as landed or unlanded

**Usage**

```
dev vcs branch ls
```

### dev vcs branch prune

Delete a branch that is landed by content or archived everywhere

**Usage**

```
dev vcs branch prune <name>
```

**Arguments**

- `<name>`: The branch to delete (required)

## dev vcs tag

Delete a tag on the remotes

### dev vcs tag rm

Delete a tag on every remote that holds it

**Usage**

```
dev vcs tag rm <name>
```

**Arguments**

- `<name>`: The tag to delete (required)

## dev vcs ws

Make, list and remove workspaces under one central root

### dev vcs ws adopt

Move a workspace folder of this project into the central root

**Usage**

```
dev vcs ws adopt <path>
```

**Arguments**

- `<path>` (required)

### dev vcs ws ls

List this project's workspaces with their paths

**Usage**

```
dev vcs ws ls
```

### dev vcs ws new

Make a workspace for this project and print its path

**Usage**

```
dev vcs ws new <name>
```

**Arguments**

- `<name>` (required)

### dev vcs ws prune

Forget finished workspaces, abandon empty heads and purge trash over one day old

**Usage**

```
dev vcs ws prune [flags]
```

**Flags**

- `--dry-run`: Print the plan and remove nothing
- `--idle`: Also remove a workspace that holds no change and is in trunk

### dev vcs ws rm

Remove a workspace of this project and keep its folder in the trash for one day

**Usage**

```
dev vcs ws rm [flags] <name>
```

**Flags**

- `--forgotten`: Trash a folder jj no longer lists

**Arguments**

- `<name>` (required)
