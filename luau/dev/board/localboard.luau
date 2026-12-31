--!strict
local core = require("@dev/board/core")
local claims = require("@dev/board/claims")
local json = require("@dev/json")
local review = require("@dev/board/review")
local store = require("@dev/board/store")

local SECONDS_PER_MINUTE = 60

local SEAT_ROLE = review.SEAT_ROLE
local COMMENT_ACTOR = core.ACTOR.AGENT
local COMMENT_KIND = core.ACTOR.AGENT
local NOT_YOURS = "That comment is not yours to change."
local NO_ATTACHMENTS = "A local board holds no attachments."
local NO_QUESTIONS = "A local board holds no addressed questions."
local INVERSE: { [string]: string } = {
    [core.LinkKind.BLOCKED_BY] = core.LinkKind.BLOCKS,
    [core.LinkKind.PARENT] = core.LinkKind.CHILD,
}
local SWATCH_VALUES: { string } = { "yellow", "green", "blue", "red", "white" }

---A board kept in one JSON file: the columns, the size palette and the cards
---with their comments and claims. Every change takes a lock beside the file,
---reads the file again, and renames a finished copy over it.
local M = {}

type Fields = { [string]: unknown }

type Column = core.BoardColumn

type Lane = core.BoardLane

type Color = {
    ---the colour's id
    id: string,
    ---the colour's palette value
    value: string,
    ---the colour's label
    label: string?,
    ---the colour's description
    description: string?,
    ---whether new cards take this colour
    is_default: boolean?,
    ---whether the colour is in use
    enabled: boolean?,
}

type Claim = {
    ---who holds the card
    claimant: string,
    ---the fence of the claim
    fence: number,
    ---when the claim ends, as an RFC 3339 stamp
    expires_at: string,
}

type LinkRow = {
    ---the link's id
    id: string?,
    ---`blocked_by`, `blocks`, `related` or `parent`, as the holder sees it
    kind: string,
    ---the full id of the other card
    target_id: string,
    ---when the link was made, as an RFC 3339 stamp
    created_at: string?,
}

type CommentRow = {
    ---the comment's id
    id: string,
    ---the kind of actor that wrote it
    who: string,
    ---when it was written, as an RFC 3339 stamp
    at: string,
    ---its text
    body: string,
    ---its kind tag, when it has one
    kind: string?,
    ---the role label it was written under, when it has one
    author: string?,
}

type CardRow = {
    ---the card's full id
    id: string,
    ---the card's title
    name: string,
    ---the card's description
    description: string?,
    ---the id of the column it sits in
    column_id: string?,
    ---the id of the swimlane it sits in
    swimlane_id: string?,
    ---the id of its palette colour
    color_id: string?,
    ---`epic` for an epic, `task` otherwise
    kind: string?,
    ---the card's labels
    labels: { string }?,
    ---the run commands of its checks
    checks: { string }?,
    ---the guard rails its allow field lifts
    allow: string | { string } | nil,
    ---the tests its tests field names
    tests: string | { string } | nil,
    ---the files its files field names
    files: string | { string } | nil,
    ---its Done when outcomes
    outcomes: { core.Outcome }?,
    ---its comments, oldest first
    comments: { CommentRow }?,
    ---the links it holds
    links: { LinkRow }?,
    ---when it was made, as an RFC 3339 stamp
    created_at: string?,
    ---when it entered its column, as an RFC 3339 stamp
    entered_at: string?,
    ---its due date as `YYYY-MM-DD`
    due: string?,
    ---the claim on it, nil when none was ever taken or it was released
    claim: Claim?,
    ---the newest fence handed out for it
    last_fence: number?,
    ---its reviewer seats in the order they were added
    seats: { core.Seat }?,
}

type Doc = {
    ---the board's name
    name: string,
    ---the columns in board order
    columns: { Column },
    ---the palette
    colors: { Color },
    ---the swimlanes in board order, empty on a board that never had one
    swimlanes: { Lane },
    ---the cards in board order
    cards: { CardRow },
}

type Owned = {
    ---the comments of the card that holds it
    comments: { CommentRow },
    ---the comment itself
    comment: CommentRow,
    ---its place in the comments
    index: number,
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
    ---the `[board.columns]` map the runner resolves into `stages`
    column_map: { [string]: string }?,
    ---the project root the board's config lives under
    root: string?,
    ---the column set of this run, which the runner sets before a command
    stages: core.Stages?,
    ---whether `open.open` already read the board and built the stages from it
    loaded: boolean?,
}

local Backend = {}
Backend.__index = Backend

-- The instance table starts empty and takes the declared fields, which the analyzer cannot follow
export type Backend = typeof(setmetatable({} :: BackendFields, Backend))

---A local board holds no time entries, so no role clock follows its cards.
Backend.timed = false

---Build a local backend.
---@param opts the board's name and file
---@return the backend
function M.new(opts: Opts): Backend
    return setmetatable({ __opts = opts }, Backend)
end

local function missing(path: string): string
    return "No local board at " .. path .. ". Run `dev board init`."
end

function Backend.describe(self: Backend): string
    return "local " .. self.__opts.name
end

