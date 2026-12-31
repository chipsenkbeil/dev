# porting: Port a .dev bash command to Luau

## Overview

A project command is a file in `.dev/commands/`. It can be bash
(`.dev/commands/<command>.sh`) or Luau (`.dev/commands/<command>.luau`).

dev runs both the same way from the user's side: the same `dev help` listing,
the same `-h`, the same flag check. A Luau command runs inside the dev
process, so it gets dev's modules and skips a process spawn.

## Formatting the Luau

A ported project sets `syntax = "Luau"` in its `stylua.toml`, as dev's own does.
stylua reads a `.luau` file as LuaJIT otherwise and rejects Luau types.

## Which file runs

When `<command>.luau` and `<command>.sh` both exist in one folder, the `.luau`
file wins. A `.luau` command needs no exec bit and a `.sh` command does, except
on Windows. The rule is the same for `<command>/<sub>.luau`. A file that ends
in `.lua` is refused, so name every command file `.luau`.

A `.sh` command is a separate process and cannot call Luau. dev's modules are
not on its path, so port the whole command or leave it in bash.

## The command contract

A `.luau` file returns a `dev.command` spec, and dev parses the words through
it before `run` starts. `dev help commands` has every field and the header
grammar of a `.sh` file. A command looks like this:

```luau
local command = require("@dev/command")

return command({
    summary = "Print the installable default targets",
    hidden = true,
    run = function(opts, args, ctx)
        return 0
    end,
})
```

`run(opts, args, ctx)` gets these.

- `opts`: the flags by name, with `-` as `_`.
- `args`: the arguments by name.
- `ctx.name`: the command as typed, a command and its subcommand joined by a
  space
- `ctx.words`: the command words
- `ctx.root`: the project root, an absolute path
- `ctx.argv`: the unparsed words after the command words
- `ctx.passthrough`: the words after a `--`, when the spec sets `passthrough`
- `ctx.vars`: the `KEY=value` arguments whose key starts with an uppercase
  letter, by key, and empty when the spec sets `positional`
- `ctx.verbose`: 0 to 4, after the `-v` flags and `VERBOSE`

### The exit code

`run` returns the exit code as an integer, and nothing means 0. dev takes the
code modulo 256.

Any other return value, a Luau error or a syntax error ends the run with its
message and exit 1, with no traceback. To stop early with another code, return
it, or call `exit` from `@dev/os`.

### The command helpers

`require("@dev/command")` holds the helpers a command needs, bound as
`command`. `@dev/os` binds as `os`, except in a file that also calls the
built-in `os`, which binds it as `dev_os`.

- `command.usage_error(ctx, msg)`: print `dev <name>: <msg>`, then the
  command's usage line drawn from its spec, on standard error and exit 2
- `command.say(msg)`: write `msg` and a newline to standard output
- `command.relay(text)`: write a captured `text` to standard output without
  its one trailing newline, and nothing for an empty text
- `command.note(msg)`: write `msg` and a newline to standard error
- `command.die(msg)`: print `msg` and exit 1
- `command.show(ctx, argv)`: print `+ <argv>` on standard error when
  `ctx.verbose` is 1 or more
- `command.need(binary, hint)`: exit 1 with one warning when `binary` is not
  on `PATH`, where `hint` is the sentence that says how to get it

An unknown flag or argument, a missing required argument and a flag without
its value are refused by the spec before `run`. The refusal replaces any
message and exit code the old command gave: one sentence, then the usage line
drawn from the spec, on standard error, exit 2. A command needs no check of
its own, and a test that pinned the old wording pins the spec's instead.

A golden file that pinned the old wording of a refusal is recaptured with the
real `dev` binary, never edited by hand. The change description states the
reason, that the spec's refusal replaced the old message and exit code.

### Passing words on to another tool

A command that hands its words to another tool, as `dev test` and `dev build`
hand them to cargo, has three spec fields to pick from:

- `rest = true` on a last `list` argument: every word from its first plain
  word on is taken verbatim, so a later word that starts with `-` stays text.
