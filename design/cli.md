# The CLI design of record

This file states the decisions that shape dev's command tree, its help, its
output, and its lint and test selection. Each decision is a general rule with
its reason. The rules apply to every command-line tool built beside dev, and
they settle a case this file does not list through the reasons under "Why".

The output rules are stated in full in `design/output-contract.md`. A sample
guide, the approved model for a help guide, lives in the dotfiles guides skill
and is not copied here.

This folder is no help topic. The pages of `docs/` are what `dev help` shows.

## Rules for every tool

1. A name is a group or a leaf, never both. A group is a subcommand that
   houses other commands. A leaf runs as a command. The registry refuses a
   file and a folder of one name, inside a layer or across layers.
2. A command word has no hyphen. Flags keep theirs.
3. The top level holds what a person runs often: building, formatting,
   testing, linting and running the project. A command an agent runs most
   earns no place there by count alone.
4. A setting resolves in this order, weakest first: the default built into
   the binary, the machine's config (under `$XDG_CONFIG_DIRS/dev`, with
   `/etc/xdg/dev` as the fallback when `XDG_CONFIG_DIRS` is unset), the user's
   config (under `$XDG_CONFIG_HOME/dev`), the project's config, an environment
   variable, a command-line flag. The same machine and user folders hold every
   other layer folder of dev, such as the doctor files under `doctor/`. A key
   that lets a level override the one below it is kept, never removed.
5. One flag name per concept across commands. `rev` means a revision.
   `--since` means from a time on.
6. Breaking changes are free before a first release: no shims, no kept old
   names.
7. A check is a command with a fixed verdict that blocks check-in. There is
   no advice level.
8. Propose two or three names with a line each, never one. A name this file
   does not list is settled that way by the lead of the repository that owns
   the command.

## The dev command tree

| Today | Becomes |
|---|---|
| `build` `fmt` `lint` `run` `test` | stay, the five at the top |
| `check` | folds into `lint`, which already type-checks |
| `fetch` | hidden plumbing |
| `tests guard`, `prose check`, `audit`, `skills lint`, `skills claims`, `roles --check` | words of `dev lint` (see Lint and test). No `scan` group |
| `pull` `push` `follow` `abandon` `branch` `tag` `ws` | under `dev vcs`. `ws` has no short form at the top |
| `land` | `dev board land` for carded work, `dev vcs land` for a repository with no board. No `land` at the top |
| `backup` (new) | `dev vcs backup new`, `ls` and `restore`, which copy every repository under the user's `[backup] roots`, whatever its source control |
| `jj` | gone. A helper meant only for `jj` lives with the user's own dotfiles. A helper that applies to every source control becomes a `dev vcs` subcommand |
| `ci` | gone. Use `ci` directly. Open: an agent allowed only `dev` then needs `ci logs` allowed, which is a change to the limits file and needs approval when it comes up |
| `init` `sync` `tools` `embed` | under `dev project`, where `sync` becomes `update`. `tools` moves last, with 62 files naming it |
| `upgrade` `config` `completion` | under `dev self` |
| `doctor` | stays at the top, as common as `fmt`. There is no `dev self doctor` |
| `luautypes` | gone: dev refreshes the declarations on every run |
| `guide` | gone, with the `guide` program in dotfiles. A plain search in `dev help` takes its place |
| `box` | the group is renamed `machine`. ci's own `box` noun follows, and a computer that runs jobs is a `host` in ci, dev and the lab's config |
| `connect` | short form of `dev machine connect` |
| `tmux` | stays |
| `board` | stays |

Short forms at the top each name one leaf: `pull`, `push`, `upgrade` and
`connect`. The command spec has no field for that today, so an alias mechanism
is needed.

`dev project init` follows the shared project init rules (the cli skill,
"Project init, update and upgrade"). It can be rerun. It creates a file it
owns and keeps it unless `--force` is given. It merges a shared file such as
`.luaurc`, or leaves one it cannot merge and says why. It prints one created,
kept or refreshed line per file, and `--dry-run` prints the same lines and
writes nothing. `dev project update` is the refresh-only form, and `upgrade`
installs the latest release of the binary.

Already there and under-documented: `dev builtin:NAME` runs the built-in under
an override and `dev global:NAME` skips a project's override. An override's
help should point at both.

Elsewhere: the lab's soak command is `dev host soak NAME`, a leaf beside
`dev host burnin`. `dev tmux new` should be able to open a window in an
existing session, move one and rename one.

