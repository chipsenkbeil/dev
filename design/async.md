# Async design for dev's Luau API

This is the design of record for running every dev Luau API as an async task.
It holds the three layers, the owner's rulings, what a prototype measured on
Linux, macOS and Windows, the natives and callbacks that cannot yield, and a go
or no-go. The prototype itself was thrown away. Card d11412fb plans the build
from this page.

## The three layers

1. Substrate: a real event loop in dev's Rust, tokio's current-thread runtime
   with a `LocalSet`. mlua's `async` feature turns a Luau coroutine into a
   future on that loop, so a native is an async Rust fn and Luau sees a call
   that yields. Child processes, timers, pipes and (through the `notify` crate)
   fs watches become handles on one loop, and cancellation closes a handle.
2. Structured tasks over it, in the Neovim `vim.async` style, as `@dev/task`.
   A task spawned inside a task is its child. A task does not finish until its
   children do. A child's error cancels its siblings and is raised in the
   parent. Cancellation runs from the root down, and Ctrl-C cancels the root
   (exit 130).
3. What authors call: direct style, plain functions that yield. Callbacks are
   not the API. `task.await(fn)` is the one bridge, for lifting a future
   callback-style native into a task. No callback module is exposed.

The lead decided the technical items of the research on d11412fb: the cap
default is `min(cpus, 8)` with its flag and env names settled in planning, fs
stays synchronous, and every command entry runs in a root task, the only
synchronous bridge.

## The owner's rulings

Typed 2026-12-30 and relayed by dotfiles-59, recorded on d11412fb (note
d8faca8b), copied as written there:

> Q25: YES to the three-layer design: a tokio event loop, Neovim-style
> structured tasks, plain yielding functions, no exposed callback API, and
> task.await as the one bridge. Q23b: YES to a global --log-order
> stream|grouped|auto flag. auto on a terminal streams each line with its task
> prefix; auto when piped or in ci writes one block per task as each task ends.
> A command with its own live view (the doctor) keeps that view. A failed task
> prints its full output and its command at once, and in stream mode again in
> an end summary. --json stays the machine mode. Q21 yes (plain functions, no
> promise type; subtasks are children of the check task, as in the sample). Q22
> capture a child that writes to the terminal and prefix its lines. Q24
> doctor({ name = { title, check, fix, requires } }), with no fix for a
> report-only entry. Planning waits on spike 90f2b9ff.

## What the prototype was

A throwaway workspace built dev from trunk `d628efd7856a` twice per target.
The baseline is `cargo build --release --locked --bin dev` with the feature
off. The second build adds a cargo feature that enables `mlua/async`, `tokio`
(features `rt`, `time`, `process`, `io-util`, `sync`, `macros`) and `notify`
8.2.2, and runs `main` inside `LocalSet::block_on` on a current-thread
runtime. With the feature off the code is trunk's.

An example binary registered async natives in the real dev Lua state
(`runtime::new()`, so the real `set_interrupt` hook at `src/runtime.rs:109`):
a timer, a child process wait, a piped line reader that works as a `for`
iterator, and a native that calls a Luau callback. A `spawn`, `join` and
`cancel` trio ran Luau functions in tasks on the `LocalSet`. The measurement
script (`dev -l`) counted crates with `cargo tree -e normal,build`, read file
sizes and timed 40 runs of each binary after 3 warmup runs.

Two ci runs hold the evidence. Run a5c400 ran the pipeline on `linux-rust`,
`macos-rust` (an x86_64 macOS VM) and `windows-rust`. Run a00800 reran the
scenarios on `linux-rust` after a fix described under cancellation.

## Measurements

Each table reads from run a5c400, job `asyncspike`, on the named target.
Startup is a median of 40 runs in milliseconds with the minimum in brackets.
"Without" is the baseline build, "with" is the build with the runtime.

Linux (`linux-rust`, x86_64):