- `pass_unknown = true` with a trailing `list` argument: flags the spec does
  not declare go to that argument, and the declared flags still parse.
- `passthrough = true`: the words after a `--` reach `ctx.passthrough`.

```luau
return command({
    summary = "Run the project's tests",
    args = { { name = "rest", list = true, rest = true } },
    pass_unknown = true,
    run = function(opts, args, ctx)
        local argv = { "cargo", "test" }
        for _, word in ipairs(args.rest or {}) do
            argv[#argv + 1] = word
        end
        return os.run(argv)
    end,
})
```

The words reach cargo in the order typed, whether a flag comes before or after
the plain word.

### Finding the project from a .sh command

A `.sh` command gets `DEV_ROOT`, the absolute path of the project root, so
`"$DEV_ROOT/.dev/helpers/tool.sh"` finds a helper without a path relative to
`$0`. Every flag the header declares arrives as `DEV_FLAG_NAME`.

### Cleanup on exit

Register `dev.os.on_exit(fn)` where a bash command would write `trap fn EXIT`.
Each cleanup runs once, newest first, on a return, on an error and when
`SIGTERM`, `SIGHUP` or `SIGINT` ends the command, which then exits with 143,
129 or 130. dev passes the signal on to the child process it waits for, and
the command stops once that child returns. A `SIGINT` that another process sends
to dev's pid alone reaches that child too. The `dev.os` notes in the modules
reference say which children a signal reaches. `SIGKILL` runs no cleanup. A
`SIGINT` or `SIGHUP` that was ignored at start, as `nohup` leaves it, stays
ignored where dev can read that (Linux), and `SIGTERM` is always handled.

## Modules

Every module below is `require`d as `@dev/NAME`, such as
`require("@dev/os")`, and a nested one is `@dev/ui/picker`. The old dotted
form, `require("dev.os")`, is refused with a message that names the `@dev/`
form. `dev help modules` lists every module and its functions.

This table maps a bash habit to the module that replaces it:

| Bash habit | Module |
|---|---|
| `cmd`, `$(cmd)`, `command -v`, `exec`, `printf %q` | `@dev/os` |
| `trap fn EXIT` | `@dev/os` |
| `test -e`, `cat`, `mkdir`, `mv`, `rm`, `ls`, `mktemp`, `dirname` | `@dev/fs` |
| `jq` | `@dev/json` |
| Reading or editing a TOML file | `@dev/toml` |
| Reading dev's own settings | `@dev/config` |
| `sed`, `grep -E`, `[[ =~ ]]` | `@dev/regex` |
| `sha256sum` | `@dev/hash` |
| `flock` | `@dev/lock` |
| `curl` | `@dev/http` |
| Padding, wrapping and trimming text | `@dev/text` |
| `tput`, `stty`, `read -n1` | `@dev/term` |
| `echo -e` colors, tables, `read -p` prompts, spinners | `@dev/ui` |
| `fzf` | `@dev/ui/picker` |
| Finding the project root | `@dev/project` |

`@dev/testing`, `@dev/testrun` and `@dev/testenv` hold the test registry,
the runner and the helpers (see "Testing a command").

## Your own modules

A Luau file loads another with the same require-by-string rule that
`luau-analyze` and editors follow, so they can follow the call too:

- `require("./x")` and `require("../x")` load `x.luau`, or `x/init.luau`,
  from the folder of the file that calls `require`, with every `..` folded
  lexically. An `init.luau` stands for its own folder, so its `./x` is the `x`
  beside that folder, and `require("@self/x")` loads the `x` inside it. In any
  other file `@self` names the module itself, so `@self/x` in `a/b.luau` is
  `a/b/x`. No `.luaurc` overrides `@self`.
- `require("@alias/x")` loads `x.luau`, or `x/init.luau`, from the folder the
  alias names, and a bare `require("@alias")` loads the folder's `init.luau`.
  dev reads the aliases of the nearest `.luaurc` that defines the alias,
  searching from the requiring file's folder upward. For an `init.luau` the
  search starts at the parent of its folder, as `luau-analyze` does, so the
  `.luaurc` in its own folder is never read. dev never reads the `.luaurc` of
  the project dev started in, so a file copied into another tree
  loads from that tree. Alias names ignore case, and an alias value may start
  with another alias, such as `"@base/inner"`, which the same `.luaurc` or one
  above it defines. Aliases that lead back to themselves are an error.
