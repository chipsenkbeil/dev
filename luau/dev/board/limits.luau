--!strict
local core = require("@dev/board/core")

---The in-flight limits Pomb holds, and the refusal an agent gets at one.
local M = {
    ---the prefix of a refusal Pomb makes at a limit
    REFUSED = "Pomb refused the move: ",
    ---the unit of a column limit that counts cards
    COUNT = "count",
    ---the unit of a column limit that counts estimated hours, not cards
    HOURS = "hours",
}

export type Group = {
    ---the column names the group spans, in board order
    columns: { string },
    ---how many cards the columns hold together at most
    limit: number,
    ---how many cards the columns hold now, nil when Pomb does not say
    count: number?,
}

export type Limits = {
    ---column name -> its own limit
    columns: { [string]: number },
    ---column name -> what its limit counts, `count` or `hours`
    units: { [string]: string },
    ---the limit groups
    groups: { Group },
    ---the board's limit mode, `refuse` or `warn`, nil on a local board
    mode: string?,
}

local function short(cards: { core.Card }): string
    local ids: { string } = {}
    for _, card in ipairs(cards) do
        ids[#ids + 1] = card.id:sub(1, core.MIN_PREFIX)
    end
    return table.concat(ids, ", ")
end

local function spoken(names: { string }): string
    if #names == 1 then
        return names[1]
    end
    return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end

local function holding(cards: { core.Card }, card: core.Card, columns: { string }): { core.Card }
    local inside: { [string]: boolean } = {}
    for _, name in ipairs(columns) do
        inside[name] = true
    end
    local held: { core.Card } = {}
    for _, other in ipairs(cards) do
        if
            other.id ~= card.id
            and other.kind ~= core.Kind.EPIC
            and not core.labelled(other, core.RUN)
            and inside[other.column]
        then
            held[#held + 1] = other
        end
    end
    return held
end

local function another_blocker(cards: { core.Card }, card: core.Card, limits: Limits): boolean
    local columns: { string } = {}
    for _, group in ipairs(limits.groups) do
        for _, name in ipairs(group.columns) do
            columns[#columns + 1] = name
        end
    end
    for _, other in ipairs(holding(cards, card, columns)) do
        if core.labelled(other, core.TRUNK_BLOCKER) then
            return true
        end
    end
    return false
end

---Say why `card` may not enter `target`, when a Pomb limit forbids it. A card that carries the
---trunk-blocker label skips every limit while no other card in a limit group carries it.
---
---@param backend the board
---@param card the card the caller is about to move
---@param target the column it moves to
---@return the refusal naming the cards, or the read failure, nil when the move fits
function M.refusal(backend: core.Backend, card: core.Card, target: string): string?
    -- Note whether the card is a trunk-blocker, which skips the limits
    local blocker = core.labelled(card, core.TRUNK_BLOCKER)

    -- A limit that cannot be read must stop the move, since a guess could overfill a column, but
    -- never a trunk-blocker card
    local limits: Limits?, message: string? = backend:limits()
    if not limits then
        if blocker then
            return nil
        end
        return message
    end

    -- A column's own limit counts the cards already in it, so a card staying put is never refused
    local own = limits.columns[target]
    local counted = own ~= nil and limits.units[target] ~= M.HOURS and card.column ~= target

    -- A group limit applies only to a card coming from outside the group, because a move inside it
    -- adds nothing
    local entered: { Group } = {}
    for _, group in ipairs(limits.groups) do
        local entering, leaving = false, true
        for _, name in ipairs(group.columns) do
            entering = entering or name == target
            leaving = leaving and name ~= card.column
        end
        if entering and leaving then
            entered[#entered + 1] = group
        end
    end

    -- With no limit over the move there is nothing to count, so no card is read
    if not counted and #entered == 0 then
        return nil
    end

    -- Read only the columns a limit counts, and every group column for a trunk-blocker card
    local names: { string } = {}
    local wanted: { [string]: boolean } = {}
    local function want(name: string)
        if not wanted[name] then
            wanted[name] = true
            names[#names + 1] = name
        end
    end
    if counted then
        want(target)
    end
    for _, group in ipairs(if blocker then limits.groups else entered) do
        for _, name in ipairs(group.columns) do
            want(name)
        end
    end
    local cards: { core.Card } = {}
    local seen: { [string]: boolean } = {}
    for _, name in ipairs(names) do
        local page, why = backend:cards({ column = name })
        if not page then
            if blocker then
                return nil
            end
            return why
        end
        for _, other in ipairs(page) do
            if not seen[other.id] then
                seen[other.id] = true
                cards[#cards + 1] = other
            end
        end
    end

    -- Only the first trunk-blocker card skips the limits, a second one counts like any card
    if blocker and not another_blocker(cards, card, limits) then
        return nil
    end

    -- Refuse a card entering a column that already holds its limit
    if own and counted then
        local held = holding(cards, card, { target })
        if #held >= own then
            return string.format(
                "%s holds %d %s (%s), at its limit of %d. Land one first.",
                target,
                #held,
                if #held == 1 then "card" else "cards",
                short(held),
                own
            )
        end
    end

    -- Refuse a card entering a group that already holds its limit
    for _, group in ipairs(entered) do
        local held = holding(cards, card, group.columns)
        if #held >= group.limit then
            return string.format(
                "%d cards are in flight in %s (%s), at the limit of %d. Land one first.",
                #held,
                spoken(group.columns),
                short(held),
                group.limit
            )
        end
    end
    return nil
end

return M
