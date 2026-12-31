# boxes: Dev boxes through ci machine, and dev connect

`dev machine` is a client for `ci machine ... --json`, or `ci box ... --json`
for a client below protocol 150. It needs only `ci` on PATH and never talks to
Incus, ssh-keys or Tailscale itself.

```
dev machine ls
dev machine ls --json
dev machine targets
dev machine new --shape large --ttl 8 myproject
dev machine stop myproject-k3x
dev machine resume myproject-k3x --keep
dev machine extend myproject-k3x --ttl 2
dev machine tools install myproject-k3x myproject
dev machine rm myproject-k3x -y
dev machine rm myproject-k3x -y --no-archive
```

## Which ci forms dev uses

ci deploy 86 (protocol 134) renamed commands and flags with no alias, and
every client installed before it speaks protocol 132. dev reads the client's
protocol once per process from `ci --json --version` and picks one form for
every call by it, never by trying one form and falling back. Protocol 134 or
above gets the new forms, except that protocol 145 lists jobs with
`ci run --list` again. There `ci run ls` runs a pipeline named `ls`:

| dev calls | protocol 132 | protocol 134 to 144 | protocol 145 or above |
|---|---|---|---|
| list jobs | `ci run --list` | `ci run ls` | `ci run --list` |
| make a box | `ci box create` | `ci box new` | `ci box new` |
| remove a box | `ci box delete` | `ci box rm` | `ci box rm` |
| a project's runs | `ci ps --repo` | `ci ps --project` | `ci ps --project` |

`dev machine targets` and `dev machine new` read what a box can run in two
forms. No client below protocol 134 is left, so dev has no form for one. From
protocol 143, `ci box targets` prints the shapes document alone:

| dev calls | protocol 134 to 142 | protocol 143 or above |
|---|---|---|
| the targets | `ci box targets --json`, first line | `ci target ls --json` |
| the shapes | `ci box targets --json`, second line | `ci box targets --json` |

From protocol 150, ci calls the group `machine` and refuses `ci box` with no
alias. dev picks these words by the same protocol read, and a client below 150
keeps every form above:

| dev calls | below protocol 150 | protocol 150 or above |
|---|---|---|
| the group | `ci box` | `ci machine` |
| the shapes | `ci box targets` | `ci machine sizes` |
| the shape flag of `new` | `--shape S` | `--size S` |
| move a box | `ci box retag NAME --target T` | `ci machine move NAME T` |
| extend for hours | `ci box extend NAME --ttl D` | `ci machine extend NAME D` |
| keep a box | `ci box extend NAME --keep` | `ci machine extend NAME keep` |
| complete names | `ci __complete boxes` | `ci __complete machines` |

`D` is the duration dev hands ci, such as `8h`. `new` and `resume` keep
`--ttl` and `--keep` at every protocol. The `dev machine` flags and the line
each command prints do not change with the protocol. The key of the ci
config that holds the ssh options is `[machine] ssh_options` from protocol 150
and `[box] ssh_options` below it. dev never reads it.

A read that fails, or whose answer holds no protocol, ends the run with an
error naming the command and its output. Card 4651446f removes the old forms
after ci LIVE 86. `dev machine new` and `dev machine rm` replace the old
`create` and `delete` subcommands with no alias, whatever the client.

## Listing and targets

### dev machine ls

`dev machine ls` opens with the room. A hub `Boxes` line comes first, such as
`2 of 3 running · 1 more can start` (from the cap). Then each machine ci
reports gets its name, a `Boxes` line with the running count and a `Memory`
line.

The `Memory` line reads `24 of 32 GiB used · 8 GiB free`. It is the memory
promised to running boxes against that plus the room left for a new box.

A machine ci could not reach shows `unreachable` instead. On a terminal the
lines carry green bars, and piped output has the words only.

Below the room is one row per box, or `no boxes` when there are none. The
columns are name, target (`<target> @ <machine>`), state, activity, who,
shape, projects and time left. `--json` on `ls` and `show` prints ci's
document unchanged.

- activity: `attached` when a tmux session is attached, else `idle` and the
  shortest idle time. It is `-` for no sessions or a box that is not running,
  and `?` when ci could not read them.
- who: `you` for a box you made, `agent` for one an agent made, the name for
  another human's, and ci's own label (such as `adopted`) otherwise.
