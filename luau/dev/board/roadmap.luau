--!strict
local chain = require("@dev/board/chain")
local config = require("@dev/config")
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local guards = require("@dev/board/guards")

local failure = guards.failure

---The `dev board roadmap` report: the ranked epics of the roadmap board and their children.
local M = {}

---How many open children of an epic sit in each group of stages.
type Counts = {
    ---the progress, review and verify stages
    in_flight: number,
    ---the release stage
    landed: number,
    ---the ready stage
    ready: number,
    ---the waiting and blocked stages
    held: number,
    ---the backlog and icebox stages, and a child with no column
    not_planned: number,
    ---children whose board could not be read
    unread: number,
}

---The boards a report opened, by the name a child gives, the roadmap board under the empty name.
type Kept = {
    [string]: {
        ---the stages of the board, nil when it cannot be opened or read
        stages: core.Stages?,
    },
}

---Name the stages of a board, read when the board holds none yet.
---@param home the board
---@return the stages, nil when the board cannot be read
---@return why the board cannot be read
local function stages_of(home: core.Backend): (core.Stages?, string?)
    if home.stages then
        return home.stages, nil
    end
    local finished, why = home:done_columns()
    if not finished then
        return nil, why
    end
    local find = home.waiting_column
    local waiting = if find then find(home) else nil
    return core.stages(home.column_map, finished, waiting, core.gate_of(home)), nil
end

---Name the stages of a board a card sits on, opening the board once for the whole report.
---@param home the roadmap board, which holds each card that names no board
---@param kept the board each name opened to so far
---@param name the board's name, nil for the roadmap board
---@return the stages, nil when the board cannot be opened or read
local function stages_on(home: core.Backend, kept: Kept, name: string?): core.Stages?
    local key = name or ""
    local board = kept[key]
    if board == nil then
        local opened = if name then (home:other_board(name)) else home
        board = { stages = if opened then stages_of(opened) else nil }
        kept[key] = board
    end
    return board.stages
end

---Add a child to the count its column falls in.
---@param counts the counts to add to
---@param stages the stages of the child's board
---@param column the child's column, nil when the board names none
---@return whether the child counted as held
local function tally(counts: Counts, stages: core.Stages, column: string?): boolean
    if column == nil then
        counts.not_planned += 1
    elseif column == stages.progress or column == stages.review or column == stages.verify then
        counts.in_flight += 1
    elseif column == stages.release then
        counts.landed += 1
    elseif column == stages.ready then
        counts.ready += 1
    elseif column == stages.blocked or column == stages.waiting then
        counts.held += 1
        return true
    else
        counts.not_planned += 1
    end
    return false
end

