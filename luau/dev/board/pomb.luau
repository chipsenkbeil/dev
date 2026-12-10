--!nonstrict
-- Strict typing is adopted folder by folder.
local core = require("@dev/board/core")
local limits = require("@dev/board/limits")
local box = require("@dev/cmd/box")
local claims = require("@dev/board/claims")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local http = require("@dev/http")
local json = require("@dev/json")
local keychain = require("@dev/board/keychain")
local passlock = require("@dev/board/passlock")
local review = require("@dev/board/review")
local runtime = require("@dev/runtime")
local store = require("@dev/board/store")
local tokenfile = require("@dev/board/tokenfile")

local present = json.present
local UNAUTHORIZED = 401
local ISSUED_VARIABLE = "DEV_BOARD_TOKEN"
local ISSUED_REFUSED = "The issued token in DEV_BOARD_TOKEN was refused by Pomb."
local ISSUED_BAD = "DEV_BOARD_TOKEN holds a token that is not plain text."
local FILE_BAD = "The token file for DEV_AGENT holds a token that is not plain text."
local FILE_REFUSED = "The role token file for DEV_AGENT was refused by Pomb."
local FILE_EXPIRED =
    "The role token file for DEV_AGENT expired. Mint it again with `dev board token mint`."
local AGENT_VARIABLE = "DEV_AGENT"
local ROLES_LIST_PATH = "/api/v1/agent-roles"
local CHILDREN_PATH = "/api/v1/auth/tokens/children"
local CONFLICT = 409
local LIMIT_REACHED = "wip_limit_reached"
local NOT_FOUND = 404
local UNKNOWN_ROLE = "unknown_role"
local CONNECT_SECONDS = 10
local RETRY_AFTER = "retry-after"
local CURL_WRITE_FAILED = 23
local REQUEST_SECONDS = 30
local WAIT_SECONDS = 50
local EXPORT_FRESH_SECONDS = 2
local WAIT_MARGIN_SECONDS = 10
local GONE = 410
local CURSOR_EXPIRED = "cursor_expired"
local TOO_MANY_REQUESTS = 429
local TOO_MANY_WAITS = "too_many_waits"
local RATE_RETRIES = 3
local RATE_DEFAULT_SECONDS = 1
local RATE_PAUSE_SECONDS = 5
local RATE_TOTAL_SECONDS = 10
local TIMED_OUT = 124
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"
local ENTRY_PATTERN = "^[%w_./][%w_. /-]*$"
local URL_PATTERN = "^https?://[%w%.%-]+:?%d*[%w%._~/%-]*$"
local CHILD_UNSET = { "BASH_ENV", "ENV", "PS4", "VERBOSE" }
local HTTP_ERROR = 400
local TOP = 0
local COMMENT_KIND = core.ACTOR.AGENT
local DEFAULT_AUTHOR = "api-token"
local ACTORS = { user = core.ACTOR.HUMAN, api_token = core.ACTOR.AGENT }
local BAD_REF = "The token must be pass:<entry> in [board.pomb] of ~/.config/dev/config.toml."
local TEMPLATE = "agent project"
local UTC_STAMP = "!%Y-%m-%dT%H:%M:%S"
local STAMP_CHARS = 19
local PAGE_LIMIT = 500
local TIME_PAGE = 200
local SECONDS_PER_DAY = 86400
local MINUTES_PER_DAY = 1440
local SUMMARY_LIMIT = 1000
local FORBIDDEN = 403
local NO_SEAT = "the task has no such seat"
local SEAT_ROLE = "reviewer"
local PERMISSION_DENIED = "permission_denied"
local EXCEEDS_GRANT = "exceeds_grant"
local QUOTA_EXCEEDED = "quota_exceeded"
local TOKEN_EXPIRED = "token_expired"
local WHOAMI_PATH = "/api/v1/auth/whoami"
local PERMISSIONS_PATH = "/api/v1/auth/permissions"
local ROLES_PATH = "/api/v1/agent-roles/standard"
local CARD_LOCKED = "card_locked"
local LINKS_DELETE = "links.delete"
local SUBTASKS_DELETE = "subtasks.delete"
local ROLES_GRANT = "roles.grant"
local ROLES_UNREADABLE = "roles.unreadable"
local SEATS_MANAGE = "seats.manage"
local ADMIN = "admin"
local ALL_BOARDS = "all"
local NEEDS_LEAD_LANE = "Making a lane needs swimlanes.create, which only the lead token holds. "
    .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml, "
    .. "then run `dev board init` without `--admin`."
local function checks_definition()
    return {
        key = core.field_key(core.CHECKS_FIELD),
        label = "Checks",
        kind = "table",
        required = true,
        columns = {
            { key = core.CHECKS_RUN, label = "Run", kind = "text", options = {}, required = true },
            {
                key = "on",
                label = "On",
                kind = "multiselect",
                options = { "local" },
                required = false,
            },
        },
    }
end

---The definitions of the allow, tests and files card fields, by name
local CARD_FIELDS = {
    [core.ALLOW_FIELD] = { label = "Allow", kind = "multiselect", options = core.ALLOW_WORDS },
    [core.TESTS_FIELD] = { label = "Tests", kind = "multiline", options = {} },
    [core.FILES_FIELD] = { label = "Files", kind = "multiline", options = {} },
}

---Pomb over its HTTP API, through `dev.http`.
---
---The token comes from `pass` and goes only in the Authorization header, so it
---is in no argument list, no environment variable, no file and no output.
local M = {}

---The most hours Pomb lets a role token live.
M.MAX_TOKEN_HOURS = 8

---The keys of the standard agent roles a board grants.
M.STANDARD_ROLE_KEYS = { "planner", "implementer", "reviewer", "verifier", "release", "lead" }

export type Reason = "bad_url"

M.Reason = { BAD_URL = "bad_url" }

export type Opts = {
    ---the server's base URL
    url: string,
    ---`pass:<entry>`, where the token is kept, unneeded when `authorize` gives one
    token: string?,
    ---the board's name
    name: string,
    ---true to send the configured token and never the issued or filed one
    lead: boolean?,
    ---true when `token` is the standing reviewer token, sent in place of the issued or filed one
    standing: boolean?,
    ---the `[board.pomb]` setting `token` was read from, `token` when nil
    setting: string?,
}

type Detail = {
    ---the board's id
    id: string,
    ---the columns in board order
    columns: { { id: string, name: string } },
}

export type Failure = {
    ---why the request failed
    reason: core.TransportReason,
    ---what the reason names: url and code, or status
    detail: { [string]: any },
    ---the refusal text it wrote, without its closing period
    text: string?,
}

type BackendFields = {
    ---the server, token reference and board name
    __opts: Opts,
    ---the token, nil until the first request
    __secret: string?,
    ---decoded export per board id, held 2 seconds and dropped by any write or wait
    __exports: { [string]: { at: number, doc: { [string]: any } } }?,
    ---the refusal text a 401 shows, set when the token came from DEV_BOARD_TOKEN or the role
    ---token file
    __issued: string?,
    ---nil until a refused Keychain token is replaced
    __healed: boolean?,
    ---the token's role name, false when it has none, nil until asked
    __who: (string | false)?,
    ---true when the token came from the role token file
    __filed: boolean?,
    ---retries used and seconds waited
    __limited: { tries: number, waited: number }?,
    ---true once an expired file token has been looked up again
    __reread: boolean?,
    ---why the latest requests failed, newest first, and shared with the backends made for other
    ---boards
    __held: { Failure }?,
    ---the board with its columns
    __detail: Detail?,
    ---palette labels by colour id
    __colors: { [string]: string }?,
    ---palette colour values by colour id
    __values: { [string]: string }?,
    ---palette colour ids by colour value
    __ids: { [string]: string }?,
    ---the board's id, once found or created
    __id: string?,
    ---the keys of the board's custom fields, once asked
    __field_keys: { [string]: boolean }?,
    ---the wire key of each card field, read once
    __keys: { [string]: string }?,
}

local Backend = {}
Backend.__index = Backend

export type Backend = typeof(setmetatable({} :: BackendFields, Backend))

local function header_value(headers, name)
    for key, value in pairs(headers or {}) do
        if type(key) == "string" and key:lower() == name then
            return value
        end
    end
end

local function listed(list, word)
    for _, item in ipairs(list) do
        if item == word then
            return true
        end
    end
    return false
end

local function denied(doc, role)
    local permission = present(doc.permission) or "needed"
    local board_id = present(doc.board_id)
    local detail = { permission = permission, board_id = board_id, role = role }
    local reason = board_id and core.TransportReason.UNASSIGNED or core.TransportReason.DENIED
    return core.transport_refusal(reason, detail), reason, detail
end

---Curl exit codes that mean the host could not be reached
local CURL_UNRESOLVED = { [5] = true, [6] = true, [7] = true }
local CURL_TIMED_OUT = 28
---Statuses a gateway answers with while Pomb is down
local GATEWAY_STATUSES = { [502] = true, [503] = true, [504] = true }
local FAILURES_KEPT = 8

---Tell whether a failure means Pomb could not be asked, as opposed to Pomb
---refusing the request.
---
---A request that never left the machine is unreachable: a `pass` that is locked
---or slow, or a request that could not resolve or connect (curl exit 5, 6 or 7). A
---timeout, a gateway error and a page that is not JSON may have followed an
---applied change, so they count only for a change that is safe to apply twice.
---Any other answer is a refusal.
---@param failure what `Backend:failure` returned
---@param idempotent boolean? whether the change may be applied twice without harm
---@return boolean unreachable true when the change may wait for a later sync
function M.unreachable(failure, idempotent)
    if type(failure) ~= "table" then
        return false
    end
    local Reason = core.TransportReason
    local reason, detail = failure.reason, failure.detail or {}
    if reason == Reason.PASS_TIMEOUT or reason == Reason.PASS_ENTRY then
        return true
    elseif reason == Reason.UNREACHABLE then
        return CURL_UNRESOLVED[detail.code] == true
            or (idempotent == true and detail.code == CURL_TIMED_OUT)
    elseif reason == Reason.REFUSED then
        return idempotent == true and GATEWAY_STATUSES[detail.status] == true
    end
    return reason == Reason.UNREADABLE and idempotent == true
end

---Tokens already read in this process, by `pass` entry.
local tokens: { [string]: string } = {}
---Entry -> true when the token came from the macOS Keychain.
local from_keychain: { [string]: boolean } = {}

local function entry_of(ref)
    local entry = type(ref) == "string" and ref:match("^pass:(.+)$")
    if entry and entry:find(ENTRY_PATTERN) and not entry:find("..", 1, true) then
        return entry
    end
end

---The role token the file for the current `DEV_AGENT` holds.
---@return string? token the token, nil when there is no agent name or no file
---@return string? message why the file is not usable
local function filed()
    local name = dev_os.getenv(AGENT_VARIABLE)
    if not name or name == "" then
        return nil
    end
    local found, _, reason, detail = tokenfile.read(name)
    if not found then
        return nil, reason and core.file_refusal(reason, nil, detail)
    end
    if found.expires > 0 and found.expires <= os.time() then
        return nil, FILE_EXPIRED
    end
    if not found.token:find(TOKEN_PATTERN) then
        return nil, FILE_BAD
    end
    return found.token
end

---The role token a lead issued, from `DEV_BOARD_TOKEN`.
---@return string? token the token, nil when the variable is unset or empty
---@return string? message why the token is not usable
local function issued()
    local value = dev_os.getenv(ISSUED_VARIABLE)
    if not value or value == "" then
        return nil
    end
    if not value:find(TOKEN_PATTERN) then
        return nil, ISSUED_BAD
    end
    return value
end

---Read the worker token from the Keychain or `pass`, without a prompt.
---
---A locked store fails at once instead of waiting for a pinentry. On a machine
---with `security`, the Keychain answers first and `pass` runs only on a miss.
---Reads queue on one lock shared by every process, and a process reads each
---entry once.
---@param ref string `pass:<entry>`
---@return string? token the token
---@return string? message why it could not be read
---@return the reason and detail, nil when the reference is bad
function M.token(ref)
    local entry = entry_of(ref)
    if not entry then
        return nil, BAD_REF
    end
    if tokens[entry] then
        return tokens[entry]
    end
    local token, code, source = passlock.read(entry)
    local Reason = core.TransportReason
    if code == TIMED_OUT then
        return nil,
            core.transport_refusal(Reason.PASS_TIMEOUT),
            { reason = Reason.PASS_TIMEOUT, detail = {} }
    elseif code ~= 0 then
        local detail = { entry = entry }
        return nil,
            core.transport_refusal(Reason.PASS_ENTRY, detail),
            { reason = Reason.PASS_ENTRY, detail = detail }
    end
    if not token or not token:find(TOKEN_PATTERN) then
        return nil,
            core.transport_refusal(Reason.PASS_EMPTY),
            { reason = Reason.PASS_EMPTY, detail = {} }
    end
    tokens[entry] = token
    from_keychain[entry] = source == passlock.Source.KEYCHAIN
    return token
