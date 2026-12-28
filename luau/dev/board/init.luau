--!strict
local open = require("@dev/board/open")
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local board = require("@dev/cmd/board")
local core = require("@dev/board/core")
local command = require("@dev/command")
local os = require("@dev/os")
local land = require("@dev/board/land")
local pomb = require("@dev/board/pomb")
local queue = require("@dev/board/queue")
local review = require("@dev/board/review")
local text = require("@dev/text")
local wiring = require("@dev/board/wiring")

---The board a project configures and the card handles on it, over the shared definitions of the
---core module.
local M = setmetatable({}, { __index = core })

export type ClaimOpts = core.ClaimOpts
export type Card = core.Card
export type Outcome = core.Outcome
export type Event = core.Event
export type Events = core.Events
export type ColumnRow = core.ColumnRow
export type OutcomeFields = core.OutcomeFields
export type FieldValue = core.FieldValue
export type CardOpts = core.CardOpts
export type CardsOpts = core.CardsOpts
export type Backend = core.Backend
export type Link = core.Link
export type Attachment = core.Attachment
export type OpenQuestion = core.OpenQuestion
export type Family = core.Family
export type Children = core.Children
export type Child = core.Child
export type HumanCard = core.HumanCard
export type NoteOpts = core.NoteOpts
export type MoveOpts = core.MoveOpts
export type Dwell = core.Dwell
export type HistoryEvent = core.HistoryEvent
export type Comment = core.Comment
export type Question = core.Question
export type Seat = core.Seat
export type Ask = core.Ask
export type NextOpts = core.NextOpts
export type AddOpts = core.AddOpts
export type Highlight = core.Highlight
export type Layout = core.Layout
export type LayoutColumn = core.LayoutColumn
export type LayoutColor = core.LayoutColor
export type LayoutState = core.LayoutState
export type MoveReason = core.MoveReason
export type CrossMoveReason = core.CrossMoveReason
export type SeatReason = core.SeatReason
export type ReleaseReason = core.ReleaseReason
export type FileReason = core.FileReason
export type TransportReason = core.TransportReason
export type WhoamiReason = core.WhoamiReason
export type Stages = core.Stages
export type Unplanned = core.Unplanned

type BoardFields = {
    ---the backend behind it
    backend: core.Backend,
    ---the board's name, which names its offline queue
    name: string,
    ---the kind of backend, `pomb` or `local`
    kind: string,
}

---A project's board, which a command finds from a workspace.
local Board = {}
Board.__index = Board

export type Board = typeof(setmetatable({} :: BoardFields, Board))

type CardHandleFields = {
    ---the board it is on
    board: Board,
    ---the card
    card: core.Card,
}

---One card on a board.
local CardHandle = {}
CardHandle.__index = CardHandle

export type CardHandle = typeof(setmetatable({} :: CardHandleFields, CardHandle))

---Find the board a workspace's project configures.
---@param workspace the checkout a command works in
---@return the board, nil when the project has none
---@return message why the project has none
function M.find(workspace: { root: string }): (Board?, string?)
    local backend, message = open.backend_at(workspace.root)
    if not backend then
        return nil, message
    end
    core.retarget(backend, backend.column_map, backend.root, backend:done_columns() or {})
    local settings = open.settings({ root = workspace.root })
    return setmetatable({ backend = backend, name = settings.name, kind = settings.backend }, Board),
        nil
end

---Count the changes waiting in the board's offline queue, without sending or draining any.
---@return how many wait, 0 on a local board, nil when the queue could not be used
---@return why the queue could not be used
function Board.queued(self: Board): (number?, string?)
    if self.kind ~= core.Backend.POMB then
        return 0, nil
    end
    local waiting, message = queue.new(self.name):count()
    if not waiting then
        return nil, text.sentence(message or "")
    end
    return waiting, nil
end

---Read the credential the board is read with, never its token.
---@return the credential, nil when the board holds none or it could not be read
---@return why nothing was read
---@return the reason nothing was read, from a closed set
function Board.whoami(self: Board): (pomb.Who?, string?, core.WhoamiReason?)
    if self.kind ~= core.Backend.POMB then
        return nil, "This board holds no credential.", core.WhoamiReason.NO_CREDENTIAL
    end
    local reader: pomb.Backend = self.backend :: any
    return reader:whoami()
end

---Find the card an id or a unique prefix of one names.
---@param word the id or a prefix of at least 8 characters
---@return the card, nil when no card matched
---@return message why no card matched
function Board.find_card(self: Board, word: string): (CardHandle?, string?)
    local cards, message = self.backend:cards({ summary = true })
    if not cards then
        return nil, message
    end
    local listed, why = core.resolve(cards, word)
    if not listed then
        return nil, why
    end
    local card, card_message = self.backend:card(listed.id)
    if not card then
        return nil, card_message
    end
    return setmetatable({ board = self, card = card }, CardHandle), nil
end

---Name the column a landed card waits in for a deploy.
---@return the release column
function Board:release_column(): string
    return self.backend.stages.release
end

