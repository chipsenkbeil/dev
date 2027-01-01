# Contributing to dev

This file covers the commands that check dev's own repo. They are project
commands in `.dev/commands/`, and they replace the built-in `lint`, `fmt` and
`test` here. Another project gets the built-ins, which `docs/commands.md`
describes under "The built-in project commands".

The rules for how dev commands, `.dev` Lua and CI are written are in
`docs/conventions.md`, and `AGENTS.md` lists the other docs by job.

## Tests and checks

Luau tests are `tests/lua/*_test.luau`. The runner runs one file at a time:
`dev -l tests/lua/run.luau <file> [name]`, where a name keeps the cases whose
name contains it, and `dev -l FILE` runs any Luau file with the embedded
modules and `arg` set (the Rust integration tests in `tests/native/` use it).
The pty suites are `tests/dev/{term,picker,confirm,progress}.bats`, which
drive a pty through `tests/dev/pty.bash`.

`dev test` runs them and prints `SKIP` for a suite that ran no case.

This repo's own `dev lint`, `dev fmt` and `dev test` are the Rust set in
`luau/dev/lintset/rust.luau`, which `@dev/lintset/rust` exports as `lint`,
`fmt` and `test`. `.dev/commands/lint.luau`, `fmt.luau` and `test.luau` are
few-line calls such as `return require("@dev/lintset/rust").lint()`, the same
text as the dotfiles templates, so `dev sync` keeps them current and this repo
never edits them. Another repo that calls the module needs a `[dev] min_version`
that names the first dev release carrying it. The ci of this repo runs the dev
built from the change, so a new step in the module reaches dev's own lint in
the same change. What the set does not cover is in
`.dev/project/lint.luau`, `fmt.luau` and `test.luau`. Each command loads its
project file with `runtime.dofile` after its own steps, and `dev sync` never
writes, merges or reports it. The shared code is in
`.dev/lib/devrepo/checks.luau`, and the root `.luaurc` aliases `lib` to
`.dev/lib`, so a project file loads it with `require("@lib/devrepo/checks")`.

### dev lint and dev fmt

The shared half of `dev lint` is the Rust set: nightly rustfmt,
clippy, ast-grep and its rule tests, cargo-sort, cargo-deny, the manifest and
source checks, the comment checks on `.rs`, `.lua`, `.luau` and `.sh` files,
stylua and luau-analyze over the `.dev` and `.ci` Lua, the stanza header and
strict directive checks, the fixture check over every `*_test.luau`
file, `.dev/tests` included (the `"\n"` joiner supplies every break, so no
`table.concat` entry ends in a newline), and the standalone shell check.
The fixture check runs inside `lint:stanza_headers`, which every synced
template calls. The set also fails a Luau doc summary that has no closing
period, and `dev fmt` appends the period.

The `prose` check runs the mechanical rules of `dev prose check` over
the root `README*.md` files, the Markdown under `docs` and the pages in
`.dev/help`. It prints `file:line: rule "text"` for each hit. It is baselined
(see the lint baseline below), so a file fails only when its hits rise above
its row. A repo that calls the set writes the rows of its old hits with
`dev baseline adopt prose`. A repo whose baseline holds no prose row passes with
one line that names its hit count and that command, and the check enforces once
the row exists. It starts no tool, so it declares no `needs` and is a light
check.

The `comment runs` check fails each run of three or more consecutive `//`
comment lines in the Rust files. A run passes only as a numbered list: every
line after its first is a numbered item or hangs under the text of the item
before it, as `docs/STYLE.md` S-R21 shows. It is baselined like `prose`, so a
repo with old runs writes their rows with `dev baseline adopt "comment runs"`,
and until then the check passes with one line that names the run count and that
command.

