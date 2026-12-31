# dev board

Read and update the project's board

## dev board add

Add a card to the board

**Usage**

```
dev board add [flags] [name]
```

**Flags**

- `--board <string>`: Add to this board
- `--blocked-by <string>`: Card that blocks the new one (list)
- `--from <string>`: Card to copy from
- `--epic`: Make the card an epic
- `--id-only`: Print only the new card id
- `--top`: Put the card at the top
- `--before <string>`: Put the card before this card
- `--after <string>`: Put the card after this card
- `--column <string>`: Add to this column
- `--lane <string>`: Add to this lane
- `--description <string>`: The whole description
- `--problem <string>`: The Problem section
- `--change <string>`: A Change line (repeatable)
- `--out-of-scope <string>`: The Out of scope section
- `--source <string>`: The Source section
- `--size <string>`: The size
- `--label <string>`: A label (list)
- `--reason <string>`: Why a lead sets the trunk-blocker label
- `--checks <string>`: A checks row (repeatable)
- `--done-when <string>`: An outcome (repeatable)

**Arguments**

- `[name]`: The card name

## dev board allow

Replace a card's allow field with the guard rails it lifts, as a lead

**Usage**

```
dev board allow [flags] [card] [words...]
```

**Flags**

- `--reason <string>`: Why the allow field changes

**Arguments**

- `[card]`: The card
- `[words...]`: test-edits, ci-edits or none (list)

## dev board answer

Record an answer to the card's open question

**Usage**

```
dev board answer [flags] [card] [rest...]
```

**Flags**

- `--choice <string>`: The number of the chosen choice
- `--quote <string>`: The owner's words, required only for an owner question
- `--via <string>`: Where the quote came from, --via typed or --via relay:NAME, required with --quote
- `--other <string>`: An answer outside the choices, in place of --choice
- `--decided-by <string>`: Who chose in the owner's place, for a question put to a role or a member. Labels the card decided
- `--source <string>`: The id of what the choice rests on, required with --decided-by
- `--question <string>`: An open question's id prefix
- `--file <string>`: The description the answer settles, written once the card is freed
- `--unchanged <string>`: Why the description stands, posted as a decision note once the card is freed
- `--seen <string>`: The start of the current description's sha256, for a card changed since the question

**Arguments**

- `[card]`: The card
- `[rest...]`: More words of the quote (list)

## dev board ask

Ask the owner, a member or a role a structured question through Pomb

**Usage**

```
dev board ask [flags] [card]
```

**Flags**

- `--to <string>`: Who answers: owner (the default), or a Pomb role or member username that Pomb checks, as in --to lead. Only an owner question adds needs:human and moves the card to Blocked
- `--question <string>`: The question
- `--choice <string>`: A choice as COLUMN=LABEL (repeatable)
- `--recommend <string>`: The number of the recommended choice
- `--why <string>`: Why this choice
- `--list <string>`: The closed list of what only the owner decides (one of secrets, destroy, spend, restart, taste)
- `--searched <string>`: The precedent search that was run

**Arguments**

- `[card]`: The card

## dev board attach

Upload files to a Pomb card

**Usage**

```
dev board attach [card] [files...]
```

**Arguments**

- `[card]`: The card
- `[files...]`: Files to upload (list)

## dev board attachments

List a card's attachments

**Usage**

```
dev board attachments [card]
```

**Arguments**

- `[card]`: The card

## dev board audit

List the cards an agent decided, or the ticks a lead made

**Usage**

```
dev board audit [flags]
```

**Flags**

- `--ticks`: List every outcome a lead ticked, with its reason
- `--since <string>`: With --ticks, only the last DAYS days

## dev board boards

List the names of the boards the token sees

**Usage**

```
dev board boards
```

## dev board check

Run a card's checks rows, print each ci run id and record the results

**Usage**

```
dev board check [flags] [card] [rest...]
```

**Flags**

- `--expect-fail`: Expect the checks to fail
- `--hold`: Hold the next landing while the checks run
- `--timeout <string>`: Time to wait for each row, in seconds or as 20m
- `--run <string>`: A ci run id to record
- `--row <string>`: The timed-out row that --run replaces
- `--rows <string>`: Run only these rows, as in 1,3

**Arguments**

- `[card]`: The card
- `[rest...]`: More cards the same change carries (list)

## dev board checks

Replace a card's checks rows with one row per CMD

**Usage**

```
dev board checks [card] [rows...]
```

**Arguments**

- `[card]`: The card
- `[rows...]`: The commands, one per row (list)

## dev board column