- `require("@dev/NAME")` loads a dev module and needs no `.luaurc`.
- A dotted or bare name, such as `require("myproj.checks")`, is refused with a
  message that names the `./` or `@alias/` form to write.

A project that keeps modules under `.dev/lib/` needs this `.luaurc` at its
root, which `dev init` writes and merges into an existing file. The value
starts with `./`, which luau-analyze requires to resolve the alias:

```json
{ "aliases": { "lib": "./.dev/lib" } }
```

`.dev/lib/myproj/checks.luau` then loads with
`require("@lib/myproj/checks")`, from a command, a test or another library
file. A command in `~/.config/dev/commands` finds its own library through a
`.luaurc` in `~/.config/dev`. dev reads the file as Luau does, so it may hold
comments and trailing commas.

### Dropping a copied lint set

A repo that keeps a copy of the lint set at `.dev/lib/lintset.luau` deletes the
copy and requires the module dev ships:

```lua
local lintset = require("@dev/lintset")
```

Set `[dev] min_version` in `.dev/config.toml` to the first dev release after
0.1.4, which is the first one that carries `@dev/lintset`, to make an older
dev refuse the repo with a clear message in place of a missing module. A repo
whose `.luaurc` sets `"lib": ".dev/lib"` writes it as `"./.dev/lib"`. The
`./` is required: luau-analyze resolves an alias only when its value starts
with it, and without it every `@lib` require comes back as `Unknown require:
unsupported path`.

### Calling the Rust lint set

A Rust repo that does not need a copy of the lint, fmt and test scripts makes
each one a few-line call of `@dev/lintset/rust`:

```luau
--!strict
return require("@dev/lintset/rust").lint()
```

`fmt()` and `test()` do the same for `.dev/commands/fmt.luau` and
`test.luau`. Each takes an optional table that replaces spec fields, such as
`see_also`. The repo keeps its own checks in `.dev/project/lint.luau`,
`fmt.luau` and `test.luau`. Set `[dev] min_version` in `.dev/config.toml` to
the first dev release that carries `@dev/lintset/rust`, to make an older dev
refuse the repo with a clear message. The dev repo's three scripts match the
templates, so a template sync keeps them current. Its ci runs the dev built
from the change.

### Type-checking dev modules

The dev modules are built in, so luau-analyze has no file to read for
`require("@dev/os")` and reports an unknown require. `dev luautypes` writes
the declarations into `.dev/types`: the embedded Luau modules, each function
typed from its `---@param` and `---@return` lines (a parameter whose doc type
is not plain Luau, or names a type the module does not declare, is `any`),
and one file per native module (`os`, `fs`, `json` and the rest) written from
the Luau signature beside each Rust function. The folder holds its own
`.gitignore` (`*`) and a `.luaurc` that turns the style lints off, so nothing
in it is committed. The command refuses a folder that holds files and no
`.gitignore` of dev's, and says whether that file is missing, cannot be read or
holds other text.

The folder also holds the LuaLS half under `luals/`: one `---@meta` file for
each dev module (`luals/command.lua`, `luals/board/core.lua`), one for each
native module, and `luals/handles.lua` for the native handle types. The build
writes the embedded modules' files from their Luau source. A `type` or
`export type` of a table with named fields becomes a `---@class`, any other
becomes a `---@alias`, and each `function M.name` that the module sets on the
table it returns becomes a `---@field` of the class `dev.NAME`. A parameter
with no annotation is `any`. A type with no LuaLS form, such as a generic pack
(`T...`), fails the build with the module and line, while `typeof(...)` and an
intersection are written as `any`. dev writes the native files when it runs,
from the same signature records as the Luau declarations, so no file is kept
by hand. `dev init` points LuaLS at the folder: it adds `.dev/types/luals` and
`.dev/lib` to `workspace.library` of the project's `.luarc.json`, keeps every
key and entry the file already has, and writes nothing when both are listed. A
file that holds comments, whose root is not an object or whose
`workspace.library` is not a list is left as it is, and init prints the two
entries to add by hand.

