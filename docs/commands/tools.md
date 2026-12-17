# dev tools

Install and check the tools in .dev/tools.tsv

## dev tools check

Report which of the manifest's tools are missing from PATH

**Usage**

```
dev tools check [flags]
```

**Flags**

- `--group <string>`: Keep only this group

## dev tools install

Install the manifest's tools, by install scope

**Usage**

```
dev tools install [flags] [tool...]
```

**Flags**

- `--dry-run`: Print the commands without running them
- `--force`: Reinstall what is already present
- `--group <string>`: Keep only this group
- `--system`: Install the system packages, as root
- `--user`: Install into the user's home

**Arguments**

- `[tool...]`: Tools to install (list)