Set the clears-blockers, blocked or gate-pending flag of a Pomb column

**Usage**

```
dev board column [flags] [name]
```

**Flags**

- `--clears-blockers <string>`: on or off
- `--blocked <string>`: on or off
- `--gate-pending <string>`: on or off

**Arguments**

- `[name]`: The column

## dev board columns

List the columns of a board in board order

**Usage**

```
dev board columns [board]
```

**Arguments**

- `[board]`: The board name

## dev board delete

Move a card to Pomb's recycle bin with the lead token

**Usage**

```
dev board delete [flags] <card>
```

**Flags**

- `--reason <string>`: Why the card is deleted (required)

**Arguments**

- `<card>`: The card (required)

## dev board detach

Remove an attachment from a card

**Usage**

```
dev board detach [card] [attachment]
```

**Arguments**

- `[card]`: The card
- `[attachment]`: The attachment id

## dev board diff

Print the diff of a card's change from its workspace

**Usage**

```
dev board diff [flags] [card] [path...]
```

**Flags**

- `--from <string>`: Print the interdiff from this earlier commit of the change
- `--stat`: Print the file list and counts only

**Arguments**

- `[card]`: The card
- `[path...]`: A path from the workspace root, read literally (list)

## dev board discard

Drop a card, labelled discarded, into Done

**Usage**

```
dev board discard [flags] [card]
```

**Flags**

- `--board <string>`: The board the card is on
- `--reason <string>`: Why the card is dropped
- `--source <string>`: The owner's words for a lead's discard on the roadmap board, posted as a decision note

**Arguments**

- `[card]`: The card

## dev board download

Save a card's attachment and print its path

**Usage**

```
dev board download [flags] [card] [attachment]
```

**Flags**

- `--out <string>`: Directory to save into

**Arguments**

- `[card]`: The card
- `[attachment]`: The attachment id or name

## dev board due

Show, set or clear a card's due date

**Usage**

```
dev board due [flags] [card] [date]
```

**Flags**

- `--clear`: Clear the date

**Arguments**

- `[card]`: The card
- `[date]`: The date, YYYY-MM-DD

## dev board edit

Replace a card's description from a file or standard input

**Usage**

```
dev board edit [flags] [card] [text]
```

**Flags**

- `--board <string>`: The board the card is on
- `--file <string>`: Read the description from this file

**Arguments**

- `[card]`: The card
- `[text]`: The description

## dev board epic

Turn a card into an epic

**Usage**

```
dev board epic [card]
```

**Arguments**

- `[card]`: The card

## dev board escalate

Hand a needs:planner card up to a lead

**Usage**

```
dev board escalate [flags] [card] [text...]
```

**Flags**

- `--question <string>`: Refused here, use dev board ask
- `--choice <string>`: Refused here, use dev board ask
- `--recommend <string>`: Refused here, use dev board ask
- `--why <string>`: Refused here, use dev board ask

**Arguments**

- `[card]`: The card
- `[text...]`: The reason (list)

## dev board flow

Print the median and p90 minutes cards wait from Verify to Done

**Usage**

```
dev board flow
```

## dev board history

List who moved a card and with which token

**Usage**

```
dev board history [card]
```

**Arguments**

- `[card]`: The card

## dev board init

Bring the board to the standard

**Usage**

```
dev board init [flags]
```

**Flags**

- `--name <string>`: Name of the board to make
- `--admin`: Sign in as an admin instead of using the lead token
- `--dry-run`: List the changes without writing them, reading with the lead token

## dev board label

Add labels to a card or remove them with --remove

**Usage**

```
dev board label [flags] [card] [rest...]
```

**Flags**

- `--remove <string>`: A label to take off the card (list)
- `--reason <string>`: Why a lead sets the trunk-blocker label

**Arguments**

- `[card]`: The card
- `[rest...]`: Labels to add, with an optional + in front (list)

## dev board land

Land a card's change on trunk under the landing turn

**Usage**

```
dev board land [flags] [card] [rest...]
```

**Flags**

- `--wait <string>`: Seconds to wait for the landing turn
- `--ignore-change-run <string>`: Why the change run may be ignored
- `--dry-run`: List every land condition, take no turn and land nothing
- `--json`: With --dry-run, print the conditions as JSON

**Arguments**

- `[card]`: The card, or the one the workspace is named for
- `[rest...]`: More cards to land with it (list)

## dev board lift

Lift the review round cap of a card

**Usage**

```
dev board lift [flags] [card]
```

**Flags**

- `--reason <string>`: Why the cap is lifted

**Arguments**

