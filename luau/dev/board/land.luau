--!strict
local abandon = require("@dev/cmd/abandon")
local core = require("@dev/board/core")
local check = require("@dev/board/check")
local ciclient = require("@dev/ciclient")
local config = require("@dev/config")
local command = require("@dev/command")
local os = require("@dev/os")
local forge = require("@dev/forge")
local prose = require("@dev/prose")
local fs = require("@dev/fs")
local json = require("@dev/json")
local remote = require("@dev/remote")
local review = require("@dev/board/review")
local select = require("@dev/board/select")
local shape = require("@dev/shape")
local vcs = require("@dev/vcs")

local M = {}

local SHAPE_TEMPLATE = 'if(empty, "empty", "full") ++ " " ++ if(description == "", "bare", "named")'
local COMMIT_TEMPLATE = 'commit_id ++ "\\n"'
local WORKSPACE_TEMPLATE = 'if(target.current_working_copy(), name ++ "\\n")'
local TRUNK_REVSET = "trunk()"
---The revset that names the trunk commit.
M.TRUNK_REVSET = TRUNK_REVSET
---What `state` says of a working copy that holds no change.
M.EMPTY = "The working-copy commit is empty. There is no change to land."
local BARE_LINK = 'empty() & description(exact:"") & ~merges()'
local COMMIT_CHARS = 12
local RUN_HISTORY = "1000"
local FETCH_SECONDS = 120
local FETCH_ATTEMPTS = 2
local FETCH_TIMEOUT_CODE = 124
local KEY_REFUSAL = "agent refused operation"

---Shorten a commit id for a message.
---@param commit the full commit id
---@return the first characters
function M.short(commit: string): string
    return commit:sub(1, COMMIT_CHARS)
end

local function sentence(text: string): string
    text = text:gsub("^%l", string.upper)
    if not text:find("%.$") then
        text = text .. "."
    end
    return text
end

local function tool_name(root: string): string
    if vcs.backend(root) == vcs.GIT then
        return vcs.LABEL[vcs.GIT]
    end
    return "The `jj` command"
end

local function jj(root: string, ...: string): { string }
    return vcs.with(vcs.base(root, vcs.JJ, { quiet = true }), ...)
end

