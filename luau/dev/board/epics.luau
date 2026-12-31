--!strict
local config = require("@dev/config")
local chain = require("@dev/board/chain")
local core = require("@dev/board/core")

---Which epics of a board are started, and the tier each Ready card gets from them.
local M = {}

---The cap on started epics when `[board.epics] max_started` is unset.
M.DEFAULT_MAX_STARTED = 2

---The setting that caps the started epics of a board.
M.MAX_STARTED_KEY = "board.epics.max_started"

---An open epic of the board.
export type Epic = {
    ---the epic's full id
    id: string,
    ---the epic's title
    name: string,
    ---how many children are done
    done: number,
    ---how many children there are
    total: number,
    ---its place among the open epics in column order, after the ranks of the roadmap board
    rank: number,
    ---the children the board lists, empty when it lists none
    children: { core.Child },
    ---whether a child sits in the progress, review, verify, release or Done stage of its own board
    started: boolean,
}

---Every open epic of a board, read once.
export type Survey = {
    ---the open epics in column order
    epics: { Epic },
    ---the same epics by the epic's full id
    by_id: { [string]: Epic },
    ---how many of them are started
    started: number,
    ---whether the open columns could not be read, so no epic is known
    degraded: boolean,
}

---The setting that names the board whose Backlog column ranks the owner's epics.
M.ROADMAP_KEY = "board.roadmap.board"

---The epics of the roadmap board, read once.
export type Roadmap = {
    ---the opened roadmap board
    board: core.Backend,
    ---the epic cards of its Backlog stage, top first
    epics: { core.Card },
    ---the rank of each of them by the epic's full id, 1 for the top one
    ranks: { [string]: number },
    ---whether the open cards of the roadmap board could not be read, so no epic is ranked
    degraded: boolean,
}

---What one `next` reads of the board: its open epics, and the cards that hold up their children.
type Read = {
    ---the open epics
    survey: Survey,
    ---the roadmap board, nil when the setting is unset
    roadmap: Roadmap?,
    ---the best epic rank among the children each card holds up, by card id
    blockers: { [string]: number },
}

---The columns where a child counts as started, by board name, kept while one read lasts.
type Columns = { [string]: { [string]: boolean } }

---Read the cap on started epics from the settings.
---
---The project file wins over the user file, and an unset key gives `DEFAULT_MAX_STARTED`.
---@param root the project root, nil on a board with none
---@return the cap, nil when the setting is not a whole number from 1 up
---@return the sentence that names the setting, nil when the cap was read
function M.max_started(root: string?): (number?, string?)
    if not root then
        return M.DEFAULT_MAX_STARTED, nil
    end
    local value: unknown = config.get(root, M.MAX_STARTED_KEY)
    if value == nil then
        return M.DEFAULT_MAX_STARTED, nil
    end
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1 or value == math.huge then
        return nil, `The \`{M.MAX_STARTED_KEY}\` setting must be a whole number from 1 up.`
    end
    return value, nil
end

---Name the stages of a board that another board opened.
---@param home the opened board
---@return the stages of its columns
local function stages_of(home: core.Backend): core.Stages
    return home.stages
        or core.stages(home.column_map, home:done_columns() or {}, nil, core.gate_of(home))
end

---Report whether a child counts as started on its own board.
---@param backend the board the epic sits on
---@param child the child
---@param kept the column sets built so far
---@return whether the child is Done or sits in the progress, review, verify or release stage
---@return why the child's board cannot be opened
local function child_started(
    backend: core.Backend,
    child: core.Child,
    kept: Columns
): (boolean?, string?)
    if child.done then
        return true, nil
    end
    if child.column == nil then
        return false, nil
    end
    local key = child.board or ""
    local columns = kept[key]
    if not columns then
        local stages
        if child.board then
            local home, why = backend:other_board(child.board)
            if not home then
                return nil, why
            end
            stages = stages_of(home)
        else
            stages = assert(backend.stages)
        end
        columns = {
            [stages.progress] = true,
            [stages.review] = true,
            [stages.verify] = true,
            [stages.release] = true,
        }
        for _, name in ipairs(stages.finished) do
            columns[name] = true
        end
        kept[key] = columns
    end
    return columns[child.column] == true, nil