The `dev` alias in the project's `.luaurc` points luau-analyze at the folder.
`dev init` adds it beside `lib`, and a project that already has a `.luaurc`
adds it by hand (the value starts with `./`, which luau-analyze requires):

```json
{ "aliases": { "lib": "./.dev/lib", "dev": "./.dev/types" } }
```

With the alias set, any dev command run in the project writes the folder when
it is missing or was written by any other dev version, so an editor's luau-lsp
and `luau-analyze FILE` find `@dev/os` and `@dev/command` with no step of your
own. A current folder costs one small read. dev skips a project with no alias
and a folder that holds files of its own, and a failed write prints one line
to standard error and leaves the command's exit code alone. `dev luautypes`
still writes the folder on demand.

In dev's own repo, which holds `luau/dev/luautypes.luau`, the folder holds the
Luau modules of the working tree and not those built into the running dev. The
refresh, `dev luautypes` and `dev lint` write it, and the refresh gives the
repo its own folder with no shared copy. The stamp names only the dev version,
so an edit or a rebase shows after the next `dev luautypes`. The native
declarations and the `luals/` files still come from the running dev, so a
change to a native function's signature shows only after a build, and
`dev --remote lint` checks it.

dev writes the declarations once per dev version, to
`$XDG_DATA_HOME/dev/types/VERSION/` (`~/.local/share` when the variable is
unset), and builds each project's folder as real folders holding a hard link
per file into that copy. luau-analyze reads a folder of hard links but
rejects a symlinked folder or a symlink per file, so dev never links with a
symlink. dev writes the shared files read-only, so a write through a
project's link fails and the shared copy stays as dev wrote it. A file is
replaced by removing it and linking again. A shared copy whose file differs
from dev's declarations is written again the next time a stale project
refreshes, even under a current stamp. Where a link cannot be made (another
filesystem, or a system with no hard links), the project gets its own copy as
before, and the exit code is the same. dev keeps the copy of the running
version, every newer one and the newest older one, and removes the older rest.
A project's links keep their data after the removal, and the next version
change relinks it.

dev ignores the `dev` alias when it runs a file, as `@dev/NAME` is always
built in.

`runtime.add_path` is gone, and a `.luaurc` alias replaces it. A command
that called `runtime.add_path(root .. "/.dev/lib")` before a dotted
`require` now declares the folder once as the `lib` alias in `.luaurc`:

```lua
-- before
runtime.add_path(root .. "/.dev/lib")
local checks = require("myproj.checks")

-- after, with { "aliases": { "lib": "./.dev/lib" } } in `.luaurc`
local checks = require("@lib/myproj/checks")
```

`testenv.project()` makes a temporary tree and writes a `.luaurc` into it, a
copy of the project root's file (or the `lib` alias when the root has none),
so `@lib` requires resolve there. A test that builds its tree with
`testenv.tempdir()` and copies or links `.dev` into it loses that file, so
write a `.luaurc` with the `lib` alias above the copy, in the folder that
holds the copied `.dev`:

```json
{ "aliases": { "lib": "./.dev/lib" } }
```

Scripts that a command calls but that are not commands live in
`.dev/helpers/`. dev never lists, completes or runs anything there as a
command. dev never lists `lib`, `helpers` or `help` as a command with
subcommands.

## Project overview

A project that kept its overview in `.dev/topics/overview.md` moves it to
`.dev/help/overview.md`, with the first line `# overview: <summary>`.
`dev help overview` prints dev's overview and then that page, and so does a
command that shows the overview through `@dev/help`'s `topic_text`.

## What changed in v0.1.1

A port from v0.1.0 fixes its tests for these changes in what a command sees.

