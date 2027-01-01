--!strict
local check = require("@dev/board/check")
local fs = require("@dev/fs")
local json = require("@dev/json")
local os = require("@dev/os")
local runtime = require("@dev/runtime")

---Build, test and publish a release from the ci pipeline a project names under `[board.release]`.
local M = {}

local CI_COMMAND = "ci"
local TAG_LINE = "^v%d+%.%d+%.%d+[%w.%-]*$"
local READ_SECONDS = 60
local PULL_SECONDS = 600
local PUBLISH_SECONDS = 600
local TAG_SECONDS = 120
local REV_ENV = "DEV_SHIP_REV"
local NOTHING = "Nothing was published and no card moved."

---Find the release tag the rows of a ship printed.
---@param rows the finished rows, each with its `tail`
---@return tag the last line a row printed that is a version tag, nil when none is
function M.tag(rows: { check.Row }): string?
    for i = #rows, 1, -1 do
        local found: string?
        for line in (rows[i].tail or ""):gmatch("[^\n]+") do
            if line:match(TAG_LINE) then
                found = line
            end
        end
        if found then
            return found
        end
    end
    return nil
end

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

---List the artifacts of a run that hold the binary of a tag.
---@param root the project root
---@param run_id the ci run id
---@param tag the release tag
---@return paths the artifact paths as `ci ps` shows them, nil when ci cannot say
local function artifact_paths(root: string, run_id: string, tag: string): { string }?
    local out, code =
        os.capture_timed({ CI_COMMAND, "-C", root, "ps", run_id, "--json" }, READ_SECONDS)
    local doc: unknown = if code == 0 then json.decode(out) else nil
    local record = fields(doc)
    local artifacts = record and items(record.artifacts)
    if not artifacts then
        return nil
    end
    local prefix = `dev-{tag}-`
    local paths: { string } = {}
    for _, artifact in ipairs(artifacts) do
        local entry = fields(artifact)
        local path = entry and entry.path
        if type(path) == "string" and fs.basename(path):sub(1, #prefix) == prefix then
            paths[#paths + 1] = path
        end
    end
    return paths
end

---Pull each artifact into a folder.
---@param root the project root
---@param run_id the ci run id
---@param paths the artifact paths
---@param dir the local folder
---@return failure the sentences that say which pull failed, nil when all came
local function pull(root: string, run_id: string, paths: { string }, dir: string): string?
    for _, path in ipairs(paths) do
        local out, code = os.capture_timed(
            { CI_COMMAND, "-C", root, "cp", `{run_id}:{path}`, dir },
            PULL_SECONDS,
            { merge = true }
        )
        if code ~= 0 then
            return `The artifact {path} of ci run {run_id} could not be pulled. {NOTHING}\n{out}`
        end
    end
    return nil
end

export type Released = {
    ---the tag that was published
    tag: string,
    ---the ci run that built it
    run: string,
    ---the report to print
    text: string,
}

export type PublishOpts = {
    ---the project root ci runs in
    root: string,
    ---the workspace at the shipped commit, where `dev release tag` and `dev release publish` run
    workspace: string,
    ---the full id of the shipped commit, which the tag names
    commit: string,
    ---the pipeline the project names
    pipeline: string,
    ---the finished rows, one of which printed the release tag
    rows: { check.Row },
    ---how long the pipeline may run
    seconds: number,
}

---Run the release pipeline at the tag the rows name, pull its artifacts, push the tag and publish.
---@param opts the project, the pipeline, the rows and the limit
---@return released the tag, the run id and what the publish printed, nil when nothing was published
---@return refusal the sentences that say why nothing was published
function M.publish(opts: PublishOpts): (Released?, string?)
    -- Take the tag a row printed
    local tag = M.tag(opts.rows)
    if not tag then
        return nil,
            `The release pipeline {opts.pipeline} needs a tag, and no row printed one. {NOTHING}`
    end

    -- Run the pipeline by name at the tag, the one run that builds and tests the release
    local remote = require("@dev/remote")
    local env: { [string]: string | number } = {}
    local label = remote.run_label(opts.root, {
        DEV_AGENT = os.getenv("DEV_AGENT"),
        DEV_CI_COMMAND = remote.Command.RELEASE,
    }, { tty = false })
    if label then
        env.DEV_AGENT = label
    end
    local words = { "run", opts.pipeline }
    for _, word in ipairs({ "--tree", "local", "--follow", "--priority", "--", tag }) do
        words[#words + 1] = word
    end
    local argv = { CI_COMMAND, "-C", opts.workspace }
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    local row = check.run({
        root = opts.workspace,
        run = table.concat(words, " "),
        argv = argv,
        seconds = opts.seconds,
        env = env,
    })
    local id = row.run_id
    if row.result ~= check.Result.PASS then
        return nil,
            `The release pipeline {opts.pipeline} run {id} did not pass at {tag}. {NOTHING}\n`
                .. (row.reason and `{row.reason}\n` or "")
                .. row.tail
    end

    -- Pull each tested binary the run saved
    local paths = artifact_paths(opts.root, id, tag)
    if not paths then
        return nil, `The artifacts of ci run {id} could not be read. {NOTHING}`
    end
    if #paths == 0 then
        return nil, `The ci run {id} saved no dev-{tag}-TRIPLE artifact. {NOTHING}`
    end
    local dir = assert(fs.mktemp({ prefix = "release", dir = true }))
    os.on_exit(function()
        fs.remove(dir, { recursive = true })
    end)
    local failure = pull(opts.root, id, paths, dir)
    if failure then
        return nil, failure
    end

    -- Push the tag at the pinned commit, once the run passed and its artifacts are in hand
    local tagged, tag_code = os.capture_timed(
        { runtime.exe, "-C", opts.workspace, "release", "tag", "--expect", tag },
        TAG_SECONDS,
        { merge = true, env = { [REV_ENV] = opts.commit } }
    )
    if tag_code ~= 0 then
        return nil, `The tag {tag} was not pushed after ci run {id} passed. {NOTHING}\n{tagged}`
    end

    -- Publish them where the ship runs
    local out, code = os.capture_timed(
        { runtime.exe, "-C", opts.workspace, "release", "publish", tag, "--dir", dir },
        PUBLISH_SECONDS,
        { merge = true }
    )
    if code ~= 0 then
        local by_hand: { string } = {
            `The tag {tag} is pushed, so never rerun ship for it. Finish by hand in a folder DIR:`,
        }
        for _, path in ipairs(paths) do
            by_hand[#by_hand + 1] = `ci cp {id}:{path} DIR`
        end
        by_hand[#by_hand + 1] = `dev release publish {tag} --dir DIR`
        return nil,
            `The release {tag} was not published from ci run {id}. No card moved.\n{out}\n`
                .. table.concat(by_hand, "\n")
    end
    return { tag = tag, run = id, text = `Published {tag} from ci run {id}.\n{out}` }, nil
end

return M
