# commands: How the files in .dev/commands/ become commands

`dev <command>` runs the command file `.dev/commands/<command>.luau`,
`.sh` or `.ps1` at the repo root. A `.luau` command runs inside dev and
needs no exec bit. A `.sh` command must be executable, except on Windows,
which has no exec bit: there it runs through Git Bash, the first `bash.exe` on
PATH outside the Windows folder, and never through the WSL launcher in it. With
no such bash dev refuses before it runs anything. A `.ps1` command runs under
`pwsh -File` on Windows only, and needs `pwsh` on PATH. dev refuses a file that
ends in `.lua` and names the `.luau` spelling.

When one name has several files in a layer, `.luau` wins over `.sh`, and
`.sh` wins over `.ps1`.

Every command that works in a repository supports jj when the repo uses it and
git otherwise, a worktree included. That holds for a project command and for a
built-in alike, and a new command ships with both.

How a command writes its output and declares its spec is in
`dev help conventions`, and it binds every repo's `.dev` commands. To look
around:

```
dev help -a
dev help lint
```

Each built-in command's help is also a markdown page in `generated/commands/`,
which `dev docs` writes from the specs in dev's own repo.

## The .dev folder

A project's `.dev/` holds these and nothing else dev reads:

- `config.toml`: the project's settings.
- `commands/`: the only place dev looks for the project's commands.
- `help/`: help pages, one `.md` file each. See "Project help pages".
- `lib/`: Lua modules. The `lib` alias of the project's `.luaurc` names it, so
  `.dev/lib/myproj/checks.luau` loads with `require("@lib/myproj/checks")`.
  `dev project init` writes that alias. `dev help porting` has the require
  forms.
- `tests/`: the project's own `*_test.luau` suites, which `dev test` runs.
- `helpers/`: scripts that commands call. dev never lists them, never runs
  them as commands and never completes them. They have no `__` prefix.

`lib`, `helpers`, `help` and `tests` are not commands, and dev lists and runs
nothing inside them. Names have no `__` rule. The built-in `__complete`,
`__board` and `__pkg` are ordinary specs with `hidden = true`.

## The three layers

dev merges three layers of commands, each laid out like `.dev/commands/`:

- built-in: the commands baked into dev.
- global: `~/.config/dev/commands/`, for every project. The config folder is
  `XDG_CONFIG_HOME` when that is an absolute path, else `~/.config`.
- project: `.dev/commands/` at the repo root.

For one command, and for each subcommand of a command with subcommands, a
project command beats a global one, which beats a built-in. `dev help -a`
names each command's layer and what it overrides. A global command runs with
the project you are in as its root, and `-v` prints its path relative to the
global folder.

A command file replaces a built-in command file of the same name, and
`dev help` marks it `(override)`. A global file that replaces a built-in with a
ci job runs here under the remote default (ci never has the global folder). A
command that matches no built-in is a local command. A file also replaces a
built-in subcommand of a group (`dev project tools install`) and can add new
ones.

A name is a command or a group, never both, in every layer. A command file and
a folder of command files with one name clash, whether they sit in one layer
or in two, and a built-in group under a project or global file of its name is
a clash too. The name then exits 1 with a sentence naming the file and the
folder, no word below it is a command, and every other command keeps working.
`dev help` still lists the name. Rename one of the two to fix it. A folder that
holds no command file is no group and clashes with nothing.

## Commands with subcommands

`dev <command> <sub>` runs `.dev/commands/<command>/<sub>.luau`. A folder of
command files is a command with subcommands, and no command file may share its
name. Subcommands nest to any depth. Such a command run with no subcommand, or
an unknown one, exits 2 and lists the subcommands.

A command word has no hyphen. A project or global command file or folder whose
name holds one is no command: dev skips it with one warning that names its path,
and every other command keeps working. Rename it, and make a longer idea a
subcommand, so `.dev/commands/gerrit/listen/build.luau` is the command
`gerrit listen build`. A typed hyphenated word names no command and exits 2. A
flag keeps its hyphen. dev's own tree has no hyphenated word, and
`tests/lua/nesting_test.luau` checks it.