end

---Forget a token that came from the Keychain, to send the next read to `pass`.
---@param ref string `pass:<entry>`
---@return boolean dropped true when the cached item was deleted and the token forgotten
local function forget(ref)
    local entry = entry_of(ref)
    if not entry or not from_keychain[entry] then
        return false
    end
    if keychain.drop(entry) ~= 0 then
        return false
    end
    tokens[entry] = nil
    from_keychain[entry] = nil
    return true
end

---Build a Pomb backend.
---@param opts the server, the token reference and the board
---@return core.Backend? backend the backend
---@return one of `Reason` when the options are not usable
function M.new(opts)
    if type(opts.url) ~= "string" or not opts.url:find(URL_PATTERN) then
        return nil, M.Reason.BAD_URL
    end
    opts.url = opts.url:gsub("/+$", "")
    opts.setting = opts.setting or "token"
    return setmetatable({ __opts = opts }, Backend)
end

function Backend:describe()
    return "pomb " .. self.__opts.name
end

---Build the link that opens a card on the host.
---@param id string the card id
---@return string url the card's page on the host
function Backend:card_url(id)
    return self.__opts.url .. "/t/" .. id
end

---@private
---@param method string the HTTP method
---@param path string the path under the server's URL
---@param body table<string, any>? the JSON body
---@param fence integer? the owner fence to send as `If-Owner-Fence`
---@param seconds integer? the whole request's time limit, 30 when nil
---@param file string? a file to send as the `file` part of a multipart body, in place of a JSON body
---@param save string? a file to write a successful answer's body to, in place of decoding it
---@return any? doc the decoded answer
---@return string? message why the call failed
---@return integer? status the HTTP status when pomb refused the call
---@return any? answer the decoded body of a refused call
function Backend:__request(method, path, body, fence, seconds, file, save)
    if method ~= "GET" then
        self.__exports = nil
    end
    if not self.__secret then
        local token, message, why
        local configured = self.__opts.lead or self.__opts.standing
        if not configured then
            token, message = issued()
        end
        if message then
            return nil, message
        end
        self.__issued = token and ISSUED_REFUSED or nil
        if not token and not configured then
            token, message = filed()
            if message then
                return nil, message
            end
            self.__issued = token and FILE_REFUSED or nil
            self.__filed = token ~= nil
        end
        if not token then
            token, message, why = M.token(self.__opts.token)
        end
        if not token then
            if why then
                self:__record(why.reason, why.detail, message)
            end
            return nil, message
        end
        self.__secret = token
    end
    local headers = { Authorization = "Bearer " .. self.__secret }
    if not file then
        headers["Content-Type"] = "application/json"
    end
    if fence then
        headers["If-Owner-Fence"] = string.format("%d", fence)
    end
    local answer, _, kind = http.request({
        method = method,
        url = self.__opts.url .. path,
        headers = headers,
        body = body and assert(json.encode(body)) or nil,
        file = file,
        timeout = seconds or REQUEST_SECONDS,
        connect_timeout = CONNECT_SECONDS,
    })
    if not answer then
        self.__limited = nil
        return nil,
            self:__refuse(
                core.TransportReason.UNREACHABLE,
                { url = self.__opts.url, code = core.curl_exit(kind) }
            )
    end
    local status, text = answer.status, answer.body
    if save and status < HTTP_ERROR then
        if not fs.write(save, text) then
            self.__limited = nil
            return nil,
                self:__refuse(
                    core.TransportReason.UNREACHABLE,
                    { url = self.__opts.url, code = CURL_WRITE_FAILED }
                )
        end
        text = ""
    end
    local hint = header_value(answer.headers, RETRY_AFTER)
    local doc
    if text == "" then
        doc = true
    else
        doc = json.decode(text)
    end
    if doc == nil then
        self.__limited = nil
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    if status ~= TOO_MANY_REQUESTS then
        self.__limited = nil
    end
    local waits = type(doc) == "table" and doc.code == TOO_MANY_WAITS
    if status == TOO_MANY_REQUESTS and not waits then
        local pause =
            self:__cooldown(tonumber(hint) or type(doc) == "table" and tonumber(doc.retry_after))
        if pause then
            dev_os.nap(pause)
            return self:__request(method, path, body, fence, seconds, file, save)
        end
    end
    local expired = status == UNAUTHORIZED and type(doc) == "table" and doc.code == TOKEN_EXPIRED
    if expired and self.__filed and not self.__reread then
        self.__reread = true
        local fresh = filed()
        if fresh and fresh ~= self.__secret then
            self.__secret = fresh
            return self:__request(method, path, body, fence, seconds, file, save)
        end
    end
    if status == UNAUTHORIZED and self.__issued then
        local message = self.__issued
        if expired then
            message = self:__refuse(core.TransportReason.EXPIRED, { status = status })
        end
        return nil, message, status, doc
    end
    if status == UNAUTHORIZED and not self.__healed and forget(self.__opts.token) then
        self.__healed = true
        self.__secret = nil
        return self:__request(method, path, body, fence, seconds, file, save)
    end
    if expired then
        return nil, self:__refuse(core.TransportReason.EXPIRED, { status = status }), status, doc
    end
    if status == FORBIDDEN and type(doc) == "table" and doc.code == PERMISSION_DENIED then
        local message, reason, detail = denied(doc, self:__role())
        detail.status = status
        self:__record(reason, detail, message)
        return nil, message, status, doc
    end
    if status == FORBIDDEN and type(doc) == "table" and doc.code == EXCEEDS_GRANT then
        local role = self:__role()
        if role then
            local action = present(doc.action)
                or present(doc.permission)
                or present(doc.message)
                or "that"
            return nil,
                self:__refuse(
                    core.TransportReason.EXCEEDS,
                    { role = role, action = action, status = status }
                ),
                status,
                doc
        end
    end
    if status == FORBIDDEN and type(doc) == "table" and doc.code == CARD_LOCKED then
        return nil,
            self:__refuse(
                core.TransportReason.LOCKED,
                { message = present(doc.message), status = status }
            ),
            status,
            doc
    end
    if status >= HTTP_ERROR then
        local detail = type(doc) == "table" and present(doc.message) or "no message"
        return nil,
            self:__refuse(
                core.TransportReason.REFUSED,
                { status = status, message = tostring(detail) }
            ),
            status,
            doc
    end
    return doc
end