end

---Report whether any of the children of an epic counts as started.
---@param backend the board the epic sits on
---@param children the children the board lists
---@param kept the column sets built so far
---@return whether a child is started
---@return why a child's board cannot be opened
local function any_started(
    backend: core.Backend,
    children: { core.Child },
    kept: Columns
): (boolean?, string?)
    for _, child in ipairs(children) do
        local started, why = child_started(backend, child, kept)
        if started == nil then
            return nil, why
        end
        if started then
            return true, nil
        end
    end
    return false, nil
end

---List the children a family names.
---@param family the family of an epic
---@return the children the board lists, empty when it lists none
local function children_of(family: core.Family): { core.Child }
    return if family.children then family.children.items or {} else {}
end

---Read the roadmap board, whose Backlog column ranks the owner's epics.
---
---The setting names the board, and the project file wins over the user file. The epic cards in the
---Backlog stage of that board rank in column order. When the open cards cannot be read and `warn`
---is given, it gets the reason and the roadmap holds no epic and is degraded.
---@param backend the board `next` runs on
---@param warn what to tell when the open cards cannot be read
---@return the roadmap, nil when the setting is unset or a read failed
---@return the sentence that names the setting, or why the read failed, nil when none is set
function M.roadmap(backend: core.Backend, warn: ((reason: string) -> ())?): (Roadmap?, string?)
    local root = backend.root
    if not root then
        return nil, nil
    end
    local value: unknown = config.get(root, M.ROADMAP_KEY)
    if value == nil then
        return nil, nil
    end
    if type(value) ~= "string" or value == "" then
        return nil, `The \`{M.ROADMAP_KEY}\` setting must name a board.`
    end
    local board, why = backend:other_board(value)
    if not board then
        return nil, `The \`{M.ROADMAP_KEY}\` setting names {value}, which cannot be opened: {why}`
    end
    local found, message = board:find()
    if found == false then
        return nil, `The \`{M.ROADMAP_KEY}\` setting names {value}, which the token cannot open.`
    end
    local listed
    if found then
        listed, message = board:cards({ summary = true, open = true })
    end
    local roadmap: Roadmap = { board = board, epics = {}, ranks = {}, degraded = listed == nil }
    if not listed then
        if not warn then
            return nil, message
        end
        warn(message or "the roadmap board answered no cards")
        return roadmap, nil
    end
    local backlog = stages_of(board).backlog
    for _, card in ipairs(listed) do
        if card.kind == core.Kind.EPIC and not card.done and card.column == backlog then
            roadmap.epics[#roadmap.epics + 1] = card
            roadmap.ranks[card.id] = #roadmap.epics
        end
    end
    return roadmap, nil
end

---Read every open epic of a board and say which are started.
---
---An epic is started when a child sits in the progress, review, verify, release or Done stage of
---that child's own board. A child in Backlog, Ready, Waiting or Blocked never starts it, and
---nothing is flagged: the columns of the children are the whole answer.
---When the open columns cannot be read and `warn` is given, it gets the reason and the survey
---holds no epic, so no epic is started.
---@param backend the board
---@param warn what to tell when the open columns cannot be read
---@param after how many ranks the roadmap holds, which the ranks of this board come after
---@return the survey, nil when a read failed
---@return why a read failed
function M.survey(
    backend: core.Backend,
    warn: ((reason: string) -> ())?,
    after: number?
): (Survey?, string?)
    local read, message = backend:cards({ summary = true, open = true })
    if not read and not warn then
        return nil, message
    end
    local listed: { core.Card } = {}
    if read then
        listed = read
    elseif warn then
        warn(message or "the board answered no cards")
    end
    local survey: Survey = { epics = {}, by_id = {}, started = 0, degraded = read == nil }
    local kept: Columns = {}
    for _, card in ipairs(listed) do
        if card.kind ~= core.Kind.EPIC or card.done then
            continue
        end
        local family, why = backend:family(card.id)
        if not family then
            return nil, why
        end
        local children = children_of(family)
        local started
        started, why = any_started(backend, children, kept)
        if started == nil then
            return nil, why
        end
        local counted = family.children
        local epic: Epic = {
            id = card.id,
            name = card.name,
            done = if counted then counted.done else 0,
            total = if counted then counted.total else 0,
            rank = (after or 0) + #survey.epics + 1,
            children = children,
            started = started,
        }
        if started then
            survey.started += 1
        end
        survey.epics[#survey.epics + 1] = epic
        survey.by_id[card.id] = epic
    end
    return survey, nil
end

---Name the stage a column holds on its board.
---@param stages the stages of the board the column is on
---@param column the column's name
---@return the stage word, nil when the column is none of the open stages
local function stage_word(stages: core.Stages, column: string): string?
    if column == stages.ready then
        return "Ready"
    elseif column == stages.progress then
        return "Progress"
    elseif column == stages.review then
        return "Review"
    elseif column == stages.verify then
        return "Verify"
    elseif column == stages.release then
        return "Release"
    elseif column == stages.blocked then
        return "Blocked"
    elseif column == stages.waiting then
        return "Waiting"
    elseif column == stages.backlog then
        return "Backlog"
    elseif column == stages.icebox then
        return "Icebox"
    end
    return nil
end

---Count the open children of an epic by the stage each sits in on its own board.
---@param backend the board the epic sits on
---@param children the children the board lists
---@return the count by stage word, nil when a child's board cannot be opened
---@return why a child's board cannot be opened
local function open_by_stage(
    backend: core.Backend,
    children: { core.Child }
): ({ [string]: number }?, string?)
    local counts: { [string]: number } = {}
    local kept: { [string]: core.Stages } = {}
    for _, child in ipairs(children) do
        if child.done or child.column == nil then
            continue
        end
        local key = child.board or ""
        local stages = kept[key]
        if not stages then
            if child.board then
                local home, why = backend:other_board(child.board)
                if not home then
                    return nil, why
                end
                stages = stages_of(home)
            else
                stages = assert(backend.stages)
            end
            kept[key] = stages
        end
        local word = stage_word(stages, child.column)
        if word then
            counts[word] = (counts[word] or 0) + 1
        end
    end
    return counts, nil
end

---Name the epic a card belongs to with how far it has come.
---
---The line reads `epic ID NAME: N of M done, K Ready`, where K counts the epic's children in the
---Ready stage of their own board.
---@param backend the board
---@param card the card
---@return the line, nil when the card has no epic or a read failed
---@return why a read failed
function M.lines(backend: core.Backend, card: core.Card): (string?, string?)
    local own, why = backend:family(card.id)
    if not own then
        return nil, why
    end
    local parent = own.parent
    if not parent then
        return nil, nil
    end
    local family
    family, why = backend:family(parent.id)
    if not family then
        return nil, why
    end
    local counts
    counts, why = open_by_stage(backend, children_of(family))
    if not counts then
        return nil, why
    end
    local counted = family.children
    return string.format(
        "epic %s %s: %d of %d done, %d Ready",
        parent.id:sub(1, core.MIN_PREFIX),
        parent.name,
        if counted then counted.done else 0,
        if counted then counted.total else 0,
        counts.Ready or 0
    ),
        nil
end

---List each started epic of a board with how far it has come and what is open in it.
---
---A line reads `ID NAME: N of M done` and then the open children by stage, such as `1 Progress,
---2 Ready`, in epics order. The block opens with `epics in flight:`.
---@param backend the board
---@return the block, nil when no epic is started or a read failed
---@return why a read failed
function M.inflight(backend: core.Backend): (string?, string?)
    local survey, why = M.survey(backend, nil, 0)
    if not survey then
        return nil, why
    end
    if survey.degraded or survey.started == 0 then
        return nil, nil
    end
    local stage_words = {
        "Progress",
        "Review",
        "Verify",
        "Release",
        "Ready",
        "Blocked",
        "Waiting",
        "Backlog",
        "Icebox",
    }
    local rows: { string } = { "epics in flight:" }
    for _, epic in ipairs(survey.epics) do
        if not epic.started then
            continue
        end
        local counts
        counts, why = open_by_stage(backend, epic.children)
        if not counts then
            return nil, why
        end
        local row = string.format(
            "  %s %s: %d of %d done",
            epic.id:sub(1, core.MIN_PREFIX),
            epic.name,
            epic.done,
            epic.total
        )
        for _, word in ipairs(stage_words) do
            if counts[word] then
                row ..= `, {counts[word]} {word}`
            end
        end
        rows[#rows + 1] = row
    end
    return table.concat(rows, "\n"), nil
end

---Build the lines that follow a card: its epic line, then the epics-in-flight block.
---
---A line that cannot be read gives one warning and the other still prints.
---@param backend the board
---@param card the card the lines follow
---@return the lines, empty when there is none
---@return the warnings, one for each read that failed
function M.under(backend: core.Backend, card: core.Card): (string, { string })
    local out: { string } = {}
    local warnings: { string } = {}
    local line, why = M.lines(backend, card)
    if line then
        out[#out + 1] = line
    elseif why then
        warnings[#warnings + 1] =
            `The epic of {card.id:sub(1, core.MIN_PREFIX)} could not be read: {why}`
    end
    local block
    block, why = M.inflight(backend)
    if block then
        out[#out + 1] = block
    elseif why then
        warnings[#warnings + 1] = `The epics in flight could not be read: {why}`
    end
    return table.concat(out, "\n"), warnings
end

---Map each card that holds up a child of a started epic to the best epic rank among them.
---
---Only a child that has not started and is not Done is read, since a child past Ready no longer
---waits on its blockers. A `blocked_by` target on another board is no card of this one.
---@param backend the board
---@param survey the open epics
---@return the best rank by blocker id, nil when a read failed
---@return why a read failed
local function blockers_of(backend: core.Backend, survey: Survey): ({ [string]: number }?, string?)
    local held: { [string]: number } = {}
    local kept: Columns = {}
    for _, epic in ipairs(survey.epics) do
        if not epic.started then
            continue
        end
        for _, child in ipairs(epic.children) do
            local started, why = child_started(backend, child, kept)
            if started == nil then
                return nil, why
            end
            if started then
                continue
            end
            local links
            links, why = backend:links(child.id)
            if not links then
                return nil, why
            end
            for _, link in ipairs(links) do
                if link.kind == core.LinkKind.BLOCKED_BY and not link.board then
                    local best = held[link.id]
                    if best == nil or epic.rank < best then
                        held[link.id] = epic.rank
                    end
                end
            end
        end
    end
    return held, nil
end

---Build the function that ranks the cards `next` may take.
---
---A trunk-blocker card is tier 1. A child of a started epic and a card that holds up such a child,
---on any board, is tier 2 and ranks by its epic's place on the board. A child of an epic in the
---Backlog column of the roadmap board is tier 2 at that epic's place, started or not, and ranks
---before every epic of the board. Every other card is tier 3. While `max_started` epics are
---started, a child of an epic of the board that is not started is skipped. The board is read on
---the first card that is no trunk-blocker, and never again.
---@param backend the board
---@param max_started the most epics that may be started
---@param warn what to tell when the open columns cannot be read, which ranks with no epic started
---@return the function, which ranks a card
function M.tier_of(
    backend: core.Backend,
    max_started: number,
    warn: (reason: string) -> ()
): core.TierFn
    -- Hold what one scan reads, so no card reads it twice
    local read: Read?
    local outside: { [string]: boolean } = {}
    local kept: Columns = {}

    -- Read the board once, on the first card that needs it
    local function load(): (Read?, string?)
        if read then
            return read, nil
        end
        local roadmap, why = M.roadmap(backend, function(reason: string)
            warn(`the roadmap board: {reason}`)
        end)
        if why then
            return nil, why
        end
        local found
        found, why = M.survey(backend, warn, if roadmap then #roadmap.epics else 0)
        if not found then
            return nil, why
        end
        local blockers
        blockers, why = blockers_of(backend, found)
        if not blockers then
            return nil, why
        end
        read = { survey = found, roadmap = roadmap, blockers = blockers }
        return read, nil
    end

    -- Report whether an epic outside the board's open epics is started, reading it once
    local function outside_started(parent: string): (boolean?, string?)
        local held = outside[parent]
        if held ~= nil then
            return held, nil
        end
        local family, why = backend:family(parent)
        if not family then
            return nil, why
        end
        local started
        started, why = any_started(backend, children_of(family), kept)
        if started == nil then
            return nil, why
        end
        outside[parent] = started
        return started, nil
    end

    -- Give the rank of the epic a card met on a walk is an open, unstarted child of
    local function rank_of_child(
        current: Read,
        foreign: number,
        board: string?,
        met: core.Card
    ): number?
        local parent = met.parent
        if not parent then
            return nil
        end
        local child: core.Child = {
            id = met.id,
            name = met.name,
            board = board,
            column = met.column,
            done = met.done == true,
        }
        if child_started(backend, child, kept) ~= false then
            return nil
        end
        local ranked = if current.roadmap then current.roadmap.ranks[parent] else nil
        if ranked then
            return ranked
        end
        local epic = current.survey.by_id[parent]
        if epic then
            return if epic.started then epic.rank else nil
        end
        return if outside_started(parent) then foreign else nil
    end
    local reader = chain.reader(backend)
    return function(card: core.Card): (core.Rank?, string?)
        if core.labelled(card, core.TRUNK_BLOCKER) then
            return { tier = core.TIER_TRUNK_BLOCKER, epic = 0 }, nil
        end
        local current, reason = load()
        if not current then
            return nil, reason
        end
        local survey = current.survey
        local roadmap = current.roadmap
        if survey.degraded or (roadmap and roadmap.degraded) then
            return { tier = core.TIER_REST, epic = 0 }, nil
        end
        local parent = card.parent

        -- A child of an epic on the roadmap ranks by it, started or not, and the cap never skips it
        local ranked = if parent and roadmap then roadmap.ranks[parent] else nil
        if ranked then
            return { tier = core.TIER_STARTED_EPIC, epic = ranked }, nil
        end
        local epic = if parent then survey.by_id[parent] else nil
        if epic and epic.started then
            return { tier = core.TIER_STARTED_EPIC, epic = epic.rank }, nil
        end

        -- An epic outside the board's open epics ranks after every epic of the board
        local outside_rank = {
            tier = core.TIER_STARTED_EPIC,
            epic = (if roadmap then #roadmap.epics else 0) + #survey.epics + 1,
        }
        if parent and not epic then
            local started, why = outside_started(parent)
            if started == nil then
                return nil, why
            end
            if started then
                return outside_rank, nil
            end
        end

        -- A card that holds up epic work up to 4 links away takes the best rank of that work
        local held = chain.reaches(
            reader,
            card.id,
            function(board: string?, met: core.Card): number?
                return rank_of_child(current, outside_rank.epic, board, met)
            end
        )
        local blocking = current.blockers[card.id]
        if held and (blocking == nil or held < blocking) then
            blocking = held
        end
        if blocking then
            return { tier = core.TIER_STARTED_EPIC, epic = blocking }, nil
        end
        if epic and survey.started >= max_started then
            return nil, nil
        end
        return { tier = core.TIER_REST, epic = 0 }, nil
    end
end

return M