The first line of `<command>/DESCRIPTION` describes the command. Without it,
`dev help` lists the subcommand names.

## Reaching an overridden command

A first word of the form `builtin:<command>` or `global:<command>` answers
from that layer alone, whatever the project holds:

```
dev builtin:project init
dev builtin:board ls
```

`builtin:` runs the built-in, to let a global `project init` call the built-in
one first. `global:` runs the command in the global folder and skips a project
command of the same name. The rest of the line reads as it does without the
prefix: `dev help builtin:board` and shell completion take the prefix too.

The help of an override names its prefix. The help of a project `lint` prints
a line under the summary that says the replaced command runs as
`dev builtin:lint`, and a project command over a global one over a built-in
one names both the `global:` and the `builtin:` prefix. A nested command
keeps every word after the prefix, as in `dev builtin:board ls`.

A prefixed command always runs on this machine. `--remote` with one exits 2,
and the remote default does not send it.

A source other than `builtin` or `global`, or a command the source lacks, exits
2 with one sentence on standard error:

- `The source <name> is not builtin or global.`
- `The built-in commands have no command <words>.`
- `The global commands have no command <words>.`

There is no `project:` prefix.

## The built-in project commands

`dev lint`, `dev fmt` and `dev test` are built-ins that run a fixed sequence
for the project's type. `dev build` and `dev run` work the same way, and so
does `dev fetch`, which is plumbing that only ci and the image builds call.
`dev help` leaves it out and `dev help -a` lists it. dev reads the type from
the files at the project root, and the first match in this order wins:

1. `Cargo.toml`: rust
2. `main.lua` and `conf.lua` together: love2d
3. `project.godot`: godot
4. a `.lua` file at most four levels below the root (`find -maxdepth 4`, so a
   file in a folder three levels down counts and one in a fourth-level folder
   does not), skipping hidden folders, `node_modules` and `target`: lua
5. `package.json`: node
6. `Makefile`: make

A `package.json` beside a Lua file reads as lua, so a Lua repo with a tooling
`package.json` keeps its lua type.

A project that matches none is undetected. Every built-in then prints `There
is no built-in COMMAND for an undetected project.` and exits 1. A type with no
sequence for one command prints `There is no built-in COMMAND for TYPE
projects.` and exits 1 the same way.

What each type runs:

- rust, `lint`: `cargo +nightly fmt --check`, then `cargo clippy --all-targets
  --all-features -- -D warnings`, then `ast-grep scan` when `sgconfig.yml`
  exists.
- rust, `fmt`: `cargo +nightly fmt`.
- rust, `test`: `cargo nextest run --all-features`, then `cargo test --doc
  --all-features`.
- love2d, `lint` and `test`: `make lint` or `make test`, so the Makefile needs
  that target. `fmt` runs the built-in StyLua over the project's `.lua` files.
- lua, `fmt`: the built-in StyLua over the project's `.lua` files. `lint` and
  `test` run the Makefile target of that name.
- make: `make -C ROOT lint`, `fmt` or `test`, refused when the Makefile has no
  such target.
- node: `npm --prefix ROOT run lint`, `fmt` or `test`, refused when
  `package.json` has no script of that name.
- godot: no `lint`, `fmt` or `test`.

`dev fmt` and `dev lint` also always cover `.dev/`, whatever the project's
type, when it holds a `.luau` or `.lua` file. Those steps run before the
project's own steps:

- `fmt`: the built-in StyLua over those files, the step `dev-stylua`.
- `lint`: `stylua --check` over them (`dev-stylua`), `luau-analyze` over the
  `.luau` files (`dev-luau-analyze`) and the selene rules over the `.lua` files
  (`dev-selene`), then the comment checks (`dev-comments`), which are a
  full-line comment directly after code and a run of three or more consecutive
  comment lines.
  The selene rules are built into dev, so no selene binary is needed. They read
  `selene.toml` at the project root, and a finding prints as
  `FILE:LINE:COLUMN: RULE: MESSAGE`.

