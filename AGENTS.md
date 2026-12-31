# dev

`docs/conventions.md` is dev's ratified convention doc. Where it conflicts
with a generic style guide on how dev commands, `.dev` Lua or CI are written,
it wins.

| For | Read |
|---|---|
| Rules for dev commands, `.dev` Lua and CI | `docs/conventions.md` |
| How command files become commands, and the `dev_command` spec | `docs/commands.md` |
| Checks, tests, releases and the lint-set template rule | `CONTRIBUTING.md` |
| What dev is and where to start | `docs/overview.md` |
| The board and its subcommands | `docs/boards.md` |
| Running a command elsewhere | `docs/remote.md` |
| Porting a bash command to Luau | `docs/porting.md` |
| The design of record for dev's command tree, help, output, lint and test | `design/cli.md` |
| The async design: event loop, structured tasks and the spike's measurements | `design/async.md` |

Every `docs/*.md` page is also a help topic, so `dev help conventions` prints
`docs/conventions.md`. A folder `docs/NAME` that holds `README.md` is one help
topic too: `dev help NAME` prints its front page and lists its members, and
`dev help NAME MEMBER` prints `docs/NAME/MEMBER.md`. The exception is a page the
lint sync manages, which `.dev/sync-base/docs` lists (`CODING.md`, `STYLE.md`
and `TESTING.md`). It is no help topic, and `build.rs` and the doc checks read
that same list.
