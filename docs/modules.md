# modules: The dev modules a command can require

## dev modules

The native and Luau modules of `dev`, one per item.

## Native modules

The Rust host registers these modules under `@dev/*` before any Luau runs, and
`require("@dev/NAME")` returns them first. A nested module is `@dev/a/b`. The
old dotted form `require("dev.NAME")` is refused with a message that names the
`@dev/` spelling. An expected failure returns `nil,
reason`, and misuse (a wrong argument type) raises `bad argument #N to 'fn'`. An
error a native function raises reaches Luau as userdata, so call `tostring` on
it before string methods. At `-vvv` every native call writes `+ dev.MODULE.FN`
to standard error.

### @dev/runtime

- `load(source, chunkname?, env?)`: compile a chunk, `nil, err` on a syntax
  error. With `env` the chunk runs in that table.
- `dofile(path)`: run a file and return its values, raising on any error.
- `asset(path)`: an embedded file (`luau/dev/...`, `docs/...`, `init/...` or
  `luals/...`) or nil.
- `assets(path)`: the sorted names of the direct children of an embedded
  folder, `{}` for anything else.
- `signatures()`: every registered native function as `{ module, name,
  signature, docs, value }`. A non-function member (`os.Kind`, `fs.Reason`,
  `runtime.exe`) has `value` true and its type as `signature`. A module name
  that starts with an uppercase letter (`Process`, `Writer`, `Reader`, `Lock`)
  names a handle type, whose entries are its fields and methods, and one that
  starts with `_` is internal.
- `luals_meta()`: the LuaLS `---@meta` file text of each native module, keyed
  by file name (`os.lua`), with the handle types in `handles.lua`. It is
  written from the same records as `signatures()`.
- `parse_globals(words)`: read dev's global flags from `words`, the command
  line after the program name, with the code the binary starts with. It
  applies them (`-C`, `--agent`, verbosity) and returns a table shaped like
  `dev.globals`, or nil and the usage message. A `dev -l` script that runs
  `dev.cli.main` on its own words calls it, so it reads the flags exactly as
  the binary does.
- `exe`: the canonical path of the running binary.
- `version`: the release version, which `dev.version` reads.
- `loaded`: the `require` cache, keyed by `@dev/NAME` for a dev module and by
  the file's real path for any other. It is for reading and is no test
  seam. A test that writes to it to replace `@dev/os` or `@dev/command`
  reaches into dev's own requires and breaks when dev reorders them (see
  "Testing a command" in `dev help porting`).

### @dev/globals

A table of the parsed global flags: `args`, `after`, `dashed`, `remote`,
`detach`, `priority`, `job_timeout`, `local_flag`, `env_local`, `conflict`,
`level`, `quiet`, `silent`, `stripped` and `agent`. `dev.cli.main` receives it.

### @dev/log

- `error(msg)`, `warn(msg)`, `info(msg)`, `debug(msg)` and `trace(msg)`: write
  `msg` to standard error with the level's prefix, when the level shows.
- `line(level, msg)`: the same with no prefix, which is how `command.note`,
  `command.warn` and `command.error` write. Under `-q` a line of the info or
  warn level is held, and dev prints the newest 40 when it ends non-zero with
  no error line written.
- `enabled(level)`, `verbosity()`, `retake(indexes)` and `xtrace()`: read the
  level that shows, the verbosity and quiet, and whether `.sh` runs under
  `bash -x`. Nothing shows when dev is silent.

### @dev/os

- `getenv(name)`, `setenv(name, value?)` (nil unsets) and `vars()`.
- `name()` is `Darwin`, `Linux` or `Windows`. `arch()`, `getpid()`, `getuid()`
  and `isatty(fd)`.
- `nap(secs)`, `monotonic()` and `random_bytes(n)`.
- `append_path(dirs)`, `which(name)`, `quote(arg)`, `command(argv)` and
  `kind_of(mode)`.
- `which(name)` returns the absolute path of the program on `PATH`, or `nil`.
  It reads `PATH` and `PATHEXT` as `getenv` does, the overlay of `setenv`
  first and then dev's own environment. On Windows it tries each extension of
  `PATHEXT`, so `git` finds `git.exe`, and `.COM;.EXE;.BAT;.CMD` is the list
  when `PATHEXT` is unset. Off Windows no extension is tried. A `PATH` that
  `setenv` removed finds only a name with a slash.
- `defaults = { env, unset, show }`, read at every spawn. `show` echoes each
  command to standard error and never silences the `-vv` spawn log, which
  records every spawn.
- `run(argv, opts)` returns the exit code, and `capture(argv, opts)` returns
  `out, code`. `capture_input(argv, input, opts)` and `capture_timed(argv,
  secs, opts)` add standard input and a time limit.
- The `opts` table of `run`, `capture`, `capture_input`, `capture_timed`, `exec`
  and `spawn` takes these fields: `env` (variables to set over dev's own,
  each name a letter or underscore followed by letters, digits and
  underscores), `unset` (variable names to remove, any name `setenv` takes,
  so one with a `%` or a space works but an empty one or one with `=` or a
  NUL byte raises), `cwd` (the folder to run in), `stdin`
  (`"null"` for /dev/null, `{ file = path }` to read that file, or `"pipe"`
  for `spawn`), `stdout` and `stderr` (`"null"`, `"inherit"` or a file path,
  and `"pipe"` on `stdout` for `spawn`). A `stdin` file that cannot be opened
  ends the run like a command that cannot start.
  `capture_input` and `capture_timed` take neither `stdin` nor `stdout`, and
  `capture_timed` adds `input` (text for its standard input) and `merge`.
  `stderr = "stdout"` merges standard error into standard output. A path in
  `stdout` or `stderr` is opened for append and created when missing, so an
  existing file keeps its content, and a caller that wants a fresh file makes
  it first with `dev.fs.mktemp`.
- `os.RunOpts` is the type of the shared `opts` of `run`, `capture` and
  `exec`, and `os.SpawnOpts` adds `detach` for `spawn`. A repo imports them
  with `local os = require("@dev/os")` and writes `os.RunOpts` in place of a
  copy of the table, which breaks whenever dev adds a field.
- `exec(argv, opts)` replaces dev and returns only on failure. Once a call has
  failed, later calls run the command as a child and exit with its status.
- `spawn(argv, opts)` starts a child without waiting and returns a process
  with `pid`, `wait(secs?)`, `kill(sig)` and `lines()`. `opts.detach` starts a
  new session that outlives dev. The child leads its own process group, so a
  terminal's Ctrl-C reaches dev and not the child, and `kill(sig)` signals the
  child's whole group. Without `detach`, dev stops every spawned child that is
  still running when it exits, with TERM and then KILL after a short wait.
  - `stdout = "pipe"` makes `lines()` return an iterator over the child's
    output, each line without its newline. It returns `nil` once the child
    closes its output, and a last line with no newline still comes back. A
    caller sees a line while the child still runs. A file named `pipe` is
    written as `./pipe`.
  - `stdin = "pipe"` gives the process a `stdin` handle. `stdin:write(...)`
    takes strings and numbers and returns the handle. `stdin:close()` gives
    the child the end of its input. Closing twice does nothing.
  - A write to a child that exited, or after `close`, returns `nil` and the
    reason, and never ends dev with SIGPIPE. Only `spawn` takes `"pipe"` for
    `stdin` and `stdout`. `run`, `capture` and `exec` raise "cannot pipe stdin
    or stdout, only spawn can" for it. Output that `lines()` has not read stays
    in memory, so a child never blocks on a slow reader.
  - A SIGINT, SIGTERM or SIGHUP to dev while `lines()` waits or `write` waits
    on a full pipe stops the wait and ends dev with the signal's status, 130
    for SIGINT, after it stopped the child as above.
- `pipe(from, to, opts?)` runs two argv lists with the standard output of
  `from` feeding the standard input of `to` through dev, and returns the exit
  code of each, `from` first. `opts` takes `env`, `unset`, `cwd` and `stderr`,
  which apply to both commands, and `progress`, a `@dev/progress` handle that
  dev updates with the running byte count as the bytes pass. It updates the
  handle at most ten times a second and once more at the end, so the final
  count is the number of bytes passed. A `progress` that is not a handle
  raises, and so does a handle that already finished. `stdin` and `stdout`
  raise, since the pipe owns them. A thread reads the pipe into a bounded
  queue, so a slow `to` holds `from` back, and dev feeds `progress` on the
  calling thread. When `to` exits first or cannot start, dev closes the pipe
  and gives `from` one second to end, which one that keeps writing does at its
  next write (141 on Unix, a SIGPIPE). Then dev sends TERM to `from` alone
  (143 on Unix) and KILL a second later (137), and waits for both. Processes
  that `from` started keep running, and the bytes `to` cannot take are dropped
  and not counted. A command that cannot start gives 127 or 126, and the other
  one still runs against an empty pipe.
- A SIGINT, SIGTERM or SIGHUP to dev reaches these children:
  - A `run`, `capture` or `capture_input` child shares dev's process group. It
    gets SIGTERM always. It gets SIGINT or SIGHUP when another process sends
    it to dev's pid alone, such as `kill -INT PID`. A terminal's Ctrl-C or
    hangup already reaches it through the group, so dev adds no second copy.
    dev tells the two apart by the sender pid in the signal's siginfo. On
    macOS a pty reports the process that holds its master as the sender, not
    pid 0 as Linux does. dev there treats the parent of its session leader as
    the terminal when its group is in the foreground of a tty, so a Ctrl-C
    still counts as the terminal's and not as another process's.
    A signal that another process sends to dev's whole group reaches it twice.
  - Both `pipe` children share dev's process group, and a signal that dev
    forwards goes to `to`. Once `to` ends, the pipe closes, and `from` ends at
    its next write or after the TERM that dev then sends to it alone.
  - A `capture_timed` child joins a group that a watcher process leads, and
    dev signals that whole group with the same signal. The child is not its
    group's leader, so `kill -- -$$` in it finds no group.
  - A `spawn` child is not a foreground child. It is stopped with SIGTERM when
    dev exits, except with `opts.detach`, which outlives dev.
  - SIGKILL to dev runs no cleanup and reaches no child. A caller kills dev's
    process group instead.
- On Windows there are no process groups and no POSIX signals:
  - A child never leads a group, so `group` has no effect, and dev installs no
    handler. A Ctrl-C reaches dev and every process on the console alike, so dev
    forwards nothing. It ends with the console's own status instead of 130 and
    runs no `on_exit` cleanup.
  - INT, TERM and HUP are not delivered. `kill(sig)` on a spawned process and
    the TERM that stops a timed command end the process itself, which is KILL,
    and any other signal returns `false`. The processes that child started stay
    running. `capture_timed` starts no watcher, so a child outlives a dev that
    died, and after a timeout or an interrupt it stops reading output at once,
    since a surviving grandchild may keep the pipe open.
  - `by_name` knows HUP, INT, QUIT, KILL and TERM only. `run` and `capture`
    report an exit code as it is, never 128 plus a signal.
  - The null device is `NUL`.
