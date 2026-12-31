# manifest: The tools manifest, install scopes and the package driver

## Overview

`dev project tools check` and `dev project tools install` read `.dev/tools.tsv`
at the project root. The header of that file documents its columns and cell
syntax. A project without it gets "no .dev/tools.tsv" and exit 0.

```
dev project tools check
dev project tools install --dry-run
dev project tools install --system
dev project tools install --user ripgrep
dev project tools install --group base --dry-run
dev project tools check --group rust
```

`check` reports which tools are on PATH and exits 1 when one is missing.
`install` takes tool names (an unknown one exits 2), `--dry-run`, `--force`
(which needs a name), `--group NAME` and one scope.

A package-manager row (pacman, brew, apt and dnf, not AUR builds, cargo,
luarocks, release or script rows) whose install command fails is run again, up
to twice. Each retry prints `Retrying NAME (attempt N of 3).` and then waits 5
seconds, then 15. `DEV_TOOLS_RETRY_PAUSE` sets the wait in seconds. A row that
fails all three tries reports as it did before.

The driver and the release installers take the kernel and the machine from the
host. `DEV_HOST_KERNEL` (`Linux`, `Darwin` or `Windows`) and `DEV_HOST_ARCH`
(`x86_64` or `aarch64`) replace them, so a suite can run as another host.

## Rows

Every row must have as many cells as the header, and the header may not name
a column twice. A quoted cell counts once, and a `-` cell fills a column that
has nothing. `check` and `install` stop with exit 1 on a row that breaks the
rule, and print the manifest path, the line number and both counts, or the
repeated column. The pins file `.dev/releases.tsv` follows the same rule.

## Groups

The last column of the manifest, `groups`, holds a comma-separated list of
group names, or `-` for none. `--group NAME` on `install` and on `check` keeps
only the rows whose list holds NAME. It combines with every scope, `--dry-run`,
`--force` and tool names.

A project names its own groups, such as `base` for its lint and VCS tools and
`rust` for its Rust toolchain. An unknown group, or a tool named outside the
group, exits 2 and names it. A manifest with no `groups` column has no groups,
so `--group` on it is an unknown group.

## Scopes

- none: installs every row, as on a laptop or in an image build. It runs as a
  user, and root is a usage error.
- `--system`: installs the official package manager rows (bare packages,
  `cask:` and `tap:`). It runs as root on Linux and is refused otherwise.
- `--user`: installs `script:`, `cargo:`, `release:` and `flatpak:` rows, which
  write into the running user's home. It runs as a non-root user and is
  refused at uid 0.

`--system` and `--user` together are a usage error.

A `tap:` row runs `brew tap REPO`, then `brew trust --formula REPO/PACKAGE`,
then the install. Homebrew 6 refuses a formula from an untrusted tap, and dev
trusts only the formula it installs, never the whole tap. Every brew install
and reinstall runs with `HOMEBREW_NO_ASK=1`, so brew never stops to ask.

`--system` skips `aur:`, `copr:` and `luarocks:` rows and names them in one
line. They run code from a repo outside the distribution, so a box image bakes
them in and an agent never gets root through an AUR build.

## PATH

For `install` and `check`, the driver appends `CARGO_HOME/bin` (else
`~/.cargo/bin`) and `DEV_TOOLS_BIN` (else `~/.local/bin`) to its own PATH. A
row that runs after rustup or cargo-binstall then finds what an earlier row
installed. A tool already on PATH still wins, and root appends nothing.

## Intel macOS

On Darwin with the machine x86_64, `detect_manager` answers the manager
`darwin-x86_64`, so the driver reads the column of that name and never calls
brew. Apple Silicon keeps `brew`. Intel macOS uses neither Homebrew nor
MacPorts.

In that column:

- `-` drops the tool, and `install` and `check` skip it.
- `release:`, `script:` and `cargo:` route to their drivers.
- `system:NAME` names a tool installed outside dev project tools, such as the
  OS or the prelude (`dev.pkg.system`, user scope). `install` prints
  `installed outside dev project tools` and `check` probes PATH.
- A bare package or any other channel is a manifest error naming the row.
  `check` prints `[ ] <name>` with the reason, and `install` prints
  `! <name>: a darwin-x86_64 cell takes release:, script:, cargo: or system:`
  and fails.

