--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local baseline = require("@dev/lintset/baseline")

local M = {}

---Count the hits of each baselined check of a project root, with the reason when it cannot.
export type Counter = (root: string) -> (baseline.Counts?, string?)

---Run the project's lint here and read the counts of its baselined checks.
---
---Lint runs with tool steps left out and writes the counts to a temporary file.
---@param root the project root
---@return the counts
---@return the reason when lint cannot run or its counts cannot be read
function M.count(root: string): (baseline.Counts?, string?)
    local report, err = fs.mktemp({ prefix = "dev-baseline" })
    if not report then
        return nil, `A temporary file cannot be made: {err}`
    end
    local out, code = os.capture(
        { runtime.exe, "--local", "-C", root, "lint" },
        { cwd = root, stderr = "stdout", env = { [baseline.REPORT_ENV] = report } }
    )
    local counts, why = nil, nil
    if code == 0 then
        counts, why = baseline.read_counts(report)
    else
        why = `dev lint exited {code} while it counted the baselined hits.\n{out}`
    end
    fs.remove(report)
    return counts, why
end

local function lookup(counts: baseline.Counts, check: string, path: string): number
    local files = counts[check]
    return if files then files[path] or 0 else 0
end

---Lower the rows of the baseline file to the hits lint finds now.
---
---A row whose file now has fewer hits is lowered and one with none is dropped. A row whose file
---has more hits, or whose check lint no longer baselines, stops the run with exit 1 and nothing
---is written. A row never rises.
---@param root the project root
---@param counter how the hits are counted
---@return 0, or 1 when a row would rise or cannot be judged
function M.prune(root: string, counter: Counter): number
    -- Read the rows and count the hits found now
    local rows, why = baseline.read(root)
    if why then
        command.note(why)
        return 1
    end
    if #rows == 0 then
        command.say("The baseline has no rows.")
        return 0
    end
    local counts, reason = counter(root)
    if not counts then
        command.note(reason or "The baselined hits cannot be counted.")
        return 1
    end

    -- Judge each row against the hits found now
    local kept: { baseline.Row } = {}
    local refused: { string } = {}
    local lowered, dropped = 0, 0
    for _, row in ipairs(rows) do
        local now = lookup(counts, row.check, row.path)
        if counts[row.check] == nil then
            refused[#refused + 1] = `Lint does not baseline the check {row.check}, `
                .. `so the row of {row.path} cannot be judged.`
        elseif now > row.count then
            refused[#refused + 1] = `The row of {row.path} allows {row.count} hits of {row.check}, `
                .. `lint finds {now}, and a row never rises.`
        elseif now == 0 then
            dropped += 1
        else
            lowered += if now < row.count then 1 else 0
            kept[#kept + 1] = { check = row.check, path = row.path, count = now }
        end
    end
    if #refused > 0 then
        for _, line in ipairs(refused) do
            command.note(line)
        end
        command.note("The baseline file is unchanged.")
        return 1
    end

    -- Write the lowered rows
    if lowered == 0 and dropped == 0 then
        command.say("The baseline is up to date.")
        return 0
    end
    local written, err = baseline.write(root, kept)
    if not written then
        command.note(`The baseline file {baseline.PATH} cannot be written: {err}`)
        return 1
    end
    command.say(`Lowered {lowered} rows and dropped {dropped} in {baseline.PATH}.`)
    return 0
end

---Write the first rows of a check that has none.
---
---A check that already has a row is refused with exit 1, and only `prune` changes a row.
---@param root the project root
---@param check the check's name
---@param counter how the hits are counted
---@return 0, or 1 when the check has rows, is not baselined or the file cannot be written
function M.adopt(root: string, check: string, counter: Counter): number
    local rows, why = baseline.read(root)
    if why then
        command.note(why)
        return 1
    end
    for _, row in ipairs(rows) do
        if row.check == check then
            command.note(
                `The check {check} already has rows in {baseline.PATH}, `
                    .. "so adopt refuses it. Lower them with dev baseline prune."
            )
            return 1
        end
    end
    local counts, reason = counter(root)
    if not counts then
        command.note(reason or "The baselined hits cannot be counted.")
        return 1
    end
    local files = counts[check]
    if not files then
        command.note(
            `Lint does not baseline the check {check}. `
                .. "Register it with lint:baseline in .dev/project/lint.luau first."
        )
        return 1
    end

    -- Add a row for each file that has hits
    local total, count = 0, 0
    for path, hits in pairs(files) do
        rows[#rows + 1] = { check = check, path = path, count = hits }
        total += hits
        count += 1
    end
    if count == 0 then
        command.say(`The check {check} has no hits, so it needs no rows.`)
        return 0
    end
    local written, err = baseline.write(root, rows)
    if not written then
        command.note(`The baseline file {baseline.PATH} cannot be written: {err}`)
        return 1
    end
    command.say(`Adopted {check}: {total} hits in {count} files, written to {baseline.PATH}.`)
    return 0
end

return M