- `stdout` and `stderr` with `write`, `flush` and `seek`, and `stdin` with
  `read` and `seek`. `stream:seek(whence?, offset?)` takes `"set"`, `"cur"` (the
  default) or `"end"` and an offset (default 0), and returns the new offset like
  Lua's `file:seek`. On a pipe or a terminal it returns `nil` and the message.
  A seek on `stdin` drops the input dev read ahead, so the next `read` starts
  at the new offset. The Luau signature is `(self: Reader | Writer, whence:
  string?, offset: number?) -> (number?, string?)`.
- `exit(code?)`, `on_exit(fn)`, `run_cleanups()`, `interrupt_code()`,
  `SIGNAL_EXIT_BASE` (128) and `EXEC_FAILED` (126).

### @dev/fs

- `exists`, `is_dir`, `is_file`, `is_link` and `is_exec` test a path.
- `read(path)`, `write(path, text, { mode?, atomic? })` (`mode` is a decimal
  integer such as `493` for 0755, written `tonumber("755", 8)` in Luau, and
  applies to the new file) and
  `append(path, text)`.
- `mkdir`, `remove`, `move`, `list`, `stat`, `realpath`, `readlink`, `mktemp`,
  `symlink`, `hardlink(target, link)` and `chmod(path, mode)`.
- `join`, `dirname` and `basename` build and split paths.
- On Windows:
  - `/` and `\` both separate parts. A drive root (`C:\` or `C:/`), a share
    root (`\\srv\share`, with or without its last separator) and a lone
    separator stay whole, and a root is its own `dirname` and `basename`, as
    `/` is on Unix.
  - `dirname` of `C:\a\b` is `C:\a`, of `C:\a` is `C:\`, of `C:/a` is `C:/`, of
    `\\srv\share\a` is `\\srv\share\` and of `C:a` is `C:`. `basename` of
    `C:\a\b\` is `b`, of `C:a` is `a` and of `\\srv\share\a` is `a`.
  - `join` puts `/` between parts and turns each run of separators into its
    first character, except a leading pair, which marks a share and stays.
    `join("//srv/share", "x")` is `//srv/share/x`, `join("C:\a\", "b")` is
    `C:\a\b` and `join("C:/a/", "/b")` is `C:/a/b`. A pair of separators that
    `join` makes itself, as in `join("/", "x")`, collapses to one. `join` keeps
    `/`, which Win32 file calls take, and the `.sh` commands run through bash
    break on an unquoted `\`.
  - A path starting `\\?\` or `\\.\` is not handled by these three.
  - Every other system reads `\` as an ordinary character and keeps the
    results it always gave.
  - `symlink`, and the link copy of a `move` across volumes, fail with error
    1314 when the account lacks the privilege to make a link. The reason keeps
    the link path in front and says that making a symbolic link needs
    Developer Mode or an administrator shell. Every other error keeps the
    system text.
- `open_nofollow`, `fstat`, `read_fd` and `close` read a file without
  following a link.
- `Kind` names the kinds of a path.
- `Reason` names why `move`, `list`, `realpath`, `readlink` and `mktemp` failed:
  `EXISTS`, `LIST`, `RESOLVE`, `NOT_LINK` and `TEMP`. A failure returns nil, the
  text and the reason, so a caller matches the reason and writes its own
  sentence.

### @dev/link

Links a package of files into a target folder, as GNU stow does.

- `plan(package_dir, target_dir)` changes nothing and returns `{ steps }` in
  the order they apply, or `nil, reason`. A step has a `kind` (`mkdir`, `link`
  or `unlink`), a `path` and, for a link, `to`, the text the link holds.
- `link(plan)` runs the steps in order and returns `true`. It stops at the
  first step that fails and returns `nil` and a reason that starts with that
  step's path.
- `unlink(package_dir, target_dir)` removes the links that belong to the
  package, then folds folders back, and returns `true` or `nil, reason`. It
  removes no real file, and no real folder except one it folds into a link.
- The packages are the folders beside `package_dir`, as in `stow -d`.
- Fold: a path with nothing at it gets one link to the package entry, a folder
  too. A real folder in the target that the package also has as a folder is
  walked into. A link already there that points at the package entry plans
  nothing, so linking twice plans no step.
- Unfold: where the target holds a link into a folder of another package and
  this package has a folder of that name, plan removes that link and makes a
  real folder in its place. The folder links each entry of both packages, and
  a folder that both hold below it unfolds the same way.
- Refold: after `unlink` removes a package's links from a folder, a folder
  below the target whose entries are all links that resolve into one folder of
  another package becomes one link to that folder. It folds the deepest
  folders first.
- Ownership: a link belongs to a package when its own text, read from its real
  folder, names a path inside that package. A link stored in a package is
  linked as one entry, never followed or walked into, and belongs to that
  package, not to the package it points into. Unfolding never reaches into
  such a link either, so a link to it is an entry in the way.
- A link holds a path relative to its folder, worked out from the real paths
  of both ends, so a target reached through a link resolves.
- Any other entry in the way, such as a real file, a link to somewhere else or
  a link into a package that has no folder to unfold, makes `plan` return `nil`
  and a reason that names its path.

### @dev/lock

- `lock(path, { shared?, timeout?, mode? })` waits for a file lock and returns
  a handle.
- `try_lock(path, opts)` returns at once.
- `handle:release()` frees the lock. A lock also frees when its handle is
  collected or its process ends, a killed one included, so a second process
  then takes it.
- A refused `try_lock` and a `lock` that reaches its timeout return `nil` and a
  reason.

### @dev/hash

- `sha256(text)` returns the hex digest.
- `sha256_file(path)` returns it for a file, or `nil, reason`.

### @dev/secret

- `get(ref, opts?)` returns the secret a reference names, or `nil, reason`.
  `opts` is `{ prompt?, timeout? }`, which only a `pass:` reference reads. With
  `prompt = false`, gpg runs with `--pinentry-mode error`, so a key whose
  passphrase the agent lacks fails at once with gpg's own stderr as the reason.
  `prompt` defaults to true. With `timeout = N`, a gpg still running after `N`
  seconds is killed and the reason is `gpg did not finish within N seconds`.
  `timeout` is a finite number, 0 or more, and defaults to no bound. A bad
  `timeout` raises an argument error for every reference. The `env:`, `file:`,
  `sops:`, `age:` and `keychain:` references ignore both options.
- `set(ref, value)` stores a secret, or returns `nil, reason`.
- A reference is `PREFIX:REST`, and the prefix names the store: `pass:`,
  `keychain:`, `age:`, `env:`, `file:` or `sops:`. `env:NAME` reads the variable
  `NAME`, and `set` refuses on it. A variable set to a value that is not UTF-8
  returns a reason that names `NAME` and says so, never the value.
- `file:/ABSOLUTE/PATH` reads a file another tool provisioned, such as the
  token `devbox-inject` writes at mode 0400. `get` drops one trailing newline
  and refuses a relative path, a missing or empty file, and a file with any
  group or other permission bit, so 0400 and 0600 pass. `set` refuses on it,
  saying the reference is read-only. A reason names the path and never the
  value.
- `sops:PATH#KEY` reads the key `KEY` of a file that `sops` encrypted, with
  `sops decrypt --extract` on the whole file and no smaller copy. `PATH` is
  absolute or starts with `~/`, and `KEY` holds no quote or backslash. `get`
  drops one trailing newline and refuses an empty part, any other path, a
  missing file, a missing sops, a missing key and a failed decrypt, and a
  missing key says the checkout may predate the key. `set` refuses on it,
  saying the reference is read-only. A reason names the reference and never the
  value.
- `age:NAME` keeps one file per entry in a store that dev owns and lays out
  like passage, under the data folder `dev.dirs.data` returns:
  `secret/store/NAME.age`, where `NAME` may hold `/` folders, and
  `secret/identities`, an x25519 identity file the age tool can read. `set`
  encrypts to the recipients in the nearest `.age-recipients` file, from the
  entry's folder up to `secret/store`, and to the identity's own recipient when
  there is none. The first `set` creates the identity file with mode 0600 and
  the folders with mode 0700. `get` and `set` refuse an identity file that
  group or others can read, naming its mode, and a `NAME` that is empty,
  absolute or holds a `..` segment. A missing entry returns a reason that
  names it.
- `keychain:SERVICE/ACCOUNT` keeps the secret in the store the platform comes
  with, split on the first `/`, and refuses an empty `SERVICE` or `ACCOUNT`.
  macOS uses the Keychain, Windows the Credential Manager, and Linux the
  Secret Service on the session bus. Any other platform, FreeBSD included,
  returns a reason that the backend is not available there. `get` returns
  `nil` and a reason that names the reference for a missing entry. When the
  store cannot be reached, such as on Linux with no session bus or no Secret
  Service on it, the reason is a sentence that names the store, not the
  system's own error.
- `pass:NAME` reads the password store itself and runs the `gpg` on the `PATH`
  directly, never the `pass` script. The store is `PASSWORD_STORE_DIR` when set
  and not empty, else `~/.password-store`, and `NAME` names `NAME.gpg` in it.
  `get` returns the first line of the decrypted entry. A missing entry returns
  a reason that names it, and a `gpg` that exits non-zero returns its own
  stderr, trimmed, as the reason. `set` encrypts to the recipients in the
  nearest `.gpg-id` file, one per line, from the entry's folder up to the store
  root, and renames the result over `NAME.gpg`. It refuses with a reason that
  names the store root when no `.gpg-id` exists. Both refuse a `NAME` that is
  empty, absolute or holds a `..` segment.
- A reason never holds a secret value or the text of a reference with an
  unknown prefix.

### @dev/http

- `request{ method, url, headers?, body?, file?, timeout?, connect_timeout? }`
  returns `{ status, headers, body }`, or `nil, reason, kind`. A non-2xx status
  is a normal result. `kind` is `resolve`, `connect`, `timeout`, `tls` or
  `other`.
- `download{ url, path, headers?, timeout?, progress? }` returns `{ status,
  headers }` or `nil, reason, kind`. A `file://` url with an absolute path is
  copied with status 200 and no headers, and `progress` is called as for a
  fetch. `progress` is a function `(done, total?)` or a `@dev/progress`
  handle, which gets the count and learns the total when it has none. Any
  other value raises.

### @dev/json

- `decode(text)` and `encode(value)`.
- `null` is the null sentinel, `object()` makes an object, and `is_object` and
  `present` test values.

