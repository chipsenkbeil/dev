--!strict
local fs = require("@dev/fs")
local toml = require("@dev/toml")
local json = require("@dev/json")

---One allowance of the baseline file.
export type Row = {
    ---the baselined check's name
    check: string,
    ---the file's path relative to the project root
    path: string,
    ---how many hits the file may hold
    count: number,
}

---How a check's hits compare with its rows.
export type Verdict = {
    ---each file above its row, as a header line and then every hit of the file
    over: { string },
    ---the files whose hits fell below their row
    fallen: { string },
}

local M = {}

---The baseline file, relative to the project root.
M.PATH = ".dev/project/lint-baseline.toml"

---The environment variable that names the file a lint run writes its baselined counts to.
M.REPORT_ENV = "DEV_BASELINE_COUNTS"

---How many hits each file of each baselined check holds, by check and then file.
export type Counts = { [string]: { [string]: number } }

---Read the counts file a lint run wrote.
---@param path the report file
---@return the counts
---@return the reason when the file cannot be read or is not a counts file
function M.read_counts(path: string): (Counts?, string?)
    local text, err = fs.read(path)
    if not text then
        return nil, `{path}: {err}`
    end
    local doc: unknown = json.decode(text)
    if type(doc) ~= "table" then
        return nil, `{path}: the counts are not a table`
    end
    return doc :: Counts, nil
end

---Name the file a hit line starts with, a leading `./` dropped.
---@param message a hit line that starts with `file:line:`
---@return the file, nil when the line has no such prefix
function M.key(message: string): string?
    local file = message:match("^(.-):%d+:")
    if not file or file == "" then
        return nil
    end
    return (file:gsub("^%./", ""))
end

---Count hit lines by file.
---@param hits the hit lines of one check
---@return the hit lines of each file, by file
---@return the lines that name no file
function M.group(hits: { string }): ({ [string]: { string } }, { string })
    local by_file: { [string]: { string } } = {}
    local loose: { string } = {}
    for _, hit in ipairs(hits) do
        local file = M.key(hit)
        if file then
            local list = by_file[file] or {}
            list[#list + 1] = hit
            by_file[file] = list
        else
            loose[#loose + 1] = hit
        end
    end
    return by_file, loose
end

local function sorted_keys<T>(map: { [string]: T }): { string }
    local keys: { string } = {}
    for key in pairs(map) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    return keys
end

---Compare the hits of one check with its rows.
---@param check the check's name
---@param by_file the hit lines of each file
---@param allowed the count each row of the check allows, by file
---@return the verdict
function M.judge(
    check: string,
    by_file: { [string]: { string } },
    allowed: { [string]: number }
): Verdict
    local verdict: Verdict = { over = {}, fallen = {} }
    for _, file in ipairs(sorted_keys(by_file)) do
        local hits = by_file[file]
        local limit = allowed[file]
        if limit == nil then
            verdict.over[#verdict.over + 1] =
                `{file}: {#hits} hits of the {check} check, and the baseline holds no row for it`
        elseif #hits > limit then
            verdict.over[#verdict.over + 1] =
                `{file}: {#hits} hits of the {check} check, and the baseline allows {limit}`
        end
        if limit == nil or #hits > limit then
            for _, hit in ipairs(hits) do
                verdict.over[#verdict.over + 1] = hit
            end
        end
    end
    for _, file in ipairs(sorted_keys(allowed)) do
        local hits = by_file[file]
        if (hits and #hits or 0) < allowed[file] then
            verdict.fallen[#verdict.fallen + 1] = file
        end
    end
    return verdict
end

local function row_of(value: unknown, at: number): (Row?, string?)
    if type(value) ~= "table" then
        return nil, `row {at} is not a table`
    end
    local fields = value :: { [string]: unknown }
    local check, path, count = fields.check, fields.path, fields.count
    if type(check) ~= "string" or check == "" then
        return nil, `row {at} has no check name`
    end
    if type(path) ~= "string" or path == "" then
        return nil, `row {at} has no path`
    end
    if type(count) ~= "number" or count < 1 or count % 1 ~= 0 then
        return nil, `row {at} has no count of one or more`
    end
    return { check = check, path = path, count = count }, nil
end

---Read the baseline file of a project.
---@param root the project root
---@return the rows, none when the file is absent
---@return the reason when the file cannot be read or holds a bad row
function M.read(root: string): ({ Row }, string?)
    local file = fs.join(root, M.PATH)
    if not fs.is_file(file) then
        return {}, nil
    end
    local text, err = fs.read(file)
    if not text then
        return {}, `{M.PATH}: {err}`
    end
    local tree, message = toml.parse(text)
    if not tree then
        return {}, `{M.PATH}:{message}`
    end

    -- Read each row and refuse a second row for the same check and path
    local list: unknown = (tree :: { [string]: unknown }).row or {}
    local rows: { Row } = {}
    local seen: { [string]: boolean } = {}
    for at, value in ipairs(list :: { unknown }) do
        local row, why = row_of(value, at)
        if not row then
            return {}, `{M.PATH}: {why}`
        end
        local id = `{row.check}\0{row.path}`
        if seen[id] then
            return {}, `{M.PATH}: the check {row.check} has two rows for {row.path}`
        end
        seen[id] = true
        rows[#rows + 1] = row
    end
    return rows, nil
end

---List the allowance of one check, by file.
---@param rows every row of the file
---@param check the check's name
---@return the count of each file the check has a row for
function M.allowed(rows: { Row }, check: string): { [string]: number }
    local allowed: { [string]: number } = {}
    for _, row in ipairs(rows) do
        if row.check == check then
            allowed[row.path] = row.count
        end
    end
    return allowed
end

---Write the rows as TOML text, sorted by check and then path.
---@param rows the rows to write
---@return the file's text, empty for no rows
function M.encode(rows: { Row }): string
    local sorted = table.clone(rows)
    table.sort(sorted, function(a: Row, b: Row): boolean
        if a.check ~= b.check then
            return a.check < b.check
        end
        return a.path < b.path
    end)
    local blocks: { string } = {}
    for _, row in ipairs(sorted) do
        blocks[#blocks + 1] = table.concat({
            "[[row]]",
            `check = {assert(json.encode(row.check))}`,
            `path = {assert(json.encode(row.path))}`,
            `count = {row.count}`,
            "",
        }, "\n")
    end
    return table.concat(blocks, "\n")
end

---Write the baseline file, or remove it once no row is left.
---@param root the project root
---@param rows the rows to keep
---@return nil with the reason when the file cannot be written
function M.write(root: string, rows: { Row }): (boolean?, string?)
    local file = fs.join(root, M.PATH)
    if #rows == 0 then
        if fs.exists(file) then
            return fs.remove(file)
        end
        return true, nil
    end
    local dir = fs.dirname(file)
    local made, err = fs.mkdir(dir, { parents = true })
    if not made then
        return nil, err
    end
    return fs.write(file, M.encode(rows))
end

return M