Each step of the set is a check in the table `CHECKS` of
`luau/dev/lintset/rust.luau`, and a check declares its word, its category and
its run function. `dev lint --only WORD` runs the checks that its words name
and no others, `--skip WORD` leaves checks out even when `--only` names them,
and both repeat. A word is a check (`derive-order`, `luau-summaries`) or a
category (`tools`, `clippy`, `ast-grep`, `rust`, `comments`, `docs`, `lua`,
`shell`, `project`), and `dev lint --help` lists them all. A word that the
table lacks and a selection with no check exit 2. The tool checks keep the
words `fmt`, `stylua`, `luau-analyze`, `sort` and `deny`, with `clippy` and
`ast-grep` as the categories of the other two tools, so ci's `--skip deny`
still works. The `[lint] skip` setting and `ctx.skip` are gone, so a project
hook that skips on its own reads no word from the command line.

A check of the table also declares a one-line `description`, and a table check
with none keeps `dev lint` from loading. It may declare a `fix`, the command
that mends its findings. `dev lint --list` prints one row per selected check
with its word, its category, its weight and what it judges, in run order.
`dev lint --explain WORD` prints the description, the tools and the fix of one
check, or the checks of one category. Neither flag runs a check, and both run
on this machine, never on ci. A project check may omit its description, and
`--explain` then prints no description.

A table check also declares what it judges: `judges = "tree"`, `"files"` or
`"change"`. A files check lists the globs it reads in `globs`, and a check of
the table with no `judges` keeps `dev lint` from loading. A project check may
omit both and then judge the tree. A change check judges the working-copy
change, `@` in jj and `HEAD` in git, which `vcs.change` reads once for the run
and hands to the check as `ctx.change`, a table of the touched `files` and the
git-format `diff`. A project with no history leaves the change checks out, and
one line names them.

`dev lint PATH...` runs the files checks over the files at or under each path
and leaves the tree and change checks out, with one line that names them. A
path starts at the project root. A tree or change check that `--only` names by
its word beside a path exits 2, and so does a path that is no file or folder of
the project and a selection with no files check left. A category word leaves
its tree and change checks out with no error. A selection made of light files
checks starts no ci call.

`dev lint --rev REV` judges the change that REV makes, a revset in jj and a
commit or a range in git, where `A..B` reads as `A...B`. The files checks run
over the files REV touches and read each one as REV holds it from the version
control, never from the working tree. The change checks get the diff of REV and
always run where the caller is (ci holds no history). The tree checks are
left out with one line. A tree check that `--only` names beside `--rev`, a path
beside `--rev` and a REV that cannot be read exit 2. A files check that runs a
tool reads the working tree, so it exits 2 when a touched file differs from REV
there. A selection that goes to ci sends the paths of the touched files and no
revision, and exits 2 when a touched file differs from REV in the working tree,
which ci reads as uploaded. Run from a workspace at REV then.

A check may also declare three more fields. `heavy = true` marks a check too
costly to run where the caller is, and every other check is light: the mark is
set by hand and no tool list derives it. Only clippy sets it in the Rust set. A
project module that returns a function counts as one heavy check until it lists
its checks. `needs` lists the tools the check starts, each a table with a
`binary` and a `hint`, the sentence that says how to get it, in the form
`lint:have` takes. A check without `needs` gets no tool check. Off ci, a check
whose tool is missing here goes to ci with one line that names the tool, and on
ci it fails and names it. `here = true` marks a check that reads history or
machine state, so it runs where the caller is and is skipped, not sent to ci,
when its tool is missing.

`.dev/project/lint.luau` returns one of two things. A list of checks, each a
table with a `word`, a `category` and a `run(lint, ctx)` function, adds its
checks to the table after the built-in ones, so `--only` and `--skip` select
them like any other. A function runs as one check with the word `hook` in the
category `project`. A word that two checks share, or that a check and a
category share, keeps `dev lint` from loading, and the error names the word.
The `lint` job of ci passes the words of the run to `dev lint`, each quoted, so
`dev --remote lint --skip WORD` reaches it.

`.dev/project/lint.luau` returns a list, and each of its checks has a word, a
category and the tools it needs. Every check but the first judges files, so a
path narrows it. The shell checks read the bash scripts under the roots `bin`,
`board`, `scripts`, `tests` and `.dev`. The checks are:

