--!strict
local check = require("@dev/board/check")
local config = require("@dev/config")
local core = require("@dev/board/core")
local land = require("@dev/board/land")
local box = require("@dev/cmd/box")
local ciclient = require("@dev/ciclient")
local command = require("@dev/command")
local follow = require("@dev/cmd/follow")
local fs = require("@dev/fs")
local os = require("@dev/os")
local json = require("@dev/json")
local store = require("@dev/board/store")

---Read the newest run of every pipeline ci starts on trunk and file a card when one failed.
local M = {}

local CI_COMMAND = "ci"
local CI_DIR = ".ci"
local READ_SECONDS = 20
local RUN_LIMIT = 50
local LOCAL_SOURCE = "local"
local SHORT_COMMIT_CHARS = 8
local DONE_SLACK_SECONDS = 3600
local CARD_SIZE = "2"
type RangeState = "known" | "no_green" | "unread"
local RANGE: { KNOWN: "known", NO_GREEN: "no_green", UNREAD: "unread" } =
    { KNOWN = "known", NO_GREEN = "no_green", UNREAD = "unread" }
M.FAILED = "failed"
M.PASSED = "passed"
local UNKNOWN_LINE = "trunk: verdict unknown, ci could not be read"
local UNREADABLE_BOARD = "the board could not be read"
local EXEMPT_LABEL = "platform-only"
local FREEZE_KEY = "board.trunk.freeze_on_red"
local NOT_CHECKED = "The freeze was not checked:"
local VERDICT_PREFIX = "dev-trunk:"
local CULPRIT_MARK = "The ci bisect"
local LATE_PREFIX = "Late answer from ci."
local JOB_FAILED = "failed"
local PLACEMENT_CAUSES: { [string]: boolean } = {
    cannot_run = true,
    machine_down = true,
    hub_upgraded = true,
    queue_timed_out = true,
    left_queue = true,
    agent_unavailable = true,
}

---One pipeline as `ci run --list --all --json` prints it, with `name`, `pipeline` and `on`.
type Pipeline = {
    ---the pipeline's declared name
    name: string,
    ---the path of the pipeline file, nil when ci does not say
    pipeline: string?,
    ---the triggers, keyed by name, nil when ci prints none
    on: { [string]: unknown }?,
}

---One run of a pipeline as `ci ps --json` prints it.
export type Run = {
    ---the run's id
    run: string,
    ---the commit the run tested
    commit: string,
    ---`failed`, `passed` or another status ci reports, nil when ci does not say
    status: string?,
    ---when the run began, in seconds since the epoch, nil when ci does not say
    created_at: number?,
}

---A run that no verdict counts because ci could place none of its failed jobs.
export type Skip = {
    ---the pipeline's declared name
    pipeline: string,
    ---the skipped run's id
    run: string,
    ---the causes ci recorded on the failed jobs, comma-separated
    cause: string,
}

---One trigger pipeline with its newest run and the newest green run before it.
export type Reading = {
    ---the pipeline's declared name
    pipeline: string,
    ---the newest run
    run: Run,
    ---the newest passed run older than `run`, nil when none is among the runs read
    green: Run?,
}

---The result of filing a card the way `board add` does.
export type Added = {
    ---why no card was filed, nil when one was
    message: string?,
    ---the new card's id
    output: string?,
}

---The call that files a card the way `board add` does.
export type Add = (backend: core.Backend, argv: { string }) -> Added

---The test of whether a revision holds a commit.
export type Holds = (root: string, commit: string, rev: string) -> boolean

---The read of the commits a tip holds and a base lacks, nil when the tip is not in the repo.
export type Range = (root: string, tip: string, base: string) -> { [string]: boolean }?

---A card landed in a red run's range.
type Found = {
    ---the card's full id
    id: string,
    ---the card's title
    name: string,
    ---the card's comments, as read to find its land note
    comments: { core.Comment },
}

local function fields(value: unknown): { [string]: unknown }?
    if type(value) ~= "table" then
        return nil
    end

    -- Decoded JSON holds anything, and each field is checked where it is read
    return value :: { [string]: unknown }
end

local function items(value: unknown): { unknown }?
    if type(value) ~= "table" then
        return nil
    end

    -- Decoded JSON holds anything, and each item is checked where it is read
    return value :: { unknown }
end

local function run_of(value: unknown): Run?
    local record = fields(value)
    if record == nil then
        return nil
    end
    local id, commit, status, created_at =
        record.run, record.commit, record.status, record.created_at
    if type(id) ~= "string" or type(commit) ~= "string" then
        return nil
    end
    return {
        run = id,
        commit = commit,
        status = if type(status) == "string" then status else nil,
        created_at = if type(created_at) == "number" then created_at else nil,
    }
end

---Build the title of the card a failed trigger run gets.
---@param pipeline the pipeline's declared name
---@param run the ci run id
---@param commit the commit the run tested
---@return title the title that names the pipeline, the run and the short commit
function M.title(pipeline: string, run: string, commit: string): string
    return `{pipeline} run {run} failed at {commit:sub(1, SHORT_COMMIT_CHARS)}`
end

---Name the file that holds the commit the last ship moved a board's main checkout onto.
---@param name the board's name
---@return path the file under the board state folder
function M.shipped_path(name: string): string
    local stem = name:gsub("[^%w._-]", "_")
    return `{store.dir()}/{stem}.shipped`
end