- time left: `3h12m left` or `kept` for a running box, and `deleted in 6d` for
  a stopped one. A running box past its expiry shows `expired`, a stopped one
  past its deletion time shows `deleted soon`, and other states show `-`.

### dev machine targets

`dev machine targets` shows what a box can run, grouped by machine. Each machine
heads its block with its room (`8 GiB free · 2 more boxes`, or `unreachable`).

Below the room is one row per target. The columns are OS, image, the smallest
shape it takes (the smallest shape overall when ci names none) and NOW, which
is `✓ fits` or ci's reason in dim. `--json` prints ci's document unchanged.

## Creating

`dev machine new` calls `ci machine new` (`ci box new` below protocol 150) and
blocks until the box runs. Projects are positional:

```
dev machine new [--target T] [--shape S] [--arch ARCH] [--by LABEL]
[--ttl HOURS | --keep] [--wait DURATION] [PROJECT...]
```

Inside a project with no project named, dev passes the project root's
directory name. `--arch` takes `x86_64` or `aarch64` and goes to
`ci machine new` as it is. Without it ci gets no `--arch` flag and picks
`x86_64`.

The lifetime is 4 hours unless you pass `--ttl HOURS` or `--keep`. `--ttl`
takes a whole number of hours. A client at protocol 134 or above refuses a
bare number, so dev hands it a duration such as `8h`, and it also takes a
duration with its own unit, such as `90m`, which dev passes as given and ci
rounds up to whole hours. An older client takes the hours bare, so dev turns
a duration such as `90m` into its hours, rounded up. `--wait` follows the same
rule as `--job-timeout`: a bare number goes as seconds. `--ttl` with `--keep`
exits 2.

`--priority` goes to `ci machine new` as it is and queues the box ahead of
normal jobs. Use it for a kept box that a release waits on. It needs ci at
deploy 15 or later, and an older ci prints its own refusal.

`--wait DURATION`, such as `30m`, goes to `ci machine new` as it is, so ci
queues the new box behind a full box cap or a busy host for that long. Without
it ci gets no `--wait` flag, and dev retries nothing itself.

`--by` defaults to `$DEV_AGENT`, else `human:$USER` (or `human:$LOGNAME`) when
stdin is a terminal, and dev always passes it. With none of those, dev exits
with a message naming `DEV_AGENT` and calls no ci. Claude Code's `!`
prefix runs with no terminal, and there you pass `--by human:$USER`.

The last line is:

```
Created <name> · <target> @ <machine> · <shape> · <time left>
· dev connect <name>
```

### The pickers

On a terminal, `new` asks two questions, target first. A target's minimum
rules shapes out.

- The target picker lists each target with its OS, image and smallest shape. A
  target that cannot take a box now but could once room frees can be picked
  and says `waits for room` with ci's reason. One whose smallest shape can
  never fit, or whose machine ci could not ask, is greyed with ci's reason.
- The shape picker lists the shapes for that target with CPU and memory. A
  shape is greyed when it is below the target's minimum or can never fit. A
  shape that fits only after a wait can be picked and says `waits for room`.
- A warning (such as the last running slot) shows beside a row that can be
  picked. The cursor starts on ci's default shape.

When no target, or no shape, can be picked, dev names the running boxes to
stop and exits 1. Cancelling a picker exits 1 and creates nothing.

`--target T` skips both pickers and takes ci's default shape. `--shape S`
skips only the second. With no terminal there are no pickers and ci applies its
defaults, and ci alone refuses a shape below the target's minimum.

### Agents

An agent creates a box with `--ttl HOURS`, and with `--keep` only when the
owner asks for a kept box. It deletes the box when its work ends.

On a box an agent writes scratch files only under `~/scratch/<session>/` and
removes that folder when the work ends. Projects live under `/srv/projects`.

## The other subcommands

### Leaving the box out

Leave the box out of `show`, `stop`, `resume`, `extend`, `tools install` or
`rm` and a terminal gets the same box picker `dev connect` uses. It lists
only the boxes the command can act on: running ones for `stop`, `extend` and
`tools install`, stopped ones for `resume`.

Without a terminal a missing name exits 2 and says to pass a name, with an
example command such as `dev machine rm ci-example -y`.

