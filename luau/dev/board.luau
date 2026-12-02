--!nonstrict
-- Strict typing is adopted folder by folder.
local config = require("@dev/config")
local dev_command = require("@dev/command")
local dev_os = require("@dev/os")
local text = require("@dev/text")

local DEFAULT_FIELD_PREFIX = "dev"

---The board seam: the column names, the card helpers and the one interface the
---`dev board` commands call, which a backend implements.
local M = {}

-- dev.board.claims requires this module, so the require waits for the first call
local function claims_module()
    return require("@dev/board/claims")
end

-- dev.cmd.board requires this module, so the require waits for the first call
local function cmd_board()
    return require("@dev/cmd/board")
end

-- dev.board.wiring requires this module, so the require waits for the first call
local function wiring()
    return require("@dev/board/wiring")
end

-- dev.board.land requires this module, so the require waits for the first call
local function land_module()
    return require("@dev/board/land")
end

-- dev.board.check requires this module, so the require waits for the first call
local function check_module()
    return require("@dev/board/check")
end

-- dev.board.review requires this module, so the require waits for the first call
local function review_module()
    return require("@dev/board/review")
end

export type ClaimOpts = {
    ---the seconds a Pomb grab or a lease claim lasts
    ttl: number,
    ---the caller's live fence, which renews the claim it names
    fence: number?,
    ---true when the claim lasts the ttl, false for the card-size minutes
    lease: boolean?,
    ---the card's children, which a Pomb grab refuses while open
    epic: { done: number, total: number }?,
}

export type Card = {
    ---the card's full id
    id: string,
    ---the card's title
    name: string,
    ---the name of the column it sits in
    column: string,
    ---the name of the swimlane it sits in, nil on a board with one lane
    lane: string?,
    ---whether that column is one of finished cards
    done: boolean?,
    ---the colour's palette label, or `unsized`
    size: string,
    ---the colour's standard value (`yellow`, `green`, `blue`, `red`, `white`), nil when the card
    ---has none
    color: string?,
    ---the card's labels
    labels: { string },
    ---the card's description, nil when it has none
    description: string?,
    ---who holds the card while its owner lease is live
    claimant: string?,
    ---the fence of that claim, nil when no claim is live
    claim_fence: number?,
    ---the session that is responsible, or `member ID` for a member account, nil when none is set
    responsible: string?,
    ---the card's due date as `YYYY-MM-DD`, nil when none is set
    due: string?,
    ---`epic` for an epic, `task` otherwise
    kind: string?,
    ---the children of an epic, nil when the card is not one
    epic: { done: number, total: number }?,
    ---the run commands in its checks rows, empty when it has none
    checks: { string },
    ---the guard rails its allow field lifts, empty when it has none
    allow: { string },
    ---the tests its tests field names, empty when it has none
    tests: { string },
    ---the files its files field names, empty when it has none
    files: { string },
    ---its Done when outcomes, empty when it has none
    outcomes: { Outcome },
    ---true when the board sent outcomes dev cannot read, so `outcomes` may be short
    outcomes_unreadable: boolean?,
}

export type Outcome = {
    ---the outcome's id
    id: string,
    ---what has to be true
    name: string,
    ---whether it is ticked
    done: boolean,
}

export type Event = {
    ---`task_added`, `task_moved`, `task_updated` or `comment_added`
    kind: string,
    ---the card it happened to
    task_id: string,
    ---the name of the column the card sits in after the event, nil when it left for another board
    column: string?,
    ---the name of the column a moved card left
    from_column: string?,
    ---`human` for the owner and `agent` for a token, nil when Pomb did not say
    actor: string?,
    ---when it happened, in seconds since the epoch, nil when Pomb did not say
    at: number?,
}

export type Events = {
    ---the cursor to send as `after` next
    cursor: string,
    ---the events, oldest first, empty when the wait timed out
    events: { Event },
}

export type ColumnRow = {
    ---the column's name
    name: string,
    ---whether a card in it counts as finished
    is_done: boolean,
    ---how many cards it holds at most, nil when it has no limit, and always nil on a local board
    wip_limit: number?,
    ---whether the board refuses outcome changes on a card in it, nil when the backend sends no
    ---such key and always nil on a local board
    outcomes_locked: boolean?,
}

export type OutcomeFields = {
    ---the new wording of the outcome
    name: string?,
    ---the new tick of the outcome
    done: boolean?,
}

---A string, a list of strings, a list of tables or `json.null`, which clears the field.
export type FieldValue = any

export type CardOpts = {
    ---whether the card was resolved from a card word, so a closed epic carries no child counts
    listed: boolean?,
}

export type CardsOpts = {
    ---read the paged task list, which leaves out the description, the outcomes and the colour
    summary: boolean?,
}

