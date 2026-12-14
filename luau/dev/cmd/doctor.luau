--!strict
local board = require("@dev/board")
local core = require("@dev/board/core")
local command = require("@dev/command")
local config = require("@dev/config")
local dev_os = require("@dev/os")
local json = require("@dev/json")
local open = require("@dev/board/open")
local queue = require("@dev/board/queue")
local shape = require("@dev/shape")
local text = require("@dev/text")

local M = {}

type Status = "PASS" | "WARN" | "FAIL" | "UNPROVEN" | "SKIP"

type StatusSet = {
    ---the check held
    PASS: Status,
    ---the check held with a caveat
    WARN: Status,
    ---the check failed
    FAIL: Status,
    ---the check could not be run to a conclusion
    UNPROVEN: Status,
    ---the check does not apply here
    SKIP: Status,
}
local Status: StatusSet =
    { PASS = "PASS", WARN = "WARN", FAIL = "FAIL", UNPROVEN = "UNPROVEN", SKIP = "SKIP" }

type Row = {
    ---how the check ended
    status: Status,
    ---the check's id
    id: string,
    ---what the check saw, never a token
    detail: string,
}

local BOOTSTRAP = "bootstrap"
local FULL = "full"
local LOCAL = "local"
local POMB = "pomb"
local NOT_IN_PROFILE = "not in this profile"
local NO_BOARD = "the project has no [board] section in .dev/config.toml"
local NOT_OPENED = "The board did not open."
local NOT_ANSWERED = "Pomb did not answer."
local TAILNET_RUNNING = "Running"
local NETWORK_ROWS = { "board-reachable", "token-valid", "token-scope" }

---Make a row.
---@param status how the check ended
---@param id the check's id
---@param detail what the check saw
local function row(status: Status, id: string, detail: string): Row
    return { status = status, id = id, detail = detail }
end