### show

`dev machine show` prints the box as `key: value` lines. It prints
`tmux_sessions` as items such as `main (attached)` or `build (idle 5m)`, `none`
when there is no tmux server and `unknown` when ci could not read them. A box
that is not running has no such line.

dev sends the projects after `--`, and skips a default project whose name
starts with `-`, with a warning. A null `tailnet_name` prints as `-`.

### retag

`dev machine retag BOX --target T` moves a box to another target its machine
offers. It runs `ci machine move BOX T --json`, or below protocol 150
`ci box retag BOX --target T --json`, and prints `retagged BOX to T`, after ci
changes the target in the store and in the instance's config.

A box with no `--target`, or with no name, is a usage error before ci runs.
When ci cannot retag the box, its reason prints on standard error, as for the
other box commands, and dev exits with ci's code.

### tools install

`dev machine tools install BOX [PROJECT...]` reinstalls a running box's tools,
for every project or the projects named after the box. It prints one line per
project. A box that is not running exits 6.

### extend

`dev machine extend` needs `--ttl HOURS` or `--keep`. It prints the same summary
line as `resume`, led by `extended`. From protocol 150 it runs
`ci machine extend BOX 8h --json` for `--ttl 8` and
`ci machine extend BOX keep --json` for `--keep`. Below it, it passes `--ttl 8h`
or `--keep` as flags.

### rm

`dev machine rm` calls `ci machine rm`. It asks on `/dev/tty` unless you pass
`-y`, and exits 2 with no terminal. Answering no prints `not deleted` and exits
1.

The prompt wraps its consequence to the terminal width on lines above the
`[y/N]` question. It says `You're attached to it.` when a tmux session of the
box is attached.

The command ends with `Deleted <name> · archive <path>` or
`Deleted <name> · no archive`.

`dev machine rm --no-archive` deletes the box without archiving its projects,
so anything not pushed is lost, and its question says so.

### Names and limits

A box name is 1 to 40 of `a-z`, `0-9` and `-`, else exit 2.

## Plain ssh

`ci ssh config` writes a Host block for every box and every connectable host
into `~/.local/state/ci/ssh_config` (`$XDG_STATE_HOME/ci/ssh_config`), with the
host key file and strict checking. From client protocol 150 there is no such
command: `ci ssh` takes a name, and ci rewrites the file after `ci machine` and
`ci host ls`.

For plain `ssh <box>` to work, `~/.ssh/config` needs an `Include` of that file
as its first line, before any `Host *`:

```
Include ~/.local/state/ci/ssh_config
```

The connection options (ControlMaster and the keepalives) live in
`[machine] ssh_options` of the ci config, `~/.config/ci/config.toml`. A ci
client below protocol 150 names that table `[box]`.

## Connecting

```
dev connect
dev connect myproject-k3x --ssh
```

`dev connect` and `dev machine connect` are the same command. With no name it
lists the boxes, the current project's first, and you pick one.

Inside a project the last item, `new box for <project>`, asks for the target
and the shape as `dev machine new` does, then creates a box and attaches. A
stopped box is resumed first.

Any other state than running or stopped exits 6, as does a box with no
`tailnet_name` or no project path yet.

dev then runs `ci machine show <box>`, which writes the box's host keys to ci's
known_hosts. It replaces itself with this command, told to trust only that
file, so a box's host key is never accepted on first use:

```
et -c "tmux new -A -s <session> -c <dir>" <ssh_user>@<tailnet_name>
```

The session is the first project's name or the box name, with `.` and `:`
turned into `_`. The directory is the first project's `path`, or
`/srv/projects` with no project, so a session never starts in `$HOME`. A path
outside `/srv/projects[/<name>]` exits 1.

`--ssh`, or an `et` missing from PATH (with one warning), runs
`ci ssh <box> -- tmux ...` with the same tmux command. It checks the same host
keys.

### Machines that are not boxes

The host setup can mark a machine or an instance as connectable: an Incus
instance, a tart VM, the Mac host or example-box. `dev connect` reaches them
too, and it never talks to Incus or accepts a host key on first use.

After listing boxes it reads the hosts from `ci host ls --json`, which also
refreshes ci's ssh config. A client below protocol 150 runs `ci ssh config`
first, then reads `ci ssh ls --json` and keeps its host rows. The picker shows
the connectables after the boxes, one row each with the name, state, kind,
machine and login user.