Every tool therefore comes from a `release:` pin, a `script:` row, `cargo:` or
something outside dev project tools.

### Tools with no macOS binary

A tool that ships no x86_64 macOS binary release, and that Homebrew is not
there to build, takes a `script:` cell in the `darwin-x86_64` column, such as
`script:scripts/install-NAME.lua,bin:-`. The script sits in the project's own
`scripts/` folder, and dev ships none.

A tool whose release is arm64 only, or that the project does not need on Intel
macOS, takes `-` in that column.

Such a script is a few lines over `dev.pkg.source`. It takes `--check`,
`[--dry-run]` and `PKG_FORCE`, and reads the pin named after the tool from
`PKG_RELEASES` (the pins file `dev project tools` gives every script, else
`.dev/releases.tsv`).

It fetches and verifies the pin through `dev.pkg.release.fetch`, the code the
`release:` channel runs: download, sha256 check and only then extraction. It
then builds in the source directory against the prefix `DEV_TOOLS_PREFIX`, else
`~/.local`. The build uses the Xcode tools and the perl macOS ships. The
fixtures `tests/pkg/fixtures/install-bats.luau` (`bash ./install.sh <prefix>`)
and `tests/pkg/fixtures/install-stow.luau` (`./configure --prefix=<prefix>`,
`make` and `make install`) show two builds.

`--check` exits 0 when the binary is in `<prefix>/bin` or on PATH. The cells
carry `bin:-`, and the row is checked by running the script, so
`~/.local/bin` need not be on PATH. An install does nothing when the binary is
there unless forced.

A dry run prints the download, checksum and unpack lines and then each build
command with its `cd`. A script that installs a tool only when none is on
PATH keeps an existing one as it is.
`tests/lua/pkg_source_test.luau` runs both fixtures against a stub tarball on a
local server and a stub `make` in a temporary prefix.

### Rust tools

A tool with no x86_64 macOS asset can take a `cargo:NAME` cell. The cargo
driver runs cargo-binstall, which takes quickinstall's prebuilt build or
compiles the crate. That install has no sha256 pin.

A script that installs a toolchain, such as rustup, reads its installer's pin
through `dev.pkg.release.fetch`, which checks the sha256 before the file is
made executable or run. It skips when the tool is in `CARGO_HOME/bin` (else
`~/.cargo/bin`) or on PATH, and `--check` is that test. The row is checked by
running the script, so `~/.cargo/bin` need not be on PATH.

A build tool that the system provides takes `system:cc`, and a tool only cross
builds use takes `-`.

## Ubuntu

On Linux with `apt-get` on PATH and neither pacman nor dnf, the driver reads
the `apt` column. A bare package runs `apt-get install -y -- NAME` through
`env DEBIAN_FRONTEND=noninteractive`, behind `sudo` for a user. The first
install of a run is preceded by one `apt-get update`.

`release:` and `script:` cells route as in the other columns, and a `-` drops
the tool. `dpkg-query` decides what counts as installed, so a package that is
removed with its configuration left behind is installed again.

A project fills the column for the groups it installs on Ubuntu and marks every
other row `-`. A pin's url fixes its architecture, so a project that pins
x86_64 builds targets x86_64 Ubuntu. Where Ubuntu names a command differently,
the cell carries `bin:NAME`. Ubuntu's `fd-find` package installs `fdfind`, for
example, so its cell carries `bin:fdfind` and no `fd` is put on PATH.

A tool that Ubuntu lacks or ships wrongly takes a `*-linux` pin in
`.dev/releases.tsv`. The `yq` in apt is the Python wrapper, not mikefarah's,
so a project that needs the latter pins it.

### A fresh machine

A fresh Ubuntu machine needs a prelude that installs what the driver itself
uses, then `dev project tools install --group base` (or the project's own
group). The pins need `curl` and `sha256sum`. A project that keeps its prelude
as a script, such as `scripts/prelude/ubuntu.sh`, runs it first.

### Without sudo

A user without `sudo` splits the work by scope. Root installs the apt packages,
and the user runs `dev project tools install --user` for the pins.

Keep the root step's package list in a script that root owns, to run no code
from the user's clone as root.

## Pins