`luau-analyze` reads each file's `--!strict` or `--!nonstrict` line. A user
command type-checks non-strict unless it opens with a mode line such as
`--!strict`, so a file with no mode line gets the loose check.

Every step of the built-ins is a check of one table, with a word of its own and
a category. The steps on `.dev/` take the category `dev` and the steps of the
project type take the category `project`. The project steps include `rustfmt`,
`clippy` and `ast-grep` for rust lint, `nextest` and `doctest` for rust test,
`stylua` for the built-in StyLua of a project's `.lua` files, and `make`, `npm`,
`love` and `godot` for a step that starts that tool. `dev lint --list` prints
the steps of the project at hand. Each step lists the tools it starts, and only
`clippy` is heavy. The rest are light.

The two categories are independent. A repo whose only Luau is under `.dev/` is
formatted and linted, not refused as undetected, and a repo with no `.dev/`
Luau runs only its project steps. A folder like `.config` still never makes a
project Lua, and the project's `stylua` step leaves `.dev/` to the `dev`
category.

`--only` takes the word of a step or a category, and `--skip` leaves out the
steps of a word, even one that `--only` names. Repeat either flag for more
words. `--only dev` runs just the `.dev/` steps and `--only project` just the
project's. A word that is no step and no category exits 2. A category that
holds no step in this project prints one line that names it and exits 0, so
`--only project` on an undetected project and `--only dev` on a repo with no
`.dev/` Luau both say so and exit 0. A selection that leaves no step to run
exits 2.

`dev lint --list` prints the picked steps with their categories, and
`dev lint --explain` also prints whether each step is light or heavy, the
tools it starts and what it runs. Neither runs a step.

The steps run in the order above. A sequence stops at the first step that
fails and exits with that step's code. A failed built-in StyLua step is the
exception: the steps after it still run, so the project's files are formatted
or shown beside a `.dev` failure, and the run exits with the first failure.
The words after the command, and everything after `--`, reach the last command
step as typed, and both steps of rust `test`. Rust `lint` ignores them. A
word that no command step takes exits 2, as when a lua project's `fmt`, which
runs only built-in steps, gets one. A `fmt` with no `.lua` file to format says
so and exits 0. `dev help lint` prints the lines the built-in would run in the
current project.

The StyLua of `fmt` is built into dev, so no stylua binary is needed and the
folder `dev fmt` runs in does not matter. Each file takes the nearest
`stylua.toml`, then `.stylua.toml`, from its own folder up to the project root,
and a file with none takes the StyLua defaults. A config StyLua refuses fails
the step with its path before any file is written. A file that does not parse
is named with the error and left as it is, the rest are formatted, and the run
exits 1. A file already formatted is not rewritten. `dev help fmt` shows the
step as `stylua (built in)` and its files.

`dev fmt --check` writes no file. Each file that would change prints as a
diff, and the run exits 1, or exits 0 when every file is formatted. The flag
also reaches the last command step, so a rust project still runs
`cargo +nightly fmt --check`.

A file named `lint`, `fmt` or `test` in `.dev/commands/` replaces the built-in
for that project, as the three layers above describe, and the built-in no
longer runs there. dev's own repo does this, so its checks differ from the
sequence above. `CONTRIBUTING.md` describes them.

A `lint` script that declares no `checks` table still gets one. The table holds
the script itself as one heavy check named `hook`, in the category `project`,
which judges the tree. `dev lint --list` prints it, `--explain hook` says what
it is, and a bare run starts the script as before. dev owns `--only`, `--skip`,
`--list`, `--explain` and `--rev` in such a script. Every word after `--`
reaches it unchanged, so a script with a `--skip` of its own takes that flag
after `--`. A selection without `hook` starts nothing and exits 2 when it
leaves no check, and a path or `--rev` leaves out `hook` like any tree check,
names it and exits 2. A script that takes arguments of its own keeps them, and
dev reads no path from them. A script that declares `checks`, or a flag named
`only`, `skip`, `list`, `explain` or `rev`, is not wrapped. Only `.luau`
scripts get the table.