Some errors are now codes. `@dev/vcs` `backend` and `require` return nil and a
`vcs.Reason`, `no_checkout` or `no_jj`, where v0.1.0 returned a sentence.
`@dev/forge` `resolve` can return the same code as its error. A command that
shows the error calls `require("@dev/command").vcs_sentence(err, root)`, which
turns a code into its sentence and passes any other error through. A command
that printed the error as it came now prints the bare code.

`@dev/fs` `list`, `realpath`, `readlink` and `mktemp` return a third value on
failure, an `fs.Reason` code: `list`, `resolve`, `not_link` or `temp`. `move`
returns the code `exists` when the target is taken, and only nil and the text
for any other failure. The first two values are still nil and the text.

The notes that dev writes for a command's run no longer start with
`dev <name>: `. A Luau error from `run` prints its message alone, and a result
that is no exit code prints `The script returned X, not an exit code.` A usage
error keeps the prefix, `dev <name>: <message>`, then the usage line.

A command that fails to load prints `The command NAME did not load: REASON.`,
with the final period of the reason dropped, where v0.1.0 printed
`dev <name>: <reason>`. A test that pinned an old sentence pins the new one.

## Headless rules

A command runs under CI, in a box and from agents, where no terminal is
attached.

- Take every answer from an argument. Ask only when `ui.context().interactive`
  is true (standard input and output are both terminals).
- `ui.confirm` and `ui.require_terminal` exit 2 with a message that names the
  flag to pass when `interactive` is false. `ui.picker.run` reads `/dev/tty`,
  so guard it the same way.
- Color is on only when the stream is a terminal, `NO_COLOR` is empty or unset
  and `TERM` is not `dumb`. Print plain text and let `dev.ui` decide.
- dev refuses to run any project command as root, and `dev.config` reads no
  file as root.

## Standalone shell

Some scripts run where dev does not exist: a production server, a test sandbox
or GitHub Actions. They stay shell and live in `.dev/standalone/`, a folder dev
never lists or runs.

Line 2 of each script reads `# standalone: runs on <where>, where dev is
absent`, and `<where>` is one of `production server`, `test sandbox` or
`GitHub Actions`. The list is `M.WHERE` in `luau/dev/standalone.luau`, and
widening it is a dev change.

`dev lint` fails on a `.sh` file anywhere else under `.dev` outside
`commands/` and `helpers/`, and on a standalone script with a bad line 2. It
names each file and exits 1.

Adding a file under `.dev/standalone/` is a deliberate choice. `dev board land`
refuses the commit unless the card carries the `standalone-ok` label, and only
the owner adds it. `dev board label` refuses it for an agent, and an agent
files a `needs:human` card instead.

The check is `dev.standalone.land_problem(added, labels)`.

## Running somewhere else

`dev --remote <command>` runs the command's job from the project's pipeline
through `ci`. A project replaces that with `.dev/helpers/remote.luau`, a chunk
that returns `function(run)`. A command that must stay on this machine sets
`remote = false` in its spec.

`dev test --remote` became `dev --remote test`: `--remote` and `--local` go
before the command word. Every word after the command word belongs to the
command, so `dev test --remote` hands `--remote` to `test`.

`dev help remote` has the fields of `run`, the refusals and the `dev.remote`
helper a runner can reuse.

## Testing a command

A project's Luau command tests live in `.dev/tests/NAME_test.luau`. Each file
binds `local testing = require("@dev/testing")`, picks its names on one line
(`local test, eq, ok = testing.test, testing.eq, testing.ok`), registers cases
with `test(name, fn)` and asserts with `eq`, `ok` and `raises`.

The project's `test` command ends with
`return require("@dev/testrun").run(ctx.root)`, so `dev --remote test` runs
these files on ci. Cargo and the project's other suites never see them.

`run` loads the files in sorted order. Each finds `.dev/lib` through the
project's `.luaurc`. It prints `ok - NAME` or `not ok - NAME` with the error,
and returns 1 when a case fails or a file fails to load.