- `default-features` (rust, judges the tree, needs cargo): the default build's
  dependency tree holds no crate that only a feature may pull in, which today
  means `syntect`
- `floor-types` (lua, needs luau-analyze and dev): the `.dev` files that run
  under a dev not built from the tree, which are the commands that set
  `remote = false`, the helpers and the `.dev/lib` modules they reach, are
  type-checked with luau-analyze's old solver against the declarations that the
  `dev` on `PATH` writes on a run. On ci that dev is the release the hub pins,
  and the log prints its version. Each `@dev` require of a command, helper or
  reached module must name a module that dev holds. A path names the commands
  and helpers to check, and a report run leaves the check out
- `shellcheck` (shell, needs shellcheck) and `shfmt` (shell, needs shfmt) over
  the bash scripts, which skip a script that opens with zsh
- `shell-comment-spacing` (shell, no tool): the blank line above a comment that
  follows code, in a script that has no `.sh` name
- `bats-assertions` (shell, no tool): no bare `[[ ]]` assertion in a bats file
- `doc-width` (docs, no tool): the line-width check over `docs` and
  `.dev/help`, which calls `long_lines` of `luau/dev/lintset/markdown.luau`,
  the function that `dev fmt` reflows by
- `stylua-extra` (lua, needs stylua) and `luau-analyze-extra` (lua, needs
  luau-analyze) over the Luau files outside `.dev` and `.ci`, with the repo's
  `stylua.toml`, which sets the syntax to Luau
- `selene-ci` (lua, needs selene) and `ast-grep-ci` (lua, needs ast-grep) over
  the `.ci` Lua files, with `.ci/selene.toml` (std `lua51+ci`, the dialect ci
  loads them in) and the repo's `sgconfig.yml`
- `luau-comment-runs` (lua, no tool): no run of three or more consecutive prose
  comment lines in the Luau files
- `luau-comment-width` (lua, no tool): no comment wider than the limit
- `strict-modules` (lua, no tool): every `luau/dev` module opens with
  `--!strict`
- `module-size` (lua, no tool): no `luau/dev` module holds more than 4000 lines,
  15% under the 4716 lines at which luau-analyze stopped typechecking one, and
  the line it prints names the file, its count and the fix, which is to move a
  cohesive part to a sibling module

The Luau roots are `luau/dev`, `tests/lua` and `.dev`. `dev fmt` runs here, on
the box or the laptop, with no ci run, and `dev --remote fmt` exits 2. It
needs nightly rustfmt and stylua on PATH. The set runs cargo fmt on the
dated nightly in `.dev/rust-nightly`, which ci's format checks read too, and
stylua over `.dev` and `.ci`, then appends the period to each Luau doc summary
that lacks one, which `dev lint` requires. Then `.dev/project/fmt.luau` refills
the Markdown paragraphs that the doc width check fails and runs stylua over the
rest of the Luau files with the same config.

The reflow reads the same files the width check does: `docs` and `.dev/help`,
less the docs that `dev sync` writes and `docs/commands`. It refills only a
paragraph that holds a line `long_lines` reports, so a file that fits stays
byte for byte. It fills with `text.wrap` to 80 columns, takes a code span and a
link as one word, and leaves a line long when it holds only one such word. A
word that would open another block at the start of a line, such as `-`, `1.` or
`#`, stays on the line of the word before it. A list item keeps its marker and
hangs its lines under its text: two columns for a dash item and the marker's
width for a numbered one. A nested item hangs at its own indent, and a block
quote repeats its `> ` prefix on every line, a lazy continuation line included.
It never touches fenced and indented code, tables, headings, link reference
definitions, HTML blocks, a setext heading or a line that ends in a hard break,
and it refills around that line. A second run changes nothing. Under a dev
that has no `@dev/lintset/markdown` the reflow and the doc width check each
print a skip line and do nothing, to keep `dev fmt` and `dev lint` loading
before a release carries the module.

