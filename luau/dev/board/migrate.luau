--!strict
local command = require("@dev/command")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local json = require("@dev/json")
local shape = require("@dev/shape")
local store = require("@dev/board/store")

---The `migrate waiting` command, which moves the Ready cards that wait on a blocker to Waiting.
local M = {}

type Result = guards.Result

---One Ready card that moves, with where it sat.
type Candidate = {
    ---the card
    card: core.Card,
    ---the open blockers that keep the card from Ready, as `id` or `board:id` prefixes
    blockers: { string },
    ---the zero-based place the card held among the Ready cards of its lane
    position: number,
}

---The two columns a migration moves cards between.
type Columns = {
    ---the column the cards leave
    ready: string,
    ---the column that holds the waiting stage
    waiting: string,
}

local FILE_UNSAFE = "[^%w._-]"
local STAMP_UNSAFE = "[^%w]"
local NO_WAITING = "This board has no column with the waiting stage, so nothing moved."
    .. " Run `dev board init` to add it."

---Count a number of cards in words.
---@param count how many cards
---@return the count with `card` or `cards`
local function cards_of(count: number): string
    return `{count} {if count == 1 then "card" else "cards"}`
end

---Name a blocker the way a table shows it.
---@param link the `blocked_by` link
---@return the id prefix, led by the board name for a card on another board
local function blocker_name(link: core.Link): string
    local prefix = link.id:sub(1, core.MIN_PREFIX)
    return if link.board then `{link.board}:{prefix}` else prefix
end

---Tell whether the card a link names is Done.
---
---A card that cannot be read counts as open, as `blocked` counts it.
---@param backend the board
---@param link the `blocked_by` link
---@param by_id the cards of the board by id
---@return whether the blocker is Done
local function blocker_done(
    backend: core.Backend,
    link: core.Link,
    by_id: { [string]: core.Card }
): boolean
    local target: core.Card?
    if link.board then
        local home = backend:other_board(link.board)
        target = if home then home:card(link.id) else nil
    else
        target = by_id[link.id]
    end
    return target ~= nil and target.done == true
end