## dev project embed

`dev project embed DIR` gives a repo its own way to run a pinned dev where dev
is not installed, such as a fresh checkout or a generated ci workflow. It writes
`DIR/vendor/dev/VERSION`, which holds a release tag, and
`DIR/vendor/dev/bin/dev`, a POSIX sh launcher. The tag is the running dev's
release, or the `--tag` value, which a dev built from source needs. A second
run rewrites both files, and a `DIR` that is not a directory exits 1.

The launcher reads `VERSION` and downloads the binary for its machine and
`SHA256SUMS` from the GitHub release of that tag, the same assets `dev upgrade`
reads. It checks the digest, keeps the binary in the user's cache folder
(`XDG_CACHE_HOME`, else `~/.cache`) under `dev/embed/TAG`, and runs it with its
arguments. A cached binary is not downloaded again.

- A download that fails, is cut short or does not match `SHA256SUMS` exits 1
  and runs nothing. The launcher caches a binary only after the check.
- A cache folder or binary that another user owns, or that the group or others
  can write, exits 1, as does a link in its place. The check covers `dev/`,
  `dev/embed`, the tag folder and the binary on every run.
- `DEV_RELEASE_URL` replaces the folder that holds the assets, and
  `XDG_CACHE_HOME` the cache folder. The launcher needs `curl`. It reads no
  `GITHUB_REPOSITORY`, which ci sets to the project's own repository.
- Windows and updating a pin on its own are not supported.

Embed a repo and run its launcher:

```
dev project embed .
vendor/dev/bin/dev help
```

## The dev.command spec

A `.luau` command file returns `command({...})`, where
`command` is `@dev/command`, which validates the table and returns it.

```luau
local command = require("@dev/command")

return command({
    summary = "Wait for a card",
    group = "Check your work",
    flags = {
        { name = "wait", short = "w", kind = "number", default = 30 },
        { name = "label", kind = "string", repeatable = true },
    },
    args = { { name = "card", required = true, complete = "board-card" } },
    run = function(opts, args, ctx)
        return 0
    end,
})
```

The fields:

- `summary`: the one line `dev help` shows.
- `group`: the heading `dev help` lists the command under. A command with
  subcommands takes the group of its first subcommand that has one.
- `long`: markdown text for `dev help` and `--help`. See "Long text and help
  pages".
- `hidden`: keeps the command out of `dev help`. `dev help -a` still lists it.
  A hidden subcommand is left out of its parent's listing and description, and
  a command whose subcommands are all hidden is hidden too.
- `remote = false`: the command never runs on a remote runner, whatever the
  remote default says. `--remote` with it exits 2.
- `requires = { "workspace" }`: refuses the command in a primary checkout. It
  holds only when `DEV_AGENT` names a workspace role (runner, coder,
  implementer, planner, reviewer or verifier) and the project is a jj or git
  checkout that
  is the main one. A tempdir with no `.jj` or `.git` is never refused. A test
  that makes a checkout there leaves `DEV_AGENT` out of the environment it
  passes, or runs the command in a workspace made with `dev vcs ws new`.
- `requires = { "lead" }`: refuses the command in a primary checkout when
  `DEV_AGENT` names the lead role, under the same checkout test. A command
  lists both words to refuse every agent role there.
- `runs_local`: the command runs here under the remote default.
- `checks`: the command's check table, a list of `lintset.Check` entries that
  its `--only` and `--skip` flags select. A run that selects only light checks
  runs here under the remote default and under a `DEV_AGENT`, and a selection
  with a heavy check runs its light checks here before it starts the ci job
  (see "Where a lint runs" in `dev help remote`).
- `inherit = true`: a script that replaces a built-in also takes the built-in's
  guards. Its `requires` becomes the built-in's words plus its own, and it
  takes the built-in's `remote = false` when it sets no `remote`. Without it a
  replacement keeps only the facts it declares. The flags stay per-script. A
  script that replaces no built-in and sets `inherit` fails to load.