```
dev connect host-a
```

`dev connect NAME` takes a box or a connectable. A box name goes the way above,
without asking for the hosts. Any other name that ci lists as a connectable
runs `ssh ci-NAME`, which relays through the hub and checks the host key ci
pinned.

A client below protocol 150 whose ci has no `ssh config` command makes dev list
boxes only, with one note. Any other ci failure prints ci's message as one line
and the picker still offers the boxes, while a name that is no box exits with
ci's code.

## Errors

When ci exits non-zero with an `{"ok":false}` document, dev prints
`dev machine <sub>: <message>` to stderr and exits with ci's code (2 to 11, 10
and 11 included). Other output passes through, such as clap usage text, with
ci's exit code. Progress lines ci writes to stderr reach the terminal.

`dev --remote` refuses `machine` and `connect`.

## Reference: the subcommands in detail

`dev machine` is a built-in command with subcommands for any project. It reads
ci's JSON with `dev.json` and needs `ci` on PATH, else it dies saying so.
Every box is named by ci, and dev takes the host only from the box's
`tailnet_name`.

- `ls [--all] [--json]`: prints the room, then one row per box.
  - The room starts with a hub line
    `Boxes  <bar> 2 of 3 running · 1 more can start`, from `cap.running` and
    `cap.running_max`. Then come the entries of `machines`, each with its name,
    a `Boxes` line with its `running` count and a `Memory` line
    `24 of 32 GiB used · 8 GiB free`. ci gives no per-machine cap yet
    (`max_boxes` is null).
  - On the `Memory` line, used is `memory_limits_gib` and the total is
    `host_total_gib`, or used plus the room when ci gives no total. The room
    is `new_box_room_gib` as `8 GiB free`, or `overcommitted by 15 GiB` when it
    is negative. A machine with
    `reachable: false` shows `unreachable` in dim instead.
  - Bars come from `dev.ui.bar`, so they appear on a terminal only. Piped
    output has the words alone with no color codes.
  - The table has NAME (a `●` or `○` mark and the name, bold), TARGET
    (`<target> @ <machine>`), STATE, ACTIVITY, WHO, SHAPE, PROJECTS and
    TIME LEFT.
  - ACTIVITY is `attached` when any `tmux_sessions` entry is attached, else
    `idle <shortest idle_seconds>`. It is `-` for `[]` and for a box that is
    not running, and `?` for null.
  - WHO is `you` for `human:<USER, else LOGNAME>`, `agent` for any `agent:`
    value, the name for another `human:`, else `created_by` as it is.
  - Time left is `3h12m left` or `kept` for a running box, `deleted in 6d` for
    a stopped one, and `-` for other states.
  - `no boxes` follows the room when there are none.
  - `--json` prints ci's document byte for byte and draws nothing.
