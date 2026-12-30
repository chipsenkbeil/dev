--!strict
local check = require("@dev/board/check")
local core = require("@dev/board/core")

---The comment that records the recheck and compile rows a land passed.
local M = {}

---The settings whose passed rows a `dev-land-rows:` record holds.
export type RowKind = "recheck" | "compile"

---The ci run id of a row that printed none.
M.NO_RUN = "-"

export type LandedRow = {
    ---the setting the row came from
    name: RowKind,
    ---the row as configured
    run: string,
    ---the ci run id, `-` when the row printed none
    run_id: string,
    ---true when an earlier land's record held the row, so this land never ran it
    covered: boolean?,
}

export type LandedRecord = {
    ---the full commit id the rows passed on
    commit: string,
    ---the rows in the order they ran, every one passed
    rows: { LandedRow },
}

---Write the comment that records the recheck and compile rows a land passed.
---@param state the landing commit and its change
---@param rows the rows that passed or that an earlier record held
---@return the comment body, which begins with the reserved prefix
function M.rows_record(state: check.State, rows: { LandedRow }): string
    local out = {
        string.format(
            "%s commit=%s change=%s rows=%d",
            core.LAND_ROWS_PREFIX,
            state.commit,
            state.change,
            #rows
        ),
    }
    for i, row in ipairs(rows) do
        out[#out + 1] =
            string.format("%d %s %s %s %s", i, row.name, check.Result.PASS, row.run_id, row.run)
    end
    return table.concat(out, "\n")
end

---Read a comment that `rows_record` wrote.
---@param body the comment body
---@return nil when the body is not a record
function M.parse_rows(body: string): LandedRecord?
    local head, rest = body:match("^([^\n]*)\n?(.*)$")
    if not head or not rest then
        return nil
    end
    local prefix, commit, change, count = head:match("^(%S+) commit=(%x+) change=(%S+) rows=(%d+)$")
    if prefix ~= core.LAND_ROWS_PREFIX or not (commit and change and count) then
        return nil
    end
    local rows: { LandedRow } = {}
    for line in rest:gmatch("[^\n]+") do
        local index, name, result, run_id, run = line:match("^(%d+) (%a+) ([%a-]+) (%S+) (.+)$")
        if
            not (index and name and result and run_id and run)
            or tonumber(index) ~= #rows + 1
            or result ~= check.Result.PASS
            or (run_id ~= M.NO_RUN and not run_id:match("^%x+$"))
        then
            return nil
        end
        local kind: RowKind
        if name == "recheck" then
            kind = "recheck"
        elseif name == "compile" then
            kind = "compile"
        else
            return nil
        end
        rows[#rows + 1] = { name = kind, run = run, run_id = run_id }
    end
    if #rows ~= tonumber(count) then
        return nil
    end
    return { commit = commit, rows = rows }
end

---Find the record of the newest land that passed its rows, when it names a commit.
---@param comments the card's comments, oldest first
---@param commit the full commit id the land would run its rows on
---@return the newest record when it names the commit, nil when it names another or none exists
function M.earlier_rows(comments: { core.Comment }, commit: string): LandedRecord?
    for i = #comments, 1, -1 do
        local body = comments[i].body
        if body:sub(1, #core.LAND_ROWS_PREFIX) == core.LAND_ROWS_PREFIX then
            local record = M.parse_rows(body)
            return if record and record.commit == commit then record else nil
        end
    end
    return nil
end

return M
