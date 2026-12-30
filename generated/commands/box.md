# dev box

Create, show, stop, resume, extend, retag and delete dev boxes

## dev box connect

Same as dev connect

**Usage**

```
dev box connect [flags] [box]
```

**Flags**

- `--ssh`: Go through ci ssh instead of et

**Arguments**

- `[box]`

## dev box extend

Replace a running box's lifetime, counted from now

**Usage**

```
dev box extend [flags] [box]
```

**Flags**

- `--ttl <string>`: Hours to live, or a duration on a new ci
- `--keep`: Keep the box with no expiry

**Arguments**

- `[box]`

## dev box ls

Show the room on each machine and the boxes

**Usage**

```
dev box ls [flags]
```

**Flags**

- `--all`: Include every box
- `--json`: Print the ci document

## dev box new

Create a box for 4 hours by default and wait until it runs

**Usage**

```
dev box new [flags] [projects...]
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

## dev box resume

Start a stopped box again

**Usage**

```
dev box resume [flags] [box]
```

**Flags**

- `--ttl <string>`: Hours to live, or a duration on a new ci
- `--keep`: Keep the box with no expiry

**Arguments**

- `[box]`

## dev box retag

Move a box to another target its machine offers

**Usage**

```
dev box retag [flags] [box]
```

**Flags**

- `--target <string>`: The target to move to

**Arguments**

- `[box]`

## dev box rm

Archive a box's projects and delete it

**Usage**

```
dev box rm [flags] [box]
```

**Flags**

- `-y, --yes`: Do not ask first
- `--no-archive`: Delete without archiving projects

**Arguments**

- `[box]`

## dev box show

Show one box as key: value lines

**Usage**

```
dev box show [flags] [box]
```

**Flags**

- `--json`: Print the ci document

**Arguments**

- `[box]`

## dev box stop

Stop a box, which ci deletes later unless it is resumed

**Usage**

```
dev box stop [box]
```

**Arguments**

- `[box]`

## dev box targets

Show the targets a box can run, grouped by machine

**Usage**

```
dev box targets [flags]
```

**Flags**

- `--json`: Print the ci document

## dev box tools

Work with a running box's tools

### dev box tools install

Reinstall a running box's tools

**Usage**

```
dev box tools install [box] [rest...]
```

**Arguments**

- `[box]`
- `[rest...]` (list)