Two stylua releases can lay out the same file differently, so
`.dev/stylua-version` pins one, as the version and the sha256 of the Linux
release zip. The stylua check in the lint set fails when `stylua --version` is
not that version, and it names both.

ci's lint jobs in `.ci/jobs.lua` and `.ci/trunk.lua` download that zip, check
the sha256 and unzip it into `~/.cargo/bin`, unless the stylua on PATH already
has the version. dotfiles pins the same release in its `releases.tsv`, so a
raise edits both files together.

`dev lock` is `.dev/commands/lock.luau`, which works the same way. Its ci job
`lock` runs `cargo fetch` without `--locked` and keeps the change to
`Cargo.lock` as a patch, which dev applies here. Run it after a dependency
floor in `Cargo.toml` rises, to refresh the lock with no cargo run on the
laptop. `dev lock -- -p CRATE` runs `cargo update -p CRATE` in that job
instead, to move one crate, such as one that crates.io yanked.

A `.luau` file gets stylua, the comment checks and luau-analyze. selene and
ast-grep read Lua only, so the project file runs them on `.ci/*.lua` alone.
The `.luaurc` at the root turns luau-analyze's style lints off, so it reports
type errors and syntax errors only.

In this repo the `.dev/types` folder holds the Luau modules of the working
tree, not those built into the installed dev. The first dev command in a
workspace and `dev lint` write it. The stamp names only the
dev version, so an edit or a rebase shows after the next `dev lint`, and
a new export in a `luau/dev` module then reaches luau-analyze and an editor's
luau-lsp. The native declarations follow the running dev, so a change to
a native function's signature shows only after a build, and `dev --remote lint`
checks it.

selene runs with `--no-exclude`. The set's `exclude = [".*/**"]` would hide
`.dev` otherwise.

### The lint baseline

A new rule with hits in old code would fail every repo the day it ships. The
project lint hook baselines such a check by calling `lint:baseline(NAME)`
before the check runs, for an in-process check or a `lint:grep` step. A step
that runs a tool through `lint:check` cannot be baselined, and `lint:check`
raises on a baselined name.

`.dev/project/lint-baseline.toml` holds the allowance as rows of `check`,
`path` and `count`. The path is the key, with a leading `./` dropped, so a
file that moves starts at zero and fails on every hit it still has. Lint counts
each file's hits by the `file:line:` prefix of the failure message:

- A file at its row passes, and a file below it passes too.
- A file above its row, or with hits and no row, fails. Lint prints every hit
  of the file and the count its row allows.
- A file below its row makes lint print one line that names
  `dev baseline prune`, so fixing an old hit edits no shared file.

`dev baseline adopt CHECK` writes the first rows of a check from the hits lint
finds now, and exits 1 with a sentence naming the check once it has any row.
`dev baseline prune` lowers each row to the count lint finds, drops a row at
zero, and exits 1 without writing when a row would rise or its check is no
longer baselined. Both run `dev lint` here with the tool steps left out.

The lead runs `dev baseline prune` before each `dev board ship`, so the stored
rows stay close to the truth. Until then a file below its row keeps the slack:
a file at 3 hits with a row of 5 admits 2 new hits. The count form also passes
a swap, where one hit is fixed and another added in the same file. Land's
comparison with trunk will catch the swap for an in-process check, which
`lintset.scanner(NAME)` makes callable as `scan(path, text)`. Nothing catches
the swap in a `lint:grep` check, which runs `rg` on files on disk.

### dev soak

`dev --remote soak [-- --runs N]` is `.dev/commands/soak.luau`, the job of
`.ci/soak.lua`. It does 50 runs by default. Each run loops these cases beside
two busy loops per core, where the core count is `CI_CPUS` when it is a whole
number of 1 or more and `nproc` otherwise:

- the pkg_script TERM case
- the `ctrl-c` cases of `tests/dev/confirm.bats`

