# dev ws

Make, list and remove workspaces under one central root

## dev ws adopt

Move a workspace folder of this project into the central root

**Usage**

```
dev ws adopt <path>
```

**Arguments**

- `<path>` (required)

## dev ws ls

List this project's workspaces with their paths

**Usage**

```
dev ws ls
```

## dev ws new

Make a workspace for this project and print its path

**Usage**

```
dev ws new <name>
```

**Arguments**

- `<name>` (required)

## dev ws prune

Forget finished workspaces, abandon empty heads and purge trash over one day old

**Usage**

```
dev ws prune [flags]
```

**Flags**

- `--dry-run`: Print the plan and remove nothing
- `--idle`: Also remove a workspace that holds no change and is in trunk

## dev ws rm

Remove a workspace of this project and keep its folder in the trash for one day

**Usage**

```
dev ws rm [flags] <name>
```

**Flags**

- `--forgotten`: Trash a folder jj no longer lists

**Arguments**

- `<name>` (required)
