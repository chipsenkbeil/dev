--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local vcs = require("@dev/vcs")

local M = {}

export type Kind = "code" | "style" | "test" | "recheck"

---The names of the review kinds.
M.Kind = { CODE = "code", STYLE = "style", TEST = "test", RECHECK = "recheck" }

---The review kinds `review --kind` accepts, in the order help lists them.
M.KINDS = { M.Kind.CODE, M.Kind.STYLE, M.Kind.TEST, M.Kind.RECHECK }

---The flag that names the review a recheck rechecks.
M.OF_FLAG = "--of"

---The kinds a recheck can name with `--of`.
M.OF_KINDS = { M.Kind.CODE, M.Kind.STYLE, M.Kind.TEST }

---The kinds every card needs a review of before land, which leaves out the test kind.
M.REQUIRED_KINDS = { M.Kind.CODE, M.Kind.STYLE }

---Name the Pomb seat a review takes, which is the kind and, for a recheck, the kind it rechecks.
---@param kind one of `KINDS`
---@param of the kind a recheck rechecks, one of `OF_KINDS`
function M.seat(kind: string, of: string?): string
    if kind == M.Kind.RECHECK and of then
        return kind .. "-" .. of
    end
    return kind
end

local SEATS: { string } = {
    M.seat(M.Kind.CODE),
    M.seat(M.Kind.STYLE),
    M.seat(M.Kind.TEST),
    M.seat(M.Kind.RECHECK, M.Kind.CODE),
    M.seat(M.Kind.RECHECK, M.Kind.STYLE),
    M.seat(M.Kind.RECHECK, M.Kind.TEST),
}

---The seats a card holds, one per review kind and one per kind a recheck covers.
M.SEATS = SEATS

export type Verdict = "clean" | "minor" | "needs-work"

---The names of the verdicts `review --verdict` accepts.
M.Verdict = { CLEAN = "clean", MINOR = "minor", NEEDS_WORK = "needs-work" }

---The flag that carries the verdict.
M.VERDICT_FLAG = "--verdict"

---The verdicts in the order help lists them.
M.VERDICTS = { M.Verdict.CLEAN, M.Verdict.MINOR, M.Verdict.NEEDS_WORK }

export type SeatVerdict = "approved" | "changes_needed"

---The verdicts a Pomb seat holds.
M.SeatVerdict = { APPROVED = "approved", CHANGES_NEEDED = "changes_needed" }

---The seat verdict each review verdict records.
M.SEAT_VERDICTS = {
    [M.Verdict.CLEAN] = M.SeatVerdict.APPROVED,
    [M.Verdict.MINOR] = M.SeatVerdict.CHANGES_NEEDED,
    [M.Verdict.NEEDS_WORK] = M.SeatVerdict.CHANGES_NEEDED,
}

local JJ_TEMPLATE = 'commit_id ++ " " ++ change_id ++ "\\n"'
---The change id a git commit carries, since git has no change ids.
M.NO_CHANGE = "-"

export type Rev = {
    ---the full commit id
    commit: string,
    ---the change id in a jj project, `-` in a git one
    change: string,
}

local function jj_rev(root: string, rev: string): (Rev?, string?)
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code = os.capture(
        vcs.with(base, "log", "-r", rev, "--no-graph", "-T", JJ_TEMPLATE),
        { stderr = "null" }
    )
    local commit, change = out:match("^(%x+) (%a+)\n$")
    if code ~= 0 or not commit or not change then
        return nil, string.format("%q does not name exactly one commit in %s", rev, root)
    end
    return { commit = commit, change = change }, nil
end

local function git_rev(root: string, rev: string): (Rev?, string?)
    local base = vcs.base(root, vcs.GIT)
    local out, code = os.capture(
        vcs.with(base, "rev-parse", "--verify", "--quiet", rev .. "^{commit}"),
        { stderr = "null" }
    )
    local commit = out:match("^(%x+)\n$")
    if code ~= 0 or not commit then
        return nil, string.format("%q does not name a commit in %s", rev, root)
    end
    return { commit = commit, change = M.NO_CHANGE }, nil
end

---Resolve a revision to the one commit it names.
---@param root the project root
---@param rev a jj revset or a git revision
---@return the commit and change ids, nil when the revision is not one commit
---@return a `vcs.Reason`, or why the revision is not one commit
function M.resolve(root: string, rev: string): (Rev?, string?)
    if rev == "" or rev:find("^%-") or rev:find("%c") then
        return nil, string.format("%q is not a revision", rev)
    end
    local backend, message = vcs.require(root)
    if not backend then
        return nil, message
    end
    if backend == vcs.JJ then
        return jj_rev(root, rev)
    end
    return git_rev(root, rev)
end

---Write the comment that records a review.
---@param kind one of `KINDS`
---@param by the reviewer's name
---@param rev the commit reviewed
---@param verdict one of `VERDICTS`
---@param of the kind a recheck rechecks, one of `OF_KINDS`
---@return the comment body, which is one line that begins with the reserved prefix
function M.record(kind: string, by: string, rev: Rev, verdict: string, of: string?): string
    return string.format(
        "%s kind=%s by=%s commit=%s change=%s%s verdict=%s",
        core.REVIEW_PREFIX,
        kind,
        by,
        rev.commit,
        rev.change,
        of and (" of=" .. of) or "",
        verdict
    )
end

export type Record = {
    ---one of `KINDS`
    kind: string,
    ---the reviewer's name
    by: string,
    ---the full commit id reviewed
    commit: string,
    ---the change id, `-` in a git project
    change: string,
    ---one of `VERDICTS`, nil in a record written before verdicts
    verdict: string?,
    ---the kind a recheck rechecks, nil on any other record
    of: string?,
}

---Read a comment that `record` wrote.
---@param body the comment body
---@return the record, nil when the body is not a record
function M.parse(body: string): Record?
    local of: string? = nil
    body = body:gsub(" of=(%S+)", function(value: string): string
        of = value
        return ""
    end, 1)
    local prefix, kind, by, commit, change, verdict =
        body:match("^(%S+) kind=(%S+) by=(%S+) commit=(%x+) change=(%S+) verdict=(%S+)$")
    if not prefix then
        prefix, kind, by, commit, change =
            body:match("^(%S+) kind=(%S+) by=(%S+) commit=(%x+) change=(%S+)$")
    end
    if prefix ~= core.REVIEW_PREFIX then
        return nil
    end
    if not kind then
        return nil
    end
    if not by then
        return nil
    end
    if not commit then
        return nil
    end
    if not change then
        return nil
    end
    return { kind = kind, by = by, commit = commit, change = change, verdict = verdict, of = of }
end

return M