It prints each run as `PASS` or `FAIL` with the burner count, core count, load
average and runnable count it ran under, and keeps the output of a failed run.
It fails a run in which no case ran and exits 1 when any run failed. It
refuses to run off a ci host to avoid loading the machine. Each case runs in its
own process group with a 300 second limit, so a TERM or a kill of dev alone
stops the case and its busy loops at once.

### dev test

`dev test` is the dotfiles Rust template, which runs nextest and the doctests
and then `.dev/project/test.luau`. That file runs the bats files, the
`*_test.sh` and `test-*.sh` scripts and the `*_test.luau` suites.

`dev test PATH...` hands its words to nextest first, and a word with a `/` or
ending in `.bats`, `.sh` or `.luau` names a suite for the project file. It
runs only the suites at each path under `tests/` and refuses a path that names
no suite with exit 2. The `--remote` runner in
`.dev/helpers/remote.luau` checks, before ci starts, that each path exists,
and names a missing one with the nearest suite when one is within a few
edits. A leading `./` and a trailing slash are dropped from a
path first. A run whose words name no suite is a nextest filter and runs no
suite, so a bare word such as `tests` goes to nextest and runs no suite. A
run with filter words accepts a nextest run that finds no tests, so a path
filter that matches no Rust test does not fail it, but the run fails when its
words select no nextest test and no suite. Its last line says the filter
matched nothing and that nextest filters by test name. An unfiltered run with
no Rust tests fails. To narrow a run to one file's tests, name a test or give
the suite path.

`dev board check` and the `dev board land` recheck narrow a plain
`dev --remote test` row, one with no words after it, to the suites that cover
the working-copy change (`dev.board.select`). `docs/boards.md` holds the
selection rule and the `[board.check] narrow` setting that turns it off.

The suites run in parallel:

- The worker pool is one and a half suites per `CI_CPUS`, rounded down, when it
  is a whole number of 1 or more, else the core count from `nproc` or
  `sysctl -n hw.ncpu`. `DEV_TEST_JOBS` overrides both, and 1 runs one after
  another.

  A suite is a chain of short child processes and uses about 0.73 of a CPU, so
  the pool is wider than the CPU count. Four suites on four CPUs left the job
  idle, and six passed every suite with the same peak memory.
- Each suite runs in its own `TMPDIR` with its output in a file.
- The scratch directory `dt.XXXXXX` sits under `TMPDIR` when that is an
  absolute path of at most 40 characters, else under `/tmp`. A suite's
  `TMPDIR` stays short that way.
- Ctrl-C included, a guard process in its own process group waits for dev to
  die, sends TERM and then KILL to every unfinished suite's group and removes
  the scratch directory. `tests/dev/interrupt_test.sh` pins it.

The runner removes the temp dirs that `testenv.tempdir` made when each Luau
case ends, pass or fail, and the `tests/dev/*.sh` scripts remove theirs with a
`trap`. A dir made with `testenv.tempdir({ suite = true })`, or made outside
any case such as at module load, lives until the suite ends, which a cache
that holds a path across cases needs. `DEV_TEST_KEEP=1` keeps the Luau dirs and
prints each kept path on stderr, for debugging a failure.

Each suite has a time limit of 2400 seconds from its start. A suite that runs
past it is stopped with its whole process group (TERM, then KILL after one
second), and the run goes on with the rest. Dev prints the output the suite
had written, then the failure line `FAIL PATH (timed out after 2400s)`, and
counts the suite as failed.

The default comes from run `529800` (46 minutes in all).
Its slowest suites took 2625 seconds (the land suite, now
`tests/lua/board_land_cases.luau`), 1059, 841, 583 and 560.
`DEV_TEST_TIMEOUT` overrides the default for one run.

A suite that needs longer declares its own limit in a comment among its first
20 lines, written `# dev-test-timeout: 7200` in a shell or bats file and
`-- dev-test-timeout: 7200` in a Luau file. A limit is a whole number of 1 or
more. `tests/dev/testcmd_test.sh` pins the stop and the override.

