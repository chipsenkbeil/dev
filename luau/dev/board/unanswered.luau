--!strict
local command = require("@dev/command")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local json = require("@dev/json")

---The unanswered command, which lists the cards holding an outside comment that no later comment
---answers.
local M = {}

local NONE = "No unanswered comments."

---The kinds of comment dev writes itself, the default kind of a plain note included.
local OWN_KINDS: { [string]: boolean } = {
    [core.NoteKind.DECISION] = true,
    [core.NoteKind.QUESTION] = true,
    [core.NoteKind.BLOCKED] = true,
    [core.NoteKind.STATUS] = true,
    [core.NoteKind.DONE] = true,
    [core.ACTOR.AGENT] = true,
}

export type Report = {
    ---the rows, nil on a failure
    output: string?,
    ---what went wrong
    message: string?,
    ---the exit code, nil on success
    code: number?,
    ---the lines for standard error
    warnings: { string }?,
}

type Row = {
    ---the board's name
    board: string,
    ---the card's full id
    card: string,
    ---the card's column
    column: string,
    ---the full ids of its unanswered outside comments, oldest first
    comments: { string },
}

---Tell whether a comment comes from outside the build loop: a human account wrote it, or its
---kind is one dev never writes, such as a reviewer's.
---@param comment the comment
---@return whether it is outside
local function outside(comment: core.Comment): boolean
    if comment.actor == core.ACTOR.HUMAN then
        return true
    end
    local kind = comment.kind
    return kind ~= nil and kind ~= "" and not OWN_KINDS[kind:lower()]
end

---Tell whether a later comment names the id of an earlier one, whole or by its short prefix.
---@param list the card's comments, oldest first
---@param at the place of the earlier comment
---@return whether a later comment names it
local function answered(list: { core.Comment }, at: number): boolean
    local short = list[at].id:sub(1, core.MIN_PREFIX):lower()
    for later = at + 1, #list do
        if list[later].body:lower():find(short, 1, true) then
            return true
        end
    end
    return false
end

---Name the outside comments of a card that no later comment answers.
---@param list the card's comments, oldest first
---@return ids the full ids, oldest first
function M.open_ids(list: { core.Comment }): { string }
    local open: { string } = {}
    for at, comment in ipairs(list) do
        if outside(comment) and not answered(list, at) then
            open[#open + 1] = comment.id
        end
    end
    return open
end

---Read the cards of one board that hold an unanswered outside comment.
---@param backend the board
---@param name the board's name
---@param warnings where a card whose comments cannot be read is reported
---@param only the one card to read, every card of the board when nil
---@return rows the cards, nil when the board's cards cannot be read
---@return why the reason the cards cannot be read
local function board_rows(
    backend: core.Backend,
    name: string,
    warnings: { string },
    only: core.Card?
): ({ Row }?, string?)
    local cards: { core.Card }?
    local message: string?
    if only then
        cards = { only }
    else
        cards, message = backend:cards({ summary = true })
    end
    if not cards then
        return nil, message
    end
    local rows: { Row } = {}
    for _, card in ipairs(cards) do
        local list = backend:comments(card.id)
        if not list then
            warnings[#warnings + 1] = `Could not read the comments of {name} {card.id} {card.name}.`
            continue
        end
        local open = M.open_ids(list)
        if #open > 0 then
            rows[#rows + 1] =
                { board = name, card = card.id, column = card.column, comments = open }
        end
    end
    return rows, nil
end

---Name the board a backend reads, from the last word of its description.
---@param backend the board
---@return the board's name
local function own_name(backend: core.Backend): string
    return backend:describe():match("(%S+)$") or ""
end

---Read the boards to walk, this one first.
---@param backend the board
---@param all whether to walk every board the token sees
---@param warnings where a board that cannot be opened is reported
---@return list the name and backend of each board, nil when the board names cannot be read
---@return why the reason the names cannot be read
local function boards_of(
    backend: core.Backend,
    all: boolean,
    warnings: { string }
): ({ { name: string, backend: core.Backend } }?, string?)
    local mine = own_name(backend)
    local found = { { name = mine, backend = backend } }
    if not all then
        return found, nil
    end
    local names, message = backend:boards()
    if not names then
        return nil, message
    end
    table.sort(names)
    for _, name in ipairs(names) do
        if name ~= mine then
            local opened, why = backend:other_board(name)
            if opened then
                found[#found + 1] = { name = name, backend = opened }
            else
                warnings[#warnings + 1] = `Could not open board {name}. {tostring(why)}`
            end
        end
    end
    return found, nil
end

---List the cards holding an outside comment that no later comment answers.
---@param backend the board
---@param opts the flags, `all_boards` and `json`
---@param only the one card to read, every card when nil
---@return the report
function M.unanswered(backend: core.Backend, opts: command.Opts, only: core.Card?): Report
    local warnings: { string } = {}
    local boards, message = boards_of(backend, opts.all_boards == true, warnings)
    if not boards then
        local failed = guards.failure(message or "")
        return { message = failed.message, code = failed.code }
    end
    local rows: { Row } = {}
    for _, home in ipairs(boards) do
        local found, why = board_rows(home.backend, home.name, warnings, only)
        if found then
            for _, row in ipairs(found) do
                rows[#rows + 1] = row
            end
        elseif home.backend == backend then
            local failed = guards.failure(why or "")
            return { message = failed.message, code = failed.code }
        else
            warnings[#warnings + 1] = `Could not read board {home.name}. {tostring(why)}`
        end
    end
    if opts.json == true then
        return { output = assert(json.encode(rows)), warnings = warnings }
    end
    if #rows == 0 then
        return { output = NONE, warnings = warnings }
    end
    local cells: { { string } } = {}
    for _, row in ipairs(rows) do
        local ids: { string } = {}
        for _, id in ipairs(row.comments) do
            ids[#ids + 1] = id:sub(1, core.MIN_PREFIX)
        end
        cells[#cells + 1] =
            { row.board, row.card:sub(1, core.MIN_PREFIX), row.column, table.concat(ids, ",") }
    end
    return { output = table.concat(core.table_lines(cells), "\n"), warnings = warnings }
end

return M
