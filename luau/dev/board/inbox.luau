--!strict
local core = require("@dev/board/core")
local json = require("@dev/json")
local shape = require("@dev/shape")

---The cross-board owner inbox, the cards that wait on the owner.
local M = {}

type Doc = { read [string]: unknown }

export type Source = {
    ---read a JSON object, nil and the reason when Pomb would not give it
    object: (path: string) -> (Doc?, string?),
    ---read a JSON list of objects, nil when Pomb would not give it
    rows: (path: string) -> { Doc }?,
    ---read a card's comments, nil when Pomb would not give them
    comments: (id: string) -> { core.Comment }?,
    ---the page that opens a card on the host
    url: (id: string) -> string,
}

local HUMAN_QUERY = "/api/search?q=label:needs:human&limit=100"
local NO_EPIC = "-"

local function object(value: unknown): Doc?
    if type(value) ~= "table" then
        return nil
    end

    -- A table was proved by type(), and a string key reads nil or a value from any table
    return value :: Doc
end

local function present(value: unknown): unknown
    return json.present(value)
end

local function list(value: unknown): { Doc }
    local found: { Doc } = {}
    for _, item in ipairs(shape.items(value)) do
        local row = object(item)
        if row then
            found[#found + 1] = row
        end
    end
    return found
end

local function epic_name(task: Doc): string
    for _, key in ipairs({ "parent", "umbrella" }) do
        local epic = task[key]
        local named = object(epic)
        if named and present(named.name) then
            return tostring(named.name)
        end
        if type(epic) == "string" and epic ~= "" then
            return epic
        end
    end
    return NO_EPIC
end

local function blocked_count(source: Source, id: string): number
    local blocks = 0
    for _, held in ipairs(source.rows("/api/tasks/" .. id .. "/links") or {}) do
        if shape.text(held.kind) == "blocks" then
            blocks += 1
        end
    end
    return blocks
end

local function answer_state(source: Source, id: string): string
    local comments = source.comments(id)
    return if comments then core.answer_state(comments) else core.AnswerState.UNKNOWN
end

local function before(a: core.HumanCard, b: core.HumanCard): boolean
    if a.blocks ~= b.blocks then
        return a.blocks > b.blocks
    end
    if a.entered ~= b.entered then
        if a.entered == "" or b.entered == "" then
            return b.entered == ""
        end
        return a.entered < b.entered
    end
    return a.id < b.id
end

---List the cards labelled `needs:human` on every board the token sees.
---
---A card sorts by the cards it blocks, most first, then by column entry, oldest first, then by id.
---@param source how to read Pomb
---@return the cards, nil when the search failed
---@return the boards whose cards Pomb would not read, or the reason the search failed
function M.list(source: Source): ({ core.HumanCard }?, ({ string } | string)?)
    local hits: { Doc } = {}
    local cursor: string?
    repeat
        local page, message =
            source.object(HUMAN_QUERY .. (if cursor then "&cursor=" .. cursor else ""))
        if not page then
            return nil, message
        end
        for _, hit in ipairs(list(page.items)) do
            hits[#hits + 1] = hit
        end
        cursor = shape.text(present(page.next_cursor))
    until cursor == nil
    local cards: { core.HumanCard } = {}
    local unreadable: { string } = {}
    local seen: { [string]: boolean } = {}
    for _, hit in ipairs(hits) do
        local board_name = shape.text(present(hit.board_name)) or "?"
        local id = shape.text(hit.task_id)
        if id == nil then
            continue
        end
        local task = source.object("/api/tasks/" .. id)
        local row: core.HumanCard = {
            board = board_name,
            id = id,
            name = shape.text(hit.name) or "",
            epic = NO_EPIC,
            entered = "",
            blocks = blocked_count(source, id),
            link = source.url(id),
            state = answer_state(source, id),
        }
        if task then
            row.epic = epic_name(task)
            row.entered = shape.text(present(task.column_entered_at))
                or shape.text(present(task.created_at))
                or ""
        elseif not seen[board_name] then
            seen[board_name] = true
            unreadable[#unreadable + 1] = board_name
        end
        cards[#cards + 1] = row
    end
    table.sort(cards, before)
    table.sort(unreadable)
    return cards, unreadable
end

return M