### @dev/toml

- `parse(text)` returns a tree, or `nil, "LINE: reason"`.
- `set(text, key, value)` sets a dotted key, and `SetRefusal` names why it
  refuses.
- `encode(tree)` writes a tree as TOML.

### @dev/regex

- `compile(pattern)` returns a handle, or `nil, reason` when the pattern does
  not compile. The reason names the byte of a syntax error, as `invalid
  pattern at byte N: ...`. A compiled pattern is cached by its text, so
  compiling it again costs a lookup.
- The syntax is the Rust regex crate's: alternation, counted repetition and
  Unicode classes work, and look-around and backreferences do not.
- `handle:is_match(text)` tells whether the pattern matches anywhere.
- `handle:find(text)` returns the 1-based first and last byte of the first
  match, or `nil, nil`.
- `handle:captures(text)` returns the first match as a table, or `nil`. Key 0
  is the whole match, each group that took part is under its number, and each
  named group is also under its name.
- `handle:gmatch(text)` returns an iterator over every match, each a table as
  `captures` gives.
- `handle:replace(text, with, limit?)` replaces every match, or the first
  `limit`. `with` is a template that writes `$1` or `${name}` for a group and
  `$$` for a dollar sign, or a function that gets the match table and returns
  the string to write.
- `text` must be valid UTF-8, and any other string raises.

### @dev/diff

- `unified(old, new, opts?)` returns the unified diff of two texts, line for
  line what `diff -u` writes, or `""` when they are equal. `opts.context` is
  the lines of context around a change (3 by default), and `opts.old_label`
  and `opts.new_label` name the files on the `---` and `+++` lines (`a` and
  `b` by default). The label lines carry no timestamp.
- `hunks(old, new)` returns the same diff as a list of hunks, with 3 lines of
  context, or `{}` when the texts are equal. A hunk holds `old_start`,
  `old_len`, `new_start`, `new_len` and `lines`, as the `@@` line numbers
  them, and each line has a `kind` (`context`, `delete` or `insert`) and its
  `text` with the line ending.
- Both texts must be valid UTF-8, and any other string raises.

### @dev/selene

- `check(root, files, opts?)` lints Lua files with the selene rules built
  into dev, and needs no selene binary. It returns a list of findings, empty
  when the files are clean, or `nil` and one line that names the config, std
  file or source file that did not load.
- Each path in `files` is read from `root` and is the `file` of its findings.
  `opts.config` is the path of the config file under `root`, and a missing
  file there fails. With no `opts.config`, the config is `selene.toml` under
  `root`, and when that file is missing the defaults apply, which is the
  `lua51` std.
- A finding is a table with `file`, `line` and `column`, which are 1-based and
  count the column in characters, `rule`, the name of the rule, and `message`.
  A file that does not parse is one finding with the rule `parse_error`.
  Every finding counts, warnings included, and a rule the config sets to
  `allow` reports nothing. The config's `exclude` does not apply, so every
  listed file is checked.
- `std` in the config may join parts with `+`, and the first part is extended
  with each later one. A part is read from `NAME.yml` or `NAME.yaml` in the
  config's folder before the built-in names `lua51`, `lua52`, `lua53` and
  `luau`. A file with a `base` extends itself with that std, so its own
  globals win and a global it marks `removed: true` is undefined. A `base`
  chain that names a std twice fails.
- The `roblox` std, the old TOML std files and std files outside the config's
  folder are not read, and each fails as a std with no file.

### @dev/stylua

- `format(source, config?)` formats Lua or Luau source with the StyLua
  formatter built into dev, and needs no stylua binary. It returns the
  formatted text. `config` is the text of a `stylua.toml`, read as the stylua
  tool reads it, and a missing `config` means the StyLua defaults. The call
  reads no file, so the caller finds and reads the config.
- A failure returns nil, one line that says what failed and a reason. A config
  that StyLua refuses, such as an unknown key or a value it does not take,
  returns `Reason.CONFIG`. Source that does not parse returns `Reason.SYNTAX`,
  and the line holds the position and the parse error. A caller matches the
  reason and writes its own sentence.
- The syntax is the config's `syntax` key, which is `All` when missing, so a
  `.lua` and a `.luau` file both parse. Add `syntax = "Luau"` for source where
  Luau and Lua 5.2 or 5.3 syntax overlap. The versions `Lua51`, `Lua52`,
  `Lua53`, `Lua54`, `Luau`, `LuaJIT` and `CfxLua` are built in.
- The output is not parsed again to compare it with the input.

### @dev/tokens

- `equal(kind, old, new)` tells whether two sources have the same significant
  tokens. `kind` is `rust` or `luau`, and any other kind raises. It returns
  `true`, or `false` and a one-line reason: the first token that differs, or
  the source that does not parse. A source that does not parse is never equal
  to anything.
- A plain comment, a blank line and spacing are not significant, so a change
  that touches only those compares equal. Rust is read by `proc-macro2`, which
  turns a doc comment into a `doc` attribute, so a change of a doc comment, a
  string or any code token compares unequal.
- Luau is read by `full_moon`. A `--!` hot comment, a `selene:` or `stylua:`
  directive, in a line or a block comment, and a `---` doc comment stay
  significant, and a tool reads each of them.
- The call reads no file, and both texts must be valid UTF-8.

### @dev/fuzzy

- `rank(query, candidates)` returns the candidates that match `query`, best
  match first, as a list of tables. Each holds `index`, the 1-based place of the
  candidate in `candidates`, `score`, where higher is better, and `positions`,
  the 1-based matched characters of the candidate in ascending order. A
  character is a Unicode code point.
- Each space-separated word of the query must match as a subsequence of the
  candidate, with gaps allowed, and a match that starts a word or runs
  unbroken scores higher. A word of lowercase letters ignores case, and a word
  with an uppercase letter matches case for case. The only special character
  is a backslash before a space, which keeps the space inside its word.
- A query with no word matches every candidate, in list order and with no
  positions. Candidates with the same score keep their list order.
- The query and every candidate must be valid UTF-8, and any other string
  raises.
- The matcher is the `nucleo-matcher` crate.

### @dev/glob

- `compile(globs)` returns a matcher for a list of globs, or `nil, reason`
  naming the glob it refuses. A glob with no `/` matches a name at any depth,
  so `*.lua` matches `a.lua` and `x/y/a.lua`. A glob with a `/` matches the
  whole path from the root, where `*` stays inside one folder and `**` crosses
  folders, as in `src/**/*.rs`.
- `matcher:is_match(path)` tells whether a `/` separated path matches any of
  the globs. A matcher of no globs matches nothing.
- `walk(root, opts?)` lists the files under `root` as paths relative to it,
  written with `/` and sorted bytewise, or returns `nil, reason` when `root` is
  no folder or a glob is invalid. A link and a folder are never listed. A
  file whose path is not valid UTF-8 and an entry it cannot read are skipped.
  A link as `root` is followed.
- `opts.hidden` lists hidden files and folders when true (false by default).
- `opts.gitignore` skips what the `.gitignore` files under `root` exclude
  (true by default). It reads no `.gitignore` above `root`, no global ignore
  file and no `.ignore` file, and it needs no `.git` folder.
- `opts.max_depth` is the deepest level to list, where 1 is the entries of
  `root` itself. There is no limit by default.
- `opts.include` is a list of globs, and a file must match one. A missing or
  empty list lists every file.
- `opts.exclude` is a list of globs, and a file or folder that matches one is
  skipped, a folder with all it holds.

### @dev/dirs

- `home()`, `config()`, `data()`, `cache()` and `state()` return the folder
  of that name for this user. `runtime()` returns the runtime folder, or nil
  when the platform has none.
- On Linux and macOS an absolute `XDG_CONFIG_HOME`, `XDG_DATA_HOME`,
  `XDG_CACHE_HOME`, `XDG_STATE_HOME` or `XDG_RUNTIME_DIR` names its folder as
  given. A relative or empty value is ignored, and the folder is then
  `$HOME/.config`, `.local/share`, `.cache` or `.local/state`. `runtime()` is
  nil without `XDG_RUNTIME_DIR`. An empty `HOME` falls back to the account's
  home folder.
- The variables are read through `dev.os`, so `dev.os.setenv` moves them.
- On Windows the folders are the Known Folders of the account: `config()` and
  `data()` are AppData, `cache()` and `state()` are the local AppData, and
  `runtime()` is nil.

### @dev/sys

- `os_name()` and `os_version()` return the OS name and version, or nil when
  the system does not say.
- `cpu_count()` returns the logical CPUs.
- `total_memory()` and `free_memory()` return bytes. Free memory is what a
  new program can use without swapping.
- `hostname()` returns the host's name.
- `processes_in(dir)` returns the processes whose working folder is `dir` or
  under it, each as `{ pid, command }`. `dir` is a real path. A process that
  dev may not inspect is left out.

### @dev/archive

- `list(path, opts?)` returns the entries of an archive in order, or `nil,
  reason`. An entry is a table of `path` as the archive wrote it, `kind`
  (`"file"`, `"dir"`, `"link"`, `"hardlink"` or `"other"`), `size`, `mode` (nil
  when the archive records none) and `target` (what a link points to).
- `extract(path, dest, opts?)` unpacks into `dest`, which it makes when it is
  missing, and returns `true` or `nil, reason`.
- `create(path, root)` packs the files, folders and links below `root` into a
  new archive and returns `true` or `nil, reason`. The paths are relative to
  `root` and sorted, no time is written, and a link is stored as a link, so the
  same tree packs to the same bytes. A failed create leaves no archive behind,
  and an archive inside `root` is refused.
- The ending of `path` picks the format: `.tar`, `.tar.gz` or `.tgz`,
  `.tar.xz` or `.txz`, and `.zip`. `opts.format` (`"tar"`, `"tar.gz"`,
  `"tar.xz"` or `"zip"`) names it for a file whose name gives none, such as a
  download. `list` and `extract` read all of them, and `create` writes every one
  but `.tar.xz` and `.txz`. zstd and bzip2 are not supported.
- `opts.strip_components` of `extract` drops that many leading folders from
  every path, as `tar --strip-components` does. An entry left with no name is
  skipped.
- `extract` keeps the permission bits `0o777` of a file and writes the folders
  it makes with at least `0o700`, so setuid, setgid and sticky bits never
  survive. Links are made on Unix only, and a link on another system is an
  error.
