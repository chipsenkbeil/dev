--!nonstrict
-- Strict typing is adopted folder by folder.
local board = require("@dev/board/core")
local dev_os = require("@dev/os")
local json = require("@dev/json")

---Read the newest trunk run and file a card when it failed.
local M = {}

local CI_COMMAND = "ci"
local READ_SECONDS = 20
local SHORT_COMMIT_CHARS = 8
local FAILED = "failed"
local UNKNOWN_LINE = "trunk: verdict unknown, ci could not be read"
local UNREADABLE_BOARD = "the board could not be read"

---Build the title of the card a failed trunk run gets.
---@param run the ci run id
---@param commit the commit the run tested
---@return title the title that names the run and the short commit
function M.title(run: string, commit: string): string
    return `Trunk run {run} failed at {commit:sub(1, SHORT_COMMIT_CHARS)}`
end

---Read the newest trunk run of a repo from ci.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@return run the newest run, nil when ci lists none
---@return readable false when ci could not be reached or its output not read
function M.newest(root: string, repo: string): ({ [string]: any }?, boolean)
    -- Treat a machine without the runner as a repo with no trunk run
    if not dev_os.which(CI_COMMAND) then
        return nil, true
    end

    -- Read the newest run of the trunk pipeline from the runner
    local out, code = dev_os.capture_timed({
        CI_COMMAND,
        "-C",
        root,
        "ps",
        "-a",
        "--repo",
        repo,
        "--pipeline",
        "trunk",
        "--json",
        "-n",
        "1",
    }, READ_SECONDS)

    -- Decode the list of runs
    local doc = code == 0 and json.decode(out) or nil
    if type(doc) ~= "table" or type(doc.runs) ~= "table" then
        return nil, false
    end

    -- Check the newest run holds the fields the verdict needs
    local run = doc.runs[1]
    if run == nil then
        return nil, true
    end
    if type(run) ~= "table" or type(run.run) ~= "string" or type(run.commit) ~= "string" then
        return nil, false
    end
    return run, true
end

---Find the card a failed run already has.
---@param cards the board's cards
---@param title the title the run's card carries
---@return id the card id, nil when none carries the title
local function filed(cards: { any }, title: string): string?
    for _, card in ipairs(cards) do
        if card.name == title then
            return card.id
        end
    end
    return nil
end

---Report the repo's newest trunk run, filing a card when it failed.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param open opens the board when a card is to be filed
---@param add files a card the way `board add` does
---@return line the line to print, nil when there is nothing to say
function M.report(
    root: string,
    repo: string,
    open: () -> (any, string?),
    add: (backend: any, argv: { string }) -> any
): string?
    -- Say nothing unless the newest run failed
    local run, readable = M.newest(root, repo)
    if not readable then
        return UNKNOWN_LINE
    end
    if run == nil or run.status ~= FAILED then
        return nil
    end

    -- List the board's cards
    local title = M.title(run.run, run.commit)
    local short = run.commit:sub(1, SHORT_COMMIT_CHARS)
    local head = `trunk: run {run.run} failed at {short}`
    local backend, why = open()
    local cards
    if backend then
        cards, why = backend:cards({ summary = true })
    end
    if not cards then
        return `{head}, no card filed: {why or UNREADABLE_BOARD}`
    end

    -- File a card unless one already carries the title
    local id = filed(cards, title)
    if not id then
        local stages = backend.stages
            or board.stages(backend.column_map, backend:done_columns() or {})
        local result = add(backend, {
            title,
            "--column",
            stages.icebox,
            "--problem",
            `The trunk run {run.run} failed on commit {short}. `
                .. `Read it with \`ci ps {run.run}\` and \`ci logs {run.run} --job\`, `
                .. "and fix trunk forward.",
            "--id-only",
        })
        if result.message then
            return `{head}, no card filed: {result.message}`
        end
        id = result.output
    end
    return `{head}, card {id:sub(1, board.MIN_PREFIX)}`
end

return M
