--!strict
local command = require("@dev/command")
local config = require("@dev/config")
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

---The role a local board gives each seat it adds.
M.SEAT_ROLE = "reviewer"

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

local WORKSPACE_CHANGE_TEMPLATE = 'name ++ " " ++ target.commit_id() ++ " " ++ target.change_id()'
    .. ' ++ " " ++ if(target.empty(), "empty", "full") ++ "\\n"'

export type WorkspaceChange = {
    ---the full commit id of the workspace's working copy
    commit: string,
    ---the change id of the working copy
    change: string,
}

---Read the change the workspace named for a card holds in a jj project.
---@param root the project root
---@param short the card's short id
---@param card_of maps a workspace name to the card id it names
---@return the working-copy commit and change, nil with no workspace, several, an empty working copy or a git project
function M.workspace_change(
    root: string,
    short: string,
    card_of: (name: string) -> string
): WorkspaceChange?
    if vcs.backend(root) ~= vcs.JJ then
        return nil
    end
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code = os.capture(
        vcs.with(base, "workspace", "list", "-T", WORKSPACE_CHANGE_TEMPLATE),
        { stderr = "null" }
    )
    if code ~= 0 then
        return nil
    end
    local found: { WorkspaceChange } = {}
    local empty = false
    for line in out:gmatch("[^\n]+") do
        local name, commit, change, state = line:match("^(%S+) (%x+) (%a+) (%a+)$")
        if name and commit and change and card_of(name) == short then
            found[#found + 1] = { commit = commit, change = change }
            empty = state == "empty"
        end
    end
    if #found ~= 1 or empty then
        return nil
    end
    return found[1]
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

---The setting that caps how many commits of one card get a review round.
M.ROUND_CAP_KEY = "board.review.round_cap"

---The cap a project gets when it sets none.
M.DEFAULT_ROUND_CAP = 3

---Read the review round cap a project sets, or the default.
---
---A value that is not a positive whole number ends the process with exit 1.
---@param root the project root
---@return the cap, a positive whole number
function M.round_cap(root: string): number
    local value = config.get(root, M.ROUND_CAP_KEY)
    if value == nil then
        return M.DEFAULT_ROUND_CAP
    end
    if type(value) == "number" and value >= 1 and value % 1 == 0 then
        return value
    end
    return command.die(
        "The `round_cap` setting of `[board.review]` must be a positive whole number."
    )
end

---Count the review rounds of a card that count toward its cap, and say whether a commit is in one.
---
---A review round is the set of reviews recorded at one commit, and a recheck joins the round of the
---commit it names. A round counts only when a code or test review, or a recheck of code or test, in
---it has the verdict minor or needs-work, so a round where every review is clean, or where only a
---style review or style recheck is not, never counts.
---@param comments the card's comments
---@param commit the commit a new review names
---@return counted the number of rounds with a code or test finding
---@return joined true when a review at the commit is already recorded
function M.standing(comments: { core.Comment }, commit: string): (number, boolean)
    local found: { [string]: boolean } = {}
    local joined = false
    for _, comment in ipairs(comments) do
        local record = M.parse(comment.body)
        if record then
            found[record.commit] = found[record.commit] or false
            local seat = if record.kind == "recheck" then record.of else record.kind
            local finding = record.verdict == M.Verdict.MINOR
                or record.verdict == M.Verdict.NEEDS_WORK
            if finding and seat ~= "style" then
                found[record.commit] = true
            end
            joined = joined or record.commit == commit
        end
    end
    local counted = 0
    for _, has_finding in pairs(found) do
        if has_finding then
            counted += 1
        end
    end
    return counted, joined
end

---Write the comment that lifts the review round cap of one card.
---@param by the lifter's name
---@param reason why the cap is lifted, on one line
---@return the comment body, which is one line that begins with the reserved prefix
function M.lift_record(by: string, reason: string): string
    return `{core.LIFT_PREFIX} by={by} reason={reason}`
end

export type Lift = {
    ---the name that lifted the cap
    by: string,
    ---why the cap was lifted
    reason: string,
}

---Read a comment that `lift_record` wrote.
---@param body the comment body
---@return the lift, nil when the body is not a lift record
function M.parse_lift(body: string): Lift?
    local prefix, by, reason = body:match("^(%S+) by=(%S+) reason=(.+)$")
    if prefix ~= core.LIFT_PREFIX or not by or not reason then
        return nil
    end
    return { by = by, reason = reason }
end

---Find the newest lift of a card's review round cap.
---@param comments the card's comments, oldest first
---@return the newest lift, nil when the cap was never lifted
function M.lifted(comments: { core.Comment }): Lift?
    local found: Lift? = nil
    for _, comment in ipairs(comments) do
        found = M.parse_lift(comment.body) or found
    end
    return found
end

---Say why a review at a commit is refused for the cap, if it is.
---@param short the card's short id
---@param comments the card's comments
---@param commit the commit the new review names
---@param cap the round cap
---@return the refusal sentence, nil when the review may be recorded
function M.cap_refusal(
    short: string,
    comments: { core.Comment },
    commit: string,
    cap: number
): string?
    local counted, joined = M.standing(comments, commit)
    if counted < cap or joined or M.lifted(comments) then
        return nil
    end
    return `Card {short} is past its review round cap of {cap}, with findings in {counted} review rounds. The claimant hands it to a lead with the needs:lead label in Blocked, and the lead lifts the cap with \`dev board lift {short} --reason TEXT\`.`
end

return M
