--!nonstrict
-- Strict typing is adopted folder by folder.
local board = require("@dev/board/core")
local claims = require("@dev/board/claims")
local json = require("@dev/json")
local store = require("@dev/board/store")

local present = json.present
local SECONDS_PER_MINUTE = 60
local COMMENT_ACTOR = board.ACTOR.AGENT
local COMMENT_KIND = board.ACTOR.AGENT
local NOT_YOURS = "That comment is not yours to change."
local NO_ATTACHMENTS = "A local board holds no attachments."
local NO_QUESTIONS = "A local board holds no addressed questions."
local INVERSE = {
    [board.LinkKind.BLOCKED_BY] = board.LinkKind.BLOCKS,
    [board.LinkKind.PARENT] = board.LinkKind.CHILD,
}
local SWATCH_VALUES = { "yellow", "green", "blue", "red", "white" }

---A board kept in one JSON file: the columns, the size palette and the cards
---with their comments and claims. Every change takes a lock beside the file,
---reads the file again, and renames a finished copy over it.
local M = {}

type Color = {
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
    enabled: boolean?,
}

type Doc = {
    ---the board's name
    name: string,
    ---the columns in board order
    columns: { { id: string, name: string, is_done: boolean } },
    ---the palette
    colors: { Color },
    ---the swimlanes in board order, empty on a board that never had one
    swimlanes: { { id: string, name: string } },
    ---the cards, each a table of the fields the file holds
    cards: { [number]: { [string]: any } },
}

export type Opts = {
    ---the board's name
    name: string,
    ---the file that holds the board
    path: string,
    ---whether the file is state in the user's own directory, so only its owner may read it
    private: boolean?,
}

type BackendFields = {
    ---the board's name and file
    __opts: Opts,
}

local Backend = {}
Backend.__index = Backend

export type Backend = typeof(setmetatable({} :: BackendFields, Backend))

---A local board holds no time entries, so no role clock follows its cards.
Backend.timed = false

---Build a local backend.
---@param opts Opts the board's name and file
---@return board.Backend backend the backend
function M.new(opts)
    return setmetatable({ __opts = opts }, Backend)
end

local function missing(path)
    return "No local board at " .. path .. ". Run `dev board init`."
end

function Backend:describe()
    return "local " .. self.__opts.name
end

