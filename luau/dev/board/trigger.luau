--!strict
local check = require("@dev/board/check")
local land = require("@dev/board/land")
local ciclient = require("@dev/ciclient")
local fs = require("@dev/fs")
local json = require("@dev/json")
local os = require("@dev/os")

---Read from ci the runs of the pipelines it starts on a trunk move or nightly.
local M = {}

local CI_COMMAND = "ci"
local CI_DIR = ".ci"
local READ_SECONDS = 20
local LOCAL_SOURCE = "local"
local EXEMPT_LABEL = "platform-only"
local JOB_FAILED = "failed"
---The causes ci records when it could place none of a failed run's jobs.
local PLACEMENT_CAUSES: { [string]: boolean } = {
    cannot_run = true,
    machine_down = true,
    hub_upgraded = true,
    queue_timed_out = true,
    left_queue = true,
    agent_unavailable = true,
}
M.RUN_LIMIT = 50
M.FAILED = "failed"
M.PASSED = "passed"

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

---What ci's bisect found about a failed run, with at most one field set.
export type Bisect = {
    ---the first bad commit, nil when the bisect named none
    first_bad: string?,
    ---why the bisect named none, nil when it named one or has not run
    no_first_bad: string?,
}

---The test of whether a revision holds a commit.
export type Holds = (root: string, commit: string, rev: string) -> boolean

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
    local skip = false
    for i = at + 1, #words do
        local word = words[i]
        if skip then
            skip = false
            continue
        end
        if word == "--" then
            return false
        end
        if word == "--tree" then
            skip = true
            continue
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
        tostring(M.RUN_LIMIT),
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

---Read what ci's bisect found about a failed run.
---@param root the project root
---@param run the failed run's id
---@return answer the first bad commit or the reason for none, nil when ci could not be read
function M.bisect(root: string, run: string): Bisect?
    local out, code =
        os.capture_timed({ CI_COMMAND, "-C", root, "ps", run, "--json" }, READ_SECONDS)
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    if record == nil then
        return nil
    end
    local first_bad = json.present(record.first_bad)
    if type(first_bad) == "string" then
        return { first_bad = first_bad }
    end
    local reason = json.present(record.no_first_bad)
    return { no_first_bad = if type(reason) == "string" then reason else nil }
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
---failed jobs all failed at placement is skipped, and the newest run that ran takes its place. A
---machine without ci reads as a repo with no trigger pipeline: an empty list that counts as read.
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
---passed nor failed is passed over too, so a queued or running run is no reading. A machine
---without ci reads as a repo with no trigger pipeline: an empty list that counts as read.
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

---The recent runs of one pipeline that runs on a trunk move.
export type TrunkRuns = {
    ---the pipeline's name
    pipeline: string,
    ---its runs, newest first
    runs: { Run },
}

---Read the recent runs of every pipeline that runs on a trunk move.
---
---Only the `trunk` trigger counts, never `nightly`. A machine without the runner reads as ci that
---cannot be reached.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@return pipelines each trunk pipeline with its runs, in name order
---@return readable false when ci could not be reached or its output not read
function M.trunk_runs(root: string, repo: string): ({ TrunkRuns }, boolean)
    -- Stop when ci is not installed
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

    -- Read each pipeline's runs
    local pipelines: { TrunkRuns } = {}
    for _, pipeline in ipairs(names) do
        local runs, read = runs_of(root, repo, pipeline)
        if not read then
            return {}, false
        end
        pipelines[#pipelines + 1] = { pipeline = pipeline, runs = runs }
    end
    return pipelines, true
end

---Name each trunk pipeline whose runs hold no passed run that holds a commit.
---
---A run counts when it passed and its commit holds the given one, so a green run of a later trunk
---commit covers it. A repo with no trunk pipeline has nothing to wait for.
---@param root the project root
---@param pipelines the runs `trunk_runs` read
---@param commit the landed commit the runs must hold
---@param holds reads the ancestry, `land.holds` when nil
---@return waiting the pipelines with no green run that holds the commit, in name order
function M.judge(root: string, pipelines: { TrunkRuns }, commit: string, holds: Holds?): { string }
    local ancestor = holds or land.holds
    local waiting: { string } = {}
    for _, entry in ipairs(pipelines) do
        local covered = false
        for _, run in ipairs(entry.runs) do
            if run.status == M.PASSED and ancestor(root, commit, run.commit) then
                covered = true
                break
            end
        end
        if not covered then
            waiting[#waiting + 1] = entry.pipeline
        end
    end
    return waiting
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
    local pipelines, readable = M.trunk_runs(root, repo)
    if not readable then
        return {}, false
    end
    return M.judge(root, pipelines, commit, holds), true
end

---Make a reader of the uncovered trunk pipelines that reads ci on its first call only.
---
---Every later call judges its commit against the first call's read, an unreadable read included.
---@param holds reads the ancestry, `land.holds` when nil
---@return reader a function with the shape of `uncovered` that reuses one read
function M.reader(
    holds: Holds?
): (root: string, repo: string, commit: string) -> ({ string }, boolean)
    local read: { TrunkRuns } = {}
    local readable = false
    local done = false
    return function(root: string, repo: string, commit: string): ({ string }, boolean)
        if not done then
            read, readable = M.trunk_runs(root, repo)
            done = true
        end
        if not readable then
            return {}, false
        end
        return M.judge(root, read, commit, holds), true
    end
end

return M
