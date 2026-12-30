--!strict
local core = require("@dev/board/core")
local limits = require("@dev/board/limits")
local shape = require("@dev/shape")

type Doc = shape.Doc

local rows = shape.rows

---The calls that read the columns and the work in progress limits of a board and set the limits.
local M = {}

---What the calls need from the Pomb backend of one board.
export type Calls = {
    ---the id of the board, or why there is none
    board_id: () -> (string?, string?),
    ---the decoded object a request answers, or why the request failed
    object: (method: string, path: string) -> (Doc?, string?),
    ---the decoded answer of a request with a JSON body, or why the request failed
    request: (method: string, path: string, body: Doc) -> (unknown?, string?),
}

local function limit_mode_of(detail: Doc): string
    if detail.limit_mode == core.LimitMode.REFUSE then
        return core.LimitMode.REFUSE
    end
    return core.LimitMode.WARN
end

---Find the ids of the columns a limit group names, matched without case.
---@param detail the board
---@param names the column names
---@return the ids in the order of the names, nil when the board lacks a column
local function ids_named(detail: Doc, names: { string }): { string }?
    local ids: { string } = {}
    for _, wanted in ipairs(names) do
        for _, column in ipairs(rows(detail.columns)) do
            local column_id, column_name = shape.text(column.id), shape.text(column.name)
            if column_id and column_name and column_name:lower() == wanted:lower() then
                ids[#ids + 1] = column_id
                break
            end
        end
    end
    if #ids ~= #names then
        return nil
    end
    return ids
end

---List the columns of a board in board order.
---@param calls the calls of the board
---@return the columns
---@return why the board could not be read
function M.columns(calls: Calls): ({ core.ColumnRow }?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local found: { core.ColumnRow } = {}
    for _, column in ipairs(rows(detail.columns)) do
        local column_name = shape.text(column.name)
        if column_name == nil then
            continue
        end
        local stage = shape.text(column.stage)
        found[#found + 1] = {
            name = column_name,
            is_done = column.is_done == true,
            clears_blockers = column.clears_blockers == true,
            gate_pending = column.gate_pending == true,
            is_blocked = column.is_blocked == true,
            stage = if stage ~= "" then stage else nil,
            wip_limit = shape.number(column.wip_limit),
            outcomes_locked = if type(column.outcomes_locked) == "boolean"
                then column.outcomes_locked
                else nil,
        }
    end
    return found, nil
end

---Read the column limits, the limit groups and the limit mode of a board.
---@param calls the calls of the board
---@return the limits
---@return why the board could not be read
function M.limits(calls: Calls): (core.Limits?, string?)
    -- Limits change on Pomb at any time, so each call reads the board fresh
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end

    -- Pomb names columns by id, so keep each column's name and board position to read the groups
    local found_limits: core.Limits = { columns = {}, units = {}, groups = {} }
    local names: { [string]: string } = {}
    local order: { [string]: number } = {}
    for index, column in ipairs(rows(detail.columns)) do
        local column_id, column_name = shape.text(column.id), shape.text(column.name)
        if column_id == nil or column_name == nil then
            continue
        end
        names[column_id] = column_name
        order[column_id] = index
        local wip_limit = shape.number(column.wip_limit)
        if wip_limit then
            found_limits.columns[column_name] = wip_limit
            found_limits.units[column_name] = shape.text(column.limit_unit) or limits.COUNT
        end
    end

    -- A group lists column ids in any order, and dev reports them by name in board order
    for _, group in ipairs(rows(detail.limit_groups)) do
        local ids: { string } = {}
        for _, column_id in ipairs(shape.words(group.column_ids)) do
            if names[column_id] then
                ids[#ids + 1] = column_id
            end
        end
        table.sort(ids, function(a: string, b: string): boolean
            return order[a] < order[b]
        end)
        local columns: { string } = {}
        for _, column_id in ipairs(ids) do
            columns[#columns + 1] = names[column_id]
        end
        local group_limit = shape.number(group.limit)
        if #columns > 0 and group_limit then
            found_limits.groups[#found_limits.groups + 1] = {
                columns = columns,
                limit = group_limit,
                count = shape.number(group.count),
            }
        end
    end
    found_limits.mode = limit_mode_of(detail)
    return found_limits, nil
end

---List the limit groups of a board with their column ids.
---@param calls the calls of the board
---@return the limit groups
---@return why the board could not be read
function M.limit_groups(calls: Calls): ({ core.LimitGroupRow }?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local groups: { core.LimitGroupRow } = {}
    for _, group in ipairs(rows(detail.limit_groups)) do
        local group_id, group_limit = shape.text(group.id), shape.number(group.limit)
        if group_id and group_limit then
            groups[#groups + 1] = {
                id = group_id,
                column_ids = shape.words(group.column_ids),
                limit = group_limit,
            }
        end
    end
    return groups, nil
end

---Read the limit mode of a board.
---@param calls the calls of the board
---@return the limit mode
---@return why the board could not be read
function M.limit_mode(calls: Calls): (string?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    return limit_mode_of(detail), nil
end

---Set the limit mode of a board.
---@param calls the calls of the board
---@param mode the limit mode
---@return true when the mode was set
---@return why it was not
function M.set_limit_mode(calls: Calls, mode: string): (boolean?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local done
    done, message =
        calls.request("PUT", "/api/boards/" .. id .. "/limit-mode", { limit_mode = mode })
    if not done then
        return nil, message
    end
    return true, nil
end

---Add a limit group over the named columns.
---@param calls the calls of the board
---@param names the column names
---@param limit the most cards the columns hold together
---@return true when the group was added
---@return why it was not
function M.add_limit_group(calls: Calls, names: { string }, limit: number): (boolean?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = ids_named(detail, names)
    if not ids then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end
    local made
    made, message = calls.request(
        "POST",
        "/api/boards/" .. id .. "/limit-groups",
        { column_ids = ids, limit = limit }
    )
    if not made then
        return nil, message
    end
    return true, nil
end

---Set the limit of the limit group that holds the named columns.
---@param calls the calls of the board
---@param names the column names
---@param limit the most cards the columns hold together
---@return true when the limit was set
---@return why it was not
function M.set_limit_group(calls: Calls, names: { string }, limit: number): (boolean?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local wanted = ids_named(detail, names)
    if not wanted then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end
    for _, group in ipairs(rows(detail.limit_groups)) do
        local held: { [string]: boolean } = {}
        for _, column_id in ipairs(shape.words(group.column_ids)) do
            held[column_id] = true
        end
        local covers = true
        for _, column_id in ipairs(wanted) do
            covers = covers and held[column_id] == true
        end
        local group_id = shape.text(group.id)
        if covers and group_id then
            local done
            done, message = calls.request(
                "PATCH",
                "/api/boards/" .. id .. "/limit-groups/" .. group_id,
                { column_ids = group.column_ids, limit = limit }
            )
            if not done then
                return nil, message
            end
            return true, nil
        end
    end
    return nil, "The board has no limit group that holds " .. table.concat(names, ", ") .. "."
end

---Narrow a limit group to the named columns at its own limit.
---@param calls the calls of the board
---@param group_id the id of the limit group
---@param names the column names
---@param limit the most cards the columns hold together
---@return true when the group was narrowed
---@return why it was not
function M.narrow_limit_group(
    calls: Calls,
    group_id: string,
    names: { string },
    limit: number
): (boolean?, string?)
    -- Read the board to find the ids of the columns named
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = ids_named(detail, names)
    if not ids then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end

    -- Set the group to those columns at its own limit
    local done
    done, message = calls.request(
        "PATCH",
        "/api/boards/" .. id .. "/limit-groups/" .. group_id,
        { column_ids = ids, limit = limit }
    )
    if not done then
        return nil, message
    end
    return true, nil
end

return M