| Measure | Without | With | Run |
|---|---|---|---|
| Crates (`cargo tree`) | 303 | 309 | a5c400 |
| Release build | 3m 26s | 2m 23s | a5c400 |
| `dev` size, bytes | 13,649,784 | 13,787,480 | a5c400 |
| no-op startup (`-l`) | 1.90 (1.64) | 2.62 (1.87) | a5c400 |
| no-op startup (`--version`) | 2.97 (1.02) | 5.06 (1.49) | a5c400 |

macOS (`macos-rust`, x86_64 VM):

| Measure | Without | With | Run |
|---|---|---|---|
| Crates (`cargo tree`) | 291 | 296 | a5c400 |
| Release build | 19m 24s | 16m 00s | a5c400 |
| `dev` size, bytes | 11,874,560 | 11,961,376 | a5c400 |
| no-op startup (`-l`) | 32.76 (17.07) | 44.07 (11.54) | a5c400 |
| no-op startup (`--version`) | 43.67 (10.96) | 49.76 (17.67) | a5c400 |

Windows (`windows-rust`, x86_64):

| Measure | Without | With | Run |
|---|---|---|---|
| Crates (`cargo tree`) | 299 | 305 | a5c400 |
| Release build | 10m 22s | 7m 58s | a5c400 |
| `dev` size, bytes | 13,873,664 | 14,040,064 | a5c400 |
| no-op startup (`-l`) | 24.54 (17.70) | 24.64 (18.78) | a5c400 |
| no-op startup (`--version`) | 24.37 (21.47) | 20.20 (16.28) | a5c400 |

What the numbers show:

- Crates: the runtime adds 6 on Linux (`inotify`, `inotify-sys`, `notify`,
  `notify-types`, `tokio`, `tokio-macros`), 6 on Windows (`mio`, `notify`,
  `notify-types`, `tokio`, `tokio-macros`, `windows-link`) and 5 on macOS
  (`notify`, `notify-types`, `objc2-core-services`, `tokio`, `tokio-macros`).
  `mio` is already in the baseline on Linux and macOS. That is about 2 percent
  of a 300-crate tree.
- Size: +137,696 bytes on Linux (1.0 percent), +86,816 on macOS (0.7 percent)
  and +166,400 on Windows (1.2 percent).
- Startup on Linux: the `-l` median grows by 0.7 ms and the `--version` median
  by 2.1 ms. The minimums differ by 0.2 and 0.5 ms. On macOS the medians grow
  by 11 ms (`-l`) and 6 ms (`--version`), and on Windows the `-l` median is
  flat and the `--version` median falls by 4 ms. Both run on VMs. On macOS the
  spread between the median and the minimum is 16 to 33 ms, and on Windows the
  `--version` median falls, which a cost cannot do, so those numbers are too
  noisy to give a cost for the runtime there. Read Linux as a few milliseconds
  at most on a command that takes 2 to 3 ms, and the other two systems as not
  measured to a useful precision.
- Compile time is not resolved. The build with the runtime ran second in the
  same job and finished faster on all three targets, so build order dominates
  and the table does not give the cost of the six crates. A figure needs both
  orders on each target. Card 3808408d holds that gap.

## Interrupts, Ctrl-C and exit 130

Source: `src/runtime.rs:109` installs `set_interrupt`, which raises the
`interrupted!` error at the next VM instruction once a signal is pending.
`src/native/signals.rs:396` installs the handlers on Unix, and
`src/native/signals.rs:389` installs nothing on Windows.

On Linux and macOS an orchestrating process sent SIGINT with `kill` (another
process, the `Sender::Process` path in `signals.rs`). On Windows no handler
exists, so the scenario called `runtime::interrupt(2)` from a thread, which
tests the hook and the exit code and not a real console Ctrl-C.

| Case | Linux | macOS | Windows |
|---|---|---|---|
| CPU loop, no yield | 130, 10 ms | 130, 10 ms | 130, 20 ms |
| Child and timer tasks | 130, 10 ms | 130, 12 ms | 130, 10 ms |
| Timer, nothing wakes the loop | 130, 1706 ms | 130, 1710 ms | 130, 1719 ms |

All rows are run a5c400, and the Windows column is the simulated interrupt.
Each cell is the exit code and the time from the signal to the process end.

The answers:

