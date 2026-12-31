--!strict
local core = require("@dev/board/core")

---Follow `blocks` links across boards to the epic work a card holds up.
local M = {}

---How many `blocks` links `reaches` follows from the card it starts at.
M.MAX_DEPTH = 4

---Reads of cards and of lists of links, each kept so one walk reads none twice.
export type Reader = {
    ---read a card of this board or of another
    card: (self: Reader, board: string?, id: string) -> core.Card?,
    ---read the links of a card of this board or of another
    links: (self: Reader, board: string?, id: string) -> { core.Link }?,
}

---A card the walk reads the links of.
type Place = {
    ---the board of the card, nil for the board the walk started on
    board: string?,
    ---the card's full id
    id: string,
}

---Say what a card that the walk meets gives, nil when it gives no rank.
export type Judge = (board: string?, card: core.Card) -> number?

---Build the reader of one board.
---
---A card, a list of links or a board that cannot be read or opened reads as nil, which ends the
---branch of the walk that asked and fails nothing else.
---@param backend the board the walk starts on
---@return the reader
function M.reader(backend: core.Backend): Reader
    -- Hold what the walk has read, and which reads it has made, a miss included
    local homes: { [string]: core.Backend } = {}
    local cards: { [string]: core.Card } = {}
    local listed: { [string]: { core.Link } } = {}
    local asked: { [string]: boolean } = {}

    -- Open a board once, and treat one the token cannot open as none
    local function home_of(board: string?): core.Backend?
        if board == nil then
            return backend
        end
        local key = `home:{board}`
        if not asked[key] then
            asked[key] = true
            local opened = backend:other_board(board)
            if opened and opened:find() == true then
                homes[board] = opened
            end
        end
        return homes[board]
    end

    -- Name a card by its board and id
    local function key_of(board: string?, id: string): string
        return `{board or ""}:{id}`
    end

    -- Read a card and its links once each, whatever board they sit on
    local reader: Reader = {} :: Reader
    reader.card = function(_: Reader, board: string?, id: string): core.Card?
        local key = `card:{key_of(board, id)}`
        if not asked[key] then
            asked[key] = true
            local home = home_of(board)
            cards[key] = if home then home:card(id) else nil
        end
        return cards[key]
    end
    reader.links = function(_: Reader, board: string?, id: string): { core.Link }?
        local key = `links:{key_of(board, id)}`
        if not asked[key] then
            asked[key] = true
            local home = home_of(board)
            listed[key] = if home then home:links(id) else nil
        end
        return listed[key]
    end
    return reader
end

---Find the best rank among the epic work a card holds up.
---
---The walk follows `blocks` links through cards on any board, at most `MAX_DEPTH` links deep, so a
---card that is the target of the last allowed link is judged but not followed. It judges each card
---it meets, visits none twice, and stops at a card that is done. A card whose read failed ends its
---branch. A card is met at the fewest links from the start.
---@param reader the reads to use
---@param card the id of the card to start at, on the reader's own board
---@param judge what each card met gives
---@return the lowest rank any card met gives, nil when none gives one
function M.reaches(reader: Reader, card: string, judge: Judge): number?
    local best: number? = nil
    local visited: { [string]: boolean } = { [`:{card}`] = true }
    local level: { Place } = { { board = nil, id = card } }

    -- Read one level of links at a time, so a card is met at the fewest links from the start
    for _ = 1, M.MAX_DEPTH do
        local next_level: { Place } = {}
        for _, place in ipairs(level) do
            local links = reader:links(place.board, place.id)
            if not links then
                continue
            end
            for _, link in ipairs(links) do
                if link.kind ~= core.LinkKind.BLOCKS then
                    continue
                end
                local board = link.board or place.board
                local key = `{board or ""}:{link.id}`
                if visited[key] then
                    continue
                end
                visited[key] = true
                local held = reader:card(board, link.id)
                if not held or held.done then
                    continue
                end
                local rank = judge(board, held)
                if rank and (best == nil or rank < best) then
                    best = rank
                end
                next_level[#next_level + 1] = { board = board, id = link.id }
            end
        end
        level = next_level
    end
    return best
end

return M