- `short_for = { "vcs", "pull" }`: the words of one command. A top-level file
  that sets only this field is a short form of that command and has no `run`.
  It answers with the command's spec, flags, requires and remote facts through
  every layer, so a project override of the command answers the short form
  too. It runs the command with the same arguments, and `--remote` and the
  remote default follow the command, so the job of `--remote pull` is the job
  of `vcs pull`. `dev help` lists it in the command's group with the command's
  summary, and its help is the command's, headed
  `dev <name> (short for dev <words>)`. Completion offers the command's flags.
  `dev docs` writes no page for it, and the command's page covers it.
  A short form that names a missing command, a group or another short form, a
  `short_for` file below the top level, and one that sets another field fail to
  load. The `.sh` and `.ps1` headers have no such field.
- `positional`: keep `KEY=value` words in the arguments. Without it, every word
  shaped `KEY=value` whose key starts with an uppercase letter goes to
  `ctx.vars` and is dropped from the words, before the spec parses them. A
  command that takes such a word as a plain argument, such as a scenario named
  `FOO=bar`, sets `positional = true`. Only a project or global command has
  its words split, and the words after a `--` stay where they are.
  - A `KEY=value` word never reaches the spec's refusal of unknown words, so
    a mistyped variable is dropped with no message, even when the command
    reads none of its keys. dev gives no warning, with no declared
    variables to check the key against.
- `fetch = { job, file }` and `patch = { job, file }`: fetch a ci file or run
  a patch job, as `dev help remote` describes.
- `flags`: each has a `name`, an optional one-letter `short`, a `kind` of
  `string`, `number`, `duration` or `boolean`, `default`, `choices` (strings
  only), `repeatable`, `list`, `required`, `hidden`, `help` and `complete`. A
  flag that is not `boolean` and not `repeatable` and appears twice is a usage
  error, exit 2 with a sentence naming the flag and then the usage line. A
  `boolean` flag given twice is accepted. A flag with `remote = false` (the
  only value it takes) keeps the run here whenever it is given before a `--`,
  and `--remote` then exits 2.
- A `duration` flag takes one or more parts of a whole number and a unit,
  `s`, `m`, `h` or `d`, such as `90s`, `5m`, `3h` or `1h30m`, and the command
  gets the total as whole seconds in a number: `1h30m` arrives as `5400`. A
  plain number has no unit, so `90` is refused, as is an unknown unit, with a
  usage error that names the flag and the accepted form. Write a `default`
  as a duration string, `default = "30m"`, and the command gets `1800`. A
  `repeatable` default is a list of such strings.
- A `list` flag is a `repeatable` flag whose every value splits on commas into
  items, so `--only a,b --only c` and `--only a --only b --only c` give the same
  three items and an empty item such as the one in `a,,b` is dropped. `list`
  implies `repeatable`, checks each item against `kind` and `choices`, and is
  refused on a `boolean` flag. A `repeatable` flag without `list` keeps each
  value whole, so a value with commas stays one item. Set `list` only on a flag
  whose values are names, ids or words, and never on free text such as a
  sentence, a command line or a label with spaces. `dev help conventions` holds
  the rule.
- `args`: each has a `name`, `required`, `list` (the last one only), `rest`,
  `help` and `complete`. `rest` needs `list`: from its first word on, the arg
  takes every word verbatim, so a word that starts with `-` stays text.
- `pass_unknown`: a word that looks like a flag the spec does not declare goes
  to the last argument instead of being refused. That argument needs `list`.
- `globals = false`: the command takes the global flags as its own words.
- `passthrough`: the words after `--` reach `ctx.passthrough`. Without it they
  are plain arguments, and a command with no argument for them refuses them.
- `run(opts, args, ctx)`: `opts` is keyed by flag name with `-` as `_`, `args`
  by argument name, and `ctx` holds `name`, `words`, `root`, `verbose`,
  `source`, `passthrough`, `vars` and `argv`, the unparsed words.

