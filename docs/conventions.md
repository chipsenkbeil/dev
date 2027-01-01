# conventions: How dev commands, .dev Lua and CI are written

This page holds the rules for code that runs under dev. It is dev's ratified
convention doc, and it overrides a generic style guide wherever the two differ
on one of these topics. The generic Lua and Rust rules still apply to
everything this page does not name.

The rules bind every repo's `.dev` commands, not only dev's own. The rules for
Rust code that embeds Luau through `mlua` are in the mlua section of the
shared Rust style guide, which every Rust project follows.

## Dev commands

### Output goes through command

A dev Lua command writes its standard output through `command.say(msg)`,
its standard error through `command.note(msg)` and a usage line through
`command.usage_error`. It uses them in place of `print`, `io.write` and
`io.stderr:write`. `command.warn` and `command.error` write the same line at
a warning and an error level. The output of a child process keeps its own path.

Use the helpers:

```lua
command.say("Dev sync pulled two changes.")
command.note("Dev sync has nothing to pull.")
```

Do not write to the streams directly:

```lua
print("Dev sync pulled two changes.")
io.stderr:write("Dev sync has nothing to pull.\n")
```

### Each writer has a level

A line a command writes has a level, and the verbosity flags choose which
levels show. Standard output is the result: it holds the same bytes at `-q`,
at the default and at `-v` through `-vvvv`, and only silence empties it.

| Call | Stream | Level | Shown at |
| --- | --- | --- | --- |
| `command.say` | stdout | result | every verbosity |
| `command.error` | stderr | error | every verbosity |
| `command.die` | stderr | error | every verbosity |
| `command.usage_error` | stderr | error | every verbosity |
| `command.warn` | stderr | warn | the default and `-v` up |
| `command.note` | stderr | info | the default and `-v` up |
| `log.debug` | stderr | debug | `-v` and up |
| `log.trace` | stderr | trace | `-vv` and up |

`command.say` and `command.note` keep their names and their bytes. `die` and
`usage_error` write at the error level, and `warn` and `error` are new. Under
`-q` the warn and info rows are hidden, and silence hides every row.

`-qq`, a second `-q` and `--silent` write no byte on either stream, from dev or
from a child that inherits them, and keep the exit code. They win over `-v`
and `VERBOSE`.

Under `-q` dev holds the newest 40 hidden lines. When the command exits non-zero
and wrote no error line, dev prints them as it ends, after one line that counts
the older ones it dropped. A command that wrote an error line prints that line
alone. A refusal worded through `command.note` is therefore never lost, and it
needs no call site moved onto `command.error`.

### A require binds its module's last path segment

A Luau file binds every `@dev` module to the last segment of its path, as in
`local command = require("@dev/command")`,
`local core = require("@dev/board/core")` and
`local board = require("@dev/cmd/board")`. When the name collides with a
local or a parameter of the file, rename that local (`command` to `cmdline`)
and keep the require plain.

The one exception is `@dev/os`. A file that also calls the built-in `os`
(`os.time`, `os.getenv`) binds it as `dev_os`, and every other file binds it as
`os`. A file that needs two modules with the same last segment binds the nested
one as `parent_last` (`cmd_board` beside `@dev/board`).

A test file binds `local testing = require("@dev/testing")`, picks its names on
one line (`local test, eq, ok = testing.test, testing.eq, testing.ok`) and
calls them bare.

### A command is a spec table

A `.luau` command file declares the command as a spec table and writes no
header comment. The table carries a one-line `summary` and a `group` heading.
The file returns `command({...})`, where
`command = require("@dev/command")` validates the table.

`summary` is the line `dev help` shows and `group` is the heading it lists the
command under. A command without a `group` lands in the project's group. The
other fields, such as `flags`, `args`, `long` and `run`, are in
`dev help commands`.

A command's text names no program, in a comment or in the spec. The one
exception is `summary` and `long`, which `dev help` prints (`long` also in
`--help`): they may name a tool where the tool is the command's contract,
such as `stylua` and `selene` in the `lint` command. Any other tool name
stays out.

Declare the command in the spec:

```luau
--!strict
local command = require("@dev/command")
local types = require("@lib/myproj/types")

return command({
    summary = "Show how the live settings differ from the repo",
    group = "Set up a machine or project",
    run = function(_opts: types.Opts, _args: types.Args, ctx: types.Ctx): number
        return if ctx.root == "" then 1 else 0
    end,
})
```

Do not describe the command in a comment above the code. The spec holds the
description, and `dev help` never reads a comment:

```luau
-- Show how the live settings differ from the repo.
local command = require("@dev/command")
```

### A list flag takes one comma list or repeated uses