- `set_interrupt` works inside a coroutine that an `AsyncThread` drives on the
  `LocalSet`. The hook raises, `runtime::is_interrupt` recognizes the error,
  and `interrupt_code()` gives 130.
- The hook only runs while Luau runs. A task parked on a native future runs no
  VM instruction, so the third row shows the signal noticed only when the 2 s
  timer ended (1.7 s after the signal). The loop needs a wake. The signal
  thread (`on_signal`, `signals.rs:226`) can call `Notify::notify_one`, and the
  prototype did so, which gave the 10 ms rows.
- On Linux in run a5c400 the wake won and the loop cancelled the tasks. On
  macOS and Windows the resumed coroutine hit the hook first. Both end at 130.
- Windows has no handler today (`docs/modules.md` says a Ctrl-C ends dev with
  the console's own status, not 130). The design does not change that, and a
  real console Ctrl-C was not tested.

## Cancellation needs cooperation from each native

In run a5c400 the grandchild process of an interrupted task survived on all
three targets (its marker file was written, control run confirmed the marker
works). Dropping the `AsyncThread` does not drop the Rust future that the Luau
wrapper holds: `mlua-0.12.3/src/thread.rs:818` only terminates a yielded thread
when its `recycle` flag is set, and `into_async` does not set it.

Run a00800 (Linux only) gave each task a cancel token that the async natives
select on (`tokio::select!` between the child wait or timer and the token).
`cancel` raises a `cancelled` error at the native, which drops the child, and
`kill_on_drop` kills it. The marker was not written. macOS and Windows were not
rerun with the token, so `kill_on_drop` on those two (a process kill through
the OS API) is unmeasured.

The design consequence is the `Task:cancel()` of the research note: cooperative
and sticky, raised at a yield point by each native, never by dropping the
thread.

## Concurrency and the yield model

Run a5c400, all three targets, one `LocalSet`: a timer, a child process wait
and a piped line reader (`for line in iter`) ran as three tasks in 306 ms on
Linux, 371 ms on macOS and 318 ms on Windows, against 900 ms run one after
another. Each yields from a Luau coroutine, so authors write plain calls.

An mlua async function is a Luau wrapper that calls `coroutine.yield`
(`mlua-0.12.3/src/state/raw.rs:1621`). Every function between the task and the
native must be a Luau function, which explains the callback results below.

## Natives and callbacks that cannot yield

Measured in run a5c400 (the same on all three targets) with a yielding native
inside each form:

| Form | Result |
|---|---|
| Native taking a callback, `Function::call` | cannot yield |
| Native taking a callback, `call_async` in an async native | can yield |
| `table.sort` comparator | cannot yield |
| `string.gsub` callback | cannot yield |
| `__index` and `__tostring` metamethods | cannot yield |
| `__call` metamethod, `pcall`, `xpcall` | can yield |
| `for` over an async native or a yielding Luau iterator | can yield |
| `coroutine.wrap` around a yielding native | breaks |
| The main chunk called with `Function::call` | cannot yield |

The error is `attempt to yield across metamethod/C-call boundary`. Inside a
`coroutine.wrap` the first resume returns mlua's pending marker instead of the
result. dev has no `coroutine.` use in `luau/` or `src/` today, so nothing
breaks, but `@dev/task` must forbid it around yielding natives. The last row
means a sync call of an async native outside a task raises, so "block outside a
task" needs its own sync path, or every entry runs in a root task as the lead
decided.

The sweep of `src/` for Rust that calls a Luau function (`rg 'call::<'` and
`Function` arguments) gives these sites, each a cannot yield point today:

| Site | What calls Luau |
|---|---|
| `src/runtime.rs:282` | `require` runs a module's top-level chunk |
| `src/runtime.rs:414` | `dofile` runs a file's chunk |
| `src/runtime.rs:435` | `run_cleanups` runs each `os.on_exit` function |
| `src/runtime.rs:517` | `print` calls `tostring` (and any `__tostring`) |
| `src/native/os.rs:953` | `os.capture_timed` `on_text` callback |
| `src/native/http.rs:642` | `http.download` `progress` function |
| `src/native/regex.rs:186` | regex `replace` with a function |
| `src/main.rs:92` | the `-l` script chunk |
| `src/main.rs:117` | the test runner's `finish` |
| `src/main.rs:143` | `@dev/cli` `main`, the root of every command |

`src/runtime.rs:329` and `:341` build the module-call trace wrapper at load.
They never wait, and the wrapper they build is a Luau function that calls the
wrapped one, so it can yield. `src/luau.rs:487` (`each`) is a test fixture.
`src/native/spec.rs:257` and `:527` only check that a field is a function.
`src/native/os.rs:1134`, `src/native/term.rs:744` and `:799` register cleanups
that are Rust code (`stop_spawned` at `src/native/process.rs:1115` and the
terminal restore).

What each site needs:

- `src/main.rs:143` and `:92` become a root task (`call_async`), which the
  lead already decided.
- `src/runtime.rs:282` and `:414` stay sync unless a module top level must
  wait. A module that waits at load is a smell, and the rule "top level never
  waits" is cheap to state.
- `src/runtime.rs:435` runs after the root task ends, so the cleanups need their
  own cleanup task or must stay non-waiting. Today's cleanups call
  `fs.remove` only (`luau/dev/cmd/upgrade.luau:172`,
  `luau/dev/board/release.luau:181`).
- `os.capture_timed`'s `on_text` (`luau/dev/board/check.luau:1096`),
  `http.download` progress, regex `replace` and `print` never need to wait.
  The one `on_text` caller body only prints a note
  (`luau/dev/board/wiring.luau:479`, `:867`, `:1275`).

The Luau builtins in dev's own code, by callback body: every `table.sort`
comparator (for example `luau/dev/help.luau:224`, `:736`,
`luau/dev/board/audit.luau:159`, `luau/dev/board/pomb.luau:1407`) compares
values, and every `string.gsub` function callback (`luau/dev/help.luau:185`,
`luau/dev/board/store.luau:35`, `luau/dev/board/pomb.luau:3137`,
`luau/dev/board/cli/read.luau:782`, `luau/dev/pkg/init.luau:138`) formats a
string. None waits on a process, a peer or a clock, so none needs to yield. A
lint rule can keep it that way. The comparators and callbacks listed
here were read at the sites named. `table.sort(found, older)` in
`luau/dev/board/stale.luau` and `inbox.luau:121` pass a named comparator that
was not read.

## What the prototype did not test

- fs watch through `notify`: the crate was linked and counted, never run.
- `ureq` in `src/native/http.rs`: it blocks a thread, so it needs
  `spawn_blocking` or a worker thread. Not built.
- Output capture and the task prefix (Q22), the progress map and
  `--log-order`: not built.
- A real Ctrl-C at a terminal on any target, and any Windows console signal.
- macOS on arm64 hardware (the macOS target is an x86_64 VM).
- Compile time of the added crates in isolation (card 3808408d).
- The cancel token on macOS and Windows.

## Go or no-go

Go, with five conditions that planning d11412fb carries.

The numbers support it. The runtime adds 5 to 6 crates (about 2 percent), 0.7
to 1.2 percent to the binary and a few milliseconds at most to a no-op start
on Linux, with the VM targets too noisy to show more. The same three
scenarios (concurrent children and pipes, a yielding callback through
`call_async`, an interrupt that ends at 130) ran on Linux, macOS and Windows
through one mlua async plus tokio setup. That is measured. That it scales
to dev's full native surface is inferred from those scenarios and from the
call-site sweep above.

Conditions:

1. Cancellation is cooperative in every waiting native (a token per task),
   never by dropping a thread.
2. The signal thread wakes the loop, which the VM hook cannot do.
3. The ten call sites above are settled as listed, and `@dev/task` bans
   `coroutine.wrap` and `coroutine.create` around yielding natives.
4. Windows keeps no signal handler under this design. Planning must decide
   whether a console handler is in scope, as a task tree cannot report 130
   there today.
5. The compile-time cost is measured in both build orders before the
   dependency lands (card 3808408d).