- `extract` refuses an entry with a reason that names it when its path is
  absolute (`/x`, `\x` or `C:`), holds `..`, a NUL byte or a name with a colon,
  or is a device or another special file. `/` and `\` both separate names, and
  `..` is checked before `strip_components` drops folders.
- A link target must be relative and may start with `..` names, never more than
  the link has folders above it, and then holds only names. A hard link names a
  plain file in the archive under the same rules as an entry. A path that
  walks into a link leading out of `dest` is refused too.
- `extract` stops at the first refused entry and leaves what it wrote before,
  so unpack into a folder you can throw away.

### @dev/time

- A time is a table of `seconds` since the Unix epoch, `nanos` past them and
  `offset`, the seconds east of UTC it is shown at.
- `now()` returns the current time, shown in UTC.
- `parse(text)` reads an RFC 3339 stamp, keeping the offset it carries, or
  returns `nil, reason` when the text is no stamp or has no offset.
- `format(time, zone?)` writes a time as RFC 3339, with `Z` for a zero offset.
  It writes the time's own offset, or the offset `zone` has at that instant
  when one is given, as `UTC` or an IANA name such as `America/New_York`.
- `convert(time, zone)` returns the same instant shown at the offset `zone`
  has then.
- `add(time, seconds)` and `sub(time, seconds)` move a time later or earlier
  and keep its offset.
- `duration(text)` returns the seconds of a span: whole seconds, or units such
  as `90s`, `15m`, `2h` and `1h30m`. These are the forms `--job-timeout` takes.
- Every function but `now` returns `nil, reason` when it fails.

### @dev/semver

- `parse(text)` returns `{ major, minor, patch, pre?, build? }` for a version
  such as `1.2.3-rc.1+build.5`, or `nil, reason`. The version needs all three
  numbers, and a number with a leading zero is refused.
- `compare(a, b)` returns -1 when `a` is older than `b`, 0 when they match and
  1 when `a` is newer, or `nil, reason`. It follows the semver rules: numbers
  compare as numbers, a pre-release comes before its release, and build
  metadata is ignored.
- `satisfies(version, range)` returns whether the version meets a range, or
  `nil, reason`. A range is the Cargo form: `^1.2`, `~1.2.3`, `>=1.2, <1.5` or
  `1.*`. A pre-release version meets a range only when the range names a
  pre-release of the same `MAJOR.MINOR.PATCH`.

### @dev/base64

- `encode(data)` writes bytes in the standard alphabet, padded with `=`, and
  `decode(text)` reads it back, or returns `nil, reason`. `decode` wants the
  padding.
- `encode_url(data)` writes the URL-safe alphabet (`-` and `_`) with no
  padding, and `decode_url(text)` reads it, with the padding or without.
- The data is any string, a NUL byte included. Text outside the alphabet is
  refused, and so is the other alphabet.

### @dev/uuid

- `v4()` returns a random version 4 id and `v7()` a version 7 id, as 36
  lowercase characters in the `8-4-4-4-12` form.
- A version 7 id starts with the millisecond it was made in, so ids made a
  millisecond apart sort in the order they were made.

### @dev/manifest

- `parse(text)` reads a tools manifest, and `column` and `select` read one
  column of a row and pick the rows.
- `parse` returns `nil` and a reason when a row has another number of cells
  than the header or the header names a column twice. The reason names the
  1-based line and both counts, or the repeated column.

### @dev/markdown

- `parse(source)` reads Markdown with tables switched on and returns its
  events in document order, as a list of tables. No other extension is
  switched on.
- Every event has a `kind`: `start` and `end` for a construct, `text`, `code`
  for an inline code span, `html` for raw HTML in a block or a line,
  `soft_break`, `hard_break` and `rule`.
- A `start` or `end` event has a `tag` naming the construct: `paragraph`,
  `heading`, `blockquote`, `code_block`, `html_block`, `list`, `item`,
  `emphasis`, `strong`, `link`, `image`, `table`, `table_head`, `table_row` or
  `table_cell`. The `table_head` holds its cells directly, with no row.
- A `text`, `code` or `html` event has its `text`. A fenced `code_block` text
  arrives a line at a time, each with its line ending.
- A `heading` start has its `level`, 1 for `#`. A `list` start has `first`, the
  number an ordered list counts from, and none for a bullet list. A fenced
  `code_block` start has `lang`, the first word of its info string. A `link`
  or `image` start has `url`. A `table` start has `align`, one of `none`,
  `left`, `center` or `right` for each column.
- An `item` start has `spaced`, true when a blank line comes right before the
  item in the source. A tight list item holds its text with no `paragraph`
  around it.
- The text must be valid UTF-8, and any other string raises.

### @dev/term

- `TTY_PATH`, `DEFAULT_COLS` and `Key`.
- `raw`, `silent`, `open_tty` and `close` manage raw mode, which is always
  restored.
- `size()` and `decode` and `read_key` read the screen and the keys.
- `page(text, opts)` shows text in the built-in pager and returns whether it
  did. `move_to(row, col)`, `clear()` and `alt_screen(on)` move the cursor and
  switch the screen.
- Windows has no pty and no `/dev/tty`. Every child inherits the console.
  `TTY_PATH` is `CONOUT$`, and `open_tty()` opens it, so a handle's number is
  made up. It returns `nil` and a reason when dev has no console. `silent`
  leaves the echo on. `page` has no built-in pager there: it runs `opts.pager`
  or `$PAGER` when one is set, and prints the text otherwise.

### @dev/progress

- `start(label, opts?)` returns a handle, where `opts` is `{ total: number?,
  unit: ("bytes" | "items")? }` and the unit defaults to `items`. One step is
  live at a time, and a second `start` raises until the first handle
  finishes.
- `handle:update(done)` sets the count and `handle:add(n)` adds to it.
  `handle:detail(line)` sets the newest detail, a line about what the step is
  doing now. `handle:finish(note?)` ends the step as done and
  `handle:fail(note?)` ends it as failed. Every method raises on a handle
  that already ended. A handle collected before it ends takes its line off the
  screen and prints no ending.
- A count of bytes shows as B, KiB, MiB or GiB, and a count of items as a
  plain number.
- A step with no count, with no total and nothing counted yet, shows a
  spinner, its label and the elapsed time. A step with a count shows the bar
  or the rate instead.
- A live step on a terminal also redraws on a timer, ten times a second, so
  a step that stops counting still shows its spinner turn and time passing.
  The timer stops when the step ends and when dev exits, and writes nothing
  after the ending. Off a terminal no timer runs.
- A step keeps its newest ten details, each cut to one line, for its failed
  ending.

On a terminal (standard error is a terminal and `TERM` is not `dumb`) the
step is one line on standard error, redrawn in place at most ten times a
second and cut to the terminal width, with the newest detail on a second
line under it once there is one. A step with no count holds a spinner, the
label and the elapsed time:

```
⠋ copy  2s
fetching the index
```

A step with a count holds the label, a 20 cell bar, the percent, the count
over the total, the mean rate, the elapsed time and the ETA. Without a total
it holds the label, the count, the rate and the elapsed time:

```
copy  [#####...............]  25%  1.0 GiB/4.0 GiB  512.0 MiB/s  2s  ETA 6s
```

Both lines are gone before the one ending. `finish` leaves a line that holds
the count, the elapsed time, the mean rate and the note, and a step with no
count leaves `LABEL: done in TIME` and the note:

```
copy: 4.0 GiB in 8s, mean 512.0 MiB/s - copied
work: done in 8s - copied
```

`fail` leaves a failed line with the elapsed time and the note, then the
newest details the step kept, ten at most, one to a line:

```
work: failed in 8s - connection refused
  fetching the index
  retrying
```

Off a terminal, as in ci logs, under `--remote` or in a pipe, a step prints
one plain line when it starts, `LABEL: started`, and one when it ends, with
no control code. It prints nothing between them however long it runs, and a
detail waits for the failed ending.

From `-v` up a step draws no live line, on a terminal or off one. It prints
`LABEL: started`, each detail once as `LABEL: DETAIL` and its ending as plain
lines, and a failed ending leaves out the details it printed already. Under
`-q` a step prints nothing but a failed ending. Standard output holds the
same bytes at every level, with a step or without one.

Output written through `say`, `print`, a log function or `dev.os.stdout` and
`dev.os.stderr` while a live line is shown clears that line first and draws
it again after, so the two do not interleave. Standard output and standard
error must not be a full-screen view (`@dev/term` raw mode or the alternate
screen) while a step is live.

### @dev/spec

- `validate(spec)` checks a `dev.command` spec and returns it, or `nil,
  reason`. When the spec declares a flag that takes `--help` or `-h`, a third
  value, `Reason.RESERVED_FLAG`, says so. `Reason` is the closed set of those
  codes.
- `parse(spec, argv)` returns `opts, args, passthrough`, or `nil,
  usage_message`.

## Luau modules

### Commands and dispatch

- `@dev/cli`: dispatch.
- `@dev/command`: the command spec contract (`command({...})`, the helpers
  `usage_error`, `no_args`, `say`, `relay`, `note`, `warn`, `error`, `die`,
  `show`, `need`).
- `@dev/cmd/types`: the project type's built-ins and the command lines
  `dev help <command>` prints for them.
- `@dev/cmd/tools`: `project tools install` and `project tools check`.
- `@dev/cmd/land`: `vcs land`, which lands a plain change through `dev.scm`
  and refuses in a project with a board, which lands with `board land`.
- `@dev/cmd/box`: the `machine` subcommands, the time-left text and the
  `ci machine` call, which is `ci box` for a client below `MACHINE_PROTOCOL`.
- `@dev/cmd/config`: `self config`, the first-run wizard for the user config.
  See `dev help flags`, the config command section.
- `@dev/cmd/upgrade`: `self upgrade`, which checks the latest release and swaps
  the running binary, and `cargo_build` and `is_current`, the two checks it
  pins.
- `@dev/cmd/connect`: `connect` and `machine connect`.
- `@dev/cmd/setup`: `project init` with `--name`, `--dry-run` and `--force`. It
  sets up version control, the default pipeline `.ci/jobs.lua`, the `.luaurc`
  and `.luarc.json` entries, the `[board]` section of `.dev/config.toml` named
  for the project and the `origin` remote hint. It prints one `created:`,
  `kept:` or `refreshed:` line for each file, with the reason after `kept:`,
  then the files left for the owner, the Pomb board hint and its note that Pomb
  refused the token. A run can be repeated: a file it owns (`.ci/jobs.lua` and
  the `backend` and `name` keys of `[board]`) is kept when it exists, and
  `--force` rewrites it. A shared file (`.luaurc`, `.luarc.json`, the rest of
  `.dev/config.toml`, `.git` and `.jj`) gets what init needs and keeps the
  rest, or is kept as it is when it holds comments or sets an alias to another
  value, whatever `--force` says. `--dry-run` prints the same lines and writes
  nothing. It writes no generated file, lint file, style guide, README or
  `.editorconfig`, takes no `--type` and sets up no Gerrit project. The board
  hint reads `[board.pomb] url` (after `POMB_URL`) and `token` from the user
  config and is skipped when either is unset. None of the keys has a default.