local function jj_out(root: string, ...: string): string?
    local out, code = os.capture(jj(root, ...), { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    return out
end

local function git_out(root: string, ...: string): string?
    local argv = vcs.with(vcs.base(root, vcs.GIT), ...)
    local out, code = os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    return out
end

local function interdiff(root: string, commit: string, target: string): string?
    return jj_out(root, "interdiff", "--from", commit, "--to", target, "--name-only")
end

local function parent_tree(root: string, commit: string): string?
    local tree = git_out(root, "rev-parse", "--verify", "--quiet", commit .. "^^{tree}")
    if tree == nil then
        tree = git_out(root, "hash-object", "-t", "tree", "/dev/null")
    end
    return tree and tree:match("^%x+")
end

local function identical(root: string, commit: string, state: check.State): boolean
    if vcs.backend(root) == vcs.GIT then
        local base = parent_tree(root, commit)
        local theirs = parent_tree(root, state.commit)
        if base == nil or theirs == nil then
            return false
        end
        local merged = git_out(
            root,
            "merge-tree",
            "--write-tree",
            "--merge-base=" .. base,
            theirs,
            commit .. "^{tree}"
        )
        local tree = git_out(root, "rev-parse", state.commit .. "^{tree}")
        return merged ~= nil and tree ~= nil and merged:match("^%x+") == tree:match("^%x+")
    end
    return interdiff(root, commit, state.commit) == ""
end

local function same_patch(root: string?, state: check.State): (commit: string) -> boolean
    local seen: { [string]: boolean } = {}
    return function(commit: string): boolean
        if commit == state.commit then
            return true
        end
        if not root then
            return false
        end
        if seen[commit] == nil then
            seen[commit] = identical(root, commit, state)
        end
        return seen[commit]
    end
end

---The setting that makes land ask for a clean recheck of every required kind
M.REQUIRE_RECHECK_KEY = "board.land.require_recheck"

local function count_lines(text: string): number
    local n = 0
    for _ in text:gmatch("[^\n]+") do
        n = n + 1
    end
    return n
end

local function names_card(name: string, short: string): boolean
    return name == short or name:sub(-(#short + 1)) == "-" .. short
end

---Read the card id a workspace name carries.
---
---A name is the card's short id, or any text and a dash before it, as r-CARD.
---@param name the workspace's name
---@return the text after the last dash, or the whole name without one
function M.workspace_card(name: string): string
    return name:match("%-([^-]+)$") or name
end

local function worktree_problem(root: string, short: string): string?
    local dirs, code = os.capture(
        vcs.with(
            vcs.base(root, vcs.GIT),
            "rev-parse",
            "--path-format=absolute",
            "--git-dir",
            "--git-common-dir"
        ),
        { stderr = "null" }
    )
    local dir, common = dirs:match("^([^\n]+)\n([^\n]+)\n?$")
    if code ~= 0 or not dir then
        return "Git could not read the worktree of " .. root .. "."
    end
    if dir == common then
        return nil
    end
    local out, branch_code = os.capture(
        vcs.with(vcs.base(root, vcs.GIT), "symbolic-ref", "--short", "-q", "HEAD"),
        { stderr = "null" }
    )
    local branch = out:gsub("\n$", "")
    if branch_code == 0 and names_card(branch, short) then
        return nil
    end
    local where = branch_code == 0 and ("the branch " .. branch) or "a detached HEAD"
    return string.format(
        "This is the worktree on %s, not the one named for %s. "
            .. "Run `dev ws new %s` and work from there.",
        where,
        short,
        short
    )
end

---Say whether the working copy sits in the workspace `dev ws new` names for a card.
---@param root the project root
---@param short the card's short id, which names its workspace
---@return problem why this is the wrong workspace, nil in the right one or a git checkout that is not a linked worktree
function M.workspace_problem(root: string, short: string): string?
    local backend = vcs.backend(root)
    if backend == vcs.GIT then
        return worktree_problem(root, short)
    end
    if backend ~= vcs.JJ then
        return nil
    end
    local out, code =
        os.capture(jj(root, "workspace", "list", "-T", WORKSPACE_TEMPLATE), { stderr = "null" })
    if code ~= 0 then
        return "The `jj` command could not read the workspace of " .. root .. "."
    end
    local names = {}
    for name in out:gmatch("[^\n]+") do
        if names_card(name, short) then
            return nil
        end
        names[#names + 1] = name
    end
    return string.format(
        "This is the workspace %s, not the one named for %s. "
            .. "Run `dev ws new %s` and work from there.",
        table.concat(names, ", "),
        short,
        short
    )
end

---Name the change a landing would carry.
---
---The working-copy commit must hold work, carry a description and have no conflicts.
---@param root the project root
---@return state the commit and change
---@return message a `vcs.Reason`, or why the working copy cannot land
function M.state(root: string): (check.State?, string?)
    local state: check.State?, message: string? = check.state(root)
    if not state then
        return nil, message
    end
    if vcs.backend(root) == vcs.GIT then
        local files = git_out(
            root,
            "diff-tree",
            "-m",
            "-r",
            "--root",
            "--no-commit-id",
            "--name-only",
            state.commit
        )
        local body = git_out(root, "log", "-1", "--format=%B", state.commit)
        if not files or not body then
            return nil, "Git could not read the HEAD commit of " .. root .. "."
        end
        if not files:match("%S") then
            return nil, M.EMPTY
        end
        if not body:match("%S") then
            return nil, "The working-copy commit has no description."
        end
        return state, nil
    end
    local out, code = os.capture(
        jj(root, "log", "-r", "@", "--no-graph", "-T", SHAPE_TEMPLATE),
        { stderr = "null" }
    )
    local kind, naming = out:match("^(%a+) (%a+)\n?$")
    if code ~= 0 or not kind then
        return nil, "The `jj` command could not read the working-copy commit of " .. root .. "."
    end
    if kind == "empty" then
        return nil, M.EMPTY
    end
    if naming == "bare" then
        return nil, "The working-copy commit has no description."
    end
    return state, nil
end

---The prose rules whose hits in a description print as advice and refuse nothing at land.
local ADVICE_ONLY: { [string]: boolean } = {
    [prose.Rule.GATE_WORD] = true,
    [prose.Rule.AS_REASON] = true,
    [prose.Rule.VAGUE_RECENCY] = true,
}

---One place where a commit description breaks a prose rule.
export type Finding = {
    ---the one-based line of the description
    line: number,
    ---the name of the rule
    rule: string,
    ---the text that broke the rule
    text: string,
    ---true when land refuses a description with this hit
    refuses: boolean,
}

---Read the description of a commit.
---@param root the project root
---@param commit the commit id
---@return the description, nil when the version control tool could not read it
function M.description(root: string, commit: string): string?
    if vcs.backend(root) == vcs.GIT then
        return git_out(root, "log", "-1", "--format=%B", commit)
    end
    return jj_out(root, "log", "-r", commit, "--no-graph", "-T", "description")
end

---Check the description of a commit as commit text.
---@param root the project root
---@param commit the commit id
---@return the hits in line order, nil when the description could not be read
function M.description_findings(root: string, commit: string): { Finding }?
    local text = M.description(root, commit)
    if text == nil then
        return nil
    end
    local found: { Finding } = {}
    for _, hit in prose.check(text, "commit") do
        found[#found + 1] = {
            line = hit.line,
            rule = hit.rule,
            text = hit.text,
            refuses = not ADVICE_ONLY[hit.rule],
        }
    end
    return found
end

---Describe one hit in a description, with what land does about it.
---@param finding the hit
---@return the line to print
function M.description_line(finding: Finding): string
    local verdict = if finding.refuses then "land refuses it" else "advice only"
    local advice = prose.advice(finding.rule)
    return `line {finding.line}: {finding.rule} "{finding.text}", {verdict}. {advice}`
end

---Count the hits that make land refuse.
---@param findings the hits
---@return how many refuse
function M.description_refusals(findings: { Finding }): number
    local count = 0
    for _, finding in findings do
        if finding.refuses then
            count += 1
        end
    end
    return count
end

---Write the body of the comment that keeps the hits in a description.
---@param commit the full commit id the description belongs to
---@param findings the hits, at least one
---@return the comment body
function M.description_record(commit: string, findings: { Finding }): string
    local refusals = M.description_refusals(findings)
    local lines = {
        `{core.DESCRIPTION_PREFIX} commit={commit} hits={#findings} refuses={refusals}`,
    }
    for _, finding in findings do
        lines[#lines + 1] = M.description_line(finding)
    end
    return table.concat(lines, "\n")
end

local function of_change(record: { change: string }, state: check.State): boolean
    return record.change == state.change
        or (state.resolved == true and record.change == review.NO_CHANGE)
end

---Name the change of a commit that a git checkout cannot name, from the card's own records.
---
---A git checkout reports no change id, while the records of a card built in a `jj` workspace carry
---one. The newest review or run record at the commit, or at a commit with the same patch, gives
---it. Every other state comes back as it was.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root
---@return the commit with the change the records name, or the state as given
function M.resolved(comments: { core.Comment }, state: check.State, root: string?): check.State
    if state.change ~= review.NO_CHANGE or not root then
        return state
    end
    local same = same_patch(root, state)
    for i = #comments, 1, -1 do
        local body = comments[i].body
        local reviewed: review.Record? = review.parse(body)
        local checked: check.Record? = if reviewed then nil else check.parse(body)
        local record = reviewed or checked
        if
            record
            and record.change ~= review.NO_CHANGE
            and not (checked and checked.mode == check.Mode.EXPECT_FAIL)
            and same(record.commit)
        then
            return { commit = state.commit, change = record.change, resolved = true }
        end
    end
    return state
end

local REVIEW_EXEMPT_KEY = "board.land.review_exempt_check"

export type Waiver = {
    ---the checks row prefix whose passing run waives the code and style reviews
    prefix: string,
    ---the card's checks rows
    rows: { string },
}

---Read the `[board.land] review_exempt_check` setting as trunk holds it.
---
---The landing change cannot set the key that waives its own reviews. A trunk config that cannot
---be read, a value that is no non-empty string and an unset key all give nil, so the reviews stay
---required.
---@param root the project root
---@param rows the card's checks rows
---@return waiver the row prefix and the rows, nil when unset
function M.review_waiver(root: string, rows: { string }): Waiver?
    local text = M.trunk_config(root)
    if not text then
        return nil
    end
    local prefix = config.get_text(root, REVIEW_EXEMPT_KEY, text)
    if type(prefix) ~= "string" or prefix == "" then
        return nil
    end
    return { prefix = prefix, rows = rows }
end

---Say whether the recorded check at a commit passed every row that starts with a prefix.
---
---A row starts with the prefix when it equals the prefix or continues it after a space, so the
---prefix `dev bump check` matches `dev bump check --all` and never `dev bump checkout`.
---
---Only the newest run record at the commit counts, as `checks_problem` reads it. The record must
---hold one row for each of the card's rows, with the fingerprint of the card's rows, and every
---row that starts with the prefix must have passed. A card with no such row, a failed, timed out
---or skipped one, a stale record, and a record at another commit or made with `--expect-fail`
---give false. A per-card record written by a union check reads the same as a single-card one.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param waiver the row prefix and the card's rows
---@return passed true when a row starts with the prefix and every such row passed
function M.row_passed(comments: { core.Comment }, state: check.State, waiver: Waiver?): boolean
    if not waiver or waiver.prefix == "" then
        return false
    end
    local latest: check.Record? = nil
    for _, comment in ipairs(comments) do
        local record: check.Record? = check.parse(comment.body)
        if record and record.commit == state.commit and record.mode == check.Mode.RUN then
            latest = record
        elseif not record then
            local commit, mode = check.unreadable(comment.body)
            if commit == state.commit and mode ~= check.Mode.EXPECT_FAIL then
                latest = nil
            end
        end
    end
    local rows = waiver.rows
    if not latest or #latest.rows ~= #rows or latest.sum ~= check.fingerprint(rows) then
        return false
    end
    local matched = false
    for i, row in ipairs(rows) do
        if row == waiver.prefix or row:sub(1, #waiver.prefix + 1) == waiver.prefix .. " " then
            if latest.rows[i].result ~= check.Result.PASS then
                return false
            end
            matched = true
        end
    end
    return matched
end

---Say whether the recorded check at a commit passed the rows the review waiver names.
---
---`row_passed` reads the check against the waiver's prefix.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param waiver the waiver, nil when the key is unset
---@return exempt true when the code and style reviews are waived
function M.reviews_waived(comments: { core.Comment }, state: check.State, waiver: Waiver?): boolean
    return M.row_passed(comments, state, waiver)
end

---Say whether a recorded review counts at the commit that would land.
---
---It counts when it is of the same change and sits at the commit, at an earlier commit with the
---same patch, or at the carried commit, whatever its verdict. A verdict that is not clean is
---`refused_reviews`' to name.
---@param record the review record
---@param state the commit that would land
---@param same whether a commit holds the same patch, from `same_patch`
---@param carried the commit whose reviews carry over, nil for none
---@return counts true when the review is current at the commit
function M.counts(
    record: review.Record,
    state: check.State,
    same: (commit: string) -> boolean,
    carried: string?
): boolean
    return of_change(record, state) and (same(record.commit) or record.commit == carried)
end

---List what the recorded reviews still lack for a commit.
---
---A kind is met by a review of that kind at the commit, by one at an earlier commit of the
---change whose patch is the same (an empty `jj interdiff`, read only when `root` is given), or
---by one of that kind on the change at another commit plus a recheck at this commit.
---
---A git state that names no change is resolved against the card's records first, as `resolved`
---does, when `root` is given, and a state already resolved comes back as it was.
---
---A waiver that `reviews_waived` accepts drops the code and style kinds, and nothing else.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets an identical earlier patch count
---@param waiver the row prefix and the card's rows from `review_waiver`, nil when unset
---@return missing one line per review that is absent
function M.missing_reviews(
    comments: { core.Comment },
    state: check.State,
    root: string?,
    waiver: Waiver?
): { string }
    state = M.resolved(comments, state, root)
    local waived = M.reviews_waived(comments, state, waiver)
    local same = same_patch(root, state)
    local reviews: { review.Record } = {}
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if record and of_change(record, state) then
            reviews[#reviews + 1] = record
        end
    end
    local function has_kind(
        kind: string,
        matches: (commit: string) -> boolean,
        of: string?
    ): boolean
        for _, record in ipairs(reviews) do
            if record.kind == kind and record.of == of and matches(record.commit) then
                return true
            end
        end
        return false
    end
    local function has_any(kind: string): boolean
        return has_kind(kind, function(): boolean
            return true
        end)
    end
    local function has_here(kind: string, of: string?): boolean
        for _, record in ipairs(reviews) do
            if record.kind == kind and record.of == of and M.counts(record, state, same) then
                return true
            end
        end
        return false
    end
    local missing: { string } = {}
    for _, kind in ipairs(review.OF_KINDS) do
        local required = table.find(review.REQUIRED_KINDS, kind) ~= nil
        if waived and required then
            continue
        end
        if not has_here(kind) and (required or has_any(kind)) then
            if not has_any(kind) then
                local subject = if state.change == review.NO_CHANGE
                    then "commit " .. M.short(state.commit)
                    else "change " .. state.change
                missing[#missing + 1] = string.format(
                    "No %s review of %s. Record one with `dev board review --kind %s`.",
                    kind,
                    subject,
                    kind
                )
            elseif not has_here(review.Kind.RECHECK, kind) then
                missing[#missing + 1] = string.format(
                    "The %s review is of an earlier commit than %s. "
                        .. "Record a recheck with "
                        .. "`dev board review --kind recheck --of %s --rev @`.",
                    kind,
                    M.short(state.commit),
                    kind
                )
            end
        end
    end
    return missing
end

---Say whether a record is a review of a seat or a recheck of it.
---@param record the review record
---@param seat the review kind the seat holds
---@return true for a review of the kind and a recheck that covers it
local function is_seat_record(record: review.Record, seat: string): boolean
    return record.kind == seat or (record.kind == review.Kind.RECHECK and record.of == seat)
end

---List the files that make a commit need a test review.
---
---A touched path under a test path counts, and so does a Rust file in `rust_tests`. Land and
---`dev board seat need` both decide the test seat through this list.
---@param touched the paths the commit touches
---@param test_paths the path prefixes that hold tests, which default to `tests/`
---@param rust_tests the Rust files whose test code the commit changes
---@return tests the test files, empty when the commit needs no test review
function M.test_files(
    touched: { string }?,
    test_paths: { string }?,
    rust_tests: { string }?
): { string }
    local tests: { string }, listed: { [string]: boolean } = {}, {}
    for _, path in ipairs(touched or {}) do
        if select.is_test_path(path, test_paths) then
            tests[#tests + 1] = path
            listed[path] = true
        end
    end
    for _, path in ipairs(rust_tests or {}) do
        if not listed[path] then
            tests[#tests + 1] = path
        end
    end
    return tests
end

export type MissingTestReviewOpts = {
    ---the project root, which lets an identical earlier patch count
    root: string?,
    ---the paths the commit touches
    touched: { string }?,
    ---the path prefixes that hold tests, which default to `tests/`
    test_paths: { string }?,
    ---the Rust files whose test code the commit changes
    rust_tests: { string }?,
    ---the commit whose reviews carry over
    carried: string?,
}

---Name the missing test review of a change that edits a test.
---
---A review of the test kind, or a recheck of it, at the commit, at an earlier commit with the
---same patch or at the carried commit meets it, whatever its verdict. A verdict that is not clean
---is `refused_reviews`' to name.
---
---A touched path under a test path counts, and so does a Rust file in `rust_tests`.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param opts the project root, the touched paths and the commit whose reviews carry over
---@return what is missing, nil when no test is touched or a test review is recorded
function M.missing_test_review(
    comments: { core.Comment },
    state: check.State,
    opts: MissingTestReviewOpts
): string?
    local tests = M.test_files(opts.touched, opts.test_paths, opts.rust_tests)
    if #tests == 0 then
        return nil
    end
    local same = same_patch(opts.root, state)
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if
            record
            and is_seat_record(record, review.Kind.TEST)
            and M.counts(record, state, same, opts.carried)
        then
            return nil
        end
    end
    local label = tests[1]
    if #tests > 1 then
        label = string.format("%s and %d more test files", tests[1], #tests - 1)
    end
    return string.format(
        "The change edits %s, and no test review is recorded at commit %s. "
            .. "Record one with `dev board review --kind test`.",
        label,
        M.short(state.commit)
    )
end

---Find the newest review of a seat, and say whether it counts at the commit that would land.
---
---A review of the seat or a recheck of it counts as `counts` says. The newest one that counts is
---preferred over a newer one that does not.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets an identical earlier patch count
---@param seat the review kind the seat holds
---@return record the review, nil when the seat has none on the change
---@return counted true when the review counts at the commit
function M.seat_review(
    comments: { core.Comment },
    state: check.State,
    root: string?,
    seat: string
): (review.Record?, boolean)
    state = M.resolved(comments, state, root)
    local same = same_patch(root, state)
    local newest: review.Record? = nil
    local current: review.Record? = nil
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if record and of_change(record, state) and is_seat_record(record, seat) then
            newest = record
            if M.counts(record, state, same) then
                current = record
            end
        end
    end
    return current or newest, current ~= nil
end

---Say whether the diff requires a seat.
---
---The test seat is required when the commit edits a test, as `missing_test_review` reads it. The
---code and style seats are required unless the review waiver dropped them.
---@param seat the review kind the seat holds
---@param waived true when `reviews_waived` accepts the waiver
---@param tests the test files from `test_files`
---@return required true when land asks for the seat
function M.seat_required(seat: string, waived: boolean, tests: { string }): boolean
    if seat == review.Kind.TEST then
        return #tests > 0
    end
    return not waived
end

---Say why a recheck of a seat has nothing to cover at a commit, if it has not.
---
---A seat whose newest counting review is clean has nothing to redo. A project that sets
---`require_recheck` needs a recheck after a clean review, so none is refused there. A recheck seat
---that holds a verdict of another patch is only cleared by a recheck, so none is refused then.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets an identical earlier patch count
---@param seat the review kind the seat holds
---@param seats the card's seats, nil when they are not read
---@return the reason, nil when a recheck is wanted
function M.seat_settled(
    comments: { core.Comment },
    state: check.State,
    root: string?,
    seat: string,
    seats: { core.Seat }?
): string?
    if root and config.get(root, M.REQUIRE_RECHECK_KEY) == true then
        return nil
    end
    local same = same_patch(root, state)
    for _, held in ipairs(seats or {}) do
        local revision = held.revision
        if
            held.name == review.seat(review.Kind.RECHECK, seat)
            and held.verdict ~= nil
            and not (revision ~= nil and same(revision))
        then
            return nil
        end
    end
    local record, counted = M.seat_review(comments, state, root, seat)
    if not record or not counted or record.verdict ~= review.Verdict.CLEAN then
        return nil
    end
    return `The {seat} review by {record.by} is clean at commit {M.short(record.commit)} and counts at commit {M.short(
        state.commit
    )}.`
end

---Say why a review of a seat is not worth dispatching at a commit, if it is not.
---
---A seat that `seat_settled` names has nothing to redo, and a card past its round cap takes no
---review at a commit that holds none.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets an identical earlier patch count
---@param seat the review kind the seat holds
---@param short the card's short id
---@param cap the review round cap
---@param seats the card's seats, nil when they are not read
---@return the reason, nil when a dispatch is allowed
function M.seat_refusal(
    comments: { core.Comment },
    state: check.State,
    root: string?,
    seat: string,
    short: string,
    cap: number,
    seats: { core.Seat }?
): string?
    return M.seat_settled(comments, state, root, seat, seats)
        or review.cap_refusal(short, comments, state.commit, cap)
end

---Build the key of a review slot from its kind and the kind it rechecks.
---@param kind a review kind
---@param of the kind a recheck covers
---@return key the slot's key
local function slot_key(kind: string, of: string?): string
    return kind .. "/" .. (of or "")
end

---List the reviews at a commit whose latest verdict of their kind is minor or needs-work.
---
---A first-round review of the commit or of an earlier commit with the same patch is superseded by
---a later clean recheck of its kind, which holds across a rebase that kept the patch.
---
---A git state that names no change is resolved against the card's records first, as `resolved`
---does, when `root` is given, and a state already resolved comes back as it was.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets a review of an identical earlier patch count
---@return refused one line per kind, naming the reviewer
function M.refused_reviews(
    comments: { core.Comment },
    state: check.State,
    root: string?
): { string }
    state = M.resolved(comments, state, root)
    local same = same_patch(root, state)
    local latest: { [string]: review.Record } = {}
    local cleared: { [string]: boolean } = {}
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if record and M.counts(record, state, same) then
            latest[slot_key(record.kind, record.of)] = record
            if record.kind == review.Kind.RECHECK and record.of then
                cleared[record.of] = record.verdict == review.Verdict.CLEAN
            elseif cleared[record.kind] ~= nil then
                cleared[record.kind] = false
            end
        end
    end
    local refused: { string } = {}
    local slots: { string } = {}
    for _, kind in ipairs(review.OF_KINDS) do
        slots[#slots + 1] = slot_key(kind)
        slots[#slots + 1] = slot_key(review.Kind.RECHECK, kind)
    end
    for _, slot in ipairs(slots) do
        local record = latest[slot]
        local superseded = record
            and record.kind ~= review.Kind.RECHECK
            and cleared[record.kind] == true
        if
            record
            and not superseded
            and (
                record.verdict == review.Verdict.NEEDS_WORK
                or record.verdict == review.Verdict.MINOR
            )
        then
            refused[#refused + 1] = string.format(
                "The %s review%s by %s at commit %s says %s. Fix it and record a clean review.",
                record.kind,
                record.of and " of " .. record.of or "",
                record.by,
                M.short(state.commit),
                tostring(record.verdict)
            )
        end
    end
    return refused
end

---Read the outcome number and the ticker's name from a tick record.
---@param body the comment body
---@return the outcome number, nil when the body is no tick record
---@return the ticker's name
local function tick_outcome(body: string): (string?, string?)
    if body:sub(1, #core.TICK_PREFIX) ~= core.TICK_PREFIX then
        return nil, nil
    end
    local ticker, outcome = body:sub(#core.TICK_PREFIX + 1):match("^ by=(%S+) outcome=(%d+)$")
    return outcome, ticker
end

export type SharedReview = {
    ---the review's kind, or `TICK_KIND` for a verifier tick
    kind: string,
    ---the reviewer's or ticker's name
    by: string,
    ---the name in the claim comment that shares the credential
    claimant: string,
    ---the ticked outcome's number, set on a tick only
    outcome: string?,
}

M.TICK_KIND = "tick"

---List the newest tick of each outcome that sits on a claimant's credential.
---@param comments the card's comments, oldest first
---@param claimant_of the claimant whose credential posted a comment, nil for none
---@return one per newest tick, in comment order
local function shared_ticks(
    comments: { core.Comment },
    claimant_of: (core.Comment) -> string?
): { SharedReview }
    local newest: { [string]: number } = {}
    for index, comment in ipairs(comments) do
        local outcome = tick_outcome(comment.body)
        if outcome then
            newest[outcome] = index
        end
    end
    local shared: { SharedReview } = {}
    for index, comment in ipairs(comments) do
        local outcome, ticker = tick_outcome(comment.body)
        local claimant = outcome and claimant_of(comment)
        if outcome and ticker and claimant and newest[outcome] == index then
            shared[#shared + 1] =
                { kind = M.TICK_KIND, by = ticker, claimant = claimant, outcome = outcome }
        end
    end
    return shared
end

---List the newest review of each kind and the newest tick of each outcome, whoever recorded them,
---that sit on a claimant's credential.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@return one per newest review and tick, reviews first, each in comment order
function M.shared_credentials(comments: { core.Comment }, state: check.State): { SharedReview }
    local claims: { { comment: core.Comment, claimant: string } } = {}
    for _, comment in ipairs(comments) do
        local claimant = core.last_claimant({ comment })
        if claimant and comment.who then
            claims[#claims + 1] = { comment = comment, claimant = claimant }
        end
    end
    local function claimant_of(posted: core.Comment): string?
        if not posted.who then
            return nil
        end
        for index = #claims, 1, -1 do
            if core.same_token(posted, claims[index].comment) then
                return claims[index].claimant
            end
        end
        return nil
    end
    local newest: { [string]: number } = {}
    for index, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if record and of_change(record, state) then
            newest[slot_key(record.kind, record.of)] = index
        end
    end
    local shared: { SharedReview } = {}
    for index, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        local claimant = record and claimant_of(comment)
        if
            record
            and claimant
            and of_change(record, state)
            and newest[slot_key(record.kind, record.of)] == index
        then
            shared[#shared + 1] = { kind = record.kind, by = record.by, claimant = claimant }
        end
    end
    for _, tick in ipairs(shared_ticks(comments, claimant_of)) do
        shared[#shared + 1] = tick
    end
    return shared
end

---List the kinds whose newest recheck at a commit, an identical earlier one or the carried one is
---clean.
---@param comments the card's comments, oldest first
---@param same whether a commit holds the same patch as the one that would land
---@param carried the commit whose reviews carry over, nil for none
---@return the kinds a recheck at the commit covers
local function rechecked_kinds(
    comments: { core.Comment },
    same: (commit: string) -> boolean,
    carried: string?
): { [string]: boolean }
    local newest: { [string]: review.Record } = {}
    for _, comment in ipairs(comments) do
        local record: review.Record? = review.parse(comment.body)
        if
            record
            and record.kind == review.Kind.RECHECK
            and record.of
            and record.commit
            and (same(record.commit) or record.commit == carried)
        then
            newest[record.of] = record
        end
    end
    local met: { [string]: boolean } = {}
    for kind, record in pairs(newest) do
        if record.verdict == review.Verdict.CLEAN then
            met[kind] = true
        end
    end
    return met
end

---List the review kinds that lack a clean recheck at the commit or an identical earlier
---one.
---
---A kind whose recheck command an earlier problem line already names adds no line.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param root the project root, which lets an identical earlier patch count
---@param reported the problem lines already found
---@return one line per kind with no clean recheck
function M.required_rechecks(
    comments: { core.Comment },
    state: check.State,
    root: string?,
    reported: { string }?
): { string }
    local met = rechecked_kinds(comments, same_patch(root, state))
    local missing: { string } = {}
    for _, kind in ipairs(review.REQUIRED_KINDS) do
        local recheck_row = `dev board review --kind recheck --of {kind} --rev @`
        local named = false
        for _, line in ipairs(reported or {}) do
            named = named or line:find(recheck_row, 1, true) ~= nil
        end
        if not met[kind] and not named then
            missing[#missing + 1] =
                `The project requires a clean recheck of every review kind before land, and the {kind} one is absent or not clean at commit {M.short(
                    state.commit
                )}. Record it with \`{recheck_row}\`.`
        end
    end
    return missing
end

export type SeatsProblemOpts = {
    ---an earlier commit whose reviews carry over to the commit
    carried: string?,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---the project root, which lets an identical earlier patch count
    root: string?,
    ---true when the code and style reviews are waived
    waived: boolean?,
}

---Say whether a seat belongs to a review kind that a waiver drops.
---@param name the seat's name
---@return true for the code, style and recheck seats of those kinds
local function waivable_seat(name: string?): boolean
    for _, kind in ipairs(review.REQUIRED_KINDS) do
        if name == kind or name == review.seat(review.Kind.RECHECK, kind) then
            return true
        end
    end
    return name == review.Kind.RECHECK
end

---Say whether an unanswered recheck seat has nothing to recheck (the seats it covers approved the
---commit that would land).
---
---A waiver drops the code and style seats, so a waived card asks only the seat the recheck covers.
---@param name the seat's name
---@param covers the kind a per-kind recheck seat covers, nil for any other seat
---@param approved the names of the seats that approved the commit
---@param waived true when the code and style reviews are waived
---@return true for a recheck seat whose covered and, unless waived, code and style seats approved
local function recheck_unneeded(
    name: string?,
    covers: string?,
    approved: { [string]: boolean },
    waived: boolean?
)
    if covers == nil and name ~= review.Kind.RECHECK then
        return false
    end
    if not waived then
        for _, kind in ipairs(review.REQUIRED_KINDS) do
            if not approved[kind] then
                return false
            end
        end
    end
    return covers == nil or approved[covers] == true
end

---List the seats that do not approve the commit that would land.
---
---A seat that answered an earlier commit whose interdiff against the commit is empty (read only
---when `root` is given) is as current as one that answered the commit. A seat of the code or
---style kind that approved or asked for changes at any other earlier commit counts as met when
---a clean recheck of its kind is recorded at the commit, at the carried commit or at an earlier
---commit with the same patch. A seat that asks for changes at the commit, at an earlier commit,
---the carried one and one with the same patch included, is met in the same way.
---A recheck seat of a kind, named `recheck-` and the kind, is met by a recheck of that kind in the
---same way. A seat named `recheck`, which a board made before the per-kind seats still copies onto
---each card, is met when the newest recheck of every kind is clean.
---A recheck seat that is held and has no verdict has nothing to recheck, and passes, when the code
---and style seats and the seat it covers approved the commit, the carried one or one with the same
---patch. A recheck seat with a verdict never passes that way.
---
---With `opts.waived` the code and style seats and their recheck seats are skipped, and the test
---seats stay. A held `recheck-test` seat with no verdict then passes when the test seat approved
---the commit, the carried one or one with the same patch, whatever the skipped seats hold.
---@param seats the card's seats
---@param commit the full commit id that would land
---@param opts the carried commit, the card's comments and the project root
---@return problems one reason per seat, empty when every seat approved
function M.seats_problem(seats: { core.Seat }, commit: string, opts: SeatsProblemOpts): { string }
    local same = same_patch(opts.root, { commit = commit, change = "-" })
    local rechecked = rechecked_kinds(opts.comments, same, opts.carried)
    local approved: { [string]: boolean } = {}
    for _, seat in ipairs(seats) do
        local revision = seat.revision
        if
            seat.name
            and seat.verdict == review.SeatVerdict.APPROVED
            and revision ~= nil
            and (revision == commit or revision == opts.carried or same(revision))
        then
            approved[seat.name] = true
        end
    end
    local problems: { string } = {}
    for _, seat in ipairs(seats) do
        if opts.waived and waivable_seat(seat.name) then
            continue
        end
        local label = "reviewer seat " .. (seat.name or "?")
        local revision = seat.revision
        local stale = revision ~= nil and revision ~= opts.carried and not same(revision)
        local covers = seat.name and seat.name:match("^" .. review.Kind.RECHECK .. "%-(.+)$")
        local held = revision ~= nil
        local covered = held and rechecked[covers or seat.name] == true
        if held and seat.name == review.Kind.RECHECK then
            covered = true
            for _, kind in ipairs(review.REQUIRED_KINDS) do
                covered = covered and rechecked[kind] == true
            end
        end
        local reason: string? = nil
        if seat.verdict == review.SeatVerdict.CHANGES_NEEDED then
            if not covered then
                reason = string.format("The %s asks for changes.", label)
            end
        elseif seat.verdict ~= review.SeatVerdict.APPROVED then
            local unneeded = seat.verdict == nil
                and recheck_unneeded(seat.name, covers, approved, opts.waived)
            if (seat.verdict ~= nil or seat.holder ~= nil) and not unneeded then
                reason = string.format("The %s has not answered.", label)
            end
        elseif revision == nil or (stale and not covered) then
            reason = string.format(
                "The %s approved commit %s, not the commit %s that would land.",
                label,
                seat.revision and M.short(seat.revision) or "none",
                M.short(commit)
            )
        end
        if reason then
            problems[#problems + 1] = reason
        end
    end
    return problems
end

---Say whether the newest run of the checks at a commit passed every row.
---
---A record made with `--expect-fail` never counts.
---@param comments the card's comments, oldest first
---@param state the commit that would land
---@param rows the card's checks rows
---@return problem what is missing, nil when every row passed
function M.checks_problem(comments: { core.Comment }, state: check.State, rows: { string }): string?
    if #rows == 0 then
        return "The card has no checks rows. Nothing proves the change."
    end
    local latest: check.Record?, unreadable: boolean? = nil, nil
    for _, comment in ipairs(comments) do
        local record: check.Record? = check.parse(comment.body)
        if record and record.commit == state.commit and record.mode == check.Mode.RUN then
            latest, unreadable = record, false
        elseif not record then
            local commit, mode = check.unreadable(comment.body)
            if commit == state.commit and mode ~= check.Mode.EXPECT_FAIL then
                latest, unreadable = nil, true
            end
        end
    end
    if not latest and unreadable then
        return string.format(
            "A check record exists at commit %s but could not be read. "
                .. "It proves nothing. Run `dev board check` again.",
            M.short(state.commit)
        )
    end
    if not latest then
        return string.format(
            "No run of `dev board check` is recorded at commit %s. "
                .. "Run it on this commit. A `--expect-fail` record does not count.",
            M.short(state.commit)
        )
    end
    if #latest.rows ~= #rows then
        return string.format(
            "The newest check run at commit %s has %d rows and the card has %d. "
                .. "Run `dev board check` again.",
            M.short(state.commit),
            #latest.rows,
            #rows
        )
    end
    if latest.sum ~= check.fingerprint(rows) then
        return string.format(
            "The checks rows changed since the newest check run at commit %s. "
                .. "Run `dev board check` again.",
            M.short(state.commit)
        )
    end
    local bad: { string } = {}
    for i, row in ipairs(latest.rows) do
        local result = row.result
        if result ~= check.Result.PASS and result ~= check.Result.NOT_RUN then
            bad[#bad + 1] = string.format("Row %d, `%s`, ended with %s.", i, rows[i], result)
        end
    end
    if #bad > 0 then
        return string.format(
            "The newest check run at commit %s did not pass every row. %s",
            M.short(state.commit),
            table.concat(bad, " ")
        )
    end
    return nil
end

---Fetch a remote, retrying once when the ssh agent refuses the signature.
---
---A fetch that runs past the limit returns code 124. After a timeout or a second refusal the
---output is led by what the owner must do.
---@param root the project root, a jj project
---@param remote_name the remote to fetch
---@return output what the fetch wrote
---@return code the exit status of the last attempt
local function fetch(root: string, remote_name: string): (string, number)
    local argv: { string }
    if vcs.backend(root) == vcs.GIT then
        argv = vcs.with(vcs.base(root, vcs.GIT), "fetch", remote_name)
    else
        argv = jj(root, "git", "fetch", "--remote", remote_name)
    end
    local seconds = tonumber(os.getenv("DEV_LAND_FETCH_SECONDS")) or FETCH_SECONDS
    local out: string, code: number, refused: boolean
    for _ = 1, FETCH_ATTEMPTS do
        out, code = os.capture_timed(argv, seconds, { merge = true })
        refused = out:find(KEY_REFUSAL, 1, true) ~= nil
        if code == 0 or not refused then
            break
        end
    end
    if code == FETCH_TIMEOUT_CODE then
        local hint = "The fetch ran past %d seconds. The hardware key may be waiting for a touch. "
            .. "Touch it and run `dev board land` again.\n%s"
        return string.format(hint, seconds, out), code
    end
    if code ~= 0 and refused then
        local hint = "The ssh agent refused the signature twice. "
            .. "Touch the hardware key and run `dev board land` again.\n"
        return hint .. out, code
    end
    return out, code
end

local function parent_on_trunk(root: string, opts: { behind_tip: boolean? }?): boolean
    local parents = os.capture(jj(root, "log", "-r", "@-", "--no-graph", "-T", COMMIT_TEMPLATE), {
        stderr = "null",
    })
    local revset = opts and opts.behind_tip and "@- & ::trunk()" or "@- & trunk()"
    local on_trunk = os.capture(
        jj(root, "log", "-r", revset, "--no-graph", "-T", COMMIT_TEMPLATE),
        { stderr = "null" }
    )
    return count_lines(parents) == 1 and on_trunk == parents
end

---Say that the change may be a stack, which land refuses.
---@param root the project root
---@return note a sentence when the parent is off trunk, else nil
function M.stack_note(root: string): string?
    if vcs.backend(root) ~= vcs.JJ or parent_on_trunk(root, { behind_tip = true }) then
        return nil
    end
    local found = forge.resolve(root)
    if found then
        local _, code = fetch(root, found.remote)
        if code == 0 and parent_on_trunk(root, { behind_tip = true }) then
            return nil
        end
    end
    return "The parent of this change is not on trunk. "
        .. "Land refuses it when that parent is unlanded, so "
        .. "squash the commits into one change before the final check."
end

local function base_revset(commit: string): string
    return `heads((::{commit}-) ~ ({BARE_LINK}))`
end

local function git_parents(root: string, rev: string): { string }?
    local out = git_out(root, "rev-list", "--parents", "-n", "1", rev)
    if out == nil then
        return nil
    end
    local parents: { string } = {}
    for id in out:gmatch("%x+") do
        parents[#parents + 1] = id
    end
    table.remove(parents, 1)
    return parents
end

local function git_parent_on_trunk(root: string, remote_name: string): (boolean?, string?)
    local ref, why = vcs.remote_trunk(root, remote_name)
    if not ref then
        return nil, "The remote " .. (why or "") .. "."
    end
    local trunk = git_out(root, "rev-parse", "--verify", ref .. "^{commit}")
    local parents = git_parents(root, "HEAD")
    if not trunk or not parents then
        return nil, "Git could not read the parent of the working-copy commit or " .. ref .. "."
    end
    return #parents == 1 and parents[1] == trunk:match("^%x+"), nil
end

---Fetch the remote of record and say whether the change still sits on trunk.
---@param root the project root
---@return problem what is wrong, nil when the change's parent is the current trunk
function M.trunk_problem(root: string): string?
    local found, why = forge.resolve(root)
    if not found then
        return "Trunk cannot be compared. " .. command.vcs_sentence(why or "", root)
    end
    local out, code = fetch(root, found.remote)
    if code ~= 0 then
        return string.format(
            "The fetch from %s failed. Trunk cannot be compared.\n%s",
            found.remote,
            out
        )
    end
    if vcs.backend(root) == vcs.GIT then
        local on_trunk, read_why = git_parent_on_trunk(root, found.remote)
        if on_trunk == nil then
            return "Trunk cannot be compared. " .. (read_why or "")
        end
        if not on_trunk then
            return "Trunk has moved since the change was built. Rebase it onto the remote trunk, "
                .. "then record the reviews and run `dev board check` again."
        end
        return nil
    end
    if not parent_on_trunk(root) then
        return "Trunk has moved since the change was built. "
            .. "Rebase it onto `trunk()`, then record the reviews and run `dev board check` again."
    end
    return nil
end

local function ci_ps(root: string, ...: string): unknown
    local argv: { string } = { "ci", "-C", root, "ps", ... }
    argv[#argv + 1] = "--json"
    local out, code = os.capture(argv, { stderr = "null" })
    local doc: unknown = code == 0 and json.decode(out)
    return if type(doc) == "table" then doc else nil
end

local function started_at(run: unknown): number
    local created = shape.field(run, "created_at")
    if type(created) == "number" then
        return created
    end
    return 0
end

local function newest_run(runs: { unknown }, digits: string): unknown
    local newest: unknown = nil
    for _, run in ipairs(runs) do
        local source = shape.field(run, "source")
        if type(source) == "string" and source:sub(-COMMIT_CHARS) == digits then
            if not newest or started_at(run) > started_at(newest) then
                newest = run
            end
        end
    end
    return newest
end

local function failed_jobs(root: string, run: string): { string }
    local doc = ci_ps(root, run)
    local names: { string } = {}
    for _, job in ipairs(shape.items(shape.field(doc, "jobs"))) do
        local name = shape.field(job, "job")
        if shape.field(job, "state") == "failed" and type(name) == "string" then
            names[#names + 1] = name
        end
    end
    return names
end

export type ChangeRunProblemOpts = {
    ---true to refuse a run still going
    require_run: boolean?,
}

---Say whether the gerrit change run of the commit failed, or is still going when the project
---requires finished runs.
---
---Outside gerrit it finds nothing to refuse. None at all never refuses here, and the second value
---says so. The third value is true when a run of the commit exists, false when the lookup found
---none, and nil when nothing was looked up.
---@param root the project root
---@param commit the commit to land
---@param opts the optional refusals
---@return problem the refusal, nil when the run passed or none was found
---@return seen the line that says what was found instead, nil outside gerrit
---@return found whether a run of the commit exists, nil when nothing was looked up
function M.change_run_problem(
    root: string,
    commit: string,
    opts: ChangeRunProblemOpts?
): (string?, string?, boolean?)
    local found = forge.resolve(root)
    if not found or found.kind ~= forge.Kind.GERRIT then
        return nil, nil, nil
    end
    local backend = vcs.backend(root)
    local url = backend and vcs.config(root, backend, "remote." .. found.remote .. ".url") or ""
    local _, _, project = abandon.parse_url(url)
    if not project then
        return nil,
            "No change run was looked up. The remote "
                .. found.remote
                .. " is not ssh://host/project.",
            nil
    end
    if not ciclient.reachable() then
        return nil, "No change run was looked up. `ci --json --version` gave no protocol.", nil
    end
    local project_flag = ciclient.project_flag()
    local runs = shape.field(ci_ps(root, "-a", project_flag, project, "-n", RUN_HISTORY), "runs")
    if type(runs) ~= "table" then
        return nil, "No change run was looked up. `ci ps -a` failed.", nil
    end
    local digits = commit:sub(1, COMMIT_CHARS)
    local newest = newest_run(shape.items(runs), digits)
    if not newest then
        return nil, "No change run of commit " .. digits .. " was found.", false
    end
    local status = shape.field(newest, "status")
    local run = tostring(shape.field(newest, "run"))
    local going = status == "running" or status == "queued"
    if going and opts and opts.require_run then
        return string.format(
            "The change run %s of commit %s is still going. Wait for it to finish, or land with "
                .. "`--ignore-change-run REASON`.",
            run,
            digits
        ),
            nil,
            true
    end
    if status ~= "failed" then
        return nil,
            string.format(
                "The change run %s of commit %s is %s, so it does not stop the landing.",
                run,
                digits,
                tostring(status)
            ),
            true
    end
    local jobs = failed_jobs(root, run)
    return string.format(
        "The change run %s of commit %s failed%s. Read it with `ci logs %s`, fix it and upload "
            .. "again, or land with `--ignore-change-run REASON`.",
        run,
        digits,
        #jobs > 0 and (" in " .. table.concat(jobs, ", ")) or "",
        run
    ),
        nil,
        true
end

---Say why a commit that a rebase rewrote may not land, from its gerrit change run.
---
---It judges the rebased commit as `change_run_problem` does with finished runs required, and also
---refuses when no run of it exists. The rebase left the run of the earlier commit behind.
---@param root the project root
---@param commit the rebased commit to land
---@return problem the refusal, nil when the run passed or nothing was looked up
---@return seen the line that says what was found instead, nil outside gerrit
function M.rebased_run_problem(root: string, commit: string): (string?, string?)
    local problem, seen, found = M.change_run_problem(root, commit, { require_run = true })
    if problem or found ~= false then
        return problem, seen
    end
    return string.format(
        "The rebase moved the commit, and no change run of the rebased commit %s exists. Upload "
            .. "it with `jj submit` and wait for its run, or land with "
            .. "`--ignore-change-run REASON`.",
        commit:sub(1, COMMIT_CHARS)
    ),
        nil
end

---Add the reason a failed change run was ignored to a done note.
---@param note the done note
---@param ignore the reason given with `--ignore-change-run`
---@return note the note, with the reason when one was given
function M.ignored_run_note(note: string, ignore: string?): string
    if not ignore then
        return note
    end
    local reason = ignore:gsub("%.$", "")
    return string.format("%s The change run check was skipped: %s.", note, reason)
end

local function git_rebase(root: string, remote_name: string): (boolean?, string?)
    local on_trunk, why = git_parent_on_trunk(root, remote_name)
    if on_trunk == nil then
        return nil, "Trunk cannot be compared. " .. (why or "")
    end
    if on_trunk then
        return false, nil
    end
    local ref = assert(vcs.remote_trunk(root, remote_name))
    local parents = git_parents(root, "HEAD")
    if not parents or #parents ~= 1 then
        return nil, "The HEAD commit is a merge or has no parent. Git cannot rebase it onto trunk."
    end
    local stacked = git_out(root, "rev-list", "--count", ref .. "..HEAD~1")
    if not stacked or stacked:match("^0%s*$") == nil then
        return nil, "The change sits on an unlanded parent. Land the parent first."
    end
    local out, code =
        os.capture(vcs.with(vcs.base(root, vcs.GIT), "rebase", ref), { stderr = "stdout" })
    if code ~= 0 then
        os.capture(vcs.with(vcs.base(root, vcs.GIT), "rebase", "--abort"), { stderr = "null" })
        return nil, "The rebase onto trunk failed. " .. out
    end
    return true, nil
end

type Child = {
    ---the workspace's name
    name: string,
    ---the folder the workspace sits in
    path: string,
}

local function child_workspaces(root: string, revset: string?): { Child }?
    local out = jj_out(
        root,
        "log",
        "-r",
        revset or "descendants(@) ~ @",
        "--no-graph",
        "-T",
        'working_copies.map(|w| w.name() ++ "\\n").join("")'
    )
    if out == nil then
        return nil
    end
    local children: { Child }, seen: { [string]: boolean } = {}, {}
    for printed in out:gmatch("[^\n]+") do
        local name = printed
        if printed:sub(1, 1) == '"' and printed:sub(-1) == '"' then
            name = printed:sub(2, -2):gsub("\\(.)", "%1")
        end
        local path = jj_out(root, "workspace", "root", "--name", name)
        if path == nil then
            return nil
        end
        if not seen[name] then
            seen[name] = true
            local child = { name = name, path = path:gsub("\n$", "") }
            jj_out(child.path, "log", "-r", "@", "--no-graph", "-T", "''")
            children[#children + 1] = child
        end
    end
    return children
end

local UPDATE_STALE = "Run `jj workspace update-stale` there."

local function update_child(root: string, child: Child): string
    local name = child.name:gsub('[\\"]', "\\%0")
    local conflict = jj_out(root, "log", "-r", `"{name}"@`, "--no-graph", "-T", 'conflict ++ "\\n"')
    if conflict == nil or conflict:find("true", 1, true) then
        return string.format(
            "Left the workspace %s at %s alone: its commit has conflicts after the rebase. %s",
            child.name,
            child.path,
            UPDATE_STALE
        )
    end
    local out, code = os.capture(jj(child.path, "workspace", "update-stale"), { stderr = "stdout" })
    if code ~= 0 then
        return string.format(
            "The workspace %s at %s could not be updated. %s %s",
            child.name,
            child.path,
            UPDATE_STALE,
            out
        )
    end
    return string.format(
        "Moved the workspace %s at %s onto the rebased commit.",
        child.name,
        child.path
    )
end

---Fetch the remote of record and rebase the working-copy change onto trunk when it sits elsewhere.
---
---The change's descendants move with it, and each workspace whose working copy sat on it is updated
---unless its commit has conflicts.
---@param root the project root
---@return rebased true when the change moved, false when it already sat on trunk
---@return problem why trunk could not be read or the rebase failed
---@return notes one sentence for each workspace the rebase moved or left alone
function M.rebase(root: string): (boolean?, string?, { string }?)
    local UNLANDED = "::@- ~ ::trunk()"
    local found, why = forge.resolve(root)
    if not found then
        return nil, "Trunk cannot be compared. " .. command.vcs_sentence(why or "", root), nil
    end
    local out, code = fetch(root, found.remote)
    if code ~= 0 then
        return nil,
            string.format(
                "The fetch from %s failed. Trunk cannot be compared.\n%s",
                found.remote,
                out
            ),
            nil
    end
    if vcs.backend(root) == vcs.GIT then
        local rebased, problem = git_rebase(root, found.remote)
        return rebased, problem, nil
    end
    if parent_on_trunk(root) then
        return false, nil, nil
    end
    local stacked = os.capture(
        jj(root, "log", "-r", `({UNLANDED}) ~ ({BARE_LINK})`, "--no-graph", "-T", COMMIT_TEMPLATE),
        { stderr = "null" }
    )
    if stacked ~= "" then
        return nil, "The change sits on an unlanded parent. Land the parent first.", nil
    end
    local bare = jj_out(
        root,
        "log",
        "-r",
        `({UNLANDED}) & ({BARE_LINK})`,
        "--no-graph",
        "-T",
        COMMIT_TEMPLATE
    )
    if bare == nil then
        return nil, "The `jj` command could not read the empty parents of the change.", nil
    end
    local ids: { string } = {}
    for id in bare:gmatch("%x+") do
        ids[#ids + 1] = id
    end
    if #ids > 0 then
        out, code = os.capture(jj(root, "abandon", table.unpack(ids)), { stderr = "stdout" })
        if code ~= 0 then
            return nil, "The empty parent could not be abandoned. " .. out, nil
        end
    end
    local children = child_workspaces(root)
    if children == nil then
        return nil, "The `jj` command could not read the workspaces that sit on the change.", nil
    end
    out, code = os.capture(jj(root, "rebase", "-s", "@", "-d", "trunk()"), { stderr = "stdout" })
    if code ~= 0 then
        return nil, "The rebase onto trunk failed. " .. out, nil
    end
    local notes: { string } = {}
    for _, child in ipairs(children) do
        notes[#notes + 1] = update_child(root, child)
    end
    return true, nil, notes
end

local function file_set(out: string): { [string]: boolean }
    local set: { [string]: boolean } = {}
    for line in out:gmatch("[^\n]+") do
        set[line] = true
    end
    return set
end

export type UncarriedProblemOpts = {
    ---the project root
    root: string,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---the checked commit and the change id
    at: check.State,
    ---the card's checks rows
    rows: { string },
    ---the row prefix and rows of `review_waiver`, nil when the key is unset
    waiver: Waiver?,
}

---@param opts the checked commit and the card's records
---@return problem what the checked commit lacks, nil when it lacks nothing
local function uncarried_problem(opts: UncarriedProblemOpts): string?
    local problem = M.checks_problem(opts.comments, opts.at, opts.rows)
    if problem then
        return problem
    end
    local lacking = M.missing_reviews(opts.comments, opts.at, opts.root, opts.waiver)
    if #lacking > 0 then
        return table.concat(lacking, " ")
    end
    local refused = M.refused_reviews(opts.comments, opts.at, opts.root)
    if #refused > 0 then
        return table.concat(refused, " ")
    end
    return nil
end

local function checked_commits(
    root: string,
    comments: { core.Comment },
    state: check.State,
    rows: { string },
    waiver: Waiver?
): ({ string }, { string }, string?)
    local found: { string }, partial: { string }, seen: { [string]: boolean }, why: string? =
        {}, {}, {}, nil
    for i = #comments, 1, -1 do
        local record: check.Record? = check.parse(comments[i].body)
        if
            record
            and record.mode == check.Mode.RUN
            and of_change(record, state)
            and record.commit ~= state.commit
            and not seen[record.commit]
        then
            seen[record.commit] = true
            local at: check.State =
                { commit = record.commit, change = state.change, resolved = state.resolved }
            local problem = uncarried_problem({
                root = root,
                comments = comments,
                at = at,
                rows = rows,
                waiver = waiver,
            })
            if problem then
                why = why
                    or string.format(
                        "The check at commit %s cannot carry over to this commit. %s",
                        M.short(record.commit),
                        problem
                    )
                if not M.checks_problem(comments, at, rows) then
                    partial[#partial + 1] = record.commit
                end
            else
                found[#found + 1] = record.commit
            end
        end
    end
    return found, partial, why
end

local function git_carry_problem(
    root: string,
    state: check.State,
    commit: string
): (string?, boolean?)
    local label = M.short(commit)
    local parents = git_parents(root, commit)
    if parents == nil then
        return string.format("Git could not read the checked commit %s.", label), true
    end
    local code = 1
    if #parents == 1 then
        local _, status = os.capture(
            vcs.with(
                vcs.base(root, vcs.GIT),
                "merge-base",
                "--is-ancestor",
                parents[1],
                state.commit .. "^"
            ),
            { stderr = "null" }
        )
        code = status
    end
    if code ~= 0 and code ~= 1 then
        return string.format("Git could not read the ancestor of the checked commit %s.", label),
            true
    end
    if code == 1 then
        return string.format(
            "The checked commit %s does not sit on a single ancestor of trunk.",
            label
        ),
            nil
    end
    if not identical(root, commit, state) then
        return string.format(
            "This commit differs from the checked commit %s. Run `dev board check` again.",
            label
        ),
            nil
    end
    return nil, nil
end

local function parent_landed(root: string, base_rev: string): string?
    local change = jj_out(root, "log", "-r", base_rev, "--no-graph", "-T", 'change_id ++ "\\n"')
    local id = change and change:match("%S+")
    if not id then
        return nil
    end
    local landed =
        jj_out(root, "log", "-r", `change_id({id}) & ::@-`, "--no-graph", "-T", COMMIT_TEMPLATE)
    if landed == nil then
        return nil
    end
    return landed:match("%S+") or ""
end

local function carry_problem(root: string, state: check.State, commit: string): (string?, boolean?)
    if vcs.backend(root) == vcs.GIT then
        return git_carry_problem(root, state, commit)
    end
    local label = M.short(commit)
    local change = jj_out(root, "log", "-r", commit, "--no-graph", "-T", 'change_id ++ "\\n"')
    if change == nil then
        return string.format("The `jj` command could not read the checked commit %s.", label), true
    end
    if change ~= state.change .. "\n" then
        return string.format(
            "The checked commit %s is not of change %s in this repo.",
            label,
            state.change
        ),
            nil
    end
    local base_rev = base_revset(commit)
    local base = jj_out(root, "log", "-r", base_rev, "--no-graph", "-T", COMMIT_TEMPLATE)
    if base == nil then
        return string.format(
            "The `jj` command could not read the parent of the checked commit %s.",
            label
        ),
            true
    end
    local ancestor = count_lines(base) == 1
        and jj_out(root, "log", "-r", base_rev .. " & ::@-", "--no-graph", "-T", COMMIT_TEMPLATE)
    if ancestor ~= nil and ancestor ~= base and count_lines(base) == 1 then
        local landed = parent_landed(root, base_rev)
        if landed == nil then
            ancestor = nil
        elseif landed ~= "" then
            ancestor = base
        end
    end
    if ancestor == nil then
        return string.format(
            "The `jj` command could not read the ancestor of the checked commit %s.",
            label
        ),
            true
    end
    if ancestor ~= base then
        return string.format(
            "The checked commit %s does not sit on a single ancestor of trunk.",
            label
        ),
            nil
    end
    local differs = interdiff(root, commit, state.commit)
    if differs == nil then
        return string.format(
            "The `jj` command could not compare the checked commit %s with this one.",
            label
        ),
            true
    end
    if differs ~= "" then
        return string.format(
            "This commit differs from the checked commit %s. Run `dev board check` again.",
            label
        ),
            nil
    end
    return nil, nil
end

local function sorted_set(set: { [string]: boolean }): { string }
    local paths: { string } = {}
    for path in pairs(set) do
        paths[#paths + 1] = path
    end
    table.sort(paths)
    return paths
end

local function sorted_paths(root: string, rev: string, template: string): { string }?
    local out = jj_out(root, "log", "-r", rev, "--no-graph", "-T", template)
    if not out then
        return nil
    end
    return sorted_set(file_set(out))
end

type PathsOpts = {
    ---true to list only the files the commit adds
    only_added: boolean?,
    ---true to list the source of a moved or copied file as well
    with_sources: boolean?,
    ---a commit to compare the revision with, in place of the revision's own parents
    from: string?,
}

local function git_paths(root: string, rev: string, opts: PathsOpts): { string }?
    local only_added = opts.only_added
    local args =
        { "diff-tree", "-m", "-r", "--root", "--no-commit-id", "-M", "--name-status", "-z" }
    if opts.from then
        args[#args + 1] = opts.from
    end
    args[#args + 1] = rev
    local out = git_out(root, table.unpack(args))
    if not out then
        return nil
    end
    local words: { string } = {}
    for word in out:gmatch("([^%z]+)") do
        words[#words + 1] = word
    end
    local set: { [string]: boolean } = {}
    local i = 1
    while i <= #words do
        local kind = words[i]:sub(1, 1)
        local moved = kind == "R" or kind == "C"
        local path = words[i + (moved and 2 or 1)]
        if path and (not only_added or (kind ~= "M" and kind ~= "T" and kind ~= "D")) then
            set[path] = true
            if moved and opts.with_sources then
                set[words[i + 1]] = true
            end
        end
        i = i + (moved and 3 or 2)
    end
    return sorted_set(set)
end

---List the files a commit adds, a moved or copied file counting at its new path.
---@param root the project root
---@param rev the revset of one jj commit or the id of one git commit
---@return paths the sorted paths, nil when the files could not be read
function M.added(root: string, rev: string): { string }?
    if vcs.backend(root) == vcs.GIT then
        return git_paths(root, rev, { only_added = true })
    end
    local ADDED_TEMPLATE = 'self.diff().files().filter(|f| f.status() != "modified" && '
        .. 'f.status() != "removed").map(|f| f.target().path() ++ "\\n").join("")'
    return sorted_paths(root, rev, ADDED_TEMPLATE)
end

---List the files a commit touches, a moved or copied file counting at both paths.
---@param root the project root
---@param rev the revset of one jj commit or the id of one git commit
---@return paths the sorted paths, nil when they could not be read
function M.touched_with_sources(root: string, rev: string): { string }?
    if vcs.backend(root) == vcs.GIT then
        return git_paths(root, rev, { with_sources = true })
    end
    local template = 'self.diff().files().map(|f| f.source().path() ++ "\\n" ++ '
        .. 'f.target().path() ++ "\\n").join("")'
    return sorted_paths(root, rev, template)
end

---List the files the working-copy commit touches, a moved or copied file counting at both paths.
---@param root the project root
---@return paths the sorted paths, nil when they could not be read
function M.card_touched(root: string): { string }?
    return M.touched_with_sources(root, vcs.backend(root) == vcs.GIT and "HEAD" or "@")
end

---List the files a commit touches, a moved or copied file counting at its new path.
---@param root the project root
---@param rev the revset of one jj commit or the id of one git commit
---@return paths the sorted paths, nil when the files could not be read
function M.touched(root: string, rev: string): { string }?
    if vcs.backend(root) == vcs.GIT then
        return git_paths(root, rev, {})
    end
    local TOUCHED_TEMPLATE = 'self.diff().files().map(|f| f.target().path() ++ "\\n").join("")'
    return sorted_paths(root, rev, TOUCHED_TEMPLATE)
end

export type StackEntry = {
    ---the card's id
    card: string,
    ---the card's verified commit
    commit: string,
}

export type StackKept = {
    ---the card's id
    card: string,
    ---the card's commit on the stack
    commit: string,
    ---the verified commit the stacked one came from
    verified: string,
}

export type StackDropped = {
    ---the card's id
    card: string,
    ---why the card is left out, as a sentence
    reason: string,
    ---the cause: `unreadable`, `overlap`, `conflict` or `failed`
    kind: string,
}

export type Stacked = {
    ---the cards on the stack, bottom first
    kept: { StackKept },
    ---the cards left out, in the order given
    dropped: { StackDropped },
    ---one sentence for each workspace the stack moved or left alone
    notes: { string },
}

type Stacker = {
    ---put a commit on top of the stack, giving its new id, or why it cannot and the kind
    add: (commit: string) -> (string?, string?, string?),
    ---remove what the stack was built in
    finish: () -> (),
}

local KIND_UNREADABLE = "unreadable"
local KIND_OVERLAP = "overlap"
local KIND_CONFLICT = "conflict"
local KIND_FAILED = "failed"

---The root files that never count as a path clash, as `docs/` does not either.
local SHARED_NAMES: { [string]: boolean } = {
    ["README.md"] = true,
    ["CLAUDE.md"] = true,
    ["AGENTS.md"] = true,
}

local function shared_path(path: string): boolean
    return path:find("^docs/") ~= nil or SHARED_NAMES[path] == true
end

local function trimmed(text: string): string
    return (text:gsub("%s+$", ""))
end

local function jj_stacker(root: string, notes: { string }): Stacker
    local tip = TRUNK_REVSET
    local broken = false
    local function add(commit: string): (string?, string?, string?)
        -- Refuse once an earlier revert failed
        if broken then
            return nil,
                "an earlier card left the repo in a state that could not be restored",
                KIND_FAILED
        end

        -- Read the change id and the workspaces on the commit
        local change = jj_out(root, "log", "-r", commit, "--no-graph", "-T", "change_id")
        if change == nil or change:match("^%w+$") == nil then
            return nil, "its commit could not be read", KIND_UNREADABLE
        end
        local children = child_workspaces(root, `{commit}:: ~ @`)
        if children == nil then
            return nil, "the workspaces that sit on its commit could not be read", KIND_FAILED
        end

        -- Rebase the change with its descendants onto the tip and read whether it conflicts
        local out, code =
            os.capture(jj(root, "rebase", "-s", change, "-d", tip), { stderr = "stdout" })
        if code ~= 0 then
            return nil, "its rebase failed: " .. trimmed(out), KIND_FAILED
        end
        local made = jj_out(
            root,
            "--ignore-working-copy",
            "op",
            "log",
            "--limit",
            "1",
            "--no-graph",
            "-T",
            "id"
        )
        local state = jj_out(
            root,
            "log",
            "-r",
            change,
            "--no-graph",
            "-T",
            'commit_id ++ " " ++ conflict ++ "\\n"'
        )
        local moved, conflicted = (state or ""):match("^(%x+) (%a+)\n$")

        -- Revert the rebase operation of a change that conflicts or cannot be read
        if moved == nil or conflicted ~= "false" then
            if made == nil or made:match("^%x+$") == nil then
                broken = true
                return nil,
                    "its rebase could not be undone: its operation could not be read",
                    KIND_FAILED
            end
            out, code = os.capture(jj(root, "op", "revert", made), { stderr = "stdout" })
            if code ~= 0 then
                broken = true
                return nil, "its rebase could not be undone: " .. trimmed(out), KIND_FAILED
            end
            if moved then
                return nil, "it conflicts with the stack", KIND_CONFLICT
            end
            return nil, "its rebased commit could not be read", KIND_FAILED
        end

        -- Move the workspaces onto the rebased commit and make it the new tip
        for _, child in ipairs(children) do
            notes[#notes + 1] = update_child(root, child)
        end
        tip = moved
        return moved, nil, nil
    end
    return { add = add, finish = function() end }
end

local function git_stacker(root: string): Stacker
    -- Make a stacker that drops every card for one reason
    local function refuse(why: string): Stacker
        return {
            add = function(_: string): (string?, string?, string?)
                return nil, why, KIND_FAILED
            end,
            finish = function() end,
        }
    end

    -- Find remote trunk and make a detached worktree on it
    local found, why = forge.resolve(root)
    if not found then
        return refuse("trunk cannot be compared: " .. command.vcs_sentence(why or "", root))
    end
    local ref, ref_why = vcs.remote_trunk(root, found.remote)
    if not ref then
        return refuse("the remote " .. (ref_why or "has no trunk"))
    end
    local dir = fs.mktemp({ prefix = "dev-stack", dir = true })
    if not dir then
        return refuse("a folder to build the stack in could not be made")
    end
    local out, code = os.capture(
        vcs.with(vcs.base(root, vcs.GIT), "worktree", "add", "--detach", dir, ref),
        { stderr = "stdout" }
    )
    if code ~= 0 then
        os.capture({ "rmdir", dir }, { stderr = "null" })
        return refuse("the stack worktree could not be made: " .. trimmed(out))
    end

    -- Cherry-pick a commit onto the tip, aborting when it conflicts
    local function add(commit: string): (string?, string?, string?)
        local base = vcs.base(dir, vcs.GIT)
        local picked, picked_code =
            os.capture(vcs.with(base, "cherry-pick", commit), { stderr = "stdout" })
        if picked_code ~= 0 then
            os.capture(vcs.with(base, "cherry-pick", "--abort"), { stderr = "stdout" })
            return nil, "it conflicts with the stack: " .. trimmed(picked), KIND_CONFLICT
        end
        local head = git_out(dir, "rev-parse", "HEAD")
        local moved = head and head:match("^(%x+)\n$")
        if not moved then
            return nil, "its stacked commit could not be read", KIND_FAILED
        end
        return moved, nil, nil
    end

    -- Remove the worktree the stack was built in
    local function finish()
        os.capture(
            vcs.with(vcs.base(root, vcs.GIT), "worktree", "remove", "--force", dir),
            { stderr = "stdout" }
        )
    end
    return { add = add, finish = finish }
end

---Stack the verified commits of cards on trunk in order, leaving out any that cannot go.
---
---A card is left out when its real diff shares a path with a card already on the stack, a moved
---file counting at both paths, or when its commit conflicts with the stack. A shared `README.md`,
---`CLAUDE.md`, `AGENTS.md` or path under `docs/` leaves no card out, and a real clash in one
---shows as a conflict. Each left-out card names its cause in `kind`. The kept commits go in the
---order given and the caller owns them (a git stack leaves them unreferenced).
---@param root the project root
---@param entries the cards with their verified commits, in landing order
---@return the cards that went onto the stack and the ones left out
function M.stack(root: string, entries: { StackEntry }): Stacked
    local result: Stacked = { kept = {}, dropped = {}, notes = {} }
    local stacker = if vcs.backend(root) == vcs.GIT
        then git_stacker(root)
        else jj_stacker(root, result.notes)
    local claimed: { [string]: string } = {}
    local function drop(entry: StackEntry, kind: string, why: string)
        local reason = sentence(`card {entry.card} is left out: {why}`)
        result.dropped[#result.dropped + 1] = { card = entry.card, reason = reason, kind = kind }
    end
    for _, entry in ipairs(entries) do
        -- Leave out a card whose files cannot be read
        local paths = M.touched_with_sources(root, entry.commit)
        if paths == nil then
            drop(entry, KIND_UNREADABLE, "the files of its commit could not be read")
            continue
        end

        -- Leave out a card that shares a path with an earlier kept card
        local clash: string?, other: string?
        for _, path in ipairs(paths) do
            if claimed[path] and not shared_path(path) then
                clash, other = path, claimed[path]
                break
            end
        end
        if clash then
            local why = `it touches {clash}, which the earlier card {other} also touches`
            drop(entry, KIND_OVERLAP, why)
            continue
        end

        -- Put the card on the stack and claim its paths
        local moved, why, kind = stacker.add(entry.commit)
        if not moved then
            drop(entry, kind or KIND_FAILED, why or "it could not be stacked")
            continue
        end
        for _, path in ipairs(paths) do
            claimed[path] = entry.card
        end
        result.kept[#result.kept + 1] =
            { card = entry.card, commit = moved, verified = entry.commit }
    end
    stacker.finish()
    return result
end

local TEST_PATHS_KEY = "board.test_paths"
local FULL_CONTEXT_LINES = "1000000"

---Read the paths the project holds its tests under, as trunk's `[board] test_paths` lists them.
---
---The landing change cannot set the list that decides whether it needs a test review. An unset key,
---a trunk without the file and a trunk that cannot be read give `tests/`.
---@param root the project root
---@return the path prefixes, nil when the setting is not a list of paths
---@return why the paths could not be read
function M.test_paths(root: string): ({ string }?, string?)
    local text = M.trunk_config(root)
    local value: unknown = nil
    if text then
        value = config.get_text(root, TEST_PATHS_KEY, text)
    end
    if value == nil then
        return select.DEFAULT_TEST_PATHS, nil
    end
    local items = shape.items(value)
    local paths: { string } = {}
    local valid = type(value) == "table" and #items > 0
    for _, path in ipairs(items) do
        valid = valid and type(path) == "string" and path:find("%S") ~= nil
        if type(path) == "string" then
            paths[#paths + 1] = path
        end
    end
    if not valid then
        return nil, `The \`{TEST_PATHS_KEY}\` setting must be a list of paths.`
    end
    return paths, nil
end

---Find the Rust files a unified diff changes in a test.
---
---A file counts when a changed line is a `#[test]` or `#[cfg(test)]` attribute, or any changed line
---follows a `#[cfg(test)]` line in the same file. The diff needs enough context to hold the file.
---@param patch the unified diff, with `diff --git` headers
---@return the sorted paths of the Rust files that change a test
function M.rust_test_files(patch: string): { string }
    local found: { [string]: boolean }, path: string?, in_test, in_hunk = {}, nil, false, false
    for line in patch:gmatch("[^\n]*") do
        local header = line:match("^diff %-%-git a/.- b/(.+)$")
        if header then
            path = header:match("%.rs$") and header or nil
            in_test, in_hunk = false, false
        elseif line:sub(1, 2) == "@@" then
            in_hunk = true
        elseif path and in_hunk then
            local sign, body = line:sub(1, 1), line:sub(2)
            local marker = body:match("^%s*#%[cfg%(test%)%]") ~= nil
            local changed = sign == "+" or sign == "-"
            if marker then
                in_test = true
            end
            if changed and (in_test or body:match("^%s*#%[test%]") ~= nil) then
                found[path] = true
            end
        end
    end
    return sorted_set(found)
end

---List the Rust files a commit changes in a test.
---@param root the project root
---@param commit the revset of one jj commit or the id of one git commit
---@param touched the paths the commit touches
---@return the sorted paths, nil when the diff could not be read
function M.rust_tests(root: string, commit: string, touched: { string }): { string }?
    local rust = false
    for _, path in ipairs(touched) do
        rust = rust or path:match("%.rs$") ~= nil
    end
    if not rust then
        return {}
    end
    local patch: string?
    if vcs.backend(root) == vcs.GIT then
        patch = git_out(
            root,
            "diff-tree",
            "-p",
            "-m",
            "--root",
            "--no-commit-id",
            "--no-color",
            "--no-ext-diff",
            "-U" .. FULL_CONTEXT_LINES,
            commit
        )
    else
        patch = jj_out(
            root,
            "diff",
            "--git",
            "--color",
            "never",
            "--context",
            FULL_CONTEXT_LINES,
            "-r",
            commit
        )
    end
    return patch and M.rust_test_files(patch)
end

---List the files that make a commit need a test review, reading the inputs as land reads them.
---@param root the project root
---@param commit the revset of one jj commit or the id of one git commit
---@return tests the test files, nil when an input could not be read
---@return why what could not be read
function M.test_need(root: string, commit: string): ({ string }?, string?)
    local tool = vcs.LABEL[vcs.backend(root) or vcs.JJ]
    local touched = M.touched(root, commit)
    if not touched then
        return nil, `{tool} could not list the files the commit touches.`
    end
    local test_paths, why = M.test_paths(root)
    if not test_paths then
        return nil, why
    end
    local rust_tests = M.rust_tests(root, commit, touched)
    if not rust_tests then
        return nil, `{tool} could not read the diff of the Rust files.`
    end
    return M.test_files(touched, test_paths, rust_tests), nil
end

---Turn a path glob into a Lua pattern, where `**` crosses a slash and `*` and `?` stay inside one
---path segment.
---@param glob the glob
---@return pattern the anchored Lua pattern
local function glob_pattern(glob: string): string
    local escaped = glob:gsub("[%^%$%(%)%%%.%[%]%+%-]", "%%%0")
    escaped = escaped:gsub("%*%*", "\0"):gsub("%*", "[^/]*"):gsub("%?", "[^/]"):gsub("%z", ".*")
    return "^" .. escaped .. "$"
end

---The globs of the files that define what a check or a lint holds every file to.
M.CHECK_DEFINITIONS = {
    ".dev/commands/lint.luau",
    ".dev/commands/test.luau",
    "luau/dev/lintset/**",
    ".luaurc",
    ".dev/project/**",
    ".dev/ast-grep/**",
    ".dev/lint-ignore",
    ".ci/**",
    "deny.toml",
    "clippy.toml",
    "rustfmt.toml",
    "selene.toml",
    "stylua.toml",
    "sgconfig.yml",
}

---List the paths of a change that are check definitions.
---@param touched the paths the change touches
---@return paths the paths that match `CHECK_DEFINITIONS`, in the order given
function M.check_definition_paths(touched: { string }): { string }
    local found: { string } = {}
    for _, path in ipairs(touched) do
        for _, glob in ipairs(M.CHECK_DEFINITIONS) do
            if path:find(glob_pattern(glob)) then
                found[#found + 1] = path
                break
            end
        end
    end
    return found
end

---Say whether a change touches a check definition.
---@param touched the paths the change touches, nil when they could not be read
---@return true when a path matches `CHECK_DEFINITIONS`, or when the paths could not be read
function M.edits_check_definition(touched: { string }?): boolean
    return not touched or #M.check_definition_paths(touched) > 0
end

---Say whether a landing commit touches a path that deploys.
---@param touched the paths the commit touches, nil when they could not be read
---@param globs the `[board.land] deployed` globs
---@return deploys true when a path matches a glob, or when the paths could not be read
function M.deploys(touched: { string }?, globs: { string }): boolean
    if not touched then
        return true
    end
    for _, path in ipairs(touched) do
        for _, glob in ipairs(globs) do
            if path:find(glob_pattern(glob)) then
                return true
            end
        end
    end
    return false
end

---List the dev modules and functions a template file takes, skipping full-line comments.
---@param text the template file's text
---@return calls the sorted entries, each a module or a function
function M.dev_calls(text: string): { string }
    local kept: { string } = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        if not line:find("^%s*%-%-") then
            kept[#kept + 1] = line
        end
    end
    text = table.concat(kept, "\n")
    local found: { [string]: boolean } = {}
    local alias: { [string]: string } = {}
    for name, path in text:gmatch('local ([%a_][%w_]*) = require%("(@dev/[%w_/]+)"%)') do
        if name and path then
            local module = path:sub(2):gsub("/", ".")
            alias[name] = module
            found[module] = true
        end
    end
    for path, fn in text:gmatch('require%("(@dev/[%w_/]+)"%)%.([%a_][%w_]*)') do
        if path and fn then
            local module = path:sub(2):gsub("/", ".")
            found[module] = true
            found[module .. "." .. fn] = true
        end
    end
    local at = 1
    while true do
        local first, last, name, fn = text:find("([%a_][%w_]*)%.([%a_][%w_]*)", at)
        if not first or not last or not name or not fn then
            break
        end
        local before = first > 1 and text:sub(first - 1, first - 1) or ""
        if alias[name] and before ~= "." then
            found[alias[name] .. "." .. fn] = true
        end
        at = last + 1
    end
    local out: { string } = {}
    for entry in pairs(found) do
        out[#out + 1] = entry
    end
    table.sort(out)
    return out
end

---Read the path prefixes the project's `sync.templates` setting names.
---@param root the project root
---@return prefixes the prefixes, nil when the setting is unset or malformed
function M.sync_templates(root: string): { string }?
    local value = config.get(root, "sync.templates")
    local items = shape.items(value)
    if type(value) ~= "table" or #items == 0 then
        return nil
    end
    local prefixes: { string } = {}
    for _, prefix in ipairs(items) do
        if type(prefix) ~= "string" then
            return nil
        end
        prefixes[#prefixes + 1] = prefix
    end
    return prefixes
end

---Tell whether a path starts with one of the synced template prefixes.
---@param prefixes the `sync.templates` prefixes
---@param path the repo-relative path
---@return synced true when a prefix starts the path
function M.is_synced_template(prefixes: { string }, path: string): boolean
    for _, prefix in ipairs(prefixes) do
        if path:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

---Read the baked list as the last image rebuild or the landing commit's parent holds it.
---@param root the project root
---@param backend the vcs backend of the project
---@param baked_file the repo-relative path of the baked list
---@param rebuilt_at the `sync.baked_rev` rev of the last image rebuild
---@return text the list, empty when that rev holds no list, nil when the rev is unknown
local function baked_text(
    root: string,
    backend: string,
    baked_file: string,
    rebuilt_at: string?
): string?
    if backend == vcs.GIT then
        if
            rebuilt_at
            and not git_out(root, "rev-parse", "--verify", "--quiet", rebuilt_at .. "^{commit}")
        then
            return nil
        end
        return git_out(root, "show", (rebuilt_at or "HEAD^") .. ":" .. baked_file) or ""
    end
    if rebuilt_at and not jj_out(root, "log", "-r", rebuilt_at, "--no-graph", "-T", '""') then
        return nil
    end
    return jj_out(root, "file", "show", "-r", rebuilt_at or "@-", 'root:"' .. baked_file .. '"')
        or ""
end

---Name why a synced Lua template file may not call a dev function the baked dev lacks.
---@param root the project root, a jj project
---@param touched the paths the landing commit touches
---@return problem the refusal, nil when the landing may go ahead
function M.template_problem(root: string, touched: { string }): string?
    local prefixes = M.sync_templates(root)
    local baked_file = config.get(root, "sync.baked")
    if not prefixes or type(baked_file) ~= "string" then
        return nil
    end
    local changed_template = false
    for _, path in ipairs(touched) do
        local is_lua = path:find("%.luau?$") ~= nil
        if is_lua and M.is_synced_template(prefixes, path) then
            changed_template = true
        end
    end
    if not changed_template then
        return nil
    end
    local backend = vcs.backend(root) or vcs.JJ
    local listed = ""
    for _, prefix in ipairs(prefixes) do
        local part: string?
        if backend == vcs.GIT then
            part = git_out(root, "ls-tree", "-r", "-z", "--name-only", "HEAD", "--", prefix)
            part = part and part:gsub("%z", "\n")
        else
            part = jj_out(
                root,
                "file",
                "list",
                "-r",
                "@",
                "-T",
                'path ++ "\\n"',
                'root:"' .. prefix .. '"'
            )
        end
        if not part then
            return tool_name(root) .. " could not list the lint-set template files."
        end
        listed = listed .. part .. "\n"
    end
    local configured = config.get(root, "sync.baked_rev")
    local rebuilt_at: string? = if type(configured) == "string" then configured else nil
    local text = baked_text(root, backend, baked_file, rebuilt_at)
    if not text then
        return `The rev {rebuilt_at} that sync.baked_rev names is not a known commit.`
    end
    local baked: { [string]: boolean } = {}
    for entry in text:gmatch("[^\n]+") do
        baked[entry] = true
    end
    local lacking: { [string]: boolean } = {}
    for path in listed:gmatch("[^\n]+") do
        if path:find("%.luau?$") then
            for _, call in ipairs(M.dev_calls(fs.read(root .. "/" .. path) or "")) do
                if not baked[call] then
                    lacking[call] = true
                end
            end
        end
    end
    local names: { string } = {}
    for call in pairs(lacking) do
        names[#names + 1] = call
    end
    if #names == 0 then
        return nil
    end
    table.sort(names)
    return "The lint-set template calls "
        .. table.concat(names, ", ")
        .. ", which "
        .. baked_file
        .. " does not list as baked into ci's images before this commit or the"
        .. " sync.baked_rev rebuild. Land the dev change first, rebuild the ci images,"
        .. " set sync.baked_rev to a rev that holds the entries in "
        .. baked_file
        .. ", then land the template change."
end

export type LandOpts = {
    ---the project root, a jj project
    root: string,
    ---the card's comments, oldest first
    comments: { core.Comment },
    ---the commit that would land
    state: check.State,
    ---the card's checks rows
    rows: { string },
    ---the row prefix and rows of `review_waiver`, nil when the key is unset
    waiver: Waiver?,
}

local function rebase_carry(opts: LandOpts): (string?, string?, boolean?, boolean?)
    local root, comments, state, rows = opts.root, opts.comments, opts.state, opts.rows
    local candidates, partial, unmet = checked_commits(root, comments, state, rows, opts.waiver)
    if #candidates == 0 and #partial == 0 then
        return nil, unmet, nil, nil
    end
    local moved = M.trunk_problem(root)
    if moved then
        return nil, moved, true, nil
    end
    local newest_problem: string?
    for _, commit in ipairs(candidates) do
        local problem, failed_read = carry_problem(root, state, commit)
        if not problem then
            return commit, nil, nil, nil
        end
        if failed_read then
            return nil, problem, true, nil
        end
        newest_problem = newest_problem or problem
    end
    local partial_problem: string?
    for _, commit in ipairs(partial) do
        local problem, failed_read = carry_problem(root, state, commit)
        if not problem then
            return commit, nil, nil, true
        end
        if failed_read then
            return nil, problem, true, nil
        end
        partial_problem = partial_problem or problem
    end
    if #candidates == 0 then
        if partial_problem then
            return nil, `{unmet} {partial_problem}`, nil, nil
        end
        return nil, unmet, nil, nil
    end
    return nil, newest_problem, nil, nil
end

local function same_tree(root: string, commit: string, state: check.State): boolean?
    if vcs.backend(root) == vcs.GIT then
        local old = git_out(root, "rev-parse", commit .. "^{tree}")
        local new = git_out(root, "rev-parse", state.commit .. "^{tree}")
        if old == nil or new == nil then
            return nil
        end
        return old == new
    end
    local out = jj_out(root, "diff", "--from", commit, "--to", "@", "--name-only")
    if out == nil then
        return nil
    end
    return out == ""
end

local function tree_carry(opts: LandOpts): (string?, string?)
    local root, comments, state, rows = opts.root, opts.comments, opts.state, opts.rows
    local seen: { [string]: boolean } = {}
    for i = #comments, 1, -1 do
        local record: check.Record? = check.parse(comments[i].body)
        if
            record
            and record.mode == check.Mode.RUN
            and of_change(record, state)
            and record.commit ~= state.commit
            and not seen[record.commit]
        then
            seen[record.commit] = true
            local at: check.State =
                { commit = record.commit, change = state.change, resolved = state.resolved }
            if not M.checks_problem(comments, at, rows) then
                local same = same_tree(root, record.commit, state)
                if same == nil then
                    return nil,
                        string.format(
                            "%s could not compare the checked commit %s with this one.",
                            tool_name(root),
                            M.short(record.commit)
                        )
                end
                if same then
                    return record.commit, nil
                end
            end
        end
    end
    return nil, nil
end

---Find a checked commit whose check and reviews a rebased commit may keep.
---
---The rule holds when all of these are true:
---
---1. The change id is the same as the checked commit's.
---2. The checked commit sits on one ancestor of trunk, or on a parent that trunk now holds as a
---   rewrite of the same change, and the landing commit's parent is trunk.
---3. The interdiff against the checked commit is empty.
---4. The rebase left no conflict, which `land.state` checks before this runs.
---
---The checked commits are those of the change with a passing run and their reviews. They are tried
---newest first, the first that passes every test carries, and a refusal names the newest one's
---reason, unless a jj read fails, which refuses at once naming that read. A commit with a check
---record of its own, readable or not, never carries. When every checked commit lacks a passing
---check or a review, the problem names the newest one and what it lacks.
---
---A commit with a passing check but no reviews of its own carries its check alone under the same
---rules, tried after every commit that holds both. The reviews then count only as the landing
---commit's own records and interdiff-identical ones.
---
---A commit with a passing check, whatever its parent and reviews, also carries its check alone
---when its tree equals the landing commit's tree and the change id is the same, as after a squash
---of an unlanded parent into the change. The reviews do not carry then. The third value is true
---for either carry.
---@param opts the project, the card's records and the landing commit
---@return commit the checked commit the records carry over from
---@return problem why it is refused, nil when it carries or no commit was checked
---@return check_only true when only the check carries and the reviews stay stale
function M.carry(opts: LandOpts): (string?, string?, boolean?)
    local root, comments, state = opts.root, opts.comments, opts.state
    for _, comment in ipairs(comments) do
        local own: check.Record? = check.parse(comment.body)
        local commit, mode = check.unreadable(comment.body)
        local finished = own and own.mode ~= check.Mode.PARTIAL
        if
            (finished and own and own.commit == state.commit)
            or (commit == state.commit and mode ~= check.Mode.PARTIAL)
        then
            return nil, nil, nil
        end
    end
    local commit, problem, stop, check_only = rebase_carry(opts)
    if commit or stop then
        return commit, problem, check_only
    end
    local same, read_problem = tree_carry(opts)
    if read_problem then
        return nil, read_problem, nil
    end
    if same then
        local moved = M.trunk_problem(root)
        if moved then
            return nil, moved, nil
        end
        return same, nil, true
    end
    return nil, problem, nil
end

local CONFIG_PATH = ".dev/config.toml"

---Read the files at a path as trunk holds them.
---@param root the project root
---@param path a file, or a folder whose files are all read, relative to the root
---@return files each file's text keyed by its path, empty when trunk has none there
---@return problem why trunk or one of its files could not be read
function M.trunk_files(root: string, path: string): ({ [string]: string }?, string?)
    local files: { [string]: string } = {}
    if vcs.backend(root) == vcs.GIT then
        local found, why = forge.resolve(root)
        if not found then
            return nil, "Trunk cannot be read. " .. command.vcs_sentence(why or "", root)
        end
        local ref, ref_why = vcs.remote_trunk(root, found.remote)
        if not ref then
            return nil, "Trunk cannot be read. The remote " .. (ref_why or "") .. "."
        end
        local listed = git_out(root, "ls-tree", "-r", "--name-only", ref, "--", path)
        if listed == nil then
            return nil, `Git could not list {path} at {ref}.`
        end
        for name in listed:gmatch("[^\n]+") do
            local text = git_out(root, "show", `{ref}:{name}`)
            if text == nil then
                return nil, `Git could not read {name} at {ref}.`
            end
            files[name] = text
        end
        return files, nil
    end
    local listed =
        jj_out(root, "file", "list", "-r", TRUNK_REVSET, "-T", 'path ++ "\\n"', `root:"{path}"`)
    if listed == nil then
        return nil, `The \`jj\` command could not list {path} at trunk.`
    end
    for name in listed:gmatch("[^\n]+") do
        local text = jj_out(root, "file", "show", "-r", TRUNK_REVSET, `root:"{name}"`)
        if text == nil then
            return nil, `The \`jj\` command could not read {name} at trunk.`
        end
        files[name] = text
    end
    return files, nil
end

---Read the project config file as trunk holds it.
---@param root the project root
---@return text the file's text, empty when trunk has no such file
---@return problem why trunk or its file could not be read
function M.trunk_config(root: string): (string?, string?)
    local files, why = M.trunk_files(root, CONFIG_PATH)
    if not files then
        return nil, why
    end
    return files[CONFIG_PATH] or "", nil
end

---Count the commits trunk holds that a checkout's base commit lacks.
---
---It reads the trunk this clone already knows and fetches nothing. `dev follow` fetches before it
---moves the checkout.
---@param main the checkout's absolute path
---@return behind the number of commits, nil when the base or trunk cannot be read
---@return base the checkout's full base commit id, nil when it cannot be read
function M.behind_trunk(main: string): (number?, string?)
    if vcs.backend(main) == vcs.GIT then
        local head = git_out(main, "rev-parse", "HEAD")
        local base = head and head:match("^(%x+)\n$")
        local found = forge.resolve(main)
        local ref = if found then vcs.remote_trunk(main, found.remote) else nil
        local counted = nil
        if base and ref then
            counted = git_out(main, "rev-list", "--count", `{base}..{ref}`)
        end
        return counted and tonumber(counted:match("^(%d+)\n$")), base
    end
    local out = jj_out(main, "log", "-r", "@-", "--no-graph", "-T", COMMIT_TEMPLATE)
    local base = out and out:match("^(%x+)\n$")
    local listed = if base
        then jj_out(
            main,
            "log",
            "-r",
            `{base}..{TRUNK_REVSET}`,
            "--no-graph",
            "-T",
            COMMIT_TEMPLATE
        )
        else nil
    if listed == nil then
        return nil, base
    end
    local _, count = listed:gsub("\n", "")
    return count, base
end

local function patch_text(root: string, commit: string?): string?
    local out: string?
    if vcs.backend(root) == vcs.GIT then
        out = git_out(
            root,
            "diff-tree",
            "-p",
            "--root",
            "--no-commit-id",
            "--no-color",
            "--no-ext-diff",
            "--binary",
            commit or "HEAD"
        )
    else
        out = jj_out(root, "diff", "--git", "--color", "never", "-r", commit or "@")
    end
    if out == nil then
        return nil
    end
    local lines: { string } = {}
    local index: string?
    for line in out:gmatch("[^\n]*\n?") do
        if line:find("^diff ") then
            index = nil
        end
        if line:find("^index ") then
            index = line
        elseif line:find("^Binary files") and index then
            lines[#lines + 1] = index
            lines[#lines + 1] = line
            index = nil
        elseif line ~= "" and not line:find("^@@") then
            lines[#lines + 1] = line
        end
    end
    return table.concat(lines)
end

---Turn a configured row list into the argv of each row.
---@param subject the setting as a refusal names it
---@param rows the configured value
---@return rows the rows as strings
---@return argvs one argv per row
---@return why the value is not a list of runnable commands
local function row_argvs(subject: string, rows: unknown): ({ string }?, { { string } }?, string?)
    local items = shape.items(rows)
    if type(rows) ~= "table" or (#items == 0 and next(rows) ~= nil) then
        return nil, nil, `{subject} must be a list of commands.`
    end
    local strings: { string } = {}
    local argvs: { { string } } = {}
    for i, row in ipairs(items) do
        if type(row) ~= "string" then
            return nil, nil, `{subject} has a row {i} that is not a string.`
        end
        local argv, why = check.argv(row)
        if not argv then
            return nil, nil, `{subject} has a row {i} that cannot be run. {sentence(why or "")}`
        end
        strings[i] = row
        argvs[i] = argv
    end
    return strings, argvs, nil
end

---Tell whether a configured row setting holds no rows, which only an unset value or a table with no
---keys at all does, so a keyed table reaches `row_argvs` and is refused.
---@param rows the configured value
---@return true when nothing is configured
local function rows_empty(rows: unknown): boolean
    return rows == nil or (type(rows) == "table" and next(rows) == nil)
end

---The sentence that says why a test row has nothing to run.
local NO_COMMON_SUITE = "no suite reads both the card files and the files trunk changed"

export type Rerun = {
    ---the row as configured
    row: string,
    ---true when the row was skipped
    skipped: boolean,
    ---how many suites the row ran narrowed to, 0 for the whole row
    suites: number,
    ---why the row ran or was skipped
    why: string,
}

export type Label = {
    ---the verb of the note that says which row is about to run
    verb: string,
    ---what the refusal calls the rows
    name: string,
    ---the kind of row a `dev-land-rows:` record holds, nil for rows no record holds
    landed: RowKind?,
    ---the start of the refusal, nil for the one about a moved trunk
    lead: string?,
    ---why the rows run, as a phrase
    why: string,
    ---lists the files trunk changed under the card, nil to narrow by the card files alone
    crossed: (() -> { string }?)?,
}

---The settings whose passed rows a `dev-land-rows:` record holds.
export type RowKind = "recheck" | "compile"

---The ci run id of a row that printed none.
local NO_RUN = "-"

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
            or (run_id ~= NO_RUN and not run_id:match("^%x+$"))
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

local function earlier_row(earlier: LandedRecord?, name: RowKind, row: string): LandedRow?
    for _, held in ipairs(if earlier then earlier.rows else {}) do
        if held.name == name and held.run == row then
            return held
        end
    end
    return nil
end

---Run each row on the landing commit in order, and stop at the first that does not pass.
---
---A plain test row narrows to the suites the card files reach. With `crossed` it narrows to the
---suites that both the card files and the crossed trunk files reach, and is skipped when there are
---none. A row that the record of an earlier land holds as passed on this commit is skipped.
---@param opts the project, the carried commit and the note
---@param rows the configured rows
---@param argvs the argv of each row
---@param label how the notes and the refusal call the rows
---@return the refusal naming the failing row and its run id, nil when every row passed
local function run_rows(
    opts: RecheckProblemOpts,
    rows: { string },
    argvs: { { string } },
    label: Label
): string?
    local function card_files()
        return M.card_touched(opts.root)
    end
    local function report(rerun: Rerun)
        if opts.report then
            opts.report(rerun)
        end
    end
    for i, argv in ipairs(argvs) do
        local kind = label.landed
        local held = kind and earlier_row(opts.earlier, kind, rows[i])
        if kind and held then
            local where = if held.run_id == NO_RUN
                then "an earlier land"
                else `ci run {held.run_id} of an earlier land`
            local commit = if opts.earlier then M.short(opts.earlier.commit) else ""
            local why = `it passed on commit {commit} in {where}`
            opts.note(
                string.format("Skipping row %d of %d with `%s`: %s.", i, #argvs, rows[i], why)
            )
            report({ row = rows[i], skipped = true, suites = 0, why = why })
            if opts.landed then
                opts.landed[#opts.landed + 1] = {
                    name = kind,
                    run = rows[i],
                    run_id = held.run_id,
                    covered = true,
                }
            end
            continue
        end
        local narrowed: { string }?, count = argv, 0
        if label.crossed then
            narrowed, count = select.narrow_common(opts.root, argv, card_files, label.crossed)
        else
            narrowed, count = select.narrow(opts.root, argv, card_files)
        end
        if not narrowed then
            opts.note(
                string.format(
                    "Skipping row %d of %d with `%s`: %s.",
                    i,
                    #argvs,
                    rows[i],
                    NO_COMMON_SUITE
                )
            )
            report({ row = rows[i], skipped = true, suites = 0, why = NO_COMMON_SUITE })
            continue
        end
        local narrowing = if count > 0 then `, {M.suites_text(count)}` else ""
        opts.note(
            string.format("%s row %d of %d with `%s`%s.", label.verb, i, #argvs, rows[i], narrowing)
        )
        local why = label.why
        if label.crossed and count > 0 then
            why ..= ", and these suites read both the card files and the files trunk changed"
        end
        report({ row = rows[i], skipped = false, suites = count, why = why })
        local seconds = check.row_seconds(opts.root)
        if opts.renew then
            opts.renew(seconds)
        end
        local ran = check.judge_named(check.run({
            root = opts.root,
            run = rows[i],
            argv = narrowed,
            seconds = seconds,
            on_wait = opts.renew,
            env = {
                [remote.COMMAND_ENV] = remote.Command.CHECK,
                [remote.CARD_ENV] = opts.card,
                [remote.PRIORITY_ENV] = "1",
            },
        }))
        if ran.refused then
            return string.format(
                "The ci hub refused land row %d of %d (%s). Nothing was pushed. "
                    .. "The hub said: %s\nRun `dev board land %s` again once the drain lifts.",
                i,
                #argvs,
                rows[i],
                ran.refused,
                opts.card
            )
        end
        if ran.result ~= check.Result.PASS then
            return string.format(
                "%s The %s row failed. Nothing was pushed.\n%s\n%s",
                label.lead or `Trunk moved since the check at {M.short(opts.commit)}.`,
                label.name,
                check.line(i, ran),
                ran.tail
            )
        end
        if kind and opts.landed then
            opts.landed[#opts.landed + 1] = { name = kind, run = rows[i], run_id = ran.run_id }
        end
    end
    return nil
end

export type RecheckProblemOpts = {
    ---the project root, a jj project
    root: string,
    ---the checked commit the landing commit carries from
    commit: string,
    ---the short id of the card that lands
    card: string,
    ---the configured rows of the setting being run, as the config holds them
    rows: unknown,
    ---says which row is about to run
    note: (text: string) -> (),
    ---told how each row ran or was skipped, nil to hear none
    report: ((rerun: Rerun) -> ())?,
    ---renews the claims of the landing cards for the seconds a row may take, nil to renew none
    renew: ((seconds: number) -> ())?,
    ---the record of an earlier land that passed rows on the landing commit, nil when none did
    earlier: LandedRecord?,
    ---receives each row that passed or that the earlier record held, nil to hear none
    landed: { LandedRow }?,
}

export type AlwaysProblemOpts = RecheckProblemOpts & {
    ---the rows that the recheck or compile rows ran in this land
    skip: { string },
}

---Rerun the configured recheck rows on the landing commit when its patch is not the checked one,
---or when it edits a check definition.
---
---The patch is the commit's diff with its context lines, read without the hunk headers and blob
---ids, except the blob ids of a binary file, so a rebase that moves the lines or lets trunk touch
---other files leaves it equal and runs no row. A change that edits a file of `CHECK_DEFINITIONS`
---runs the rows whatever its patch, so the files trunk holds are held to what they must now pass.
---A row fails the landing when it does not pass, and the first failure stops the run.
---@param opts the project, the carried commit and the configured rows
---@return problem the refusal naming the failing row and its run id, nil when none ran or every row passed
---@return passed true when the rows ran and every one passed
function M.recheck_problem(opts: RecheckProblemOpts): (string?, boolean?)
    if rows_empty(opts.rows) then
        return nil, nil
    end
    local rows, argvs, invalid = row_argvs("The `recheck` setting of `[board.land]`", opts.rows)
    if not rows or not argvs then
        return invalid, nil
    end
    local old, new = patch_text(opts.root, opts.commit), patch_text(opts.root, nil)
    if old == nil or new == nil then
        return string.format(
            "%s could not read the patch of the checked commit %s.",
            tool_name(opts.root),
            M.short(opts.commit)
        ),
            nil
    end
    if old == new and not M.edits_check_definition(M.card_touched(opts.root)) then
        return nil, nil
    end
    local failed = run_rows(opts, rows, argvs, {
        verb = "Rechecking",
        name = "recheck",
        landed = "recheck",
        why = if old ~= new then "the patch changed" else "the change edits a check definition",
    })
    return failed, failed == nil or nil
end

---The default `[board.land] compile` rows.
M.COMPILE_DEFAULT = {}

---Read the parent of a commit.
---@param root the project root
---@param commit the commit to read
---@return the full commit id, nil when it cannot be read or is not one commit
local function parent_commit(root: string, commit: string): string?
    local out: string?
    if vcs.backend(root) == vcs.GIT then
        out = git_out(root, "rev-parse", commit .. "^")
    else
        out = jj_out(root, "log", "-r", commit .. "-", "--no-graph", "-T", COMMIT_TEMPLATE)
    end
    return out and out:match("^(%x+)\n$")
end

---Read the trunk commit a checked commit sat on.
---
---A parent that trunk holds, itself or as a rewrite of the same change, is that commit. A parent
---that is still unlanded, as after a squash into the change, gives the newest trunk ancestor of
---the checked commit instead. Git reads the parent.
---@param root the project root
---@param commit the checked commit
---@return the full commit id, nil when it cannot be read or is not one commit
local function checked_base(root: string, commit: string): string?
    local parent = parent_commit(root, commit)
    if parent == nil or vcs.backend(root) == vcs.GIT then
        return parent
    end
    local landed = parent_landed(root, parent)
    if landed == nil then
        return nil
    end
    if landed ~= "" then
        return landed
    end
    local base =
        jj_out(root, "log", "-r", `heads(::{commit} & ::@-)`, "--no-graph", "-T", COMMIT_TEMPLATE)
    return base and base:match("^(%x+)\n$")
end

---List the files trunk changed between the trunk commit a checked commit sat on and the one the
---working-copy commit sits on, a moved or copied file counting at both paths.
---@param root the project root
---@param commit the checked commit
---@return paths the sorted paths, nil when a commit or the files cannot be read or none changed
function M.crossed_files(root: string, commit: string): { string }?
    local was, now = checked_base(root, commit), M.base_commit(root)
    if was == nil or now == nil then
        return nil
    end
    local paths: { string }?
    if vcs.backend(root) == vcs.GIT then
        paths = git_paths(root, now, { with_sources = true, from = was })
    else
        paths = M.touched_with_sources(root, `{was}..{now}`)
    end
    return if paths and #paths > 0 then paths else nil
end

---Rerun the configured compile rows on the landing commit when it sits on another trunk commit
---than the checked one.
---
---The rows run whatever the patch, to catch a trunk commit in another file that breaks the build
---of a patch that stayed equal. A base that cannot be read counts as moved. The rows default to
---`COMPILE_DEFAULT` when the setting is unset, and an empty list runs none. The first row that
---fails stops the run. The caller skips this when the recheck rows ran.
---
---A plain test row narrows to the suites that both the card files and the crossed trunk files
---reach, and is skipped when they share none. It runs whole when the crossed files cannot be read.
---@param opts the project, the carried commit and the configured rows
---@return problem the refusal naming the failing row and its run id, nil when none ran or every row passed
---@return ran the rows that ran and passed
function M.compile_problem(opts: RecheckProblemOpts): (string?, { string }?)
    local configured = opts.rows
    if configured == nil then
        configured = M.COMPILE_DEFAULT
    end
    if rows_empty(configured) then
        return nil, nil
    end
    local rows, argvs, invalid = row_argvs("The `board.land.compile` setting", configured)
    if not rows or not argvs then
        return invalid, nil
    end
    local was, now = checked_base(opts.root, opts.commit), M.base_commit(opts.root)
    if was ~= nil and was == now then
        return nil, nil
    end
    local ran: { string } = {}
    local failed = run_rows(
        {
            root = opts.root,
            commit = opts.commit,
            card = opts.card,
            rows = opts.rows,
            note = opts.note,
            renew = opts.renew,
            earlier = opts.earlier,
            landed = opts.landed,
            report = function(rerun: Rerun)
                if not rerun.skipped then
                    ran[#ran + 1] = rerun.row
                end
                if opts.report then
                    opts.report(rerun)
                end
            end,
        },
        rows,
        argvs,
        {
            verb = "Rerunning",
            name = "compile",
            landed = "compile",
            why = "trunk moved since the check",
            crossed = function()
                return M.crossed_files(opts.root, opts.commit)
            end,
        }
    )
    if failed then
        return failed, nil
    end
    return nil, ran
end

---Say how many suites a row ran narrowed to.
---@param count the number of suites
---@return the phrase
function M.suites_text(count: number): string
    return if count == 1 then "narrowed to 1 suite" else `narrowed to {count} suites`
end

---Say in the done note which rows land reran or skipped, each with its scope and its reason.
---@param reruns the records that the recheck or compile rows reported
---@return the sentences, empty when there is no record
function M.reran_text(reruns: { Rerun }): string
    local ran: { string } = {}
    local skipped: { string } = {}
    for _, rerun in ipairs(reruns) do
        if rerun.skipped then
            skipped[#skipped + 1] = string.format("Land skipped `%s`: %s.", rerun.row, rerun.why)
        else
            local scope = if rerun.suites > 0 then M.suites_text(rerun.suites) else "whole"
            ran[#ran + 1] = string.format("`%s` (%s, because %s)", rerun.row, scope, rerun.why)
        end
    end
    local sentences: { string } = {}
    if #ran > 0 then
        sentences[1] = string.format(
            "Land reran %s on the rebased commit, and the rest of the check carried over.",
            table.concat(ran, " and ")
        )
    end
    for _, sentence in ipairs(skipped) do
        sentences[#sentences + 1] = sentence
    end
    if #ran == 0 and #skipped > 0 then
        sentences[#sentences + 1] = "The rest of the check carried over."
    end
    return table.concat(sentences, " ")
end

---Run the configured always rows on the landing commit at every land.
---
---The rows run whatever the patch and the trunk base, so a check that changed after the run still
---holds the commit. A row that the recheck or compile rows ran in this land does not run again,
---matched by its text. Unset or an empty list runs none. The first row that fails stops the run.
---@param opts the project, the landing commit, the configured rows and the rows that already ran
---@return problem the refusal naming the failing row and its run id, nil when none ran or every row passed
---@return ran the rows that ran and passed
function M.always_problem(opts: AlwaysProblemOpts): (string?, { string }?)
    if rows_empty(opts.rows) then
        return nil, nil
    end
    local rows, argvs, invalid = row_argvs("The `board.land.always` setting", opts.rows)
    if not rows or not argvs then
        return invalid, nil
    end
    local skipped: { [string]: boolean } = {}
    for _, row in ipairs(opts.skip) do
        skipped[row] = true
    end
    local kept: { string }, kept_argvs: { { string } } = {}, {}
    for i, row in ipairs(rows) do
        if not skipped[row] then
            kept[#kept + 1] = row
            kept_argvs[#kept_argvs + 1] = argvs[i]
        end
    end
    if #kept == 0 then
        return nil, nil
    end
    local failed = run_rows(opts, kept, kept_argvs, {
        verb = "Running",
        name = "always",
        lead = `Land runs the always rows on commit {M.short(opts.commit)}.`,
        why = "it runs at every land",
    })
    if failed then
        return failed, nil
    end
    return nil, kept
end

---Write the land note for a land whose trunk could not be read afterward.
---@param change the landed change id
---@param name the claimant that ran the land
---@param commit the commit from before the land
function M.unreadable_note(change: string, name: string, commit: string): string
    return `Landed change {change}, run by {name}. Trunk could not be read after the land, so {commit} is the commit from before it and may differ from the one on trunk.`
end

---Say in the done note what a landed card waits for in its column.
---@param column the column the card moves to
---@param gated whether the column is the one flagged gate pending
---@param deploys whether the landed change deploys
---@return text the sentence with its leading space, empty when the card goes to Done
function M.waiting_text(column: string, gated: boolean, deploys: boolean): string
    if gated then
        local tail = if deploys then " and the deploy" else ""
        return ` It waits in {column} for its trunk runs{tail}.`
    end
    if deploys then
        return ` It waits in {column} for the deploy.`
    end
    return ""
end

---Read the commit a card's newest land note names.
---@param comments the card's comments, oldest first
---@return commit the commit id, nil when the newest land note names none or there is none
function M.landed_commit(comments: { core.Comment }): string?
    local patterns = { "^Landed commit (%x+) ", "^landed (%x+) on [^%s/]+/main" }
    for i = #comments, 1, -1 do
        local body = comments[i].body
        for _, pattern in ipairs(patterns) do
            local commit = body:match(pattern)
            if commit then
                return commit
            end
        end
        if
            body:match(
                "^Landed change [^,]+, run by [^,]+%. Trunk could not be read after the land,"
            )
        then
            return nil
        end
    end
    return nil
end

---Read the commit the working-copy commit sits on.
---@param root the project root
---@return commit the full commit id, nil when it cannot be read or is not one commit
function M.base_commit(root: string): string?
    local out: string?
    if vcs.backend(root) == vcs.GIT then
        out = git_out(root, "rev-parse", "HEAD^")
    else
        out = jj_out(root, "log", "-r", "@-", "--no-graph", "-T", COMMIT_TEMPLATE)
    end
    return out and out:match("^(%x+)\n$")
end

---Read the commit that holds a change on trunk, which `jj land` may have rewritten.
---@param root the project root
---@param change the change id, which survives the rewrite, ignored in git
---@return commit the full commit id, nil when trunk does not hold exactly one commit of the change, or in git when the remote trunk does not hold HEAD
function M.trunk_commit(root: string, change: string): string?
    if vcs.backend(root) == vcs.GIT then
        local found = forge.resolve(root)
        if not found then
            return nil
        end
        local _, fetched = fetch(root, found.remote)
        local ref: string? = nil
        if fetched == 0 then
            ref = vcs.remote_trunk(root, found.remote)
        end
        local head = if ref then git_out(root, "rev-parse", "HEAD") else nil
        if not ref or not head or not git_out(root, "merge-base", "--is-ancestor", "HEAD", ref) then
            return nil
        end
        return head:match("^(%x+)\n$")
    end
    return M.fetched_commit(root, change .. " & ::trunk()")
end

---Read the commit on trunk that already holds the working copy's change with the same patch.
---
---It reads the local trunk with no fetch. It finds a land that stopped after its push, where trunk
---holds a rewrite of the change and the workspace still holds the copy from before. A change id on
---trunk with another patch finds none.
---Git has no change id, so a git project finds none.
---@param root the project root
---@param state the working-copy commit and its change
---@return commit the full commit id on trunk, nil when trunk holds no such copy
function M.pushed_commit(root: string, state: check.State): string?
    if vcs.backend(root) == vcs.GIT then
        return nil
    end
    local revset = `change_id({state.change}) & ::trunk()`
    local out = jj_out(root, "log", "-r", revset, "--no-graph", "-T", COMMIT_TEMPLATE)
    local commit = out and out:match("^(%x+)\n$")
    if commit and identical(root, commit, state) then
        return commit
    end
    return nil
end

---Read the one commit a revision names once the remote of record is fetched.
---@param root the project root
---@param revset the jj revset, or in git a revision where the default trunk revset names the remote trunk
---@return commit the full commit id, nil when the fetch or the read failed or the revset holds more than one commit
function M.fetched_commit(root: string, revset: string): string?
    local found = forge.resolve(root)
    if not found then
        return nil
    end
    local _, fetched = fetch(root, found.remote)
    if fetched ~= 0 then
        return nil
    end
    if vcs.backend(root) == vcs.GIT then
        local rev: string? = revset
        if revset == TRUNK_REVSET then
            rev = vcs.remote_trunk(root, found.remote)
        end
        local read = rev and git_out(root, "rev-parse", "--verify", "-q", rev .. "^{commit}")
        return read and read:match("^(%x+)\n$")
    end
    local out, code = os.capture(
        jj(root, "log", "-r", revset, "--no-graph", "-T", COMMIT_TEMPLATE),
        { stderr = "null" }
    )
    if code ~= 0 then
        return nil
    end
    return out:match("^(%x+)\n$")
end

---Read the fetched trunk commit and the commit the working copy's change is built on.
---@param root the project root
---@return commit the fetched trunk commit, nil when it could not be read
---@return base the parent of the change, nil when it could not be read
---@return on_trunk whether the parent is the trunk commit, nil when either is unread
function M.trunk_standing(root: string): (string?, string?, boolean?)
    local tip = M.fetched_commit(root, TRUNK_REVSET)
    local base = M.base_commit(root)
    if not tip or not base then
        return tip, base, nil
    end
    return tip, base, tip == base
end

---Read the git tree id of a commit.
---@param root the project root
---@param commit the commit id
---@return tree the id in lower case, nil when git cannot read the commit
function M.tree_id(root: string, commit: string): string?
    local out = git_out(root, "rev-parse", "--verify", "--quiet", commit .. "^{tree}")
    local tree = out and out:match("^(%x+)\n?$")
    return tree and tree:lower()
end

---Format a commit as the mail git sends for it, based on its parent.
---@param root the project root
---@param commit the full commit id
---@return patch the `git format-patch` text, nil when git cannot write it
---@return why the reason, set when the patch is nil
function M.patch(root: string, commit: string): (string?, string?)
    local parent = git_out(root, "rev-parse", "--verify", "--quiet", commit .. "^")
    parent = parent and parent:match("^(%x+)")
    local argv = vcs.with(vcs.base(root, vcs.GIT), "format-patch", "-1", "--stdout")
    if parent then
        argv[#argv + 1] = "--base=" .. parent
    end
    argv[#argv + 1] = commit
    local out, code = os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return nil, `git format-patch exited with status {code}`
    end
    if out == "" then
        return nil, "git format-patch wrote nothing"
    end
    return out, nil
end

---Say whether the working copy holds the tree of a commit and nothing else.
---@param root the project root
---@param commit the commit id
---@return same true when the working-copy tree equals the commit's tree, false when it differs or a read failed
function M.same_tree(root: string, commit: string): boolean
    if vcs.backend(root) == vcs.GIT then
        local status = git_out(root, "status", "--porcelain")
        local head = git_out(root, "rev-parse", "HEAD^{tree}")
        local tree = git_out(root, "rev-parse", commit .. "^{tree}")
        return status == "" and head ~= nil and head == tree
    end
    return jj_out(root, "diff", "--from", commit, "--to", "@", "--name-only") == ""
end

---Say whether a commit is an ancestor of a revision, or the revision itself.
---@param root the project root
---@param commit the commit id, full or shortened
---@param rev the jj revset naming one revision, or in git a revision
---@return held true when the revision holds the commit
function M.holds(root: string, commit: string, rev: string): boolean
    if vcs.backend(root) == vcs.GIT then
        return git_out(root, "merge-base", "--is-ancestor", commit, rev) ~= nil
    end
    local out = jj_out(
        root,
        "log",
        "-r",
        commit .. " & ::(" .. rev .. ")",
        "--no-graph",
        "-T",
        COMMIT_TEMPLATE
    )
    return out ~= nil and out:match("^%x+\n") ~= nil
end

local function commit_ids(out: string?): { string }?
    if out == nil then
        return nil
    end
    local ids = {}
    for id in out:gmatch("%x+") do
        ids[#ids + 1] = id
    end
    return ids
end

---Read the commits of a tip that a base lacks, from one process.
---
---A base the repo does not know leaves the whole history of the tip. A shortened commit of the
---set reads as its full id.
---@param root the project root
---@param tip the revision that ends the range
---@param base the revision whose history the range leaves out
---@return commits the full commit ids as keys, nil when the tip is not in the repo
function M.range(root: string, tip: string, base: string): { [string]: boolean }?
    local MIN_SHORT_COMMIT_CHARS = 4
    local ids
    if vcs.backend(root) == vcs.GIT then
        ids = commit_ids(git_out(root, "rev-list", tip, "^" .. base))
            or commit_ids(git_out(root, "rev-list", tip))
    else
        ids = commit_ids(
            jj_out(root, "log", "-r", `::({tip}) ~ ::({base})`, "--no-graph", "-T", COMMIT_TEMPLATE)
        ) or commit_ids(
            jj_out(root, "log", "-r", `::({tip})`, "--no-graph", "-T", COMMIT_TEMPLATE)
        )
    end
    if ids == nil then
        return nil
    end
    local set: { [string]: boolean } = {}
    for _, id in ipairs(ids) do
        set[id] = true
    end
    return setmetatable(set, {
        __index = function(_: { [string]: boolean }, short: string): boolean?
            if #short < MIN_SHORT_COMMIT_CHARS then
                return nil
            end
            for id in pairs(set) do
                if id:sub(1, #short) == short then
                    return true
                end
            end
            return nil
        end,
    })
end

---Say whether a revision holds a revert of a landed commit, found by the line `This reverts
---commit`.
---@param root the project root
---@param landed the landed commit, full or shortened
---@param rev the jj revset naming one revision, or in git a revision
---@return held true when a commit in the revision's history names the landed commit
function M.reverts(root: string, landed: string, rev: string): boolean
    local text = "This reverts commit " .. landed
    if vcs.backend(root) == vcs.GIT then
        local out = git_out(root, "log", rev, "-F", "--grep=" .. text, "--format=%H", "-n1")
        return out ~= nil and out:match("^%x+\n") ~= nil
    end
    local out = jj_out(
        root,
        "log",
        "-r",
        "::(" .. rev .. ') & description(substring:"' .. text .. '")',
        "--no-graph",
        "-T",
        COMMIT_TEMPLATE
    )
    return out ~= nil and out:match("^%x+\n") ~= nil
end

---Read the commit on the remote trunk that a check record's change landed as.
---@param root the project root
---@param record the card's newest run record
---@return commit the full commit id, nil when trunk does not hold the change or a read failed
function M.settled_commit(root: string, record: check.Record): string?
    if vcs.backend(root) ~= vcs.GIT then
        return M.trunk_commit(root, record.change)
    end
    local found = forge.resolve(root)
    if not found then
        return nil
    end
    local ref = vcs.remote_trunk(root, found.remote)
    if not ref or not git_out(root, "merge-base", "--is-ancestor", record.commit, ref) then
        return nil
    end
    return record.commit
end

local function git_run(root: string): (boolean, string)
    local found, why = forge.resolve(root)
    if not found then
        return false, "Trunk cannot be pushed. " .. command.vcs_sentence(why or "", root)
    end
    local ref, read_why = vcs.remote_trunk(root, found.remote)
    if not ref then
        return false, "The remote " .. (read_why or "") .. "."
    end
    local head = git_out(root, "rev-parse", "HEAD")
    if not head then
        return false, "Git could not read the HEAD commit of " .. root .. "."
    end
    local branch = ref:sub(#found.remote + 2)
    local sha = head:match("^%x+")
    local argv = vcs.git_push(found.remote, { `{sha}:refs/heads/{branch}` })
    local out, code = os.capture(argv, { stderr = "stdout", cwd = root })
    return code == 0, out
end

---Name the sync drift a failed land printed that the landing commit did not cause.
---
---`dev sync --check` prints `differs: PATH` or `missing: PATH` for each drifted file. A path the
---commit does not touch drifted because a synced template changed, so the advice says to sync.
---@param output what the failed land printed
---@param touched the paths the landing commit touches
---@return advice the sentence to append, nil when no printed drift is the template's
function M.template_drift(output: string, touched: { string }): string?
    local mine: { [string]: boolean } = {}
    for _, path in ipairs(touched) do
        mine[path] = true
    end
    local found: { string } = {}
    for line in output:gmatch("[^\n]+") do
        local path = line:match("^%s*differs: (%S+)") or line:match("^%s*missing: (%S+)")
        if path and not mine[path] then
            found[#found + 1] = path
        end
    end
    if #found == 0 then
        return nil
    end
    table.sort(found)
    return string.format(
        "This drift is not from the card, which does not touch %s. "
            .. "A synced template changed, so run `dev sync`, land that as its own card, "
            .. "and land this card again.",
        table.concat(found, ", ")
    )
end

export type Candidate = {
    ---the local commit id
    commit: string,
    ---the jj change id
    change: string,
    ---the Gerrit Change-Id trailer of the description
    trailer: string?,
}

local function jj_candidates(root: string): { Candidate }?
    local out = jj_out(
        root,
        "log",
        "-r",
        "::@ ~ ::trunk()",
        "--no-graph",
        "-T",
        '"@@ " ++ commit_id ++ " " ++ change_id ++ "\\n" ++ description ++ "\\n"'
    )
    if out == nil then
        return nil
    end
    local found: { Candidate } = {}
    for line in out:gmatch("[^\n]*") do
        local commit, change = line:match("^@@ (%x+) (%S+)$")
        if commit and change then
            table.insert(found, 1, { commit = commit, change = change })
        elseif found[1] then
            local trailer = line:match("^Change%-Id: (I%x+)%s*$")
            if trailer then
                found[1].trailer = found[1].trailer or trailer
            end
        end
    end
    return found
end

local function candidate_name(candidate: Candidate): string
    return "change "
        .. candidate.change:sub(1, COMMIT_CHARS)
        .. " (commit "
        .. M.short(candidate.commit)
        .. ")"
end

local function trunk_copy(root: string, candidate: Candidate): string?
    local matcher = `change_id({candidate.change})`
    if candidate.trailer then
        matcher = `description(substring:"Change-Id: {candidate.trailer}")`
    end
    local out =
        jj_out(root, "log", "-r", matcher .. " & ::trunk()", "--no-graph", "-T", COMMIT_TEMPLATE)
    return out and out:match("^(%x+)")
end

local function jj_ids(root: string, revset: string): { string }
    local out = jj_out(root, "log", "-r", revset, "--no-graph", "-T", COMMIT_TEMPLATE)
    local ids: { string } = {}
    for id in (out or ""):gmatch("%x+") do
        ids[#ids + 1] = id
    end
    return ids
end

export type Drop = {
    ---the landed change to abandon
    candidate: Candidate,
    ---the trunk commit that holds the change
    copy: string,
    ---the revset suffix that leaves the other landed changes out of its children
    excluded: string,
    ---the lines to print, which the drop appends to
    lines: { string },
}

local function rebase_children(root: string, drop: Drop, children: string): boolean
    local name, copy, lines = candidate_name(drop.candidate), drop.copy, drop.lines
    local out, code =
        os.capture(jj(root, "rebase", "-s", children, "-d", copy), { stderr = "stdout" })
    if code ~= 0 then
        lines[#lines + 1] = `Kept {name}. The rebase of its unlanded children failed. `
            .. out:gsub("\n$", "")
        return false
    end
    local conflicts = out:match("New conflicts appeared[^\n]*\n(.*)")
    local line = "Rebased the unlanded children of "
        .. name
        .. " onto trunk commit "
        .. M.short(copy)
        .. "."
    if conflicts then
        line = line .. " Their conflicts stay recorded in:\n" .. conflicts:gsub("\n$", "")
    end
    lines[#lines + 1] = line
    return true
end

local function abandon_landed(root: string, drop: Drop)
    local change, copy, lines = drop.candidate.change, drop.copy, drop.lines
    local name = candidate_name(drop.candidate)
    if #jj_ids(root, change .. " & (working_copies() ~ @)") > 0 then
        lines[#lines + 1] = `Kept {name}, which another workspace holds.`
        return
    end
    local children = "children(" .. change .. ")" .. drop.excluded
    if #jj_ids(root, children) > 0 and not rebase_children(root, drop, children) then
        return
    end
    if #jj_ids(root, change .. " & @") > 0 then
        local _, code = os.capture(jj(root, "new", copy), { stderr = "null" })
        if code ~= 0 then
            lines[#lines + 1] = `Kept {name}. A fresh working copy on trunk failed.`
            return
        end
    end
    local out, code = os.capture(jj(root, "abandon", change), { stderr = "stdout" })
    if code ~= 0 then
        lines[#lines + 1] = `Kept {name}. The abandon failed. ` .. out:gsub("\n$", "")
        return
    end
    lines[#lines + 1] = `Abandoned {name}, landed on trunk as {M.short(copy)}.`
end

local function drop_jj(root: string, candidates: { Candidate }, lines: { string })
    local landed: { { candidate: Candidate, copy: string } }, changes: { string } = {}, {}
    for _, candidate in ipairs(candidates) do
        local copy = trunk_copy(root, candidate)
        if copy == nil then
            lines[#lines + 1] = `Kept {candidate_name(candidate)}, which trunk does not hold.`
        elseif #jj_ids(root, candidate.change .. " ~ ::trunk()") > 0 then
            landed[#landed + 1] = { candidate = candidate, copy = copy }
            changes[#changes + 1] = candidate.change
        end
    end
    local excluded = if #changes > 0 then ` ~ ({table.concat(changes, " | ")})` else ""
    for _, held in ipairs(landed) do
        local drop: Drop =
            { candidate = held.candidate, copy = held.copy, excluded = excluded, lines = lines }
        abandon_landed(root, drop)
    end
end

local function git_branch(root: string): string?
    local out = git_out(root, "symbolic-ref", "--short", "-q", "HEAD")
    return out and out:match("^(%S+)")
end

type DropRemoteBranchOpts = {
    --- The remote to delete the branch from.
    remote: string,
    --- The branch to delete.
    branch: string,
    --- The report lines, appended to.
    lines: { string },
}

local function drop_remote_branch(root: string, opts: DropRemoteBranchOpts)
    local out, code = os.capture(
        vcs.git_push(opts.remote, { ":" .. opts.branch }),
        { stderr = "stdout", cwd = root }
    )
    if code == 0 then
        opts.lines[#opts.lines + 1] = `Deleted remote branch {opts.branch}.`
    else
        local detail = out:gsub("\n$", "")
        opts.lines[#opts.lines + 1] = `Kept remote branch {opts.branch}. {detail}`
    end
end

local function drop_git(root: string, branch: string, lines: { string })
    local found = forge.resolve(root)
    local ref = if found then vcs.remote_trunk(root, found.remote) else nil
    if not found or not ref or not M.trunk_commit(root, "-") then
        return
    end
    if ref:sub(#found.remote + 2) == branch then
        return
    end
    local remote_ref = "refs/remotes/" .. found.remote .. "/" .. branch
    if
        git_out(root, "rev-parse", "--verify", "-q", remote_ref)
        and git_out(root, "merge-base", "--is-ancestor", remote_ref, ref)
    then
        drop_remote_branch(root, { remote = found.remote, branch = branch, lines = lines })
    end
    if not git_out(root, "show-ref", "--verify", "-q", "refs/heads/" .. branch) then
        return
    end
    if not git_out(root, "merge-base", "--is-ancestor", "refs/heads/" .. branch, ref) then
        lines[#lines + 1] = "Kept branch " .. branch .. ", which trunk does not hold."
        return
    end
    if git_branch(root) == branch then
        git_out(root, "switch", "--detach", "-q")
    end
    local deleted, why = vcs.delete_branch(root, vcs.GIT, branch)
    if deleted then
        lines[#lines + 1] = `Deleted branch {branch}.`
    elseif deleted == nil then
        lines[#lines + 1] = "Kept branch " .. branch .. ". " .. (why or "")
    end
end

local function lines_of(text: string): { string }
    local lines: { string } = {}
    for line in text:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

---Point a conflicted or missing local trunk bookmark at the remote of record's trunk.
---
---A land that stops after its push leaves the local trunk bookmark on the commit it moved there,
---while the remote holds another copy of the change. The next fetch reads both moves as a
---conflict, and abandoning the commit that the bookmark names deletes the bookmark. The remote of
---record is the one that landed, so the remote is fetched first and a bookmark ahead of it stays.
---@param root the project root, a jj project
---@return nil when the trunk bookmark is fine, else what happened
local function repair_trunk(root: string): string?
    local found = forge.resolve(root)
    local names = jj_out(root, "bookmark", "list", "--all-remotes", "-T", 'name ++ "\\n"')
    local trunk = vcs.trunk(lines_of(names or ""))
    if not found or not trunk then
        return nil
    end
    local target = `{trunk}@{found.remote}`
    local repair = `jj bookmark set {trunk} -r {target}`
    local fetched, code = fetch(root, found.remote)
    if code ~= 0 then
        return `Could not fetch {found.remote}. Run \`jj git fetch\` and then \`{repair}\` if {trunk} is conflicted or missing. `
            .. fetched:gsub("\n$", "")
    end
    local listed = jj_out(root, "bookmark", "list", "--conflicted", "-T", 'name ++ "\\n"')
    local broken = not vcs.trunk(vcs.branches(root, vcs.JJ))
    for _, line in ipairs(lines_of(listed or "")) do
        broken = broken or line == trunk
    end
    if not broken then
        return nil
    end
    local out, set_code =
        os.capture(jj(root, "bookmark", "set", trunk, "-r", target), { stderr = "stdout" })
    if set_code ~= 0 then
        return `Kept {trunk} broken. Repair it with \`{repair}\`. ` .. out:gsub("\n$", "")
    end
    return `Pointed {trunk} at {target}, where the stopped land left it.`
end

---Abandon the working copy's commit once trunk holds a copy of it, as a land does after its push.
---
---The unlanded children of the commit move onto the trunk copy first, and the working copy moves to
---a fresh commit on trunk. Commits are named by id because the change is divergent while both
---copies are visible. A trunk bookmark that the stopped land left conflicted is pointed at the
---remote's trunk.
---@param root the project root
---@param commit the working-copy commit to abandon
---@param copy the trunk commit that holds its change
---@return line what happened, a kept line when a step failed
function M.drop_pushed(root: string, commit: string, copy: string): string
    local name = M.short(commit)
    local children = `children({commit})`
    if #jj_ids(root, children) > 0 then
        local out, code =
            os.capture(jj(root, "rebase", "-s", children, "-d", copy), { stderr = "stdout" })
        if code ~= 0 then
            return `Kept commit {name}. The rebase of its unlanded children failed. `
                .. out:gsub("\n$", "")
        end
    end
    local _, new_code = os.capture(jj(root, "new", copy), { stderr = "null" })
    if new_code ~= 0 then
        return `Kept commit {name}. A fresh working copy on trunk failed.`
    end
    local out, code = os.capture(jj(root, "abandon", commit), { stderr = "stdout" })
    if code ~= 0 then
        return `Kept commit {name}. The abandon failed. ` .. out:gsub("\n$", "")
    end
    local line = `Abandoned commit {name}, landed on trunk as {M.short(copy)}.`
    local repaired = repair_trunk(root)
    return if repaired then line .. "\n" .. repaired else line
end

---Land the working-copy change with `jj land`, or push the HEAD commit to trunk in git.
---
---Once trunk is fetched and holds a candidate's Change-Id, the local original goes: in jj the
---change is abandoned after its unlanded children move onto the trunk copy, and in git the landed
---branch is deleted here and on the remote. A candidate that trunk does not hold stays.
---@param root the project root
---@return ok true when the land exited 0
---@return output what the land printed
---@return dropped one line for each change abandoned, branch deleted or candidate kept
function M.run(root: string): (boolean, string, { string })
    local in_git = vcs.backend(root) == vcs.GIT
    local candidates: { Candidate }? = if in_git then nil else jj_candidates(root)
    local branch: string? = if in_git then git_branch(root) else nil
    local ok: boolean, out: string
    if in_git then
        ok, out = git_run(root)
    else
        local printed, code = os.capture(
            vcs.with(vcs.base(root, vcs.JJ), "land", "--yes", "-r", "@"),
            { stderr = "stdout", cwd = root, env = { DEV_BOARD_LAND = "1" } }
        )
        ok, out = code == 0, printed
    end
    local lines: { string } = {}
    if not ok then
        return false, out, lines
    end
    if in_git and branch then
        drop_git(root, branch, lines)
    elseif candidates and #candidates > 0 then
        local found = forge.resolve(root)
        local fetched: number?
        if found then
            local _, fetch_code = fetch(root, found.remote)
            fetched = fetch_code
        end
        if fetched == 0 then
            drop_jj(root, candidates, lines)
        else
            lines[#lines + 1] = "Kept the local changes. Trunk could not be fetched to confirm."
        end
    end
    return true, out, lines
end

return M