- `targets [--json]`: reads the targets and the shapes, then prints one block
  per machine.
  - From protocol 143 it reads `ci target ls --json`, then `ci machine sizes
    --json` for the shapes and the room (`ci box targets --json` below
    protocol 150). From protocol 134 to 142 it reads
    `ci box targets --json` alone, whose first line holds the targets and
    whose second line holds the shapes. It never reads the text.
  - Each block holds the machine name and its room (`8 GiB free · 2 more
    boxes`, from `machines[].new_box_room_gib` and the hub cap, `unreachable`
    for a machine ci could not ask). A table follows with TARGET, OS (`Linux`,
    `Windows`, `macOS`), IMAGE, MIN SHAPE and NOW.
  - From 143, `target ls` has one row for each machine that offers each
    target, and dev builds the targets from them and the shapes. It keeps a
    target that has an entry in a shape and the machines that entry names.
  - From 143, OS is the word before the first `-` of the row's `agent`
    (`linux-x86_64 (nix, rev 0123456789ab)` is `Linux`) and IMAGE is the row's
    `image`, which is ci's verdict (`ok`), not the name of an image. MIN SHAPE
    is the least shape whose entry for the target has `below_min` false, else
    the shape with the least memory. NOW is `✓ fits` when a machine of that
    shape's entry has `fits: start` and no `drained`, `held` or `usable:
    false` on its row, else the reason of the entry, or the row's `drained`
    or `held` text, dim.
  - Before 143, MIN SHAPE is `min_shape`, else the shape with the least
    memory. NOW is `✓ fits` when `can_take_box_now`, else `reason` dim.
  - `--json` prints ci's targets document unchanged, which is the whole of
    `ci target ls --json` from 143 and the first line of `ci box targets
    --json` before it, without the shapes document.
- `new [--target T] [--shape S] [--arch ARCH] [--by LABEL] [--ttl HOURS or
  --keep] [--priority] [--wait DURATION] [PROJECT...]`: makes a box with
  `ci machine new` (`ci box new` below protocol 150, `ci box create` below
  protocol 134) and prints its line. From protocol 150 `--shape S` goes to ci
  as `--size S`.
  - On a terminal (standard input and output are both terminals) with no
    `--target`, it asks which target to run (`What should the <project> box
    run?`). Rows are `<target>  <OS> · <image>  from <min shape>  @ <machines>`
    with the machines' room in the note.
  - A target whose smallest shape fits only after a wait can be picked and
    shows `waits for room · <reason>` as its note. A target whose smallest
    shape can never fit, or whose machine ci could not ask, is greyed with
    ci's `reason`.
  - With no `--shape`, it then asks which shape, from the shapes document of
    `ci machine sizes --target T --json` (`Pick a shape for T on
    <machine>`). From 143 dev first finds T among the rows of `ci target ls`
    by target or alias, and passes the row's target name to ci. Rows are
    `<name>  <cpu> CPU  <memory_gib> GiB  <notes>`, and the cursor starts on
    `default: true`. A `warning` shows beside a pickable row.
  - A shape row is greyed with the reason for `below_min` (`below T's
    minimum`) or `fits: never`. A machine ci could not ask counts as never.
    A `fits: wait` row can be picked and says `waits for room`.
  - When no target, or no shape, can be picked, it names the running boxes on
    the machines to stop and exits 1. Cancelling a picker exits 1 and creates
    nothing.
  - `--target` skips both pickers and takes ci's default shape, and `--shape`
    alone skips only the second. With no terminal there are no pickers and ci
    applies its defaults (a shape below the minimum is refused by ci alone).
  - It then prints `Created <name> · <target> @ <machine> · <shape> ·
    <time left> · dev connect <name>`. The time left is `kept` for a box with
    no expiry, and the state while it has none yet.
  - Projects are positional. Inside a project with none given, it passes the
    project root's basename.
  - `--arch` is passed to ci only when given (`x86_64` or `aarch64`). It
    always passes `--by`: the given label, else `$DEV_AGENT`, else `human:$USER`
    (or `human:$LOGNAME`) at a terminal, else it refuses naming `DEV_AGENT`.
  - `--ttl` with `--keep` is a usage error before ci runs.
  - `--priority` is passed to ci only when given, and needs ci at deploy 15
    or later.
- `show [BOX] [--json]`: with `--json` prints ci's document unchanged, else
  the box as `key: value` lines.
  - `tmux_sessions` shows as `name (attached)` or `name (idle 5m)` items,
    `none` for `[]` and `unknown` for null, on a running box only.
  - Projects reach ci after `--`. A default project whose name starts with `-`
    is skipped with a warning.
- `stop [BOX]`: prints `stopped <name>, deleted in Nd unless resumed`, with N
  the days to the box's `delete_after`, rounded up.
- `resume [BOX] [--ttl HOURS or --keep]`: keeps the box's lifetime unless a
  flag changes it. It prints `resumed <name> (<target>, <shape>, <projects>),
  <time left>, host <tailnet_name>`, the line `new` used to print.
- `extend [BOX] (--ttl HOURS or --keep)`: one of the two is required. From
  protocol 150 it runs `ci machine extend BOX 8h --json` or
  `ci machine extend BOX keep --json`, and below it `--ttl` or `--keep`.
- `retag BOX --target T`: moves the box to target T through
  `ci machine move BOX T --json` (`ci box retag BOX --target T --json` below
  protocol 150) and prints `retagged BOX to T`.
  - Both the box name and `--target` are required, and a missing one is a
    usage error before ci runs.
  - When ci cannot retag the box, its reason prints on standard error, as for
    the other box commands, and dev exits with ci's code.
- `tools install [BOX] [PROJECT...]`: reinstalls a running box's tools through
  `ci machine tools install BOX --json`, with the projects after `--`.
  - It prints `<project>: tools installed` or
    `<project>: no .dev/tools.tsv, nothing installed` per project, and
    `no projects` when ci installed none.
  - A box that is not running exits with ci's 6, and a ci error prints as
    dev machine tools install: <message>.
- `rm [BOX] [-y] [--no-archive]`: runs `ci machine rm` (`ci box rm` below
  protocol 150, `ci box delete` below protocol 134). It asks on `/dev/tty`,
  with the consequence wrapped to the terminal width on lines above the
  question.
  - The consequence is `Its projects are archived first.` then
    `Delete <box>? [y/N]`. With `--no-archive` it is `Anything not pushed is
    lost.` then `Delete <box> without an archive? [y/N]`, and `--no-archive`
    goes to ci.
  - When a tmux session of the box is attached (read from `ci machine ls
    --json`),
    the consequence starts with `You're attached to it.`.
  - With no terminal and no `-y` it is a usage error.
  - It prints `Deleted <name> · archive <path>`, or `Deleted <name> · no
    archive` when ci wrote none. dev prints no archive-days number of its own.