A flag that takes a value takes the next word verbatim, even one that
starts with a dash, so `--prune -1` passes `-1`. A word that holds whitespace
before any `=` is never a flag.

Every flag has a long name, and a `short` beside it is optional. A flag or
argument `name` starts with an ASCII letter or digit and holds only letters,
digits, `_` and `-`. A `short` is one letter or digit other than `h`.

A literal `--` before the `rest` argument's first word is consumed. The words
after it go to `ctx.passthrough` with `passthrough`, and to the arguments
without it. From the `rest` argument's first word on, a later `--` stays in
the list as typed, and `ctx.passthrough` stays empty.

`-h` and `--help` are never parsed by a spec. They always print help. A flag
named `help` or with the short `h` is refused by `dev help --check-topics`.
An unknown field, a bad kind, `choices` on a non-string, a `list` argument
that is not last, a required argument after an optional one and a `requires`
word other than `workspace` and `lead` fail at load.

`complete` is a list of values, a provider name or a function. The providers
are `board-card`, `board-column`, `box` and `file`. A function takes the
completion context and returns values or `{ value, description }` pairs. A
`choices` list completes a flag without a `complete` field.

`run` returns an integer exit code or nothing. A load or run error prints
`dev <name>: <message>` with no traceback and exits 1.

### Usage errors

A bad flag or argument prints one sentence, then the usage line drawn from the
spec, on standard error and exits 2. The sentence starts with the command name
and a colon, and the usage line reads
`usage: dev project tools check [--group NAME]` for that command. The line
prints a required flag bare, as `--reason NAME`, and an optional flag in
brackets. A usage error that a command raises from its own checks, in `run`,
prints the usage line too, except in the `dev board` subcommands, whose
refusals print the reason alone. A spec refusal of a board subcommand still
prints the usage line. No curated help follows it.

## Header lines of .sh and .ps1

A `.sh` or `.ps1` command declares the same fields in the comment lines under
the shebang, up to the first line that is not a comment. Blank lines do not
end the block, and shellcheck lines are skipped.

- `# summary: TEXT`. Without it the first plain comment line is the summary
  and the rest is the long text. The summary is never repeated in the long
  text. With `# summary:` set, every plain comment line is long text.
- `# group: TEXT`
- `# see_also: NAME [NAME...]`
- `# hidden`
- `# flag: NAME [short=S] [kind=string|number|duration|boolean] [choices=a,b]
  [repeatable] [list] [required] [hidden] [default=V] -- HELP` declares one
  flag, on one line. `kind` defaults to `string`. `list` splits each value on
  commas as the `list` spec field does.
- `# arg: NAME [required] [list] -- HELP` declares one argument. A `.sh`
  command with no `# arg:` line accepts any plain words and passes them on,
  but still refuses a flag it does not declare. One `# arg:` line turns on
  strict checking, and the script then gets only the declared arguments. A
  `.luau` spec with no `args` still refuses extra words.
- `# remote: false`
- `# requires: WORD...`
  A script that overrides a built-in declares only its own header facts, so it
  must repeat any `remote` or `requires` line of the built-in it replaces, or
  write `# inherit` to take them.
- `# inherit`
- `# passthrough`
- `# runs_local`
- `# positional`
- `# globals: false`
- `# fetch JOB FILE` and `# patch JOB FILE`

The old `# flags:` and `# local` lines fail at load with a sentence naming the
replacement. At run time each parsed flag reaches the script as
`DEV_FLAG_NAME`, upper case with `_` for `-`. A boolean is `1` or unset, and a
repeatable or list flag's values are joined by newlines. The arguments are the
script's positional parameters, and a flag the spec consumed is not among them.
A `.sh` file needs the exec bit, except on Windows. dev also sets `DEV_ROOT`,
the absolute project root, so `"$DEV_ROOT/.dev/helpers/NAME"` finds a helper
from any folder.