---Name the column a finished card moves to.
---@return the done column
function Board:done_column(): string
    return self.backend.stages:done_column()
end

---Name why the card cannot land, without landing it.
---
---The reasons are its column, its claimant, its open outcomes, its check, its reviews and the files
---its commit touches. The agent is the one `DEV_AGENT` names, and a moved trunk is no reason, since
---landing rebases. It leaves the gerrit change run to `board land`, which reads it before it
---rebases.
---@param ignore_change_run the reason to land past a failed gerrit change run
---@return every reason in one text, nil when the card may land
function CardHandle.land_problem(self: CardHandle, ignore_change_run: string?): string?
    local backend = self.board.backend
    local comments, message = backend:comments(self.card.id)
    if not comments then
        return text.sentence(message or "")
    end
    local problems = wiring.land_problems(backend, self.card, {
        name = os.getenv("DEV_AGENT") or "",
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
---@param comments the card's comments, oldest first
---@param at the checked commit and the card's checks rows
---@return the copied rows, nil when no record at the commit fits
local function copied_check(
    comments: { core.Comment },
    at: { commit: string, rows: { string } }
): { check.Row }?
    for i = #comments, 1, -1 do
        local record: check.Record? = check.parse(comments[i].body)
        if
            record
            and record.mode == check.Mode.RUN
            and record.commit == at.commit
            and #record.rows == #at.rows
        then
            local copied: { check.Row } = {}
            for n, row in ipairs(record.rows) do
                copied[n] = {
                    run = at.rows[n],
                    result = row.result,
                    run_id = row.run_id,
                    code = 0,
                    tail = "",
                    reason = row.reason,
                }
            end
            return copied
        end
    end
    return nil
end

---Write the review records of a checked commit anew for another commit of the same change.
---@param comments the card's comments, oldest first
---@param carried the checked commit
---@param state the commit the records are written for
---@return the record bodies, one per review that carries a verdict
local function copied_reviews(
    comments: { core.Comment },
    carried: string,
    state: check.State
): { string }
    local bodies: { string } = {}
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
---@return ok true when the commit is proven now, by its own records or by a carry
---@return message why no record was written
function CardHandle:carry_proof(): (true?, string?)
    local backend = self.board.backend
    local root = backend.root
    local state: check.State?, why: string? = land.state(root)
    if not state then
        return nil, command.vcs_sentence(why or "", root)
    end
    local comments, message = backend:comments(self.card.id)
    if not comments then
        return nil, text.sentence(message)
    end
    state = land.resolved(comments, state, root)
    local rows = self.card.checks or {}
    local waiver = land.review_waiver(root, rows)
    local carried, carry_why, check_only = land.carry({
        root = root,
        comments = comments,
        state = state,
        rows = rows,
        waiver = waiver,
    })
    if not carried then
        if carry_why then
            return nil, carry_why
        end
        local lacking = land.missing_reviews(comments, state, root, waiver)
        local unproven = land.checks_problem(comments, state, rows)
        if #lacking == 0 and not unproven then
            return true, nil
        end
        return nil, unproven or lacking[1]
    end
    local held = claims.read(self.card.id)
    local fence = held and held.fence
    local function write(body: string): string?
        local noted, why_not = backend:note(self.card.id, body, fence)
        if not noted then
            return text.sentence(why_not)
        end
        return nil
    end
    local copied = copied_check(comments, { commit = carried, rows = rows })
    if not copied then
        return nil, "The checked commit's record could not be read."
    end
    local failed = write(check.record(state, copied, false))
    if failed then
        return nil, failed
    end
    if check_only then
        local lacking = land.missing_reviews(comments, state, root, waiver)
        return #lacking == 0 or nil, lacking[1]
    end
    for _, body in ipairs(copied_reviews(comments, carried, state)) do
        failed = write(body)
        if failed then
            return nil, failed
        end
    end
    return true, nil
end

---Move the card to a column.
---
---A move into Release or Done is refused unless the card's check, reviews and outcomes prove it,
---read at the commit `state` names, or at the working-copy commit when it is nil. Pass `state`
---when the working copy no longer holds the change to prove, such as after a merge.
---@param column the column's name
---@param state the commit to prove, read before the merge
---@return ok true when the card moved
---@return message why it did not
function CardHandle:move_to(column: string, state: check.State?): (true?, string?)
    local result: board.Result? =
        board.move_proved(self.board.backend, { self.card.id, column }, state)
    if result == nil or result.code then
        return nil, result and result.message
    end
    return true, nil
end

---Move the card to the release column.
---@param state the commit to prove, as `move_to` takes it
---@return ok true when the card moved
---@return message why it did not
function CardHandle:move_to_release(state: check.State?): (true?, string?)
    return self:move_to(self.board:release_column(), state)
end

---Move the card to the done column.
---@param state the commit to prove, as `move_to` takes it
---@return ok true when the card moved
---@return message why it did not
function CardHandle:move_to_done(state: check.State?): (true?, string?)
    return self:move_to(self.board:done_column(), state)
end

return M