---Say why a call failed, when the message starts with the text a failed request wrote.
---@param message string? the refusal text a call returned
---@return the reason and its detail, nil when the message came from somewhere else
function Backend:failure(message)
    if type(message) ~= "string" then
        return nil
    end
    for _, failure in ipairs(self.__held or {}) do
        if message:sub(1, #failure.text) == failure.text then
            return failure
        end
    end
    return nil
end

---Return the failures of the latest requests, shared with the backends made for other boards.
---@private
---@return the failures, newest first
function Backend:__hold()
    self.__held = self.__held or {}
    return self.__held
end

---Remember why a request failed, so a later request cannot erase it.
---@private
---@param reason core.TransportReason the fixed reason
---@param detail table<string, any>? what the reason names
---@param message string the refusal text written for it
function Backend:__record(reason, detail, message)
    local held = self:__hold()
    table.insert(
        held,
        1,
        { reason = reason, detail = detail or {}, text = (message:gsub("%.$", "")) }
    )
    held[FAILURES_KEPT + 1] = nil
end

---Record why a request failed and write the refusal text for it.
---@private
---@param reason core.TransportReason the fixed reason
---@param detail table<string, any>? what the reason names
---@return string message the refusal text
function Backend:__refuse(reason, detail)
    local message = core.transport_refusal(reason, detail)
    self:__record(reason, detail, message)
    return message
end

---Pick how long to wait before sending a request again after a 429.
---@private
---@param hint number? the seconds Pomb asked for, nil when it gave none
---@return number? seconds the wait, nil when the retries or the total wait are used up
function Backend:__cooldown(hint)
    local spent = self.__limited or { tries = 0, waited = 0 }
    local pause = math.min(math.max(hint or RATE_DEFAULT_SECONDS, 0), RATE_PAUSE_SECONDS)
    if spent.tries >= RATE_RETRIES or spent.waited + pause > RATE_TOTAL_SECONDS then
        self.__limited = nil
        return nil
    end
    self.__limited = { tries = spent.tries + 1, waited = spent.waited + pause }
    return pause
end

---Read the token's role name from whoami, once, and only for a refusal.
---@private
---@return string? role the role name, or nil when the token has none
function Backend:__role()
    if self.__who ~= nil then
        return self.__who or nil
    end
    self.__who = false
    local who = self:__request("GET", WHOAMI_PATH)
    if type(who) == "table" then
        self.__who = present(who.role_name) or false
    end
    return self.__who or nil
end

type Drift = {
    ---the permissions held beyond the role's template
    beyond: { string },
    ---the permissions of the role's template that are missing
    lacks: { string },
}

export type Who = {
    ---the credential's name
    name: string,
    ---the credential's kind
    kind: string,
    ---how far the credential reaches
    scope: string,
    ---the role the credential holds
    role: string?,
    ---the preset the credential was minted from
    preset: string?,
    ---the label the credential carries
    label: string?,
    ---who issued the credential
    issuer: string?,
    ---when the credential expires
    expires: number?,
    ---the boards the credential reaches
    boards: { string } | string,
    ---the permissions the credential holds
    permissions: { string },
    ---where the credential came from, a `[board.pomb]` setting or an issued token
    setting: string,
    ---how far the permissions moved from the role's template
    drift: Drift?,
}

---Read the credential behind the token in use from whoami.
---@return the credential, never its token, nil when nothing was read
---@return string? message why nothing was read
function Backend:whoami()
    local doc, message = self:__request("GET", WHOAMI_PATH)
    if not doc then
        return nil, message
    end
    if type(doc) ~= "table" then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local boards = {}
    if type(doc.boards) == "table" then
        for _, entry in ipairs(doc.boards) do
            boards[#boards + 1] = present(type(entry) == "table" and entry.name or entry) or "?"
        end
    end
    local permissions = {}
    for _, name in ipairs(type(doc.permissions) == "table" and doc.permissions or {}) do
        permissions[#permissions + 1] = tostring(name)
    end
    local drift
    if type(doc.drift) == "table" then
        drift = { beyond = {}, lacks = {} }
        for _, side in ipairs({ "beyond", "lacks" }) do
            for _, name in ipairs(type(doc.drift[side]) == "table" and doc.drift[side] or {}) do
                drift[side][#drift[side] + 1] = tostring(name)
            end
        end
    end
    local setting = self.__opts.setting
    if self.__issued == ISSUED_REFUSED then
        setting = ISSUED_VARIABLE
    elseif self.__issued == FILE_REFUSED then
        setting = "role token file"
    end
    return {
        setting = setting,
        name = present(doc.name) or "?",
        kind = present(doc.kind) or "?",
        scope = present(doc.scope) or "?",
        role = present(doc.role_name),
        preset = present(doc.preset),
        drift = drift,
        label = present(doc.label),
        issuer = type(doc.parent_token) == "table" and present(doc.parent_token.name) or nil,
        expires = tonumber(doc.expires_at),
        boards = doc.boards == "all" and "all" or boards,
        permissions = permissions,
    }
end

export type Permission = {
    ---the permission's name
    name: string,
    ---the group the permission belongs to
    group: string,
    ---the presets that hold the permission
    presets: { string },
}

---Read the permission catalog, which any token may read.
---@return every entry, in Pomb's order, nil when nothing was read
---@return string? message why nothing was read
function Backend:permissions()
    local doc, message = self:__request("GET", PERMISSIONS_PATH)
    if not doc then
        return nil, message
    end
    if type(doc) ~= "table" or #doc == 0 then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local catalog = {}
    for _, entry in ipairs(doc) do
        local presets = {}
        for _, name in ipairs(type(entry.presets) == "table" and entry.presets or {}) do
            presets[#presets + 1] = tostring(name)
        end
        catalog[#catalog + 1] = {
            name = present(entry.name) or "?",
            group = present(entry.group) or "?",
            presets = presets,
        }
    end
    return catalog
end

function Backend:__stages()
    return self.stages or core.stages()
end

function Backend:__load()
    if self.__detail then
        return true
    end
    local boards, message = self:__request("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    if type(boards) ~= "table" then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    local id
    for _, entry in ipairs(boards) do
        if entry.name == self.__opts.name then
            id = entry.id
        end
    end
    if not id then
        return nil, self:__missing()
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    if type(detail) ~= "table" then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    local palette
    palette, message = self:__request("GET", "/api/boards/" .. id .. "/colors")
    if not palette then
        return nil, message
    end
    if type(palette) ~= "table" then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    self.__colors, self.__values, self.__ids = {}, {}, {}
    for _, color in ipairs(palette) do
        self.__colors[color.id] = color.label
        if type(color.value) == "string" then
            self.__values[color.id] = color.value
            self.__ids[color.value] = color.id
        end
    end
    detail.swimlanes = detail.swimlanes or {}
    self.__detail = detail
    return true
end

function Backend:__column_id(name)
    for _, column in ipairs(self.__detail.columns) do
        if column.name:lower() == name:lower() then
            return column.id
        end
    end
end

function Backend:__column_done(id)
    for _, column in ipairs(self.__detail.columns) do
        if column.id == id then
            return column.is_done == true
        end
    end
    return false
end

function Backend:done_columns()
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local names = {}
    for _, column in ipairs(self.__detail.columns) do
        if column.is_done == true then
            names[#names + 1] = column.name
        end
    end
    return names
end

function Backend:__column_name(id)
    for _, column in ipairs(self.__detail.columns) do
        if column.id == id then
            return column.name
        end
    end
    return "?"
end

---Name the lane a task sits in, for a board that holds more than one lane.
---@private
---@param id string? the task's swimlane id
---@return string? name the lane's name, nil on a one-lane board or an unknown lane
function Backend:__lane_name(id)
    local lanes = self.__detail.swimlanes
    if #lanes < 2 then
        return nil
    end
    for _, lane in ipairs(lanes) do
        if lane.id == id then
            return lane.name
        end
    end
end

---Find the id of a lane by name.
---@private
---@param name string the lane's name
---@return string? id the lane's id, nil when the board has no such lane
function Backend:__lane_id(name)
    for _, lane in ipairs(self.__detail.swimlanes) do
        if lane.name:lower() == name:lower() then
            return lane.id
        end
    end
end

---Report whether a lane is archived.
---@private
---@param id string? the lane's id
---@return boolean archived whether the board's lane list marks the lane archived
function Backend:__archived(id)
    for _, lane in ipairs(self.__detail.swimlanes) do
        if lane.id == id then
            return lane.archived == true
        end
    end
    return false
end

function Backend:lanes()
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local names = {}
    if #self.__detail.swimlanes > 1 then
        for _, lane in ipairs(self.__detail.swimlanes) do
            names[#names + 1] = lane.name
        end
    end
    return names
end

local function actor_name(who)
    if type(who) ~= "table" then
        return nil
    end
    local name = who.kind == core.ACTOR.AGENT and who.name
        or who.kind == core.ACTOR.HUMAN and "member " .. tostring(who.id)
    if type(name) ~= "string" then
        return nil
    end
    return name
end

local function holder(task)
    local owner = task.owner
    if type(owner) ~= "table" then
        return nil
    end
    local name = actor_name(owner.holder)
    if name == nil or owner.live == false then
        return nil
    end
    local expires = present(owner.lease_expires_at)
    if
        type(expires) == "string"
        and expires:sub(1, STAMP_CHARS) <= os.date(UTC_STAMP, store.now())
    then
        return nil
    end
    return name
end

local function runs_of(task, key)
    local rows = type(task.fields) == "table" and task.fields[key]
    local runs = {}
    if type(rows) == "table" then
        for _, row in ipairs(rows) do
            local run = type(row) == "table" and row[core.CHECKS_RUN]
            if type(run) == "string" then
                runs[#runs + 1] = run
            end
        end
    end
    return runs
end

local function field_names(task, key)
    return core.names(type(task.fields) == "table" and task.fields[key])
end

local function table_rows(runs)
    local rows = {}
    for index, run in ipairs(runs) do
        rows[index] = { [core.CHECKS_RUN] = run }
    end
    return rows
end

function Backend:__fields(id)
    local fields, message = self:__request("GET", "/api/boards/" .. id .. "/fields")
    if not fields then
        return nil, message
    end
    return fields
end

function Backend:has_field(key)
    if not self.__field_keys then
        local ok, message = self:__load()
        if not ok then
            return nil, message
        end
        local fields
        fields, message = self:__fields(self.__detail.id)
        if not fields then
            return nil, message
        end
        local keys = {}
        for _, field in ipairs(fields) do
            keys[field.key] = true
        end
        self.__field_keys = keys
    end
    return self.__field_keys[core.field_key(key)] == true
end

---Read the outcomes of a task row.
---
---A missing or null `subtasks` is a card with none.
---@param task table<string, any> the task row of the export
---@return core.Outcome[] outcomes the outcomes dev could read
---@return boolean readable false when `subtasks` is not a list or one of its entries is not an outcome
local function outcomes_of(task)
    local outcomes = {}
    local subtasks = present(task.subtasks)
    if subtasks == nil then
        return outcomes, true
    end
    if type(subtasks) ~= "table" or (subtasks[1] == nil and next(subtasks) ~= nil) then
        return outcomes, false
    end
    local readable = true
    for _, sub in ipairs(subtasks) do
        if type(sub) == "table" and type(sub.name) == "string" then
            outcomes[#outcomes + 1] = {
                id = tostring(sub.id),
                name = sub.name,
                done = sub.done == true,
            }
        else
            readable = false
        end
    end
    return outcomes, readable
end

local function epic_counts(task)
    local total = type(task.children_total) == "number" and task.children_total or 0
    if task.kind ~= core.Kind.EPIC and total == 0 then
        return nil
    end
    return { done = task.children_done or 0, total = total }
end

local function responsible_of(task)
    local who = task.responsible
    if type(who) ~= "table" then
        return nil
    end
    if who.kind == "session" and type(who.name) == "string" then
        return who.name
    end
    if who.kind == "member" and type(who.id) == "string" then
        return "member " .. who.id
    end
end

---Name the key the board gives a custom field, the same on every call of this backend.
---@private
---@param name string one of the card field names
---@return string key the key on the wire
function Backend:__field_key(name)
    self.__keys = self.__keys or {}
    local key = self.__keys[name]
    if not key then
        key = core.field_key(name)
        self.__keys[name] = key
    end
    return key
end

function Backend:__card(task)
    local outcomes, readable = outcomes_of(task)
    return {
        epic = epic_counts(task),
        responsible = responsible_of(task),
        due = type(task.due_at) == "string" and task.due_at:match("^%d%d%d%d%-%d%d%-%d%d") or nil,
        kind = task.kind == core.Kind.EPIC and core.Kind.EPIC or core.Kind.TASK,
        checks = runs_of(task, self:__field_key(core.CHECKS_FIELD)),
        allow = field_names(task, self:__field_key(core.ALLOW_FIELD)),
        tests = field_names(task, self:__field_key(core.TESTS_FIELD)),
        files = field_names(task, self:__field_key(core.FILES_FIELD)),
        outcomes = outcomes,
        outcomes_unreadable = not readable,
        claimant = holder(task),
        claim_fence = holder(task) and (present(task.owner.fence) or present(task.claim_fence))
            or nil,
        id = task.id,
        name = task.name,
        column = self:__column_name(task.column_id),
        lane = self:__lane_name(present(task.swimlane_id)),
        done = self:__column_done(task.column_id),
        size = core.size(self.__colors[present(task.color_id)]),
        color = present(task.color_id) and (self.__values[task.color_id] or "unknown") or nil,
        labels = task.labels or {},
        description = present(task.description),
    }
end

---Read a board's export, reusing it for 2 seconds unless a write or a wait drops it.
---@private
---@param id string the board's id
---@return table<string, any>? doc the decoded export, shared by every reader
---@return string? message why the call failed
function Backend:__export(id)
    self.__exports = self.__exports or {}
    local held = self.__exports[id]
    if held and os.time() - held.at < EXPORT_FRESH_SECONDS then
        return held.doc
    end
    local doc, message = self:__request("GET", "/api/boards/" .. id .. "/export-data")
    if not doc then
        return nil, message
    end
    self.__exports[id] = { at = os.time(), doc = doc }
    return doc
end

---Read every task of the board's paged list, which leaves out the description, the outcomes and
---the colour.
---@private
---@param id string the board's id
---@return table<string, any>[]? tasks the tasks of every page
---@return string? message why a page could not be read
function Backend:__summaries(id)
    local tasks = {}
    local cursor
    repeat
        local page, message = self:__request(
            "GET",
            "/api/boards/"
                .. id
                .. "/tasks?limit="
                .. SUMMARY_LIMIT
                .. (cursor and "&cursor=" .. cursor or "")
        )
        if not page then
            return nil, message
        end
        for _, task in ipairs(page.items) do
            tasks[#tasks + 1] = task
        end
        cursor = present(page.next_cursor)
    until cursor == nil
    return tasks
end

function Backend:cards(opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local source
    if opts and opts.summary then
        source, message = self:__summaries(self.__detail.id)
    else
        local doc
        doc, message = self:__export(self.__detail.id)
        source = doc and doc.tasks
    end
    if not source then
        return nil, message
    end
    local order = {}
    for index, column in ipairs(self.__detail.columns) do
        order[column.id] = index
    end
    local lanes = {}
    for index, lane in ipairs(self.__detail.swimlanes) do
        lanes[lane.id] = index
    end
    local tasks = {}
    for _, task in ipairs(source) do
        if not (opts and opts.skip_archived) or not self:__archived(present(task.swimlane_id)) then
            tasks[#tasks + 1] = task
        end
    end
    table.sort(tasks, function(a, b)
        local oa, ob = order[a.column_id] or math.huge, order[b.column_id] or math.huge
        if oa ~= ob then
            return oa < ob
        end
        local la = lanes[present(a.swimlane_id)] or math.huge
        local lb = lanes[present(b.swimlane_id)] or math.huge
        if la ~= lb then
            return la < lb
        end
        return (a.position or 0) < (b.position or 0)
    end)
    local cards = {}
    for _, task in ipairs(tasks) do
        cards[#cards + 1] = self:__card(task)
    end
    return cards
end

function Backend:card(id)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local task
    task, message = self:__request("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    return self:__card(task)
end

function Backend:entered()
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local times = {}
    local cursor
    repeat
        local page
        page, message = self:__request(
            "GET",
            "/api/boards/"
                .. self.__detail.id
                .. "/tasks?limit="
                .. PAGE_LIMIT
                .. (cursor and "&cursor=" .. cursor or "")
        )
        if not page then
            return nil, message
        end
        for _, task in ipairs(page.items) do
            times[task.id] = present(task.column_entered_at)
        end
        cursor = present(page.next_cursor)
    until cursor == nil
    return times
end

---@param column string the column's name
---@param opts core.NextOpts? the options `next` was given
function Backend:next(column, opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local id = self:__column_id(column)
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLUMN, { name = column })
    end
    local ready_filter = column == self:__stages().ready and "&ready=true" or ""
    local filters = { "" }
    if opts and opts.lane then
        local lane_id = self:__lane_id(opts.lane)
        if not lane_id then
            return nil, core.transport_refusal(core.TransportReason.NO_LANE, { name = opts.lane })
        end
        filters[1] = "&swimlane_id=" .. lane_id
    elseif #self.__detail.swimlanes > 1 then
        filters = {}
        for _, lane in ipairs(self.__detail.swimlanes) do
            if not lane.archived then
                filters[#filters + 1] = "&swimlane_id=" .. lane.id
            end
        end
        filters[#filters + 1] = ""
    end
    for _, lane_filter in ipairs(filters) do
        local card
        local scope = { filter = ready_filter .. lane_filter, ready = ready_filter ~= "" }
        card, message = self:__next_in(id, scope, opts)
        if card or message then
            return card, message
        end
    end
end

---Find the first card a runner may take in one column, within one lane filter.
---@private
---@param id string the column's id
---@param scope {filter: string, ready: boolean} the query filters to add, and whether the column is Ready, where an unanswered question skips a card
---@param opts core.NextOpts? the options `next` was given
---@return core.Card? card the first card that may be taken
---@return dev.cmd.board.Result|string? message why the board could not be read
function Backend:__next_in(id, scope, opts)
    local filter, ready = scope.filter, scope.ready
    local label = opts and opts.label
    local message
    local cursor
    repeat
        local query = "/api/boards/"
            .. self.__detail.id
            .. "/tasks?limit=50&claimed=false"
            .. filter
            .. "&column_id="
            .. id
        if cursor then
            query = query .. "&cursor=" .. cursor
        end
        local page
        page, message = self:__request("GET", query)
        if not page then
            return nil, message
        end
        for _, item in ipairs(page.items) do
            local task
            task, message = self:__request("GET", "/api/tasks/" .. item.id)
            if not task then
                return nil, message
            end
            local card = self:__card(task)
            local links
            links, message = self:links(item.id)
            if not links then
                return nil, message
            end
            local blocked
            blocked, message = self:__blocked(links)
            if blocked == nil then
                return nil, message
            end
            if
                not self:__archived(present(task.swimlane_id))
                and not card.claimant
                and not blocked
                and core.open_children(card.epic) == 0
                and not core.labelled(card, core.NEEDS_HUMAN)
                and not core.labelled(card, core.RUN)
                and not core.is_turn_card(card)
                and (not label or core.labelled(card, label))
                and core.fits(card, opts and opts.max_size)
            then
                local comments
                if not ready then
                    return card
                end
                comments, message = self:comments(item.id)
                if not comments then
                    return nil, message
                end
                if not core.open_question(comments) then
                    return card
                end
            end
        end
        cursor = present(page.next_cursor)
    until not cursor
end

---Report whether a card outside Done blocks a card.
---A blocker that cannot be read counts as blocking.
---@param id string the card id
---@param except string? nil when unset, the id of a blocker to leave out
---@return boolean? blocked, string? blocker the open blocker's id, or the message when nil
function Backend:blocked(id, except)
    local links, message = self:links(id)
    if not links then
        return nil, message
    end
    return self:__blocked(links, except)
end

---Report whether `blocked_by` links hold a card: a linked card holds it unless it is in Done or
---Release, where it is already on trunk, and a card that cannot be read holds it too.
---@param links core.Link[] the links the card holds
---@param except string? nil when unset, the id of a blocker to leave out
---@return boolean? blocked, string? blocker the open blocker's id, or with nil the message
function Backend:__blocked(links, except)
    for _, link in ipairs(links) do
        if link.kind == "blocked_by" and not (except and not link.board and link.id == except) then
            local target
            local stages = self:__stages()
            if link.board then
                local home = self:other_board(link.board)
                target = home:card(link.id)
                stages = core.stages(self.column_map, home:done_columns() or {})
            else
                local cards, message = self:cards()
                if not cards then
                    return nil, message
                end
                for _, card in ipairs(cards) do
                    if card.id == link.id then
                        target = card
                    end
                end
            end
            if not target or not (target.done or target.column == stages.release) then
                return true, link.board and (link.board .. ":" .. link.id) or link.id
            end
        end
    end
    return false
end

function Backend:__color_id(color)
    local id = self.__ids[color]
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLOUR, { name = color })
    end
    return id
end

---Find the open card named `name`.
---@param name string the name of the card
---@return core.Card? card the open card of that name, nil when there is none
---@return string? message why the cards could not be read
---@private
function Backend:__open_named(name)
    local cards, message = self:cards()
    if not cards then
        return nil, message
    end
    for _, open in ipairs(cards) do
        if open.name == name and not open.done then
            return open
        end
    end
end

function Backend:add(name, column, opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    if opts and opts.once then
        local open
        open, message = self:__open_named(name)
        if message then
            return nil, message
        end
        if open then
            return open, nil, true
        end
    end
    local id = self:__column_id(column)
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLUMN, { name = column })
    end
    local outcomes = opts and opts.outcomes or {}
    local final = id
    local stages = self:__stages()
    if #outcomes > 0 and column == stages.ready then
        id = self:__column_id(stages.backlog)
        if not id then
            return nil,
                core.transport_refusal(core.TransportReason.NO_COLUMN, { name = stages.backlog })
        end
    end
    local body = { name = name, column_id = id }
    if opts and opts.lane then
        body.swimlane_id = self:__lane_id(opts.lane)
        if not body.swimlane_id then
            return nil, core.transport_refusal(core.TransportReason.NO_LANE, { name = opts.lane })
        end
    end
    if opts and opts.epic then
        body.kind = core.Kind.EPIC
    end
    if opts and opts.color then
        body.color_id, message = self:__color_id(opts.color)
        if not body.color_id then
            return nil, message
        end
    end
    if opts and opts.description then
        body.description = opts.description
    end
    local locking = opts and opts.labels and listed(opts.labels, core.NEEDS_HUMAN)
    if opts and opts.labels and not locking then
        body.labels = opts.labels
    end
    if opts and opts.checks and #opts.checks > 0 then
        body.fields = { [core.field_key(core.CHECKS_FIELD)] = table_rows(opts.checks) }
    end
    local task
    task, message = self:__request("POST", "/api/tasks", body)
    if not task then
        return nil, message
    end
    task.subtasks = {}
    for index, text in ipairs(outcomes) do
        local made
        made, message =
            self:__request("POST", "/api/tasks/" .. task.id .. "/subtasks", { name = text })
        if not made then
            local unlabelled = "."
            if locking and not self:set_labels(task.id, opts.labels) then
                unlabelled = ". Its labels were not set either. Run `dev board label` on it."
            end
            return nil,
                task.id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. column
                    .. " but outcome "
                    .. index
                    .. " of "
                    .. #outcomes
                    .. " was not: "
                    .. message
                    .. unlabelled
        end
        task.subtasks[index] = { id = made.id, name = text, done = false }
    end
    if final ~= id then
        local moved
        moved, message = self:move(task.id, column)
        if not moved then
            return nil,
                task.id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. stages.backlog
                    .. " with its outcomes but the move to "
                    .. column
                    .. " failed. Pomb's error was "
                    .. message
                    .. "."
        end
        task.column_id = final
    end
    if locking then
        local labelled
        labelled, message = self:set_labels(task.id, opts.labels)
        if not labelled then
            return nil,
                task.id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. column
                    .. " but its labels were not set. Run `dev board label` on it. "
                    .. "Pomb's error was "
                    .. message
                    .. "."
        end
        task.labels = opts.labels
    end
    return self:__card(task)
end

function Backend:note(id, body, fence, opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/tasks/" .. id .. "/comments", {
        body = body,
        kind = opts and opts.kind or COMMENT_KIND,
        author = opts and opts.author,
    }, fence)
    if not made then
        return nil, message
    end
    return true
end

function Backend:log_time(id, minutes, role, note)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/tasks/" .. id .. "/time", {
        minutes = minutes,
        role = role,
        note = note,
    })
    if not made then
        return nil, message
    end
    return true
end

---Name the date `days` away from a calendar date, counted from noon to survive a change of clocks.
---@param year the year
---@param month the month
---@param date the day of the month
---@param days how many days to move, negative for earlier
local function shifted_date(year: number, month: number, date: number, days: number): string
    local noon = os.time({ year = year, month = month, day = date, hour = 12 })
    return os.date("%Y-%m-%d", noon + days * SECONDS_PER_DAY) :: string
end

---Name the UTC date of an RFC 3339 stamp, whatever offset it was written with.
---@param stamp the entry's start
---@return the date `YYYY-MM-DD`, or nil when the stamp is not RFC 3339
local function utc_date(stamp: string): string?
    local year, month, date, hour, minute, tail =
        stamp:match("^(%d%d%d%d)-(%d%d)-(%d%d)[Tt](%d%d):(%d%d)[%d:%.]*(.*)$")
    if not year then
        return nil
    end
    local shift = 0
    if tail ~= "" and tail ~= "Z" and tail ~= "z" then
        local sign, offset_hour, offset_minute = tail:match("^([+-])(%d%d):(%d%d)$")
        if not sign then
            return nil
        end
        local offset = tonumber(offset_hour) * 60 + tonumber(offset_minute)
        local utc = tonumber(hour) * 60 + tonumber(minute) - (sign == "+" and offset or -offset)
        shift = math.floor(utc / MINUTES_PER_DAY)
    end
    return shifted_date(tonumber(year), tonumber(month), tonumber(date), shift)
end

function Backend:time_entries(day)
    -- Resolve the board
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end

    -- Widen the window by a day each side so the server's local dates never cut the UTC day
    local year, month, date = day:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    local from = shifted_date(tonumber(year), tonumber(month), tonumber(date), -1)
    local to = shifted_date(tonumber(year), tonumber(month), tonumber(date), 1)

    -- Read the log page by page and keep the entries that started on the UTC day
    local found = {}
    local offset = 0
    repeat
        local page
        page, message = self:__request(
            "GET",
            `/api/timer/log?board_id={id}&from={from}&to={to}&limit={TIME_PAGE}&offset={offset}`
        )
        if not page then
            return nil, message
        end
        for _, entry in ipairs(page.entries or {}) do
            if type(entry.started_at) == "string" and utc_date(entry.started_at) == day then
                found[#found + 1] = {
                    minutes = entry.minutes,
                    role = type(entry.role) == "string" and entry.role or nil,
                }
            end
        end
        offset = offset + TIME_PAGE
    until not page.has_more
    return found
end

function Backend:seat_verdict(id, seat, name, verdict, revision)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local base = "/api/tasks/" .. id .. "/seats"
    local taken, status, doc, add_refused
    taken, message, status, doc = self:__request("POST", base .. "/take", {
        seat = seat,
        name = name,
    })
    if not taken and status == NOT_FOUND and type(doc) == "table" and doc.message == NO_SEAT then
        taken, message, status, doc =
            self:__request("POST", base, { name = seat, role = SEAT_ROLE })
        add_refused = not taken
        if taken then
            taken, message, status, doc =
                self:__request("POST", base .. "/take", { seat = seat, name = name })
        end
    end
    if add_refused then
        return nil, message, core.SeatReason.NO_SEAT
    end
    if not taken then
        if type(doc) == "table" and doc.code then
            message = message .. " (" .. doc.code .. ")"
        end
        return nil, message
    end
    local answered
    answered, message = self:__request("POST", base .. "/verdict", {
        seat = seat,
        name = name,
        verdict = verdict,
        revision = revision,
    })
    if not answered then
        return nil, message
    end
    return true
end

function Backend:seats(id)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local task
    task, message = self:__request("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    local seats = {}
    if type(task.seats) ~= "table" then
        return seats
    end
    for _, seat in ipairs(task.seats) do
        if type(seat) == "table" then
            seats[#seats + 1] = {
                name = json.present(seat.name),
                holder = actor_name(seat.holder),
                role = json.present(seat.role),
                verdict = type(seat.verdict) == "string" and seat.verdict or nil,
                revision = json.present(seat.revision),
            }
        end
    end
    return seats
end

function Backend:reset_seat(id, seat)
    local held, message = self:seats(id)
    if not held then
        return nil, message
    end
    local previous
    for _, found in ipairs(held) do
        if found.name == seat then
            previous = found
        end
    end
    local base = "/api/tasks/" .. id .. "/seats"
    local made, status
    if previous then
        made, message, status = self:__request("DELETE", base .. "?name=" .. seat)
        if not made then
            return nil, message, status == FORBIDDEN and SEATS_MANAGE or nil
        end
    end
    made, message, status = self:__request("POST", base, { name = seat, role = SEAT_ROLE })
    if not made then
        if previous then
            message = message .. " The seat was dropped, and the next review adds it back."
        end
        return nil, message, status == FORBIDDEN and SEATS_MANAGE or nil
    end
    return true, nil, nil, previous
end

function Backend:escalate(id, tier, reason, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local made
    made, message = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/escalate",
        { tier = tier, reason = reason },
        fence
    )
    if not made then
        return nil, message
    end
    return true
end

function Backend:ask(id, question, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local choices
    for index, choice in ipairs(question.choices) do
        local column = self:__column_id(choice.column)
        if not column then
            return nil, "Choice " .. index .. " names " .. choice.column .. ", which is no column."
        end
        choices = choices or {}
        choices[index] = { label = choice.label, column_id = column }
    end
    local made
    made, message = self:__request("POST", "/api/tasks/" .. id .. "/comments", {
        kind = core.NoteKind.QUESTION,
        question = {
            text = question.text,
            choices = choices,
            recommended = question.recommended,
            why = question.why,
            addressee = question.addressee,
        },
    }, fence)
    if not made then
        return nil, message
    end
    return true
end

local function same_menu(first, other)
    local mine, theirs = first.choices, other.choices
    if #mine ~= #theirs then
        return false
    end
    for index, choice in ipairs(mine) do
        if choice.label ~= theirs[index].label or choice.column_id ~= theirs[index].column_id then
            return false
        end
    end
    return true
end

---List each open question's id prefix and text.
---@param open core.Comment[] the open question comments
---@return string listed the entries, comma separated
local function listed_questions(open)
    local texts = {}
    for index, comment in ipairs(open) do
        texts[index] = comment.id:sub(1, core.MIN_PREFIX)
            .. ' "'
            .. tostring(comment.question.text)
            .. '"'
    end
    return table.concat(texts, ", ")
end

---Record an owner answer on a needs:human card that holds no question record.
---@param id the card id
---@param comments the card's comments
---@param answer the choice or other text
---@param quote the owner's words
---@param fence the claim's fence
---@return done true once the label is gone and the note posted
---@return message why it failed
function Backend:__answer_unasked(
    id: string,
    comments: { core.Comment },
    answer: { choice: number?, other: string? },
    quote: string?,
    fence: number?
): (boolean?, string?)
    -- Refuse a card that was ever asked a question or lacks needs:human
    local asked = false
    for _, comment in ipairs(comments) do
        asked = asked or comment.question ~= nil
    end
    local card, message = self:card(id)
    if not card then
        return nil, message
    end
    if asked or not core.labelled(card, core.NEEDS_HUMAN) then
        return nil, "The card holds no open question to answer."
    end

    -- Drop needs:human first, since Pomb refuses a comment on a labelled card
    local labels = {}
    for _, label in ipairs(card.labels) do
        if label ~= core.NEEDS_HUMAN then
            labels[#labels + 1] = label
        end
    end
    local done
    done, message = self:set_labels(id, labels, fence)
    if not done then
        return nil, message
    end

    -- Post the quote as the decision record
    local how = if answer.choice then `choice {answer.choice}` else `other: {answer.other}`
    local text = `Owner's answer, typed in this session: {how}, quote: {quote}`
    done, message = self:note(id, text, fence, { kind = core.NoteKind.DECISION })
    if not done then
        local prefix = id:sub(1, core.MIN_PREFIX)
        local post = `Post the answer with: dev board note {prefix} --kind decision TEXT`
        return nil, `{message} The label is gone. {post}`
    end
    return true
end

function Backend:answer(id, answer, quote, fence, question)
    local comments, message = self:comments(id)
    if not comments then
        return nil, message
    end
    local open = {}
    for _, comment in ipairs(comments) do
        if comment.question and not present(comment.question.answer) then
            open[#open + 1] = comment
        end
    end
    if #open == 0 then
        return self:__answer_unasked(id, comments, answer, quote, fence)
    end
    if question then
        local wanted = question:lower()
        local matched = {}
        for _, comment in ipairs(open) do
            if comment.id:lower():sub(1, #wanted) == wanted then
                matched[#matched + 1] = comment
            end
        end
        if #matched ~= 1 then
            local lead = if #matched == 0
                then "No open question matches "
                else "More than one open question matches "
            return nil, lead .. question .. ". Open questions: " .. listed_questions(open) .. "."
        end
        open = matched
    end
    for _, comment in ipairs(open) do
        if not same_menu(open[1].question, comment.question) then
            return nil,
                "The card holds open questions with different menus. Answer one with --question ID: "
                    .. listed_questions(open)
                    .. "."
        end
    end
    for _, comment in ipairs(open) do
        local done
        done, message = self:__request(
            "POST",
            "/api/tasks/" .. id .. "/comments/" .. comment.id .. "/answer",
            { choice = answer.choice, other = answer.other, quote = quote },
            fence
        )
        if not done then
            return nil, message
        end
    end
    return true
end

---Return a history row's old or new value, or nil when it is unset.
---@param value any a decoded old or new value of a history row
---@return string? value `value`, or nil when it is null or `(none)`
local function unset(value)
    value = present(value)
    return value ~= "(none)" and value or nil
end

function Backend:history(id)
    local rows = {}
    local cursor
    repeat
        local page, message = self:__request(
            "GET",
            "/api/tasks/" .. id .. "/history" .. (cursor and "?cursor=" .. cursor or "")
        )
        if not page then
            return nil, message
        end
        local items = page.items or {}
        for _, row in ipairs(items) do
            rows[#rows + 1] = row
        end
        cursor = #items > 0 and present(page.next_cursor) or nil
    until cursor == nil
    local found = {}
    for index = #rows, 1, -1 do
        local row = rows[index]
        local kind = present(row.kind) or ""
        if kind ~= "comment_added" then
            local user = present(row.user) or "unknown"
            local actor, token = user:match("^(.-) %((.*)%)$")
            found[#found + 1] = {
                at = present(row.time) or "",
                kind = kind,
                from = unset(row.old_value),
                to = unset(row.new_value),
                actor = actor or user,
                token = token,
            }
        end
    end
    return found
end

function Backend:dwell()
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local doc
    doc, message = self:__export(self.__detail.id)
    if not doc then
        return nil, message
    end
    local verify = self:__stages().verify
    local found = {}
    for _, task in ipairs(doc.tasks) do
        if self:__column_done(task.column_id) and not core.labelled(task, core.DISCARDED) then
            local landed = self:__column_name(task.column_id)
            local entered, finished
            for _, event in ipairs(task.history or {}) do
                local at = event.kind == "moved" and box.parse_time(present(event.created_at))
                if at and present(event.to) == verify and (not entered or at > entered) then
                    entered = at
                elseif at and present(event.to) == landed and (not finished or at > finished) then
                    finished = at
                end
            end
            if entered and finished and finished >= entered then
                found[#found + 1] = { id = task.id, verify = entered, done = finished }
            end
        end
    end
    return found
end

function Backend:comments(id)
    local list, message = self:__request("GET", "/api/tasks/" .. id .. "/comments")
    if not list then
        return nil, message
    end
    local found = {}
    for _, comment in ipairs(list) do
        local author = present(comment.author)
        local actor = ACTORS[comment.actor_kind] or present(comment.actor_kind)
        found[#found + 1] = {
            id = comment.id,
            who = present(comment.token_name) or actor or "unknown",
            actor = actor,
            at = present(comment.created_at) or "",
            body = present(comment.body) or "",
            kind = present(comment.kind),
            author = author ~= DEFAULT_AUTHOR and author or nil,
            question = self:__question(comment.question),
        }
    end
    return found
end

---Copy a comment's question with its answer, recommendation and choice columns resolved.
---@param question table<string, any>? raw question from the comment
---@return table<string, any>? question nil when the comment holds no question
---@private
function Backend:__question(question)
    if type(present(question)) ~= "table" then
        return nil
    end
    local named = {}
    for key, value in pairs(question) do
        named[key] = value
    end
    named.answer = present(question.answer)
    named.recommended = present(question.recommended)
    named.addressee = present(question.addressee)
    named.choices = {}
    if type(question.choices) == "table" then
        for index, choice in ipairs(question.choices) do
            named.choices[index] = {
                label = choice.label,
                column_id = present(choice.column_id),
                column = present(choice.column_id) and self:__column_name(choice.column_id) or nil,
            }
        end
    end
    return named
end

local function refused_comment(message, status, doc)
    if status == FORBIDDEN and not (type(doc) == "table" and doc.code == CARD_LOCKED) then
        return core.transport_refusal(core.TransportReason.NOT_YOURS)
    end
    return message
end

function Backend:edit_note(id, comment, body)
    local done, message, status, doc =
        self:__request("PATCH", "/api/tasks/" .. id .. "/comments/" .. comment, { body = body })
    if not done then
        return nil, refused_comment(message, status, doc)
    end
    return true
end

function Backend:delete_note(id, comment)
    local done, message, status, doc =
        self:__request("DELETE", "/api/tasks/" .. id .. "/comments/" .. comment)
    if not done then
        return nil, refused_comment(message, status, doc)
    end
    return true
end

---The palette of a loaded board as a set of `label (value)` entries.
---@param backend core.Backend a board whose detail and palette are loaded
---@return table<string, boolean> entries
local function palette_entries(backend)
    local entries = {}
    for id, label in pairs(backend.__colors) do
        entries[label .. " (" .. tostring(backend.__values[id]) .. ")"] = true
    end
    return entries
end

---List the keys of `have` that `want` lacks, sorted.
---@param have table<string, boolean> the keys to check
---@param want table<string, boolean> the keys that must hold them
---@return string[] missing
local function lacking(have, want)
    local missing = {}
    for key in pairs(have) do
        if not want[key] then
            missing[#missing + 1] = key
        end
    end
    table.sort(missing)
    return missing
end

---Read the keys of a loaded board's custom fields as a set.
---@param backend core.Backend a board whose detail is loaded
---@return table<string, boolean>? keys
---@return string? message
local function field_key_set(backend)
    local fields, message = backend:__fields(backend.__detail.id)
    if not fields then
        return nil, message
    end
    local keys = {}
    for _, field in ipairs(fields) do
        keys[field.key] = true
    end
    return keys
end

function Backend:move_to_board(id, name, column, opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local target = self:other_board(name)
    ok, message = target:__load()
    if not ok then
        return nil, message
    end
    local ours, theirs = palette_entries(self), palette_entries(target)
    local differs = lacking(ours, theirs)
    for _, entry in ipairs(lacking(theirs, ours)) do
        differs[#differs + 1] = entry
    end
    if #differs > 0 then
        return nil, nil, core.CrossMoveReason.PALETTE, table.concat(differs, ", ")
    end
    local have, want
    have, message = field_key_set(self)
    if not have then
        return nil, message
    end
    want, message = field_key_set(target)
    if not want then
        return nil, message
    end
    local absent = lacking(have, want)
    if #absent > 0 then
        return nil, nil, core.CrossMoveReason.FIELDS, table.concat(absent, ", ")
    end
    local column_id = target:__column_id(column)
    if not column_id then
        return nil, nil, core.CrossMoveReason.NO_COLUMN
    end
    if target:__column_done(column_id) and not (opts and opts.closed) then
        return nil, nil, core.CrossMoveReason.DONE
    end
    local moved
    moved, message = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/move",
        { column_id = column_id, position = TOP },
        opts and opts.fence
    )
    if not moved then
        return nil, message
    end
    return true
end

function Backend:move(id, column, opts)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local target = self:__column_id(column)
    if not target then
        return nil, nil, core.MoveReason.NO_COLUMN
    end
    opts = opts or {}
    local body = { column_id = target, position = opts.position or TOP }
    if opts.lane then
        body.swimlane_id = self:__lane_id(opts.lane)
        if not body.swimlane_id then
            return nil, nil, core.MoveReason.NO_LANE
        end
    end
    local moved, status, doc
    moved, message, status, doc = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/move" .. (opts.force and "?force=true" or ""),
        body,
        opts.fence
    )
    if not moved then
        if status == CONFLICT and type(doc) == "table" and doc.code == LIMIT_REACHED then
            return nil, present(doc.message) or message, core.MoveReason.FULL
        end
        return nil, message
    end
    return true
end

function Backend:set_size(id, color, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local color_id
    color_id, message = self:__color_id(color)
    if not color_id then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { color_id = color_id }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_due(id, date, fence)
    local value = date or json.null
    local done, message = self:__request("PATCH", "/api/tasks/" .. id, { due_at = value }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_description(id, text, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { description = text }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_name(id, name, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { name = name }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_checks(id, runs, fence)
    return self:set_field(id, core.CHECKS_FIELD, table_rows(runs), fence)
end

function Backend:set_field(id, key, value, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request(
        "PATCH",
        "/api/tasks/" .. id,
        { fields = { [core.field_key(key)] = value } },
        fence
    )
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_labels(id, labels, fence)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { labels = labels }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_responsible(id, name, fence)
    local value = name and { kind = "session", name = name } or json.null
    local done, message =
        self:__request("PATCH", "/api/tasks/" .. id, { responsible = value }, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:make_epic(id, fence)
    local made, message =
        self:__request("PATCH", "/api/tasks/" .. id, { kind = core.Kind.EPIC }, fence)
    if not made then
        return nil, message
    end
    return true
end

function Backend:add_outcome(id, text, fence)
    local made, message =
        self:__request("POST", "/api/tasks/" .. id .. "/subtasks", { name = text }, fence)
    if not made then
        return nil, message
    end
    return true
end

function Backend:set_outcome(id, outcome, fields, fence)
    local done, message =
        self:__request("PATCH", "/api/tasks/" .. id .. "/subtasks/" .. outcome, fields, fence)
    if not done then
        return nil, message
    end
    return true
end

function Backend:delete_outcome(id, outcome, fence)
    local done, message, status, doc =
        self:__request("DELETE", "/api/tasks/" .. id .. "/subtasks/" .. outcome, nil, fence)
    if not done then
        local needs_lead = status == FORBIDDEN
            and type(doc) == "table"
            and doc.code == PERMISSION_DENIED
            and doc.permission == SUBTASKS_DELETE
        if needs_lead then
            return nil, core.transport_refusal(core.TransportReason.NEEDS_LEAD)
        end
        return nil, message
    end
    return true
end

---@private
---Call `__request` again after a short nap while Pomb answers 503 `busy`.
---@param method string the HTTP method
---@param path string the path under the server's URL
---@param file string? a file to send as the multipart body
---@param save string? a file to write the answer body to
---@return any? doc the decoded answer
---@return string? message why the call failed
---@return integer? status the HTTP status when pomb refused the call
---@return any? answer the decoded body of a refused call
function Backend:__patient(method, path, file, save)
    local busy_code = "busy"
    local busy_status = 503
    local busy_tries = 3
    local busy_nap_seconds = 2
    local upload_seconds = 600
    local doc, message, status, answer
    for tries = 1, busy_tries do
        doc, message, status, answer =
            self:__request(method, path, nil, nil, upload_seconds, file, save)
        local busy = status == busy_status and type(answer) == "table" and answer.code == busy_code
        if doc or not busy or tries == busy_tries then
            break
        end
        dev_os.nap(busy_nap_seconds)
    end
    return doc, message, status, answer
end

function Backend:attachments(id)
    local list, message = self:__patient("GET", "/api/tasks/" .. id .. "/attachments")
    if not list then
        return nil, message
    end
    local found = {}
    for _, row in ipairs(list) do
        found[#found + 1] = { id = row.id, name = row.name, size = row.size }
    end
    return found
end

function Backend:download(id, attachment, path)
    local done, message = self:__patient(
        "GET",
        "/api/tasks/" .. id .. "/attachments/" .. attachment .. "/file",
        nil,
        path
    )
    if not done then
        return nil, message
    end
    return true
end

function Backend:attach(id, path)
    local doc, message = self:__patient("POST", "/api/tasks/" .. id .. "/attachments", path)
    if not doc then
        return nil, message
    end
    local result = type(doc) == "table" and type(doc.results) == "table" and doc.results[1]
    if type(result) ~= "table" then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    if type(result.error) == "table" then
        return nil,
            present(result.error.message) or present(result.error.code) or "Pomb refused it."
    end
    local made = result.attachment
    if type(made) ~= "table" then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    return { id = made.id, name = made.name, size = made.size }
end

function Backend:detach(id, attachment)
    local done, message =
        self:__patient("DELETE", "/api/tasks/" .. id .. "/attachments/" .. attachment)
    if not done then
        return nil, message
    end
    return true
end

function Backend:questions()
    local list, message = self:__patient("GET", "/api/questions/open")
    if not list then
        return nil, message
    end
    local found = {}
    for _, row in ipairs(list) do
        found[#found + 1] = {
            card = row.task_id,
            title = row.task_name,
            board = row.board_name,
            column = row.column_name,
            comment = row.comment_id,
            text = row.question,
            asker = row.asker,
            seconds = row.age_seconds,
        }
    end
    return found
end

function Backend:link(id, kind, other)
    local made, message =
        self:__request("POST", "/api/tasks/" .. id .. "/links", { kind = kind, target_id = other })
    if not made then
        return nil, message
    end
    return true
end

function Backend:links(id)
    local own, message = self:__board_id()
    if not own then
        return nil, message
    end
    local fetched
    fetched, message = self:__request("GET", "/api/tasks/" .. id .. "/links")
    if not fetched then
        return nil, message
    end
    local names
    local found = {}
    for _, link in ipairs(fetched) do
        local home = present(link.board_id)
        local name
        if home and home ~= own then
            if not names then
                local boards
                boards, message = self:__request("GET", "/api/boards")
                if not boards then
                    return nil, message
                end
                names = {}
                for _, entry in ipairs(boards) do
                    names[entry.id] = entry.name
                end
            end
            name = names[home] or home
        end
        found[#found + 1] = { kind = link.kind, id = link.target_id, board = name }
    end
    return found
end

---Remove the link of one kind from `source` to `target`, as the source's own tasks list it.
---@return boolean? removed true when a link was deleted, false when the source has none, nil and a message when Pomb refused
function Backend:__drop_link(source, kind, target)
    local fetched, message = self:__request("GET", "/api/tasks/" .. source .. "/links")
    if not fetched then
        return nil, message
    end
    for _, link in ipairs(fetched) do
        if link.kind == kind and link.target_id == target then
            local gone, status, doc
            gone, message, status, doc =
                self:__request("DELETE", "/api/tasks/" .. source .. "/links/" .. link.id)
            if gone then
                return true
            end
            if
                status == FORBIDDEN
                and type(doc) == "table"
                and doc.permission == LINKS_DELETE
                and present(doc.board_id) == nil
            then
                return nil,
                    "Pomb kept the link: this token can delete only the links it created, and this one"
                        .. " was made by another token or before Pomb 0.5.40."
            end
            return nil, message
        end
    end
    return false
end

function Backend:unlink(id, kind, other)
    local source, held, target = id, kind, other
    if kind == "blocks" then
        source, held, target = other, "blocked_by", id
    end
    local removed, message = self:__drop_link(source, held, target)
    if removed == nil then
        return nil, message
    end
    if not removed and kind == "related" then
        removed, message = self:__drop_link(other, kind, id)
        if removed == nil then
            return nil, message
        end
    end
    if not removed then
        return nil, "Pomb has no " .. kind .. " link from " .. id .. " to " .. other .. "."
    end
    return true
end

function Backend:family(id)
    local task, message = self:__request("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    local family = {}
    if type(task.parent) == "table" and type(task.parent.id) == "string" then
        family.parent = { id = task.parent.id, name = tostring(task.parent.name) }
    end
    family.epic = epic_counts(task) ~= nil
    if type(task.children_total) == "number" and task.children_total > 0 then
        family.children = { done = task.children_done or 0, total = task.children_total }
        if type(task.children) == "table" and #task.children > 0 then
            local items = {}
            local own = self:__board_id()
            local names
            for _, child in ipairs(task.children) do
                local home = present(child.board_id)
                local home_name
                if home and own and home ~= own then
                    if not names then
                        names = {}
                        for _, entry in ipairs(self:__request("GET", "/api/boards") or {}) do
                            names[entry.id] = entry.name
                        end
                    end
                    home_name = present(names[home])
                end
                items[#items + 1] = {
                    id = tostring(child.id),
                    name = tostring(child.name),
                    board = home_name,
                    column = present(child.column_name),
                    done = child.done == true,
                }
            end
            family.children.items = items
        end
    end
    return family
end

local HUMAN_QUERY = "/api/search?q=label:needs:human&limit=100"
local NO_EPIC = "-"

local function epic_name(task)
    for _, key in ipairs({ "parent", "umbrella" }) do
        local epic = task[key]
        if type(epic) == "table" and present(epic.name) then
            return tostring(epic.name)
        end
        if type(epic) == "string" and epic ~= "" then
            return epic
        end
    end
    return NO_EPIC
end

function Backend:needs_human()
    local hits = {}
    local cursor
    repeat
        local page, message =
            self:__request("GET", HUMAN_QUERY .. (cursor and "&cursor=" .. cursor or ""))
        if not page then
            return nil, message
        end
        for _, hit in ipairs(page.items or {}) do
            hits[#hits + 1] = hit
        end
        cursor = present(page.next_cursor)
    until cursor == nil
    local rows, unreadable, seen = {}, {}, {}
    for _, hit in ipairs(hits) do
        local board_name = present(hit.board_name) or "?"
        local task = self:__request("GET", "/api/tasks/" .. hit.task_id)
        local row =
            { board = board_name, id = hit.task_id, name = hit.name, epic = NO_EPIC, entered = "" }
        if task then
            row.epic = epic_name(task)
            row.entered = present(task.column_entered_at) or present(task.created_at) or ""
        elseif not seen[board_name] then
            seen[board_name] = true
            unreadable[#unreadable + 1] = board_name
        end
        rows[#rows + 1] = row
    end
    table.sort(rows, function(a, b)
        if a.entered ~= b.entered then
            return a.entered > b.entered
        end
        return a.id < b.id
    end)
    table.sort(unreadable)
    return rows, unreadable
end

function Backend:boards()
    local found, message = self:__request("GET", "/api/boards")
    if not found then
        return nil, message
    end
    local names = {}
    for _, entry in ipairs(found) do
        names[#names + 1] = entry.name
    end
    return names
end

function Backend:columns(name)
    local home = self
    if name and name ~= self.__opts.name then
        home = self:other_board(name)
    end
    local id, message = home:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = home:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local rows = {}
    for _, column in ipairs(detail.columns) do
        local locked = column.outcomes_locked
        if type(locked) ~= "boolean" then
            locked = nil
        end
        rows[#rows + 1] = {
            name = column.name,
            is_done = column.is_done == true,
            clears_blockers = column.clears_blockers == true,
            is_blocked = column.is_blocked == true,
            wip_limit = type(column.wip_limit) == "number" and column.wip_limit or nil,
            outcomes_locked = locked,
        }
    end
    return rows
end

local function limit_mode_of(detail)
    if detail.limit_mode == core.LimitMode.REFUSE then
        return core.LimitMode.REFUSE
    end
    return core.LimitMode.WARN
end

function Backend:limits(name)
    -- Limits change on Pomb at any time, so each call reads the board fresh
    local home = self
    if name and name ~= self.__opts.name then
        home = self:other_board(name)
    end
    local id, message = home:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = home:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end

    -- Pomb names columns by id, so keep each column's name and board position to read the groups
    local found_limits, names, order = { columns = {}, units = {}, groups = {} }, {}, {}
    for index, column in ipairs(detail.columns) do
        names[column.id] = column.name
        order[column.id] = index
        if type(column.wip_limit) == "number" then
            found_limits.columns[column.name] = column.wip_limit
            found_limits.units[column.name] = type(column.limit_unit) == "string"
                    and column.limit_unit
                or limits.COUNT
        end
    end

    -- A group lists column ids in any order, and dev reports them by name in board order
    local groups = detail.limit_groups
    for _, group in ipairs(groups == nil and {} or groups) do
        local ids = {}
        for _, column_id in ipairs(group.column_ids) do
            if names[column_id] then
                ids[#ids + 1] = column_id
            end
        end
        table.sort(ids, function(a, b)
            return order[a] < order[b]
        end)
        local columns = {}
        for _, column_id in ipairs(ids) do
            columns[#columns + 1] = names[column_id]
        end
        if #columns > 0 and type(group.limit) == "number" then
            found_limits.groups[#found_limits.groups + 1] = {
                columns = columns,
                limit = group.limit,
                count = type(group.count) == "number" and group.count or nil,
            }
        end
    end
    found_limits.mode = limit_mode_of(detail)
    return found_limits
end

function Backend:limit_groups()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local groups = detail.limit_groups
    return type(groups) == "table" and groups or {}
end

function Backend:limit_mode()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    return limit_mode_of(detail)
end

function Backend:set_limit_mode(mode)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local done
    done, message =
        self:__request("PUT", "/api/boards/" .. id .. "/limit-mode", { limit_mode = mode })
    if not done then
        return nil, message
    end
    return true
end

function Backend:add_limit_group(names, limit)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = {}
    for _, wanted in ipairs(names) do
        for _, column in ipairs(detail.columns) do
            if column.name:lower() == wanted:lower() then
                ids[#ids + 1] = column.id
                break
            end
        end
    end
    if #ids ~= #names then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end
    local made
    made, message = self:__request(
        "POST",
        "/api/boards/" .. id .. "/limit-groups",
        { column_ids = ids, limit = limit }
    )
    if not made then
        return nil, message
    end
    return true
end

function Backend:set_limit_group(names, limit)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local wanted = {}
    for _, name in ipairs(names) do
        for _, column in ipairs(detail.columns) do
            if column.name:lower() == name:lower() then
                wanted[#wanted + 1] = column.id
                break
            end
        end
    end
    if #wanted ~= #names then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end
    local groups = type(detail.limit_groups) == "table" and detail.limit_groups or {}
    for _, group in ipairs(groups) do
        local held = {}
        for _, column_id in ipairs(group.column_ids) do
            held[column_id] = true
        end
        local covers = true
        for _, column_id in ipairs(wanted) do
            covers = covers and held[column_id] == true
        end
        if covers and type(group.id) == "string" then
            local done
            done, message = self:__request(
                "PATCH",
                "/api/boards/" .. id .. "/limit-groups/" .. group.id,
                { column_ids = group.column_ids, limit = limit }
            )
            if not done then
                return nil, message
            end
            return true
        end
    end
    return nil, "The board has no limit group that holds " .. table.concat(names, ", ") .. "."
end

function Backend:narrow_limit_group(group_id, names, limit)
    -- Read the board to find the ids of the columns named
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = {}
    for _, wanted in ipairs(names) do
        for _, column in ipairs(detail.columns) do
            if column.name:lower() == wanted:lower() then
                ids[#ids + 1] = column.id
                break
            end
        end
    end
    if #ids ~= #names then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end

    -- Set the group to those columns at its own limit
    local done
    done, message = self:__request(
        "PATCH",
        "/api/boards/" .. id .. "/limit-groups/" .. group_id,
        { column_ids = ids, limit = limit }
    )
    if not done then
        return nil, message
    end
    return true
end

function Backend:other_board(name)
    local opts = {}
    for key, value in pairs(self.__opts) do
        opts[key] = value
    end
    opts.name = name
    return setmetatable({
        __opts = opts,
        __secret = self.__secret,
        __issued = self.__issued,
        __filed = self.__filed,
        __reread = self.__reread,
        __healed = self.__healed,
        __held = self:__hold(),
    }, Backend)
end

local function escaped(word)
    return (
        word:gsub("[^%w%-%._~,]", function(char)
            return string.format("%%%02X", char:byte())
        end)
    )
end

function Backend:wait(after, kinds, timeout)
    self.__exports = nil
    local loaded, message = self:__load()
    if not loaded then
        return nil, message
    end
    timeout = timeout or WAIT_SECONDS
    local query = { "timeout=" .. string.format("%d", timeout) }
    if after then
        query[#query + 1] = "after=" .. escaped(after)
    end
    if kinds and #kinds > 0 then
        query[#query + 1] = "kinds=" .. escaped(table.concat(kinds, ","))
    end
    local doc, status, answer
    doc, message, status, answer = self:__request(
        "GET",
        "/api/boards/" .. self.__detail.id .. "/events/wait?" .. table.concat(query, "&"),
        nil,
        nil,
        timeout + WAIT_MARGIN_SECONDS
    )
    if not doc then
        if status == GONE and type(answer) == "table" and answer.code == CURSOR_EXPIRED then
            return nil, message, present(answer.oldest_cursor)
        end
        if
            status == TOO_MANY_REQUESTS
            and type(answer) == "table"
            and answer.code == TOO_MANY_WAITS
        then
            return nil, message, nil, true
        end
        return nil, message
    end
    local events = {}
    for _, event in ipairs(doc.events or {}) do
        local column, from = present(event.column_id), present(event.from_column_id)
        local function known(id)
            local name = id and self:__column_name(id)
            return name ~= "?" and name or nil
        end
        events[#events + 1] = {
            kind = event.kind,
            task_id = event.task_id,
            column = known(column),
            from_column = known(from),
            actor = ACTORS[event.actor_kind],
            at = type(event.at) == "string" and box.parse_time(event.at) or nil,
        }
    end
    return { cursor = doc.cursor, events = events }
end

function Backend:claim(id, claimant, opts)
    local path = "/api/tasks/" .. id .. "/owner"
    local owner, message, status
    local unfinished = core.open_children(opts.epic)
    if unfinished > 0 then
        return nil,
            string.format(
                "The card is an epic and cannot be taken. %d of %d children are open.",
                unfinished,
                opts.epic.total
            )
    end
    local grab = { name = claimant, ttl_seconds = opts.ttl, role = core.agent_role(claimant) }
    if opts.fence then
        owner, message, status = self:__request("POST", path .. "/renew", grab, opts.fence)
        if not owner and status ~= CONFLICT then
            return nil, message
        end
    end
    local fresh = not owner
    if fresh then
        owner, message = self:__request("POST", path, grab)
    end
    if not owner then
        return nil, message
    end
    local taken = present(owner.fence)
    if type(taken) ~= "number" then
        return nil, core.transport_refusal(core.TransportReason.NO_FENCE)
    end
    if fresh and not opts.lease then
        for _, seat in ipairs(review.SEATS) do
            self:__request(
                "POST",
                "/api/tasks/" .. id .. "/seats",
                { name = seat, role = SEAT_ROLE }
            )
        end
    end
    return taken
end

function Backend:release(id, fence, expected)
    local task, message = self:__request("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    local name = holder(task)
    if not name then
        return true
    end
    if expected and name ~= expected then
        return nil,
            "Card "
                .. id
                .. " is held by "
                .. name
                .. " now, not by "
                .. expected
                .. ". Nothing was released."
    end
    if task.owner.holder.kind == core.ACTOR.HUMAN then
        return nil, nil, core.ReleaseReason.HELD_BY_MEMBER, name
    end
    local done
    done, message = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/owner/release",
        { name = name },
        fence or present(task.owner.fence) or present(task.claim and task.claim.fence)
    )
    if not done then
        return nil, message
    end
    return true
end

function Backend:keepalive(id, fence, ticks, state, name)
    local entry = entry_of(self.__opts.token)
    if not entry then
        return nil, BAD_REF
    end
    local proc = dev_os.spawn({
        runtime.exe,
        "__board",
        "keepalive",
        state,
        id,
        string.format("%d", fence),
        string.format("%d", ticks),
        self.__opts.url,
        entry,
        string.format("%d", claims.TICK_SECONDS),
        name,
        string.format("%d", claims.TTL_SECONDS),
        tokenfile.path(name),
    }, {
        detach = true,
        unset = CHILD_UNSET,
        stdin = "null",
        stdout = "null",
        stderr = "null",
    })
    if not proc then
        return nil, "Cannot start the keep-alive loop."
    end
    return proc.pid
end

---Join names with commas for a message.
---@param list string[] the names
---@return string joined the names, or `none` for an empty list
local function join_names(list)
    return #list > 0 and table.concat(list, ", ") or "none"
end

type MintOpts = {
    ---the token's lifetime in hours, `M.MAX_TOKEN_HOURS` when nil
    hours: number?,
    ---whether to delete the live token of the name on Pomb first, keeping its file until the new
    ---token replaces it
    renew: boolean?,
}

---Issue a role token as a child of the token in use and keep it in the file of
---`name`, deleting the expired token files on the way.
---
---The token goes to the file and nowhere else.
---@param role string the agent role's name
---@param name string the agent name to issue as, the `DEV_AGENT` of the runner
---@param opts the lifetime and whether to renew a live token
---@return {role: string, label: string, expires: integer}? issued what was issued, without the token
---@return string? message why nothing was issued
function Backend:mint(role, name, opts)
    opts = opts or {}
    local hours = opts.hours
    local roles, message = self:__request("GET", ROLES_LIST_PATH)
    if not roles then
        return nil, message
    end
    local id
    local names = {}
    for _, row in ipairs(type(roles) == "table" and roles or {}) do
        names[#names + 1] = present(row.name) or "?"
        if row.name == role then
            id = present(row.id)
        end
    end
    if not id then
        table.sort(names)
        return nil,
            "Pomb has no agent role named "
                .. role
                .. ". The roles are "
                .. join_names(names)
                .. "."
    end
    local deleted = false
    if opts.renew then
        local dropped, why = self:__drop_child(name)
        if dropped == nil then
            return nil, why
        end
        deleted = dropped
    end
    local reply, status, doc
    reply, message, status, doc = self:__request(
        "POST",
        CHILDREN_PATH,
        { name = name, role_id = id, expires_in_hours = hours or M.MAX_TOKEN_HOURS }
    )
    local code = type(doc) == "table" and doc.code or nil
    local refusal = type(doc) == "table" and present(doc.message) or ""
    local limit = refusal:match("(%d+) hours at most")
    local failed
    if status == HTTP_ERROR and limit then
        failed = "Pomb refused the lifetime. The owner allows "
            .. limit
            .. " hours at most. Pass a lower --hours."
    elseif status == CONFLICT then
        failed = "Another token already has the name "
            .. name
            .. ". Pick another --as or wait for that token to expire."
    elseif status == HTTP_ERROR and code == UNKNOWN_ROLE then
        failed = "Pomb has no agent role named " .. role .. "."
    elseif status == FORBIDDEN and code == EXCEEDS_GRANT then
        failed = "The token in use cannot issue the "
            .. role
            .. " role: it asks for more than this token holds or the role is granted on a board this token lacks ("
            .. (present(doc.message) or "no message")
            .. ")."
    elseif not reply then
        failed = message
    end
    if failed then
        if deleted then
            failed = failed .. " The old token was already deleted, so mint again without --renew."
        end
        return nil, failed
    end
    local raw = type(reply) == "table" and present(reply.raw_token)
    if not raw or not raw:find(TOKEN_PATTERN) then
        return nil, core.transport_refusal(core.TransportReason.NO_TOKEN)
    end
    local expires = tonumber(reply.expires_at) or 0
    tokenfile.sweep(os.time())
    local ok
    local reason, detail
    ok, message, reason, detail = tokenfile.write(name, raw, expires)
    if not ok then
        return self:__undo_mint(name, core.file_refusal(reason, message, detail))
    end
    return {
        role = present(reply.role_name) or role,
        label = present(reply.label) or "none",
        expires = expires,
    }
end

---Revoke the token that `mint` issued as `name` after its file could not be written.
---@param name string the agent name the token was issued as
---@param kept string the refusal that says why the file was not written
---@return nil
---@return string message the refusal and what became of the issued token
---@private
function Backend:__undo_mint(name, kept)
    local undone, why, gone = self:revoke(name)
    if gone then
        return nil, kept .. " " .. why
    end
    if not undone then
        return nil, kept .. " The token stays issued. " .. why
    end
    if not undone.revoked then
        return nil, kept .. " Pomb listed no token to revoke."
    end
    return nil, kept .. " The token was revoked."
end

---Delete the child token of the token in use that was issued as `name` on
---Pomb, and leave its file alone.
---@param name string the agent name the token was issued as
---@return boolean? revoked whether a token was deleted, false when none was left
---@return string? message why it failed
---@private
function Backend:__drop_child(name)
    local children, message = self:__request("GET", CHILDREN_PATH)
    if not children then
        return nil, message
    end
    local id
    for _, row in ipairs(type(children) == "table" and children or {}) do
        if row.name == name then
            id = present(row.id)
            break
        end
    end
    local revoked = false
    if id then
        local reply, status
        reply, message, status = self:__request("DELETE", CHILDREN_PATH .. "/" .. id)
        if reply then
            revoked = true
        elseif status ~= NOT_FOUND then
            return nil, message
        end
    end
    return revoked
end

---Revoke the child token of the token in use that was issued as `name`, and
---delete the file of `name`.
---
---A name that no live child holds, or a token Pomb no longer knows, leaves
---nothing to revoke, and the file goes all the same. Pomb refusing the revoke
---keeps the file.
---@param name string the agent name the token was issued as
---@return {revoked: boolean}? done whether a token was revoked, false when none was left
---@return string? message why it failed
---@return boolean? gone true when Pomb holds no token of `name` any more and only the file delete failed
function Backend:revoke(name)
    local revoked, message = self:__drop_child(name)
    if revoked == nil then
        return nil, message
    end
    local ok
    local reason, detail
    ok, message, reason, detail = tokenfile.remove(name)
    if not ok then
        local lead = revoked and "Revoked the token. " or "Pomb listed no token to revoke. "
        return nil, lead .. core.file_refusal(reason, message, detail), true
    end
    return { revoked = revoked }
end

---Use a token already in hand instead of reading one with `pass`.
---@param secret string the token, held in memory only
function Backend:authorize(secret)
    self.__secret = secret
end

---Check that the token in use is an admin token, on either server shape.
---
---A server that reports a `scope` is admin when it says so. A server that
---reports `permissions` and `boards` is admin when the token holds every
---permission the catalog lists for the admin preset and is assigned all boards.
---@return boolean? ok true when the token is admin
---@return string? message why not, or why it could not be read
function Backend:admin()
    local who, message = self:__request("GET", WHOAMI_PATH)
    if not who then
        return nil, message
    end
    if type(who.permissions) ~= "table" then
        local scope = present(who.scope) or "none"
        if scope ~= ADMIN then
            return nil, "The approved token has the " .. scope .. " scope, init needs admin."
        end
        return true
    end
    local catalog
    catalog, message = self:__request("GET", PERMISSIONS_PATH)
    if not catalog then
        return nil, message
    end
    local held = {}
    for _, name in ipairs(who.permissions) do
        held[name] = true
    end
    local missing, wanted = {}, 0
    for _, entry in ipairs(catalog) do
        local presets = type(entry.presets) == "table" and entry.presets or {}
        if present(entry.name) and listed(presets, ADMIN) then
            wanted = wanted + 1
            if not held[entry.name] then
                missing[#missing + 1] = entry.name
            end
        end
    end
    if wanted == 0 then
        return nil, "The permission catalog lists no admin preset, so the token cannot be checked."
    end
    if #missing > 0 then
        return nil,
            "The approved token lacks the "
                .. table.concat(missing, ", ")
                .. " permission, init needs the admin preset."
    end
    if who.boards ~= ALL_BOARDS then
        return nil, "The approved token is assigned only some boards, init needs all of them."
    end
    return true
end

---Say why the board is not in the list the token sees.
---
---A server that reports the token's boards may be hiding the board by
---assignment, which looks the same as a board that does not exist.
---@private
---@return string message the reason
function Backend:__missing()
    local name = self.__opts.name
    local who = self:__request("GET", WHOAMI_PATH)
    if type(who) == "table" and type(who.boards) == "table" then
        local names = {}
        for _, entry in ipairs(who.boards) do
            names[#names + 1] = tostring(present(entry.name) or present(entry.id))
        end
        return core.transport_refusal(
            core.TransportReason.UNLISTED_BOARD,
            { name = name, names = names }
        )
    end
    return core.transport_refusal(core.TransportReason.NO_BOARD, { name = name })
end
---Find the board's id by name, asking once.
---@private
---@return string? id the board's id
---@return string? message why it cannot be found
function Backend:__board_id()
    if self.__id then
        return self.__id
    end
    local boards, message = self:__request("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        if entry.name == self.__opts.name then
            self.__id = entry.id
            return entry.id
        end
    end
    return nil, self:__missing()
end

function Backend:find()
    local boards, message = self:__request("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        if entry.name == self.__opts.name then
            self.__id = entry.id
            return true
        end
    end
    return false
end

function Backend:create()
    local templates, message = self:__request("GET", "/api/templates")
    if not templates then
        return nil, message
    end
    local body = { name = self.__opts.name }
    local used
    for _, template in ipairs(templates) do
        if template.name == TEMPLATE then
            body.template_id = template.id
            used = template.name
        end
    end
    local made
    made, message = self:__request("POST", "/api/boards", body)
    if not made then
        return nil, message
    end
    self.__id = made.id
    self.__detail = nil
    self.__field_keys = nil
    return true, used
end

function Backend:read()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__request("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local palette
    palette, message = self:__request("GET", "/api/boards/" .. id .. "/colors")
    if not palette then
        return nil, message
    end
    local export
    export, message = self:__export(id)
    if not export then
        return nil, message
    end
    local fields
    fields, message = self:__fields(id)
    if not fields then
        return nil, message
    end
    local has_checks = false
    local card_fields = {}
    for _, field in ipairs(fields) do
        has_checks = has_checks or field.key == core.field_key(core.CHECKS_FIELD)
        for name in pairs(CARD_FIELDS) do
            if field.key == core.field_key(name) then
                card_fields[name] = true
            end
        end
    end
    local columns, colors, cards = {}, {}, {}
    for _, column in ipairs(detail.columns) do
        local blocked = column.is_blocked
        if type(blocked) ~= "boolean" then
            blocked = nil
        end
        local stage = column.stage
        if type(stage) ~= "string" or stage == "" then
            stage = nil
        end
        local locked = column.outcomes_locked
        if type(locked) ~= "boolean" then
            locked = nil
        end
        columns[#columns + 1] = {
            id = column.id,
            name = column.name,
            is_done = column.is_done == true,
            is_blocked = blocked,
            stage = stage,
            outcomes_locked = locked,
        }
    end
    for _, color in ipairs(palette) do
        colors[#colors + 1] = {
            id = color.id,
            value = color.value,
            label = color.label,
            description = color.description or "",
            is_default = color.is_default == true,
            enabled = color.enabled ~= false,
        }
    end
    for _, task in ipairs(export.tasks) do
        cards[#cards + 1] = {
            id = task.id,
            name = task.name,
            color_id = present(task.color_id),
        }
    end
    local lanes = {}
    for _, lane in ipairs(type(detail.swimlanes) == "table" and detail.swimlanes or {}) do
        lanes[#lanes + 1] = lane.name
    end
    return {
        columns = columns,
        colors = colors,
        cards = cards,
        has_checks = has_checks,
        card_fields = card_fields,
        lanes = lanes,
    }
end

function Backend:add_lane(name)
    if not self.__opts.lead then
        return nil, NEEDS_LEAD_LANE
    end
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/swimlanes", { board_id = id, name = name })
    if not made then
        return nil, message
    end
    self.__detail = nil
    return true
end

function Backend:add_checks_field()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/boards/" .. id .. "/fields", checks_definition())
    if not made then
        return nil, message
    end
    self.__field_keys = nil
    return true
end

function Backend:add_card_field(name)
    local definition = CARD_FIELDS[name]
    if not definition then
        return nil, "No card field is named " .. tostring(name) .. "."
    end
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/boards/" .. id .. "/fields", {
        key = core.field_key(name),
        label = definition.label,
        kind = definition.kind,
        options = definition.options,
        required = false,
    })
    if not made then
        return nil, message
    end
    self.__field_keys = nil
    return true
end

function Backend:add_highlights(wanted)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local path = "/api/boards/" .. id .. "/label-settings"
    local current
    current, message = self:__request("GET", path)
    if type(current) ~= "table" then
        return nil, message or "Pomb sent label settings that dev cannot read."
    end
    local highlights = type(current.highlights) == "table" and current.highlights or {}
    local held = {}
    for _, highlight in ipairs(highlights) do
        held[highlight.label] = true
    end
    local added = {}
    for _, highlight in ipairs(wanted) do
        if not held[highlight.label] then
            highlights[#highlights + 1] = { label = highlight.label, color = highlight.color }
            added[#added + 1] = highlight.label
        end
    end
    if #added == 0 then
        return added
    end
    local put
    put, message = self:__request("PUT", path, {
        highlights = highlights,
        show_all = current.show_all == true,
        added = type(current.added) == "table" and current.added or {},
    })
    if not put then
        return nil, message
    end
    return added
end

function Backend:__roles_granted(board_id)
    local rows, message = self:__request("GET", ROLES_LIST_PATH)
    if type(rows) ~= "table" then
        return false, message or "Pomb sent a roles list dev cannot read."
    end
    local held = {}
    for _, row in ipairs(rows) do
        for _, id in ipairs(type(row.boards) == "table" and row.boards or {}) do
            if id == board_id and type(row.standard) == "string" then
                held[row.standard] = true
            end
        end
    end
    for _, key in ipairs(M.STANDARD_ROLE_KEYS) do
        if not held[key] then
            return false
        end
    end
    return true
end

function Backend:add_roles()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local granted, unread = self:__roles_granted(id)
    if granted then
        return {}
    end
    local reply, status, doc
    reply, message, status, doc = self:__request("POST", ROLES_PATH, { boards = { id } })
    if not reply then
        if status == FORBIDDEN and type(doc) == "table" and doc.code == EXCEEDS_GRANT then
            local role = self:__role()
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NOT_HELD,
                    { role = role, name = self.__opts.name, id = id }
                )
        end
        local detail = type(doc) == "table" and present(doc.message) or "no message"
        if status == NOT_FOUND then
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NO_BOARD,
                    { name = self.__opts.name, message = tostring(detail) }
                )
        end
        if status == CONFLICT and type(doc) == "table" and doc.code == QUOTA_EXCEEDED then
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_QUOTA,
                    { message = tostring(detail) }
                )
        end
        local no_grant = status == FORBIDDEN
            and type(doc) == "table"
            and doc.code == PERMISSION_DENIED
            and doc.permission == ROLES_GRANT
            and present(doc.board_id) == nil
        if no_grant and unread then
            return nil, unread, ROLES_UNREADABLE
        end
        if no_grant then
            return nil, message, ROLES_GRANT
        end
        return nil, message
    end
    local created = {}
    if type(reply) == "table" and type(reply.created) == "table" then
        for _, entry in ipairs(reply.created) do
            created[#created + 1] = type(entry) == "table" and entry.name or entry
        end
    end
    return created
end

function Backend:board_seats()
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local reply, status
    reply, message, status = self:__request("GET", "/api/boards/" .. id .. "/seats")
    if not reply then
        return nil, message, status
    end
    local seats = {}
    if type(reply.seats) == "table" then
        for _, seat in ipairs(reply.seats) do
            seats[#seats + 1] = seat
        end
    end
    return seats
end

function Backend:add_seats(names)
    local seats, message, status = self:board_seats()
    if not seats then
        return nil, message, status == FORBIDDEN and SEATS_MANAGE or nil
    end
    local path = "/api/boards/" .. self.__id .. "/seats"
    local held = {}
    for _, seat in ipairs(seats) do
        if type(seat) == "table" and type(seat.name) == "string" then
            held[seat.name:lower()] = true
        end
    end
    local reply
    local added = {}
    for _, name in ipairs(names) do
        if not held[name:lower()] then
            held[name:lower()] = true
            seats[#seats + 1] = { name = name, role = SEAT_ROLE }
            added[#added + 1] = name
        end
    end
    if #added == 0 then
        return added
    end
    reply, message, status = self:__request("PUT", path, { seats = seats })
    if not reply then
        return nil, message, status == FORBIDDEN and SEATS_MANAGE or nil
    end
    return added
end

function Backend:add_column(name, is_done)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local made
    made, message =
        self:__request("POST", "/api/columns", { board_id = id, name = name, is_done = is_done })
    if not made then
        return nil, message
    end
    return true
end

function Backend:rename_column(id, name)
    local renamed, message = self:__request("PATCH", "/api/columns/" .. id, { name = name })
    if not renamed then
        return nil, message
    end
    return true
end

function Backend:move_column(id, position)
    local moved, message = self:__request("POST", "/api/columns/" .. id .. "/move", {
        position = position,
    })
    if not moved then
        return nil, message
    end
    return true
end

function Backend:mark_done(id)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { is_done = true })
    if not done then
        return nil, message
    end
    return true
end

function Backend:mark_blocked(id)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { is_blocked = true })
    if not done then
        return nil, message
    end
    return true, nil, true
end

---Set flags on the column named `name`.
---@param name string the column to change
---@param fields table<string, boolean> the flags to send, by Pomb's column key
---@return boolean? ok
---@return string? message why the change failed
function Backend:set_column(name, fields)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local id = self:__column_id(name)
    if not id then
        return nil, "The board has no column " .. name .. "."
    end
    local done
    done, message = self:__request("PATCH", "/api/columns/" .. id, fields)
    if not done then
        return nil, message
    end
    return true
end

function Backend:set_stage(id, stage)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { stage = stage })
    if not done then
        return nil, message
    end
    return true, nil, true
end

function Backend:lock_outcomes(id)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { outcomes_locked = true })
    if not done then
        return nil, message
    end
    return true, nil, true
end

function Backend:set_color(id, fields)
    local board_id, message = self:__board_id()
    if not board_id then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/boards/" .. board_id .. "/colors/" .. id, fields)
    if not done then
        return nil, message
    end
    return true
end

function Backend:bin(id)
    local done, message = self:__request("DELETE", "/api/tasks/" .. id)
    if not done then
        return nil, message
    end
    return true
end

function Backend:binned()
    local board_id, message = self:__board_id()
    if not board_id then
        return nil, message
    end
    local doc
    doc, message = self:__request("GET", "/api/boards/" .. board_id .. "/bin")
    if not doc then
        return nil, message
    end
    return doc.tasks or {}
end

function Backend:restore(id)
    local doc, message = self:__request("POST", "/api/bin/" .. id .. "/restore")
    if not doc then
        return nil, message
    end
    return doc.column_name
end

function Backend:set_card(id, fields)
    local done, message = self:__request("PATCH", "/api/tasks/" .. id, fields)
    if not done then
        return nil, message
    end
    return true
end

return M