export type Backend = {
    ---the backend and board, as `status` prints them
    describe: (self: Backend) -> string,
    ---the link that opens the card, nil on a board with no host
    card_url: ((self: Backend, id: string) -> string)?,
    ---the names of the columns marked finished, in board order, or nil and a message
    done_columns: (self: Backend) -> ({ string }?, string?),
    ---the `[board.columns]` map the runner resolves into `stages`
    column_map: { [string]: string }?,
    ---the column set of this run, which the runner sets before a command
    stages: Stages?,
    ---whether the board keeps time entries, false on a local board
    timed: boolean?,
    ---the card with that id, or nil and a message
    card: (self: Backend, id: string, opts: CardOpts?) -> (Card?, string?),
    ---every card in column order, or nil and a message, from the paged task list when `summary`
    ---is set
    cards: (self: Backend, opts: CardsOpts?) -> ({ Card }?, string?),
    ---the names of the lanes in board order, empty on a board with fewer than two lanes, or nil
    ---and a message
    lanes: (self: Backend) -> ({ string }?, string?),
    ---whether the board defines the custom field with that key, or nil and a message
    has_field: (self: Backend, key: string) -> (boolean?, string?),
    ---the top unclaimed, unblocked card of that column without needs:human, or nil and a message
    ---when it failed, narrowed by opts.label, opts.max_size and opts.lane
    next: (self: Backend, column: string, opts: NextOpts?) -> (Card?, string?),
    ---the new card, or with `once` the open card of that name and true when one existed
    add: (
        self: Backend,
        name: string,
        column: string,
        opts: AddOpts?
    ) -> (Card?, string?, boolean?),
    ---the time each card entered its column, as an RFC 3339 stamp by card id, or nil and a message
    entered: (self: Backend) -> ({ [string]: string }?, string?),
    ---the card given the palette colour of that value, checked against the claim's fence when one
    ---is given
    set_size: (self: Backend, id: string, color: string, fence: number?) -> (boolean?, string?),
    ---the card's due date set to that `YYYY-MM-DD` date, or cleared when the date is nil, checked
    ---against the claim's fence when one is given
    set_due: (self: Backend, id: string, date: string?, fence: number?) -> (boolean?, string?),
    ---the card's whole label list replaced, checked against the claim's fence when one is given
    set_labels: (
        self: Backend,
        id: string,
        labels: { string },
        fence: number?
    ) -> (boolean?, string?),
    ---an outcome appended to the card, checked against the claim's fence when one is given
    add_outcome: (self: Backend, id: string, text: string, fence: number?) -> (boolean?, string?),
    ---the wording or the tick of the outcome with that id changed, checked against the claim's
    ---fence when one is given
    set_outcome: (
        self: Backend,
        id: string,
        outcome: string,
        fields: OutcomeFields,
        fence: number?
    ) -> (boolean?, string?),
    ---the outcome with that id removed from the card, checked against the claim's fence when one
    ---is given
    delete_outcome: (
        self: Backend,
        id: string,
        outcome: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's description replaced, checked against the claim's fence when one is given
    set_description: (
        self: Backend,
        id: string,
        text: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's title replaced, checked against the claim's fence when one is given
    set_name: (self: Backend, id: string, name: string, fence: number?) -> (boolean?, string?),
    ---the card's checks rows replaced by one row per command, checked against the claim's fence
    ---when one is given
    set_checks: (
        self: Backend,
        id: string,
        runs: { string },
        fence: number?
    ) -> (boolean?, string?),
    ---the custom field with that key replaced whole by the value, where json.null clears it,
    ---checked against the claim's fence when one is given
    set_field: (
        self: Backend,
        id: string,
        key: string,
        value: FieldValue,
        fence: number?
    ) -> (boolean?, string?),
    ---a comment added to the card, of kind agent unless opts names one, checked against the
    ---claim's fence when one is given
    note: (
        self: Backend,
        id: string,
        body: string,
        fence: number?,
        opts: NoteOpts?
    ) -> (boolean?, string?),
    ---time logged on the card in the role, or nil and why not
    log_time: (
        self: Backend,
        id: string,
        minutes: number,
        role: string,
        note: string?
    ) -> (boolean?, string?),
    ---the seat named SEAT taken by NAME and answered with `approved` or `changes_needed` at the
    ---revision, or nil, Pomb's refusal and `no_seat` when the card has no such seat and the token
    ---cannot add it, nil on a board with no seats
    seat_verdict: ((
        self: Backend,
        id: string,
        seat: string,
        name: string,
        verdict: string,
        revision: string
    ) -> (boolean?, string?, SeatReason?))?,
    ---the seats the card holds, each with its name, holder, role, verdict and revision, a nil
    ---verdict and revision before an answer, an empty list for a card with no seats, or nil and
    ---why the read failed. The field is optional: it is nil on a board with no seats
    seats: (self: Backend, id: string) -> ({ Seat }?, string?),
    ---the seat SEAT dropped and added back open, with the seat it held before as the fourth value
    ---(nil when the card had none), or nil, Pomb's refusal and `seats.manage` when Pomb refused
    ---the drop or the add for that permission. The field is optional: it is nil on a board with
    ---no seats
    reset_seat: ((self: Backend, id: string, seat: string) -> (boolean?, string?, string?, Seat?))?,
    ---a structured question posted on the card, which Pomb moves to Blocked with needs:human, or
    ---nil and Pomb's refusal
    ask: (self: Backend, id: string, question: Ask, fence: number?) -> (boolean?, string?),
    ---the card's open question answered with the choice and the owner's quote, so Pomb moves the
    ---card to that choice's column, or nil and a message. With `question`, a prefix of one open
    ---question's id, only that question is answered
    answer: (
        self: Backend,
        id: string,
        choice: number,
        quote: string,
        fence: number?,
        question: string?
    ) -> (boolean?, string?),
    ---the card's comments, oldest first
    comments: (self: Backend, id: string) -> ({ Comment }?, string?),
    ---the card's history events, newest first
    history: (self: Backend, id: string) -> ({ HistoryEvent }?, string?),
    ---the last move into Verify and into Done of each Done card, read from one export, or nil and
    ---a message
    dwell: (self: Backend) -> ({ Dwell }?, string?),
    ---the body of one of the caller's own comments replaced, or nil and a message
    edit_note: (self: Backend, id: string, comment: string, body: string) -> (boolean?, string?),
    ---one of the caller's own comments deleted, or nil and a message
    delete_note: (self: Backend, id: string, comment: string) -> (boolean?, string?),
    ---the card moved to the recycle bin, or nil and a message when the backend refuses
    bin: ((self: Backend, id: string) -> (boolean?, string?))?,
    ---the cards waiting in the recycle bin, or nil and a message
    binned: ((self: Backend) -> ({ { id: string, name: string, restores_to: string } }?, string?))?,
    ---the name of the column the binned card came back to, or nil and a message
    restore: ((self: Backend, id: string) -> (string?, string?))?,
    ---a link of that kind (`blocked_by`, `blocks`, `related` or `parent`, which names the other
    ---card as the epic) from the card to the card with that full id, which may sit on another
    ---board; linking twice changes nothing
    link: (self: Backend, id: string, kind: string, other: string) -> (boolean?, string?),
    ---the links the card holds plus a `blocks`, `related` or `child` entry for each link another
    ---card holds on it, in the order the backend gives them
    links: (self: Backend, id: string) -> ({ Link }?, string?),
    ---the link of that kind from the card to the card with that full id removed, or nil and a
    ---message when the card holds no such link or the backend refuses the change
    unlink: (self: Backend, id: string, kind: string, other: string) -> (boolean?, string?),
    ---the files the card holds, oldest first, or nil and a message
    attachments: (self: Backend, id: string) -> ({ Attachment }?, string?),
    ---the file at that path uploaded to the card, or nil and the backend's refusal as it words it
    attach: (self: Backend, id: string, path: string) -> (Attachment?, string?),
    ---the open questions addressed to the calling token, oldest first, or nil and a message
    questions: (self: Backend) -> ({ OpenQuestion }?, string?),
    ---the attachment with that full id removed, or nil and a message
    detach: (self: Backend, id: string, attachment: string) -> (boolean?, string?),
    ---the card's responsible session set to that name, or cleared when the name is nil, checked
    ---against the claim's fence when one is given, or nil and the backend's refusal
    set_responsible: (
        self: Backend,
        id: string,
        name: string?,
        fence: number?
    ) -> (boolean?, string?),
    ---the card turned into an epic, checked against the claim's fence when one is given, or nil
    ---and the backend's refusal, as for a card that is already an epic
    make_epic: (self: Backend, id: string, fence: number?) -> (boolean?, string?),
    ---the card's epic and the count of its children
    family: (self: Backend, id: string) -> (Family?, string?),
    ---every card labelled needs:human on the boards the token sees, newest column entry first,
    ---with the names of the boards whose cards the token could not read, or nil and a message
    needs_human: (self: Backend) -> ({ HumanCard }?, ({ string } | string)?),
    ---the backend of another board on the same server, or nil and a message
    other_board: (self: Backend, name: string) -> (Backend?, string?),
    ---the names of the boards the token sees, in the server's order, or nil and a message
    boards: (self: Backend) -> ({ string }?, string?),
    ---the columns of the named board, or of this one when nil, in board order, or nil and a
    ---message
    columns: (self: Backend, name: string?) -> ({ ColumnRow }?, string?),
    ---the events after the cursor, oldest first, held up to `timeout` seconds
    wait: (
        self: Backend,
        after: string?,
        kinds: { string }?,
        timeout: number?
    ) -> (Events?, string?, string?, boolean?),
    ---the card moved to a column, or nil, a message and `full` when Pomb refuses it at a limit,
    ---or nil, no message and `no_column` or `no_lane` when the board lacks it, which
    ---`move_refusal` writes
    move: (
        self: Backend,
        id: string,
        column: string,
        opts: MoveOpts?
    ) -> (boolean?, string?, MoveReason?),
    ---the card moved to a column of the Pomb board `name` after both boards' palettes and field
    ---keys were read, or nil and a message, or nil, no message, a reason and its detail, which
    ---`cross_move_refusal` writes
    move_to_board: (
        self: Backend,
        id: string,
        name: string,
        column: string,
        opts: MoveOpts?
    ) -> (boolean?, string?, CrossMoveReason?, string?),
    ---the column and group limits the board holds, or those of the Pomb board named `name`, empty
    ---on a board with none, or nil and a message
    limits: (self: Backend, name: string?) -> (any, string?),
    ---the fence of the owner grab, renewed when the caller's live fence is given
    claim: (self: Backend, id: string, claimant: string, opts: ClaimOpts) -> (number?, string?),
    ---the owner lease ended, or nil, a message, or for a fixed refusal nil, no message, its reason
    ---and the detail the sentence names (the holder, or the card id), which `release_refusal`
    ---writes
    release: (
        self: Backend,
        id: string,
        fence: number
    ) -> (boolean?, string?, ReleaseReason?, string?),
    ---the pid of a detached loop that renews the owner lease every tick until the state file
    ---loses the fence or the ticks run out
    keepalive: (
        self: Backend,
        id: string,
        fence: number,
        ticks: number,
        state: string,
        name: string
    ) -> (number?, string?),
}

export type Link = {
    ---`blocked_by`, `blocks`, `related`, `parent` or `child`, as seen from the card
    kind: string,
    ---the other card's full id
    id: string,
    ---the other card's board name, nil for the card's own board
    board: string?,
}

export type Attachment = {
    ---the attachment's full id
    id: string,
    ---the file name
    name: string,
    ---the size in bytes
    size: number,
}

export type OpenQuestion = {
    ---the full id of the card that holds the question
    card: string,
    ---the card's title
    title: string,
    ---the name of the card's board
    board: string,
    ---the name of the card's column
    column: string,
    ---the full id of the question's comment
    comment: string,
    ---the question
    text: string,
    ---who asked it
    asker: string,
    ---whole seconds since it was asked
    seconds: number,
}

export type Family = {
    ---the epic the card is part of
    parent: { id: string, name: string }?,
    ---whether the card is an epic, Pomb's kind epic or a card with children
    epic: boolean,
    ---how many of the card's children are done, nil when it has none
    children: Children?,
}

export type Children = {
    ---how many children are done
    done: number,
    ---how many children there are
    total: number,
    ---each child, when the backend lists them
    items: { Child }?,
}

export type Child = {
    ---the child's full id
    id: string,
    ---the child's title
    name: string,
    ---the name of the child's board, nil on the epic's own board
    board: string?,
    ---the name of the child's column
    column: string?,
    ---whether the child is done
    done: boolean,
}

export type HumanCard = {
    ---the name of the card's board
    board: string,
    ---the card's full id
    id: string,
    ---the epic's name, `-` for none or unreadable
    epic: string,
    ---the card's title
    name: string,
    ---when the card entered its column, as an RFC 3339 stamp, empty when unknown
    entered: string,
}

export type NoteOpts = {
    ---the comment's kind, lowercase
    kind: string?,
    ---the label the comment is written under
    author: string?,
}

export type MoveOpts = {
    ---the claim fence the move is checked against
    fence: number?,
    ---the zero-based place in the column and lane, the top when nil
    position: number?,
    ---the name of the lane to move the card to, its own lane when nil
    lane: string?,
    ---whether Pomb skips the column and group limits, true for a trunk-blocker
    force: boolean?,
    ---whether the card already sits in its own board's Done column, which lets a move to another
    ---board end in that board's Done column
    closed: boolean?,
}

export type Dwell = {
    ---the card's full id
    id: string,
    ---seconds since the epoch of the card's last move into Verify
    verify: number,
    ---seconds since the epoch of the card's last move into Done
    done: number,
}

export type HistoryEvent = {
    ---when it happened, as an RFC 3339 stamp
    at: string,
    ---what it records, such as `moved`
    kind: string,
    ---the value it replaced, when it changed one
    from: string?,
    ---the value it set, when it changed one
    to: string?,
    ---who caused it, the account name or `api-token`
    actor: string,
    ---the name of the token that made it, nil for a browser session
    token: string?,
}

export type Comment = {
    ---the comment's full id
    id: string,
    ---the token's name, else the kind of actor that wrote it
    who: string,
    ---when it was written, as an RFC 3339 stamp
    at: string,
    ---its text
    body: string,
    ---its kind tag, when it has one
    kind: string?,
    ---the role label it was written under, when it has one
    author: string?,
    ---the kind of actor that wrote it, `human` or `agent`, when known
    actor: string?,
    ---the structured question the comment holds, with its answer once given
    question: Question?,
}

export type Question = {
    ---the question
    text: string,
    ---how the question was answered, nil while it is open
    answer: { [string]: any }?,
}

export type Seat = {
    ---the seat's name
    name: string,
    ---the credential that holds the seat, nil when none
    holder: string?,
    ---the role the seat is for
    role: string?,
    ---`approved` or `changes_needed`, nil before an answer
    verdict: string?,
    ---the change the holder suggests with the verdict
    revision: string?,
}

export type Ask = {
    ---the question
    text: string?,
    ---the choices in order, each with the column the card moves to
    choices: { { label: string, column: string } },
    ---the number of the recommended choice
    recommended: number?,
    ---why the agent cannot decide alone
    why: string?,
}

export type NextOpts = {
    ---the label the card must carry
    label: string?,
    ---the most Pomodori the card may be, nil for any size
    max_size: number?,
    ---the name of the lane the card must sit in
    lane: string?,
}

export type AddOpts = {
    ---the card's description
    description: string?,
    ---the standard value of the palette colour to give it
    color: string?,
    ---the run commands to give it, one checks row each
    checks: { string },
    ---the Done when outcomes to give it, one subtask each
    outcomes: { string }?,
    ---whether to create it as an epic
    epic: boolean?,
    ---the name of the lane to put it in
    lane: string?,
    ---whether to return the open card of that name instead of adding a second
    once: boolean?,
}

export type Highlight = {
    ---the label to highlight
    label: string,
    ---the colour as `#rrggbb`
    color: string,
}

export type Layout = {
    ---a card added, or with `once` the open card of that name and true when one existed
    add: (
        self: Layout,
        name: string,
        column: string,
        opts: AddOpts?
    ) -> (Card?, string?, boolean?),
    ---whether the board exists, or nil and a message
    find: (self: Layout) -> (boolean?, string?),
    ---why the call that wrote the message failed, nil when the backend recorded no reason
    failure: (self: Layout, message: string?) -> any,
    ---the board made, with the name of the template it came from
    create: (self: Layout) -> (boolean?, string?),
    ---the board's columns, colours and cards
    read: (self: Layout) -> (LayoutState?, string?),
    ---a column at the end
    add_column: (self: Layout, name: string, is_done: boolean) -> (boolean?, string?),
    ---a column given a new name, its cards kept
    rename_column: (self: Layout, id: string, name: string) -> (boolean?, string?),
    ---a column moved, 0 first
    move_column: (self: Layout, id: string, position: number) -> (boolean?, string?),
    ---a column made the one of finished cards
    mark_done: (self: Layout, id: string) -> (boolean?, string?),
    ---a column made the one of cards waiting on an answer, third value true when it changed one
    mark_blocked: (self: Layout, id: string) -> (boolean?, string?, boolean?),
    ---a column given a stage, third value true when it wrote one
    set_stage: (self: Layout, id: string, stage: string) -> (boolean?, string?, boolean?),
    ---a column that refuses outcome changes, third value true when it wrote the lock
    lock_outcomes: (self: Layout, id: string) -> (boolean?, string?, boolean?),
    ---a colour's label, description, default flag or enabled flag
    set_color: (self: Layout, id: string, fields: { [string]: any }) -> (boolean?, string?),
    ---the labels highlighted by this call, empty when all were, false when the board has no label
    ---settings, or nil and a message
    add_highlights: (self: Layout, wanted: { Highlight }) -> ({ string } | false | nil, string?),
    ---a card's name or colour
    set_card: (self: Layout, id: string, fields: { [string]: any }) -> (boolean?, string?),
    ---the checks field defined on the board
    add_checks_field: (self: Layout) -> (boolean?, string?),
    ---the allow, tests or files field defined on the board
    add_card_field: (self: Layout, name: string) -> (boolean?, string?),
    ---the standard agent roles granted to the board, the names this call created, or false when
    ---the board has no roles. A refusal for a missing permission names it in the third value, as
    ---`roles.grant`, or `roles.unreadable` when the roles list could not be read
    add_roles: (self: Layout) -> (({ string } | false)?, string?, string?),
    ---the reviewer seats this call added to the board's default seats, empty when all were held,
    ---false when the board has no seats. A refusal for a missing permission names it in the third
    ---value, as `seats.manage`
    add_seats: (self: Layout, names: { string }) -> ({ string } | false | nil, string?, string?),
    ---the limit groups the board holds, false when the board has no limits to set, or nil and a
    ---message
    limit_groups: (self: Layout) -> ({ { [string]: any } } | false | nil, string?),
    ---the columns named made one limit group of cards
    add_limit_group: (self: Layout, names: { string }, limit: number) -> (boolean?, string?),
    ---the limit group `id` set to the columns named, keeping its limit
    narrow_limit_group: (
        self: Layout,
        id: string,
        names: { string },
        limit: number
    ) -> (boolean?, string?),
    ---the limit mode the board GET names, `warn` when it names none, or nil and a message
    limit_mode: (self: Layout) -> (string?, string?),
    ---the board's limit mode set to `refuse` or `warn`
    set_limit_mode: (self: Layout, mode: string) -> (boolean?, string?),
    ---a lane made last in the board's lane order
    add_lane: (self: Layout, name: string) -> (boolean?, string?),
}

export type LayoutColumn = {
    ---the column's id
    id: string,
    ---the column's name
    name: string,
    ---whether a card in it counts as finished
    is_done: boolean,
    ---whether it holds the cards waiting on an answer, nil when the backend sends no such key
    is_blocked: boolean?,
    ---the stage the column holds, nil when it holds none
    stage: string?,
    ---whether the board refuses outcome changes on a card in it, nil when the backend sends no
    ---such key
    outcomes_locked: boolean?,
}

export type LayoutColor = {
    ---the colour's id
    id: string,
    ---the colour's palette value
    value: string,
    ---the colour's label
    label: string,
    ---the colour's description
    description: string,
    ---whether new cards take this colour
    is_default: boolean,
    ---whether the colour is in use
    enabled: boolean,
}

export type LayoutState = {
    ---the columns in board order
    columns: { LayoutColumn },
    ---the palette
    colors: { LayoutColor },
    ---every card
    cards: { { id: string, name: string, color_id: string? } },
    ---whether the board has the checks field
    has_checks: boolean,
    ---the allow, tests and files fields the board has, by name
    card_fields: { [string]: boolean },
    ---the names of the board's lanes in board order
    lanes: { string }?,
}

---The name of the custom field that holds a card's checks.
M.CHECKS_FIELD = "checks"

---The name of the custom field that holds the guard rails a card lifts.
M.ALLOW_FIELD = "allow"

---The name of the custom field that holds the tests a tests card names.
M.TESTS_FIELD = "tests"

---The name of the custom field that holds the files a card names.
M.FILES_FIELD = "files"

---The names of the card fields that init defines after the checks field, in order.
M.CARD_FIELDS = { M.ALLOW_FIELD, M.TESTS_FIELD, M.FILES_FIELD }

---Return the key a Pomb board gives the custom field `name`.
---
---The key is the `[board.pomb] field_prefix` of the user config, `dev` when the key is unset or
---empty, a dot and the name.
---@param name string one of the four field names
---@return string key the key on the wire
function M.field_key(name)
    local prefix = config.user("board.pomb.field_prefix")
    if type(prefix) ~= "string" or prefix == "" then
        prefix = DEFAULT_FIELD_PREFIX
    end
    return prefix .. "." .. name
end

---The words the allow field holds, in the order dev sends them.
M.ALLOW_WORDS = { "test-edits", "ci-edits" }

---The word that clears the allow field.
M.ALLOW_NONE = "none"

---The key of the checks table column that holds the command to run.
M.CHECKS_RUN = "run"

---The actors a comment or an owner can be, by role.
M.ACTOR = { AGENT = "agent", HUMAN = "human" }

---The limit modes of a board: `refuse` refuses a move over a limit, `warn` lets it through.
M.LimitMode = { REFUSE = "refuse", WARN = "warn" }

export type MoveReason = "full" | "no_column" | "no_lane"

---The reasons a move names beside its message when the refusal is a fixed one.
M.MoveReason = { FULL = "full", NO_COLUMN = "no_column", NO_LANE = "no_lane" }

export type CrossMoveReason = "palette" | "fields" | "no_column" | "done"

---The reasons a move to another board names beside its detail when the refusal is a fixed one.
M.CrossMoveReason =
    { PALETTE = "palette", FIELDS = "fields", NO_COLUMN = "no_column", DONE = "done" }

---Write why a move to another board was refused, from the reason the backend named.
---@param reason CrossMoveReason? the reason the backend named
---@param detail string? what differs, the palette colours or the field keys
---@param name string the target board's name
---@param column string the column of the move
---@return string message the text
function M.cross_move_refusal(reason, detail, name, column)
    if reason == M.CrossMoveReason.PALETTE then
        return "Board " .. name .. " has a different palette (" .. detail .. ")."
    elseif reason == M.CrossMoveReason.FIELDS then
        return "Board " .. name .. " lacks the field keys " .. detail .. "."
    elseif reason == M.CrossMoveReason.DONE then
        return "Column "
            .. column
            .. " of board "
            .. name
            .. " is a Done column, and only a card already in Done moves into it."
            .. " Move the card to another column and close it there."
    end
    return "Board " .. name .. " has no " .. column .. " column."
end

export type SeatReason = "no_seat" | "held"

---The reason a seat verdict names beside its message when the card lacks the seat.
M.SeatReason = { NO_SEAT = "no_seat", HELD = "held" }

export type ReleaseReason = "held_by_member" | "no_card" | "not_held"

---The reasons a claim release names beside its message when the refusal is a fixed one.
M.ReleaseReason = { HELD_BY_MEMBER = "held_by_member", NO_CARD = "no_card", NOT_HELD = "not_held" }

---Write why a move was refused, from the reason the backend named.
---@param reason MoveReason? the reason the backend named
---@param why string? the backend's message, which a reason code leaves out
---@param column string the column of the move
---@param lane string? the lane of the move
---@return string message the text
function M.move_refusal(reason, why, column, lane)
    if reason == M.MoveReason.NO_COLUMN then
        return "The board has no " .. column .. " column. Run `dev board init`."
    elseif reason == M.MoveReason.NO_LANE then
        return "The board has no " .. lane .. " lane."
    end
    return text.sentence(why)
end

---Write why Pomb refused the seat verdict.
---@param reason SeatReason? the reason the backend named
---@param why string the backend's message
---@param seat string the seat of the verdict
---@param card string the card's short id, which the reset command names
---@return string message the text
function M.seat_refusal(reason, why, seat, card)
    if reason == M.SeatReason.NO_SEAT then
        return string.format(
            "The card has no %s seat and this token cannot add one (%s). The claim adds the seats, so take the card with dev board take first.",
            seat,
            why
        )
    end
    if reason == M.SeatReason.HELD then
        return string.format(
            "The %s seat is held by another credential (%s). A lead frees it with `dev board seat reset %s %s`.",
            seat,
            why,
            card,
            seat
        )
    end
    return text.sentence(why)
end

export type FileReason =
    "make_dir"
    | "write"
    | "not_token_file"
    | "delete"
    | "protect"
    | "lock"
    | "read"
    | "not_json"

---The fixed reasons a state file could not be used, named beside no message.
M.FileReason = {
    MAKE_DIR = "make_dir",
    WRITE = "write",
    NOT_TOKEN_FILE = "not_token_file",
    DELETE = "delete",
    PROTECT = "protect",
    LOCK = "lock",
    READ = "read",
    NOT_JSON = "not_json",
}

local function with_cause(base, why)
    if why then
        return base .. ": " .. (text.trim(why):gsub("%.$", "")) .. "."
    end
    return base .. "."
end

---Write why a state file could not be used, from the reason.
---@param reason FileReason? the fixed reason
---@param why string? the lower layer's message, which a reason code leaves out
---@param detail string? the path or directory the reason names
---@return string message the text
function M.file_refusal(reason, why, detail)
    local Reason = M.FileReason
    if reason == Reason.MAKE_DIR then
        return "Cannot make " .. detail .. "."
    elseif reason == Reason.WRITE then
        return with_cause("Cannot write " .. detail, why)
    elseif reason == Reason.LOCK then
        return with_cause("Cannot lock " .. detail, why)
    elseif reason == Reason.READ then
        return with_cause("Cannot read " .. detail, why)
    elseif reason == Reason.NOT_JSON then
        return detail .. " is not valid JSON."
    elseif reason == Reason.NOT_TOKEN_FILE then
        return "The token file " .. detail .. " is not a token file."
    elseif reason == Reason.DELETE then
        return "Cannot delete " .. detail .. "."
    elseif reason == Reason.PROTECT then
        return "Cannot protect " .. detail .. "."
    end
    return text.sentence(why)
end

export type TransportReason =
    "unreachable"
    | "unreadable"
    | "refused"
    | "expired"
    | "denied"
    | "unassigned"
    | "exceeds"
    | "locked"
    | "pass_timeout"
    | "pass_entry"
    | "pass_empty"
    | "no_column"
    | "no_lane"
    | "no_colour"
    | "no_board"
    | "unlisted_board"
    | "no_fence"
    | "no_token"
    | "roles_not_held"
    | "roles_no_board"
    | "roles_quota"
    | "not_yours"
    | "needs_lead"

---The fixed reasons a Pomb request or its token could not be used.
M.TransportReason = {
    UNREACHABLE = "unreachable",
    UNREADABLE = "unreadable",
    REFUSED = "refused",
    EXPIRED = "expired",
    DENIED = "denied",
    UNASSIGNED = "unassigned",
    EXCEEDS = "exceeds",
    LOCKED = "locked",
    PASS_TIMEOUT = "pass_timeout",
    PASS_ENTRY = "pass_entry",
    PASS_EMPTY = "pass_empty",
    NO_COLUMN = "no_column",
    NO_LANE = "no_lane",
    NO_COLOUR = "no_colour",
    NO_BOARD = "no_board",
    UNLISTED_BOARD = "unlisted_board",
    NO_FENCE = "no_fence",
    NO_TOKEN = "no_token",
    ROLES_NOT_HELD = "roles_not_held",
    ROLES_NO_BOARD = "roles_no_board",
    ROLES_QUOTA = "roles_quota",
    NOT_YOURS = "not_yours",
    NEEDS_LEAD = "needs_lead",
}

local UNAVAILABLE = "Board unavailable: "
local BOARD_REFUSED = "Board refused: "
local SERVER_ERROR = 500
local LOCKED_DEFAULT = "comments, moves, edits, reorders and resizes are refused"
    .. " until the owner answers and the label that locks it is removed"

local CURL_EXITS = { resolve = 6, connect = 7, timeout = 28, tls = 35 }
local CURL_OTHER = 1

local function token_name(detail)
    return detail.role and ("This token (role " .. detail.role .. ")") or "This token"
end

---Name the curl exit code a failed `dev.http` request stands for, which the
---unreachable message names.
---@param kind string? the failure kind `dev.http` returned
---@return integer code 6 for resolve, 7 for connect, 28 for timeout, 35 for tls, else 1
function M.curl_exit(kind)
    return CURL_EXITS[kind] or CURL_OTHER
end

---Write why Pomb or its token could not be used, from the reason.
---@param reason TransportReason the fixed reason
---@param detail table<string, any>? what the reason names: url and code, status and message, permission, board_id, role, action, entry, name, names, id or message
---@return string message the text
function M.transport_refusal(reason, detail)
    local Reason = M.TransportReason
    detail = detail or {}
    if reason == Reason.UNREACHABLE then
        return UNAVAILABLE .. "Cannot reach " .. detail.url .. " (curl exit " .. detail.code .. ")."
    elseif reason == Reason.UNREADABLE then
        return UNAVAILABLE .. "Pomb sent an answer dev cannot read."
    elseif reason == Reason.REFUSED then
        local prefix = detail.status < SERVER_ERROR and BOARD_REFUSED or UNAVAILABLE
        return prefix .. with_cause("Pomb answered " .. detail.status, detail.message)
    elseif reason == Reason.EXPIRED then
        return UNAVAILABLE .. "The role token expired. Mint it again from its issuer."
    elseif reason == Reason.DENIED then
        return BOARD_REFUSED
            .. "Pomb answered 403. "
            .. token_name(detail)
            .. " lacks the "
            .. detail.permission
            .. " permission on every board. Use a token that has it."
    elseif reason == Reason.UNASSIGNED then
        return BOARD_REFUSED
            .. token_name(detail)
            .. " has the "
            .. detail.permission
            .. " permission but is not assigned to board "
            .. detail.board_id
            .. ". Add the board to the token."
    elseif reason == Reason.EXCEEDS then
        return BOARD_REFUSED
            .. with_cause(
                "Pomb answered 403",
                "the " .. detail.role .. " role cannot " .. detail.action
            )
    elseif reason == Reason.LOCKED then
        return with_cause("Pomb locked this card", detail.message or LOCKED_DEFAULT)
    elseif reason == Reason.PASS_TIMEOUT then
        return UNAVAILABLE .. "Pass timed out."
    elseif reason == Reason.PASS_ENTRY then
        return UNAVAILABLE .. "Pass is locked or has no entry " .. detail.entry .. "."
    elseif reason == Reason.PASS_EMPTY then
        return UNAVAILABLE .. "Pass gave a token that is empty or not plain text."
    elseif reason == Reason.NO_COLUMN then
        return UNAVAILABLE .. "The board has no " .. detail.name .. " column."
    elseif reason == Reason.NO_LANE then
        return UNAVAILABLE .. "The board has no " .. detail.name .. " lane."
    elseif reason == Reason.NO_COLOUR then
        return UNAVAILABLE .. "The board has no " .. detail.name .. " colour."
    elseif reason == Reason.NO_BOARD then
        return UNAVAILABLE .. "Pomb has no board named " .. detail.name .. "."
    elseif reason == Reason.UNLISTED_BOARD then
        return UNAVAILABLE
            .. "Pomb lists no board named "
            .. detail.name
            .. " for this token, which is assigned only to "
            .. (#detail.names > 0 and table.concat(detail.names, ", ") or "no boards")
            .. ". If the board exists, add it to the token."
    elseif reason == Reason.NO_FENCE then
        return UNAVAILABLE .. "Pomb sent an owner with no fence."
    elseif reason == Reason.NO_TOKEN then
        return UNAVAILABLE .. "Pomb sent no usable token."
    elseif reason == Reason.ROLES_NOT_HELD then
        return BOARD_REFUSED
            .. "The token"
            .. (detail.role and (" (role " .. detail.role .. ")") or "")
            .. " does not hold board "
            .. detail.name
            .. " ("
            .. detail.id
            .. "), so it cannot be granted the standard roles. Add the board to the token."
    elseif reason == Reason.ROLES_NO_BOARD then
        return BOARD_REFUSED
            .. text.sentence(
                "Board "
                    .. detail.name
                    .. " does not exist on Pomb. It cannot be granted the standard roles. "
                    .. detail.message
            )
    elseif reason == Reason.ROLES_QUOTA then
        return BOARD_REFUSED
            .. text.sentence(
                "The account is over its quota. The standard roles cannot be created. "
                    .. detail.message
            )
    elseif reason == Reason.NOT_YOURS then
        return "That comment is not yours to change."
    elseif reason == Reason.NEEDS_LEAD then
        return "Pomb refused the delete. It needs subtasks.delete, which only the lead token holds. "
            .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml."
    end
    error("unknown transport reason " .. tostring(reason))
end

---Tell whether Pomb answered 403 because the token may not change the board, by the status the
---backend recorded for the failure. A card lock and a token not assigned to the board are 403s
---that a lead token does not mend.
---@param failure dev.board.pomb.Failure? the failure `Backend:failure` returned, with its reason and detail
---@return boolean forbidden true when a token with more permissions would be let through
function M.forbidden(failure)
    if type(failure) ~= "table" then
        return false
    end
    local Reason = M.TransportReason
    local reason, detail = failure.reason, failure.detail or {}
    local mendable = reason == Reason.REFUSED or reason == Reason.DENIED or reason == Reason.EXCEEDS
    return mendable and detail.status == 403
end

---Write why a claim was not released, from the reason the backend named.
---@param reason ReleaseReason? the reason the backend named
---@param why string? the backend's message, which a reason code leaves out
---@param detail string? the holder or the card id the backend named
---@param fence integer? the fence of the release
---@return string message the text
function M.release_refusal(reason, why, detail, fence)
    local Reason = M.ReleaseReason
    if reason == Reason.HELD_BY_MEMBER then
        return "The card is held by " .. detail .. ". Only that member can release it in Pomb."
    elseif reason == Reason.NO_CARD then
        return "The board has no card " .. detail .. "."
    elseif reason == Reason.NOT_HELD then
        return "The claim on " .. detail .. " is not held with fence " .. tostring(fence) .. "."
    end
    return text.sentence(why)
end

---The label of a card that waits on the owner, which `stale` lists apart at any age.
M.NEEDS_HUMAN = "needs:human"

---The label of a card that waits on a higher tier.
M.NEEDS_LEAD = "needs:lead"

---The label of a card whose plan a planner must check, which escalates to `needs:lead`.
M.NEEDS_PLANNER = "needs:planner"

---The label of a card an agent decided in place of a `needs:human` question, which `audit` lists.
M.DECIDED_BY_AGENT = "decided-by-agent"

---The Blocked escalation label that each `--for` word of `next` and `wait` matches.
M.BLOCKED_LABELS = { planner = M.NEEDS_PLANNER, lead = M.NEEDS_LEAD }

---The label `discard` puts on a card it drops, which a Done card may carry unticked.
M.DISCARDED = "discarded"

---The label of a run card, which holds a session's orders and never comes up as the next card.
M.RUN = "run"

---The prefix of a run card's name, which `run --end` looks for.
M.RUN_NAME = "run "

---The label of a card whose change unblocks every landing, which skips the in-flight limits.
M.TRUNK_BLOCKER = "trunk-blocker"

---The label of a card that ships no change, which moves to Done with no proof.
M.NO_CHANGE = "no-change"

---The names in a multiline text field, one per line.
---@param value string|string[]|nil the field's value
---@return string[] names the non-blank lines, empty for any other value
function M.names(value)
    local names = {}
    if type(value) == "string" then
        for line in value:gmatch("[^\r\n]+") do
            if line:find("%S") then
                names[#names + 1] = line
            end
        end
    elseif type(value) == "table" then
        for _, name in ipairs(value) do
            if type(name) == "string" then
                names[#names + 1] = name
            end
        end
    end
    return names
end

---Find the newest question comment that nothing answers yet.
---@param comments Comment[] the card's comments, oldest first
---@return Comment? open the newest question, nil when none is open
function M.open_question(comments)
    for index = #comments, 1, -1 do
        local comment = comments[index]
        if comment.kind == M.NoteKind.QUESTION or comment.question then
            if comment.question and comment.question.answer then
                return nil
            end
            return comment
        end
        if comment.kind == M.NoteKind.DECISION or comment.actor == M.ACTOR.HUMAN then
            return nil
        end
    end
end

---Whether a card carries a label.
---@param card Card the card
---@param label string the label to look for
---@return boolean
function M.labelled(card, label)
    for _, word in ipairs(card.labels or {}) do
        if word == label then
            return true
        end
    end
    return false
end

---The name of the card that holds the landing turn.
M.TURN_NAME = "landing turn"

---Check whether a card is the landing turn card, which no agent takes.
---@param card Card the card
---@return boolean
function M.is_turn_card(card)
    return card.name == M.TURN_NAME
end

---Check that a name has the shape <repo>/<role>[/<card>].
---@param name string the agent name
---@return boolean
function M.agent_shape(name)
    local parts = 0
    for part in (name .. "/"):gmatch("([^/]*)/") do
        if not part:find("^[%w._-]+$") then
            return false
        end
        parts = parts + 1
    end
    return parts == 2 or parts == 3
end

---The role part of a name shaped <repo>/<role>[/<card>].
---@param name string? the agent name
---@return string? role the role, nil when the name has no role part
function M.agent_role(name)
    if type(name) ~= "string" or not M.agent_shape(name) then
        return nil
    end
    return name:match("^[^/]*/([^/]*)")
end

---The backends a project may name.
M.Backend = { POMB = "pomb", LOCAL = "local" }

---The kinds of card.
M.Kind = { EPIC = "epic", TASK = "task" }

---The kinds of link between two cards.
M.LinkKind = {
    BLOCKED_BY = "blocked_by",
    BLOCKS = "blocks",
    RELATED = "related",
    PARENT = "parent",
    CHILD = "child",
}

---The link kinds in the order help lists them.
M.LINK_KINDS = { M.LinkKind.BLOCKED_BY, M.LinkKind.BLOCKS, M.LinkKind.RELATED, M.LinkKind.PARENT }

---The fewest characters of a card id that name a card.
M.MIN_PREFIX = 8

---Test whether `word` is long enough, and made of hex digits and hyphens, to name a card.
---@param word string the word to test
---@return boolean named true when the word can be a card id or a prefix of one
function M.is_card_prefix(word)
    return #word >= M.MIN_PREFIX and word:find("^[%x-]+$") ~= nil
end

---The comment kinds, with question sent only by `ask`.
M.NoteKind = {
    DECISION = "decision",
    QUESTION = "question",
    BLOCKED = "blocked",
    STATUS = "status",
    DONE = "done",
}

---The comment kinds `note --kind` accepts, in the order help lists them.
M.NOTE_KINDS = {
    M.NoteKind.DECISION,
    M.NoteKind.BLOCKED,
    M.NoteKind.STATUS,
    M.NoteKind.DONE,
}

---The most characters of the label `note --as` sends, which Pomb enforces.
M.AUTHOR_CHARS = 80

---The ending that marks an outcome as decided by the reviewer.
M.JUDGEMENT = "(reviewer judgement)"

---What opens the ending that names a checks row as an outcome's deciding check.
M.CHECK_OPEN = "(check: "

---The prefix of the comment `check` writes, which no note may begin with.
M.CHECK_PREFIX = "dev-check:"

---The prefix of the comment `review` writes, which no note may begin with.
M.REVIEW_PREFIX = "dev-review:"

M.TURN_PREFIX = "dev-turn:"

---The prefix of the comment a claim writes, which no note may begin with.
M.CLAIM_PREFIX = "dev-claim:"

---The prefix of the comment a tick writes, which no note may begin with.
M.TICK_PREFIX = "dev-tick:"

---The prefix of the comment a landing hold writes, which no note may begin with.
M.HOLD_PREFIX = "dev-hold:"

local RESERVED_PREFIXES = {
    M.CHECK_PREFIX,
    M.REVIEW_PREFIX,
    M.TURN_PREFIX,
    M.CLAIM_PREFIX,
    M.TICK_PREFIX,
    M.HOLD_PREFIX,
}

---The body of the comment that keeps who ticked an outcome.
---@param name string the ticker's name
---@param number integer the outcome's number as `dev board show` lists it
---@return string body the comment body
function M.tick_record(name, number)
    return M.TICK_PREFIX .. " by=" .. name .. " outcome=" .. number
end

---The names that ticked an outcome, read from the card's tick comments.
---@param comments {body: string}[] the card's comments
---@return table<string, boolean> names every name with a tick comment
function M.tickers(comments)
    local names = {}
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #M.TICK_PREFIX) == M.TICK_PREFIX then
            local name = comment.body:sub(#M.TICK_PREFIX + 1):match("^ by=(%S+) outcome=%d+$")
            if name then
                names[name] = true
            end
        end
    end
    return names
end

---The body of the comment that keeps who took a card after the claim lapses.
---@param name string the claimant's name
---@return string body the comment body
function M.claim_record(name)
    return M.CLAIM_PREFIX .. " by=" .. name
end

---The names that took a card, read from its claim comments.
---@param comments {body: string}[] the card's comments
---@return table<string, boolean> names every name with a claim comment
function M.claimants(comments)
    local names = {}
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #M.CLAIM_PREFIX) == M.CLAIM_PREFIX then
            local name = comment.body:sub(#M.CLAIM_PREFIX + 1):match("^ by=(%S+)$")
            if name then
                names[name] = true
            end
        end
    end
    return names
end

---Return the name in the newest claim comment.
---@param comments {body: string}[] the card's comments, oldest first
---@return string? name the latest claimant, nil when no claim comment exists
function M.last_claimant(comments)
    local last
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #M.CLAIM_PREFIX) == M.CLAIM_PREFIX then
            last = comment.body:sub(#M.CLAIM_PREFIX + 1):match("^ by=(%S+)$") or last
        end
    end
    return last
end

---Say whether a comment body begins with a prefix only a dev command writes.
---@param body string the comment body
---@return boolean reserved true when a note may not hold it
function M.reserved(body)
    local head = body:match("^%s*(.-)$"):lower()
    for _, prefix in ipairs(RESERVED_PREFIXES) do
        if head:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

type NotedAfterOpts = {
    ---stop the scan at the next claim record
    stop_at_claim: boolean?,
}

---Say whether a work note by the claim record's poster follows the comment at an index.
---@param comments {who: string, body: string, kind: string?}[] the card's comments, oldest first
---@param at integer the index of the claim record
---@param opts NotedAfterOpts
---@return boolean noted true when a later non-decision, non-reserved note has the same poster
local function noted_after(comments, at, opts)
    local who = comments[at].who
    for i = at + 1, #comments do
        local comment = comments[i]
        if opts.stop_at_claim and comment.body:sub(1, #M.CLAIM_PREFIX) == M.CLAIM_PREFIX then
            return false
        end
        local decision = comment.kind == M.NoteKind.DECISION
        if comment.who == who and not decision and not M.reserved(comment.body) then
            return true
        end
    end
    return false
end

---Say whether a note followed the claimant's claim record, posted by the token that wrote it.
---@param comments {who: string, body: string, kind: string?}[] the card's comments, oldest first
---@param claimant string the name the claim record holds
---@return boolean? noted nil when no claim record names the claimant
function M.noted_since_claim(comments, claimant)
    local record = M.claim_record(claimant)
    local claim_at
    for i, comment in ipairs(comments) do
        if comment.body == record then
            claim_at = i
        end
    end
    if not claim_at then
        return nil
    end
    return noted_after(comments, claim_at, {})
end

---Say whether a name posted a note after one of its claim records, so it did work on the card.
---@param comments {who: string, body: string, kind: string?}[] the card's comments, oldest first
---@param name string the name to look for
---@return boolean worked true when a note by the claim's poster follows a claim record of the name
function M.worked(comments, name)
    local record = M.claim_record(name)
    for at, comment in ipairs(comments) do
        if comment.body == record and noted_after(comments, at, { stop_at_claim = true }) then
            return true
        end
    end
    return false
end

local UNSIZED = "unsized"

---The size words a user may type, with the palette colour each names.
M.SIZES = { ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red", [UNSIZED] = "white" }

local SIZE_WORDS = { "1", "2", "3", "3+", UNSIZED }

local SIZE_RANKS =
    { [M.SIZES["1"]] = 1, [M.SIZES["2"]] = 2, [M.SIZES["3"]] = 3, [M.SIZES["3+"]] = 4 }

---The size limits a runner may set, as the word it types and the most Pomodori it covers.
M.SIZE_LIMITS = { ["1"] = 1, ["2"] = 2, ["3"] = 3 }

---Report whether a card is no bigger than a runner's size limit.
---@param card Card the card
---@param limit integer? the most Pomodori the runner takes, nil for no limit
---@return boolean fits true when there is no limit or the card is within it
function M.fits(card, limit)
    return limit == nil or (SIZE_RANKS[card.color] or 0) <= limit
end

---The stages a column map names, in board order.
M.STAGES = { "icebox", "backlog", "ready", "progress", "review", "verify", "release", "blocked" }

---The name each stage has when the config map does not rename it.
M.DEFAULT_NAMES = {
    icebox = "Icebox",
    backlog = "Backlog",
    ready = "Ready",
    progress = "In Progress",
    review = "Review",
    verify = "Verify",
    release = "Release",
    blocked = "Blocked",
    done = "Done",
}

type StagesFields = {
    ---the column of free-form cards, which are never scaffolded or checked
    icebox: string,
    ---the column of new cards, which planners size and split
    backlog: string,
    ---the column a worker takes cards from
    ready: string,
    ---the column of cards being worked, where a move keeps a claim's loop alive
    progress: string,
    ---the column of cards waiting for review
    review: string,
    ---the column of cards waiting for a verifier
    verify: string,
    ---the column of cards on main, not yet deployed or installed
    release: string,
    ---the column of cards that wait on the owner
    blocked: string,
    ---the mapped column of finished cards, nil when the config names none
    done: string?,
    ---the names of the columns the backend marks finished, in board order
    finished: { string },
    ---the column names in board order, the mapped or default Done last
    list: { string },
    ---the columns where a card that sits untouched is stale
    stale: { [string]: boolean },
}

local Stages = {}
Stages.__index = Stages

export type Stages = typeof(setmetatable({} :: StagesFields, Stages))

---Resolve the column set of one command run.
---@param map table<string, any>? the `[board.columns]` table, keyed by stage
---@param finished string[]? the names of the columns the backend marks finished
---@return Stages
function M.stages(map, finished)
    map = map or {}
    local stages = setmetatable({ finished = finished or {} }, Stages)
    local list = {}
    for _, stage in ipairs(M.STAGES) do
        local name = map[stage]
        stages[stage] = type(name) == "string" and name ~= "" and name or M.DEFAULT_NAMES[stage]
        list[#list + 1] = stages[stage]
    end
    local done = map.done
    if type(done) == "string" and done ~= "" then
        stages.done = done
    end
    list[#list + 1] = stages.done or stages.finished[1] or M.DEFAULT_NAMES.done
    stages.list = list
    stages.stale = {
        [stages.backlog] = true,
        [stages.ready] = true,
        [stages.progress] = true,
        [stages.review] = true,
        [stages.verify] = true,
    }
    return stages
end

---Name the first two stages a column map sends to one column, compared without case.
---@param map table<string, any>? the `[board.columns]` table, keyed by stage
---@return string? message the sentence naming both stages and the column, nil when none collide
function M.column_collision(map)
    map = map or {}
    local owner = {}
    for _, stage in ipairs(M.STAGES) do
        local name = map[stage]
        name = type(name) == "string" and name ~= "" and name or M.DEFAULT_NAMES[stage]
        local key = name:lower()
        if owner[key] then
            return "The stages `"
                .. owner[key]
                .. "` and `"
                .. stage
                .. "` both map to the column `"
                .. name
                .. "` in `[board.columns]` of `.dev/config.toml`."
        end
        owner[key] = stage
    end
    return nil
end

---Point `backend` at a `columns` map, a `root` and its stages.
---@param backend Backend the backend to retarget
---@param columns table<string, string>? the `[board.columns]` map the runner resolves into
---@param root string? the project root the board's config lives under
---@param finished string[]? the names of the columns the backend marks finished
function M.retarget(backend, columns, root, finished)
    backend.column_map = columns
    backend.stages = M.stages(columns, finished)
    backend.root = root
end

---The column `discard` moves a card to: the mapped done column, else the first finished one.
---@return string
function Stages:done_column()
    return self.done or self.finished[1] or M.DEFAULT_NAMES.done
end

---Name a column from its full name or a stage name, in any case.
---@param word string `ready`, `progress`, `Review`, a finished column's name and so on
---@return string? column the column's name, or nil when it is not one of the board's
function Stages:column(word)
    local lowered = word:lower():gsub("%s+", " ")
    for _, stage in ipairs(M.STAGES) do
        if stage == lowered then
            return self[stage]
        end
    end
    if lowered == "done" then
        return self:done_column()
    end
    for _, name in ipairs(self.list) do
        if name:lower() == lowered then
            return name
        end
    end
    for _, name in ipairs(self.finished) do
        if name:lower() == lowered then
            return name
        end
    end
end

---List the column names a user may type.
---@return string names the column names and the stage words
function Stages:help()
    local names, seen = {}, {}
    for _, name in ipairs(self.list) do
        names[#names + 1] = name
        seen[name] = true
    end
    for _, name in ipairs(self.finished) do
        if not seen[name] then
            names[#names + 1] = name
        end
    end
    return table.concat(names, ", ") .. " (or a stage such as progress or review, in any case)"
end

---Name a palette colour from a size word.
---@param word string `1`, `2`, `3`, `3+` or `unsized`
---@return string? color the colour's standard value, nil when the word is not a size
function M.size_color(word)
    return M.SIZES[word:lower()]
end

---List the size words a user may type.
---@return string words the five size words
function M.size_help()
    return table.concat(SIZE_WORDS, ", ")
end

---Tell whether a card has the colour a size word names, where no colour counts as white.
---@param card Card the card
---@param color string the colour's standard value
---@return boolean
function M.has_color(card, color)
    return (card.color or M.SIZES[UNSIZED]) == color
end

---Find the card, or other item with an id, that an id or a unique prefix of it names.
---@generic T: {id: string}
---@param items T[] the board's cards, or a card's comments
---@param word string the id or a prefix of at least 8 characters
---@param noun string? what the items are called in a message, `card` by default
---@return T? item the item
---@return string? message why no item matched
function M.resolve(items, word, noun)
    noun = noun or "card"
    local prefix = word:lower()
    if not M.is_card_prefix(prefix) then
        return nil,
            ("A %s id needs at least %d hex characters: %s."):format(noun, M.MIN_PREFIX, word)
    end
    local found
    for _, item in ipairs(items) do
        if item.id:lower():sub(1, #prefix) == prefix then
            if item.id:lower() == prefix then
                return item
            end
            if found then
                return nil,
                    "More than one " .. noun .. " starts with " .. word .. ". Give more characters."
            end
            found = item
        end
    end
    if not found then
        return nil, "No " .. noun .. " starts with " .. word .. "."
    end
    return found
end

---The required headings of card format v4, in order.
M.HEADINGS = { "Problem", "Change", "Out of scope" }

---The optional heading of card format v4, after Out of scope.
M.SOURCE = "Source"

---The fewest and the most Done when outcomes a planned card has.
M.MIN_OUTCOMES = 3
M.MAX_OUTCOMES = 7
M.MIN_EPIC_OUTCOMES = 1
M.MAX_EPIC_OUTCOMES = 3

local PROBLEM = M.HEADINGS[1]
local CHANGE = M.HEADINGS[2]
local OUT_OF_SCOPE = M.HEADINGS[3]
local DONE_WHEN = "Done when"

---The start of a refusal for a section with no text.
M.TEXT_UNDER = "text under ## "

---The refusal for a Problem that holds a Change or Out of scope line.
M.MISPLACED = "a " .. PROBLEM .. " free of " .. CHANGE .. ": and " .. OUT_OF_SCOPE .. ": lines"

---The line patterns that mark a Change or Out of scope line misplaced in a Problem.
local MISPLACED_LINES = { "^%s*" .. CHANGE .. ":", "^%s*" .. OUT_OF_SCOPE .. ":" }

local function lines_of(description)
    return ((description or "") .. "\n"):gmatch("(.-)\n")
end

local function heading_of(line)
    return line:match("^##%s+(.-)%s*$")
end

---Give a description the three v4 headings, filling Problem from the text given. A text that
---already holds a v4 heading or the v1 Done when heading is kept as it is.
---@param description string? the text the caller gave, if any
---@return string description the text with the headings
function M.scaffold(description)
    local given = (description or ""):match("^%s*(.-)%s*$")
    for line in lines_of(given) do
        local name = heading_of(line)
        if name == DONE_WHEN then
            return given
        end
        for _, heading in ipairs(M.HEADINGS) do
            if name == heading then
                return given
            end
        end
    end
    local parts = {}
    for i, heading in ipairs(M.HEADINGS) do
        parts[i] = "## " .. heading .. "\n" .. (i == 1 and given ~= "" and given .. "\n" or "")
    end
    return table.concat(parts, "\n")
end

local HEX_MIN = 7

local function is_url(word)
    return word:find("^%a[%w+.-]*://") ~= nil
end

local function is_path(word)
    if not word:find("/", 1, true) then
        return false
    end
    if word:find("^/[^/]*$") and not word:find("%.%a[%w]*$") then
        return false
    end
    if word:find("^~/%S") or word:find("^%./%S") or word:find("^/[^/%s]") then
        return true
    end
    return word:find("%.%a[%w]*$") ~= nil
end

local function is_hex_id(run)
    return #run >= HEX_MIN
        and run:find("^%x+$") ~= nil
        and run:find("%d") ~= nil
        and run:find("%a") ~= nil
        and run:find("^%d+[eE]%d+$") == nil
end

local UUID_PATTERN = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

local MOSTLY_IDS_MIN_WORDS = 4

---Say whether a comment is mostly ids: at least 4 words, more than half of them a hex id of 7 or
---more digits, a uuid, or a word holding a slash or a file extension.
---@param comment string the comment
---@return boolean mostly true when the comment should be refused
function M.mostly_ids(comment)
    local words, ids = 0, 0
    for raw in comment:gmatch("%S+") do
        words = words + 1
        local word = raw:gsub("^[%(%[<\"'`]+", ""):gsub("[%)%]>\"'`,;:!?.]+$", "")
        if
            word:find(UUID_PATTERN)
            or is_hex_id(word)
            or word:find("/", 1, true)
            or word:find("%.%a[%w]*$")
        then
            ids = ids + 1
        end
    end
    return words >= MOSTLY_IDS_MIN_WORDS and ids * 2 > words
end

local function is_land_line(line)
    return line:find("^Landed commit %x+ ") ~= nil
        or line:find("^landed %x+ on [^%s/]+/main") ~= nil
end

---Warn about the hex ids, hashes and paths in prose. Text under a `## Change` or `## Source`
---heading is left out, and so is a URL and a line that starts the way a land note does.
---@param prose string? the description or note
---@return string[] warnings one line per offending word, in order, without repeats
function M.prose_warnings(prose)
    local warnings, seen, in_change = {}, {}, false
    local function warn(kind, word)
        local line = "Card prose holds " .. kind .. ": " .. word .. "."
        if not seen[line] then
            seen[line] = true
            warnings[#warnings + 1] = line
        end
    end
    for line in lines_of(prose) do
        local name = heading_of(line)
        if name then
            in_change = name == CHANGE or name == M.SOURCE
        elseif not in_change and not is_land_line(line) then
            for raw in line:gmatch("%S+") do
                local word = raw:gsub("^[%(%[<\"'`]+", ""):gsub("[%)%]>\"'`,;:!?.]+$", "")
                if is_url(word) then
                    word = ""
                elseif is_path(word) then
                    warn("a path", word)
                    word = ""
                end
                for run in word:gmatch("%w+") do
                    if is_hex_id(run) then
                        warn("a hex id or hash", run)
                    end
                end
            end
        end
    end
    return warnings
end

local AFTER_LAND_PHRASES = { "after landing", "after the land", "once landed", "once the lead" }

---Warn about an outcome that names a step after the land, which no verifier can tick before it.
---@param outcome string? the outcome text
---@return string? warning one line, nil when the text names no such step
function M.outcome_warning(outcome)
    local lower = (outcome or ""):lower()
    for _, phrase in ipairs(AFTER_LAND_PHRASES) do
        if lower:find(phrase, 1, true) then
            return "Outcome names a step after the land: "
                .. phrase
                .. ". A verifier ticks before the land, so describe the change itself."
        end
    end
    return nil
end

---Collect every warning that applies to one outcome text: the prose warnings, then the
---after-the-land one.
---@param outcome string? the outcome text
---@return string[] warnings one line each, empty when the text is clean
function M.text_warnings(outcome)
    local warnings = M.prose_warnings(outcome)
    local after_land = M.outcome_warning(outcome)
    if after_land then
        warnings[#warnings + 1] = after_land
    end
    return warnings
end

---Split a v1 `## Done when` checklist off a description: the `- [ ]` and `- [x]` items under that
---heading, and the description without the heading and those items.
---@param description string? the card's description
---@return {name: string, done: boolean}[]? items the checklist items in order, nil when there are none
---@return string? rest the description without the heading and the items
function M.split_checklist(description)
    local items, kept, current, cut = {}, {}, nil, false
    for line in lines_of(description) do
        local name = heading_of(line)
        if name then
            current = name
        end
        local mark, label
        if current == DONE_WHEN and not name then
            mark, label = line:match("^%s*[-*]%s%[([ xX])%]%s+(%S.-)%s*$")
        end
        if mark then
            items[#items + 1] = { name = label, done = mark ~= " " }
            cut = true
        elseif name == DONE_WHEN then
            cut = true
        else
            local blank = not line:find("%S")
            if not (cut and blank and (#kept == 0 or not kept[#kept]:find("%S"))) then
                kept[#kept + 1] = line
            end
            cut = cut and blank
        end
    end
    if #items == 0 then
        return nil
    end
    local rest = table.concat(kept, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
    return items, rest
end

local function sections(description)
    local seen, filled, current = {}, {}, nil
    for line in lines_of(description) do
        local name = heading_of(line)
        if name then
            current = name
            seen[name] = true
        elseif current and line:find("%S") then
            filled[current] = true
        end
    end
    return seen, filled
end

---Build a card format v4 description from the text of each section.
---@param problem string? the Problem text
---@param change string? the Change text
---@param out_of_scope string? the Out of scope text
---@param source string? the Source text, left out of the description when blank
---@return string description the three headings with their text, then Source when it has text
function M.compose(problem, change, out_of_scope, source)
    local texts = { problem, change, out_of_scope }
    local parts = {}
    for i, heading in ipairs(M.HEADINGS) do
        local body = (texts[i] or ""):match("^%s*(.-)%s*$")
        parts[i] = "## " .. heading .. "\n" .. (body ~= "" and body .. "\n" or "")
    end
    local quote = (source or ""):match("^%s*(.-)%s*$")
    if quote ~= "" then
        parts[#parts + 1] = "## " .. M.SOURCE .. "\n" .. quote .. "\n"
    end
    return table.concat(parts, "\n")
end

---The card fields that render as a block of list lines, in the order of the rendering.
M.BLOCK_FIELDS = { "checks", "allow", "tests", "files" }

---The outcomes block name and the block names of the list fields, which a description never holds.
local RENDERED_BLOCKS = { ["done when:"] = true }
for _, field in ipairs(M.BLOCK_FIELDS) do
    RENDERED_BLOCKS[field .. ":"] = true
end

---Find the first line of a description that is exactly a rendered block name.
---@param description string? the card's description
---@return string? line the block line, nil when the text holds none
function M.rendered_blocks(description)
    for line in (description or ""):gmatch("[^\n]+") do
        if RENDERED_BLOCKS[line] then
            return line
        end
    end
    return nil
end

---List what a card lacks of card format v4 outside Icebox: each missing heading, and Problem text.
---@param description string? the card's description
---@return string[] missing the problems, empty when the card follows the format outside Icebox
function M.backlog_missing(description)
    local seen, filled = sections(description)
    local missing = {}
    for _, heading in ipairs(M.HEADINGS) do
        if not seen[heading] then
            missing[#missing + 1] = "## " .. heading
        end
    end
    local problem = M.HEADINGS[1]
    if seen[problem] and not filled[problem] then
        missing[#missing + 1] = M.TEXT_UNDER .. problem
    end
    return missing
end

---List the shapes card format v4 refuses outside Icebox: a Change or Out of scope section with no
---text under it, and a Problem text with a line that starts `Change:` or `Out of scope:`.
---@param description string? the card's description
---@return string[] shapes the problems, empty when the sections have the right shape
function M.shapes(description)
    local seen, filled = sections(description)
    local shapes = {}
    for _, heading in ipairs({ CHANGE, OUT_OF_SCOPE, M.SOURCE }) do
        if seen[heading] and not filled[heading] then
            shapes[#shapes + 1] = M.TEXT_UNDER .. heading
        end
    end
    local current, misplaced = nil, false
    for line in lines_of(description) do
        local name = heading_of(line)
        if name then
            current = name
        elseif current == PROBLEM then
            for _, pattern in ipairs(MISPLACED_LINES) do
                misplaced = misplaced or line:find(pattern) ~= nil
            end
        end
    end
    if misplaced then
        shapes[#shapes + 1] = M.MISPLACED
    end
    return shapes
end

export type Unplanned = {
    ---the card's colour
    color: string?,
    ---the card's description
    description: string?,
    ---how many outcomes it has
    outcomes: number,
    ---whether it needs one
    need_outcomes: boolean,
    ---whether an epic with every child Done is closing
    closing: boolean?,
    ---how many children it has, 0 for a card that is no epic
    children: number,
    ---whether it is an epic even with no children
    epic: boolean?,
    ---whether the v4 sections are checked, true when nil
    sections: boolean?,
    ---whether an empty section and a misplaced line are checked with the sections, true when nil
    shapes: boolean?,
}

---The refusal for an epic whose outcome count is out of range.
---@param outcomes integer? how many outcomes the epic has, left off the text when nil
---@return string problem the epic rule, with the count when given
local function epic_outcomes_text(outcomes)
    local rule = M.MIN_EPIC_OUTCOMES
        .. " to "
        .. M.MAX_EPIC_OUTCOMES
        .. " Done when outcomes for an epic"
    if outcomes == nil then
        return rule
    end
    return rule .. ", not " .. outcomes
end

---List what a card outside Icebox lacks: a size of 1, 2, 3 or 3+, each v4 section with text under
---Problem, no empty Change or Out of scope section and no misplaced line under Problem, and, when
---asked, at least one Done when outcome. An epic, a card with children, needs 1 to 3 outcomes as
---its final check, unless it is closing with every child Done.
---@param card Unplanned the card's size, description and outcome facts
---@return string[] missing the problems, empty when the card may sit outside Icebox
function M.unplanned(card)
    local color, description = card.color, card.description
    local missing = {}
    if color == nil or color == M.SIZES[UNSIZED] then
        missing[1] = "a size"
    end
    if card.sections ~= false then
        for _, item in ipairs(M.backlog_missing(description)) do
            missing[#missing + 1] = item
        end
        if card.shapes ~= false then
            for _, shape in ipairs(M.shapes(description)) do
                missing[#missing + 1] = shape
            end
        end
    end
    if card.need_outcomes then
        if card.outcomes == 0 and not card.closing then
            if card.children == 0 then
                missing[#missing + 1] = "Done when outcomes"
            end
        elseif
            (card.children > 0 or card.epic)
            and card.outcomes > M.MAX_EPIC_OUTCOMES
            and not card.closing
        then
            missing[#missing + 1] = epic_outcomes_text(card.outcomes)
        end
    end
    return missing
end

---Count the children of a card that are not Done.
---@param children {done: integer, total: integer}? the card's children, nil when it has none
---@return integer open how many children are open
function M.open_children(children)
    if not children then
        return 0
    end
    return children.total - children.done
end

---Check whether an epic has children and every one of them is Done.
---@param children {done: integer, total: integer}? the epic's children, nil when it has none
---@return boolean closed true when it has children and none is open
function M.children_closed(children)
    return children ~= nil and children.total > 0 and M.open_children(children) == 0
end

---The mark an epic carries before its name in a listing.
---@param card Card the card
---@return string mark `[epic]` with the open-children count when there are children, else empty
function M.epic_mark(card)
    local epic = card.epic
    if not epic then
        return ""
    end
    if epic.total == 0 then
        return "[epic] "
    end
    return "[epic " .. M.open_children(epic) .. " of " .. epic.total .. " open] "
end

---List the required rows a card's checks lack.
---
---A checks row satisfies a required row when it equals it or starts with it and a space.
---@param checks string[] the card's checks rows
---@param required string[] the rows the project requires
---@return string[] missing the required rows no checks row satisfies
function M.missing_rows(checks, required)
    local missing = {}
    for _, row in ipairs(required) do
        local held = false
        for _, check in ipairs(checks) do
            if check == row or check:sub(1, #row + 1) == row .. " " then
                held = true
            end
        end
        if not held then
            missing[#missing + 1] = row
        end
    end
    return missing
end

---List the bare rows a card's checks lack.
---
---A checks row satisfies a bare row only when it equals it, so a row with arguments after it does
---not count.
---@param checks string[] the card's checks rows
---@param bare string[] the rows the project lists
---@return string[] missing the listed rows no checks row equals
function M.missing_bare_rows(checks, bare)
    local missing = {}
    for _, row in ipairs(bare) do
        local held = false
        for _, check in ipairs(checks) do
            if check == row then
                held = true
            end
        end
        if not held then
            missing[#missing + 1] = row
        end
    end
    return missing
end

---List the outcomes that name no deciding check.
---
---An outcome names one by ending with `CHECK_OPEN`, a ROW and a closing parenthesis, where ROW is
---a non-blank substring of one of the checks rows, or with `JUDGEMENT`.
---@param outcomes Outcome[] the card's outcomes
---@param checks string[] the card's checks rows
---@return string[] unnamed the names of the outcomes with neither ending, or a ROW no row holds
function M.unnamed_checks(outcomes, checks)
    local unnamed = {}
    local pattern = M.CHECK_OPEN:gsub("%p", "%%%0") .. "(.+)%)$"
    for _, outcome in ipairs(outcomes) do
        local name = outcome.name:gsub("%s+$", "")
        local row = name:match(pattern)
        row = row and row:match("^%s*(.-)%s*$")
        local named = name:sub(-#M.JUDGEMENT) == M.JUDGEMENT
        for _, check in ipairs(checks) do
            if row and row ~= "" and check:find(row, 1, true) then
                named = true
            end
        end
        if not named then
            unnamed[#unnamed + 1] = outcome.name
        end
    end
    return unnamed
end

---List what a card lacks of card format v4 to enter Ready: each missing or empty section, and
---Done when outcomes. The outcomes are 3 to 7 subtasks, or 1 to 3 for an epic.
---@param description string? the card's description
---@param outcomes integer how many outcomes the card has
---@param children integer how many children the card has
---@param epic boolean? whether the card is an epic even with no children
---@return string[] missing the problems, empty when the card follows the format
function M.missing(description, outcomes, children, epic)
    local seen, filled = sections(description)
    local missing = {}
    for _, heading in ipairs(M.HEADINGS) do
        if not seen[heading] then
            missing[#missing + 1] = "## " .. heading
        elseif heading == PROBLEM and not filled[heading] then
            missing[#missing + 1] = M.TEXT_UNDER .. heading
        end
    end
    for _, shape in ipairs(M.shapes(description)) do
        missing[#missing + 1] = shape
    end
    if children > 0 or epic then
        if outcomes == 0 then
            if children == 0 then
                missing[#missing + 1] = epic_outcomes_text()
            end
        elseif outcomes > M.MAX_EPIC_OUTCOMES then
            missing[#missing + 1] = epic_outcomes_text(outcomes)
        end
    elseif outcomes == 0 then
        missing[#missing + 1] = M.MIN_OUTCOMES .. " to " .. M.MAX_OUTCOMES .. " Done when outcomes"
    elseif outcomes > 0 and (outcomes < M.MIN_OUTCOMES or outcomes > M.MAX_OUTCOMES) then
        missing[#missing + 1] = M.MIN_OUTCOMES
            .. " to "
            .. M.MAX_OUTCOMES
            .. " Done when outcomes, not "
            .. outcomes
    end
    return missing
end

---Show the label for a card's colour.
---@param label string? the palette label, nil when the card has no colour
---@return string size the label or `unsized`
function M.size(label)
    if label == nil or label == "" then
        return UNSIZED
    end
    return label
end

---Count the ticked outcomes of a card as `done/total`.
---@param card Card the card
---@return string ticks `1/3`, or `-` when the card has no outcomes
function M.ticks(card)
    local total, ticked = #card.outcomes, 0
    for _, outcome in ipairs(card.outcomes) do
        if outcome.done then
            ticked = ticked + 1
        end
    end
    return total > 0 and ticked .. "/" .. total or "-"
end

---Say a card in one line.
---@param card Card the card
---@param opts {holders: boolean?, progress: boolean?, lanes: boolean?}? `holders` adds the claim holder before the name, `progress` the ticked outcomes before the holder, `lanes` the lane after the column
---@return string[] cells id prefix, column, the lane when asked for, size, labels, the ticks and the holder when asked for, and name
function M.cells(card, opts)
    opts = opts or {}
    local labels = #card.labels > 0 and table.concat(card.labels, ",") or "-"
    local cells = { card.id:sub(1, M.MIN_PREFIX), card.column }
    if opts.lanes then
        cells[#cells + 1] = card.lane or "-"
    end
    cells[#cells + 1] = card.size
    cells[#cells + 1] = labels
    if opts.progress then
        cells[#cells + 1] = M.ticks(card)
    end
    if opts.holders then
        cells[#cells + 1] = card.claimant or "-"
    end
    cells[#cells + 1] = M.epic_mark(card) .. card.name
    return cells
end

---Pad rows into aligned columns, with no trailing spaces.
---@param rows string[][] the cells of each row
---@return string[] lines one line per row
function M.table_lines(rows)
    local widths = {}
    for _, row in ipairs(rows) do
        for c, value in ipairs(row) do
            widths[c] = math.max(widths[c] or 0, text.width(value))
        end
    end
    local lines = {}
    for r, row in ipairs(rows) do
        local parts = {}
        for c, value in ipairs(row) do
            parts[c] = c < #row and value .. string.rep(" ", widths[c] - text.width(value)) or value
        end
        lines[r] = table.concat(parts, text.GAP):gsub(" +$", "")
    end
    return lines
end

type BoardFields = {
    ---the backend behind it
    backend: Backend,
}

---A project's board, which a command finds from a workspace.
local Board = {}
Board.__index = Board

export type Board = typeof(setmetatable({} :: BoardFields, Board))

type CardHandleFields = {
    ---the board it is on
    board: Board,
    ---the card
    card: Card,
}

---One card on a board.
local CardHandle = {}
CardHandle.__index = CardHandle

export type CardHandle = typeof(setmetatable({} :: CardHandleFields, CardHandle))

---Find the board a workspace's project configures.
---@param workspace dev.scm.Workspace the checkout a command works in
---@return Board? found the board
---@return string? message why the project has none
function M.find(workspace)
    local backend, message = cmd_board().backend_at(workspace.root)
    if not backend then
        return nil, message
    end
    M.retarget(backend, backend.column_map, backend.root, backend:done_columns() or {})
    return setmetatable({ backend = backend }, Board)
end

---Find the card an id or a unique prefix of one names.
---@param word string the id or a prefix of at least 8 characters
---@return CardHandle? card the card
---@return string? message why no card matched
function Board:find_card(word)
    local cards, message = self.backend:cards()
    if not cards then
        return nil, message
    end
    local card, why = M.resolve(cards, word)
    if not card then
        return nil, why
    end
    return setmetatable({ board = self, card = card }, CardHandle)
end

---Name the column a landed card waits in for a deploy.
---@return string column the release column
function Board:release_column()
    return self.backend.stages.release
end

---Name the column a finished card moves to.
---@return string column the done column
function Board:done_column()
    return self.backend.stages:done_column()
end

---Name why the card cannot land, without landing it.
---
---The reasons are its column, its claimant, its open outcomes, its check, its reviews and the files
---its commit touches. The agent is the one `DEV_AGENT` names, and a moved trunk is no reason, since
---landing rebases. It leaves the gerrit change run to `board land`, which reads it before it
---rebases.
---@param ignore_change_run string? the reason to land past a failed gerrit change run
---@return string? problem every reason in one text, nil when the card may land
function CardHandle:land_problem(ignore_change_run)
    local backend = self.board.backend
    local comments, message = backend:comments(self.card.id)
    if not comments then
        return text.sentence(message)
    end
    local problems = wiring().land_problems(backend, self.card, {
        name = dev_os.getenv("DEV_AGENT") or "",
        comments = comments,
        untaken = true,
        ignore_change_run = ignore_change_run,
        change_run_read = true,
    })
    if #problems == 0 then
        return nil
    end
    return table.concat(problems, " ")
end

---Copy the rows of the newest passing run recorded at a commit, under the card's own commands.
---@param comments {body: string}[] the card's comments, oldest first
---@param at {commit: string, rows: string[]} the checked commit and the card's checks rows
---@return dev.board.check.Row[]? rows the copied rows, nil when no record at the commit fits
local function copied_check(comments, at)
    local check = check_module()
    for i = #comments, 1, -1 do
        local record = check.parse(comments[i].body)
        if
            record
            and record.mode == check.Mode.RUN
            and record.commit == at.commit
            and #record.rows == #at.rows
        then
            local copied = {}
            for n, row in ipairs(record.rows) do
                copied[n] = {
                    run = at.rows[n],
                    result = row.result,
                    run_id = row.run_id,
                    reason = row.reason,
                }
            end
            return copied
        end
    end
end

---Write the review records of a checked commit anew for another commit of the same change.
---@param comments {body: string}[] the card's comments, oldest first
---@param carried string the checked commit
---@param state dev.board.check.State the commit the records are written for
---@return string[] bodies the record bodies, one per review that carries a verdict
local function copied_reviews(comments, carried, state)
    local review = review_module()
    local bodies = {}
    for _, comment in ipairs(comments) do
        local record = review.parse(comment.body)
        if record and record.commit == carried and record.verdict then
            bodies[#bodies + 1] = review.record(
                record.kind,
                record.by,
                { commit = state.commit, change = state.change },
                record.verdict,
                record.of
            )
        end
    end
    return bodies
end

---Write the card's check and reviews onto the commit the working copy holds.
---
---A rebase after `dev board check` gives the commit a new id, and the guard on a move into Release
---or Done wants a record at the commit it reads. This finds the checked commit `dev land` would
---carry the records over from, with the same rules, and notes a copy of its check and reviews for
---the working-copy commit. Call it after the rebase and before the push, since a jj merge leaves
---the working copy empty. It writes nothing when the commit has its own records, and the guard
---stays as strict as before.
---@return boolean? ok true when the commit is proven now, by its own records or by a carry
---@return string? message why no record was written
function CardHandle:carry_proof()
    local backend = self.board.backend
    local root = backend.root
    local land = land_module()
    local state, why = land.state(root)
    if not state then
        return nil, dev_command.vcs_sentence(why, root)
    end
    local comments, message = backend:comments(self.card.id)
    if not comments then
        return nil, text.sentence(message)
    end
    state = land.resolved(comments, state, root)
    local rows = self.card.checks or {}
    local carried, carry_why, check_only = land.carry({
        root = root,
        comments = comments,
        state = state,
        rows = rows,
    })
    if not carried then
        if carry_why then
            return nil, carry_why
        end
        local lacking = land.missing_reviews(comments, state, root)
        local unproven = land.checks_problem(comments, state, rows)
        if #lacking == 0 and not unproven then
            return true
        end
        return nil, unproven or lacking[1]
    end
    local held = claims_module().read(self.card.id)
    local fence = held and held.fence
    local function write(body)
        local noted, why_not = backend:note(self.card.id, body, fence)
        if not noted then
            return text.sentence(why_not)
        end
    end
    local copied = copied_check(comments, { commit = carried, rows = rows })
    if not copied then
        return nil, "The checked commit's record could not be read."
    end
    local failed = write(check_module().record(state, copied, false))
    if failed then
        return nil, failed
    end
    if check_only then
        local lacking = land.missing_reviews(comments, state, root)
        return #lacking == 0 or nil, lacking[1]
    end
    for _, body in ipairs(copied_reviews(comments, carried, state)) do
        failed = write(body)
        if failed then
            return nil, failed
        end
    end
    return true
end

---Move the card to a column.
---
---A move into Release or Done is refused unless the card's check, reviews and outcomes prove it,
---read at the commit `state` names, or at the working-copy commit when it is nil. Pass `state`
---when the working copy no longer holds the change to prove, such as after a merge.
---@param column string the column's name
---@param state dev.board.check.State? the commit to prove, read before the merge
---@return boolean? ok true when the card moved
---@return string? message why it did not
function CardHandle:move_to(column, state)
    local opts
    if state then
        opts = {
            state = function()
                return state
            end,
        }
    end
    local result = cmd_board().move(self.board.backend, { self.card.id, column }, opts)
    if result.code then
        return nil, result.message
    end
    return true
end

---Move the card to the release column.
---@param state dev.board.check.State? the commit to prove, as `move_to` takes it
---@return boolean? ok true when the card moved
---@return string? message why it did not
function CardHandle:move_to_release(state)
    return self:move_to(self.board:release_column(), state)
end

---Move the card to the done column.
---@param state dev.board.check.State? the commit to prove, as `move_to` takes it
---@return boolean? ok true when the card moved
---@return string? message why it did not
function CardHandle:move_to_done(state)
    return self:move_to(self.board:done_column(), state)
end

return M