## Output

The contract is `design/output-contract.md`. Stdout holds the result only.
`-q` prints errors and the data the command was asked to produce, and `-qq`
and `--silent` print nothing at all.
By default a terminal shows one live line with a `detail` line beneath it. Off
a terminal no line is driven by a timer. `-v` counts up to four levels, the
environment variable `VERBOSE` is its fallback, `--log FILE` keeps the full
detail, `--color` and a progress override control the screen, and secrets are
masked at every level.

Rules that follow from the contract:

1. The step API is start, detail, finish and fail. `progress.run` is the one
   call that runs a program under a step. Writers are `say` for the result,
   and `note`, `warn` and `error` for people.
2. `--progress=auto|always|never` overrides the live line.
3. `--color=auto|always|never` is accepted in the form with the equals sign
   only. `NO_COLOR` wins over `FORCE_COLOR`.
4. A logged run starts with the version, the argument list, the working
   directory, the UTC start time and the process id.
5. Off a terminal a step prints a start line and an end line.
6. Under `-q`, held notes print when a command fails with no error line.
7. `-v` counts up to four. `-v` shows steps, details and retries as plain
   lines. `-vv` adds each external call. `-vvv` adds the debug output of the
   programs the tool starts, and in dev it also runs a shell command under
   `bash -x`. `-vvvv` adds the tool's own internal traces, and in dev it also
   traces calls between modules.
8. The environment fallback for `-v` is the variable `VERBOSE`. It holds a
   number from 0 to 4. The values 0, empty, `no` and `false` mean off, and any
   other text means 1. The count of `-v` flags wins over it. A tool passes its
   level to the programs it starts as `VERBOSE=N`. The reason is one name that
   carries a run's level down through every tool it starts. A name per tool
   such as `TOOL_VERBOSE` is rejected: no tool reads one and each parent
   would have to translate. Offering both names is rejected too: it adds an
   order of lookup for no caller.
9. `--silent` empties stdout as well. No tool has contested this reading
   yet.

## Help

1. There are three kinds of page: a command's own help, a guide and a
   reference.
2. One tree of pages is addressed by words, with no flag and no kind word.
   Each page declares its kind. `dev help board land` is the command,
   `dev help boards` the family's front page, `dev help boards landing` a task
   guide, `dev help boards tokens` a reference page and `dev help modules os`
   the generated reference of one module.
3. A page name is one or two lowercase words: a subject that is no command
   name, then the task or the thing. A name is a file or a folder, never both.
   The front page links every member. The tree has two levels. A member may
   not share a name with a subcommand of the like-named command.
4. A guide has at most 100 lines and 600 words, a fifth of the lines are
   examples, and it has three to five task sections and a Read next list. A
   guide is written only where there is a task.
5. One word names a guide. `dev help --guides` replaces `--topics` and lists
   guides only. Reference pages list in the tree's index.
6. Command help is generated from the command's definition. Guides and concept
   reference are hand-written. The module API is generated from doc comments,
   and a lint fails an exported function with no summary. All of it is
   compiled into the binary.
7. A guides skill says how to write both kinds. It builds on Diataxis, the
   Google developer style guide, tldr and the git, cargo and gh guides, and
   its audit is a lint check. The sample guide in that skill is marked only as
   the approved model. The naming rules of item 3 and the limits of item 4
   have their one home in that skill, and the help reference of the cli skill
   points to it.
8. Smaller rules: no pager for long command help, no `[help] global` setting
   (derive the global commands from where a project ships them), and no
   shipped zsh completion file for dev.

## Lint and test

1. There is one table of words per repository. A word is a check or a
   category, never both. `dev lint` alone runs every check.
2. `--only` and `--skip` select over the same words, and skip wins. Today's
   `--only dev|project` scope becomes categories.
3. Paths narrow the file checks. A tree or change check named beside a path is
   a usage error.
4. `--rev REV` judges a change: a revset in jj, a commit or range in git.
5. `--list` and `--explain` describe the table. `dev fmt` is the one writer.
   Exit 0 is a pass, 1 a failed check, and 2 a usage error or an empty
   selection.
6. `dev test` takes the same selectors. A command with no check table, such
   as `test`, counts as one heavy piece.
7. Every check declares the tools it needs, and a check without that list
   does not load. dev lets a check start only what it declared.
