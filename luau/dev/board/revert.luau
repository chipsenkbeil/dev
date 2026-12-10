--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local vcs = require("@dev/vcs")

---The red notes a red ship leaves on its suspects, and the revert of a suspect's landed commit.
local M = {}

---How long a suspect stays red before its commit is reverted.
M.AFTER_SECONDS = 3600

export type Reason = "conflict" | "failed"

---Why a revert did not apply
M.Reason = { CONFLICT = "conflict", FAILED = "failed" }

local CASE_DELIMITER = ";"
local CASE_SPACE = " "
local CASE_SEPARATOR = CASE_DELIMITER .. CASE_SPACE
local RED_PATTERN = "^Ship went red .*%(epoch (%d+)%)%.$"
local LANDED_PATTERNS = { "^Landed commit ", "^landed %x+ on ", "^Landed change " }

export type Landed = {
    ---the landed commit, a full id or a prefix
    landed: string,
}

---Write the note a red ship leaves on a suspect card.
---@param commit the short commit the ship tested
---@param now the epoch seconds
---@param cases the failing cases the ship printed
---@return the note
function M.red_text(commit: string, now: number, cases: { string }?): string
    local escaped: { string } = {}
    for _, case in ipairs(cases or {}) do
        escaped[#escaped + 1] = case:gsub("[\\;]", "\\%0")
    end
    local on = #escaped > 0 and (" on " .. table.concat(escaped, CASE_SEPARATOR)) or ""
    return string.format(
        "Ship went red at commit %s%s with this card a suspect (epoch %d).",
        commit,
        on,
        now
    )
end

---Read the failing cases a red note lists.
---@param body the note's text
---@return the cases, nil when the note lists none
function M.red_cases(body: string): { string }?
    local list = body:match("^Ship went red at commit %S+ on (.-) with this card a suspect")
    if not list then
        return nil
    end
    local cases: { string } = {}
    local current: { string } = {}
    local pos = 1
    while pos <= #list do
        local char = list:sub(pos, pos)
        if char == "\\" and pos < #list then
            pos = pos + 1
            current[#current + 1] = list:sub(pos, pos)
        elseif char == CASE_DELIMITER then
            cases[#cases + 1] = table.concat(current)
            current = {}
            if list:sub(pos + 1, pos + 1) == CASE_SPACE then
                pos = pos + 1
            end
        else
            current[#current + 1] = char
        end
        pos = pos + 1
    end
    cases[#cases + 1] = table.concat(current)
    return cases
end

local function landed(body: string): boolean
    for _, pattern in ipairs(LANDED_PATTERNS) do
        if body:match(pattern) then
            return true
        end
    end
    return false
end

local function shares(listed: { string }?, cases: { string }): boolean
    if not listed then
        return true
    end
    for _, case in ipairs(listed) do
        for _, current in ipairs(cases) do
            if case == current then
                return true
            end
        end
    end
    return false
end

---Read when a card first went red on one of the current cases since its newest land note.
---@param comments the card's comments, oldest first
---@param cases the failing cases of this ship
---@return the epoch seconds of the first such red note, nil when it has none
function M.red_since(comments: { core.Comment }, cases: { string }): number?
    local since: number? = nil
    for _, comment in ipairs(comments) do
        local epoch = comment.body:match(RED_PATTERN)
        if landed(comment.body) then
            since = nil
        elseif epoch and not since and shares(M.red_cases(comment.body), cases) then
            since = tonumber(epoch)
        end
    end
    return since
end

---Read the landed commit of the newest revert note that no later land note follows.
---@param comments the card's comments, oldest first
---@return the short landed commit that was reverted, nil when none is pending
function M.reverted(comments: { core.Comment }): string?
    local commit: string? = nil
    for _, comment in ipairs(comments) do
        if landed(comment.body) then
            commit = nil
        else
            commit = comment.body:match("^Reverted landed commit (%x+) after ") or commit
        end
    end
    return commit
end

local function last_line(text: string): string
    local last = ""
    for line in text:gmatch("[^\n]+") do
        last = line
    end
    return last
end

---Put the reverse of a landed commit under the working copy, or on the checked-out branch in git.
---@param root the project root
---@param commit the landed commit
---@return whether the revert applied cleanly
---@return one of `Reason` when it did not
---@return the last line the tool printed
function M.apply(root: string, commit: string): (boolean, string?, string?)
    if vcs.backend(root) == vcs.GIT then
        local base = vcs.base(root, vcs.GIT)
        local out, code =
            os.capture(vcs.with(base, "revert", "--no-edit", commit), { stderr = "stdout" })
        if code ~= 0 then
            local _, pending = os.capture(
                vcs.with(base, "rev-parse", "-q", "--verify", "REVERT_HEAD"),
                { stderr = "null" }
            )
            os.capture(vcs.with(base, "revert", "--abort"), { stderr = "null" })
            if pending == 0 then
                return false, M.Reason.CONFLICT, nil
            end
            return false, M.Reason.FAILED, last_line(out)
        end
        return true, nil, nil
    end
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code = os.capture(
        vcs.with(base, "revert", "-r", commit, "--insert-before", "@"),
        { stderr = "stdout" }
    )
    if code ~= 0 then
        return false, M.Reason.FAILED, last_line(out)
    end
    local state = os.capture(
        vcs.with(base, "log", "-r", "@-", "--no-graph", "-T", 'if(conflict, "conflict", "clean")'),
        { stderr = "null" }
    )
    if state ~= "clean" then
        os.capture(vcs.with(base, "abandon", "@-"), { stderr = "null" })
        return false, M.Reason.CONFLICT, nil
    end
    return true, nil, nil
end

---Order entries newest landed commit first, so a revert meets the later changes it undoes first.
---@param root the project root
---@param entries the entries, each with its landed commit, a full id or a prefix
---@return the same entries, or as given when the order cannot be read
function M.newest_first<T>(root: string, entries: { T & Landed }): { T & Landed }
    if #entries < 2 then
        return entries
    end
    local out: string
    local code: number
    if vcs.backend(root) == vcs.GIT then
        local base = vcs.base(root, vcs.GIT)
        out, code =
            os.capture(vcs.with(base, "rev-list", "--topo-order", "HEAD"), { stderr = "null" })
    else
        local commits: { string } = {}
        for _, entry in ipairs(entries) do
            commits[#commits + 1] = entry.landed
        end
        local base = vcs.base(root, vcs.JJ, { quiet = true })
        out, code = os.capture(
            vcs.with(
                base,
                "log",
                "-r",
                table.concat(commits, "|"),
                "--no-graph",
                "-T",
                'commit_id ++ "\n"'
            ),
            { stderr = "null" }
        )
    end
    if code ~= 0 then
        return entries
    end
    local walk: { string } = {}
    for commit in out:gmatch("%x+") do
        walk[#walk + 1] = commit
    end
    local function rank(entry: Landed): number
        for at, commit in ipairs(walk) do
            if commit:sub(1, #entry.landed) == entry.landed then
                return at
            end
        end
        return math.huge
    end
    local given: { [T & Landed]: number } = {}
    local ranked: { [T & Landed]: number } = {}
    local ordered: { T & Landed } = {}
    for i, entry in ipairs(entries) do
        given[entry] = i
        ranked[entry] = rank(entry)
        ordered[i] = entry
    end
    table.sort(ordered, function(a: T & Landed, b: T & Landed): boolean
        if ranked[a] ~= ranked[b] then
            return ranked[a] < ranked[b]
        end
        return given[a] < given[b]
    end)
    return ordered
end

return M