- `connect [BOX] [--ssh]`: same as `dev connect`, below.

### Picking a box

When the box is left out, `show`, `stop`, `resume`, `extend`, `tools install`
and `rm` pick one with the shared picker (`dev.ui.picker`, rows as in
`ls`). It runs when standard input and output are both terminals. Typing
filters its rows, and the arrow keys move the cursor.

- titles: `Show which box?`, `Stop which box?` and so on.
- rows: every box for `show` and `rm`, only the boxes the command can act
  on for the others (running ones for `stop`, `extend` and `tools install`,
  stopped ones for `resume`).
- skipped screen: `stop` and `rm` always show the screen, and the others
  skip it when one row is left.
- no such box: dev prints `There are no running boxes to stop.` (or the
  matching words) and exits 1.

Without a terminal a missing name is a usage error with exit 2. The line ends
like this, in the command's own words, with `-y` only for `rm`:

```
No box given and no terminal to pick one. Pass a name,
like dev machine rm ci-example -y.
```

### Errors and data

- ci's `{"ok":false,...}` document: `dev machine <sub>` prints
  `error.message` to stderr and exits with ci's code (2 to 11, 10 and 11
  included).
- Output that is not JSON, such as clap usage text, passes through with ci's
  exit code. Progress lines ci writes to stderr reach the terminal.
- `tailnet_name`: null from ci while the box has none, shown as `-` as its
  host.
- `projects`: a list of `{name, path}` objects from ci, and dev shows the
  names.
- `ci ssh config` writes a Host block per box into
  `~/.local/state/ci/ssh_config`, which `~/.ssh/config` includes as its first
  line. From protocol 150 ci rewrites that file itself after `ci machine` and
  `ci host ls`, so the command exists only below it. It takes the ssh options
  from `[machine] ssh_options` in the ci config, `~/.config/ci/config.toml`
  (`[box]` below protocol 150).
- box name: must match `^[a-z0-9-]{1,40}$`, else exit 2.
- times: computed in Lua from the RFC 3339 stamps, so macOS and Linux agree.
- `dev --remote`: refuses every `machine` subcommand.

### dev connect in detail

`dev connect [BOX] [--ssh]` is the same handler as `dev machine connect`. With
no box it lists them as `ls` does, the current project's boxes first, and
picks one with the shared picker (`dev.ui.picker`, titled `Connect to a box`).
Outside a project the picker skips the screen when exactly one row would be
left.

Inside a project it offers a last item `new box for <project>`. That item asks
for the target and the shape with the pickers of `new`, then creates and
attaches.

With no name and no terminal, once boxes exist, it is a usage error like the
other box commands (exit 2). With no boxes outside a project it prints
`There are no boxes. Create one with dev machine new.` and exits 1.

A stopped box is resumed first. Any state other than running or stopped exits
6, as does a box whose `tailnet_name` is still null.