A flag whose values are names, ids or words sets `list = true`, so
`--only a,b` and `--only a --only b` mean the same, as in clap. A flag whose
value is free text, such as a sentence, a command line or `COLUMN=LABEL`, sets
`repeatable = true` alone and never splits. A comma may be part of its value.
When a flag could be either, keep it text. `dev help commands` describes the
`list` field.

### File names have no hyphen

A `.dev` command or hidden helper file name has no hyphen (the registry
skips a command file or folder that holds one, and `docs/commands.md` says
what to do instead). A helper uses an underscore after its leading double
underscore. The file `.dev/__run-tests.sh` becomes `.dev/__run_tests.sh`.

## Lua under .dev

A class in a `.dev/lib` file is named after its file. The file
`install_check.lua` exports `install_check.Target`.

### Project checks go in `.dev/project`

A repo that syncs the lint-set templates never edits
`.dev/commands/lint.luau`, `fmt.luau` or `test.luau` (a sync replaces them).
Its own checks go in `.dev/project/lint.luau`, `fmt.luau` and
`test.luau`, each optional. A template command loads its file with
`runtime.dofile` once its own steps have run, and a sync never writes,
merges or reports the file.

Where the Rust set lives in dev, the three scripts are few-line calls such as
`return require("@dev/lintset/rust").lint()`, and the shared steps run from
the dev that the repo's `[dev] min_version` names. A repo whose dev holds the
module needs no template copy of them. This repo's three scripts match the
templates, so a template sync keeps them current. Its ci runs the dev built
from the change, so a new step reaches dev's own lint at once. Each file
returns:

- `lint.luau` returns `(lint, ctx) -> ()`, or a list of checks that each hold a
  `word`, a `category` and such a `run` function. It reports with `lint:fail`
  and runs a tool with `lint:check`, and the template then ends with
  `lint:finish()`. See CONTRIBUTING.md for the two forms.
- `fmt.luau` returns `(ctx) -> number?`, an exit code where `nil` is 0.
- `test.luau` returns `(ctx, args) -> number?`, which runs after nextest and
  also on a filtered run, where `args` holds the words after `--`.

## Public `@dev` modules

### A removal or rename names its callers

A change that removes or renames a public `@dev` module, or a function on
one, searches every repo under `PROJECTS_DIR` for its callers and lists them
in a card note. The search covers `require("@dev/NAME")` and each call of the
function, in `.luau` and `.lua` files and in the synced templates. The commit
that deletes `luau/dev/xdg.luau` in favour of `@dev/dirs` leaves
`require("@dev/xdg")` calls behind in other repos, and their template sync
fails once the release is installed.

When the search finds a caller, the lead tells that repo's lead before the
change lands and before the release that carries it is installed, so the other
repo can move first. A change with no caller says so in the note.

### A new function reaches a `.dev` file only with its release

The `@dev` modules are embedded in the dev binary, while a repo's `.dev` files
load from its working tree. Every repo's `.dev` files therefore run under the
`dev` installed where they run, and on the ci hub that is the release it pins
first on `PATH`.

A `.dev` file uses a new `@dev` function, or a new argument of one, only once
that release carries it. Until then the change keeps the code local to the
file. An extra argument to a Luau function is dropped with no error, and a
missing function dies with `attempt to call a nil value`.

In dev's own repo these files run under the pin: the `.dev/commands` files that
set `remote = false`, every `.dev/helpers` file and the `.dev/lib` modules
they reach. Every command also loads its `require("@dev/NAME")` lines under
the installed dev. The floor types step of `.dev/project/lint.luau` checks them
against the declarations of the `dev` on `PATH`.

Dev's own lint and test jobs run the fresh build, which hides a miss in these
files.

## Rust tests

A test under `tests/*.rs` makes its temp dirs with `assert_fs::TempDir` and
runs dev with `assert_cmd::cargo::cargo_bin_cmd!`, as T-R4 in `TESTING.md`
says.

One test keeps `std::process::Command`:
`output_should_end_dev_with_141_and_no_message_once_the_reader_is_gone` in
`tests/native.rs`. It reads dev's stdout line by line while dev still runs and
then drops the reader, and `assert_cmd::Command` only runs a command to its
end, so it has no way to hand back the child's pipe. Its folder is still a
`TempDir`.

## CI

CI only checks out the repo and runs `dev <command>`. Build steps live in the
project's own commands, never in the workflow. A suite triggers on
`pull_request` for branches and on `push` for trunk and tags only, to run CI
once per commit.

A workflow that follows both rules:

```yaml
on:
  pull_request:
  push:
    branches: [master]
    tags: ["v*"]
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: dev lint
```