### Board

- `@dev/cmd/board`: the `board` subcommands and the one place that turns a
  result into output and an exit code.
- `@dev/board/core`: the column names and short forms, the card-id prefix
  match, the size label, the table lines and the `dev.board.Backend` interface
  the commands call. Every board module requires it, and it requires none of
  them.
- `@dev/board/open`: how a project's board is configured and opened, and
  `finished(root)`, which lists the short ids of its Done cards.
- `@dev/board`: the board half of dev's public API for commands. It re-exports
  the core's members and types.
  `board.find(workspace)` returns a board with `find_card`, `release_column`,
  `done_column`, `queued` and `whoami`. `queued` counts the changes waiting in
  the board's offline queue, 0 on a local board, and answers nil and the
  queue's sentence for a malformed queue, which it leaves as it is. `whoami`
  reads the credential in use, never its token. On a failure it answers nil, a
  sentence and a reason from `board.WhoamiReason` (`unreachable`, `refused`,
  `expired`, `unavailable`, or `no_credential` on a local board), and a caller
  sorts the failure by the reason. Reads through `@dev/board` never replay or
  drain the queue, unlike the `dev board` commands. A card found on it has
  `land_problem`, `carry_proof`, `move_to`, `move_to_release` and
  `move_to_done`. `land_problem` returns why the card cannot land, from its
  column, claimant, outcomes, check and reviews, or nil, and lands nothing.
  `carry_proof` writes the card's check and reviews onto a rebased commit.
  `move_to` into Release or Done refuses a card its check, reviews and
  outcomes do not prove, read at the working-copy commit or at the state a
  caller passes. A command calls them in its own order.
- `@dev/scm`: the source control half of that API, a new module over `dev.vcs`
  and `dev.board.land`. `scm.workspace(root)` returns a workspace with `name`,
  `is_dirty`, `touched`, `holds`, `state`, `rebase` and `merge_into_trunk`.
  `board land` runs on it.
- `@dev/board/render`: the color terminal table and summary `board ls` prints.
- `@dev/board/guards`: the refusals and guards the `board` subcommands run
  before they act, and the usage and failure results they return.
- `@dev/board/runner`: a runner's size limit and refusals, the full-column
  result and the claim a `take` makes.
- `@dev/board/audit`: the `board audit` subcommand, which lists the cards
  labelled `decided`, and with `--ticks` the ticks a lead made.
- `@dev/board/unanswered`: the `board unanswered` subcommand, which lists the
  cards with an outside comment that no later comment answers.
- `@dev/board/conditions`: the typed records of the land conditions, which
  `board land` prints as refusal lines and `board land --dry-run` prints whole,
  with the evidence builders and the text and JSON forms of the report.
- `@dev/board/diff`: the `board diff` subcommand, which prints a card's diff
  or interdiff from its workspace.
- `@dev/board/migrate`: the `board migrate waiting` subcommand, which moves
  the Ready cards that wait on an open blocker to Waiting and rolls the move
  back from its receipt.
- `@dev/board/wait`, `@dev/board/ship`, `@dev/board/stale`,
  `@dev/board/runcard`, `@dev/board/setup`: the `board wait`, `ship`, `stale`
  and `session` subcommands and the board setup helpers, split out of
  `@dev/cmd/board` to keep it below the local-variable limit of one chunk.
- `@dev/board/trigger`: the ci reads of the trunk and nightly pipelines, which
  it lists from the `.ci` files trunk holds, with each one's newest run, its
  last green run and ci's bisect answer. It runs every ci command and parses
  its output. A machine without ci reads as no trigger pipeline.
- `@dev/board/trunk`: the trunk verdict `board status` and `board next` build
  from those reads. It keeps the card title, the red card they file at the top
  of Ready for a failed run, its notes and links, and the freeze refusal.
- `@dev/board/wiring`: the flag parsing and rows behind `board check`, and the
  landing problems, turn wait and held landing behind `board land`.
- `@dev/board/pomb`: that interface over curl. The token goes to curl on
  standard input. Its token mint, limits, answer and layout calls are one-line
  wrappers over the modules below, which take a record of closures and never
  name the backend type.
- `@dev/board/pombanswer`: the owner's answer to a question card, with the
  checks and the label and comment writes that follow it.
- `@dev/board/pombauth`: the token a board request sends. It comes from
  `DEV_BOARD_TOKEN`, then the file for `DEV_AGENT`, then the `[board.pomb]
  token` reference read through `dev.secret`, and the Keychain copy of a
  `pass:` token is forgotten when Pomb refuses it.
- `@dev/board/pomblayout`: the board layout `board init` reads and writes, and
  the admin check before it: lanes, card fields, highlights, roles, seats and
  columns.
- `@dev/board/pomblimits`: the column list, the WIP limits and their groups.
- `@dev/board/pombmint`: the child role tokens `board token mint` issues and
  `board token revoke` deletes.
- `@dev/board/pombretry`: the naps a Pomb GET takes after a 502, 503 or 504 and
  the 6 second budget per process that bounds them.
- `@dev/board/pombroles`: the calls behind `board role add`, `board role grant`
  and `board device approve`, and the sentence each Pomb refusal becomes.
- `@dev/board/secretref`: the board token read from a `keychain:`, `age:`,
  `env:`, `file:` or `sops:` reference through `dev.secret`, kept once per
  reference.
- `@dev/board/tokenfile`: the role token files `dev board token mint` writes.
  It holds the directory, the name by a hash of the agent, the 0600 write,
  the read, the delete and the sweep of expired files.
- `@dev/board/tokenorder`: the one order a board request and the claim
  keep-alive pick their token in, the agent key first, then the issued token and
  the role token file.

### Workspaces

`dev.cmd.ws` holds `vcs ws new NAME`, `vcs ws ls`, `vcs ws adopt PATH`,
`vcs ws rm NAME` and `vcs ws prune`. The workspace commands are
machine-local, so `--remote` refuses them.

The path of a workspace is `DEV_WS_ROOT`, else `~/.local/share/workspaces`,
then the project folder's name, then NAME. A path that exists is refused with
exit 1. A project inside the central root is named by its folder just below
the root, so a workspace makes siblings. Any other folder is named by its main
repo's folder, so a secondary jj workspace or a git worktree outside the root
shares the main checkout's name.

`ws new NAME` refuses with exit 1 and makes nothing when the project root
holds no `.jj`, `.git` or `.dev`, which is a folder outside any project.
Otherwise it works by project kind:

- A jj project first fetches its remote of record (`forge.resolve`, then
  `jj git fetch --remote NAME`). The fetch, the remote listing and the
  `jj git root` read run with `--ignore-working-copy`, so a stale calling
  workspace does not stop them. The calling workspace then runs
  `jj workspace update-stale`, which changes nothing in a fresh one. In a
  colocated project, a prunable git worktree record for the path of NAME is
  pruned first, but when another prunable record would drop with it the command
  exits 1 and names it. The project then gets
  `jj workspace add --name NAME -r trunk()`.
- A git project fetches its remote of record the same way (`git fetch
  NAME`). It then gets
  `git worktree add --no-track -b NAME PATH REMOTE/TRUNK`, where TRUNK is the
  `master` or `main` branch the remote holds, and a remote with neither exits
  1. A git project with no remote of record exits 1 and adds nothing.
- A folder with only `.dev` gets a plain directory.

A failed fetch, whatever its cause, does not stop a workspace that starts on
trunk. It starts on the local trunk, read with no fetch: the commit `trunk()`
names in a jj project, REMOTE/master or REMOTE/main in a git project. One
notice goes to standard error and names the remote, what the fetch printed, and
the short id and commit date of that commit, which may be behind the remote. The
path stays alone on standard output and the exit code is 0. With no local trunk
the command exits 1, names the failed fetch and the missing trunk, and makes no
folder. No local trunk is a jj `trunk()` that fails to read or names the root
commit, or a git remote with no master or main remote-tracking branch. After a
good fetch, a root `trunk()` still makes the workspace. A workspace made `on`
another change or `at` a commit does not start on trunk, so a failed fetch
neither stops it nor prints a notice. `board land` fetches again and refuses a
change whose parent is not the fetched trunk, so a stale start cannot land.

The path is printed. `ws ls` prints each folder under ROOT/<repo> as its name,
a tab and its path.

`ws adopt PATH` calls `ws.adopt(root, path, opts)` and moves a workspace folder
of the project into ROOT/<repo>/<name>, where name is the jj workspace name or
the worktree folder's name. It returns the same result table as `ws.remove`.
jj cannot relocate a workspace, as `jj workspace list` keeps naming the old
folder after a hand move. So a jj workspace is read first, refreshed with
`jj workspace update-stale` and refused with `DIRTY` when its `@` holds changes.
Then `adopt` runs `jj workspace forget NAME` and `jj workspace add --name NAME`
at the new path on the parent of `@`, or on `@` itself when it is already on
trunk. The old folder goes to the trash as `ws rm` does, and the line is
`Adopted NAME at TARGET. Moved PATH to TRASH.` When the add fails, the
workspace stays forgotten and its folder stays where it was, and the refusal
names that folder. A git worktree moves with `git worktree move PATH TARGET`
and may hold changes. `adopt` refuses a PATH that is not a workspace of this
project (`NOT_WORKSPACE`), one already under the central root (`ADOPTED`), the
folder dev runs in, and a target that exists (`EXISTS`), and moves nothing.

`ws rm NAME` calls `ws.remove(root, name, opts)`. It returns a result table with
`ok`, `message`, `code` and `purged` instead of dying, and `opts.inside` skips
only the refusal of the workspace dev runs in, which `dev board land` uses when
it removes the card's workspace. With `opts.inside` a jj workspace whose `@`
holds a change already on trunk is first moved to a new change on trunk.

`ws new NAME` calls `ws.make(root, name, show, opts)`, which returns the folder,
or nil with a sentence, or nil with the exit code of a failed jj or git command.
`dev board take` uses it. With `opts.on` set to another workspace's name the
workspace starts on that workspace's change, and `stack.write` records it.
`stack.refresh(root)` runs before each dev command and reads the record: jj
updates a stale workspace and reports conflicts, git rebases onto the other
branch's new tip or returns the sentence that refuses the command.
`ws.path(root, name)` finds the folder of a workspace,
`ws.listed(root, name)` says whether jj or git still lists a workspace whose
folder is gone, and `ws.work(path)` lists what it holds that has not landed:
for jj the non-empty commits above trunk (the working copy included), for git
the commits not on the local or remote trunk branch (a pushed card branch still
counts) plus a line for uncommitted files. An
empty list is an empty workspace, and `dev board move` and `discard` use it.