A `release:NAME` cell installs a pinned upstream release. `dev.pkg.release`
reads the row `NAME` of `<project root>/.dev/releases.tsv`, beside the
manifest. The columns are name, version, sha256, url with `${version}`, and the
binary's path in the archive (`-` for a bare binary).

As root, `dev project tools` copies the manifest and this file into one new
folder that only root can enter, and the driver reads the pins from that folder.

The file is checked when it is read:

- The url is https, or `file://` followed by an absolute path.
- The sha256 is 64 hex digits.
- The path is present exactly when the url is an archive, and holds no `..`.

### Install steps

`release` downloads the url into a `dev.fs.mktemp` directory with
`curl -fsSL --connect-timeout 15 --max-time 600`. It checks the sha256 with
`shasum -a 256` or else `sha256sum`. The url's suffix picks the unpacking, and
`dev.archive` does it: `.tar.gz`, `.tgz`, `.tar.xz` and `.zip` all unpack
natively, with no `xz` tool needed. An entry that is absolute, holds `..` or
links out of the folder fails the install.

A `file://` url, such as `file:///srv/mirror/tool-1.2.3.tar.gz`, is copied from
the local path instead of fetched, then checked, unpacked and installed like an
https download. A project can serve a pin from an offline mirror this way, and a
test can serve one from a temp directory. A `script:` source takes the same
`file://` url as an `https://` one: it is copied to a temp file and run.

A mismatch deletes the download and fails with
`The sha256 of <url> does not match the pin. Expected <sum>, got <sum>.`
A binary that is not a regular file inside the unpacked directory (a symlink
out of it included) is refused. A failure therefore leaves nothing in the bin
directory.

The binary is installed with `install -m 755` to a staging name and `mv`d into
`~/.local/bin` (`DEV_TOOLS_BIN` overrides). It is named by the row's binary
column, else the pin's name.

After each install the driver writes a receipt to
`$XDG_STATE_HOME/dev/tools/NAME` (default `~/.local/state/dev/tools/NAME`)
holding the pin's name, version and sha256. A tool in the bin directory is
skipped when its receipt names the pin's version and sha256, and replaced
without `--force` when the receipt is missing or names another. A tool installed
before receipts existed has none, so the first install after the upgrade
reinstalls it once.

A tool on PATH outside the bin directory is skipped unless `--force` (dev
did not put it there), and the skip line names its path. A PATH hit that
resolves to the bin directory's own file counts as the bin directory's tool.

`check` prints `[!] NAME (installed X, pinned Y)` for a tool in the bin
directory whose receipt differs from the pin, or `(no receipt, pinned Y)`, and
exits 1. Otherwise it reports through `lib.report` and counts the bin directory
when it is not on PATH.

`--dry-run` prints the curl, checksum, unpack and install lines, with
`<download>` and `<extract>` for the temporary paths.

`release` is user scope, like `script` and `cargo`. The driver appends the bin
directory and `~/.cargo/bin` to its own PATH as described under PATH.

### Adding a pin

1. Find the x86_64 macOS asset on the project's releases page and put its url
   in a new row with `${version}` in place of the version. A tag with a `v`
   keeps the `v` in the version column.
2. Compute the checksum of the file at that url (a bare binary or an archive).
3. Put the checksum in the `sha256` column. For an archive, give the binary's
   path inside it in the `path` column (`-` for a bare binary).
4. Set the tool's `darwin-x86_64` cell in `.dev/tools.tsv` to `release:NAME`.
5. Check the result.

```
curl -fsSL URL | shasum -a 256
dev project tools install --dry-run NAME
dev project tools install --force NAME
dev project tools check --group base
```

To bump a pin, change the `version` and `sha256` columns of its row and run
the last three commands (with `--group rust` on `check` for a rust-group pin).

## A fresh Intel guest

The guest has the Xcode command line tools, no `brew` and an archive of the
project unpacked into its current directory. `dev` finds the project from the
directory holding `.dev` when there is no `.jj` or `.git`, so run these from
the archive root. None of them needs `sudo`. This example runs the project's
own prelude and its `base` and `rust` groups:

```
bash scripts/prelude/mac.sh
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
dev project tools install --group base
dev project tools install --group rust
dev project tools check
```

A prelude such as `scripts/prelude/mac.sh` builds into `~/.local` the tools the
first group needs before `dev project tools` runs, and needs `curl`, `tar`,
`make` and a compiler (all from the Xcode tools).

