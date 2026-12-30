# Output contract for every command-line tool

This contract says what a tool prints while it works. It is built on code
reviews of how dev and its neighbours print today and on a survey of about 25
tools. `design/cli.md` holds the wider design of record and points here for
the output rules.

## The reasons

- Progress shows a person what is happening in a clean, beautiful and concise
  way, without spam. A command that sits and says nothing is a defect.
- Verbosity has four counted `-v` levels, as ssh does, extended to four.
- A generic logging interface in dev's API captures stdout and stderr apart.
  The API is simple enough that every implementer can use it.
- One reporter per tool carries every command, so one place controls `-vvvv`,
  `-q`, logging to a file and the rest.
- A line printed on a timer every 30 seconds is the wrong approach. A tool
  streams to stdout and stderr or logs to a file instead.
- The standard is codified in a skill and a human-readable doc, for future
  tools to meet it.

## The contract

Streams:
- stdout holds the result only, and is the same bytes at every verbosity from
  default to `-vvvv`. `-qq` and `--silent` empty it as well. `--json` and
  every other machine format are never touched by progress.
- Everything else goes to stderr.
- Each stream is tested for being a terminal by itself. An agent or a script is
  the case without a terminal. No tool sniffs the environment for
  agents.

Levels:

| Level | With a terminal | Without a terminal |
|---|---|---|
| `-qq`, `--silent` | nothing at all, the exit code is the answer | the same |
| `-q` | errors, and data the command was asked to produce. No progress, no notes, no final step lines | the same |
| default | one live line (spinner, label, elapsed time) with the newest detail line beneath it, then one final line per step | no control codes, no line driven by a timer, one plain line when a state changes |
| `-v` | steps, details and retries stay as plain lines | the same lines |
| `-vv` | also each external call, a program or an HTTP request, with its status and time | the same |
| `-vvv` | also the debug output of the programs the tool starts, such as ssh's | the same |
| `-vvvv` | also the tool's own internal traces, request bodies included | the same |

Secrets are masked at every level.

Flags every tool carries:
- `-q`, and `-qq` with `--silent`.
- `-v`, counted to four, with the environment variable `VERBOSE` as its
  fallback. The variable holds a number from 0 to 4. The values 0, empty, `no`
  and `false` mean off, and any other text means 1. The count of `-v` flags
  wins over the variable. A tool passes its level to the programs it starts as
  `VERBOSE=N`, so one name carries a run's level down through every tool it
  starts. A name per tool is rejected: no tool reads one and each parent
  would have to translate it. Offering both is rejected too: it adds an
  order of lookup for no caller.
- `--log FILE`, which appends the full detail whatever the screen shows and
  whose path is printed when the command fails.
- `--color=auto|always|never`, with `NO_COLOR`, `FORCE_COLOR` and `TERM=dumb`
  honoured and the flag winning.
- A progress override that forces or turns off the live line.

A failed step prints its last lines, so a hidden detail is never lost. Under
`-q`, held notes print when a command fails with no error line.

A tool prints no plain progress line on a timer when it has no terminal.

## The dev API, in outline

One small Luau surface that every command author uses, with the runtime doing
the rest:
- a call for the result, which is stdout
- `say`, `warn` and `error` for people, which are stderr and obey the level
- a step: start with a label, `detail(line)` for the newest line, an ending for
  done and one for failed
- one call that runs a program under a step, returns its stdout and its stderr
  apart, and shows its newest line as the detail

The spinner and the progress step are one thing. A name other than `detail` is
settled by proposing two or three names with a line each.

## The other tools

- ci: one reporter in the client that every command carries, with the same
  levels, flags and file logging. Without a terminal and without flags it
  prints the bytes it prints today, and agents depend on them.
- pomb: `pomb serve` and `pomb upgrade check` replace the bare start and the
  hyphenated verb, with the service units changed in the same release. The
  board commands get the reporter.
- Any other tool carries the same flags and levels.

## Keeping it

- A skill states this contract for every future command-line tool, and a
  human-readable doc holds the design and the API.
- Each tool has tests that hold stdout the same at every level, that let no
  escape byte reach a pipe, and that never print a token.
- A lint in dev fails a command that starts a slow program, such as ssh or ci,
  without a step.