The lookup runs in order: the folder `ROOT/<repo>/NAME` for the checkout's own
folder name, then, from any workspace of the repo including a sibling, the
folder `jj workspace root --name NAME` lists. The listed folder is taken only
when it sits directly under a folder of `ROOT`, so a checkout named
`host-setup` removes the workspace at `ROOT/hosts/NAME`. The trash entry goes
under the folder the workspace sat in. The forget runs with
`--ignore-working-copy` to keep a stale main checkout from stopping it. A
failed forget or prune keeps the folder, and the message names the command's
`Error:` line or else its first line of output.

It refuses a NAME that is missing, a link, outside the central root or the
workspace dev runs in, and a folder whose jj `@` is not empty and has no
description or whose `git status --porcelain` is not empty. A described
working-copy commit counts as committed here and in `ws prune`, but `ws adopt`
still refuses it.

It deletes nothing it can rename instead. It first moves the folder (ignored
files included) to `ROOT/.trash/<repo>/NAME-<UTC stamp>`, where the stamp reads
`YYYYMMDDTHHMMSSZ`, and then runs `jj workspace forget NAME` or `git worktree
prune` from the project's main folder. After a forget in a colocated repo it
also runs `git worktree prune`, which drops the git record jj leaves, and
ignores a failure there. A plain folder is only moved.

Before the move, `ws rm` runs `jj workspace update-stale` in a jj folder to
refresh a stale working copy, and then treats a working-copy commit that is
already on trunk as holding no changes. `ws prune --dry-run` does not refresh.
It reads a stale workspace with `--ignore-working-copy` and plans the same
removal.

The move comes first, so a move that fails leaves the folder and the workspace
as they were, and a forget or prune that fails moves the folder back. A target
that already exists fails the move. Before the move, a git worktree is refused
when `git worktree list --porcelain` marks it locked (the prune would skip it)
or marks another worktree prunable (the prune would drop its record). A locked
worktree needs `git worktree unlock` first, and a prunable one `git worktree
prune`. `ws prune` removes the records of gone folders before it removes
finished worktrees, and its `--dry-run` applies the same refusal to each
finished worktree, ignoring only the records of gone folders it would remove
first. `ws ls` and `ws prune` read only ROOT/<repo>, so they never treat the
trash as a workspace.

The trash sits on the same filesystem as the workspaces, so the move is a
rename. A folder that is a mount of its own is copied and then deleted, and
fails with the error of `mv`.

Each call then purges the trash of the repo. An entry whose name ends in a
stamp more than one day old is deleted and gets one line, `Purged PATH from
the trash.` The stamp is compared as text with the stamp of the cutoff, never
the entry's mtime, and an entry with no stamp is left alone.

The purge runs on a removal and on `ws prune`, which purges even when it prunes
no workspace, so an old entry can stay on disk until one of them runs. Nothing
restores an entry. The folder is moved back by hand.

A jj folder whose name `jj workspace list` no longer shows is refused by
default. jj has no working-copy commit to read there, and the message says jj
no longer tracks it and that `dev vcs ws rm NAME --forgotten` moves it to
the trash. `--forgotten` skips the clean check and the forget and moves the
folder under the same guards. It is refused for a folder jj still lists.

A plain file directly under ROOT/<repo> is moved under the same guards, and
`ws rm` prints `Moved PATH to TRASH.` followed by the purge lines. The call
returns the purge lines as a fourth value, so `dev board land` adds them to
its cleanup lines.

Before the move, `opts.warn` gets one line for each process whose working
directory is the folder or under it, `Process PID (COMMAND) is still inside
PATH.`, and `ws rm` writes it to standard error. The removal goes on and no
process is killed. `ws.__processes_proc` finds them on Linux from the
`/proc/PID/cwd` links, and `ws.__processes_lsof` on macOS from `lsof -a -d cwd
-F pcn`.

`ws.remove` also takes `opts.missing`, the folder jj or git recorded. A folder
that is gone skips every folder check, and the call only forgets the jj
workspace or removes the git worktree record, never the default workspace. A
jj workspace whose working copy is not empty, not described and not in trunk is
refused as holding changes not in a commit, and a dry run keeps it too. An
empty working copy is forgotten with its commit.

`ws prune [--dry-run] [--idle]` clears what finished work leaves behind, for a
jj or a git project. Each action is one sentence on standard output and the
last line counts them, for example `Pruned 2 workspaces and 1 head. Left 3
items alone.` A dry run says `Would forget` and `Would prune` and removes
nothing. The command also purges the repo's trash as `ws rm` does, before the
last line, and a dry run lists each entry it would purge as `Would purge PATH
from the trash.` and deletes none. As with any jj command, reading a workspace
snapshots its working copy.

A jj workspace or git worktree is pruned when its recorded folder is gone,
through `ws.remove` with `opts.missing`. It is also pruned when its name is the
short id of a Done card on the project's board and its folder sits where
`ws new` puts it, through the same `ws.remove` as `ws rm`, so the folder goes
to the trash and its line ends with `Moved PATH to TRASH.` The default
workspace and the main worktree are never listed.

With `--idle`, a workspace whose name is not the id of a Done card is pruned
too when its folder sits where `ws new` puts it and it holds nothing: a jj
working copy that is empty with no description on a parent in trunk, or a git
worktree that is clean with its HEAD in trunk. Its line says `It is idle.` and
the removal is the same `ws.remove` trash move. The flag is opt-in, as dev
cannot tell whether a live session holds the workspace. Without it, the `Left`
line of such a workspace ends with `, but --idle would remove it`. That test
reads a jj workspace with `--ignore-working-copy`, so it takes no snapshot.

A folder with changes not in a commit, and the workspace dev runs in, are kept
and each gets a `Kept` line, as does a git worktree that is locked or sits
beside a prunable one. A folder that jj or git cannot read is kept too,
and its line ends with the first line of their error. A workspace whose folder
exists and whose name is not the short id of a Done card gets a `Left workspace
NAME alone.` line (`worktree` for git) and counts in the closing `Left N items
alone`, in a dry run and a real one. The workspace of a Done card whose
folder is elsewhere gets the same line, with the reason that its folder is
not where `dev vcs ws new` puts it. Ignored files do not count as changes, as
with `dev vcs ws rm`. A project with no board, or a board that cannot be
read, skips the card test and says so. A board setting that is invalid stops
prune with exit 1 before any change. `dev.board.open.finished(root)` lists the
Done short ids.

A forget, removal or abandon that fails gets a line saying so, and prune goes
on with the rest. It exits with the code of the first failure after the count
line. A jj or git command that only reads state and fails exits 1 at once.

A jj project then abandons every head of `heads(mutable()) & empty()` that no
working copy, bookmark, remote bookmark or tag holds. It runs after the
forgets, so the working copy of a forgotten workspace goes too. A dry run
leaves the workspaces it would forget out of the held working copies, so it
lists the same heads a real run does. Only heads go, so a chain of empty
commits needs one run per commit.

It then abandons every non-empty head that nothing holds and that trunk
already holds. A head is landed when a commit of `::trunk()` has its change id
or its Gerrit `Change-Id` trailer, or has its first line, and `jj interdiff`
against that commit is empty. A head with a later edit is listed and left
alone. Each round can expose the parent of an abandoned head, so it
repeats up to 20 times, and a dry run plans one round.

It lists and leaves alone every other non-empty head that nothing holds, and
every bookmark whose commit is not an ancestor of `trunk()`. There is no age
threshold.

A git project has no empty heads. It deletes every local branch that is an
ancestor of the local or remote-tracking trunk and says `Deleted merged branch
NAME.` (`Would delete` in a dry run). It leaves the trunk branch and every
other branch alone with a line saying it is not on trunk, and a failed delete
exits 1.

`vcs.delete_branch(root, backend, name)` runs `jj bookmark delete` or
`git branch -D` when `vcs.branches` lists the name. `land` calls it for the
card's bookmark.

`vcs.read(argv, opts)` runs a jj or git read and returns its standard output
apart from its standard error, with the exit code and the standard error text.

`vcs.first_line(text, fallback)` returns the first non-blank line of `text`, or
of `fallback` when `text` has none, and nil when neither has one.

### Backups

`dev.cmd.backup` holds `vcs backup new`, `vcs backup ls` and
`vcs backup restore REPO DEST`. The commands are machine-local, so `--remote`
refuses them. The settings come from `config.user` alone, so a `[backup]` table
in a project `.dev/config.toml` changes nothing: `roots` lists the folders whose
direct subfolders holding `.jj` or `.git` are the repositories, `dir` is the
folder that holds the copies (`dev/backups` under `dirs.data()` by default) and
`keep` is how many finished copies stay (7 by default). A secondary jj
workspace and a git worktree are no repository of their own: the copy of the
main checkout holds their store. `new` with no `roots` exits 1.

A copy is a folder named by the UTC stamp, in the form of the workspace trash
stamp, `20261231T120000Z`. `new` fills `STAMP.partial`, and a folder is
finished once `manifest.json` sits in it and the folder has lost `.partial`.
For each repository it records, once per store:

- For jj, the operation id of the head of the op log, the working-copy commit
  of each workspace at that operation, and the remotes. jj runs only with
  `--ignore-working-copy` or `--at-op`, so no operation is written to a source.
- For git, HEAD and the branch of each worktree, whether it held changes, and
  the remotes.

It counts the refs of the store, runs `git clone --mirror --no-hardlinks` into
`NAME.git`, and refuses the mirror when it holds fewer refs or fails
`git fsck --connectivity-only`. jj keeps a `refs/jj/keep` ref for each commit,
so the mirror holds every working-copy commit as jj last recorded it. A repo
that fails exits 1 naming it, removes the partial folder and prunes nothing.
A finished copy beyond `keep` is removed once every repository passed, and a
`.partial` folder or one with no manifest stays.

`restore` clones the mirror into `DEST/.git` for the recorded repository,
replaces the mirror's origin with the recorded remotes, and then makes it a
colocated jj repo with `jj edit` on the recorded commit of the `default`
workspace, or a git checkout with HEAD put back. It leaves out the files jj or
git had not recorded, the op log and the other workspaces.

### Project setup and configuration

- `@dev/toml`: native, see above. `toml.set` adds a string, integer or list of
  strings under its section by a dotted key and makes the section when
  absent. It returns a `toml.SetRefusal` reason when the key is set, is not a
  plain dotted key, or would leave a file that does not parse.
- `@dev/config`: `config.get(root, "a.b")` reads `~/.config/dev/config.toml`
  and then `<root>/.dev/config.toml` over it. `config.user("a.b")` reads the
  user file alone. `config.prefer_user(root, key)` reads the user file first
  and the project file second. A malformed file is
  `<path>:<line>: <reason>` with exit 1, and as root no file is read.