The pins need `curl` and `shasum`. A source build needs Xcode's
`perl` and `make`.

### The archive

The archive must hold these paths and keep the execute bit on `dev`. The
manifest, prelude and scripts are the project's:

- `dev`, the binary
- `.dev/tools.tsv`
- `.dev/releases.tsv`
- the project's prelude, such as `scripts/prelude/mac.sh`
- every local `script:` source in the manifest, cut at the first comma

List the script paths with this command, run in the project root, after a
manifest change.

```
rg -o --no-filename 'script:scripts/[^ ",]+' .dev/tools.tsv | sort -u
```

## The driver

`dev project tools install` and `dev project tools check` are built-in commands
for any project. They run the hidden built-in `dev __pkg` from the project root
and pass the project's `.dev/tools.tsv` as `--manifest`.
The driver refuses `check` and `install` without `--manifest` and exits 2.
Nothing writes into `dev`'s own directory.

The manifest parser is the native `dev.manifest` module (`parse`, `column`
and `select`). The driver reads the manifest, picks the tools, prints the status
lines and runs the install and status commands in Luau. There is one module per
manager under `luau/dev/pkg/`: `brew`, `pacman`, `dnf`, `apt`, `cargo`,
`luarocks`, `script` and `release`.

Every package, repo and channel word reaches a command as one argument, never
through a shell. A package name or repo in a cell must be a plain word (no
leading `-`, no spaces), else the row fails. The pacman and dnf commands put
`--` before it.

### script rows

A `script:` source ending in `.lua` or `.luau` runs as `dev -l <path> <args>`,
with dev's modules available as `@dev/NAME`. Any other source runs as
`bash <path> <args>`. The dry-run line prints whichever was chosen.

The arguments split on blanks and are never glob-expanded, and no shell sees
them. A row for a pinned tool built from source names
`scripts/install-*.lua`. `luau/dev/pkg/script.luau` gives each the pins file as
`PKG_RELEASES`.

### Logs

With `--log-file`, a failed row prints the last 20 lines of the failing
command's output, indented, under its failure line (`dev.pkg.lib` `run` and
`flush_failure`).

### Overrides

`.dev/commands/project.sh` cannot override the `project` command. A script such
as `.dev/commands/project/tools/install.sh` replaces that subcommand for a user,
as it does any built-in subcommand. As root, dev skips the registry and the
driver never runs a project script, so the root step of a box build never
executes project-controlled code. `dev --remote` refuses every `project tools`
subcommand.

## As root

As root, `dev` works only on Linux and runs only `project tools install` and
`project tools check`. It finds the project by checking which directories exist
and never runs jj or git.

### Reading the manifest

`dev` reads `.dev/tools.tsv` only when these hold:

- The manifest, `.dev`, the project directory and every directory above it are
  owned by root.
- None of them is a symlink.
- None of them is writable by group or others. A sticky directory such as
  `/tmp` may be above them.

A caller therefore copies the manifest into such a directory first.

`dev` then opens the file once with `O_NOFOLLOW` (and `O_NONBLOCK`, so a FIFO
never blocks) and checks that same descriptor with `fstat`. The file must be a
regular file owned by root, with no group or other write bit, at most 256 KiB.
No line may be over 4096 bytes.

It reads the file from that descriptor, copies it to a root-owned temp file and
gives that copy to the driver.

### Running the driver

The driver runs under a scrubbed environment. An environment variable that
names a driver location, such as `DOTFILES`, is ignored. The driver is the
built-in `dev __pkg` of the running binary (`dev.runtime.exe`, never found
through `PATH`).

The driver runs through a constant `sh -c` wrapper. The wrapper takes the copy
and the driver command as arguments and removes the temp copy on exit, `INT`
and `TERM`.

With `-v` or more the driver gets `VERBOSE=<level>`. It never takes anything
from the caller's environment, and no `BASH_ENV` or `PS4` reaches it.

### Usage errors

A bad flag or argument exits 2. As a user it prints the error line and the
curated help on stderr, like any built-in.

As root, which reads no help machinery, it prints the error line and one
`usage: dev project tools check [--group NAME]`-style line with the
subcommand's accepted form. `-h` and `--help` are not help as root. They are an
unknown flag, a usage error with that hint (exit 2).