dev then runs `ci machine show <box> --json` (`ci box show` below protocol
150), which writes the box's host keys to ci's known_hosts. The file is
`$XDG_STATE_HOME/ci/known_hosts` when `XDG_STATE_HOME` is absolute, else
`~/.local/state/ci/known_hosts`. dev then execs this command, so no host key is
trusted on first use:

```
et --ssh-option UserKnownHostsFile=<that file>
  --ssh-option StrictHostKeyChecking=yes
  -c "tmux new -A -s <session> -c <dir>" <ssh_user>@<tailnet_name>
```

A shown box with no `tailnet_name` or `ssh_user` exits 6.

The session is the first project's name or the box name, with every character
outside `A-Za-z0-9_-` (so `.` and `:`, which tmux reserves) turned into `_`.
The directory is the first project's `path` or `BOX_PROJECTS_DIR`
(`/srv/projects`) for a box with no project, so a session never starts in
`$HOME`.

`dir` must match `^/srv/projects(/[A-Za-z0-9][A-Za-z0-9._-]{0,63})?$`, the
names ci can produce, else exit 1. A running box whose first project has a null
`path` exits 6.

`--ssh`, or a missing `et` with one warning, execs
`ci ssh <box> -- tmux new -A -s <session> -c <dir>` instead. It checks the same
host keys and allocates a terminal.

### Connectables in detail

`dev connect` also reaches what the host setup marks as connectable (Incus
instances, tart VMs, the Mac host, example-box). From client protocol 150,
after `ci machine ls --json` dev runs `ci host ls --json`, which holds the
connectable hosts beside the load table. Both calls refresh the `Host` blocks of
ci's ssh_config include, so dev makes no config call and no `ci ssh` call to
list. A failed refresh is only a warning from ci. The blocks of hosts run
`ci ssh proxy NAME` as their ProxyCommand.

dev reads two keys of the document and ignores the rest. `connectables` is an
array of `{name, machine, kind, address, user, state}`, where `kind` is `incus`,
`tart` or `bare` and `state` is `null` for a host of the machine file.
`connectable_notes` is an array of strings. A hub that cannot list the hosts
still exits 0, with `connectables` empty and the error in `connectable_notes`,
so dev prints those notes like any other and never reads an empty list as
"there are no hosts". It takes the boxes from `ci machine ls --json`.

Below protocol 150 dev runs `ci ssh config`, then `ci ssh ls --json`, read as
`{protocol, things:[{name, kind, machine, state, address, user}], notes}`. The
`kind` is `box`, `session` or `host`, and rows are ordered boxes, sessions,
hosts. dev keeps only the rows of kind `host`.

The picker shows the connectables after the boxes and before the new-box item.
A row is name, state, kind, machine and user, and `dev connect NAME` takes
either.

- A name that ci lists as a box takes the box path above and never asks for
  the hosts.
- A name that is no box asks for the hosts. When ci lists the name, dev execs
  `ssh ci-<name>` (`ssh <name>` when the name already starts with `ci-`, which
  ci uses as its own alias) through `dev.os` exec with no shell.
- ci's ProxyCommand and pinned known_hosts decide the host key, and `--ssh`
  changes nothing.

Each note, `notes` or `connectable_notes`, goes to standard error as "Ci said:
<note>". A host whose name is not 1 to 40 of `a-z`, `0-9` and `-` is skipped
with the note "Skipping a connectable with an invalid name.". A host whose
`ci-` alias is the name of another connectable is skipped with the note
"Skipping <name>, because its alias <alias> is the name of another
connectable.".

A client below protocol 150 whose ci lacks either command exits 2 from
`ssh config` or `ssh ls`. That makes dev list boxes only, with the note "This
ci has no ssh command, so only the boxes are listed.".

Any other non-zero exit, of `ci host ls` included, prints ci's `error.message`
(or the first line of its standard error that starts with `error:`, else the
first line) as one line, "Ci said: <message>". The picker then still offers the
boxes, and a name that is no box exits with ci's code. On success ci's standard
error goes through to the terminal unchanged. When dev cannot make a temporary
file for that standard error, it prints "Cannot make a temporary path for the
standard error of ci. Ci will write it to the terminal." and runs ci anyway.

`tests/lua/connect_test.luau` and `tests/dev/box_test.sh` run all of it against
a fake `ci` and `ssh`.