The global Lua library folder is `~/.config/dev/lib`, the global match for
`.dev/lib/`. A global command reaches it through a `.luaurc` in `~/.config/dev`
that aliases `lib` to `lib`.

## Completion

`dev self completion <shell>` prints a completion script for `bash`, `zsh`,
`fish` or `powershell`. An unknown shell exits 2 and names the four. Each script
passes the words typed so far to `dev __complete` and offers its lines, one
`value`, a tab and a description per line. A provider that fails or takes too
long prints nothing and exits 0.

Load a script once per shell:

```
source <(dev self completion bash)
dev self completion zsh > "${fpath[1]}/_dev"
dev self completion fish | source
dev self completion powershell | Out-String | Invoke-Expression
```

Card ids come from a cache that `dev __complete` refreshes in the background
once it is 60 seconds old.

## Project help pages

A `.md` file in `.dev/help/` is a help page, shown by `dev help` and its name.
Its first line is `# <name>: <summary>`, where the name is the file name. The
built-in help pages are baked into dev.

A folder `.dev/help/<name>` that holds a `README.md` is one subject. Its
`README.md` is the front page, with the first line `# <name>: <summary>`, and
each other `.md` file is a member with the first line
`# <name> <member>: <summary>`. `dev help` with the name and a member prints
the member, and `dev help` with the name prints the front page and then each
member once, under Guides, Reference and Pages. An unknown member exits 2 and
names the members. A page may declare its kind on its second line, as
`<!-- kind: guide -->` or `<!-- kind: reference -->`, which `dev help` leaves
out of what it prints. A second line that starts `<!-- kind:` and names
neither kind is reported. A member with no kind line is listed under Pages,
after the others.

A subject and a member are lowercase letters and digits that start with a
letter, so `base64` is a name and `64bit` is not. A subject is a file or a
folder and never both, and a folder holds a `README.md` and no folder. A member
may not be a subcommand of the command named like its subject, or like the
subject less a final `s` or `es`. A member `ls` of the subject `boards` is
reported, and `dev board ls` is the command that clashes.

A help page may not share a name with a top-level command or a built-in help
page, and `dev help --check-topics` reports a clash. The words of a nested
command such as `gerrit listen build` never collide with a page name, which is
one word.

The one built-in name a project may reuse is `overview`. A project that has
`.dev/help/overview.md` says what it is for there, and `dev help overview` and
the `topic_text` function of `@dev/help` print dev's overview followed by that
page, which keeps its own `# overview: <summary>` heading. A project without
the file sees dev's overview alone, and the page cannot replace it.

Run `dev help --check-topics` to check the format, the names and every quoted
`dev` line. A quoted `dev help` line must name a command or a page of the
tree with no placeholder, and a `#` after the command words starts a comment
that the check does not read. It also flags a prose line wider than 80 columns
that has a space past column 80. Fenced lines and table rows may run longer.
A page of kind guide is held to at most 100 lines and 600 words, at least a
fifth of its lines inside fences, three to five task sections and a last
section `## Read next` with a list entry. A reference page and a page with no
kind line meet none of these limits. In the dev repo it checks `docs/` on disk.

## Running as root

As root, dev runs only `dev project tools install`, `dev project tools check`
and the `__pkg` driver, and refuses every other command.

## Long text and help pages

A spec's `long` is markdown. A command's `--help` and `dev help` print the
usage, the flags and the arguments drawn from the spec, then `long` rendered
through `dev.ui.markdown`.

The spec field `see_also` lists the help pages the help points at, as in
`see_also = { "boards", "flags" }`, and the help then ends with "See `dev help
boards` and `dev help flags`." One name gives "See `dev help boards`." A single
string is refused with a message naming the list form. A shell command writes
`# see_also: boards flags`. An entry may name a member of a folder page as the
subject and the member in one string, as in `"boards landing"`, which only a
Luau spec can write. `dev help --check-topics` reports a listed name that is no
help page. The field name is one constant, `SEE_ALSO_FIELD`, that
`dev.spec` exports.