---Count the open children of an epic by the stage of the board each child sits on.
---@param home the roadmap board, which holds the epic and each child that names no board
---@param children the children the board lists
---@param kept the board each name opened to so far
---@return the counts
---@return the children counted as held
local function count_children(
    home: core.Backend,
    children: { core.Child },
    kept: Kept
): (Counts, { core.Child })
    local counts: Counts =
        { in_flight = 0, landed = 0, ready = 0, held = 0, not_planned = 0, unread = 0 }
    local held: { core.Child } = {}
    for _, child in ipairs(children) do
        if child.done then
            continue
        end
        local stages = stages_on(home, kept, child.board)
        if not stages then
            counts.unread += 1
        elseif tally(counts, stages, child.column) then
            held[#held + 1] = child
        end
    end
    return counts, held
end

---A card that holds up some children of an epic.
type Holder = {
    ---the card and its board
    head: chain.Head,
    ---how many children it holds up
    count: number,
    ---the place it was first met, which orders holders that hold up as many
    order: number,
}

---Write the third line of an epic's block.
---@param reader the reads to use, kept for the whole report
---@param home the roadmap board
---@param kept the board each name opened to so far
---@param held the children of the epic counted as held
---@param roadmap_name the name of the roadmap board
---@return the line, nil when no child has a head
local function held_by_line(
    reader: chain.Reader,
    home: core.Backend,
    kept: Kept,
    held: { core.Child },
    roadmap_name: string
): string?
    -- Count the children each head holds up
    local function landed(board: string?, card: core.Card): boolean
        local stages = stages_on(home, kept, board)
        return stages ~= nil and card.column == stages.release
    end
    local by_key: { [string]: Holder } = {}
    local holders: { Holder } = {}
    for _, child in ipairs(held) do
        local head = chain.head(reader, child.board, child.id, landed)
        if not head then
            continue
        end
        local key = `{head.board or ""}:{head.card.id}`
        local holder = by_key[key]
        if not holder then
            holder = { head = head, count = 0, order = #holders + 1 }
            by_key[key] = holder
            holders[#holders + 1] = holder
        end
        holder.count += 1
    end
    if #holders == 0 then
        return nil
    end

    -- Name the heads that hold up the most children first, at most 3
    table.sort(holders, function(a: Holder, b: Holder): boolean
        if a.count ~= b.count then
            return a.count > b.count
        end
        return a.order < b.order
    end)
    local MAX_HEADS = 3
    local parts: { string } = {}
    for i = 1, math.min(MAX_HEADS, #holders) do
        local holder = holders[i]
        local card = holder.head.card
        parts[i] = `{holder.head.board or roadmap_name} {card.id:sub(1, core.MIN_PREFIX)} `
            .. `{card.column} holds {holder.count}`
    end
    return `   held by {table.concat(parts, ", ")}`
end

---Write the second line of an epic's block.
---@param counts the counts of its open children
---@return the line, with the unread count only when a child's board could not be read
local function counts_line(counts: Counts): string
    local line = `in flight {counts.in_flight}, landed {counts.landed}, ready {counts.ready}, `
        .. `held {counts.held}, not planned {counts.not_planned}`
    if counts.unread > 0 then
        line ..= `, unread {counts.unread}`
    end
    return line
end

---Count the open epics in the Icebox stage of a board.
---@param board the roadmap board
---@return the count
---@return why the cards cannot be read
local function icebox_count(board: core.Backend): (number?, string?)
    local stages, why = stages_of(board)
    if not stages then
        return nil, why
    end
    local listed, message = board:cards({ summary = true, open = true })
    if not listed then
        return nil, message
    end
    local count = 0
    for _, card in ipairs(listed) do
        if card.kind == core.Kind.EPIC and not card.done and card.column == stages.icebox then
            count += 1
        end
    end
    return count, nil
end

---Print each ranked epic of the roadmap board with the stages of its open children.
---
---A child on a board that cannot be opened counts as unread, so one missing board never hides the
---other epics. A failed read of the roadmap board, of an epic's children or of the Icebox fails.
---@param backend the board the command runs on
---@return result the report, or the failure
function M.run(backend: core.Backend): guards.Result
    local roadmap, why = epics.roadmap(backend)
    if not roadmap then
        return failure(
            why or `No roadmap board is set. Name one in the \`{epics.ROADMAP_KEY}\` setting.`
        )
    end
    local lines: { string } = {}
    local kept: Kept = {}
    local reader = chain.reader(roadmap.board)
    local root = backend.root
    local named: unknown = if root then config.get(root, epics.ROADMAP_KEY) else nil
    local roadmap_name = if type(named) == "string" then named else ""
    for rank, epic in ipairs(roadmap.epics) do
        local family, message = roadmap.board:family(epic.id)
        if not family then
            return failure(message)
        end
        local children = family.children
        local done = if children then children.done else 0
        local total = if children then children.total else 0
        local counts, held =
            count_children(roadmap.board, if children then children.items or {} else {}, kept)
        lines[#lines + 1] =
            `{rank}. {epic.id:sub(1, core.MIN_PREFIX)} {epic.name}: {done} of {total} done`
        lines[#lines + 1] = `   {counts_line(counts)}`
        local held_by = held_by_line(reader, roadmap.board, kept, held, roadmap_name)
        if held_by then
            lines[#lines + 1] = held_by
        end
    end
    local iceboxed, message = icebox_count(roadmap.board)
    if not iceboxed then
        return failure(message)
    end
    lines[#lines + 1] = `Icebox epics: {iceboxed}`
    return { output = table.concat(lines, "\n") }
end

return M