8. Each check is marked light or heavy by hand. Only the compiler lint is
   heavy: each workspace would build it cold, and many agents share one
   machine. The format checks and the dependency audit are light.
9. Where each weight runs is one setting per weight, `run.light` and
   `run.heavy`, each `local` or `remote`. A setting resolves in the order of
   the settings rule above, with a flag last.
10. With nothing set, light work runs where the caller is. Heavy work goes to
    ci for an agent and stays where a person is, to let someone who clones a
    repo run lint and test with no ci. An agent cannot place heavy work where
    it runs, whatever sets it.
11. A bare `--remote` or `--local` places both weights. `--remote=light` or
    `--remote=heavy`, and `--local=light` or `--local=heavy`, place one weight
    and leave the other to the settings. Selecting checks by word is separate
    from placing them.
12. Light checks run first and stop the run when one fails. When both weights
    go to ci, it is one job. The land step runs every check on ci: the board
    can prove only what a ci run recorded. One line says what ran where.
13. The `[remote] default` key stays and is read in the order of the settings
    rule above. Today the user file wins over the project file for this one
    key.
14. The tests guard is a check, with the board's test-edits allowance as its
    waiver. Only a lead may set or clear that allowance, with a reason posted
    as a decision note. `dev board allow` refuses every other name, so an agent
    cannot waive the check and then take the card.
15. The board keeps what needs card state. The map from touched files to
    suites leaves the board code for `dev test --rev`. What belongs to the
    board stays there, and moves to the `pomb` command line when that exists.
16. The identical lint copies kept by several repositories become a
    declaration on the shared set.

## What has not been done

The rules above were applied to dev's built-in commands and the global
commands in dotfiles. The commands each repository adds under `.dev/commands`
were only checked for two mechanical rules: no name is both a leaf and a
group, and no command word has a hyphen. Nobody has walked them against the
rest.

Earlier research notes predate these decisions. Where they disagree with this
file, this file wins. They propose a `scan` group (it is `lint`), keep `box`
(it is `machine`), propose a `docs/agent` folder and a `-r` flag (help is one
tree with no flag), keep `--topics` (it is `--guides`), use `--since` to judge
a change (it is `--rev`).

## Why

These reasons settle the cases the rules above do not list. A skill for
designing a command should teach them.

1. The top level is for a person. It holds the commands a person runs often.
   What agents run most, such as the board and workspaces, earns no place
   there by count alone.
2. A group holds one kind of thing. Source control and board operations are
   split into separate groups. A command lives under the group of the thing
   it acts on: a soak test leaves `dev host link`, a group about the network
   hardware card.
3. Do not wrap another tool without adding something. `dev ci` adds nothing
   over `ci`, and a `jj` wrapper adds nothing over `jj` or a higher-level
   command that works across `jj`, `git` and future source control. dev owns
   what spans tools.
4. No two names read alike. A tree does not hold both `test` and `tests`.
5. A short form at the top is earned by use. An alias at the top level is
   allowed once a command is used often enough.
6. No flag where a name does the job. A flag that only selects a kind of page
   does no work, so help is one tree addressed by words, much like requiring a
   path to a manual.
7. Derive, do not list by hand. A page declares its kind, the module
   reference comes from doc comments, and the global commands a project ships
   are found and not listed. Anything kept by hand goes stale.
8. Keep the override. Every level of the settings order can override the one
   below it, so a key that allows an override stays.
9. One word per concept, across commands and tools. `--rev` was chosen: `rev`
   already meant a revision in ten commands, and `--since` already meant a
   time.
10. A command is for what will stick, not for a one-off. A script for a
    one-time lab task needs no dev command. A helper for something that will
    stay is worth one.
11. Look at how good tools do it before designing. Survey open source tools
    and pick the cleanest modern example that works.
12. Output is for a person and is never spam. Progress shows a person what is
    happening in a clean and concise way, and supports counted `-v` levels as
    ssh does, extended to four. A line printed on a timer is a hack. The API
    for output is simple enough that every implementer can use it.
13. Guides are short and shown by example: short paragraphs, little text, and
    concise examples.
14. Every rule that can be a check is one. A check is a command or script
    with a fixed verdict that blocks check-in until it passes, with no
    half-baked inclusions. A rule left to judgement is said to be so.
15. Write it down where the next tool will find it. Codify the standards in a
    skill for future tools to meet the same ones.