local function encode(doc)
    local pieces = {}
    local function put(key, value)
        pieces[#pieces + 1] = "  " .. assert(json.encode(key)) .. ": " .. value
    end
    local cards = {}
    for _, card in ipairs(doc.cards) do
        cards[#cards + 1] = "    " .. assert(json.encode(card))
    end
    put("cards", #cards == 0 and "[]" or "[\n" .. table.concat(cards, ",\n") .. "\n  ]")
    local keys = {}
    for key in pairs(doc) do
        if key ~= "cards" then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        put(key, assert(json.encode(doc[key])))
    end
    return "{\n" .. table.concat(pieces, ",\n") .. "\n}\n"
end

---@private
---Read the board file and check its shape.
---@return Doc? doc the board file's document
---@return string? message why there is none
function Backend:__read()
    local doc, message, reason, detail = store.read(self.__opts.path)
    if not doc then
        if reason then
            return nil, board.file_refusal(reason, message, detail)
        end
        return nil, missing(self.__opts.path)
    end
    if type(doc) ~= "table" or type(doc.cards) ~= "table" or type(doc.columns) ~= "table" then
        return nil, self.__opts.path .. " is not a board file."
    end
    doc.colors = doc.colors or {}
    doc.swimlanes = doc.swimlanes or {}
    doc.name = doc.name or self.__opts.name
    return doc
end

---@private
---Run a change under the lock and write the board back when it succeeds.
---@param fn fun(doc: Doc): any?, string? the change, which returns its result or nil and a message
---@param opts {create: boolean?}? whether a missing file is made from an empty board
---@return any? result what the change returned
---@return string? message why it failed
function Backend:__update(fn, opts)
    local path = self.__opts.path
    local result, message, reason, detail = store.locked(path, self.__opts, function()
        local doc, why = self:__read()
        if not doc then
            if why ~= missing(path) or not (opts and opts.create) then
                return nil, why
            end
            doc = { name = self.__opts.name, columns = {}, colors = {}, cards = {} }
        end
        local value, problem = fn(doc)
        if value == nil then
            return nil, problem
        end
        local ok, err, why_reason, why_detail = store.write(path, encode(doc), self.__opts)
        if not ok then
            return nil, board.file_refusal(why_reason, err, why_detail)
        end
        return value
    end)
    if result == nil and reason then
        message = board.file_refusal(reason, message, detail)
    end
    return result, message
end

local function find_by_id(list, id)
    for index, item in ipairs(list) do
        if item.id == id then
            return item, index
        end
    end
end

local function column_named(doc, name)
    for _, column in ipairs(doc.columns) do
        if column.name:lower() == name:lower() then
            return column
        end
    end
end

local function color_valued(doc, value)
    for _, color in ipairs(doc.colors) do
        if color.value == value then
            return color
        end
    end
end

local function live(claim)
    if type(claim) ~= "table" or type(claim.claimant) ~= "string" then
        return nil
    end
    if claim.expires_at <= store.stamp() then
        return nil
    end
    return claim
end

local function epic_of(card)
    for _, held in ipairs(card.links or {}) do
        if held.kind == board.LinkKind.PARENT then
            return held.target_id
        end
    end
end

local function child_index(doc)
    local index = {}
    for _, other in ipairs(doc.cards) do
        local epic = epic_of(other)
        if epic then
            index[epic] = index[epic] or {}
            table.insert(index[epic], other)
        end
    end
    return index
end

local function child_counts(doc, card, index)
    local children = (index or child_index(doc))[card.id] or {}
    if #children == 0 and card.kind ~= board.Kind.EPIC then
        return nil
    end
    local done = 0
    for _, child in ipairs(children) do
        local column = find_by_id(doc.columns, child.column_id)
        if column and column.is_done then
            done = done + 1
        end
    end
    return { done = done, total = #children }
end

local function lane_rank(doc, card)
    local _, index = find_by_id(doc.swimlanes, card.swimlane_id)
    return index or #doc.swimlanes + 1
end

local function lane_name(doc, card)
    if #doc.swimlanes < 2 then
        return nil
    end
    local lane = find_by_id(doc.swimlanes, card.swimlane_id)
    return lane and lane.name
end

local function lane_named(doc, name)
    for _, lane in ipairs(doc.swimlanes) do
        if lane.name:lower() == name:lower() then
            return lane
        end
    end
end

local function card_view(doc, card, index)
    local color = card.color_id and find_by_id(doc.colors, card.color_id)
    local column = find_by_id(doc.columns, card.column_id)
    local claim = live(card.claim)
    return {
        epic = child_counts(doc, card, index),
        responsible = card.responsible,
        due = card.due,
        kind = card.kind == board.Kind.EPIC and board.Kind.EPIC or board.Kind.TASK,
        id = card.id,
        name = card.name,
        column = column and column.name or "?",
        lane = lane_name(doc, card),
        done = column ~= nil and column.is_done == true,
        size = board.size(color and color.label),
        color = color and color.value or nil,
        labels = card.labels or {},
        description = card.description,
        checks = card.checks or {},
        allow = board.names(card.allow),
        tests = board.names(card.tests),
        files = board.names(card.files),
        outcomes = card.outcomes or {},
        claimant = claim and claim.claimant or nil,
        claim_fence = claim and claim.fence or nil,
    }
end

local function ordered(doc)
    local sorted = {}
    for _, column in ipairs(doc.columns) do
        for rank = 1, #doc.swimlanes + 1 do
            for _, card in ipairs(doc.cards) do
                if card.column_id == column.id and lane_rank(doc, card) == rank then
                    sorted[#sorted + 1] = card
                end
            end
        end
    end
    for _, card in ipairs(doc.cards) do
        if not find_by_id(doc.columns, card.column_id) then
            sorted[#sorted + 1] = card
        end
    end
    return sorted
end

local function fenced(card, fence)
    local claim = live(card.claim)
    if fence and claim and claim.fence ~= fence then
        return nil,
            "The claim on "
                .. card.id
                .. " is held by "
                .. claim.claimant
                .. " with fence "
                .. string.format("%d", claim.fence)
                .. "."
    end
    return true
end

local function card_of(doc, id, fence)
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local ok, message = fenced(card, fence)
    if not ok then
        return nil, message
    end
    return card
end

function Backend:cards()
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local cards = {}
    local index = child_index(doc)
    for _, card in ipairs(ordered(doc)) do
        cards[#cards + 1] = card_view(doc, card, index)
    end
    return cards
end

function Backend:card(id)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    return card_view(doc, card)
end

function Backend:entered()
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local times = {}
    for _, card in ipairs(doc.cards) do
        times[card.id] = present(card.entered_at)
    end
    return times
end

local function blockers(card)
    local found = {}
    for _, held in ipairs(card.links or {}) do
        if held.kind == board.LinkKind.BLOCKED_BY then
            found[#found + 1] = held.target_id
        end
    end
    return found
end

local function depends_on(doc, from, goal, seen)
    if from == goal then
        return true
    end
    if seen[from] then
        return false
    end
    seen[from] = true
    local card = find_by_id(doc.cards, from)
    for _, blocker in ipairs(card and blockers(card) or {}) do
        if depends_on(doc, blocker, goal, seen) then
            return true
        end
    end
    return false
end

local function is_blocked(doc, card, release_column, except)
    for _, blocker in ipairs(blockers(card)) do
        local held = find_by_id(doc.cards, blocker)
        local column = held and find_by_id(doc.columns, held.column_id)
        if
            held
            and blocker ~= except
            and not (column and (column.is_done or column.name == release_column))
        then
            return true, blocker
        end
    end
    return false
end

---Report whether a card outside Done blocks a card.
---A blocker the board no longer holds does not.
---@param id string the card id
---@param except string? nil when unset, the id of a blocker to leave out
---@return boolean? blocked, string? blocker the open blocker's id, or the message when nil
function Backend:blocked(id, except)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card
    card, message = card_of(doc, id)
    if not card then
        return nil, message
    end
    return is_blocked(doc, card, (self.stages or board.stages()).release, except)
end

function Backend:link(id, kind, other)
    return self:__update(function(doc)
        local card, message = card_of(doc, id)
        if not card then
            return nil, message
        end
        local target
        target, message = card_of(doc, other)
        if not target then
            return nil, message
        end
        if card == target then
            return nil, "A card cannot be linked to itself."
        end
        if kind == board.LinkKind.PARENT then
            local current = epic_of(card)
            if current == target.id then
                return true
            end
            if target.kind ~= board.Kind.EPIC then
                return nil,
                    "Card "
                        .. target.id:sub(1, board.MIN_PREFIX)
                        .. " is not an epic. Make it one with `dev board epic "
                        .. target.id:sub(1, board.MIN_PREFIX)
                        .. "`."
            end
            if current then
                return nil, "The card already has an epic."
            end
            local step, seen = target, {}
            while step and not seen[step.id] do
                if step == card then
                    return nil,
                        "The link would make a cycle of epics between " .. card.id:sub(
                            1,
                            board.MIN_PREFIX
                        ) .. " and " .. target.id:sub(1, board.MIN_PREFIX) .. "."
                end
                seen[step.id] = true
                local up = epic_of(step)
                step = up and find_by_id(doc.cards, up)
            end
        end
        local holder, held_kind, held_target = card, kind, target
        if kind == board.LinkKind.BLOCKS then
            holder, held_kind, held_target = target, board.LinkKind.BLOCKED_BY, card
        end
        if
            held_kind == board.LinkKind.BLOCKED_BY
            and depends_on(doc, held_target.id, holder.id, {})
        then
            return nil, "The link would make the cards wait on each other."
        end
        holder.links = holder.links or {}
        for _, existing in ipairs(holder.links) do
            if existing.kind == held_kind and existing.target_id == held_target.id then
                return true
            end
        end
        holder.links[#holder.links + 1] = {
            id = store.id(),
            kind = held_kind,
            target_id = held_target.id,
            created_at = store.stamp(),
        }
        return true
    end)
end

local function remove_link(holder, kind, target_id)
    for index, held in ipairs(holder.links or {}) do
        if held.kind == kind and held.target_id == target_id then
            table.remove(holder.links, index)
            return true
        end
    end
    return false
end

function Backend:download()
    return nil, NO_ATTACHMENTS
end

function Backend:attachments()
    return nil, NO_ATTACHMENTS
end

function Backend:questions()
    return nil, NO_QUESTIONS
end

function Backend:attach()
    return nil, NO_ATTACHMENTS
end

function Backend:detach()
    return nil, NO_ATTACHMENTS
end

function Backend:unlink(id, kind, other)
    return self:__update(function(doc)
        local card, message = card_of(doc, id)
        if not card then
            return nil, message
        end
        local target
        target, message = card_of(doc, other)
        if not target then
            return nil, message
        end
        local holder, held_kind, held_target = card, kind, target
        if kind == board.LinkKind.BLOCKS then
            holder, held_kind, held_target = target, board.LinkKind.BLOCKED_BY, card
        end
        local removed = remove_link(holder, held_kind, held_target.id)
        if not removed and kind == board.LinkKind.RELATED then
            removed = remove_link(target, kind, card.id)
        end
        if not removed then
            return nil, "The card holds no " .. kind .. " link to " .. other .. "."
        end
        return true
    end)
end

function Backend:links(id)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local found = {}
    local seen = {}
    for _, held in ipairs(card.links or {}) do
        found[#found + 1] = { kind = held.kind, id = held.target_id }
        seen[held.kind .. held.target_id] = true
    end
    for _, other in ipairs(doc.cards) do
        for _, held in ipairs(other.links or {}) do
            if held.target_id == id then
                local kind = INVERSE[held.kind] or held.kind
                if not seen[kind .. other.id] then
                    seen[kind .. other.id] = true
                    found[#found + 1] = { kind = kind, id = other.id }
                end
            end
        end
    end
    return found
end

function Backend:family(id)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local family = {}
    local epic_id = epic_of(card)
    local epic = epic_id and find_by_id(doc.cards, epic_id)
    if epic then
        family.parent = { id = epic.id, name = epic.name }
    end
    local counts = child_counts(doc, card)
    family.children = counts and counts.total > 0 and counts or nil
    family.epic = counts ~= nil
    return family
end

function Backend:needs_human()
    return {}, {}
end

function Backend:wait()
    return nil, "A local board has nothing to wait on."
end

---Say why a call failed, which a local board never does.
---@return nil failure always nil
function Backend:failure()
    return nil
end

function Backend:boards()
    return { self.__opts.name }
end

function Backend:limits(name)
    if name and name ~= self.__opts.name then
        return nil, "A local board knows only its own limits, so " .. name .. " is not reachable."
    end
    return { columns = {}, units = {}, groups = {} }
end

function Backend:columns(name)
    if name and name ~= self.__opts.name then
        return nil, "A local board knows only its own columns, so " .. name .. " is not reachable."
    end
    local doc, message = self:read()
    if not doc then
        return nil, message
    end
    local rows = {}
    for _, column in ipairs(doc.columns) do
        rows[#rows + 1] = { name = column.name, is_done = column.is_done }
    end
    return rows
end

function Backend:other_board(name)
    return nil, "A local board links only its own cards, so " .. name .. " is not reachable."
end

function Backend:move_to_board(_, name)
    return nil,
        "A local board cannot move a card to " .. name .. ". Moving between boards needs Pomb."
end

function Backend:limit_groups()
    return false
end

function Backend:limit_mode()
    return board.LimitMode.REFUSE
end

function Backend:set_limit_mode()
    return nil, "A local board has no limit mode to set."
end

function Backend:set_limit_group()
    return nil, "A local board has no limit group to set."
end

function Backend:narrow_limit_group()
    return true
end

function Backend:set_column()
    return nil, "A local board has no column flags to set."
end

function Backend:add_checks_field()
    return true
end

function Backend:add_card_field()
    return true
end

function Backend:add_highlights()
    return false
end

function Backend:add_roles()
    return false
end

function Backend:add_seats()
    return {}
end

function Backend:board_seats()
    return {}
end

function Backend:has_field()
    return true
end

function Backend:done_columns()
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local names = {}
    for _, column in ipairs(doc.columns) do
        if column.is_done == true then
            names[#names + 1] = column.name
        end
    end
    return names
end

function Backend:lanes()
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local names = {}
    if #doc.swimlanes > 1 then
        for _, lane in ipairs(doc.swimlanes) do
            names[#names + 1] = lane.name
        end
    end
    return names
end

---@param column string the column's name
---@param opts board.NextOpts? the options `next` was given
function Backend:next(column, opts)
    local label = opts and opts.label
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local target = column_named(doc, column)
    if not target then
        return nil, "The board has no " .. column .. " column. Run `dev board init`."
    end
    for _, card in ipairs(ordered(doc)) do
        if
            card.column_id == target.id
            and not live(card.claim)
            and not is_blocked(doc, card, (self.stages or board.stages()).release)
            and not board.labelled(card, board.NEEDS_HUMAN)
            and not board.labelled(card, board.RUN)
            and not board.is_turn_card(card)
            and (not label or board.labelled(card, label))
            and (not (opts and opts.lane) or lane_name(doc, card) == opts.lane)
        then
            local view = card_view(doc, card)
            if board.open_children(view.epic) == 0 and board.fits(view, opts and opts.max_size) then
                if column ~= (self.stages or board.stages()).ready then
                    return view
                end
                local comments, why = self:comments(card.id)
                if not comments then
                    return nil, why
                end
                if not board.open_question(comments) then
                    return view
                end
            end
        end
    end
end

local function outcome_rows(names)
    local rows = {}
    for index, name in ipairs(names or {}) do
        rows[index] = { id = store.id(), name = name, done = false }
    end
    return rows
end

local function open_named(doc, name)
    for _, open in ipairs(doc.cards) do
        local held = find_by_id(doc.columns, open.column_id)
        if open.name == name and not (held and held.is_done) then
            return open
        end
    end
end

function Backend:add(name, column, opts)
    local existed = false
    local added, message = self:__update(function(doc)
        local found = opts and opts.once and open_named(doc, name)
        if found then
            existed = true
            return card_view(doc, found)
        end
        local target = column_named(doc, column)
        if not target then
            return nil, "The board has no " .. column .. " column. Run `dev board init`."
        end
        local lane
        if opts and opts.lane then
            lane = lane_named(doc, opts.lane)
            if not lane then
                return nil, "The board has no " .. opts.lane .. " lane."
            end
        end
        local color_id
        if opts and opts.color then
            local color = color_valued(doc, opts.color)
            if not color then
                return nil, "The board has no " .. opts.color .. " colour. Run `dev board init`."
            end
            color_id = color.id
        else
            for _, color in ipairs(doc.colors) do
                if color.is_default then
                    color_id = color.id
                end
            end
        end
        if
            opts
            and opts.labels
            and board.labelled({ labels = opts.labels }, board.RUN)
            and name:sub(1, #board.RUN_NAME) == board.RUN_NAME
        then
            for _, open in ipairs(doc.cards) do
                local held = find_by_id(doc.columns, open.column_id)
                if
                    open.name == name
                    and board.labelled(open, board.RUN)
                    and not (held and held.is_done)
                then
                    return nil,
                        string.format(
                            "The name %s already has the run card %s. "
                                .. "Close it with `dev board run --end` first.",
                            name,
                            open.id:sub(1, board.MIN_PREFIX)
                        )
                end
            end
        end
        local now = store.stamp()
        local card = {
            id = store.id(),
            name = name,
            description = opts and opts.description or nil,
            column_id = target.id,
            swimlane_id = lane and lane.id or nil,
            color_id = color_id,
            kind = opts and opts.epic and board.Kind.EPIC or board.Kind.TASK,
            labels = opts and opts.labels or {},
            checks = opts and opts.checks or {},
            outcomes = outcome_rows(opts and opts.outcomes),
            comments = {},
            created_at = now,
            entered_at = now,
        }
        doc.cards[#doc.cards + 1] = card
        return card_view(doc, card)
    end)
    return added, message, existed or nil
end

function Backend:note(id, body, fence, opts)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.comments[#card.comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = body,
            kind = opts and opts.kind or COMMENT_KIND,
            author = opts and opts.author,
        }
        return true
    end)
end

function Backend:escalate(id, tier, reason, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local target = board.BLOCKED_LABELS[tier]
        if not target then
            return nil, "No escalation tier " .. tostring(tier) .. "."
        end
        local labels = {}
        for _, label in ipairs(card.labels) do
            if label ~= board.NEEDS_PLANNER and label ~= target then
                labels[#labels + 1] = label
            end
        end
        labels[#labels + 1] = target
        card.labels = labels
        card.comments[#card.comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = reason,
            kind = board.NoteKind.BLOCKED,
        }
        return true
    end)
end

function Backend:ask()
    return nil, "A local board holds no structured questions. Use `dev board note` instead."
end

function Backend:log_time()
    return nil, "A local board holds no time entries. Log time on a Pomb board."
end

function Backend:time_entries()
    return nil, "A local board holds no time entries. Read them on a Pomb board."
end

function Backend:answer(id, answer, quote, fence, question)
    if question then
        return nil, "A local board holds no structured questions to pick from."
    end
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local labels = {}
        for _, label in ipairs(card.labels or {}) do
            if label ~= board.NEEDS_HUMAN then
                labels[#labels + 1] = label
            end
        end
        card.labels = labels
        local how = if answer.choice then `choice {answer.choice}` else `other: {answer.other}`
        card.comments[#card.comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = `Owner's answer, typed in this session: {how}, quote: {quote}`,
            kind = board.NoteKind.DECISION,
        }
        return true
    end)
end

function Backend:history()
    return nil, "A local board keeps no history."
end

function Backend:dwell()
    return nil, "A local board keeps no history."
end

function Backend:comments(id)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local found = {}
    for _, comment in ipairs(card.comments or {}) do
        found[#found + 1] = {
            id = comment.id,
            who = comment.who,
            actor = comment.who,
            at = comment.at,
            body = comment.body,
            kind = comment.kind,
            author = comment.author,
        }
    end
    return found
end

local function own_comment(doc, id, comment)
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, nil, "The board has no card " .. id .. "."
    end
    local found, index = find_by_id(card.comments or {}, comment)
    if not found then
        return nil, nil, "The card has no comment " .. comment .. "."
    end
    if found.who ~= COMMENT_ACTOR then
        return nil, nil, NOT_YOURS
    end
    return card, index
end

function Backend:edit_note(id, comment, body)
    return self:__update(function(doc)
        local card, index, message = own_comment(doc, id, comment)
        if not card then
            return nil, message
        end
        card.comments[index].body = body
        return true
    end)
end

function Backend:delete_note(id, comment)
    return self:__update(function(doc)
        local card, index, message = own_comment(doc, id, comment)
        if not card then
            return nil, message
        end
        table.remove(card.comments, index)
        return true
    end)
end

function Backend:move(id, column, opts)
    opts = opts or {}
    local position = opts.position or 0
    local reason
    local done, why = self:__update(function(doc)
        local card, message = card_of(doc, id, opts.fence)
        if not card then
            return nil, message
        end
        local target = column_named(doc, column)
        if not target then
            reason = board.MoveReason.NO_COLUMN
            return nil
        end
        local lane
        if opts.lane then
            lane = lane_named(doc, opts.lane)
            if not lane then
                reason = board.MoveReason.NO_LANE
                return nil
            end
        end
        local _, index = find_by_id(doc.cards, id)
        table.remove(doc.cards, index)
        if lane then
            card.swimlane_id = lane.id
        end
        local rank = lane_rank(doc, card)
        local seen, at = 0, #doc.cards + 1
        for i, other in ipairs(doc.cards) do
            if other.column_id == target.id and lane_rank(doc, other) == rank then
                if seen == position then
                    at = i
                    break
                end
                seen = seen + 1
            end
        end
        table.insert(doc.cards, at, card)
        if card.column_id ~= target.id then
            card.column_id = target.id
            card.entered_at = store.stamp()
        end
        return true
    end)
    return done, why, reason
end

function Backend:set_size(id, color, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local found = color_valued(doc, color)
        if not found then
            return nil, "The board has no " .. color .. " colour. Run `dev board init`."
        end
        card.color_id = found.id
        return true
    end)
end

function Backend:set_due(id, date, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.due = date
        return true
    end)
end

function Backend:set_responsible(id, name, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.responsible = name
        return true
    end)
end

function Backend:make_epic(id, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        if card.kind == board.Kind.EPIC then
            return nil, "The card is already an epic."
        end
        card.kind = board.Kind.EPIC
        return true
    end)
end

function Backend:set_description(id, text, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.description = text
        return true
    end)
end

function Backend:set_name(id, name, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.name = name
        return true
    end)
end

function Backend:set_checks(id, runs, fence)
    return self:set_field(id, board.CHECKS_FIELD, runs, fence)
end

function Backend:set_field(id, key, value, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card[key] = value ~= json.null and value or nil
        return true
    end)
end

function Backend:set_labels(id, labels, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.labels = labels
        return true
    end)
end

function Backend:add_outcome(id, text, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.outcomes = card.outcomes or {}
        card.outcomes[#card.outcomes + 1] = { id = store.id(), name = text, done = false }
        return true
    end)
end

function Backend:set_outcome(id, outcome, fields, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local row = find_by_id(card.outcomes or {}, outcome)
        if not row then
            return nil, "The card has no outcome " .. outcome .. "."
        end
        if fields.name ~= nil then
            row.name = fields.name
        end
        if fields.done ~= nil then
            row.done = fields.done
        end
        return true
    end)
end

function Backend:delete_outcome(id, outcome, fence)
    return self:__update(function(doc)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        for i, row in ipairs(card.outcomes or {}) do
            if row.id == outcome then
                table.remove(card.outcomes, i)
                return true
            end
        end
        return nil, "The card has no outcome " .. outcome .. "."
    end)
end

function Backend:claim(id, claimant, opts)
    return self:__update(function(doc)
        local card = find_by_id(doc.cards, id)
        if not card then
            return nil, "The board has no card " .. id .. "."
        end
        local held = live(card.claim)
        if held and not (held.fence == opts.fence and held.claimant == claimant) then
            return nil, id .. " is claimed by " .. held.claimant
        end
        local taken = held and held.fence or (card.last_fence or 0) + 1
        local size = card_view(doc, card).size
        local _, minutes = claims.cap(size)
        local seconds = opts.lease and opts.ttl or minutes * SECONDS_PER_MINUTE
        card.last_fence = taken
        card.claim = {
            claimant = claimant,
            fence = taken,
            expires_at = store.stamp(store.now() + seconds),
        }
        return taken
    end)
end

function Backend:release(id, fence, expected)
    local reason, changed
    local done, why = self:__update(function(doc)
        local card = find_by_id(doc.cards, id)
        if not card then
            reason = board.ReleaseReason.NO_CARD
            return nil
        end
        if not card.claim or (fence and card.claim.fence ~= fence) then
            reason = board.ReleaseReason.NOT_HELD
            return nil
        end
        if expected and card.claim.claimant ~= expected then
            changed = "Card "
                .. id
                .. " is held by "
                .. card.claim.claimant
                .. " now, not by "
                .. expected
                .. ". Nothing was released."
            return nil
        end
        card.claim = nil
        return true
    end)
    return done, why or changed, reason, reason and id
end

function Backend:keepalive()
    return 0
end

function Backend:find()
    local doc, message = self:__read()
    if doc then
        return true
    end
    if message == missing(self.__opts.path) then
        return false
    end
    return nil, message
end

function Backend:create()
    local made, message = self:__update(function(doc)
        for _, value in ipairs(SWATCH_VALUES) do
            if not color_valued(doc, value) then
                doc.colors[#doc.colors + 1] = {
                    id = store.id(),
                    value = value,
                    label = value:sub(1, 1):upper() .. value:sub(2),
                    description = "",
                    is_default = false,
                }
            end
        end
        return true
    end, { create = true })
    return made, message
end

function Backend:read()
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local columns, colors, cards = {}, {}, {}
    for _, column in ipairs(doc.columns) do
        columns[#columns + 1] = {
            id = column.id,
            name = column.name,
            is_done = column.is_done == true,
            is_blocked = false,
        }
    end
    for _, color in ipairs(doc.colors) do
        colors[#colors + 1] = {
            id = color.id,
            value = color.value,
            label = color.label,
            description = color.description or "",
            is_default = color.is_default == true,
            enabled = color.enabled ~= false,
        }
    end
    for _, card in ipairs(doc.cards) do
        cards[#cards + 1] = { id = card.id, name = card.name, color_id = present(card.color_id) }
    end
    local lanes = {}
    for _, lane in ipairs(doc.swimlanes) do
        lanes[#lanes + 1] = lane.name
    end
    local card_fields = {}
    for _, name in ipairs(board.CARD_FIELDS) do
        card_fields[name] = true
    end
    return {
        columns = columns,
        colors = colors,
        cards = cards,
        has_checks = true,
        card_fields = card_fields,
        lanes = lanes,
    }
end

function Backend:add_lane(name)
    return self:__update(function(doc)
        doc.swimlanes[#doc.swimlanes + 1] = { id = store.id(), name = name }
        return true
    end)
end

function Backend:add_column(name, is_done)
    return self:__update(function(doc)
        doc.columns[#doc.columns + 1] = { id = store.id(), name = name, is_done = is_done }
        return true
    end)
end

function Backend:rename_column(id, name)
    return self:__update(function(doc)
        local column = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        column.name = name
        return true
    end)
end

function Backend:move_column(id, position)
    return self:__update(function(doc)
        local column, index = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        table.remove(doc.columns, index)
        table.insert(doc.columns, math.min(position + 1, #doc.columns + 1), column)
        return true
    end)
end

function Backend:mark_done(id)
    return self:__update(function(doc)
        local column = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        for _, other in ipairs(doc.columns) do
            other.is_done = other.id == id
        end
        return true
    end)
end

function Backend:mark_blocked()
    return true, nil, false
end

function Backend:set_stage()
    return true, nil, false
end

function Backend:lock_outcomes()
    return true, nil, false
end

function Backend:set_color(id, fields)
    return self:__update(function(doc)
        local color = find_by_id(doc.colors, id)
        if not color then
            return nil, "The board has no colour " .. id .. "."
        end
        if fields.is_default then
            for _, other in ipairs(doc.colors) do
                other.is_default = false
            end
        end
        for key, value in pairs(fields) do
            color[key] = value
        end
        return true
    end)
end

function Backend:set_card(id, fields)
    return self:__update(function(doc)
        local card = find_by_id(doc.cards, id)
        if not card then
            return nil, "The board has no card " .. id .. "."
        end
        for key, value in pairs(fields) do
            card[key] = value
        end
        return true
    end)
end

return M
