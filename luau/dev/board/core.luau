--!strict
local config = require("@dev/config")
local json = require("@dev/json")
local text = require("@dev/text")

local DEFAULT_FIELD_PREFIX = "dev"

local function required<T>(value: T?): T
    if value == nil then
        error("a refusal detail it names is missing", 2)
    end
    return value
end

---The board seam: the column names, the card helpers and the one interface a backend implements,
---which every board module requires.
local M = {}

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
    ---the full id of the epic it is a child of, nil when it has none
    parent: string?,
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
    ---the stamp, such as `2026-12-29T20:28:00Z`, at which the owner lease ends, nil when the card
    ---has none
    lease_ends: string?,
    ---the name on the card's newest claim, live or not, nil when none was ever taken
    last_holder: string?,
    ---the fence of that claim, nil when no claim is live
    claim_fence: number?,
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
    ---the kind of action its action field names, nil when it has none
    action: string?,
    ---its Done when outcomes, empty when it has none
    outcomes: { Outcome },
    ---true when the board sent outcomes dev cannot read, so `outcomes` may be short
    outcomes_unreadable: boolean?,
    ---the sentence that names both prefixes when the card's checks sit under another one, nil
    ---otherwise
    prefix_mismatch: string?,
    ---the card's value in the board's stacking field, nil when the board has none or the card
    ---holds none
    stacking: string?,
}

export type Outcome = {
    ---the outcome's id
    id: string,
    ---what has to be true
    name: string,
    ---whether it is ticked
    done: boolean,
}

export type FileOverlap = {
    ---the path of the chosen card
    mine: string,
    ---the path of the other card
    theirs: string,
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
    ---whether a card in it no longer blocks the cards it blocks, nil on a local board
    clears_blockers: boolean?,
    ---whether it holds the cards waiting on an answer, nil on a local board
    is_blocked: boolean?,
    ---the stage the column holds, nil when it holds none and on a local board
    stage: string?,
    ---how many cards it holds at most, nil when it has no limit, and always nil on a local board
    wip_limit: number?,
    ---whether the board refuses outcome changes on a card in it, nil when the backend sends no
    ---such key and always nil on a local board
    outcomes_locked: boolean?,
    ---whether it is the landed column, where a card waits for its trunk runs, nil when the backend
    ---sends no such key
    gate_pending: boolean?,
}

export type BoardColumn = {
    ---the column's id
    id: string,
    ---the column's name
    name: string,
    ---whether a card in it counts as finished, nil in a file written by hand
    is_done: boolean?,
    ---whether it is the landed column, where a card waits for its trunk runs, nil in a file
    ---written by hand
    gate_pending: boolean?,
    ---the stage word Pomb holds on the column, nil when it holds none
    stage: string?,
}

export type BoardLane = {
    ---the swimlane's id
    id: string,
    ---the swimlane's name
    name: string,
    ---whether the board archived the lane
    archived: boolean?,
}

export type OutcomeFields = {
    ---the new wording of the outcome
    name: string?,
    ---the new tick of the outcome
    done: boolean?,
}

---The value a custom field takes, where `json.null` clears the field.
export type FieldValue = string | { string } | { { [string]: string } } | typeof(json.null)

export type LimitGroupRow = {
    ---the group's id
    id: string,
    ---the ids of the columns the group spans
    column_ids: { string }?,
    ---how many cards the columns hold together at most
    limit: number,
}

export type LimitGroup = {
    ---the column names the group spans, in board order
    columns: { string },
    ---how many cards the columns hold together at most
    limit: number,
    ---how many cards the columns hold now, nil when Pomb does not say
    count: number?,
}

export type Limits = {
    ---column name -> its own limit
    columns: { [string]: number },
    ---column name -> what its limit counts, `count` or `hours`
    units: { [string]: string },
    ---the limit groups
    groups: { LimitGroup },
    ---the board's limit mode, `refuse` or `warn`, nil on a local board
    mode: string?,
}

export type ColorFields = {
    ---the colour's new label
    label: string?,
    ---the colour's new description
    description: string?,
    ---whether new cards take this colour
    is_default: boolean?,
    ---whether the colour is in use
    enabled: boolean?,
}

export type CardFields = {
    ---the card's new title
    name: string?,
    ---the id of the card's new colour
    color_id: string?,
}

export type CellsOpts = {
    ---add the claim holder before the name
    holders: boolean?,
    ---add the ticked outcomes before the holder
    progress: boolean?,
    ---add the lane after the column
    lanes: boolean?,
    ---the board's stages, which name the columns where a last holder shows
    stages: Stages?,
}

export type TransportDetail = {
    ---the address that could not be reached
    url: string?,
    ---the curl exit code of the failed request
    code: number?,
    ---the transport reason `dev.http` gave for the failed request
    reason: string?,
    ---the HTTP status Pomb answered
    status: number?,
    ---the message Pomb sent
    message: string?,
    ---the permission the token lacks
    permission: string?,
    ---the board's id
    board_id: string?,
    ---the token's role
    role: string?,
    ---what the role cannot do
    action: string?,
    ---the Pass entry
    entry: string?,
    ---the token reference that could not be read
    reference: string?,
    ---the name of the column, lane, colour or board
    name: string?,
    ---the boards the token is assigned to
    names: { string }?,
    ---the board's id on Pomb
    id: string?,
}

export type TransportFailure = {
    ---why the request failed
    reason: TransportReason,
    ---what the reason names
    detail: TransportDetail?,
}

export type CardOpts = {
    ---whether the card was resolved from a card word, so a closed epic carries no child counts
    listed: boolean?,
}

export type CardsOpts = {
    ---read the paged task list, which carries the outcomes and the colour but not the description
    summary: boolean?,
    ---read only the paged list of this column, whose description the cards then lack
    column: string?,
    ---read only the paged lists of the columns not marked done, whose description the cards then
    ---lack
    open: boolean?,
    ---leave out the cards of an archived lane
    skip_archived: boolean?,
}

---The receiver of a backend method, which each backend types as its own class. Luau checks a
---method's receiver by contravariance, so only `any` lets both classes satisfy `Backend`.
export type Receiver = any