These suites run one at a time beside the pool:

- `tests/dev/{term,picker,confirm,pager,progress}.bats`
- `tests/dev/help_test.sh`
- `tests/lua/help_test.luau`

A run reports its time in three places:

- Before the first suite, `Running N suites, M at a time, set by SOURCE.`,
  where SOURCE is `DEV_TEST_JOBS`, `CI_CPUS` or `the core count`.
- On each suite's result line, its whole seconds from start to finish, as
  `PASS tests/lua/vcs_test.luau in 12s`. A `SKIP` reason comes before the time,
  and a timed out `FAIL` line keeps its limit and takes no time.
- After the summary line of a run of more than ten suites, the heading
  `The 10 slowest suites:` and ten lines of `PATH in Ns`, slowest first.

`dev test` prints each suite's output whole with its `PASS`, `FAIL` or `SKIP`
line in discovery order, then a summary line. When the uid is not 0 or the OS
is not Linux it adds ``The real-root cases of tests/dev/root_test.sh
and tests/dev/tools_test.sh were skipped. Run `dev --remote test` for them.``
A run with a failed suite ends with a heading line and one line of the failed
suite paths in discovery order, which a path with a space quotes. A run where
every suite passes prints neither.

To work a failed run, read that last line, rerun only those suites with
`dev --remote test -- PATHS` pasted after the `--`, fix the code and rerun the
same line until it passes, then run the full `dev --remote test` once before
you push.

The real root group of the ci `test` job in `.ci/jobs.lua` runs both files as
root, or for a named run (`dev --remote test PATH`) each file that a path
selects. A path selects a file when it names the file or a directory above it,
with a leading `./` and a trailing slash dropped. It fails the job when a file
it runs prints a line starting `SKIP real-root` (a case that needs real root or
the real pacman). A line starting `SKIP user-only` (a case that runs as a user
through `FAKE_UID` or `FAKE_OS`) still passes.

`Cargo.toml` builds every dependency at `opt-level = 2` in the dev profile
(`[profile.dev.package."*"]`) and leaves dev's own crate unoptimised. The
suites start the debug build of dev about ten times per case, and an
unoptimised Luau VM made each start take hundreds of milliseconds. The first
build after a change to a dependency compiles them afresh, and sccache holds
them after that.

## Review

A code reviewer of a change that removes or renames a public `@dev` module,
or a function on one, checks the card for a note that lists its callers in the
other repos. The rule is in `docs/conventions.md` under "A removal or rename
names its callers".

## Releasing

A release is a pushed tag that `dev board ship` builds, tests and publishes on
ci.

The ci pipeline in `.ci/platforms.lua` is the cross-platform check. It builds
the release binary with `cargo build --release --locked` (`cargo zigbuild` on
Linux musl) for FreeBSD, Windows and both macOS targets too, runs
`dev release test` on each one it can run, and saves each binary as the
artifact `dev-TAG-TRIPLE`. The aarch64 macOS binary is cross-built on the
Intel Mac and never run there. Run it with `ci run platforms --tree local --
TAG`, where TAG defaults to a placeholder.

A card proves a platform change by adding that command as one of its check
rows. A card that touches platform code carries the `platform-only` label.
Without the label, `dev board land` refuses a row that runs a pipeline only a
trunk or nightly trigger starts.

The `windows-lint` job in `.ci/trunk.lua` runs `cargo clippy --locked
--all-targets --all-features -- -D warnings` on the `windows-rust` target, so
the `cfg(windows)` code that Linux never compiles gets linted. The trunk and
nightly triggers start it, and a red run files a red card. A card that changes
Windows-only Rust code adds the row
`ci run trunk --tree local --job windows-lint` and the `platform-only` label.