- `@dev/root`: the command words dev may run as root (`project tools install`
  and `project tools check`) and the checked manifest copy.
- `@dev/remote`: `--remote`.
- `@dev/fetch`: the `# fetch JOB FILE` and `# patch JOB FILE` command
  headers. `fetch.pull(root, spec)` runs the job on ci for this host's
  platform and returns the pulled file, and `dev.cli` hands it to the command in
  `DEV_FETCHED`. `fetch.apply(root, spec)` runs a patch job on its first listed
  target and applies the pulled patch at the project root (`dev help remote`).
- `@dev/registry`: the registry of commands.
- `@dev/lintset`: the lint set a repo's `.dev/commands/lint.luau` runs.
  `new(ctx)` returns a `Lint` that runs the checks, and `spacing`, `runs`,
  `unheaded`, `periods`, `fix_periods`, `fix_comment_periods`, `summaries`,
  `fix_summaries`, `fix_summary_periods`, `with_files`, `analyze_findings`,
  `split_lua`, `test_filters` and `dev_alias` are the helpers. A repo requires
  it in place of a copy under `.dev/lib` (`dev help porting`).
  `test_filters(words)` returns the words of a `dev test` argument list that
  are test-name filters: every word that is not a flag and not the value of a
  flag that takes a separate value, in order.
  `summaries(text)` returns the line numbers of the one-line doc summaries
  that lack a closing period. A summary is the first `---` line of a block
  that sits directly above a `function`, `local function`, `type`,
  `export type` or `M.name = function` line, and it is not a `---@` tag. A
  field doc inside a type, a summary of more than one line and one that ends
  in `?`, `!` or `:` are not flagged. `fix_summaries` appends the period and
  keeps every other line. `@dev/lintset/rust` runs the pair, in `dev lint` and
  `dev fmt`. The lint commands of other repos call `@dev/lintset` but run only
  the helpers they name, so none runs this one until it calls the Rust set.
  `project_module(root, command)` returns the function that
  `.dev/project/COMMAND.luau` returns, nil when the file is absent, and fails
  naming the file when it returns anything else. `LintProject`, `FmtProject`
  and `TestProject` type those functions, and `LintProjectCtx`, `FmtCtx` and
  `TestCtx` type their ctx, so a `--!strict` project module can name them.
  `LintProjectCtx` holds `root`, the absolute project root as a string, and
  `verbose`, a number from 0 to 4 after the `-v` flags. It holds no `skip`
  map: the `[lint] skip` setting and `ctx.skip` are gone, and a project module
  that reads either gets nothing. `LintCtx` stays the plain root and verbose
  ctx the lint command itself gets.
  `lint_module(root)` loads what `.dev/project/lint.luau` returns, nil when
  the file is absent: a function, or a list of `ProjectCheck` tables, each with
  a `word`, a `category` and a `run(lint, ctx)` function. It fails naming the
  file, the entry or the word when the value is neither, an entry lacks a
  field, or a word holds anything but lowercase letters, digits and hyphens.
  `LintModule` types the two forms. `join_checks(checks, extra)` puts the
  checks of a project after the table and raises naming the word when a check
  of the table has no description, or when two checks, or a check and a
  category, share one. `@dev/lintset/rust` reads the
  module once when it builds the command: a list adds its checks to the table,
  and a function becomes one check with the word `hook` in the category
  `project`.
  `Check<S>` types one check of a table: its `word`, its `category` and its
  `run(state)` function, with a `description` line that `--explain` prints and
  a `fix` command, the one the check names to mend its findings, and three
  more optional fields. Every check of a table needs a description, and a
  project check may omit it. `needs` is a list of
  `Need` tables, each a `binary` and the `hint` that says how to get it, and a
  check without it gets no tool check. `heavy = true` marks a check too costly
  to run where the caller is, and a check is light unless it says so, whatever
  `needs` holds. `here = true` marks a check bound to the caller. The Rust
  set also gives a check an `applies(state)` function, which says whether it
  has anything to run on: a check with none is left out with no tool check, as
  stylua is for a repo with no `.dev` Lua. A
  `ProjectCheck` takes the same fields, and `lint_module` fails naming
  the check when one has the wrong shape. `is_heavy(check)` and
  `is_here(check)` read the two marks. `missing_need(check)` gives the first
  tool of a check that is not on the path. `tool_gap(check, ci)` gives `run`
  when every tool is here, and otherwise `ci`, `skip` or `fail` with a line
  that names the tool and how to get it: off ci a check goes to `ci`, or is
  skipped when it is `here`, and on ci it fails. `on_ci()` says whether `CI`
  is set. `@dev/lintset/rust` exports `checks()`, a copy of its table, and
  `project_checks(module)`, which reads a project module as checks and a
  function as one heavy check.
  `check_words(checks)` lists the categories and then
  the check words of a table, each once, which are the words `--only` and
  `--skip` accept. `list_lines(checks)` writes one row per check with its word,
  its category and its weight, and `explain_lines(checks, word)` describes one
  check or the checks of one category, or returns nil and a sentence for a word
  that names neither. `select_checks(checks, only, skip)` returns the checks the
  words select in table order, every check when `only` is empty and none that
  `skip` names by word or category. It returns nil and a sentence that names
  the table's words for an unknown word, and nil and a sentence for a
  selection that leaves no check. `place(checks, picked, remote)` splits the
  picked checks into a `Placement` of `here`, `ci`, `left` and `notes`. A
  `here` check runs here, and one whose tool is missing is left out. A heavy
  check goes to ci, and so does every other check when `remote` is true. A
  light check runs here when its tools are, and goes to ci when one is missing.
  `left` also holds the checks the selection left out, and `notes` the line for
  each check that went to ci or was left out for a missing tool.
- `@dev/lintset/rust`: the Rust lint set as three commands. `lint(overrides)`,
  `fmt(overrides)` and `test(overrides)` each return the spec the dotfiles
  Rust template builds for `dev lint`, `dev fmt` and `dev test`, so a repo's
  `.dev/commands/lint.luau`, `fmt.luau` and `test.luau` are one line each,
  `return require("@dev/lintset/rust").lint()`. The optional `overrides` table
  replaces spec fields, such as `see_also` or `summary`, and a repo keeps its
  own checks in `.dev/project/lint.luau`, `fmt.luau` and `test.luau`, which
  the shared commands load as before. The shared `lint` declares each of its
  steps as a check of a table, with a word and a category. It takes `--only`
  and `--skip`, each a list flag that takes a word or a comma list of words,
  and the words of the table are their choices (`dev lint --help` lists them
  by category). It also fails a
  Luau doc summary with no closing period (the `luau-summaries` check), and the
  shared `fmt` appends the missing periods. When `.ci` holds a `.luau` file, the
  `luau-analyze` check first runs `ci project update` in the project root, which
  rewrites `.ci/types/ci.luau` and `.ci/types/.gitignore` and merges
  `.ci/.luaurc`, to make `require("@ci")` resolve. The command has no dry
  run. With no ci on the PATH, or a ci client below protocol 146, the check
  prints one line and leaves the `.ci` pipelines out of the analysis, and a
  repo with no `.luau` file under `.ci` never runs the command. A repo needs a
  dev that holds the module, so its `[dev] min_version` names the first release
  that does. A check added to the module reaches every repo that calls it when
  its dev upgrades.
- `@dev/version`: `current` reads `dev.runtime.version`, and `compare` orders
  two semantic versions through `@dev/semver`. `dev.cli` refuses a project
  whose `[dev] min_version` is newer (`dev help flags`).
- `@dev/ciclient`: which command and flag forms the ci client speaks.
  `new_forms` reads the client's protocol from `ci --json --version` once per
  process and says whether it is `NEW_FORMS_PROTOCOL` (134) or above, and a
  failed read ends the run with an error. `run_list` and `project_flag` pick
  the word or flag, and `run_list` answers `ls` only from 134 up to
  `RUN_LIST_PROTOCOL` (145). `project_update` says whether the client has
  `ci project update`, from `PROJECT_UPDATE_PROTOCOL` (146) up, and
  `reachable` says whether the protocol can be read without ending the run.
  `local_tree` answers `--tree local` from `TREE_PROTOCOL` (150) up and
  `--local` below it. `duration` and `ttl` give a time flag the unit
  ci needs (`dev help boxes`). `split_targets` answers from the same read
  whether the protocol is `SPLIT_TARGETS_PROTOCOL` (143) or above, which is
  when `dev machine` reads the targets from `ci target ls`. `machine_words`
  answers the same way for `MACHINE_PROTOCOL` (150), from which `dev machine`
  calls `ci machine` and not `ci box`, `sizes` and not `targets`, `--size`
  and not `--shape`, `move` and not `retag`, a lifetime word on `extend` and
  `ci __complete machines` (`dev help boxes`).
- `@dev/host`: `kernel` and `arch`, the one place that reads the host's
  kernel and machine, and `Kernel`, the names `kernel` answers with
  (`DARWIN`, `LINUX` and `WINDOWS`). `DEV_HOST_KERNEL` and `DEV_HOST_ARCH`
  override them (`dev help manifest`). Fetch, release and `pkg` go through it.

### Help and completion

- `@dev/help`: `dev help` and the help every command's `-h` and `--help`
  print, drawn from the command's spec. `dev.cli` and `dev.command` turn an
  `interrupted!` error into exit 130 with nothing on standard error.
- `@dev/complete`: what `dev __complete` prints. It walks the typed words
  through the registry and the command spec, and completes command words, flag
  names, flag values and arguments. `dev.complete.board_card`, `board_column`,
  `box` and `file` are the providers a spec names in `complete`, and
  `dev.complete.scripts` holds the four shell scripts `dev self completion`
  prints. A provider that errors prints nothing. See `dev help commands`.
- `@dev/topics`: the help page files, read from the embedded `docs/` and the
  project's `.dev/help/`, and the check behind `dev help --check-topics`.

### Test support

- `@dev/testing`: `test(name, fn)` registers a case, and `eq`, `ok` and
  `raises` assert. `skip(reason)` ends the running case as skipped, which
  `testrun` prints as `ok - NAME # skip REASON`.
- `@dev/testrun`: `run(root)` runs every `root/.dev/tests/*_test.luau` sorted,
  and each file finds the project's `.dev/lib` through its `.luaurc`. It
  prints `ok - NAME` and `not ok - NAME` with the error, and returns 1 when a
  case failed or a file failed to load. When the directory is missing it prints
  `SKIP .dev/tests (none)` and returns 0. `execute(from, only)` is the loop
  `tests/lua/run.luau` calls.