- `[card]`: The card

## dev board limits

Show the limits of a board and the cards in flight, or set the group limit

**Usage**

```
dev board limits [flags] [board]
```

**Flags**

- `--set <string>`: Set the group limit to N
- `--mode <string>`: Set the limit mode to refuse or warn

**Arguments**

- `[board]`: The board name

## dev board link

Link a card to another card

**Usage**

```
dev board link [card] [kind] [other]
```

**Arguments**

- `[card]`: The card
- `[kind]`: The kind of link
- `[other]`: The other card

Records a link of `kind` from `card` to `other`. `dev board unlink` removes it, and `dev board links` lists the links that `card` holds.

## dev board links

List a card's links

**Usage**

```
dev board links [card]
```

**Arguments**

- `[card]`: The card

Lists the links that `card` holds. `dev board link` adds one, and `dev board unlink` removes one.

## dev board lint

Report every card, or just CARD, that breaks the board's rules

**Usage**

```
dev board lint [flags] [card]
```

**Flags**

- `--strict`: Count every rule as a finding
- `--open`: Skip cards in a done column
- `--rule <string>`: Report only this rule (list)

**Arguments**

- `[card]`: The card

## dev board ls

List the cards of the board

**Usage**

```
dev board ls [flags]
```

**Flags**

- `--column <string>`: Show this column
- `--label <string>`: Show cards with this label
- `--size <string>`: Show cards of this size
- `--lane <string>`: Show cards of this lane
- `--group`: Group the cards by column

## dev board move

Move a card to the top of a column, of another Pomb board with --to-board

**Usage**

```
dev board move [flags] [card] [column...]
```

**Flags**

- `--board <string>`: The board the card is on
- `--lane <string>`: Put the card in this lane
- `--landed-with <string>`: Close the card as landed in the commit of this other card, into Release or Done
- `--max-size <string>`: Refuse a card larger than this size
- `--no-change`: Close the card into Done as no-change, labelling it after the move
- `--reason <string>`: Close an Icebox card with no change on its size alone, naming why in the done note
- `--source <string>`: The owner's words for a lead's move on the roadmap board, posted as a decision note
- `--to-board <string>`: Move the card to a column of this other board
- `--wait <string>`: Seconds to keep trying while the column is full

**Arguments**

- `[card]`: The card
- `[column...]`: The column (list)

## dev board next

Show the top unclaimed Ready card

**Usage**

```
dev board next [flags]
```

**Flags**

- `--column <string>`: Take the next card of this column
- `--for <string>`: planner or lead, with --column Blocked
- `--lane <string>`: Take a card of this lane
- `--max-size <string>`: Skip cards bigger than this size

## dev board note

Add, edit or delete a comment on a card

**Usage**

```
dev board note [flags] [card] [text...]
```

**Flags**

- `--board <string>`: The board the card is on
- `--kind <string>`: The kind of note
- `--as <string>`: The role to note as
- `--edit <string>`: Edit this comment
- `--delete <string>`: Delete this comment
- `--file <string>`: Read the note text from this file

**Arguments**

- `[card]`: The card
- `[text...]`: The note text (list)

## dev board notes

List a card's comments

**Usage**

```
dev board notes [flags] [card]
```

**Flags**

- `--json`: Print the comments as JSON

**Arguments**

- `[card]`: The card

## dev board order

Put cards of one column first, or last with --last, in the order named

**Usage**

```
dev board order [flags] [cards...]
```

**Flags**

- `--last`: Put the cards at the bottom of their lane

**Arguments**

- `[cards...]`: The cards, in order (list)

## dev board outcome

Append, reword, tick, untick or delete a card's outcome

**Usage**

```
dev board outcome [flags] [card] [text] [rest...]
```

**Flags**

- `--rename <string>`: Reword outcome N, with TEXT and --reason
- `--tick <string>`: Tick outcome N, refused on the token that claimed the card
- `--untick <string>`: Untick outcome N
- `--delete <string>`: Delete outcome N, with --reason
- `--reason <string>`: Why it is reworded, deleted or ticked
- `--quote <string>`: The owner's instruction for a local-action tick
- `--convert`: Turn the Done when checklist into outcomes
- `--as <string>`: The name that ticks, unticks or converts

**Arguments**

- `[card]`: The card
- `[text]`: The outcome text, or the new text of --rename
- `[rest...]`: More words of the reason (list)

## dev board paths

Replace a card's files field with the paths, or append with --add

**Usage**

```
dev board paths [flags] [card] [names...]
```

**Flags**