A single file runs with `dev -l .dev/tests/NAME_test.luau`. `dev -l` runs the
file, which finds its modules by the rules above, then runs every
`@dev/testing` case the file registered. It
prints the same `ok` and `not ok` lines and exits 1 when a case fails. A file
that returns a non-zero number exits with it. This is also how a ci step runs
one named project test: the step's command is
`dev -l .dev/tests/NAME_test.luau`, and its exit code is the step's result.

Every word after the file belongs to the file, so `dev -l FILE a b` reaches it
in two places. The global `arg` holds the path at `arg[0]` and the words at
`arg[1]` and `arg[2]`. The chunk's varargs `...` hold the words alone, `a` and
`b`. A word that starts with `-` is passed on like any other.

A project with no `.dev/tests` prints `SKIP .dev/tests (none)` and returns 0.

`@dev/testenv` helps a test drive a command:

- `tempdir()` makes a scratch directory
- `fake(root, name, {code, out, err})` writes an executable `root/bin/NAME`
  that prints `out` and `err`, appends its arguments to `root/bin/NAME.log` as
  one NUL-ended record and exits `code`
- `calls(root, name)` returns one entry per call, a newline in an argument
  kept. A hand-rolled fake that `calls` reads writes each call with
  `printf '%s\0' "$*" >> root/bin/NAME.log`, and `calls` fails on a log that
  holds text with no NUL end
- `command(root, words, opts)` runs the dev binary in
  `root` with `root/bin` first on PATH and `opts.env`, and returns
  `out, code, err`. `opts.stdin` feeds dev text or a `{ file = path }`,
  `opts.unset` removes variables, and `opts.clean_env = true` leaves only PATH
  and `opts.env`. `opts.wrap` lists words that go ahead of the dev binary, as
  `{ "sandbox-exec", "-p", profile }` does, and `code` is then the wrapper's,
  which is dev's when the wrapper execs dev

A test that wraps these helpers types its arguments with `testenv.Fake` and
`testenv.CommandOpts`, which the module exports, in place of a local copy.

`dev.http` does the fetching, so a test cannot stub a download with a fake
`curl`. A `release:` pin or a `script:` source takes a `file://` url with an
absolute path (`file://` plus `root/mirror/tool.tar.gz`), which is copied
through the same sha256 check and unpacking as an https download. A test writes
the archive under its temp directory and points the pin at it.

A test that would stub `@dev/os` or `@dev/command` through
`dev.runtime.loaded` drives the real command with `testenv.command` instead
and fakes the outside tool with `testenv.fake`. The cache is for reading, and
dev does not support writing to it from a test. Here `sync` is a project
command in `root` that runs `git fetch origin`:

```luau
local root = testenv.tempdir()
testenv.fake(root, "git", { code = 0, out = "", err = "" })
local _, code = testenv.command(root, { "sync" }, {})
eq(code, 0)
eq(testenv.calls(root, "git")[1], "fetch origin")
```

### A golden-output harness

dev has no golden or snapshot helper, and `command` cannot set a working
folder. A project that compares a command's output with stored files keeps
that harness as its own library under `.dev/lib`, which a test loads with
`require("@lib/...")`. The harness runs the program through `@dev/os`:

- `capture(argv, opts)` returns `out, code`
- `capture_input(argv, input, opts)` adds standard input
- `capture_timed(argv, secs, opts)` adds a time limit

`opts` takes `cwd` and `env` there. The harness reads the stored file with
`dev.fs.read`, compares it with the output, and registers one `dev.testing`
case per golden file, so each file passes or fails on its own.

## One command before and after

A command that lists targets, first in bash:

```bash
#!/usr/bin/env bash
# hidden
# Print the installable default targets.
set -eo pipefail

for pkg in git nvim zsh; do
    printf '+ %s\n' "$pkg"
done
```

and the same command in Luau:

```luau
local command = require("@dev/command")
local os = require("@dev/os")

return command({
    summary = "Print the installable default targets",
    hidden = true,
    run = function()
        for _, pkg in ipairs({ "git", "nvim", "zsh" }) do
            os.stdout:write("+ ", pkg, "\n")
        end
        return 0
    end,
})
```

The spec refuses an argument or flag the command does not declare with exit 2,
as the bash command did by hand.