---Record the commit a ship tested, so status expects the main checkout there.
---@param name the board's name
---@param commit the full commit id the ship moved, or tried to move, the main checkout onto
---@return recorded false when the file could not be written
function M.record_ship(name: string, commit: string): boolean
    local made = fs.mkdir(store.dir(), { parents = true })
    if not made then
        return false
    end
    local written = fs.write(M.shipped_path(name), commit .. "\n")
    return written == true
end

---Say when the main checkout is behind trunk.
---
---A checkout on trunk or on the commit of the last ship has no line. A board that deploys keeps it
---on the shipped commit until the next ship.
---@param root the project root, the main checkout or one of its workspaces
---@param name the board's name
---@return line the commit count and the command that moves the checkout, nil when not behind
function M.behind_line(root: string, name: string): string?
    local main = follow.main(root)
    if not main then
        return nil
    end
    local behind, base = land.behind_trunk(main)
    if not behind or behind == 0 then
        return nil
    end
    local shipped = fs.read(M.shipped_path(name))
    if shipped and base and shipped:match("^%x+") == base then
        return nil
    end
    local noun = if behind == 1 then "commit" else "commits"
    return `main checkout: {behind} {noun} behind trunk, run dev follow`
end

---Read every pipeline ci lists, which it prints as one JSON object per line.
---@param root the project root
---@return docs each pipeline's `name`, `pipeline` path and `on` table, in listing order
---@return readable false when ci could not be reached or its output not read
local function listed(root: string): ({ Pipeline }, boolean)
    local out, code = os.capture_timed(
        { CI_COMMAND, "-C", root, "run", ciclient.run_list(), "--all", "--json" },
        READ_SECONDS
    )
    if code ~= 0 then
        return {}, false
    end
    local docs: { Pipeline } = {}
    for line in out:gmatch("[^\n]+") do
        local doc: unknown = json.decode(line)
        local record = fields(doc)
        if record == nil then
            return {}, false
        end
        local name, path = record.name, record.pipeline
        if type(name) ~= "string" then
            return {}, false
        end
        docs[#docs + 1] = {
            name = name,
            pipeline = if type(path) == "string" then path else nil,
            on = fields(record.on),
        }
    end
    return docs, true
end

---Read the pipelines of the `.ci` files trunk holds, which ci lists from a scratch copy of them.
---@param root the project root
---@return docs each pipeline ci lists, nil when trunk holds no `.ci` file or it could not be read
local function listed_at_trunk(root: string): { Pipeline }?
    local files = land.trunk_files(root, CI_DIR)
    if not files or next(files) == nil then
        return nil
    end
    local dir = fs.mktemp({ prefix = "dev-trunk-ci", dir = true })
    if not dir then
        return nil
    end

    -- Copy the files under the same names and let ci list them
    local copied = true
    for name, text in pairs(files) do
        local path = `{dir}/{name}`
        local made = fs.mkdir(fs.dirname(path), { parents = true })
        if not made or not fs.write(path, text) then
            copied = false
            break
        end
    end
    local docs, readable = {}, false
    if copied then
        docs, readable = listed(dir)
    end
    fs.remove(dir, { recursive = true })
    return if readable then docs else nil
end

---Say whether a pipeline's `on` table sets a key.
---@param doc the pipeline as ci lists it
---@param key the trigger, `change`, `trunk` or `nightly`
---@return set true when the key is true
local function triggers(doc: Pipeline, key: string): boolean
    local on = doc.on
    return on ~= nil and on[key] == true
end