- `--add`: Append the paths, which a claimant may do, with --reason
- `--reason <string>`: Why the paths are added, for --add

**Arguments**

- `[card]`: The card
- `[names...]`: The paths (list)

## dev board permissions

List Pomb's permission catalog with each permission's group and presets

**Usage**

```
dev board permissions
```

## dev board questions

List the open questions addressed to you

**Usage**

```
dev board questions
```

Lists the open questions that Pomb addresses to the calling token, oldest first. The owner sees the questions with no addressee, and a role token sees its role's. `dev board ask` asks one and `dev board answer` answers one.

## dev board release

Release the claim taken with dev board take and stop its loop

**Usage**

```
dev board release [card]
```

**Arguments**

- `[card]`: The card

## dev board rename

Set a card's title to TEXT

**Usage**

```
dev board rename [card] [title]
```

**Arguments**

- `[card]`: The card
- `[title]`: The new title

## dev board replace

Swap a card attachment's file in place

**Usage**

```
dev board replace [card] [attachment] [file]
```

**Arguments**

- `[card]`: The card
- `[attachment]`: The attachment id
- `[file]`: The file whose bytes replace the attachment's

## dev board restore

Bring a card back from Pomb's recycle bin

**Usage**

```
dev board restore [card]
```

**Arguments**

- `[card]`: The card

## dev board review

Record that NAME reviewed a commit of the card

**Usage**

```
dev board review [flags] [card]
```

**Flags**

- `--kind <string>`: code, style, test or recheck
- `--by <string>`: The reviewer
- `--rev <string>`: The revision reviewed
- `--verdict <string>`: clean, minor or needs-work
- `--of <string>`: code, style or test, for a recheck

**Arguments**

- `[card]`: The card

## dev board roadmap

Print each ranked epic of the roadmap board with its progress

**Usage**

```
dev board roadmap
```

## dev board session

Keep a session's run on the board as one card

**Usage**

```
dev board session [flags]
```

**Flags**

- `--orders <string>`: The run card orders (repeatable)
- `--end`: End the run

## dev board ship

Move tested Release cards to Done after the release command

**Usage**

```
dev board ship [flags]
```

**Flags**

- `--rev <string>`: The revision to ship

## dev board show

Print a card with its description and comments

**Usage**

```
dev board show [flags] [card]
```

**Flags**

- `--board <string>`: The board the card is on

**Arguments**

- `[card]`: The card

## dev board size

Set a card's size colour

**Usage**

```
dev board size [card] [size]
```

**Arguments**

- `[card]`: The card
- `[size]`: The size

## dev board stale

List the cards that sat too long in a column

**Usage**

```
dev board stale [flags]
```

**Flags**

- `--days <string>`: Days a card may sit
- `--icebox-days <string>`: Days a card may sit in Icebox
- `--lead-hours <string>`: Hours a lead card may sit
- `--flight-hours <string>`: Hours an in-flight card may sit

## dev board status

Print the board's backend and name, or every needs:human card with --all

**Usage**

```
dev board status [flags]
```

**Flags**

- `--all`: List every needs:human card

## dev board sync

Replay the changes queued while Pomb was unreachable

**Usage**

```
dev board sync
```

## dev board take

Claim a card and keep the claim renewed, or take over NAME's claim

**Usage**

```
dev board take [flags] [card]
```

**Flags**

- `--as <string>`: Claim as NAME
- `--from <string>`: Take over the claim held by NAME
- `--max-size <string>`: Largest size to take
- `--on <string>`: Start the workspace on card A's change
- `--wait <string>`: Seconds to wait for room

**Arguments**

- `[card]`: The card

## dev board tests

Replace a card's tests field with the test names, one per line

**Usage**

```
dev board tests [card] [names...]
```

**Arguments**

- `[card]`: The card
- `[names...]`: The test names (list)

## dev board time

Log a role's minutes on a card to Pomb, or count one day's entries

**Usage**

```
dev board time [flags] [first] [second]
```

**Flags**

- `--as <string>`: The role the time was logged in
- `--note <string>`: A note for the entry
- `--day <string>`: Count the board's entries of one UTC day, written YYYY-MM-DD

**Arguments**

- `[first]`: The card, or start or stop
- `[second]`: The minutes, or the card after start or stop

## dev board turn

Take the landing turn for a card early and keep it

**Usage**

```
dev board turn [flags] [card]
```

**Flags**

- `--hold <string>`: Seconds to hold the turn
- `--wait <string>`: Seconds to wait for the turn
- `--release`: Give the turn back

**Arguments**

- `[card]`: The card

## dev board unanswered

