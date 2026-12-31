# dev machine

Create, show, stop, resume, extend, retag and delete dev boxes

## dev machine connect

Attach to a box or machine, creating a box if needed

**Usage**

```
dev machine connect [flags] [box]
```

**Flags**

- `--ssh`: Go through ci ssh instead of et

**Arguments**

- `[box]`

## dev machine extend

Replace a running box's lifetime, counted from now

**Usage**

```
dev machine extend [flags] [box]
```

**Flags**

- `--ttl <string>`: Hours to live, or a duration on a new ci
- `--keep`: Keep the box with no expiry

**Arguments**

- `[box]`

## dev machine ls

Show the room on each machine and the boxes

**Usage**

```
dev machine ls [flags]
```

**Flags**

- `--all`: Include every box
- `--json`: Print the ci document

## dev machine new

Create a box for 4 hours by default and wait until it runs

**Usage**

```
dev machine new [flags] [projects...]
```

**Flags**

- `--target <string>`: The target to run
- `--shape <string>`: The shape of the box
- `--arch <string>`: The architecture
- `--by <string>`: A label for who made it
- `--ttl <string>`: Hours to live, or a duration on a new ci
- `--keep`: Keep the box with no expiry
- `--wait <string>`: Wait this long for room, such as 30m
- `--priority`: Queue the box ahead of normal jobs (needs ci deploy 15 or later)

**Arguments**

- `[projects...]` (list)

## dev machine resume

Start a stopped box again

**Usage**

```
dev machine resume [flags] [box]
```

**Flags**

- `--ttl <string>`: Hours to live, or a duration on a new ci
- `--keep`: Keep the box with no expiry

**Arguments**

- `[box]`

## dev machine retag

Move a box to another target its machine offers

**Usage**

```
dev machine retag [flags] [box]
```

**Flags**

- `--target <string>`: The target to move to

**Arguments**

- `[box]`

## dev machine rm

Archive a box's projects and delete it

**Usage**

```
dev machine rm [flags] [box]
```

**Flags**

- `-y, --yes`: Do not ask first
- `--no-archive`: Delete without archiving projects

**Arguments**

- `[box]`

## dev machine show

Show one box as key: value lines

**Usage**

```
dev machine show [flags] [box]
```

**Flags**

- `--json`: Print the ci document

**Arguments**

- `[box]`

## dev machine stop

Stop a box, which ci deletes later unless it is resumed

**Usage**

```
dev machine stop [box]
```

**Arguments**

- `[box]`

## dev machine targets

Show the targets a box can run, grouped by machine

**Usage**

```
dev machine targets [flags]
```

**Flags**

- `--json`: Print the ci document

## dev machine tools

Work with a running box's tools

### dev machine tools install

Reinstall a running box's tools

**Usage**

```
dev machine tools install [box] [rest...]
```

**Arguments**

- `[box]`
- `[rest...]` (list)