---List the pipelines ci starts on a trunk move or nightly.
---
---The list comes from the `.ci` files as trunk holds them, so a working copy behind trunk neither
---misses a new pipeline nor lists a removed one. Where trunk holds no `.ci` file or cannot be read,
---the working copy's files give it.
---@param root the project root
---@param trunk_only set to keep only the pipelines the `trunk` trigger starts
---@return names the declared names in name order, empty when none runs on a trigger
---@return readable false when ci could not be reached or its output not read
---@return from_trunk true when the list comes from trunk's `.ci` files, false for the working copy's
function M.pipelines(root: string, trunk_only: boolean?): ({ string }, boolean, boolean)
    local at_trunk = listed_at_trunk(root)
    local from_trunk = at_trunk ~= nil
    local own: { Pipeline } = {}
    local own_readable = true
    if not at_trunk then
        own, own_readable = listed(root)
    end
    local docs: { Pipeline } = at_trunk or own
    if not own_readable then
        return {}, false, false
    end

    -- Keep each pipeline the trunk trigger starts, and the nightly ones unless trunk_only is set
    local names: { string } = {}
    for _, doc in ipairs(docs) do
        if triggers(doc, "trunk") or (not trunk_only and triggers(doc, "nightly")) then
            names[#names + 1] = doc.name
        end
    end
    table.sort(names)
    return names, true, from_trunk
end

---Say whether a check row runs a pipeline, as `ci run NAME` or `ci run PATH` does.
---@param row the card's check row
---@param doc the pipeline as ci lists it
---@return runs true when the row names the pipeline
local function runs_pipeline(row: string, doc: Pipeline): boolean
    -- Read every word after `run` up to the `--` that ends the options, so a flag's value cannot
    -- hide the pipeline
    local words = check.words(row)
    if words[1] ~= CI_COMMAND then
        return false
    end
    local at = table.find(words, "run")
    if not at then
        return false
    end
    local listed_path = doc.pipeline or ""
    for i = at + 1, #words do
        local word = words[i]
        if word == "--" then
            return false
        end
        local path = (word:gsub("^%./", ""))
        if
            word:sub(1, 1) ~= "-"
            and (
                word == doc.name
                or listed_path == word
                or listed_path:sub(-#path - 1) == "/" .. path
            )
        then
            return true
        end
    end
    return false
end

---Name why a card's own check rows run a pipeline that only a trigger starts.
---
---A pipeline is trigger-only when its `on` table sets `trunk` or `nightly` and not `change`. A
---card with the `platform-only` label, the change that exists on one platform alone, may list
---one. A machine without ci, or a listing dev cannot read, gives no problem.
---@param root the project root
---@param card the card with its `checks` rows and `labels`
---@return problem the refusal, nil when the card may land
function M.row_problem(root: string, card: { checks: { string }?, labels: { string }? }): string?
    if table.find(card.labels or {}, EXEMPT_LABEL) or not os.which(CI_COMMAND) then
        return nil
    end
    local docs, readable = listed(root)
    if not readable then
        return nil
    end
    for _, row in ipairs(card.checks or {}) do
        for _, doc in ipairs(docs) do
            local only = (triggers(doc, "trunk") or triggers(doc, "nightly"))
                and not triggers(doc, "change")
            if only and runs_pipeline(row, doc) then
                return `The check row \`{row}\` runs the {doc.name} pipeline, which only a trunk `
                    .. `or nightly trigger starts. Remove the row, or add the {EXEMPT_LABEL} `
                    .. "label when the change exists on one platform alone."
            end
        end
    end
    return nil
end

---List the jobs of a listed run that ended in one state.
---@param record the run as `ci ps -a --json` lists it
---@param state the job state to keep
---@return jobs the job ids, in the order ci lists them
local function jobs_in(record: { [string]: unknown }, state: string): { string }
    local names: { string } = {}
    for _, job in ipairs(items(record.jobs) or {}) do
        local entry = fields(job)
        local name = if entry then entry.job else nil
        if entry and entry.state == state and type(name) == "string" then
            names[#names + 1] = name
        end
    end
    return names
end

---Name the failed runs whose failed jobs all passed again in reruns at the same commit.
---
---A rerun lists `follow` as `{"run":ID,"kind":"rerun","cause":TEXT}`, where ID is the run it reran,
---and a bisect probe lists the kind `bisect`. A rerun counts only when it tested the same commit as
---the run it follows, and a rerun of a rerun counts toward the run at the head of the chain. A
---failed run with no failed job in the list, or with a job that neither passed nor failed, is never
---named.
---@param listed the runs ci listed, newest first
---@return cleared the ids of the failed runs that reruns cleared
local function cleared_runs(listed: { unknown }): { [string]: boolean }
    -- Track each failed run's failed jobs and the jobs its reruns passed
    local RERUN_KIND = "rerun"
    local failed: { [string]: { string } } = {}
    local commits: { [string]: string } = {}
    local head_of: { [string]: string } = {}
    local passed_again: { [string]: { [string]: boolean } } = {}

    -- Walk oldest first, so a run is seen before the reruns that follow it
    for i = #listed, 1, -1 do
        local record = fields(listed[i])
        local id, commit = if record then record.run else nil, if record then record.commit else nil
        if record and type(id) == "string" and type(commit) == "string" then
            local link = fields(json.present(record.follow))
            if link == nil then
                local names = if record.status == M.FAILED then jobs_in(record, JOB_FAILED) else {}
                local unpassed = #(items(record.jobs) or {}) - #jobs_in(record, M.PASSED)
                if #names > 0 and #names == unpassed then
                    failed[id], commits[id], head_of[id], passed_again[id] = names, commit, id, {}
                end
            elseif link.kind == RERUN_KIND and type(link.run) == "string" then
                local head = head_of[link.run]
                if head and commits[head] == commit then
                    head_of[id] = head
                    for _, name in ipairs(jobs_in(record, M.PASSED)) do
                        passed_again[head][name] = true
                    end
                end
            end
        end
    end

    -- Name each failed run whose every failed job passed again
    local cleared: { [string]: boolean } = {}
    for id, names in pairs(failed) do
        local all = true
        for _, name in ipairs(names) do
            all = all and passed_again[id][name] == true
        end
        cleared[id] = all or nil
    end
    return cleared
end

---Say whether every failed job of a run failed before its first step.
---
---`ci ps RUN --json` records such a job with a `cause` such as `setup_failed` and an empty `steps`
---list, where a test that failed inside a step has a null `cause` and a failed step. A record dev
---cannot read, or a job with no `steps` list, says no.
---@param root the project root
---@param run the failed run's id
---@return setup true when the run has failed jobs and each one never reached a step
local function failed_before_steps(root: string, run: string): boolean
    local out, code =
        os.capture_timed({ CI_COMMAND, "-C", root, "ps", run, "--json" }, READ_SECONDS)
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    local jobs = if record then items(record.jobs) else nil
    if jobs == nil then
        return false
    end
    local count = 0
    for _, job in ipairs(jobs) do
        local entry = fields(job)
        if entry and entry.state == JOB_FAILED then
            local steps = items(entry.steps)
            if type(json.present(entry.cause)) ~= "string" or steps == nil or #steps > 0 then
                return false
            end
            count += 1
        end
    end
    return count > 0
end

---Keep the runs that count toward a pipeline's verdict.
---
---A run that follows another, a bisect probe or a rerun, is never the pipeline's newest verdict
---or its last green run, and a same-commit rerun of a setup failure counts toward the run it
---reran instead. A local run, from a check row or `dev --remote`, tests a working tree and not a
---pushed commit: ci lists it with a null `commit` and a `source` that starts `local`, so it never
---counts either. A pushed run with no commit stays in the list, where it makes the list
---unreadable.
---@param runs the runs ci listed, newest first
---@return kept the runs that follow no other and are not local, in the same order
local function verdict_runs(runs: { unknown }): { unknown }
    local kept: { unknown } = {}
    for _, run in ipairs(runs) do
        local record = fields(run)
        local source = if record then record.source else nil
        local is_local = record ~= nil
            and json.present(record.commit) == nil
            and type(source) == "string"
            and source:sub(1, #LOCAL_SOURCE) == LOCAL_SOURCE
        if not is_local and (record == nil or json.present(record.follow) == nil) then
            kept[#kept + 1] = run
        end
    end
    return kept
end

---Read the runs of one pipeline from ci, newest first.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param pipeline the pipeline's declared name
---@return runs the runs that count toward the verdict, empty when ci lists none
---@return readable false when ci could not be reached or the newest run lacks a field
local function runs_of(root: string, repo: string, pipeline: string): ({ Run }, boolean)
    -- Read the newest runs of the pipeline from the runner
    local out, code = os.capture_timed({
        CI_COMMAND,
        "-C",
        root,
        "ps",
        "-a",
        ciclient.project_flag(),
        repo,
        "--pipeline",
        pipeline,
        "--json",
        "-n",
        tostring(RUN_LIMIT),
    }, READ_SECONDS)

    -- Decode the list of runs
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    local listed_runs = if record then items(record.runs) else nil
    if listed_runs == nil then
        return {}, false
    end

    -- Check the newest run holds the fields the verdict needs
    local kept = verdict_runs(listed_runs)
    local newest = kept[1]
    if newest == nil then
        return {}, true
    end
    if run_of(newest) == nil then
        return {}, false
    end
    local cleared = cleared_runs(listed_runs)
    local runs: { Run } = {}
    for _, item in ipairs(kept) do
        local run = run_of(item)
        if run then
            -- Lift a cleared run only when each of its failed jobs failed before its first step
            if cleared[run.run] and failed_before_steps(root, run.run) then
                run.status = M.PASSED
            end
            runs[#runs + 1] = run
        end
    end
    return runs, true
end

---Say what ci found about a failed run's first bad commit.
---@param root the project root
---@param run the failed run's id
---@return sentence the first bad commit or the reason for none, nil when ci has neither
local function culprit(root: string, run: string): string?
    local out, code =
        os.capture_timed({ CI_COMMAND, "-C", root, "ps", run, "--json" }, READ_SECONDS)
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    if record == nil then
        return nil
    end
    local first_bad = json.present(record.first_bad)
    if type(first_bad) == "string" then
        return `The ci bisect names {first_bad} as the first bad commit.`
    end
    local reason = json.present(record.no_first_bad)
    if type(reason) == "string" then
        return `The ci bisect found no first bad commit ({reason}).`
    end
    return nil
end

---Name why a failed run says nothing about its commit, when ci could place none of its failed jobs.
---
---A job counts only when it failed with a placement cause and never started. A run with one other
---failed job, one that started, or a record dev cannot read gives no cause.
---@param root the project root
---@param run the failed run's id
---@return cause the failed jobs' causes, comma-separated, nil when the run failed for real
local function placement_cause(root: string, run: string): string?
    local out, code =
        os.capture_timed({ CI_COMMAND, "-C", root, "ps", run, "--json" }, READ_SECONDS)
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    local jobs = if record then items(record.jobs) else nil
    if jobs == nil then
        return nil
    end
    local causes: { string } = {}
    for _, job in ipairs(jobs) do
        local entry = fields(job)
        if entry and entry.state == JOB_FAILED then
            local cause = json.present(entry.cause)
            if
                type(cause) ~= "string"
                or not PLACEMENT_CAUSES[cause]
                or json.present(entry.started_at) ~= nil
            then
                return nil
            end
            if not table.find(causes, cause) then
                causes[#causes + 1] = cause
            end
        end
    end
    if #causes == 0 then
        return nil
    end
    return table.concat(causes, ", ")
end

---Find the newest wanted run of a pipeline that ran, and the newer wanted runs skipped on the way.
---@param root the project root
---@param pipeline the pipeline's declared name
---@param runs the pipeline's runs, newest first
---@param wanted says whether a run is a candidate at all
---@return at the index of the run that ran, nil when every candidate was skipped
---@return skips each failed candidate that never placed a job, newest first
local function newest_ran(
    root: string,
    pipeline: string,
    runs: { Run },
    wanted: (run: Run) -> boolean
): (number?, { Skip })
    local skips: { Skip } = {}
    for i, run in ipairs(runs) do
        if wanted(run) then
            local cause = if run.status == M.FAILED then placement_cause(root, run.run) else nil
            if cause == nil then
                return i, skips
            end
            skips[#skips + 1] = { pipeline = pipeline, run = run.run, cause = cause }
        end
    end
    return nil, skips
end

---Say which run a verdict skipped and why.
---@param skip the skipped run
---@return line the pipeline, the run id and the cause, as one sentence
function M.skip_line(skip: Skip): string
    return `{skip.pipeline}: run {skip.run} skipped, no failed job started ({skip.cause}), `
        .. "so it reads unknown"
end

---Read the newest run of every trigger pipeline and the green run before it.
---
---A pipeline with no run is left out. Each reading names its run id and commit. A failed run whose
---failed jobs all failed at placement is skipped, and the newest run that ran takes its place.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@return readings each trigger pipeline's newest run, in pipeline name order
---@return readable false when ci could not be reached or its output not read
---@return skips each run skipped for failing at placement, in pipeline name order
function M.read(root: string, repo: string): ({ Reading }, boolean, { Skip })
    -- Treat a machine without the runner as a repo with no trigger pipeline
    if not os.which(CI_COMMAND) then
        return {}, true, {}
    end

    -- Read each trigger pipeline's runs
    local names, readable = M.pipelines(root)
    if not readable then
        return {}, false, {}
    end
    local readings: { Reading } = {}
    local skipped: { Skip } = {}
    for _, pipeline in ipairs(names) do
        local runs, read = runs_of(root, repo, pipeline)
        if not read then
            return {}, false, {}
        end

        -- Take the newest run that ran, then the newest passed run before it
        local at, skips = newest_ran(root, pipeline, runs, function()
            return true
        end)
        table.move(skips, 1, #skips, #skipped + 1, skipped)
        local run = if at then runs[at] else nil
        if at and run then
            local green: Run? = nil
            for i = at + 1, #runs do
                local older = runs[i]
                if older.status == M.PASSED then
                    green = older
                    break
                end
            end
            readings[#readings + 1] = { pipeline = pipeline, run = run, green = green }
        end
    end
    return readings, true, skipped
end

---Read each trigger pipeline's newest run at or before a commit.
---
---A pipeline with no run at or before the commit is left out. A run whose commit the repo does
---not hold counts as later. A failed run whose failed jobs all failed at placement is skipped,
---and the newest older run that ran takes its place. With `finished` set, a run that is neither
---passed nor failed is passed over too, so a queued or running run is no reading.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param commit the commit the runs must precede or equal
---@param finished set to count only passed and failed runs
---@param trunk_only set to read only the pipelines the `trunk` trigger starts
---@return readings each pipeline's `pipeline` and its `run`, in pipeline name order
---@return readable false when ci could not be reached or its output not read
---@return skips each run skipped for failing at placement, in pipeline name order
---@return from_trunk true when the pipelines come from the `.ci` files trunk holds
function M.newest_at(
    root: string,
    repo: string,
    commit: string,
    finished: boolean?,
    trunk_only: boolean?
): ({ Reading }, boolean, { Skip }, boolean)
    -- Treat a machine without the runner as a repo with no trigger pipeline
    if not os.which(CI_COMMAND) then
        return {}, true, {}, false
    end

    -- Keep the first run of each pipeline whose commit the given commit holds and that ran
    local names, readable, from_trunk = M.pipelines(root, trunk_only)
    if not readable then
        return {}, false, {}, false
    end
    local readings: { Reading } = {}
    local skipped: { Skip } = {}
    for _, pipeline in ipairs(names) do
        local runs, read = runs_of(root, repo, pipeline)
        if not read then
            return {}, false, {}, false
        end
        local at, skips = newest_ran(root, pipeline, runs, function(run: Run)
            if finished and run.status ~= M.PASSED and run.status ~= M.FAILED then
                return false
            end
            return land.holds(root, run.commit, commit)
        end)
        table.move(skips, 1, #skips, #skipped + 1, skipped)
        local run = if at then runs[at] else nil
        if run then
            readings[#readings + 1] = { pipeline = pipeline, run = run }
        end
    end
    return readings, true, skipped, from_trunk
end

---Name each pipeline that runs on a trunk move and has no green run holding a commit.
---
---A run counts when it passed and its commit holds the given one, so a green run of a later trunk
---commit covers it. Only the `trunk` trigger counts, never `nightly`. A repo with no such pipeline
---has nothing to wait for. A machine without the runner reads as ci that cannot be reached, which
---keeps a card that can still move later.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param commit the landed commit the runs must hold
---@param holds reads the ancestry, `land.holds` when nil
---@return waiting the pipelines with no green run that holds the commit, in name order
---@return readable false when ci could not be reached or its output not read
function M.uncovered(
    root: string,
    repo: string,
    commit: string,
    holds: Holds?
): ({ string }, boolean)
    -- Stop when ci is not installed
    local ancestor = holds or land.holds
    if not os.which(CI_COMMAND) then
        return {}, false
    end

    -- List the pipelines that run on a trunk move
    local docs, readable = listed(root)
    if not readable then
        return {}, false
    end
    local names: { string } = {}
    for _, doc in ipairs(docs) do
        if triggers(doc, "trunk") then
            names[#names + 1] = doc.name
        end
    end
    table.sort(names)

    -- Keep each pipeline whose runs hold no passed run that holds the commit
    local waiting: { string } = {}
    for _, pipeline in ipairs(names) do
        local runs, read = runs_of(root, repo, pipeline)
        if not read then
            return {}, false
        end
        local covered = false
        for _, run in ipairs(runs) do
            if run.status == M.PASSED and ancestor(root, commit, run.commit) then
                covered = true
                break
            end
        end
        if not covered then
            waiting[#waiting + 1] = pipeline
        end
    end
    return waiting, true
end

---Find the card a failed run already has.
---@param cards the board's cards
---@param reading the failed run's reading
---@return id the card id, nil when none carries the run's title
function M.card_for(cards: { core.Card }, reading: Reading): string?
    local title = M.title(reading.pipeline, reading.run.run, reading.run.commit)
    for _, card in ipairs(cards) do
        if card.name == title then
            return card.id
        end
    end
    return nil
end

---Name why a red trigger run stops every landing, when the project asks for the freeze.
---
---Only `[board.trunk] freeze_on_red = true` as trunk holds it turns it on, so the landing change
---cannot set it. The newest finished run of each pipeline the `trunk` trigger starts counts, one
---that only the `nightly` trigger starts never, and a newer finished green run lifts the stop. A
---run still queued or running neither sets nor lifts it. A card with the `trunk-blocker` label,
---the red card that fixes or reverts the run, may land. A run skipped for failing at placement is
---named on standard error and reads as no run. A trunk config, a fetch or a ci that cannot be
---read gives no problem and prints one line on standard error, saying the freeze was not checked
---and why. Ci lists the pipelines of the `.ci` files trunk holds, so a working copy behind trunk
---still sees a new pipeline. Where trunk holds none, ci lists the working copy's, and a working
---copy that does not hold trunk's tip gives the same line, as its list may lack one trunk has.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param backend the board, to find the card filed for the red run
---@param labels the labels of the card that lands
---@return problem the refusal, nil when the landing may go on
function M.freeze_problem(
    root: string,
    repo: string,
    backend: core.Backend,
    labels: { string }?
): string?
    -- Let the red card that fixes the run past the freeze, then read the setting as trunk holds it
    if table.find(labels or {}, core.TRUNK_BLOCKER) then
        return nil
    end
    local text, why = land.trunk_config(root)
    if not text then
        -- Trunk's file cannot say, so the working copy's and the user's setting decide the line
        if config.get(root, FREEZE_KEY) == true then
            command.note(`{NOT_CHECKED} {why or "Trunk's config could not be read."}`)
        end
        return nil
    end
    if config.get_text(root, FREEZE_KEY, text) ~= true then
        return nil
    end

    -- Fetch trunk's tip
    local tip = land.fetched_commit(root, land.TRUNK_REVSET)
    if not tip then
        command.note(`{NOT_CHECKED} Trunk could not be fetched or read.`)
        return nil
    end

    -- Read each trigger pipeline's newest finished run at or before trunk, and find a red one
    local readings, readable, skipped, from_trunk = M.newest_at(root, repo, tip, true, true)
    if not readable then
        command.note(`{NOT_CHECKED} Trigger runs could not be read from ci.`)
        return nil
    end

    -- Stop when the pipelines came from a working copy that is behind the tip, so they are stale
    if not from_trunk and not land.holds(root, tip, "@") then
        local base = land.base_commit(root)
        local behind = if base then base:sub(1, SHORT_COMMIT_CHARS) else "an unreadable commit"
        command.note(
            `{NOT_CHECKED} The working copy, on {behind}, does not hold trunk at `
                .. `{tip:sub(1, SHORT_COMMIT_CHARS)}.`
        )
        return nil
    end
    for _, skip in ipairs(skipped) do
        command.note(M.skip_line(skip))
    end
    local red: Reading? = nil
    for _, reading in ipairs(readings) do
        if reading.run.status == M.FAILED then
            red = reading
            break
        end
    end
    if not red then
        return nil
    end
    local cards = backend:cards({ summary = true })
    local id = cards and M.card_for(cards, red)
    local card = if id then `, card {id:sub(1, core.MIN_PREFIX)}` else ""
    return `Trunk is red and \`freeze_on_red\` is set: the {red.pipeline} pipeline's run `
        .. `{red.run.run} failed at {red.run.commit:sub(1, SHORT_COMMIT_CHARS)}{card}. Land `
        .. `waits until a newer run of it passes. Only a card labelled \`{core.TRUNK_BLOCKER}\` `
        .. "lands past the freeze."
end

---What filing and linking the cards of a verdict needs.
type Filing = {
    ---the board
    backend: core.Backend,
    ---the board's cards
    cards: { core.Card },
    ---the board's column names
    stages: core.Stages,
    ---the project root
    root: string,
    ---files a card the way `board add` does
    add: Add,
    ---reads the commits one revision holds and another lacks
    range: Range,
}

---List the landed cards whose commit the failed run holds and the last green run lacks.
---@param filing the board and what it needs
---@param reading the failed run's reading
---@return found each card in the range, `id` and `name`, in board order
---@return state `known`, `no_green` when the reading holds no green run to start the range, or
---`unread` when the failed commit is not in the local repo
local function range_cards(filing: Filing, reading: Reading): ({ Found }, RangeState)
    -- Name no range unless a green run starts it and the failed commit is here
    local backend, stages = filing.backend, filing.stages
    local green = reading.green
    if not green then
        return {}, RANGE.NO_GREEN
    end
    local commits = filing.range(filing.root, reading.run.commit, green.commit)
    if not commits then
        return {}, RANGE.UNREAD
    end

    -- Skip each Done card that finished before the green run began
    local since: number? = nil
    if green.created_at then
        since = green.created_at - DONE_SLACK_SECONDS
    end
    local finished: { [string]: number } = {}
    local entered = backend.entered and backend:entered()
    for id, stamp in pairs(entered or {}) do
        local at = box.parse_time(stamp)
        if at then
            finished[id] = at
        end
    end

    -- Keep each landed card whose commit sits in the range
    local found: { Found } = {}
    for _, card in ipairs(filing.cards) do
        local waiting = card.column == stages.release
        local done = card.done
            and card.kind ~= core.Kind.EPIC
            and (not since or not entered or (finished[card.id] or since) >= since)
        if waiting or done then
            local comments = backend:comments(card.id)
            local landed = comments and land.landed_commit(comments)
            if comments and landed and commits[landed] then
                found[#found + 1] = { id = card.id, name = card.name, comments = comments }
            end
        end
    end
    return found, RANGE.KNOWN
end

---Write the Problem section of a red run's card.
---@param reading the failed run's reading
---@param found the cards landed in the range
---@param state how far the range could be read
---@param named ci's answer about the first bad commit, nil when it has none yet
---@return text the sentences, one paragraph
local function problem_text(
    reading: Reading,
    found: { Found },
    state: RangeState,
    named: string?
): string
    -- Name the failed run
    local run, green = reading.run, reading.green
    local short = run.commit:sub(1, SHORT_COMMIT_CHARS)
    local parts = {
        `The {reading.pipeline} pipeline run {run.run} failed on commit {short}.`,
    }

    -- Name the range since the last green run
    if state == RANGE.NO_GREEN or green == nil then
        parts[#parts + 1] =
            `No green run is among the newest {RUN_LIMIT} of the pipeline, so the range is unknown.`
    else
        local from = green.commit:sub(1, SHORT_COMMIT_CHARS)
        parts[#parts + 1] =
            `The last green run was {green.run} at {from}, so the range is {from}..{short}.`
    end
    if state == RANGE.UNREAD then
        parts[#parts + 1] = "The failed commit is not in the local repo, so no card is linked."
    end

    -- List the cards landed in the range
    if #found > 0 then
        local names = {}
        for i, card in ipairs(found) do
            names[i] = `{card.id:sub(1, core.MIN_PREFIX)} {card.name}`
        end
        parts[#parts + 1] = `Cards landed in the range: {table.concat(names, ", ")}.`
    elseif state == RANGE.KNOWN then
        parts[#parts + 1] = "No card landed in the range."
    end
    if named then
        parts[#parts + 1] = named
    end
    parts[#parts + 1] = `Read the run with \`ci ps {run.run}\` and \`ci logs {run.run} --job\`.`
    return table.concat(parts, " ")
end

---Make the arguments that file a red run's card at the top of Ready.
---@param reading the failed run's reading
---@param ready the name of the Ready column
---@param found the cards landed in the range
---@param state how far the range could be read
---@param named ci's answer about the first bad commit, nil when it has none yet
---@return argv the arguments of `board add`
local function card_argv(
    reading: Reading,
    ready: string,
    found: { Found },
    state: RangeState,
    named: string?
): { string }
    local run = reading.run
    return {
        M.title(reading.pipeline, run.run, run.commit),
        "--column",
        ready,
        "--top",
        "--size",
        CARD_SIZE,
        "--label",
        core.TRUNK_BLOCKER,
        "--problem",
        problem_text(reading, found, state, named),
        "--change",
        "Fix trunk forward, or revert the commit that broke it.",
        "--out-of-scope",
        "Bisecting the range, which ci does.",
        "--source",
        `dev board status, the trunk verdict of the {reading.pipeline} pipeline.`,
        "--done-when",
        `The cause of run {run.run} is named in a note {core.JUDGEMENT}`,
        "--done-when",
        `The fix or the revert lands on trunk {core.JUDGEMENT}`,
        "--done-when",
        `The newest {reading.pipeline} run on trunk passes {core.JUDGEMENT}`,
        "--checks",
        "dev --remote lint",
        "--checks",
        "dev --remote test",
        "--id-only",
    }
end

---Link every card in the range that the red card does not block yet.
---
---A refused link does not stop the cards after it.
---@param backend the board
---@param id the red card's id
---@param found the cards landed in the range
---@return problem why the first link failed, nil when every card is linked
local function link_range(backend: core.Backend, id: string, found: { Found }): string?
    -- List the cards the red card already blocks
    local linked: { [string]: boolean } = {}
    for _, link in ipairs(backend:links(id) or {}) do
        if link.kind == core.LinkKind.BLOCKS then
            linked[link.id] = true
        end
    end

    -- Link the others
    local problem: string? = nil
    for _, card in ipairs(found) do
        if not linked[card.id] then
            local ok, why = backend:link(card.id, core.LinkKind.BLOCKED_BY, id)
            if not ok and not problem then
                problem = `card {card.id:sub(1, core.MIN_PREFIX)} was not linked: {why}`
            end
        end
    end
    return problem
end

---Start the line about a failed run.
---@param reading the failed run's reading
---@return head the pipeline, the run id and the short commit
local function head_line(reading: Reading): string
    local run = reading.run
    return `{reading.pipeline}: run {run.run} failed at {run.commit:sub(1, SHORT_COMMIT_CHARS)}`
end

---Add ci's answer about the first bad commit to a red card filed before ci had one.
---
---The card gets the note once. A card whose Problem names the bisect, a card that already holds
---the late note and a card in a finished column are left alone, and ci is read only for the rest.
---@param filing the board and what it needs
---@param id the red card's id
---@param reading the failed run's reading
local function add_late_culprit(filing: Filing, id: string, reading: Reading)
    -- Leave a finished card, and one whose Problem already names the bisect's answer
    local backend = filing.backend
    for _, card in ipairs(filing.cards) do
        if card.id == id and card.done then
            return
        end
    end
    local card = backend:card(id)
    if not card or (card.description or ""):find(CULPRIT_MARK, 1, true) then
        return
    end

    -- Leave a card that already got the late note
    local comments = backend:comments(id)
    if not comments then
        return
    end
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #LATE_PREFIX) == LATE_PREFIX then
            return
        end
    end

    -- Ask ci again and note the answer when it has one
    local named = culprit(filing.root, reading.run.run)
    if named then
        backend:note(id, `{LATE_PREFIX} {named}`, nil, { kind = core.NoteKind.STATUS })
    end
end

---Note a run's verdict on every card in its range that has no note for the run yet.
---
---The note is one `dev-trunk:` line that names the pipeline, the run, the range and the verdict. A
---range that could not be read has no cards, so it gets no note. A card whose note for the run
---exists is left alone, and a note the board refuses does not stop the cards after it.
---@param backend the board
---@param reading the run's reading, passed or failed
---@param found the cards landed in the range
local function note_verdict(backend: core.Backend, reading: Reading, found: { Found })
    local green = reading.green
    if not green then
        return
    end
    local run = reading.run
    local head = `{VERDICT_PREFIX} pipeline={reading.pipeline} run={run.run} `
    local body = `{head}from={green.commit} to={run.commit} verdict={assert(run.status)}`
    for _, card in ipairs(found) do
        local noted = false
        for _, comment in ipairs(card.comments) do
            if comment.body:sub(1, #head) == head then
                noted = true
                break
            end
        end
        if not noted then
            backend:note(card.id, body, nil, { kind = core.NoteKind.STATUS })
        end
    end
end

---Report one failed run, filing its card and linking the cards in its range.
---@param filing the board and what it needs
---@param reading the failed run's reading
---@return line the line to print
---@return found the cards landed in the range
local function report_red(filing: Filing, reading: Reading): (string, { Found })
    -- Find the card the run already has
    local backend = filing.backend
    local head = head_line(reading)
    local existing = M.card_for(filing.cards, reading)
    if existing then
        add_late_culprit(filing, existing, reading)
    end

    -- Find the cards landed in the range, then file the card unless one exists
    local found, state = range_cards(filing, reading)
    local id: string
    if existing then
        id = existing
    else
        local named = culprit(filing.root, reading.run.run)
        local argv = card_argv(reading, filing.stages.ready, found, state, named)
        local result = filing.add(backend, argv)
        if result.message then
            return `{head}, no card filed: {result.message}`, found
        end
        id = assert(result.output)
    end

    -- Link each card in the range to it
    local line = `{head}, card {id:sub(1, core.MIN_PREFIX)}`
    local problem = link_range(backend, id, found)
    if problem then
        line ..= `, {problem}`
    end
    return line, found
end

---Report every trigger pipeline's newest run, filing a card for each that failed.
---
---Each run that passed after an earlier green run, and each that failed, also gets its verdict
---noted once on every card in its range.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param open opens the board when a card is to be filed
---@param add files a card the way `board add` does
---@param range reads the commits one revision holds and another lacks, `land.range` when nil
---@return line the lines to print, nil when there is nothing to say
function M.report(
    root: string,
    repo: string,
    open: () -> (core.Backend?, string?),
    add: Add,
    range: Range?
): string?
    -- Say nothing unless some pipeline's newest run failed
    local readings, readable, skipped = M.read(root, repo)
    if not readable then
        return UNKNOWN_LINE
    end
    local red: { Reading } = {}
    local verdicts: { Reading } = {}
    for _, reading in ipairs(readings) do
        local status = reading.run.status
        if status == M.FAILED then
            red[#red + 1] = reading
            verdicts[#verdicts + 1] = reading
        elseif status == M.PASSED and reading.green then
            verdicts[#verdicts + 1] = reading
        end
    end
    local skip_lines: { string } = {}
    for i, skip in ipairs(skipped) do
        skip_lines[i] = M.skip_line(skip)
    end
    if #verdicts == 0 then
        return if #skip_lines > 0 then table.concat(skip_lines, "\n") else nil
    end

    -- List the board's cards
    local backend, why = open()
    local cards: { core.Card }?
    if backend then
        cards, why = backend:cards({ summary = true })
    end
    local lines: { string } = {}
    if cards == nil or backend == nil then
        for _, reading in ipairs(red) do
            lines[#lines + 1] = `{head_line(reading)}, no card filed: {why or UNREADABLE_BOARD}`
        end
        table.move(skip_lines, 1, #skip_lines, #lines + 1, lines)
        return if #lines > 0 then table.concat(lines, "\n") else nil
    end

    -- File and link each red run's card, and note each verdict on the cards in its range
    local stages = backend.stages or core.stages(backend.column_map, backend:done_columns() or {})
    local filing: Filing = {
        backend = backend,
        cards = cards,
        stages = stages,
        root = root,
        add = add,
        range = range or land.range,
    }
    for _, reading in ipairs(verdicts) do
        local found: { Found }
        if reading.run.status == M.FAILED then
            local line
            line, found = report_red(filing, reading)
            lines[#lines + 1] = line
        else
            found = range_cards(filing, reading)
        end
        note_verdict(backend, reading, found)
    end
    table.move(skip_lines, 1, #skip_lines, #lines + 1, lines)
    return if #lines > 0 then table.concat(lines, "\n") else nil
end

return M