local function encode(doc: Doc): string
    local pieces: { string } = {}
    local function put(key: string, value: string)
        pieces[#pieces + 1] = "  " .. assert(json.encode(key)) .. ": " .. value
    end
    local cards: { string } = {}
    for _, card in ipairs(doc.cards) do
        cards[#cards + 1] = "    " .. assert(json.encode(card))
    end
    put("cards", #cards == 0 and "[]" or "[\n" .. table.concat(cards, ",\n") .. "\n  ]")

    -- The file holds keys beyond the declared ones, which are written back as they came
    local all = doc :: Fields
    local keys: { string } = {}
    for key in pairs(all) do
        if key ~= "cards" then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        put(key, assert(json.encode(all[key])))
    end
    return "{\n" .. table.concat(pieces, ",\n") .. "\n}\n"
end

local function fields_of(value: unknown): Fields?
    if type(value) ~= "table" then
        return nil
    end

    -- A table was proved by type(), and a lookup in any table is safe
    local row = value :: Fields
    for key, held in pairs(row) do
        if held == json.null then
            row[key] = nil
        end
    end
    return row
end

local function typed(value: unknown, kind: string): boolean
    return value == nil or type(value) == kind
end

local function are_strings(value: unknown): boolean
    if value == nil then
        return true
    end
    if type(value) ~= "table" then
        return false
    end

    -- A table was proved by type(), and every item is checked next
    for _, item in ipairs(value :: { unknown }) do
        if type(item) ~= "string" then
            return false
        end
    end
    return true
end

local function are_words(value: unknown): boolean
    return type(value) == "string" or are_strings(value)
end

local function are_rows(value: unknown, check: (row: Fields) -> boolean): boolean
    if value == nil then
        return true
    end
    if type(value) ~= "table" then
        return false
    end

    -- A table was proved by type(), and every item is checked next
    for _, item in ipairs(value :: { unknown }) do
        local row = fields_of(item)
        if not row or not check(row) then
            return false
        end
    end
    return true
end

local function is_column(row: Fields): boolean
    return type(row.id) == "string"
        and type(row.name) == "string"
        and typed(row.is_done, "boolean")
        and typed(row.gate_pending, "boolean")
end

local function is_lane(row: Fields): boolean
    return type(row.id) == "string" and type(row.name) == "string"
end

local function is_color(row: Fields): boolean
    return type(row.id) == "string"
        and type(row.value) == "string"
        and typed(row.label, "string")
        and typed(row.description, "string")
        and typed(row.is_default, "boolean")
        and typed(row.enabled, "boolean")
end

local function is_outcome(row: Fields): boolean
    return type(row.id) == "string" and type(row.name) == "string" and type(row.done) == "boolean"
end

local function is_comment(row: Fields): boolean
    return type(row.id) == "string"
        and type(row.who) == "string"
        and type(row.at) == "string"
        and type(row.body) == "string"
        and typed(row.kind, "string")
        and typed(row.author, "string")
end

local function is_link(row: Fields): boolean
    return type(row.kind) == "string"
        and type(row.target_id) == "string"
        and typed(row.id, "string")
        and typed(row.created_at, "string")
end

local function is_claim(value: unknown): boolean
    if value == nil then
        return true
    end
    local row = fields_of(value)
    return row ~= nil
        and type(row.claimant) == "string"
        and type(row.fence) == "number"
        and type(row.expires_at) == "string"
end

local function is_seat(row: Fields): boolean
    return type(row.name) == "string"
        and typed(row.holder, "string")
        and typed(row.role, "string")
        and typed(row.verdict, "string")
        and typed(row.revision, "string")
end

local function is_card(row: Fields): boolean
    return core.is_card_id(row.id)
        and type(row.name) == "string"
        and typed(row.description, "string")
        and typed(row.column_id, "string")
        and typed(row.swimlane_id, "string")
        and typed(row.color_id, "string")
        and typed(row.kind, "string")
        and typed(row.created_at, "string")
        and typed(row.entered_at, "string")
        and typed(row.due, "string")
        and typed(row.last_fence, "number")
        and are_strings(row.labels)
        and are_strings(row.checks)
        and are_words(row.allow)
        and are_words(row.tests)
        and are_words(row.files)
        and are_rows(row.outcomes, is_outcome)
        and are_rows(row.comments, is_comment)
        and are_rows(row.links, is_link)
        and are_rows(row.seats, is_seat)
        and is_claim(row.claim)
end

local function is_doc(row: Fields): boolean
    return type(row.name) == "string"
        and are_rows(row.columns, is_column)
        and are_rows(row.colors, is_color)
        and are_rows(row.swimlanes, is_lane)
        and are_rows(row.cards, is_card)
end

---@private
---Read the board file and check its shape.
---@return the board file's document, nil when there is no readable board file
---@return why there is none
function Backend.__read(self: Backend): (Doc?, string?)
    local path = self.__opts.path
    local doc, message, reason, detail = store.read(path)
    if not doc then
        if reason then
            return nil, core.file_refusal(reason, message, detail)
        end
        return nil, missing(path)
    end
    local refusal = path .. " is not a board file."
    local row = fields_of(doc)
    if not row or type(row.cards) ~= "table" or type(row.columns) ~= "table" then
        return nil, refusal
    end
    row.colors = row.colors or {}
    row.swimlanes = row.swimlanes or {}
    row.name = row.name or self.__opts.name
    if not is_doc(row) then
        return nil, refusal
    end

    -- The is_doc check covered every field a Doc declares
    return row :: Doc, nil
end

---@private
---Run a change under the lock and write the board back when it succeeds.
---@param fn the change, which returns its result or nil and a message
---@param opts whether a missing file is made from an empty board
---@return what the change returned
---@return why it failed
function Backend.__update<A>(
    self: Backend,
    fn: (doc: Doc) -> (A?, string?),
    opts: { create: boolean? }?
): (A?, string?)
    local path = self.__opts.path
    local result, message, reason, detail = store.locked(
        path,
        self.__opts,
        function(): (A?, string?)
            local doc: Doc
            local read, why = self:__read()
            if read then
                doc = read
            elseif why == missing(path) and opts and opts.create then
                doc = {
                    name = self.__opts.name,
                    columns = {},
                    colors = {},
                    swimlanes = {},
                    cards = {},
                }
            else
                return nil, why
            end
            local value, problem = fn(doc)
            if value == nil then
                return nil, problem
            end
            local ok, err, why_reason, why_detail = store.write(path, encode(doc), self.__opts)
            if not ok then
                return nil, core.file_refusal(why_reason, err, why_detail)
            end
            return value, nil
        end
    )
    if result == nil and reason then
        message = core.file_refusal(reason, message, detail)
    end
    return result, message
end

local function find_by_id<T>(list: { T & { id: string } }, id: string?): (T?, number?)
    for index, item in ipairs(list) do
        if item.id == id then
            return item, index
        end
    end
    return nil, nil
end

local function column_named(doc: Doc, name: string): Column?
    for _, column in ipairs(doc.columns) do
        if column.name:lower() == name:lower() then
            return column
        end
    end
    return nil
end

local function color_valued(doc: Doc, value: string): Color?
    for _, color in ipairs(doc.colors) do
        if color.value == value then
            return color
        end
    end
    return nil
end

local function live(claim: Claim?): Claim?
    if claim == nil or claim.expires_at <= store.stamp() then
        return nil
    end
    return claim
end

local function epic_of(card: CardRow): string?
    for _, held in ipairs(card.links or {}) do
        if held.kind == core.LinkKind.PARENT then
            return held.target_id
        end
    end
    return nil
end

local function child_index(doc: Doc): { [string]: { CardRow } }
    local index: { [string]: { CardRow } } = {}
    for _, other in ipairs(doc.cards) do
        local epic = epic_of(other)
        if epic then
            index[epic] = index[epic] or {}
            table.insert(index[epic], other)
        end
    end
    return index
end

local function child_counts(
    doc: Doc,
    card: CardRow,
    index: { [string]: { CardRow } }?
): core.Children?
    local children = (index or child_index(doc))[card.id] or {}
    if #children == 0 and card.kind ~= core.Kind.EPIC then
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

local function lane_rank(doc: Doc, card: CardRow): number
    local _, index = find_by_id(doc.swimlanes, card.swimlane_id)
    return index or #doc.swimlanes + 1
end

local function lane_name(doc: Doc, card: CardRow): string?
    if #doc.swimlanes < 2 then
        return nil
    end
    local lane = find_by_id(doc.swimlanes, card.swimlane_id)
    return lane and lane.name
end

local function lane_named(doc: Doc, name: string): Lane?
    for _, lane in ipairs(doc.swimlanes) do
        if lane.name:lower() == name:lower() then
            return lane
        end
    end
    return nil
end

local function last_holder(card: CardRow): string?
    local last: string?
    for _, comment in ipairs(card.comments or {}) do
        last = core.claim_name(comment.body) or last
    end
    return last
end

local function card_view(doc: Doc, card: CardRow, index: { [string]: { CardRow } }?): core.Card
    local color = card.color_id and find_by_id(doc.colors, card.color_id)
    local column = find_by_id(doc.columns, card.column_id)
    local claim = live(card.claim)
    return {
        epic = child_counts(doc, card, index),
        parent = epic_of(card),
        due = card.due,
        kind = card.kind == core.Kind.EPIC and core.Kind.EPIC or core.Kind.TASK,
        id = card.id,
        name = card.name,
        column = column and column.name or "?",
        lane = lane_name(doc, card),
        done = column ~= nil and column.is_done == true,
        size = core.size(color and color.label),
        color = color and color.value or nil,
        labels = card.labels or {},
        description = card.description,
        checks = card.checks or {},
        allow = core.names(card.allow),
        tests = core.names(card.tests),
        files = core.names(card.files),
        outcomes = card.outcomes or {},
        claimant = claim and claim.claimant or nil,
        last_holder = last_holder(card),
        claim_fence = claim and claim.fence or nil,
    }
end

local function ordered(doc: Doc): { CardRow }
    local sorted: { CardRow } = {}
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

local function fenced(card: CardRow, fence: number?): (boolean?, string?)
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
    return true, nil
end

local function card_of(doc: Doc, id: string, fence: number?): (CardRow?, string?)
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local ok, message = fenced(card, fence)
    if not ok then
        return nil, message
    end
    return card, nil
end

function Backend.cards(self: Backend, _opts: core.CardsOpts?): ({ core.Card }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local cards: { core.Card } = {}
    local index = child_index(doc)
    for _, card in ipairs(ordered(doc)) do
        cards[#cards + 1] = card_view(doc, card, index)
    end
    return cards, nil
end

function Backend.card(self: Backend, id: string, _opts: core.CardOpts?): (core.Card?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    return card_view(doc, card), nil
end

function Backend.entered(self: Backend): ({ [string]: string }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local times: { [string]: string } = {}
    for _, card in ipairs(doc.cards) do
        times[card.id] = card.entered_at
    end
    return times, nil
end

local function blockers(card: CardRow): { string }
    local found: { string } = {}
    for _, held in ipairs(card.links or {}) do
        if held.kind == core.LinkKind.BLOCKED_BY then
            found[#found + 1] = held.target_id
        end
    end
    return found
end

local function depends_on(
    doc: Doc,
    from: string,
    goal: string,
    seen: { [string]: boolean }
): boolean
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

local function is_blocked(
    doc: Doc,
    card: CardRow,
    release_column: string,
    except: string?
): (boolean, string?)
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
    return false, nil
end

---Report whether a card outside Done blocks a card.
---A blocker the board no longer holds does not.
---@param id the card id
---@param except the id of a blocker to leave out, none when unset
---@return whether an open card blocks it, nil when it failed
---@return the open blocker's id, or the message when it failed
function Backend.blocked(self: Backend, id: string, except: string?): (boolean?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card
    card, message = card_of(doc, id)
    if not card then
        return nil, message
    end
    return is_blocked(doc, card, (self.stages or core.stages()).release, except)
end

function Backend.link(self: Backend, id: string, kind: string, other: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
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
        if kind == core.LinkKind.PARENT then
            local current = epic_of(card)
            if current == target.id then
                return true, nil
            end
            if target.kind ~= core.Kind.EPIC then
                return nil,
                    "Card "
                        .. target.id:sub(1, core.MIN_PREFIX)
                        .. " is not an epic. Make it one with `dev board epic "
                        .. target.id:sub(1, core.MIN_PREFIX)
                        .. "`."
            end
            if current then
                return nil, "The card already has an epic."
            end
            local step: CardRow? = target
            local seen: { [string]: boolean } = {}
            while step and not seen[step.id] do
                if step == card then
                    return nil,
                        "The link would make a cycle of epics between " .. card.id:sub(
                            1,
                            core.MIN_PREFIX
                        ) .. " and " .. target.id:sub(1, core.MIN_PREFIX) .. "."
                end
                seen[step.id] = true
                local up = epic_of(step)
                step = up and find_by_id(doc.cards, up)
            end
        end
        local holder, held_kind, held_target = card, kind, target
        if kind == core.LinkKind.BLOCKS then
            holder, held_kind, held_target = target, core.LinkKind.BLOCKED_BY, card
        end
        if
            held_kind == core.LinkKind.BLOCKED_BY
            and depends_on(doc, held_target.id, holder.id, {})
        then
            return nil, "The link would make the cards wait on each other."
        end
        local links = holder.links or {}
        holder.links = links
        for _, existing in ipairs(links) do
            if existing.kind == held_kind and existing.target_id == held_target.id then
                return true, nil
            end
        end
        links[#links + 1] = {
            id = store.id(),
            kind = held_kind,
            target_id = held_target.id,
            created_at = store.stamp(),
        }
        return true, nil
    end)
end

local function remove_link(holder: CardRow, kind: string, target_id: string): boolean
    local links = holder.links or {}
    for index, held in ipairs(links) do
        if held.kind == kind and held.target_id == target_id then
            table.remove(links, index)
            return true
        end
    end
    return false
end

function Backend.download(
    self: Backend,
    _id: string,
    _attachment: string,
    _path: string
): (boolean?, string?)
    return nil, NO_ATTACHMENTS
end

function Backend.attachments(self: Backend, _id: string): ({ core.Attachment }?, string?)
    return nil, NO_ATTACHMENTS
end

function Backend.questions(self: Backend): ({ core.OpenQuestion }?, string?)
    return nil, NO_QUESTIONS
end

function Backend.attach(self: Backend, _id: string, _path: string): (core.Attachment?, string?)
    return nil, NO_ATTACHMENTS
end

function Backend.replace(
    self: Backend,
    _id: string,
    _attachment: string,
    _path: string
): (core.Attachment?, string?)
    return nil, NO_ATTACHMENTS
end

function Backend.detach(self: Backend, _id: string, _attachment: string): (boolean?, string?)
    return nil, NO_ATTACHMENTS
end

function Backend.unlink(self: Backend, id: string, kind: string, other: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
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
        if kind == core.LinkKind.BLOCKS then
            holder, held_kind, held_target = target, core.LinkKind.BLOCKED_BY, card
        end
        local removed = remove_link(holder, held_kind, held_target.id)
        if not removed and kind == core.LinkKind.RELATED then
            removed = remove_link(target, kind, card.id)
        end
        if not removed then
            return nil, "The card holds no " .. kind .. " link to " .. other .. "."
        end
        return true, nil
    end)
end

function Backend.links(self: Backend, id: string): ({ core.Link }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local found: { core.Link } = {}
    local seen: { [string]: boolean } = {}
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
    return found, nil
end

function Backend.family(self: Backend, id: string): (core.Family?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local epic_id = epic_of(card)
    local epic = epic_id and find_by_id(doc.cards, epic_id)
    local counts = child_counts(doc, card)
    if counts and counts.total > 0 then
        local items: { core.Child } = {}
        for _, child in ipairs(child_index(doc)[card.id] or {}) do
            local column = find_by_id(doc.columns, child.column_id)
            items[#items + 1] = {
                id = child.id,
                name = child.name,
                column = column and column.name or nil,
                done = column ~= nil and column.is_done == true,
            }
        end
        counts.items = items
    end
    return {
        parent = if epic then { id = epic.id, name = epic.name } else nil,
        children = if counts and counts.total > 0 then counts else nil,
        epic = counts ~= nil,
    },
        nil
end

function Backend.needs_human(self: Backend): ({ core.HumanCard }?, ({ string } | string)?)
    return {}, {}
end

function Backend.wait(
    self: Backend,
    _after: string?,
    _kinds: { string }?,
    _timeout: number?
): (core.Events?, string?, string?, boolean?)
    return nil, "A local board has nothing to wait on.", nil, nil
end

---Say why a call failed, which a local board never does.
---@param _message the message of the failed call
---@return always nil
function Backend.failure(self: Backend, _message: string?): core.TransportFailure?
    return nil
end

function Backend.boards(self: Backend): ({ string }?, string?)
    return { self.__opts.name }, nil
end

function Backend.limits(self: Backend, name: string?): (core.Limits?, string?)
    if name and name ~= self.__opts.name then
        return nil, "A local board knows only its own limits, so " .. name .. " is not reachable."
    end
    return { columns = {}, units = {}, groups = {} }, nil
end

function Backend.columns(self: Backend, name: string?): ({ core.ColumnRow }?, string?)
    if name and name ~= self.__opts.name then
        return nil, "A local board knows only its own columns, so " .. name .. " is not reachable."
    end
    local doc, message = self:read()
    if not doc then
        return nil, message
    end
    local rows: { core.ColumnRow } = {}
    for _, column in ipairs(doc.columns) do
        rows[#rows + 1] = { name = column.name, is_done = column.is_done }
    end
    return rows, nil
end

function Backend.gate_column(self: core.Receiver): string?
    local doc: Doc? = self:__read()
    if not doc then
        return nil
    end
    for _, column in ipairs(doc.columns) do
        if column.gate_pending == true then
            return column.name
        end
    end
    return nil
end

function Backend.other_board(self: Backend, name: string): (core.Backend?, string?)
    return nil, "A local board links only its own cards, so " .. name .. " is not reachable."
end

function Backend.move_to_board(
    self: Backend,
    _id: string,
    name: string,
    _column: string,
    _opts: core.MoveOpts?
): (boolean?, string?, core.CrossMoveReason?, string?)
    return nil,
        "A local board cannot move a card to " .. name .. ". Moving between boards needs Pomb.",
        nil,
        nil
end

function Backend.limit_groups(self: Backend): ({ core.LimitGroupRow } | false | nil, string?)
    return false, nil
end

function Backend.limit_mode(self: Backend): (string?, string?)
    return core.LimitMode.REFUSE, nil
end

function Backend.set_limit_mode(self: Backend, _mode: string): (boolean?, string?)
    return nil, "A local board has no limit mode to set."
end

function Backend.set_limit_group(
    self: Backend,
    _names: { string },
    _limit: number
): (boolean?, string?)
    return nil, "A local board has no limit group to set."
end

function Backend.narrow_limit_group(
    self: Backend,
    _id: string,
    _names: { string },
    _limit: number
): (boolean?, string?)
    return true, nil
end

function Backend.set_column(
    self: Backend,
    _name: string,
    _fields: { [string]: boolean }
): (boolean?, string?)
    return nil, "A local board has no column flags to set."
end

function Backend.add_checks_field(self: Backend): (boolean?, string?)
    return true, nil
end

function Backend.add_card_field(self: Backend, _name: string): (boolean?, string?)
    return true, nil
end

function Backend.add_highlights(
    self: Backend,
    _wanted: { core.Highlight }
): ({ string } | false | nil, string?)
    return false, nil
end

function Backend.add_roles(self: Backend): (({ string } | false)?, string?, string?)
    return false, nil, nil
end

function Backend.add_seats(
    self: Backend,
    _names: { string }
): ({ string } | false | nil, string?, string?)
    return {}, nil, nil
end

function Backend.board_seats(
    self: Backend
): ({ { name: string, role: string? } }?, string?, number?)
    return {}, nil, nil
end

function Backend.seats(self: core.Receiver, id: string): ({ core.Seat }?, string?)
    local board: Backend = self
    local doc, message = board:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, `The board has no card {id}.`
    end
    local seats: { core.Seat } = {}
    for _, seat in ipairs(card.seats or {}) do
        seats[#seats + 1] = {
            name = seat.name,
            holder = seat.holder,
            role = seat.role,
            verdict = seat.verdict,
            revision = seat.revision,
        }
    end
    return seats, nil
end

function Backend.seat_verdict(
    self: core.Receiver,
    id: string,
    seat: string,
    name: string,
    verdict: string,
    revision: string
): (boolean?, string?, core.SeatReason?)
    local board: Backend = self
    local done, message = board:__update(function(doc: Doc): (boolean?, string?)
        local card = find_by_id(doc.cards, id)
        if not card then
            return nil, `The board has no card {id}.`
        end
        local seats = card.seats or {}
        local answered: core.Seat = {
            name = seat,
            holder = name,
            role = SEAT_ROLE,
            verdict = verdict,
            revision = revision,
        }
        local place = #seats + 1
        for index, found in ipairs(seats) do
            if found.name == seat then
                place = index
                answered.role = found.role
            end
        end
        seats[place] = answered
        card.seats = seats
        return true, nil
    end)
    return done, message, nil
end

function Backend.reset_seat(
    self: core.Receiver,
    id: string,
    seat: string
): (boolean?, string?, string?, core.Seat?)
    local board: Backend = self
    local previous: core.Seat?
    local done, message = board:__update(function(doc: Doc): (boolean?, string?)
        local card = find_by_id(doc.cards, id)
        if not card then
            return nil, `The board has no card {id}.`
        end
        local kept: { core.Seat } = {}
        for _, found in ipairs(card.seats or {}) do
            if found.name == seat then
                previous = found
            else
                kept[#kept + 1] = found
            end
        end
        kept[#kept + 1] = { name = seat, role = SEAT_ROLE }
        card.seats = kept
        return true, nil
    end)
    return done, message, nil, previous
end

function Backend.has_field(self: Backend, _key: string): (boolean?, string?)
    return true, nil
end

function Backend.done_columns(self: Backend): ({ string }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local names: { string } = {}
    for _, column in ipairs(doc.columns) do
        if column.is_done == true then
            names[#names + 1] = column.name
        end
    end
    return names, nil
end

function Backend.lanes(self: Backend): ({ string }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local names: { string } = {}
    if #doc.swimlanes > 1 then
        for _, lane in ipairs(doc.swimlanes) do
            names[#names + 1] = lane.name
        end
    end
    return names, nil
end

---@param column the column's name
---@param opts the options `next` was given
function Backend.next(self: Backend, column: string, opts: core.NextOpts?): (core.Card?, string?)
    local label = opts and opts.label
    local lane = opts and opts.lane
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local target = column_named(doc, column)
    if not target then
        return nil, "The board has no " .. column .. " column. Run `dev board init`."
    end
    local best: core.Card?
    local best_rank: core.Rank?
    for _, card in ipairs(ordered(doc)) do
        if
            card.column_id == target.id
            and not live(card.claim)
            and not is_blocked(doc, card, (self.stages or core.stages()).release)
        then
            local view = card_view(doc, card)
            if
                not core.labelled(view, core.NEEDS_HUMAN)
                and not core.labelled(view, core.RUN)
                and not core.is_turn_card(view)
                and (not label or core.labelled(view, label))
                and (not lane or lane_name(doc, card) == lane)
                and core.open_children(view.epic) == 0
                and core.fits(view, opts and opts.max_size)
            then
                local rank: core.Rank?
                local rank_of = opts and opts.tier
                if rank_of then
                    local why
                    rank, why = rank_of(view)
                    if why then
                        return nil, why
                    end
                    if not rank or not core.ranks_first(rank, best_rank) then
                        continue
                    end
                end
                if column == (self.stages or core.stages()).ready then
                    local comments, why = self:comments(card.id)
                    if not comments then
                        return nil, why
                    end
                    if core.open_question(comments) then
                        continue
                    end
                end
                if not rank or rank.tier == core.TIER_TRUNK_BLOCKER then
                    return view, nil
                end
                best, best_rank = view, rank
            end
        end
    end
    return best, nil
end

local function outcome_rows(names: { string }?): { core.Outcome }
    local rows: { core.Outcome } = {}
    for index, name in ipairs(names or {}) do
        rows[index] = { id = store.id(), name = name, done = false }
    end
    return rows
end

local function open_named(doc: Doc, name: string): CardRow?
    for _, open in ipairs(doc.cards) do
        local held = find_by_id(doc.columns, open.column_id)
        if open.name == name and not (held and held.is_done) then
            return open
        end
    end
    return nil
end

function Backend.add(
    self: Backend,
    name: string,
    column: string,
    opts: (core.AddOpts & { labels: { string }? })?
): (core.Card?, string?, boolean?)
    local existed = false
    local added, message = self:__update(function(doc: Doc): (core.Card?, string?)
        local found = opts and opts.once and open_named(doc, name)
        if found then
            existed = true
            return card_view(doc, found), nil
        end
        local target = column_named(doc, column)
        if not target then
            return nil, "The board has no " .. column .. " column. Run `dev board init`."
        end
        local lane: Lane?
        if opts and opts.lane then
            lane = lane_named(doc, opts.lane)
            if not lane then
                return nil, "The board has no " .. opts.lane .. " lane."
            end
        end
        local color_id: string?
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
            and table.find(opts.labels, core.RUN) ~= nil
            and name:sub(1, #core.RUN_NAME) == core.RUN_NAME
        then
            for _, open in ipairs(doc.cards) do
                local held = find_by_id(doc.columns, open.column_id)
                if
                    open.name == name
                    and core.labelled(card_view(doc, open), core.RUN)
                    and not (held and held.is_done)
                then
                    return nil,
                        string.format(
                            "The name %s already has the run card %s. "
                                .. "Close it with `dev board session --end` first.",
                            name,
                            open.id:sub(1, core.MIN_PREFIX)
                        )
                end
            end
        end
        local now = store.stamp()
        local card: CardRow = {
            id = store.id(),
            name = name,
            description = opts and opts.description or nil,
            column_id = target.id,
            swimlane_id = lane and lane.id or nil,
            color_id = color_id,
            kind = opts and opts.epic and core.Kind.EPIC or core.Kind.TASK,
            labels = opts and opts.labels or {},
            checks = opts and opts.checks or {},
            outcomes = outcome_rows(opts and opts.outcomes),
            comments = {},
            created_at = now,
            entered_at = now,
        }
        doc.cards[#doc.cards + 1] = card
        return card_view(doc, card), nil
    end)
    return added, message, existed or nil
end

function Backend.note(
    self: Backend,
    id: string,
    body: string,
    fence: number?,
    opts: core.NoteOpts?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local comments = card.comments or {}
        card.comments = comments
        comments[#comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = body,
            kind = opts and opts.kind or COMMENT_KIND,
            author = opts and opts.author,
        }
        return true, nil
    end)
end

function Backend.escalate(
    self: Backend,
    id: string,
    tier: string,
    reason: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end

        -- The labels are keyed by tier name, and any string may name a tier they lack
        local target = (core.BLOCKED_LABELS :: { [string]: string })[tier]
        if not target then
            return nil, "No escalation tier " .. tostring(tier) .. "."
        end
        local labels: { string } = {}
        for _, label in ipairs(card.labels or {}) do
            if label ~= core.NEEDS_PLANNER and label ~= target then
                labels[#labels + 1] = label
            end
        end
        labels[#labels + 1] = target
        card.labels = labels
        local comments = card.comments or {}
        card.comments = comments
        comments[#comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = reason,
            kind = core.NoteKind.BLOCKED,
        }
        return true, nil
    end)
end

function Backend.ask(
    self: Backend,
    _id: string,
    _question: core.Ask,
    _fence: number?
): (boolean?, string?)
    return nil, "A local board holds no structured questions. Use `dev board note` instead."
end

function Backend.log_time(
    self: Backend,
    _id: string,
    _minutes: number,
    _role: string,
    _note: string?
): (boolean?, string?)
    return nil, "A local board holds no time entries. Log time on a Pomb board."
end

function Backend.time_entries(
    self: Backend,
    _day: string
): ({ { minutes: number, role: string? } }?, string?)
    return nil, "A local board holds no time entries. Read them on a Pomb board."
end

function Backend.answer(
    self: Backend,
    id: string,
    answer: { choice: number?, other: string? },
    quote: string?,
    fence: number?,
    question: string?,
    _seen: string?
): ({ core.AnswerReceipt }?, string?)
    if question then
        return nil, "A local board holds no structured questions to pick from."
    end
    local written, why = self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local labels: { string } = {}
        for _, label in ipairs(card.labels or {}) do
            if label ~= core.NEEDS_HUMAN then
                labels[#labels + 1] = label
            end
        end
        card.labels = labels
        local how = if answer.choice then `choice {answer.choice}` else `other: {answer.other}`
        local comments = card.comments or {}
        card.comments = comments
        comments[#comments + 1] = {
            id = store.id(),
            who = COMMENT_ACTOR,
            at = store.stamp(),
            body = `Owner's answer: {how}, quote: {quote}`,
            kind = core.NoteKind.DECISION,
        }
        return true, nil
    end)
    if not written then
        return nil, why
    end
    return {}, nil
end

function Backend.history(self: Backend, _id: string): ({ core.HistoryEvent }?, string?)
    return nil, "A local board keeps no history."
end

function Backend.dwell(self: Backend): ({ core.Dwell }?, string?)
    return nil, "A local board keeps no history."
end

function Backend.comments(self: Backend, id: string): ({ core.Comment }?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local found: { core.Comment } = {}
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
    return found, nil
end

local function own_comment(doc: Doc, id: string, comment: string): (Owned?, string?)
    local card = find_by_id(doc.cards, id)
    if not card then
        return nil, "The board has no card " .. id .. "."
    end
    local comments = card.comments or {}
    local found, index = find_by_id(comments, comment)
    if not found or not index then
        return nil, "The card has no comment " .. comment .. "."
    end
    if found.who ~= COMMENT_ACTOR then
        return nil, NOT_YOURS
    end
    return { comments = comments, comment = found, index = index }, nil
end

function Backend.edit_note(
    self: Backend,
    id: string,
    comment: string,
    body: string
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local owned, message = own_comment(doc, id, comment)
        if not owned then
            return nil, message
        end
        owned.comment.body = body
        return true, nil
    end)
end

function Backend.delete_note(self: Backend, id: string, comment: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local owned, message = own_comment(doc, id, comment)
        if not owned then
            return nil, message
        end
        table.remove(owned.comments, owned.index)
        return true, nil
    end)
end

function Backend.move(
    self: Backend,
    id: string,
    column: string,
    opts: core.MoveOpts?
): (boolean?, string?, core.MoveReason?)
    local options: core.MoveOpts = opts or {}
    local position = options.position or 0
    local reason: core.MoveReason?
    local done, why = self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, options.fence)
        if not card then
            return nil, message
        end
        local target = column_named(doc, column)
        if not target then
            reason = core.MoveReason.NO_COLUMN
            return nil, nil
        end
        local lane: Lane?
        if options.lane then
            lane = lane_named(doc, options.lane)
            if not lane then
                reason = core.MoveReason.NO_LANE
                return nil, nil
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
        return true, nil
    end)
    return done, why, reason
end

function Backend.set_size(
    self: Backend,
    id: string,
    color: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local found = color_valued(doc, color)
        if not found then
            return nil, "The board has no " .. color .. " colour. Run `dev board init`."
        end
        card.color_id = found.id
        return true, nil
    end)
end

function Backend.set_due(
    self: Backend,
    id: string,
    date: string?,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.due = date
        return true, nil
    end)
end

function Backend.make_epic(self: Backend, id: string, fence: number?): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        if card.kind == core.Kind.EPIC then
            return nil, "The card is already an epic."
        end
        card.kind = core.Kind.EPIC
        return true, nil
    end)
end

function Backend.set_description(
    self: Backend,
    id: string,
    text: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.description = text
        return true, nil
    end)
end

function Backend.set_name(
    self: Backend,
    id: string,
    name: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.name = name
        return true, nil
    end)
end

function Backend.set_checks(
    self: Backend,
    id: string,
    runs: { string },
    fence: number?
): (boolean?, string?)
    return self:set_field(id, core.CHECKS_FIELD, runs, fence)
end

function Backend.set_field(
    self: Backend,
    id: string,
    key: string,
    value: core.FieldValue,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end

        -- A card holds custom fields beyond the declared keys, which the key names
        local written = card :: Fields
        written[key] = if value ~= json.null then value else nil
        return true, nil
    end)
end

function Backend.set_labels(
    self: Backend,
    id: string,
    labels: { string },
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        card.labels = labels
        return true, nil
    end)
end

function Backend.add_outcome(
    self: Backend,
    id: string,
    text: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local outcomes = card.outcomes or {}
        card.outcomes = outcomes
        outcomes[#outcomes + 1] = { id = store.id(), name = text, done = false }
        return true, nil
    end)
end

function Backend.set_outcome(
    self: Backend,
    id: string,
    outcome: string,
    fields: core.OutcomeFields,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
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
        return true, nil
    end)
end

function Backend.delete_outcome(
    self: Backend,
    id: string,
    outcome: string,
    fence: number?
): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card, message = card_of(doc, id, fence)
        if not card then
            return nil, message
        end
        local outcomes = card.outcomes or {}
        for i, row in ipairs(outcomes) do
            if row.id == outcome then
                table.remove(outcomes, i)
                return true, nil
            end
        end
        return nil, "The card has no outcome " .. outcome .. "."
    end)
end

function Backend.claim(
    self: Backend,
    id: string,
    claimant: string,
    opts: core.ClaimOpts
): (number?, string?)
    return self:__update(function(doc: Doc): (number?, string?)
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
        if not held and not opts.lease then
            local seats = card.seats or {}
            for _, name in ipairs(review.SEATS) do
                local present = false
                for _, seat in ipairs(seats) do
                    present = present or seat.name == name
                end
                if not present then
                    seats[#seats + 1] = { name = name, role = SEAT_ROLE }
                end
            end
            card.seats = seats
        end
        card.last_fence = taken
        card.claim = {
            claimant = claimant,
            fence = taken,
            expires_at = store.stamp(store.now() + seconds),
        }
        return taken, nil
    end)
end

function Backend.release(
    self: Backend,
    id: string,
    fence: number?,
    expected: string?
): (boolean?, string?, core.ReleaseReason?, string?)
    local reason: core.ReleaseReason?
    local changed: string?
    local done, why = self:__update(function(doc: Doc): (boolean?, string?)
        local card = find_by_id(doc.cards, id)
        if not card then
            reason = core.ReleaseReason.NO_CARD
            return nil, nil
        end
        local held = card.claim
        if not held or (fence and held.fence ~= fence) then
            reason = core.ReleaseReason.NOT_HELD
            return nil, nil
        end
        if expected and held.claimant ~= expected then
            changed = "Card "
                .. id
                .. " is held by "
                .. held.claimant
                .. " now, not by "
                .. expected
                .. ". Nothing was released."
            return nil, nil
        end
        card.claim = nil
        return true, nil
    end)
    return done, why or changed, reason, reason and id
end

function Backend.keepalive(
    self: Backend,
    _id: string,
    _fence: number,
    _ticks: number,
    _state: string,
    _name: string
): (number?, string?)
    return 0, nil
end

function Backend.find(self: Backend): (boolean?, string?)
    local doc, message = self:__read()
    if doc then
        return true, nil
    end
    if message == missing(self.__opts.path) then
        return false, nil
    end
    return nil, message
end

function Backend.create(self: Backend): (boolean?, string?)
    local made, message = self:__update(function(doc: Doc): (boolean?, string?)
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
        return true, nil
    end, { create = true })
    return made, message
end

function Backend.read(self: Backend): (core.LayoutState?, string?)
    local doc, message = self:__read()
    if not doc then
        return nil, message
    end
    local columns: { core.LayoutColumn } = {}
    local colors: { core.LayoutColor } = {}
    local cards: { { id: string, name: string, color_id: string? } } = {}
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
            label = color.label or "",
            description = color.description or "",
            is_default = color.is_default == true,
            enabled = color.enabled ~= false,
        }
    end
    for _, card in ipairs(doc.cards) do
        cards[#cards + 1] = { id = card.id, name = card.name, color_id = card.color_id }
    end
    local lanes: { string } = {}
    for _, lane in ipairs(doc.swimlanes) do
        lanes[#lanes + 1] = lane.name
    end
    local card_fields: { [string]: boolean } = {}
    for _, name in ipairs(core.CARD_FIELDS) do
        card_fields[name] = true
    end
    return {
        columns = columns,
        colors = colors,
        cards = cards,
        has_checks = true,
        card_fields = card_fields,
        lanes = lanes,
    },
        nil
end

function Backend.add_lane(self: Backend, name: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        doc.swimlanes[#doc.swimlanes + 1] = { id = store.id(), name = name }
        return true, nil
    end)
end

function Backend.add_column(self: Backend, name: string, is_done: boolean): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        doc.columns[#doc.columns + 1] = { id = store.id(), name = name, is_done = is_done }
        return true, nil
    end)
end

function Backend.rename_column(self: Backend, id: string, name: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local column = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        column.name = name
        return true, nil
    end)
end

function Backend.move_column(self: Backend, id: string, position: number): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local column, index = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        table.remove(doc.columns, index)
        table.insert(doc.columns, math.min(position + 1, #doc.columns + 1), column)
        return true, nil
    end)
end

function Backend.mark_done(self: Backend, id: string): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local column = find_by_id(doc.columns, id)
        if not column then
            return nil, "The board has no column " .. id .. "."
        end
        for _, other in ipairs(doc.columns) do
            other.is_done = other.id == id
        end
        return true, nil
    end)
end

function Backend.mark_blocked(self: Backend, _id: string): (boolean?, string?, boolean?)
    return true, nil, false
end

function Backend.set_stage(
    self: Backend,
    _id: string,
    _stage: string
): (boolean?, string?, boolean?)
    return true, nil, false
end

function Backend.lock_outcomes(self: Backend, _id: string): (boolean?, string?, boolean?)
    return true, nil, false
end

function Backend.set_color(self: Backend, id: string, fields: core.ColorFields): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local color = find_by_id(doc.colors, id)
        if not color then
            return nil, "The board has no colour " .. id .. "."
        end
        if fields.is_default then
            for _, other in ipairs(doc.colors) do
                other.is_default = false
            end
        end

        -- The given fields are written under their own names, which pairs needs as a map
        local changes = fields :: Fields

        -- A colour holds the field each key names
        local written = color :: Fields
        for key, value in pairs(changes) do
            written[key] = value
        end
        return true, nil
    end)
end

function Backend.set_card(self: Backend, id: string, fields: core.CardFields): (boolean?, string?)
    return self:__update(function(doc: Doc): (boolean?, string?)
        local card = find_by_id(doc.cards, id)
        if not card then
            return nil, "The board has no card " .. id .. "."
        end

        -- The given fields are written under their own names, which pairs needs as a map
        local changes = fields :: Fields

        -- A card holds the field each key names
        local written = card :: Fields
        for key, value in pairs(changes) do
            written[key] = value
        end
        return true, nil
    end)
end

return M
