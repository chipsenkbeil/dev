# boards: Read and update a project's board, with every dev board subcommand

`dev board` reads and updates the project's kanban board, so an agent never
handles the board's API. It is machine-local: `--remote` and root refuse it.

```
dev board status
dev board init
dev board ls --column ready
dev board next
dev board add "Name the new thing" --column backlog --description "why" --size 2 --done-when "it works"
dev board ls --size 3+
dev board size 8af0e001 1
dev board add "Name" --size 1 --problem "why" --done-when "it works" --label needs:lead --label docs
dev board add "Name" --size 1 --problem "why" --done-when "it works" --checks "dev lint" --checks "dev test"
dev board label 8af0e001 --remove needs:lead
dev board ask 8af0e001 --question "Which way?" --choice "Ready=Take the first" --choice "Icebox=Park it" --recommend 1 --why "Only you can choose" --list taste
dev board answer 8af0e001 --choice 2 --via typed --quote "Take the second one." --unchanged "The plan stands."
dev board stale --days 7
dev board lint
dev board note 8af0e001 "Tests pass, landing now."
dev board note 8af0e001 --kind decision --as reviewer "Keep the two flags separate."
dev board note 8af0e001 --file note.md
dev board notes 8af0e001
dev board diff 8af0e001 luau/dev/board/diff.luau
dev board diff 8af0e001 --from 1a2b3c4d --stat
dev board show 8af0e001
dev board edit 8af0e001 < plan.md
dev board checks 8af0e001 "dev --remote lint" "dev --remote test"
dev board check 8af0e001
dev board check 8af0e001 --expect-fail --timeout 2400
dev board review 8af0e001 --kind code --by reviewer --rev @
dev board lift 8af0e001 --reason "one LOW docs finding is left"
dev board land 8af0e001
dev board allow 8af0e001 test-edits ci-edits --reason "tests only"
dev board allow 8af0e001 none --reason "it is spent"
dev board tests 8af0e001 one_should_be_one tests::two
dev board paths 8af0e001 src/a.rs src/b.rs
dev board outcome 8af0e001 "Two-line cards print in full."
dev board outcome 8af0e001 --rename 2 "A tick shows in show." --reason "it was vague"
dev board outcome 8af0e001 --tick 2
dev board outcome 8af0e001 --untick 2
dev board outcome 8af0e001 --delete 2 --reason "never achievable"
dev board outcome 8af0e001 --convert
dev board note 8af0e001 --edit 3ff0e006 "Tests pass, landed as abc123."
dev board note 8af0e001 --delete 3ff0e006
dev board move 8af0e001 progress
dev board order 8af0e001 3ff0e006
dev board take 8af0e001 --as project-alt/boardls
dev board release 8af0e001
dev board session --orders "Clear the board, then stop"
dev board session
dev board session --end
dev board sync
dev board wait --for ready
```

`dev board note` refuses a flag it does not declare, before or after the text,
with exit 2 and no note posted. Quote text that holds a flag-shaped word, or put
it after a literal `--`. Give `--reason` one quoted argument, as in
`outcome --rename 1 "New" --reason "why"`.

A board refusal that dev raises after it has read the words prints its reason
alone on standard error, after the words `dev board` and the subcommand, and
exits 2. A caller that reads only the last line sees the reason, and the usage
line adds nothing to a reason that names the words. A spec refusal, an unknown
flag, a flag with no value or a single flag given twice, keeps the reason and
then the usage line.

`dev board outcome` takes the outcome text, and the text after `--rename`, as
one quoted argument. It refuses a second text argument and says to run
`outcome` once per outcome.

A project's `.dev/standalone/` is reserved for shell that must run where dev
cannot, such as a production server. Line 2 of each script there reads
`# standalone: runs on <where>, where dev is absent`. `dev lint` fails on any
other `.sh` under `.dev`, except in `commands/` and `helpers/`.

`dev board land` refuses a commit that adds a file under `.dev/standalone/`
unless the card carries the `standalone-ok` label. The refusal names the file.

Only the owner adds that label. `dev board label` refuses to add it when
`DEV_AGENT` is set, while removing it stays allowed. An agent that needs a
standalone script files a `needs:human` card instead.

## Opting in

A project uses a board when `.dev/config.toml` has a `[board]` section:

```toml
[board]
backend = "pomb"
name = "proj"
```

`backend` is `pomb` or `local`, and `name` defaults to the project
directory's name. The `local` backend keeps the board in a file (see Local
boards below).

`dev board status` prints the backend and the board. Without a `[board]`
section it prints `This project has no board.` and exits 1, and every other
subcommand says the same and exits 1.

The server and the token live once in the user file
`~/.config/dev/config.toml`, never in a project file:

```toml
[board.pomb]
url = "https://pomb.example.com"
token = "pass:secrets/worker/token/pomb.example.com"
lead_token = "pass:secrets/lead/token/pomb.example.com"
reviewer_token = "pass:secrets/reviewer/token/pomb.example.com"
verifier_token = "pass:secrets/verifier/token/pomb.example.com"
field_prefix = "runner"
```

dev reads `[board.pomb]` from the user file alone, so a repository cannot send
the token to another server.

`field_prefix` names the four custom fields dev reads and writes on a Pomb
board: `checks`, `allow`, `tests` and `files`. It defaults to `dev` when
`board.pomb.field_prefix` is unset. The key of a field on the wire is the
prefix, a dot and the name, so the default gives `dev.checks`, `dev.allow`,
`dev.tests` and `dev.files`, and `field_prefix = "runner"` gives
`runner.checks` and the rest. A local board keeps the bare names whatever the
key says.

dev reads a card through one key, so the prefix must match the one the other
tool on the board uses. A card whose fields hold a `<other>.checks`
key and none under the configured prefix is not read as a card with no checks.
`dev board check` and a move to Ready refuse it with one sentence that names
both prefixes: `The card's checks sit under the prefix "other", but dev reads
the prefix "dev", so set board.pomb.field_prefix to the one the other tool on
the board uses.` A card with no checks key under any prefix still reads as
having no checks rows.

## The token

`[board.pomb] token` in the user file is a reference that starts with `pass:`,
`keychain:`, `age:`, `env:`, `file:` or `sops:`, as `dev.secret` reads them
(`dev help modules`). A missing token, or one with none of those prefixes,
stops the command with `Set [board.pomb] token in ~/.config/dev/config.toml to
a reference that starts with pass:, keychain:, age:, env:, file: or sops:.`

A `pass:` reference is read through `dev.secret`, which decrypts the entry with
`gpg` and never runs the `pass` script. The read has no prompt and a 10 second
bound, so a locked store fails at once with `Board unavailable: The password
store is locked or has no entry ...` instead of waiting on a pinentry.

A `file:` reference names an absolute file, such as
`file:/run/devbox/pomb-lead-token`, for a token another tool provisions. The
file must be readable by its owner alone (mode 0400 or 0600) and hold the
token, and one trailing newline is dropped. dev never writes it, so
`dev self config` keeps the reference as typed.

A `sops:` reference, `sops:PATH#KEY`, reads the key `KEY` from a file that
`sops` encrypted, such as `sops:~/secrets/tokens.yaml#KEY`, so a token that
lives in a repository needs no copy. `PATH` is absolute or starts with `~/`.
dev runs `sops decrypt --extract` on the whole file, so each process that reads
it may ask for a hardware key touch. A file with no such key says the checkout
may predate the key and names the file. dev never writes it, so
`dev self config` keeps the reference as typed.

A `keychain:`, `age:`, `env:`, `file:` or `sops:` reference is read once per
process, with no prompt of dev's own, and skips the lock and the Keychain cache
below. A read that fails says `Board unavailable: Cannot read the Pomb token
from REF: REASON.` A bad reference never heals by waiting, so a write is never
queued for it.

The three board helpers, `passlock`, `keychain` and `keepalive`, are Luau
modules of `dev.board`, and `dev __board NAME` is their hidden entry point.
The keep-alive loop of a claim takes the token reference as its argument. It
picks its token in the shared order of a board request: the agent key, then
`DEV_BOARD_TOKEN`, then the role token file of the holder. Only when none of
them is set does it read a `pass:` token through `passlock` and any other
reference through `dev.secret`, with no prompt.

`dev __board passlock` reads a `pass:` entry under one kernel file lock on
`/tmp/dev-pass-<uid>.lock`, taken with `flock` or, where that is missing,
`lockf` (macOS). Concurrent dev calls and keep-alive ticks queue instead of
crowding the hardware key.

- wait: up to 2 minutes for the lock, then it exits 124 like a timeout.
  `DEV_PASS_LOCK_SECS` changes the bound.
- read: a store that cannot be read, or a `gpg` that outlives 10 seconds,
  exits 1 with the reason on standard error.
- dead holder: the kernel frees the lock when its holder dies, so nothing
  takes it over.
- reads: a dev process reads each entry once, while the keep-alive loop reads
  it on every tick.

On a machine with `/usr/bin/security` (macOS), the Keychain answers a `pass:`
reference before the password store. `dev __board keychain` keeps the token as
a generic password named `dev-pomb-token:<entry>`, one item per `pass:` entry.

`dev __board passlock` reads the Keychain first, with no lock and no hardware
key. On a miss it reads the entry under the lock and stores the token.

The item is created through `security -i`, which takes the command on
standard input to keep the token out of every argument list. It is created
with `-T /usr/bin/security` to make reading it raise no prompt.

Every Keychain call runs under a 3 second timeout. Any failure, a locked
keychain included, falls through to the password store. A machine without
`security` reads the store alone.

When Pomb answers 401 to a token from the Keychain, dev deletes the item,
reads the store once and repeats the request once, to replace a rotated token.
A delete that fails ends the retry, and the 401 is reported. The keep-alive
loop does the same on a tick.

`DEV_AGENT_KEY` carries the handle of an agent key (see Agent keys below).
When it is set and not empty, every board request sends that key and nothing
else, whatever the other settings and variables hold.

`DEV_BOARD_TOKEN` carries a role token a lead issued. When it is set and not
empty, and no agent key is named, dev board sends it in place of the configured
`token` and reads neither the password store nor the Keychain. The keep-alive
loop does the same on a tick.

When `DEV_BOARD_TOKEN` is unset or empty, dev reads the token file for the
current `DEV_AGENT`, then the configured `token` as above.

A 401 under an agent key or either role token is refused, with no retry and no
fallback to the configured `token`. The refusal says:

- `The agent key was refused by Pomb.` for the key.
- `The issued token in DEV_BOARD_TOKEN was refused by Pomb.` for the variable.
- `The role token file for DEV_AGENT was refused by Pomb.` for the file.

An expired file is refused the same way, with ``The role token file for
DEV_AGENT expired. Mint it again with `dev board token mint`.``

### Role tokens: token-mint

`dev board token mint --role ROLE --as NAME` gives a runner a role token when
a lead starts it by hand. It prints the role, the `agent-N` label and the
expiry, never the token. `--hours N` sets the lifetime, from 1 to 8 hours and
8 by default. Pomb still caps it at the owner's limit for the lead's children
and never past the lead's own expiry. When Pomb refuses the lifetime as above
that limit, the command says so and names `--hours`.

The command makes two calls:

- `GET /api/v1/agent-roles` reads the role's id by name.
- `POST /api/v1/auth/tokens/children` with `{name, role_id,
  expires_in_hours}` and the lead token (`lead_token`) issues the token.

The token goes to a file named by a SHA-256 hash of NAME, mode 0600, in a
directory of mode 0700. The directory is `$XDG_RUNTIME_DIR/dev/tokens` when
that variable is an absolute path, else `dev/tokens` under the state
directory.

The file holds the token on its first line, the expiry in Unix seconds on its
second and the role on its third, as in:

```
pomb_0123456789
1767225600
implementer
```

A file with no third line holds no role, as every file minted before the role
line and every agent key file does. Every mint deletes the expired files it
finds there.

Pomb limits each issuer to 20 mints and then one every 2 seconds, and answers
429 `rate_limited` past that. A mint waits the `Retry-After` seconds, or the
`retry_after` of the body, or one second, each wait cut at 5 seconds, and sends
again up to 30 times within 60 seconds of waiting. Other requests keep the 3
retries and 10 seconds below. A 429 that outlasts the budget fails naming
Pomb's mint limit.

The lead then starts the runner with `DEV_AGENT=NAME` and no token in its
environment or prompt. NAME is the claimant name, so it follows
`repo/role[/card]`.

The command runs only for a lead, and so does `delete`. Both read one helper,
which counts a `DEV_AGENT` as the lead when its role segment (the second) is
`lead`, as in `proj/lead`, or when it holds no slash and stdin is a
terminal. Any other role is refused. On a Pomb board init runs only for a lead
too, and `--admin` is not held to that guard.

The guard reads a name that any process can set. A process that sets
`DEV_AGENT` to a lead name passes it. A name with no slash counts as the lead
only at a terminal, and a name with a slash counts by its role segment alone.
Pomb checks the token on every call, so the token permissions are the real
limit on what a non-lead process can do.

Without an agent key, the name still picks a credential: a name whose role
segment is a reviewer or `verifier` sends `reviewer_token` or `verifier_token`
when the user file sets one, so any process can take that token by naming
itself so. Under an agent key (below) the name is only a label, and the key is
the credential Pomb checks.

Pomb refuses a name that a live token holds with a 409, and a name frees once
its token expires. dev shows that, an `unknown_role` and an `exceeds_grant`
in plain words.

Minting again for a running runner is described under token-remint, and
`token revoke` ends a token early. A retry of a card reuses its name, so it
revokes the earlier live token first or waits for it to expire.

The token goes to curl on standard input as a config line. It is in no
argument list, no file and no output, `-v` and `-vv` included, and in no
environment variable but `DEV_BOARD_TOKEN` itself. The commands of the checks
rows that `dev board check` and `dev board land` run start without
`DEV_BOARD_TOKEN`, without `DEV_AGENT_KEY` and without each variable that an
`env:` reference in the user config's `token`, `lead_token`, `reviewer_token` or
`verifier_token` names.

### Agent keys

An agent key is a Pomb token for one reviewer or verifier agent, so Pomb tells
which agent wrote a review or a tick. The name an agent passes with `--agent`
is only a label, and the key is the credential. The harness that starts the
agent mints it, and the agent key is minted at dispatch and ends with the agent.

`dev __board agentkey mint KIND AGENT_ID` issues the key. It is hidden, runs
with `lead_token` as `dev board token mint` does, and is meant for a hook, not
for an agent. KIND is a review kind, `code`, `style` or `test`, which is issued
as the `reviewer` role, or `verifier`, issued as the `verifier` role. Any other
KIND exits 2 before a request. AGENT_ID is the id the harness gives the agent.

- The key is a child of the lead token named `agent-key/KIND/AGENT_ID`. It
  lives 8 hours, Pomb's ceiling, so a long review never outlives it. Pomb
  refuses a lifetime above the issuer's `child_lifetime_hours` with a 400, and
  the command then names the key, the 8 hours it asked for and the limit, and
  writes no file. The owner raises that limit for the lead token in the
  browser.
- The token goes to a token file named for a handle, the hex of 16 random bytes
  from `os.random_bytes`, in the directory of the role tokens above. The
  handle is random, so an agent that only knows the id of another agent cannot
  work it out. A second file, named for the agent, holds the handle so the
  revoke finds it, and a process of the same user that can read the directory
  can read both.
- The command prints the handle alone, never the token, and writes no lead log
  line, because Pomb stamps each review and tick with the key's name.

`dev --agent-key HANDLE --agent NAME board review ...` sends the key. The global
flag exports `DEV_AGENT_KEY=HANDLE`, and a board call then sends that key in
place of the standing reviewer and verifier tokens, `DEV_BOARD_TOKEN`, the role
token file and the worker token. A handle with no file, an expired key or a key
Pomb refuses fails with a sentence that names the agent key, and never falls
back to another token:

- `The agent key has no token file. It expired, it was revoked or its handle is
  wrong.`
- `The agent key expired.`
- `The agent key was refused by Pomb.`

`dev __board agentkey revoke KIND AGENT_ID` deletes the child of that name on
Pomb and both files, and exits 0 when none is left. The harness runs it when
the agent stops. A crash skips it, and the 8 hour life bounds the key. Every
mint also deletes the expired token files.

The hook contract, which the dotfiles hooks build on: at the start of a
reviewer or verifier agent, run the mint with the kind that fits it and hand the
printed handle to the agent in its context. The agent passes
`--agent-key HANDLE` on every board call it makes. At the stop of the agent, run
the revoke. A check row starts without `DEV_AGENT_KEY`.

### Minting again when a token expires: token-remint

A role token lives at most eight hours, and Pomb answers 401 `token_expired`
once it ends. The runner holds no `tokens.issue`, so the lead mints again
with the same command, `dev board token mint --role ROLE --as NAME`.

Pomb deletes the account's expired issued tokens when it issues a child. An
expired token's name is free at once, and the new token reuses NAME with no
suffix. The file of NAME is replaced with the new token.

Only a live or suspended token of that name, matched without regard to case,
gets a 409 `name_taken`. The command refuses by naming NAME and leaves the file
as it was.

`dev board token mint --role ROLE --as NAME --renew` renews a live token in
one call. It deletes the live token of NAME on Pomb first and then issues the
new one, and it never deletes the file of NAME, so a reviewer that reads the
file between the two steps still finds a token. The new token replaces the
file once it is issued. Without `--renew` a live name is still refused.

A request refused with `token_expired` for the token it read from that file
reads the file once more:

- another token: it retries the request once with it.
- the same token: it fails with the expired message and makes no second try.

A token from `DEV_BOARD_TOKEN` or from the configured `token` is never retried
this way, and an expired one fails with the expired message as before.

dev does not mint an expired child again yet. The role on the third line of the
file is only a record of what was minted. Card 744cf592 adds the re-mint and
reads that role as a hint to check against Pomb, never as the source of the
role. Dispatch's own re-mint is a separate matter.

`dev board status` warns a lead who mints by hand. When a token file expires
within the hour or has expired, it prints a tokens: line with both counts, and
prints nothing when both are zero. A file holds no agent name, so the line
gives counts and never a name or a token. A dispatcher reminting the tokens
of the runs it spawns is a separate matter that the line does not cover.

### Closing an epic

`dev board move EPIC done` on a Pomb board reads the card with the worker
token first. The card may be `BOARD:PREFIX`, as in
`dev board move BOARD:EPIC done`, and dev reads the card and the Done column
on that board. When the card is an epic and the column is the Done column, dev
opens the board again with `[board.pomb] lead_token`, as `delete` does, and
sends the move with it, and never queues it when Pomb is unreachable. Pomb
grants `epics.manage` to the `lead` preset and above. A `DEV_AGENT` that is not
a lead is refused with `Only the lead closes an epic. DEV_AGENT NAME is
refused. Ask the lead.` before the move goes out, and an unset
`lead_token` exits 1 naming `epics.manage`. The move still refuses a child that
is open and an outcome that is unticked, and names the count and the outcomes.

### Ending a role token: token-revoke

`dev board token revoke --as NAME` ends the token that `token mint` issued as
NAME, once its run is over. The lead is refused as `mint` and `delete` are, by
the one lead helper.

The command makes two calls:

- `GET /api/v1/auth/tokens/children` reads the lead token's own child tokens
  and finds the one named NAME.
- `DELETE /api/v1/auth/tokens/children/{id}` revokes it.

Pomb lists and revokes only the children the calling token issued, so a token
the lead did not issue is out of reach.

Pomb answers 200 once the token is revoked. dev then deletes the file named
by the hash of NAME and prints `revoked the role token of NAME`.

A NAME that no live child holds, or a token that Pomb answers 404 for
(already gone), leaves nothing to revoke. dev exits 0, prints `Nothing was
left to revoke for NAME.` and deletes a stale file for NAME.

When Pomb refuses the revoke, dev prints the reason, exits 1 and keeps the
file.

### Agent roles and device pairings: agent-roles

Three commands give an outside model a token of its own: `dev board role add`
makes the agent role, `dev board role grant` grants it on boards, and
`dev board device approve` approves the model's device pairing as that role.
The lead runs them only when the owner asks, to leave each permission to the
owner's call. dev never picks a role name or a permission.

All three send the `[board.pomb] token`. They skip `DEV_BOARD_TOKEN` and the
role token file, and they never use the lead token. They run only for a lead,
by the one helper `token mint` uses, and a local board refuses them. A refusal
sends no request.

`dev board role add NAME --permission P...` posts `{name, permissions}` to
`POST /api/v1/agent-roles`, with one `--permission` for each permission, and
prints `added role NAME ID`, where ID is the first eight characters of the new
role's id. Pomb takes the call from a root token with the all grant. Any other
token needs the browser.

`dev board role grant NAME BOARD...` reads the roles and the boards, finds NAME
and every BOARD by name, and only then sends one PUT to
`/api/v1/agent-roles/ID/boards/BOARD_ID` for each board, which is a PUT and not
a POST. An unknown role or board exits 1 before the first write. Each grant
prints `granted NAME on BOARD` as it is made, so a refusal on the second board
leaves the first line printed. Pomb asks the token for `roles.grant` on a board
it holds.

`dev board device approve CODE --role NAME` reads whoami first. A token without
the `issues_roots` opt-in exits 1 and names the browser, and nothing is sent.
With the opt-in it posts the form `user_code=CODE&role_id=ID` to
`/device/approve` and prints `approved CODE as NAME`. `--role` is required,
to keep an approval from leaving a token with the all grant. Pomb
answers the approval with an HTML page, which dev reads as done on a 200 and
never prints.

A refusal prints one sentence and exits 1. It names Pomb's code
(`session_required`, `exceeds_grant`, `permission_denied`, `quota_exceeded` or
`unknown_role`), or the status and message of a 400. The 400 page of the
approval prints its status and a fixed sentence, never the page.

Three steps stay in the browser: the `issues_roots` opt-in, the permissions that
only a grant can hold, such as `tasks.edit_locked`, and the lookup page of the
device code. dev has no edit, list or delete of a role, no revoke of a grant
and no deny of a pairing.

### The lead log: lead-log

Four lead-only commands have no card to note on: `dev board token mint`,
`dev board token revoke`, `dev board limits` with `--set` or `--mode`, and
`dev board column`. Each leaves its record on one card labelled `lead-log`,
named `Lead log`, which sits in Done. The first logged action makes the card
there, and every later one finds it by the label.

Once the command has succeeded, it adds one `status` note to that card. The
note is the time in UTC, `DEV_AGENT`, then the command and its arguments, for
example `2026-12-17T08:30:00Z dev/lead token revoke --as dev/runner/ab3c98b8`.
A command that fails or is refused writes no line, but a revoke that finds
nothing left to revoke succeeds and writes one. When the line itself cannot
be written, the command has already taken effect, so it prints why and exits 1.

The log is on the Pomb board only, as the four commands are. A local board
refuses them before anything runs.

### Reviewer tokens: token-reviewer

Pomb refuses a seat to a caller whose credential equals the card's live
owner's, and it compares tokens, never names. A reviewer on the shared agents
token would hold the implementer's credential, so each reviewer holds a role
token of its own.

- The standing tokens: `reviewer_token` and `verifier_token` in `[board.pomb]`
  are `pass:<entry>` references, as `lead_token` is. When the role segment of
  `DEV_AGENT` is a review kind followed by `-reviewer` (the kinds are
  `code`, `style`, `test` and `recheck`), dev sends `reviewer_token` in place
  of the `DEV_BOARD_TOKEN`, the token file and the shared `token`. When it is
  `verifier`, dev sends `verifier_token` in the same place and never
  `reviewer_token`. A runner, an implementer or any other name never sends
  either.
- With a standing token unset nothing changes: dev reads the token file of the
  name, then the shared token, and the lead mints per name as below. A verifier
  name with `verifier_token` unset reads its own token file, never
  `reviewer_token`.
- The lead mints one per reviewer name with `dev board token mint --role ROLE
  --as NAME`, for the code reviewer, the style reviewer, the test reviewer,
  the recheck reviewer and the verifier, for example
  `proj/<kind>-reviewer/f5f0e007`.
- The runner messages the lead with the role and name pairs before it
  dispatches only when no standing token exists. It never mints, reads or
  prints a token.
- A reviewer runs `dev board review` under `DEV_AGENT=NAME`, and dev reads
  the token file that the hash of NAME names. The runner passes NAME in the
  prompt, and no token reaches a prompt, an argument list or a log.
- A second round reuses NAME. While the earlier token lives, the lead mints
  again only after `dev board token revoke --as NAME` or its expiry.
- The seat read: `Backend:seats` reads the card seats from the task, with `GET
  /api/tasks/ID`, and returns a list of `{name, holder, role, verdict,
  revision}`. A seat that has not answered has no verdict and no
  revision, and a task with no `seats` key gives an empty list. A failed read
  returns nil and the reason. A local board keeps each card's seats in its
  board file, so the same read returns them there: a claim adds the default
  seats open, and a review answers its seat with the verdict and the commit.

## Which token each tool holds

Pomb groups permissions into four presets, each holding the one before it:
`read`, `work`, `lead` and `admin`. A token holds a preset or a custom
permission set, on all boards or on an assigned few.

Each tool holds the smallest preset that covers its calls, on the boards it
works.

- lead session: `lead_token`, preset `lead`.
  - calls: everything `work` does, plus `boards.create`, `columns.create`,
    `columns.edit`, `columns.reorder`, `fields.create` and `colors.edit` (for
    `init`), `tasks.bin` (for the `dev board delete` command),
    `subtasks.delete` for `outcome --delete`, and
    `epics.manage` for closing an epic, and `seats.manage` for
    `seat reset`.
  - deletes: `tasks.bin` sends a card to the bin for 30 days, and
    `subtasks.delete` removes any outcome.
- subagent and runner: `token`, preset `work`.
  - calls: every read, `tasks.create` (add), `tasks.edit` (edit, labels,
    fields, restore), `tasks.move`, `tasks.claim` (claim, heartbeat,
    release), `subtasks.edit`, `subtasks.check`, `comments.write` and
    `links.write`.
  - deletes: its own comments and links. It deletes no card and no outcome.
    Pomb answers 403 `permission_denied` for `subtasks.delete`, and only the
    lead deletes either, with the lead token. Nobody deletes an outcome from
    Ready on, where outcomes are fixed.
- a dispatcher: preset `work` on its board.
  - calls: read the board, create and move cards, set fields and labels,
    comment, link, claim, heartbeat and release.
  - deletes: none. Its `init` needs `lead`, which the lead runs.
- a project's own agent: preset `work`, assigned boards only.
  - calls: the subagent's calls.
  - deletes: none. It never holds `lead`.

Every delete an agent holds is of its own work, except that only the lead
deletes an outcome. A mistaken comment or link never waits for the owner.

Deleting from the bin, emptying it, and every board, column or account delete
stay with the owner, who holds `admin`.

A card delete is token policy, not something dev enforces on its own. Only
the lead decides and does one, and Pomb refuses a `work` token with a 403
naming `tasks.bin`. A restore from the bin needs only `tasks.edit`.

The calls come from `luau/dev/board/pomb.luau`, a dispatcher's Pomb contract
notes and Pomb's permission catalog.

The review found no preset to change. The outcome delete is a Pomb right with
no dev call yet, and dev needs no token change for it.

## Laying out the board

`dev board init` brings the project's board to the standard, whether the
board is new or old. It adds what is missing, fixes what is wrong and never
deletes anything, so running it twice is the same as running it once.

It prints one line per change, and `Board X already follows the standard.
Nothing changed.` when there is none.

Every warning goes to standard error, like an error, and standard output keeps
the change lines that another tool may read. The warnings are the `Kept
column`, `Kept card` and `wears the disabled colour` lines, the two lines that
leave the agent roles (`not checked` and `left for --admin`), the line that
leaves the default seats, the line that leaves the colours enabled and the
line that names an unlisted first lane and the line that says Pomb has no
Waiting stage yet.

```
dev board init
dev board init --name ci
dev board init --admin
dev board init --dry-run
```

`--dry-run` previews the run on a Pomb board. It reads the board as a real
run does and prints the same change lines and warnings, then `board X: N
changes (dry run, nothing written)`, or the nothing-changed line when the board
follows the standard. Each counted change has one line, such as `locked the
outcomes of Ready`, and a real run prints the same line, so the count equals the
lines above it. It sends no POST, PUT or PATCH. A local board refuses it.

- It reads with the configured `lead_token` and never signs in, so it can run
  before an admin sign-in is approved. `--admin` with `--dry-run` signs in
  nowhere either, and prints a line saying so.
- A write cannot fail in a dry run, so it cannot say that the lead token would
  be refused one. It names only the steps whose reads the lead token cannot
  make, such as the agent roles list, as `left for --admin`.
- A column the run would add joins the later steps, so the lines for its stage
  and lock appear as in a real run.
- A board that does not exist yet gets the `created board` line and a warning
  that the later steps are not previewed.

What it lays out:

- the `landing turn` card in the Icebox, made once, to spare each runner the
  create at its first landing.
- columns: Icebox, Backlog, Ready, In Progress, Review, Verify, Release,
  Blocked and Done, in that order, with Done counting as done.
  - A missing board is made from Pomb's `agent project` template, and the
    missing columns are added and moved into place.
  - A column named In Review is renamed to Review with its cards kept,
    through `PATCH /api/columns/{id}`, to leave no card in a column that no
    longer exists. It renames no column but In Review.
  - On a Pomb board, it gives the Ready, In Progress, Review, Verify and
    Release columns the stages `ready`, `in_progress`, `review`, `verify` and
    `release` through `PATCH /api/columns/{id}`, so the role token's standard
    moves resolve. One line per column, such as `set the in_progress stage on
    In Progress`. A column that already holds a stage, even another one, keeps
    it. A local board has no stages and says nothing.
  - On a Pomb board, it adds a Waiting column left of Ready and gives it the
    stage `waiting` through `PATCH /api/columns/{id}`, once, found by that
    stage and never by name (an unstaged column named Waiting gets the stage).
    A Pomb that answers 400 to the `waiting` stage leaves the other columns as
    they are, warns in one line that it has no Waiting stage yet, and exits as
    usual. Run it again once Pomb is updated.
  - A rerun changes nothing.
  - A column it does not know stays, comes after Done and is reported as
    `Kept column "X", which is not part of the standard board.`
- lanes: the names in the `lanes` list of `[board]` in `.dev/config.toml`, in
  list order.
  - `init` makes each lane the board lacks at the end of the lane order, one
    line per change such as `created lane "Parity"`, and leaves the lanes that
    exist alone. A name matches without regard to case.
  - On a Pomb board, `init` says when the first lane is not in the `lanes` list
    and names it, to show where cards filed without `--lane` land. It changes
    nothing. Delete or reorder the lane in the Pomb UI.
  - It never renames, reorders or deletes a lane. A board with no `lanes` list
    gets none.
  - On a Pomb board the call is `POST /api/swimlanes`, which needs
    `swimlanes.create`, and only the lead token holds it. `init` uses the
    configured `lead_token` for every request unless `--admin` is given. The
    lead token may lack `roles.grant`, and the roles step then leaves its work
    for `--admin` without stopping the run, so the lead token makes the lanes.
    Under `--admin` the run stops at the lane step, after the other steps,
    when a lane is missing. It sends no lane request and names `lead_token`.
  - A local board gets the lane in the `swimlanes` list of its file.
- agent roles: the planner, implementer, reviewer, verifier, release and lead
  roles, granted to the board.
  - `init` first reads `GET /api/v1/agent-roles`, which needs `settings.read`
    only. When each of the six standard keys (a role's `standard` field) sits
    on a role whose `boards` list holds this board, it posts nothing and
    prints `agent roles unchanged`. A failed read counts as not granted, and
    when the post is then refused for `roles.grant`, `init` prints `Agent roles
    were not checked. The roles list could not be read.` with the read's
    failure in place of the line that leaves the roles for `--admin`.
  - Otherwise it posts `{"boards":[board id]}` to Pomb's
    `/api/v1/agent-roles/standard` right after the columns.
  - It prints `created agent roles` with the names the reply lists, or
    `agent roles unchanged` on a rerun, which is not counted as a change.
  - A role that exists keeps its template.
  - The post needs `roles.grant` and a board the token holds.
    The lead token can run init once the roles exist, as the post is then
    skipped. A `permission_denied` is shown with the missing permission, and an
    `exceeds_grant` as `Board refused: The token (role R) does not hold
    board X (ID), so it cannot be granted the standard roles. Add the board to
    the token.` with nothing created.
  - When the refused permission is `roles.grant`, `init` prints ``The agent
    roles are left for `dev board init --admin`.``, counts no change and goes
    on to the later steps, the lane step included. Any other refusal still
    stops the run.
  - A local board has no roles, so it says nothing.
- default seats: the `code`, `style`, `test`, `recheck-code`, `recheck-style`
  and `recheck-test` seats, each with the `reviewer` role, which a card
  created afterwards copies. `init` sets these default seats right after the
  roles.
  - It reads `GET /api/boards/ID/seats` and, when a seat is missing, puts the
    stored seats plus the missing ones back with `PUT`, so it drops no seat.
    Names compare without case. It sends no `PUT` when all six exist.
  - It prints `created default seats` with the names it added and counts one
    change, or says nothing on a rerun.
  - A 403 from the `PUT` prints ``The default seats are left for `dev board
    init --admin`.``, counts no change and goes on. Any other refusal stops
    the run.
  - The claim-time seat add stays for cards made before the default seats
    existed.
  - A local board has no board-level seats, so `init` says nothing.
- role refusals: a refusal reads the token's `role_name` from
  `GET /api/v1/auth/whoami`, once, and only then.
  - A `permission_denied` 403 and an `exceeds_grant` 403 name the refused
    permission or action and the role, as `This token (role implementer)
    lacks the tasks.edit permission`.
  - A token with no role gets the plain text with no role named.
  - A 401 with the code `token_expired`, matched on the code and never the
    message, prints `The role token expired. Mint it again from its issuer.`
- palette: yellow is `1 Pomodoro`, green `2 Pomodori`, blue `3 Pomodori`, red
  `>3 Pomodori` and white `Unsized`, with white as the default. A card keeps
  its colour in every column, so the colour is the only record of its size.
- colours that are on: white, yellow, green, blue and red are enabled.
  - Every other colour (orange, purple, magenta, cyan, brown) is disabled,
    one line per change such as `disabled orange`. Nothing is deleted.
  - A card that already wears a disabled colour keeps it and is reported on
    every run, one line each.
  - Pomb lets only an admin token change this. With the lead token a 403
    prints ``Left the colours enabled as they are, since this token may not
    change them. This token may not change this board, so run `dev board init
    --admin`.``, and the rest of the run still happens.
- size words off card names: a trailing `(yellow)`, `(green)`, `(blue)`,
  `(red)` or `(red, split)` comes off the name.
  - If the card is still white, has no colour, or has the colour that was the
    default when the run began (Pomb gave that to every card nobody
    coloured), the card takes the colour the word names.
  - A card with any other colour keeps it.
- limit group: when `GET /api/boards/{id}` lists no `limit_groups`, `init`
  posts `{"column_ids":[In Progress, Review ids],"limit":4}` to
  `/api/boards/{id}/limit-groups`.
  - It prints `created limit group In Progress and Review at 4`.
  - The columns the group holds come from `stages` under `[board.limits]`,
    read with the project file over the user file like `[board.columns]`:
    `stages = ["progress", "review", "verify"]`. The values are stage words
    from `[board.columns]` (default `["progress", "review"]`), and the list
    must hold `progress`. An unknown word or a list without `progress` is
    refused before any write with a sentence that names it.
  - A board whose one group holds In Progress and Review plus other columns
    (the old group that also held Verify) has it brought to the named stages:
    `init` sends `PATCH /api/boards/{id}/limit-groups/{group}` with the
    column ids and the group's own limit, and counts one change. It prints
    `narrowed limit group to In Progress and Review, dropped Verify` when it
    only drops columns, `widened limit group to In Progress, Review and Verify,
    added Verify` when it only adds them, and
    `set limit group to ..., added X, dropped Y` when it does both. A group
    that already holds exactly the named stages is no change and prints
    nothing. A group must hold both In Progress and Review to be touched.
  - Any other group is kept and `init` says nothing about it. When more than
    one group holds In Progress or Review, `init` warns with a message that
    starts `Left the limit groups as they are.` and narrows none.
  - A local board gets none and stays uncapped.
  - A 403 is shown with the `--admin` hint like the other changes.
  - `dev board limits` shows the result.
- limit mode: whenever the board has limit groups (found or just made) and its
  `GET /api/boards/{id}` `limit_mode` is `warn` or missing, `init` sends
  `PUT /api/boards/{id}/limit-mode` with `{"limit_mode":"refuse"}`, to make
  Pomb refuse a move over a limit for every client, not only for dev.
  - It prints `set limit mode to refuse`.
  - A board already on `refuse` gets no request and no line.
  - A 403 is only a notice, `Left the limit mode as it is`, and `init` keeps
    its exit code. A lead sets the mode later with `dev board limits --mode`.
  - A local board has no mode.
- labels: `needs:planner`, `needs:lead` and `needs:human` are plain strings on
  a card, and Pomb makes them when a card first carries one. `init` also
  highlights them in the board's label settings, `needs:human` in `#b8461f`,
  `needs:lead` in `#2f6fab` and `needs:planner` in `#7a5ab0`.
  - It reads `GET /api/boards/{id}/label-settings`, and when a standard label
    is not highlighted it puts the settings back with `PUT` and the missing
    highlights added after the existing ones. It prints
    `highlighted needs:human` for each one.
  - A label that is already highlighted keeps its colour, and the other
    highlights, the show-all flag and the added labels stay as they are. A rerun
    changes nothing and says nothing.
  - A local board has no label settings and says nothing.
  - Pomb needs `labels.manage` for the `PUT`. When a 403 refuses it, `init`
    prints ``Left the highlighted labels as they are, since this token may not
    change them. This token may not change this board, so run `dev board init
    --admin`.``, and the rest of the run still happens.

A step that Pomb refuses for a missing permission (a 403 that names one) is
skipped and the steps after it still run, so a lead token narrows the limit
group even when it may not create fields. `init` warns ``The NAME step is left
for `dev board init --admin`.`` and then Pomb's refusal, with NAME the step
(`card fields`, `limit groups` and the like), prints the change count of the
steps that ran, and exits 1 with ``Some steps were left undone. This token may
not change this board, so run `dev board init --admin`.``, so the gap stays
visible. Run `dev board init --admin` to finish the skipped steps. Any other
failure, such as a 500 or a card lock, still stops `init` at that step.

The board's name comes from `[board]`. In a project with no `[board]`
section, `--name N` names the board and `init` appends the section to
`.dev/config.toml` once the board is in order. `--name` with a different name
than the section's is a usage error.

### Tokens

By default `init` uses the lead token, `lead_token` in `[board.pomb]`, read
the same way as `token`. Pomb lets the lead token name colours, set the
default colour and reorder columns only on boards that token created.

On any other board Pomb answers 403 and `init` says to run it with `--admin`.

Pomb tokens carry fine-grained permissions. A refusal is `permission_denied`
with the `permission` and a `board_id`, and `whoami` returns `permissions` and
`boards` (`all`, or a list of ids and names).

dev prints two messages for a refusal:

- `board_id` null: the token lacks the permission on every board, so use a
  token that has it. `init` adds the `--admin` hint to this one.
- `board_id` set: the token has the permission but is not assigned to that
  board, so add the board to the token. There is no `--admin` hint, as a new
  sign-in does not change the assignment.

A board missing from `GET /api/boards` on a token assigned only some boards
is reported as `Board unavailable: Pomb lists no board named X for this token,
which is assigned only to NAMES. If the board exists, add it to the token.` On a
token that sees every board it stays `Board unavailable: Pomb has no board named
X.`

`init --admin` accepts the sign-in in either case:

- `whoami` says `scope` is `admin`.
- `permissions` holds every permission the catalog
  (`GET /api/v1/auth/permissions`) lists for the `admin` preset, and `boards`
  is `all`.

`--admin` signs in through Pomb's device flow. dev prints a code and a link,
you open the link in your browser, check that it asks for `admin`, approve it
and pick an expiry, and dev carries on.

The token it receives is held in memory for that run. It is never written to
a file, put in an argument or an environment variable, or printed. If you
approve a lower scope than `admin`, `init` stops before changing anything.

```
Open https://pomb.example.com/device to approve the admin sign-in.
The code is ABCD-EFGH.
```

Run it once on each existing board, from that board's repository, where
`$PROJECTS_DIR` is the folder that holds your checkouts. The four
without a `[board]` section get one from `--name`, an uncommitted change to
`.dev/config.toml` that you commit with the rest of that repository's work:

```
cd $PROJECTS_DIR/myproject && dev board init --admin
cd $PROJECTS_DIR/ci && dev board init --admin --name ci
cd $PROJECTS_DIR/hosts && dev board init --admin --name hosts
cd $PROJECTS_DIR/pomb && dev board init --admin --name pomb
cd $PROJECTS_DIR/runner && dev board init --admin --name runner
```

## Columns, cards and sizes

The standard columns are Icebox, Backlog, Ready, In Progress, Review, Verify,
Release, Blocked and Done.

A finished column is any column the backend marks done (`is_done` on Pomb, the
same flag in a local board's file). A board may have several, and for all of
them:

- `ls` hides their cards.
- `stale` never lists their cards.
- A blocker in one no longer blocks.

The other stages come from a `[board.columns]` table, read with the project file
over the user file. Each stage defaults to its standard name, which this table
spells out:

```toml
[board.columns]
icebox = "Icebox"
backlog = "Backlog"
ready = "Ready"
progress = "In Progress"
review = "Review"
verify = "Verify"
release = "Release"
blocked = "Blocked"
```

A project whose board renames a column sets the stage to the new name. It may
add `done = "Shipped"` to name the finished column `discard` moves a card to.
Without it, `discard` uses the first finished column in board order.

Two stages may not share a column name, compared without case. Every `dev board`
command refuses such a config and names both stages and the column. The `done`
name is left out of the comparison.

A column argument is a column's name in any case, a finished column's name or a
stage word: `icebox`, `backlog`, `waiting`, `ready`, `progress`, `review`,
`verify`, `release`, `blocked` or `done`. The stage word `waiting` names the
board's Waiting column when it has one, whatever that column is called, and has
no `[board.columns]` entry.

`dev board init` lays out the mapped names, with the mapped `done` (else Done)
marked finished. The rules in this guide say Ready, Blocked and the rest for the
stages, whatever the board calls them.

Every card in every column is fair game for an agent unless it is labelled
`needs:human`. What each column means, in the order a card travels:

- Icebox: an idea, maybe later.
  - A scoping agent sharpens, sizes and promotes cards to Backlog.
  - A `needs:human` card here is an idea you want to flesh out yourself.
- Backlog: wanted, not ready to run.
  - A card enters with a size, the card format v4 sections and an outcome.
  - A planner refines the description, the outcomes and the checks, and
    re-sizes the card if needed (splitting a red card, which may become an
    epic over its children).
  - The planner then moves it to Ready.
- Waiting: a planned card whose blockers are not done yet. Pomb promotes it to
  the bottom of Ready when its last blocker clears.
  - dev finds the column by its Pomb stage, `waiting`, and never by its name,
    so a board with no such column has no Waiting and behaves as before.
  - `dev board next` never returns a Waiting card. `dev board ls` counts the
    column beside the others, and `dev board stale` lists a Waiting card by its
    age against the same `--days` limit as Backlog and Ready, with no limit of
    its own. A Waiting age or count limit stays unset.
  - Pomb decides which blocked card stays in Ready, by the board's
    `stacking_field`, never by the blocker's column. A card whose value in
    that field holds the blocker's id (trimmed, and a prefix counts) is
    stacked on it and stays in Ready. A board with no `stacking_field` keeps
    no card in Ready. Only Done frees a Waiting card.
- Ready: an agent can run it with no questions.
  - It has size 1 to 3, v4, 3 to 7 outcomes (1 to 3 for an epic) and a checks
    row, which `dev board` enforces, except for an epic with children. Each
    outcome ends with its deciding check, `(check: ROW)`, where ROW is part of
    one checks row, or with `(reviewer judgement)`. At most one outcome may
    end with `(reviewer judgement)`, unless the card is labelled `no-change`,
    `trunk-blocker` or `run`.
  - The top card is next, and the order within Ready is the priority.
  - A runner takes it by size: yellow by a haiku agent, green and blue by a
    sonnet agent.
- In Progress: an agent holds the card, under its name. Only the claimant works
  it.
- Review: the change is under review or ci.
  - The claimant dispatches the reviewers.
  - When every review is clean and the check passes, the verifier ticks the
    outcomes from the ci logs while the card sits here.
- Verify: the verifier's tick of the last open outcome moves the card here, so
  Review holds only ci and reviews and Verify only verified work. A plain move
  from Review to Verify is refused
  unless every outcome is ticked already. Then `dev board land` lands it and
  moves the card to Release, or to Done when `[board.land] deploys` is not true.
  - dev board land merges a card once Verify passes.
    A card's change stays unmerged until land merges it.
    `jj land --no-card` is a second merge path, and a forge merge bypasses both.
    The WIP limit group counts only In Progress and Review, so a card ticked in
    Verify holds no slot while it waits for its landing turn.
- Release: where `[board.land] deploys` is true, land sends a card to Release
  and it waits there on main, not yet deployed or installed.
  - `move` refuses a move into Release or Done of a card that lacks a passing
    check at the working-copy commit, a code and a style review of it, or a
    ticked outcome, so a project's own land is covered too.
  - A deploying repo merges many cards, then cuts and tests one release
    after about 10 cards land, or when a peer needs a change.
    Release drains at least once a day.
    Leave Release without a limit. A Pomb limit on a column refuses moves
    into it.
  - `dev board ship` runs the release command or the `[board.release]` checks
    rows once and moves every card with all outcomes ticked to Done.
  - `dev board move CARD done` moves one card and refuses while an outcome is
    unticked.
  - A Pomb board may flag one column `gate_pending` (Pomb 309), the landed
    column where a card waits for its trunk runs. Pomb sends the flag on each
    column of `GET /api/boards/ID`. dev reads it as the board's Release
    stage, whatever the column is called, and a board with no flagged column
    keeps the name lookup. The board's lead sets the flag with
    `dev board column NAME --gate-pending on`.
  - With a flagged column, `land` moves every landed card into it whether or
    not `[board.land] deploys` is set, and the done note says the card waits
    in it for its trunk runs.
  - A card leaves the flagged column for Done only once a green run of every
    pipeline whose `on` table sets `trunk` holds its landed commit. A run holds
    the commit when it tested that commit or a later one. `nightly` pipelines
    and runs that follow another run or came from a local check never count,
    and a repo with no trunk pipeline waits for nothing.
  - `dev board move CARD done` and `dev board ship` both apply that rule. The
    move refuses and names the pipeline with no green run, and ship keeps the
    card in the column, on its stay lines, and moves the rest of the batch.
  - `dev board ship` reads the trunk runs once and judges each card of the
    flagged column, and its move to Done, against that read. A green run that
    holds a landed commit stays green, so the reuse moves no card a second read
    would keep. Only a second failure could differ: ci unreadable at the move,
    or the covering run falling out of the newest runs ci lists. A lone
    `dev board move CARD done` reads ci itself.
  - A card with no landed commit in its notes, and a ci that cannot be read,
    keep the card too. The reason names the landed commit or ci, and the card
    can still move later. dev reads the local repo, so fetch trunk first
    when a run's commit is newer than the checkout.
  - A card in Review, Verify or Release with no claim waits for that stage's
    role. A claim means the role is working it.
- Blocked: waiting on an answer.
  - A card moved to Blocked keeps its owner and keep-alive loop. `dev board
    ask` ends them, and so does a move out of Blocked from the machine
    holding the claim.
  - A take from elsewhere is refused with the owner and the lease end, as in
    `task owned by NAME until TIME`, until the lease lapses.
  - `needs:human` is yours alone, and only a question for you uses `dev board
    ask`. A question between agents is a blocked note holding the numbered
    menu.
  - An agent may set the size of a `needs:human` card with `dev board size`,
    and changes nothing else on it. Until `fff0e011` ships, Pomb refuses it on
    a locked card, and an agent never sets `unsized`.
  - `needs:planner` is for a planner. An implementer or reviewer who doubts
    a card's plan, an outcome above all, writes why in a blocked note holding
    the numbered menu of choices, moves the card to Blocked and labels it.
    They never reword or delete the outcome.
  - A planner who did not build the card finds it with `dev board next
    --column blocked --for planner` and parks on `timeout 86400 dev board
    wait --for planner`. The planner moves it to Backlog, keeps or rewords
    the outcome there or asks the lead to delete it, then moves it back to
    Ready.
  - The agent that writes the outcomes never ticks them, a verifier does.
  - A planner who cannot settle it runs `dev board escalate CARD TEXT`, which
    becomes `needs:lead`.
  - `needs:lead` is for a higher-tier agent, which answers and moves the card
    out.
  - A lead finds one with `dev board next --column blocked`, takes it before
    any Ready card, and parks on `timeout 86400 dev board wait --for lead`.
  - A lead that cannot answer asks you with `dev board ask`, which leaves the
    card in Blocked with `needs:human`. The chain is `needs:planner`,
    `needs:lead`, `needs:human`.
- Done: on main (and live where the project deploys), answered, or dropped
  with a note.

An agent with nothing Ready takes the top of Backlog and then Icebox, planning
the card first. It reads each card's comments before taking one.

A steering comment of yours (one that gives direction) is followed. The agent
folds it into the description and notes the decision.

When a steering comment lists options, the agent picks the one you favour and
says why in the decision note. Options you do not rank park the card only when
their choice is on this closed list of what only you decide:

- secrets, keys and permissions
- destroying another live session's data or work
- spend, a public launch or a force push
- restarting shared services or rebooting a host
- taste or scope with no ruling yet

The agent makes any other technical choice itself and notes why.

A card is parked only in two cases:

- One of your comments defers it ("not now", "after X") and no later comment
  lifts that deferral. A steer does not lift a deferral unless it says so.
- A comment holds a choice only you can make.

Parking sends the card to Icebox or Blocked with `needs:human`, and the agent
leaves it alone.

A plain question of yours is answered in a note, and the agent carries on with
the card. It parks only if the answer needs a choice only you can make, and
whether to defer a card is such a choice.

`needs:human` means only a human can answer. No agent answers for you on such a
card, and another agent relaying your view never counts.

Agents never move, edit or relabel such a card, except to set its size. The
label sits only in Blocked or Icebox, never Backlog.

dev enforces this:

- `edit` and `rename` refuse a card labelled `needs:human`.
- `move` refuses one headed for another column (exit 1).
- `label CARD needs:human` refuses every card in every column (exit 1) and names
  `dev board ask`, which posts the question and sets the label in one write.
  Removing the label with `label CARD --remove needs:human` stays allowed.

Only you move the card out.

Setting the size is the third exception. An agent may run `dev board size CARD
1`, `2`, `3` or `3+` on such a card and change nothing else (until Pomb's
`fff0e011` ships, Pomb refuses it on a locked card and dev prints the reason).
A size answers no question, so an agent may change it to another size.

An agent never sets `unsized` on such a card. You set `unsized` yourself, with
`dev board size` in Icebox.

The other two exceptions both end with an agent removing the label:

- An agent that you answered directly in its own session removes the label
  through `dev board answer CARD --choice N --via typed --quote TEXT --unchanged
  REASON` and carries on.
  It also records the answer on a card that no longer carries the label.
- Once you move a card out of Blocked or Icebox, the first agent to see it
  elsewhere removes the label and follows that column. `stale` lists such a
  card under `moved by the owner`.

Your own comment on the card, or that session answer, counts as the answer only
when it settles every open choice. A partial answer keeps the label. A
`needs:human` card whose newest comment is yours counts as answered and waits
for your move.

Pomb 0.5.59 locks a card labelled `needs:human`. It answers 403 `card_locked`
to a token for these, and a label change passes only when it unlocks the card
(one that leaves the card locked is refused too):

- a comment (create, and edit or delete of its own)
- a move
- a reorder
- a size change

dev prints that reason instead of a generic failure.

A reversible technical choice with a clear recommendation takes the
decided path instead of a `needs:human` question, when the planner
recorded the recommendation and the undo path in a decision note. An agent from
a different session than the planner's decides, notes which option it took and
why, and labels the card `decided`. The card never gets `needs:human`.
A choice that is on the closed list of what only you decide, or that touches
goldens, formats, secrets or ratified docs, never takes this path and goes to
`dev board ask`. Any other technical choice stays with the agent that holds the
card, as above.

An agent asks you with `dev board ask CARD --question TEXT --choice
COLUMN=LABEL... --recommend N --why TEXT`, plus `--list KEY` (`secrets`,
`destroy`, `spend`, `restart` or `taste`) to name the list item or `--searched
TEXT` to name the precedent search it ran. dev refuses a question with neither
flag and a `--list` key it does not know (exit 2), and sends neither flag to
Pomb. It sends Pomb's structured question:

- the question
- two to ten numbered choices that each name the column the card moves to
- the recommended choice
- why the agent cannot decide

Pomb moves the card to the column marked blocked, which `dev board init` sets,
and adds `needs:human`. It refuses a part that is missing in its own words,
which dev prints as they come (exit 1).

`--to NAME` asks someone else instead of you, as in `--to lead`. NAME is a Pomb
role (`planner`, `implementer`, `reviewer`, `verifier`, `release` or `lead`) or
a board member's username, with no prefix, and a dev token name such as
`dev/lead` is not a role. dev trims NAME and sends it as `question.addressee`,
checks nothing else and prints Pomb's refusal of a name as it comes (exit 1). A
blank NAME or `owner` is the default and sends no addressee. A question to
someone else adds no `needs:human` label and makes no Blocked move, so the card
stays where it is, and `ask` prints that no label was added. It also skips the
`needs:human` pre-check below and keeps the claim, so the asking agent carries
on. It still needs `--list` or `--searched` and a planned card.

`ask` adds `needs:human` itself, so an agent never labels the card first. A
card that already carries the label is locked, and dev refuses the question
before it posts anything, unless the newest comment on the card is the owner's.
Then `ask` posts a new question, so an agent can restate what a partial answer
left open. Otherwise the refusal tells the agent to run `dev board label CARD
--remove needs:human` and then ask again.

`ask` also refuses a card that `board.unplanned` finds lacking a size, a v4
section, a filled Change, Out of scope or Problem, or a Done when outcome (exit
1). The refusal names what is missing. Pomb locks a card once it carries
`needs:human`, and the lock refuses the edits that would plan it, so a question
on an unplanned card leaves you a question nobody can act on. Plan the card
with `dev board size`, `dev board edit` and `dev board outcome`, then ask.

`questions` lists the open questions that Pomb addresses to the calling token,
oldest first, one line each with the card id prefix, the comment id prefix, the
board, the column, the asker, the age and the card title, or `No question is
open.` It spans every board and takes no argument. Pomb picks the rows from the
token. The owner sees the questions with no addressee, the ones that name the
owner and the ones whose addressee no longer resolves. A role token, or a child
token issued with a role, sees its role's questions. The questions asked to
`lead` show only for `lead_token`, which dev sends when `DEV_AGENT` names a
lead, and a missing `lead_token` exits 1 naming the setting. Every other name
sends its own token. dev sends no addressee, and an answered question never
shows. A local board refuses it with `A local board
holds no addressed questions.`

Pomb refuses `note --kind question` without that shape, so `ask` is the only
way to put a question to you. `add --label needs:human` still creates the card
and its outcomes, then sets the label.

Once Pomb accepts the question, `ask` ends the owner lease on the card and
stops its keep-alive loop, when this machine holds the claim. The card waits in
Blocked with no lease held by the asking agent, so your answer does not depend
on that agent's loop.

Pomb releases the claim and drops `needs:lead` and `needs:planner` in the same
write that adds `needs:human`, so `ask` finds nothing left to release and says
nothing. A Pomb that still holds the claim after the question gets the release
from `ask`, and a local board always does. A question asked with `--to` keeps
the claim and the labels.

`dev board answer CARD --choice N [--via VIA --quote TEXT] (--file FILE |
--unchanged REASON) [--seen PREFIX]` records an answer through Pomb's answer
API. It needs an open question on the card and does not look at `needs:human`,
so a card whose label was removed after a relayed answer still takes it. A card
with no open question is refused (exit 1), unless it carries `needs:human` and
holds no question record at all. A label set before `ask` existed leaves such a
card. `answer` then needs `--quote` and `--via`, removes the label, posts the
quote as one decision note and leaves the card in its column. It prints the
column and the `dev board move` command that moves the card on.

`--other TEXT` answers in words outside the choices, in place of `--choice`.
dev posts `other` and the quote with no `choice`, which Pomb accepts for a
question whose choices point at another board's columns. A local board records
the text in its decision note. Passing both flags, or neither, or an empty
`--other`, is a usage error (exit 2) and calls no backend. The quote rules
below hold for `--other` too.

Who answers depends on whom the question asks:

- An owner question has no addressee. It needs `--quote` with your own words,
  which may not be empty. dev refuses a missing or empty one before it calls
  Pomb (exit 2). dev cannot tell whether an addressee still resolves, so a
  question whose addressee left the board goes to Pomb without a quote, and
  Pomb's 400 comes back as worded.
- A role question, asked with `ask --to ROLE`, is answered by a token issued
  as that role. It needs no `--quote`, and dev sends none when the flag is
  absent. A question to `lead` is answered with `lead_token`, the one token
  Pomb sees as role lead. dev sends it for `answer` when `DEV_AGENT` names a
  lead, whatever the question asks, and a missing `lead_token` exits 1 naming
  the setting. An owner question still takes that token with a `--quote`. Every
  other name sends its own token.
- A member question, asked with `ask --to USERNAME`, is answered by that
  member. It needs no `--quote` either.

`--decided-by NAME --source ID` records an answer you did not give, such as a
model's ruling or a peer's, on a question put to a role or a member. ID is the
evidence the choice rests on, such as a card or a comment id. Both flags go
together (exit 2 when one is missing), each takes one word, and the card gets
the `decided` label, which `dev board audit` lists. dev refuses the flags with a
usage error (exit 2) on an owner question and on a card labelled `needs:human`,
which only you answer. An agent that holds your words passes them with `--quote`
instead. The `dev-answer:` record, described with the claim note,
keeps who recorded each answer and what it rests on.

For a question asked with `--to referee`, the agent records the referee's
answer comment as the source:

```
dev board answer 8af0e001 --choice 1 --decided-by referee --source 4c1d9a02 --unchanged "The plan stands."
```

Any name works for `--decided-by`, and any addressee counts as a peer, so only
an owner question or a `needs:human` card refuses the flags.

`--via typed` or `--via relay:NAME` says where a quote came from, and every
`--quote` needs one. `typed` means the owner typed the words in the session, and
`relay:NAME` means the peer NAME passed them on. A `--quote` with no `--via`, a
`--via` with no `--quote` and any other `--via` word are exit 2.

`ask` tags the text of a question asked with `--list KEY` as `[list:KEY] `. When
a question `answer` settles carries the key `secrets`, `destroy`, `spend` or
`restart`, `answer` refuses `--via relay:NAME` (exit 1, nothing written). Only
the owner's own typed words answer those, and a `taste` question or one with no
tag takes a relay.

The record keeps the value as ` via=VIA` after `source=`, and `show` prints it
after the source. Pomb stores no `via`, so when another owner question holds
the card open, the later call writes the earlier answer's record with
`via=unrecorded`.

dev cannot read the session transcript, so it records the claim and does not
verify it. An asker who leaves out `--list` leaves no tag, so such a question
takes a relay.

When one of the open questions asks the owner, `--quote` is required for the
whole call. Pomb refuses a caller who is not the addressee with 403 and a
message that names the addressee, and dev prints that message as it comes (exit
1).

On Pomb, dev answers every open question on the card with choice N and the
quote, in the order Pomb lists them. Before it writes anything, dev checks that
the open questions offer the same menu, with the same choices in the same order,
labels and columns. When they differ, or no question is open, dev refuses with
exit 1 and writes nothing. The refusal for different menus lists each open
question's first 8 id characters and text, and names `--question ID`.

`--question ID` answers one question only. `ID` is a prefix of an open
question's id, at least 8 characters, and a shorter one is refused (exit 2). A
prefix that matches no open question, or more than one, is refused (exit 1) with
the open ids listed. The other questions stay open. A local board refuses the
flag.

Pomb keeps `needs:human` and the column while another question stays open, and
on the last open answer it removes the label and moves the card to the
destination of choice N. Each answer is stored as relayed, with the token's name
and the quote, and a later failure leaves the earlier answers recorded with
Pomb's message. You can also answer in the browser.

`answer` takes exactly one of `--file FILE` and `--unchanged REASON`, and
anything else is a usage error (exit 2) before dev calls the backend. The file
holds the description the answer settles, and an empty or unreadable one is
refused the same way. On a card the answer frees, `--file` writes that
description after Pomb accepts the answer, and `--unchanged` posts REASON as a
`decision` note. If that write fails, dev exits 1, says the answer is stored
and prints the command that finishes it, `dev board edit CARD --file FILE` or
`dev board note CARD --kind decision TEXT`.

Another open owner question is the partial case. Pomb keeps the card held, so
it takes no description and no note. dev refuses `--file` before it posts
anything (exit 1) and names the open questions. `--unchanged` posts the answer,
says the card stays held and lists the open question id prefixes. Post REASON
as a note after the last answer. A question with an addressee never holds the
card.

dev binds the answer to the question it settles. Pomb stores no revision of a
question, so dev reads the card's history before it posts. It refuses (exit 1)
when a `description_updated` event is newer than the question, or when no kept
event is as old as the question. Pomb keeps at most 500 events, so an older
question may predate the whole history. A tick of an outcome is such an event
too. The refusal names the two times and the first 8 characters of the current
description's sha256. Read the description, then answer again with `--seen
PREFIX`, at least 8 hex characters of that hash, to let the answer through. A
prefix of another description is refused the same way. A local board takes
`--file` and `--unchanged` but keeps no history, so it skips the binding.

After Pomb accepts, dev reads each question again and prints one line for it,
`stored <id prefix>: answered_by NAME, answered_at TIME`. It exits 1 when a
question reads back open or stores another choice, other text or quote than the
one sent, and names it. When Pomb sends no reply to the POST (a dropped
connection or a gateway error), the outcome is unknown. dev then reads the
question again and never posts twice. It exits 0 with the receipt, marked as
found by that read, only when the sent answer is stored, and exits 1 when the
question is still open, so run the command again.

Until Pomb's `fff0e011` ships, `order` and `size` fail on such a card, whatever
the rule says. `label --remove needs:human` stays allowed in any column.

An epic is a card of kind epic. `add --epic` creates one, `epic CARD` turns an
existing card into one, and a `parent` link needs one.

- `ls` and `next` print `[epic N of M open] ` before its name, and `[epic] `
  while it has no children.
- `show` prints `kind: epic, N open` above the `parent` and `children` lines.
- While a child is open, `next` never offers the epic, in any column, on Pomb
  or a local board.
- It needs 1 to 3 outcomes as its final check to enter Ready, where any other
  card needs 3 to 7.
- While a child is open, `move` refuses it Ready, a WIP-limited column and Done.
  The Ready refusal reads:
  `Card X is an epic and cannot enter Ready. N of M children are open.`
- Once every child is Done it enters Ready and takes a claim like any card.
- `move CARD done` closes it once every child is Done and refuses it while a
  child is open. A finished epic enters Done without a plan: no size, no
  sections and no outcomes. An epic with an open child or with no children
  still needs a plan.

To push a card later, drag it lower in Ready.

A card is named by its id or by a prefix of at least 8 characters that is unique
on the board.

`ls` prints the id prefix, column, size, labels and name, with Done left out
unless `--column Done` asks for it. When a listed card has Done when outcomes,
a column such as `1/3` (ticked over all) follows the labels. The size is the
card colour's palette label, or `unsized`.

`next` prints the top Ready card that is unclaimed, not blocked and not labelled
`needs:human`. After the card line it prints its comment count and how many of
those comments are the owner's (`2 comments, 1 the owner's`, or `1 comment` for
one). With no card it prints `No ready cards.`

A local board has no owner comments, so it always counts 0 as the owner's.

`next --column` changes what it picks:

- `backlog`, `icebox`, `review`, `verify` and `release` take the top such card
  of that column, or print `No cards in <column>.`
- `blocked` prints the top unclaimed card labelled `needs:lead`, never one that
  also carries `needs:human`, or `No cards in Blocked.` With `--for planner` it
  prints the top such card labelled `needs:planner`.
- Any other column is exit 2.

`add` puts a card in Backlog unless `--column` names another column. It writes
the three required card format v4 headings into the description (Problem,
Change and Out of scope), filling Problem from `--description`. The optional
`## Source` heading is never written unless `--source` gives it text.

A description that already holds a heading or the v1 Done when is kept as it
is. An Icebox card gets the text as given, with no headings.

Each `--done-when TEXT` (repeatable, at most 7) is a Done when outcome. `add`
creates the card, then appends one Pomb subtask per item. If an append fails,
`add` exits 1 and names the card and the outcome it stopped at, for example
`11111111 was added to Backlog but outcome 2 of 3 was not: ...`.

Nothing is rolled back (`add` calls no delete, and only a lead token deletes a
card into the bin or an outcome). The failure is
never queued, so a replay cannot add the card twice. A queued add that never
reached Pomb replays with all its items.

With `--column ready`, Pomb gets the card in Backlog first and the move to Ready
comes after the subtasks. `note` adds a comment, of kind agent unless `--kind`
says otherwise. `move` puts the card at the top of the column.

`order CARD...` sets the top of one column in a single call. Every named card
must sit in the same column. Each goes to position 0, 1, 2 and so on in the
order named, and the cards not named keep their relative order below.

With `--last`, `order` puts the named cards at the bottom of their column and
lane instead, in the order named, so the last card named ends the lane. Each
card in turn goes to the position one less than the lane's card count. Pomb and
the local board count that position among the other cards of the column and
lane, so it is the place after the last of them, and a column of any length
takes it. The cards not named keep their relative order above.

It prints the column's cards after the change, one row each as `ls` does. A
queued `order` replays like a `move`. Planners keep Icebox and Backlog in
priority order with it.

After the moves, `order` reads the column again and checks that the named cards
hold its first places, or with `--last` its last places, in the order named.
When they do not, it repeats the moves once. When they still do not, it exits 1
and names every card that sits in a wrong place.

These fail with exit 1 before any move, and no card is touched:

- a card that is unknown
- a card named twice
- a card in another column than the first

A move that fails partway leaves the cards before it in place.

`add` and `edit` warn on standard error, and still write, when the prose
holds a hex id, a hash or a path, which the v4 format keeps in the Change
section only. One line names each word.

- A hex id is 7 or more hex characters with a digit and a letter.
- A path holds a `/` and starts with `~/`, `./` or `/` or ends in an extension.
- A URL is exempt.
- Text under `## Change` is not scanned, a `note` is never scanned, an outcome
  is prose, and `--checks` is never scanned.

`note` refuses a comment, with exit 2, when more than half of its words are ids
and it has at least 4 words. A word is an id when it is a hex id of 7 or more
characters, a uuid, or holds a `/` or a file extension. A comment of 3 words or
fewer is never refused, and `--edit`, `--delete` and a `dev-check:` or
`dev-review:` line are not checked here. The refusal says to write two or three
sentences for a person.

Only Icebox holds a card that is unsized or free-form. Every other column takes
a card with a size of `1`, `2`, `3` or `3+`, all three v4 headings with text
under Problem, and, for `add` and `move`, at least one Done when outcome.

A `move` of a card whose Pomb outcomes dev cannot read is not refused for
missing outcomes, except into Done and Ready. `dev.board.unplanned` is the one
check.

The refusals for a card that lacks these:

- `add` refuses a card without them and names what is missing (exit 2).
- `move` does the same (exit 1).
- `discard` refuses an unsized card or one without the headings but does not ask
  for outcomes (exit 1), so a card reaches Done unsized only by the Icebox
  `--reason` case below.
- `size CARD unsized` is refused outside Icebox (exit 1).
- `edit` refuses a text that drops a heading outside Icebox (exit 1).
- A move into Icebox always works.

An epic follows the same rule with 1 to 3 outcomes in place of 3 to 7, except
that a card with children needs none. An epic with every child Done closes with
its own outcomes open, whatever their count, and `move CHILD done` prints the
epic's id and that it can close now when it moves the last open child.
An epic is told about its open children before the outcome count, so a move
to Done of an epic with an open child and four outcomes hears about the
children first.

Sizing is part of planning, so a card also cannot enter Ready as red. `move CARD
ready` refuses a card that is unsized (white or no colour) or red, more than 3
Pomodori, and says to run `dev board size CARD 1`, `2` or `3` (exit 1). A red
card is split instead.

`add --column ready` without `--size 1`, `2` or `3` is a usage error (exit 2).

A card whose `<prefix>.action` field holds `decision`, `local-action` or
`verification` needs a human to act, so a runner cannot work it. The prefix is
the `field_prefix` setting of `[board.pomb]`. `move CARD
ready` and `move CARD progress` refuse it, naming the card and the value (exit
1). Only those two queue columns are refused. A move to Blocked, Icebox or
Done still works, and so does `answer` with a choice whose column is Done, to
let an agent acting on the owner's word approve and close such a card.

A card also needs the three required headings of card format v4 to enter Ready.
The optional `## Source` is never required, and an empty one is refused:

- all three headings with text under each
- no `Change:` or `Out of scope:` line under Problem
- 3 to 7 Done when outcomes (subtasks)
- each outcome ends with `(check: ROW)`, where ROW is part of one checks row,
  or with `(reviewer judgement)`

`move CARD ready` refuses a card without them and names what is missing (exit
1). `add --column ready` does the same for its description and `--done-when`
items (exit 2).

Icebox cards are free-form, so adding to or moving into Icebox is never
checked. `add` fills the sections from `--problem`, `--change`,
`--out-of-scope` and `--source`, and `--description` cannot go with them. A
repeated `--change` adds a bullet line each, and a repeated `--problem`,
`--out-of-scope` or `--source` is refused.

A card needs a checks row to enter Ready too. The checks live in the board's
`runner.checks` field, a table with a `run` column, and `add --checks CMD`
(repeatable) writes one row per command.

- `move CARD ready` refuses a card with no row (exit 1), unless the card has
  children.
- `move CARD ready` also refuses a card with a row that cannot run (exit 1). It
  says `Card ID has a checks row that cannot run and cannot enter Ready.` and
  then the row's reason, such as an rg row naming a missing path or a
  `dev test` row naming a path that is no suite in the workspace.
- `add --column ready` without `--checks` is a usage error (exit 2).
- On a Pomb board that has no checks field, both say so and point to
  `dev board init`, which defines the field once and never touches one that
  exists.

`checks CARD CMD...` replaces the rows of a card that is already on the board
(one row per command, so it also adds a second command). It prints
`set checks <id prefix>, N rows` (`1 row` for one).

- With no command it is a usage error (exit 2), to keep anyone from clearing
  the rows by accident.
- It sends the claim's fence when this machine holds one.
- It gives the same refusal as a move into Ready on a Pomb board with no checks
  field.
- It is queued while Pomb is unreachable (sending the same rows twice changes
  nothing more).

Both `checks` and `add --checks` apply the write-time refusal of
`dev board check` to every row. A row is a usage error (exit 2) naming the row,
and nothing is written, when it:

- holds a shell character (a double quote, a backslash, `*`, `|` and the rest)
  outside single quotes, apart from the regex and glob characters an rg row may
  hold in its pattern and glob words, or holds a line break anywhere
- ends inside a single quote
- starts with a dotted run such as `dev.--remote.lint`
- passes a word to `dev --remote test` or `dev --remote lint` before the double
  dash
- gives `dev test`, with or without `--remote` or `--local`, a path after the
  double dash that is no file or directory in the workspace, once a leading
  `./` and a trailing slash are dropped

The path check covers only a word with a slash. A test name goes after the
double dash, as in `dev --remote test -- NAME`, and is not checked. A leading
`! ` is allowed. Rows already on a card are not rewritten.

`show` prints the rows under the description. Icebox is exempt.

A planner also runs each new rg row against a small sample of the intended
result and confirms it passes. The planner also confirms that the row matches
behaviour rather than a name the builder may choose, and checks every rule
number or section the card names against the file.

A must-not-match row (`rg --files-without-match`) names one file. With several
files it passes when any one lacks the text.

The planner reads the code each Change bullet relies on before filing.

Three more runner fields are set the same way. Each replaces the field's
whole value under the claim's fence and is queued while Pomb is unreachable.

A board that lacks the field is refused before any write (exit 1), naming the
field. The message reads
``The board has no runner.allow field. Run `dev board init` to add it.``
`dev board init` defines all three.

- `allow CARD WORD... --reason TEXT`: sets `runner.allow`, a multiselect, to
  the JSON array of `test-edits` and `ci-edits` given (duplicates dropped).
  `allow CARD none --reason TEXT` sends null to clear it. Only a lead sets it,
  and the reason is posted as a decision note. Any other word, or `none` with
  another word, is a usage error (exit 2).
- `tests CARD NAME...`: sets `runner.tests`, a multiline text field, to the
  names joined one per line. A blank name or one holding a line break is exit 2.
- `paths CARD PATH...`: sets `runner.files`, a multiline text field, the same
  way.

`show` prints `allow:`, `tests:` and `files:` blocks after `checks:` when set.
A local board stores the same values on the card.

`show CARD` prints everything a runner needs to take a card:

- the `ls` line (id prefix, column, size, labels and name)
- the description
- the outcomes as `done when:`, one `- [x]` or `- [ ]` line each
- the comments in the `notes` format

Each comment prints its whole body, with the lines after the first under the
body column, so a numbered menu reads whole. A card with no description prints
`no description`, and one with no comments `no comments`.

Use it instead of the Pomb API to read a card, so the token stays inside dev.
`notes CARD --json` prints the comments as stored, for a program that reads a
body whole. `links` lists its links. A child also prints
`parent: <id prefix> <name>` under the `ls` line, and an epic
`children: N of M done`.

`edit CARD [--board B]` replaces a card's description with the text of
`--file PATH`, or of standard input when there is no `--file`. It prints
`edited <id prefix>`.

The format v4 description always holds the current plan, so rewrite it after a
decision. Trailing whitespace is dropped, and empty text is a usage error (exit
2), to keep an empty pipe from wiping a plan.

It sends the claim's fence when this machine holds one. It does not touch the
title or the comments.

`note CARD --kind K --as ROLE TEXT` tags the comment:

- `K`: decision, blocked, status or done (agent when omitted)
- `ROLE`: a free label of at most 80 characters, such as planner, implementer
  or reviewer, that lets agents sharing one token tell themselves apart

`question` is exit 2 and names `dev board ask`, which sends the owner a question
in Pomb's structured shape. A note that begins with a dash still posts as text.
`--edit` changes only the text, so the kind and the label stay, and a queued
note replays with both.

`notes CARD` lists the card's comments, oldest first. Each line holds:

- the comment's id prefix
- who wrote it (the token's name, else the kind of actor)
- its kind
- its role label (`-` when it has none)
- the time in UTC
- the first line of the body, with the rest of a multi-line body indented under
  it, as `show` prints it

`note CARD --edit COMMENT TEXT` replaces the text of one of your own comments
and `note CARD --delete COMMENT` removes it. `COMMENT` is an id prefix of at
least 8 characters from `notes`.

Pomb lets a token change only the comments it wrote. A comment from a person,
from another token or from before Pomb 0.5.7 answers 403, and dev says
`That comment is not yours to change.` (exit 1).

A deleted comment is gone for good (Pomb keeps no recycle bin for comments).

`ls` on a colour terminal prints a summary line
(`12 cards · 3 backlog · 2 ready`), a size legend and a table. In the table
the size is dots (one yellow, two green, three blue, four red, three dim
hollow ones for unsized) and the outcomes are a `▰▱` meter with `2/4`.

`ls --group` draws one block per column instead, with the column's name and card
count as its heading. `--column`, `--label` and `--size` filter both layouts,
and a tall list goes through your pager.

Piped output, `NO_COLOR` and `TERM=dumb` keep the plain aligned lines with or
without `--group`.

`size CARD S` sets a card's colour from the size word `S`:

- `1`: yellow
- `2`: green
- `3`: blue
- `3+`: red
- `unsized`: white

`add --size S` does the same when it makes the card. `ls --size S` keeps only
the cards of that colour, where a card with no colour counts as unsized.

Any other word is a usage error (exit 2) that lists the five. The colour is
found by its value in the board's palette, never by its label, so it works
before and after `dev board init` names the labels.

A Pomb board missing the colour fails with
`Board unavailable: The board has no yellow colour.`, and a local board with
``The board has no yellow colour. Run `dev board init`.``

`outcome CARD TEXT` appends a Done when outcome to a card that already exists
(`POST /api/tasks/{id}/subtasks`) and prints `outcome <id prefix> N added`.

It is exit 2 when a word of `TEXT` is `--tick`, `--untick`, `--rename`,
`--delete` or `--convert`, or when `TEXT` is only a number. The message names
the form meant, such as `outcome CARD --tick N`. A flag inside one quoted
sentence is plain text.

The other forms change the Nth outcome:

- `outcome CARD --rename N TEXT --reason TEXT`: rewords it (the first `--reason`
  ends the new text). A rename of a ticked outcome clears its tick, adds
  `The tick was cleared.` to the reason note and ends the output with
  `, tick cleared`
- `outcome CARD --tick N`: marks it done
- `outcome CARD --untick N`: clears it

The rename, tick and untick calls are
`PATCH /api/tasks/{id}/subtasks/{sub_id}` with `name` or `done`. Each prints
`outcome <id prefix> N reworded`, `ticked` or `unticked`.

`N` counts from 1 in the order `show` lists the outcomes, and an `N` past the
last outcome is exit 1.

A tick names its ticker with `--as NAME` after the number
(`outcome CARD --tick N --as NAME`), else with `DEV_AGENT`. It prints
`ticked by NAME`.

On a claimed card the ticker must be a name other than the claimant's. No name
is exit 2 and the claimant's own name is exit 1, with nothing written. The name
is self-declared, so dev checks only that it differs from the claimant.

On a Pomb board where `[board.pomb] reviewer_token` or `verifier_token` is set
on the machine, a named tick is also refused at tick time when the token that
would post it wrote a claim comment, with the sentence land prints for a
recorded tick (see `land`). The refusal is exit 1 with nothing written. It names
the outcome, the ticker and the claimant, and the agent name form
`PROJECT/verifier/CARD` that a verifier credential needs.

Every claim comment counts, a lapsed one and an older one too, and with no claim
comment nothing is refused. The token is compared by name, read from `whoami`.
A local board, a board with neither token set, and a `whoami` or comment read
that fails are never refused, and land still judges the recorded tick.

An unclaimed card needs no name, and a `DEV_AGENT` that is not one word is
ignored there. A tick by `DEV_AGENT` alone on an unclaimed card writes the same
`dev-tick` record as a tick with `--as`. `--untick` takes no name and stays open
to anyone.

A tick by a named agent, with `--as` or `DEV_AGENT`, is refused on a card that
needs a human:

- A card labelled `needs:human` is exit 1 with nothing written, even with
  `--reason`. Only the owner ticks it, in Pomb.
- A card whose `<prefix>.action` field holds `local-action` is exit 1 with
  nothing written unless the tick carries `--quote TEXT` with the owner's
  instruction. An agent ticks it only with that quoted instruction. `--reason`
  alone is still refused, and a missing or blank `--quote` is exit 1 naming the
  flag. With it the tick goes through and a decision note follows the tick
  record, reading `NAME ticked outcome N. Owner's instruction: TEXT`.
- A card whose `<prefix>.action` holds `decision` or `verification` needs
  `--reason TEXT`, and a tick without it is exit 2 with nothing written. With it
  the tick goes through and a decision note follows the tick record, reading
  `NAME ticked outcome N. Reason: TEXT`.
- A tick by a named agent on any other card needs no reason. When it carries
  `--reason TEXT`, the same decision note follows the tick record, reading
  `NAME ticked outcome N. Reason: TEXT`, so `--reason` is recorded on every
  card. Without it no note is written.
- A tick with no name (the owner at a terminal) writes no note, and `--reason`
  and `--quote` are ignored there.

The local board holds the same rule. `--convert` refuses a ticked item for an
agent on a `needs:human` card and on a card with a `local-action`, `decision`
or `verification` action, so tick those outcomes one at a time with
`--tick N --quote` or `--tick N --reason`. A `--quote` never stands in for the
`--reason` of a `decision` or `verification` card.

`--as` is read only after `--tick`, `--delete` and `--convert`. On the other
forms it is ordinary text, so `--untick N --as X` is exit 2 for its extra words.
A tick with a name is never queued, like `check` and `review`. It names the
commit of the working copy it runs in, and a replay would run in whatever folder
the next board command found. When Pomb cannot be reached it exits 1 and writes
nothing, and an `--untick` still queues.

`outcome CARD --delete N --reason TEXT [--as NAME]` removes the Nth outcome
(`DELETE /api/tasks/{id}/subtasks/{sub_id}` on Pomb) from a card in a column
the board leaves unlocked. It needs `subtasks.delete`, which only the lead
token holds.

The outcome lock is a per-column board setting, `outcomes_locked` on Pomb. It
refuses an add, `--convert`, `--rename` and `--delete` on a card in a locked
column. The refusal is exit 1, names the column, says to move the card to
Backlog first, and writes or queues nothing. `--tick` and `--untick` work in
every column. `dev board init` turns the lock on for the Ready, In Progress,
Review, Verify and Release columns and leaves Icebox and Backlog unlocked, and
a rerun changes nothing. A human switches the lock on or off per column in the
board's column rules. The command reads the setting on every call and names no
column itself. A board that cannot be read refuses the change. A local board has
no such setting, so it locks nothing.

Only the lead deletes an outcome. A `DEV_AGENT` whose role segment is not lead
is refused with exit 1 and nothing written, before any backend call. A runner,
implementer, planner or reviewer asks the lead with the card, the number and the
reason.

The outcomes after it move up a number. The command writes a decision note
holding the deleted text and the reason, then prints
`outcome <id prefix> N deleted`. When the outcome is deleted but the note
fails, the error names the deleted text and the reason, so neither is retyped.

A missing number or reason is exit 2. `--reason` is the one way to say why an
outcome that was never achievable is deleted and not reworded.

On a Pomb board the DELETE goes out with the lead token, `lead_token` in
`[board.pomb]`, never with the work token, `DEV_BOARD_TOKEN` or the token file
for `DEV_AGENT`, which every other command reads first. Pomb 0.5.78 gives
`subtasks.delete` to the lead tier only. A local board needs no lead token.

A delete is refused when:

- a missing `lead_token` exits 1 before any request, naming `subtasks.delete`
  and the lead token
- a 403 `permission_denied` for `subtasks.delete` exits 1 with a message that
  names `subtasks.delete` and the lead token
- a locked card gets 403 `card_locked` for every token
- a column entry rule can refuse a delete that leaves the card worse

`--delete` prints Pomb's reason for each refusal, writes no note and changes
nothing.

A delete is never queued for a later sync, to keep its number from pointing at a
different outcome by then. dev never reorders an outcome.

The claim's fence goes along when this machine holds one, and a local board
keeps the same outcomes on the card.

The card's claimant and every name in its claim history (the `dev-claim:` notes
that `review` reads) are refused an outcome add, `--convert`, `--delete`,
`--rename` and `dev board checks`. The refusal is exit 1 with nothing written.
The builder passes a change back with a note instead, to stop a released runner
from rewording the card and taking it back. A name whose role is `lead` or
`planner` is refused only as the card's current claimant, never for a past
claim. Those roles edit a card without building it.

The refusal compares the names with `DEV_AGENT` and, after `--delete` and
`--convert`, with the `--as` name. `checks` reads `DEV_AGENT` only.

The lead (a name with no `/`) and any name that never claimed the card may
change outcomes and checks, except that only the lead deletes an outcome. A
session with no `DEV_AGENT` is not checked.

The claimant guard compares self-declared names. The name comes from
`DEV_AGENT`, or from `--as` on the forms that take it, and dev does not
verify it. The guard therefore stops an honest runner from editing its own
card's outcomes and checks, and does not stop a caller that sets a false
name. A subagent of a runner is held to the runner's rule: it asks the planner
or lead for an outcome or checks change in a card note (only the lead for a
delete), and does not make the edit under another name.

`outcome CARD --convert` moves a v1 `## Done when` checklist into outcomes. It
appends one outcome per `- [ ]` or `- [x]` item and ticks the ticked ones. Only
once all of that succeeded does it rewrite the description without the heading
and the items, then print `outcome <id prefix> converted N outcomes`.

The ticked items are ticks. On a claimed card with any `- [x]` item it takes the
ticker the same way as `--tick` (`--as NAME` or `DEV_AGENT`, never the
claimant's name) and refuses before it writes anything. On an unclaimed card
`DEV_AGENT` alone names the ticker, and it writes one `dev-tick` record for each
ticked item.

A card that already has outcomes, or has no checklist, is left as it is with one
line saying why (exit 0), so a second run changes nothing.

`add --label L` gives a new card a label, and may be repeated. `label CARD L`
(or `+L`) adds a label to a card and `--remove L` removes one, each as many
times as you like in one call. All additions apply first and then all removals,
whatever order you typed them in, so a label named in both ends up removed.

Pomb replaces a card's whole label list on a change. So `label` reads the
current labels, applies the edits and sends the full list, with the claim's
fence when this machine holds one.

Adding a label the card has, or removing one it lacks, changes nothing and sends
nothing. A label is one word with no spaces and no leading `-`, and anything
else is a usage error (exit 2).

The escalation labels `needs:planner`, `needs:lead` and `needs:human` are plain
labels to dev. Pomb has no add or remove call and takes the whole list, so two
agents editing the same card's labels at the same moment can lose one edit.

`link CARD KIND OTHER` links two cards:

- `KIND`: `blocked_by`, `blocks`, `related` or `parent`
- `OTHER`: a card of this board, by id or prefix, or `BOARD:PREFIX` for a card
  on another board of the same Pomb server

dev finds the card on another board by reading that board, so write the work
that spans repos as `dev board link 5ff0e014 blocked_by ci:1a2b3c4d`. It prints
`linked <id prefix> <kind> <other>`.

Pomb keeps one link whichever card holds it, and asking again for a link it has
changes nothing. So a `link` that could not reach Pomb is queued with the
others. Pomb refuses a card linked to itself and a link that would make cards
wait on each other.

`dev board link CHILD parent EPIC` makes the other card the epic of the first.
dev refuses an `EPIC` that is not an epic before any request, naming
`dev board epic EPIC`.

A card has one epic and epics nest to any depth. Pomb refuses a second epic and
a link that would make a cycle, and a local board refuses them too, naming the
two cards the link joins. Epics count their direct children.

A local board stores the links on its own cards, links only its own cards, and
its `next` skips a card that a card outside Release and Done blocks. A card in
Release is already on trunk, so a card it blocks can build on it before the
ship moves it to Done.

`links CARD` lists a card's links, one line each:

- the kind as the card sees it (`blocked_by`, `blocks`, `related` or `parent`)
- the other card's id prefix
- the name of its board, with `-` for this board
- its column with `-` when the card cannot be read

A card with no links prints `No links.` It lists both sides of a link, the ones
the card holds and the ones another card holds on it, which show as `blocks`,
`related` or `child`.

A link to a card on another board shows that board's name, so
`blocks  1a2b3c4d  ci` reads as a card on `ci` that this one blocks.

`unlink CARD KIND OTHER` removes a link the card holds, named as `links CARD`
shows it, and prints `unlinked <id prefix> <kind> <other>`. A card with no such
link exits 1 and lists its links.

A `child` line cannot be removed (`child` is not a link kind). Remove the other
card's `parent` link instead.

Pomb lets a token delete only the links it created. A link another token made,
or one made before Pomb 0.5.40 (which records no creator), gets a 403
`permission_denied`. dev reports it as `Pomb kept the link: ...` and exits 1,
leaving the link in place.

Unlike `link`, `unlink` is not queued while Pomb is unreachable.

`attach CARD FILE...` uploads each file to a Pomb card. It prints
`attached <id prefix> <name>`, or `skipped <name>` when the card already holds a
file of that name, so a rerun uploads nothing twice.

`attachments CARD` lists the card's files, one line each with the id prefix, the
size in bytes and the name, or `No attachments.` `detach CARD ID` removes the
attachment whose id starts with ID and prints `detached <id prefix> <name>`.
`download CARD ATTACHMENT [--out DIR]` saves the attachment under its name in
DIR, a new directory in the system temp dir by default, and prints the path.
ATTACHMENT is an id prefix or a name from `attachments`. One that matches none
or several exits 1. `replace CARD ATTACHMENT FILE` swaps the bytes of the
attachment whose id starts with ATTACHMENT for those of FILE, keeping its id and
name, and prints `replaced <id prefix> <name>`.

dev checks no size and no type. Pomb enforces its own limits and dev prints its
refusal as Pomb words it. A 503 `busy` answer is retried after a short nap.

A token without `attachments.delete` gets the permission message, and agents do
not detach. `replace` needs `attachments.replace`, which only the Admin preset
holds unless the owner adds it. A local board refuses all five with
`A local board holds no attachments.`. None of them is queued while Pomb is
unreachable.

`stale [--days N] [--icebox-days N] [--lead-hours N] [--flight-hours N]` lists
the cards that have sat in Backlog, Ready, In Progress, Review or Verify for
`N` days or more, 7 by default, oldest first. Each line is the id prefix, the
column, the days in it (`9d`), the size and the name.

It counts whole days from the card's `column_entered_at`, which Pomb gives every
task view, so a card at 6 days is fresh and one at 7 is stale. Icebox, Blocked
and Done are never stale.

A `--days` that is not a whole number of 1 or more is a usage error (exit 2).
When nothing is stale it prints `No stale cards.`

These sections follow, each listed apart from the stale cards:

- `in flight, no claim and quiet for N hours:`: a card in In Progress, Review
  or Verify with no live claim whose column time and latest comment are both
  `--flight-hours` hours old or more (24 by default), with its time as
  `<hours>h`. A card the first list already shows is left out. A flag that is
  not a whole number of 1 or more is a usage error (exit 2).
- `blocker started on another board:`: a card in Backlog or Ready with a
  `blocked_by` link to a card on another board that sits in In Progress or
  Review, with its days in column and the blocker as `board:id`. A board or card
  `stale` cannot read becomes a `Could not read blocker` line and the rest
  still prints. Every warning line `stale` prints is a capitalised sentence
  with a final period.
- `umbrella waiting in Backlog for its children:`: a Backlog card that has a
  child in In Progress, Review or Verify, or a Done child, with its days in
  column and the child or the done count beside its name. An umbrella
  stays in Backlog until every child is Done, so `stale` lists the ones whose
  child has started. A started card whose epic `stale` cannot read becomes a
  `Could not read the epic` line and the rest still prints.
- `started epic with no child in flight:`: an epic that is not Done and is
  started, with no child in In Progress, Review or Verify on the child's own
  board, with its days in column and its head blocker as `board:id` beside its
  name. The head blocker comes from the first open child in board order: `stale`
  follows its open `blocked_by` links, across boards, to the card that has no
  open blocker or sits in flight, and names the child itself when nothing blocks
  it. A blocker that is Done or in Release is no longer open. A board or card
  `stale` cannot read becomes a `Could not read` line and the rest still
  prints.
- `epic with every child Done, ready to close:`: an epic that is not Done and
  has every child Done, with its days in column beside its name.
- `for the owner (needs:human):`: every card with the `needs:human` label in
  Blocked or Icebox, at any age, with its column and days in column. It never
  appears among the stale ones (it waits on the owner, not on an agent).
- `moved by the owner, remove needs:human:`: a card with that label in any other
  column, Done included, to show that the owner moved it out and an agent
  should take the label off (per the board guide).
- `for a lead (needs:lead):`: every card labelled `needs:lead` (and not
  `needs:human`) that has sat in Blocked for `--lead-hours` hours or more (1 by
  default), with its time as `<hours>h`. An unclaimed card that `next --column
  blocked` would skip (a run card, an epic with an open child or a card an open
  card blocks) is not listed. A claimed card is.
- `for a planner (needs:planner):`: a card labelled `needs:planner` in Blocked
  for as long, listed the same way.
- `asks nobody, add a needs label:`: every card in Blocked with none of
  `needs:human`, `needs:lead` and `needs:planner`, at any age, with its days in
  column. Nobody is asked to answer it, so a lead or the owner never sees it
  until someone labels it.
- `unsized outside Icebox:`: every card that is unsized (white or no colour), in
  any column but Icebox, at any age, with its id prefix, column and name, so a
  planner sees what still needs a size.
- `todo files, move their items onto cards:`: `TODO.md` and `docs/TODO.md`, one
  line each, for each that exists under the project's root. The section is
  absent when neither exists, and dev reads no item in the file.
- `icebox, untouched for N days:`: the Icebox cards nobody has looked at. The
  card's time in Icebox and its latest comment are both `--icebox-days` days old
  or older (30 by default), counted from the later of the two. Cards labelled
  `needs:human` are left out, and the section is absent when no card qualifies.

A card in one of the scanned columns, or with the `needs:human` label, that the
tasks view did not date gets a line `Could not date <id> <name>.` after a blank
line, instead of being skipped. A card the Icebox section cannot date, or whose
comments it cannot read, gets a `Could not` line after the section.

An orchestrator can run it at startup and re-plan, escalate or ice each card it
lists, and scope the Icebox ones.

`lint [CARD] [--strict] [--open] [--rule NAME]...` reports every card that
breaks the board's rules. The guards in `move`, `add` and `discard` stop a bad
write only when it goes through `dev board`, and lint also sees the cards
written in the Pomb UI, by another client or before a guard existed.

With a `CARD` id prefix, lint reports only that card, so a checks row of
`dev board lint CARD` fails only for its own card. A prefix that matches no card
or more than one is exit 1.

With `--rule NAME`, which may repeat or hold a comma list, lint reports and
exits on only the findings of the named rules. A checks row that proves one
rule runs `dev board lint --open --rule bare-rows`, and it passes beside an
open card that breaks another rule. A name outside the list below is exit 2,
and the message lists the names.

It makes no write of its own and calls no model. Like every board command on a
Pomb board, it first replays any queued changes. Each finding is one line of id
prefix, column, rule name in brackets and rule text, in board order.

The rule names are `size`, `plan`, `outcomes-unreadable`, `checks-row`,
`required-rows`, `bare-rows`, `outcome-check`, `outcome-on-main`, `red-ready`,
`words`, `human-column`, `agent-question-unsized`, `agent-question-column`,
`human-no-question`, `blocked-no-reason`, `no-claimant`, `children-open`,
`outcomes-unticked`, `built-and-reviewed`, `built-and-verified`,
`blocked-unclassified`, `owner-question-unlabelled`, `ready-link-blocked`,
`waiting-promotable`, `waiting-misplaced`, `human-action-ready`,
`judged-outcomes` and `sibling-link`. The `plan` rule covers the v4 sections,
their shapes and the outcome count, and the others each name one finding in the
list below.

An owner question is an open question, as `board.open_question` finds it,
whose structured question has no addressee, the shape `dev board ask` posts
without `--to`. A blocked note, a question to a role or member, a plain
`question` note and a comment ending in `?` are not one.

A finding of `ready-link-blocked`, `waiting-promotable`, `waiting-misplaced` or
`sibling-link` is a warning. It ends in `(warning)` and never changes the exit
code. The first three find the Waiting column by its `waiting` stage, never by
name, so they stay silent on a board with no such column and on a local board.
A `blocked_by` link to another board is unreadable and keeps all five new rules
silent.

A finding only the owner can fix ends in `(owner)`. That is any finding on a
`needs:human` card, except a missing size and a `needs:human` label outside
Blocked and Icebox, which an agent fixes.

The exit is 1 when any finding is left that an agent may fix, and 0 with
`No findings.` or when every finding is the owner's, so a card whose checks run
lint can land while the owner has an open question. `--strict` exits the same
way.

The rules:

- Outside Icebox: a size, the three v4 headings with text under Problem, and a
  Done when outcome. This is `dev.board.unplanned`, the check `move` and `add`
  make, which keeps a move, an add and lint in agreement.
- Where a card's sections are checked (outside Icebox and not Done, or every
  Done card under `--strict`), `dev.board.unplanned` also reports the shapes of
  `dev.board.shapes`, which `move CARD ready` shares: no text under Change or
  Out of scope, and no `Change:` or `Out of scope:` line under Problem. So a
  move into In Progress, Review, Blocked or Done and an add to Backlog refuse
  them too, and lint reports each once. `dev board discard` skips the shapes.
- A Done card gets the size check only, and a Done card labelled `discarded`
  needs no outcome. A move into Done already refuses a missing or unticked
  outcome, so lint holds a Done card to the outcome rules only under `--strict`.
- An epic with no children needs 1 to 3 outcomes. A card with children needs
  none, and 1 to 3 if it has any, except a Done epic with every child Done,
  which has no count limit. Lint reads the children of every card it checks for
  outcomes.
- With `--strict`, a Done card also needs the outcome count above, with every
  outcome ticked, and the three v4 headings with text under Problem. A discarded
  card is held to the rule `discard` applies. Older Done cards are v1 and fail
  it until their descriptions are rewritten.
- Outside Icebox and Done: a description of at most 400 words. In Ready, In
  Progress, Review, Verify and Release, a checks row, unless the card has
  children. In Ready, no red size.
- `needs:human` sits only in Blocked or Icebox.
- A Blocked card holds a `question` or `blocked` note or a `blocked_by` link.
- An In Progress card holds a claimant, an epic too.
- A Done epic that was not discarded has every child Done: `N of M children
  open`.
- Under `--strict`, a Done card that was not discarded has every outcome
  ticked.
- A Done card that was not discarded names no one as both its builder and a
  reviewer: `built and reviewed by the same name: NAME`. The builders are the
  names in the card's claim records, and the reviewers are the `by` names in its
  review records. Every name in a claim record counts as a builder, whatever
  role it worked in.
- A Done card that was not discarded names no one as both its builder and a
  verifier: `built and verified by the same name: NAME`. The verifiers are the
  names in the card's dev-tick records, which a tick writes (see the dev-tick
  record under `outcome`).
- An open card outside Icebox that is `blocked_by` an open sibling, a card
  under the same epic, shares a source or test path with it (`sibling-link`):
  `blocked_by SIBLING shares no source or test path`. A path counts when it is
  equal to one of the sibling's or a parent folder of it. A path under
  `generated/`, `tests/dev/fixtures` or `docs/`, in a snapshot folder, or named
  `README.md`, `CLAUDE.md` or `AGENTS.md` never counts. Lint skips a link when
  either card has an empty files field, when the sibling is Done, and when the
  link points to another board.

A card whose outcomes Pomb sent in a shape dev cannot read is reported as
`outcomes unreadable`, never as having no outcomes.

Fixing a finding is the agent's job, except on a `needs:human` card, which
belongs to the owner apart from its size. An agent may set that with
`dev board size CARD 1`, `2`, `3` or `3+`.

A project makes `--strict` its default with a `[board.lint]` table in
`.dev/config.toml`. The file may be the project file or the user file, as with
`[board]`. `strict` must be `true` or `false`, otherwise `dev board lint` exits
1 and names the setting:

```toml
[board.lint]
strict = true
```

The same table can list the checks rows every card must hold. The required
setting is a list of commands, and a card row satisfies one when it equals it
or starts with it and a space, so `dev --remote test -- tests/lua/x_test.luau`
counts as `dev --remote test`. `dev board lint` reports an open card in Ready,
In Progress or Review that lacks a listed row, and `dev board move CARD ready`
refuses it. An epic, a card with children and a card labelled `no-change` are
skipped, because a no-change card ships no change to test. A `required` that is
not a list of commands makes both exit 1 and name the setting. A project with no
list keeps the rules above:

```toml
[board.lint]
required = ["dev --remote lint", "dev --remote test"]
```

The `bare_rows` setting lists rows that must appear exactly, so `required`'s
prefix rule does not apply: a card holding only `dev --remote test -- FILE`
lacks the bare row `dev --remote test`. `dev board move CARD ready` refuses a
card without one, and `dev board check` refuses it before it runs any row, so
a card edited after Ready stays honest. An epic and a card with children are
skipped. `dev board lint` reports the same gap as
`checks lack the bare row: ROW`. A `bare_rows` that is not a list of commands
makes all three exit 1 and name the setting:

```toml
[board.lint]
bare_rows = ["dev --remote test"]
```

A `[board.check]` table sets the check timeout setting, the seconds one checks
row may run, which for a ci run counts its jobs' run time and not the ci queue.
A run that gains no job run time over 86400 seconds of waiting records a
timeout, a limit no setting changes. `dev board check`, the land recheck and
`dev board ship` use it, and `--timeout` still overrides it for
`dev board check`. With no setting the limit is 7200 seconds. A `seconds` that
is not a whole number from 1 to 86400 makes them exit 1 and name
`board.check.seconds`:

```toml
[board.check]
seconds = 14400
```

The same table takes a `mac_only` list of test files that only run on macOS. A
`dev --remote test -- FILE` row whose words after the double dash all name
listed files is never started, as the Linux ci container would run no tests and
fail it. The word `Cargo.toml` that narrowing adds does not count as a name
here. A row that names any other suite too runs as usual. `dev board check`
records the row as `not-run` with no ci run id, and the summary counts it as
neither passed nor failed. A `mac_only` that is not a list of file paths makes
`dev board check` exit 1 and name `board.check.mac_only`:

```toml
[board.check]
mac_only = ["tests/lua/mac_only_test.luau"]
```

The table also takes a `source_tree_rows` list of the rows that may stage their
own tree. An entry lists every row whose words begin with the entry's words, so
the entry `dev board` lists the row `dev board check CARD` for every CARD. The
match is by whole words, so an entry never lists a row that merely starts with
the same letters. A leading `! ` and extra spaces do not matter. Only a
listed row is compared by its run's `source_tree`, as the tree comparison below
describes. A `source_tree_rows` that is not a list of command rows makes `dev
board check` exit 1 and name `board.check.source_tree_rows`:

```toml
[board.check]
source_tree_rows = ["dev regress", "dev oracle check"]
```

`dev board check` and the `dev board land` recheck and compile rows narrow a
plain `dev --remote test` row, one with no words after it, to the suites that
cover the working-copy change. This is the selection rule:

- A touched suite is picked itself. A touched suite under `tests/native/`
  leaves the whole row running, alone or beside a Lua module. A path-filtered
  run refuses that path.
- A touched Lua module picks every Lua suite that requires it, directly,
  through the modules that require it, or through a concatenated require such
  as `require("@dev/pkg/" .. name)`, and no other suite. A Luau module is a
  file under a `luau/` folder, which `@dev/x/y` reaches as `x/y.luau` or
  `x/y/init.luau`, and a relative `./helper` require resolves against the
  requiring file, or against the parent of its folder for an `init.luau`. A
  Lua module under a `lua/` folder is required by its dotted name, such as
  `dev.fs`. A suite that names a fixture is not picked, and `dev board ship`
  runs the whole suite as the backstop.
- A touched Lua module also picks every suite under `tests/`, outside
  `tests/native/`, whose text holds the module's file name, extension
  included, as a whole name. No letter, digit, `_`, `-` or `.` may come before
  it, and no letter, digit or `_` after it, so `rewrite.luau` does not name
  `write.luau`. This picks a suite that reads the module source by path. It
  only adds suites: a module that no suite requires, or that a command file
  loads, still leaves the whole suite running. The check note names the suites
  that only this match or the folder match below added.
- A touched Lua module also picks every suite under `tests/`, outside
  `tests/native/`, whose text holds a folder on the module's path as a whole
  quoted string, such as `"luau"` or `"luau/dev/board/"` for
  `luau/dev/board/cli/write.luau`. Single or double quotes may wrap the folder,
  and a leading or trailing slash may sit inside them. The root alone never
  matches. This picks a suite that walks a source folder and checks each file in
  it. The rule does not see a long-bracket string, a folder built by
  concatenation, or a quote that does not match its closing quote. A suite that
  finds its files by a glob over the whole tree and quotes no folder is still
  left to `dev board ship`. A suite that quotes a folder only as a word, such as
  `"luau"` as a language name, is picked as well, and costs one extra suite.
- A touched module under `luau/dev/` also picks every suite that drives the
  dev binary, which embeds the module, so such a suite never needs to require
  it. Those are every bats suite, every shell suite, and every Luau
  suite under `tests/` (not `tests/native/`) that requires `@dev/runtime` for
  the binary's path, or `@dev/testenv`, which runs it, directly or through a
  test helper that does. A change outside `luau/dev/` picks none of them.
- The dev binary embeds a page as a help topic, so a touched Markdown page
  under `docs/` is placed too. It picks the suites that drive the dev binary, as
  above, and every suite under `tests/`, outside `tests/native/`, that names
  its file name as a whole name or quotes `docs` or a folder below it as a whole
  quoted string, by the same two matches. A page in a subfolder also matches the
  folders on its path. A suite that builds the path of a page from pieces and
  quotes neither is reached only when it drives the binary. The page needs no
  requiring suite: with no binary suite and no match, the whole suite runs.
  The rule reads paths only, so any list of touched files is placed this way.
- A touched file that is not a Lua module, a suite or a Markdown page under
  `docs/`, a touched test helper, or a touched module that no Lua suite reaches
  leaves the whole suite running. A Markdown file outside `docs/` is such a
  file.
- A touched module that a command file loads, directly or through other
  modules, leaves the whole suite running. A command file is a Lua file under
  `.dev` that is not a module, not a suite and not under `tests/`. Its parity
  suites run it as a subprocess and never require the module, so the map
  cannot name them. The folder the `dev` alias in `.luaurc` names, which holds
  the generated type declarations, is left out of the files the rule reads, so
  none of its copies of an embedded module counts as a command file.
- A moved or copied file counts at both its old and its new path.
- In a project that holds a suite under `tests/native/`, the row also gets the
  word `Cargo.toml` ahead of the picked suites. The word is no filter. It makes
  the test command run the crate's Rust tests in full: nextest with no filter
  word, every doctest, and the native suites on the default features. It
  selects no suite, so the count in the check note stays the number of suites,
  and a row that the rules above leave whole stays whole.

The recorded row stays the card's own plain row, so the checks fingerprint does
not change. A row that names suites and every other row run as written, and
`dev board ship` runs its release rows whole.

A row whose picked suites would take more than half of the record's 4800-byte
comment budget, as a change to a widely required module does, runs whole
instead, with no suites after it. The check note says
`Row N reaches M suites, so it runs whole.`

A narrowed row is not a full run, and the check note says so. `dev board ship`
runs the whole suite only where the `[board.release]` checks hold the plain
`dev --remote test` row. Where they do not, the note says no later step runs
it. A lead who wants a full run first runs plain `dev --remote test`, or sets
`narrow = false`.

Every repo on a board gets this. A repo that wants the whole suite before each
land sets `narrow` to `false` in `[board.check]`. Then `check` and the land
recheck and compile rows run every row as written and record no `ran=` field.
With no setting, or `true`, narrowing is on. A `narrow` that is not a boolean
makes them exit 1 and name `board.check.narrow`:

```toml
[board.check]
narrow = false
```

The table also takes an `attach_patch` boolean, false when unset. When it is
true, `dev board check` attaches the commit it records to each card it carries,
as the check section below describes. An `attach_patch` that is not a boolean
makes `dev board check` exit 1 and name `board.check.attach_patch`:

```toml
[board.check]
attach_patch = true
```

### landing before starting

A runner lands what passed before it takes a new card. `take` and `move CARD
progress` are refused while In Progress and Review together hold the group
limit, whoever claimed them.

- A board with no limit group is uncapped.
- Cards in Verify and Release do not count.
- A card labelled `trunk-blocker` skips the limit.
- The refusal names the cards in the group, so wait for one to reach Verify or
  land a card that is already there, then take again.
- The landing turn covers the rebase and the push of a first pass, so run `dev
  board check` and `dev board land` without `dev board turn`. A check gives a
  hold back.

## Local boards

`backend = "local"` keeps the board in one JSON file, so a project needs no Pomb
server. Every command works on it, with the same nine columns, size colours and
labels as a Pomb board, so a board reads the same either way.

```toml
[board]
backend = "local"
name = "scratch"
```

The file is `~/.local/state/dev/boards/scratch.json` (under `$XDG_STATE_HOME`
when that is an absolute path), readable by you alone. To keep the board in the
repository and commit it, name a path inside the project:

```toml
[board]
backend = "local"
path = ".dev/board.json"
```

`dev board init` lays out the columns and the palette in the file. A local board
has nothing to sync, so `dev board sync` says so.

A local board works as follows:

- writes: two processes can write at once. Each change takes a lock beside the
  file, reads it again and renames a finished copy into place.
- claims: `take` sets a claim that lapses after twice the card's size and needs
  no loop. `release` gives it up.
- notes: only a note written by dev can be edited or deleted.
- lanes: an optional `swimlanes` list of `{id, name}` in the file orders the
  lanes, and a card's `swimlane_id` names its lane. A card with none or an
  unknown lane sorts after every lane and prints `-` for its lane.

## When Pomb is unreachable

On a Pomb board, a write that cannot reach Pomb, or cannot read the token
(the password store is locked), goes into a queue. The queued commands are
`add`, `move`, `note`, `size`, `label`, `link`, `edit` and `outcome`. `check` is
never queued. Waiting does not mend a token reference that cannot be read from
`keychain:`, `age:`, `env:`, `file:` or `sops:`, so a write for it is never
queued.

A timeout or a gateway error may come after Pomb applied the change. For those,
only a command that is safe to repeat is queued:

- queued: `move`, `size`, `label`, `link`, `edit` and `outcome` with `--untick`
  or with `--tick` and no name.
- failed instead of risking a duplicate: `add`, `note`, an `outcome` append,
  `outcome --rename` (a replay would note the new text as the old) and
  `outcome --convert`. A tick with a name is never queued (see outcome).

A read is never queued. A GET answered 502, 503 or 504 is sent again after 2 and
then 4 seconds before it fails, within one 6 second budget per dev process (see
The Pomb requests). A write is sent once.

A move to Done is never queued. Its outcome check reads the card from Pomb now,
so it is refused and can be run again once Pomb answers. A queued write prints:

```
queued: Pomb unreachable, will sync
```

The queue is `~/.local/state/dev/boards/<name>.queue`, readable by you alone. It
holds the commands as you typed them and never the token.

`dev board sync` replays the queue in order once Pomb answers. Every other
`dev board` command on the board tries that first when the queue is not empty.
Card ids are matched when the change is replayed.

A replay can end in three ways:

- Pomb refuses a change (for example the card is gone): dev reports
  `dropped <command> <card>: <reason>` and removes it, so it is never retried.
- dev is killed in the middle of a change: the change stays queued and may be
  sent twice.
- Pomb is still down: the rest stay queued, and `sync` prints how many are left
  and exits 1.

A missing queue file is an empty queue. A damaged queue file, for example
hand-edited into invalid JSON, is never treated as empty and never overwritten.

`dev board sync` exits 1 and prints:

```
<file>:<line>: <reason>. The queue is left in place.
```

Any other `dev board` command prints that line on standard error, skips the
replay and runs as usual. A write that cannot reach Pomb then fails instead of
being queued. Fix or delete the file to go on.

## Waiting for the board

`dev board wait` blocks until the board changes, so an agent with nothing to do
parks on it instead of polling or ending idle right away. Run it in the
background under `timeout`, and its exit wakes the session:

```
timeout 86400 dev board wait --for ready
timeout 86400 dev board wait --for human
timeout 86400 dev board wait --for lead
timeout 86400 dev board wait --for planner
```

Each mode wakes on its own events:

- `--for ready`, `--for review`, `--for verify` and `--for release`: a card
  added to that column or moved into it, but only a card that still sits there
  and that nobody has claimed. It prints `added <id prefix> to Ready` or
  `moved <id prefix> to Ready`, with the column's name.
- `--for human`: a card the owner moved out of Blocked, and a card in any column
  but Done whose newest comment is the owner's and newer than the wait's start.
  It prints `moved <id prefix> out of Blocked` or
  `the owner commented on <id prefix>`.
- `--for lead`: a card added, moved or updated that is now in Blocked with the
  `needs:lead` label, no claim and without `needs:human`. It skips what
  `next --column blocked` skips: a run card, an epic with an open child or a
  card an open card blocks. It prints
  `<id prefix> is labelled needs:lead in Blocked`. A card labelled before the
  first wait raises no event, so call next again after the first wait. It also
  wakes on a comment whose question is open, is addressed to `lead` and is
  newer than the wait's start, when it is the card's newest comment. It prints
  `<id prefix> has a question for lead`, once per card. A plain note, an
  answered question and a question to another addressee wake nothing.
- `--for planner`: the same for `needs:planner`, and for a question addressed
  to `planner`. It prints `<id prefix> is labelled needs:planner in Blocked` or
  `<id prefix> has a question for planner`.
- no `--for`: every added card, move, update and comment.

A move by an agent never wakes `--for human`, nor does a move made in an
earlier second than the wait started or a comment of an agent. The first
owner event opens a settle window of 60 seconds. The wait keeps listening until
no new event from the owner has come for that long, to catch a second reply,
then prints one line per card the owner touched, not one per comment.

The woken agent reads every comment with `dev board show`. Pomb's events carry
no labels, so `wait` reads the board for each batch of events. It reads no
comments of a card it already reported, and a failed read of the board or a
comment is retried like an unreachable Pomb, up to ten tries in a row.

Any other `--for` value is a usage error. On a local board `wait` prints
`A local board has nothing to wait on.` and exits 1, and it is never queued.

`--card CARD` waits on one card and cannot be mixed with `--for`. It reads the
card's column, its count of `dev-review:` comments and its count of ticked
outcomes, then polls until one of them differs from the first reading and
prints what changed, such as `5af0e005 moved to Review, ticked outcomes 0 to 1`.
It keeps no cursor and sees no event stream. The polls start 5 seconds apart
and back off toward 30 seconds while the card is unchanged, and a failed read
is retried like an unreachable Pomb below.

The command asks Pomb for events after a cursor and holds each request for up to
50 seconds. On a quiet board it repeats until a matching event arrives.

The cursor lives in `~/.local/state/dev/boards/<name>.<mode>.cursor` (`<mode>`
is `ready`, `review`, `verify`, `release`, `human`, `lead`, `planner` or `all`),
readable by you alone and saved after every reply. `--for human` saves it only
when it prints its held lines, so a kill inside the settle window leaves them to
print again. A change made while no wait was running wakes the next one, except
that `--for human` ignores a move made, or an owner comment written, before it
started. With no cursor file the first call starts from now.

When Pomb has dropped the events after the stored cursor, `wait` stores the
oldest one it still has, prints `Events were trimmed. Check the board.` and
exits 0. Look at the board and run it again. A stage wait (`--for ready`,
`review`, `verify` or `release`) instead stores the oldest cursor and keeps
waiting.
`--for human` also keeps waiting on a trim, and exits only when a card that
sat in Blocked or Icebox when it started has left it. It then prints
`Events were trimmed. Check the board.` after the lines it holds.

An unreachable Pomb (no route, a locked password store, a gateway error) is
retried after a pause that doubles from 30 seconds to 5 minutes and starts over
after a good read. After ten failures in a row `wait` exits 1 with the message.

Pomb allows 4 open waits per token and every session shares one, so a fifth
session gets a 429 with the code `too_many_waits`. That is never a failure.
`wait` prints one line on standard error the first time and keeps waiting until
a slot frees.

It retries with a pause that doubles from 30 seconds to 5 minutes. Each pause is
cut by a random fraction of up to a quarter, to keep sessions from retrying
together. Any other refusal, such as a bad token, exits 1 at once.

Exit 124 from `timeout`, or 143 from the `run_with_timeout` wrapper in the
background-work rules, means nothing changed. With nothing to do and no card in
flight, end the session (a session started later under the same `DEV_AGENT`
picks its open run card up with `dev board session`). Otherwise park again.

## Claims

`take` claims a card so no other agent picks it up, and starts a loop that keeps
the claim alive. The claim lasts 900 seconds. The loop renews it every 5 minutes
with curl, so it costs no model turns and outlives the shell that started it.
A Ready card moves to In Progress with the claim. A card in any other column
keeps its column.

The claimant is the name from `take --as NAME`, else the `DEV_AGENT`
environment variable. With neither set, `take` and a `move` into In Progress are
refused with `Set DEV_AGENT to <repo>/<role>[/<card>] to claim a card.` (exit 2)
and claim nothing, so neither command holds a claim under a host name. A name is
one word of letters, digits and `.`, `-`, `_` and `/`, else exit 2. `ls` shows
a live claim's name bare in the held by cell, and `(NAME)` for the last holder
of a Review or Verify card whose claim has ended.

Agents name themselves `<repo>/<role>[/<card>]`: the board name, any role word
and an optional card id, as in `proj/lead` and
`proj/implementer/f5f0e007`. Each part is letters, digits, `.`, `_` and `-`.
The usual roles are `lead`, `runner`, `planner`, `implementer`, one
`<kind>-reviewer` for each review kind, `verifier`, `land`, `release` and
`check`.

A grab on a Pomb card sends the role part of that name as the owner's `role`,
so `proj/implementer/f5f0e007` sends `implementer`.

A name of another shape is refused with
`An agent name is <repo>/<role>[/<card>], got NAME.` (exit 2). That happens when
`take` or a `move` into In Progress would take a new claim, whether the name
came from `DEV_AGENT` or `--as`. Every other command on a card already claimed
under that exact name passes, so a card claimed under an older name finishes and
lands under it.

`move CARD progress` takes the claim itself, under the same name and with the
same keep-alive loop, when nobody holds the card. A card with children stays
unclaimed. A claim this machine already holds is kept, and one held by someone
else leaves the move to fail as the backend answers. A card in Icebox, Backlog
or Ready that has not started meets the checks a move into Ready makes first, so
the move refuses with that message before any claim is taken.

After a claim it takes, `take` prints the card as `show` does, with every
comment in full, so the owner's comments are read before any work. A `move` into
In Progress that takes the claim does the same. A `move` that finds the claim
already held prints only the `moved` line.

```
dev board next
dev board take 8af0e001
dev board move 8af0e001 progress
```

The card's workspace:

- `take` of a card that ends in In Progress makes the card's workspace as `dev
  vcs ws new` does (a jj workspace, or a git worktree on a branch named for the
  card) and prints `workspace PATH`. An existing one is reused. A project with
  no `.jj` or `.git` gets none, and a failed make is a note on standard error
  that leaves the claim in place. When the fetch of the remote of record fails,
  the workspace starts on the local trunk and the take prints the notice of
  `dev vcs ws new` on standard error, which names the remote, what the fetch
  printed, and the short id and date of the commit it starts on. With no local
  trunk the make fails as that note says. A `--on` workspace starts on the
  other card's change, so a failed fetch neither stops it nor prints a notice.
- The workspace lives while the card is In Progress, Review or Verify, and a
  move between those three never touches it.
- A move to Icebox, Backlog, Ready, Release or Blocked, and `ask`, removes the
  workspace when it is empty: an empty working copy and no commits of its own
  above trunk. A workspace that holds work, or that dev cannot read, stays and
  the output says `Kept the workspace PATH.` and the reason, `It holds unlanded
  work.` or `It could not be read: WHY.` The move still happens.
- A move to Done removes an empty workspace and is refused, naming the commits,
  while the workspace holds unlanded work. `land` removes it after the land.
- The removal is the one behind `dev vcs ws rm`, which moves the folder to the
  trash.

A card stacked on another, `dev board take B --on A`:

- It lets two agents share a stack: A is the card whose change B builds on.
  The take skips the `blocked_by` refusal for A only. Another open blocker
  still refuses, and so does a B that A does not block.
- A must be In Progress, Review or Verify on the same board and have a
  workspace, else the take refuses before it claims. A in Backlog or Done, and
  A equal to B, refuse.
- B's workspace is made by the same path as any card's and starts on A's
  change: a jj workspace on a new change above A's working copy, or a git
  worktree on a new branch off A's branch. The output adds `stacked on A`, and
  a status note on B and a note on A say so.
- The workspace records what it sits on, in `.jj/dev-on` for jj and in the
  worktree's own git directory for git. Before each dev command that runs in
  it, dev reads the record.
- jj: jj itself rebases B's change when A's is rewritten, as all workspaces
  share one repo, so dev runs `jj workspace update-stale` in B first. A
  conflict from that rebase stays recorded in B's change, dev prints that the
  workspace has conflicts, and `check` and `land` refuse B until they are
  resolved.
- git: when A's branch has moved, dev runs `git rebase --onto NEW OLD B` first.
  On a conflict dev aborts the rebase, leaves B's branch as it was and refuses
  the command with a sentence naming the conflicting files. A worktree with
  uncommitted changes, a detached HEAD or a rebase in progress refuses the same
  way, before dev starts a rebase. When branch A is gone because A landed, dev
  rebases B from A's recorded tip onto the remote trunk and drops the record.
  The hook runs before `--remote` dispatch too.
- `land` refuses B while A has not landed, with the refusal for a change on an
  unlanded parent. When A lands, B moves onto trunk through the child rule.

`move` refuses to take a claimed card out of In Progress to Review, Ready or
Blocked (exit 1) until its claimant has left a note after claiming it. The
refusal reads ``Card ID has no note from its claimant NAME since the claim. It
looked for a later note by the poster of the claim record (RECORD posted by
TOKEN) and counted only that token's notes. It cannot leave In Progress. Note
what you built, tried and learned first with `dev board note ID TEXT`.`` The
claim writes a `dev-claim: by=NAME` comment.

dev finds the note by who posted it, never by its text or `--as` label. The note
is any later comment by the same poster as the latest such record for the
claimant. The match tries three identities in order:

1. The comment's `token_id`, which survives a rename of the token. Equal ids
   match.
2. The agent name, when both ids exist and differ. Every note that `dev board
   note` posts ends with a blank line and a `dev-agent: NAME` line, where NAME
   is the `--agent` or `DEV_AGENT` value. A claim record holds its name in
   `by=NAME` instead. dev strips the trailer when it reads a comment and reads
   it only as the very last line of the body, and only when NAME has the shape
   of an agent name. A name quoted anywhere else in a body never counts, and
   `note` refuses a text that ends in such a line. Equal names match, and two
   different names never do.
3. The token's name, only when either comment holds no id.

No other comment gets the trailer: a record that begins with a `dev-` prefix
(`dev-claim:`, `dev-review:`, `dev-check:` and the rest) and a note a command
writes for itself keep their exact body. A dev that predates the trailer anchors
some parsers at the end of the body and would read such a comment as none.

A claim and a note posted by one agent under a token that was renamed or
replaced between them therefore still count. A note by another agent under a
replaced token with the same name does not.

The agent name is what the poster says, not a proof: any holder of a token who
runs dev with `--agent NAME` writes it. The fleet's shared worker token is held
by every agent, so under `token_id` alone any agent on that token already passes
as the claimant. The name rule adds one more way in, for a holder of another
token (the standing reviewer, verifier or lead token) who types the claimant's
name, and those holders can already write any note on the card. The check stops
an agent from leaving In Progress without noting its work. It is not a boundary
against a hostile token holder. `land`'s shared-credential refusal, which
catches a reviewer posting on the claimant's token, matches the token alone
(rules 1 and 3) and ignores the agent name.

A comment does not count when its body begins with a prefix a dev command writes
(`dev-check:`, `dev-review:`, `dev-turn:`, `dev-claim:`, `dev-tick:`,
`dev-hold:`, `dev-answer:`, `dev-description:`, `dev-land-rows:`). A comment
whose kind is decision does not count either.

A client that posts through the claim's token, such as a dispatcher, satisfies
the check with any text. A card with no claim record for its claimant is not
checked. A move after the note releases the claim as before.

The loop stops in five cases:

- you `release` the card.
- you `move` the card to any column but In Progress or Blocked.
- Pomb refuses a renewal (the claim is gone).
- twice the card's size has passed: 50 minutes for 1 Pomodoro, 100 for 2
  Pomodori and 150 for the rest. Every renewal restarts that count.
- nobody worked on the card for 30 minutes. Every dev command run under an
  agent name stamps that name, and when the name is `REPO/ROLE/CARD` it stamps
  the card too, so a reviewer or a verifier of the card counts as work on it.
  The loop ends only when the claimant's stamp and the card's stamp are both
  older than 30 minutes and no dev command that wrote one still runs.

A crashed agent therefore loses its claim within 15 minutes of the loop's end. A
network failure does not stop the loop.

These commands renew the claimant's claim and restart the loop, and the claim
lasts 900 seconds after each renewal:

- `check`, before each row and again before each watch window of a row that
  waits in the ci queue past its limit. The loop each renewal restarts lasts for
  the longer of the size's cap and the seconds that row or window may take, so
  the claim lasts through the queue wait. A run stuck in the queue holds the
  card for up to a day, the longest wait with no job progress.
- `land`, before its checks and again after its recheck. Each recheck, compile
  and always row renews the claim of every landing card before it starts and
  before each watch window of its queue wait, so the claim lasts through
  those rows.
- `move`, before it moves the card. A move to any column but In Progress or
  Blocked then releases the claim.

Only a caller that holds the card's claim state and is its claimant renews
anything, and `review` renews nothing. The claim call sends again, up to 3
calls in all, on a gateway status or no answer, as the loop does. A renewal that
fails prints a note and the command goes on. It leaves the old claim and loop as
they were and never releases the claim.

`check` also acts when a row starts and the claim state is gone, which happens
once the loop has ended on a lapsed lease or its cap. While the board still
names the caller, it takes the claim again and starts a new loop. While another
agent holds the card, it prints a note that names the holder and takes no
claim.

A `move` out of In Progress to any column but Blocked also releases the claim
once the move has succeeded. The claimant gets that release from a machine that
holds no claim state too, and a caller with another name leaves the claim as it
was. A refused release prints a warning and leaves the move done.

A `move` to Blocked keeps the owner and the keep-alive loop. `ask` ends them
once Pomb has parked the card, and so does a move out of Blocked from the
machine holding the claim. Otherwise the owner lease runs until it lapses, and a
take from elsewhere is refused with `task owned by NAME until TIME`.

A `move` out of Blocked into In Progress by a name other than the card's last
claimant, while no claim is live, keeps the last claimant. It moves the card
without claiming it for the mover and prints a note that names the last
claimant, so the runner's own next `move` takes the claim again.

The loop's state is a file named for the card in `$XDG_STATE_HOME/dev/board/`,
or `~/.local/state/dev/board/`, with the card, the fence and the loop's pid at
mode 600. It never holds the token.

The loop reads the token for each renewal, from the Keychain or else the store,
and hands it to curl on standard input to keep it out of every argument list,
environment variable, file or output. While you hold a card, `move` and `note`
send its owner fence, and `ls` shows each live owner's holder in a column before
the name.

## Reference: the subcommands in detail

`dev board` is a built-in command with subcommands for any project. It reads and
updates the project's kanban board so an agent never handles the API.

It is machine-local. `--remote` refuses it, as does the root refusal.

`dev help board` lists every subcommand, each drawn from its spec.
`tests/lua/help_test.luau` checks the listing.

### status

`dev board status` prints the board the config names. It reads the board's open
cards for the epics-in-flight block below, and with `--all` it also reads the
inbox. On a Pomb board whose offline queue holds writes it replays them first,
as every other Pomb command does, and prints `queued: N` when some stay
queued.

- It prints `backend: pomb` and `board: <name>` from the config.
- On a Pomb board it then prints `pomb: PATH` with the path of the `pomb`
  binary, or a `pomb: not on PATH` line that says how to install it when none
  is there. The exit code stays 0 either way, and a local board prints no such
  line (see The pomb binary, below).
- It then prints the trunk verdict, if any (below).
- Last it prints `main checkout: N commits behind trunk, run dev vcs follow`
  when the repo's main checkout, which `dev vcs follow` moves, sits on a commit
  that lacks N commits of the trunk this clone knows. The count reads no fetch,
  and `dev vcs follow` fetches before it moves. It prints nothing when the
  checkout is on trunk, when it is on the commit the last `dev board ship`
  moved it onto, or when the checkout or trunk cannot be read. A board that
  deploys keeps the checkout on the shipped commit between ships, so that case
  is no warning.
- Last of all it prints the epics-in-flight block: `epics in flight:`, then one
  line per started epic in board order, `ID NAME: N of M done` and its open
  children by stage, such as `1 Progress, 2 Ready`. An epic is started as
  `next` reads it (below). A board with no started epic prints no block. When
  the board cannot be read it prints one warning line on stderr and the lines
  above stay.

`dev board status --all` then asks Pomb for every card labelled `needs:human`
on the boards the token sees, the one inbox across boards.

- It pages `GET /api/search?q=label:needs:human&limit=100` and follows
  `next_cursor` until the reply holds none, then reads each hit's task for its
  epic name and `column_entered_at` (`created_at` when that is absent). It also
  reads the card's links and comments once each. It writes nothing.
- It prints one line per card: board, id prefix (8 characters), `blocks N`,
  the answer state, epic (`-` for none), name and the card's link, aligned. The
  link is the page `dev board show` prints. With no such card it prints
  `No cards.`
- The order is the number of cards a card blocks, most first, then the time it
  entered its column, oldest first (a card with no known entry last), then the
  id. `N` counts the `blocks` links of the card, so a card whose links Pomb
  will not read counts 0.
- The answer state comes from one read of the card's comments:
  - `owner commented`: the newest comment is the owner's and is not a structured
    answer to a question.
  - `partly answered`: one question on the card is answered and another is open.
  - `unknown`: Pomb would not read the card's comments.
  - `none`: no comment of the owner waits and no question is half answered.
- A card whose task Pomb will not read is still listed, with `-` for its epic,
  and one more line `unreadable: <board>, <board>` names the boards the token
  could not read, in name order.
- A local board has no other boards and prints `No cards.`

#### The pomb binary

`dev board` is moving onto the `pomb` binary's `pomb board` command, to have
dev run it in place of calling the Pomb API itself. No verb calls it yet, and
`dev board status` only reports whether it is installed.

- `dev` looks for `pomb` on PATH, as any other tool, and prints the path it
  found in the `pomb:` line of `dev board status`. A Pomb board prints that
  line right after the board line.
- When PATH holds none, the line reads `pomb: not on PATH` and points at this
  section. The command still exits 0, so nothing that works today stops.
- To install it, download the `pomb` binary from pomb's release page for your
  platform, make it executable and put it in a folder on PATH, such as
  `~/.local/bin`. Then run `dev board status` again to see the path.

#### The trunk verdict

`dev board status` and `dev board next` read the newest run of every pipeline
that ci starts on a trunk move or nightly, to surface a broken trunk to the
agents that work the board for a fix forward. dev keeps no list of those
pipelines. It runs `ci -C DIR run --list --all --json`, which prints one JSON
object per pipeline, and keeps each one whose `on` table sets `trunk` or
`nightly`. For each it runs `ci -C ROOT ps -a --project BOARD --pipeline NAME
--json -n 50`, which names the project by the board's name. Every client gets
these two forms (`dev help boxes`, which forms dev uses). Each call has a 20
second limit, and dev holds no credential for them.

- DIR is a scratch copy of the `.ci` files as trunk holds them, so the list
  never depends on how old the working copy is. A pipeline that landed on
  trunk since the checkout moved is listed, and one trunk removed is not. dev
  reads the files the way `land` reads its config keys, and removes the copy
  when ci has listed it. Where trunk holds no `.ci` file or cannot be read,
  DIR is ROOT and ci lists the working copy's pipelines.

- The verdict reads every pipeline whose `on` table sets `trunk` or `nightly`.
  A red run of a nightly-only pipeline files its card and refuses a ship, but
  `freeze_on_red` leaves that pipeline out, so no land waits for it.
- The verdict reads the newest run by its run id and commit. The last green run
  is the newest older `passed` run among the 50 read.
- The verdict skips every run whose `follow` is not null, which is a bisect
  probe or a rerun that ci started for another run. Such a run is never the
  newest run and never the last green run.
- The verdict skips a failed run whose failed jobs all failed at placement,
  which says nothing about its commit. For each failed run it would take as
  the newest, dev runs `ci -C ROOT ps RUN --json` and reads each
  job. A job counts as a placement refusal when its `state` is `failed`, its
  `started_at` is null and its `cause` is `cannot_run`, `machine_down`,
  `hub_upgraded`, `queue_timed_out`, `left_queue` or `agent_unavailable`. One
  failed job that started or has another cause, or a record dev cannot read,
  keeps the run red. The newest older run that ran takes the skipped run's
  place. A pipeline with no run that ran reads unknown, which files no card and
  refuses nothing. The same skip applies to the release check of `ship` and to
  `freeze_on_red`, which read the same runs.
- Each skipped run is named with `PIPELINE: run RUN skipped, no failed job
  started (CAUSE), so it reads unknown`. The verdict prints the line after its
  usual output, and `ship` and `land` print it on standard error.
- When dev files the card, it runs `ci -C ROOT ps RUN --json` for the failed
  run. The card's Problem names the first bad commit when `first_bad` is set,
  and the reason when `no_first_bad` is set. While the bisect still runs, or
  when ci cannot be read, both are null and the card names neither.
- The culprit can arrive in a later note. When a verdict finds the run's card
  open and its Problem names no bisect answer, it reads `ci ps RUN --json`
  again and, once ci has `first_bad` or `no_first_bad`, adds one status note
  that starts `Late answer from ci.` and holds the same sentence. A card with
  that note, a card whose Problem names the answer and a card in a finished
  column cause no further note and no read of ci.
- When a newest run failed, they file one card at the top of Ready, sized 2 and
  labelled `trunk-blocker`, titled `PIPELINE run RUN failed at SHA` with the
  first 8 characters of the commit, unless a card with that title exists. The
  card names the run and the range from the last green commit to the failed
  one, and lists the cards landed in it. With no green run among the 50, it
  says the range is unknown. When the failed commit is not in the local repo,
  it says so and links no card.
- The card holds three outcomes and two checks rows. The outcomes are the
  cause of the run named in a note (reviewer judgement),
  `Lint passes on the fix` (check: `dev --remote lint`) and
  `The suite passes on the fix` (check: `dev --remote test`). The rows are
  `dev --remote lint` and `dev --remote test`. Each outcome can be ticked
  before the land. The run after the land is left to the next trunk verdict,
  which files a new card when that run fails, a failed job that neither row
  runs included.
- Each landed card in the range gets a `blocked_by` link to the red card. A card
  is in the range when its landed commit is in the failed commit's history and
  not in the green commit's, and only Release cards and Done cards that
  finished after the green run began are read. Each run of the verdict links
  every card in the range that the red card does not block yet, and a link that
  failed does not stop the ones after it.
- Each newest run that failed, or that passed after an earlier green run, also
  adds one status note to every card in its range, found as above. The note is
  one line, `dev-trunk: pipeline=NAME run=RUN from=GREEN to=COMMIT
  verdict=failed|passed`, with the full commit ids. For a passed run the range
  starts at the previous green run. A card that already holds a note for the
  same pipeline and run gets no second one, so a rerun writes nothing new. A
  range that cannot be read (the pipeline has no green run among the 50, or
  the run's commit is not in the local repo) gets no notes. No command
  refuses a note that starts with `dev-trunk:`, so only a verdict writes one.
- Both print `PIPELINE: run RUN failed at SHA, card ID` after their usual
  output, one line per failed pipeline in name order, the same lines each time
  the runs stay the newest. A link that failed adds `, card ID was not linked:
  REASON` to its line.
- A local run, from a check row or `dev --remote`, never counts as a newest or
  green run. ci lists it with a null commit and a source that starts `local`.
  A pushed run with no commit still makes the list unreadable.
- When a newest run passed, is still going or was interrupted, no pipeline runs
  on a trigger, or ci is not installed on the machine, they print nothing.
- When ci cannot be reached, exits non-zero or prints what dev cannot read,
  they print `trunk: verdict unknown, ci could not be read` and carry on.
- When the board cannot be read or the card cannot be filed, they print
  `PIPELINE: run RUN failed at SHA, no card filed: REASON`. The exit code never
  changes.
- `next` reads the verdict only after it has printed its card, and not when its
  own read of the board failed.

### init

`dev board init [--name N] [--admin] [--dry-run]` brings the board to the
standard, or with `--dry-run` lists the changes and writes none.

- It prints one line per change (below).

### ls

`dev board ls [--column C] [--label L] [--size S] [--lane L] [--group]` lists
the cards.

- `--lane L` keeps the cards of one swimlane. A lane the board lacks is a usage
  error (exit 2) that names the lanes it has, and a board with fewer than two
  lanes has none to name.
- On a Pomb board `ls` skips the cards of archived lanes, except that
  `--lane L` naming an archived lane still lists its cards.
- On a Pomb board `ls` reads the paged list per column, only the columns it
  shows, so a large Done column costs nothing.

- It prints one line per card: id prefix (8 characters), column, size, labels
  (`-` for none) and name, in column then board order, aligned.
- A held by cell sits before the name when a listed card has a holder to show.
  A bare name is a live claim. `(NAME)` is the last holder of a Review or
  Verify card with no live claim. A move into Review releases the claim, so
  Pomb reads the name from the owner its list rows keep, and a local board from
  the newest `dev-claim` record. Every other card with no live claim prints `-`.
- On a board with more than one swimlane, a lane column sits after the column,
  and the order is column, then lane order, then position. A card in no known
  lane sorts after every lane and prints `-`. A board with one lane prints no
  lane.
- Done is left out unless `--column` names it.
- A done column such as `1/3` (ticked outcomes over all, `-` for a card with
  none) sits after the labels, only when a listed card has outcomes.
- `--size` keeps one size (`1`, `2`, `3`, `3+` or `unsized`, where a card with
  no colour is unsized).
- It prints `No cards.` when nothing matches.
- When standard output takes colour (`dev.ui.context`: a terminal, no
  `NO_COLOR`, `TERM` not `dumb`) it draws more than the plain lines:
  - A summary line `N cards · n backlog · ...` (the listed cards, by column).
  - The legend `size  ● 1  ●● 2  ●●● 3  ●●●● >3  ○○○ unsized`.
  - A table with a dim bold header (ID, COLUMN, SIZE, LABELS, DONE, HELD BY
    only when a listed card has a holder to show, NAME), where a last holder
    reads `(NAME)` in dim.
  - The size as yellow, green, blue or red dots (`○○○` dim for unsized).
  - DONE as a `▰▱` meter with `2/4` (`-` dim with no outcomes).
  - In Progress green, Blocked yellow, other columns dim and labels yellow.
  - The table goes through `dev.ui.page` when taller than the screen.
- `--group` instead lists the cards under a bold column heading with a dim
  `N cards`, and a dim line saying Done is left out unless `--column done`.
- Piped, with `NO_COLOR` or with `TERM=dumb`, the output is the plain lines
  above and `--group` changes nothing.

### next

`dev board next [--column C] [--for planner|lead] [--lane L] [--max-size N]`
prints the top Ready card that is unclaimed, not blocked and not labelled
`needs:human` or `run`, ranked by the tiers below.

- `--lane L` takes the top such card of one swimlane, with the same usage error
  as `ls` for a lane the board lacks.
- With no `--lane` on a Pomb board of two or more lanes, `next` asks each lane
  in lane order, then lists the whole column once more with no lane filter.
  That last pass is also how it reaches cards in no known lane, and it prints
  the first card it may take. Pomb numbers positions within one lane, so its own
  column order would not put the earlier lane first. A board of one lane sends
  no lane filter. A local board sorts by lane already.
- `next` skips archived lanes: it asks no archived lane and never offers one of
  their cards in the last pass.

- The card is in the `ls` format, followed by `N comments, M the owner's`
  (`1 comment` for one). On a Pomb board a `link: <url>/t/<card id>` line
  follows it.
- A card with an epic gets the epic line under it, `epic ID NAME: N of M done,
  K Ready`, where K counts the epic's children in the Ready stage of their own
  board. Under that comes the epics-in-flight block of `status` (below), when
  an epic is started. A card with no epic gets no epic line. A family or board
  that cannot be read gives one warning line on stderr and the card still
  prints.
- With no such card it prints `No ready cards.` (exit 0). When Ready cards
  remain but are blocked and the first blocked chain ends at an unclaimed Ready
  or Backlog card that a runner may take, it prints `No ready card is free.`,
  names the Ready card the chain holds up, and prints that head card in the `ls`
  format. It follows only `blocked_by` links to cards on the same board, and it
  falls back to the plain line under `--lane` or `--max-size`.
- Comments that cannot be read are exit 1.
- For each card in In Progress, Review or Verify on the same board whose files
  field shares a path with the card it prints, or holds a parent folder or a
  subpath of one, `next` writes `Warning: card ID in COLUMN lists PATH, which
  overlaps PATH of this card.` to stderr, before the card line. A card with no
  files field or no overlap gets none, and the card still prints with the same
  exit code.
- `--column backlog`, `icebox`, `review`, `verify` or `release` takes the top
  such card of that column instead, else `No cards in <column>.` (exit 0).
- `--column blocked` takes the top unclaimed card labelled `needs:lead`, or
  with `--for planner` `needs:planner`. It never takes one labelled
  `needs:human`.
- Like every `next`, it never takes a card that a card outside Release and Done
  blocks, nor an epic with a child that is not Done.
- A blocker on another board counts only while it is outside Release and Done
  (a Release card is already on trunk), and a card on that board that cannot
  be read counts as open.
- The Ready column also sends Pomb's `ready=true` filter.
- Any other column is exit 2.
- `--max-size N` (1, 2 or 3, else exit 2), or `DEV_MAX_SIZE` when the flag is
  absent, skips a card bigger than N Pomodori. That keeps a small model from
  taking a bigger card.
- A card with no size passes. With neither set, nothing is skipped.

On the Ready column `next` ranks every card it may take in three tiers and
prints the first card of the lowest tier:

- Tier 1 is a card labelled `trunk-blocker`.
- Tier 2 is a child of a started epic, and any card that a child of a started
  epic holds a `blocked_by` link to, on this board or another. The epic listed
  first on the board comes first, and an epic on another board comes after
  every epic of this one. A child of an epic on the roadmap board (below)
  is tier 2 too, started or not, and comes before every other epic.
  A card that holds up such work through `blocks` links takes the rank of the
  epic, up to 4 links away and across boards. The walk ends at a done card, a
  card it has met and a card it cannot read, and a child that has started
  gives no rank.
- Tier 3 is every other card.

A tier outranks a lane: inside a tier the lane order and then the board
position decide, as they do for one lane.

An epic is started when any of its children sits in In Progress, Review,
Verify, Release or Done of that child's own board. A child in Backlog, Ready,
Waiting or Blocked never starts it. Nothing is flagged: `next` reads the
columns of the children each time. On Pomb it reads each open epic once, the
links of each child of a started epic that has not started, the family of a
card's epic when that epic is not one of the board's open epics, and the cards
that each remaining Ready card blocks, then the cards those block, each card
and each list of links once.

The `[board.epics]` table caps the started epics of the board. The key
max_started defaults to 2 when neither the project nor the user config sets
it. The project file wins over the user file. While that many epics are
started, `next` skips a child of an epic that is not started and still offers
every other card by its tier. The cap is advisory: `take` and `move` refuse
nothing for it. A value that is not a whole number from 1 up makes `next` exit
1 and name `board.epics.max_started`. When the open columns cannot be read,
`next` warns once on stderr, ranks as if no epic were started and goes on.
Another `--column` ranks nothing.

```toml
[board.epics]
max_started = 3
```

The `[board.roadmap]` table names the board whose Backlog column holds the
owner's epics in the order he wants them. With the key board set, `next` lists
the open cards of that board once and ranks each epic in its Backlog column,
top first. A child of a ranked epic is tier 2 at the rank of its epic, whether
or not the epic has started, and the cap on started epics never skips it. An
epic of this board comes after every ranked epic, and an epic of another board
after those. An epic of the roadmap board outside its Backlog column ranks as
an epic of another board does. The key is unset by default and then `next`
ranks as before. A value that is not a board name, or a name the token cannot
open, makes `next` exit 1 and name `board.roadmap.board`. When the open cards
of the roadmap board cannot be read, `next` warns once on stderr and ranks
every card but a trunk-blocker in tier 3.

```toml
[board.roadmap]
board = "roadmap"
```

The same key guards the order. A person at a terminal (`DEV_AGENT` holds no
role and standard input is a terminal) adds and moves cards on the roadmap
board with no rule. Under an agent name a lead moves a card into the roadmap
Backlog, or inside it, or to Done, or discards one, only with `--source TEXT`,
the owner's words, which dev posts as a decision note. Every other agent adds
or moves a card there only into its Icebox, and moves or discards no card
already on it. `add`, `move` and `discard` below hold the details. A repo with
the key unset has no guarded board.

### boards

`dev board boards` prints the name of every board the token sees, one per
line.

- It reads `GET /api/boards`, which leaves out the boards outside a
  fine-grained token's set.
- On a local board it prints that board's own name.
- An extra word is exit 2.

### whoami

`dev board whoami [--credential NAME]` shows the credential dev board uses, from
`GET /api/v1/auth/whoami`.

- It prints one `key: value` line each for `name`, `kind`, `scope`, `role`,
  `preset`, `label`, `issuer`, `expires` (UTC, `never` when the credential does
  not expire), `boards` (`all`, or the board names), `permissions`, `all` and
  `setting`.
- The `all` line reads `all: yes` for a credential that holds Pomb's all grant
  and `all: no` for one that does not, or whose reply has no `all` field.
- The `setting` line names where the credential came from: `token`,
  `reviewer_token`, `verifier_token` or `lead_token` (the `[board.pomb]`
  settings), `DEV_BOARD_TOKEN` for an issued token, or `role token file` for
  the token file of `DEV_AGENT`.
- With no flag it shows the credential this agent's ordinary calls send.
- `--credential NAME` shows one credential from its setting, whatever the
  agent's name: `worker` (`token`), `lead` (`lead_token`), `reviewer`
  (`reviewer_token`) or `verifier` (`verifier_token`). `lead` opens the board
  as the lead does, so a name that is not a lead is refused.
- A named setting that is not set prints a sentence naming it and is exit 1.
  An unknown NAME is exit 2 with a sentence that lists the four names.
- The `preset` line is the preset the token was minted from, and a token with
  no preset prints no `preset` line.
- A token issued as no role shows `none` for `role`, `label` and `issuer`.
- `issuer` is the name of the lead token that issued it, as it was then.
- The token is never printed.
- A 401 reads as every other refusal does, with ``The role token file for
  DEV_AGENT expired. Mint it again with `dev board token mint`.`` for an
  expired role token.
- A local board holds no credential, so it is exit 1.
- An extra word is exit 2.
- The last line is `drift`, how far the token's permissions moved from its
  role's template, from the `drift` object of whoami. It reads
  `drift: beyond A, B; lacks C`, and leaves out an empty part. It reads
  `drift: none` for a token with no role, no drift object or two empty lists.
  Dev takes no action on drift.

### permissions

`dev board permissions` prints Pomb's permission catalog, from
`GET /api/v1/auth/permissions`, which any token may read.

- It prints one `name (group): presets` line per entry, in Pomb's order, with
  the presets that hold it. Compare it with the `permissions` of `whoami` to
  see what a token may do.
- The token is never printed.
- A local board is exit 1, and an extra word is exit 2.

### columns

`dev board columns [BOARD]` lists the columns of the board named BOARD, else of
this project's board.

- It prints one per line in board order, with ` (done)` after a column that
  finishes a card, then ` (clears blockers)` after one whose `clears_blockers`
  flag is set, then ` (blocked)` after one whose `is_blocked` flag is set,
  then ` (gate pending)` after the one whose `gate_pending` flag is set
  (`GET /api/boards/{id}`, `columns`).
- A board the token does not see is exit 1 and says no board has that name.
- A local board answers only for its own name and refuses any other with
  exit 1.
- A second word is exit 2.

### column

`dev board column NAME [--clears-blockers on|off] [--blocked on|off]
[--gate-pending on|off]` sets the flags of the column named NAME on this
project's Pomb board. It matches the name in any case and sends
`PATCH /api/columns/{id}` with the named flags as booleans.

- A flag takes `on` or `off`, and any other value is exit 2.
- `--gate-pending on` flags the column that holds landed cards for their trunk
  runs. At most one column holds it, and Pomb clears it on every other column
  in the same write. The `gate_pending` column rules sit under `land`, and
  `dev board columns` reads the flag back as ` (gate pending)`.
- A call with no flag, or with no column name, is exit 2.
- A name the board does not hold is exit 1 and says so.
- A local board has no such flags and refuses with exit 1.
- A Pomb 403 prints the same permission message as `dev board limits --set`,
  which names the lead token and `columns.edit`.

### limits

`dev board limits [BOARD]` lists the limits of the board named BOARD, else of
this project's board, from a fresh `GET /api/boards/{id}`.

- On a Pomb board the first line is `mode: refuse` or `mode: warn`, from the
  `limit_mode` of the board GET. A board with no `limit_mode` reads as `warn`.
  A local board prints no mode line.
- It prints one line per column limit as `COLUMN: N UNIT`, where UNIT is
  `count` or `hours` from the column's `limit_unit`.
- It then prints one line per limit group as `COLUMN, COLUMN: N (C in flight)`,
  where C is the group's `count`. A group always counts cards.
- A board with no limit group is exit 1 and the last line says
  `The board has no limit group.`
- A local board is exit 1.
- A second word is exit 2.

A project names the stages whose columns the group holds with
`[board.limits] stages = ["progress", "review", "verify"]` in `.dev/config.toml`
(default `["progress", "review"]`). `dev board init` brings the group to them
and never reads the limit from config.

A card with the `trunk-blocker` label skips these limits. `take` and `move` do
not refuse it at a column or group limit, and `move` adds `?force=true` to the
Pomb move URL (the only place Pomb reads it), which makes Pomb skip the limits
too. A move of any other card sends no `force`. Only a card whose change
unblocks every landing carries the label, and the owner's standing exemption
decides which one that is.

The limits let through at most one trunk-blocker card at a time. While another
card in the group's columns carries the label, a second one is checked against
the limits like any card, so a full group refuses it.

`dev board limits --set N` sets the limit of the group that holds the In
Progress and Review columns on this project's board.

- N is a whole number of at least 1, else exit 2. A board name beside `--set`
  is exit 2.
- It reads the board, then sends `PATCH /api/boards/{id}/limit-groups/{group}`
  with the group's own `column_ids` and the new `limit`, as Pomb replaces both.
- Pomb needs `columns.edit` on the board. A lead token holds it and a worker
  token does not, so `--set` needs a lead name for `DEV_AGENT` and the
  `lead_token` setting of `[board.pomb]`. Any other name is refused as exit 1
  before a request goes out. A 403 still prints a sentence that names the lead
  token and is exit 1.
- A board with no group that holds the two columns is exit 1.
- A local board has no limit group and is exit 1 with a sentence.
- On success it prints `Set the limit of In Progress and Review to N.`
  with the board's own column names.

`dev board limits --mode refuse|warn` sets the limit mode of this project's
board. With `refuse` Pomb refuses a move over a limit, and with `warn` it lets
the move through and reports a warning.

- Any other value is exit 2, and so is a board name beside `--mode` or the
  `--set` flag beside it.
- It sends `PUT /api/boards/{id}/limit-mode` with `{"limit_mode":MODE}`.
- Pomb needs `columns.edit` to set `refuse`, which a lead token holds, so
  `--mode` needs a lead name for `DEV_AGENT` and the `lead_token` setting of
  `[board.pomb]`. Any other name is refused as exit 1 before a request goes
  out. A 403 for `refuse` prints the sentence that names the lead token and is
  exit 1.
- Setting `warn` also needs `boards.configure`, which only an admin token holds.
  A 403 for `warn` prints a sentence that says so and is exit 1.
- A local board has no limit mode and is exit 1 with a sentence.
- On success it prints `Set the limit mode to MODE.`

### add

`dev board add NAME [--board B] [--blocked-by CARD]... [--from CARD]
[--id-only] [--top | --before CARD | --after CARD] [--column C] [--lane L]
[--description TEXT] [--problem TEXT] [--change TEXT]... [--out-of-scope TEXT]
[--source TEXT] [--size S] [--label L]... [--reason TEXT] [--checks CMD]...
[--done-when TEXT]...` creates the card.

- The card goes in Backlog by default.
- On a Pomb board `add` prints `link: <url>/t/<card id>` under the `added` line.
- `--lane L` puts the card in that swimlane, and without it Pomb picks the
  lane. A lane the board lacks is a usage error (exit 2) that names the lanes
  it has. `--before` and `--after` put the card in the lane of `CARD`, and a
  `--lane` that names another lane is a usage error.
- It prints `added <id prefix> <column>`.
- The name is one argument, so quote a name of several words. A second word,
  such as a value after one `--label`, `--blocked-by` or `--done-when`, is a
  usage error (exit 2, `Unexpected argument WORD.`) before the board opens, and
  nothing is written or queued. With the name after the flags, the stray value
  fills the name and the refusal names the name as the extra word.
- `--size` gives the card the colour of the size, as `size` does.
- Each `--label L` (a list, so `--label a,b` equals two uses, duplicates
  dropped) gives it a label.
- `--label trunk-blocker` is refused (exit 1) from a name `guards.is_lead` does
  not read as a lead. Dev sets that label itself on a red trunk run, and a
  lead may set it by hand with `--reason TEXT`, which dev posts as a decision
  note on the new card. `--reason` without the label is a usage error (exit 2).
  The card dev files for a red trunk run takes the label with no reason. The
  code that files it passes dev's own add call, which no flag reaches.
- Unless the column is Icebox, the description is given the three card format
  v4 headings (`## Problem`, `## Change`, `## Out of scope`). The text comes
  from one of two sources:
  - `--description` text fills Problem.
  - Each section is filled from `--problem`, `--change` and `--out-of-scope`.
    These cannot go with `--description` (exit 2), and `dev.board.compose`
    builds the text.
- `--source TEXT` adds a fourth, optional `## Source` section after Out of
  scope, which holds the owner's dated words and a link. A blank `--source`
  adds no section, a `--description` that also holds a Problem, Change or Out
  of scope heading keeps its own `## Source` section as it is, and `## Source`
  is never required to enter Backlog or Ready.
  The text under it raises no hex id or path warning, as with Change.
- Each `--change TEXT` (repeatable) is one line of the Change section, in the
  order given. A line gets a `- ` bullet unless it already starts with `- `.
- A repeated `--problem`, `--out-of-scope` or `--source` is a usage error
  naming the flag (exit 2) to avoid dropping text silently.
- A text that already holds one of those headings or the v1 `## Done when` is
  kept as it is.
- An Icebox card gets the text as given and none otherwise.

Where the card goes:

- `--board B` files the card on the Pomb board named `B` from any repo, using
  this repo's column names.
- A board Pomb does not list is refused (exit 1) before anything is added.
- A local board refuses `--board`.
- On the roadmap board, an agent name files only into the Icebox stage, which
  is the column when `--column` is not given, and any other column is refused
  (exit 1) in one sentence that names the board. A person at a terminal files
  where `--column` says. The rule reads the board the command resolves, so a
  `--board` flag and a card word with a board prefix are held to it alike.

Placement:

- `--top` puts the new card first in its column. `--before CARD` and
  `--after CARD` put it directly above or below `CARD`. Without one, the card
  lands at the bottom.
- `add` moves the card to that position after it is created, with the call
  `order` makes.
- More than one of the three is a usage error (exit 2), and so is a `CARD` in
  another column than the new card's. The message names both columns. An
  unknown `CARD` is refused (exit 1). Both are checked before the card is
  created.
- If the move then fails, `add` exits 1 naming the card, which was added but
  not placed. The refusal is not queued for a later sync.

Links:

- Each `--blocked-by CARD` (a list, so `a,b` equals two uses) links the new
  card as `blocked_by` that card, looked up on the board the card is filed on
  (`BOARD:CARD` reaches another).
- An unknown blocker is refused before the card is added.
- `--from CARD` links the new card as `related` to the card it came from,
  looked up the same way.
- An unknown card is refused before anything is added.
- A follow-up enters Backlog. `--from` with a `--column` other than Backlog or
  Icebox is a usage error (exit 2) that names `--from` and says a follow-up
  enters Backlog, and nothing is added.
- If a link then fails, `add` exits 1 naming the card and the other card. The
  refusal is not queued for a later sync.

`--id-only`:

- It prints the full card id alone on standard output in place of the `added`
  line, for a script to capture.
- Warnings still go to standard error, and a failed add prints nothing on
  standard output.
- An `add --id-only` that cannot reach Pomb is refused and never queued, as a
  queued add has no id to print.

Ready and the card format:

- Only a planner or lead files into Ready. `--column ready` under a `DEV_AGENT`
  whose role is anything else, or under no role and no terminal, is a usage
  error (exit 2) that names the role and says to add the card to Backlog. The
  owner at a terminal is not refused, a card labelled `trunk-blocker` is not
  refused (only a lead or dev, as `status` and `next` file it for any role, can
  add that label), and `move` into Ready is unchanged.
- `--column ready` without a `--size` of `1`, `2` or `3` is a usage error
  (exit 2), by the same rule as `move`.
- So is any other column but Icebox (Backlog by default) for a card with no
  size, a description that lacks a heading or text under Problem, or no
  `--done-when` outcome. The message reads
  `a card outside Icebox needs a size, card format v4 and Done when outcomes,
  and this one lacks ...` and is checked before the backend adds anything.
- A `--column ready` whose description lacks a heading or text under one is a
  usage error too.
- So is a `--column ready` that has no 3 to 7 `--done-when` outcomes. It is
  checked after the scaffold, so a Ready card needs a full `--description`.

Outcomes:

- Each `--done-when TEXT` (repeatable, at most 7, a blank one is exit 2) is one
  Done when outcome.
- `add` creates the card first and then appends each item as a subtask
  (`POST /api/tasks/{id}/subtasks` with `name`, in order, which needs the
  `work` preset). A local card keeps them in `outcomes` with `id`, `name` and
  `done`.
- A queued add replays with its items, as the queue holds the command as typed.
- `add` never deletes, so nothing is rolled back and nothing is retried when
  an append fails after the card exists.
- In that case `add` exits 1 with
  `<id prefix> was added to <column> but outcome N of M was not: <reason>`.
  It names the card and never reads as unreachable, so it is not queued and a
  replay cannot add the card twice. The outcomes before N stay on the card.
- A Pomb `add --column ready` with outcomes creates the card in Backlog,
  appends the subtasks and then moves it to Ready, so the card is never in
  Ready without them.
- A failed move says
  `<id prefix> was added to Backlog with its outcomes but the move to Ready
  failed. Pomb's error was <reason>.`.

Checks:

- Each `--checks CMD` (repeatable) gives the card one row of the board's checks
  field `runner.checks`, a table whose `run` column holds the command.
- A blank command, or one that `dev board check` would refuse, is exit 2, as
  for `checks`.
- It sends `POST /api/tasks` with `fields`, and a local card keeps the rows in
  `checks`.
- A `--checks`, or a `--column ready`, on a Pomb board that has no checks field
  is a usage error saying
  ``The board has no checks field. Run `dev board init` to add it.``
- A `--column ready` with no `--checks` is a usage error too:
  `A card needs a checks row before it enters Ready. Pass --checks CMD.` It is
  checked after the heading check and before the backend adds anything.
- An Icebox card is exempt.

Close titles:

- After it adds the card, `add` reads the open cards (one `Backend:cards` call
  with `{ open = true }`, which a Pomb board answers from the paged list of
  each column not marked done) and warns about each whose title is close to
  the new one. It still adds the card and exits 0.
- A title is a set of lowercase words, each with a trailing plural `s` cut
  unless the word has three letters or fewer, ends in `ss` or is a common word.
  The common words `a`, `an`, `the`, `of`, `to`, `in`, `on`, `for`, `and`, `or`,
  `with`, `by`, `is`, `are`, `be`, `as`, `at`, `it`, `its`, `from`, `that`,
  `this`, `into`, `when`, `which`, `dev`, `board` and `card` are left out.
- Two titles are close when their sets are the same, or when they share at
  least two words and the shared words, counted twice, make up at least half of
  the words of both sets together (`2 * shared >= (left + right) / 2`).
- Each warning reads `Card <id prefix> in <column> is open and has a close
  title: <title>.` A card in a done column, a discarded card included, never
  matches.

### label

`dev board label CARD [+]L... [--remove L]... [--reason TEXT]` adds and removes
labels.

- It adds labels (`L` or `+L`) and removes them (`--remove L`, a list flag
  declared in the row's flags, so no `--` is needed and `a,b` equals two uses).
- It applies the adds first in order and then the removals.
- It prints `labelled <id prefix> <labels, comma-joined, or ->`.
- It reads the card's labels, applies the changes and sends the whole list
  (`PATCH /api/tasks/{id}` with `labels`, which replaces the list), with the
  claim's fence when this machine holds one.
- Adding a label the card has and removing one it lacks are no-ops that send
  nothing.
- A label is one word with no whitespace and no leading `-` (after a `+`, or as
  the `--remove` value), else exit 2. No label at all is exit 2.
- A word starting with `-` reaches the command only through `--` or a queue
  file written by an older dev, and still removes that label. A queued old-form
  command therefore replays.
- Adding `trunk-blocker` is refused (exit 1) from a name that `guards.is_lead`
  does not read as a lead. Dev sets that label itself on a red trunk run, and a
  lead may set it by hand with `--reason TEXT`, which dev posts as a decision
  note on the card, as `allow` does. `--reason` without that label is a usage
  error (exit 2), and a lead who gives none gets one too. Removing the label
  with `--remove trunk-blocker` stays open to every name.
- `needs:lead` and `needs:human` are ordinary labels, with one exception.
  Adding `needs:human` to a card outside Blocked and Icebox is refused with
  `Card <id prefix> is in <column>, and needs:human lives only in Blocked or
  Icebox. Move it there first.` (exit 1, on both backends and on a queued
  replay).
- Removing `needs:human` is allowed in any column, and dev does not check which
  of the two cases below applies.
- An agent removes it after the owner answers in that agent's own session. It
  records the answer with `dev board answer CARD --choice N --via typed --quote
  TEXT --unchanged REASON`. On Pomb, a partial answer keeps `needs:human` while
  another question stays open.
  On Pomb, the answer that settles the last open choice removes the label and
  moves the card to the chosen column.
- An agent also removes it after the owner moves the card out of Blocked or
  Icebox. The first agent that finds the card in another column runs `dev board
  label CARD --remove needs:human`. That agent then follows the new column's
  meaning.

### escalate

`dev board escalate CARD TEXT` hands a `needs:planner` card up to `needs:lead`.

- It prints `escalated <id prefix> to needs:lead`. The column stays.
- On Pomb it is one `POST /api/tasks/<id>/escalate` with `{tier, reason}`. TEXT
  holds the numbered menu of choices and is the reason.
- Pomb writes the blocked note and swaps the tier label in that one write. The
  call needs only `comments.write`, so the implementer, reviewer, verifier and
  release roles may use it.
- The claim's fence goes along when this machine holds one.
- A local board appends the blocked note and swaps the label in one update.
- A card without `needs:planner` is refused before anything is written
  (exit 1), and so is a card outside Blocked. A `needs:planner` card waits in
  Blocked, and next, wait and stale read the lead label only there. An empty
  TEXT is refused with exit 2.
- A refusal from Pomb (a locked card, a stale fence, a missing permission) is
  exit 1 with Pomb's message, and nothing is written.
- It refuses `--question`, `--choice`, `--recommend` and `--why` (exit 2) and
  points to `dev board ask`, which only the owner's questions use.

### answer

`dev board answer CARD --choice N --via typed --quote TEXT --unchanged REASON`
records the owner's answer on a `needs:human` card.

- On Pomb it answers through Pomb's answer API instead, as the `needs:human`
  section above says. The steps below are the local board's.
- It removes `needs:human` from the card's labels. The other labels and the
  column stay.
- It then posts one decision note, `Owner's answer: choice N, quote: TEXT`,
  which names no source. The `dev-answer:` record keeps the `--via`. Both writes
  carry the claim's fence when this machine holds one.
- It then writes the `--file` description, or posts the `--unchanged` reason as
  a second decision note. A local board has no other open question and keeps no
  history, so it always writes and never binds the answer.
- It prints `answered <id prefix> with choice N. The card stays in <column>.
  Move it with: dev board move <id prefix> COLUMN`, then a line for the
  description or the note.
- The words after `--quote` are the quote.
- A card without `needs:human` is refused (exit 1). A missing flag, a
  `--choice` that is not a whole number from 1 and an empty quote are refused
  too (exit 2). All are refused before anything is written.
- Pomb refuses a comment on a labelled card, so the label goes first.
- A note that fails after the label is gone is exit 1. It prints the
  `dev board note CARD --kind decision` command with the full text, so the
  quote is not lost.
- `answer` is never queued, to keep a replay from posting the note twice.
- dev cannot tell a typed answer from a relayed one, so it records the `--via`
  the caller names and checks nothing against the session. The command is for
  the agent whose own session the owner answered in.

### epic

`dev board epic CARD` turns a card into an epic.

- It sends `PATCH /api/tasks/{id}` with `{"kind": "epic"}` (`tasks.edit`) and
  prints `made <id prefix> an epic`.
- Pomb answers a live claim with a `409` `claim_held` and a card that is
  already an epic with a `400`. dev prints Pomb's words and exits 1.
- A local board stores `kind` on the card and refuses a card that is already an
  epic.
- Turning an epic back into a plain card is not supported.
- `add --epic` creates the card with `"kind": "epic"`, on a local board too.

### due

`dev board due CARD [DATE | --clear]` shows, sets or clears a card's due date.

- With only `CARD` it prints `<id prefix> due DATE`, or
  `<id prefix> has no due date`.
- `DATE` is `YYYY-MM-DD` and must be a real calendar day. Anything else exits 2
  before any request.
- `DATE` sends `PATCH /api/tasks/{id}` with `{"due_at": "DATE"}`, the bare
  date, which Pomb makes due at the board's due time in its own zone. It
  prints `set <id prefix> due DATE`. `--clear` sends `null` and prints
  `cleared <id prefix> due`.
- `show` prints a `due:` line while a date is set. A local board stores the
  date on the card.
- A write made while Pomb is unreachable is queued and replays safely.
- dev sets no reminder on the date.

### link

`dev board link CARD KIND OTHER` links a card to another.

- It prints `linked <id prefix> <kind> <other>`.
- `KIND` is `blocked_by`, `blocks`, `related` or `parent`, else exit 2.
- `parent` is held by the child and names the epic as `OTHER`, which must be an
  epic. dev refuses any other card before any request, with ``Card <id prefix>
  is not an epic. Make it one with `dev board epic <id prefix>`.``
- Epics nest to any depth and a card has one epic. Pomb answers a second epic
  or a cycle with a `400` (exit 1).
- A local board refuses the same itself (`The card already has an epic.`,
  `The link would make a cycle of epics between A and B.`). Linking the same
  epic twice changes nothing.
- `OTHER` is a card of this board (an id or a prefix of 8 hex characters or
  more) or `BOARD:PREFIX` for a card of another board of the same Pomb server.
- For `BOARD:PREFIX`, dev reads that board (`other_board`), resolves the prefix
  there and sends the other card's full id (`POST /api/tasks/{id}/links` with
  `kind` and `target_id`).
- An unknown board or card is exit 1.
- Pomb answers an existing link unchanged, so linking twice is safe.
- `link` is queued while Pomb is unreachable, like `label`. The prefix is
  resolved at replay time.
- Pomb refuses a card linked to itself or a cycle (`400`, exit 1).
- A `blocks` link is the same link as `blocked_by` on the other card.
- A local board stores the link in the `links` of the card that holds it
  (`blocked_by` for both blocking forms).
- A local board refuses a self link and a cycle itself, and links only its own
  cards (`BOARD:` is exit 1).
- A local board's `next` skips a card with a `blocked_by` target outside a Done
  or Release column.
- `take` and `move CARD progress` refuse a card in Icebox, Backlog or Ready
  while a `blocked_by` card is outside Release and Done, and name that open
  blocker. A Release card is already on trunk, so it no longer holds the card.
  A board that cannot be read refuses with the reason. A planner or scoper
  taking a card to plan it, and a card in any later column, are not refused.

### links

`dev board links CARD` lists the card's links.

- It prints one aligned line each: the kind (`blocked_by`, `blocks`,
  `related`, `parent` or `child`, as the card sees it), the other card's
  8-character id prefix, its board name (`-` for this board) and its column
  (`-` when the card cannot be read).
- The order is the one the backend gives, else it prints `No links.`
- A Pomb board reads `GET /api/tasks/{id}/links`. That lists the links the card
  holds and a `blocks`, `related` or `child` entry for each link another card
  holds on it.
- A Pomb board names a link's board from `GET /api/boards`. An id Pomb no
  longer lists is shown as the id.
- A local board lists the card's own `links`, then three kinds of entry for the
  links other cards hold on it:
  - A `blocks` entry for each `blocked_by` link.
  - A `related` entry for each `related` link held the other way.
  - A `child` entry for each `parent` link.
- A missing or unknown card is exit 1.
- Removing a link is `unlink`, below.

### questions

`dev board questions` lists the open questions addressed to the calling token.

- It sends `GET /api/questions/open` with no query. Pomb filters by the token
  and orders the rows oldest first, and dev keeps that order.
- It prints one aligned line each: the card's 8-character id prefix, the
  comment's 8-character id prefix, the board name, the column name, the asker,
  the age (`45s`, `12m`, `3h` or `2d`, from `age_seconds`) and the card title.
  With no row it prints `No question is open.` and exits 0.
- A Pomb refusal, a Pomb without the route included, prints Pomb's message and
  exits 1.
- A 503 `busy` is a gateway status, so the read is sent again after 2 and then
  4 seconds, three tries in all (see The Pomb requests).
- A local board refuses it.

### unlink

`dev board unlink CARD KIND OTHER` removes the link of that KIND from the card
to OTHER (a card of this board, or `BOARD:PREFIX`).

- It prints `unlinked` with the same three words `link` prints.
- KIND and OTHER must match a line `links CARD` lists, else exit 1 with that
  listing after the message.
- A `blocks` line is removed as the `blocked_by` the other card holds, and a
  `related` line from whichever card holds it.
- A Pomb board reads `GET /api/tasks/{id}/links` on the holder for the link's
  id and sends `DELETE /api/tasks/{id}/links/{link_id}`.
- A 403 `permission_denied` for `links.delete` that names no board exits 1 as
  `Pomb kept the link`, and leaves the link in place.
- The change is not queued while Pomb is unreachable (exit 1,
  `Board unavailable`).
- A local board removes the link from the card that holds it.

### attach

`dev board attach CARD FILE...` uploads each file to the card.

- It sends each file to `POST /api/tasks/{id}/attachments` as a multipart
  `file` part, after one `GET /api/tasks/{id}/attachments` that lists the names
  the card holds.
- A name already held prints `skipped <name>`. Any other prints
  `attached <id prefix> <name>`.
- Pomb's refusal for a file (size, type, `quota_exceeded`,
  `duplicate_attachment`) prints as Pomb words it after the file's name. The
  other files still upload, and the exit is 1.
- A 503 `busy` is retried twice after a 2 second nap.
- A local board refuses it.

### attachments

`dev board attachments CARD` lists the card's attachments.

- It prints `<id prefix>  <size>  <name>` for each, in the order Pomb lists
  them, else `No attachments.`
- Listing is its own command, to keep `show` at one request.
- A local board refuses it.

### download

`dev board download CARD ATTACHMENT [--out DIR]` saves one attachment.

- ATTACHMENT is an id prefix or an exact name from `attachments`. A word that
  matches none or several exits 1.
- It sends `GET /api/tasks/{id}/attachments/{attachment_id}/file` and has curl
  write the body to DIR under the attachment's name. The token goes to curl on
  standard input, as in every request, so no argv holds it.
- DIR is `--out`, which must be an existing directory, else a new directory in
  the system temp dir.
- It prints the saved path.
- A local board refuses it.

### detach

`dev board detach CARD ID` removes one attachment.

- It finds the attachment whose id starts with ID in the card's list, sends
  `DELETE /api/tasks/{id}/attachments/{attachment_id}` and prints
  `detached <id prefix> <name>`.
- An id that matches none or several exits 1.
- A 403 `permission_denied` for `attachments.delete` is reported by the
  permission message.
- A local board refuses it.

### replace

`dev board replace CARD ATTACHMENT FILE` swaps one attachment's file in place.

- ATTACHMENT is an id prefix from `attachments`. One that matches none or
  several exits 1, and so does a FILE that is not a file.
- It sends `PUT /api/tasks/{id}/attachments/{attachment_id}/file` with the
  file's raw bytes as `application/octet-stream`, so the 5 MiB cap of the JSON
  form does not apply. Pomb keeps the attachment's id and name.
- It prints `replaced <id prefix> <name>`.
- A 403 `permission_denied` for `attachments.replace` prints that the token
  lacks the permission, which only the Admin preset holds unless the owner adds
  it. Any other refusal prints as Pomb words it.
- A 503 `busy` is retried twice after a 2 second nap.
- A local board refuses it.

### delete

`dev board delete CARD --reason TEXT` moves a card to Pomb's recycle bin for
the lead.

- It reads `lead_token` from `[board.pomb]`, not `token`.
- It adds a `decision` comment `the lead deletes this card, reason: TEXT`, so
  the reason stays on the card when it is restored.
- It then sends `DELETE /api/tasks/{id}` and prints
  `moved <id prefix> to the bin`.
- A `DEV_AGENT` that is not a lead name is refused with exit 1 before any token
  is read or any call is made.
- A lead name has a role segment (the second) of `lead`, as in
  `proj/lead/CARD/1`, or holds no slash and stdin is a terminal.
  `token mint` reads the same helper.
- A missing card or `--reason` exits 2 before any token is read, with the
  usage line `usage: dev board delete --reason NAME <card>`. A blank `--reason`
  still exits 2 with `Needs a card and --reason TEXT.`
- A local board has no bin and exits 1.
- Pomb's refusals print as they come. A `permission_denied` 403 names the
  permission and board, and `card_locked` says the card is locked.
- A locked card refuses the comment first and keeps nothing. When Pomb refuses
  the delete after the comment was posted, the comment stays on the card.
- The change is not queued while Pomb is unreachable.
- Emptying the bin and deleting from it stay with the owner.

### restore

`dev board restore CARD` brings a card back from Pomb's recycle bin, with the
ordinary token (Pomb asks only `tasks.edit` of it).

- It reads the binned cards from `GET /api/boards/{id}/bin`, resolves the id
  prefix among them, sends `POST /api/bin/{id}/restore` and prints
  `restored <id prefix> to <column>`.
- A card that is not in the bin exits 1 with `No card in the bin starts with
  ID.`
- A local board has no bin and exits 1.
- The output always adds that the links the delete dropped stay dropped and are
  added again with `dev board link` (Pomb keeps no record of which ones
  they were).
- A card whose old column is gone comes back to the board's first column.
- Listing the bin and emptying it are not commands.

### audit

`dev board audit` lists every card carrying the `decided` label, in
any column, in board order. Each line holds the id prefix, column, size and
name, aligned. It prints `No agent-decided cards.` when no card carries the
label. It only reads the board.

`dev board audit --ticks` lists the ticks of the leads instead, on cards in any
column and with or without the label.

- A tick counts when its `dev-tick: by=NAME outcome=N` record names a lead,
  by the same test the guards use: a role segment of `lead`. A tick by a
  verifier or any other name is left out.
- Each line holds the card's id prefix, its column, the outcome number, the
  ticker, the record's time in UTC to the minute and the reason, aligned, oldest
  first.
- The reason is the one the tick's decision note holds. That note reads
  `NAME ticked outcome N. Reason: TEXT` and follows the record, or
  `NAME ticked outcome N. Owner's instruction: TEXT` on a card whose action is
  `local-action`. The note joins the latest record of the same name and outcome
  that has no reason yet, and its words print on one line.
- A lead's reason note with no record before it is listed as a tick of its own,
  at the note's time. That covers a reason note that has no tick record. A
  tick by `DEV_AGENT` alone on an unclaimed card writes its record, so it is
  listed once.
- A tick with no such note prints `no reason`, as a tick with no `--reason`
  does.
- `--since DAYS` lists only the ticks written in the last DAYS days. It takes a
  whole number of 1 or more, as `stale --days` does, and is exit 2 without
  `--ticks`.
- It prints `No lead ticks.` when none is listed, and exits 1 when a card's
  comments cannot be read.

### migrate waiting

`dev board migrate waiting` moves the Ready cards that wait on an open blocker
into the Waiting column, once, when a board gets its Waiting stage.

- A candidate is a Ready card with a `blocked_by` link to a card that is not
  Done. Only Done frees a Waiting card, so a blocker in Release counts as open.
  A blocker dev cannot read counts as open.
- Pomb's stacking rule keeps a card in Ready. dev reads the board's
  `stacking_field` from the board detail it already loads for the columns. When
  the card's value in that field, trimmed, is a prefix of the blocker's id, the
  card is stacked on that blocker and the blocker does not count. A board whose
  detail has no `stacking_field` (the same as null) keeps no card in Ready. dev
  never calls Pomb's config endpoint.
- `--dry-run` lists every candidate with its id prefix, name and the blockers
  that move it, and changes nothing. It prints
  `No Ready card waits on an open blocker.` when none does.
- Without `--dry-run` it writes a receipt, then moves each candidate to the top
  of Waiting, last card first, so the cards keep their order. It prints the
  moved cards and the receipt's path (`receipt PATH`). A run that finds no
  candidate moves nothing and writes no receipt, so a second run is a no-op.
- The receipt is a private JSON file under the board state directory, named for
  the board and the time. It names the board, the Ready and Waiting columns and
  each card with its lane and its zero-based place among the Ready cards of
  that lane.
- `--rollback RECEIPT` moves each card of the receipt that still sits in
  Waiting back to Ready, first card first, each to its prior place. A card that
  left Waiting is left where it is and named. A receipt from another board
  exits 1 and moves nothing. `--dry-run` and `--rollback` together exit 2.
- A board with no column of the `waiting` stage refuses the live run and
  `--rollback`: it exits 1 with a sentence naming the missing stage and moves
  nothing. `--dry-run` still lists the candidates.
- A Pomb refusal in the middle of the moves exits 1 and names the cards moved
  so far and the receipt. Running it again moves the rest.
- The lead of the project that owns the board runs the live migration after
  reading the dry run, and keeps the receipt until they have reported the
  migration to the board's owner. Nothing else runs it against a live board.

### stale

`dev board stale` takes `--days N`, `--icebox-days N`, `--lead-hours N` and
`--flight-hours N`, each optional, and lists the cards that have sat too long.

The first list:

- It covers Backlog, Ready, In Progress, Review and Verify, for N days or more
  (7 by default), oldest first.
- Each line holds the id prefix, column, `<days>d`, size and name, aligned.
- Days are whole days from the card's `column_entered_at` (Pomb's task view,
  RFC 3339, read with `dev.cmd.box.parse_time`) to now, so 6 days is fresh and
  7 is stale.
- Icebox, Blocked and Done are never stale.
- It prints `No stale cards.` when the first list is empty.

The sections after it, each after a blank line and its heading, with the same
columns as the first list unless noted:

- `for the owner (needs:human):` lists every card carrying `needs:human` in
  Blocked or Icebox, at any age, and never among the stale ones. The name ends
  `(answered, waiting for your move)` when the newest comment is the owner's.
- `for a lead (needs:lead):` lists every card labelled `needs:lead` (and not
  `needs:human`) that has sat in Blocked for `--lead-hours` hours or more (1 by
  default), with its time as `<hours>h`. It leaves out an unclaimed run card,
  an epic with an open child or a card an open card blocks, as
  `next --column blocked` does.
- `for a planner (needs:planner):` lists a card labelled `needs:planner` in
  Blocked for as long, the same way.
- `asks nobody, add a needs label:` lists every Blocked card with none of
  `needs:human`, `needs:lead` and `needs:planner`, at any age, with the same
  columns as the first list.
- `moved by the owner, remove needs:human:` lists every `needs:human` card in
  any other column, Done included, with no answer note.
- `newest comment is the owner's:` lists every other card but Done and not
  listed above whose newest comment is the owner's, whatever its label and age.
  `stale` reads the comments only of a card that no earlier list shows.
- `unsized outside Icebox:` lists every card outside Icebox that is white or
  has no colour, at any age, one line each with id prefix, column and name, in
  board order. Sizing happens in planning, so a card that waits unsized is a
  planner's to size.
- `todo files, move their items onto cards:` lists `TODO.md` and `docs/TODO.md`
  one per line, each when it is a file under `backend.root` (read with
  `dev.fs.is_file`). It is absent when neither exists or the backend has no
  root, and dev reads no item in the file.
- `in flight, no claim and quiet for N hours:` lists every card in In
  Progress, Review or Verify with no live claim whose column time and latest
  comment are both `--flight-hours` hours old or more (24 by default), with
  its time as `<hours>h`. A card already listed above is left out. A flag that
  is not a whole number of 1 or more is a usage error.
- `icebox, untouched for N days:` comes last. It lists, oldest first, every
  Icebox card without `needs:human` whose column time and latest comment
  (`backend:comments`) are both `--icebox-days` days old or more (30 by
  default).
  - The days count from the later of the two times.
  - A card with no comment counts by its column time.
  - The section is absent when no card qualifies.

Cards it cannot date:

- A card in those columns or with that label that the tasks view did not date
  (missing from the pages, or no `column_entered_at`) gets one line
  `Could not date <id> <name>.` after a blank line.
- An Icebox card the tasks view did not date, or whose comments could not be
  read, gets a `Could not date` or `Could not read the comments of` line after
  the Icebox section.

Exit codes:

- It exits 0 unless the board cannot be read (1).
- A `--days` or `--icebox-days` that is not a whole number of 1 or more is
  exit 2.

### unanswered

`dev board unanswered [CARD] [--all-boards] [--json]` lists the cards that hold
a comment from outside the build loop that no later comment answers. It reads
every card's comments and writes nothing.

With `CARD`, found as `show` finds it, the command reads that card's comments
and no other card's, so it sends no list request beyond the lookup and no
`/export-data` request. A word that names no card is refused as `lint` refuses
it (exit 1), and `CARD` with `--all-boards` is a usage error (exit 2). With no
`CARD` it reads the paged card list (`{ summary = true }`) in place of the
export, then one comment request per card, so a board with hundreds of cards
still makes that many requests.

A comment is outside when either holds:

- its actor is a human account (`actor` is `human`), whatever its kind
- its kind is not one dev writes itself. Dev writes `agent` (a plain note),
  `decision`, `question`, `blocked`, `status` and `done`, so a kind such as
  `muse-review` is outside.

A comment with no kind from an agent account is dev's, and so is every
`dev-claim:`, `dev-review:` and `dev-check:` line.

An outside comment is answered when a later comment on the same card holds its
id, whole or as its first 8 characters (case ignored). The later comment can
be of any kind and by anyone. A comment that names its own id, or one that
comes before it, answers nothing. The command cannot tell a reply from a bare
mention, so a runner's reply cites the id it answers.

Every column counts, Done and Release included.

- `--all-boards` reads this board first, then every board the token sees
  (`backend:boards()`) in name order, each opened through `other_board`.
- It prints one line per card: board, id prefix (8 characters), column and the
  unanswered comment ids (8 characters each, oldest first, comma-separated),
  aligned. With no such card it prints `No unanswered comments.`
- `--json` prints one array instead, compact, with an object per card holding
  `board`, `card`, `column` and `comments`, all full ids. With no such card it
  prints `[]`.
- A card whose comments cannot be read, or another board that cannot be
  opened or read, is a `Could not ...` line on standard error and the rest
  still prints.
- It exits 0 unless the board itself cannot be read (1).

### lint

`dev board lint [CARD] [--strict] [--open] [--rule NAME]...` reads every card
(`backend:cards`) and prints one line per broken rule. The rules read each
card's description and fields, so the whole-board form reads the export once.

With `CARD`, the command finds the card as `show` does and lints only that
card. It reads the card, then each of its blockers by id, in place of the
export or the full list, so a card with no blocker costs a few requests. A
blocker that is on another board, or that no read finds, counts as unreadable,
as on the whole-board form.

- `--rule NAME` keeps only the findings whose rule name matches, and the exit
  follows the kept findings alone. The names are the values of
  `dev.board.lint.RULE`, which `dev.board.lint.names` lists sorted. A name not
  in that set is exit 2, and the message lists every name.

- `--open` skips the cards in the Done column, so findings on live cards are not
  buried under old ones. A named `CARD` is linted whatever its column. Without
  `--open` every Done card is still linted.
- Each line holds the id prefix, column, rule name in brackets and rule text,
  aligned, in board order.
- A finding on a `needs:human` card ends in `(owner)`, unless it is
  `lacks a size`, `needs:human outside ...`, `needs:human with no open
  question ...` or `agent question ...`, which `dev.board.lint.card`
  reports as agent findings (its third return value holds the indexes of the
  owner's).
- It exits 1 only when a finding without the mark is left.
- A clean board prints `No findings.` and exits 0.
- A flag other than `--strict`, `--open` or `--rule`, or a second card, is exit
  2.
  A `CARD` that matches no card or several is exit 1.
- `--strict` is also on when `board.lint.strict` is `true` in the config
  (`config.get`, project over user file). A non-boolean value is exit 1.
- A read that fails is exit 1 with the message.
- It writes nothing itself, but the dispatcher replays the queue first, as for
  every Pomb command.

The rules live in `dev.board.lint`, which calls `dev.board.unplanned` for the
size, the v4 sections and the outcomes. It adds these:

- Outside Icebox and Done: `over 400 words (N)`.
- In Ready, In Progress, In Review, Verify and Release, for a card with no
  children: `no checks row`.
- In Ready, In Progress, In Review, Verify and Release, for a card with a
  checks row, no children and no epic kind, when `board.lint.required` lists
  rows:
  `checks lack the required row: ROW`, once per listed row that
  `dev.board.missing_rows` finds no checks row satisfying.
- In the same columns, for the same cards, when `board.lint.bare_rows` lists
  rows: `checks lack the bare row: ROW`, once per listed row that
  `dev.board.missing_bare_rows` finds no checks row equal to.
- In Ready and In Progress, for a card with a checks row that is not an epic:
  `outcome names no deciding check: NAME`, once per outcome that ends with
  neither `(check: ROW)` naming part of a checks row nor `(reviewer
  judgement)`, as `dev.board.unnamed_checks` lists them.
- In Ready and In Progress, for a card with no children and no epic kind and
  with readable outcomes: `N outcomes end in (reviewer judgement): NAME, ...`,
  when two or more outcomes end that way, as `dev.board.judgement_outcomes`
  lists them. This is the card that `take`, `start`, a move to Ready and an add
  into Ready refuse. A card labelled `no-change`, `trunk-blocker` or `run` is
  exempt.
- In Ready: `red card in Ready`.
- In Ready, for a card whose `<prefix>.action` field holds `decision`,
  `local-action` or `verification`: `action VALUE only a human can take`. It is
  an agent finding, and it writes nothing itself. A card with no action or
  another value gets none.
- Anywhere: `needs:human outside Blocked and Icebox`.
- On a `needs:human` card that is unsized or outside Blocked, with an open
  question from an agent (a comment whose `actor` is `agent` and whose question
  has no answer): `agent question on an unsized card` and `agent question
  outside Blocked`. Both are agent findings.
- On every `needs:human` card, when `board.open_question` finds no open
  question in `backend:comments` (none asked, or the newest is answered):
  `needs:human with no open question, ask with dev board ask`. It is an agent
  finding, since an agent fixes it with `dev board ask`. An owner's idea that
  carries a question with no answer counts as open.
- In Blocked: `blocked with no question or blocked note and no blocker`. It
  reads `backend:comments` for a `question` or `blocked` kind and then
  `backend:links` for `blocked_by`.
- In Blocked, when that rule is silent: `blocked with no needs label and no
  open blocker`, unless the card carries a `needs:` label or a `blocked_by`
  link to an open card.
- In every column but Done: `open owner question without needs:human`, for a
  card without that label whose newest open question has no addressee.
- In Ready, when the board has a Waiting column: `blocked by an open card,
  belongs in Waiting`, for a `blocked_by` link to an open card in Icebox,
  Backlog, Ready, Waiting or Blocked. A blocker in In Progress, Review, Verify
  or Release is in flight, and `take` and `next` treat a Release blocker as
  free, so its card stays in Ready. A warning.
- In Waiting: `every blocker is Done, ready to move out` when every
  `blocked_by` link points at a Done card, and `in Waiting with no blocked_by
  link` when there is none. Both are warnings, and a card with an open blocker
  gets neither. Only Done frees a Waiting card, so a blocker in Release does
  not make it promotable.
- In Blocked, Ready and Waiting, the `blocked_by` states come from
  `backend:links` and the card list, and a link to another board makes the
  blocker unreadable, which silences these rules.
- In In Progress: `in progress with no claimant`, unless the card carries the
  run label.
- In Done: `N of M outcomes unticked` unless discarded, and `N of M children
  open` when the card has an open child.
- In Done, unless discarded: `built and reviewed by the same name: NAMES`. It
  reads `backend:comments` once, takes the names `board.claimants` finds in the
  claim records, and lists each one that `dev.board.review.parse` also finds as
  `by` in a review record, sorted.
- In Done, unless discarded: `built and verified by the same name: NAMES`. It
  lists, sorted, each name `board.claimants` finds that `board.tickers` also
  finds in a dev-tick record.

How it reads outcomes:

- A Done card passes `sections = false` and no outcome check unless strict.
- A `discarded` card passes no outcome check, which is what `discard`'s guard
  does.
- Every card asked for outcomes reads `backend:family` for its child count,
  which sets the 1 to 3 an epic needs, or none once every child is Done.
- A card with `outcomes_unreadable` gets `outcomes unreadable` and no outcome
  rule.

### notes

`dev board notes CARD` lists the card's comments (`GET
/api/tasks/{id}/comments`), oldest first. CARD may be `BOARD:PREFIX` for a card
on another board of the same Pomb server.

- Each line holds, aligned, the comment id prefix (8 characters), the token's
  name (else the actor kind), the comment's kind (`-` for none), its role label
  (`-` for none, and Pomb's default `api-token` counts as none), the time to
  the minute in UTC and the first line of the body.
- The later lines of a multi-line body, and the menu of an open question,
  follow indented under the body column, as `show` prints them.
- It prints `no comments` when there are none.

`dev board notes CARD --json` prints the comments as one compact JSON array
instead, as `unanswered --json` prints its cards, with the stored text of each
comment and none of the layout above.

- The array keeps the order the board returned the comments in, which is the
  order `notes` prints. dev never sorts it by time, so two notes with the same
  stamp keep the board's order, and the newest `dev-check:` record is the last
  one in it.
- Each entry holds the same seven keys, and a missing value is `null`.
  - `id`: the full comment id.
  - `who`: the token's name, else the actor kind, else `unknown`. A note the
    owner wrote in Pomb has no token name and reads `human`.
  - `actor`: the actor kind, `human` for a person and `agent` for a token.
  - `kind`: the kind tag.
  - `role`: the role label, with Pomb's default `api-token` counted as none.
  - `at`: the stamp as the board holds it, an RFC 3339 UTC string and not cut
    to the minute.
  - `body`: the text as the board stores it. It adds no row command to a
    `dev-check:` record and keeps its `ran=`, `tree=` and `reused=` fields,
    CRLF line ends, trailing blank lines and the `dev-agent:` trailer line of a
    free note.
- A card with no comments prints `[]` and exits 0. A comments read that fails
  exits 1 and prints no JSON.

### history

`dev board history CARD` lists the card's history events, newest first, from
`GET /api/tasks/{id}/history`, which it pages by `next_cursor` until the cursor
is null or a page is empty.

- A `comment_added` row is left out.
- Each line holds, aligned, the time to the minute in UTC, the event's kind,
  the change as `FROM -> TO` (`-` for none), the actor (`admin` for a person,
  `api-token` for a token) and the token's name (`-` for a browser session or
  the server).
- It prints `no history` when there are no events.
- A local board keeps no history, so the command exits 1 there.

### flow

`dev board flow` measures how long cards wait between Verify and Done. It reads
the board's `export-data` once and takes, for each Done card, the time of its
last move into Verify and its last move into Done from the `moved` events of
its `history`. It is a whole-board report, and the one reader of the history,
so it keeps `Backend:dwell` and the export.

- It prints `landed N`, then `median M min` and `p90 P min`, in whole minutes
  by the nearest-rank rule. With no landed card it prints only `landed 0`.
- A Done card with no move into Verify is not counted.
- A local board keeps no history, so the command exits 1 there.

### roadmap

`dev board roadmap` prints the epics the owner ranks on the roadmap board, so a
stalled epic shows without asking each lead. It takes no flag and no argument,
and an extra word is a usage error with exit 2. It writes nothing.

- It reads the roadmap board that `board.roadmap.board` names, and lists the
  epics in its Backlog stage, top first. With the setting unset the command
  exits 1 and names `board.roadmap.board`. A roadmap board that cannot be
  opened or read exits 1 the same way, naming the reason.
- One block per epic: its rank, id prefix, name and `done of total done`, then
  a line with how many open children are in flight (the progress, review or
  verify stage of the child's own board), landed (the release stage), ready,
  held (the waiting or blocked stage) and not planned (the backlog or icebox
  stage, or no column). A done child is in no count.
- An epic with held children gets a held by line after its counts, to show
  what holds it up. For each held child it follows the first open
  `blocked_by` link of each card, across boards, at most 4 links deep, to the
  card that has no open blocker of its own. A done blocker holds nothing, and a
  blocker in the release stage is a head that holds its dependants until it
  ships. The line names up to 3 heads as
  `BOARD ID COLUMN holds N`, the one that holds up the most children first, and
  it is left out when no held child has an open blocker. One report reads each
  card and each list of links once.
- Each board a child sits on opens once for the whole report. A child whose
  board cannot be opened counts as `unread N`, a figure the line adds only when
  it is above 0, and the report goes on with the other epics.
- An epic whose children cannot be read exits 1 with the reason.
- The last line is `Icebox epics: N`, the open epics in the Icebox stage of the
  roadmap board.

### show

`dev board show CARD [--board B]` prints a whole card, so an agent reads it
without the API or the token. CARD may be `BOARD:PREFIX` in place of `--board`.

The layout, top to bottom:

- The card as `ls` does (id prefix, column, lane on a board with several lanes,
  size, labels, name).
- On a Pomb board, `link: <url>/t/<card id>` under that line, the link that
  opens the card. A local board has no host and prints none.
- On a child, `parent: <id prefix> <name>` under the `ls` line. On an epic,
  `kind: epic, N open` above it and `children: N of M done`. One line follows
  for each child the board lists (Pomb's `children` list, or a local board's
  linked cards):
  `- [<board>] <id prefix> <name> (<column>)`. A child on another board carries
  that board's name in brackets, and one on the epic's own board has none.
- A blank line and the description (`no description` when empty), from the
  `/export-data` read, which `ls` no longer makes.
- `done when:` and one `- [x] <outcome>` or `- [ ] <outcome>` line per outcome
  (Pomb's `subtasks` in the `/export-data` task row), then a blank line, when
  the card has any.
- `checks:` and one `- <command>` line per checks row, then a blank line, when
  the card has any.
- The same for `allow:`, `tests:` and `files:` with one `- <word or name>` line
  each (the `runner.allow`, `runner.tests` and `runner.files` fields).
- `seats:` and one `- <name> <holder> <state> <commit>` line per seat, then a
  blank line, when the backend keeps seats and the card holds any. The four
  fields are separated by one space each, and a field with a space in it
  has each run of spaces written as `_`. `<holder>` is the credential that
  holds the seat, `<state>` is the seat's verdict (`approved` or
  `changes_needed`) and `<commit>` is the commit that verdict names. A missing
  value is written `-`, so a seat nobody has answered reads
  `- style - - -`. A repo script reads the lines with the pattern
  `^%- (%S+) (%S+) (%S+) (%S+)$`. A local board prints the seats of a card it
  claimed, and none for a card nobody claimed.
- A blank line and the comments as `notes` lists them, from
  `GET /api/tasks/{id}/comments`, with every line of each body in full and the
  later lines indented under the first.
  Under an open question it lists each choice as `N. LABEL (COLUMN)` and ends
  the recommended one with `[recommended]`. An answered question lists none, and
  a local board holds no questions to list.

On a colour terminal, `show` draws the card for the eye. It renders the
description as markdown at the screen width, capped at 100 columns, so a
heading is bold and no `##` shows. The `link:`, `parent:`, `children:`, `kind:`
and `due:` lines are dim, and a ticked outcome line is green while an open one
stays plain. Piped output, `NO_COLOR` and `TERM=dumb` print the plain text
described above, byte for byte, which is what a script reads. `take`, `move`
and every other command that prints the card as `show` does keep the plain text
always.

Its facts:

- A card with outcomes prints a v1 `## Done when` checklist in its description
  only through the `done when:` lines, never twice. A card with none prints no
  `done when:` block and keeps its description as it is.
- Links are listed by `links`.
- The parent and children lines come from `GET /api/tasks/{id}` (`parent`,
  `children_done`, `children_total`) on Pomb and from the `parent` links of the
  cards on a local board (done meaning in a done column).
- `--board B` prints the card on the Pomb board named `B` from any repo, looked
  up as `add --board` looks it up. A local board refuses it (exit 1).

### edit

`dev board edit CARD [--board B] [--file PATH]` replaces the card's
description and prints `edited <id prefix>`.
edit takes BOARD:PREFIX in place of --board.

- The text comes from `--file PATH`, else from standard input (a terminal with
  no `--file` is exit 2), with trailing whitespace removed.
- It sends `PATCH /api/tasks/{id}` with `description`, the same field `add`
  sends, with the claim's fence when this machine holds one.
- A local board sets the card's `description` under the same fence rule.
- Empty text, an unreadable file, a missing card argument or an extra word is
  exit 2. An unknown card is exit 1.
- A card labelled `needs:human` is refused (exit 1).
- A text with a line that is exactly `done when:`, `checks:`, `allow:`,
  `tests:` or `files:`, the blocks `show` prints from the card's fields, is
  refused (exit 1). The outcomes and checks have their own commands,
  `dev board outcome` and `dev board checks`.
- `--board B` replaces the description of the card on the Pomb board named `B`
  from any repo, looked up as `add --board` looks it up. A local board
  refuses it (exit 1), and a missing name is exit 2.
- Titles and comments are not editable here.

While Pomb is unreachable:

- `edit` is queued like `size` and `label`, timeouts and 502, 503 and 504
  included, as sending a whole new description twice changes nothing more.
- The input is read before the board is asked, so a queued `edit` holds the
  card and the new text as typed (`dev.cmd.board` `description_args`) and
  replays without the file or the pipe.

### rename

`dev board rename CARD TEXT` sets the card's title to TEXT and prints
`renamed <id prefix>`.

- It sends `PATCH /api/tasks/{id}` with `name`, with the claim's fence when
  this machine holds one. A local board sets the card's `name`.
- The title is one argument, so quote a title of several words. A second word
  after it is a usage error (exit 2, `Unexpected argument WORD.`) and nothing
  is sent. It must not be blank, must be at most 100 characters with no quote,
  backslash or control character, and may not hold a word starting with `-`
  (each exit 2).
- A card word that matches no card, or more than one, is exit 2 with the
  reason. A board that cannot be read is exit 1.
- A card labelled `needs:human` is refused like `edit`.
- A title change is queued while Pomb is unreachable, like `edit`.

### checks

`dev board checks CARD CMD...` replaces the card's checks rows with one row per
command and prints `set checks <id prefix>, N rows`, or `1 row` for one.

- It sends `PATCH /api/tasks/{id}` with
  `{"fields":{"runner.checks":[{"run":CMD},...]}}`, with the claim's fence
  when this machine holds one. Pomb merges by key, so the sent rows replace the
  field's whole value.
- A local board sets the card's `checks` under the same fence rule.
- A name in the card's claim history is refused with exit 1 and nothing
  written.
- A row that `dev board check` would refuse is exit 2 with the row named, as in
  `add --checks`.
- No command, a blank command, a missing card or an unknown option word is exit
  2, so nobody clears the rows by accident and no subcommand clears them.
- An unknown card is exit 1.
- A Pomb board with no checks field is refused before any write (exit 1) with
  ``The board has no checks field. Run `dev board init` to add it.``, as a move
  into Ready gives.
- Sending the same rows twice changes nothing more, so `checks` is queued while
  Pomb is unreachable like `edit`, timeouts and 502, 503 and 504 included.
- The `on` runner names are not set.

### check

`dev board check CARD [CARD...] [--expect-fail] [--hold] [--timeout TIME]
[--run ID [--row N]] [--rows N[,N...]]`
runs every checks row of the card and records the result as one comment
on the card. A rerun at the same commit skips every row an earlier run
recorded as passed, whatever its place, and a partial record holds every row up
to the last one that passed (see the partial record below).

`--rows N[,N...]` runs only the named rows, numbered from 1 as `dev board show`
lists them, while a runner iterates on review fixes. A named row that already
passed at the commit is skipped, and the rows that run still group as they do in
a full check. The record is a `mode=partial` one that holds every row, with each
row that neither passed earlier nor ran written as `not-run`, so land refuses it
and a later full check at the commit keeps the rows that passed. The flag
refuses with exit 2, before any row runs, a number past the row count, a repeat
or a word that is not a number. It also refuses `--run`, `--row`,
`--expect-fail` and several cards.

When one change carries several cards, name them all, as `dev board land` does.
The first card names the workspace. Each other card must be claimed by the
caller and must have no workspace of its own, and the call refuses before any
row runs when one is not or does. `check` runs the union of the cards' rows
once each at the working-copy commit, then writes every card a `dev-check:`
record of its own rows with its own `sum`, so `dev board land` reads each card's
record as it does for a single card. A row two cards share runs once and
counts in both records. The form takes no `--expect-fail`, `--run` or `--hold`.
A bare `dev board check B` from another card's workspace still refuses, and the
refusal names this form.

A row can reuse a passed result at the same tree, and the ci `lint` and `test`
jobs set `reuse = true` to allow it, though a `dev --remote test -- FILTER` row
never reuses. A `dev --remote lint` or `dev --remote test` row at a tree that an
earlier run already passed ends `passed` at once, with the log line
`reused from run ID` and `ci ps RUN --json` naming that run as the job's
`reused_from`. `check` records the row's own run id as passed and reads the
test log of the `reused_from` run for the named test rows that fold into it.

`check` also holds each passed row to the tree of the commit it checks. It reads
the run's `tree` from `ci ps RUN --json` and compares it with the git tree of
the checked commit. A row whose run tested another tree, as when the run belongs
to an earlier patchset, fails with `The ci run RUN tested tree A, but the
checked commit holds tree B.` A job that took its result from another run is
held to the same comparison on that run's tree, and a mismatch fails the row
with `took its result from run ID, which tested tree A`. A run whose document
names no tree has nothing to compare, so its row is recorded as it ended and the
output says `ci run RUN names no tree, so it was recorded with no tree
comparison.` Under `--expect-fail` a mismatch is only printed, never turned into
a failure.

A run that stages its own tree, as a row does that copies the project and edits
the copy before it runs ci, declares the tree it was staged from as
`source_tree` in its document. For a row the `source_tree_rows` setting lists,
`check` compares that tree in place of `tree`, for the run and for a reused run
alike, and a mismatch reads `tested source tree A`. A run that declares a
`source_tree` under a row the setting does not list fails the row with `The ci
run RUN declares source tree A, but row ROW is not listed in
board.check.source_tree_rows.`, and for a reused run with `took its result from
run ID, which declares source tree A, but row ROW is not listed in
board.check.source_tree_rows.` Under `--expect-fail` the sentence is only
printed. A run with no `source_tree`, or a null one, is compared by its `tree`
as above. Every row runs with `DEV_CHECK_TREE` set to the full git tree
id of the commit the check records, which a staging row passes to `ci run
--tree ID`.

With `attach_patch` set to `true` under `[board.check]`, `check` first attaches
the commit it records to each card it carries, as `COMMIT.patch` with COMMIT the
full commit id. The file is the output of `git format-patch -1 --stdout
--base=PARENT COMMIT`, so a reader sees the change before it lands, and its
`base-commit` line names the parent. A card that already holds the name is
skipped, as `dev board attach` skips it, so a second check at the same commit
sends no second file and a check at a new commit adds its own file beside the
first. An attach that the board refuses or that fails, a local board and a patch
git cannot write each print one line that says the patch was not attached and
why, and the rows run as before. A check under `--expect-fail` or `--run`
attaches nothing.

Before its rows start, `check` posts a plain status note, `Check started at
commit C on N rows, by NAME.`, so a card whose rows still wait in ci shows a
check in progress. A reader takes a start note newer than the last
`dev-check:` record as a running check. The note never starts with
`dev-check:`. A `--run` check starts no rows and posts none. When the
note cannot be written, `check` says so and runs on.

The landing turn:

- A check never holds the landing turn. When `DEV_AGENT` is set and the caller
  holds a turn for the card, `check` gives it back before any row runs and
  prints `A check never holds the landing turn. It was given back, and dev board
  land takes it again.`
- When the hold is lost or the board cannot be read, `check` prints the reason
  and runs on.
- A check with no hold, or with no `DEV_AGENT`, runs as before.
- A queued row can outlast a hold's 3600 second ceiling, so the hold does not
  survive it.

The workspace rule:

- In a jj project `check`, `turn` (not `--release`) and `land` first refuse,
  and do nothing else, unless the working copy's workspace is named for the
  card's id prefix, the name `dev vcs ws new CARD` gives, or ends in a dash
  and that prefix, as `r-CARD`. A linked git worktree is held to the same
  names on its branch.
- The refusal names the workspace it found.
- `check --expect-fail` runs in any workspace, and a failing baseline never
  counts for land. A baseline from a trunk workspace made with
  `dev vcs ws new` needs no rename.
- A git project is not checked, and no other flag or environment variable turns
  the rule off.

How a row runs:

- A row runs as a plain command, split on whitespace and started without a
  shell. A single-quoted part is taken as written and joins the text beside it
  into one word, as a POSIX shell reads it: `a'b c'd` is the one word `ab cd`,
  and `''` is an empty word. Single quotes are the only quoting.
- A row is refused before anything runs (exit 1) when, outside single quotes,
  it holds any of `| & ; < > ( ) $`, a backtick, a backslash, a double quote,
  `*`, `?` or `!`. It is also refused when it holds a line break anywhere, ends
  inside a single quote, starts with a dotted run such as `dev.--remote.lint`,
  or passes a word to `dev --remote test` or `dev --remote lint` before the
  double dash. Inside single quotes nothing is refused but a line break, and
  the refusal says a single-quoted word passes the character as written. It
  prints the row as written.
- An rg row has one exception. Its pattern word and the value of `-e`,
  `--regexp`, `-g`, `--glob` or `--iglob` may hold `*`, `?`, `$`, `( )`, `|`
  and a backslash outside quotes, which rg reads as regex or glob syntax. Each
  reaches rg as one word, with no shell. A lone unquoted `|` word is still
  refused, as are `& ; < >`, a backtick, `!`, a double quote and a line break
  in any word, and any shell character in a path word or a non-rg row.
  Wrap a word in single quotes to pass any of them.
- A row is a list of words, and any program that runs a stored row must start
  those words as dev splits them (`dev help boards`), never through a shell. A
  shell rewrites what dev passes on: the row `rg -n foo\.bar FILE` reaches rg
  as the pattern `foo\.bar` under dev, and `sh -c` strips the backslash, so rg
  searches for `foo.bar`, which matches more lines. Lint and check pass the
  row either way. A leading `! ` is no shell negation:
  dev drops it and passes the row only on exit 1, where a shell `!` passes on
  any non-zero exit. `&&`, `cd`, pipes and redirects are not row syntax, so a
  row that needs one names a dev command or a script file instead.
- `dev board checks` and `add --checks` also refuse a row whose command is not
  on PATH, and an rg row whose words after its pattern are not paths that exist
  in the workspace. A pattern with a space leaves a word that rg reads as a
  path, so wrap a pattern that holds a space in single quotes.
- A row has no shell to expand a glob, so filter files with rg's own flags:
  `rg -t TYPE` for a file type and `rg -g GLOB` for a glob. The refusal for
  `*` or `?`, and the one for a path holding `{` or `[`, name both.
- `dev board check` reports a row whose rg exits 2 as a row error with rg's
  stderr, apart from a plain fail. The row never searched, so its result
  proves nothing.
- One `!` is allowed, as the first word. A row `! rg -n PATTERN FILE` runs the
  rest as the command and passes only when it exits 1 (a search that found
  nothing). Exit 0 fails the row as a match found, and any other exit fails it
  as an error, so rg's exit 2 never passes.
- Under a set `DEV_AGENT`, dev refuses a local run of a command that has a ci
  job, so a row reads `dev --remote lint` (not `dev lint`).
- Each row may run for `--timeout` seconds (7200 by default, at most 86400).
  The flag takes whole seconds or a duration such as `90s`, `20m`, `2h` or
  `1h30m`, and anything else is exit 2. A row that is not a ci run counts
  from its start to its end. For a ci run the limit measures how long its
  jobs run, from the job's own start in `ci ps RUN --json`, and the time the
  run waits in the ci queue does not count. When the limit passes while the
  jobs have run for less, dev keeps waiting with `ci ps RUN --watch`. A run
  that gains no job run time over 86400 seconds of waiting records `timeout`
  with a reason that names the run and the jobs that never started, or says
  that no job progressed when every job has started.
- A row that outlasts it is killed and recorded as `timeout`, as is a row that
  exits 124 or is killed from outside.
- When a timed-out row printed a ci run id, dev reads the run's state with
  `ci ps RUN --json`. The record puts one reason line under the row, for
  example `The ci run was running at the limit and may still finish.`, or says
  the state could not be read. The run keeps going, so read it before a rerun.
- A row that exits 0 after it printed a ci run id passes only when
  `ci ps RUN --json` reads the run as `passed`. A run in any other state, or one
  ci cannot be asked for, records `error` with a note naming the run and the
  state. A ci run can exit 0 while it still waits for capacity. A negated row
  is not read this way.
- A card with no rows is exit 1.

Rows judged by job and rows judged as commands:

- A `dev --remote` row that names a command is judged by the ci job of that
  name, and joins the shared run below, unless the project's command sets
  `runs_local` (or has a `fetch` or `patch`) and the default pipeline has no
  job of that name. Such a command starts a ci run with jobs of other names.
- A `dev --remote` row of such a command is a plain row. It keeps its text,
  runs as the row says, and is judged by its exit code and by the state of the
  run it printed, as any other plain row above. It never joins a shared run, is
  never started ahead with `--detach`, and `--run ID` reads the whole state of
  the run for it and not a job of the command's name.
- Any other `dev --remote` row stays a job row, including a `runs_local`
  command that shares its name with a job of the pipeline.

Rows that share one ci run:

- A card with two or more plain rows such as `dev --remote lint` and
  `dev --remote test`, each of a different job, runs them as one ci run, so
  the card waits in the ci queue once. A row with words after the double dash
  runs as its own ci run. ci hands a run's words to every job as `CI_ARGS`, so
  a bare `dev` line in a job such as lint would take them.
- `ci run` without `--job` starts every job.
  When the rows are exactly the jobs of the default pipeline, the run names
  no job. When the pipeline holds more jobs than the rows, dev adds one
  `--job NAME` per row, so the run starts only the rows' jobs and a job
  outside them neither runs nor fails a row. A card whose rows name a job the
  pipeline lacks, repeat a job, give any row words, negate a row or add a
  flag to one runs each row on its own, as does any `--expect-fail` run.
- Every row of the shared run records its own result and the one run id. dev
  reads each job's result with `ci ps RUN --json`, so a failed job shows as
  that row failing, with the last 12 lines of `ci logs RUN --job NAME` under it.
  The record keeps one line per row, so `land` reads it unchanged. An exit 0
  proves nothing: ci has exited 0 for a run that still waited for capacity. A
  row passes only when `ci ps RUN --json` reads its job as passed. A job that
  has not ended, a job ci does not list, or a state ci cannot be asked for
  records the row as `error` with a note naming the run and what it read.
- The run starts when dev reaches the first of the rows, and each row keeps
  its place in the card's order. A row that is not a ci row runs on its own as
  before.
- A `dev --remote test -- NAME` row starts no run of its own when the card
  also has a plain `dev --remote test` row. It takes that row's run id and
  reads its result from the run's test log. A result line is a `PASS`, `SKIP`,
  `FAIL`, `TIMEOUT` or `SIG` line, a TAP `ok` or `not ok` line, or a libtest
  `test NAME ... ok`, `... ignored` or `... FAILED` line. A libtest line passes
  or fails the test name it holds, and a `test result:` summary line is not a
  result line. A word names a result line when it equals one of the line's
  words, sits under it as a directory, or holds whole `::` segments of it. It
  also names a line word that is a file path or file name when it equals the
  file's stem, the last path segment without its extension: `card_delete`
  names `tests/js/card_delete.js` and `card_delete.js`, and `card` names
  neither. Two suites in different folders that share a stem are both named,
  and the row passes only when every line it names passed. For
  a libtest or nextest line it also names the line when the test name holds the
  word as a plain substring, as nextest selects: `targets_should` names three
  `targets_should_...` tests, and `lintset::` names every `lintset::tests::`
  line. A word that ends in an underscore, such as `pomb_board_json_should_`,
  names every test whose name holds it, passes when at least one line names it
  and none failed, and errors when none does. A word that matches several tests
  can hide one that never ran, so read the reason line's list of names. The
  test name of a nextest line is its last word. A row that passes
  through the substring rule records one reason line, with the word, the
  number of distinct tests and their names, as `targets_should matched 3
  tests: NAME, NAME, NAME`. The reason is cut at 120 bytes, so the count
  leads, and the ci run holds the full log. A word that no test name holds
  stays an `error`. A row whose words no result line of that log names, as a
  bats log that names test cases and never files, runs on its own and records
  that run's result. An empty log reads the same way. A failed job that
  another row of the run names, such as lint, leaves the row to its test log.
  A failed job that no row of the run names fails the row, with a reason that
  names the job.
- `--timeout` bounds the one run. A run that outlasts it records each of its
  rows as `timeout` with the state reason.
- A refused run counts as a refusal of its first row.
- When the wait ends while the run still goes, the output names the run and
  the command that records it: `dev board check CARD --run ID`.
- `dev board check CARD --run ID` starts no run. It waits on the named run with
  `ci ps ID --watch`, bounded by `--timeout`, and records each row from the
  run's jobs as above. A run that has ended is read at once.
- `--run` needs a card whose rows share one ci run, or a card with one plain
  `dev --remote lint` row, which runs one ci job. The flag takes a hex run id.
  With a run, `--run` takes `--expect-fail too`: the run's rows are recorded
  as `mode=expect-fail`, and every row counts, with no trunk-proof baseline.
  The flag refuses, with nothing recorded, a run whose commit differs from
  the working copy's commit and whose tree differs too. A run of another
  commit with the same tree, as after a reword or an empty commit, is taken.
  The check reads the run's commit from ci and compares the trees locally, so
  a run of a commit the checkout does not hold is refused.
- `--run ID --row N` takes a card of any row count, for a row that timed out
  while its ci run went on, or whose check died before it recorded. It reads
  the newest record at the checked commit and refuses, with nothing recorded,
  when that record holds other checks rows than the card has now, or when its
  row N ended as anything but `timeout` or `not-run`. Row N must be a plain
  `dev --remote` row of one job. The check waits on the run as `--run` does,
  puts that job's result in row N, and records the other rows as the earlier
  record held them. A commit with no record, or a partial one, gets a partial
  record: a row no run covers is written as `not-run`, and the record ends at
  the last row it holds. Land never counts a partial record, and a later check
  at the commit keeps the rows that passed. Filling the last empty row makes
  the record a full one. `--row` does not take `--expect-fail`. When a wait
  ends on a row of a card whose rows do not share one run, the output names
  the command with `--row N`.

The result belongs to one commit:

- In a jj project the working copy is itself a commit, so a changed file is
  normal. The commit is `@` after jj snapshots the files, recorded with its
  change id.
- In a git project the tree must match `HEAD`, and a dirty one is refused
  (exit 1) with the count of changed paths.
- A conflicted jj working copy is refused too.
- A `check` refuses an empty working-copy commit in a jj project, with exit 1,
  and names `jj edit` with the parent change (`land` refuses that commit).
  `--expect-fail` is not refused (a card is filed with a baseline run from a
  fresh workspace). A check on a card labelled `no-change` is not refused
  either, and the record names the empty commit.
- dev names the commit before the first row and again after the last. A result
  whose two commits differ was run on a tree that moved, so it is not recorded
  (exit 1).

The comment has the kind `status` and begins with a reserved first line, then
one line per row: its place, its result, the ci run id it printed and its
command.

- The run id is the one from the `run <id>` line of `ci run --follow`, so
  `ci logs <id>` reads the row's log. It is `-` when the row printed none.
- A check row prints exactly one ci run line. The same line printed twice is
  one run. A row whose output names two or more different run ids ends as an
  `error` with `-` for its run id, and its note names every id it saw. Its
  pass or fail is read from none of the runs.
- dev prints `row N run <id>` to standard error the moment the row's `run <id>`
  line is complete, before the row finishes, so a runner told to stop its own
  runs finds the ids in its log. It prints one line for each different run id
  the row prints, so a row that prints two ids shows both before it ends as an
  `error`. A shared run prints one `rows N, M run <id>` line for all its rows.
  `land`'s recheck and `ship` print none.
- A row for a file the `mac_only` setting lists is recorded as `not-run` with
  `-` for its run id and starts no run. It does not make the check fail, and
  `land` accepts it as it does a `pass`.
- A row that failed with no run id adds a second line under it, indented by
  two spaces, with the last line the row printed. A row that printed a run id,
  a negated row and a row that timed out add none.
- A run the ci hub refused is not a failed row. dev spots the refusal by its
  exit code alone, never by the hub's wording. Exit 12 is the `draining`
  code, which ci ends a work-starting request with while the hub or a target
  refuses new work. When a row that printed no run id exits 12, a negated row
  included, dev stops at that row, records no comment, prints
  `The ci hub refused row N (ROW). Nothing was recorded on card CARD. The hub
  said: ` and the refusal line, and exits 1. The refusal line is the last
  line the row printed that holds text, else a fixed sentence when it printed
  nothing. A negated row the hub refused is a fail wherever a row runs. Rows
  that already ran are not recorded either, and dev does not wait or retry.
- A row that printed a run id and exits 12 is a failed row, and so is a row
  that prints refusal wording and exits with any other code.

```
dev-check: commit=<full commit id> change=<change id, - in git> mode=run rows=2 sum=<hash>
1 pass 8cb600
2 fail -
  error: Failed to run the pipeline
```

The stored record holds no command text, only each row's index, result and ci
run id, which keeps it under Pomb's 5000-byte comment cap up to about 300
rows. `show` and `notes` add each row's command after the run id when the
record's `rows` count and `sum` match the card's checks rows. Otherwise they
print the record as stored. `notes --json` always prints it as stored.
A plain `dev --remote test` row that `check` narrowed to the suites the change
touches has a fourth field, as in
`1 pass 8cb600 ran=a_test.lua,b_test.lua`.
`ran=` lists the words narrowing added, appears only on a narrowed row, and
`show` prints that row's command as `dev --remote test -- WORD WORD`. In a
project that holds a native suite the list starts with `Cargo.toml`, as in
`ran=Cargo.toml,a_test.lua`. That word is no filter and no suite: it runs the
Rust tests of the crate in full.
A `ran=` list that would push the record past its comment budget ends early and
is followed by `more=N`, the number of suites it left out. A row with `more=`
reads back as a whole run.
A row whose run reported a tree carries `tree=ID` after `ran=`, the git tree the
run tested, and a row whose job took its result from another run carries
`reused=RUN` after it, as in `1 pass 8cb600 tree=ID reused=5ea111`. Both fields
are optional. A record without them reads as before, and land counts a record
that has them the same as one that does not. When `show` or `notes` adds each
row's command, it leaves the fields out.
`sum` is a hash of the card's checks rows in order, and land refuses a record
whose `sum` differs from the card's rows with ``The checks rows changed since
the newest check run at commit <12 characters>. Run `dev board check` again.``
A reason line is cut to 120 bytes and dropped once the comment nears 4800 bytes.
A record from before this form has no `rows` or `sum`, reads as unreadable and
is refused the same way.

A check with more than one row also posts a `dev-check:` record with
`mode=partial` after each row that passes and brings the passed rows past
those the newest record holds, to keep the rows done so far when a check is cut
off. The record has the same form as a run record and holds every row up to the
last one that passed, with a `not-run` row for each earlier row that has not
passed. Its `sum` is the hash of those rows' commands. The last row posts none
(the run record follows it).
A rerun at the same commit finds the newest `mode=partial` or `mode=run` record
there whose commands are the leading rows of the card's, skips every row
it holds as passed, even one after a row that failed, and says so for each. The
new run record holds every row, the skipped ones with the ci run id they passed
under. Rows that share one ci run are skipped only when all of them passed. A
named test row beside a skipped plain test row runs on its own (the
earlier run's log may not hold its files). A rerun at another commit, with
`--expect-fail` or with `--run` runs every row. Land and carry ignore a
`mode=partial` record.

Rows that are plain remote rows, not negated and not in the one shared ci
run, all start first with the `--detach` flag to queue their runs in ci
together. The other rows then run one at a time in card order, and
the started rows are waited on in card order with `ci ps RUN --watch`, each
within the `--timeout` limit. A failed row fails the check and the rest still
report and record. A start that the hub refuses stops the starting, and the
check records nothing, as a refused serial row does. An `--expect-fail` run
starts nothing at once.

The result and the exit code:

- A row ends as `pass`, `fail` (any non-zero exit) or `timeout`. Under
  `--expect-fail` a row that never started ends as `error` instead: one that
  exits 126 or 127 with no run id, or a `ci` or `dev --remote` row that exits
  non-zero without printing a `run <id>` line.
- The command prints the same lines (the last 12 lines of a row that did not
  pass follow it, indented) and `recorded on <id prefix> at commit <12
  characters>: N of M rows passed`.
- It exits 0 when every row passed and 1 otherwise.
- `--expect-fail` is for filing a card. It records `mode=expect-fail`, exits 0
  when at least one row failed and no row passed but the plain
  `dev --remote lint` and `dev --remote test` rows. Any other passing row
  proves nothing (exit 1, still recorded), and so does a run where no row
  failed. A row that ends as `error` fails the run
  the same way (its failure shows nothing about the code). A row that
  exits 1 or any other code after it started is still the expected failure,
  except a row that names tests: it needs a failed result line in its test
  log for every name (see the named rows below).

Which rows an `--expect-fail` baseline runs:

- The standard rows are the plain `dev --remote lint` and `dev --remote test`
  rows with no words after the double dash. Only a row the card adds can fail
  on unchanged code.
- The baseline runs the rows the card adds, and leaves the standard lint row
  out. It keeps the standard test row only when a new row is a test, a
  `dev --remote test` row with words after the double dash.
- A card whose rows are all standard runs every row.
- The kept test row carries the named test rows in its one run, and a named
  test its log does not list is an `error`.
- A named test row with no plain test row to ride on, or whose host log did
  not list it, runs its own ci run and reads its own test log the same way.
  A host log that holds no result line at all, as when new tests do not
  compile or a filter matches nothing, starts no such run: each named row is
  an `error` that names its word, and the progress note says so. An empty log
  still sends every named row to its own run.
  A row is an `error` when no test of a name it holds ran, whatever the exit
  code was, in a run and under `--expect-fail`.
- Under `--expect-fail` a named test row is the expected failure only when
  its test log holds a failed result line of its own for every name the row
  holds, whatever the exit code was. A name the log never names, and an empty
  or unreadable log, are each an `error` that names the name or the ci run. A
  name whose lines all pass makes the row a `pass` that names it, which proves
  nothing.
- The baseline leaves rows out only on a commit that has a trunk proof. The
  proof is a card in Release whose `Landed commit` note names the commit the
  working copy sits on. `land` passed that card's checks before it landed.
- With no such card the baseline runs every row, as the only sign that trunk
  was green.
- A baseline that left rows out adds `proof=CARD@COMMIT` to the record's first
  line, with the 12 characters of the commit, and the command says how many
  standard rows it left out. The record lists only the rows that ran, with
  `rows` and `sum` counting those.

The description note:

- After it records the run, `check` reads the description of the commit it ran
  at (`jj log -r REV --no-graph -T description`, or `git log -1 --format=%B
  REV` in a git project) and runs the prose checker over it as commit text, the
  same rules `dev prose check` applies to a `COMMIT_EDITMSG` file.
- For each hit it prints `line N: RULE "TEXT"`, whether land refuses it or it is
  advice only, and the advice for the rule. A line above them gives the commit,
  the number of hits and the number land refuses.
- It also posts one status comment that starts with `dev-description:` and holds
  the same lines, as `dev-description: commit=<full commit id> hits=N
  refuses=M`. The comment is advice. It is no row of the `dev-check:` record, so
  the record's `rows` and `sum` stay as they are, and a description with no hit
  writes no comment and prints no line. `note` refuses a text that begins with
  `dev-description:`, as it does `dev-check:`.
- Besides the rules `dev prose check` already holds, two rules read the whole
  body. A hyphenated trailer in the last paragraph, other than `Change-Id`, is a
  foreign trailer. A Gerrit repo gets its `Change-Id` after the check, and
  that trailer is exempt. A body paragraph of two or more consecutive lines
  that are not list items is a wrapped body, unless the paragraph holds a line
  past 80 columns, or sits in a fence, an indented block or the trailer block.
  A list under a label line is no wrapped body. The first paragraph is the
  subject and is never one.
- A line that starts with `#` is a comment line of commit text, so the checker
  skips it and a Markdown heading in a body goes unchecked.

When the comment cannot be written:

- If Pomb is unreachable, a timeout occurs or a fence is refused, the command
  exits 1 with ``The result was NOT recorded on card ID. REASON. The board may
  or may not hold it. Read `dev board notes` before trusting or repeating it.``
  and the row lines. It never prints
  `recorded` then, and it is never queued, as a replay would rerun the rows.
- A timeout or gateway error may come after Pomb stored the comment, so the
  command reads the card's notes before it writes again. It writes the record
  again only when no `dev-check:` note holds the same commit, change, mode and
  `sum`, and it tries at most 3 times, waiting 2 seconds before each read. When
  the notes cannot be read it stops at once.
- When the record still cannot be written, the command also prints, for each
  row that passed on a ci run of this check, a line that names the run and the
  command `dev board check ID --run RUN --row N`. That command adopts the run,
  so no passed run has to be repeated. A row kept from an earlier record gets
  no line, and a check with `--expect-fail` prints none.
- `note` refuses any text that begins with `dev-check:` (any case, after
  leading space). `note --edit` and `--delete` refuse a comment that holds or
  would hold it (exit 1).

### review

`dev board review CARD --kind code|style|test|recheck --by NAME --rev REV
--verdict clean|minor|needs-work [--of code|style|test]` records that NAME
reviewed the commit REV with that verdict. A recheck names the review it
rechecks with `--of`.

On a Pomb board the review first sets the card's reviewer seat. NAME takes the
seat named after the kind (`code`, `style` or `test`), or after the kind and the
kind it rechecks (`recheck-code`, `recheck-style` or `recheck-test`), and
answers it. The card keeps one recheck seat per kind, so a code, a style and a
test recheck each take their own. The claimant's own token creates the six
seats with the `reviewer` role when it first takes the card (the reviewer role
cannot add a task seat). A renewal and the landing turn add none. A card
whose seats were never created, or whose create was refused, lacks the seat,
and `review` then tries to add it
and names the missing seat and the take in its warning when Pomb refuses.
`clean` sends `approved`, `minor` and `needs-work` send `changes_needed`, and
the revision is the full commit id. Pomb refuses a seat to the card's live owner
(`owner_seat`, which compares credentials and never names) and to a second
holder (`seat_held`), so a reviewer on the runner's token is refused while the
claim lives. A refused seat call prints one warning to standard error that names
Pomb's code and says the seat was not set, and the review is still recorded and
the command exits 0. An `owner_seat` refusal for a name with no token file adds
that no minted reviewer token file was found for the name, and that the lead
mints one with `dev board token mint --role reviewer --as NAME` or sets
`reviewer_token` in `[board.pomb]`, or `verifier_token` for a verifier name. A
second recheck of the same kind, which Pomb refuses with `seat_held` (that
kind's recheck seat is taken), prints no warning and ends its output with `The
recheck-code seat is already held, so only the card records this review.`, which
names the seat of the kind. The first recheck's seat verdict stands. Land
reads the review comments, and a recheck comment can meet a seat. A clean
recheck of kind `code`, `style` or `test` recorded at the landing commit meets
that kind's seat for land, even when the seat still holds an approval of an
earlier commit. A recheck carries over a trunk-only rebase like a seat does: one
recorded at an earlier commit whose patch is identical to the landing commit's
counts the same, and the newest recheck of a kind across those commits decides.
A minor or needs-work recheck, a recheck of the other kind and a recheck at a
commit with a different patch do not meet it. The seat of the `code`, `style` or
`test` kind is met the same way whether it approved or asked for changes, at the
landing commit, the carried commit or an identical earlier one. The local board
keeps seats in its board file and judges them the same way.
A recheck seat of any kind that answered a commit is met
the same way, by a clean recheck of its own kind at the landing commit or an
identical earlier one. A card made from a board whose default seats still hold
the single `recheck` seat keeps that seat, and land meets it when the newest
recheck of every kind is clean. A recheck seat that is held and has no verdict,
as when its take succeeded and its answer did not, is met when the code and
style seats and the seat it covers approved the landing commit or an identical
earlier one (no recheck is due). On a card whose code and style reviews are
waived, a held `recheck-test` seat with no verdict needs only the `test` seat to
have approved that commit. A seat that asks for changes and has no clean
recheck of its kind refuses. An existing board gets the per-kind seats when
`dev board init --admin` runs.

The `test` kind is for the test reviewer. A card whose landing commit edits a
test needs a test review or an `--of test` recheck at the landing commit, or at
an identical earlier one, and land refuses without one and names
`dev board review --kind test`. A card that edits no test needs none. The
commit edits a test when it touches a file under a test path, or when it adds,
changes or removes a line of Rust test code. A test path is a prefix in the
`test_paths` list under `[board]`, which is `["tests/"]` when the key is unset,
and a list replaces that default. A line is Rust test code when it is a
`#[test]` or `#[cfg(test)]` attribute, or follows a `#[cfg(test)]` line in the
same `.rs` file, such as the body of a `mod tests`. An edit of a Rust file
above its test module needs no test review. Land reads `test_paths` as trunk
holds it, so the landing change cannot set the list that decides whether it
needs a test review, and a value that is not a list of paths refuses the land
and names `board.test_paths`.

Once a test review is recorded, land treats it like a code or style review: the
newest `test` review or `--of test` recheck at the landing commit, or at an
identical earlier one, must be `clean`, and a review of an earlier commit needs
a clean recheck of the kind. The `test` and `recheck-test` seats stay open on a
card that never records one, and the project recheck rule asks only for the
`code` and `style` rechecks.

The comment stays for landing to read. It is one `status` comment on the
card that begins with a reserved first line and has no other:

```
dev-review: kind=code by=<NAME> commit=<full commit id> change=<change id, - in git> verdict=<clean|minor|needs-work>
```

A recheck record carries `of=code`, `of=style` or `of=test` between
`change=` and `verdict=`. No other kind has it.

A review round is the set of reviews recorded at one commit. A recheck joins
the round of the commit it names. A round counts toward the cap only when a
`code` or `test` review, or an `--of code` or `--of test` recheck, in it has the
verdict `minor` or `needs-work`. A round where every review is `clean`, such as
a re-review after a rebase, never counts, and neither does a round whose only
findings are `style` reviews or `--of style` rechecks. Land still reads every
kind, so a style finding blocks it as before (the owner's answer on the ci
cards f43ac322 and aebbf117). The
`round_cap` setting under `[board.review]` is a whole number from 1 up, and it
is 3 when unset. `review` refuses a review at a commit that holds no review yet
when the card already has `round_cap` counted rounds. It exits 1, records
nothing, and says that the card is past its cap, that the claimant hands it to a
lead with the `needs:lead` label in Blocked, and that the lead lifts the cap
with `dev board lift`. dev does not move or label the card itself. A review at a
commit that is already in a round is never refused, and a value that is not a
whole number from 1 up ends the command with exit 1. The count reads the card's
`dev-review` comments.

`review` also refuses a recheck of a seat whose newest review already counts and
is `clean` at the commit the recheck names. Land counts that review there
without one. A review counts at the same commit and over an empty interdiff, as
land counts it, so a rebase or a change of the description keeps it and any
other change does not. The command exits 1, records nothing, and says
which review is clean at which commit. A review of the seat, a recheck of a seat
with no counting review and a recheck of a seat whose counting review is `minor`
or `needs-work` are never refused. A project that sets `require_recheck` under
`[board.land]` needs a recheck after a clean review, so none is refused there.
On a board with seats, a recheck seat that holds a verdict of another patch is
cleared only by a recheck, so none is refused then either.
`dev board seat need` tells a runner the same before it starts a reviewer.

`dev board lift CARD --reason TEXT` lifts the cap for that one card, so a
capped card whose last fix is a new commit can still be reviewed and landed.
It writes one `status` comment that begins with a reserved first line and has
no other:

```
dev-lift: by=<NAME> reason=<reason on one line>
```

Once a card holds a lift, `review` no longer refuses a review at a new commit
for the cap, whatever the count of rounds before the lift, and land reads the
reviews as it always does. The lift covers the card and never the project, and
it changes no count, no default and no land rule. Only a lead lifts: the caller
is its `DEV_AGENT` or `--agent`, and a name whose role is not `lead` (a
reviewer, another card's runner), or a roleless name with no terminal, is
refused with exit 1, and the message names the lead. Even a lead follows the
rule that refuses a claimant a review: the card's claimant, and every name that
took the card before, is refused with exit 1, and the message says a lead other
than it must lift the cap. The reason is required, and a lift with none is
exit 2. It prints `lifted the review round cap
of <id prefix> for NAME`, is never queued, and exits 1 with `The lift was NOT
recorded` when the comment cannot be written. `note` refuses `dev-lift:` as it
does `dev-review:`.

The flags:

- All four are required. A missing one, an unknown kind or an unknown verdict
  is exit 2, and the message lists the kinds or the verdicts.
- `--of code|style|test` is required with `--kind recheck` and refused with
  any other kind (exit 2). `land` counts a recheck only for the kind it
  names, so a code recheck leaves the style review missing, and a recheck
  record with no `of` covers nothing.
- A record written before verdicts has no `verdict=` and is read as it was.
- REV is a jj revset in a jj project and a git revision in a git one. It must
  name exactly one commit, so a revset of many commits, a word that starts with
  `-` and a name that resolves to nothing are refused (exit 1).
- In a jj project, REV must be a commit of the card's change. The card's change
  is the one the working copy of the workspace named for the card holds, found
  by the name `dev vcs ws new` gives it (`CARD`, or text and a dash before
  it). It counts only when exactly one workspace has that name and its working
  copy holds work.
- A commit of another change is refused (exit 1) with no comment and no seat.
  The message names the card's change and the commit of its workspace, and says
  to review that commit. Its first sentence says which case it is, in this
  order: the commit is on trunk, the records on the card name its change (the
  work moved to a new change), or it is another change.
- Every commit of the card's change passes, an earlier one included. jj keeps
  the change id across a rewrite, and `land` judges an earlier commit by its
  interdiff.
- With no such workspace, or an empty working copy, the card's records rule
  instead. REV is refused when its change is not the one the newest review or
  run check on the card names, and the message points at `dev board check`
  at that commit to re-point the card. A git project keeps no change id and
  checks neither.
- NAME is an agent name as `take --as` takes.

Who may record:

- The card's claimant is refused for every kind (exit 1), whether NAME is the
  claimant or the caller is. The caller is its `DEV_AGENT` or, with that unset,
  the default name a review without a name uses (a `dev@host:session` name).
  This keeps a claimant from reviewing its own change under either name.
- So is every name that took the card before, read from its `dev-claim:` notes,
  so a claim that lapsed does not free its holder to review.
- The message names the claimant and says a reviewer other than it must record
  the review.
- A caller whose `DEV_AGENT` or `--agent` is set is refused (exit 1) when NAME
  names someone else, and nothing is recorded. A review goes under the caller's
  own name, as an outcome tick does. With neither set, NAME is taken as given.
- An unclaimed card takes any NAME that rule allows.
- The reviewer records its own review with its final verdict: `clean` for
  CLEAN, `minor` for MINOR ISSUES and `needs-work` for NEEDS WORK. A `minor`
  record sets the seat to `changes_needed` like `needs-work`, and land needs
  the newest review and recheck of each kind at the landing commit to be
  `clean`. It is the recorder the board allowance for `review` covers.
- After a needs-work or minor record the reviewer notes the findings and
  leaves the card where it is.

The result:

- It prints `recorded KIND review by NAME on <id prefix> at commit <12
  characters>`.
- Like `check`, it is never queued. If the comment cannot be written the
  command exits 1 with ``The review was NOT recorded on card <id prefix>.
  REASON. The board may or may not hold it. Read `dev board notes` before
  repeating it.``
- A timeout or gateway error may come after Pomb stored it, so read `notes`
  before repeating.
- `note` refuses `dev-review:`, `dev-lift:` and `dev-turn:` as it does
  `dev-check:`, and `note --edit` and `--delete` refuse a comment that holds
  it.
- `review` does not judge the verdict. `land` does.

### land

`dev board land [CARD] [--wait SECONDS] [--ignore-change-run REASON]` is the
one way to land a card, and runners use nothing else. Run in the workspace
`dev vcs ws new` made with no CARD, it reads the card id from the workspace's
directory name, or from the text after its last dash, as in `r-CARD`, and
does the landing below. A CARD argument wins over the name. A workspace whose
name is no card on the board is refused and nothing lands.

`dev vcs land` lands a repo with no board, with none of the board steps. In
git it rebases the change onto trunk and pushes it, and in jj it runs
`jj land`. In a repo with a board it exits 1
and names `dev board land`, unless `DEV_BOARD_LAND=1` is set or the call is
`--dry-run` or `--undo`. When `board.land.command` is set it refuses before
that check and names the repo's own command, with no exception. A project's
`.dev/commands/vcs/land.luau` replaces `dev vcs land` whole, as any `.dev`
script replaces a built-in, and owns its own turn, `done` note and move.

An override that rebases before it pushes changes the commit id, so the
guard on its move into Release or Done finds no check or review record at
the pushed commit. The override calls `card:carry_proof()` on the card
`board.find(workspace):find_card(id)` returns, after its rebase and before
its push (a jj merge leaves the working copy empty). It carries the records
by the rules of `dev board land`: the change id is the same, the interdiff is
empty and the rebase left no conflict. It notes a copy of the check and the
reviews for the working-copy commit and returns `true`, or `nil` and the
reason when nothing carries. It writes nothing when the commit has its own
records. The override then reads `workspace:state()` before the merge and
passes it to `move_to_release` or `move_to_done`. The guard is unchanged, so
a commit whose patch differs from the checked one still gets no record and
the move is refused.

`dev board land CARD [CARD...] [--wait SECONDS] [--ignore-change-run REASON]`
takes the landing turn and lands the card's change on trunk.

`dev board land CARD --dry-run [--json]` judges the same conditions and lands
nothing. It takes no landing turn, moves no card and writes no note, and it
reads the conditions through the one evaluation land uses, so the lines land
prints when it refuses are the unmet records of the dry run. It judges the
working-copy commit and does not rebase, so an all-met verdict is provisional
while trunk has moved: land rebases and reruns rows first. It takes one card.

Each record names a `kind`, whether it is `met`, whether it `blocks` the land,
the full `commit` it was judged at, a `text` and its `evidence`. The kinds, in
the order land judges them, are `column`, `claimant`, `outcomes` (each outcome
with its tick and who ticked it), `commit`, `description` (the number of prose
hits in the commit text), `standalone`, `template`, `trigger`,
`freeze`, `reviews` (the newest review and recheck of each kind with its
verdict and commit), `ticks` (each outcome with its tick, who ticked it and the
commit it was ticked at), `test_review`, `credential`, `seats` (each seat with
its holder, verdict and revision), `rechecks`, `check` (each row with its result
and ci run), `trunk`, `change_run`, `unanswered` and `check_definition`. A
record that carried over from an earlier commit, the check, the reviews or the
seats, also names that commit in `carried`. The `trunk` record appears only when
land would judge it, which is never in a dry run (a dry run holds no turn).
The two advisory kinds, `unanswered` (the outside comments no later comment
answers) and `check_definition` (the paths of the diff that define a check),
have `blocks` false: they refuse nothing and show what a lead reads.

The plain form prints each record as `met` or `not met` with its text, then
whether the change sits on the fetched trunk. The `--json` form prints one
document with the top-level fields `card`, `commit`, `carried`, `lands`,
`provisional`, `trunk` and `conditions`. `trunk` holds the fetched trunk
`commit`, the `base` the change is built on and `on_trunk`. `lands` is true
when no blocking record is unmet, and `provisional` is true when `lands` holds
but the change does not sit on trunk.

The report goes to standard output whether the card would land or not, and the
exit code is 1 while a blocking record is unmet and 0 when none is. A refusal
to run, such as an unknown card, a board that cannot be read or `--json`
without `--dry-run`, prints nothing on standard output and a message on
standard error, with exit code 1 or 2 for usage. A script reads `lands` to tell
an unmet card from an error. A card whose change already sits on trunk or is
empty settles without these conditions, which a dry run does not model.

When one change carries several cards, name them all. The first names the
workspace and runs the landing, and each other card is held to the same rules:
it sits in Verify, the caller claims it, its outcomes are ticked, and it has its
reviews and check at the commit. A card that fails them refuses the landing
before anything lands. After the landing each other card gets its own `done`
note naming the landed commit, moves to the same column and loses its claim.
Only the first card's workspace and bookmark are removed. Check the cards
together with `dev board check A B` from the first card's workspace, which
gives each card its own record (see check above).

In order, it:

- rebases the working-copy change onto trunk and reruns the `recheck` rows on
  the rebased commit when its patch differs from the checked one. The first
  pass holds no turn. When trunk's base moved and no `recheck` row ran, it runs
  the `compile` rows instead, with a plain test row narrowed to the suites that
  both the card files and the crossed trunk files reach
- takes the landing turn, and fetches trunk again. When trunk moved or the
  working copy changed since the recheck or compile rows, that pass is lost. It
  gives the turn back and starts over with a new rebase and rows, up to 5
  passes, and pushes nothing. After one lost pass the next pass takes the
  landing turn before its rebase and rows, as a hold of 3000 seconds that each
  row renews, and keeps it through the next passes until the push or a
  refusal. It waits for that turn for the longer of `--wait` and 600 seconds.
  A caller that already holds the turn with `turn` takes no second hold
- lands the change with `jj land --yes -r @`, run in the project root, or in a
  git project pushes the HEAD commit to the trunk branch of the remote of
  record through the guarded push `dev push` uses
- writes a `done` note
- moves the card to Release when `[board.land] deploys` is true and to Done
  otherwise. A board with a column flagged `gate_pending` takes every landed
  card into that column instead, deploys or not, and the card leaves it for
  Done once a green run of each trunk pipeline holds its landed commit
- ends any claim still on the card, and a landed card carries no owner
- gives the turn back and cleans up

dev board land merges a card once Verify passes.
A card's change stays unmerged until land merges it.
`jj land --no-card` is a second merge path, and a forge merge bypasses both.

A `recheck`, `compile` or `always` row that the ci hub refuses stops the land.
The refusal reads like the one of `dev board check`: it names the row (`The ci
hub refused land row N of M (ROW).`), says nothing was pushed, quotes the hub's
line and tells the caller to run `dev board land CARD` again once the hub takes
work. A row counts as refused when it exits 12 with no run id, whatever its
wording. The land never waits for the hub, and the rebased change and every
record stay on the card.

Once every `recheck` and `compile` row that ran has passed, `land` writes a
`dev-land-rows:` status note on the card before the turn covers a push, so a
land that stops later by a failed push, a lost turn or a killed process keeps
what its rows proved. It names the landing commit and the change, and one line
for each row (see the dev-land-rows record below). The note is no check record:
nothing that carries a check, moves a card or reads a check record looks at it,
and a later trunk move still compares against the checked commit.

A land that finds a `dev-land-rows:` note as the newest one on the card, naming
the working-copy commit it is about to land, runs no `recheck` or `compile` row
that the note holds as passed. It says in the output and in the done note which
commit and which ci run each row passed on. A land at any other commit, after
trunk moved or after the working copy changed, runs its rows by the rules
above. The `always` rows run at every land, one that follows a note included.

When a land reached trunk but its board call failed, the card stays in Verify
and the working copy holds nothing to land. Rerun `dev board land CARD` in the
same workspace. With a single card, it reads the newest `run` check record
and, when trunk holds that change (jj fetches trunk first, and git reads the
remote-tracking branch, so it takes no second fetch), checks
the reviews, the ticks, the check and the checks rows at the recorded commit
as a land does. It then writes the `done` note naming the trunk commit and
moves the card, and it runs no land and pushes nothing. When trunk does not
hold the change, it refuses and names the checked commit that trunk lacks.
When the records fall short, it refuses as before.

A land can also stop after its push, before it writes its note, while the
workspace still holds the copy from before the rebase. In a jj project, a rerun
of `dev board land CARD` then finds the commit on the local trunk that holds the
working copy's change id with an empty interdiff, with no fetch. It settles the
card as above with that trunk commit, pushes nothing, and abandons the old
copy. A change id on trunk whose patch differs is not matched, and the card
still refuses as unlanded work.

After the move, dev board land removes the card's workspace and bookmark.
A workspace or bookmark it cannot remove is kept, and the output says why.

The command:

- It refuses outside the card's workspace, as `check` does.
- It needs `DEV_AGENT` (usage error, exit 2, without it).
- It works in a jj project and in a git project, a checkout or a linked
  worktree. In git it fetches the remote of record, rebases the branch onto the
  remote trunk when the trunk moved, refuses a change that sits on an unlanded
  parent, and pushes the commit to the trunk branch as a fast-forward. A failed
  fetch, rebase or push leaves the card where it is and names the step. A
  conflicted rebase is aborted and leaves the branch as it was.
- `--wait` is a whole number of seconds up to 86400 and is off by default, so a
  land that finds the turn held refuses at once and names the holder. With it,
  the land waits up to that many seconds for the turn. Anything else exits 2.
- It is never queued.
- When the land fails and its output has lines from the built-in
  sync's check mode, `differs:` or `missing:` with a path the change does not
  touch, that is template drift
  and land adds a sentence after the output. It says a synced template
  changed, not the card, and tells the repo to sync its templates, land that
  as its own card and land again.

The conditions:

`land` lands nothing and exits 1 until every condition holds, and the message
lists each one that fails. A refusal can leave the change rebased onto trunk.

- The card is in the verify column and no other agent claims it. `move`
  releases the claim, so `land` refuses a card claimed by another agent and
  lets any agent with `DEV_AGENT` set land an unclaimed one. The refusal reads
  `It is claimed by NAME, and only that claimant lands it, not YOU.` and adds
  the end of the lease, the time of the claimant's newest comment and, when the
  claimant ran a dev command on this machine, the time of its last one.
- Every outcome is ticked (the same count `move CARD done` refuses on). The
  verifier ticks after the checks pass and before `land`.
- The working-copy commit is non-empty, has a description and has no conflicts.
- The commit adds no file under `.dev/standalone/` unless the card carries the
  `standalone-ok` label.
- None of the card's own check rows runs a trigger-only pipeline, unless the
  card carries the `platform-only` label. A pipeline is trigger-only when
  `ci -C ROOT run --list --all --json` shows its `on` table setting `trunk` or
  `nightly` and not `change`, so only a trunk move or the nightly run starts
  it, and a row runs it when a word after `ci run` and before `--` is the
  pipeline's name or the path of its file. A trigger pipeline
  that also runs on `change` is no refusal. The `platform-only` label marks a
  change that exists on one platform alone, which no Linux row can prove, so
  its card keeps that platform's pipeline as a row. Any agent may add the
  label with `dev board label CARD +platform-only`. The refusal names the row
  and the pipeline. A machine with no ci, or a listing dev cannot read, never
  refuses.
- With `[board.trunk] freeze_on_red = true` (below), no pipeline started by the
  `trunk` trigger has a failed newest finished run at or before trunk. A
  nightly-only pipeline is left out. The refusal names the
  pipeline, the run, the first 8 characters of its commit and the red card the
  trunk verdict filed for it, and a newer finished run that passes lifts it, as
  does a same-commit rerun of its failed jobs when they all failed at setup.
  The red card itself, which carries the `trunk-blocker` label, lands past the
  freeze, so its fix or revert can. A freeze that cannot be checked refuses
  too, naming the cause, and that card lands past it as well.
- A commit that changes a synced Lua or Luau template file calls only the dev
  modules and functions that the baked list lists as baked. A type annotation
  such as `lintset.TestCtx` counts as a call, so the list names the type too.
  `update.templates` in `.dev/config.toml` is a list of path prefixes, the
  synced templates, and `update.baked` is the baked list file, `.dev/baked.txt`
  here. With either key unset the guard stays quiet. `update.baked_rev` is the
  rev of the last ci image rebuild, and only the entries the list holds at
  that rev count as baked. With the key unset the list at the landing
  commit's parent counts, so entries the landing commit adds are not yet
  baked, and a rev dev does not know refuses the landing. The refusal says to
  land the dev change first, rebuild the ci images, set `update.baked_rev` to a
  rev that holds the entries, then land the template change. A template
  change that adds a dev call needs its baked-list entry landed first (the
  guard reads the parent commit's list), or `update.baked_rev` set to a rev
  that holds it.
- In a Gerrit project the ci change run of the landing commit has not failed.
  `land` reads `ci ps -a --json --project PROJECT`, with PROJECT the name in the
  remote's `ssh://host/project` URL, and takes the newest run whose source
  ends in the commit's first 12 digits. A failed run refuses and names the run
  and its failed jobs from `ci ps RUN --json`. A run still going passes with a
  line that says so, and `land` never waits. A commit with no run passes
  silently. When `require_change_run = true` under `[board.land]`, which is off
  by default, a commit with no run passes with a line that says none was
  found, a run still going refuses and names the run, and a commit the rebase
  rewrote needs a run of its own. A rebased commit with none refuses and says
  to upload it with `jj submit` or land with `--ignore-change-run REASON`.
  Both refusals come before the landing turn and hold no lock.
  A local run of the commit, which a check row or a land row makes, is no
  change run. A local run that passed never hides a failed change run, and under
  `require_change_run` a local run counts as no run of the commit.

  - When the newest local run of the working-copy commit failed, `land`
    rebases first.
  - If the rebase moved the commit, trunk has moved past that run. `land`
    prints a line that names the run, its commit and the base before and
    after, then judges the rebased commit as usual and reruns the recheck rows
    by their own rules.
  - If the commit already sat on the fetched trunk, `land` refuses before any
    row runs. The refusal names the run, its commit and its failed jobs.
  - A failed row is tried again only on a commit that a trunk move rebased,
    and a rerun that fails ends the land.
  - A card that cannot land for other reasons lists every reason with no
    rebase. That list names a failed change run only, never a failed local run.

  `--ignore-change-run REASON` skips the change run check and the local run
  refusal, and writes the reason in the `done` note. Other forges skip it.
- A `code` and a `style` review of the working-copy change are recorded. A
  review of an earlier commit of the change counts when `jj interdiff` between
  that commit and the landing one is empty, so a clean rebase keeps its reviews
  and its check. Any other earlier commit counts only with a
  `recheck` of that kind (`--of code`, `--of style` or `--of test`) recorded
  at the landing commit.
- No `code`, `style`, `test` or `recheck` review at the landing commit (or at an
  earlier commit of the change with the same empty interdiff) has `minor` or
  `needs-work` as its latest verdict. The refusal names the kind, the reviewer
  and the verdict, and a later `clean` review of that kind at the commit lifts
  it. So does a later clean `recheck` of the kind, for `code`, `style` and
  `test` alike, whether it sits at the landing commit, at the carried commit or
  at an identical earlier one. A review of the kind recorded after that
  recheck, and a last recheck of the kind that is minor or needs-work, still
  refuse. A recheck of another kind lifts nothing. A record with no verdict
  never refuses.
- Every ticked outcome was ticked at the patch to land, so a tick counts where
  a review counts. The newest `dev-tick:` record of the outcome names a commit
  of the change that is the landing commit, an earlier one with an empty
  interdiff (a merge-tree comparison in git), or the commit whose reviews carry
  over. A record that names no commit never counts, and the records written
  before the tick named one are such records. An outcome ticked with no record
  at all is the owner's tick and is not judged, and an outcome that is not
  ticked is the business of the first condition above. The refusal names each
  outcome, the commit it was ticked at and the landing commit, and the command
  that ticks it again, `dev board outcome CARD --tick N --as NAME`, run in the
  card's workspace. A tick of a ticked outcome writes a new record, so no
  untick comes first. Which outcomes a change touched is not judged: any patch
  change asks for every tick again. `dev board move CARD done` and the rerun of
  `land` that settles a change already on trunk refuse the same ticks.
- When `[board.pomb] reviewer_token` or `verifier_token` is set on the landing
  machine, land refuses the newest review of each kind, a recheck counted by
  its `--of` kind, when that newest review is recorded on the credential that
  wrote the claim comment. The newest review of each kind counts, whoever
  recorded it, so an older review on that credential does not refuse once a
  newer one of the same kind is recorded under any reviewer name, on any
  credential. The refusal names the reviewer and the claimant, and the kind to
  record again. To clear it, record a new review of that kind (with the same
  `--of` for a recheck) from a reviewer credential, which a reviewer holds only
  when its agent name has the form `PROJECT/KIND-reviewer/CARD`, where `KIND`
  is `code`, `style`, `test` or `recheck`. With neither `reviewer_token` nor
  `verifier_token` set the check is skipped.
- The same refusal covers a tick. Land refuses the newest `dev-tick:` record of
  each outcome when it is recorded on the credential that wrote the claim
  comment, and a later tick of that outcome on another credential lifts it. The
  refusal names the outcome, the ticker and the claimant. To clear it, tick the
  outcome again from a verifier credential, which a verifier holds only when
  its agent name has the form `PROJECT/verifier/CARD`. The limit: a runner that
  can read the standing reviewer or verifier token still passes, because dev
  cannot tell it from the real reviewer or verifier. The check also reads only
  `dev-tick:` records, so a tick that left no record passes, and a record whose
  outcome was deleted later stays on the list. The check catches the
  claimant's own credential, which is the fleet's shared worker token. Closing
  the rest needs a credential the runner cannot read, which is the owner's
  call. `dev board outcome CARD --tick N` makes the same comparison when it
  is run, so the verifier hears of a shared token before land (see `outcome`).
- On a Pomb board every seat must be approved at the landing commit. Land reads
  the seats with the seat read. A seat refuses and is named when it asks for
  changes and has no clean recheck of its kind, has not answered, or approved
  another commit. A seat of the code, style or test kind that approved or asked
  for changes at an earlier commit is met by a clean recheck of that kind
  recorded at the landing commit (see `review`). A seat that asks for changes
  at the landing commit, at the carried commit or at an identical earlier one
  is met the same way, by the last recheck of its own kind when that one is
  clean, and refuses again once the last recheck of that kind needs work. A
  seat nobody took and that never answered is skipped, and so is a card with no
  seats, which a backend without the seat read always is. An approval of the
  commit the carried reviews were recorded at counts, and so does an answer at
  an earlier commit whose patch is identical to the landing commit's, on any
  seat, the recheck seats included. A failed read refuses and names why.
- `dev board seat ls [--board B]` lists the board's reviewer seats, one `NAME
  ROLE` line each in the order Pomb keeps them, to let a lead tell whether the
  board has a `test` seat. It reads `GET /api/boards/ID/seats` with the work
  token, which needs only `boards.read`, and prints `No seats.` for a board
  that holds none. `--board B` reads the named Pomb board from any repo, as
  `add` and `show` do. A local board has no board-level seats, so it exits 1.
  `init` reads the same seats before it adds the missing ones.
- `dev board seat need CARD [--seat KIND]` says which review seats the card's
  commit still needs, to dispatch no reviewer that land would not
  use. It reads the card's `dev-review` comments at the working-copy commit and
  prints one line per seat (`code`, `style` and `test`) with whether the diff
  requires it, the verdict and commit of its newest review, whether that review
  counts, and whether a dispatch is allowed. The code and style seats are
  required unless a passed `review_exempt_check` row waives them, and the test
  seat is required when the commit edits a test, by the rule `review` above
  gives and land applies. A review counts where land counts it: at the same
  commit or at an earlier one over an empty interdiff, whatever its verdict.
  Both read the same function, so the command and land never disagree. A
  recheck of the code or style seat counts only on top of a recorded
  first-round review of that kind on the change, at any commit. A lone
  recheck leaves the seat needed, and its `review:` field ends with `no
  first-round review of the change`. A lone recheck of the test seat still
  counts, as it does for land. A rebase or a description change keeps a
  review, and a whitespace or comment change does not. A last `rounds: N of
  CAP` line gives the counted review rounds against the cap, with the round
  cap refusal in place of `allowed` once the card is past it, and a `lint:`
  line says whether a row that starts with `dev --remote lint` passed in the
  newest check at the commit. With
  `--seat KIND` (`code`, `style` or `test`) the command prints one line and
  answers by its exit code: 0 when a dispatch is allowed, 3 when the seat's
  newest review is `clean` and already counts or the card is past its round
  cap, with the reason as the line, and 1 or 2 for any error, so a hook that
  reads the code fails open on anything else than 3. A seat that is not
  required still reads 0. The command changes nothing on the board.
- `dev board seat reset CARD SEAT` frees a seat that another credential holds,
  so the next review takes it. A review refused with `seat_held` names this
  command. The reset reads the seat, drops it with `DELETE` on
  `/api/tasks/ID/seats?name=SEAT`, adds it back open with `POST`, and prints
  the old holder and verdict, then writes them as a decision note on the card.
  A seat the card lacked has no old holder, so it gets no note. When the reset
  works but the note fails, the command exits 1 and the error names the seat,
  holder and verdict. Pomb needs `seats.manage` for it, which only the
  lead token holds, so the command opens the board with `lead_token` in
  `[board.pomb]`, as `delete` does, and never with the work token. A
  `DEV_AGENT` that is not a lead is refused as exit 1 before a request goes
  out, and a missing `lead_token` exits 1 naming `seats.manage`. A token
  without that permission is refused with the permission named. A refusal
  after the drop leaves the seat missing, and the next review adds it back.
  SEAT is a seat name such as `code`, `style`, `test` or `recheck-code`. It is
  for a Pomb board, and a local board has no seat holders to free, so it
  exits 1.
- The newest `dev-check:` record with `mode=run` at the landing commit has a
  `pass` for every checks row, in the card's row order. A `mode=expect-fail`
  record never counts, even when it does not parse, and neither does a
  `mode=partial` one.
- The description of the landing commit, read again after the rebase whatever
  the `dev-description:` comment said, passes the prose check as commit text.
  A reword carries the check, so this read is what decides. Land refuses on
  every hit of the semicolon, em dash, contrast frame, bold header, attribution,
  subject period, subject tense, subject case, reason word, banned phrase,
  foreign trailer and wrapped body rules. It names each as `The description
  fails the prose check at line N: RULE "TEXT"` with the advice. Hits of the
  `gate word`, `as reason` and `vague recency` rules are advice only: `check`
  prints them and land refuses nothing for them. A body line that starts with
  `#` goes unchecked.
- The commit's parent is the current trunk, compared after
  `jj git fetch --remote <remote of record>`, with the remote taken from the
  forge settings (see `forge`). A failed fetch refuses. The git reads
  behind this are `git fetch <remote of record>` and the remote's `master` or
  `main` branch as trunk. Plain git does not reach them until the git land
  lands.
  Each fetch stops after 120 seconds, or after `DEV_LAND_FETCH_SECONDS`
  when that is set, and one fetch that fails with `agent refused operation`
  is retried once. A second refusal or a timeout refuses with a message that
  tells the person to touch the hardware key and run `dev board land` again.

`land` rebases the change onto trunk itself, so the last condition holds
unless the rebase failed. The conditions on the reviews and the check are
then judged at the rebased commit. A change that sits on an unlanded parent
is refused and not rebased. In a jj project an unlanded parent that is empty,
has no description and is not a merge (the commit `dev vcs ws new` leaves
under a change built with `jj new`) does not count. `land` abandons it, then
rebases the change onto trunk. A parent with a description or a patch is still
refused, and a git project still refuses every unlanded parent.

In a jj project the rebase carries the change's descendants with it. Each other
workspace whose working copy sat on the change is updated onto the rebased
commit, and `land` names it on standard error. A workspace whose commit has
conflicts after the rebase is left alone and named, with the
`jj workspace update-stale` command to run there.

When the newest `dev-check:` record at the commit does not parse and its mode is
not `expect-fail` (as with one whose head lacks the `rows` or `sum` field),
`land` refuses it as unreadable and says to run `dev board check` again, not
that no record exists.

The landing hold:

- `dev board check CARD --hold` reserves the next landing for the card while
  its check runs. It needs `DEV_AGENT` (usage error, exit 2, without it) and
  takes neither `--expect-fail` nor `--run`. A card outside the review and
  verify columns is refused (exit 1). No land reads its hold there.
- Use `--hold` on a long check whose files overlap most of what trunk changes,
  such as a change that rewrites every `require`. Each trunk move during its
  run would otherwise make the carried check stale at land. A short check, or
  one on files no other change touches, needs no hold. Its check carries
  across a rebase.
- Only the oldest holder may land past a hold. A card refused by a hold lands
  after the holder lands or the hold lapses, and runs its own check with
  `--hold` to queue behind it.
- The hold is a status note on the card that starts with `dev-hold:` and names
  the holder, the card, the checked commit and the stamps it was posted and
  lapses at. No note may begin with that prefix. It needs no Pomb change, so it
  works across sessions and machines.
- `land` reads the hold notes of the cards in the review and verify columns
  before it asks for the turn, and again once it has the turn. The oldest live
  hold wins, and it refuses the land (exit 1) unless its card is one of the
  cards that land. The sentence names the holder card, its commit and when the
  hold lapses. When two cards hold, the older lands first. A turn taken for
  the refused land is given back (a hold from `turn` stays, as for any
  refusal). `land` never waits on a hold, whatever `--wait` says.
- A hold lapses 7200 seconds after it was posted. A check that failed, timed out
  or could not record its result posts a release note, with or without
  `--hold` on that run, and so does the land of the card that holds. The
  newest `dev-hold:` note of a card decides, so a card that holds again after
  a release holds anew.
- A card that lands together with the holder is not refused by its hold.
- When the holds cannot be read, `land` prints that on standard error and goes
  on.

The landing turn:

- It keeps one landing at a time across runners, so trunk does not move under a
  landing.
- It is the owner of a card named `landing turn`, which `init` creates in the
  Icebox, and `land` creates it there when an old board has none. That keeps the
  holder on the board and not in one session.
- Both make it with a description that says what the card is, to keep a reader
  from taking its `dev-turn:` notes for litter. Rotation gives each fresh card
  the same description, and a card made before that stays bare.
- Both create it only when no open card of that name exists. A local board
  checks that under its file lock, so two runners cannot both add one. Pomb has
  no atomic create, so `init` narrows the window there to first-time setup,
  and two first inits started together can still make two. A process that
  starts after a race left two takes the lowest id.
- `next`, in any column, and the Icebox list of `stale` never list that card,
  so no agent is offered it. Its notes stay bounded by the rotation below.
- On a Pomb board the turn grabs that owner with `POST /api/tasks/{id}/owner`
  and the turn's lease as `ttl_seconds`, renews it through `/owner/renew` with
  `If-Owner-Fence`, and gives it back through `/owner/release`.
- The holder is the card's live owner, so a lapsed owner lease leaves the turn
  free. A local board keeps the same owner as a claim in its file.
- A local board keeps the lease for its length and ignores the card-size lease
  that `take` uses.
- The holder writes a `dev-turn:` note on the turn card with its name, the card
  it lands and the time it took the turn.
- The lease is 900 seconds, and `land` renews it before the `jj land`. The
  first pass runs its recheck before `land` takes the turn. Its turn covers
  only the trunk compare and the push. A hold from `turn` that already exists is
  stretched to 3000 seconds for a recheck, and each row renews it, so a row
  longer than the stretch does not outlive it. The renewal before the `jj land`
  puts it back to 900 seconds.
- After a lost pass, `land` takes the turn itself for the next pass, as a hold
  that lasts at most `MAX_HOLD_SECONDS` (3600 seconds) from the time it was
  taken. A failing row, a refusal, a lost turn, the fifth lost pass, a hold past
  that cap and a crash (the lease ends) each give it back. Landers keep their
  line order, and the hold queues like any other lander, so a busy trunk can
  make later lands wait up to 3600 seconds.
- When a holder dies, the lease ends and the next asker takes the turn. A holder
  that comes back after that gets `The landing turn was lost.` or
  `The landing turn ran out and was lost. Ask for it again.`, writes nothing,
  lands nothing and has to ask again.
- A holder whose newest hold note names an older fence than its live claim
  still owns the claim. `land` finds it with the claim's own fence and lands
  under it, and refuses only when the claim is gone or belongs to another name.
- `land` gives the turn back on every exit, a refusal included, and that
  covers the hold it took itself after a lost pass. A hold from `turn` stays
  through a refusal.
- A raw `jj land` takes no turn, so the turn keeps only the landings made
  through `dev board land` to one at a time.

Asking for the turn:

- A card in the wrong column, with an open outcome or claimed by another agent
  is refused before the turn is asked for.
- `land` then asks for the turn for up to `--wait` seconds, none by default, and
  when it stays taken, refuses with
  `The landing turn is held by NAME since STAMP.` When the holder holds the
  turn for a card, which a lander does after a lost pass, the sentence names
  the card and says it is rechecking:
  `The landing turn is held by NAME for card ID since STAMP, which is
  rechecking.` The queue message says the same before it names who is next.
- Cards wait in the order they asked. A card with a wait writes a
  `dev-turn: ask` note with the time its wait ends, plus 10 seconds, before it
  asks for the turn. Only the first live ask in line may take it, except a
  caller that already owns the claim for that card, whose newest holder note is
  for it. That caller renews the claim under its live fence, whatever the line.
- A caller that owns the claim and has kept it for `MAX_HOLD_SECONDS` is
  refused, and `take` gives that claim back under its fence and writes the
  `left` note, as `turn` does, so the next card in line does not wait on it.
- A later asker is told whom the turn is next for.
- An ask ends when its card takes the turn, writes a `dev-turn: left` note when
  its wait runs out, or passes its end time. The end time keeps a waiter that
  died from holding the line.
- Only the claim's fence releases the turn, and a waiter that gives up releases
  nothing.

Rotating the turn card:

- The landing turn card rotates once it holds 500 notes (`MAX_NOTES`), before
  Pomb refuses a note at 1048576 bytes in a task and every turn answers
  `limit reached`.
- `ask` and `take` check the count, and only on a card with no owner. A held
  card keeps its notes until the hold ends, at most `MAX_HOLD_SECONDS`.
- Rotation moves the card to Done, adds a fresh landing turn card and posts the
  live asks onto it again in their order, with their end times. An ask that ran
  out or was answered is not carried.
- Pomb stores a move into Done even on a card already past the byte limit, and
  drops the history event it cannot fit. Rotation never bins the card, to leave
  the loss of a card that Pomb purges after 30 days to the owner.
- Rotation re-reads the card first and leaves it when another agent has taken
  it meanwhile.
- Any move failure, `limit reached` included, answers `The full landing turn
  card could not be retired.` and the card stays.
- `land` asks once before it polls, and every poll runs `take`, so a card that
  fills while a waiter waits rotates on the next poll.

Polling while it waits:

- A poll sleeps 5 seconds at first, then 1.5 times longer after each poll that
  sees the same place in line and holder, up to 30 seconds.
- A change in either starts over at 5 seconds.
- Each sleep is shortened by up to 20% at random.
- Each poll reads the waiting card, lists the cards to find the lowest-id turn
  card, then reads that card's comments. A poll that reaches the claim and
  loses it lists the cards again, and a `land` poll lists them once more, to
  find a hold of its own.
- A waiter whose card has moved to Done writes its `left` note and stops with
  `Card <id prefix> is done. There is nothing to wait for.`

Carrying a check and reviews across a rebase:

`land` carries them when the landing commit lacks the reviews and has no
`dev-check:` record of its own. A record that does not parse is its own, and
`land` refuses one not marked `expect-fail` as unreadable.

- It looks for the commits of the same change id with a passing run and their
  code and style reviews (a recheck counts as above).
- It tries them newest first and carries the records of the first one for which
  all of these hold:
  - the commit's parent is the current trunk
  - the checked commit sat on one ancestor of that trunk, where an empty
    undescribed parent that is not a merge is skipped to the commit below it (jj
    only)
  - `jj interdiff` between the checked commit and the landing one is empty (in
    a git project, a `git merge-tree` of the two patches that gives the
    landing commit's tree)
  - the rebase left no conflict
- In a git project no change id is read. The checked commit carries when it has
  a single parent, that parent is an ancestor of the landing commit's parent,
  and its patch is identical to the landing commit's patch. The patch
  comparison runs `git merge-tree --write-tree --merge-base`, which needs
  git 2.40 or newer, and an older git falls back to a recheck. A root commit
  compares against the empty tree.
- A rebase past any trunk commit carries when the patch is identical, whether
  or not that commit touched the change's files. The run on trunk after the
  landing tests the combined tree.
- The carry is tried whenever reviews or the check are lacking, even when
  another refusal stands (an unticked outcome, the wrong column), to list in
  the refusal only what still blocks the landing. It carries the check too when
  the landing commit's reviews already hold, as by a recheck there.
- A different change id, a non-empty interdiff or a review never recorded at
  the checked commit keeps the plain refusals, and any jj read that fails
  refuses too.
- When no commit carries, the refusal gives the reason for the newest one,
  unless a jj read fails first, which refuses at once and names that read.
- A checked commit that lacks a passing check never reaches the tests above.
  The refusal then reads `The check at commit X cannot carry over to this
  commit.` and names what that commit lacks.
- A checked commit with a passing check but no reviews of its own, such as one
  whose reviews sit at an earlier commit, carries the check alone from a commit
  with no reviews, after every commit that holds both and under the same four
  rules. The refusal then names the carried check and each review the landing
  commit still lacks, where a review at an interdiff-identical earlier commit
  or a recheck at the landing commit counts. A non-empty interdiff keeps the
  plain no-check refusal.
- The done note then adds that the check and reviews were carried over from the
  checked commit.

Carrying a check across a squash:

When no commit carries by the rules above, `land` also carries the check alone
from a commit of the same change id with a passing run whose tree equals the
landing commit's tree, as after a squash of an unlanded parent into the change.
The checked commit may sit on a parent that is not on trunk, and the commit's
parent must be the current trunk.

- The reviews do not carry, as a review of the child alone never saw the
  squashed parent's diff. The refusal names the carried check, then each review
  still lacking, and the reviews are recorded again at the landing commit.
- A squash that changes the tree keeps the check stale.
- The carry is tried when the check or the reviews are lacking.
- The done note then says that the check was carried over, with no mention of
  the reviews.

The settings:

- `deploys = true` under `[board.land]` makes `land` move the card to Release,
  where it waits until it is live. Without it `land` moves the card to Done,
  unless the board flags a `gate_pending` column, which takes every landed
  card. This repo sets it. The primary checkout then follows trunk at `ship`
  or at a lead's `dev vcs follow`, never at `land`.
- `require_change_run = true` under `[board.land]` makes a Gerrit `land` refuse
  a change run still going and a rebased commit with no run. It is off by
  default, and then only a failed run refuses, and a commit with no run passes
  without a line.
- `require_recheck = true` under `[board.land]` makes `land` refuse until a
  clean recheck of the code kind and of the style kind is recorded at
  the landing commit, or at an earlier commit whose interdiff with it is empty.
  Each refusal line names the recheck command, `dev board review --kind
  recheck --of KIND --rev @`. It is off by default, and then a recheck is asked
  for only when a review is of a commit whose patch differs from the landing
  commit's.
- `review_exempt_check` under `[board.land]` is a string, unset by default. It
  serves the owner's ruling of 2026-11-29 that a card which only bumps a ci pin
  skips the code and style reviews and keeps its lint and test rows. When it is
  set, `land` waives the code and style reviews, and the recheck of each, for a
  card whose checks hold a row that starts with that string, when the newest
  `dev board check` record at the landing commit passed every such row. A row
  starts with the string when it equals it or continues it after a space, so
  a row that only extends the last word, such as `checkout` after `check`,
  never matches. The repo's exempt check carries the proof that the diff is
  bump-only, and `land` trusts that row and nothing else. A label, a note, a
  row the card lacks, a failed, timed out or skipped row, a record made with
  `--expect-fail` or before the rows changed, and a record at another commit
  all leave the reviews required. A per-card record that `dev board check A B`
  wrote reads the same as a single-card one. The test review rule, the other
  checks rows and the `recheck` rows stay as they are, so a waived card that
  edits a test still needs its test review, and a recorded review that is not
  clean still refuses. On the seats, the waiver skips the `code`, `style`,
  `recheck`, `recheck-code` and `recheck-style` seats and keeps the `test` and
  `recheck-test` seats. A held `recheck-test` seat with no verdict passes when
  the `test` seat approved the landing commit, the carried one or an identical
  earlier one, whatever the skipped seats hold. `land` reads the key as trunk
  holds it, then from the user config, so the landing change cannot set the
  key that waives its own reviews, and a trunk it cannot read leaves the
  reviews required.
- `freeze_on_red` under `[board.trunk]` is a boolean, false by default. When it
  is `true`, `land` refuses while the newest finished run at or before trunk
  of any pipeline whose `on` table sets `trunk` has failed, until a newer
  finished run of that pipeline passes. A pipeline that sets both `trunk` and
  `nightly` counts. One that only `nightly` starts never does: its red run
  files a `trunk-blocker` card and refuses a ship, and no land waits for it. A
  run still queued or running neither sets nor lifts the stop. A rerun lifts
  it only for a setup failure: every failed job of the red run must have
  failed before its first step, with a `cause` and no step in `ci ps`, and
  have passed in a rerun at the same commit that follows it, or in a rerun of
  that rerun. A job that failed inside a step, a test or a lint, stays red
  until a full run of the pipeline passes, whatever a rerun says. A bisect
  probe and a rerun at another commit never lift it, and a rerun that passes
  only some of the failed jobs leaves the stop, which still names the red run.
  Without the key a red trunk is fixed forward and lands go on. A card labelled
  `trunk-blocker` is no refusal. `land` reads the key as trunk holds it, then
  from the user config, so the landing change cannot set it. A freeze that
  cannot be checked fails closed: with the key set, a trunk config, a trunk
  fetch or a ci that `land` cannot read refuses with exit 1 and the sentence
  ``The freeze could not be checked and `freeze_on_red` is set:`` plus the
  cause, and a card labelled `trunk-blocker` still lands. Only dev sets that
  label, or a lead with a reason. When trunk's config is the unreadable part,
  the key counts as set only if the working copy or the user config sets it.
  A trunk with no config file leaves the freeze off, and a config file that
  does not parse ends the process with its own error. A machine with no ci
  never refuses. The pipelines come from the `.ci` files trunk holds, as the
  trunk verdict reads them, so a working copy behind trunk still stops for a
  pipeline it lacks. Where trunk holds no `.ci` file, ci lists the working
  copy's, and a working copy that does not hold trunk's tip is no refusal and
  prints no line: the land rebases onto the tip, and the pass after it reads
  the freeze again. A run skipped for failing at placement (see the trunk
  verdict) is named on standard error and counts as no run. This repo leaves it
  unset.
- `board.land.command` names the repo's own land command, as the words to type.
  When it is a non-empty string, `dev board land` and `dev vcs land`
  refuse before any turn, push or move and print that command, to keep a
  runner from skipping the repo's own land checks. Without it both land as
  usual.
- `deployed` under `[board.land]` lists path globs, where `**` crosses a slash
  and `*` and `?` stay inside one path segment. When it is set with
  `deploys = true`, `land` moves a card to Release only when its change touches
  a matching path, and to Done otherwise. A change whose files cannot be read
  goes to Release.
- The done note then ends with `It waits in Release for the deploy.`
- The lead runs `dev board ship` from any checkout, and rolls the checkout only
  onto the revision that ship passed.
- `checks` under `[board.release]` lists the commands `dev board ship` runs once
  when it gets none after `--`, one plain command per row.
- `recheck` under `[board.land]` lists the commands `land` reruns itself, one
  plain command per row. `ship` checks the whole batch, and `land` retests only
  when the carried patch changed. After a conflict-free rebase the change's
  patch is compared with the checked commit's patch, both read as a diff with
  its context lines and without hunk headers and blob ids. When they are equal,
  whatever files trunk touched, `land` keeps the check and the reviews and runs
  no row, unless the change edits a check definition: `.dev/commands/lint.luau`,
  `.dev/commands/test.luau`, anything under `luau/dev/lintset`, `.luaurc`,
  anything under `.dev/project`,
  `.dev/ast-grep` or `.ci`, `.dev/lint-ignore`, `deny.toml`, `clippy.toml`,
  `rustfmt.toml`, `selene.toml`, `stylua.toml` or `sgconfig.yml`. Such a
  change sets what every file must pass, so the rows run at the rebased commit
  even when the patch is unchanged, and when the files could not be read. When
  the patches differ, `land` runs each row on the landing commit before it
  takes the landing turn, in order. A row that fails refuses the land with the
  row, its run id and the end of its output, and nothing is pushed. A rebase
  that leaves a conflict still voids the check, and an empty list lands as
  before.
  `land` reads the rows from the project config as trunk holds it, then from
  the user config, so the landing change cannot edit the rows that guard it. A
  trunk or a file `land` cannot read refuses the land. This repo sets it to
  `dev --remote lint` and `dev --remote test`.
- `[board.land] compile` lists the commands that prove the build, in the same
  form as `recheck`, and defaults to no rows when unset, so `land` reruns
  nothing on a moved trunk. By default the run on trunk after the landing is
  what catches a build break that an equal patch can cause on a moved trunk, as
  when one side removes a helper that the other calls from another file. A
  project that wants that caught before the merge sets its own rows. When the
  landing commit sits on another trunk commit than the checked commit and the
  `recheck` rows did not run, `land` runs each `compile` row on the rebased
  commit before it takes the landing turn. The first row that fails refuses the
  land with the row, its run id and the end of its output. When every row
  passes, the output and the done note name each row it reran or skipped, with
  its scope (`whole`, `narrowed to N suites` or `skipped`) and its reason, and
  say the rest of the check carried over. `land` reads the setting like
  `recheck`, and a value that is not a list of runnable commands refuses the
  land naming `board.land.compile`. This repo sets it to `dev --remote lint` and
  `dev --remote test`.

  A plain `dev --remote test` row among the `compile` rows runs only the suites
  that both the card files and the crossed trunk files reach. The crossed trunk
  files are the files trunk changed between the trunk commit the check sat on
  and the one the landing commit sits on. The rebase kept the patch, so a suite
  that reads only one of the two sets gives on the landing commit what it gave
  at the check or on trunk alone. Only a suite that reads both can change its
  result. `land` picks the suites of each set the way `dev board check` does,
  and a set the suite map cannot place counts as every suite, which leaves the
  suites of the other set. The row is skipped, with a note, when the two sets
  share no suite. It runs whole, never lint alone, when neither set can be
  placed, when either set cannot be read, when the checked base cannot be read,
  or when `[board.check] narrow = false`. The `recheck` rows keep narrowing by
  the card files alone, to cover a changed patch, which can affect any suite
  those files reach.

  This rerun replaces the full `dev --remote test` a lead used to run by hand
  before every land. The suite map places docs pages and the suites that walk a
  folder, as the selection rule above says, and runs the whole row for a file
  it cannot place.
- `[board.land] always` lists commands that `land` runs on the landing commit
  at every land, in the same form as `recheck`. Unset or empty, it runs
  nothing. The other two settings rerun rows only when the patch changed or
  trunk moved, so a check that changed after the run, with trunk unmoved since,
  would reach trunk unrun. A project that must never land behind a template
  release sets `always = ["dev sync --check --strict"]`. `land` runs the rows
  before it takes the landing turn, and again after each new rebase. A row that
  the `recheck` or `compile` rows already ran in the same land, matched by its
  text, does not run twice. The first row that fails refuses the land with the
  row, its run id and the end of its output. The output and the done note name
  the rows that ran. `land` reads the setting like `recheck`, and a value that
  is not a list of runnable commands refuses the land naming
  `board.land.always`.
- In a repo whose `.dev/config.toml` has a `[board]` section, a bare `jj land`
  exits 1 and names `dev board land`.
- `dev board land` sets `DEV_BOARD_LAND=1` for the `jj land` it runs, and
  `jj land --no-card` lands a change that has no card.
- `jj land --undo` and `jj land --dry-run` pass the guard. Neither one lands a
  change, and neither needs a card.

The result:

- A failed `jj land` leaves the card where it is, exits 1 and prints jj's
  output. A failed git push does the same and prints git's output.
- A landing whose done note or move then fails exits 1 and says what to finish
  by hand.
- `jj land` can rewrite the commit through the forge, so after it succeeds
  `land` fetches the remote of record and reads the commit that holds the change
  on trunk by its change id. The `dev-check:` and `dev-review:` records keep the
  commit from before the land.
- The done note reads
  `Landed commit <12 characters> (change <id>) on trunk, run by NAME.` (in git
  `Landed commit <12 characters> on trunk, run by NAME.`) and
  success prints
  `landed <id prefix> at commit <12 characters> and moved it to Done`
  (or Release). Both name the commit on trunk.
- If the fetch or the read fails after the land (which does not undo it), the
  note reads `Landed change <id>, run by NAME. Trunk could not be read after
  the land, so <12 characters> is the commit from before it and may differ from
  the one on trunk.`
- The success line says the same, and the card still moves.

Cleanup:

After the move, `land` deletes the bookmark named for the card, then runs the
removal behind `dev vcs ws rm` on the card's workspace, which is the one it
runs in. That removal moves the folder to the trash under the workspaces root,
so a landed card's workspace stays recoverable for at least one day.
Cleanup never changes the exit code or the card's column.

- A shell left inside the workspace stays in the moved folder under the trash,
  and the output says to run the next command from another folder.
- A move into Done of a card with the no-change label runs the same cleanup
  after the move line. That card never lands, so the move does it. The cleanup
  acts only when the working copy is in a folder named for the card and is the
  card's own workspace, so a move from any other folder, a git main checkout
  included, removes nothing. A workspace with uncommitted changes stays.
- A workspace outside the central root, or one with changes not in a commit,
  stays. The output names it and why.
- A jj workspace whose `@` holds the landed change is moved to a new change on
  trunk before it is removed. A forget or prune that fails keeps the workspace,
  and the output names its path and the first line the command printed.

Following trunk:

- On a board where `[board.land]` has no `deploys = true`, a successful `land`
  then runs `dev vcs follow`, which moves the repo's main checkout onto the new
  trunk, and adds its one line to the output.
- On a board that deploys, `land` does not run it and prints one line that
  names the primary checkout it left and the landed commit. The checkout
  follows at `ship` or at the lead's `dev vcs follow`, never at `land`.
- A project `.dev/commands/vcs/follow.luau` or `follow.sh` replaces the
  built-in for `land` and `ship` alike. `dev help vcs follow` and
  `docs/flags.md` describe the command.
- A caller whose `DEV_AGENT` has a workspace role, such as `implementer`, never
  moves the main checkout. `land` and `ship` then print one line naming the
  landed commit for the lead to follow.
- It never changes the exit code or the card's column.

### turn

`dev board turn CARD [--hold SECONDS] [--wait SECONDS] [--release]` takes the
landing turn for CARD early and keeps it, so `land` lands under it and no other
landing moves trunk meanwhile.

Holding the turn yourself is optional. A first pass takes it only around the
trunk compare and the push, so a runner holds none across the reviews or a
check, and two cards whose checks ran in parallel land one after the other.
After a pass lost to a moved trunk, `land` holds the turn itself.

The command:

- It refuses outside the card's workspace, as `check` does, but `--release`
  works from anywhere.
- It needs `DEV_AGENT` (exit 2 without it).
- It takes the turn as `land` does, but fails fast. It asks once unless
  `--wait` gives seconds to keep asking (a whole number up to 86400), and when
  the turn stays taken it refuses with the sentence the `land` section gives,
  which names the card and says it is rechecking when the holder holds the
  turn for a card.
- A card in Done is refused, except to give a hold back.

The hold:

- A hold is longer than a landing's 900 second lease. `--hold` sets its lease,
  1800 seconds by default and 3600 at most (a whole number, exit 2 otherwise),
  so a long wait fits.
- `check` gives a hold for its card back before it runs, so a hold never spans
  a check.
- The hold is recorded in the `dev-turn:` note with the fence and the lease, so
  a later command finds it from the board alone, on any machine under the same
  `DEV_AGENT`.
- A hold is the live one only when its note names the fence of the card's
  current claim. A record left by a lapsed hold counts as lost, even when the
  same name later took the turn for another card.
- Success prints ``Holding the landing turn for <id prefix> for N seconds.
  Rebase, then run `dev board land <id prefix>`, which lands under it. Run `dev
  board turn <id prefix>` again to renew it, or add `--release` to give it
  back.``
- A hold that lapsed frees the turn to the next asker, so taking it again starts
  a new window.

Renewing:

- Running `turn CARD` again as the holder renews the lease for `--hold` more
  seconds and prints
  `Renewed the landing turn held for <id prefix> for N more seconds.`
- When the renewal succeeds and the note of the new lease fails, `turn` refuses
  with `The hold was renewed but its lease could not be noted.` and takes
  nothing new. The hold stays with its old lease note.
- The hold may be kept without a break for 3600 seconds in all. After that,
  `turn` and `land` refuse, give the turn back and leave the holder to ask
  again.

Giving it back:

- `--release` gives the hold back, writes a `left` note and prints
  `Gave back the landing turn held for <id prefix>.`
- When the caller holds none for the card, it still writes the `left` note,
  which drops a queued ask and creates the `landing turn` card when the board
  has none, and refuses.
- A hold that ran out is cleared and reported as already gone.
- A hold whose note names an older fence than the live claim is not found as a
  hold, but while the caller owns that claim `--release` still frees it under
  its live fence and prints the same line.

Landing under a hold:

- `land CARD` finds a hold taken by the caller for that card and lands under it
  without asking again.
- It renews the lease before `jj land` and gives the turn back once the card
  has landed.
- A refusal leaves the hold in place, with a line that says so, so the runner
  fixes the cause and lands again.
- When the hold ran out or another card took the turn, `land` writes nothing,
  lands nothing and refuses with
  `The landing turn held for <id prefix> ran out or was taken by another.
  <what it saw> Take it again with dev board turn <id prefix>.`, and `turn
  CARD` takes it again. What it saw is one of three sentences: the turn card
  has no live claim, the turn card is claimed by another name, or the note
  holds one fence and the claim fence is another.

### allow

`dev board allow CARD WORD... --reason TEXT` replaces the card's
`runner.allow` field with the JSON array of the words and prints
`set allow <id prefix>, <words>`.

- Only a lead sets the field, whatever the card's claim and history: a name
  whose role is `lead`, or a call with no agent name at a terminal (the owner).
  Any other name, a claimant and a planner included, is refused with
  `Only the lead sets a card's allow field. DEV_AGENT <name> is refused. Ask the
  lead, with the card, the words and the reason.` (exit 1). A planner proposes
  an allowance in a note.
- `--reason TEXT` is required, for a set and for `none`. A missing or blank
  reason is exit 2 and changes nothing. The checks run in this order: the lead,
  the reason, the words, the card, the write.
- Each word is `test-edits` or `ci-edits`, with duplicates dropped. They are the
  guard rails the card lifts.
- It sends `PATCH /api/tasks/{id}` with
  `{"fields":{"runner.allow":["test-edits","ci-edits"]}}`, with the claim's
  fence when this machine holds one. It then posts a decision note,
  `<DEV_AGENT> sets this card's allow field to <words>, reason: <reason>`,
  where an unnamed terminal call reads `the owner` in place of the name.
- `allow CARD none` sends `null` to clear the field and prints
  `cleared allow <id prefix>`. Its note reads
  `<DEV_AGENT> clears this card's allow field, reason: <reason>`.
- When the note fails, the old field is written back and the command fails with
  the note's error.
- No word, any other word, or `none` beside another word is exit 2. An unknown
  card is exit 1.
- A Pomb board without the field is refused before any write with
  ``The board has no runner.allow field. Run `dev board init` to add it.``
  (exit 1).
- It is queued while Pomb is unreachable like `checks`, and the replay writes
  the field and then posts the note, so the replaying name must be a lead too.
- A local board keeps the words in the card's `allow`.

### tests

`dev board tests CARD NAME...` replaces the card's `runner.tests` field with
the names joined by line breaks and prints `set tests <id prefix>, N names`
(`1 name` for one).

- It sends `PATCH /api/tasks/{id}` with `{"fields":{"runner.tests":"a\nb"}}`,
  with the claim's fence when this machine holds one. The field is multiline
  text, and a dispatcher reads one name per line.
- No name, a blank name or a name with a line break is exit 2. An unknown card
  is exit 1.
- A board without the field is refused before any write, naming it (exit 1).
- It is queued while Pomb is unreachable like `checks`.
- A local board keeps the text in the card's `tests`.

### paths

`dev board paths CARD PATH...` is the same as `tests`, for the `runner.files`
field. It prints `set files <id prefix>, N names` (`1 name` for one).

`dev board paths CARD --add PATH... --reason TEXT` appends the paths and keeps
the ones already listed. It skips a path the card already holds and prints
`added files <id prefix>, N names`, or `files <id prefix> already hold those
names` when none is new. It posts a status note naming the added paths and the
reason.

- Only appending is open to the claimant while the claim holds. The list feeds
  only the overlap warning that `take` prints, so a path the plan missed can be
  recorded. A replace without `--add` keeps the claim guard, and so does
  `tests`.
- `--add` without `--reason`, and `--reason` without `--add`, is exit 2.

After either form writes, `paths` reads the board once (`Backend:cards()`) and
warns about each open card, a card in a done column never counting, whose
`files` field lists a path that equals or contains one of the recorded paths,
or sits under it. The line reads `Card <id prefix> in <column> is open and
lists <theirs>, which overlaps <mine>.` The paths `README.md`, `CLAUDE.md` and
`AGENTS.md` (at any depth) and every path under `docs/` are left out. The
shared-file rule never counts them. The write has gone through and the exit
code stays 0. `add` has no files flag, so it prints no such line.

### outcome

`dev board outcome CARD TEXT` appends a Done when outcome to an existing card.
The other forms change one by its number N.

N counts from 1 in the order `show` prints the outcomes, which come from the
subtasks `/export-data` carries (`id`, `name`, `done`). An N that is not a whole
number of 1 or more is exit 2, and one past the last outcome is exit 1 naming
how many the card has.

The other forms:

```
dev board outcome CARD --rename N TEXT --reason TEXT
dev board outcome CARD --tick N
dev board outcome CARD --untick N
dev board outcome CARD --delete N --reason TEXT
dev board outcome CARD --convert
```

The forms:

- The append sends `POST /api/tasks/{id}/subtasks` with `name` and prints
  `outcome <id prefix> N added`, with N the new outcome's place.
- `--rename` rewords the Nth and posts one decision note with the old text, the
  new text and the reason. On a ticked outcome the same `PATCH` sends
  `done: false`, so the tick is cleared. A missing or empty `--reason` is
  exit 2 and writes nothing.
- `--tick` and `--untick` set it done or clear it (`PATCH` on
  `/api/tasks/{id}/subtasks/{sub_id}` with `name` or `done`).
- The output is `outcome <id prefix> N reworded`, `ticked by NAME` or
  `unticked`. A tick of the last open outcome of a card in Review moves it to
  Verify and adds the line `moved <id prefix> to Verify`.
- `--delete` removes the Nth outcome, and only the lead runs it. Its rules are
  under `outcome CARD --delete` in Columns, cards and sizes.
- `--convert` moves a v1 `## Done when` checklist into outcomes. It takes no
  other word (exit 2).

The text:

- The words after the card, or after N, are the text. It must not be blank
  (exit 2).
- The text gets the prose warnings.

Ticking:

- A tick on a claimed card needs `--as NAME` (or `DEV_AGENT`) for someone other
  than the claimant.
- The reviewer or verifier ticks, and a card moves to Done only once every
  outcome is ticked (see `move`).

Converting:

- `--convert` appends one outcome per `- [ ]` or `- [x]` item in order, ticks
  the ticked ones, and only after every append and tick succeeded rewrites the
  description (`edit`) without that heading and those items. It prints
  `outcome <id prefix> converted N outcomes`.
- A card that already has outcomes prints
  `Outcomes of card <id prefix> are left alone. It already has outcomes.`
- A card with no checklist prints
  `Outcomes of card <id prefix> are left alone. It has no Done when checklist.`
- Both are exit 0 with nothing changed, so a second run changes nothing.
- A failure part way leaves the appended outcomes and the old description. The
  card then counts as converted until its outcomes are fixed by hand.

Writes and queueing:

- Every form sends the owner fence as `If-Owner-Fence` when this machine holds
  one.
- dev never calls Pomb's reorder subtasks, which is admin-only.
- A local board keeps the same rows in the card's `outcomes`, refusing a stale
  fence as the other writes do.
- The append, `--rename`, `--untick` and a `--tick` with no name are queued
  while Pomb is unreachable. A timeout or gateway error queues only `--tick`
  and `--untick`, which are safe to apply twice.
- `--convert`, `--delete` and a `--tick` with a name are never queued. The
  append and `--convert` are not safe to apply twice (N is read from the live
  card at replay time), and a named tick names the commit of the working copy
  it ran in, which a replay from another folder would get wrong. Pomb being
  unreachable is exit 1 for them.

### ship

`ship [--rev REV] [-- CMD...]` ships the Release batch. It runs the
release commands, then moves each shipped card from Release to Done.

The commands:

- The command after `--` runs once, for example
  `ship -- dev release --batch 12 --summary TEXT`.
- With no command, each row of the `checks` list under `[board.release]` runs
  once.
- Every command is a plain command run from the pinned workspace, described
  under The revision.
- With no command and no `checks` key under `[board.release]`, `ship` exits 2
  and names `[board.release]`.
- With no command and a `checks` key that is malformed, `ship` exits 1 and
  runs nothing. A malformed key is one of:
  - an empty list
  - a value that is not a list
  - a row that is not a string, or that is not a plain command

The revision:

- REV is a jj revset that names one commit, and it defaults to trunk. In a git
  project REV is a git revision, and the default is the fetched remote trunk.
- When REV cannot be read, `ship` runs nothing and moves no card.
- `ship` makes a workspace pinned at the commit REV names (a jj workspace, or
  a detached git worktree), runs every command in it and removes it when the
  last one ends. So every row, `dev --remote lint` and `dev --remote test`
  included, reads that commit and never the checkout, which may move to
  another revision or hold changes while the rows run.
- Each command gets `DEV_SHIP_REV` set to that commit's full id.
  `dev release tag --expect` tags it when it is given no revision, so the tag
  lands on the shipped commit.
- A workspace that holds changes after the rows is left in place, and `ship`
  names it in its output.
- `ship` also removes the workspace when a row raises and when an interrupt
  stops the rows. An interrupt that lands during the removal itself makes `ship`
  finish it once more: it removes the folder when it is still there, and
  drops the record of a workspace whose folder is already in the trash. It
  then ends as interrupted. When that second try is refused or raises, `ship`
  writes `The workspace NAME was left at PATH: REASON.` to standard error.
- When the workspace cannot be made, `ship` runs nothing and moves no card.

The trigger check:

- Before it makes the workspace, `ship` reads each trigger pipeline's newest
  run at or before the commit REV names. A trigger pipeline is one that ci
  starts on a trunk move or nightly, which `ci run --list --all --json` shows
  in each pipeline's `on` table. A run counts as at or before the commit when
  the commit holds the run's commit.
- When one of those runs failed, `ship` exits 1 before any row runs and moves
  no card. It names each red run, its pipeline, its short sha and the red card
  that `dev board status` filed for it, or says there is no red card yet.
- A trigger pipeline with no run at or before the commit does not block the
  ship, and neither does a green or interrupted one.
- A run whose failed jobs all failed at placement is skipped, as the trunk
  verdict describes, and the newest older run that ran counts in its place. A
  pipeline with no such run does not block the ship. `ship` prints a line on
  standard error for each skipped run, naming its pipeline, id and cause.
- When ci cannot be reached or its output cannot be read, `ship` prints one
  line saying so and goes on.

The release pipeline:

- The `pipeline` key under `[board.release]` names a ci pipeline. With the key
  set and no command after `--`, `ship` runs it once every row has passed,
  and pushes the tag only after the run passed and its artifacts were pulled.
- The tag is the last line a row printed that reads `vMAJOR.MINOR.PATCH`,
  which `dev release tag --next` prints without pushing anything. When no row
  printed one, `ship` exits 1, publishes nothing and moves no card.
- `ci` has no tag event, so `ship` starts the pipeline by name with
  `ci -C WORKSPACE run NAME --tree local --follow --priority -- TAG`, where
  WORKSPACE is the pinned workspace at the shipped commit. The run uploads that
  workspace's tree, never the project root's, and needs no pushed tag. The
  pipeline reads the tag from
  `ci.args`, builds the release binary on each platform with it, tests it and
  saves each binary as the artifact `dev-TAG-TRIPLE`. The run is bounded by
  the row limit, `board.check.seconds`. The run's `DEV_AGENT` label
  is the caller's, else `BOARD/release`.
- When every job passed, `ship` reads the run's artifacts with
  `ci ps RUN --json`, pulls each `dev-TAG-TRIPLE` one into a temporary folder
  with `ci cp RUN:PATH DIR`, pushes the tag with
  `dev release tag --expect TAG` from the pinned workspace with
  `DEV_SHIP_REV` set to the pinned commit, and runs
  `dev release publish TAG --dir DIR` there, with the `gh` login of the
  machine `ship` runs on. So the tag names the commit the pipeline built, the
  published binaries are the ones it tested, and no ci job publishes or holds
  a secret.
- `dev release publish` waits for GitHub to hold the tag before it creates the
  release. Gerrit replicates the tag a few minutes after the push. It
  looks every few seconds for up to 300 seconds, under the 600 seconds `ship`
  allows the publish. When the time runs out it exits 1 and names the tag and
  the rerun command. When the publish fails, `ship` names the ci run and
  prints `ci cp RUN:PATH DIR` for each artifact and
  `dev release publish TAG --dir DIR`, which finish the release by hand. Never
  rerun `ship` for that tag, which is already pushed.
- `--expect TAG` pushes only while TAG is still the next patch tag. When it is
  not, or the push is refused, `ship` exits 1, publishes nothing and moves no
  card.
- When the run fails, times out or saves no artifact, `ship` exits 1, names the
  run and the tag, publishes nothing and moves no card. No tag was pushed, so
  the next ship reuses the same one. Only a `gh` failure after the push leaves
  a tag with no release. A published release is never deleted or
  overwritten, and that fix goes out with the next tag.
- After a publish, `ship` prints the tag and the run id, and each moved card's
  `done` note adds `Released TAG from ci run RUN.`.
- A key that is not a non-empty string makes `ship` exit 1 before any row runs.

A failed command:

- `ship` moves no card and prints the last lines of the failing row, then a
  suspect list. The list names the landed cards that touched each failing test
  file, which are the files on the row's `FAIL PATH` lines.
- A card counts when its landed commit touched the test file, a Lua file the
  test loads through `require`, directly or through another file, or a repo
  file the test names in a quoted string. A quoted string counts as the file
  itself, with no further traversal, and a path that does not exist is
  ignored. Only cards that would have shipped are listed.
- `require` is followed under the folder prefixes of the
  `board.ship.source_roots` key, a list such as `["luau/", "lua/"]` in the
  project or user config. A dotted `dev.x.y` name resolves to `dev/x/y.lua`
  or `dev/x/y/init.lua`, and an `@dev/x/y` name to `dev/x/y.luau` or
  `dev/x/y/init.luau`, under each prefix. The key has no default, so with no
  key no `require` is followed and only the test file itself and its quoted
  names count.
- When no card in the batch touched a failing file, the list says so. When the
  row printed no `FAIL` line, it says that instead.
- A refused tag push has no failing test to name, so a `dev release` row,
  whose first word after `dev` and its global flags is `release`, prints its
  own output and no suspect list.
- When a batch of two or more cards matches in full, the list says so and names
  no suspect, so no card is noted or reverted on that evidence.
- The first red ship writes a `Ship went red` note on each named card, with the
  time and the failing cases, the `not ok - NAME` lines under each failing
  file, or the file's path when it printed none. A card keeps that note until
  its next land note.
- A later red ship reverts a named card whose first red note on one of the same
  cases is at least `revert_after` seconds old, the `[board.release]` key that
  defaults to 3600. A red on other cases is noted afresh and reverts nothing.
  The lead runs it again from a workspace at trunk. `jj revert` or `git revert`
  puts the landed commit's reverse on trunk's side of the working copy, and the
  card stays in Release with its outcomes ticked and a note.
- Suspects revert newest landed first. A revert that conflicts with a later
  change stays out, and the line for that card says so.
- The lead lands the revert commit before the next ship, with
  `jj land --no-card` in a jj project and `dev push` in a git project.
- A later ship keeps a reverted card in Release while the shipped revision holds
  no commit whose description reads `This reverts commit` and the landed commit.
  Once it does, that ship unticks the outcomes and moves the card to Ready,
  never to Done. A card that lands again starts over.

The move:

- It happens only when every command passes.
- A card moves to Done when all its outcomes are ticked and its landed commit
  is an ancestor of REV.
- Each moved card gets a `done` note that names REV and its commit
  (`Shipped in trunk, commit <12 characters>.`).
- The landed commit comes from the card's newest land note, in either form:
  `Landed commit <commit> (change <id>) on trunk` from `dev board land`, or
  `landed <commit> on <remote>/main` from the land command Pomb ships.

The cards left in Release:

- `ship` lists each one with its reason: an outcome is not ticked, the card has
  no readable landed commit, or its landed commit is not in REV.
- A card whose move fails stays in Release, is listed, and makes `ship` exit
  1.
- A card whose move succeeds but whose note fails stays in Done with no `done`
  note. `ship` lists it under `These cards moved to Done with no done note.
  Write each note by hand:` and exits 1.
- Neither write is queued.

A failing command:

- When a command fails or times out, `ship` stops at it and moves no card.
- It prints the command and its output tail, and exits 1.

Following the shipped commit:

- After every command passes, `ship` runs `dev vcs follow` and adds its one
  line to the output, whether or not each card moved.
- The main checkout lands on the commit `ship` tested, `--rev` or not, and not
  on trunk, which may hold landed cards the ship never tested. `ship` passes the
  commit in `DEV_FOLLOW_REV`, and `FOLDER is on COMMIT.` names it.
- A project `.dev/commands/vcs/follow.luau` or `follow.sh` replaces the
  built-in and reads `DEV_FOLLOW_REV`. When a command fails, `ship` runs
  neither.
- The line never changes the exit code.

Changed templates:

- Repos that sync templates from a shared repo copy them, so a change to one
  makes the sync check fail in each of them until they sync. The
  `update.templates` setting in `.dev/config.toml` lists their path prefixes.
- After the moves, `ship` reads the files the landed commits of the shipped
  cards touched. When any starts with an `update.templates` prefix, it prints
  `The dev sync templates changed. Synced repos run dev sync:` and one indented
  path per template.
- A batch that changed no template prints no such line, and a project with no
  `update.templates` setting never does.

### size

`dev board size CARD S` sets the card's colour and prints
`sized <id prefix> <S>`.

The sizes:

- `1` is yellow, `2` is green, `3` is blue, `3+` is red and `unsized` is white.
- Any other size word is exit 2 naming the five.
- `unsized` on a card outside Icebox is exit 1 with
  `Card <id prefix> is outside Icebox and keeps a size. Move it to Icebox
  first.`

The write:

- It is `PATCH /api/tasks/{id}` with `color_id`, sending the claim's fence when
  this machine holds one.
- The colour id comes from the palette (`/colors`) by its `value`, never its
  label.
- A board without the colour is `Board unavailable: The board has no <colour>
  colour.` (exit 1).

### time

`dev board time CARD MINUTES --as ROLE [--note TEXT]` logs MINUTES of work in
ROLE on the card and prints `logged <minutes> minutes as <role> on <id
prefix>`.

The arguments:

- MINUTES is a whole number from 1 to 1440, and anything else is exit 2.
- `--as` is required and names the role, such as `planner`, `implementer` or
  `reviewer`. A missing or blank role is exit 2.
- `--note` is stored with the entry.

The write:

- It is `POST /api/tasks/{id}/time` with `minutes`, `role` and `note`. Pomb
  groups its time reports by the role.
- A local board refuses with `A local board holds no time entries. Log time on
  a Pomb board.` (exit 1).

`dev board time --day YYYY-MM-DD` counts the entries the board's account
logged on one UTC day, to show how close the account is to Pomb's daily entry
cap. It reads `GET /api/timer/log` filtered to the board and prints no entry
contents:

```
2026-11-24: 412 entries
by length:
  1 minute or less: 300
  2 to 9 minutes: 80
  10 minutes or more: 32
by role:
  implementer: 200
  reviewer: 150
  none: 62
```

- The day must be a real date, and a card, minutes, `--as` or `--note` beside
  it is exit 2.
- The roles are listed by count, largest first, and an entry logged with no
  role counts under `none`.
- A local board refuses with `A local board holds no time entries. Read them
  on a Pomb board.` (exit 1).

`dev board time start CARD --as ROLE` starts a clock on this machine and
prints `started the <role> clock on <id prefix>`. dev keeps the card, the role
and the start time in a `<card>.clock` file beside the claim state. Models
cannot measure elapsed time, so the clock is dev's.

`dev board time stop CARD [--note TEXT]` logs the stretch and removes the
clock. It logs the elapsed time as whole minutes, rounded and held within 1 to
1440, under the role the clock started with, and prints the same `logged` line
as the plain form. A stretch under a minute logs no entry, to keep Pomb's
daily entry cap for real work. It still removes the clock and prints
`logged nothing as <role> on <id prefix>, under a minute`. `stop` takes no
`--as`.

The refusals, all exit 1 unless stated:

- `start` on a `needs:human` card.
- `start` on a card with a running clock.
- `start` with no `--as` or a blank one is exit 2.
- `stop` on a card with no running clock.
- A refused log keeps the clock running.

The claim drives the clock by column, so an agent never calls `time start` for
it. A take and a move or a release by the claim's holder follow one rule:

- The running clock is logged and removed, and the new column starts the next
  one. A release of the claim, or a move into Release or Done, only logs.
  A move that releases the claim, such as the move into Review, still starts
  the new column's clock, since the runner keeps working the card there. A
  take or a move into the column whose role already runs keeps that clock.
- The role comes from the column: Icebox `scoper`, Backlog `planner`, In
  Progress `implementer`, Review `reviewer` and Blocked `lead`. Ready and
  Verify take the middle word of the claimant's name `repo/role/card`, and
  every other column counts no time.
- A log the board refuses drops the clock and prints a warning, so no card keeps
  a stale clock. A dropped stretch of a minute or more also leaves a status
  note on the card naming the role, the lost minutes and the refusal.
  A local board holds no time entries and runs no clock.

A clock never outlives its work. The keep-alive loop writes the time of each
renewal beside the claim in `<card>.beat`, and `dev board stale` stops every
clock that outlived its work:

- A claim that went quiet for longer than its lease, or that is gone, stops the
  clock at its last renewal, or at the clock's start when none came.
- A clock with no claim stops at twice the card's size: 50 minutes for 1
  Pomodoro, 100 for 2 and 150 for anything else.

The stop logs the stretch under the clock's role. `dev board stale` then lists
each clock still running under `clocks running:`, with its card, role and
minutes.

### note

`dev board note CARD [--board B] [--kind K] [--as ROLE] TEXT` adds a comment
and prints `noted <id prefix>`. CARD may be `BOARD:PREFIX` in place of
`--board`. `outcome` refuses a `BOARD:PREFIX` card with a message that names
the board.

The text:

- The words after the card, minus the options, are joined with spaces.
- Any other word is text, one starting with `-` included.
- `--file PATH` reads the text from a file in place of the words, so the note
  needs no word on the command line. The file's text is posted as it stands,
  newlines, backticks, quotes and backslashes included, with the blank lines at
  its end dropped. It takes no other text, and a missing or empty file is
  exit 2.
- The rules for a note still apply to the text from a file: a reserved prefix
  is exit 1, and a note that is mostly ids, hashes and paths is exit 2.
- A queued note holds the file's text and not its path, so the file may change
  or go before the queue replays.

The options:

- `--kind` is `decision`, `blocked`, `status` or `done` in any case, sent
  lowercase as the comment's `kind`. With no `--kind` the comment has kind
  `agent`.
- Any other kind is exit 2. `question` is refused too, and the message names
  `dev board ask`.
- `--as ROLE` is free text, trimmed, sent as the comment's `author` label. With
  no `--as`, Pomb's default stays.
- An empty, over-long or control-character `--as` is exit 2. Pomb allows 80
  characters.
- `--board B`, right after `CARD`, comments on the card on the Pomb board named
  `B` from any repo, looked up as `add --board` looks it up.
- A local board refuses `--board` (exit 1).

Where it shows:

- A local board stores the kind and the label on the comment.
- `show` and `notes` print them.
- A queued note keeps both options in its arguments.
- `--edit` replaces only the body, so the kind and the label stay.

### note --edit and note --delete

`dev board note CARD --edit COMMENT TEXT` replaces the body of one of the
agent's own comments. `dev board note CARD --delete COMMENT` deletes it. Each
prints `edited` or `deleted` with the card's and the comment's id prefixes.
`--board B` goes with either flag and acts on the card of that Pomb board, as
`BOARD:PREFIX` in place of the card does.

The calls:

- The edit is `PATCH /api/tasks/{id}/comments/{comment_id}` and the delete is
  `DELETE` on the same path.
- `COMMENT` is an id prefix from `notes`, 8 hex characters or more and unique
  on the card, else exit 1.
- A missing text, a missing comment or an extra word is exit 2.
- `--file PATH` gives the new text with `--edit`, as it gives the text of a new
  note.

Whose comment:

- Pomb lets a work or provision token change only a comment that same token
  wrote.
- It answers 403 for any other comment and for one written before Pomb 0.5.7.
- dev prints that as `That comment is not yours to change.` (exit 1).

### diff

`dev board diff CARD [--from REV] [--stat] [PATH...]` prints the diff of the
card's change, read from the card's workspace. Run it from any folder of the
project, the primary checkout included. The command reads the workspace and
never the primary checkout.

The workspace:

- It is the folder named for the card under the workspaces folder, the one
  `take` made.
- A card with no workspace is exit 1, and the message names
  `dev vcs ws new CARD`.

The paths:

- Each `PATH` is read from the workspace root, whatever the folder dev runs in.
  A quote, a backslash and a glob character in it are literal.
- In jj dev wraps each path as `land` does, as `root:"PATH"` with the quote and
  the backslash escaped. In git it passes the paths after a double dash as
  literal pathspecs from the top of the worktree.

The options:

- With no option it prints the change's own diff, the working-copy commit in
  jj and `HEAD` in git.
- `--stat` prints the file list and the counts alone.
- `--from REV` prints the interdiff from the earlier commit REV to the change
  as it stands, which shows what a fix changed since a review. In jj it refuses
  a commit of another change (exit 1). In git a change has no id, so it takes
  any commit, prints the plain diff from it to `HEAD` and says on standard
  error that it does not check the change.

### move

`dev board move CARD COLUMN [--lane L] [--max-size N] [--to-board NAME]
[--wait SECONDS] [--no-change [--reason TEXT]] [--landed-with CARD]
[--source TEXT]` moves the card to the top of the column and prints
`moved <id prefix> to <column>`. CARD may be `BOARD:PREFIX` for a card of
another board of the same Pomb server, and the move acts on that board.

- The card keeps its swimlane. `--lane L` moves it to that lane too, and puts it
  at the top of the column in that lane. Pomb counts a position within one
  column and lane, so `order` takes cards of one lane only.

`--to-board NAME` moves the card to a column of the Pomb board NAME and prints
`moved <id prefix> to <column> on board NAME`. `--board` already names the board
the card sits on, so it cannot carry this. Pomb keeps the card's comments,
subtasks, links and time, and keeps a custom field only when NAME defines the
same key.

- COLUMN is read as a column name of NAME, with no stage rule of the card's own
  board. The flag takes no `--lane`, `--wait`, `--max-size` or `--reason`, which
  exit 2.
- dev posts the single move route and sends the claim fence when the card has
  one.
- Before any write, dev reads the palette and the field keys of both boards.
  It refuses with exit 1 and no write when NAME has a colour or label the
  card's board lacks or the other way round, naming each one, when NAME lacks a
  field key of the card's board, naming each key, when NAME has no such column,
  and when the column is a Done column and the card is not already in its own
  board's Done column, since the move would skip the outcome check. A card that
  is already Done moves to a Done column of NAME and stays closed, with its
  outcomes and comments intact.
- A local board refuses the flag with a message that names Pomb.

The roadmap board:

- A lead moves a card into the roadmap Backlog, or inside it, or into Done,
  only with `--source TEXT`, the owner's words. dev posts TEXT as a decision
  note on the card after the move. Without it the move is refused (exit 1) in
  one sentence that names the board and the flag. Any other move of a lead is
  refused, as an agent's is.
- Every other agent moves a card onto the roadmap board only into its Icebox,
  with `--to-board`, and moves no card that is already on it.
- A person at a terminal moves with no rule, and `--source` still posts its
  note. On a board that is not the roadmap board `--source` is a usage error
  (exit 2).

A full column:

- A move refused for a limit, by dev's own check or by Pomb's 409
  `wip_limit_reached`, exits 3 and prints the refusal that names the column,
  its cards and its limit (see the limits below).
- `--wait` is a whole number of seconds up to 86400 and is off by default. With
  it, the move tries again until room frees, after a pause that grows from 5 to
  30 seconds, and gives up at the bound with exit 3 and the last refusal. A
  usage error is exit 2.
- `dev board wait` has no event for a column freeing, so the wait polls the
  move. Each try repeats every check, and a try that takes the claim gives it
  back when Pomb refuses.

The output:

- A move into In Progress that takes the claim adds a blank line and the card
  as `show CARD` prints it.
- When that read fails, the same stderr warning as `take` appears.

The claim:

- When the card has a claim taken by `take`, the move sends its fence as
  `If-Owner-Fence`.
- For any column but In Progress or Blocked, the move also stops the keep-alive
  loop and forgets the claim. Once the move has succeeded, it releases the
  claim on the backend with its fence.
- A refused release prints `Moved, but the claim was not released.
  <reason>` on stderr, and the move still succeeds.
- A move into In Progress of a card nobody holds, on a machine with no claim on
  it, takes the claim first as `take` does, with `DEV_AGENT` as the name. An
  epic is included.
- A name that is not `repo/role[/card]` is exit 2.
- The move releases that claim again when it fails.
- A move out of In Progress of a card whose claim lapsed, as during a long ci
  wait, takes the claim again before the move when the caller is the
  last claimant, the name in the card's newest `dev-claim:` record. The
  note rule still applies first. Any other name moving the card to Review is
  refused with `The claim of NAME lapsed.`, NAME the last claimant, and the
  `dev board take CARD` command. A card another claimant holds is not touched.

The refusals run in this order:

- When the column is Review, Verify, Release or not a column at all, the stage
  check runs before the card is read. A board that still has an In Review
  column and lacks a stage column fails with
  ``The board has an In Review column and no <name> column. Run `dev board
  init` to move the board to the stage columns.``
  (exit 1).
- After the card is read, `move` refuses a card labelled `needs:human` that
  moves to a different column.
- The Ready, planning, Done and epic rules follow, each described below.
- A move into Release or Done reads the working-copy commit and refuses with
  every problem `land` would name for the card's check record, its code and
  style reviews, its unticked outcomes and its ticks at another patch than the
  commit (exit 1). A card already in Release,
  an epic, a card with the trunk-blocker label, a discard and the move `land`
  makes itself skip it, and so does a project with no jj or git checkout. So
  does a move into Done of a card with the no-change label, a spike or a
  check-only card that ships no change, which still needs every outcome ticked.
  A no-change card whose newest check record, not a `--expect-fail` one, holds
  a failed row is refused (exit 1), naming each failed row and its run id. The
  record is not matched to a commit, and a card with no record is not refused.
  A discard skips that rule.
  So does a move into Release or Done of a card whose newest land note names a
  commit that trunk holds, from a workspace with any working copy, though it
  still needs every outcome ticked. That rule trusts the land note, which comes
  only from `dev board land` or `dev board move --landed-with` (and the note
  Pomb writes when a change lands there), so a card reopened with new work needs
  a newer land note or a fresh proof. `dev board note` refuses a body that
  starts the way a land note does, in any case and after leading space, so a
  hand note cannot stand in for one. A card the
  rules above do not skip and whose change trunk does not hold is refused
  with ``Its change is not on trunk. Run `dev board land <id prefix>` first.``
  even when its check and reviews are recorded. A card with no land note and
  no check record at a commit also hears the no-change route and the
  `--landed-with` route, the two sentences of the empty working copy refusal,
  which name `dev board label` and `dev board move` for the card. The board
  API's `move_to`
  proves the card too, and a `move_to` given a state skips that sentence. It
  runs inside the land. A jj project's land has an empty working
  copy after its merge, so it reads `workspace:state()` before the merge and
  passes it to `move_to`, `move_to_release` or `move_to_done`.
- A move into Done of a card with the no-change label, made from the card's own
  workspace, removes that workspace the way the land cleanup does, and prints
  its lines after the move line. A move from any other folder removes nothing.
  The move writes the done note `Closed with no change, run by NAME. The card
  carries the no-change label.` too, NAME the `DEV_AGENT` value, as the land
  note names it. Without `DEV_AGENT` the clause is left out. The note ends
  `Reason: TEXT` when `--reason` was given, and the queued note carries the
  same text.
- A card that lands nothing closes by one of two routes: `dev board label CARD
  +no-change`, then the move into Done, or `dev board move CARD done
  --no-change`. The flag takes the no-change route for a card that lacks the
  label: the same guards run, the card moves into Done first, then the move
  writes the label and the done note. That order matters for a Pomb task at
  its size cap, which Pomb lets grow only once it sits in a done column. A
  label that fails after the move warns and skips the note, and one that fails
  because Pomb is unreachable queues the label and the note for `dev board
  sync`. A refused label leaves the workspace in place. A move into Release or
  Done of a card without the label whose working copy is empty is refused with
  ``The working-copy commit is empty. There is no change to land.`` followed by
  a sentence that names the label route and one that names
  `dev board move ID COLUMN --landed-with OTHER`, COLUMN the column the move
  named.
- `--reason TEXT` goes with `--no-change` only, and records work done outside
  the repo. It is exit 2, with nothing written, without `--no-change`, with
  `--to-board` or with blank text. For an Icebox card it lifts the v4 heading
  and outcome rules of the planned-card rule below, and keeps the size rule.
  Every other guard of the close still runs: unticked outcomes, unlanded work
  in the card's workspace, a failed check row and the `needs:human` refusal.
- A card whose change sits in another card's landed commit is not a no-change
  card, and `dev board move CARD release --landed-with OTHER` (or `done`)
  closes it. Choose the no-change route when the card changed nothing, and
  `--landed-with` when its change shipped in another card's commit.
  `land` moves only the card it ran for, so the
  second card of a shared commit has an empty working copy and no land note.
  The flag takes the commit from OTHER's newest land note and refuses, exit 1
  and nothing written, unless OTHER is another card in Release or Done and
  trunk holds that commit. It refuses the same way when the card's own newest
  land note names a commit that OTHER's commit does not hold. The gate column
  check of a move into Done reads OTHER's commit. It skips the proof of the
  working copy, which the empty copy cannot give, and the card still needs
  every outcome ticked. After the move it writes the done note `Landed commit
  <commit> on trunk, in the commit of card <OTHER>, run by <NAME>.`, NAME the
  `DEV_AGENT` value, left out when `DEV_AGENT` is unset. `ship` reads it like
  a land note, so the card ships with the release that carries OTHER's
  commit. The flag goes with a move into Release or Done only, and not with
  `--no-change` or `--to-board`, which exit 2.
- A move into Review is refused unless the card is in In Progress under a claim
  or comes back from Verify, and a move into Verify is always refused. A card
  outside Review reads ``Card <id prefix> cannot move to <column> from
  <column>. It must pass <column> first.`` and names In Progress under a claim
  or Review (exit 1). A card in Review reads ``... cannot move to Verify from
  Review. The verifier's tick of its last open outcome moves it there.``
  (exit 1). A move to the column the card is already in passes. `dev board
  outcome CARD --tick N` moves a card in Review to Verify
  when the tick leaves no outcome open, and prints `moved <id prefix> to
  Verify` on a second line.
- A card leaving In Progress for Review, Ready or Blocked with a claimant and
  no note from that claimant after the claim is refused with
  ``Card <id prefix> has no note from its claimant NAME since the claim. It
  looked for a later note by the poster of the claim record (RECORD posted by
  TOKEN) and counted only that token's notes. It cannot leave In Progress. Note
  what you built, tried and learned first with `dev board note <id prefix>
  TEXT`.``
  (exit 1).
- None of these refusals is queued.

A move into Ready:

- A card that is white, has no colour or is red (more than 3 Pomodori) is
  refused before the backend is called, on both backends, so a card is sized in
  planning and red never reaches Ready.
- The refusal reads
  ``Card <id prefix> has no size. It cannot enter Ready. Size it with `dev board
  size CARD 1`, `2` or `3`.``,
  or for red
  ``Card <id prefix> is red, more than 3 Pomodori. Split it, since a red card
  cannot enter Ready. Size it with `dev board size CARD 1`, `2` or `3`.``
  (exit 1).
- A card whose description lacks one of the three v4 headings or text under
  one, or that has no 3 to 7 outcomes (subtasks), is refused the same way,
  before the backend is called. A `## Done when` checklist in the description
  does not count.
- The refusal reads
  ``Card <id prefix> is not in card format v4 and cannot enter Ready. It lacks
  <what>. Add outcomes with `dev board outcome` and fix the description with
  `dev board edit`.``
  (exit 1, on both backends, size checked first).
- `dev.board.missing(description, outcomes)` lists what is missing.
- A card with no checks row and no children is refused after those, before the
  backend is called.
- That refusal reads
  ``Card <id prefix> has no checks row and cannot enter Ready. Give it one with
  `dev board checks CARD CMD`.``,
  or on a Pomb board with no checks field
  ``The board has no checks field. Run `dev board init` to add it.`` (exit 1,
  on both backends, which `checks_field` tells apart).
- A local board always has the checks field.
- A card with no children that lacks a row listed in `board.lint.required` is
  refused after the checks row, with
  ``Card <id prefix> lacks the required row ROW and cannot enter Ready. Add it
  with `dev board checks CARD CMD...`.`` (exit 1, on both backends). A
  `required` that is not a list of commands is exit 1 too.
- A card with no children that holds no row equal to a row listed in
  `board.lint.bare_rows` is refused next, with
  ``Card <id prefix> lacks the bare row ROW and cannot enter Ready. A named row
  such as `ROW -- FILE` does not count. Add it with `dev board checks CARD
  CMD...`.`` (exit 1, on both backends). A `bare_rows` that is not a list of
  commands is exit 1 too.
- An outcome that ends with neither `(check: ROW)` naming part of a checks row
  nor `(reviewer judgement)` is refused after the checks row, and the refusal
  names each such outcome (exit 1). An epic is not asked.
- A prose outcome is the usual one to mark `(reviewer judgement)`. The
  verifier ticks the reviewer judgement outcome after it reads the diff against
  the outcome.
- A judged outcome can land on prose alone, so a card with more than one
  outcome that ends with `(reviewer judgement)` is refused next. The refusal
  names those outcomes and asks that all but one end with `(check: ROW)` (exit
  1, and exit 2 on `add`). A card labelled `no-change`, `trunk-blocker` or
  `run` is exempt. `dev board lint` does not check it, so a locked card that
  holds two stays green.
- A card with children is an epic (`kind` epic or `children_total` on Pomb,
  `parent` links on a local board). It enters Ready under the same rules as any
  card, except that it needs no checks row, as its children carry the checks.
- A move into In Progress of a card that sits in Icebox, Backlog or Ready is
  held to the checks row rule too, with the same words. `take` holds such a
  card to the whole Ready rule, size included, except that a name whose role
  segment is `planner` or `scoper` takes an Icebox or Backlog card unplanned.
- A move into any other column, Icebox included, is never checked for the Ready
  rules.

A move into any column but Icebox or Ready:

- A card with no size, a description that lacks a v4 heading or text under
  Problem, with an empty Change or Out of scope section or a `Change:` or
  `Out of scope:` line under Problem, or no outcome is refused before the
  backend is called. A discard skips the empty section and the line.
- The refusal reads
  ``Card <id prefix> is not planned and cannot enter <column>. It lacks <what>.
  Fix it with `dev board size`, `dev board edit` and `dev board outcome`.``
  (exit 1, on both backends, `dev.board.unplanned`).
- An unsized card with children is told only `a size` and never the missing
  outcomes, which the refusal names once the card is sized.
- A `discard` is refused the same way for a missing size or heading, with no
  outcome needed, except an unplanned Icebox card given a `--reason`.
- A move into Done of an Icebox card with `--no-change --reason TEXT` asks only
  for a size. It needs no v4 heading and no outcome. A Backlog card, or any
  card in another column, is held to the whole rule even with `--reason`. When
  the same close of an Icebox card has no `--reason` and lacks more than the
  size, the refusal adds ``A no-change close of a sized card needs only
  `--no-change --reason TEXT`.``

A move into Done (`move CARD done`):

- It is refused once the card is read, before the move is sent, while the card
  has an unticked outcome.
- The refusal reads
  ``Card <id prefix> cannot move to Done. N of M outcomes are unticked (1.
  text, 2. text). The reviewer ticks them with `dev board outcome CARD --tick N
  --as NAME`, or `dev board discard CARD` drops it.``
  (exit 1, on both backends, each open outcome numbered as `show` numbers it).
  Both refusals name the board's own Done column, so a board that renames
  Done reads `cannot move to Shipped`.
- Outcomes that Pomb sent in a form dev cannot read refuse the move the same
  way. That is a `subtasks` that is not a list, or an entry without a string
  name.
- That refusal reads
  `Card <id prefix> cannot move to Done. Its outcomes cannot be read from Pomb.
  They cannot be checked.`
- A move to Ready refuses a card with outcomes dev cannot read the same way,
  naming Ready, and never reports its outcomes as missing.
- A card with no outcomes, or with all of them ticked, moves as before.
- A move to Done that Pomb could not answer for is not queued.

An epic with an open child:

- It is refused a move into a column whose settings make it WIP-limited or
  done, never one picked by its name.
- The refusal reads
  `Card <id prefix> is an epic and cannot enter COLUMN, a done column. N of M
  children are open.`
  (or `a WIP-limited column`, exit 1, on both backends).
- `Backend:columns` reports each column's `is_done` and `wip_limit`. A local
  column has no limit, so only `is_done` applies there.
- The refusal reads the epic's counts from the card, so a plain card costs no
  extra request.
- When the counts are stale and Pomb refuses the move itself
  (`epic_has_open_children`, a `409`), dev prints Pomb's own text.
- Pomb reopens an epic that moves out of a done column. A local epic is open
  again as soon as its column is not done, and a local board stores no closed
  flag.
- `discard` skips the rule.
- `add` cannot create a card with children and `discard` asks for no outcomes,
  so neither reads them.

### discard

`dev board discard CARD [--board B] [--reason TEXT] [--source TEXT]` drops a
card and prints `discarded <id prefix>`. The card is kept, never deleted.
discard takes BOARD:PREFIX in place of --board.

The steps, in order:

1. The move to Done (`discard_move`, the move without the outcome check).
2. The label `discarded` (`label`).
3. With `--reason`, a decision note with TEXT (`note --kind decision`).
4. With `--source` on the roadmap board, a decision note with its TEXT.

The rules:

- On the roadmap board a lead discards a card only with `--source TEXT`, the
  owner's words, and is refused (exit 1) without it. Every other agent discards
  no card there. A person at a terminal needs neither. `--source` on another
  board is exit 2.
- The move comes first, so a card that sits at Pomb's row cap is already in
  Done, where Pomb keeps a reserve for the label and the note. A refused label
  or note after the move prints `Moved, but the label was not written.` or
  `Moved, but the note was not written.` with the reason, and exits 0. A
  refused move fails and writes nothing.
- Each step is the command of the same name, so its checks and its claim
  handling apply. The move skips the outcome check, and a dropped card is not
  done.
- A card labelled `needs:human` is refused before any step, as `move` refuses
  it, so nothing is posted.
- A card whose workspace holds unlanded work is refused before any step, naming
  the work, as a move to Done is. An empty workspace is removed.
- A blank `--reason` is exit 2.
- `--board B`, right after `CARD`, drops the card on the Pomb board named `B`
  from any repo, looked up as `add --board` looks it up. A local board refuses
  it (exit 1), and a missing name is exit 2. A step that Pomb cannot take is
  not queued there, so no step replays on this repo's own board.
- A card lookup that Pomb cannot answer is not queued, and the steps need the
  card's id.
- Without `--board`, when Pomb cannot take a step, the steps left are queued
  in order under those names, so a reason is never posted twice.

The planning check:

- An unplanned Icebox card closes when it has a `--reason`, and the planning
  check is skipped there.
- An unplanned card in any other column is refused (exit 1).
- An Icebox card with no reason is refused too.

### session

`dev board session [--orders TEXT | --end]` keeps a session's run on the board
as one card labelled `run`, named `run <session>`. The session is `DEV_AGENT`,
else `dev@<host>:<session>`.

The session name:

- Without `DEV_AGENT` or `CLAUDE_SESSION_ID` the session has no stable name, so
  `session` is exit 2.
- Two sessions have two cards.

With `--orders TEXT`:

- It adds the card in In Progress, size 3, claimed under the session name.
- The card holds the orders quoted line by line in its Change, three outcomes
  and a `dev board lint` checks row.
- It prints `started <id prefix>`, then the card as `show` does.
- Orders over 250 words, counting each line's quote mark, are exit 2.
- A session that already has an open run card is exit 1.
- The flag mix, the word limit and the session name are checked before any
  board is made, so a refused run leaves no new board behind.
- In a project with no `[board]` section, it makes the board as
  `init --name <directory>` does when the project is private. That means no
  origin, or an origin on github.com that `gh repo view` says is private.
- Otherwise it stops with exit 1, to leave a public project's board to the
  owner.

With no flag:

- It prints the session's open run card (claiming it again when the claim
  lapsed), the cards the session holds and the top of `next`. Under that card
  it prints the epic line and the epics-in-flight block, as `next` does.
- With no open run card it is exit 1 with
  ``There is no open run card for NAME. Start one with `dev board session
  --orders TEXT`.``

With `--end`:

- It closes the card the way `discard` does, with the note `the run ended`.
- It prints `ended <id prefix>`.

Elsewhere:

- `next` never returns a run card.
- `lint` does not ask a run card for a claimant, and the claim lapses after
  150 minutes.

### take

`dev board take CARD [--as NAME] [--from NAME] [--on CARD] [--max-size N]
[--wait SECONDS]` claims the card and starts the keep-alive loop. `--on CARD`
is described under the card's workspace.

A full in-flight limit:

- A take refused for the in-flight limit exits 3 and prints the refusal that
  names the cards at the limit, as a refused move does.
- `--wait` is a whole number of seconds up to 86400 and is off by default. With
  it, the take repeats whole until room frees, after the same growing pause as
  `move --wait`, and gives up at the bound with exit 3 and the last refusal. A
  usage error is exit 2.

The claim:

- It is `POST /api/tasks/{id}/owner` with `name` NAME, else `DEV_AGENT`, and
  `ttl_seconds` 900. With neither, dev claims nothing and exits 2.
- NAME is one word of letters, digits and `.`, `-`, `_` and `/`, at most 200
  characters, else exit 2.
- When this machine already holds a fence, dev renews it through
  `/owner/renew` first and grabs again when Pomb answers 409.
- On a Pomb board dev refuses an epic with an open child, which the grab route
  does not.
- A card that sits in Icebox, Backlog or Ready with no claim is refused before
  the claim when it breaks the whole Ready rule (size, card format, outcomes
  and checks), with the words of `move CARD ready`. A card in any other column
  is not held to it.
- A take that Pomb refuses because another agent holds the card adds
  `To take it over, run dev board take CARD --from NAME.` to the refusal, with
  the card's id prefix and the holder. A card with no holder, and a take with
  `--from`, print no such line.

The output:

- A Pomb board prints `took <id prefix>, fence N, renewing every 5m for up to
  Mm`.
- A local board needs no loop and prints `took <id prefix>, fence N, held for
  Mm`.
- A blank line and the card as `show CARD` prints it follow.
- When that read fails, `Took card <id prefix>, but its view failed.
  <reason>` goes to stderr and the claim stays.

A card another agent owns:

- It is `owner_held`, printed as `Board refused: Pomb answered 409: task
  owned by NAME until TIME.` (exit 1).
- No loop starts.

The file overlap warning:

- After a successful claim, `take` writes the same `Warning: card ID in COLUMN
  lists PATH, which overlaps PATH of this card.` line to stderr as `next` does,
  once for each pair of paths shared between the card's files field and that of
  another card in In Progress, Review or Verify on the board. A path counts
  when it is equal to the other, a parent folder of it, or inside it.
- A card with no files field or no overlap gets no line, and a card in Ready,
  Backlog or Done is never counted.
- The warning never refuses the take or changes its exit code. A refused take
  writes none.

The claim note:

- The first claim by a name also writes a status note `dev-claim: by=NAME`, so
  the name outlives the claim. `review` reads those notes.
- If that note cannot be written, the claim is released and `take` exits 1.
- A take by the card's current claimant writes no note. When its comments
  cannot be read, the claim is kept and `take` prints the reason.
- `note` refuses the `dev-claim:` prefix as it does `dev-check:`.

The dev-tick record:

- A successful `outcome --tick N` by a named ticker then writes a status note
  `dev-tick: by=NAME outcome=N commit=COMMIT change=CHANGE`, so the ticker's
  name outlives the tick, which Pomb stores only as a done flag. The commit and
  change are the working copy the tick ran in, read as `check` reads them
  (the change is `-` in a git project). When they cannot be read, as in a git
  tree with uncommitted changes, a conflicted jj commit or a folder with no
  repository, the record keeps only `dev-tick: by=NAME outcome=N` and names no
  commit. Land refuses such a record (see the land conditions).
  `outcome --convert` writes one for each outcome it ticks. When the note
  cannot be written the command exits 1, says the outcome was ticked and
  queues nothing, even when Pomb is unreachable, and a tick that would have
  moved the card to Verify leaves it in Review.
- `note` refuses the `dev-tick:` prefix as it does `dev-claim:`.
- Lint reads these records to keep a card's builder and its verifier apart.

The dev-land-rows record:

- A land whose `recheck` or `compile` rows passed writes a status note
  `dev-land-rows: commit=COMMIT change=CHANGE rows=N`, with COMMIT the full id
  of the landing commit and CHANGE its change id, or `-` in a git project. One
  line follows for each row: `INDEX NAME RESULT RUN COMMAND`, where NAME is
  `recheck` or `compile`, RESULT is `pass`, RUN is the ci run id or `-` and
  COMMAND is the row as configured. The note holds every row of the land, one
  that an earlier note held included. A land whose rows an earlier note already
  held writes no new one, and a note that fails to write is reported and leaves
  the land going.
- `note` refuses the `dev-land-rows:` prefix as it does `dev-check:`, and a
  body that starts the way a land note does (`Landed commit`, `landed ... on
  NAME/main` or `Landed change`).
- Only `land` reads the note, and only the newest one, for the commit it names.

The dev-answer record:

- Every `answer` writes a status note `dev-answer: by=NAME question=ID
  choice=N source=SOURCE` once Pomb stored the answer, one per question
  answered. NAME is the recording agent, from `--agent` or `DEV_AGENT`, or
  `unknown` when none is set. ID is the first 8 characters of the question, or
  `none` for a `needs:human` card that holds no question. N is the choice
  number, or `other` for `--other`. SOURCE is `owner` for an owner answer, and
  the `--source` id for a `--decided-by` answer, which adds ` decided-by=NAME`.
- Pomb stamps `answered_by` with the token's user and every agent holds the
  owner's token, so the record is what names the agent that recorded an answer.
- While the card stays held on another owner question Pomb takes no note, so
  the records wait. The answer that frees the card writes them all, one for each
  answered question that has none yet, under its own agent name and with
  `source=owner`.
- When a record cannot be written the command exits 1, says the answer is
  stored and names the command that finishes the sync. When the `decided` label
  cannot be set it exits 1 too, and names the label command and the sync.
- `note` refuses the `dev-answer:` prefix as it does `dev-claim:`, and `show`
  and `notes` print a `recorded by NAME, source: SOURCE` line under the quote of
  each answer whose record they find, with `decided by NAME` after the name for
  a decided one.

The handoff:

- `--from NAME` takes over the claim of an agent that exited. It lets the lead
  that verifies a card land it under its own name.
- When NAME is the card's current claimant, `take` releases that claim and
  takes the card under the caller's name, then posts the status note
  `handoff: NAME released the claim and CALLER took it`.
- It uses the backend's own release and claim calls, so a Pomb board and a
  local board both work.
- It refuses with exit 1 and changes nothing when the card has no claim, when
  NAME is not the claimant, or when NAME is the caller.
- A failure after the release, such as a claim that Pomb refuses, leaves the
  card unclaimed. The runner's keep-alive loop is stopped and `take` exits 1.
- A Pomb release sends the runner's fence when this machine holds its state
  file, and none otherwise.
- Without `--from`, a card another name holds still gets the claim refusal.

The size limit:

- `--max-size N`, or when the flag is absent `DEV_MAX_SIZE`, is 1, 2 or 3,
  else exit 2.
- With it set, `take` and `move CARD progress` refuse a card bigger than that
  many Pomodori with
  `<id prefix> is <size>, above this runner's limit of N Pomodori
  (DEV_MAX_SIZE)`
  (exit 1).
- `session` takes its own run card and is not held to the limit.
- The `next:` line of `session` skips a card above it.

The limits Pomb holds:

- `take`, `move CARD COLUMN` and `move CARD progress` also refuse a card when a
  limit Pomb holds forbids it, to land what passed before a new card starts.
- dev reads both kinds of limit from Pomb with a fresh `GET /api/boards/ID`.
  They are a column's own `wip_limit` and the `limit_groups` that span adjacent
  columns, such as In Progress and Review.
- A board with no limits set in Pomb is uncapped, and so is a local board.
- A move to Done is not checked here.
- A card already in In Progress, or whose claim this machine holds, is not
  checked for In Progress.
- A take of a card another name holds gets the claim refusal.
- Cards already in flight are never moved.

A column limit:

- It refuses when the target holds that many other cards and the card is not in
  it.
- The refusal reads `COLUMN holds N cards (ID, ID), at its limit of L. Land one
  first.`
- A column whose `limit_unit` is `hours` is skipped, and Pomb enforces that
  limit itself.
- A missing `limit_unit` counts as `count`.

A group limit:

- It refuses when the target is in the group, the card's column is outside it
  and the group's columns hold that many other cards, whoever claimed them.
- The refusal reads `N cards are in flight in In Progress and Review
  (ID, ID, ID), at the limit of L. Land one first.` (exit 1 for `take`, 3 for
  `move`).
- Cards in other columns do not count, and neither do epics, run cards or the
  card being moved.

Pomb's own limits:

- The count and the claim are two steps, so under parallel commands the limit
  is advisory and can be overrun.
- Pomb enforces its limits too. A move it refuses with 409 `wip_limit_reached`
  prints `Pomb refused the move: MESSAGE` (exit 3).
- A `move CARD progress` that had just taken the claim gives it back.
- dev never sends `force`, so its own land move into Release fails the same way
  and the card stays put.
- `next` stays read-only and shows the card anyway.
- The turn hold is 1800 seconds by default and 3600 at most (see `turn`).

### release

`dev board release CARD` gives up the card's claim and prints
`released <id prefix>, fence N`.

The steps:

- A card with no claim taken by `take` is exit 1.
- It reads the card first and skips the post when no owner lease is live.
- When a person holds the card, it is exit 1 and prints
  `The card is held by NAME. Only that member can release it in Pomb.`
  Nothing is posted, and the claim stays.
- It posts `/owner/release` with the owner's name as `name` and the fence as
  `If-Owner-Fence`.
- Only once the release succeeds does it stop the loop and forget the claim.
  When the backend refuses, the loop keeps running and the claim stays.

### sync

`dev board sync` replays the changes queued while Pomb was unreachable, as
described under the queue below. It is the one subcommand outside the board's
own commands.

On a Pomb board:

- It prints `synced <sub> <first argument>` per change.
- It prints `dropped <sub> <first argument>: <reason>` for one Pomb refused.
- It prints `dropped <sub> <first argument>: dev no longer has that command.
  Run it again by its new name.` for a queued command dev has since renamed or
  removed, and removes the entry.
- It ends with `synced`, or `Nothing is queued.` for an empty or missing queue.
- When Pomb is still unreachable, it prints `queued: N` and exits 1.

On a local board:

- It prints `A local board has nothing to sync.` (exit 1).

### Prose warnings

`add` and `edit` warn when card prose holds a hex id, a hash or a path.
The warning follows the output on standard error and ends with `The
write still went through.`, so a trimmed output still shows the write
happened (exit 0, output unchanged).

- messages: `Card prose holds a hex id or hash: <word>.` and
  `Card prose holds a path: <word>.`, one line per distinct word.
- scanned: the `--description` of `add` and the text `edit` writes. A
  `--done-when` outcome counts as prose. Fenced code counts as prose.
- not scanned: text under a `## Change` heading, and the name, `--checks`
  and `dev board checks` arguments, and the text of a `note`, so a status
  note may cite a commit id.
- hex id: a run of 7 or more hex characters with at least one digit and one
  letter (`decade` and `1234567` pass), found in any alphanumeric run of a
  word.
- path: a word, trimmed of surrounding quotes, backticks, brackets and
  trailing punctuation, that holds a `/` and either starts with `~/`, `./` or
  `/` or ends in a dot and a letter-led extension (`and/or` and `2026/10/28`
  pass). A URL (`scheme://...`) is exempt.

`dev.board.prose_warnings` implements the scan. A queued replay prints none.

`dev board outcome` also warns, and still saves, when an added or renamed
outcome holds `after landing`, `after the land`, `once landed` or `once the
lead` in any case. A verifier ticks before the land.
`dev.board.outcome_warning` implements it.

### The board section

The board comes from the `[board]` section of `<root>/.dev/config.toml`.

- `backend`: `pomb` or `local`. A `local` backend keeps the board in a file
  (see the local backend below). Any other backend is exit 1.
- `name`: defaults to the project directory's name.
- no `[board]` section: every subcommand prints
  `This project has no board.` and exits 1, which is how an agent
  branches.

Every subcommand, `edit` and `show` alike, prints
`This project has no board.` from a directory outside the project (the
root is found from the current directory). A refusal from a checkout's root
or any directory below it means that checkout's `.dev/config.toml` has no
`[board]` section. A refusal from elsewhere means the shell was not in the
project, or that project has no `[board]` section.

The Pomb server and the token reference come from `[board.pomb]` (`url`,
`token` and `lead_token`, each a `pass:`, `keychain:`, `age:`, `env:`, `file:`
or `sops:` reference) in the user file `~/.config/dev/config.toml` alone, read
with `config.user`. A project file cannot name another server for the token to
go to.

### The keep-alive loop

`take` starts a loop that renews the card's owner lease.

State file:

- path: `<state home>/dev/board/<card id>` (`$XDG_STATE_HOME` when absolute,
  else `~/.local/state`), with `card=`, `fence=` and `pid=` lines.
- mode: 600 in a mode 700 directory. It never holds the token.
- write: to a `.new` file, then renamed, so the loop never sees a half file.

Start:

- the loop is `dev __board keepalive`, a Luau module.
- `dev.board.pomb` starts it with `dev.os.spawn` of `dev __board keepalive`,
  detached.
  It has its own process group, outlives the caller's shell and wakes no model.

Every 5 minutes (`sleep` with the tick in seconds as its seventh argument)
the loop does these in order:

1. It checks that the state file still holds its fence.
2. It picks its token in the order of `dev.board.pomb`, from the one
   `@dev/board/tokenorder` function: the agent key, then `DEV_BOARD_TOKEN`, then
   the role token file of the holder. Only when none of them is set does it
   read a `pass:` token through the same `dev __board passlock` as
   `dev.board.pomb`, Keychain first, or a `keychain:`, `age:`, `env:`,
   `file:` or `sops:` token through `dev.secret`. A named source that cannot be
   used, such as an expired agent key, never gives way to another token: it
   adds its sentence to `<card id>.failed` and skips that renewal. A token that
   cannot be read, or has a character outside `A-Za-z0-9._~+/=-`, skips that
   renewal and counts as a tick.
3. It sends `POST /api/tasks/{id}/owner/renew` with
   `{"name":NAME,"ttl_seconds":900}` and `If-Owner-Fence: N` through
   `curl -K -`. The token goes over a `printf` builtin pipe into curl's stdin,
   so it is in no argv, no environment variable, no file and no output.

The loop ends when:

- the state file is gone or holds another fence (`release`, `move` out of In
  Progress or a newer `take`). `release` and `move` also kill its pid after
  `ps` shows the script in the command. `release` does so only once Pomb has
  accepted the release, so a failed release can be retried.
- a renewal answers 4xx (the owner lease is gone). The exception is a 401 for
  a token read from the Keychain: the loop drops that Keychain entry through
  `dev __board keychain` once, and ends on a second 401 before any renewal
  succeeds. A 401 under the agent key, the issued token or the role token file
  ends the loop at once, with no second request.
- twice the card's size in 5-minute ticks have passed: 10 for 1 Pomodoro, 20
  for 2 Pomodori and 30 for any other size, unsized included.
- the claimant's activity file and the card's activity file are both older than
  1800 seconds and no pid they name is alive. The files sit beside the state
  file as `<name with / written as @>.seen` and `<first 8 characters of the
  card id>.cardseen`, each with an `at=` epoch second and the `pid=` of the dev
  process that wrote it. `cli.main` stamps the name `DEV_AGENT` holds at the
  start of every command except the loop itself, and the card too when the
  name's third segment is a card id. `take` and each renewal stamp both. A
  missing file counts as idle only once 1800 seconds have passed since the
  loop began.

A renewal that gets no answer or a gateway status (502, 503 or 504) is tried
up to 3 times in its tick, after a wait of 2 and then 4 seconds that never
exceeds the tick. Each answer that is not 2xx, and each missing answer, adds a
line of the epoch second and the status (`none` for no answer) to
`<card id>.failed` beside the state file, and a refused or unusable named token
adds a line of the epoch second and the sentence that names it. A tick whose
tries all fail still counts, and a network failure, a 5xx or a failed store read
(a locked store) keeps the loop going until the cap. A move made outside
`dev board move` does not stop it.

A loop that ends removes its state file when the file still holds its fence.
A crashed agent's claim lapses after its 900-second lease.

Readers of the lease:

- `ls` adds a holder column before the name, only when a listed card has a
  live owner (`-` for the others). It reads `owner.holder` of the paged list
  while `owner.lease_expires_at` is in the future or null.
- a lapsed lease counts as unowned in `ls`, `next` and `lint`.
- `next` reads each card's `owner` and skips a live one.
- moving a card keeps the loop only into In Progress, so `next`, `take`,
  `move progress` works.

### wait

`dev board wait [--for ready|review|verify|release|human|lead|planner]` (Pomb
only) loops on `Backend:wait` until an event matches. It prints one line per
matching event in the reply, then exits 0, so a background run under `timeout`
wakes the session.

The `--for` modes:

- `ready`, `review`, `verify` and `release`: send the kinds
  `task_added,task_moved` and match only a card that sits in their column with
  no claimant, which `wait` reads with `Backend:cards`. They print
  `added <id prefix> to Ready` or `moved <id prefix> to Ready`, with the
  column's name.
- `human`: sends `task_moved,comment_added` and matches two things. The first
  is a move whose `from_column` is Blocked, whose `actor` is `human` (Pomb's
  `actor_kind` of `user`) and whose `at` is not earlier than the wait's start,
  so a move in the start's own second counts. Pomb's `at` is epoch seconds,
  and `Backend:wait` keeps both on each event. It prints
  `moved <id prefix> out of Blocked`. The second is a comment event
  whose card is not Done and whose newest comment is the owner's and newer than
  the wait's start, which `wait` reads with `Backend:cards` and
  `Backend:comments`. It prints `the owner commented on <id prefix>`.
- `lead` and `planner`: send `task_added,task_moved,task_updated`. For each
  reply with events they read `Backend:cards` and match an event whose card is
  in Blocked with no claimant, no `needs:human` and the label `needs:lead`
  (`needs:planner` for `--for planner`), skipping a run card, an epic with an
  open child or a card an open card blocks, which `Backend:blocked` answers. A
  card that such a blocker held back is not announced again when the blocker
  clears. The line is `<id prefix> is labelled needs:lead in Blocked`, once per
  card per reply.
- no `--for`: all four kinds match, printed as `added <id> to <column>`,
  `moved <id> to <column>` (`another board` when the column is unknown),
  `updated <id>` and `commented on <id>`.

The `human` mode settles before it answers. The first match opens a window of
60 seconds (`Owner.SETTLE_SECONDS`). Each further call to `Backend:wait` passes
the time left of the window as its timeout, and a match restarts the window.
An empty reply or an elapsed window ends it with one line per card.

An unknown `--for`, a card argument or another flag is exit 2. A local board
prints `A local board has nothing to wait on.` (exit 1).

The cursor:

- path: `<state home>/dev/boards/<name>.<mode>.cursor` at mode 600, where
  `<mode>` is `ready`, `review`, `verify`, `release`, `human`, `lead`,
  `planner` or `all`. The name has every character outside `A-Za-z0-9._-`
  turned into `_`.
- one file per `--for` mode, so a filtered wait never consumes another mode's
  events.
- written after every reply, except for `--for human`, which writes it when it
  prints its held lines. With no file, the first call asks without a
  cursor and starts from the cursor Pomb answers.
- an expired cursor (410) stores the backend's oldest cursor and prints
  `Events were trimmed. Check the board.` (exit 0). A stage wait stores it and
  keeps waiting.
- `--for human` stores the oldest cursor when it holds no line and rereads
  the cards instead (`Owner.sitting` at the start, `Owner.departed` on a
  trim). It prints
  `moved <id prefix> out of <column>` for each card that sat in Blocked or
  Icebox and has left it or the board, or keeps waiting when none has.

Failures:

- a failure that `pomb.unreachable` counts (idempotent rules) is retried
  after a 30 second nap. The tenth in a row exits 1 with its message (an
  endless silent retry would hide a dead Pomb from the session). The gateway
  retry of each request (see The Pomb requests) adds at most 6 seconds of naps
  to this in all, so the ten tries and the pause keep their meaning. The card
  read of `lead` and `planner` and the comment read of `human` are retried like
  the events call: a read that fails the same way keeps the cursor and asks the
  same call again.
- a 429 whose body has the code `too_many_waits` (4 open waits per token, and
  every session shares the token) is never a failure. `Backend:wait` returns a
  fourth value, `true`. `wait` prints
  `Pomb holds too many open waits for this token. Waiting for one to end.`
  on standard error once per call, resets the failure count and retries with a
  pause of 30, 60, 120, 240 and then 300 seconds, each cut by up to a quarter
  with a random fraction. A reply starts the pause over.
- a 429 with another code is a rate limit. Every Pomb request waits the
  `Retry-After` seconds, or the `retry_after` of the body, or one second, each
  wait cut at 5 seconds, and sends again up to 3 times within 10 seconds of
  waiting. A mint of a role token has its own budget of 30 retries within 60
  seconds, as token-mint says. A 429 that outlasts them is a plain refusal.
  Any other refusal exits 1 at once.

`wait` is not in the queue rules, and a reply with no matching event loops
again. `tests/lua/board_wait_for_test.luau` and `board_wait_retry_test.luau`
cover it with a fake backend and stub `nap`, `random` and `notice` options.

### The local backend

The `local` backend is `dev.board.localboard`, one JSON file written one card
per line, so a tracked file diffs well.

The file holds:

- `name`, `columns`, `colors` and `cards`.
- per card: `column_id`, `color_id`, `labels`, `links`, `comments` and
  `entered_at`, and a `claim` of `claimant`, `fence` and `expires_at` while one
  is held.

Where it lives:

- default: `<state home>/dev/boards/<name>.json` (`$XDG_STATE_HOME` when
  absolute, else `~/.local/state`) at mode 600 in a mode 700 directory. The
  name is restricted to letters, digits, dots, dashes and underscores (else
  ``A local board's name must be letters, digits, dots, dashes and
  underscores to name its file. Otherwise set the `path` setting of
  `[board]`.``, exit 1).
- tracked: `<root>/<path>` at the default mode when
  `[board] path = ".dev/board.json"` is set. The path must be relative, start
  with a letter, digit, dot or underscore and hold no `..` or `//` (else exit
  1). `path` with the `pomb` backend is exit 1.

Every change runs in `dev.board.store`:

1. Take an exclusive `flock` on `<file>.lock`. A tracked path gets a lock file
   named for the path under `<state home>/dev/boards/locks/`, so the project
   tree gets none.
2. Read the file again and change it.
3. Write a temporary file beside it and `rename` it over.

Two processes never lose each other's write, and a reader never sees half a
file.

Behavior:

- `take` sets the claim's expiry to twice the card's size from now (50, 100
  or 150 minutes), starts no loop, writes the state file with `pid=0` and
  prints `took <id prefix>, fence N, held for Nm`.
- a live claim by another claimant or with another fence refuses the claim. A
  write that sends a fence while another fence holds the claim is refused. A
  lapsed claim blocks nothing.
- comments are of actor `agent`. `note --edit` and `--delete` refuse any other
  (`That comment is not yours to change.`).
- new cards go to the bottom of their column and `move` puts a card at the
  top.
- `next` is the top unclaimed Ready card.
- `stale` counts days from the card's `entered_at`.

### The offline queue

`dev.board.queue` keeps the Pomb offline queue in
`<state home>/dev/boards/<name>.queue`, at mode 600. The name has every
character outside `A-Za-z0-9._-` turned into `_`. The file is a JSON list of
`{sub, args, at}` with the command as typed and no token.

Queued commands:

- `add`, `move`, `note` (not `--edit` or `--delete`), `size`, `label`,
  `link`, `edit`, `rename` and `outcome` on a Pomb board queue themselves when
  Pomb could not be asked. That is `dev.board.pomb.unreachable`, which reads
  the reason the backend recorded for its latest failed request, never the
  wording of the message: the password store timed out or is locked, or curl
  could not resolve or connect (exit 5, 6 or 7).
- `move`, `size`, `label`, `link`, `edit`, `rename` and `outcome` with
  `--untick` or with `--tick` and no name are safe to apply twice. For them a
  curl timeout, a 502, 503 or 504, or an answer that is not JSON also queues.
- a curl timeout, a 502, 503 or 504, or an answer that is not JSON may follow
  a change that was applied. `add` and `note` would then be doubled, so they
  are not queued on it, and neither is an `outcome` append, `--rename` or
  `--convert`.
- `outcome --tick` with a name is never queued. It names the commit of the
  working copy it runs in.

A queued command appends itself to the queue, prints
`queued: Pomb unreachable, will sync` and exits 0. Usage errors, refusals and
every read are not queued.

Replay:

- every other `dev board` command on a Pomb board, `status` included, first
  replays a non-empty queue. Its `synced` and `dropped` lines go to standard
  error. The exception is a `.dev` command that reads through `@dev/board`,
  whose reads never replay or drain the queue. `queued()` on its board counts
  what waits.
- a card prefix is resolved against the live board at replay time.
- replays run in order under the queue's lock, each leaving the file as soon
  as it is dealt with. A process killed mid-replay leaves that change queued,
  so delivery is at least once.
- a change Pomb refuses is reported and dropped, never retried.
- a change that finds Pomb unreachable again stops the replay and stays queued
  with those behind it.
- `status` prints `queued: N` last while changes are waiting.

A missing queue file is an empty queue. A file that is not valid JSON, is not
a list or holds an entry without a string `sub` and a list `args` is
malformed:

- `queue.count` and `queue.list` answer `<path>:<line>: <reason>` (the line
  from the parse error's offset, or `<path>: entry N is not a queued command`).
- `dev board sync` prints `<that sentence> The queue is left in place.` and
  exits 1.
- every other Pomb command (`status` included) prints the same line on
  standard error, replays nothing, runs normally and leaves the file
  untouched, so a bad queue never blocks a read.
- a write that would have been queued fails with `REASON. The change could
  not be queued. WHY.` (`push` refuses a malformed file), and nothing
  overwrites the file.

`tests/lua/board_local_test.luau` covers the local backend on a temporary state
directory, a tracked path, six processes writing at once and the queue.

### Arguments

- column: matched against Icebox, Backlog, Ready, In Progress, In Review,
  Blocked and Done in any case, plus the short forms `progress` and `review`.
  Anything else is exit 2 naming the columns.
- card: its full id or a prefix of at least 8 hex characters that is unique on
  the board. A shorter, unknown or ambiguous one exits 1.
- size: the palette label of the card's colour, or `unsized`.
- a flag a subcommand does not take, a missing argument and a bad column are
  usage errors (exit 2).

### The Pomb requests

`dev.board.pomb` finds the board by name (`GET /api/boards`), then its columns
(`GET /api/boards/{id}`) and palette (`/colors`), matching columns by name.

Reads:

- `stale` pages through `/tasks?limit=500`, following `next_cursor` with
  `&cursor=`, for `column_entered_at`. It takes the rest from the paged card
  list, with no `/export-data`.
- `ls` reads the paged `/tasks?limit=1000&column_id=<id>` list of each column
  it shows, following `next_cursor`: the one column `--column` names, else
  every column not marked done. A Done column of any size is never fetched
  unless `--column` names it. A list row carries the colour (`color_id`), the
  outcomes (`subtasks`), the labels, the claim and the epic child counts, so
  `ls` needs no `/export-data`. `Backend:cards` takes `{ column = NAME }` or
  `{ open = true }` for this, and the cards it returns lack the description.
- The departed, sitting and comments waits and the `--before` and `--after`
  anchor of `add` read the paged `/tasks?limit=1000` list, following
  `next_cursor`. So do the turn lookup and the stage and lead waits. They use
  a card's column, lane, labels, name, claimant, claim fence and epic child
  counts. `Backend:cards` takes an opts table for this, and `{ summary = true }`
  picks the list. Each list row carries the card's `owner`, whose `fence` is the
  claim fence, and its `children_total` and `children_done`. A local board
  ignores the opts.
- `stale`, `audit`, `audit --ticks`, `unanswered`, `session`, the layout read of
  `init`, the dry run of `init` that looks for the open turn card, `ship`, the
  card lookup of `land`, the finished-card read of `ws` and the trunk range of
  `status` need only a card's id,
  name, column, labels, claim or outcomes, so they read the paged list and send
  no `/export-data` request. The trunk range takes the time a card reached Done
  from `Backend:entered`, which reads `column_entered_at` of the same list.
- Only the whole-board commands that read a card's description or field still
  read the cached `/export-data`: the whole-board `lint`, the readers of a
  card's checks, files, allow or tests, and `migrate waiting`, which reads the
  stacking field. `flow` is a whole-board report and reads the history of
  every Done card from the export through `Backend:dwell`.
- These readers once took the export and now read a column or one card. The
  file overlap warning of `take` and `next` lists the In Progress, Review and
  Verify columns, then reads each listed card with `GET /api/tasks/ID` for its
  files. A list or card it cannot read adds no warning and stops nothing. The
  blocked-chain walk of `next` lists the Ready column and reads each
  `blocked_by` target on the board by id. The Release proof of
  `check --expect-fail` lists the Release column only and finds no proof when
  that read fails. The read-back of `outcome --convert` reads the one card by
  id. The name lookup behind the `once` option of `Backend:add`, which `init`
  and the turn card use, lists every column not marked done and ignores a Done
  card of that name. A failed read of the chain walk, the read-back or the name
  lookup returns the read's message.
- The limit check of `take` and of a move, the blocker check and `order` read
  no `/export-data` either. The limit check reads the limits, then works out
  which limit covers the move: the target column's own count limit for a card
  coming from another column, or a limit group the card enters from outside. A
  move no limit covers reads no card. Otherwise it lists only the columns that
  limit counts, plus every group column for a trunk-blocker card, and a failed
  read refuses any card but a trunk-blocker one. The blocker check of `take`,
  of a move into In Progress and of `next` reads a `blocked_by` card of the
  board with `GET /api/tasks/ID`. A card Pomb answers 404 for still holds the
  card, and any other failed read fails the check. `order` finds each named
  card by id or by the paged list, then lists the one column of the cards for
  `--last` and for the check after each pass of moves, so it reads no export.
  The local board returns every card whatever the opts, so `order` keeps its
  filter by column and lane.
- A single-card command reads `/api/tasks/WORD` first for a word of at least 8
  characters that holds only hex digits and dashes. Pomb takes a unique id
  prefix on that one route and returns the full task, so the command needs no
  list and writes with the full id the read returns. A 404 (an unknown or
  ambiguous prefix, which Pomb does not tell apart), a card on another board or
  a failed read falls through to the list, which resolves the word and names the
  refusal. A shorter word or one with another character reads only the list.
  The resolved card of an epic whose children are all Done carries no child
  counts, as a card of the export did, so the Done guard asks for its outcomes
  as before. A word that matches nothing keeps the same refusal texts.
- `next` asks `/tasks?limit=1&ready=true&claimed=false&column_id=<Ready>` and
  reads the card for its colour.
- A GET whose answer has status 502, 503 or 504 is sent again after a 2 second
  nap, then once more after a 4 second one: three tries in all. The status is
  read before the body, so an HTML gateway page counts like an empty answer,
  and `Retry-After` is not read. The rule covers every GET, the `wait`
  long-poll and the board load before a write included. A GET that gets no
  answer, one answered 500 or another status, and every write are sent once.
  One budget per dev process bounds the naps to 6 seconds across gateway
  answers in a row, shared by the backends of every board. Once a GET has spent
  it, a later GET fails at its first gateway answer, and an answer with another
  status restores it. A GET whose last try still gets a gateway status fails
  with `Board unavailable: Pomb answered <status>: <message>.`, where an HTML
  page has no message. The budget carries a read across a blip such as a Pomb
  restart. It does not carry one across an outage of minutes.

Writes:

- `add`: `POST /api/tasks`.
- `note`: `POST /api/tasks/{id}/comments` (kind `agent`).
- `move`: `POST /api/tasks/{id}/move` (position 0).

`wait(after, kinds, timeout)` is `GET /api/boards/{id}/events/wait`:

- timeout: 50 seconds by default. Curl's `--max-time` is the timeout plus 10,
  and every other request gets 30.
- reply: `{cursor, events}`, with each event's column ids turned into names
  (nil for a null or unknown id, such as a null `column_id` on the source board
  of a cross-board move).
- a 410 `cursor_expired` returns nil, the message and the body's
  `oldest_cursor`.
- a local board's `wait` is `nil, "A local board has nothing to wait on."`.

A curl failure is `Board unavailable: Cannot reach <url> (curl exit N):
<reason>.` The reason is the host and the error the transport gave, such as
`127.0.0.1: Peer disconnected`, and a failure with no reason leaves it out, so
it reads `Cannot reach <url> (curl exit N).` A 5xx answer is `Board
unavailable: Pomb answered <status>: <message>.` A 4xx answer is Pomb refusing
the request, so it is `Board refused: Pomb answered <status>: <message>.` The
403 permission and exceeds-grant texts take the same `Board refused:` prefix.

The Pomb backend writes every refusal as a full sentence itself, through
`text.sentence`. The other backend messages quoted in this doc are the raw text
a backend returns. `failure()` in `luau/dev/board/guards.luau` turns a
single-line message into a sentence before `dev board` prints it, with a closing
period. A message with a newline, or one that ends in `?` or `!`, is printed as
written.

### How init runs

`init` is deterministic and idempotent. It never deletes a column, a colour or
a card, and never renames a column.

The name and the config:

- the board's name comes from `[board]`, or from `--name N` when the project
  has no `[board]` section. Without either it exits 1. With a section, a
  `--name` that differs is a usage error.
- after the run it appends `[board]` with `backend = "pomb"` and that name to
  `.dev/config.toml`, creating `.dev` itself when the project has none (never a
  directory above the root). The line is `wrote [board] to .dev/config.toml`.
- a `[board]` section with no `backend` is exit 1.
- on a `local` board, `init` lays out the same columns and palette in the
  board's file. It makes the file when it is missing, from the five colours
  with their plain names. It takes no `--admin` (usage error) and refuses a
  `--name` that differs from the section's.

`init` runs through `dev.board.init` over the `dev.board.Layout` seam that
`dev.board.pomb` implements. It does these in order:

1. Create a missing board with `POST /api/boards`, using the template named
   `agent project` when `GET /api/templates` lists it and no template
   otherwise.
2. Fix the columns. Rename an In Review column to Review with
   `PATCH /api/columns/{id}` (`{"name": "Review"}`) when no Review column
   exists, and add each missing column with `POST /api/columns` (Done with
   `is_done`). Then re-read the board and mark an existing Done column done
   with `PATCH /api/columns/{id}` when it is not. Mark the Blocked column with
   `PATCH /api/columns/{id}` and `{"is_blocked": true}` when it is not. Set the
   stage of Ready, In Progress, Review, Verify and Release that hold none with
   `PATCH /api/columns/{id}` and `{"stage": "in_progress"}`, and likewise
   `ready`, `review`, `verify` and `release`. Last, reorder with
   `POST /api/columns/{id}/move` (`{"position": N}`, 0 first), so the nine
   standard columns come first in the order Icebox, Backlog, Ready,
   In Progress, Review, Verify, Release, Blocked, Done and any other column
   follows, kept and reported on every run as
   `Kept column "X", which is not part of the standard board.`
3. Grant the agent roles.
4. Define the checks field, then the allow, tests and files fields, each when
   the board lacks it.
5. Name the palette through `PATCH /api/boards/{id}/colors/{color_id}`. The
   colours are found by `value`: yellow `1 Pomodoro`, green `2 Pomodori`, blue
   `3 Pomodori`, red `>3 Pomodori` and white `Unsized`, each with a legend
   description.
6. Strip size words from card names, with the palette named.
7. Enable and disable colours.
8. Make white the default, so a run that stops early can be repeated and
   still know the old default.
9. Create the limit group and set the limit mode to refuse.
10. Report each card that wears a disabled colour.

Details by step:

- Blocked mark: a Pomb whose column views carry no `is_blocked` key stops
  `init` at that step with a message that it cannot mark a Blocked column yet
  and that `dev board ask` needs it. It sends no write for the mark. A local
  board has no such setting, so it marks nothing and says nothing.
- agent roles: `GET /api/v1/agent-roles` first, and the post is skipped when
  every standard role is granted to the board. Otherwise
  `POST /api/v1/agent-roles/standard` with `{"boards":[board id]}`. A local
  board has no roles and says nothing.
- limit group: posts the column ids of the `[board.limits]` `stages` (In
  Progress and Review by default) with a limit of 4 to
  `/api/boards/{id}/limit-groups`, only when the board has no group. A
  local board gets none.
- limit mode: `PUT /api/boards/{id}/limit-mode` with `refuse`, unless the board
  GET already says `refuse`. A 403 prints a notice and keeps the exit code.
- checks field: `GET /api/boards/{id}/fields` lists the keys, and
  `POST /api/boards/{id}/fields` sends `runner.checks` with the label
  `Checks`, the kind `table` and `required` true. Its columns are `run` (text,
  required) and `on` (multiselect, optional, with the one option `local`).
  Pomb refuses a multiselect without options, and runner names are set
  elsewhere. The definition is copied from a dispatcher's board. The line is
  `added the checks field runner.checks`. An existing field never changes,
  and a local board gets nothing.
- allow, tests and files fields: each is posted to the same
  `POST /api/boards/{id}/fields` when its key is missing from the list, as one
  change per field. `runner.allow` is an optional multiselect with the options
  `test-edits` and `ci-edits`, and `runner.tests` and `runner.files` are
  optional multiline fields. The lines are `added the field runner.allow`,
  `added the field runner.tests` and `added the field runner.files`. A board
  that has all three gets no post and no line, and a local board gets nothing.
- size words: strip a trailing `(yellow)`, `(green)`, `(blue)`, `(red)` or
  `(red, split)` from every card name with `PATCH /api/tasks/{id}`. The same
  call sets the colour from the word when the card's colour is white, unset or
  the colour that was the default when the run began, so a card Pomb painted
  with the old yellow default gets its real colour. Any other card keeps its
  colour. A name with several size words is stripped again until none is left.
  A name that is only a size word is kept and reported.
- colours: enable exactly white, yellow, green, blue and red, and disable every
  other colour (orange, purple, magenta, cyan, brown and any other value) with
  `PATCH /api/boards/{id}/colors/{color_id}` and `{"enabled": bool}`, enabling
  first. It prints one line per colour (`enabled white`, `disabled orange`)
  and never deletes a colour.
- worn colours: each card that wears a disabled colour is one line,
  `Card <id prefix> wears the disabled colour orange and was left as it is.`,
  on every run, with the card's colour untouched.
- admin-only colours: Pomb keeps `enabled` admin-only. A 403 on it prints one
  line, ``Left the colours enabled as they are, since this token may not change
  them. This token may not change this board, so run `dev board init --admin`.``
  The library names the reason and the command writes the hint. The run carries
  on instead of exiting 1.

Labels are plain strings on cards in Pomb, so `needs:lead` and `needs:human`
need no creation.

Each change prints one line:

- `created board X from the agent project template`
- `added column X` and `moved column X to position N`
- `marked Done as the column of finished cards`
- `marked Blocked as the column of cards waiting on an answer`
- `named yellow "1 Pomodoro"` and `made white the default colour`
- `renamed card <id prefix> to "..." and coloured it blue`
- `created agent roles` with the names the reply lists, or
  `agent roles unchanged` (not counted as a change)
- `created limit group In Progress and Review at 4`
- `set limit mode to refuse`

The last line is `Board X already follows the standard. Nothing changed.`
or `board X: N changes`. A failure prints `<message>` with exit 1 after the
lines of the changes already made. A `403` adds
``. This token may not change this board, so run `dev board init --admin`.``

`tests/lua/board_init_test.luau` runs the algorithm against a stateful fake
layout and the command against a fake `curl`.

### Tokens for init

Pomb 0.5.5 lets the lead token name colours, set the default and reorder
columns only on boards it created after 0.5.5. The default token is therefore
the lead token: `[board.pomb] lead_token = "pass:<entry>"` in the user file,
read like `token`, else exit 1 saying to set it or pass `--admin`.

`--admin` uses Pomb's device sign-in instead (`dev.board.device`):

1. `POST /api/v1/auth/device` with `client_name` `dev-board-init@<host>` and
   `scopes` `["admin"]`.
2. It prints `Open <verification_url> to approve the admin sign-in.` and
   `The code is <user_code>.`
3. `POST /api/v1/auth/device/token` every `interval_seconds` (5 more after
   `slow_down`).
4. The poll ends on `access_denied`, `device_code_expired`, `invalid_grant`,
   `quota_exceeded` or an unapproved sign-in after `expires_in_seconds`. Each
   prints `<reason>` and exits 1.

The token comes back once, is held in the process's memory for that run and
goes to curl only as the `-K -` header line. The `device_code` goes to curl as
`--data-binary @<file>` in a mode-600 `mktemp` file under `$TMPDIR`, removed
when the poll ends. Neither is in argv, the environment, a file that outlives
the run or the output, `-v` and `-vv` included.

The approver may grant a lower scope, so `GET /api/v1/auth/whoami` must say
`admin` or the run stops before any change (`Backend:admin`):

- a server that returns `scope`: it must be `admin`.
- a server that returns `permissions` and `boards`: the token must hold every
  permission `GET /api/v1/auth/permissions` lists with `admin` in its
  `presets`, and `boards` must be `all`.

A 403 with `code` `permission_denied` reads as follows. Each message is
full sentences:

- `board_id` null: `Pomb answered 403. This token lacks the <permission>
  permission on every board.` and `Use a token that has it.` The `--admin`
  hint applies.
- `board_id` set: `This token has the <permission> permission but is not
  assigned to board <id>.` and `Add the board to the token.` No hint applies.

A board absent from `/api/boards` reads `Board unavailable: Pomb lists no board
named X for this token, which is assigned only to NAMES. If the board exists,
add it to the token.` when `whoami` returns a `boards` list, else `Board
unavailable: Pomb has no board named X.`

### Reading the token

On a miss in the Keychain, `dev __board passlock` reads the token with
`dev.secret.get("pass:<entry>", { prompt = false, timeout = 10 })`.

- gpg: it runs with `--pinentry-mode error` and no stdin, so a locked store
  fails at once with
  `Board unavailable: The password store is locked or has no entry <entry>.`
  A gpg still running after 10 seconds is killed and fails the same way.
- a lock wait that runs out says `Board unavailable: The password store timed
  out.`
- a `keychain:`, `age:`, `env:`, `file:` or `sops:` token is read with
  `dev.secret.get(ref, { prompt = false })` and a failed read says
  `Board unavailable: Cannot read the Pomb token from <ref>: <reason>.`
- a token with any character outside `A-Za-z0-9._~+/=-` is refused without
  being shown, as `Board unavailable: The token is empty or not plain text.`

The token reaches curl only as the config line `header = "Authorization:
Bearer ..."` on standard input (`curl -K -`, through `dev.os.capture_input`).
It is in no argument list, no environment variable, no file and no message.
`BASH_ENV`, `ENV`, `PS4` and `VERBOSE` are unset for curl, so `-vv` never
traces them.

The response is read from a temporary file that `capture_input` removes.
