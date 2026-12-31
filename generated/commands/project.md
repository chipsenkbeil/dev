# dev project

Set up a project and pin dev in it

## dev project embed

Give a repo a launcher that fetches a pinned dev release

**Usage**

```
dev project embed [flags] <dir>
```

**Flags**

- `--tag <string>`: The release to pin, such as v0.1.0

**Arguments**

- `<dir>`: The project folder to write into (required)

Writes `DIR/vendor/dev/bin/dev`, a POSIX sh launcher, and
`DIR/vendor/dev/VERSION`, which holds the pinned release tag. The tag is
the release of the running dev, or `--tag`. A dev with no release tag, such
as a build from source, needs `--tag`. A second run rewrites both files.

- The launcher downloads the binary for its machine and `SHA256SUMS`,
checks the digest, keeps the binary in the user's cache folder under the
tag, and runs it with its arguments. A cached binary is not downloaded
again.
- It exits 1 before it runs anything when a download fails or the checksum
does not match, and it refuses a cache folder that another user owns or
can write to.
- `DEV_RELEASE_URL` replaces the folder that holds the assets, and
`XDG_CACHE_HOME` the cache folder. It needs `curl`. It reads no
`GITHUB_REPOSITORY`, which ci sets to the project's own repository.
- It exits 1 when `DIR` is not a directory.
- Windows is not supported.

Pin the running release in this folder, or a named one in another:

```
dev project embed .
dev project embed --tag v0.1.0 ../app
```

## dev project init

Set up a project's version control and remotes

**Usage**

```
dev project init [flags]
```

**Flags**

- `--name <string>`: The project's name
- `--dry-run`: Print each file's line and write nothing
- `--force`: Overwrite the files init owns, never a shared file or the version control

## dev project tools

Install and check the tools in .dev/tools.tsv

### dev project tools check

Report which of the manifest's tools are missing from PATH

**Usage**

```
dev project tools check [flags]
```

**Flags**

- `--group <string>`: Keep only this group

### dev project tools install

Install the manifest's tools, by install scope

**Usage**

```
dev project tools install [flags] [tool...]
```

**Flags**

- `--dry-run`: Print the commands without running them
- `--force`: Reinstall what is already present
- `--group <string>`: Keep only this group
- `--system`: Install the system packages, as root
- `--user`: Install into the user's home

**Arguments**

- `[tool...]`: Tools to install (list)