---Make a SKIP row for each check.
---@param ids the ids of the checks
---@param detail why they are skipped
local function skipped(ids: { string }, detail: string): { Row }
    local rows: { Row } = {}
    for _, id in ipairs(ids) do
        rows[#rows + 1] = row(Status.SKIP, id, detail)
    end
    return rows
end

---Check that the node is logged in to the tailnet.
local function tailnet(): Row
    if not dev_os.which("tailscale") then
        return row(
            Status.UNPROVEN,
            "tailnet",
            "The tailscale tool is not on PATH, so its state is unknown."
        )
    end
    local out = dev_os.capture({ "tailscale", "status", "--json" }, { stderr = "null" })
    local doc: unknown = json.decode(out)
    local state = shape.text(shape.field(doc, "BackendState"))
    if not state then
        return row(Status.UNPROVEN, "tailnet", "The tailscale tool gave no BackendState.")
    end
    if state == TAILNET_RUNNING then
        return row(Status.PASS, "tailnet", `BackendState {state}`)
    end
    return row(Status.FAIL, "tailnet", `BackendState {state}, so the node is not on the tailnet.`)
end

---Show when a credential expires.
---@param expires the expiry in seconds since the epoch, nil for none
---@return the date, or `never`
local function expiry(expires: number?): string
    if expires == nil then
        return "never"
    end
    return tostring(os.date("!%Y-%m-%d", expires))
end

---Check how far a credential reaches and how long it lasts.
---@param who the credential, from the board
local function scope(who: { kind: string, boards: { string } | string, expires: number? }): Row
    local boards = if type(who.boards) == "table" then table.concat(who.boards, ",") else who.boards
    local detail = `kind {who.kind}, boards {boards}, expires {expiry(who.expires)}`
    if who.boards == "all" or who.expires == nil then
        return row(Status.WARN, "token-scope", detail)
    end
    return row(Status.PASS, "token-scope", detail)
end

---Read the credential of a Pomb board and report the three rows it answers.
---
---Pomb is reachable only when it answered. A failure that is neither a refusal nor an unreachable
---Pomb, such as a locked token store or a gateway error, proves nothing either way. The reason
---whoami returns sorts the failure, never the sentence beside it.
---@param found the board
local function credential(found: board.Board): { Row }
    local who, why, kind = found:whoami()
    if who then
        return {
            row(Status.PASS, "board-reachable", "Pomb answered."),
            row(Status.PASS, "token-valid", `accepted, read from the {who.setting} setting`),
            scope(who),
        }
    end
    local reason = why or NOT_ANSWERED
    if kind == core.WhoamiReason.UNREACHABLE then
        return {
            row(Status.FAIL, "board-reachable", reason),
            row(Status.UNPROVEN, "token-valid", NOT_ANSWERED),
            row(Status.UNPROVEN, "token-scope", NOT_ANSWERED),
        }
    end
    if kind == core.WhoamiReason.REFUSED or kind == core.WhoamiReason.EXPIRED then
        return {
            row(Status.PASS, "board-reachable", "Pomb answered."),
            row(Status.FAIL, "token-valid", reason),
            row(Status.UNPROVEN, "token-scope", "The credential was not read."),
        }
    end
    return {
        row(Status.UNPROVEN, "board-reachable", reason),
        row(Status.UNPROVEN, "token-valid", "No credential was read."),
        row(Status.UNPROVEN, "token-scope", "No credential was read."),
    }
end

---Name how many changes wait in the offline queue.
---@param count the number waiting
local function changes(count: number): string
    return if count == 1 then "1 change" else `{count} changes`
end

---Make the queue row from a count of waiting changes.
---@param waiting the count, nil when the queue could not be used
---@param why why the queue could not be used
local function queue_row(waiting: number?, why: string?): Row
    if not waiting then
        return row(Status.FAIL, "queue", why or "The queue could not be read.")
    end
    if waiting == 0 then
        return row(Status.PASS, "queue", "no change waits in the offline queue")
    end
    return row(
        Status.WARN,
        "queue",
        `{changes(waiting)} waits in the offline queue. Run dev board sync to send it.`
    )
end

---Count the offline queue from the board's settings, which never opens the backend.
---@param settings the board's settings
local function queue_of_settings(settings: open.Settings): Row
    if settings.backend ~= POMB then
        return queue_row(0, nil)
    end
    local waiting, message = queue.new(settings.name):count()
    return queue_row(waiting, if waiting then nil else text.sentence(message or ""))
end

---Check the rows of the project's board.
---@param ctx the command's context
---@param bootstrap whether the profile keeps to local checks
---@return the rows for board-reachable, token-valid, token-scope and queue
local function board_rows(ctx: command.Ctx, bootstrap: boolean): { Row }
    -- Skip every row when the project has no board
    local backend = config.get(ctx.root, "board.backend")
    if backend == nil then
        local rows = skipped(NETWORK_ROWS, if bootstrap then NOT_IN_PROFILE else NO_BOARD)
        rows[#rows + 1] = row(Status.SKIP, "queue", NO_BOARD)
        return rows
    end

    -- Fail the board rows when a setting is wrong, since reading it the usual way ends the command
    local settings, bad = open.read_settings({ root = ctx.root })
    if not settings then
        local reason = bad or NOT_OPENED
        if bootstrap then
            local rows = skipped(NETWORK_ROWS, NOT_IN_PROFILE)
            rows[#rows + 1] = row(Status.FAIL, "queue", reason)
            return rows
        end
        return {
            row(Status.FAIL, "board-reachable", reason),
            row(Status.UNPROVEN, "token-valid", NOT_OPENED),
            row(Status.UNPROVEN, "token-scope", NOT_OPENED),
            row(Status.UNPROVEN, "queue", reason),
        }
    end

    -- Count the queue alone under bootstrap, since opening a Pomb board reads its token and columns
    if bootstrap then
        local rows = skipped(NETWORK_ROWS, NOT_IN_PROFILE)
        rows[#rows + 1] = queue_of_settings(settings)
        return rows
    end

    -- Open the board, without the prompt that a missing Pomb url would raise
    local found: board.Board?, why: string?
    if backend == POMB and config.user("board.pomb.url") == nil then
        why = "The board.pomb.url setting is not set in the user config."
    else
        found, why = board.find({ root = ctx.root })
    end
    if not found then
        local reason = why or NOT_OPENED
        return {
            row(Status.FAIL, "board-reachable", reason),
            row(Status.UNPROVEN, "token-valid", NOT_OPENED),
            row(Status.UNPROVEN, "token-scope", NOT_OPENED),
            row(Status.UNPROVEN, "queue", reason),
        }
    end

    -- Read the credential, then count the queue
    local rows: { Row }
    if found.kind == LOCAL then
        rows = {
            row(Status.PASS, "board-reachable", "a local board has nothing to reach"),
            row(Status.SKIP, "token-valid", "a local board holds no credential"),
            row(Status.SKIP, "token-scope", "a local board holds no credential"),
        }
    else
        rows = credential(found)
    end
    local waiting, message = found:queued()
    rows[#rows + 1] = queue_row(waiting, message)
    return rows
end

---Collect every check's row, the failures first and the rest in check order.
---@param ctx the command's context
---@param bootstrap whether the profile keeps to local checks
local function collect(ctx: command.Ctx, bootstrap: boolean): { Row }
    local rows: { Row } = {}
    if bootstrap then
        rows = skipped({ "tailnet" }, NOT_IN_PROFILE)
    else
        rows[1] = tailnet()
    end
    for _, each in ipairs(board_rows(ctx, bootstrap)) do
        rows[#rows + 1] = each
    end
    local ordered: { Row } = {}
    for _, failed in ipairs({ true, false }) do
        for _, each in ipairs(rows) do
            if (each.status == Status.FAIL) == failed then
                ordered[#ordered + 1] = each
            end
        end
    end
    return ordered
end

---Report whether this node can run unattended work, and write nothing.
---
---Each check prints one `STATUS id detail` line, the FAIL lines first. The exit code is 0 only when
---no check failed or went unproven.
---@param opts the parsed flags
---@param ctx the command's context
---@return the exit code
function M.run(opts: command.Opts, ctx: command.Ctx): number
    local profile = shape.text(opts.profile) or FULL
    local code = 0
    for _, each in ipairs(collect(ctx, profile == BOOTSTRAP)) do
        command.say(`{each.status} {each.id} {each.detail}`)
        if each.status == Status.FAIL or each.status == Status.UNPROVEN then
            code = 1
        end
    end
    return code
end

return M