A green `dev board ship` cuts the next patch tag, and only after the release
pipeline passed. `dev release tag --next` is the last row of `checks` under
`[board.release]` in `.dev/config.toml`: it prints the tag and pushes nothing.
`dev release tag` reads the newest `vMAJOR.MINOR.PATCH` tag, skips a
pre-release tag such as `v0.1.12-pre.1`, sets the next patch version on REV
(default `trunk()`) and pushes it with `dev push --tag`. `--expect TAG` does
that only while TAG is still the next patch and else exits 1 naming both. It
exits 1 and names the first tag to set by hand when no release tag exists. A
minor or major bump is a tag set by hand, and the next run counts from it.

`dev board ship` builds, tests and publishes the release on ci. The `pipeline`
key under `[board.release]` in `.dev/config.toml` names the pipeline,
`platforms`. After the rows name the tag, ship runs it on its workspace's tree,
which needs no pushed tag, and pulls the tested `dev-vX.Y.Z-TRIPLE` artifacts.
Then it pushes the tag on the shipped commit with `dev release tag --expect`
and publishes the artifacts with `dev release publish` where ship runs, which
waits up to 300 seconds for the tag to reach GitHub. When a job fails, ship
publishes nothing and pushes no tag, so the next ship reuses it. When only the
publish fails, the refusal names the by-hand finish, and ship is never rerun
for that tag. `dev help boards` holds the flow under ship, The release pipeline.

Before the release is announced, check the binary on every fleet platform with
the command below. Its matrix in `.ci/verify.lua` holds Linux x86_64, FreeBSD
x86_64, Windows x86_64 and macOS x86_64, each on a neutral target alias. The
release still builds and publishes the aarch64 macOS binary, which no verify
job runs while ci has no Apple Silicon machine. Each job runs
`dev release verify` with the dev that ci puts first on `PATH` for a tree that
holds `.dev/commands`.

```
ci run .ci/verify.lua --tree local -- vX.Y.Z
```

The command downloads `SHA256SUMS` and the asset for its machine. It exits 1
when the asset does not match its line, then runs the binary with `--version`,
which must print `dev vX.Y.Z`, and with `help`. `DEV_RELEASE_URL` replaces the
folder it downloads from.

The job also passes `--upgrade-from v0.1.13`, the first release with
`dev upgrade`. The command downloads that release into a temp folder, runs its
`upgrade`, and checks that `--version` then prints `dev vX.Y.Z`. `upgrade`
installs the latest release, so run the job for the latest tag. The command
skips the step, and says so, when the tag is v0.1.13 or older or a pre-release.

A published release is never deleted or overwritten. A failed run is fixed
forward with the next tag.

## The lint-set template rule

The rule covers the synced lint templates. A change making a synced
template call a dev module or function the deployed dev lacks lands only after
the ci images are rebuilt from a rev that holds it.

`.dev/baked.txt` lists the dev modules (`dev.fs`) and functions
(`dev.fs.exists`) the dev baked into ci's images provides, and
`dev.board.land.dev_calls` reads the same entries from a template file's
`require("@dev/x")` locals, skipping full-line comments, and a type annotation
such as `lintset.TestCtx` counts as a call. The `update.templates`
and `update.baked` keys of `.dev/config.toml` name the template path prefixes
and the list file, and `update.baked_rev` names the rev of the last ci image
rebuild. `dev board land` refuses a commit that changes a Lua or Luau template
file calling an entry the list does not hold at `update.baked_rev`, or at the
landing commit's parent when the key is unset, so entries the landing commit
adds count as not yet baked. The order is: land the dev change, rebuild the
ci images, set `update.baked_rev` to a rev that holds the entries, then land
the template change. The runner blocks the template card on the card for that
rebuild.

A change that adds or tightens a check in a shared body, such as
`luau/dev/lintset/rust.luau`, also lists what the check finds in every repo
that calls the set. It runs the new check on each calling repo and names the
repo, the file and the line of each finding in a card note. Each repo meets the
check when its host upgrades dev.

The project files in `.dev/project` are not templates, so the rule never reads
them and they may call any dev module the repo's own dev holds. A template
loads them with `runtime.dofile`, so a repo that syncs the templates needs a
baked dev that has that function.