---List the open blockers of a card that Pomb's stacking rule does not keep in Ready.
---
---A blocker stays when the card's value in the stacking field, trimmed, is a prefix of its id.
---@param backend the board
---@param card the Ready card
---@param by_id the cards of the board by id
---@return the blockers that move the card, empty when it stays
---@return why the links could not be read
local function moving_blockers(
    backend: core.Backend,
    card: core.Card,
    by_id: { [string]: core.Card }
): ({ string }?, string?)
    local links, message = backend:links(card.id)
    if not links then
        return nil, message
    end
    local held = (card.stacking or ""):match("^%s*(.-)%s*$") :: string
    local blockers: { string } = {}
    for _, link in ipairs(links) do
        if link.kind ~= core.LinkKind.BLOCKED_BY or blocker_done(backend, link, by_id) then
            continue
        end
        local stacked = not link.board and held ~= "" and link.id:sub(1, #held) == held
        if not stacked then
            blockers[#blockers + 1] = blocker_name(link)
        end
    end
    return blockers, nil
end

---Find the Ready cards that move, in board order.
---@param backend the board
---@param columns the columns of the migration
---@return the candidates
---@return the failure when the board could not be read
local function candidates_of(backend: core.Backend, columns: Columns): ({ Candidate }?, Result?)
    -- Read the cards and index them for the blocker lookups
    local cards, message = backend:cards()
    if not cards then
        return nil, guards.failure(message)
    end
    local by_id: { [string]: core.Card } = {}
    for _, card in ipairs(cards) do
        by_id[card.id] = card
    end

    -- Walk the Ready cards, counting each lane's places and reading the blockers of each
    local found: { Candidate } = {}
    local seen: { [string]: number } = {}
    for _, card in ipairs(cards) do
        if card.column ~= columns.ready then
            continue
        end
        local lane = card.lane or ""
        local position = seen[lane] or 0
        seen[lane] = position + 1
        local blockers
        blockers, message = moving_blockers(backend, card, by_id)
        if not blockers then
            return nil, guards.failure(message)
        end
        if #blockers > 0 then
            found[#found + 1] = { card = card, blockers = blockers, position = position }
        end
    end
    return found, nil
end

---Print the cards that move, one line each.
---@param found the candidates
---@return the table lines
local function table_of(found: { Candidate }): string
    local rows: { { string } } = {}
    for _, item in ipairs(found) do
        rows[#rows + 1] = {
            item.card.id:sub(1, core.MIN_PREFIX),
            item.card.name,
            `blocked by {table.concat(item.blockers, ", ")}`,
        }
    end
    return table.concat(core.table_lines(rows), "\n")
end

---Name the file a run writes its receipt to.
---@param backend the board
---@param at seconds since the epoch
---@return the path under the board state directory
local function receipt_path(backend: core.Backend, at: number): string
    local board = backend:describe():gsub(FILE_UNSAFE, "_")
    local stamp = store.stamp(at):gsub(STAMP_UNSAFE, "")
    return `{store.dir()}/{board}-migrate-waiting-{stamp}.json`
end

---Write the receipt that names each card and its prior place.
---@param backend the board
---@param columns the columns of the migration
---@param found the candidates
---@param path the receipt's file
---@param at seconds since the epoch
---@return the failure when the file could not be written
local function write_receipt(
    backend: core.Backend,
    columns: Columns,
    found: { Candidate },
    path: string,
    at: number
): Result?
    local entries: { { [string]: unknown } } = {}
    for _, item in ipairs(found) do
        entries[#entries + 1] = {
            id = item.card.id,
            name = item.card.name,
            lane = item.card.lane,
            position = item.position,
        }
    end
    local body = assert(json.encode({
        board = backend:describe(),
        at = store.stamp(at),
        ready = columns.ready,
        waiting = columns.waiting,
        cards = entries,
    }))
    local ok, message, reason, detail = store.write(path, body .. "\n", { private = true })
    if not ok then
        return guards.failure(core.file_refusal(reason, message, detail))
    end
    return nil
end

---List the Ready cards that wait on an open blocker, or move them to Waiting.
---@param backend the board
---@param columns the columns of the migration
---@param dry_run whether to list the cards and write nothing
---@param now seconds since the epoch, the clock when nil
---@return the list, or the receipt's path after the move
local function migrate(
    backend: core.Backend,
    columns: Columns,
    dry_run: boolean,
    now: number?
): Result
    -- Find the cards that move, and stop when none does
    local waiting = columns.waiting
    local found, failed = candidates_of(backend, columns)
    if not found then
        return assert(failed)
    end
    if #found == 0 then
        return { output = "No Ready card waits on an open blocker." }
    end

    -- List them and stop when the run is a dry run
    if dry_run then
        return {
            output = `{cards_of(#found)} would move from {columns.ready} to {waiting}:\n`
                .. table_of(found),
        }
    end

    -- Write the receipt before the first move, so a run that dies half way still has one
    local at = now or store.now()
    local path = receipt_path(backend, at)
    local refused = write_receipt(backend, columns, found, path, at)
    if refused then
        return refused
    end

    -- Move the last card first, so each lands on top and the order of the column holds
    local moved = 0
    for index = #found, 1, -1 do
        local card = found[index].card
        local done, message, reason = backend:move(card.id, waiting)
        if not done then
            local why = core.move_refusal(reason, message or "no reason given", waiting, "")
            return guards.failure(
                `Moved {moved} of {#found} cards to {waiting}, then Pomb refused `
                    .. `{card.id:sub(1, core.MIN_PREFIX)}: {why} `
                    .. `Run it again to move the rest, or roll back with receipt {path}.`
            )
        end
        moved += 1
    end
    local head = `Moved {cards_of(moved)} from {columns.ready} to {waiting}:`
    return { output = `{head}\n{table_of(found)}\nreceipt {path}` }
end

---Read a receipt, checking that it came from this board.
---@param backend the board
---@param path the receipt's file
---@return the receipt's cards in the order they sat
---@return the failure when the receipt cannot be used
local function receipt_cards(
    backend: core.Backend,
    path: string
): ({ { [string]: unknown } }?, Result?)
    local doc, message, reason, detail = store.read(path)
    if doc == nil then
        if reason then
            return nil, guards.failure(core.file_refusal(reason, message, detail))
        end
        return nil, guards.failure(`There is no receipt at {path}.`)
    end
    local receipt = doc :: { [string]: unknown }
    local cards = receipt.cards
    if type(receipt.board) ~= "string" or type(cards) ~= "table" then
        return nil, guards.failure(`The file {path} is not a migrate-waiting receipt.`)
    end
    if receipt.board ~= backend:describe() then
        return nil,
            guards.failure(
                `The receipt is from {receipt.board}, not {backend:describe()}, so nothing moved.`
            )
    end
    return cards :: { { [string]: unknown } }, nil
end

---Move the cards of a receipt back to Ready, each to the place it held.
---@param backend the board
---@param columns the columns of the migration
---@param path the receipt's file
---@return the cards moved back and the cards left where they are
local function roll_back(backend: core.Backend, columns: Columns, path: string): Result
    -- Read the receipt and the cards as they sit now
    local entries, failed = receipt_cards(backend, path)
    if not entries then
        return assert(failed)
    end
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return guards.failure(message)
    end
    local column_of: { [string]: string } = {}
    for _, card in ipairs(cards) do
        column_of[card.id] = card.column
    end

    -- Move the first card back first, so each place is free when its card arrives
    local lines: { string } = {}
    local moved = 0
    for _, entry in ipairs(entries) do
        local id = shape.text(entry.id)
        local position = shape.number(entry.position)
        if not id or not position then
            return guards.failure(`The file {path} is not a migrate-waiting receipt.`)
        end
        local label = id:sub(1, core.MIN_PREFIX)
        if column_of[id] ~= columns.waiting then
            lines[#lines + 1] = `left {label}, which is no longer in {columns.waiting}`
            continue
        end
        local lane = shape.text(entry.lane)
        local done, reason
        done, message, reason =
            backend:move(id, columns.ready, { position = position, lane = lane })
        if not done then
            local why =
                core.move_refusal(reason, message or "no reason given", columns.ready, lane or "")
            return guards.failure(
                `Moved {cards_of(moved)} back to {columns.ready}, then Pomb refused {label}: {why}`
            )
        end
        moved += 1
    end
    table.insert(lines, 1, `Moved {cards_of(moved)} back to {columns.ready}.`)
    return { output = table.concat(lines, "\n") }
end

---Run `migrate waiting`, which lists, moves or rolls back.
---@param backend the board
---@param opts the flags, `dry_run` and `rollback`
---@param _args the named arguments, which the command has none of
---@param now seconds since the epoch the receipt is named for, the clock when nil
---@return the result
function M.run(backend: core.Backend, opts: command.Opts, _args: command.Args, now: number?): Result
    local rollback = shape.text(opts.rollback)
    local dry_run = opts.dry_run == true
    if rollback and dry_run then
        return guards.usage("Give --dry-run or --rollback, not both.")
    end
    local stages = backend.stages
    if not stages then
        return guards.failure(NO_WAITING)
    end
    if dry_run then
        local listed: Columns = { ready = stages.ready, waiting = stages.waiting or "Waiting" }
        return migrate(backend, listed, true, now)
    end
    if not stages.waiting then
        return guards.failure(NO_WAITING)
    end
    local columns: Columns = { ready = stages.ready, waiting = stages.waiting }
    if rollback then
        return roll_back(backend, columns, rollback)
    end
    return migrate(backend, columns, dry_run, now)
end

return M
