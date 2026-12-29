--!strict
local core = require("@dev/board/core")
local initboard = require("@dev/board/initboard")
local pomb = require("@dev/board/pomb")

local M = {}

type Patch = {
    ---the new name
    name: string?,
    ---whether the column counts as finished
    is_done: boolean?,
    ---whether the column holds the cards waiting on an answer
    is_blocked: boolean?,
    ---the stage the column holds
    stage: string?,
    ---whether the board refuses outcome changes in the column
    outcomes_locked: boolean?,
}

local function written(): (boolean?, string?)
    return true, nil
end

---Wrap a board in a layout that sends no write.
---
---Reads go to the board. A write answers as the real call does, and the columns it adds or
---changes show in the next read.
---@param backend the open Pomb board
---@return the board as a layout
function M.wrap(backend: pomb.Backend): core.Layout
    -- Hold the columns the run adds and what it changes in each column
    local source = (backend :: unknown) :: core.Layout
    local added: { core.LayoutColumn } = {}
    local patches: { [string]: Patch } = {}
    local function patch(id: string): Patch
        patches[id] = patches[id] or {}
        return patches[id]
    end
    local function apply(column: core.LayoutColumn)
        local found = patches[column.id]
        if found == nil then
            return
        end
        column.name = found.name or column.name
        column.stage = found.stage or column.stage
        if found.is_done ~= nil then
            column.is_done = found.is_done
        end
        if found.is_blocked ~= nil then
            column.is_blocked = found.is_blocked
        end
        if found.outcomes_locked ~= nil then
            column.outcomes_locked = found.outcomes_locked
        end
    end

    -- Build the layout that reads the board and answers each write
    local layout: core.Layout = {
        find = function()
            return source:find()
        end,
        failure = function(_: core.Layout, message: string?)
            return source:failure(message)
        end,
        board_seats = function()
            return source:board_seats()
        end,
        limit_groups = function()
            return source:limit_groups()
        end,
        limit_mode = function()
            return source:limit_mode()
        end,

        -- Read the board and lay what the run changed over it
        read = function()
            local state, message = source:read()
            if not state then
                return nil, message
            end
            for _, column in ipairs(state.columns) do
                apply(column)
            end
            for _, column in ipairs(added) do
                local copy = table.clone(column)
                apply(copy)
                table.insert(state.columns, copy)
            end
            return state, nil
        end,

        -- Remember a column the run adds, with the flags a new column has
        add_column = function(_: core.Layout, name: string, is_done: boolean)
            added[#added + 1] = {
                id = `added:{name}`,
                name = name,
                is_done = is_done,
                is_blocked = false,
                outcomes_locked = false,
            }
            return true, nil
        end,
        rename_column = function(_: core.Layout, id: string, name: string)
            patch(id).name = name
            return true, nil
        end,
        mark_done = function(_: core.Layout, id: string)
            patch(id).is_done = true
            return true, nil
        end,
        mark_blocked = function(_: core.Layout, id: string)
            patch(id).is_blocked = true
            return true, nil, true
        end,
        set_stage = function(_: core.Layout, id: string, stage: string)
            patch(id).stage = stage
            return true, nil, true
        end,
        lock_outcomes = function(_: core.Layout, id: string)
            patch(id).outcomes_locked = true
            return true, nil, true
        end,

        -- Answer the writes that have no effect on a later read
        create = written,
        move_column = written,
        set_color = written,
        set_card = written,
        add_checks_field = written,
        add_card_field = written,
        add_limit_group = written,
        narrow_limit_group = written,
        set_limit_mode = written,
        add_lane = written,

        -- Find the open card of that name, else answer with a card that was never made
        add = function(_: core.Layout, name: string, _: string, opts: core.AddOpts?)
            if opts and opts.once then
                local cards, message = backend:cards({ summary = true })
                if not cards then
                    return nil, message, nil
                end
                for _, card in ipairs(cards) do
                    if card.name == name and not card.done then
                        return card, nil, true
                    end
                end
            end
            return ({ id = name, name = name } :: unknown) :: core.Card, nil, false
        end,

        -- Name the highlights the board lacks, from the label settings
        add_highlights = function(_: core.Layout, wanted: { core.Highlight })
            local held, message = backend:highlights()
            if not held then
                return nil, message
            end
            local missing: { string } = {}
            for _, highlight in ipairs(wanted) do
                if not held[highlight.label] then
                    missing[#missing + 1] = highlight.label
                end
            end
            return missing, nil
        end,

        -- Name the standard roles the board does not hold, from the roles list
        add_roles = function()
            local held, message = backend:roles_held()
            if not held then
                return nil, message, initboard.Missing.ROLES_UNREADABLE
            end
            local created: { string } = {}
            for _, key in ipairs(pomb.STANDARD_ROLE_KEYS) do
                if not held[key] then
                    created[#created + 1] = key
                end
            end
            return created, nil, nil
        end,

        -- Name the seats the board lacks, from its seat list
        add_seats = function(_: core.Layout, names: { string })
            local seats, message = backend:board_seats()
            if not seats then
                local refused = core.forbidden(backend:failure(message))
                return nil, message, if refused then initboard.Missing.SEATS_MANAGE else nil
            end
            local held: { [string]: boolean } = {}
            for _, seat in ipairs(seats) do
                held[seat.name:lower()] = true
            end
            local missing: { string } = {}
            for _, name in ipairs(names) do
                if not held[name:lower()] then
                    missing[#missing + 1] = name
                end
            end
            return missing, nil, nil
        end,
    }
    return layout
end

return M