export type Backend = {
    ---the backend and board, as `status` prints them
    read describe: (self: Receiver) -> string,
    ---the link that opens the card, nil on a board with no host
    read card_url: ((self: Receiver, id: string) -> string)?,
    ---the names of the columns marked finished, in board order, or nil and a message
    read done_columns: (self: Receiver) -> ({ string }?, string?),
    ---the name of the column that holds the waiting stage, nil when it has none
    read waiting_column: ((self: Receiver) -> string?)?,
    ---the name of the column flagged gate pending, nil when it has none
    read gate_column: ((self: Receiver) -> string?)?,
    ---the key of the card field that names the blocker a stacked card builds on, nil when the
    ---board has none
    read stacking_field: ((self: Receiver) -> string?)?,
    ---the `[board.columns]` map the runner resolves into `stages`
    column_map: { [string]: string }?,
    ---the project root the board's config lives under
    root: string?,
    ---the column set of this run, which the runner sets before a command
    stages: Stages?,
    ---whether `open.open` already read the board and built the stages from it
    loaded: boolean?,
    ---whether the board keeps time entries, false on a local board
    read timed: boolean?,
    ---the card with that id, or nil and a message
    read card: (self: Receiver, id: string, opts: CardOpts?) -> (Card?, string?),
    ---every card in column order, or nil and a message, from the paged task list when `summary`,
    ---`column` or `open` is set
    read cards: (self: Receiver, opts: CardsOpts?) -> ({ Card }?, string?),
    ---the names of the lanes in board order, empty on a board with fewer than two lanes, or nil
    ---and a message
    read lanes: (self: Receiver) -> ({ string }?, string?),
    ---whether the board defines the custom field with that key, or nil and a message
    read has_field: (self: Receiver, key: string) -> (boolean?, string?),
    ---the top unclaimed, unblocked card of that column without needs:human, or nil and a message
    ---when it failed, narrowed by opts.label, opts.max_size and opts.lane
    read next: (self: Receiver, column: string, opts: NextOpts?) -> (Card?, string?),
    ---the new card, or with `once` the open card of that name and true when one existed
    read add: (
        self: Receiver,
        name: string,
        column: string,
        opts: AddOpts?
    ) -> (Card?, string?, boolean?),
    ---the time each card entered its column, as an RFC 3339 stamp by card id, or nil and a message
    read entered: (self: Receiver) -> ({ [string]: string }?, string?),
    ---the card given the palette colour of that value, checked against the claim's fence when one
    ---is given
    read set_size: (
        self: Receiver,
        id: string,
        color: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's due date set to that `YYYY-MM-DD` date, or cleared when the date is nil, checked
    ---against the claim's fence when one is given
    read set_due: (
        self: Receiver,
        id: string,
        date: string?,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's whole label list replaced, checked against the claim's fence when one is given
    read set_labels: (
        self: Receiver,
        id: string,
        labels: { string },
        fence: number?
    ) -> (boolean?, string?),
    ---an outcome appended to the card, checked against the claim's fence when one is given
    read add_outcome: (
        self: Receiver,
        id: string,
        text: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the wording or the tick of the outcome with that id changed, checked against the claim's
    ---fence when one is given
    read set_outcome: (
        self: Receiver,
        id: string,
        outcome: string,
        fields: OutcomeFields,
        fence: number?
    ) -> (boolean?, string?),
    ---the outcome with that id removed from the card, checked against the claim's fence when one
    ---is given
    read delete_outcome: (
        self: Receiver,
        id: string,
        outcome: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's description replaced, checked against the claim's fence when one is given
    read set_description: (
        self: Receiver,
        id: string,
        text: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's title replaced, checked against the claim's fence when one is given
    read set_name: (
        self: Receiver,
        id: string,
        name: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the card's checks rows replaced by one row per command, checked against the claim's fence
    ---when one is given
    read set_checks: (
        self: Receiver,
        id: string,
        runs: { string },
        fence: number?
    ) -> (boolean?, string?),
    ---the custom field with that key replaced whole by the value, where json.null clears it,
    ---checked against the claim's fence when one is given
    read set_field: (
        self: Receiver,
        id: string,
        key: string,
        value: FieldValue,
        fence: number?
    ) -> (boolean?, string?),
    ---a comment added to the card, of kind agent unless opts names one, checked against the
    ---claim's fence when one is given
    read note: (
        self: Receiver,
        id: string,
        body: string,
        fence: number?,
        opts: NoteOpts?
    ) -> (boolean?, string?),
    ---time logged on the card in the role, or nil and why not
    read log_time: (
        self: Receiver,
        id: string,
        minutes: number,
        role: string,
        note: string?
    ) -> (boolean?, string?),
    ---the minutes and role of each time entry that started on a UTC day, or nil and why not
    read time_entries: (
        self: Receiver,
        day: string
    ) -> ({ { minutes: number, role: string? } }?, string?),
    ---the seat named SEAT taken by NAME and answered with `approved` or `changes_needed` at the
    ---revision, or nil, Pomb's refusal and `no_seat` when the card has no such seat and the token
    ---cannot add it. The field is nil on a backend that keeps no seats
    read seat_verdict: ((
        self: Receiver,
        id: string,
        seat: string,
        name: string,
        verdict: string,
        revision: string
    ) -> (boolean?, string?, SeatReason?))?,
    ---the seats the card holds, each with its name, holder, role, verdict and revision, a nil
    ---verdict and revision before an answer, an empty list for a card with no seats, or nil and
    ---why the read failed. The field is optional: it is nil on a backend that keeps no seats
    read seats: ((self: Receiver, id: string) -> ({ Seat }?, string?))?,
    ---the seat SEAT dropped and added back open, with the seat it held before as the fourth value
    ---(nil when the card had none), or nil, Pomb's refusal and `seats.manage` when Pomb refused
    ---the drop or the add for that permission. The field is optional: it is nil on a backend that
    ---keeps no seats
    read reset_seat: ((
        self: Receiver,
        id: string,
        seat: string
    ) -> (boolean?, string?, string?, Seat?))?,
    ---a structured question posted on the card, which Pomb moves to Blocked with needs:human, or
    ---nil and Pomb's refusal
    read ask: (self: Receiver, id: string, question: Ask, fence: number?) -> (boolean?, string?),
    ---the card's open question answered with the choice number or the owner's own words and the
    ---owner's quote, so Pomb moves the card to that choice's column, or nil and a message. With
    ---`question`, a prefix of one open question's id, only that question is answered. A Pomb board
    ---refuses it when the description changed after the question, unless `seen` is a prefix of the
    ---current description's sha256. It returns the stored answers it read back, empty on a board
    ---that stores none, or nil and a message
    read answer: (
        self: Receiver,
        id: string,
        answer: { choice: number?, other: string? },
        quote: string?,
        fence: number?,
        question: string?,
        seen: string?
    ) -> ({ AnswerReceipt }?, string?),
    ---the card's comments, oldest first
    read comments: (self: Receiver, id: string) -> ({ Comment }?, string?),
    ---the card's history events, newest first
    read history: (self: Receiver, id: string) -> ({ HistoryEvent }?, string?),
    ---the last move into Verify and into Done of each Done card, read from one export, or nil and
    ---a message
    read dwell: (self: Receiver) -> ({ Dwell }?, string?),
    ---the body of one of the caller's own comments replaced, or nil and a message
    read edit_note: (
        self: Receiver,
        id: string,
        comment: string,
        body: string
    ) -> (boolean?, string?),
    ---one of the caller's own comments deleted, or nil and a message
    read delete_note: (self: Receiver, id: string, comment: string) -> (boolean?, string?),
    ---the card moved to the recycle bin, or nil and a message when the backend refuses
    read bin: ((self: Receiver, id: string) -> (boolean?, string?))?,
    ---the cards waiting in the recycle bin, or nil and a message
    read binned: ((
        self: Receiver
    ) -> ({ { id: string, name: string, restores_to: string } }?, string?))?,
    ---the name of the column the binned card came back to, or nil and a message
    read restore: ((self: Receiver, id: string) -> (string?, string?))?,
    ---a link of that kind (`blocked_by`, `blocks`, `related` or `parent`, which names the other
    ---card as the epic) from the card to the card with that full id, which may sit on another
    ---board; linking twice changes nothing
    read link: (self: Receiver, id: string, kind: string, other: string) -> (boolean?, string?),
    ---the links the card holds plus a `blocks`, `related` or `child` entry for each link another
    ---card holds on it, in the order the backend gives them
    read links: (self: Receiver, id: string) -> ({ Link }?, string?),
    ---whether a card outside Done blocks the card, with the open blocker's id when it does, or nil
    ---and a message when the links could not be read; a blocker named by `except` is left out
    read blocked: (self: Receiver, id: string, except: string?) -> (boolean?, string?),
    ---the link of that kind from the card to the card with that full id removed, or nil and a
    ---message when the card holds no such link or the backend refuses the change
    read unlink: (self: Receiver, id: string, kind: string, other: string) -> (boolean?, string?),
    ---the files the card holds, oldest first, or nil and a message
    read attachments: (self: Receiver, id: string) -> ({ Attachment }?, string?),
    ---the file at that path uploaded to the card, or nil and the backend's refusal as it words it
    read attach: (self: Receiver, id: string, path: string) -> (Attachment?, string?),
    ---the attachment with that full id after the file at that path replaced its bytes, or nil and
    ---the backend's refusal
    read replace: (
        self: Receiver,
        id: string,
        attachment: string,
        path: string
    ) -> (Attachment?, string?),
    ---the open questions addressed to the calling token, oldest first, or nil and a message
    read questions: (self: Receiver) -> ({ OpenQuestion }?, string?),
    ---the attachment with that full id removed, or nil and a message
    read detach: (self: Receiver, id: string, attachment: string) -> (boolean?, string?),
    ---the attachment's bytes written to the path, or nil and why not
    read download: (
        self: Receiver,
        id: string,
        attachment: string,
        path: string
    ) -> (boolean?, string?),
    ---the flags of the column named set, or nil and the backend's refusal
    read set_column: (
        self: Receiver,
        name: string,
        fields: { [string]: boolean }
    ) -> (boolean?, string?),
    ---the board's reviewer seats in the order the board keeps them, each with a `name` and a
    ---`role`, or nil with a message and the HTTP status of a refusal
    read board_seats: (
        self: Receiver
    ) -> ({ { name: string, role: string? } }?, string?, number?),
    ---the credential behind the token in use, never the token, or nil with a message and the
    ---reason it was not read
    read whoami: ((self: Receiver) -> (Who?, string?, WhoamiReason?))?,
    ---the permission catalog in Pomb's order, or nil and a message
    read permissions: ((self: Receiver) -> ({ Permission }?, string?))?,
    ---a role token issued as a child of the token in use, without the token itself, or nil and
    ---why nothing was issued
    read mint: ((
        self: Receiver,
        role: string,
        name: string,
        opts: MintOpts?
    ) -> ({ role: string, label: string, expires: number }?, string?))?,
    ---the role token of the name deleted, with `revoked` false when nothing was left to revoke, or
    ---nil and a message
    read revoke: ((
        self: Receiver,
        name: string
    ) -> ({ revoked: boolean }?, string?, boolean?))?,
    ---an agent role made with the permissions of its template, or nil and why none was made
    read add_role: ((
        self: Receiver,
        name: string,
        permissions: { string }
    ) -> ({ id: string, name: string }?, string?))?,
    ---true once the role is granted on every named board, which are all found before the first
    ---grant and each reported to `granted` as its grant is made, or nil and why a grant failed
    read grant_role: ((
        self: Receiver,
        role: string,
        boards: { string },
        granted: (board: string) -> ()
    ) -> (boolean?, string?))?,
    ---true once a device pairing is approved as the named role, or nil and why it was not
    read approve_device: ((self: Receiver, code: string, role: string) -> (boolean?, string?))?,
    ---the card turned into an epic, checked against the claim's fence when one is given, or nil
    ---and the backend's refusal, as for a card that is already an epic
    read make_epic: (self: Receiver, id: string, fence: number?) -> (boolean?, string?),
    ---the card's epic and the count of its children
    read family: (self: Receiver, id: string) -> (Family?, string?),
    ---every card labelled needs:human on the boards the token sees, newest column entry first,
    ---with the names of the boards whose cards the token could not read, or nil and a message
    read needs_human: (self: Receiver) -> ({ HumanCard }?, ({ string } | string)?),
    ---the backend of another board on the same server, or nil and a message
    read other_board: (self: Receiver, name: string) -> (Backend?, string?),
    ---whether the board exists, or nil and a message
    read find: (self: Receiver) -> (boolean?, string?),
    ---the names of the boards the token sees, in the server's order, or nil and a message
    read boards: (self: Receiver) -> ({ string }?, string?),
    ---the columns of the named board, or of this one when nil, in board order, or nil and a
    ---message
    read columns: (self: Receiver, name: string?) -> ({ ColumnRow }?, string?),
    ---the events after the cursor, oldest first, held up to `timeout` seconds
    read wait: (
        self: Receiver,
        after: string?,
        kinds: { string }?,
        timeout: number?
    ) -> (Events?, string?, string?, boolean?),
    ---the card moved to a column, or nil, a message and `full` when Pomb refuses it at a limit,
    ---or nil, no message and `no_column` or `no_lane` when the board lacks it, which
    ---`move_refusal` writes
    read move: (
        self: Receiver,
        id: string,
        column: string,
        opts: MoveOpts?
    ) -> (boolean?, string?, MoveReason?),
    ---the card moved to a column of the Pomb board `name` after both boards' palettes and field
    ---keys were read, or nil and a message, or nil, no message, a reason and its detail, which
    ---`cross_move_refusal` writes
    read move_to_board: (
        self: Receiver,
        id: string,
        name: string,
        column: string,
        opts: MoveOpts?
    ) -> (boolean?, string?, CrossMoveReason?, string?),
    ---the column and group limits the board holds, or those of the Pomb board named `name`, empty
    ---on a board with none, or nil and a message
    read limits: (self: Receiver, name: string?) -> (Limits?, string?),
    ---the group that spans exactly those columns set to hold at most `limit` cards, or nil and a
    ---message
    read set_limit_group: (
        self: Receiver,
        names: { string },
        limit: number
    ) -> (boolean?, string?),
    ---the board's limit mode set to `refuse` or `warn`, or nil and a message
    read set_limit_mode: (self: Receiver, mode: string) -> (boolean?, string?),
    ---the fence of the owner grab, renewed when the caller's live fence is given
    read claim: (
        self: Receiver,
        id: string,
        claimant: string,
        opts: ClaimOpts
    ) -> (number?, string?),
    ---the owner lease ended, or nil, a message, or for a fixed refusal nil, no message, its reason
    ---and the detail the sentence names (the holder, or the card id), which `release_refusal`
    ---writes
    read release: (
        self: Receiver,
        id: string,
        fence: number?,
        expected: string?
    ) -> (boolean?, string?, ReleaseReason?, string?),
    ---the card's plan escalated to the tier, as `needs:lead` for `lead`, checked against the
    ---claim's fence when one is given, or nil and a message
    read escalate: (
        self: Receiver,
        id: string,
        tier: string,
        reason: string,
        fence: number?
    ) -> (boolean?, string?),
    ---the pid of a detached loop that renews the owner lease every tick until the state file
    ---loses the fence or the ticks run out
    read keepalive: (
        self: Receiver,
        id: string,
        fence: number,
        ticks: number,
        state: string,
        name: string
    ) -> (number?, string?),
    ---why the call that wrote the message failed, nil when the backend recorded no reason
    read failure: (self: Receiver, message: string?) -> TransportFailure?,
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
    ---how many cards this card blocks
    blocks: number,
    ---the card's page on the host, as `show` prints it
    link: string,
    ---the answer state: `none`, `owner commented`, `partly answered` or `unknown`
    state: string,
}

export type NoteOpts = {
    ---the comment's kind, lowercase
    kind: string?,
    ---the label the comment is written under
    author: string?,
    ---whether the body ends with the trailer that names the posting agent
    agent: boolean?,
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
    ---the id of the token that wrote it, which survives a rename, nil on a board that keeps none
    token_id: string?,
    ---when it was written, as an RFC 3339 stamp
    at: string,
    ---its text, without the agent trailer
    body: string,
    ---its text as the board stores it, nil on a board whose `body` is already that text
    stored: string?,
    ---its kind tag, when it has one
    kind: string?,
    ---the role label it was written under, when it has one
    author: string?,
    ---the agent name of the trailer line dev appended to the body, nil when it holds none
    agent: string?,
    ---the kind of actor that wrote it, `human` or `agent`, when known
    actor: string?,
    ---the structured question the comment holds, with its answer once given
    question: Question?,
}

export type QuestionChoice = {
    ---the choice's label
    label: string,
    ---the id of the column the card moves to, nil when the choice names none
    column_id: string?,
    ---the name of that column, nil when the choice names none
    column: string?,
}

export type Question = {
    ---the question
    text: string,
    ---the choices in order, empty when the question offers none
    choices: { QuestionChoice },
    ---the number of the recommended choice, nil when none is
    recommended: number?,
    ---who the question is for, nil for the owner
    addressee: string?,
    ---how the question was answered, nil while it is open
    answer: StoredAnswer?,
}

export type StoredAnswer = {
    ---the number of the choice picked, nil for an answer in the owner's words
    choice: number?,
    ---the owner's own words, nil for a choice
    other: string?,
    ---the owner's quote
    quote: string?,
    ---the account that answered
    answered_by: string?,
    ---when Pomb stored the answer, as an RFC 3339 stamp
    answered_at: string?,
}

export type AnswerReceipt = {
    ---the full id of the question's comment
    id: string,
    ---the account that answered, as Pomb stored it
    answered_by: string?,
    ---when Pomb stored the answer, as an RFC 3339 stamp
    answered_at: string?,
    ---whether Pomb sent no reply and the stored answer was found by reading the question again
    recovered: boolean,
}

export type Drift = {
    ---the permissions held beyond the role's template
    beyond: { string },
    ---the permissions of the role's template that are missing
    lacks: { string },
}

export type Who = {
    ---the credential's name
    name: string,
    ---the credential's kind
    kind: string,
    ---how far the credential reaches
    scope: string,
    ---the role the credential holds
    role: string?,
    ---the preset the credential was minted from
    preset: string?,
    ---the label the credential carries
    label: string?,
    ---who issued the credential
    issuer: string?,
    ---when the credential expires
    expires: number?,
    ---the boards the credential reaches
    boards: { string } | string,
    ---the permissions the credential holds
    permissions: { string },
    ---whether the credential holds the all grant
    all: boolean,
    ---whether the credential holds the opt-in that lets it approve device pairings
    issues_roots: boolean,
    ---where the credential came from, a `[board.pomb]` setting or an issued token
    setting: string,
    ---how far the permissions moved from the role's template
    drift: Drift?,
}

export type Permission = {
    ---the permission's name
    name: string,
    ---the group the permission belongs to
    group: string,
    ---the presets that hold the permission
    presets: { string },
}

export type MintOpts = {
    ---the token's lifetime in hours, `M.MAX_TOKEN_HOURS` when nil
    hours: number?,
    ---whether to delete the live token of the name on Pomb first, keeping its file until the new
    ---token replaces it
    renew: boolean?,
    ---the name that keys the token file, `name` when nil
    file: string?,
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
    ---who the question is for, nil for the owner
    addressee: string?,
}

export type NextOpts = {
    ---the label the card must carry
    label: string?,
    ---the most Pomodori the card may be, nil for any size
    max_size: number?,
    ---the name of the lane the card must sit in
    lane: string?,
    ---ranks a card that may be taken, nil to skip it, nil with a message when it failed
    tier: TierFn?,
}

---Rank a card that `next` may take, the first return nil to skip the card and the second the
---reason a read failed.
export type TierFn = (card: Card) -> (Rank?, string?)

export type Rank = {
    ---1 for a trunk-blocker, 2 for work of a started epic and 3 for the rest
    tier: number,
    ---the position of the started epic that gives a tier 2 card its place, 0 in another tier
    epic: number,
}

export type AddOpts = {
    ---the card's description
    description: string?,
    ---the standard value of the palette colour to give it
    color: string?,
    ---the run commands to give it, one checks row each
    checks: { string }?,
    ---the labels to give it
    labels: { string }?,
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
    failure: (self: Layout, message: string?) -> TransportFailure?,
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
    set_color: (self: Layout, id: string, fields: ColorFields) -> (boolean?, string?),
    ---the labels highlighted by this call, empty when all were, false when the board has no label
    ---settings, or nil and a message
    add_highlights: (self: Layout, wanted: { Highlight }) -> ({ string } | false | nil, string?),
    ---a card's name or colour
    set_card: (self: Layout, id: string, fields: CardFields) -> (boolean?, string?),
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
    ---the board's reviewer seats in the order the board keeps them, each with a `name` and a
    ---`role`, or nil with a message and the HTTP status of a refusal
    board_seats: (self: Layout) -> ({ { name: string, role: string } }?, string?, number?),
    ---the limit groups the board holds, false when the board has no limits to set, or nil and a
    ---message
    limit_groups: (self: Layout) -> ({ LimitGroupRow } | false | nil, string?),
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

---The name of the custom field that holds the kind of action a card needs.
M.ACTION_FIELD = "action"

---The action values only a human can act on.
M.HUMAN_ACTIONS = { "decision", "local-action", "verification" }

---The names of the card fields that init defines after the checks field, in order.
M.CARD_FIELDS = { M.ALLOW_FIELD, M.TESTS_FIELD, M.FILES_FIELD }

---Return the key a Pomb board gives the custom field `name`.
---
---The key is the `[board.pomb] field_prefix` of the user config, `dev` when the key is unset or
---empty, a dot and the name.
---@param name one of the four field names
---@return the key on the wire
function M.field_key(name: string): string
    local setting = config.user("board.pomb.field_prefix")
    local prefix = if type(setting) == "string" and setting ~= ""
        then setting
        else DEFAULT_FIELD_PREFIX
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
local MoveReasons: { FULL: "full", NO_COLUMN: "no_column", NO_LANE: "no_lane" } =
    { FULL = "full", NO_COLUMN = "no_column", NO_LANE = "no_lane" }
M.MoveReason = MoveReasons

export type CrossMoveReason = "palette" | "fields" | "no_column" | "done"

---The reasons a move to another board names beside its detail when the refusal is a fixed one.
local CrossMoveReasons: {
    PALETTE: "palette",
    FIELDS: "fields",
    NO_COLUMN: "no_column",
    DONE: "done",
} =
    { PALETTE = "palette", FIELDS = "fields", NO_COLUMN = "no_column", DONE = "done" }
M.CrossMoveReason = CrossMoveReasons

---Write why a move to another board was refused, from the reason the backend named.
---@param reason the reason the backend named
---@param detail what differs, the palette colours or the field keys
---@param name the target board's name
---@param column the column of the move
---@return the text
function M.cross_move_refusal(
    reason: CrossMoveReason?,
    detail: string?,
    name: string,
    column: string
): string
    if reason == M.CrossMoveReason.PALETTE then
        return "Board " .. name .. " has a different palette (" .. required(detail) .. ")."
    elseif reason == M.CrossMoveReason.FIELDS then
        return "Board " .. name .. " lacks the field keys " .. required(detail) .. "."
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
local SeatReasons: { NO_SEAT: "no_seat", HELD: "held" } = { NO_SEAT = "no_seat", HELD = "held" }
M.SeatReason = SeatReasons

export type ReleaseReason = "held_by_member" | "no_card" | "not_held"

---The reasons a claim release names beside its message when the refusal is a fixed one.
local ReleaseReasons: {
    HELD_BY_MEMBER: "held_by_member",
    NO_CARD: "no_card",
    NOT_HELD: "not_held",
} =
    { HELD_BY_MEMBER = "held_by_member", NO_CARD = "no_card", NOT_HELD = "not_held" }
M.ReleaseReason = ReleaseReasons

---Write why a move was refused, from the reason the backend named.
---@param reason the reason the backend named
---@param why the backend's message, which a reason code leaves out
---@param column the column of the move
---@param lane the lane of the move
---@return the text
function M.move_refusal(reason: MoveReason?, why: string?, column: string, lane: string?): string
    if reason == M.MoveReason.NO_COLUMN then
        return "The board has no " .. column .. " column. Run `dev board init`."
    elseif reason == M.MoveReason.NO_LANE then
        return "The board has no " .. required(lane) .. " lane."
    end
    return text.sentence(required(why))
end

---Write why Pomb refused the seat verdict.
---@param reason the reason the backend named
---@param why the backend's message
---@param seat the seat of the verdict
---@param card the card's short id, which the reset command names
---@return the text
function M.seat_refusal(reason: SeatReason?, why: string, seat: string, card: string): string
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
local FileReasons: {
    MAKE_DIR: "make_dir",
    WRITE: "write",
    NOT_TOKEN_FILE: "not_token_file",
    DELETE: "delete",
    PROTECT: "protect",
    LOCK: "lock",
    READ: "read",
    NOT_JSON: "not_json",
} =
    {
        MAKE_DIR = "make_dir",
        WRITE = "write",
        NOT_TOKEN_FILE = "not_token_file",
        DELETE = "delete",
        PROTECT = "protect",
        LOCK = "lock",
        READ = "read",
        NOT_JSON = "not_json",
    }
M.FileReason = FileReasons

local function with_cause(base: string, why: string?): string
    if why then
        return base .. ": " .. (text.trim(why):gsub("%.$", "")) .. "."
    end
    return base .. "."
end

---Write why a state file could not be used, from the reason.
---@param reason the fixed reason
---@param why the lower layer's message, which a reason code leaves out
---@param detail the path or directory the reason names
---@return the text
function M.file_refusal(reason: FileReason?, why: string?, detail: string?): string
    local Reason = M.FileReason
    if reason == Reason.MAKE_DIR then
        return "Cannot make " .. required(detail) .. "."
    elseif reason == Reason.WRITE then
        return with_cause("Cannot write " .. required(detail), why)
    elseif reason == Reason.LOCK then
        return with_cause("Cannot lock " .. required(detail), why)
    elseif reason == Reason.READ then
        return with_cause("Cannot read " .. required(detail), why)
    elseif reason == Reason.NOT_JSON then
        return required(detail) .. " is not valid JSON."
    elseif reason == Reason.NOT_TOKEN_FILE then
        return "The token file " .. required(detail) .. " is not a token file."
    elseif reason == Reason.DELETE then
        return "Cannot delete " .. required(detail) .. "."
    elseif reason == Reason.PROTECT then
        return "Cannot protect " .. required(detail) .. "."
    end
    return text.sentence(required(why))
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
    | "secret"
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
local TransportReasons: {
    UNREACHABLE: "unreachable",
    UNREADABLE: "unreadable",
    REFUSED: "refused",
    EXPIRED: "expired",
    DENIED: "denied",
    UNASSIGNED: "unassigned",
    EXCEEDS: "exceeds",
    LOCKED: "locked",
    PASS_TIMEOUT: "pass_timeout",
    PASS_ENTRY: "pass_entry",
    PASS_EMPTY: "pass_empty",
    SECRET: "secret",
    NO_COLUMN: "no_column",
    NO_LANE: "no_lane",
    NO_COLOUR: "no_colour",
    NO_BOARD: "no_board",
    UNLISTED_BOARD: "unlisted_board",
    NO_FENCE: "no_fence",
    NO_TOKEN: "no_token",
    ROLES_NOT_HELD: "roles_not_held",
    ROLES_NO_BOARD: "roles_no_board",
    ROLES_QUOTA: "roles_quota",
    NOT_YOURS: "not_yours",
    NEEDS_LEAD: "needs_lead",
} =
    {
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
        SECRET = "secret",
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
M.TransportReason = TransportReasons

export type WhoamiReason = "unreachable" | "refused" | "expired" | "unavailable" | "no_credential"

---The fixed reasons a credential could not be read, beside the sentence that says why.
local WhoamiReasons: {
    UNREACHABLE: "unreachable",
    REFUSED: "refused",
    EXPIRED: "expired",
    UNAVAILABLE: "unavailable",
    NO_CREDENTIAL: "no_credential",
} =
    {
        UNREACHABLE = "unreachable",
        REFUSED = "refused",
        EXPIRED = "expired",
        UNAVAILABLE = "unavailable",
        NO_CREDENTIAL = "no_credential",
    }
M.WhoamiReason = WhoamiReasons

local UNAVAILABLE = "Board unavailable: "
local BOARD_REFUSED = "Board refused: "
local SERVER_ERROR = 500
local LOCKED_DEFAULT = "comments, moves, edits, reorders and resizes are refused"
    .. " until the owner answers and the label that locks it is removed"

local CURL_EXITS: { [string]: number } = { resolve = 6, connect = 7, timeout = 28, tls = 35 }
local CURL_OTHER = 1

local function token_name(detail: TransportDetail): string
    return detail.role and ("This token (role " .. detail.role .. ")") or "This token"
end

---Name the curl exit code a failed `dev.http` request stands for, which the
---unreachable message names.
---@param kind the failure kind `dev.http` returned
---@return the code, 6 for resolve, 7 for connect, 28 for timeout, 35 for tls, else 1
function M.curl_exit(kind: string?): number
    return kind and CURL_EXITS[kind] or CURL_OTHER
end

---Sort the failure of a credential read into the reason a caller acts on.
---
---Pomb is unreachable when the request never got an answer, and it refused when it answered that
---the token may not do this. An answer that proves nothing about the token, such as a gateway
---error, an unreadable page or a locked token store, is unavailable.
---@param failure the failure `Backend:failure` returned for the sentence of the read
---@return the reason
function M.whoami_reason(failure: TransportFailure?): WhoamiReason
    if type(failure) ~= "table" then
        return WhoamiReasons.UNAVAILABLE
    end
    local Reason = TransportReasons
    local reason = failure.reason
    if reason == Reason.UNREACHABLE then
        return WhoamiReasons.UNREACHABLE
    elseif reason == Reason.EXPIRED then
        return WhoamiReasons.EXPIRED
    elseif reason == Reason.DENIED or reason == Reason.UNASSIGNED or reason == Reason.EXCEEDS then
        return WhoamiReasons.REFUSED
    elseif reason == Reason.REFUSED then
        local detail: TransportDetail = failure.detail or {}
        local status = detail.status
        if status ~= nil and status < SERVER_ERROR then
            return WhoamiReasons.REFUSED
        end
    end
    return WhoamiReasons.UNAVAILABLE
end

---Write why Pomb or its token could not be used, from the reason.
---@param reason the fixed reason
---@param detail what the reason names
---@return the text
function M.transport_refusal(reason: TransportReason, detail: TransportDetail?): string
    local Reason = M.TransportReason
    local named: TransportDetail = detail or {}
    if reason == Reason.UNREACHABLE then
        return UNAVAILABLE
            .. with_cause(
                `Cannot reach {required(named.url)} (curl exit {required(named.code)})`,
                named.reason
            )
    elseif reason == Reason.UNREADABLE then
        return UNAVAILABLE .. "Pomb sent an answer dev cannot read."
    elseif reason == Reason.REFUSED then
        local prefix = required(named.status) < SERVER_ERROR and BOARD_REFUSED or UNAVAILABLE
        return prefix .. with_cause("Pomb answered " .. required(named.status), named.message)
    elseif reason == Reason.EXPIRED then
        return UNAVAILABLE .. "The role token expired. Mint it again from its issuer."
    elseif reason == Reason.DENIED then
        return BOARD_REFUSED
            .. "Pomb answered 403. "
            .. token_name(named)
            .. " lacks the "
            .. required(named.permission)
            .. " permission on every board. Use a token that has it."
    elseif reason == Reason.UNASSIGNED then
        return BOARD_REFUSED
            .. token_name(named)
            .. " has the "
            .. required(named.permission)
            .. " permission but is not assigned to board "
            .. required(named.board_id)
            .. ". Add the board to the token."
    elseif reason == Reason.EXCEEDS then
        return BOARD_REFUSED
            .. with_cause(
                "Pomb answered 403",
                "the " .. required(named.role) .. " role cannot " .. required(named.action)
            )
    elseif reason == Reason.LOCKED then
        return with_cause("Pomb locked this card", named.message or LOCKED_DEFAULT)
    elseif reason == Reason.PASS_TIMEOUT then
        return UNAVAILABLE .. "The password store timed out."
    elseif reason == Reason.PASS_ENTRY then
        return UNAVAILABLE
            .. "The password store is locked or has no entry "
            .. required(named.entry)
            .. "."
    elseif reason == Reason.PASS_EMPTY then
        return UNAVAILABLE .. "The token is empty or not plain text."
    elseif reason == Reason.SECRET then
        local source = `Cannot read the Pomb token from {required(named.reference)}`
        return UNAVAILABLE .. with_cause(source, named.message)
    elseif reason == Reason.NO_COLUMN then
        return UNAVAILABLE .. "The board has no " .. required(named.name) .. " column."
    elseif reason == Reason.NO_LANE then
        return UNAVAILABLE .. "The board has no " .. required(named.name) .. " lane."
    elseif reason == Reason.NO_COLOUR then
        return UNAVAILABLE .. "The board has no " .. required(named.name) .. " colour."
    elseif reason == Reason.NO_BOARD then
        return UNAVAILABLE .. "Pomb has no board named " .. required(named.name) .. "."
    elseif reason == Reason.UNLISTED_BOARD then
        local boards = required(named.names)
        return UNAVAILABLE
            .. "Pomb lists no board named "
            .. required(named.name)
            .. " for this token, which is assigned only to "
            .. (#boards > 0 and table.concat(boards, ", ") or "no boards")
            .. ". If the board exists, add it to the token."
    elseif reason == Reason.NO_FENCE then
        return UNAVAILABLE .. "Pomb sent an owner with no fence."
    elseif reason == Reason.NO_TOKEN then
        return UNAVAILABLE .. "Pomb sent no usable token."
    elseif reason == Reason.ROLES_NOT_HELD then
        return BOARD_REFUSED
            .. "The token"
            .. (named.role and (" (role " .. named.role .. ")") or "")
            .. " does not hold board "
            .. required(named.name)
            .. " ("
            .. required(named.id)
            .. "), so it cannot be granted the standard roles. Add the board to the token."
    elseif reason == Reason.ROLES_NO_BOARD then
        return BOARD_REFUSED
            .. text.sentence(
                "Board "
                    .. required(named.name)
                    .. " does not exist on Pomb. It cannot be granted the standard roles. "
                    .. required(named.message)
            )
    elseif reason == Reason.ROLES_QUOTA then
        return BOARD_REFUSED
            .. text.sentence(
                "The account is over its quota. The standard roles cannot be created. "
                    .. required(named.message)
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
---@param failure the failure `Backend:failure` returned, with its reason and detail
---@return whether a token with more permissions would be let through
function M.forbidden(failure: TransportFailure?): boolean
    if type(failure) ~= "table" then
        return false
    end
    local Reason = M.TransportReason
    local reason = failure.reason
    local detail: TransportDetail = failure.detail or {}
    local mendable = reason == Reason.REFUSED or reason == Reason.DENIED or reason == Reason.EXCEEDS
    return mendable and detail.status == 403
end

---Write why a claim was not released, from the reason the backend named.
---@param reason the reason the backend named
---@param why the backend's message, which a reason code leaves out
---@param detail the holder or the card id the backend named
---@param fence the fence of the release
---@return the text
function M.release_refusal(
    reason: ReleaseReason?,
    why: string?,
    detail: string?,
    fence: number?
): string
    local Reason = M.ReleaseReason
    if reason == Reason.HELD_BY_MEMBER then
        return "The card is held by "
            .. required(detail)
            .. ". Only that member can release it in Pomb."
    elseif reason == Reason.NO_CARD then
        return "The board has no card " .. required(detail) .. "."
    elseif reason == Reason.NOT_HELD then
        return "The claim on "
            .. required(detail)
            .. " is not held with fence "
            .. tostring(fence)
            .. "."
    end
    return text.sentence(required(why))
end

---The label of a card that waits on the owner, which `stale` lists apart at any age.
M.NEEDS_HUMAN = "needs:human"

---The label of a card that waits on a higher tier.
M.NEEDS_LEAD = "needs:lead"

---The label of a card whose plan a planner must check, which escalates to `needs:lead`.
M.NEEDS_PLANNER = "needs:planner"

---The label of a card an agent decided in place of a `needs:human` question, which `audit` lists.
M.DECIDED = "decided"

---The Blocked escalation label that each `--for` word of `next` and `wait` matches.
local BLOCKED_LABELS: { [string]: string } = { planner = M.NEEDS_PLANNER, lead = M.NEEDS_LEAD }
M.BLOCKED_LABELS = BLOCKED_LABELS

---The label `discard` puts on a card it drops, which a Done card may carry unticked.
M.DISCARDED = "discarded"

---The label of a run card, which holds a session's orders and never comes up as the next card.
M.RUN = "run"

---The prefix of a run card's name, which `session --end` looks for.
M.RUN_NAME = "run "

---The label of a card whose change unblocks every landing, which skips the in-flight limits.
M.TRUNK_BLOCKER = "trunk-blocker"

---The label of a card that ships no change, which moves to Done with no proof.
M.NO_CHANGE = "no-change"

---The names in a multiline text field, one per line.
---@param value the field's value
---@return the non-blank lines, empty for any other value
function M.names(value: string | { string } | nil): { string }
    local names: { string } = {}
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

---Drop the trailing slashes of a path in a files field.
---@param path the path as the field names it
local function trim_path(path: string): string
    return (path:gsub("/+$", ""))
end

---Tell whether two paths are the same or one is a parent folder of the other.
---@param left a path of a files field
---@param right a path of another files field
local function paths_overlap(left: string, right: string): boolean
    local a, b = trim_path(left), trim_path(right)
    return a == b or a:sub(1, #b + 1) == b .. "/" or b:sub(1, #a + 1) == a .. "/"
end

---Pair each path of one files field with each path of another that it overlaps.
---@param mine the paths of the chosen card
---@param theirs the paths of another card
function M.file_overlaps(mine: { string }, theirs: { string }): { FileOverlap }
    local found: { FileOverlap } = {}
    for _, left in ipairs(mine) do
        for _, right in ipairs(theirs) do
            if paths_overlap(left, right) then
                found[#found + 1] = { mine = left, theirs = right }
            end
        end
    end
    return found
end

---Find the newest question comment that nothing answers yet.
---@param comments the card's comments, oldest first
---@return the newest question, nil when none is open
function M.open_question(comments: { Comment }): Comment?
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
    return nil
end

---The answer states `needs_human` rows carry.
M.AnswerState = {
    NONE = "none",
    OWNER_COMMENTED = "owner commented",
    PARTLY_ANSWERED = "partly answered",
    UNKNOWN = "unknown",
}

---Name how far the owner has answered a card's comments.
---
---One structured question answered while another is open is partly answered. Otherwise a newest
---comment from the owner that is no answered question is an owner comment.
---@param comments the card's comments, oldest first
---@return the answer state
function M.answer_state(comments: { Comment }): string
    local answered, open = 0, 0
    for _, comment in ipairs(comments) do
        if comment.question then
            if comment.question.answer then
                answered += 1
            else
                open += 1
            end
        end
    end
    if answered > 0 and open > 0 then
        return M.AnswerState.PARTLY_ANSWERED
    end
    local newest = comments[#comments]
    if newest == nil or newest.actor ~= M.ACTOR.HUMAN then
        return M.AnswerState.NONE
    end
    if newest.question and newest.question.answer then
        return M.AnswerState.NONE
    end
    return M.AnswerState.OWNER_COMMENTED
end

---Whether a card carries a label.
---@param card the card
---@param label the label to look for
function M.labelled(card: Card, label: string): boolean
    for _, word in ipairs(card.labels or {}) do
        if word == label then
            return true
        end
    end
    return false
end

---The name of the card that holds the landing turn.
M.TURN_NAME = "landing turn"

---The notes the landing turn card holds before it rotates.
M.TURN_MAX_NOTES = 500

---The description the landing turn card is made with.
M.TURN_DESCRIPTION = "This is the landing turn that dev board land and dev board turn claim. "
    .. "Its dev-turn notes are the record, and nobody takes, moves or closes it.\n"
    .. `dev retires it to Done when it holds {M.TURN_MAX_NOTES} notes and makes a fresh one.`

---Check whether a card is the landing turn card, which no agent takes.
---@param card the card
function M.is_turn_card(card: Card): boolean
    return card.name == M.TURN_NAME
end

---Check that a name has the shape <repo>/<role>[/<card>].
---@param name the agent name
function M.agent_shape(name: string): boolean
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
---@param name the agent name
---@return the role, nil when the name has no role part
function M.agent_role(name: string?): string?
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

---The fewest characters of a description's sha256 that `dev board answer --seen` takes.
M.SEEN_PREFIX_CHARS = 8

---Test whether `word` is long enough, and made of hex digits and hyphens, to name a card.
---@param word the word to test
---@return whether the word can be a card id or a prefix of one
function M.is_card_prefix(word: string): boolean
    return #word >= M.MIN_PREFIX and word:find("^[%x-]+$") ~= nil
end

---Test whether `id` is a plain card id that no path or file body can misread.
---@param id the value to test
---@return whether it holds 1 to 64 letters, digits, underscores or hyphens
function M.is_card_id(id: unknown): boolean
    return type(id) == "string" and #id <= 64 and id:find("^[%w_-]+$") ~= nil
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

---The prefix of the comment `check` writes for the hits in a change description, which no note may
---begin with.
M.DESCRIPTION_PREFIX = "dev-description:"

---The prefix of the comment `review` writes, which no note may begin with.
M.REVIEW_PREFIX = "dev-review:"

M.TURN_PREFIX = "dev-turn:"

---The prefix of the comment a claim writes, which no note may begin with.
M.CLAIM_PREFIX = "dev-claim:"

---The prefix of the comment a tick writes, which no note may begin with.
M.TICK_PREFIX = "dev-tick:"

---The prefix of the comment a landing hold writes, which no note may begin with.
M.HOLD_PREFIX = "dev-hold:"

---The prefix of the comment a lift of the review round cap writes, which no note may begin with.
M.LIFT_PREFIX = "dev-lift:"

---The prefix of the comment an answer writes, which no note may begin with.
M.ANSWER_PREFIX = "dev-answer:"

---The `via` of a record written for an answer an earlier call stored, which kept no source.
M.VIA_UNRECORDED = "unrecorded"

---The keys `dev board ask --list` takes, which closed-list item a question belongs to.
M.LIST_KEYS = { "secrets", "destroy", "spend", "restart", "taste" }

---The list keys whose questions only the owner's typed words answer, which is every key but taste.
M.TYPED_ONLY_KEYS = {} :: { [string]: boolean }
for _, key in ipairs(M.LIST_KEYS) do
    if key ~= "taste" then
        M.TYPED_ONLY_KEYS[key] = true
    end
end

---The tag `dev board ask --list KEY` puts at the start of the question text.
---@param key the list key
---@return the tag, with its trailing space
function M.list_tag(key: string): string
    return `[list:{key}] `
end

---Read the list key a question's text was tagged with.
---@param text the question text
---@return the list key, nil when the text carries no tag
function M.question_list(text: string): string?
    return text:match("^%[list:([%w_-]+)%] ")
end

---The prefix of the comment a land writes once its recheck and compile rows passed, which no note
---may begin with.
M.LAND_ROWS_PREFIX = "dev-land-rows:"

local LAND_NOTE_COMMIT_PATTERNS = { "^landed commit (%x+) ", "^landed (%x+) on [^%s/]+/main" }
local LAND_NOTE_UNREAD_PATTERN =
    "^landed change [^,]+, run by [^,]+%. trunk could not be read after the land,"

---Read a comment body as a land note, in any case and after leading space.
---
---The land notes are the ones `dev board land` and `dev board move --landed-with` write, and the
---one Pomb writes. Every reader of a land note and the reserved check share this list.
---@param body the comment body
---@return whether the body starts the way a land note does
---@return the commit the note names, nil for the note written when trunk could not be read
function M.land_note(body: string): (boolean, string?)
    local head = required(body:match("^%s*(.-)$")):lower()
    for _, pattern in ipairs(LAND_NOTE_COMMIT_PATTERNS) do
        local commit = head:match(pattern)
        if commit then
            return true, commit
        end
    end
    return head:match(LAND_NOTE_UNREAD_PATTERN) ~= nil, nil
end

local RESERVED_PREFIXES = {
    M.LAND_ROWS_PREFIX,
    M.ANSWER_PREFIX,
    M.LIFT_PREFIX,
    M.CHECK_PREFIX,
    M.DESCRIPTION_PREFIX,
    M.REVIEW_PREFIX,
    M.TURN_PREFIX,
    M.CLAIM_PREFIX,
    M.TICK_PREFIX,
    M.HOLD_PREFIX,
}

---The commit and change a tick record names.
export type TickRev = {
    ---the full commit id of the working copy the tick ran in
    commit: string,
    ---the change id in a jj project, `-` in a git one
    change: string,
}

---The body of the comment that keeps who ticked an outcome.
---@param name the ticker's name
---@param number the outcome's number as `dev board show` lists it
---@param rev the working-copy commit and change the tick ran in, nil when none could be read
---@return the comment body
function M.tick_record(name: string, number: number, rev: TickRev?): string
    local body = M.TICK_PREFIX .. " by=" .. name .. " outcome=" .. number
    if rev then
        body ..= ` commit={rev.commit} change={rev.change}`
    end
    return body
end

---What a tick record says.
export type Tick = {
    ---the ticker's name
    by: string,
    ---the outcome's number
    outcome: number,
    ---the full commit id the tick named, nil in a record that names none
    commit: string?,
    ---the change id the tick named, nil in a record that names none
    change: string?,
}

---Read a tick record from a comment body.
---@param body the comment body
---@return the record, nil when the body is no tick record
function M.parse_tick(body: string): Tick?
    if body:sub(1, #M.TICK_PREFIX) ~= M.TICK_PREFIX then
        return nil
    end
    local rest = body:sub(#M.TICK_PREFIX + 1)
    local by, outcome, commit, change =
        rest:match("^ by=(%S+) outcome=(%d+) commit=(%x+) change=(%S+)$")
    if not by then
        by, outcome = rest:match("^ by=(%S+) outcome=(%d+)$")
        commit, change = nil, nil
    end
    local number = if outcome then tonumber(outcome) else nil
    if not by or not number then
        return nil
    end
    return { by = by, outcome = number, commit = commit, change = change }
end

---The names that ticked an outcome, read from the card's tick comments.
---@param comments the card's comments
---@return every name with a tick comment
function M.tickers(comments: { Comment }): { [string]: boolean }
    local names: { [string]: boolean } = {}
    for _, comment in ipairs(comments) do
        local tick = M.parse_tick(comment.body)
        if tick then
            names[tick.by] = true
        end
    end
    return names
end

---Who recorded an answer, and what the answer rests on.
export type AnswerRecord = {
    ---the agent that ran `dev board answer`
    by: string,
    ---the id prefix of the question
    question: string,
    ---the choice number, or `other` for an answer in words
    choice: string,
    ---`owner` for the owner's quote, otherwise the id of the evidence
    source: string,
    ---who made the choice when the owner did not, nil for an owner answer
    decided_by: string?,
    ---`typed` or `relay:NAME` for a quote, nil when the answer carried none
    via: string?,
}

---The body of the comment that keeps who recorded an answer and where it came from.
---@param record the recording agent, the question, the choice and the source
---@return the comment body
function M.answer_record(record: AnswerRecord): string
    local body =
        `{M.ANSWER_PREFIX} by={record.by} question={record.question} choice={record.choice} source={record.source}`
    if record.via then
        body ..= ` via={record.via}`
    end
    if record.decided_by then
        body ..= ` decided-by={record.decided_by}`
    end
    return body
end

---Read an answer record from a comment body.
---@param body the comment body
---@return the record, nil when the body is no answer record
function M.parse_answer(body: string): AnswerRecord?
    if body:sub(1, #M.ANSWER_PREFIX) ~= M.ANSWER_PREFIX then
        return nil
    end
    local rest = body:sub(#M.ANSWER_PREFIX + 1)
    local by, question, choice, source, tail =
        rest:match("^ by=(%S+) question=(%S+) choice=(%S+) source=(%S+)(.*)$")
    if not (by and question and choice and source and tail) then
        return nil
    end
    local via: string? = nil
    local carried: string?, after: string? = tail:match("^ via=(%S+)(.*)$")
    if carried and after then
        via = carried
        tail = after
    end
    local decided_by: string? = nil
    if tail ~= "" then
        local named: string? = tail:match("^ decided%-by=(%S+)$")
        if not named then
            return nil
        end
        decided_by = named
    end
    return {
        by = by :: string,
        question = question :: string,
        choice = choice :: string,
        source = source :: string,
        decided_by = decided_by,
        via = via,
    }
end

---The body of the comment that keeps who took a card after the claim lapses.
---@param name the claimant's name
---@return the comment body
function M.claim_record(name: string): string
    return M.CLAIM_PREFIX .. " by=" .. name
end

---The names that took a card, read from its claim comments.
---@param comments the card's comments
---@return every name with a claim comment
function M.claimants(comments: { Comment }): { [string]: boolean }
    local names: { [string]: boolean } = {}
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
---@param comments the card's comments, oldest first
---@return the latest claimant, nil when no claim comment exists
function M.last_claimant(comments: { Comment }): string?
    local last: string?
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #M.CLAIM_PREFIX) == M.CLAIM_PREFIX then
            last = comment.body:sub(#M.CLAIM_PREFIX + 1):match("^ by=(%S+)$") or last
        end
    end
    return last
end

local AGENT_TRAILER = "\n\ndev-agent: "

---Add the trailer line that names the posting agent to a free note.
---
---A record that begins with a `dev-` prefix keeps its exact body, since a dev without the trailer
---anchors its parsers at the end of the body.
---@param body the comment body
---@param agent the posting agent's name, nil or a name of no valid shape for none
---@return the body, with the trailer as its last line for a free note and a valid name
function M.with_agent(body: string, agent: string?): string
    local record = body:match("^%s*dev%-%a+:") ~= nil
    if agent and M.agent_shape(agent) and not record and not M.reserved(body) then
        return body .. AGENT_TRAILER .. agent
    end
    return body
end

---Split the agent trailer off a comment body.
---
---Only the last line counts, after a blank line, and the name must have the shape of an agent name,
---so a name in the text of a note is never read.
---@param body the comment body as Pomb stores it
---@return the body without the trailer
---@return the agent name, nil when the body ends with no valid trailer
function M.split_agent(body: string): (string, string?)
    local text, agent = body:match("^(.*)\n\ndev%-agent: ([^\n]+)$")
    if text and agent and M.agent_shape(agent) then
        return text, agent
    end
    return body, nil
end

---Read the claimant's name from a claim record, which holds it in its by= field.
---@param body the comment body
---@return the name, nil when the body is no claim record or the name has no agent shape
function M.claim_name(body: string): string?
    if body:sub(1, #M.CLAIM_PREFIX) ~= M.CLAIM_PREFIX then
        return nil
    end
    local name = body:sub(#M.CLAIM_PREFIX + 1):match("^ by=(%S+)$")
    if name and M.agent_shape(name) then
        return name
    end
    return nil
end

---Say whether a comment body begins with a prefix only a dev command writes, or ends with an agent
---trailer.
---@param body the comment body
---@return whether a note may not hold it
function M.reserved(body: string): boolean
    local head = required(body:match("^%s*(.-)$")):lower()
    for _, prefix in ipairs(RESERVED_PREFIXES) do
        if head:sub(1, #prefix) == prefix then
            return true
        end
    end
    if M.land_note(body) then
        return true
    end
    local _, agent = M.split_agent(body)
    return agent ~= nil
end

type NotedAfterOpts = {
    ---stop the scan at the next claim record
    stop_at_claim: boolean?,
}

---Say whether two comments came from the same token.
---
---The token id decides when both comments hold one, so a renamed token still matches. A comment
---without an id falls back to the token's name.
---@param a the first comment
---@param b the second comment
---@return whether one token wrote both
function M.same_token(a: Comment, b: Comment): boolean
    if a.token_id and b.token_id then
        return a.token_id == b.token_id
    end
    return a.who == b.who
end

---Say whether two comments came from the same poster.
---
---An equal token id matches. When both ids differ and both comments carry an agent name, the names
---decide, so a replaced token still matches its agent and another agent on the same-named token
---does not. Otherwise the token comparison decides.
---@param a the first comment
---@param b the second comment
---@return whether one poster wrote both
function M.same_poster(a: Comment, b: Comment): boolean
    if a.token_id and b.token_id then
        if a.token_id == b.token_id then
            return true
        end
        return a.agent ~= nil and a.agent == b.agent
    end
    return a.who == b.who
end

---Describe who posted a comment for a refusal.
---@param comment the comment
---@return the token name, with its id when the comment holds one
local function poster_label(comment: Comment): string
    if comment.token_id then
        return `{comment.who} (token {comment.token_id:sub(1, 8)})`
    end
    return comment.who
end

---Name the poster of the newest claim record of a claimant.
---@param comments the card's comments, oldest first
---@param claimant the name the claim record holds
---@return the record looked for and its poster, nil when no claim record names the claimant
function M.claim_poster(comments: { Comment }, claimant: string): string?
    local record = M.claim_record(claimant)
    local found: string?
    for _, comment in ipairs(comments) do
        if comment.body == record then
            found = `{record} posted by {poster_label(comment)}`
        end
    end
    return found
end

---Say whether a work note by the claim record's poster follows the comment at an index.
---@param comments the card's comments, oldest first
---@param at the index of the claim record
---@param opts the noted-after options
---@return whether a later non-decision, non-reserved note has the same poster
local function noted_after(comments: { Comment }, at: number, opts: NotedAfterOpts): boolean
    local claim = comments[at]
    for i = at + 1, #comments do
        local comment = comments[i]
        if opts.stop_at_claim and comment.body:sub(1, #M.CLAIM_PREFIX) == M.CLAIM_PREFIX then
            return false
        end
        local decision = comment.kind == M.NoteKind.DECISION
        if M.same_poster(comment, claim) and not decision and not M.reserved(comment.body) then
            return true
        end
    end
    return false
end

---Say whether a note followed the claimant's claim record, posted by the token that wrote it.
---@param comments the card's comments, oldest first
---@param claimant the name the claim record holds
---@return whether a note followed the record, nil when no claim record names the claimant
function M.noted_since_claim(comments: { Comment }, claimant: string): boolean?
    local record = M.claim_record(claimant)
    local claim_at: number?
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
---@param comments the card's comments, oldest first
---@param name the name to look for
---@return whether a note by the claim's poster follows a claim record of the name
function M.worked(comments: { Comment }, name: string): boolean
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
local SIZES: { [string]: string } =
    { ["1"] = "yellow", ["2"] = "green", ["3"] = "blue", ["3+"] = "red", [UNSIZED] = "white" }
M.SIZES = SIZES

local SIZE_WORDS = { "1", "2", "3", "3+", UNSIZED }

local SIZE_RANKS: { [string]: number } =
    { [SIZES["1"]] = 1, [SIZES["2"]] = 2, [SIZES["3"]] = 3, [SIZES["3+"]] = 4 }

---The size limits a runner may set, as the word it types and the most Pomodori it covers.
local SIZE_LIMITS: { [string]: number } = { ["1"] = 1, ["2"] = 2, ["3"] = 3 }
M.SIZE_LIMITS = SIZE_LIMITS

---Report whether a card is no bigger than a runner's size limit.
---@param card the card
---@param limit the most Pomodori the runner takes, nil for no limit
---@return whether there is no limit or the card is within it
function M.fits(card: Card, limit: number?): boolean
    local color = card.color
    return limit == nil or ((color and SIZE_RANKS[color]) or 0) <= limit
end

---The tier of a trunk-blocker card, which no other rank beats.
M.TIER_TRUNK_BLOCKER = 1

---The tier of the work of a started epic and of the cards that block it.
M.TIER_STARTED_EPIC = 2

---The tier of every other card.
M.TIER_REST = 3

---Report whether a rank comes before another, the lower tier first and then the lower epic.
---@param rank the rank to test
---@param other the rank to test it against, nil when none is held yet
---@return whether the rank is strictly before the other, or the other is nil
function M.ranks_first(rank: Rank, other: Rank?): boolean
    if other == nil then
        return true
    end
    if rank.tier ~= other.tier then
        return rank.tier < other.tier
    end
    return rank.epic < other.epic
end

---The stages a column map names, in board order.
M.STAGES = {
    "icebox",
    "backlog",
    "waiting",
    "ready",
    "progress",
    "review",
    "verify",
    "release",
    "blocked",
}

---The stage word Pomb holds on the column that waits for blockers, which dev finds by it.
M.WAITING_STAGE = "waiting"

---The name each stage has when the config map does not rename it.
local DEFAULT_NAMES: { [string]: string } = {
    icebox = "Icebox",
    backlog = "Backlog",
    waiting = "Waiting",
    ready = "Ready",
    progress = "In Progress",
    review = "Review",
    verify = "Verify",
    release = "Release",
    blocked = "Blocked",
    done = "Done",
}
M.DEFAULT_NAMES = DEFAULT_NAMES

type StagesFields = {
    ---the column of free-form cards, which are never scaffolded or checked
    icebox: string,
    ---the column of new cards, which planners size and split
    backlog: string,
    ---the column of cards that wait for their blockers, nil when the board has none
    waiting: string?,
    ---the column a worker takes cards from
    ready: string,
    ---the column of cards being worked, where a move keeps a claim's loop alive
    progress: string,
    ---the column of cards waiting for review
    review: string,
    ---the column of cards waiting for a verifier
    verify: string,
    ---the column of cards on main, not yet deployed or installed, which is the gate column when
    ---the board flags one
    release: string,
    ---the column flagged gate pending, where a landed card waits for its trunk runs, nil when the
    ---board flags none
    gate: string?,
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
---@param map the `[board.columns]` table, keyed by stage
---@param finished the names of the columns the backend marks finished
---@param waiting the name of the column that holds the waiting stage, nil when the board has none
---@param gate the name of the column flagged gate pending, which becomes the release column
---@return the resolved column set
function M.stages(
    map: { read [string]: unknown }?,
    finished: { string }?,
    waiting: string?,
    gate: string?
): Stages
    local mapped = map or {}
    local names: { [string]: string } = {}
    local list: { string } = {}
    for _, stage in ipairs(M.STAGES) do
        if stage == M.WAITING_STAGE then
            if waiting then
                list[#list + 1] = waiting
            end
            continue
        end
        local name = mapped[stage]
        names[stage] = if type(name) == "string" and name ~= "" then name else DEFAULT_NAMES[stage]
        if stage == "release" and gate and gate ~= "" then
            names[stage] = gate
        end
        list[#list + 1] = names[stage]
    end
    local fields: StagesFields = {
        icebox = names.icebox,
        backlog = names.backlog,
        waiting = waiting,
        ready = names.ready,
        progress = names.progress,
        review = names.review,
        verify = names.verify,
        release = names.release,
        gate = if gate and gate ~= "" then gate else nil,
        blocked = names.blocked,
        finished = finished or {},
        list = list,
        stale = {},
    }
    local done = mapped.done
    if type(done) == "string" and done ~= "" then
        fields.done = done
    end
    list[#list + 1] = fields.done or fields.finished[1] or DEFAULT_NAMES.done
    fields.stale = {
        [fields.backlog] = true,
        [fields.ready] = true,
        [fields.progress] = true,
        [fields.review] = true,
        [fields.verify] = true,
    }
    if waiting then
        fields.stale[waiting] = true
    end
    return setmetatable(fields, Stages)
end

---Name the first two stages a column map sends to one column, compared without case.
---@param map the `[board.columns]` table, keyed by stage
---@return the sentence naming both stages and the column, nil when none collide
function M.column_collision(map: { read [string]: unknown }?): string?
    local mapped = map or {}
    local owner: { [string]: string } = {}
    for _, stage in ipairs(M.STAGES) do
        if stage == M.WAITING_STAGE then
            continue
        end
        local given = mapped[stage]
        local name = if type(given) == "string" and given ~= "" then given else DEFAULT_NAMES[stage]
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
---@param backend the backend to retarget
---@param columns the `[board.columns]` map the runner resolves into
---@param root the project root the board's config lives under
---@param finished the names of the columns the backend marks finished
function M.retarget(
    backend: Backend,
    columns: { [string]: string }?,
    root: string?,
    finished: { string }?
)
    backend.column_map = columns
    local find = backend.waiting_column
    local waiting = if find then find(backend) else nil
    backend.stages = M.stages(columns, finished, waiting, M.gate_of(backend))
    backend.root = root
end

---Name the column a backend flags gate pending in the board it has already read.
---@param backend the backend to ask
---@return the column's name, nil when the board flags none or the backend cannot tell
function M.gate_of(backend: Backend): string?
    local find = backend.gate_column
    return if find then find(backend) else nil
end

---The column `discard` moves a card to: the mapped done column, else the first finished one.
function Stages.done_column(self: Stages): string
    return self.done or self.finished[1] or DEFAULT_NAMES.done
end

---Name a column from its full name or a stage name, in any case.
---@param word `ready`, `progress`, `Review`, a finished column's name and so on
---@return the column's name, or nil when it is not one of the board's
function Stages.column(self: Stages, word: string): string?
    local lowered = word:lower():gsub("%s+", " ")
    local named: { [string]: string? } = {
        icebox = self.icebox,
        backlog = self.backlog,
        waiting = self.waiting,
        ready = self.ready,
        progress = self.progress,
        review = self.review,
        verify = self.verify,
        release = self.release,
        blocked = self.blocked,
    }
    for _, stage in ipairs(M.STAGES) do
        if stage == lowered then
            return named[stage]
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
    return nil
end

---List the column names a user may type.
---@return the column names and the stage words
function Stages.help(self: Stages): string
    local names: { string } = {}
    local seen: { [string]: boolean } = {}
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
---@param word `1`, `2`, `3`, `3+` or `unsized`
---@return the colour's standard value, nil when the word is not a size
function M.size_color(word: string): string?
    return SIZES[word:lower()]
end

---List the size words a user may type.
---@return the five size words
function M.size_help(): string
    return table.concat(SIZE_WORDS, ", ")
end

---Tell whether a card has the colour a size word names, where no colour counts as white.
---@param card the card
---@param color the colour's standard value
function M.has_color(card: Card, color: string): boolean
    return (card.color or SIZES[UNSIZED]) == color
end

---Find the card, or other item with an id, that an id or a unique prefix of it names.
---@param items the board's cards, or a card's comments
---@param word the id or a prefix of at least 8 characters
---@param noun what the items are called in a message, `card` by default
---@return the item
---@return why no item matched
function M.resolve<T>(items: { T & { id: string } }, word: string, noun: string?): (T?, string?)
    local label = noun or "card"
    local prefix = word:lower()
    if not M.is_card_prefix(prefix) then
        return nil,
            ("A %s id needs at least %d hex characters: %s."):format(label, M.MIN_PREFIX, word)
    end
    local found: T?
    for _, item in ipairs(items) do
        if item.id:lower():sub(1, #prefix) == prefix then
            if item.id:lower() == prefix then
                return item, nil
            end
            if found then
                return nil,
                    "More than one "
                        .. label
                        .. " starts with "
                        .. word
                        .. ". Give more characters."
            end
            found = item
        end
    end
    if not found then
        return nil, "No " .. label .. " starts with " .. word .. "."
    end
    return found, nil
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

local function lines_of(description: string?): () -> string?
    return ((description or "") .. "\n"):gmatch("(.-)\n")
end

local function heading_of(line: string): string?
    return line:match("^##%s+(.-)%s*$")
end

---Give a description the three v4 headings, filling Problem from the text given. A text that
---already holds a v4 heading or the v1 Done when heading is kept as it is.
---@param description the text the caller gave, if any
---@return the text with the headings
function M.scaffold(description: string?): string
    local given = required((description or ""):match("^%s*(.-)%s*$"))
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
    local parts: { string } = {}
    for i, heading in ipairs(M.HEADINGS) do
        parts[i] = "## " .. heading .. "\n" .. (i == 1 and given ~= "" and given .. "\n" or "")
    end
    return table.concat(parts, "\n")
end

local HEX_MIN = 7

local function is_url(word: string): boolean
    return word:find("^%a[%w+.-]*://") ~= nil
end

local function is_path(word: string): boolean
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

local function is_hex_id(run: string): boolean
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
---@param comment the comment
---@return whether the comment should be refused
function M.mostly_ids(comment: string): boolean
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

local function is_land_line(line: string): boolean
    return (M.land_note(line))
end

---Warn about the hex ids, hashes and paths in prose. Text under a `## Change` or `## Source`
---heading is left out, and so is a URL and a line that starts the way a land note does.
---@param prose the description or note
---@return one line per offending word, in order, without repeats
function M.prose_warnings(prose: string?): { string }
    local warnings: { string } = {}
    local seen: { [string]: boolean } = {}
    local in_change = false
    local function warn(kind: string, word: string)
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
---@param outcome the outcome text
---@return one line, nil when the text names no such step
function M.outcome_warning(outcome: string?): string?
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
---@param outcome the outcome text
---@return one line each, empty when the text is clean
function M.text_warnings(outcome: string?): { string }
    local warnings = M.prose_warnings(outcome)
    local after_land = M.outcome_warning(outcome)
    if after_land then
        warnings[#warnings + 1] = after_land
    end
    return warnings
end

---Split a v1 `## Done when` checklist off a description: the `- [ ]` and `- [x]` items under that
---heading, and the description without the heading and those items.
---@param description the card's description
---@return the checklist items in order, nil when there are none
---@return the description without the heading and the items
function M.split_checklist(description: string?): ({ { name: string, done: boolean } }?, string?)
    local items: { { name: string, done: boolean } } = {}
    local kept: { string } = {}
    local current: string? = nil
    local cut = false
    for line in lines_of(description) do
        local name = heading_of(line)
        if name then
            current = name
        end
        local mark: string?, label: string?
        if current == DONE_WHEN and not name then
            mark, label = line:match("^%s*[-*]%s%[([ xX])%]%s+(%S.-)%s*$")
        end
        if mark and label then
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
        return nil, nil
    end
    local rest = table.concat(kept, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
    return items, rest
end

local function sections(description: string?): ({ [string]: boolean }, { [string]: boolean })
    local seen: { [string]: boolean } = {}
    local filled: { [string]: boolean } = {}
    local current: string? = nil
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
---@param problem the Problem text
---@param change the Change text
---@param out_of_scope the Out of scope text
---@param source the Source text, left out of the description when blank
---@return the three headings with their text, then Source when it has text
function M.compose(
    problem: string?,
    change: string?,
    out_of_scope: string?,
    source: string?
): string
    local texts = { problem, change, out_of_scope }
    local parts: { string } = {}
    for i, heading in ipairs(M.HEADINGS) do
        local body = required((texts[i] or ""):match("^%s*(.-)%s*$"))
        parts[i] = "## " .. heading .. "\n" .. (body ~= "" and body .. "\n" or "")
    end
    local quote = required((source or ""):match("^%s*(.-)%s*$"))
    if quote ~= "" then
        parts[#parts + 1] = "## " .. M.SOURCE .. "\n" .. quote .. "\n"
    end
    return table.concat(parts, "\n")
end

---The card fields that render as a block of list lines, in the order of the rendering.
M.BLOCK_FIELDS = { "checks", "allow", "tests", "files" }

---The outcomes block name and the block names of the list fields, which a description never holds.
local RENDERED_BLOCKS: { [string]: boolean } = { ["done when:"] = true }
for _, field in ipairs(M.BLOCK_FIELDS) do
    RENDERED_BLOCKS[field .. ":"] = true
end

---Find the first line of a description that is exactly a rendered block name.
---@param description the card's description
---@return the block line, nil when the text holds none
function M.rendered_blocks(description: string?): string?
    for line in (description or ""):gmatch("[^\n]+") do
        if RENDERED_BLOCKS[line] then
            return line
        end
    end
    return nil
end

---List what a card lacks of card format v4 outside Icebox: each missing heading, and Problem text.
---@param description the card's description
---@return the problems, empty when the card follows the format outside Icebox
function M.backlog_missing(description: string?): { string }
    local seen, filled = sections(description)
    local missing: { string } = {}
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
---@param description the card's description
---@return the problems, empty when the sections have the right shape
function M.shapes(description: string?): { string }
    local seen, filled = sections(description)
    local shapes: { string } = {}
    for _, heading in ipairs({ CHANGE, OUT_OF_SCOPE, M.SOURCE }) do
        if seen[heading] and not filled[heading] then
            shapes[#shapes + 1] = M.TEXT_UNDER .. heading
        end
    end
    local current: string? = nil
    local misplaced = false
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
---@param outcomes how many outcomes the epic has, left off the text when nil
---@return the epic rule, with the count when given
local function epic_outcomes_text(outcomes: number?): string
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
---its final check. A closing epic, one with every child Done, lacks nothing.
---@param card the card's size, description and outcome facts
---@return the problems, empty when the card may sit outside Icebox
function M.unplanned(card: Unplanned): { string }
    local color, description = card.color, card.description
    local missing: { string } = {}
    if card.closing then
        return missing
    end
    if color == nil or color == SIZES[UNSIZED] then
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
        if card.outcomes == 0 then
            if card.children == 0 then
                missing[#missing + 1] = "Done when outcomes"
            end
        elseif (card.children > 0 or card.epic) and card.outcomes > M.MAX_EPIC_OUTCOMES then
            missing[#missing + 1] = epic_outcomes_text(card.outcomes)
        end
    end
    return missing
end

---Count the children of a card that are not Done.
---@param children the card's children, nil when it has none
---@return how many children are open
function M.open_children(children: { done: number, total: number }?): number
    if not children then
        return 0
    end
    return children.total - children.done
end

---Check whether an epic has children and every one of them is Done.
---@param children the epic's children, nil when it has none
---@return whether it has children and none is open
function M.children_closed(children: { done: number, total: number }?): boolean
    return children ~= nil and children.total > 0 and M.open_children(children) == 0
end

---The mark an epic carries before its name in a listing.
---@param card the card
---@return `[epic]` with the open-children count when there are children, else empty
function M.epic_mark(card: Card): string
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
---@param checks the card's checks rows
---@param rows the rows the project requires
---@return the required rows no checks row satisfies
function M.missing_rows(checks: { string }, rows: { string }): { string }
    local missing: { string } = {}
    for _, row in ipairs(rows) do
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
---@param checks the card's checks rows
---@param bare the rows the project lists
---@return the listed rows no checks row equals
function M.missing_bare_rows(checks: { string }, bare: { string }): { string }
    local missing: { string } = {}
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
---a non-blank substring of one of the checks rows, or with `JUDGEMENT`. One
---period after either ending is allowed, and the ROW starts at the last `CHECK_OPEN`.
---@param outcomes the names of the card's outcomes
---@param checks the card's checks rows
---@return the names of the outcomes with neither ending, or a ROW no row holds
function M.unnamed_checks(outcomes: { string }, checks: { string }): { string }
    local unnamed: { string } = {}
    for _, outcome in ipairs(outcomes) do
        local name = outcome:gsub("%s+$", ""):gsub("%.$", "")
        local start = 0
        local from = 1
        while true do
            local found = name:find(M.CHECK_OPEN, from, true)
            if not found then
                break
            end
            start = found + #M.CHECK_OPEN
            from = found + 1
        end
        local row = start > 0 and name:match("^(.+)%)$", start)
        row = row and row:match("^%s*(.-)%s*$")
        local named = name:sub(-#M.JUDGEMENT) == M.JUDGEMENT
        for _, check in ipairs(checks) do
            if row and row ~= "" and check:find(row, 1, true) then
                named = true
            end
        end
        if not named then
            unnamed[#unnamed + 1] = outcome
        end
    end
    return unnamed
end

---List the outcomes that end in `JUDGEMENT`, which no check can fail.
---
---The ending test is the one `unnamed_checks` uses, with one period after it allowed.
---@param outcomes the names of the card's outcomes
---@return the names of the outcomes that end in `JUDGEMENT`
function M.judgement_outcomes(outcomes: { string }): { string }
    local judged: { string } = {}
    for _, outcome in ipairs(outcomes) do
        local name = outcome:gsub("%s+$", ""):gsub("%.$", "")
        if name:sub(-#M.JUDGEMENT) == M.JUDGEMENT then
            judged[#judged + 1] = outcome
        end
    end
    return judged
end

---List the names of outcomes.
---@param outcomes the outcomes
---@return their names in order
function M.outcome_names(outcomes: { Outcome }): { string }
    local names: { string } = {}
    for index, outcome in ipairs(outcomes) do
        names[index] = outcome.name
    end
    return names
end

---List what a card lacks of card format v4 to enter Ready: each missing or empty section, and
---Done when outcomes. The outcomes are 3 to 7 subtasks, or 1 to 3 for an epic.
---@param description the card's description
---@param outcomes how many outcomes the card has
---@param children how many children the card has
---@param epic whether the card is an epic even with no children
---@return the problems, empty when the card follows the format
function M.missing(
    description: string?,
    outcomes: number,
    children: number,
    epic: boolean?
): { string }
    local seen, filled = sections(description)
    local missing: { string } = {}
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
---@param label the palette label, nil when the card has no colour
---@return the label or `unsized`
function M.size(label: string?): string
    if label == nil or label == "" then
        return UNSIZED
    end
    return label
end

---Count the ticked outcomes of a card as `done/total`.
---@param card the card
---@return `1/3`, or `-` when the card has no outcomes
function M.ticks(card: Card): string
    local total, ticked = #card.outcomes, 0
    for _, outcome in ipairs(card.outcomes) do
        if outcome.done then
            ticked = ticked + 1
        end
    end
    return total > 0 and ticked .. "/" .. total or "-"
end

---Name the holder a card shows in a listing.
---@param card the card
---@param stages the board's stages
---@return the claimant, the last holder in parentheses, or nil when none shows
function M.holder_text(card: Card, stages: Stages?): string?
    if card.claimant then
        return card.claimant
    end
    if
        card.last_holder
        and stages
        and (card.column == stages.review or card.column == stages.verify)
    then
        return `({card.last_holder})`
    end
    return nil
end

---Say a card in one line.
---@param card the card
---@param opts which cells to add
---@return id prefix, column, the lane when asked for, size, labels, the ticks and the holder when asked for, and name
function M.cells(card: Card, opts: CellsOpts?): { string }
    local shown: CellsOpts = opts or {}
    local labels = #card.labels > 0 and table.concat(card.labels, ",") or "-"
    local cells = { card.id:sub(1, M.MIN_PREFIX), card.column }
    if shown.lanes then
        cells[#cells + 1] = card.lane or "-"
    end
    cells[#cells + 1] = card.size
    cells[#cells + 1] = labels
    if shown.progress then
        cells[#cells + 1] = M.ticks(card)
    end
    if shown.holders then
        cells[#cells + 1] = M.holder_text(card, shown.stages) or "-"
    end
    cells[#cells + 1] = M.epic_mark(card) .. card.name
    return cells
end

---Pad rows into aligned columns, with no trailing spaces.
---@param rows the cells of each row
---@return one line per row
function M.table_lines(rows: { { string } }): { string }
    local widths: { number } = {}
    for _, row in ipairs(rows) do
        for c, value in ipairs(row) do
            widths[c] = math.max(widths[c] or 0, text.width(value))
        end
    end
    local lines: { string } = {}
    for r, row in ipairs(rows) do
        local parts: { string } = {}
        for c, value in ipairs(row) do
            parts[c] = c < #row and value .. string.rep(" ", widths[c] - text.width(value)) or value
        end
        lines[r] = table.concat(parts, text.GAP):gsub(" +$", "")
    end
    return lines
end

return M