- `@dev/testenv`: the helpers a project test uses.
  - `tempdir`: a temporary directory for one test.
  - `fake(root, name, {code, out, err})`: writes an executable
    `root/bin/NAME` that prints `out` and `err`, appends its arguments to
    `root/bin/NAME.log` and exits `code`. Each of `out`, `err` and `code` also
    takes a list: the Nth call uses the Nth entry and the last entry repeats,
    so `out = { "running", "finished" }` answers `running` once and then
    `finished`. Each call writes its arguments to the log as one record ended
    by a NUL byte, and the script counts its call from those NULs, so
    `calls` stays the record and a newline in an argument costs no extra call.
    A plain value answers every call alike.
  - `calls(root, name)`: the logged arguments, one entry per call. A
    hand-rolled fake that `calls` reads writes the same record with
    `printf '%s\0' "$*" >> root/bin/NAME.log`, and `calls` fails on a log
    that holds text with no NUL end.
  - the launcher helper, called with `(root, words, opts)`: runs the dev
    launcher in `root` with `root/bin` first on PATH and `opts.env`. It
    returns `out, code, err` with standard error apart. `opts.wrap` lists
    words that go ahead of dev's binary, to run dev under a wrapper, and the
    code is then the wrapper's, which is dev's when the wrapper execs dev.

  `tests/lua/projtest_test.luau` pins all three helpers.

  The module also exports the types Fake, the spec of the `fake` helper, and
  CommandOpts, the options of the launcher helper. A repo imports them with
  `testenv.Fake` and `testenv.CommandOpts` in place of a copy of each table.

### System, release and terminal

- `@dev/os`: native, see above.
- `@dev/releasefile`: the asset name, download and `SHA256SUMS` check of a
  release binary, shared by `release verify` and `upgrade`. `DEV_RELEASE_URL`
  replaces the download folder and `DEV_RELEASE_API` the latest release call.
- `@dev/release`: the session the release installers under `scripts/` share.
  It holds the parsing of `--dry-run [version]`, the latest-tag lookup, the
  platform names, `step` that runs or prints a command, and a scratch
  directory removed at the end.
  A `die` prints `  ! install-<tool>: <message>` and exits 1.
- `@dev/term`: native, see above. It adds the built-in pager and cursor moves.
- `@dev/text`: display width, `fit`, `trim`, `words`, `index_of`, `contains`
  and `wrap`. `wrap` is the one greedy word wrap that confirm and
  `dev.ui.markdown` share, and it leaves a word wider than the width on a line
  of its own.

### Prose checks

- `@dev/prose`: the mechanical prose rules behind `dev prose check`.
  `check(text, kind)` returns one hit for each place where the text breaks a
  rule, as `{ line, rule, text }` in line order, where `kind` is `"markdown"`
  or `"commit"`. `kind_of(path)` names the kind from a file name:
  `COMMIT_EDITMSG` and a name ending in `.commit` or `.jjdescription` are
  commit text, and any other file is Markdown. `Rule` maps a constant such as
  `SEMICOLON` to the rule's name, as `semicolon`. `advice(rule)` returns the
  sentence that says what to write in place of a hit.
  - The 16 rules are `em dash`, `semicolon`, `banned phrase`, `gate word`,
    `reason word`, `as reason`, `vague recency`, `contrast frame`,
    `bold header`, `fence gloss`, `attribution`, `subject period`,
    `subject tense`, `subject case`, `foreign trailer` and `wrapped body`. The
    last six apply to commit text only, and `fence gloss` to Markdown only.
  - A fenced code block, an inline code span, a double-quoted span, a URL and
    a block quote are never checked. In commit text the `#` comment lines
    and everything after a scissors line are skipped too.
  - The checker holds every word list, in the tables at the top of
    `luau/dev/prose.luau`. A change to what it flags is a change to that
    file, and `dev prose check` prints advice for each rule beside the hit.

### Terminal UI

- `@dev/ui`: colors, tables, bars, confirm, paint and spin. Confirm wraps the
  consequence to the terminal width above the `[y/N]` question.
  `paint(ctx, text, ...)` takes a context and the text, then any number of
  style names from `Style`. It returns the text wrapped in those styles with a
  reset at the end, and returns it unchanged when `ctx.color` is off or no
  style is given.
- `@dev/ui/markdown`: one function, `markdown(text, {width, color})`, that
  returns the text styled for a terminal.
- `@dev/ui/picker`: a list picker, with the keys and windowing below.

`dev.ui.markdown` styles these parts:

- headings and bold in bold
- inline code in cyan without its backticks
- fenced code indented and never wrapped
- bulleted and numbered lists with their indent and a hanging wrap
- pipe tables with every column as wide as its widest cell
- prose wrapped at the width

A table wider than the width shrinks its widest columns, down to the longest
word or 8 columns, and wraps the text inside the cells. It never falls back to
the raw row. `color` off drops the markers and paints nothing.

`dev help` calls it with the terminal's width capped at 100 when standard
output takes color. `tests/lua/markdown_test.luau` pins both modes.

The picker behaves this way:

- Typing filters the rows. A `> query` line sits under the title, a printable
  character is added to the query and backspace takes the last one off. The
  query is ranked with `@dev/fuzzy` against each row's cells joined by a space,
  so the rows kept show best match first, and a space in the query starts
  another word. Checks, the cursor and the picked value stay with the row, not
  its place. The cursor goes to the best enabled row after each change, and a
  row that cannot be picked stays in the list.
- With no match a dim `no match` line stands in for the rows, and enter does
  nothing.
- With color on, the characters a row matched are bold cyan. A row that cannot
  be picked stays dim.
- Up and down, and ctrl-p and ctrl-n, move. The letters j and k are typed
  into the query like any other, and so is q.
- Pgup and pgdn move by a window, and home and end by the rows kept.
- Esc and ctrl-c cancel.
- In multi mode space checks the row under the cursor, and ctrl-a checks every
  enabled row kept or clears them all when they are all checked. A toggle
  flips on ctrl and its letter, such as ctrl-d for `d`, and the toggle line
  names the key. Outside multi mode space is part of the query.
- A list taller than the screen scrolls in a window that follows the cursor,
  with dim `↑ n more` and `↓ n more` lines.
- The cells must be valid UTF-8 to be ranked against the query.
- When the context has no height, the picker reads the screen's rows from its
  `size` before each draw. That is 24 when `term.size` cannot read them, and
  `Model:lines` windows only when `ctx.height` is set.
- In multi mode a row with `checked` starts checked, and `required` keeps
  enter from finishing until a row is checked.

### Modules a command may require

A project or global command (`.dev/commands/*.luau` or
`~/.config/dev/commands/*.luau`) may `require` these modules and call the
functions listed under each. The list is what `.dev` calls
today, and the test `tests/lua/modules_contract_test.luau` reads it, so it
fails when a listed module or function goes away.

- `@dev/command`: `die`, `need`, `no_args`, `note`, `say`, `show`,
  `usage_error`, `vcs_sentence`.
- `@dev/config`: `get`, `user`.
- `@dev/forge`: `resolve`.
- `@dev/fs`: `basename`, `dirname`, `exists`, `is_dir`, `is_exec`, `is_file`,
  `is_link`, `join`, `list`, `mkdir`, `mktemp`, `read`, `readlink`, `realpath`,
  `remove`, `symlink`, `write`.
- `@dev/help`: `bad_argument`, `markdown_pages`, `overview_text`, `page`,
  `sync_pages`, `topic_text`, `usage_error`.
- `@dev/host`: `Kernel`, `arch`, `kernel`.
- `@dev/json`: `decode`, `encode`.
- `@dev/link`: `link`, `plan`, `unlink`.
- `@dev/lintset`: `COMMENT_COLUMNS`, `analyze_findings`, `check_words`,
  `dev_alias`, `explain_lines`, `fix_comment_periods`, `fix_periods`,
  `fix_summaries`, `fix_summary_periods`, `is_heavy`, `is_here`, `join_checks`,
  `lint_module`, `list_lines`, `missing_need`, `new`, `on_ci`, `periods`,
  `place`, `project_module`, `runs`, `select_checks`, `spacing`, `split_lua`,
  `summaries`, `test_filters`, `tool_gap`, `unheaded`, `width`, `with_files`.
- `@dev/lintset/rust`: `checks`, `fmt`, `lint`, `project_checks`, `test`.
- `@dev/os`: `capture`, `capture_input`, `capture_timed`, `command`, `exec`,
  `getenv`, `getpid`, `getuid`, `isatty`, `name`, `nap`, `on_exit`, `quote`,
  `run`, `which`.
- `@dev/pipelines`: `jobs`.
- `@dev/progress`: `start`.
- `@dev/project`: `detect_type`, `root`.
- `@dev/prose`: `check`, `kind_of`.
- `@dev/registry`: `load`.
- `@dev/release`: `env`.
- `@dev/remote`: `ci_runner`, `is_remote_host`.
- `@dev/runtime`: `asset`, `assets`, `dofile`, `load`,
  `luals_meta`, `parse_globals`, `signatures`.
- `@dev/standalone`: `problems`.
- `@dev/testenv`: `calls`, `command` (`opts.stdin` is text or
  `{ file = path }`, `opts.unset` lists names to remove and
  `opts.clean_env = true` starts from an empty environment plus PATH and
  `opts.env`, and `opts.wrap` lists words that run before dev's binary),
  `fake`, `project` (`{ dir = path }` lays the `.luaurc` into an existing
  directory), `tempdir`.
- `@dev/testing`: `eq`, `ok`, `raises`, `test`.
- `@dev/testrun`: `execute`, `run`.
- `@dev/text`: `fit`, `trim`, `words`, `wrap`.
- `@dev/ui`: `confirm`, `context`, `paint`, `table`.
- `@dev/ui/picker`: `run`.
- `@dev/vcs`: `Reason`, `backend`, `base`, `branches`, `config`,
  `delete_branch`, `files`, `first_line`, `git_push`, `main_root`, `read`,
  `remote_trunk`, `remotes`, `require`, `trunk`, `with`.

`@dev/forge` field `Kind` is a table, not a function: the forges dev knows
(`gerrit`, `github` and `plain`). `resolve(root)` returns the forge, with its
`kind`, `remote`, `why` and `remotes`, or nil and the reason. The reason can be
a `@dev/vcs` `Reason`, as the next paragraph describes.

`@dev/vcs` field `Reason` is a table, not a function: `NO_CHECKOUT` and
`NO_JJ`. `backend(root)` and `require(root)` return the backend, or nil and a
`Reason` code, not a sentence. A command that shows the error calls
`require("@dev/command").vcs_sentence(err, root)`, which turns a `Reason` into
the sentence to print and passes any other error through as a sentence.

`@dev/runtime` field `exe` is a string, not a function: the path of the
running dev binary, which a command passes to `@dev/os` `run` to start dev
again.

Every other module under `dev` is internal and may change without notice.