List the cards with an outside comment no later comment answers

**Usage**

```
dev board unanswered [flags] [card]
```

**Flags**

- `--all-boards`: Walk every board the token sees
- `--json`: Print the cards as JSON

**Arguments**

- `[card]`: The card

## dev board unlink

Remove a link the card holds

**Usage**

```
dev board unlink [card] [kind] [other]
```

**Arguments**

- `[card]`: The card
- `[kind]`: The kind of link
- `[other]`: The other card

Removes the link of `kind` from `card` to `other`. `dev board link` adds one, and `dev board links` lists the links that `card` holds.

## dev board wait

Block until the board, or one card, changes, then print each change

**Usage**

```
dev board wait [flags]
```

**Flags**

- `--for <string>`: Wait for ready, review, verify, release, human, lead or planner
- `--card <string>`: Wait for one card to change

## dev board whoami

Show the Pomb credential dev board uses

**Usage**

```
dev board whoami [flags]
```

**Flags**

- `--credential <string>`: Show one credential, worker, lead, reviewer or verifier, from its setting

## dev board device

Approve the pairing of an outside model as an agent role: approve

### dev board device approve

Approve an outside model's device pairing as an agent role

**Usage**

```
dev board device approve [flags] <code>
```

**Flags**

- `--role <string>`: The agent role the paired token carries (required)

**Arguments**

- `<code>`: The code the device shows (required)

Reads `dev board whoami` first and, when the token lacks the `issues_roots` opt-in, exits 1 and sends nothing. Only the browser sets that opt-in, so the approval stays in the browser until a token holds it. It sends the `[board.pomb] token`, and only a lead runs it. `dev board role add` makes the role.

## dev board migrate

Move cards between a board's stages once, after a stage is added: waiting

### dev board migrate waiting

Move the Ready cards that wait on an open blocker to Waiting

**Usage**

```
dev board migrate waiting [flags]
```

**Flags**

- `--dry-run`: List the cards that would move and change nothing
- `--rollback <string>`: Move the cards of the receipt PATH back to Ready

## dev board role

Make a Pomb agent role and grant it on boards: add, grant

### dev board role add

Make a Pomb agent role with the permissions given

**Usage**

```
dev board role add [flags] <name>
```

**Flags**

- `--permission <string>`: A permission of the role (required; list)

**Arguments**

- `<name>`: The role's name (required)

Posts the name and each `--permission` to Pomb and prints the new role. It sends the `[board.pomb] token` and never `DEV_BOARD_TOKEN` or a role token file, and only a lead runs it. Pomb takes the call from a root token with the all grant, and any other token needs the browser. `dev board role grant` grants the role on boards.

### dev board role grant

Grant an agent role on boards, each found by name

**Usage**

```
dev board role grant <name> <boards...>
```

**Arguments**

- `<name>`: The role's name (required)
- `<boards...>`: The boards to grant it on (required; list)

Finds the role and every board by name, then sends one grant for each board. An unknown name exits 1 before the first write. It sends the `[board.pomb] token`, which needs the `roles.grant` permission on each board, and only a lead runs it. `dev board role add` makes the role.

## dev board seat

List a board's reviewer seats, say which a commit needs or free one a credential holds: ls, need, reset

### dev board seat ls

List a board's reviewer seats with their roles

**Usage**

```
dev board seat ls [flags]
```

**Flags**

- `--board <string>`: The board to read, when not this one

### dev board seat need

Say which reviewer seats a commit of the card still needs

**Usage**

```
dev board seat need [flags] [card]
```

**Flags**

- `--seat <string>`: Answer for one seat by exit code: 0 dispatch allowed, 3 already counts or past the cap, 1 or 2 an error

**Arguments**

- `[card]`: The card

### dev board seat reset

Drop a seat and add it back open, for a token with seats.manage

**Usage**

```
dev board seat reset [card] [seat]
```

**Arguments**

- `[card]`: The card
- `[seat]`: The seat, such as code, style, test or recheck-code

## dev board token

Give a runner a Pomb role token: mint, and end it with revoke

### dev board token mint

Issue a role token to a runner the lead starts by hand

**Usage**

```
dev board token mint [flags]
```

**Flags**

- `--role <string>`: The role the token carries
- `--as <string>`: The runner the token is for
- `--hours <string>`: Hours the token lasts
- `--renew`: Renew a token that is already issued

### dev board token revoke

Revoke the role token that token mint issued as NAME

**Usage**

```
dev board token revoke [flags]
```

**Flags**

- `--as <string>`: The runner whose token to revoke
