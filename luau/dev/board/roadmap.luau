--!strict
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

---Add a child to the count its column falls in.
---@param counts the counts to add to
---@param stages the stages of the child's board
---@param column the child's column, nil when the board names none
local function tally(counts: Counts, stages: core.Stages, column: string?)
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
    else
        counts.not_planned += 1
    end
end

---Count the open children of an epic by the stage of the board each child sits on.
---@param home the roadmap board, which holds the epic and each child that names no board
---@param children the children the board lists
---@param kept the board each name opened to so far
---@return the counts
local function count_children(home: core.Backend, children: { core.Child }, kept: Kept): Counts
    local counts: Counts =
        { in_flight = 0, landed = 0, ready = 0, held = 0, not_planned = 0, unread = 0 }
    for _, child in ipairs(children) do
        if child.done then
            continue
        end
        local key = child.board or ""
        local board = kept[key]
        if board == nil then
            local opened = if child.board then (home:other_board(child.board)) else home
            board = { stages = if opened then stages_of(opened) else nil }
            kept[key] = board
        end
        if board.stages then
            tally(counts, board.stages, child.column)
        else
            counts.unread += 1
        end
    end
    return counts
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
    for rank, epic in ipairs(roadmap.epics) do
        local family, message = roadmap.board:family(epic.id)
        if not family then
            return failure(message)
        end
        local children = family.children
        local done = if children then children.done else 0
        local total = if children then children.total else 0
        local counts =
            count_children(roadmap.board, if children then children.items or {} else {}, kept)
        lines[#lines + 1] =
            `{rank}. {epic.id:sub(1, core.MIN_PREFIX)} {epic.name}: {done} of {total} done`
        lines[#lines + 1] = `   {counts_line(counts)}`
    end
    local iceboxed, message = icebox_count(roadmap.board)
    if not iceboxed then
        return failure(message)
    end
    lines[#lines + 1] = `Icebox epics: {iceboxed}`
    return { output = table.concat(lines, "\n") }
end

return M
